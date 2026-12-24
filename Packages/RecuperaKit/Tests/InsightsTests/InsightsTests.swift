import Foundation
import Testing
@testable import Insights
@testable import MetricsKit

private func utc(_ s: String) -> Date {
    let f = ISO8601DateFormatter()
    return f.date(from: s + ":00Z")!
}

@Suite struct InsightsTests {
    let now = utc("2026-09-29T21:00")

    @Test func formatting() {
        #expect(Format.duration(minutes: 461) == "7 h 41 min")
        #expect(Format.duration(minutes: 45) == "45 min")
        #expect(Format.clock(minutes: -50) == "23:10")
        #expect(Format.pace(secondsPerKm: 312) == "5:12")
        #expect(Format.km(8200) == "8,2 km")
    }

    @Test func deterministicAnalysisHasThreeToFiveKeys() throws {
        let input = SyntheticData.generate(days: 45, endingAt: now)
        let out = MetricsEngine.run(input)
        for cycle in out.cycles.suffix(10) {
            let facts = DayAnalyzer.facts(for: cycle, output: out, profile: input.profile, now: now,
                                          journalLabels: JournalCatalog.labels, journal: input.journal)
            let a = DayAnalyzer.analyze(facts)
            #expect(a.validated())
            // El JSON respeta los nombres del esquema de ALG-ANA-01.
            let json = String(data: try JSONEncoder().encode(a), encoding: .utf8)!
            for key in ["titular", "datos_hasta", "claves", "actividades", "esta_noche", "manana", "datos_usados"] {
                #expect(json.contains("\"\(key)\""))
            }
            let back = try JSONDecoder().decode(DayAnalysis.self, from: Data(json.utf8))
            #expect(back == a)
        }
    }

    @Test func runDayMentionsWatchSource() {
        let input = SyntheticData.generate(days: 45, endingAt: now)
        let out = MetricsEngine.run(input)
        let runDay = out.cycles.last { c in c.activities.contains { $0.activity.kind.isRun && !c.isOpen } }!
        let a = DayAnalyzer.analyze(DayAnalyzer.facts(for: runDay, output: out, profile: input.profile, now: now))
        #expect(a.actividades.contains { $0.fuentes.contains("apple_watch") && $0.distanciaKm != nil && $0.ritmoMinKm != nil })
        #expect(a.datosUsados.contains { $0.fuente == "apple_watch" })
    }

    @Test func todayRecommendationAndWeeklyReport() {
        let input = SyntheticData.generate(days: 30, endingAt: now)
        let out = MetricsEngine.run(input)
        let text = TodayRecommendation.text(for: out.current!, output: out, profile: input.profile)
        #expect(text.contains("Acuéstate a las"))
        // Pasada la hora de acostarse, se dice que ya toca dormir.
        let bed = SleepCalculator.bedtime(wakeMinutes: input.profile.usualWakeMinutes, needMin: out.tonightNeed!.totalMin, goal: .peak,
                                          usualEfficiency: out.usualEfficiency, usualLatency: out.usualLatency, params: .default)
        let late = TodayRecommendation.text(for: out.current!, output: out, profile: input.profile, nowMinutes: (bed + 73) % 1440)
        #expect(late.contains("Lo ideal era acostarte a las \(Format.clock(minutes: bed))") && !late.contains("Acuéstate a las"))
        let earlier = TodayRecommendation.text(for: out.current!, output: out, profile: input.profile, nowMinutes: (bed + 1440 - 90) % 1440)
        #expect(earlier.contains("Acuéstate a las"))
        #expect(TodayRecommendation.bedtimePassed(bed: 22 * 60 + 35, now: 23 * 60 + 48))
        #expect(!TodayRecommendation.bedtimePassed(bed: 30, now: 23 * 60 + 48))
        #expect(TodayRecommendation.bedtimePassed(bed: 23 * 60 + 30, now: 60))
        #expect(!TodayRecommendation.bedtimePassed(bed: 22 * 60 + 35, now: 12 * 60))
        let report = WeeklyReportBuilder.build(output: out, weekStart: LocalDate(year: 2026, month: 9, day: 21))
        #expect(report.recommendations.count >= 1 && report.recommendations.count <= 3)
        #expect(report.runs >= 2)
    }

    @Test func catalogHasAboutThirtyQuestions() {
        #expect(JournalCatalog.questions.count >= 28)
        #expect(Set(JournalCatalog.questions.map(\.key)).count == JournalCatalog.questions.count)
    }
}

/// Por la mañana, hasta que llega la noche.
@Suite struct MissingNightTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-29T06:10:00Z")!   // martes, las 08:10 en UTC+2

    func output(vitalsOnly: Bool = false) -> (MetricsInput, MetricsOutput) {
        var input = SyntheticData.generate(days: 30, endingAt: now)
        let today = LocalDate(year: 2026, month: 9, day: 29)
        input.vitals.removeAll { $0.date == today }
        if !vitalsOnly {
            input.sleepSessions.removeAll { $0.wakeDate == today }
            input.hrFitbit.removeAll { $0.minute > Int(now.timeIntervalSince1970) - 8 * 3600 }
        }
        return (input, MetricsEngine.run(input))
    }

    func note(_ cycle: CycleMetrics, last: String?, at date: Date? = nil) -> MissingNightNote? {
        MissingNightNote.make(for: cycle, lastUpload: last.map { ISO8601DateFormatter().date(from: $0)! }, now: date ?? now, utcOffsetSeconds: 7200)
    }

    @Test func saysWhatIsMissingAndWhatToDo() throws {
        let cur = try #require(output().1.current)
        let stale = try #require(note(cur, last: "2026-09-28T21:10:00Z"))
        #expect(stale.title == "Aún no ha llegado tu noche" && stale.offersGoogleHealth)
        #expect(stale.message == "La pulsera envió datos por última vez ayer a las 23:10. Abre Google Health para que envíe la noche y vuelve: aparecerá aquí sola.")
        // Hace un momento ya ha enviado: lo que falta es que Google calcule el sueño.
        let fresh = try #require(note(cur, last: "2026-09-29T05:58:00Z"))
        #expect(fresh.message.contains("ha enviado datos a las 07:58"))
        // Envió por la mañana, pero hace ya rato: se vuelve a proponer abrir Google Health.
        #expect(note(cur, last: "2026-09-29T03:30:00Z")?.message.hasPrefix("La pulsera envió datos por última vez a las 05:30.") == true)
        #expect(note(cur, last: "2026-09-26T05:58:00Z")?.message.hasPrefix("La pulsera envió datos por última vez el sábado a las 07:58.") == true)
        #expect(note(cur, last: "2026-09-10T05:58:00Z")?.message.hasPrefix("La pulsera envió datos por última vez el 10 de septiembre.") == true)
        #expect(note(cur, last: nil)?.message == "Abre Google Health para que envíe la noche y vuelve: aparecerá aquí sola.")
        // A partir de la una ya no se da por hecho que vaya a llegar.
        #expect(note(cur, last: nil, at: now.addingTimeInterval(5 * 3600))?.title == "Hoy no ha llegado tu noche")
    }

    @Test func sleepWithoutVitals() throws {
        let cur = try #require(output(vitalsOnly: true).1.current)
        #expect(note(cur, last: nil)?.title == "Falta lo último de tu noche" && note(cur, last: nil)?.offersGoogleHealth == false)
        #expect(note(cur, last: nil, at: now.addingTimeInterval(4 * 3600))?.title == "Sin recuperación hoy")
        // Con todo, o en un día pasado, no hay nada que decir.
        let whole = MetricsEngine.run(SyntheticData.generate(days: 30, endingAt: now))
        #expect(note(whole.current!, last: nil) == nil)
        #expect(output().1.cycles.dropLast().allSatisfy { note($0, last: nil) == nil })
    }

    @Test func theDailyTextWaitsToo() throws {
        let (input, out) = output()
        let cur = try #require(out.current)
        func text(_ minutes: Int) -> String { TodayRecommendation.text(for: cur, output: out, profile: input.profile, nowMinutes: minutes) }
        #expect(text(8 * 60 + 10) == "Aún no ha llegado tu noche: abre Google Health para que la pulsera la envíe.")
        #expect(text(12 * 60 + 59).hasPrefix("Aún no ha llegado") && text(13 * 60).hasPrefix("Hoy no hay recuperación."))
        // Pasada la medianoche de un día sin noche, tampoco se espera.
        #expect(text(30).hasPrefix("Hoy no hay recuperación."))
        let (partialInput, partial) = output(vitalsOnly: true)
        #expect(TodayRecommendation.text(for: partial.current!, output: partial, profile: partialInput.profile, nowMinutes: 490)
            .hasPrefix("Tu sueño ya está; faltan la VFC"))
    }

    @Test func datesOfOldFigures() {
        let today = LocalDate(year: 2026, month: 9, day: 29)
        #expect(Format.when(today.adding(days: -1), today: today) == "de ayer")
        #expect(Format.when(today.adding(days: -3), today: today) == "del sábado")
        #expect(Format.when(today.adding(days: -20), today: today) == "del 9 de septiembre")
    }
}
