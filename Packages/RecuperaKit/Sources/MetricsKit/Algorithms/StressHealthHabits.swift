import Foundation

// MARK: - ALG-EST-01 · Estrés (FC no metabólica, «beta»)

public struct StressWindow: Hashable, Codable, Sendable {
    public var start: Int            // época (s) del inicio de la ventana de 5 min
    public var level: Double?        // 0–3; nil si no es elegible
    public var excludedReason: String?
}

public struct StressDay: Hashable, Codable, Sendable {
    public var windows: [StressWindow]
    public var average: Double?
    public var minutesLow: Int
    public var minutesMedium: Int
    public var minutesHigh: Int
    public var sustainedHigh: Bool

    public static let empty = StressDay(windows: [], average: nil, minutesLow: 0, minutesMedium: 0, minutesHigh: 0, sustainedHigh: false)
}

public enum StressCalculator {
    /// FC de calma = percentil 10 de las ventanas elegibles de los últimos 14 días.
    public static func calmHR(eligibleMedians: [Double], params: AlgorithmParams) -> Double? {
        guard eligibleMedians.count >= 12 else { return nil }
        return Stats.percentile(eligibleMedians, params.stress.calmPercentile)
    }

    /// Ventanas de 5 min de un periodo de vigilia con su mediana de FC si son elegibles.
    public static func eligibleWindows(range: TimeRange, hr: [Int: Double], steps: [Int: Int], sleep: [TimeRange],
                                       workouts: [TimeRange], params: AlgorithmParams) -> [(start: Int, median: Double?, reason: String?)] {
        let p = params.stress
        let w = p.windowMin * 60
        var out: [(Int, Double?, String?)] = []
        var t = range.start.minuteEpoch
        let end = Int(range.end.timeIntervalSince1970)
        while t + w <= end {
            let windowRange = TimeRange(start: Date(timeIntervalSince1970: TimeInterval(t)),
                                        end: Date(timeIntervalSince1970: TimeInterval(t + w)))
            var reason: String?
            if sleep.contains(where: { $0.intersects(windowRange) }) {
                reason = "sueño"
            } else if workouts.contains(where: { r in
                windowRange.start < r.end.addingTimeInterval(TimeInterval(p.postExerciseExclusionMin * 60)) && windowRange.end > r.start
            }) {
                reason = "ejercicio"
            } else {
                var moving = false
                var m = t - p.zeroStepsLookbackMin * 60
                while m < t + w {
                    if (steps[m] ?? 0) > 0 { moving = true; break }
                    m += 60
                }
                if moving { reason = "movimiento" }
            }
            if reason != nil {
                out.append((t, nil, reason))
            } else {
                var vals: [Double] = []
                var m = t
                while m < t + w {
                    if let v = hr[m], Validity.isValidBPM(v) { vals.append(v) }
                    m += 60
                }
                out.append((t, vals.count >= 3 ? Stats.median(vals) : nil, vals.count >= 3 ? nil : "sin FC"))
            }
            t += w
        }
        return out
    }

    public static func day(windows: [(start: Int, median: Double?, reason: String?)], calmHR: Double?, hrMax: Double,
                           restingRef: Double, params: AlgorithmParams) -> StressDay {
        guard let calm = calmHR else {
            return StressDay(windows: windows.map { StressWindow(start: $0.start, level: nil, excludedReason: $0.reason ?? "calibrando") },
                             average: nil, minutesLow: 0, minutesMedium: 0, minutesHigh: 0, sustainedHigh: false)
        }
        let p = params.stress
        let deltaRef = max(p.deltaRefMinBpm, p.deltaRefHrrFraction * (hrMax - restingRef))
        var out: [StressWindow] = []
        var low = 0, med = 0, high = 0
        var run = 0, sustained = false
        for w in windows {
            guard let m = w.median else {
                out.append(StressWindow(start: w.start, level: nil, excludedReason: w.reason))
                run = 0
                continue
            }
            let level = Stats.clip(3 * (m - calm) / deltaRef, 0, 3)
            out.append(StressWindow(start: w.start, level: (level * 10).rounded() / 10, excludedReason: nil))
            if level < 1 { low += p.windowMin } else if level < 2 { med += p.windowMin } else { high += p.windowMin }
            if level >= p.sustainedHigh.level {
                run += p.windowMin
                if run >= p.sustainedHigh.minutes { sustained = true }
            } else {
                run = 0
            }
        }
        let levels = out.compactMap(\.level)
        return StressDay(windows: out, average: Stats.mean(levels).map { ($0 * 10).rounded() / 10 },
                         minutesLow: low, minutesMedium: med, minutesHigh: high, sustainedHigh: sustained)
    }
}

// MARK: - ALG-SAL-01 · Monitor de salud

public enum VitalKind: String, Codable, Sendable, CaseIterable {
    case hrv, restingHR, respiratoryRate, skinTemp, spo2

    public var label: String {
        switch self {
        case .hrv: return "VFC"
        case .restingHR: return "FC en reposo"
        case .respiratoryRate: return "Frecuencia respiratoria"
        case .skinTemp: return "Temperatura"
        case .spo2: return "SpO₂"
        }
    }

    var baselineMetric: BaselineMetric {
        switch self {
        case .hrv: return .lnRmssd
        case .restingHR: return .restingHR
        case .respiratoryRate: return .respiratoryRate
        case .skinTemp: return .skinTemp
        case .spo2: return .spo2
        }
    }

    /// Dirección desfavorable: +1 si subir es malo, −1 si bajar es malo.
    var badDirection: Double {
        switch self {
        case .hrv, .spo2: return -1
        case .restingHR, .respiratoryRate, .skinTemp: return 1
        }
    }
}

public struct VitalStatus: Hashable, Codable, Sendable {
    public var kind: VitalKind
    public var value: Double
    public var rangeLow: Double
    public var rangeHigh: Double
    public var z: Double
    /// Fuera de tu rango por el lado que importa: la VFC baja, la FC alta…
    public var outOfRange: Bool

    /// Dónde cae frente a tu rango, sin decir si es bueno o malo.
    public enum Place: Sendable { case below, inside, above }

    public var place: Place { value < rangeLow ? .below : (value > rangeHigh ? .above : .inside) }
}

public struct HealthCheck: Hashable, Codable, Sendable {
    public var date: LocalDate
    public var vitals: [VitalStatus]
    public var signals: [String]
    public var combinedAlert: Bool
}

public enum HealthMonitor {
    public static func check(date: LocalDate, tonight: NightValues, nights: [NightValues], params: AlgorithmParams) -> HealthCheck? {
        let hp = params.healthMonitor
        let bp = params.baseline
        var vitals: [VitalStatus] = []
        // La VFC que se enseña es la media de la noche: su rango sale de las medias, no de la de sueño profundo con la que se calcula.
        func shown(_ night: NightValues) -> NightValues {
            var n = night
            n.lnRmssd = night.lnRmssdAverage ?? night.lnRmssd
            return n
        }
        let usual = tonight.lnRmssdAverage == nil ? nights : nights.map(shown)
        for kind in VitalKind.allCases {
            guard let v = shown(tonight).value(kind.baselineMetric),
                  let b = Baselines.stats(for: kind.baselineMetric, before: date, nights: usual, window: bp.longWindow, params: params),
                  b.n >= 14 else { continue }
            let z = b.z(v)
            let out = kind.badDirection * z > hp.zThreshold
            let lo = b.median - 2 * b.sigma, hi = b.median + 2 * b.sigma
            let display = kind == .hrv ? exp(v) : v
            let (dlo, dhi) = kind == .hrv ? (exp(lo), exp(hi)) : (lo, hi)
            vitals.append(VitalStatus(kind: kind, value: display, rangeLow: dlo, rangeHigh: dhi, z: z, outOfRange: out))
        }
        guard !vitals.isEmpty else { return nil }
        var signals: [String] = []
        // FCR ≥ 4 lpm sobre su base dos noches seguidas (NightSignal).
        if let rhrBase = Baselines.stats(for: .restingHR, before: date, nights: nights, window: bp.shortWindow, params: params),
           let tonightRHR = tonight.restingHR, tonightRHR - rhrBase.median >= hp.rhrDeltaBpm {
            let yesterday = nights.first { $0.date == date.adding(days: -1) }
            if let y = yesterday?.restingHR, y - rhrBase.median >= hp.rhrDeltaBpm { signals.append("fcr_alta_2_noches") }
        }
        if let rrBase = Baselines.stats(for: .respiratoryRate, before: date, nights: nights, window: bp.shortWindow, params: params),
           let rr = tonight.respiratoryRate, rr - rrBase.median >= hp.respRateDeltaBpm || rrBase.z(rr) >= hp.zThreshold {
            signals.append("fr_alta")
        }
        if let tBase = Baselines.stats(for: .skinTemp, before: date, nights: nights, window: bp.shortWindow, params: params),
           let t = tonight.skinTemp, tBase.z(t) >= hp.tempZHigh {
            signals.append("temperatura_alta")
        }
        if let hBase = Baselines.stats(for: .lnRmssd, before: date, nights: nights, window: bp.shortWindow, params: params),
           let h = tonight.lnRmssd, hBase.z(h) <= hp.hrvZLow {
            signals.append("vfc_baja")
        }
        return HealthCheck(date: date, vitals: vitals, signals: signals, combinedAlert: signals.count >= hp.minSignalsForAlert)
    }

    /// Texto fijo del aviso combinado (RL-02: nunca menciona enfermedades). `isPast`: el de una noche que ya pasó, sin consejos para hoy.
    public static func alertMessage(isPast: Bool = false) -> String {
        isPast ? "Tus métricas nocturnas estaban fuera de tu rango habitual. Pudo deberse a alcohol, estrés, poco descanso o un viaje."
            : "Tus métricas nocturnas están fuera de tu rango habitual. Puede deberse a alcohol, estrés, poco descanso o un viaje. Tómatelo con calma y, si te encuentras mal, consulta a un profesional sanitario."
    }
}

// MARK: - ALG-DIA-01 · Impacto de hábitos

public struct HabitImpact: Hashable, Codable, Sendable {
    public var questionKey: String
    /// Puntos de recuperación al día siguiente y su intervalo de confianza del 95 %.
    public var effect: Double?
    public var ciLow: Double?
    public var ciHigh: Double?
    public var nYes: Int
    public var nNo: Int
    /// El intervalo del 99 % tampoco incluye el 0. Con el del 95 %, uno de cada veinte hábitos que no hacen nada parecería que sí.
    public var isClear: Bool?

    public enum Status: String, Codable, Sendable {
        /// Aún es pronto para saberlo.
        case needMoreData
        /// Coincide siempre con el fin de semana o con la carga: no se puede saber cuál de los dos es.
        case notSeparable
        case noClearEffect
        /// Apunta a que afecta, pero todavía puede ser casualidad.
        case hint
        case effect
    }

    /// Diez días con el hábito, diez sin él y cuatro semanas en total: con menos, lo que pasa el corte sale muy exagerado.
    public static let minEach = 10, minDays = 28

    public var status: Status {
        guard nYes >= Self.minEach, nNo >= Self.minEach, nYes + nNo >= Self.minDays else { return .needMoreData }
        guard let lo = ciLow, let hi = ciHigh else { return .notSeparable }
        if lo <= 0, hi >= 0 { return .noClearEffect }
        return isClear == true ? .effect : .hint
    }
}

public struct HabitDay: Hashable, Sendable {
    public var date: LocalDate
    public var habit: Bool
    public var strain: Double
    public var nextDayRecovery: Double

    public init(date: LocalDate, habit: Bool, strain: Double, nextDayRecovery: Double) {
        self.date = date
        self.habit = habit
        self.strain = strain
        self.nextDayRecovery = nextDayRecovery
    }
}

public enum HabitImpactCalculator {
    /// Recuperación_{t+1} = β₀ + β_h·h_t + β_c·Carga_t + β_f·FinDeSemana_t, por mínimos cuadrados. El intervalo es el de la t de Student,
    /// ensanchado si el hábito y la recuperación van por rachas (dos días seguidos parecidos no son dos pruebas).
    public static func impact(questionKey: String, days: [HabitDay]) -> HabitImpact {
        let sorted = days.sorted { $0.date < $1.date }
        let nYes = sorted.filter(\.habit).count
        var out = HabitImpact(questionKey: questionKey, effect: nil, ciLow: nil, ciHigh: nil, nYes: nYes, nNo: sorted.count - nYes, isClear: nil)
        guard out.status != .needMoreData, let f = fit(sorted) else { return out }
        func rounded(_ x: Double) -> Double { (x * 10).rounded() / 10 }
        let half = Stats.tQuantile(z: 1.959964, df: f.df) * f.standardError
        out.effect = rounded(f.effect)
        out.ciLow = rounded(f.effect - half)
        out.ciHigh = rounded(f.effect + half)
        out.isClear = abs(f.effect) > Stats.tQuantile(z: 2.575829, df: f.df) * f.standardError
        return out
    }

    /// El efecto y su error típico (Frisch–Waugh: lo que el hábito tiene de propio, sin la carga ni el fin de semana).
    static func fit(_ days: [HabitDay]) -> (effect: Double, standardError: Double, df: Int)? {
        let habit = days.map { $0.habit ? 1.0 : 0 }, y = days.map(\.nextDayRecovery)
        let full = days.map { [1.0, $0.strain, $0.date.isWeekend ? 1 : 0] }
        // Si la matriz es singular (p. ej. sin fines de semana, o la misma carga siempre), se quita la columna que sobra.
        for other in [full, days.map { [1.0, $0.strain] }, days.map { [1.0, $0.date.isWeekend ? 1 : 0] }, days.map { _ in [1.0] }] {
            guard let own = residuals(other, habit), let rest = residuals(other, y) else { continue }
            let xx = own.reduce(0) { $0 + $1 * $1 }, df = days.count - other[0].count - 1
            // Si el hábito coincide con el fin de semana (o con la carga), no se puede saber cuál de los dos es.
            guard xx > 0.05 * Double(days.count) * 0.25, df >= 10 else { return nil }
            let effect = zip(own, rest).reduce(0) { $0 + $1.0 * $1.1 } / xx
            let e = zip(own, rest).map { $1 - effect * $0 }
            let variance = e.reduce(0) { $0 + $1 * $1 } / Double(df)
            guard variance > 0 else { return nil }
            let r = autocorrelation(e, days: days), n = Double(days.count)
            let together = max(0, min(0.9, r + (1 + 3 * r) / n)) * max(0, autocorrelation(own, days: days))
            return (effect, (variance / xx * (1 + together) / (1 - together)).squareRoot(), df)
        }
        return nil
    }

    private static func residuals(_ x: [[Double]], _ y: [Double]) -> [Double]? {
        guard let b = Stats.ols(x, y) else { return nil }
        return zip(x, y).map { row, v in v - zip(row, b).reduce(0) { $0 + $1.0 * $1.1 } }
    }

    /// Parecido entre un día y el siguiente (solo días seguidos).
    private static func autocorrelation(_ v: [Double], days: [HabitDay]) -> Double {
        let total = v.reduce(0) { $0 + $1 * $1 }
        var sum = 0.0, pairs = 0
        for i in 1..<max(1, v.count) where days[i].date.days(since: days[i - 1].date) == 1 {
            sum += v[i] * v[i - 1]
            pairs += 1
        }
        guard total > 0, pairs >= 5 else { return 0 }
        return max(-1, min(0.95, sum / Double(pairs) / (total / Double(v.count))))
    }
}
