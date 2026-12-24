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
        #expect(w.warmup != nil && w.title == "10K: estrategia")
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
        #expect(s.tips.contains { $0.contains("bebe en cada avituallamiento") })
    }
}
