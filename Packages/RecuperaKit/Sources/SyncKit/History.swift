import Foundation
import HealthAPI
import MetricsKit
import Store

/// Por dónde va la importación del historial completo: todo lo anterior a la primera importación (180 días), de las dos
/// fuentes, hacia atrás y por tramos (doc. 10 §6, doc. 16 §6). Se guarda en `app_state` y se retoma donde se quedó.
public struct HistoryImportState: Codable, Sendable, Hashable {
    public enum Phase: String, Codable, Sendable {
        case apple, googleDaily, googleMinutes, metrics, done
    }

    /// Hasta dónde (hacia atrás) llega cada parte y desde dónde empezó.
    public var appleStart: Date?
    public var appleUntil: Date?
    public var appleEarliest: Date?
    public var appleDone = false
    public var googleDailyUntil: Date?
    public var googleEmptyChunks = 0
    public var googleDailyDone = false
    public var googleMinutesStart: Date?
    public var googleMinutesUntil: Date?
    public var googleMinutesDone = false
    /// Desde qué fase se quedó Google sin preguntar, por no estar conectado cuando le tocó.
    public var googleMissed: Phase?
    public var metricsStart: Date?
    public var metricsUntil: Date?
    public var metricsDone = false
    /// Con qué datos tuyos y con qué reglas se ha recalculado el pasado (`SyncEngine.metricsBasis`). `nil` en lo de antes de apuntarlo.
    public var metricsBasis: String?
    /// El dato más antiguo encontrado en el historial.
    public var oldestData: Date?
    /// Entrenamientos del historial importados (de las dos fuentes).
    public var workouts = 0
    public var startedAt: Date?
    public var finishedAt: Date?
    public var lastError: String?
    /// Fallos seguidos en el mismo tramo: al tercero se salta (un tramo roto no puede bloquear el resto).
    public var failures = 0

    public init() {}

    public var phase: Phase {
        if !appleDone { return .apple }
        if !googleDailyDone { return .googleDaily }
        if !googleMinutesDone { return .googleMinutes }
        if !metricsDone { return .metrics }
        return .done
    }

    public var isComplete: Bool { phase == .done }

    /// Fase actual (1–4).
    public var step: Int {
        switch phase {
        case .apple: return 1
        case .googleDaily: return 2
        case .googleMinutes: return 3
        case .metrics, .done: return 4
        }
    }

    public var phaseLabel: String {
        switch phase {
        case .apple: return "Entrenamientos del Apple Watch"
        case .googleDaily: return "Noches, vitales y entrenamientos de la Fitbit"
        case .googleMinutes: return "Frecuencia cardiaca y pasos por minuto"
        case .metrics: return "Recalculando tus métricas del pasado"
        case .done: return "Historial completo"
        }
    }

    /// Progreso aproximado (0–1). La búsqueda en la Fitbit no sabe cuánto queda: cuenta como media fase.
    public var fraction: Double {
        func part(_ start: Date?, _ until: Date?, _ floor: Date?) -> Double {
            guard let start, let until, let floor, start > floor else { return 0 }
            return min(1, max(0, start.timeIntervalSince(until) / start.timeIntervalSince(floor)))
        }
        switch phase {
        case .apple: return 0.3 * part(appleStart, appleUntil, appleEarliest)
        case .googleDaily: return 0.3 + 0.3 * min(0.9, Double(googleEmptyChunks) / 8 + 0.3)
        case .googleMinutes: return 0.6 + 0.25 * part(googleMinutesStart, googleMinutesUntil, oldestData)
        case .metrics: return 0.85 + 0.15 * part(metricsStart, metricsUntil, oldestData)
        case .done: return 1
        }
    }

    /// Se dio por terminada sin pedirle nada: no estaba conectada cuando le tocó.
    var appleSkipped: Bool { appleDone && appleStart == nil }
    /// Lo mismo con Google, y desde qué fase. Antes no se apuntaba: se nota en que no llegó a pedirse ni el primer tramo.
    var googlePending: Phase? { googleMissed ?? (googleDailyDone && googleDailyUntil == nil ? .googleDaily : nil) }

    /// Google vuelve a estar conectado: sigue por donde iba, y al final se recalcula.
    mutating func resumeGoogle() {
        if googlePending == .googleDaily { googleDailyDone = false }
        googleMinutesDone = false
        googleMissed = nil
        restart(google: false, apple: false)
    }

    /// El historial de esas fuentes, y el recálculo, desde el principio.
    mutating func restart(google: Bool, apple: Bool) {
        if google {
            googleDailyUntil = nil
            googleEmptyChunks = 0
            googleDailyDone = false
            googleMinutesStart = nil
            googleMinutesUntil = nil
            googleMinutesDone = false
            googleMissed = nil
        }
        if apple {
            appleStart = nil
            appleUntil = nil
            appleEarliest = nil
            appleDone = false
        }
        metricsStart = nil
        metricsUntil = nil
        metricsDone = false
        metricsBasis = nil
        finishedAt = nil
        lastError = nil
        failures = 0
    }

    mutating func noteOldest(_ date: Date?) {
        guard let date else { return }
        oldestData = min(oldestData ?? date, date)
    }
}

enum HistoryImportError: Error {
    /// La primera importación de Google aún no ha terminado: el historial va después.
    case waitingForFirstImport
}

extension SyncEngine {
    static let historyKey = "history_import"
    /// Lo que cubre la primera importación (algo menos, para solapar: los datos se guardan sin duplicarse).
    static let firstImportDays = 175.0
    static let appleChunkDays = 120.0
    static let googleDailyChunkDays = 90.0
    static let googleMinuteChunkDays = 14.0
    static let metricsChunkDays = 180.0
    /// Los días que recalcula cada sincronización; los anteriores los calcula el historial.
    static let windowDays = 200.0
    /// Los que se calculan de más por delante, para no guardar un día sin sus referencias: saldría calibrando, sin objetivo y sin deuda de sueño.
    static let warmUpDays = 42.0
    /// Cómo se calcula un día. Al cambiarlo hay que subirlo: así el pasado se rehace solo con las reglas nuevas.
    static let metricsRules = 2
    /// Tramos seguidos sin nada en la Fitbit (≈ 2 años) para dar por encontrado el principio de tu cuenta.
    static let googleEmptyChunksToStop = 8

    public func historyState() -> HistoryImportState {
        (try? db.readState(Self.historyKey, default: HistoryImportState())) ?? HistoryImportState()
    }

    /// Al volver a vincular una fuente, su historial (y el recálculo) empiezan de nuevo.
    public func resetHistory(google: Bool, apple: Bool) async {
        // La que esté en marcha leyó el estado al empezar y lo guarda entero tras cada tramo: pisaría este.
        while historyRun != nil { await stopHistory() }
        var s = historyState()
        s.restart(google: google, apple: apple)
        try? db.writeState(Self.historyKey, s)
    }

    /// Por dónde seguir. Una fuente que no estaba conectada cuando le tocó se dio por terminada sin preguntarle: si ahora sí lo está, le
    /// toca a ella. Y si el pasado se calculó con otros datos tuyos (los cambiaste y la app se cerró antes de rehacerlo) o con otras reglas, se
    /// rehace: en las gráficas largas quedaría un escalón.
    public func prepareHistory() async -> HistoryImportState {
        var s = historyState()
        guard historyRun == nil else { return s }
        if s.metricsStart != nil, let basis = metricsBasis(), s.metricsBasis != basis {
            s.restart(google: false, apple: false)
            try? db.writeState(Self.historyKey, s)
        }
        var google = false, apple = false
        if s.appleSkipped, let watch = self.apple, watch.isAvailable, (try? db.settings())?.healthKitEnabled == true {
            apple = await watch.earliestSampleDate() != nil
        }
        if s.googlePending != nil, let client = self.google { google = await client.isConnected() }
        // Mientras se preguntaba puede haber empezado otra importación, o haberse vinculado una fuente.
        guard google || apple, historyRun == nil, historyState() == s else { return historyState() }
        var fresh = s
        if apple { fresh.restart(google: false, apple: true) }
        if google { fresh.resumeGoogle() }
        try? db.writeState(Self.historyKey, fresh)
        return fresh
    }

    /// De qué dependen las cifras de los días pasados (`UserProfile.changesPastDays`).
    private func metricsBasis() -> String? {
        guard let p = try? db.profile(), let settings = try? db.settings() else { return nil }
        let parts: [String?] = ["\(Self.metricsRules)", p.sex.rawValue, p.birthDate?.isoString, p.hrMaxOverride.map { "\($0)" },
                                p.observedHRMaxConfirmed.map { "\($0)" }, p.sleepBaseOverrideMin.map { "\($0)" }, settings.hrWorkoutPriority]
        return parts.map { $0 ?? "" }.joined(separator: "|")
    }

    /// Desde dónde se recalcula el pasado, hacia atrás: lo reciente (200 días) ya lo calcula cada sincronización.
    private func startMetrics(_ s: inout HistoryImportState) -> Date {
        if let start = s.metricsStart { return start }
        let start = now().addingTimeInterval(-195 * 86_400)
        s.metricsStart = start
        s.metricsBasis = metricsBasis()
        return start
    }

    func stopHistory() async {
        while let task = historyRun {
            task.cancel()
            _ = await task.value
            if historyRun == task { historyRun = nil }
        }
    }

    /// Importa el historial completo hacia atrás, tramo a tramo, hasta terminar, agotar `budget` segundos o cancelarse la
    /// tarea. Guarda el estado tras cada tramo y avisa a `progress` (con `newData` si han llegado datos que enseñar). Si ya hay una en
    /// marcha (la de la noche, o la de antes de salir de la app, que está acabando su tramo), espera a que termine.
    public func importHistory(budget: TimeInterval = .infinity,
                              progress: (@Sendable (HistoryImportState, _ newData: Bool) async -> Void)? = nil) async -> HistoryImportState {
        while let other = historyRun {
            _ = await other.value
            if historyRun == other { historyRun = nil }
        }
        guard !Task.isCancelled, !isClosed else { return historyState() }
        let task = Task { await self.runHistory(budget: budget, progress: progress) }
        historyRun = task
        let state = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        if historyRun == task { historyRun = nil }
        return state
    }

    private func runHistory(budget: TimeInterval,
                            progress: (@Sendable (HistoryImportState, _ newData: Bool) async -> Void)?) async -> HistoryImportState {
        var state = historyState()
        guard !state.isComplete else { return state }
        let clock = Date()
        if state.startedAt == nil { state.startedAt = now() }
        while !state.isComplete, !Task.isCancelled, Date().timeIntervalSince(clock) < budget {
            let before = state
            do {
                let newData = try await historyStep(&state)
                state.lastError = nil
                state.failures = 0
                if state.isComplete { state.finishedAt = now() }
                try? db.writeState(Self.historyKey, state)
                await progress?(state, newData)
            } catch HistoryImportError.waitingForFirstImport {
                break
            } catch {
                state = before
                // Cortada (has salido de la app, o estás borrando los datos): ese tramo se repite la próxima vez, y no ha fallado nada.
                if Task.isCancelled || error is CancellationError { break }
                state.lastError = String(describing: error)
                // Sin conexión o sin permiso se reintenta más tarde; otro fallo repetido salta el tramo.
                if !Self.isTransient(error) {
                    state.failures += 1
                    if state.failures >= 3 {
                        skipChunk(&state)
                        state.failures = 0
                    }
                }
                try? db.writeState(Self.historyKey, state)
                try? db.log(SyncLogEntry(startedAt: clock, finishedAt: now(), source: "history", kind: before.phase.rawValue,
                                         status: "error", records: 0, error: state.lastError))
                await progress?(state, false)
                break
            }
        }
        return state
    }

    /// Fallos que no dicen nada del tramo (sin red, límite de peticiones, Google caído, sesión caducada, iPhone bloqueado,
    /// tarea cancelada): se reintenta más tarde sin contarlos, porque saltarse el tramo perdería ese historial.
    static func isTransient(_ error: Error) -> Bool {
        if error is CancellationError || Task.isCancelled { return true }
        if let e = error as? HealthAPIError {
            switch e {
            case .reauthorizationRequired, .notConfigured, .notConnected, .noHealthProfile, .network, .rateLimited: return true
            case .http(let status, _): return status == 408 || status == 429 || status >= 500
            default: return false
            }
        }
        let ns = error as NSError
        // HealthKit con el iPhone bloqueado (HKError.errorDatabaseInaccessible) en la tarea nocturna.
        if ns.domain == "com.apple.healthkit" && ns.code == 6 { return true }
        return error is URLError || ns.domain == NSURLErrorDomain
    }

    /// Da por hecho el tramo actual (tras tres fallos seguidos) y sigue con el anterior. Si el que falla es el primero de la
    /// fase, parte del mismo punto que `historyStep`: un solo tramo roto no da la fase entera por terminada.
    func skipChunk(_ s: inout HistoryImportState) {
        let day: TimeInterval = 86_400
        let conn = (try? db.connection()) ?? ConnectionState()
        switch s.phase {
        case .apple:
            let start = s.appleStart ?? (conn.healthKitConnectedAt ?? now()).addingTimeInterval(-Self.firstImportDays * day)
            s.appleStart = start
            let lower = (s.appleUntil ?? start).addingTimeInterval(-Self.appleChunkDays * day)
            s.appleUntil = lower
            if let e = s.appleEarliest, lower <= e { s.appleDone = true }
        case .googleDaily:
            let upper = s.googleDailyUntil ?? (conn.connectedAt ?? now()).addingTimeInterval(-Self.firstImportDays * day)
            s.googleDailyUntil = upper.addingTimeInterval(-Self.googleDailyChunkDays * day)
            s.googleEmptyChunks += 1
            if s.googleEmptyChunks >= Self.googleEmptyChunksToStop { s.googleDailyDone = true }
        case .googleMinutes:
            let start = s.googleMinutesStart ?? (conn.connectedAt ?? now()).addingTimeInterval(-Self.firstImportDays * day)
            s.googleMinutesStart = start
            s.googleMinutesUntil = (s.googleMinutesUntil ?? start).addingTimeInterval(-Self.googleMinuteChunkDays * day)
        case .metrics:
            s.metricsUntil = (s.metricsUntil ?? startMetrics(&s)).addingTimeInterval(-Self.metricsChunkDays * day)
        case .done:
            break
        }
    }

    /// Un tramo de la fase actual; devuelve si ha llegado algún dato nuevo.
    func historyStep(_ s: inout HistoryImportState) async throws -> Bool {
        let conn = (try? db.connection()) ?? ConnectionState()
        let settings = (try? db.settings()) ?? AppSettings()
        let day: TimeInterval = 86_400
        switch s.phase {
        case .apple:
            guard let apple, apple.isAvailable, settings.healthKitEnabled else {
                s.appleDone = true
                return false
            }
            if s.appleEarliest == nil {
                guard let earliest = await apple.earliestSampleDate() else {
                    s.appleDone = true
                    return false
                }
                s.appleEarliest = earliest
            }
            let start = s.appleStart ?? (conn.healthKitConnectedAt ?? now()).addingTimeInterval(-Self.firstImportDays * day)
            s.appleStart = start
            let upper = s.appleUntil ?? start
            let floor = s.appleEarliest ?? upper
            guard upper > floor else {
                s.appleDone = true
                return false
            }
            let lower = max(floor.addingTimeInterval(-day), upper.addingTimeInterval(-Self.appleChunkDays * day))
            let imp = try await apple.importHistory(from: lower, to: upper)
            let workoutsBefore = (try? db.activityIDs(source: .appleHealth).count) ?? 0
            try saveApple(imp)
            s.workouts += max(0, ((try? db.activityIDs(source: .appleHealth).count) ?? 0) - workoutsBefore)
            s.appleUntil = lower
            if lower <= floor { s.appleDone = true }
            s.noteOldest(imp.workouts.map(\.start).min())
            return !imp.workouts.isEmpty || !imp.vo2max.isEmpty

        case .googleDaily:
            guard let google, await google.isConnected() else {
                s.googleDailyDone = true
                s.googleMinutesDone = true
                s.googleMissed = .googleDaily
                return false
            }
            guard conn.backfillCompleted else { throw HistoryImportError.waitingForFirstImport }
            let upper = s.googleDailyUntil ?? (conn.connectedAt ?? now()).addingTimeInterval(-Self.firstImportDays * day)
            let lower = upper.addingTimeInterval(-Self.googleDailyChunkDays * day)
            let workoutsBefore = (try? db.activityIDs(source: .googleHealth).count) ?? 0
            let records = try await importGoogleDaily(google, from: lower, to: upper, utcOffset: utcOffset(), devices: false)
            s.workouts += max(0, ((try? db.activityIDs(source: .googleHealth).count) ?? 0) - workoutsBefore)
            s.googleDailyUntil = lower
            s.googleEmptyChunks = records == 0 ? s.googleEmptyChunks + 1 : 0
            if s.googleEmptyChunks >= Self.googleEmptyChunksToStop || lower < now().addingTimeInterval(-20 * 365 * day) {
                s.googleDailyDone = true
            }
            if records > 0 { s.noteOldest(try? db.oldestDataDate(source: .googleHealth)) }
            return records > 0

        case .googleMinutes:
            guard let google, await google.isConnected() else {
                s.googleMinutesDone = true
                s.googleMissed = .googleMinutes
                return false
            }
            let start = s.googleMinutesStart ?? (conn.connectedAt ?? now()).addingTimeInterval(-Self.firstImportDays * day)
            s.googleMinutesStart = start
            let upper = s.googleMinutesUntil ?? start
            guard let floor = try db.oldestDataDate(source: .googleHealth), upper > floor else {
                s.googleMinutesDone = true
                return false
            }
            let lower = max(floor.addingTimeInterval(-day), upper.addingTimeInterval(-Self.googleMinuteChunkDays * day))
            let records = try await importGoogleMinutes(google, from: lower, to: upper)
            s.googleMinutesUntil = lower
            if lower <= floor { s.googleMinutesDone = true }
            return records > 0

        case .metrics:
            // Los ciclos anteriores a la ventana del motor (200 días), por tramos de 180 días con sus seis semanas de rodaje.
            let start = startMetrics(&s), upper = s.metricsUntil ?? start
            guard let floor = try db.oldestDataDate(), upper > floor.addingTimeInterval(day) else {
                s.metricsDone = true
                return false
            }
            s.noteOldest(floor)
            let lower = max(floor, upper.addingTimeInterval(-Self.metricsChunkDays * day))
            let input = try db.metricsInput(from: lower.addingTimeInterval(-Self.warmUpDays * day), until: upper.addingTimeInterval(2 * day),
                                            utcOffsetSeconds: utcOffset())
            // El motor, fuera del actor: una sincronización normal no espera a este cálculo.
            let out = await Task.detached(priority: .utility) { MetricsEngine.run(input) }.value
            try db.saveHistoricalCycles(out, from: lower, to: upper, computedAt: now())
            s.metricsUntil = lower
            if lower <= floor { s.metricsDone = true }
            return true

        case .done:
            return false
        }
    }
}
