import SwiftUI
import MetricsKit
import Insights

/// El día en una esfera: la recuperación en el bisel y, dentro, el sueño y la carga, como los contadores de un cronógrafo (doc. 11 §4).
struct DayDial: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let cycle: CycleMetrics

    /// Con letra grande, el sueño y la carga salen fuera de la esfera: dentro no pueden crecer.
    private var isLarge: Bool { typeSize > .xLarge }

    var body: some View {
        let zone = cycle.recovery.zone
        VStack(spacing: Metrics.gap) {
            DialStage(color: Palette.recovery(zone), bottomLeading: bedtime, bottomTrailing: target) {
                GeometryReader { geo in
                    let u = Swift.min(geo.size.width, geo.size.height) / 330
                    ZStack {
                        recovery
                        if !isLarge {
                            sleep(u).offset(x: -61 * u, y: 61 * u)
                            strain(u).offset(x: 61 * u, y: 61 * u)
                        }
                    }
                    .buttonStyle(.plain)
                }
                .aspectRatio(1, contentMode: .fit)
            }
            if isLarge { DaySummaryCards(cycle: cycle) }
        }
    }

    private var recovery: some View {
        let r = cycle.recovery
        return NavigationLink(value: DetailRoute.recovery(cycle.date)) {
            Dial(progress: r.score.map { Double($0) / 100 }, color: Palette.recovery(r.zone), ticks: 200, major: 20, bezel: DialArc.recovery(r.zone)) { u in
                DialCenter(title: "Recuperación", value: r.score.map(Double.init), suffix: "%", unit: u) {
                    HStack(spacing: 5 * u) {
                        if let zone = r.zone {
                            Image(systemName: zone.symbol).font(.system(size: 11 * u, weight: .bold)).foregroundStyle(Palette.recovery(zone))
                            Text(zone.label).foregroundStyle(Palette.recovery(zone))
                            if let yesterday { Text("ayer \(yesterday) %").fontWeight(.medium) }
                        } else {
                            Text(status)
                        }
                    }
                    .monospacedDigit()
                }
                .offset(y: isLarge ? 0 : -58 * u)
            }
            .contentShape(Circle())
        }
        .zoomSource(.recovery(cycle.date))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recuperación")
        .accessibilityValue(spokenRecovery)
        .accessibilityAddTraits(.isButton)
    }

    private func sleep(_ u: CGFloat) -> some View {
        NavigationLink(value: DetailRoute.sleep(cycle.date)) {
            SubDial(name: "Sueño", value: cycle.sleep.map { "\(Int($0.performance.rounded())) %" } ?? "—",
                    note: cycle.sleep.map { Self.short($0.asleepMin) }, progress: cycle.sleep.map { $0.performance / 100 }, color: Palette.sleep, opens: true, unit: u)
        }
        .zoomSource(.sleep(cycle.date))
    }

    private func strain(_ u: CGFloat) -> some View {
        NavigationLink(value: DetailRoute.strain(cycle.date)) {
            SubDial(name: "Carga", value: cycle.shownStrain.map { Format.decimal($0) } ?? "—", note: "de 21",
                    progress: cycle.shownStrain.map { $0 / 21 }, color: Palette.strain, ticks: 63,
                    target: cycle.target.map { ($0.low / 21)...($0.high / 21) }, opens: true, unit: u, delay: 0.25)
        }
        .zoomSource(.strain(cycle.date))
    }

    /// «7 h 15»: en la esfera no cabe el «min».
    static func short(_ minutes: Double) -> String {
        let total = Int(minutes.rounded())
        return total >= 60 && total % 60 > 0 ? "\(total / 60) h \(total % 60)" : Format.duration(minutes: minutes)
    }

    private var yesterday: Int? {
        cycle.isOpen ? model.output?.cycle(on: cycle.date.adding(days: -1))?.recovery.score : nil
    }

    private var status: String {
        switch cycle.recovery.status {
        case .calibrating(let n, let needed): return "\(n) de \(needed) noches"
        default: return cycle.isWaitingForNight(now: AppModel.now) ? "esperando tu noche" : "sin datos de la noche"
        }
    }

    private var spokenRecovery: String {
        guard let score = cycle.recovery.score else { return status }
        return ["\(score) %", cycle.recovery.zone?.label, yesterday.map { "ayer, \($0) %" }].compactMap { $0 }.joined(separator: ", ")
    }

    private var bedtime: DialNote? {
        guard cycle.isOpen, let plan = model.bedtimePlan else { return nil }
        return DialNote(value: Format.clock(minutes: plan.minutes), caption: "a la cama", route: .sleep(cycle.date))
    }

    private var target: DialNote? {
        cycle.target.map { DialNote(value: "\(Format.decimal($0.low))–\(Format.decimal($0.high))", caption: "carga objetivo", route: .strain(cycle.date)) }
    }
}

/// El sueño y la carga en dos tarjetas, para la letra muy grande.
private struct DaySummaryCards: View {
    let cycle: CycleMetrics

    var body: some View {
        VStack(spacing: Metrics.gap) {
            NavigationLink(value: DetailRoute.sleep(cycle.date)) {
                Card(spacing: 8) {
                    SectionHeader(title: "Sueño", symbol: "moon.fill", tint: Palette.sleep, opens: true)
                    Quantity(cycle.sleep.map { "\(Int($0.performance.rounded()))" }, unit: "%")
                    ProgressMeter(progress: (cycle.sleep?.performance ?? 0) / 100, color: Palette.sleep)
                    if let s = cycle.sleep {
                        Text("\(Format.duration(minutes: s.asleepMin)) de \(Format.duration(minutes: s.need.totalMin))").font(.subheadline).foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            NavigationLink(value: DetailRoute.strain(cycle.date)) {
                Card(spacing: 8) {
                    SectionHeader(title: "Carga", symbol: "flame.fill", tint: Palette.strain, opens: true)
                    Quantity(cycle.shownStrain.map { Format.decimal($0) }, unit: "de 21")
                    ProgressMeter(progress: (cycle.shownStrain ?? 0) / 21, color: Palette.strain, target: cycle.target.map { ($0.low / 21)...($0.high / 21) })
                }
            }
        }
        .buttonStyle(.pressable)
    }
}
