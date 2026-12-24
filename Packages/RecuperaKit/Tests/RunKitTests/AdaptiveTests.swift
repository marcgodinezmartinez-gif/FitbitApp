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
        #expect(a.reason.contains("rojo (28 %)") && a.reason.hasSuffix("pasa al viernes.") && a.title.hasPrefix("Hoy, rodaje suave de"))
        let after = PlanAdapter.apply(a, to: plan)
        #expect(after.sessions(on: thursday).map(\.workout.kind) == [.easy])
        #expect(after.sessions(on: thursday)[0].workout.estimatedMeters <= 8000)
        let friday = thursday.adding(days: 1)
        #expect(after.sessions(on: friday).map(\.workout) == [quality.workout])
        // El mismo número de sesiones: nada se pierde ni se duplica.
        #expect(after.sessions.count == plan.sessions.count + 1)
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
        #expect(!PlanAdapter.proposals(plan: plan, runs: [run], today: thursday, recovery: 20, zone: .low, vdot: 45)
            .contains { $0.kind == .easierToday })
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
    }
}
