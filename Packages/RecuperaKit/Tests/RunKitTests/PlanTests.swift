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

    /// Hecho a mitad de semana, el plan no tiene sesiones de los días anteriores: lo que ya habías corrido cuenta en los km de esa semana.
    @Test func theWeekCountsWhatYouRanBeforeMakingThePlan() throws {
        let race = GoalRace(name: "10K", date: ISO8601DateFormatter().date(from: "2026-12-20T08:00:00Z")!, distanceM: 10_000)
        let past = history(weeklyKm: 28, longestKm: 10)
        let plan = PlanBuilder.build(goal: race, vdot: 45, history: past, today: today, utcOffsetSeconds: 0, daysPerWeek: 4, longRunWeekday: 7,
                                     createdAt: today.startDate(utcOffsetSeconds: 0).addingTimeInterval(12 * 3600))
        let monday = LocalDate(year: 2026, month: 9, day: 28)
        let km = try #require(plan.weekKm(containing: today, history: past, utcOffsetSeconds: 0))
        #expect(km.before == past.totals(from: monday, to: today.adding(days: -1)).distanceM / 1000 && km.before > 0)
        #expect(abs(km.planned - (plan.weeks.first?.sessions.reduce(0) { $0 + $1.workout.estimatedMeters } ?? 0) / 1000) < 0.001)
        // La semana siguiente ya es entera del plan; más allá de la última no hay nada.
        #expect(try #require(plan.weekKm(containing: today.adding(days: 7), history: past, utcOffsetSeconds: 0)).before == 0)
        #expect(plan.weekKm(containing: today.adding(days: 300), history: past, utcOffsetSeconds: 0) == nil)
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

    /// Con cualquier carrera, volumen y número de días: la tirada larga es siempre la sesión más larga y no sube más de un 10 %, las series
    /// no se comen la semana y las de descarga y afinamiento bajan de verdad.
    @Test(arguments: [5000.0, 10_000, 21_097.5, 42_195]) func weeksFitYourKm(meters: Double) {
        for km in [15.0, 20, 30, 45, 70] {
            let h = history(weeklyKm: km, longestKm: max(6, km / 3))
            for days in 3...PlanBuilder.maxDays(history: h, today: today) {
                for weeks in [4, 10, 18] {
                    let race = GoalRace(name: "", date: today.adding(days: weeks * 7 + 4).startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: meters)
                    let plan = PlanBuilder.build(goal: race, vdot: 42, history: h, today: today, utcOffsetSeconds: 0, daysPerWeek: days, longRunWeekday: 7)
                    var longest = h.summaries.map(\.distanceM).max() ?? 0, full = 0.0, top = 0.0
                    for week in plan.weeks where week.phase != .race {
                        let text: Comment = "\(Int(meters)) m, \(Int(km)) km, \(days) días, \(weeks) semanas, semana \(week.index)"
                        guard let long = week.sessions.first(where: { $0.workout.kind == .long })?.workout.estimatedMeters else { continue }
                        #expect(week.sessions.allSatisfy { $0.workout.kind == .long || $0.workout.estimatedMeters < long }, text)
                        #expect(long <= longest * 1.1 + 1, text)
                        longest = max(longest, long)
                        // La primera va a medias: lo de antes de hoy no sale.
                        if week.index == 1, week.start < today { continue }
                        let hard = week.sessions.filter { $0.workout.kind.isQuality }.reduce(0) { $0 + $1.workout.estimatedMeters } / 1000
                        #expect(hard <= week.plannedKm * 0.55, text)
                        #expect(week.plannedKm <= week.targetKm * 1.15 + 1, text)
                        if week.phase == .taper {
                            #expect(top == 0 || week.plannedKm <= top * 0.85, text)
                        } else if week.isCutback {
                            #expect(week.plannedKm <= full * 0.9, text)
                        } else {
                            full = week.plannedKm
                            top = max(top, full)
                        }
                    }
                    #expect(!plan.isLopsided(today: today))
                }
            }
        }
    }

    /// Un plan hecho cuando la tirada larga de la semana ya ha pasado, o la has corrido hoy: la siguiente crece un 10 % desde lo que has
    /// corrido de verdad, no desde la que el plan habría puesto.
    @Test func theNextLongRunGrowsFromWhatYouRan() throws {
        for (hoy, larga, corrida) in [(4, 7, true), (4, 6, false), (1, 3, false), (3, 3, true), (3, 3, false)] {
            // `hoy`: días desde el miércoles 30; `corrida`: la larga se ha hecho hoy.
            let day = today.adding(days: hoy)
            for km in [20.0, 35, 50] {
                var runs = history(weeklyKm: km, longestKm: km / 3).summaries
                let longest = (runs.map(\.distanceM).max() ?? 0) / 1000
                if corrida {
                    var run = runs[0]
                    run.id = "hoy"
                    run.start = day.startDate(utcOffsetSeconds: 0).addingTimeInterval(8 * 3600)
                    run.distanceM = longest * 1000
                    runs.append(run)
                }
                let race = GoalRace(name: "", date: day.adding(days: 70).startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: 21_097.5)
                let plan = PlanBuilder.build(goal: race, vdot: 42, history: RunHistory(summaries: runs), today: day, utcOffsetSeconds: 0,
                                             daysPerWeek: 4, longRunWeekday: larga)
                let next = try #require(plan.sessions.first { $0.workout.kind == .long && !(corrida && $0.date == day) })
                #expect(next.workout.estimatedMeters / 1000 <= longest * 1.1 + 0.01, "\(Int(km)) km, hoy +\(hoy), larga \(larga), corrida \(corrida)")
            }
        }
    }

    /// Con 30 km por semana, una media llega a tiradas de 17 km; con 40, un maratón se queda corto y se dice.
    @Test func longRunsReachWhatTheRaceNeedsOrItSaysSo() throws {
        func plan(_ meters: Double, km: Double, weeks: Int, days: Int) -> TrainingPlan {
            let race = GoalRace(name: "", date: today.adding(days: weeks * 7 + 4).startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: meters)
            return PlanBuilder.build(goal: race, vdot: 42, history: history(weeklyKm: km, longestKm: km / 3), today: today,
                                     utcOffsetSeconds: 0, daysPerWeek: days, longRunWeekday: 7)
        }
        let half = plan(21_097.5, km: 30, weeks: 12, days: 4)
        #expect(try #require(half.longestLongKm) >= 16 && half.shortfall(today: today) == nil)
        let marathon = plan(42_195, km: 40, weeks: 16, days: 5), short = try #require(marathon.shortfall(today: today))
        #expect(short.longestKm < 26 && short.wantedKm == 29)
        #expect(plan(42_195, km: 70, weeks: 20, days: 6).shortfall(today: today) == nil)
        // En un 5K o un 10K basta con cubrir la distancia.
        #expect(plan(5000, km: 12, weeks: 4, days: 3).shortfall(today: today) == nil && plan(10_000, km: 30, weeks: 6, days: 4).shortfall(today: today) == nil)
        #expect(plan(10_000, km: 15, weeks: 4, days: 3).shortfall(today: today)?.wantedKm == 12)
        // Pasada la última tirada larga, ya no hay nada que avisar.
        #expect(marathon.shortfall(today: LocalDate(marathon.goal.date, utcOffsetSeconds: 0).adding(days: -3)) == nil)
    }

    /// A diez días de una media, los 17 km de hace cuatro cuentan; sin ellos, se avisa con lo más largo que has corrido.
    @Test func whatYouHaveAlreadyRunCounts() throws {
        func short(_ longest: Double, days: Int, ago: Int = 4) -> (longestKm: Double, wantedKm: Double)? {
            let race = GoalRace(name: "", date: today.adding(days: days).startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: 21_097.5)
            let plan = PlanBuilder.build(goal: race, vdot: 42, history: history(weeklyKm: 30, longestKm: 10), today: today, utcOffsetSeconds: 0,
                                         daysPerWeek: 4, longRunWeekday: 7)
            return plan.shortfall(today: today, runs: [RunDay(id: "r", date: today.adding(days: -ago), distanceM: longest * 1000)])
        }
        #expect(short(17, days: 10) == nil && short(17, days: 17) == nil)
        #expect(try #require(short(11, days: 10)).longestKm == 11)
        // En un plan de 16 semanas, una tirada de hoy no calla el aviso: para entonces ya no contará.
        #expect(try #require(short(17, days: 18 * 7, ago: 0)?.longestKm ?? 0) < 15.3 || short(17, days: 18 * 7, ago: 0) == nil)
        let marathon = GoalRace(name: "", date: today.adding(days: 112).startDate(utcOffsetSeconds: 0), distanceM: 42_195)
        let plan = PlanBuilder.build(goal: marathon, vdot: 42, history: history(weeklyKm: 40, longestKm: 14), today: today, utcOffsetSeconds: 0,
                                     daysPerWeek: 4, longRunWeekday: 7)
        #expect(plan.shortfall(today: today, runs: [RunDay(id: "r", date: today, distanceM: 29_000)])?.wantedKm == 29)
    }

    /// Las tiradas que te saltaste no cuentan: a veinte días de un maratón, sin las cinco últimas, se dice; habiéndolas hecho, no.
    @Test func missedLongRunsDoNotCount() throws {
        let race = GoalRace(name: "", date: today.adding(days: 16 * 7 + 4).startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: 42_195)
        let plan = PlanBuilder.build(goal: race, vdot: 42, history: history(weeklyKm: 55, longestKm: 18), today: today, utcOffsetSeconds: 0,
                                     daysPerWeek: 5, longRunWeekday: 7)
        let day = LocalDate(race.date, utcOffsetSeconds: 0).adding(days: -20)
        let long = plan.sessions.filter { $0.workout.kind == .long }, past = long.filter { $0.date < day }
        let left = try #require(long.filter { $0.date >= day }.map(\.workout.estimatedMeters).max())
        #expect(try #require(plan.longestLongKm) >= 26.1 && left < 26_100 && past.count > 8)
        func runs(_ sessions: [PlannedSession]) -> [RunDay] { sessions.map { RunDay(id: $0.id, date: $0.date, distanceM: $0.workout.estimatedMeters) } }
        #expect(plan.shortfall(today: day, runs: runs(past)) == nil && plan.shortfall(today: today) == nil)
        #expect(try #require(plan.shortfall(today: day, runs: runs(past.dropLast(5)))).longestKm == left / 1000)
        // La más larga era la justa y el GPS midió un 4 % menos: cuenta como hecha. Un 10 % menos ya no.
        func measured(_ share: Double) -> [RunDay] {
            runs(past).map { RunDay(id: $0.id, date: $0.date, distanceM: min($0.distanceM, 26_100) * share) }
        }
        #expect(plan.shortfall(today: day, runs: measured(0.96)) == nil && plan.shortfall(today: day, runs: measured(0.9)) != nil)
    }

    /// Lo que se aconseja cuando no se llega es lo que de verdad alarga la tirada.
    @Test func theAdviceIsWhatWouldHelp() throws {
        func advice(_ meters: Double, km: Double, weeks: Int, days: Int, now: Double? = nil) throws -> PlanShortfall? {
            let race = GoalRace(name: "", date: today.adding(days: weeks * 7 + 4).startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: meters)
            let plan = PlanBuilder.build(goal: race, vdot: 42, history: history(weeklyKm: km, longestKm: km / 3), today: today, utcOffsetSeconds: 0,
                                         daysPerWeek: days, longRunWeekday: 7)
            return PlanBuilder.shortfall(of: plan, vdot: 42, history: history(weeklyKm: now ?? km, longestKm: (now ?? km) / 3), runs: [], today: today,
                                         utcOffsetSeconds: 0)
        }
        // Un maratón con 60 km por semana en 4 días: se queda en 25 km por mucho que se aplace; con 5, llega.
        let four = try #require(try advice(42_195, km: 60, weeks: 14, days: 4))
        guard case .moreDays(5, let longest) = four.remedy else { Issue.record("\(four)"); return }
        #expect(four.longestKm <= 25 && longest >= 0.9 * 29)
        // Con 40 km no caben ni más días ni sirven más semanas: faltan km.
        #expect(try advice(42_195, km: 40, weeks: 20, days: 6)?.remedy == .moreKm)
        // Tampoco se aconsejan más semanas si ni con todas se llega: al aplazar la carrera, el consejo es el mismo.
        for weeks in [7, 9, 11, 16] { #expect(try advice(42_195, km: 40, weeks: weeks, days: 4)?.remedy == .moreKm, "a \(weeks) semanas") }
        // Un 10K a cuatro semanas con 15 km por semana: con más tiempo, sí.
        #expect(try advice(10_000, km: 15, weeks: 4, days: 3)?.remedy == .moreWeeks)
        // Desde que lo hiciste corres el doble: basta con rehacerlo.
        guard case .rebuild(let now) = try #require(try advice(21_097.5, km: 15, weeks: 8, days: 3, now: 35)).remedy else { Issue.record("no propone rehacerlo"); return }
        #expect(now >= 0.9 * 17)
        #expect(try advice(21_097.5, km: 30, weeks: 12, days: 4) == nil)
    }

    /// Un plan de la versión anterior, con unas series de 13 km y una tirada de 11: se propone rehacerlo.
    @Test func oldPlansWithHugeIntervalsAreFlagged() {
        let p = PaceSet(vdot: 42), monday = LocalDate(year: 2026, month: 9, day: 28)
        let sessions = [PlannedSession(date: monday.adding(days: 1), workout: WorkoutLibrary.intervals(reps: 6, meters: 1000, p)),
                        PlannedSession(date: monday.adding(days: 6), workout: WorkoutLibrary.long(meters: 11_000, p))]
        let race = GoalRace(name: "", date: monday.adding(days: 20).startDate(utcOffsetSeconds: 0), distanceM: 10_000)
        let plan = TrainingPlan(goal: race, createdAt: Date(), daysPerWeek: 4, longRunWeekday: 7, vdot: 42,
                                weeks: [PlanWeek(index: 1, start: monday, phase: .build, targetKm: 30, isCutback: false, sessions: sessions)])
        #expect(plan.isLopsided(today: today) && !plan.isLopsided(today: monday.adding(days: 7)))
    }

    @Test func workoutsShrinkToFit() {
        let p = PaceSet(vdot: 42)
        let whole = WorkoutLibrary.intervals(reps: 6, meters: 1000, p)
        #expect(WorkoutLibrary.fitted(whole, meters: 20_000, p) == whole)
        #expect(WorkoutLibrary.fitted(whole, meters: 9000, p).title == "4 × 800 m a ritmo I")
        #expect(WorkoutLibrary.fitted(WorkoutLibrary.racePace(reps: 3, meters: 4000, p), meters: 10_000, p).title == "2 × 3 km a ritmo de carrera")
        #expect(WorkoutLibrary.fitted(WorkoutLibrary.marathonPace(meters: 16_000, p), meters: 11_500, p).title == "8 km a ritmo de maratón")
        // Si no cabe nada con calentamiento, un rodaje con progresiones, que tampoco se pasa.
        let easy = WorkoutLibrary.fitted(whole, meters: 5000, p)
        #expect(easy.kind == .strides && easy.estimatedMeters <= 5300)
        // Los días que caben: ni 6 con 15 km ni solo 3 con 45.
        #expect(PlanBuilder.maxDays(history: history(weeklyKm: 15, longestKm: 6), today: today) == 3)
        #expect(PlanBuilder.maxDays(history: history(weeklyKm: 45, longestKm: 15), today: today) == 6)
    }
}
