import Foundation
import Testing
@testable import RunKit
@testable import MetricsKit

@Suite struct AdaptiveTests {
    let created = LocalDate(year: 2026, month: 9, day: 30)   // miércoles
    let race = GoalRace(name: "10K", date: ISO8601DateFormatter().date(from: "2026-12-20T08:00:00Z")!, distanceM: 10_000)

    func history() -> RunHistory {
        var runs: [RunSummary] = []
        for w in 0..<6 {
            for (k, km) in [10.0, 8, 10].enumerated() {
                let date = created.adding(days: -7 * w - 2 * k - 1)
                runs.append(RunSummary(id: "r\(w)-\(k)", start: date.startDate(utcOffsetSeconds: 0).addingTimeInterval(8 * 3600),
                                       utcOffsetSeconds: 0, kind: .running, name: "Carrera", distanceM: km * 1000, movingS: km * 330,
                                       elapsedS: km * 330, bestEfforts: [:], paceCurve: [], powerCurve: [], sources: [.appleHealth],
                                       signature: ""))
            }
        }
        return RunHistory(summaries: runs)
    }

    func plan(days: Int = 4) -> TrainingPlan {
        PlanBuilder.build(goal: race, vdot: 45, history: history(), today: created, utcOffsetSeconds: 0, daysPerWeek: days, longRunWeekday: 7)
    }

    @Test func redRecoveryMakesTodayEasyAndMovesTheSession() throws {
        let plan = plan()
        let thursday = LocalDate(year: 2026, month: 10, day: 1)
        let quality = try #require(plan.sessions(on: thursday).first)
        #expect(quality.workout.kind.isQuality)
        let all = PlanAdapter.proposals(plan: plan, runs: [], today: thursday, recovery: 28, zone: .low, vdot: 45)
        let a = try #require(all.first { $0.kind == .easierToday })
        #expect(a.reason.contains("rojo (28 %)") && a.title.hasPrefix("Hoy, trote de") && a.title.hasSuffix("min muy suave"))
        // Lo que cambia cada día: el trote de hoy por la sesión, que pasa al viernes, y el rodaje del sábado se queda en descanso.
        let changes = a.changes(in: plan, from: thursday)
        #expect(changes.map(\.date) == [thursday, thursday.adding(days: 1), thursday.adding(days: 2)])
        #expect(changes.map(\.before?.kind) == [quality.workout.kind, nil, .easy])
        #expect(changes.map(\.after?.kind) == [.recovery, quality.workout.kind, nil])
        let after = PlanAdapter.apply(a, to: plan)
        #expect(after.sessions(on: thursday).map(\.workout.kind) == [.recovery])
        let friday = thursday.adding(days: 1), saturday = thursday.adding(days: 2)
        #expect(after.sessions(on: friday).map(\.workout) == [quality.workout])
        // El mismo número de sesiones: nada se pierde ni se duplica, y no hay más días ni más km que en el plan.
        #expect(after.sessions(on: saturday).isEmpty && after.sessions.count == plan.sessions.count)
        // Aplicarla dos veces da lo mismo.
        #expect(PlanAdapter.apply(a, to: after) == after)
        // Con la recuperación alta, nada.
        #expect(PlanAdapter.proposals(plan: plan, runs: [], today: thursday, recovery: 80, zone: .high, vdot: 45).isEmpty)
    }

    @Test func yellowRecoveryShortensTheQualitySession() throws {
        let plan = plan()
        let thursday = LocalDate(year: 2026, month: 10, day: 8)
        let quality = try #require(plan.sessions(on: thursday).first { $0.workout.kind.isQuality })
        let a = try #require(PlanAdapter.proposals(plan: plan, runs: [], today: thursday, recovery: 52, zone: .medium, vdot: 45)
            .first { $0.kind == .shorterToday })
        let after = PlanAdapter.apply(a, to: plan)
        let short = try #require(after.sessions(on: thursday).first)
        #expect(short.workout.kind == quality.workout.kind && short.workout.estimatedMeters < quality.workout.estimatedMeters)
        // Los mismos ritmos: solo cambia la cantidad.
        let fast = { (w: StructuredWorkout) in w.blocks.flatMap(\.steps).first { $0.purpose == .work }?.target }
        #expect(fast(short.workout) == fast(quality.workout))
    }

    @Test func doneOrRaceSessionsAreLeftAlone() {
        let plan = plan()
        let thursday = LocalDate(year: 2026, month: 10, day: 1)
        let run = RunSummary(id: "hecha", start: thursday.startDate(utcOffsetSeconds: 0).addingTimeInterval(8 * 3600), utcOffsetSeconds: 0,
                             kind: .running, name: "Carrera", distanceM: 9000, movingS: 3000, elapsedS: 3000, bestEfforts: [:],
                             paceCurve: [], powerCurve: [], sources: [.appleHealth], signature: "")
        #expect(!PlanAdapter.proposals(plan: plan, runs: [run.day], today: thursday, recovery: 20, zone: .low, vdot: 45)
            .contains { $0.kind == .easierToday })
    }

    /// Una vez aceptado el cambio de hoy, no se vuelve a recortar la misma sesión (7 → 5 → 3 → 2 repeticiones).
    @Test(arguments: [RecoveryZone.low, .medium]) func onlyOneChangeADay(zone: RecoveryZone) throws {
        let plan = plan()
        let thursday = LocalDate(year: 2026, month: 10, day: 8)
        func proposals(_ p: TrainingPlan, _ day: LocalDate) -> [PlanAdjustment] {
            PlanAdapter.proposals(plan: p, runs: [], today: day, recovery: 40, zone: zone, vdot: 45).filter { $0.affects(day) }
        }
        let a = try #require(proposals(plan, thursday).first)
        let after = PlanAdapter.apply(a, to: plan)
        #expect(proposals(after, thursday).isEmpty)
        // Si la sesión pasó al viernes, ese día vuelve a contar tu recuperación.
        if zone == .low { #expect(proposals(after, thursday.adding(days: 1)).first?.kind == .easierToday) }
        // Y los ritmos nuevos no borran la marca.
        let repace = try #require(PlanAdapter.proposals(plan: after, runs: [], today: thursday, recovery: 40, zone: zone, vdot: 47)
            .first { $0.kind == .repace })
        #expect(proposals(PlanAdapter.apply(repace, to: after), thursday).allSatisfy { $0.kind == .repace })
    }

    /// Con uno o varios rojos seguidos, en cualquier plan: hoy, un trote de media hora como mucho y siempre más corto que lo que
    /// tocaba; ni más días ni más km, sin juntar sesiones duras, nada duro en los dos días antes de la carrera y ninguna sesión que
    /// desaparezca sin decirlo.
    @Test(arguments: 3...6) func redDaysNeverAddLoad(days: Int) throws {
        func km(_ w: PlanWeek) -> Double { w.sessions.reduce(0) { $0 + $1.workout.estimatedMeters } / 1000 }
        func hardDays(_ p: TrainingPlan) -> Set<LocalDate> {
            Set(p.sessions.filter { $0.workout.kind.isQuality || $0.workout.kind == .long }.map(\.date))
        }
        let history = history()
        var checked = 0
        var problems: [String] = []
        for longDay in 1...7 {
            for raceShift in 0..<7 {
                var race = race
                race.date = race.date.addingTimeInterval(-Double(raceShift) * 86_400)
                let original = PlanBuilder.build(goal: race, vdot: 45, history: history, today: created, utcOffsetSeconds: 0,
                                                 daysPerWeek: days, longRunWeekday: longDay)
                let raceDay = try #require(original.sessions.last?.date)
                // Tres días seguidos en rojo, empezando cada 5 días: pasa por todos los días de la semana y todas las fases.
                for start in stride(from: 0, to: 80, by: 5) {
                    var plan = original
                    for k in 0..<3 {
                        let day = created.adding(days: start + k)
                        guard let a = PlanAdapter.proposals(plan: plan, runs: [], today: day, recovery: 20, zone: .low, vdot: nil)
                            .first(where: { $0.kind == .easierToday }) else { continue }
                        let after = PlanAdapter.apply(a, to: plan)
                        let week = try #require(plan.week(containing: day)), newWeek = try #require(after.week(containing: day))
                        func problem(_ text: String) { problems.append("\(text) (tirada \(longDay), carrera \(raceDay), \(day)): \(a.reason)") }
                        if newWeek.sessions.count > week.sessions.count { problem("más días") }
                        if km(newWeek) > km(week) + 0.26 { problem("más km") }
                        let hard = hardDays(after)
                        for d in hard.subtracting(hardDays(plan)) {
                            if hard.contains(d.adding(days: 1)) || hard.contains(d.adding(days: -1)) { problem("sesiones duras juntas") }
                            if raceDay.days(since: d) <= 2 { problem("sesión dura antes de la carrera") }
                        }
                        let before = plan.sessions(on: day)[0].workout
                        for jog in after.sessions(on: day).map(\.workout)
                        where jog.kind != .recovery || jog.estimatedSeconds > 30 * 60 || jog.estimatedSeconds >= before.estimatedSeconds
                            || jog.estimatedMeters >= before.estimatedMeters { problem("hoy, demasiado (\(jog.title) por \(before.title))") }
                        if before.kind.isQuality || before.kind == .long, !a.reason.contains("fuera esta semana"),
                           !after.sessions.contains(where: { $0.workout == before && $0.date > day }) { problem("se pierde una sesión") }
                        plan = after
                        checked += 1
                    }
                }
            }
        }
        #expect(problems.isEmpty, "\(problems.count) de \(checked): \(problems.prefix(3))")
        #expect(checked > 500)
    }

    /// Si la sesión ya venía de otro día, en rojo se descansa: no se suma otro rodaje en un día que era libre.
    @Test func aMovedSessionOnAnotherRedDayMeansRest() throws {
        var plan = plan(days: 3)   // martes calidad, jueves rodaje, domingo tirada
        let tuesday = LocalDate(year: 2026, month: 10, day: 6)
        let quality = plan.sessions(on: tuesday)[0].workout
        for (day, title, next) in [(tuesday, "Hoy, trote de", 7), (tuesday.adding(days: 1), "Hoy, descanso", 8), (tuesday.adding(days: 2), "Hoy, descanso", 9)] {
            let a = try #require(PlanAdapter.proposals(plan: plan, runs: [], today: day, recovery: 20, zone: .low, vdot: 45).first { $0.kind == .easierToday })
            #expect(a.title.hasPrefix(title))
            plan = PlanAdapter.apply(a, to: plan)
            #expect(plan.sessions(on: LocalDate(year: 2026, month: 10, day: next)).map(\.workout) == [quality])
        }
        #expect(plan.week(containing: tuesday)?.sessions.count == 3)
    }

    /// Hacerla otro día por tu cuenta es el motivo más normal para «saltársela».
    @Test func aSessionDoneOnAnotherDayIsNotProposedAgain() throws {
        let plan = plan(days: 3)
        let tuesday = LocalDate(year: 2026, month: 10, day: 6)
        let meters = plan.sessions(on: tuesday)[0].workout.estimatedMeters
        func moved(_ distance: Double, day: Int) -> Bool {
            PlanAdapter.proposals(plan: plan, runs: [RunDay(id: "x", date: tuesday.adding(days: day), distanceM: distance)], today: tuesday.adding(days: 1),
                                  recovery: 80, zone: .high, vdot: 45).contains { $0.kind == .moveMissed }
        }
        #expect(!moved(meters * 0.9, day: 1) && moved(meters * 0.4, day: 1))
        // Tampoco si la adelantaste a la víspera; dos días antes ya era otra cosa.
        #expect(!moved(meters * 0.9, day: -1) && moved(meters * 0.9, day: -2))
    }

    /// Da igual en qué orden aceptes los ritmos nuevos y recolocar la sesión: acaba con los ritmos nuevos.
    @Test func movedSessionsUseTheCurrentPaces() throws {
        let plan = plan(days: 3)
        let wednesday = LocalDate(year: 2026, month: 10, day: 7)
        func accept(_ kinds: [PlanAdjustment.Kind]) throws -> TrainingPlan {
            try kinds.reduce(plan) { p, kind in
                PlanAdapter.apply(try #require(PlanAdapter.proposals(plan: p, runs: [], today: wednesday, recovery: 80, zone: .high, vdot: 47)
                    .first { $0.kind == kind }), to: p)
            }
        }
        let a = try accept([.repace, .moveMissed]), b = try accept([.moveMissed, .repace])
        #expect(a.sessions(on: wednesday).map(\.workout) == b.sessions(on: wednesday).map(\.workout))
        #expect(!a.sessions(on: wednesday).isEmpty)
    }

    /// Lo que ya has hecho hoy no cambia de ritmos, ni la carrera recién corrida.
    @Test func newPacesLeaveWhatIsDoneAlone() throws {
        let plan = plan()
        let thursday = LocalDate(year: 2026, month: 10, day: 8)
        let run = RunDay(id: "x", date: thursday, distanceM: 12_000)
        let a = try #require(PlanAdapter.proposals(plan: plan, runs: [run], today: thursday, recovery: nil, zone: nil, vdot: 47).first { $0.kind == .repace })
        #expect(a.edits.allSatisfy { $0.date > thursday })
        let raceDay = LocalDate(year: 2026, month: 12, day: 20)
        #expect(PlanAdapter.proposals(plan: plan, runs: [RunDay(id: "r", date: raceDay, distanceM: 10_050)], today: raceDay, recovery: 20, zone: .low, vdot: 48).isEmpty)
        // Ni ritmos nuevos la mañana de la carrera.
        #expect(PlanAdapter.proposals(plan: plan, runs: [], today: raceDay, recovery: 90, zone: .high, vdot: 48).isEmpty)
    }

    /// Al editar la carrera (mismo día y distancia), sus ritmos cambian en lo que queda del plan.
    @Test func editingTheRaceUpdatesItsPaces() throws {
        let plan = plan()
        var goal = race
        goal.name = "10K de Valencia"
        goal.targetSeconds = 42 * 60
        #expect(!plan.isOutdated(for: goal, utcOffsetSeconds: 0))
        let today = LocalDate(year: 2026, month: 12, day: 1)
        let updated = PlanAdapter.updating(plan, goal: goal, today: today)
        #expect(updated.goal == goal && updated.sessions.last?.workout.title == "10K de Valencia" && updated.sessions.count == plan.sessions.count)
        #expect(PlanAdapter.paces(updated).race == 252)
        let changed = zip(plan.sessions, updated.sessions).filter { $0 != $1 }.map(\.1)
        #expect(changed.allSatisfy { $0.date >= today && ($0.workout.kind == .race || $0.workout.kind == .racePace) } && changed.count >= 2)
    }

    /// Con la misma carrera no cambia nada, sea cual sea la distancia; con un objetivo que se guardó mal leído, se arregla solo.
    @Test(arguments: [1000.0, 5000, 10_000, 21_097.5, 42_195]) func updatingWithTheSameRaceChangesNothing(meters: Double) {
        var goal = race
        goal.distanceM = meters
        let plan = PlanBuilder.build(goal: goal, vdot: 45, history: history(), today: created, utcOffsetSeconds: 0, daysPerWeek: 5, longRunWeekday: 7)
        #expect(plan.sessions.contains { $0.workout.kind == .race })
        #expect(PlanAdapter.updating(plan, goal: goal, today: created) == plan)
    }

    @Test func plansWithAMisreadTargetAreFixed() throws {
        var goal = race
        goal.distanceM = 21_097.5
        goal.targetSeconds = 105   // «1:45», leído como 1 min 45 s
        let good = PlanBuilder.build(goal: goal, vdot: 45, history: history(), today: created, utcOffsetSeconds: 0, daysPerWeek: 5, longRunWeekday: 7)
        let absurd = PaceSet(vdot: 45, racePace: 5)
        var old = good
        for w in old.weeks.indices {
            for i in old.weeks[w].sessions.indices {
                let workout = old.weeks[w].sessions[i].workout
                old.weeks[w].sessions[i].workout = WorkoutLibrary.rebuild(workout, absurd, goal: goal) ?? workout
            }
        }
        #expect(old != good && old.sessions.last?.workout.blocks.first?.steps.first?.expectedPace == 5)
        let fixed = PlanAdapter.updating(old, goal: goal, today: created)
        let paces = fixed.sessions.filter { $0.workout.kind == .race || $0.workout.kind == .racePace }
            .flatMap { $0.workout.blocks.flatMap(\.steps) }.filter { $0.purpose == .work }.map(\.expectedPace)
        #expect(!paces.isEmpty && paces.allSatisfy { abs($0 - 6300 / 21.0975) < 0.5 }, "\(paces)")
    }

    /// El día de la carrera no se toca nada, ni en planes de antes que tenían además un rodaje.
    @Test func nothingIsProposedOnRaceDay() {
        var plan = plan()
        let day = LocalDate(year: 2026, month: 12, day: 20)
        plan.weeks[plan.weeks.count - 1].sessions.insert(PlannedSession(date: day, workout: WorkoutLibrary.easy(meters: 6000, PaceSet(vdot: 45))), at: 0)
        #expect(plan.sessions(on: day).first?.workout.kind == .easy && plan.mainSession(on: day)?.workout.kind == .race)
        for zone in [RecoveryZone.low, .medium] {
            #expect(!PlanAdapter.proposals(plan: plan, runs: [], today: day, recovery: 30, zone: zone, vdot: 45).contains { $0.affects(day) })
        }
    }

    @Test func aRedDayTurnsAnEasyRunIntoAShorterJog() throws {
        let plan = plan(days: 5)   // en la fase base, el sábado, rodaje con progresiones
        for (day, kind) in [(LocalDate(year: 2026, month: 10, day: 7), SessionKind.easy), (LocalDate(year: 2026, month: 10, day: 10), .strides)] {
            let before = try #require(plan.sessions(on: day).first)
            #expect(before.workout.kind == kind)
            let a = try #require(PlanAdapter.proposals(plan: plan, runs: [], today: day, recovery: 20, zone: .low, vdot: 45)
                .first { $0.kind == .easierToday })
            let jog = try #require(PlanAdapter.apply(a, to: plan).sessions(on: day).first)
            #expect(jog.workout.kind == .recovery && jog.workout.estimatedSeconds < before.workout.estimatedSeconds)
        }
    }

    @Test func missedQualitySessionGoesToAFreeDay() throws {
        let plan = plan(days: 3)   // martes calidad, jueves suave, domingo tirada
        let tuesday = LocalDate(year: 2026, month: 10, day: 6)
        let missed = try #require(plan.sessions(on: tuesday).first)
        #expect(missed.workout.kind.isQuality)
        let wednesday = tuesday.adding(days: 1)
        let a = try #require(PlanAdapter.proposals(plan: plan, runs: [], today: wednesday, recovery: nil, zone: nil, vdot: 45)
            .first { $0.kind == .moveMissed })
        #expect(a.title.hasSuffix("hoy") && a.reason.contains("martes"))
        let after = PlanAdapter.apply(a, to: plan)
        #expect(after.sessions(on: tuesday).isEmpty && after.sessions(on: wednesday).map(\.workout) == [missed.workout])
        #expect(after.sessions.count == plan.sessions.count)
        #expect(a.affects(wednesday) && a.affects(tuesday) && !a.affects(wednesday.adding(days: 1)))
    }

    /// Lo que te saltaste no cae en un día en rojo ni en uno en el que ya has corrido; en amarillo, hoy va más corto.
    @Test func aMissedSessionRespectsTodaysRecovery() throws {
        let plan = plan(days: 3)
        let tuesday = LocalDate(year: 2026, month: 10, day: 6), wednesday = LocalDate(year: 2026, month: 10, day: 7)
        let friday = LocalDate(year: 2026, month: 10, day: 9)
        let missed = try #require(plan.sessions(on: tuesday).first)
        func moved(_ zone: RecoveryZone?, ran: Bool = false) throws -> (PlanAdjustment, PlannedSession) {
            let runs = ran ? [RunDay(id: "x", date: wednesday, distanceM: 3000)] : []
            let a = try #require(PlanAdapter.proposals(plan: plan, runs: runs, today: wednesday, recovery: 30, zone: zone, vdot: 45)
                .first { $0.kind == .moveMissed })
            return (a, try #require(a.edits.first?.replacement))
        }
        #expect(try moved(.low).1.date == friday && moved(.low).0.title.hasSuffix("el viernes"))
        #expect(try moved(.high, ran: true).1.date == friday)
        #expect(try moved(.high).1 == PlannedSession(date: wednesday, workout: missed.workout, adaptedOn: wednesday))
        let (a, short) = try moved(.medium)
        #expect(short.date == wednesday && short.workout.estimatedMeters < missed.workout.estimatedMeters && a.reason.contains("versión corta"))
        // Y, ya colocada en versión corta, no se vuelve a recortar.
        #expect(!PlanAdapter.proposals(plan: PlanAdapter.apply(a, to: plan), runs: [], today: wednesday, recovery: 50, zone: .medium, vdot: 45)
            .contains { $0.affects(wednesday) })
    }

    /// El VDOT sube y baja unas décimas: «Ahora no» vale hasta que cambie otro punto.
    @Test func dismissedPacesStayDismissedUntilTheVDOTMovesAgain() throws {
        let plan = plan()
        let today = LocalDate(year: 2026, month: 10, day: 20)
        func repace(_ v: Double) throws -> PlanAdjustment {
            try #require(PlanAdapter.proposals(plan: plan, runs: [], today: today, recovery: nil, zone: nil, vdot: v).first { $0.kind == .repace })
        }
        let ids: Set<String> = [try repace(46.6).id]
        #expect(try PlanAdapter.isDismissed(repace(46.6), ids: ids) && PlanAdapter.isDismissed(repace(46.9), ids: ids))
        #expect(try !PlanAdapter.isDismissed(repace(47.7), ids: ids) && !PlanAdapter.isDismissed(repace(43.9), ids: ids))
    }

    /// Los planes guardados antes de que existiera la marca se siguen leyendo.
    @Test func plansSavedBeforeStillDecode() throws {
        let plan = plan()
        let raw = try JSONEncoder().encode(plan)
        #expect(!String(decoding: raw, as: UTF8.self).contains("adaptedOn"))
        #expect(try JSONDecoder().decode(TrainingPlan.self, from: raw) == plan)
    }

    @Test func betterVDOTMakesTheRestOfThePlanFaster() throws {
        let plan = plan()
        let today = LocalDate(year: 2026, month: 10, day: 20)
        let a = try #require(PlanAdapter.proposals(plan: plan, runs: [], today: today, recovery: nil, zone: nil, vdot: 46.6)
            .first { $0.kind == .repace })
        #expect(a.title == "Ritmos al día: VDOT de 45,0 a 46,6" && a.reason.contains("más rápidos"))
        let after = PlanAdapter.apply(a, to: plan)
        #expect(after.vdot == 46.6)
        func easyPace(_ p: TrainingPlan, _ d: LocalDate) -> Double? {
            p.sessions.first { $0.date >= d && $0.workout.kind == .easy }?.workout.blocks.first?.steps.first?.target.paceFast
        }
        #expect((easyPace(after, today) ?? 0) < (easyPace(plan, today) ?? 0))
        // Lo pasado no cambia.
        #expect(after.sessions.filter { $0.date < today } == plan.sessions.filter { $0.date < today })
        // Por debajo del escalón, nada.
        #expect(!PlanAdapter.proposals(plan: plan, runs: [], today: today, recovery: nil, zone: nil, vdot: 45.6).contains { $0.kind == .repace })
    }

    @Test func workoutsRebuildWithTheirOwnNumbers() throws {
        let p = PaceSet(vdot: 50)
        for w in WorkoutLibrary.templates(vdot: 50) {
            #expect(WorkoutLibrary.rebuild(w, p) == w, "\(w.id)")
        }
        #expect(WorkoutLibrary.rebuild(WorkoutLibrary.race(race, p), p, goal: race) == WorkoutLibrary.race(race, p))
        #expect(WorkoutLibrary.shortened(WorkoutLibrary.intervals(reps: 6, meters: 1000, p), p)?.title == "4 × 1 km a ritmo I")
        #expect(WorkoutLibrary.shortened(WorkoutLibrary.tempo(minutes: 30, p), p)?.title == "Tempo de 20 min a ritmo umbral")
        #expect(WorkoutLibrary.shortened(WorkoutLibrary.marathonPace(meters: 12_000, p), p)?.title == "8 km a ritmo de maratón")
        #expect(WorkoutLibrary.shortened(WorkoutLibrary.easy(meters: 8000, p), p) == nil)
        // Lo que ya no se puede acortar.
        #expect(WorkoutLibrary.shortened(WorkoutLibrary.intervals(reps: 2, meters: 1000, p), p) == nil)
        #expect(WorkoutLibrary.shortened(WorkoutLibrary.tempo(minutes: 10, p), p) == nil)
    }
}
