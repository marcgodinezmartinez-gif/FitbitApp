import Foundation
import Testing
@testable import RunKit
@testable import MetricsKit

/// Si el Apple Watch se ha quedado atrás desde la última vez que le mandaste el plan.
@Suite struct WatchPlanTests {
    let utc = TimeZone(identifier: "UTC")!
    let today = LocalDate(year: 2026, month: 12, day: 9)   // miércoles
    let raceDay = LocalDate(year: 2026, month: 12, day: 20)
    var race: GoalRace {
        GoalRace(name: "10K", date: raceDay.startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600), distanceM: 10_000, utcOffsetSeconds: 0)
    }

    /// Con unos 40 km por semana: con muy pocos, el plan no lleva sesiones a ritmo de carrera.
    func plan(for race: GoalRace) -> TrainingPlan {
        let start = today.adding(days: -30)
        let runs = (1...35).filter { $0 % 7 < 4 }.map { k in
            RunSummary(id: "r\(k)", start: start.adding(days: -k).startDate(utcOffsetSeconds: 0).addingTimeInterval(8 * 3600), utcOffsetSeconds: 0,
                       kind: .running, name: "Carrera", distanceM: 10_000, movingS: 3300, elapsedS: 3300, bestEfforts: [:], paceCurve: [],
                       powerCurve: [], sources: [.appleHealth], signature: "")
        }
        return PlanBuilder.build(goal: race, vdot: 45, history: RunHistory(summaries: runs), today: start, utcOffsetSeconds: 0,
                                 daysPerWeek: 4, longRunWeekday: 7)
    }

    /// Como queda al mandar las dos próximas semanas y la estrategia.
    func sent(_ plan: TrainingPlan, _ race: GoalRace, vdot: Double = 45, runs: [RunDay] = []) throws -> WatchPlan {
        var watch = WatchPlan(race: .init(goal: race, seconds: try #require(RaceStrategist.plan(goal: race, vdot: vdot)).targetSeconds))
        let last = today.adding(days: 13)
        watch.set(WatchPlan.sessions(of: plan, today: today, through: last, raceDay: raceDay, runs: runs), from: today, through: last, today: today)
        return watch
    }

    func changes(_ watch: WatchPlan, _ plan: TrainingPlan?, _ race: GoalRace?, vdot: Double? = 45, runs: [RunDay] = [], on day: LocalDate? = nil,
                 zone: TimeZone? = nil, todayOnly: Bool = false) -> Set<WatchPlan.Part> {
        watch.changes(plan: plan, goal: race, vdot: vdot, runs: runs, today: day ?? today, zone: zone ?? utc, todayOnly: todayOnly)
    }

    @Test func nothingToSayWhileNothingChanges() throws {
        let plan = plan(for: race)
        let watch = try sent(plan, race)
        // Dos semanas: también los días sin sesión, y el de la carrera sin la suya (va la estrategia).
        #expect(watch.days.count == 14 && watch.days.contains { $0.workouts.isEmpty })
        #expect(watch.days.first { $0.date == raceDay }?.workouts.isEmpty == true)
        for day in 0...20 { #expect(changes(watch, plan, race, on: today.adding(days: day)).isEmpty, "a los \(day) días") }
        // Ni al guardarlo y leerlo, ni si nunca se ha mandado nada.
        let read = try JSONDecoder().decode(WatchPlan.self, from: JSONEncoder().encode(watch))
        #expect(read == watch && changes(read, plan, race).isEmpty)
        #expect(changes(WatchPlan(), plan, race).isEmpty && WatchPlan().isEmpty && !watch.isEmpty)
    }

    @Test func aMovedSessionIsNoticedUntilItsDayPasses() throws {
        let plan = plan(for: race)
        let watch = try sent(plan, race)
        let friday = today.adding(days: 2)
        let session = try #require(plan.sessions.first { $0.date > today })
        #expect(session.date == today.adding(days: 1) && plan.sessions(on: friday).isEmpty)
        let moved = PlanAdapter.apply(PlanAdjustment(kind: .easierToday, title: "", reason: "", edits: [
            PlanEdit(date: session.date, workoutID: session.workout.id, replacement: PlannedSession(date: friday, workout: session.workout, adaptedOn: today)),
        ], id: "x"), to: plan)
        #expect(changes(watch, moved, race) == [.plan])
        // Sigue pendiente al día siguiente, no solo el día del cambio; en Hoy, solo si es lo de hoy.
        #expect(changes(watch, moved, race, on: friday) == [.plan] && changes(watch, moved, race, on: friday, todayOnly: true) == [.plan])
        #expect(changes(watch, moved, race, todayOnly: true).isEmpty)
        #expect(changes(watch, moved, race, on: friday.adding(days: 1)).isEmpty)
        // Deshecho, no hay nada que mandar. Y si ese día ya has corrido, tampoco.
        #expect(changes(watch, plan, race).isEmpty)
        #expect(changes(watch, moved, race, runs: [RunDay(id: "r", date: friday, distanceM: 5000)], on: friday).isEmpty)
        // Que hoy ya hayas corrido no es un cambio.
        #expect(changes(watch, plan, race, runs: [RunDay(id: "r", date: today, distanceM: 5000)]).isEmpty)
    }

    @Test func editingTheRaceLeavesTheWatchBehind() throws {
        let plan = plan(for: race)
        let watch = try sent(plan, race)
        // Un objetivo nuevo: otra estrategia y otros ritmos en las sesiones a ritmo de carrera.
        var faster = race
        faster.targetSeconds = 42 * 60
        #expect(changes(watch, PlanAdapter.updating(plan, goal: faster, today: today), faster) == [.plan, .strategy])
        // La hora, el nombre o el recorrido también cambian lo que lleva el reloj; de dónde sale la previsión, no.
        for edit in [{ $0.date += 1800 }, { $0.name = "10K de Valencia" }, { $0.elevationGainM = 120; $0.elevationLossM = 120 }] as [(inout GoalRace) -> Void] {
            var other = race
            edit(&other)
            #expect(changes(watch, plan, other).contains(.strategy))
        }
        var same = race
        same.weatherSource = "previsión"
        #expect(changes(watch, plan, same).isEmpty)
        // Aplazada: la estrategia sigue en el día de antes, aunque la carrera ya no esté en las dos semanas que se mandan.
        var later = race
        later.date += 35 * 86_400
        #expect(changes(watch, plan, later).contains(.strategy))
        // Adelantada a un día en el que el reloj lleva una sesión del plan.
        var sooner = race
        let session = try #require(plan.sessions.first { $0.date > today })
        sooner.date = session.date.startDate(utcOffsetSeconds: 0).addingTimeInterval(9 * 3600)
        #expect(changes(watch, plan, sooner) == [.plan, .strategy])
        // Sin plan, solo la estrategia; sin carrera, nada que mandar.
        #expect(changes(WatchPlan(race: watch.race), nil, faster) == [.strategy] && changes(WatchPlan(race: watch.race), nil, nil).isEmpty)
    }

    /// Cerrar el aviso lo da por bueno; desde Hoy, solo lo de hoy, que es lo que se ve allí.
    @Test func closingTheReminderSettlesWhatWasShown() throws {
        let plan = plan(for: race)
        let session = try #require(plan.sessions.first { $0.date > today })
        let day = session.date, later = try #require(plan.sessions.first { $0.date > day && $0.date < raceDay })
        let edited = PlanAdapter.apply(PlanAdjustment(kind: .easierToday, title: "", reason: "", edits: [session, later].map {
            PlanEdit(date: $0.date, workoutID: $0.workout.id, replacement: nil)
        }, id: "x"), to: plan)
        var faster = race
        faster.targetSeconds = 42 * 60
        func closed(todayOnly: Bool, on date: LocalDate) throws -> WatchPlan {
            var watch = try sent(plan, race)
            watch.settle(plan: edited, goal: faster, vdot: 45, runs: [], today: date, zone: utc, todayOnly: todayOnly)
            return watch
        }
        #expect(changes(try sent(plan, race), edited, faster, on: day) == [.plan, .strategy])
        #expect(changes(try closed(todayOnly: false, on: day), edited, faster, on: day).isEmpty)
        // Desde Hoy queda lo de los otros días y la estrategia…
        let home = try closed(todayOnly: true, on: day)
        #expect(changes(home, edited, faster, on: day) == [.plan, .strategy] && changes(home, edited, faster, on: day, todayOnly: true).isEmpty)
        // … salvo el día de la carrera, cuando la estrategia es lo de hoy.
        #expect(changes(try closed(todayOnly: true, on: raceDay), edited, faster, on: raceDay).isEmpty)
        // Y si luego deshaces el cambio, vuelve a avisar.
        #expect(changes(try closed(todayOnly: false, on: day), plan, faster, on: day) == [.plan])
        // Nada que dar por bueno si no se mandó nada.
        var empty = WatchPlan()
        empty.settle(plan: edited, goal: faster, vdot: 45, runs: [], today: day, zone: utc)
        #expect(empty.isEmpty)
    }

    @Test func aFewTenthsOfFormAreNotAChange() throws {
        let plan = plan(for: race)
        let watch = try sent(plan, race)
        #expect(changes(watch, plan, race, vdot: 45.4).isEmpty && changes(watch, plan, race, vdot: 47) == [.strategy])
        // Desde Hoy, sin haber calculado aún tu forma, no se inventa un cambio.
        #expect(changes(watch, plan, race, vdot: nil).isEmpty)
        // Con objetivo propio, tu forma no cambia los ritmos.
        var target = race
        target.targetSeconds = 45 * 60
        #expect(changes(try sent(plan, target), plan, target, vdot: 50).isEmpty)
    }

    /// Con el plan rehecho y una forma casi igual, un trote por pulso se ve igual en el reloj: el ritmo que la app le calcula no se manda.
    @Test func aPaceTheWatchDoesNotShowIsNotAChange() throws {
        func plan(_ workout: (PaceSet) -> StructuredWorkout, vdot: Double) -> TrainingPlan {
            var plan = self.plan(for: race)
            for w in plan.weeks.indices {
                for i in plan.weeks[w].sessions.indices { plan.weeks[w].sessions[i].workout = workout(PaceSet(vdot: vdot)) }
            }
            return plan
        }
        func jog(_ p: PaceSet) -> StructuredWorkout { WorkoutLibrary.recovery(minutes: 30, p) }
        func run(_ p: PaceSet) -> StructuredWorkout { WorkoutLibrary.easy(meters: 8000, p) }
        let watch = try sent(plan(jog, vdot: 45), race)
        #expect(jog(PaceSet(vdot: 45)) != jog(PaceSet(vdot: 45.2)) && changes(watch, plan(jog, vdot: 45.2), race).isEmpty)
        // Más minutos, otra sesión o un ritmo que sí se manda son otra cosa.
        #expect(changes(watch, plan({ WorkoutLibrary.recovery(minutes: 35, $0) }, vdot: 45), race) == [.plan])
        #expect(changes(watch, plan(run, vdot: 45), race) == [.plan])
        #expect(changes(try sent(plan(run, vdot: 45), race), plan(run, vdot: 45.2), race) == [.plan])
    }

    @Test func travellingIsNotAChange() throws {
        let plan = plan(for: race)
        let watch = try sent(plan, race)
        let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        #expect(changes(watch, plan, race.moved(to: tokyo), zone: tokyo).isEmpty)
    }

    /// Corrida la carrera, poner la siguiente no avisa por una estrategia que ya no está en el reloj, ni al cerrar otro aviso se apunta.
    @Test func theNextRaceIsNotBehindTheLastOne() throws {
        let plan = plan(for: race), after = raceDay.adding(days: 4)
        var next = race
        next.date += 84 * 86_400
        let watch = try sent(plan, race)
        #expect(changes(watch, nil, next, on: raceDay.adding(days: -1)) == [.plan, .strategy])
        #expect(changes(watch, nil, next, on: after).isEmpty)
        var closed = watch
        closed.settle(plan: nil, goal: next, vdot: 45, runs: [], today: after, zone: utc)
        #expect(closed.race == nil && changes(closed, nil, next, vdot: 50, on: after).isEmpty)
        // Tampoco esa misma tarde, en cuanto la has corrido.
        let ran = [RunDay(id: "c", date: raceDay, distanceM: 10_050)]
        #expect(changes(watch, nil, next, runs: ran, on: raceDay).isEmpty)
        closed = watch
        closed.settle(plan: nil, goal: next, vdot: 45, runs: ran, today: raceDay, zone: utc)
        #expect(closed.race == nil)
        // Un calentamiento de 2 km no es la carrera: si hoy la cambias de hora o la pasas a mañana, el reloj sí se queda atrás.
        let jog = [RunDay(id: "t", date: raceDay, distanceM: 2000)]
        for delay: Double in [2 * 3600, 86_400] {
            var later = race
            later.date += delay
            #expect(changes(watch, nil, later, runs: jog, on: raceDay) == [.strategy] && changes(watch, nil, later, runs: ran, on: raceDay).isEmpty)
        }
    }

    /// Lo que mandó una versión que no lo apuntaba, reconocido en el reloj por el día y el nombre.
    @Test func whatAnOlderVersionSentIsRecognised() throws {
        let plan = plan(for: race), last = today.adding(days: 13)
        let sent = WatchPlan.sessions(of: plan, today: today, through: last, raceDay: raceDay, runs: [])
        let onWatch = sent.map { (date: $0.date, title: $0.workout.title) }
        func found(_ items: [(date: LocalDate, title: String)], strategy: LocalDate?, vdot: Double? = 45) -> WatchPlan {
            WatchPlan(found: items, strategyOn: strategy, plan: plan, goal: race, vdot: vdot, today: today, zone: utc)
        }
        let watch = found(onWatch, strategy: raceDay)
        #expect(sent.count >= 5 && changes(watch, plan, race).isEmpty)
        // Al rehacer el plan o aplazar la carrera, avisa.
        let other = PlanBuilder.build(goal: race, vdot: 45, history: RunHistory(summaries: []), today: today, utcOffsetSeconds: 0, daysPerWeek: 3, longRunWeekday: 6)
        var later = race
        later.date += 7 * 86_400
        #expect(changes(watch, other, race) == [.plan] && changes(watch, plan, later).contains(.strategy))
        // Si ya iba por detrás (otra sesión ese día, una de un día que se ha quedado libre o la estrategia de otra fecha), también.
        var old = onWatch
        old[0].title = "Otra cosa"
        #expect(changes(found(old, strategy: nil), plan, race) == [.plan])
        let free = try #require((1...10).map { today.adding(days: $0) }.first { day in !plan.sessions.contains { $0.date == day } })
        #expect(changes(found(onWatch + [(free, onWatch[0].title)], strategy: nil), plan, race) == [.plan])
        #expect(changes(found([], strategy: raceDay.adding(days: -7)), plan, race) == [.strategy])
        // Una sola sesión en el reloj no obliga a llevar las demás, y sin nada no hay nada que vigilar.
        #expect(changes(found([onWatch[1]], strategy: nil), plan, race).isEmpty && found([], strategy: nil).isEmpty)
        // Los descansos también se conocen: si después recolocas una sesión en uno, el reloj no la lleva.
        let first = sent[0]
        let moved = PlanAdapter.apply(PlanAdjustment(kind: .easierToday, title: "", reason: "", edits: [
            PlanEdit(date: first.date, workoutID: first.workout.id, replacement: PlannedSession(date: free, workout: first.workout, adaptedOn: today)),
        ], id: "x"), to: plan)
        #expect(changes(watch, moved, race) == [.plan] && changes(watch, moved, race, on: free, todayOnly: true) == [.plan])
        // Con solo dos sueltas en el reloj, de los demás días no se sabe: ni avisa ni lo da por mandado.
        let loose = found([onWatch[1], onWatch[3]], strategy: nil)
        #expect(loose.days.count == 2 && changes(loose, moved, race).isEmpty && loose.isUnsure(before: plan, after: moved, today: today))
        // Reconocida desde Hoy, sin saber aún tu forma, la estrategia no parece otra al calcularla; desde entonces sí se vigila.
        var early = found(onWatch, strategy: raceDay, vdot: nil)
        #expect(changes(early, plan, race, vdot: 47).isEmpty && !early.learn(vdot: nil) && early.learn(vdot: 47) && !early.learn(vdot: 50))
        #expect(changes(early, plan, race, vdot: 47).isEmpty && changes(early, plan, race, vdot: 45) == [.strategy])
    }

    /// Tras un cambio se ofrece mandarlo si cae en un día del que no se sabe qué lleva el reloj, y no si es de después de lo que se manda.
    @Test func aChangeOnAnUnknownDayCanBeSent() throws {
        let plan = plan(for: race), watch = try sent(plan, race)
        func shorter(_ date: LocalDate) throws -> TrainingPlan {
            let session = try #require(plan.sessions.first { $0.date == date })
            return PlanAdapter.apply(PlanAdjustment(kind: .easierToday, title: "", reason: "", edits: [
                PlanEdit(date: date, workoutID: session.workout.id, replacement: nil),
            ], id: "x"), to: plan)
        }
        let tomorrow = today.adding(days: 1), next = try #require(plan.sessions.first { $0.date > tomorrow }).date
        let changed = try shorter(tomorrow), changedNext = try shorter(next)
        #expect(!watch.isUnsure(before: plan, after: plan, today: today) && !watch.isUnsure(before: plan, after: changed, today: today))
        #expect(WatchPlan().isUnsure(before: plan, after: changed, today: today))
        // Con una sola sesión mandada, según el día.
        var one = WatchPlan()
        one.set(plan.sessions(on: tomorrow), from: tomorrow, through: tomorrow, today: today)
        #expect(!one.isUnsure(before: plan, after: changed, today: today) && one.isUnsure(before: plan, after: changedNext, today: today))
        // Ni lo pasado ni lo que queda para más adelante.
        #expect(!WatchPlan().isUnsure(before: plan, after: changed, today: today.adding(days: 2)))
        #expect(!WatchPlan().isUnsure(before: plan, after: changed, today: today.adding(days: -13)))
    }

    /// Una sola sesión mandada desde su detalle: solo se vigila ese día.
    @Test func aSingleSessionOnlyCoversItsDay() throws {
        let plan = plan(for: race)
        let session = try #require(plan.sessions.first { $0.date > today })
        var watch = WatchPlan()
        watch.set([session], from: session.date, through: session.date, today: today)
        #expect(watch.days.count == 1 && changes(watch, plan, race).isEmpty)
        let shorter = PlannedSession(date: session.date, workout: WorkoutLibrary.recovery(minutes: 20, PaceSet(vdot: 45)))
        let edited = PlanAdapter.apply(PlanAdjustment(kind: .easierToday, title: "", reason: "", edits: [
            PlanEdit(date: session.date, workoutID: session.workout.id, replacement: shorter),
        ], id: "x"), to: plan)
        #expect(changes(watch, edited, race) == [.plan])
        // Mandada otra vez, ya está; y sobre un envío completo, cambia solo ese día.
        watch.set([shorter], from: session.date, through: session.date, today: today)
        #expect(changes(watch, edited, race).isEmpty)
        var all = try sent(plan, race)
        all.set([shorter], from: session.date, through: session.date, today: today)
        #expect(all.days.count == 14 && changes(all, edited, race).isEmpty && changes(all, plan, race) == [.plan])
    }
}
