import SwiftUI
import MetricsKit
import Insights
import CoachKit

// El análisis del día (RF-ANA-01, RF-COA-18): cada cosa con su esfera y, al lado, lo que significa.

/// «Analizar mi día»: primero la versión determinista (al instante y gratis) y, si el Coach está activado, la redactada por la IA con el
/// mismo esquema, validada; después se puede seguir preguntando en el mismo hilo.
struct DayAnalysisView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    @State private var day: AnalyzedDay?
    @State private var analysis: DayAnalysis?
    @State private var isMissing = false
    @State private var isAI = false
    @State private var working = false
    @State private var status: String?
    @State private var note: String?
    @State private var threadID: String?
    @State private var modelName: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    if let analysis, let day {
                        header(analysis, day)
                        AnalysisCards(analysis: analysis, day: day)
                        if let threadID { followUp(threadID) }
                    } else if isMissing {
                        ContentUnavailableView("Sin datos de este día", systemImage: "moon.zzz")
                    } else {
                        Skeleton(height: 76).padding(.vertical, 20)
                        Skeleton(height: 480)
                        Skeleton(height: 240)
                    }
                }
                .padding(.horizontal, Metrics.page)
                .padding(.bottom, 24)
            }
            .screenBackground()
            .detailTitle("Análisis del día", date: date)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Cerrar") { dismiss() }
                }
            }
        }
        .task { await run() }
    }

    /// El titular, con la luz de tu recuperación. Debajo, hasta cuándo hay datos y, si interviene la IA, en qué anda o quién lo ha escrito.
    private func header(_ analysis: DayAnalysis, _ day: AnalyzedDay) -> some View {
        VStack(spacing: 8) {
            Text(analysis.titular).font(.title.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            Text("con datos hasta las \(analysis.datosHasta)").font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary)
            if working { byline(status ?? "Analizando con la IA…", "sparkles", isWorking: true) }
            if let note { byline(note, "info.circle") }
            if isAI { byline("Respuesta generada por IA · \(modelName.map(ModelCatalog.displayName) ?? "Coach")", "sparkles") }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .glow(Palette.recovery(day.cycle.recovery.zone), strength: 0.8)
        .animation(.snappy, value: working)
    }

    private func byline(_ text: String, _ symbol: String, isWorking: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: symbol).symbolEffect(.pulse, isActive: isWorking).accessibilityHidden(true)
            Text(text).contentTransition(.opacity)
        }
        .font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
        .padding(.top, 4)
        .accessibilityElement(children: .combine)
    }

    private func followUp(_ threadID: String) -> some View {
        NavigationLink {
            CoachChatView(threadID: threadID)
        } label: {
            Label("Seguir preguntando", systemImage: "bubble.left.and.text.bubble.right").font(.headline)
                .frame(maxWidth: .infinity)
                .foregroundStyle(Palette.onColor)
        }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .padding(.top, 8)
    }

    private func run() async {
        guard let output = model.output, let cycle = output.cycle(on: date) else { return isMissing = true }
        let facts = DayAnalyzer.facts(for: cycle, output: output, bedtime: model.bedtimePlan, now: Date(),
                                      utcOffsetSeconds: TimeZone.current.secondsFromGMT(), journalLabels: JournalCatalog.labels,
                                      journal: model.journal(on: date).answers)
        day = AnalyzedDay(cycle: cycle, next: facts.isPast ? output.cycle(on: date.adding(days: 1)) : nil, bedtime: model.bedtimePlan,
                          impacts: output.habitImpacts, isPast: facts.isPast)
        analysis = DayAnalyzer.analyze(facts)
        guard model.settings.coachEnabled, model.settings.coachMode == .personal, let coach = model.coach,
              let snapshot = model.coachSnapshot() else { return }
        working = true
        defer { working = false }
        do {
            let outcome = try await coach.analyzeDay(date, snapshot: snapshot) { event in
                Task { @MainActor in
                    switch event {
                    case .tool(let label): status = label + "…"
                    case .started(let m): modelName = m
                    default: break
                    }
                }
            }
            withAnimation(.snappy) {
                analysis = outcome.analysis
                isAI = outcome.isAI
                note = outcome.note
                threadID = outcome.threadID
            }
            model.refreshCoachSpend()
        } catch {
            note = error.localizedDescription
        }
    }
}

/// El análisis dentro de una conversación. Se escribió con las cifras de aquel momento, que ya pueden ser otras: solo sale lo que dice.
struct AnalysisContent: View {
    let analysis: DayAnalysis

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            VStack(alignment: .leading, spacing: 4) {
                Text(analysis.titular).font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                Text("Datos hasta las \(analysis.datosHasta)").font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            AnalysisCards(analysis: analysis)
        }
    }
}

// MARK: - Las tarjetas

/// El día analizado, tal como estaba al analizarlo: si después llegan datos, las esferas siguen diciendo lo mismo que el texto.
private struct AnalyzedDay {
    let cycle: CycleMetrics
    /// El siguiente, si este ya ha terminado: cómo dormiste esa noche y cómo te levantaste.
    let next: CycleMetrics?
    let bedtime: BedtimePlan?
    let impacts: [HabitImpact]
    /// Ya ha terminado: no hay «esta noche», sino la noche que le siguió.
    let isPast: Bool
}

/// Lo que cuenta el análisis: las claves, las actividades que falten, la noche y el día siguiente y, al final, de dónde sale cada dato.
private struct AnalysisCards: View {
    let analysis: DayAnalysis
    /// Sin él no hay esferas: solo el texto, con su tono.
    var day: AnalyzedDay? = nil

    var body: some View {
        let topics = KeyTopic.assign(to: analysis.claves, in: day)
        let others = undrawn(topics)
        Card(spacing: 16) {
            ForEach(Array(zip(analysis.claves, topics).enumerated()), id: \.offset) { i, item in
                if i > 0 { RowDivider() }
                KeyRow(key: item.0, topic: item.1, cycle: day?.cycle)
            }
        }
        if !others.isEmpty {
            Card(spacing: 14) {
                SectionHeader(title: others.count < analysis.actividades.count ? "Otras actividades" : "Tus actividades")
                ForEach(Array(others.enumerated()), id: \.offset) { i, activity in
                    if i > 0 { RowDivider() }
                    ActivityLine(activity: activity)
                }
            }
        }
        ahead
        if !analysis.datosUsados.isEmpty { UsedData(items: analysis.datosUsados) }
    }

    /// Las que no salen arriba con su esfera: cada esfera quita una, y antes la de su mismo tipo que otra que se le parezca.
    private func undrawn(_ topics: [KeyTopic?]) -> [DayAnalysis.ActivitySummary] {
        var others = analysis.actividades
        for case .activity(let drawn)? in topics {
            let km = (drawn.activity.distanceM ?? 0) / 1000, kind = Format.inSentence(drawn.activity.kind.displayName)
            let similar = others.indices.filter {
                abs((drawn.knownStrain ?? 0) - (others[$0].carga ?? 0)) < 0.1 && abs(km - (others[$0].distanciaKm ?? 0)) < 0.1
            }
            if let i = similar.first(where: { Format.inSentence(others[$0].tipo) == kind }) ?? similar.first { others.remove(at: i) }
        }
        return others
    }

    private var ahead: some View {
        let isPast = day?.isPast ?? false
        return Card(spacing: 16) {
            FigureRow(isCompact: day == nil) { side in
                night(side).accessibilityHidden(true)
            } detail: {
                block(isPast ? "Esa noche" : "Esta noche", analysis.estaNoche)
            }
            RowDivider()
            FigureRow(isCompact: day == nil) { side in
                morning(side).accessibilityHidden(true)
            } detail: {
                block(isPast ? "Al día siguiente" : "Mañana", analysis.manana)
            }
        }
    }

    @ViewBuilder
    private func block(_ title: String, _ text: String) -> some View {
        Text(title).font(.headline).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
        Text(text).font(.subheadline).foregroundStyle(Palette.textPrimary)
    }

    /// La noche: a qué hora acostarte o, si ya pasó, lo que dormiste.
    @ViewBuilder
    private func night(_ side: CGFloat) -> some View {
        if let sleep = day?.next?.sleep {
            SubDial.sleep(sleep, side: side)
        } else if let clock = bedtime {
            VStack(spacing: 0) {
                Image(systemName: "bed.double.fill").font(.headline).foregroundStyle(Palette.sleep).padding(.bottom, 4)
                Text(clock).metric(32, .semibold).foregroundStyle(Palette.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
                Text("a la cama").font(.caption).foregroundStyle(Palette.textSecondary)
            }
        } else {
            IconBadge(symbol: "moon.stars.fill", color: Palette.sleep, size: day == nil ? 36 : 48)
        }
    }

    /// Solo si la hora es la que dice el texto: el de la IA puede tardar y, entretanto, moverse.
    private var bedtime: String? {
        guard let day, !day.isPast, let plan = day.bedtime else { return nil }
        let clock = Format.clock(minutes: plan.minutes)
        return analysis.estaNoche.contains(clock) ? clock : nil
    }

    @ViewBuilder
    private func morning(_ side: CGFloat) -> some View {
        if let recovery = day?.next?.recovery, recovery.score != nil {
            SubDial.recovery(recovery, side: side)
        } else {
            IconBadge(symbol: "sunrise.fill", size: day == nil ? 36 : 48)
        }
    }
}

/// A la izquierda, la cifra o su esfera; a la derecha, lo que significa. Con la letra muy grande, una cosa debajo de la otra.
private struct FigureRow<Figure: View, Detail: View>: View {
    /// Solo lleva un icono: no hace falta el hueco de una esfera.
    var isCompact = false
    /// Recibe lo que mide de lado.
    @ViewBuilder var figure: (CGFloat) -> Figure
    @ViewBuilder var detail: Detail

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12))
            : AnyLayout(HStackLayout(alignment: isCompact ? .top : .center, spacing: isCompact ? 14 : 16))
        let side = (isCompact ? 36 : 100) * Swift.min(scale, isLarge ? 1.8 : 1.25)
        layout {
            figure(side).frame(minWidth: isLarge ? 0 : side)
            VStack(alignment: .leading, spacing: 4) { detail }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Las claves

/// De qué habla una clave y, por tanto, qué se dibuja a su lado.
private enum KeyTopic: Hashable {
    case sleep(SleepResult), recovery(RecoveryResult), strain, stress(Double), activity(ActivityMetrics)
    /// Los puntos que ese hábito suele sumar o restar.
    case habit(Double)
    case vitals([VitalKind])

    private static let vitals: [String: VitalKind] = ["hrv_rmssd": .hrv, "resting_hr": .restingHR, "respiratory_rate": .respiratoryRate,
                                                      "spo2": .spo2, "skin_temp": .skinTemp]

    /// Los nombres son los que da la app: el análisis sin IA los usa tal cual y la IA los copia. Los que no se conocen se quedan sin dibujo.
    init?(_ metric: String, in day: AnalyzedDay) {
        let cycle = day.cycle
        switch metric {
        case "sleep_performance", "sleep_hours", "sleep_need_hours", "sleep_debt_hours":
            guard let sleep = cycle.sleep else { return nil }
            self = .sleep(sleep)
        case "recovery":
            if case .insufficient = cycle.recovery.status { return nil }
            self = .recovery(cycle.recovery)
        case "strain", "strain_target":
            self = .strain
        case "stress", "stress_avg":
            guard let level = cycle.stress.average else { return nil }
            self = .stress(level)
        case "run_pace":
            guard let run = cycle.activities.first(where: { $0.activity.kind.isRun }) else { return nil }
            self = .activity(run)
        case "vitals":
            let out = (cycle.health?.vitals ?? []).filter(\.outOfRange).map(\.kind)
            guard !out.isEmpty else { return nil }
            self = .vitals(out)
        default:
            if let kind = Self.vitals[metric] {
                self = .vitals([kind])
            } else if let activity = cycle.activities.first(where: { metric == "activity:\($0.id)" }) {
                self = .activity(activity)
            } else if let effect = day.impacts.first(where: { metric == "habit:\($0.questionKey)" })?.effect {
                self = .habit(effect)
            } else {
                return nil
            }
        }
    }

    private var kinds: [VitalKind] {
        if case .vitals(let kinds) = self { return kinds }
        return []
    }

    /// Lo que va junto a cada clave. Cada cosa se dibuja una sola vez: si dos claves hablan de lo mismo, la segunda lleva solo su texto.
    static func assign(to keys: [DayAnalysis.Key], in day: AnalyzedDay?) -> [KeyTopic?] {
        guard let day else { return keys.map { _ in nil } }
        var used: Set<KeyTopic> = []
        var result: [KeyTopic?] = []
        for key in keys {
            let found = key.metricas.compactMap { KeyTopic($0, in: day) }
            // Las constantes, todas juntas, y solo si la clave no habla de nada más.
            let kinds = Set(found.flatMap(\.kinds)), vitals = VitalKind.shown.filter { kinds.contains($0) }
            var topic = found.first { $0.kinds.isEmpty && !used.contains($0) }
            if topic == nil, !vitals.isEmpty { topic = .vitals(vitals) }
            if let shown = topic, !used.insert(shown).inserted { topic = nil }
            result.append(topic)
        }
        return result
    }
}

/// Una clave: su esfera, con el tono en una esquina, y lo que significa.
private struct KeyRow: View {
    let key: DayAnalysis.Key
    let topic: KeyTopic?
    let cycle: CycleMetrics?

    var body: some View {
        if let topic, let cycle {
            if case .vitals(let kinds) = topic {
                VStack(alignment: .leading, spacing: 10) {
                    // Sus filas ya se leen: cada constante, con su cifra y su rango.
                    VStack(spacing: 4) { ForEach(kinds, id: \.self) { VitalMeterRow(kind: $0, cycle: cycle) } }
                    plain
                }
            } else {
                FigureRow { side in
                    figure(topic, cycle, side: side)
                } detail: {
                    text
                    if case .activity(let activity) = topic { recordedBy(activity.activity) }
                }
            }
        } else {
            plain
        }
    }

    private var text: some View { Text(key.texto).font(.subheadline).foregroundStyle(Palette.textPrimary) }

    private var plain: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            ToneBadge(tone: key.tono)
            text.fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func figure(_ topic: KeyTopic, _ cycle: CycleMetrics, side: CGFloat) -> some View {
        // Lo que dibuja la esfera ya lo dice el texto; el tono, no.
        dial(topic, cycle, side: side).accessibilityHidden(true)
            .overlay(alignment: .bottomTrailing) {
                ToneBadge(tone: key.tono).padding(3).background(Palette.surface, in: Circle()).offset(x: 3, y: 3)
            }
    }

    @ViewBuilder
    private func dial(_ topic: KeyTopic, _ cycle: CycleMetrics, side: CGFloat) -> some View {
        switch topic {
        case .sleep(let sleep): SubDial.sleep(sleep, side: side)
        case .recovery(let recovery): SubDial.recovery(recovery, side: side)
        case .strain: SubDial.strain(cycle, side: side)
        case .stress(let level):
            SubDial(name: "Estrés", value: Format.decimal(level), note: StressCard.level(level), progress: level / 3, color: Palette.stress,
                    unit: side / 106)
        case .activity(let activity): SubDial.activity(activity, side: side)
        case .habit(let effect):
            VStack(spacing: 0) {
                Text(Format.signed(effect)).metric(32, .semibold).foregroundStyle(Palette.textPrimary)
                Text(abs(effect).rounded() == 1 ? "punto" : "puntos").font(.caption).foregroundStyle(Palette.textSecondary)
            }
            .frame(width: side, height: side * 0.8)
        case .vitals: EmptyView()
        }
    }

    /// El ritmo, si la frase no lo dice ya, y qué aparatos la grabaron.
    private func recordedBy(_ activity: FusedActivity) -> some View {
        let written: String? = activity.paceSecondsPerKm.map { "\(Format.pace(secondsPerKm: $0))/km" }
        let pace: String? = written.flatMap { (text: String) -> String? in key.texto.contains(text) ? nil : text }
        let names: String = Format.list(activity.sources.map(\.label))
        let parts: [String] = [pace, names].compactMap { $0 }
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            SourceBadges(sources: activity.sources).accessibilityHidden(true)
            Text(parts.joined(separator: " · ")).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
    }
}

private extension SubDial {
    /// Lo que dormiste, de lo que necesitabas.
    static func sleep(_ sleep: SleepResult, side: CGFloat) -> SubDial {
        SubDial(name: "Sueño", value: DayDial.short(sleep.asleepMin), note: "de \(DayDial.short(sleep.need.totalMin))",
                progress: sleep.sufficiency / 100, color: Palette.sleep, unit: side / 106)
    }

    static func recovery(_ recovery: RecoveryResult, side: CGFloat) -> SubDial {
        if case .calibrating(let nights, let needed) = recovery.status {
            return SubDial(name: "Recup.", value: "\(nights)", note: "de \(needed) noches", progress: Double(nights) / Double(max(needed, 1)),
                           color: Palette.textSecondary, unit: side / 106)
        }
        return SubDial(name: "Recup.", value: recovery.score.map { "\($0) %" } ?? "—", note: recovery.zone.map { "\($0.glyph) \($0.label)" },
                       progress: recovery.score.map { Double($0) / 100 }, color: Palette.recovery(recovery.zone), unit: side / 106)
    }

    /// La carga del día, con el arco de su objetivo.
    static func strain(_ cycle: CycleMetrics, side: CGFloat) -> SubDial {
        SubDial(name: "Carga", value: cycle.shownStrain.map { Format.decimal($0) } ?? "—",
                note: cycle.target.map { "\(Format.decimal($0.low))–\(Format.decimal($0.high))" } ?? "de 21",
                progress: cycle.shownStrain.map { $0 / 21 }, color: Palette.strain, ticks: 63,
                target: cycle.target.map { ($0.low / 21)...($0.high / 21) }, unit: side / 106)
    }

    /// La carga que puso, en la misma escala que la del día.
    static func activity(_ activity: ActivityMetrics, side: CGFloat) -> SubDial {
        let a = activity.activity, load = activity.knownStrain
        let name = a.kind.isRun ? ActivityKind.running.displayName : String(a.kind.displayName.prefix { $0 != " " })
        let size = a.distanceM.map { Format.km($0) } ?? Format.duration(minutes: a.durationMinutes)
        return SubDial(name: name, value: load.map { Format.decimal($0) } ?? "—", note: size, progress: load.map { $0 / 21 }, color: Palette.strain,
                       ticks: 63, unit: side / 106)
    }
}

private extension RecoveryZone {
    /// La forma de la zona (`symbol`), para escribirla dentro de un texto.
    var glyph: String {
        switch self {
        case .high: return "●"
        case .medium: return "◆"
        case .low: return "▲"
        }
    }
}

// MARK: - Actividades y fuentes

/// El aparato, a partir del nombre con el que sale en el análisis.
private func sourceName(_ id: String) -> String { DataSourceKind.allCases.first { $0.analysisSourceID == id }?.label ?? id }

private struct ActivityLine: View {
    let activity: DayAnalysis.ActivitySummary

    private static let symbols = Dictionary(ActivityKind.allCases.map { (Format.inSentence($0.displayName), $0.symbolName) },
                                            uniquingKeysWith: { first, _ in first })

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(symbol: Self.symbols[Format.inSentence(activity.tipo)] ?? ActivityKind.other.symbolName, color: Palette.strain, size: 36)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Format.sentenceStart(activity.tipo)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                if !details.isEmpty { Text(details).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary) }
                if !activity.fuentes.isEmpty {
                    Text(Format.list(activity.fuentes.map(sourceName))).font(.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 0) {
                Text(activity.carga.map { Format.decimal($0) } ?? "—").metric(20, .semibold).foregroundStyle(Palette.textPrimary)
                Text("carga").font(.caption).foregroundStyle(Palette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        [activity.distanciaKm.map { "\(Format.decimal($0)) km" }, activity.ritmoMinKm.map { "\($0)/km" }].compactMap { $0 }.joined(separator: " · ")
    }
}

/// De dónde sale cada dato (RF-ANA-01): a la vista, los aparatos; al abrirlo, cada métrica con su día y su fuente.
private struct UsedData: View {
    let items: [DayAnalysis.DataUsed]

    private struct Row: Hashable {
        var name: String
        var date: String
        var sources: [String]
    }

    var body: some View {
        Card {
            DisclosureGroup {
                VStack(spacing: 10) {
                    ForEach(rows, id: \.self) { DataRow(name: $0.name, value: Format.list($0.sources), note: $0.date) }
                }
                .padding(.top, 14)
            } label: {
                SectionHeader(title: "Datos usados", trailing: Format.list(unique(items.map { sourceName($0.fuente) })))
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .tint(Palette.textSecondary)
            .padding(.vertical, -10)
        }
    }

    /// Lo que mide más de un aparato, en una sola fila.
    private var rows: [Row] {
        var rows: [Row] = []
        for item in items {
            let name = Self.name(item.metrica), date = Self.day(item.fecha), source = sourceName(item.fuente)
            if let i = rows.firstIndex(where: { $0.name == name && $0.date == date }) {
                rows[i].sources = unique(rows[i].sources + [source])
            } else {
                rows.append(Row(name: name, date: date, sources: [source]))
            }
        }
        return rows
    }

    private func unique(_ names: [String]) -> [String] {
        names.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// «24 dic».
    private static func day(_ iso: String) -> String {
        LocalDate(isoString: iso).map { "\($0.day) \(Format.monthName($0.month).prefix(3))" } ?? iso
    }

    private static let names = [
        "sleep_performance": "Rendimiento del sueño", "sleep_hours": "Horas de sueño", "sleep_need_hours": "Sueño que necesitas",
        "sleep_debt_hours": "Deuda de sueño", "recovery": "Recuperación", "hrv_rmssd": "VFC", "resting_hr": "FC en reposo",
        "respiratory_rate": "Frecuencia respiratoria", "spo2": "SpO₂", "skin_temp": "Temperatura", "vitals": "Constantes de la noche",
        "strain": "Carga", "strain_target": "Carga objetivo", "run_pace": "Ritmo de carrera", "stress": "Estrés", "stress_avg": "Estrés",
    ]

    /// Las que nombra la IA a su manera, como vengan.
    private static func name(_ metric: String) -> String {
        if let name = names[metric] { return name }
        if metric.hasPrefix("activity:") { return "Actividad" }
        if metric.hasPrefix("habit:") { return JournalCatalog.labels[String(metric.dropFirst(6))] ?? "Diario" }
        return Format.sentenceStart(metric.replacingOccurrences(of: "_", with: " "))
    }
}
