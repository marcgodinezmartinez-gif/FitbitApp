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

    /// Los metros sueltos del final (los 195 de un maratón).
    public var isTail: Bool { distanceM < 950 }
    /// «7» o, en los metros sueltos del final, «Meta».
    public var label: String { isTail ? "Meta" : "\(km)" }
}

/// Tramos seguidos con el mismo ritmo: los pasos del entreno del Apple Watch.
public struct StrategySegment: Sendable, Hashable, Identifiable {
    public var fromKm: Int
    public var toKm: Int
    public var distanceM: Double
    /// Ritmo medio del tramo.
    public var paceSeconds: Double
    /// El de su km más rápido y el de su km más lento: el aviso del reloj abarca los dos, para no contradecir el km a km.
    public var fastPace: Double
    public var slowPace: Double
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
    /// Si el ritmo de los km cambia con las cuestas (hay GPX del recorrido y no es llano).
    public var hasHills: Bool
    public var splits: [StrategySplit]
    public var segments: [StrategySegment]
    public var tips: [String]

    /// Así acaba el título de su entreno: sirve para reconocerlo entre los programados del reloj.
    public static let titleSuffix = ": estrategia"

    /// El entreno para el Apple Watch: un paso por tramo con su aviso de ritmo. Sin calentamiento, para empezarlo justo al cruzar
    /// la salida: con uno por tiempo, el reloj pasaría solo al km 1 aunque la carrera no hubiera empezado.
    public func workout(for goal: GoalRace) -> StructuredWorkout {
        let steps = segments.map {
            WorkoutStepPlan(.work, .distance($0.distanceM), .range(fast: $0.fastPace - 5, slow: $0.slowPace + 5), label: $0.label,
                            expectedPace: $0.paceSeconds)
        }
        return StructuredWorkout(id: "race-strategy-\(Int(goal.distanceM))", kind: .race,
                                 title: (goal.name.isEmpty ? "Carrera" : goal.name) + Self.titleSuffix,
                                 purpose: "Empiézalo al cruzar la salida: el ritmo de cada tramo a esfuerzo constante, con aviso si te sales.",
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
        let goalTime = goal.target
        let target = goalTime ?? prediction.totalSeconds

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

        // El último km de verdad (en un maratón, el 42: los 195 m finales no cuentan).
        let lastKm = kms.lastIndex { $0.distance >= 500 } ?? 0
        var splits: [StrategySplit] = []
        var cumulative = 0.0
        for (i, k) in kms.enumerated() {
            let pace = base * k.weight
            cumulative += pace * k.distance / 1000
            var note: String?
            if i == 0 {
                note = (k.grade <= -2 ? "Sal contenido aunque baje" : "Sal contenido") + ": lo que ganas aquí lo pagas al final."
            } else if i == lastKm && kms.count > 2 {
                note = "Lo que te quede."
            } else if i < lastKm && k.grade >= 2 {
                note = "Subida: mantén el esfuerzo, no el ritmo."
            } else if i < lastKm && k.grade <= -2 {
                note = "Bajada: suelta las piernas sin frenar."
            }
            splits.append(StrategySplit(km: i + 1, distanceM: k.distance, gradePct: k.grade, paceSeconds: pace,
                                        cumulativeSeconds: cumulative, note: note))
        }

        var tips: [String] = []
        if goalTime != nil {
            let gap = (prediction.totalSeconds - target) / prediction.totalSeconds * 100
            if gap > 2 {
                tips.append("Tu objetivo es un \(Int(gap.rounded())) % más rápido que lo que predice tu forma: si a mitad vas justo, levanta el pie.")
            } else if gap < -3 {
                tips.append("Tu forma da para algo más que tu objetivo: si vas sobrado a falta de un cuarto, aprieta.")
            }
        }
        if prediction.heatSlowdownPct >= 1 {
            let heat = Int(prediction.heatSlowdownPct.rounded())
            tips.append(goalTime == nil
                ? "Con el calor previsto ya se cuenta un \(heat) % más lento: bebe en cada avituallamiento."
                : "El calor previsto cuesta alrededor de un \(heat) % y tu objetivo no lo descuenta: bebe en cada avituallamiento.")
        }
        if prediction.tooHot { tips.append("Demasiado calor para ir a tope: corre por sensaciones.") }
        if splits.contains(where: { $0.gradePct >= 2 }) {
            tips.append("En las subidas el ritmo baja a propósito: el reloj avisa por tramos, no te asustes.")
        }
        if prediction.splits.isEmpty && goal.elevationGainM + goal.elevationLossM > 0 {
            tips.append("Sin el GPX del recorrido no se sabe dónde están las cuestas: sube más despacio que estos ritmos y recupera al bajar.")
        }

        return RaceStrategy(targetSeconds: target, isUserTarget: goalTime != nil, predictedSeconds: prediction.totalSeconds,
                            averagePace: target / goal.distanceM * 1000, hasHills: splits.contains { abs($0.gradePct) >= 0.5 },
                            splits: splits, segments: segments(splits, cautious: caution.count), tips: tips)
    }

    /// Tramos para el reloj: los km seguidos con ritmos parecidos (como mucho `maxSegments` tramos). Los de la salida prudente van
    /// aparte del resto y, si uno sube y otro baja, también entre sí.
    static func segments(_ splits: [StrategySplit], cautious: Int) -> [StrategySegment] {
        var groups: [[StrategySplit]] = []
        /// Tramos de la salida.
        var fixed = 0
        for (i, s) in splits.enumerated() {
            let joins: Bool
            if let last = groups.last {
                if s.distanceM < 500 {
                    joins = true   // los metros sueltos del final no son un paso aparte
                } else if i < cautious {
                    joins = spread(last + [s]) <= 2 * segmentTolerance
                } else {
                    joins = groups.count > fixed && abs(s.paceSeconds - mean(last)) <= segmentTolerance
                }
            } else {
                joins = false
            }
            if joins { groups[groups.count - 1].append(s) } else { groups.append([s]) }
            if i < cautious { fixed = groups.count }
        }
        // Si quedan demasiados, se juntan los vecinos más parecidos (sin tocar la salida); a igualdad, los más cortos, para que en un
        // recorrido ondulado un tramo no se trague media carrera.
        while groups.count > maxSegments, groups.count - fixed >= 2 {
            func cost(_ i: Int) -> (Double, Int) {
                let merged = groups[i] + groups[i + 1]
                return (spread(merged).rounded(), merged.count)
            }
            let best = (fixed..<(groups.count - 1)).min { cost($0) < cost($1) } ?? fixed
            groups[best] += groups[best + 1]
            groups.remove(at: best + 1)
        }
        return groups.map { g in
            let from = g.first?.km ?? 1
            // Hasta el último km entero: «Km 3–42» en un maratón.
            let to = g.last { !$0.isTail }?.km ?? from
            let paces = g.map(\.paceSeconds)
            let pace = mean(g), fast = paces.min() ?? pace, slow = paces.max() ?? pace
            let alone = g.count == 1 && g[0].isTail
            let km = alone ? "Últimos \(Int(g[0].distanceM.rounded())) m" : (from == to ? "Km \(from)" : "Km \(from)–\(to)")
            let text = slow - fast > 2 * segmentTolerance ? "\(paceText(fast))–\(paceText(slow))" : paceText(pace)
            return StrategySegment(fromKm: from, toKm: to, distanceM: g.reduce(0) { $0 + $1.distanceM }, paceSeconds: pace,
                                   fastPace: fast, slowPace: slow, label: "\(km) · \(text)")
        }
    }

    /// Diferencia entre el km más lento y el más rápido.
    static func spread(_ g: [StrategySplit]) -> Double {
        let paces = g.map(\.paceSeconds)
        return (paces.max() ?? 0) - (paces.min() ?? 0)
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
