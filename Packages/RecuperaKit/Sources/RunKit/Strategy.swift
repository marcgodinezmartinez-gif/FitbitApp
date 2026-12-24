import Foundation
import MetricsKit

/// Un km del plan de carrera.
public struct StrategySplit: Sendable, Hashable, Identifiable {
    public var km: Int
    public var distanceM: Double
    public var gradePct: Double
    /// Ritmo objetivo (s/km).
    public var paceSeconds: Double
    /// Tiempo de paso al final del km.
    public var cumulativeSeconds: Double
    /// Qué hacer en ese km: salida, subida, bajada o final.
    public var note: String?
    public var id: Int { km }
}

/// Tramos seguidos con el mismo ritmo: los pasos del entreno del Apple Watch.
public struct StrategySegment: Sendable, Hashable, Identifiable {
    public var fromKm: Int
    public var toKm: Int
    public var distanceM: Double
    public var paceSeconds: Double
    public var label: String
    public var id: Int { fromKm }
}

/// Cómo correr tu carrera objetivo (doc. 18 §7): el ritmo de cada km a esfuerzo constante con el desnivel del recorrido y
/// el calor del día, una salida prudente, los tiempos de paso y el entreno para el Watch.
public struct RaceStrategy: Sendable, Hashable {
    /// Tiempo final que persigue (tu objetivo o la predicción).
    public var targetSeconds: Double
    /// Si el tiempo es tu objetivo (si no, la predicción).
    public var isUserTarget: Bool
    public var predictedSeconds: Double
    public var averagePace: Double
    public var splits: [StrategySplit]
    public var segments: [StrategySegment]
    public var tips: [String]

    /// El entreno para el Apple Watch: calentamiento y un paso por tramo con su aviso de ritmo.
    public func workout(for goal: GoalRace) -> StructuredWorkout {
        let steps = segments.map {
            WorkoutStepPlan(.work, .distance($0.distanceM), .pace($0.paceSeconds, margin: 5), label: $0.label, expectedPace: $0.paceSeconds)
        }
        return StructuredWorkout(id: "race-strategy-\(Int(goal.distanceM))", kind: .race,
                                 title: (goal.name.isEmpty ? "Carrera" : goal.name) + ": estrategia",
                                 purpose: "El ritmo de cada tramo a esfuerzo constante; el reloj avisa si te sales.",
                                 warmup: WorkoutStepPlan(.warmup, .time(600), .none, label: "Calentamiento", expectedPace: averagePace + 60),
                                 blocks: [WorkoutBlockPlan(steps: steps)])
    }
}

public enum RaceStrategist {
    /// Lo más que se aparta un km del ritmo de su tramo para seguir en el mismo paso del reloj.
    static let segmentTolerance = 4.0
    /// Pasos como mucho en el entreno del reloj.
    static let maxSegments = 20

    public static func plan(goal: GoalRace, vdot: Double) -> RaceStrategy? {
        guard let prediction = RacePredictor.predict(race: goal, vdot: vdot), goal.distanceM >= 1000 else { return nil }
        let target = goal.targetSeconds ?? prediction.totalSeconds

        // Kilómetros con su coste relativo: el del recorrido (GPX) o llano.
        var kms: [(distance: Double, grade: Double, weight: Double)] = []
        if !prediction.splits.isEmpty {
            let mean = prediction.totalSeconds / goal.distanceM * 1000
            kms = prediction.splits.map { ($0.distanceM, $0.gradePct, $0.paceSeconds / mean) }
        } else {
            var start = 0.0
            while start < goal.distanceM - 1 {
                let d = min(1000, goal.distanceM - start)
                kms.append((d, 0, 1))
                start += d
            }
        }
        // Salida prudente: el primer km (los dos primeros en media maratón y maratón) algo más lento.
        let long = goal.distanceM >= 20_000
        let caution: [Double] = long ? [1.025, 1.012] : [1.015]
        for (i, c) in caution.enumerated() where kms.indices.contains(i) { kms[i].weight *= c }
        // Se reparte el tiempo objetivo en proporción al coste de cada km.
        let units = kms.reduce(0) { $0 + $1.distance / 1000 * $1.weight }
        let base = target / units

        var splits: [StrategySplit] = []
        var cumulative = 0.0
        for (i, k) in kms.enumerated() {
            let pace = base * k.weight
            cumulative += pace * k.distance / 1000
            var note: String?
            if i == 0 { note = "Sal contenido: lo que ganas aquí lo pagas al final." }
            if k.grade >= 2 { note = "Subida: mantén el esfuerzo, no el ritmo." }
            if k.grade <= -2 { note = "Bajada: suelta las piernas sin frenar." }
            if i == kms.count - 1 && kms.count > 2 { note = "Lo que te quede." }
            splits.append(StrategySplit(km: i + 1, distanceM: k.distance, gradePct: k.grade, paceSeconds: pace,
                                        cumulativeSeconds: cumulative, note: note))
        }

        var tips: [String] = []
        if goal.targetSeconds != nil {
            let gap = (prediction.totalSeconds - target) / prediction.totalSeconds * 100
            if gap > 2 {
                tips.append("Tu objetivo es un \(Int(gap.rounded())) % más rápido que lo que predice tu forma: si a mitad vas justo, levanta el pie.")
            } else if gap < -3 {
                tips.append("Tu forma da para algo más que tu objetivo: si vas sobrado a falta de un cuarto, aprieta.")
            }
        }
        if prediction.heatSlowdownPct >= 1 {
            tips.append("Con el calor previsto ya se cuenta un \(Int(prediction.heatSlowdownPct.rounded())) % más lento: bebe en cada avituallamiento.")
        }
        if prediction.tooHot { tips.append("Demasiado calor para ir a tope: corre por sensaciones.") }
        if splits.contains(where: { $0.gradePct >= 2 }) {
            tips.append("En las subidas el ritmo baja a propósito: el reloj avisa por tramos, no te asustes.")
        }

        return RaceStrategy(targetSeconds: target, isUserTarget: goal.targetSeconds != nil, predictedSeconds: prediction.totalSeconds,
                            averagePace: target / goal.distanceM * 1000, splits: splits,
                            segments: segments(splits, cautious: caution.count), tips: tips)
    }

    /// Tramos para el reloj: la salida prudente aparte y, después, los kms seguidos con ritmos parecidos (como mucho
    /// `maxSegments` tramos).
    static func segments(_ splits: [StrategySplit], cautious: Int) -> [StrategySegment] {
        let first = min(cautious, splits.count)
        var groups: [[StrategySplit]] = first > 0 ? [Array(splits.prefix(first))] : []
        let fixed = groups.count
        for s in splits.dropFirst(first) {
            if groups.count > fixed, let last = groups.last, abs(s.paceSeconds - mean(last)) <= segmentTolerance {
                groups[groups.count - 1].append(s)
            } else {
                groups.append([s])
            }
        }
        // Si quedan demasiados, se juntan los dos vecinos más parecidos (sin tocar la salida).
        while groups.count > maxSegments, groups.count - fixed >= 2 {
            var best = fixed
            var bestDiff = Double.infinity
            for i in fixed..<(groups.count - 1) {
                let d = abs(mean(groups[i]) - mean(groups[i + 1]))
                if d < bestDiff {
                    bestDiff = d
                    best = i
                }
            }
            groups[best] += groups[best + 1]
            groups.remove(at: best + 1)
        }
        return groups.map { g in
            let from = g.first?.km ?? 1, to = g.last?.km ?? from
            let pace = mean(g)
            let km = from == to ? "Km \(from)" : "Km \(from)–\(to)"
            return StrategySegment(fromKm: from, toKm: to, distanceM: g.reduce(0) { $0 + $1.distanceM }, paceSeconds: pace,
                                   label: "\(km) · \(paceText(pace))")
        }
    }

    static func mean(_ g: [StrategySplit]) -> Double {
        let d = g.reduce(0) { $0 + $1.distanceM }
        return d > 0 ? g.reduce(0) { $0 + $1.paceSeconds * $1.distanceM } / d : 0
    }

    static func paceText(_ s: Double) -> String {
        let t = Int(s.rounded())
        return String(format: "%d:%02d", t / 60, t % 60)
    }
}
