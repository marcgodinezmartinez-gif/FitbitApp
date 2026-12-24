import Foundation
import Testing
@testable import RunKit
@testable import MetricsKit

@Suite struct StrategyTests {
    let date = ISO8601DateFormatter().date(from: "2026-12-20T08:00:00Z")!

    @Test func flatTenKWithACautiousStart() throws {
        let goal = GoalRace(name: "10K", date: date, distanceM: 10_000)
        let s = try #require(RaceStrategist.plan(goal: goal, vdot: 50))
        let prediction = try #require(RacePredictor.predict(race: goal, vdot: 50))
        #expect(!s.isUserTarget && abs(s.targetSeconds - prediction.totalSeconds) < 0.001)
        #expect(s.splits.count == 10 && abs((s.splits.last?.cumulativeSeconds ?? 0) - s.targetSeconds) < 0.5)
        #expect(s.splits[0].paceSeconds > s.splits[1].paceSeconds)
        #expect(s.splits.dropFirst().allSatisfy { abs($0.paceSeconds - s.splits[1].paceSeconds) < 0.001 })
        #expect(s.splits[0].note?.hasPrefix("Sal contenido") == true && s.splits.last?.note == "Lo que te quede.")
        // Dos tramos en el reloj: la salida y el resto.
        #expect(s.segments.map(\.fromKm) == [1, 2] && s.segments.map(\.toKm) == [1, 10])
        #expect(s.segments[1].label.hasPrefix("Km 2–10 · "))
        let w = s.workout(for: goal)
        #expect(w.kind == .race && abs(w.blocks.flatMap(\.steps).reduce(0) { $0 + $1.meters } - 10_000) < 0.5)
        // Sin calentamiento: se empieza al cruzar la salida.
        #expect(w.warmup == nil && w.title == "10K: estrategia" && !s.hasHills && s.tips.isEmpty)
        #expect(WorkoutLibrary.race(goal, PaceSet(vdot: 50)).warmup == nil)
    }

    /// Un «1:45» de una media guardado como 1 min 45 s son 1 h 45 min; un tiempo imposible no pone ritmos, ni aquí ni en el plan.
    @Test func impossibleTargetsAreReadAsHoursOrIgnored() throws {
        var goal = GoalRace(name: "Media", date: date, distanceM: 21_097.5)
        goal.targetSeconds = 105
        let s = try #require(RaceStrategist.plan(goal: goal, vdot: 50))
        #expect(s.isUserTarget && s.targetSeconds == 6300)
        goal.targetSeconds = 5
        let none = try #require(RaceStrategist.plan(goal: goal, vdot: 50))
        #expect(goal.target == nil && !none.isUserTarget && none.targetSeconds == none.predictedSeconds)
        let plan = PlanBuilder.build(goal: goal, vdot: 50, history: RunHistory(summaries: []), today: LocalDate(year: 2026, month: 10, day: 5),
                                     utcOffsetSeconds: 0, daysPerWeek: 4, longRunWeekday: 7)
        #expect(PlanAdapter.paces(plan).race > 200)
    }

    @Test func handwrittenTimesDependOnTheDistance() {
        #expect(RaceTime.parse("1:45:30", meters: 21_097.5) == 6330)
        #expect(RaceTime.parse("1:45", meters: 21_097.5) == 6300)
        #expect(RaceTime.parse("45:30", meters: 10_000) == 2730)
        #expect(RaceTime.parse("45", meters: 10_000) == 2700)
        #expect(RaceTime.parse("4", meters: 42_195) == 14_400)
        #expect(RaceTime.parse(" 3:29:59 ", meters: 42_195) == 12_599)
        for wrong in ["", "hola", "1:", "1:2:3:4", "0:10", "-45", "5:00:00"] { #expect(RaceTime.parse(wrong, meters: 10_000) == nil, "\(wrong)") }
        // Con punto o coma son horas y minutos, no hora y pico; también con letras y comillas.
        for same in ["1.45", "1,45", "1h45", "1 h 45 min", "1h45'", "1:45:00", "1.45.00", "105", "105 min"] {
            #expect(RaceTime.parse(same, meters: 21_097.5) == 6300, "\(same)")
        }
        #expect(RaceTime.parse("3.30", meters: 42_195) == 12_600 && RaceTime.parse("3h", meters: 42_195) == 10_800)
        for same in ["45.30", "45'30''", "45’30”", "45m30s", "45 min 30 s", "0:45:30"] { #expect(RaceTime.parse(same, meters: 10_000) == 2730, "\(same)") }
        #expect(RaceTime.parse("1h5", meters: 21_097.5) == 3900)
        // Ni se adivina «una hora y media» ni valen 75 minutos detrás de una hora.
        for unclear in ["1.5", "1,5", "1:5", "1:75", "1h75", "h", "'", ".", "45..30", "1e3"] { #expect(RaceTime.parse(unclear, meters: 21_097.5) == nil, "\(unclear)") }
    }

    @Test func yourTargetTimeIsWhatIsPaced() throws {
        var goal = GoalRace(name: "10K", date: date, distanceM: 10_000)
        goal.targetSeconds = 45 * 60
        let s = try #require(RaceStrategist.plan(goal: goal, vdot: 42))
        #expect(s.isUserTarget && abs((s.splits.last?.cumulativeSeconds ?? 0) - 2700) < 0.5 && abs(s.averagePace - 270) < 0.001)
        // A VDOT 42 el 10K sale en unos 48 min: el objetivo es ambicioso y se avisa.
        #expect(s.tips.contains { $0.contains("más rápido que lo que predice tu forma") })
    }

    @Test func marathonStartsWithTwoCautiousKilometres() throws {
        let goal = GoalRace(name: "Maratón", date: date, distanceM: 42_195)
        let s = try #require(RaceStrategist.plan(goal: goal, vdot: 48))
        #expect(s.splits.count == 43 && s.splits[0].paceSeconds > s.splits[1].paceSeconds && s.splits[1].paceSeconds > s.splits[2].paceSeconds)
        #expect(s.segments.first?.label.hasPrefix("Km 1–2") == true && s.segments.count == 2)
        #expect(abs((s.splits.last?.distanceM ?? 0) - 195) < 0.5)
        // Los 195 m finales: «Meta» en la tira, sin km 43 en el reloj, y el último empujón en el 42.
        #expect(s.splits.suffix(2).map(\.label) == ["42", "Meta"] && s.segments.last?.label.hasPrefix("Km 3–42 · ") == true)
        #expect(s.splits[41].note == "Lo que te quede." && s.splits[42].note == nil)
        #expect(abs(s.segments.reduce(0) { $0 + $1.distanceM } - 42_195) < 0.5)
    }

    /// Con cuestas al final, los metros sueltos no son un paso aparte del reloj, pero sí un trozo de más de medio km.
    @Test func looseMetresAtTheEnd() throws {
        func course(_ meters: Double) -> GoalRace {
            // Llano y los últimos 700 m cuesta arriba al 6 %.
            let points = stride(from: 0.0, through: meters, by: 50).map { CoursePoint(distanceM: $0, altitudeM: max(0, $0 - (meters - 700)) * 0.06) }
            return GoalRace(name: "Cuesta", date: date, distanceM: meters, elevationGainM: 42, profile: points)
        }
        let short = try #require(RaceStrategist.plan(goal: course(10_200), vdot: 50))
        #expect(short.splits.count == 11 && short.segments.last?.toKm == 10)
        let long = try #require(RaceStrategist.plan(goal: course(10_700), vdot: 50))
        #expect(long.segments.last?.label.hasPrefix("Últimos 700 m · ") == true && long.splits.last?.note == "Lo que te quede.")
    }

    /// Recorrido con la pendiente (en %) de cada km.
    private func course(_ grades: [Double], name: String = "Cuestas") -> GoalRace {
        var altitude = 100.0
        var points = [CoursePoint(distanceM: 0, altitudeM: altitude)]
        for (i, g) in grades.enumerated() {
            altitude += g * 10
            points.append(CoursePoint(distanceM: Double(i + 1) * 1000, altitudeM: altitude))
        }
        return GoalRace(name: name, date: date, distanceM: Double(grades.count) * 1000, elevationGainM: grades.filter { $0 > 0 }.reduce(0, +) * 10,
                        elevationLossM: -grades.filter { $0 < 0 }.reduce(0, +) * 10, profile: points)
    }

    /// Si el km 1 sube y el 2 baja, el reloj no puede pedir la media de los dos.
    @Test func aHillyStartIsNotAveraged() throws {
        let s = try #require(RaceStrategist.plan(goal: course([3, -3] + Array(repeating: 0, count: 19)), vdot: 45))
        #expect(s.segments.prefix(3).map(\.fromKm) == [1, 2, 3])
        #expect(s.segments[0].paceSeconds > s.segments[1].paceSeconds + 30)
    }

    /// En un maratón ondulado hay más tramos que pasos: ninguno se traga media carrera y el aviso nunca contradice el km a km.
    @Test(arguments: [40.0, 45, 60]) func aRollingMarathonKeepsShortSegments(vdot: Double) throws {
        let s = try #require(RaceStrategist.plan(goal: course((0..<42).map { $0.isMultiple(of: 2) ? 2 : -2 }), vdot: vdot))
        #expect(s.segments.count <= RaceStrategist.maxSegments && s.segments.allSatisfy { $0.toKm - $0.fromKm <= 3 })
        for seg in s.segments {
            for split in s.splits where (seg.fromKm...seg.toKm).contains(split.km) {
                #expect(split.paceSeconds >= seg.fastPace - 0.001 && split.paceSeconds <= seg.slowPace + 0.001)
            }
        }
        let steps = s.workout(for: course([0])).blocks[0].steps
        #expect(zip(steps, s.segments).allSatisfy { $0.target.paceFast == $1.fastPace - 5 && $0.target.paceSlow == $1.slowPace + 5 })
        #expect(s.segments.contains { $0.label.contains("–") && $0.label.split(separator: "·").last?.contains("–") == true })
    }

    /// El editor admite carreras desde 1 km.
    @Test func aKilometreHasAPrediction() throws {
        for (meters, vdot) in [(1000.0, 30.0), (1000, 50), (1050, 80), (1609, 50)] {
            let t = try #require(RunPhysiology.predictedSeconds(meters: meters, vdot: vdot))
            #expect(abs((RunPhysiology.vdot(meters: meters, seconds: t) ?? 0) - vdot) < 0.01)
        }
        let s = try #require(RaceStrategist.plan(goal: GoalRace(name: "", date: date, distanceM: 1000), vdot: 50))
        #expect(s.splits.count == 1 && s.segments.count == 1 && s.splits[0].label == "1")
        #expect(GoalRace(name: "", date: date, distanceM: 1000).title == "Carrera objetivo")
    }

    /// Si el primer km baja, sigue mandando salir contenido.
    @Test func aDownhillStartStillAsksForPatience() throws {
        let points = (0...100).map { CoursePoint(distanceM: Double($0) * 50, altitudeM: max(0, 40 - Double($0) * 2)) }
        let goal = GoalRace(name: "5K", date: date, distanceM: 5000, elevationLossM: 40, profile: points)
        let s = try #require(RaceStrategist.plan(goal: goal, vdot: 50))
        #expect(s.hasHills && s.splits[0].gradePct <= -2 && s.splits[0].note?.hasPrefix("Sal contenido aunque baje") == true)
    }

    @Test func hillsSlowTheClimbsAndSpeedTheDescents() throws {
        // 10 km llanos salvo una subida del 4 % en los km 3–4 y una bajada igual en los km 6–7.
        var profile: [CoursePoint] = []
        var alt = 100.0
        for i in 0...200 {
            let m = Double(i) * 50
            profile.append(CoursePoint(distanceM: m, altitudeM: alt))
            if m >= 2000 && m < 4000 { alt += 2 } else if m >= 5000 && m < 7000 { alt -= 2 }
        }
        let goal = GoalRace(name: "Trail urbano", date: date, distanceM: 10_000, elevationGainM: 80, elevationLossM: 80, profile: profile)
        let s = try #require(RaceStrategist.plan(goal: goal, vdot: 50))
        let flat = s.splits[1].paceSeconds
        #expect(s.splits[2].paceSeconds > flat + 10 && s.splits[5].paceSeconds < flat - 5)
        #expect(s.splits[2].note?.hasPrefix("Subida") == true && s.splits[5].note?.hasPrefix("Bajada") == true)
        #expect(abs((s.splits.last?.cumulativeSeconds ?? 0) - s.targetSeconds) < 0.5)
        #expect(s.segments.count >= 4 && s.segments.count <= RaceStrategist.maxSegments)
        #expect(abs(s.segments.reduce(0) { $0 + $1.distanceM } - 10_000) < 0.5)
        #expect(s.tips.contains { $0.hasPrefix("En las subidas") })
    }

    @Test func heatAddsADrinkingTip() throws {
        var goal = GoalRace(name: "Media", date: date, distanceM: 21_097.5)
        goal.temperatureC = 27
        goal.humidityPct = 70
        let s = try #require(RaceStrategist.plan(goal: goal, vdot: 50))
        #expect(s.tips.contains { $0.hasPrefix("Con el calor previsto ya se cuenta") && $0.contains("bebe en cada avituallamiento") })
        // Tu objetivo no descuenta el calor: no se dice que ya va incluido.
        goal.targetSeconds = 100 * 60
        goal.elevationGainM = 120
        let own = try #require(RaceStrategist.plan(goal: goal, vdot: 50))
        #expect(own.tips.contains { $0.contains("tu objetivo no lo descuenta") } && !own.tips.contains { $0.contains("ya se cuenta") })
        #expect(own.tips.contains { $0.hasPrefix("Sin el GPX") })
    }
}
