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
        Dictionary(grouping: cycle.stress.windows.filter { $0.level != nil }) { $0.start / 900 }
            .map { key, windows in Slot(start: Date(timeIntervalSince1970: TimeInterval(key * 900 + 450)), level: Stats.mean(windows.compactMap(\.level)) ?? 0) }
            .sorted { $0.start < $1.start }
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

    var body: some View {
        let range = range
        Chart {
            if let s = cycle.sleepSession {
                RectangleMark(xStart: .value("Te dormiste", s.start), xEnd: .value("Te despertaste", s.end), yStart: .value("", 0.0), yEnd: .value("", 0.56))
                    .foregroundStyle(LinearGradient(colors: [Palette.sleep.opacity(0.75), Palette.sleep], startPoint: .leading, endPoint: .trailing))
                    .cornerRadius(9)
                    .annotation(position: .overlay) {
                        Text(Format.duration(minutes: cycle.sleep?.asleepMin ?? s.minutesAsleep)).font(.caption.weight(.bold)).monospacedDigit()
                            .foregroundStyle(Palette.onColor)
                    }
            }
            ForEach(slots) { slot in
                BarMark(x: .value("Hora", slot.start), yStart: .value("", 0.0), yEnd: .value("Estrés", 0.05 + 0.51 * slot.level / 3), width: .fixed(2.5))
                    .foregroundStyle(Palette.stress.opacity(slot.level < 1 ? 0.45 : (slot.level < 2 ? 0.75 : 1)))
                    .cornerRadius(1.25)
            }
            ForEach(cycle.activities) { a in
                let (start, end) = block(a)
                RectangleMark(xStart: .value("Empieza", start), xEnd: .value("Acaba", end), yStart: .value("", 0.0), yEnd: .value("", 0.74))
                    .foregroundStyle(Palette.strain)
                    .cornerRadius(6)
                    .annotation(position: .top, spacing: 3) {
                        Text(Format.decimal(a.strain.strain)).font(.caption.weight(.bold)).monospacedDigit().foregroundStyle(Palette.textPrimary)
                    }
            }
            if let bed = bedtimeDate, let bedtime {
                RuleMark(x: .value("Acuéstate", bed), yStart: .value("", 0.0), yEnd: .value("", 0.62))
                    .foregroundStyle(Palette.sleep)
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, dash: [1, 5]))
                    .annotation(position: .top, spacing: 4, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Label(Format.clock(minutes: bedtime.minutes), systemImage: "bed.double.fill").labelStyle(.titleAndIcon)
                            .font(.caption.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.sleep)
                    }
            }
            RuleMark(y: .value("", 0.0)).foregroundStyle(Palette.separator).lineStyle(StrokeStyle(lineWidth: 1))
        }
        .chartYScale(domain: 0...1)
        .chartXScale(domain: range)
        .chartYAxis(.hidden)
        .chartXAxis {
            AxisMarks(values: hourTicks([range.lowerBound, range.upperBound])) { _ in
                AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top).foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(height: height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Tu día")
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        var parts: [String] = []
        if let s = cycle.sleepSession {
            parts.append("dormiste de \(Format.clock(s.start, utcOffsetSeconds: s.utcOffsetSeconds)) a \(Format.clock(s.end, utcOffsetSeconds: s.utcOffsetSeconds))")
        }
        if let stress = cycle.stress.average { parts.append("estrés medio \(Format.decimal(stress)) de 3") }
        parts += cycle.activities.map { "\($0.activity.name), carga \(Format.decimal($0.strain.strain))" }
        if bedtimeDate != nil, let bedtime { parts.append("acuéstate a las \(Format.clock(minutes: bedtime.minutes))") }
        return parts.joined(separator: "; ")
    }
}
