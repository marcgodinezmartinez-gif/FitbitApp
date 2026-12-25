import SwiftUI
import MetricsKit
import Insights
import Store
import CoachKit

// Tarjetas de «Hoy», en el orden en que salen (doc. 11 §4).

/// Qué hacer hoy y por qué: el consejo, su motivo y el análisis del día. Con el Coach, lo redacta él por la mañana.
struct FocusCard: View {
    @Environment(AppModel.self) private var model
    let cycle: CycleMetrics
    @Binding var showAnalysis: Bool

    /// El resumen del Coach, si es de este día y sigue valiendo.
    private var written: AIReport? {
        guard let report = model.morningReport, report.periodStart == cycle.date.isoString, report.morning != nil,
              report.recoveryScore == cycle.recovery.score, report.outdated(now: model.reportBasis) == nil else { return nil }
        return report
    }

    var body: some View {
        Card(spacing: 12) {
            if let report = written, let m = report.morning {
                title(m.titulo)
                Text(m.resumen).font(.body).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                row(m.cargaObjetivo, "flame.fill", Palette.strain)
                // La hora se redactó por la mañana y se adelanta si durante el día cargas más: solo se enseña mientras valga.
                if let bed = model.bedtimePlan, m.horaAcostarse.contains(Format.clock(minutes: bed.minutes)) {
                    row(m.horaAcostarse, "bed.double.fill", Palette.sleep)
                }
                AIReportFooter(report: report) { await model.writeMorningSummary(force: true) }
            } else {
                let clock = Calendar.current.dateComponents([.hour, .minute], from: Date())
                let focus = TodayRecommendation.focus(for: cycle, bedtime: model.bedtimePlan, nowMinutes: (clock.hour ?? 0) * 60 + (clock.minute ?? 0))
                title(focus.headline)
                if let reason = TodayRecommendation.reason(for: cycle) {
                    Text(reason + ".").font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(focus.details.filter(isNews), id: \.self) { item in
                    row(item.text, item.kind == .bedtime ? "bed.double.fill" : "flame.fill", item.kind == .bedtime ? Palette.sleep : Palette.strain)
                }
                // Por la tarde, la pregunta ya es a qué hora acostarse: se dice aquí y con lo que dormirás.
                if cycle.isOpen, (clock.hour ?? 0) >= 19, let bed = model.bedtimePlan, focus.details.contains(where: { $0.kind == .bedtime && !isNews($0) }) {
                    row("Acuéstate a las \(Format.clock(minutes: bed.minutes)) para dormir \(Format.duration(minutes: bed.sleepMin)).", "bed.double.fill", Palette.sleep)
                }
            }
            RowDivider()
            Button { showAnalysis = true } label: { CardLinkLabel(title: "Analizar mi día", symbol: "sparkles") }
                .buttonStyle(.pressable)
                .accessibilityHint("Muestra un resumen de tu día con recomendaciones")
        }
    }

    /// El objetivo de carga y la hora de acostarse ya están en las esquinas de la esfera: aquí, solo lo que añade algo.
    private func isNews(_ item: TodayFocus.Item) -> Bool {
        switch item.kind {
        case .load: return !cycle.isOpen || cycle.targetStatus == .within || cycle.targetStatus == .above
        case .bedtime: return !item.text.hasPrefix("Acuéstate a las")
        case .headline, .note: return true
        }
    }

    private func title(_ text: String) -> some View {
        Text(text).font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).font(.subheadline).foregroundStyle(Palette.textPrimary).labelStyle(TintedIconLabel(tint: color))
    }
}

/// Icono coloreado y texto normal.
struct TintedIconLabel: LabelStyle {
    var tint: Color
    /// El hueco del icono crece con la letra: fijo, el icono grande pisaría el texto.
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 20

    init(tint: Color) { self.tint = tint }

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            configuration.icon.foregroundStyle(tint).frame(width: width).accessibilityHidden(true)
            configuration.title.fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// El día de un vistazo: la línea del día, el estrés y lo que has hecho.
struct DayCard: View {
    @Environment(AppModel.self) private var model
    let cycle: CycleMetrics

    static func hasContent(_ cycle: CycleMetrics) -> Bool {
        cycle.sleepSession != nil || !cycle.activities.isEmpty || cycle.stress.windows.contains { $0.level != nil }
    }

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: cycle.isOpen ? "Tu día" : "Ese día")
            DayTimeline(cycle: cycle, bedtime: model.bedtimePlan)
            if let stress = cycle.stress.average {
                NavigationLink(value: DetailRoute.health(cycle.date)) {
                    HStack(spacing: 10) {
                        Image(systemName: "waveform.path").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.stress).frame(width: 36)
                        Text("Estrés \(StressCard.level(stress))").foregroundStyle(Palette.textPrimary)
                        Spacer(minLength: 8)
                        Quantity(Format.decimal(stress), unit: "de 3", size: 17, weight: .semibold)
                        Chevron()
                    }
                    .font(.subheadline)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
            ForEach(cycle.activities) { a in
                RowDivider()
                NavigationLink(value: DetailRoute.activity(a.id)) { ActivityRow(activity: a) }.buttonStyle(.pressable)
            }
        }
    }
}

/// Las cinco constantes de la noche frente a tu rango.
struct VitalsCard: View {
    @Environment(AppModel.self) private var model
    let cycle: CycleMetrics

    var body: some View {
        let states = cycle.health?.vitals ?? []
        let inside = states.filter { $0.place == .inside }.count
        NavigationLink(value: DetailRoute.vitals(cycle.date)) {
            Card(spacing: 10) {
                SectionHeader(title: "Constantes", trailing: states.isEmpty ? nil : "\(inside) de \(states.count) en tu rango", opens: true)
                VStack(spacing: 4) { ForEach(VitalKind.shown, id: \.self) { VitalMeterRow(kind: $0, cycle: cycle) } }
                if states.isEmpty, cycle.vitals != nil {
                    Text("Tu rango habitual aparece con dos semanas de noches.").font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                if cycle.health?.combinedAlert == true {
                    Label(HealthMonitor.alertMessage(isPast: !cycle.isOpen), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(Palette.textPrimary).labelStyle(TintedIconLabel(tint: Palette.recoveryMedium))
                }
            }
        }
        .buttonStyle(.pressable)
        .zoomSource(.vitals(cycle.date))
    }
}

extension ConnectionState {
    /// Google pide volver a entrar: hasta entonces no llega nada.
    var needsReconnecting: Bool { googleStatus == .needsReauth || googleStatus == .revoked }
}

extension VitalKind {
    /// En el orden en que se enseñan.
    static let shown: [VitalKind] = [.hrv, .restingHR, .respiratoryRate, .spo2, .skinTemp]

    var title: String {
        switch self {
        case .hrv: return "VFC"
        case .restingHR: return "FC en reposo"
        case .respiratoryRate: return "Respiración"
        case .spo2: return "SpO₂"
        case .skinTemp: return "Temperatura"
        }
    }

    var unit: String {
        switch self {
        case .hrv: return "ms"
        case .restingHR: return "lpm"
        case .respiratoryRate: return "rpm"
        case .spo2: return "%"
        case .skinTemp: return "°C"
        }
    }

    var digits: Int { self == .hrv || self == .restingHR ? 0 : 1 }

    var key: KeyPath<NightlyVitals, Double?> {
        switch self {
        case .hrv: return \.hrvRmssdAvg
        case .restingHR: return \.restingHR
        case .respiratoryRate: return \.respiratoryRate
        case .spo2: return \.spo2Avg
        case .skinTemp: return \.skinTempC
        }
    }

    /// Su métrica en Tendencias.
    var metric: DayMetric {
        switch self {
        case .hrv: return .hrv
        case .restingHR: return .rhr
        case .respiratoryRate: return .respiratory
        case .spo2: return .spo2
        case .skinTemp: return .skinTemp
        }
    }
}

extension DayMetric {
    /// Lo habitual en ti para una constante de la noche, según el último día que lo sabe. `nil`, si no es una constante.
    @MainActor
    func usualRange(_ model: AppModel, on last: LocalDate) -> ClosedRange<Double>? {
        let known = model.output?.cycles.last { $0.date <= last && $0.health?.vitals.contains { $0.kind.metric == self } == true }
        guard let status = known?.health?.vitals.first(where: { $0.kind.metric == self }), status.rangeHigh > status.rangeLow else { return nil }
        return status.rangeLow...status.rangeHigh
    }
}

extension VitalMeterRow {
    init(kind: VitalKind, cycle: CycleMetrics, surface: Color = Palette.surface) {
        self.init(name: kind.title, value: cycle.vitals?[keyPath: kind.key], unit: kind.unit, digits: kind.digits,
                  status: cycle.health?.vitals.first { $0.kind == kind }, surface: surface)
    }
}

struct StressCard: View {
    let cycle: CycleMetrics
    var opens = false

    var body: some View {
        Card {
            SectionHeader(title: "Estrés", trailing: cycle.stress.average.map { "media \(Format.decimal($0)) · \(Self.level($0))" }, symbol: "waveform.path",
                          tint: Palette.stress, opens: opens)
            if cycle.stress.windows.contains(where: { $0.level != nil }) {
                StressBars(windows: cycle.stress.windows)
            } else {
                Text("Sin datos suficientes en reposo todavía.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    static func level(_ v: Double) -> String { v < 1 ? "bajo" : (v < 2 ? "medio" : "alto") }
}

struct ActivitiesCard: View {
    let activities: [ActivityMetrics]

    var body: some View {
        Card {
            SectionHeader(title: "Actividades")
            ForEach(activities) { a in
                NavigationLink(value: DetailRoute.activity(a.id)) { ActivityRow(activity: a) }.buttonStyle(.pressable)
                if a.id != activities.last?.id { RowDivider() }
            }
        }
    }
}

struct ActivityRow: View {
    let activity: ActivityMetrics

    var body: some View {
        let f = activity.activity
        HStack(spacing: 12) {
            IconBadge(symbol: f.kind.symbolName, color: Palette.strain, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(f.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                Text(details).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                // Sin pulso no se sabe la carga: un 0,0 parecería que no costó nada.
                Text(activity.knownStrain.map { Format.decimal($0) } ?? "—")
                    .metric(17, .semibold).foregroundStyle(Palette.textPrimary)
                SourceBadges(sources: f.sources)
            }
            Chevron()
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var details: String {
        let f = activity.activity
        var parts: [String] = []
        if let d = f.distanceM, d > 0 { parts.append(Format.km(d)) }
        if let p = f.paceSecondsPerKm, f.kind.isRun { parts.append("\(Format.pace(secondsPerKm: p))/km") }
        parts.append(Format.duration(minutes: f.durationMinutes))
        return parts.joined(separator: " · ")
    }
}

/// De qué llega cada dato y cuándo se actualizó, al final de la pantalla.
struct SourcesLine: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        NavigationLink(value: DetailRoute.sources) {
            AdaptiveRow(alignment: .center, spacing: 16) {
                item(.googleHealth, time: model.connection.deviceLastSyncAt ?? model.connection.lastSuccessSyncAt, ok: model.connection.googleStatus == .active,
                     broken: model.connection.needsReconnecting)
                item(.appleHealth, time: model.connection.healthKitLastImportAt, ok: model.settings.healthKitEnabled)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Abre las fuentes de datos")
    }

    private func item(_ source: DataSourceKind, time: Date?, ok: Bool, broken: Bool = false) -> some View {
        HStack(spacing: 5) {
            Image(systemName: source.symbol).symbolEffect(.pulse, isActive: model.isSyncing).accessibilityHidden(true)
            Text(source.label)
            Text(model.settings.demoMode ? "demo" : broken ? "reconectar" : ok ? time.map(clock) ?? "—" : "sin conectar").monospacedDigit()
        }
        .font(.footnote)
        .foregroundStyle(broken && !model.settings.demoMode ? Palette.recoveryLow : Palette.textSecondary)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    /// «7:45», «ayer 23:10» o «21/12»: sin el día, lo de anoche parecería de hoy.
    private func clock(_ time: Date) -> String {
        let hour = time.formatted(.dateTime.hour().minute())
        if Calendar.current.isDateInToday(time) { return hour }
        if Calendar.current.isDateInYesterday(time) { return "ayer \(hour)" }
        return time.formatted(.dateTime.day().month(.defaultDigits))
    }
}
