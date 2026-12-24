import Foundation
import MetricsKit

// Lo que la app ha aprendido de ti y propone poner en «Tus datos». Nunca lo cambia sola.

/// Has pasado de la FC máxima que se usa en entrenamientos de dos días distintos (ALG-CAR-06, ALG-FUS-07).
public struct HRMaxProposal: Sendable, Hashable {
    public var bpm: Int
    public var title: String
    public var message: String

    /// `peaks`: los picos de los entrenamientos, del más alto al más bajo. `dismissed`: la última a la que dijiste «ahora no». `nil` si no
    /// hay nada que proponer: hay que pasar en 2 lpm o más de la que se usa (quedarse por debajo no dice nada: puede que nunca hayas
    /// ido a tope).
    public static func make(peaks: [HRPeak], profile: UserProfile, dismissed: Double?, today: LocalDate) -> HRMaxProposal? {
        guard peaks.count >= 2 else { return nil }
        let a = peaks[0], b = peaks[1]
        let bpm = Int(b.bpm.rounded()), used = Int(StrainCalculator.hrMax(profile: profile, on: today).rounded())
        guard bpm >= used + 2, dismissed.map({ b.bpm >= $0 + 2 }) ?? true else { return nil }
        func day(_ p: HRPeak) -> String { "el \(p.date.day) de \(Format.monthName(p.date.month))" }
        let when = a.source == b.source
            ? "\(day(a)) (\(Int(a.bpm.rounded()))) y \(day(b)) (\(Int(b.bpm.rounded()))), con \(device(a.source))"
            : "\(day(a)) (\(Int(a.bpm.rounded())), con \(device(a.source))) y \(day(b)) (\(Int(b.bpm.rounded())), con \(device(b.source)))"
        let now = profile.hrMaxOverride != nil ? "el máximo que pusiste es \(used)"
            : profile.observedHRMaxConfirmed != nil ? "el máximo que se usa es \(used)" : "por tu edad se cuenta con \(used)"
        return HRMaxProposal(bpm: bpm, title: "Tu pulso ha llegado a \(bpm) lpm",
                             message: "En dos entrenos: \(when). Como \(now), tus zonas te salen bajas y tu carga, alta. Si no crees que llegaras a tanto, pudo fallar el sensor: déjalo como está.")
    }

    static func device(_ s: DataSourceKind) -> String { s == .googleHealth ? "la Fitbit" : "el Apple Watch" }

    /// De dónde sale la que se usa: «193 lpm: la has alcanzado en dos entrenos».
    public static func origin(profile: UserProfile, on date: LocalDate) -> String {
        let used = Int(StrainCalculator.hrMax(profile: profile, on: date).rounded())
        if profile.hrMaxOverride != nil { return "\(used) lpm: la que has puesto tú" }
        if profile.observedHRMaxConfirmed != nil { return "\(used) lpm: la has alcanzado en dos entrenos" }
        if profile.birthDate != nil { return "\(used) lpm, calculada con tu edad. La tuya puede ser 10 lpm más alta o más baja" }
        return "\(used) lpm, la media a los 35 años: con tu fecha de nacimiento será más exacta"
    }
}

/// Horas de sueño que parecen bastarte, según lo que duermes los fines de semana (ALG-SUE-01).
public struct SleepBaseProposal: Sendable, Hashable {
    /// Minutos, en cuartos de hora.
    public var minutes: Double
    public var title: String
    public var message: String

    static let windowDays = 90, minNights = 8

    /// A medio camino entre lo que se recomienda a tu edad y la mediana de lo que duermes los sábados y domingos (con 8 noches o más de
    /// los últimos 90 días), entre 6 h 30 y 9 h 30. `dismissed`: la última que contestaste, con sí o con no; no se vuelve a preguntar hasta
    /// que cambie media hora. `nil` si faltan noches, si cambia menos de un cuarto de hora o si ya contestaste.
    public static func make(cycles: [CycleMetrics], profile: UserProfile, dismissed: Double?, today: LocalDate,
                            params: AlgorithmParams = .default) -> SleepBaseProposal? {
        let free = cycles.compactMap { c -> Double? in
            guard let s = c.sleep, c.date.isoWeekday >= 6, today.days(since: c.date) <= windowDays else { return nil }
            return s.asleepMin + c.naps.reduce(0) { $0 + $1.minutesAsleep }
        }
        guard free.count >= minNights, let median = Stats.median(free) else { return nil }
        let recommended = SleepCalculator.recommendedNeed(age: profile.age(on: today), params: params)
        let minutes = (Stats.clip(0.5 * recommended + 0.5 * median, 390, 570) / 15).rounded() * 15
        let used = SleepCalculator.baseNeed(profile: profile, date: today, params: params)
        guard abs(minutes - used) >= 15, dismissed.map({ abs(minutes - $0) >= 30 }) ?? true else { return nil }
        return SleepBaseProposal(minutes: minutes, title: "Puede que necesites \(Format.duration(minutes: minutes))",
                                 message: "Los fines de semana sueles dormir \(Format.duration(minutes: median)) (\(free.count) noches). Es el punto medio entre eso y las \(Format.duration(minutes: recommended)) que se recomiendan a tu edad.")
    }
}
