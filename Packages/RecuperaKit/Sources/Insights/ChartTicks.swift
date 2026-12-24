import Foundation
import MetricsKit

public enum ChartLines {
    /// Los puntos en tramos seguidos: donde faltan más de `maxGap` segundos, la línea se corta en vez de inventarse lo de en medio.
    public static func stretches<T>(_ points: [T], maxGap: TimeInterval, time: (T) -> Date) -> [[T]] {
        var out: [[T]] = []
        for p in points {
            if let last = out.last?.last, time(p).timeIntervalSince(time(last)) <= maxGap { out[out.count - 1].append(p) } else { out.append([p]) }
        }
        return out
    }
}

/// Marcas del eje de fechas de una gráfica: pocas, en sitios redondos (horas en punto, lunes, principios de mes) y ninguna pegada a un borde,
/// donde su etiqueta, que va centrada, saldría cortada.
public enum ChartTicks {
    /// Las marcas entre dos momentos, `count` como mucho. `wholeDays`: en una gráfica con un valor por día no hay marcas de horas, que
    /// repetirían la fecha. `margin` es la parte del ancho que queda libre a cada lado.
    public static func dates(from start: Date, to end: Date, count: Int = 4, wholeDays: Bool = false, margin: Double = 0.08,
                             timeZone: TimeZone = .current) -> [Date] {
        let span = end.timeIntervalSince(start)
        guard span > 0 else { return [] }
        let range = start.addingTimeInterval(span * margin)...end.addingTimeInterval(-span * margin)
        for step in steps where span / step.seconds <= Double(count + 1) && !(wholeDays && step.seconds < 86_400) {
            let marks = step.marks(in: range, timeZone: timeZone)
            if marks.count <= count { return marks }
        }
        return []
    }

    private static let steps: [Step] = [1, 2, 5, 10, 15, 30, 60, 120, 180, 240, 360, 720].map(Step.minutes)
        + [1, 2, 7, 14].map(Step.days) + [1, 2, 3, 4, 6, 12, 24, 60, 120].map(Step.months)

    private enum Step {
        /// Divisores de un día: así caen a las mismas horas todos los días.
        case minutes(Int)
        case days(Int)
        case months(Int)

        var seconds: Double {
            switch self {
            case .minutes(let n): return Double(n) * 60
            case .days(let n): return Double(n) * 86_400
            case .months(let n): return Double(n) * 30.44 * 86_400
            }
        }

        func marks(in range: ClosedRange<Date>, timeZone: TimeZone) -> [Date] {
            let first = LocalDate(range.lowerBound, timeZone: timeZone), last = LocalDate(range.upperBound, timeZone: timeZone)
            var out: [Date] = []
            switch self {
            case .minutes(let n):
                // La hora del reloj y no el tiempo desde medianoche: el día del cambio de hora no coinciden.
                let clock = Calendar(identifier: .gregorian).dateComponents(in: timeZone, from: range.lowerBound)
                var day = first
                var minute = ((clock.hour ?? 0) * 60 + (clock.minute ?? 0)) / n * n
                while day <= last {
                    let t = day.start(in: timeZone, minute: minute)
                    if t > range.upperBound { break }
                    // Al adelantar la hora, las 2:00 no existen y caen en las 3:00.
                    if t != out.last { out.append(t) }
                    minute += n
                    if minute >= 1440 { (day, minute) = (day.adding(days: 1), 0) }
                }
            case .days(let n):
                // De semana en semana, en lunes: el 5 de enero de 1970 lo fue.
                let monday = 4
                out = (first.dayNumber...last.dayNumber).filter { ($0 - (n % 7 == 0 ? monday : 0)) % n == 0 }
                    .map { LocalDate(dayNumber: $0).start(in: timeZone) }
            case .months(let n):
                out = (first.year * 12 + first.month - 1...last.year * 12 + last.month - 1).filter { $0 % n == 0 }
                    .map { LocalDate(year: $0 / 12, month: $0 % 12 + 1, day: 1).start(in: timeZone) }
            }
            return out.filter(range.contains)
        }
    }
}
