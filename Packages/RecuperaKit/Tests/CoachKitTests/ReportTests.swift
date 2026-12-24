import Foundation
import Testing
@testable import CoachKit
@testable import Insights
@testable import MetricsKit
@testable import Store

/// Una IA que no contesta hasta que se le dice.
struct GatedProvider: LLMProvider {
    actor Gate {
        private var arrived = 0
        private var open = false
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var watchers: [(count: Int, c: CheckedContinuation<Void, Never>)] = []

        func enter() async {
            arrived += 1
            for w in watchers where arrived >= w.count { w.c.resume() }
            watchers.removeAll { arrived >= $0.count }
            if !open { await withCheckedContinuation { waiting.append($0) } }
        }

        func reached(_ count: Int) async {
            if arrived < count { await withCheckedContinuation { watchers.append((count, $0)) } }
        }

        func release() {
            open = true
            waiting.forEach { $0.resume() }
            waiting = []
        }
    }

    let text: String
    let gate = Gate()
    var id: String { "anthropic" }

    func stream(_ request: LLMRequest) -> AsyncThrowingStream<LLMStreamEvent, Error> {
        AsyncThrowingStream { c in
            Task {
                await gate.enter()
                c.yield(.completed(LLMResponse(turn: NativeTurn(role: .assistant, content: .string(text)), text: text, toolCalls: [], stop: .endTurn,
                                               usage: TokenUsage(inputTokens: 1000, outputTokens: 1000), model: request.model)))
                c.finish()
            }
        }
    }

    func userTurn(text: String) -> NativeTurn { NativeTurn(role: .user, content: .string(text)) }
    func toolResultsTurn(_ outputs: [ToolOutput]) -> NativeTurn { NativeTurn(role: .tool, content: .null) }
    func toolCalls(in turn: NativeTurn) -> [ToolCall] { [] }
    func testConnection(model: String) async throws {}
}

@Suite struct AIReportTests {
    let now = utc("2026-09-29T19:00")

    func setup(_ http: ScriptedHTTP, provider: AppSettings.CoachProvider = .anthropic, configure: (inout AppSettings) -> Void = { _ in })
        throws -> (CoachEngine, AppDatabase) {
        let db = try AppDatabase.inMemory()
        try db.updateSettings {
            $0.coachEnabled = true
            $0.coachProvider = provider
            $0.geminiPaidTierConfirmed = true
            configure(&$0)
        }
        let fixedNow = now
        let engine = CoachEngine(db: db, keys: { _ in "test-key" }, makeProvider: { id, key -> any LLMProvider in
            if id == "gemini" { return GeminiProvider(apiKey: key, http: http, retrySleep: { _ in }) }
            return AnthropicProvider(apiKey: key, http: http, retrySleep: { _ in })
        }, clock: { fixedNow })
        return (engine, db)
    }

    static let morningJSON = #"{"titulo":"Llegas con energía","resumen":"Has dormido 7 h 40 min y tu VFC está por encima de lo habitual.","carga_objetivo":"Entre 11 y 14: buen día para series.","hora_acostarse":"Acuéstate a las 23:05 para dormir 8 h."}"#

    @Test func morningSummaryUsesStructuredOutputWithoutTools() async throws {
        let http = ScriptedHTTP([ClaudeSSE.reply([ClaudeSSE.start(input: 1500), ClaudeSSE.text(0, [Self.morningJSON]),
                                                  ClaudeSSE.stop("end_turn", output: 200)])])
        let (engine, db) = try setup(http)
        let snapshot = makeSnapshot(now: now)
        let report = try await engine.morningSummary(snapshot: snapshot)
        #expect(report.morning?.titulo == "Llegas con energía")
        #expect(report.kind == .morning && report.periodStart == snapshot.output.current!.date.isoString)
        #expect(report.costUSD > 0)

        let body = try #require(http.requestBodies.first)
        #expect(body["tools"] == nil)
        #expect(body["output_config"]?["format"]?["type"]?.stringValue == "json_schema")
        #expect(body["output_config"]?["effort"]?.stringValue == "low")
        let prompt = body["messages"]?[0]?["content"]?[0]?["text"]?.stringValue ?? ""
        // La hora que recibe la IA es la del planificador, con lo que dormirás si la cumples.
        let bed = try #require(snapshot.bedtime)
        #expect(prompt.contains("\"hora_acostarse\":\"\(Format.clock(minutes: bed.minutes))\""))
        #expect(prompt.contains("\"sueno_previsto\":\"\(Format.duration(minutes: bed.sleepMin))\""))
        #expect(prompt.contains("recuperacion"))

        // Guardado: la 2.ª vez no se llama a la IA.
        #expect(db.aiReport(.morning, periodStart: snapshot.output.current!.date) == report)
        let again = try await engine.morningSummary(snapshot: snapshot)
        #expect(again == report)
        #expect(http.requestCount == 1)
        // El gasto cuenta, pero no como pregunta.
        let spend = try db.coachSpend(fromDay: "2026-09-01")
        #expect(spend.questions == 0 && spend.costUSD == report.costUSD)
    }

    @Test func morningSummaryNeedsRecoveryAndFollowsIt() async throws {
        let http = ScriptedHTTP([ClaudeSSE.reply([ClaudeSSE.start(), ClaudeSSE.text(0, [Self.morningJSON]), ClaudeSSE.stop("end_turn")])])
        let (engine, db) = try setup(http)
        let snapshot = makeSnapshot(now: now)
        let today = snapshot.output.current!.date
        // Un resumen guardado con otra recuperación (llegaron tarde los vitales) se vuelve a redactar.
        let stale = AIReport(kind: .morning, periodStart: today.isoString, createdAt: now, provider: "anthropic", model: "claude-opus-5-5",
                             costUSD: 0.01, morning: MorningSummary(titulo: "Viejo", resumen: "r", cargaObjetivo: "c", horaAcostarse: "h"),
                             recoveryScore: -1)
        try db.saveAIReport(stale)
        let fresh = try await engine.morningSummary(snapshot: snapshot)
        #expect(fresh.morning?.titulo == "Llegas con energía")
        #expect(fresh.recoveryScore == snapshot.output.current!.recovery.score)
        #expect(http.requestCount == 1)

        // Sin recuperación todavía (sueño sí, vitales no): no se llama a la IA.
        var noVitals = snapshot
        var out = noVitals.output
        var last = out.cycles.removeLast()
        last.recovery = .insufficient("Aún no han llegado los datos de la noche", nights: 30)
        out.cycles.append(last)
        noVitals.output = out
        try await db.writer.write { try $0.execute(sql: "DELETE FROM report") }
        await #expect(throws: ReportError.self) {
            _ = try await engine.morningSummary(snapshot: noVitals)
        }
        #expect(http.requestCount == 1)
    }

    @Test func weeklyNarrativeWithGemini() async throws {
        let json = #"{"resumen":"Semana sólida.","logros":["5 noches de más de 7 h","3 carreras","VFC estable"," ","Extra"],"mejoras":["Acuéstate antes el domingo","Estira 10 min","Menos cafeína por la tarde"],"comparacion":"Mejor que la anterior."}"#
        let escaped = JSONValue.string(json).serialized()
        let http = ScriptedHTTP([GeminiSSE.reply([
            #"{"candidates":[{"content":{"role":"model","parts":[{"text":\#(escaped)}]},"finishReason":"STOP"}],"usageMetadata":{"promptTokenCount":900,"candidatesTokenCount":150},"modelVersion":"gemini-3.8-flash"}"#,
        ])])
        let (engine, db) = try setup(http, provider: .gemini)
        let snapshot = makeSnapshot(now: now)
        let monday = WeeklyPlanner.weekStart(of: snapshot.today).adding(days: -7)
        let report = try await engine.weeklyNarrative(snapshot: snapshot, weekStart: monday, plan: nil)
        let w = try #require(report.weekly)
        #expect(w.logros == ["5 noches de más de 7 h", "3 carreras", "VFC estable"])
        #expect(w.mejoras.count == 3)
        #expect(report.provider == "gemini")
        let body = try #require(http.requestBodies.first)
        #expect(body["generationConfig"]?["responseMimeType"]?.stringValue == "application/json")
        #expect(body["tools"] == nil)
        #expect(db.aiReport(.weekly, periodStart: monday)?.weekly == w)
    }

    /// Borras tus datos mientras la IA redacta: lo que conteste después ya no se guarda, ni el gasto.
    @Test func whatTheAIAnswersAfterWipingIsDropped() async throws {
        let db = try AppDatabase.inMemory()
        try db.updateSettings { $0.coachEnabled = true }
        let provider = GatedProvider(text: Self.morningJSON)
        let fixedNow = now
        let engine = CoachEngine(db: db, keys: { _ in "k" }, makeProvider: { _, _ in provider }, clock: { fixedNow })
        let snapshot = makeSnapshot(now: now)
        let today = snapshot.output.current!.date
        let report = Task { try await engine.morningSummary(snapshot: snapshot) }
        let analysis = Task { try await engine.analyzeDay(today, snapshot: snapshot) }
        await provider.gate.reached(2)
        await engine.discardPending()
        try db.wipeAll()
        await provider.gate.release()
        await #expect(throws: CancellationError.self) { try await report.value }
        await #expect(throws: CancellationError.self) { try await analysis.value }
        #expect(db.aiReport(.morning, periodStart: today) == nil)
        #expect(try db.dayAnalyses(date: today.isoString).isEmpty && db.threads().isEmpty)
        #expect(try db.coachSpend(fromDay: "2026-01-01").costUSD == 0)
        // Lo que se pida después, sí.
        try db.updateSettings { $0.coachEnabled = true }
        #expect(try await engine.morningSummary(snapshot: snapshot).morning != nil)
    }

    @Test func invalidOrUnsafeResponsesAreNotSaved() async throws {
        let http = ScriptedHTTP([
            ClaudeSSE.reply([ClaudeSSE.start(), ClaudeSSE.text(0, ["{\"titulo\":\"Hola\"}"]), ClaudeSSE.stop("end_turn")]),
            ClaudeSSE.reply([ClaudeSSE.start(), ClaudeSSE.text(0, [Self.morningJSON.replacingOccurrences(of: "Llegas con energía", with: "Tienes una infección")]),
                             ClaudeSSE.stop("end_turn")]),
        ])
        let (engine, db) = try setup(http)
        let snapshot = makeSnapshot(now: now)
        await #expect(throws: ReportError.invalidResponse) {
            _ = try await engine.morningSummary(snapshot: snapshot)
        }
        await #expect(throws: ReportError.invalidResponse) {
            _ = try await engine.morningSummary(snapshot: snapshot)
        }
        #expect(db.aiReport(.morning, periodStart: snapshot.output.current!.date) == nil)
    }

    @Test func respectsSettings() async throws {
        let http = ScriptedHTTP([])
        let snapshot = makeSnapshot(now: now)
        let (off, _) = try setup(http) { $0.coachEnabled = false }
        await #expect(throws: CoachError.disabled) { _ = try await off.morningSummary(snapshot: snapshot) }
        let (edu, _) = try setup(http) { $0.coachMode = .educational }
        await #expect(throws: ReportError.self) { _ = try await edu.morningSummary(snapshot: snapshot) }
        let (broke, db) = try setup(http) { $0.coachMonthlyBudgetUSD = 1 }
        try db.addCoachSpend(day: snapshot.today.isoString, questions: 0, costUSD: 2)
        await #expect(throws: CoachError.budgetReached(1)) { _ = try await broke.morningSummary(snapshot: snapshot) }
        #expect(http.requestCount == 0)
    }
}
