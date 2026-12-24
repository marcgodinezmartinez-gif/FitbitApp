import Foundation
import Testing
import MetricsKit
@testable import Insights

@Suite struct ChartTicksTests {
    let madrid = TimeZone(identifier: "Europe/Madrid")!

    private func date(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = madrid
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    private func ticks(_ a: String, _ b: String, wholeDays: Bool = false, format: String) -> [String] {
        let f = DateFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.timeZone = madrid
        f.dateFormat = format
        return ChartTicks.dates(from: date(a), to: date(b), wholeDays: wholeDays, timeZone: madrid).map(f.string)
    }

    /// El pulso del día y el hipnograma: horas en punto, y sin la que saldría cortada a la derecha.
    @Test func hoursOfTheDayAndTheNight() {
        #expect(ticks("2026-12-24 06:44", "2026-12-24 18:14", format: "HH:mm") == ["09:00", "12:00", "15:00"])
        #expect(ticks("2026-12-24 06:44", "2026-12-24 20:30", format: "HH:mm") == ["09:00", "12:00", "15:00", "18:00"])
        #expect(ticks("2026-12-23 23:16", "2026-12-24 06:44", format: "HH:mm") == ["00:00", "02:00", "04:00", "06:00"])
        #expect(ticks("2026-12-24 18:30", "2026-12-24 19:18", format: "HH:mm") == ["18:40", "18:50", "19:00", "19:10"])
        #expect(ticks("2026-12-24 04:00", "2026-12-25 03:59", format: "HH:mm") == ["06:00", "12:00", "18:00", "00:00"])
    }

    /// 30 y 90 días, un año y todo: lunes, principios de mes y años.
    @Test func daysMonthsAndYears() {
        // El lunes 21 cae a tres días del final: cabe. El 30 de noviembre, pegado al principio, no.
        #expect(ticks("2026-11-25 00:00", "2026-12-24 00:00", format: "d MMM") == ["30 nov", "7 dic", "14 dic", "21 dic"])
        #expect(ticks("2026-11-29 00:00", "2026-12-28 00:00", format: "d MMM") == ["7 dic", "14 dic", "21 dic"])
        #expect(ticks("2026-12-18 00:00", "2026-12-24 00:00", format: "d") == ["19", "21", "23"])
        #expect(ticks("2026-09-26 00:00", "2026-12-24 00:00", format: "d MMM") == ["1 nov", "1 dic"])
        #expect(ticks("2025-12-25 00:00", "2026-12-24 00:00", format: "MMM yy") == ["abr 26", "jul 26", "oct 26"])
        #expect(ticks("2022-03-10 00:00", "2026-12-24 00:00", format: "yyyy") == ["2023", "2024", "2025", "2026"])
    }

    /// Con pocos días, cada fecha una vez: sin marcas de horas.
    @Test func wholeDaysDoNotRepeatTheDate() {
        #expect(ticks("2026-12-22 00:00", "2026-12-24 00:00", format: "d") == ["22", "23", "23"])
        #expect(ticks("2026-12-22 00:00", "2026-12-24 00:00", wholeDays: true, format: "d") == ["23"])
        #expect(ticks("2026-12-21 08:00", "2026-12-24 19:00", wholeDays: true, format: "d") == ["22", "23", "24"])
        #expect(ticks("2026-11-25 00:00", "2026-12-24 00:00", wholeDays: true, format: "d MMM") == ["30 nov", "7 dic", "14 dic", "21 dic"])
    }

    /// Nunca más de las pedidas, ni pegadas a un borde, ni repetidas, sea cual sea el periodo; y casi siempre al menos una.
    @Test func neverTooManyNorAtTheEdges() {
        let start = date("2024-01-17 07:23")
        var span = 300.0
        while span < 12 * 365 * 86_400 {
            for count in [3, 4, 6] {
                let end = start.addingTimeInterval(span)
                let t = ChartTicks.dates(from: start, to: end, count: count, timeZone: madrid)
                #expect((1...count).contains(t.count), "\(span / 3600) h, \(count): \(t.count)")
                #expect(t == t.sorted() && Set(t).count == t.count)
                #expect(t.allSatisfy { $0.timeIntervalSince(start) >= span * 0.079 && end.timeIntervalSince($0) >= span * 0.079 })
            }
            span *= 1.07
        }
        #expect(ChartTicks.dates(from: start, to: start).isEmpty && ChartTicks.dates(from: start, to: start.addingTimeInterval(-60)).isEmpty)
    }

    /// La noche en que se adelanta la hora no existen las 2:00, y la que se atrasa no se repiten.
    @Test func clockChanges() {
        #expect(ticks("2026-03-28 23:00", "2026-03-29 07:30", format: "HH:mm") == ["00:00", "03:00", "04:00", "06:00"])
        #expect(ticks("2026-10-24 23:00", "2026-10-25 06:30", format: "HH:mm") == ["00:00", "02:00", "04:00"])
        // Un entreno de esos domingos, con sus horas como cualquier otro.
        for day in ["2026-03-28", "2026-03-29", "2026-10-24", "2026-10-25"] {
            #expect(ticks("\(day) 10:30", "\(day) 11:15", format: "HH:mm") == ["10:40", "10:50", "11:00", "11:10"], "\(day)")
        }
        // Un día de verano visto desde el invierno empieza a sus 00:00, no a las 23:00 de la víspera (y al revés).
        #expect(LocalDate(year: 2026, month: 7, day: 14).start(in: madrid) == date("2026-07-14 00:00"))
        #expect(LocalDate(year: 2026, month: 1, day: 14).start(in: madrid) == date("2026-01-14 00:00"))
        #expect(LocalDate(year: 2026, month: 7, day: 14).start(in: madrid, minute: 435) == date("2026-07-14 07:15"))
    }

    /// Corres 40 min con el Watch: la línea de la pulsera se corta ahí, y un cuarto de hora sin dato no la corta.
    @Test func linesStopWhereThereIsNothing() {
        let minutes = [0, 5, 10, 25, 65, 70, 200]
        let parts = ChartLines.stretches(minutes, maxGap: 900) { Date(timeIntervalSince1970: Double($0) * 60) }
        #expect(parts == [[0, 5, 10, 25], [65, 70], [200]])
        #expect(ChartLines.stretches([Int](), maxGap: 900) { _ in Date() }.isEmpty)
    }
}
