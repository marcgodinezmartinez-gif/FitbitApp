import Foundation
import Testing
@testable import RunKit
@testable import MetricsKit

@Suite struct PlanTests {
    let today = LocalDate(year: 2026, month: 9, day: 30)   // miércoles

    func history(weeklyKm: Double, longestKm: Double) -> RunHistory {
        var runs: [RunSummary] = []
        for w in 0..<6 {
            for (k, km) in [weeklyKm - longestKm - 8, 8.0, longestKm].enumerated() where km > 0 {
                let date = today.adding(days: -7 * w - 2 * k - 1)
                runs.append(RunSummary(id: "r\(w)-\(k)", start: date.startDate(utcOffsetSeconds: 0).addingTimeInterval(8 * 3600),
                                       utcOffsetSeconds: 0, kind: .running, name: "Carrera", distanceM: km * 1000, movingS: km * 330,
                                       elapsedS: km * 330, bestEfforts: [:], paceCurve: [], powerCurve: [], sources: [.appleHealth],
                                       signature: ""))
            }
        }
        return RunHistory(summaries: runs)
    }

    @Test func workoutsUseTheVDOTPacesAndEstimateTimeAndDistance() {
        let p = PaceSet(vdot: 50)
        #expect(p.repetition < p.interval && p.interval < p.threshold && p.threshold < p.marathon && p.marathon < p.easyFast)
        #expect(abs(p.threshold - 255) < 3 && abs(p.interval - 235) < 3)
        let w = WorkoutLibrary.intervals(reps: 5, meters: 1000, p)
        #expect(w.title == "5 × 1 km a ritmo I" && w.blocks.first?.iterations == 5)
        #expect(w.blocks[0].steps[0].target.paceFast == p.interval - 5 && w.warmup != nil && w.cooldown != nil)
        // 2 km + 5 × (1 km + trote de lo que dura la serie) + 1,5 km.
        let expected = 2000 + 5 * (1000 + (p.interval.rounded() / p.jog * 1000)) + 1500
        #expect(abs(w.estimatedMeters - expected) < 1)
        #expect(abs(WorkoutLibrary.easy(meters: 8000, p).estimatedSeconds - 8 * p.easy) < 0.001)
        #expect(WorkoutLibrary.templates(vdot: 50).count >= 12)
    }

    @Test func tenKPlanRampsUpSafelyAndEndsWithTheRace() throws {
        let race = GoalRace(name: "10K de Valencia", date: ISO8601DateFormatter().date(from: "2026-12-20T08:00:00Z")!, distanceM: 10_000)
        let plan = PlanBuilder.build(goal: race, vdot: 45, history: history(weeklyKm: 28, longestKm: 10), today: today,
                                     utcOffsetSeconds: 0, daysPerWeek: 4, longRunWeekday: 7)
        #expect(plan.weeks.count == 12)
        #expect(plan.weeks.first?.start == LocalDate(year: 2026, month: 9, day: 28))
        // Arranca de tus 28 km de las semanas completas (no de la de hoy, que va a medias) y sube un 5 %.
        #expect(abs((plan.weeks.first?.targetKm ?? 0) - 28 * 1.05) < 0.5)
        #expect(plan.weeks.map(\.phase).first == .base && plan.weeks.last?.phase == .race && plan.weeks[plan.weeks.count - 2].phase == .taper)
        let phases = plan.weeks.map(\.phase)
        let order: [PlanPhase] = [.base, .build, .peak, .taper, .race]
        #expect(phases == phases.sorted { order.firstIndex(of: $0)! < order.firstIndex(of: $1)! })
        // Nada antes de hoy; la carrera, el día de la carrera; como mucho 4 sesiones por semana.
        #expect(plan.sessions.allSatisfy { $0.date >= today })
        #expect(plan.sessions.last?.workout.kind == .race && plan.sessions.last?.date == LocalDate(year: 2026, month: 12, day: 20))
        #expect(plan.weeks.allSatisfy { $0.sessions.count <= 4 })
        // La tirada larga nunca sube más de un 10 % sobre la más larga anterior (10 km al empezar).
        var longest = 10.0
        for s in plan.sessions where s.workout.kind == .long {
            let km = s.workout.estimatedMeters / 1000
            #expect(km <= longest * 1.1 + 0.5)
            longest = max(longest, km)
        }
        #expect(longest <= 18)
        // Los rodajes de cada semana, más cortos que su tirada larga.
        for week in plan.weeks {
            guard let long = week.sessions.first(where: { $0.workout.kind == .long }) else { continue }
            #expect(week.sessions.filter { $0.workout.kind == .easy }.allSatisfy { $0.workout.estimatedMeters < long.workout.estimatedMeters })
        }
        // Semanas de descarga y volumen punta razonable.
        #expect(plan.weeks.contains { $0.isCutback })
        #expect((plan.weeks.map(\.targetKm).max() ?? 0) <= 28 * 1.8 && (plan.weeks.map(\.targetKm).max() ?? 0) >= 32)
        // Calidad con calentamiento y ritmos del VDOT.
        let quality = plan.sessions.filter { $0.workout.kind.isQuality && $0.workout.kind != .race }
        #expect(!quality.isEmpty && quality.allSatisfy { $0.workout.warmup != nil })
        #expect(plan.week(containing: LocalDate(year: 2026, month: 12, day: 17))?.phase == .race)
    }

    /// Con la carrera en sábado y la tirada larga en domingo, ese día solo hay carrera (y no el rodaje de los sábados).
    @Test(arguments: 3...6) func raceDayHasOnlyTheRace(days: Int) throws {
        let race = GoalRace(name: "Nocturna", date: ISO8601DateFormatter().date(from: "2026-12-19T19:00:00Z")!, distanceM: 10_000)
        let plan = PlanBuilder.build(goal: race, vdot: 45, history: history(weeklyKm: 28, longestKm: 10), today: today,
                                     utcOffsetSeconds: 0, daysPerWeek: days, longRunWeekday: 7)
        #expect(plan.sessions(on: LocalDate(year: 2026, month: 12, day: 19)).map(\.workout.kind) == [.race])
        #expect(plan.sessions.last?.workout.kind == .race)
        // De viaje a California (−9 h), una carrera a las 8:30 no pasa al día de antes.
        var madrid = race
        madrid.utcOffsetSeconds = 3600
        madrid.date = LocalDate(year: 2026, month: 12, day: 20).startDate(utcOffsetSeconds: 3600).addingTimeInterval(8.5 * 3600)
        let spain = try #require(TimeZone(identifier: "Europe/Madrid")), pacific = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let california = madrid.moved(to: pacific)
        #expect(LocalDate(madrid.date, utcOffsetSeconds: -8 * 3600) == LocalDate(year: 2026, month: 12, day: 19))
        #expect(california.date == LocalDate(year: 2026, month: 12, day: 20).startDate(utcOffsetSeconds: -8 * 3600).addingTimeInterval(8.5 * 3600))
        #expect(california.moved(to: spain) == madrid && madrid.moved(to: spain) == madrid && california.moved(to: pacific) == california)
        // Ni baila una hora si allí cambian la hora esa madrugada (1 de noviembre).
        madrid.date = LocalDate(year: 2026, month: 11, day: 1).startDate(utcOffsetSeconds: 3600).addingTimeInterval(8.5 * 3600)
        let changeDay = madrid.moved(to: pacific)
        #expect(changeDay.date == LocalDate(year: 2026, month: 11, day: 1).startDate(utcOffsetSeconds: -8 * 3600).addingTimeInterval(8.5 * 3600))
        #expect(changeDay.moved(to: pacific) == changeDay && changeDay.moved(to: spain) == madrid)
        // Las guardadas sin huso se quedan como están.
        #expect(race.moved(to: pacific).date == race.date)

        // Solo cambiar el día o la distancia obliga a rehacer el plan.
        var changed = race
        changed.name = "Otra"
        changed.temperatureC = 20
        changed.targetSeconds = 2700
        changed.date += 3600
        #expect(!plan.isOutdated(for: changed, utcOffsetSeconds: 0))
        for edit in [{ $0.date += 86_400 }, { $0.distanceM = 5000 }] as [(inout GoalRace) -> Void] {
            var other = race
            edit(&other)
            #expect(plan.isOutdated(for: other, utcOffsetSeconds: 0))
        }
    }

    /// Caiga en el día que caiga: la víspera, como mucho un trote; dos días antes, nada; y en los cinco últimos, sin tirada larga.
    @Test(arguments: 0..<7) func theDaysBeforeTheRaceAreEasy(shift: Int) throws {
        let raceDay = LocalDate(year: 2026, month: 12, day: 14).adding(days: shift)   // de lunes a domingo
        for meters in [5000.0, 10_000, 21_097.5, 42_195] {
            let race = GoalRace(name: "", date: raceDay.startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: meters)
            for days in 3...6 {
                for long in 1...7 {
                    let plan = PlanBuilder.build(goal: race, vdot: 45, history: history(weeklyKm: 40, longestKm: 16), today: today,
                                                 utcOffsetSeconds: 0, daysPerWeek: days, longRunWeekday: long)
                    #expect(plan.sessions.last?.date == raceDay && plan.sessions.last?.workout.kind == .race)
                    for s in plan.sessions.dropLast() {
                        let before = raceDay.days(since: s.date)
                        let text: Comment = "\(Int(meters)) m, \(days) días, larga \(long): \(s.workout.title) a \(before) días"
                        #expect(before > 0 && before != 2, text)
                        #expect(before != 1 || (s.workout.kind == .recovery && s.workout.estimatedSeconds <= 20 * 60), text)
                        #expect(before > 5 || s.workout.kind != .long, text)
                    }
                }
            }
        }
    }

    @Test func longPlansStartLaterAndSessionsAreTracked() throws {
        let marathon = GoalRace(name: "Maratón", date: ISO8601DateFormatter().date(from: "2027-05-02T07:00:00Z")!, distanceM: 42_195)
        let plan = PlanBuilder.build(goal: marathon, vdot: 45, history: history(weeklyKm: 40, longestKm: 16), today: today,
                                     utcOffsetSeconds: 0, daysPerWeek: 5, longRunWeekday: 7)
        #expect(plan.weeks.count == 24 && plan.weeks.first!.start > today)
        #expect(plan.weeks.suffix(4).map(\.phase) == [.peak, .taper, .taper, .race])
        #expect(plan.sessions.contains { $0.workout.kind == .marathonPace })

        // Seguimiento: hecha, a medias, saltada, hoy y pendiente.
        let easy = PlannedSession(date: today.adding(days: -2), workout: WorkoutLibrary.easy(meters: 8000, PaceSet(vdot: 45)))
        let run = RunSummary(id: "x", start: today.adding(days: -2).startDate(utcOffsetSeconds: 0).addingTimeInterval(3600 * 8),
                             utcOffsetSeconds: 0, kind: .running, name: "Carrera", distanceM: 7500, movingS: 2700, elapsedS: 2700,
                             bestEfforts: [:], paceCurve: [], powerCurve: [], sources: [.appleHealth], signature: "")
        #expect(PlanBuilder.status(of: easy, runs: [run.day], today: today) == .done(runID: "x"))
        var short = run
        short.distanceM = 3000
        #expect(PlanBuilder.status(of: easy, runs: [short.day], today: today) == .partial(runID: "x"))
        #expect(PlanBuilder.status(of: easy, runs: [], today: today) == .missed)
        var todays = easy
        todays.date = today
        #expect(PlanBuilder.status(of: todays, runs: [], today: today) == .today)
    }
}
