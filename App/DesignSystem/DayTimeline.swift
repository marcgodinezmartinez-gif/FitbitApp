import SwiftUI
import Charts
import MetricsKit
import Insights

/// Tu día de un vistazo: lo que dormiste, el estrés en reposo, tus entrenos y, si el día sigue, cuándo acostarte.
struct DayTimeline: View {
    let cycle: CycleMetrics
    var bedtime: BedtimePlan? = nil
    var height: CGFloat = 116

    /// Un cuarto de hora: con las ventanas de 5 minutos, las barras no llegarían a un punto de ancho.
    private struct Slot: Identifiable {
        var start: Date
        var level: Double
        var id: Date { start }
    }

    private var slots: [Slot] {
        // Paso a paso: en una sola expresión, el compilador se rinde.
        var levels: [Int: [Double]] = [:]
        for window in cycle.stress.windows {
            if let level = window.level { levels[window.start / 900, default: []].append(level) }
        }
        return levels.keys.sorted().map { key in
            let middle = Date(timeIntervalSince1970: TimeInterval(key * 900 + 450))
            return Slot(start: middle, level: Stats.mean(levels[key] ?? []) ?? 0)
        }
    }

    /// La hora de acostarse, como momento: la de antes de medianoche es de hoy y la de después, de mañana.
    private var bedtimeDate: Date? {
        guard cycle.isOpen, let bedtime else { return nil }
        let minute = ((bedtime.minutes % 1440) + 1440) % 1440
        return cycle.date.adding(days: minute < 12 * 60 ? 1 : 0).start(minute: minute)
    }

    private var range: ClosedRange<Date> {
        let from = cycle.sleepSession?.start ?? cycle.cycle.start
        // Hasta que se cierra el día o, si sigue abierto, hasta un rato después de la hora de acostarse.
        let close = cycle.cycle.end ?? Swift.max(bedtimeDate?.addingTimeInterval(2400) ?? from, Swift.max(AppModel.now, from.addingTimeInterval(18 * 3600)))
        return from...Swift.max(close, from.addingTimeInterval(3600))
    }

    /// Lo que ocupa un entreno en la gráfica: los cortos no se verían.
    private func block(_ a: ActivityMetrics) -> (Date, Date) {
        let start = a.activity.start, minimum = range.upperBound.timeIntervalSince(range.lowerBound) / 32
        return (start, Swift.max(a.activity.end, start.addingTimeInterval(minimum)))
    }

    /// Los entrenos que llevan su carga escrita: si dos caen casi a la vez, solo el más duro.
    private var labelled: Set<ActivityMetrics.ID> {
        let near = range.upperBound.timeIntervalSince(range.lowerBound) * 0.08
        var shown: [ActivityMetrics] = []
        for a in cycle.activities.sorted(by: { $0.strain.strain > $1.strain.strain })
        where a.knownStrain != nil && !shown.contains(where: { abs($0.activity.start.timeIntervalSince(a.activity.start)) < near }) {
            shown.append(a)
        }
        return Set(shown.map(\.id))
    }

    /// Un entreno cerca de la hora de acostarse: la hora sube un piso para no escribirse encima de su carga.
    private var raisesBedtime: Bool {
        guard let date = bedtimeDate else { return false }
        let near = range.upperBound.timeIntervalSince(range.lowerBound) * 0.24
        return cycle.activities.contains { abs(date.timeIntervalSince(block($0).1)) < near || $0.activity.end > date }
    }

    var body: some View {
        let range = range, raised = raisesBedtime
        Chart {
            night
            stress
            workouts
            bed(top: raised ? 0.98 : 0.62)
            RuleMark(y: .value("Altura", 0.0)).foregroundStyle(Palette.separator).lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartYScale(domain: 0...(raised ? 1.2 : 1))
        .chartXScale(domain: range)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: hourTicks([range.lowerBound, range.upperBound])) { _ in
                AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top).foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(height: raised ? height * 1.2 : height)
        // Las etiquetas van pegadas a su sitio del día: más grandes, se pisarían.
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tu día")
        .accessibilityValue(spoken)
    }

    // Cada cosa, por su lado: todas juntas son demasiado para el compilador.

    @ChartContentBuilder private var night: some ChartContent {
        if let s = cycle.sleepSession {
            RectangleMark(xStart: .value("Te dormiste", s.start), xEnd: .value("Te despertaste", s.end), yStart: .value("Altura", 0.0), yEnd: .value("Altura", 0.56))
                .foregroundStyle(LinearGradient(colors: [Palette.sleep.opacity(0.75), Palette.sleep], startPoint: .leading, endPoint: .trailing))
                .cornerRadius(9)
                .annotation(position: .overlay) {
                    Text(Format.duration(minutes: cycle.sleep?.asleepMin ?? s.minutesAsleep)).font(.caption.weight(.bold)).monospacedDigit()
                        .foregroundStyle(Palette.onColor)
                }
        }
    }

    @ChartContentBuilder private var stress: some ChartContent {
        ForEach(slots) { slot in
            let top: Double = 0.05 + 0.51 * slot.level / 3
            let light: Double = slot.level < 1 ? 0.45 : (slot.level < 2 ? 0.75 : 1)
            BarMark(x: .value("Hora", slot.start), yStart: .value("Altura", 0.0), yEnd: .value("Estrés", top), width: .fixed(2.5))
                .foregroundStyle(Palette.stress.opacity(light))
                .cornerRadius(1.25)
        }
    }

    @ChartContentBuilder private var workouts: some ChartContent {
        let labelled = labelled
        ForEach(cycle.activities) { a in
            let block = block(a)
            RectangleMark(xStart: .value("Empieza", block.0), xEnd: .value("Acaba", block.1), yStart: .value("Altura", 0.0), yEnd: .value("Altura", 0.74))
                .foregroundStyle(Palette.strain)
                .cornerRadius(6)
                .annotation(position: .top, spacing: 3) {
                    if labelled.contains(a.id) {
                        Text(Format.decimal(a.strain.strain)).font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(Palette.textPrimary)
                    }
                }
        }
    }

    @ChartContentBuilder private func bed(top: Double) -> some ChartContent {
        if let date = bedtimeDate, let bedtime {
            RuleMark(x: .value("Acuéstate", date), yStart: .value("Altura", 0.0), yEnd: .value("Altura", top))
                .foregroundStyle(Palette.sleep)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 5]))
                .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                    Label(Format.clock(minutes: bedtime.minutes), systemImage: "bed.double.fill").labelStyle(.titleAndIcon)
                        .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.sleep)
                }
        }
    }

    private var spoken: String {
        var parts: [String] = []
        if let s = cycle.sleepSession {
            parts.append("dormiste de \(Format.clock(s.start, utcOffsetSeconds: s.utcOffsetSeconds)) a \(Format.clock(s.end, utcOffsetSeconds: s.utcOffsetSeconds))")
        }
        if let stress = cycle.stress.average { parts.append("estrés medio \(Format.decimal(stress)) de 3") }
        parts += cycle.activities.map { $0.activity.name + ($0.knownStrain.map { ", carga \(Format.decimal($0))" } ?? "") }
        if bedtimeDate != nil, let bedtime { parts.append("acuéstate a las \(Format.clock(minutes: bedtime.minutes))") }
        return parts.joined(separator: "; ")
    }
}
