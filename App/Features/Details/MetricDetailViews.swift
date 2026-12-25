import SwiftUI
import Charts
import MetricsKit
import Insights

/// Serie diaria de los últimos `days` ciclos hasta `date`.
@MainActor
func series(_ model: AppModel, until date: LocalDate, days: Int, _ value: (CycleMetrics) -> Double?) -> [DayPoint] {
    guard let output = model.output else { return [] }
    // Más allá de la ventana del motor, los ciclos guardados del historial completo.
    var cycles = output.cycles
    if let first = cycles.first?.date, days > date.days(since: first) {
        cycles = model.historyCycles.filter { $0.date < first } + cycles
    }
    return cycles.filter { $0.date <= date && date.days(since: $0.date) < days }.compactMap { c in
        value(c).map { DayPoint(date: c.date.start(), value: $0) }
    }
}

// MARK: - Recuperación

struct RecoveryDetailView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            if let cycle = model.output?.cycle(on: date) {
                let r = cycle.recovery
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    DialStage(color: Palette.recovery(r.zone), bottomLeading: note(average, "media de 7 días"), bottomTrailing: note(previous, cycle.isOpen ? "ayer" : "el día antes")) {
                        Dial(progress: r.score.map { Double($0) / 100 }, color: Palette.recovery(r.zone), bezel: DialArc.recovery(r.zone)) { u in
                            DialCenter(title: "Recuperación", value: r.score.map(Double.init), suffix: "%", unit: u, size: 104) {
                                if let zone = r.zone {
                                    Label(zone.label, systemImage: zone.symbol).foregroundStyle(Palette.recovery(zone))
                                } else {
                                    Text("sin dato")
                                }
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    summary(r, cycle)
                    if !r.components.isEmpty {
                        Card(spacing: 16) {
                            SectionHeader(title: r.score.map { "Qué explica tu \($0) %" } ?? "Qué la explica", trailing: "7 noches")
                            MeasureGrid(columns: 2) {
                                ForEach(r.components) { ComponentMeasure(component: $0, cycle: cycle) }
                            }
                            if cycle.health?.vitals.isEmpty == false { BandLegend() }
                        }
                    }
                    Card {
                        SectionHeader(title: "Últimos 30 días")
                        DayBars(points: series(model, until: date, days: 30) { $0.recovery.score.map(Double.init) },
                                color: { Palette.recovery(score: Int($0.rounded())) }, yDomain: 0...100, unit: "%", yTicks: [34, 67, 100])
                    }
                    Text("Compara tu VFC, tu FC en reposo, tu sueño y otros vitales de la noche con \(r.baselineNights > 0 ? "tus \(r.baselineNights) noches" : "tus noches") de referencia. No es una medida médica.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4).padding(.top, 4)
                }
                .padding(.horizontal, Metrics.page).padding(.bottom, 24)
            } else {
                ContentUnavailableView("Sin datos de este día", systemImage: "moon.zzz")
            }
        }
        .screenBackground()
        .detailTitle("Recuperación", date: date)
    }

    @ViewBuilder
    private func summary(_ r: RecoveryResult, _ cycle: CycleMetrics) -> some View {
        Card(spacing: 12) {
            if let reason = TodayRecommendation.reason(for: cycle) {
                Text(reason + ".").font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            } else {
                Text(statusText(r)).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            }
            ConfidenceBadge(confidence: r.confidence)
            if let t = cycle.target {
                RowDivider()
                NavigationLink(value: DetailRoute.strain(date)) {
                    HStack(spacing: 10) {
                        Image(systemName: "target").foregroundStyle(Palette.strain).accessibilityHidden(true)
                        Text("Carga objetivo de \(cycle.isOpen ? "hoy" : "ese día")").foregroundStyle(Palette.textSecondary)
                        Spacer(minLength: 8)
                        Text("\(Format.decimal(t.low))–\(Format.decimal(t.high))").metric(17, .semibold)
                        Chevron()
                    }
                    .font(.subheadline)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pressable)
            }
        }
    }

    private var previous: Int? { model.output?.cycle(on: date.adding(days: -1))?.recovery.score }

    private var average: Int? {
        let scores = (model.output?.cycles ?? []).filter { $0.date <= date && date.days(since: $0.date) < 7 }.compactMap(\.recovery.score)
        return scores.count < 3 ? nil : Int((Double(scores.reduce(0, +)) / Double(scores.count)).rounded())
    }

    private func note(_ score: Int?, _ caption: String) -> DialNote? { score.map { DialNote(value: "\($0) %", caption: caption) } }

    private func statusText(_ r: RecoveryResult) -> String {
        switch r.status {
        case .ok:
            return r.components.allSatisfy { abs($0.z) < 0.5 } ? "Todo, en lo habitual en ti." : "Nada se aparta mucho de lo habitual en ti."
        case .calibrating(let n, let needed): return "Calibrando: \(n) de \(needed) noches."
        case .insufficient(let reason): return "Sin datos suficientes: \(reason)."
        }
    }
}

/// Lo que aporta cada constante a la recuperación: su cifra, las últimas noches sobre tu rango y si suma o resta.
struct ComponentMeasure: View {
    let component: RecoveryComponent
    let cycle: CycleMetrics
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                Text(name).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Image(systemName: effect.symbol).font(.caption.weight(.heavy)).foregroundStyle(effect.color)
                Text(effect.name).font(.caption.weight(.medium)).foregroundStyle(Palette.textSecondary)
            }
            if let vital {
                Quantity(cycle.vitals?[keyPath: vital.key].map { Format.decimal($0, digits: vital.digits) }, unit: vital.unit, size: 26, weight: .semibold)
                amount
                let status = cycle.health?.vitals.first { $0.kind == vital }
                BandSparkline(values: nights { $0.vitals?[keyPath: vital.key] }, band: status.map { $0.rangeLow...$0.rangeHigh }, isOut: status?.outOfRange == true, digits: vital.digits)
                    .frame(height: 50)
            } else {
                Quantity(minutes: cycle.sleep?.asleepMin, size: 26, weight: .semibold)
                amount
                Sparkline(values: nights { $0.sleep?.asleepMin }, color: Palette.sleep, bars: true).frame(height: 44).padding(.top, 6)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("\(effect.name). \(TodayRecommendation.explain(component, health: cycle.health, isPast: !cycle.isOpen))")
    }

    /// Cuánto se aparta de lo tuyo: «12 % bajo tu media».
    @ViewBuilder private var amount: some View {
        if let text = TodayRecommendation.amount(component, night: cycle.vitals?.hrvRmssdAvg, health: cycle.health) {
            Text(text).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func nights(_ value: (CycleMetrics) -> Double?) -> [Double?] {
        (0..<7).reversed().map { back in model.output?.cycle(on: cycle.date.adding(days: -back)).flatMap(value) }
    }

    private var vital: VitalKind? {
        switch component.kind {
        case .hrv: return .hrv
        case .restingHR: return .restingHR
        case .respiratoryRate: return .respiratoryRate
        case .skinTemp: return .skinTemp
        case .spo2: return .spo2
        case .sleep: return nil
        }
    }

    private var name: String { vital?.title ?? "Sueño" }

    /// Menos de media desviación no cambia nada que se note.
    private var effect: (name: String, symbol: String, color: Color) {
        if abs(component.z) < 0.5 { return ("casi igual", "equal", Palette.textSecondary) }
        return component.contribution > 0 ? ("suma", "plus", Palette.recoveryHigh) : ("resta", "minus", Palette.recoveryLow)
    }
}

/// Qué es la banda gris de las gráficas pequeñas.
struct BandLegend: View {
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(Palette.track).frame(width: 16, height: 10)
                .overlay(alignment: .top) { Palette.band.frame(height: 1) }.overlay(alignment: .bottom) { Palette.band.frame(height: 1) }
            Text("Tu rango habitual")
        }
        .font(.caption).foregroundStyle(Palette.textSecondary)
        .accessibilityHidden(true)
    }
}

extension View {
    /// El título de una pantalla de detalle, con el día del que habla debajo.
    func detailTitle(_ title: String, date: LocalDate) -> some View {
        navigationTitle(title)
            .navigationSubtitle("\(Format.weekdayName(date)) \(date.day) \(Format.monthName(date.month).prefix(3))")
            .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Sueño

struct SleepDetailView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            content
                .task {
                    guard AppModel.screenshotScreen == "alarm" else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo("planner", anchor: .top)
                }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if let cycle = model.output?.cycle(on: date), let s = cycle.sleep {
                    if let session = cycle.sleepSession { hero(session, s) }
                    if let session = cycle.sleepSession, session.hasStages { SleepStagesCard(session: session, sleep: s) }
                    quality(s, cycle)
                    SleepNeedCard(sleep: s)
                } else {
                    ContentUnavailableView("Sin sueño registrado", systemImage: "moon.zzz",
                                           description: Text(model.output?.cycle(on: date)?.isOpen == false
                                                             ? "No llevabas la pulsera esa noche o no llegó a sincronizarse."
                                                             : "No llevabas la pulsera esta noche o aún no se ha sincronizado."))
                }
                SleepPlannerCard()
                    .id("planner")
                SmartAlarmCard()
                lastNights
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 24)
        }
        .screenBackground()
        .detailTitle("Sueño", date: date)
    }

    /// Las dos últimas semanas: lo que dormiste, lo que necesitabas y cómo te levantaste.
    private var lastNights: some View {
        let zones = (model.output?.cycles ?? []).filter { $0.sleep != nil }.compactMap { c in c.recovery.zone.map { (c.date.start(), $0) } }
        return Card {
            SectionHeader(title: "Últimas 14 noches")
            DayBars(points: series(model, until: date, days: 14) { $0.sleep.map { $0.asleepMin / 60 } }, color: { _ in Palette.sleep },
                    goals: series(model, until: date, days: 14) { $0.sleep.map { $0.need.totalMin / 60 } }, height: 170,
                    format: { Format.duration(minutes: $0 * 60) }, yTicks: [4, 8], zones: Dictionary(zones) { first, _ in first })
            AdaptiveRow(alignment: .center, spacing: 14) {
                HStack(spacing: 5) {
                    Capsule().fill(Palette.textPrimary.opacity(0.55)).frame(width: 14, height: 2)
                    Text("Necesitabas")
                }
                HStack(spacing: 4) {
                    ForEach([RecoveryZone.high, .medium, .low], id: \.self) { zone in
                        Image(systemName: zone.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.recovery(zone)).accessibilityHidden(true)
                    }
                    Text("Recuperación al despertar").padding(.leading, 2)
                }
            }
            .font(.caption).foregroundStyle(Palette.textSecondary)
        }
    }

    private func hero(_ session: SleepSession, _ s: SleepResult) -> some View {
        let missing = s.need.totalMin - s.asleepMin
        return DialStage(color: Palette.sleep,
                         topLeading: DialNote(value: Format.clock(session.start, utcOffsetSeconds: session.utcOffsetSeconds), caption: "te acostaste"),
                         topTrailing: DialNote(value: "\(Int(s.performance.rounded())) %", caption: "rendimiento"),
                         bottomLeading: DialNote(value: Format.clock(session.end, utcOffsetSeconds: session.utcOffsetSeconds), caption: "te despertaste"),
                         bottomTrailing: missing >= 5 ? DialNote(value: DayDial.short(missing), caption: "te faltaron") : DialNote(value: band(s.band), caption: "sueño")) {
            SleepDial(session: session, sleep: s)
        }
    }

    private func quality(_ s: SleepResult, _ cycle: CycleMetrics) -> some View {
        Card(spacing: 16) {
            SectionHeader(title: "Qué explica tu \(Int(s.performance.rounded())) %", trailing: band(s.band))
            MeasureGrid {
                percent("Suficiencia", s.sufficiency, "de lo que necesitabas")
                percent("Eficiencia", s.efficiency, "del rato en la cama")
                percent("Constancia", s.consistency, "en tus horarios")
                compared("En dormirte", s.latencyMin, unit: "min") { $0.latencyMin }
                compared("Despertares", Double(s.awakenings)) { Double($0.awakenings) }
                compared("Deuda", s.debtMin, format: { $0 >= 1 ? DayDial.short($0) : "Nada" }) { $0.debtMin }
            }
            if !cycle.naps.isEmpty { DataRow(name: "Siestas", value: "\(cycle.naps.count)") }
        }
    }

    /// Lo que no tiene un tope, frente a lo habitual en ti: del 20 % al 80 % de tus últimas 30 noches.
    private func compared(_ name: String, _ value: Double?, unit: String? = nil, format: @escaping (Double) -> String = { "\(Int($0.rounded()))" },
                          _ of: @escaping (SleepResult) -> Double?) -> some View {
        let past = series(model, until: date.adding(days: -1), days: 30) { $0.sleep.flatMap(of) }.map(\.value)
        let usual = past.count < 10 ? nil : Stats.percentile(past, 20).flatMap { low in Stats.percentile(past, 80).map { low...Swift.max(low, $0) } }
        let from = usual.map { format($0.lowerBound) }, to = usual.map { format($0.upperBound) }
        return Measure(name: name, value: value.map(format), unit: unit,
                       note: from.flatMap { from in to.map { from == $0 ? "sueles \(from)" : "sueles \(from)\u{2060}–\u{2060}\($0)" } }) {
            if let value, let usual { RangeMeter(value: value, band: usual.lowerBound...(usual.upperBound + 0.5)) }
        }
    }

    private func percent(_ name: String, _ value: Double?, _ note: String) -> some View {
        Measure(name: name, value: value.map { "\(Int($0.rounded()))" }, unit: "%", note: note) { TickMeter(progress: (value ?? 0) / 100) }
    }

    private func band(_ b: SleepBand) -> String {
        switch b {
        case .optimal: return "Óptimo"
        case .sufficient: return "Suficiente"
        case .poor: return "Bajo"
        }
    }
}

/// Las fases de la noche: cuándo fue cada una y cuánto sumó.
struct SleepStagesCard: View {
    let session: SleepSession
    let sleep: SleepResult

    var body: some View {
        let parts: [(kind: SleepStageKind, minutes: Double)] = [(.deep, sleep.deepMin), (.rem, sleep.remMin), (.light, sleep.lightMin), (.wake, sleep.wasoMin)]
        let total = Swift.max(1, parts.reduce(0) { $0 + $1.minutes })
        Card(spacing: 16) {
            SectionHeader(title: "Fases", trailing: "reparador \(DayDial.short(sleep.restorativeMin)) · \(Format.percent(sleep.restorativePct))")
            Hypnogram(stages: session.stages)
            ShareBar(values: parts.map(\.minutes), colors: parts.map { Hypnogram.color($0.kind) })
            MeasureGrid(columns: 4) {
                ForEach(parts, id: \.kind) { part in
                    ShareLegendItem(name: Hypnogram.name(part.kind), value: DayDial.short(part.minutes),
                                    share: "\(Int((part.minutes / total * 100).rounded())) %", color: Hypnogram.color(part.kind))
                }
            }
        }
    }
}

/// Cuánto necesitabas dormir y de qué sale: la base, la carga del día anterior y la deuda.
struct SleepNeedCard: View {
    let sleep: SleepResult

    var body: some View {
        let need = sleep.need
        let parts: [(name: String, minutes: Double, color: Color)] = [
            ("Base", need.baseMin, Palette.sleep.opacity(0.45)), ("Por la carga", need.strainAdjMin, Palette.strain), ("Por la deuda", need.debtAdjMin, Palette.sleep),
        ]
        let asked = parts.reduce(0) { $0 + Swift.max(0, $1.minutes) }
        // Lo que ya dormiste de siesta cubre su parte.
        let nap = Swift.max(0, need.napCreditMin), asleep = Format.duration(minutes: sleep.asleepMin)
        // Las dos barras, con la misma escala: la más larga de las dos ocupa todo el ancho.
        let full = Swift.max(asked, sleep.asleepMin + nap, 1)
        Card(spacing: 14) {
            SectionHeader(title: "Necesitabas \(Format.duration(minutes: need.totalMin))")
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { geo in
                    ShareBar(values: parts.map { Swift.max(0, $0.minutes) }, colors: parts.map(\.color), height: 14)
                        .frame(width: geo.size.width * CGFloat(asked / full))
                }
                .frame(height: 14)
                GeometryReader { geo in
                    HStack(spacing: 2) {
                        Capsule().fill(Palette.textPrimary).frame(width: geo.size.width * CGFloat(sleep.asleepMin / full), height: 4)
                        if nap > 0 {
                            Capsule().fill(Palette.textPrimary.opacity(0.45)).frame(width: Swift.max(0, geo.size.width * CGFloat(nap / full) - 2), height: 4)
                        }
                    }
                }
                .frame(height: 4)
                Text(nap > 0 ? "Dormiste \(asleep), y tu siesta cuenta \(Format.duration(minutes: nap))" : "Dormiste \(asleep)").font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            MeasureGrid {
                ForEach(parts, id: \.name) { part in
                    ShareLegendItem(name: part.name, value: part.name == "Base" ? DayDial.short(part.minutes) : signed(part.minutes), color: part.color)
                }
            }
            if need.napCreditMin > 0 { DataRow(name: "Siestas", value: signed(-need.napCreditMin)) }
            SleepBaseProposalView()
            RowDivider()
            NavigationLink { ProfileEditor() } label: { CardLinkLabel(title: "¿La base no es la tuya?") }.buttonStyle(.pressable)
        }
    }

    private func signed(_ m: Double) -> String { (m >= 0 ? "+" : "−") + Format.duration(minutes: abs(m)) }
}

/// Planificador de sueño: hora recomendada para acostarse según el objetivo (doc. 11 §5).
struct SleepPlannerCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Esta noche", symbol: "bed.double.fill", tint: Palette.sleep)
            Picker("Objetivo", selection: Binding(get: { model.settings.plannerGoal }, set: { v in
                model.updateSettingsEverywhere { $0.plannerGoal = v }
            })) {
                ForEach(SleepCalculator.PlannerGoal.allCases, id: \.rawValue) { g in
                    Text(g.label).tag(g.rawValue)
                }
            }
            .pickerStyle(.segmented)
            if let plan = model.bedtimePlan {
                AdaptiveRow(alignment: .top) {
                    time("Acuéstate a las", plan.minutes, .leading)
                    Spacer(minLength: 8)
                    time("para despertarte a las", model.displayProfile.usualWakeMinutes, .trailing)
                }
                NightBars(last: model.output?.current?.sleepSession, bedtime: plan.minutes, wake: model.displayProfile.usualWakeMinutes)
                Text(detail(plan)).font(.footnote).foregroundStyle(Palette.textSecondary)
            } else {
                Text(model.isWaitingForNight ? "Se calcula cuando llegue tu noche." : "Hace falta al menos una noche para calcularlo.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            RowDivider()
            Toggle("Avisarme 30 min antes", isOn: Binding(get: { model.settings.bedtimeReminder }, set: { v in
                model.updateSettingsEverywhere { $0.bedtimeReminder = v }
            }))
            .font(.subheadline)
            .switchTint()
        }
    }

    private func time(_ caption: String, _ minutes: Int, _ side: HorizontalAlignment) -> some View {
        VStack(alignment: side, spacing: 0) {
            Text(caption).font(.footnote).foregroundStyle(Palette.textSecondary)
            Text(Format.clock(minutes: minutes)).metric(40, .semibold).contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }

    private func detail(_ plan: BedtimePlan) -> String {
        let need = Format.duration(minutes: plan.need.totalMin)
        return plan.goal == .peak ? "Dormirías las \(need) que necesitas." : "Dormirías \(Format.duration(minutes: plan.sleepMin)) de las \(need) que necesitas."
    }
}

/// La última noche y la de hoy, una encima de otra y en la misma escala de horas.
private struct NightBars: View {
    let last: SleepSession?
    let bedtime: Int
    let wake: Int

    /// Minutos desde el mediodía: una noche no se parte a las doce.
    private static func sinceNoon(_ minutes: Int) -> Double { Double(((minutes - 720) % 1440 + 1440) % 1440) }

    private var rows: [(name: String, from: Double, to: Double, color: Color)] {
        var out: [(name: String, from: Double, to: Double, color: Color)] = []
        if let last {
            let start = Self.sinceNoon((Int(last.start.timeIntervalSince1970) + last.utcOffsetSeconds) / 60 % 1440)
            out.append(("Anoche", start, start + last.end.timeIntervalSince(last.start) / 60, Palette.sleep.opacity(0.4)))
        }
        let from = Self.sinceNoon(bedtime), to = Self.sinceNoon(wake)
        out.append(("Hoy", from, to > from ? to : to + 1440, Palette.sleep))
        return out
    }

    var body: some View {
        let rows = rows
        let low = ((rows.map(\.from).min() ?? 0) / 60).rounded(.down) * 60, high = ((rows.map(\.to).max() ?? 60) / 60).rounded(.up) * 60
        let hours = Swift.max(1, Int((high - low) / 60)), every = hours > 8 ? 2 : 1
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows, id: \.name) { row in
                HStack(spacing: 8) {
                    Text(row.name).font(.caption).foregroundStyle(Palette.textSecondary).frame(width: 46, alignment: .leading)
                    GeometryReader { geo in
                        let unit = geo.size.width / CGFloat(high - low)
                        Capsule().fill(Palette.track.opacity(0.6)).frame(height: 12)
                        Capsule().fill(row.color).frame(width: Swift.max(12, CGFloat(row.to - row.from) * unit), height: 12)
                            .offset(x: CGFloat(row.from - low) * unit)
                    }
                    .frame(height: 12)
                }
            }
            HStack(spacing: 8) {
                Color.clear.frame(width: 46, height: 1)
                GeometryReader { geo in
                    ForEach(Array(stride(from: every, to: hours, by: every)), id: \.self) { i in
                        Text("\((Int(low / 60) + i + 12) % 24):00").font(.caption2).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize()
                            .position(x: geo.size.width * CGFloat(i) / CGFloat(hours), y: 7)
                    }
                }
                .frame(height: 14)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        .accessibilityHidden(true)
    }
}

// MARK: - Carga

struct StrainDetailView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model
    /// `nil` hasta que se lee.
    @State private var heartRate: [HeartRateChart.Sample]?

    var body: some View {
        ScrollView {
            if let output = model.output, let cycle = output.cycle(on: date) {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    hero(cycle)
                    if cycle.shownStrain == nil {
                        Callout(symbol: "questionmark", title: "No se sabe la carga", message: DayAnalyzer.unknownLoad(cycle))
                    } else if cycle.strain.confidence != .high {
                        ConfidenceBadge(confidence: cycle.strain.confidence).padding(.horizontal, 4)
                    }
                    if !cycle.activities.isEmpty { ActivitiesCard(activities: cycle.activities) }
                    Card(spacing: 16) {
                        SectionHeader(title: "Tiempo en cada zona")
                        ZoneRows(minutes: cycle.strain.zoneMinutes, zones: cycle.zones)
                    }
                    Card {
                        SectionHeader(title: "Frecuencia cardiaca")
                        if heartRate?.isEmpty == true {
                            Text(cycle.isOpen ? "Aún no ha llegado nada de hoy." : "La pulsera no envió nada de este día.").font(.subheadline)
                                .foregroundStyle(Palette.textSecondary)
                        } else {
                            HeartRateChart(samples: heartRate ?? [], zones: cycle.zones)
                        }
                    }
                    if cycle.isOpen, let acute = output.acuteLoad { balance(acute, output.chronicLoad.flatMap { $0 > 0 ? $0 : nil }) }
                    Card {
                        SectionHeader(title: "Últimos 30 días")
                        DayBars(points: series(model, until: date, days: 30) { $0.shownStrain }, color: { _ in Palette.strain }, yDomain: 0...21,
                                format: { Format.decimal($0) }, yTicks: [7, 14, 21])
                    }
                }
                .padding(.horizontal, Metrics.page).padding(.bottom, 24)
                .task(id: model.dataVersion) { heartRate = dayHR(cycle) }
            } else {
                ContentUnavailableView("Sin datos de este día", systemImage: "figure.run")
            }
        }
        .screenBackground()
        .detailTitle("Carga", date: date)
    }

    private func hero(_ cycle: CycleMetrics) -> some View {
        let strain = cycle.shownStrain
        let bezel = cycle.target.map { [DialArc(range: ($0.low / 21)...($0.high / 21), color: Palette.strain)] } ?? []
        let active = cycle.strain.zoneMinutes.dropFirst(2).reduce(0, +)
        return DialStage(color: Palette.strain,
                         bottomLeading: cycle.target.map { DialNote(value: "\(Format.decimal($0.low))–\(Format.decimal($0.high))", caption: "objetivo") },
                         bottomTrailing: strain == nil ? nil : DialNote(value: Format.duration(minutes: Double(active)), caption: "en Z2 o más")) {
            Dial(progress: strain.map { $0 / 21 }, color: Palette.strain, ticks: 147, major: 21, bezel: bezel) { u in
                DialCenter(title: "Carga", value: strain, format: { Format.decimal($0) }, unit: u, size: 98) {
                    Text(cycle.targetStatus.map { targetText($0, isOpen: cycle.isOpen) } ?? "de 21")
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// La carga de la última semana frente a la de las cuatro últimas: subir muy deprisa es lo que más lesiona.
    private func balance(_ acute: Double, _ chronic: Double?) -> some View {
        let change = chronic.map { Int(((acute / $0 - 1) * 100).rounded()) }
        return Card(spacing: 14) {
            SectionHeader(title: "Tu ritmo de carga")
            Text(change.map { $0 == 0 ? "Esta semana cargas lo mismo que las últimas cuatro." : "Esta semana cargas un \(Format.percent(Double(abs($0)))) \($0 > 0 ? "más" : "menos") que en las últimas cuatro." }
                 ?? "Con cuatro semanas de datos se sabe si vas más deprisa de lo que sueles.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            MeasureGrid(columns: 2) {
                let top = Swift.max(acute, chronic ?? acute, 1) * 1.1
                Measure(name: "Última semana", value: Format.decimal(acute, digits: 0), note: "puntos al día") { TickMeter(progress: acute / top, color: Palette.strain) }
                Measure(name: "Cuatro semanas", value: chronic.map { Format.decimal($0, digits: 0) }, note: "puntos al día") {
                    TickMeter(progress: (chronic ?? 0) / top, color: Palette.strain)
                }
            }
        }
    }

    private func dayHR(_ cycle: CycleMetrics) -> [HeartRateChart.Sample] {
        let minutes = model.heartRate(of: cycle)
        // Se reduce a una muestra cada 5 minutos para que el gráfico vaya fluido.
        return stride(from: 0, to: minutes.count, by: 5).map { i in
            let m = minutes[i]
            return HeartRateChart.Sample(time: Date(timeIntervalSince1970: TimeInterval(m.minute)), bpm: m.bpm, source: m.source)
        }
    }

    private func targetText(_ s: TargetBand.Status, isOpen: Bool) -> String {
        switch s {
        case .below: return isOpen ? "aún bajo tu objetivo" : "bajo tu objetivo"
        case .within: return "en tu objetivo"
        case .above: return "sobre tu objetivo"
        }
    }
}

// MARK: - Salud

/// Estrés, VO₂ máx. y edad fisiológica: lo que no cabe en la noche ni en la carga.
struct HealthDetailView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollViewReader { proxy in
            content
                .task {
                    guard AppModel.screenshotScreen == "vo2" else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo("vo2", anchor: .top)
                }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                let cycle = model.output?.cycle(on: date)
                if let cycle {
                    if cycle.health?.combinedAlert == true {
                        Callout(symbol: "exclamationmark.triangle.fill", title: "Varias constantes, fuera de tu rango",
                                message: HealthMonitor.alertMessage(isPast: !cycle.isOpen), tint: Palette.recoveryMedium)
                    }
                    StressDetailCard(cycle: cycle)
                }
                if let age = model.output?.physioAge { PhysioAgeCard(age: age, real: model.displayProfile.age(on: date)) }
                VO2MaxCard()
                    .id("vo2")
                if let cycle { VitalsCard(cycle: cycle) }
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 24)
        }
        .screenBackground()
        .detailTitle("Estrés y edad fisiológica", date: date)
    }
}

/// El estrés del día: cómo fue por horas y cuánto rato pasaste en cada nivel.
struct StressDetailCard: View {
    let cycle: CycleMetrics

    var body: some View {
        let stress = cycle.stress
        Card(spacing: 14) {
            SectionHeader(title: "Estrés", trailing: "en reposo, de 0 a 3")
            if let average = stress.average, stress.windows.contains(where: { $0.level != nil }) {
                BigNumber(value: Format.decimal(average), caption: "de media: nivel \(StressCard.level(average))")
                StressBars(windows: stress.windows, height: 110)
                let parts: [(name: String, minutes: Int, color: Color)] = [
                    ("Bajo", stress.minutesLow, Palette.stress.opacity(0.35)), ("Medio", stress.minutesMedium, Palette.stress.opacity(0.65)), ("Alto", stress.minutesHigh, Palette.stress),
                ]
                ShareBar(values: parts.map { Double($0.minutes) }, colors: parts.map(\.color))
                MeasureGrid {
                    ForEach(parts, id: \.name) { ShareLegendItem(name: $0.name, value: Format.duration(minutes: Double($0.minutes)), color: $0.color) }
                }
            } else {
                Text("Sin datos suficientes en reposo todavía.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
    }
}

/// La edad fisiológica frente a la tuya, y lo que la sube o la baja.
struct PhysioAgeCard: View {
    let age: PhysioAgeResult
    var real: Double?

    var body: some View {
        let younger = real.map { age.estimate <= $0 }
        let color = younger == false ? Palette.recoveryMedium : Palette.recoveryHigh
        Card(spacing: 14) {
            SectionHeader(title: "Edad fisiológica", trailing: age.calibrated ? nil : "estimación preliminar")
            BigNumber(value: Format.decimal(age.estimate), unit: "años", caption: comparison)
            let lows = [age.bandLow, real ?? age.bandLow], highs = [age.bandHigh, real ?? age.bandHigh]
            ScaleMeter(value: age.estimate, domain: ((lows.min() ?? 0) - 3)...((highs.max() ?? 0) + 3), band: age.bandLow...age.bandHigh,
                       mark: real.map { ($0, "tu edad, \(Int($0))") }, color: color)
            let top = Swift.max(1, age.factors.map { abs($0.deltaYears) }.max() ?? 1)
            ForEach(age.factors) { f in
                RowDivider()
                VStack(alignment: .leading, spacing: 6) {
                    AdaptiveRow {
                        Text(f.label)
                        Text(f.value).foregroundStyle(Palette.textSecondary)
                        Spacer(minLength: 8)
                        // Lo que no suma ni resta no es ni bueno ni malo.
                        Text(changes(f) ? "\(Format.signed(f.deltaYears, digits: 1)) años" : "ni suma ni resta").fontWeight(changes(f) ? .semibold : .regular)
                            .monospacedDigit().foregroundStyle(changes(f) ? Palette.textPrimary : Palette.textSecondary)
                    }
                    .font(.subheadline)
                    if changes(f) { DivergingBar(share: f.deltaYears / top, color: f.deltaYears < 0 ? Palette.recoveryHigh : Palette.recoveryMedium) }
                }
                .accessibilityElement(children: .combine)
            }
            if age.omittedFitness {
                Label("Sin VO₂ máx. no se cuenta la forma cardiorrespiratoria. Completa tu cintura y el cuestionario de actividad en Perfil › Tus datos para estimarla.",
                      systemImage: "exclamationmark.circle.fill")
                    .font(.footnote).labelStyle(TintedIconLabel(tint: Palette.recoveryMedium))
            }
            Text("Es una estimación de bienestar a partir de tus hábitos y vitales, no una medida médica.").font(.footnote).foregroundStyle(Palette.textSecondary)
        }
    }

    private func changes(_ f: PhysioAgeFactor) -> Bool { abs(f.deltaYears) >= 0.05 }

    private var comparison: String {
        let range = "entre \(Format.decimal(age.bandLow)) y \(Format.decimal(age.bandHigh))"
        guard let real else { return range }
        let gap = age.estimate - real
        if abs(gap) < 0.5 { return "como tu edad, \(range)" }
        return "\(Format.decimal(abs(gap))) \(gap < 0 ? "menos" : "más") que tu edad, \(range)"
    }
}

/// VO₂ máx.: el del Apple Watch o el de Google y, si no hay ninguno, la estimación sin ejercicio del modelo HUNT (ALG-EDA-02).
struct VO2MaxCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "VO₂ máx.", trailing: sourceText)
            if let value {
                BigNumber(value: Format.decimal(value), unit: "ml/kg/min",
                          caption: "Forma física de \(Int(PhysioAgeCalculator.fitnessAge(vo2max: value, sex: model.displayProfile.sex).rounded())) años")
                    .accessibilityElement(children: .combine)
                    .accessibilityHint("Lo normal a tu edad, \(Format.decimal(reference))")
                ScaleMeter(value: value, domain: Swift.min(20, value - 5)...Swift.max(65, value + 5), mark: (reference, "lo normal a tu edad, \(Format.decimal(reference))"),
                           color: value >= reference ? Palette.recoveryHigh : Palette.recoveryMedium)
                if model.output?.estimatedVO2 != nil {
                    Text("Estimado sin ejercicio, con tu edad, sexo, cintura, FC en reposo y actividad (estudio HUNT): puede desviarse varios ml/kg/min de una prueba de esfuerzo. Si corres al aire libre con el Apple Watch, se usará su medida.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            } else {
                let missing = NonExerciseVO2.missingInputs(profile: model.displayProfile)
                Text(missing.isEmpty
                     ? "Aún no hay VO₂ máx.: hace falta tu FC en reposo de las últimas noches."
                     : "No hay VO₂ máx. del Apple Watch ni de Google. Para estimarlo sin ejercicio falta: \(missing.joined(separator: ", ")).")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    /// La estimación solo existe si no hay VO₂ medido en 180 días; entonces manda ella (igual que en la edad fisiológica).
    private var value: Double? { model.output?.estimatedVO2 ?? model.output?.primaryVO2?.value }

    private var reference: Double {
        let age = model.displayProfile.age(on: model.output?.current?.date ?? LocalDate(Date(), timeZone: .current)) ?? 35
        return PhysioAgeCalculator.referenceVO2(age: age, sex: model.displayProfile.sex)
    }

    private var sourceText: String? {
        if model.output?.estimatedVO2 != nil { return "estimado" }
        return model.output?.primaryVO2?.source.label
    }
}
