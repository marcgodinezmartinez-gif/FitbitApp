import Foundation

// MARK: - ALG-VAL · Validez de datos

public enum Validity {
    public static let hrRange: ClosedRange<Double> = 25...230

    public static func isValidBPM(_ bpm: Double) -> Bool { hrRange.contains(bpm) }

    /// Descarta muestras fuera de rango y saltos > 40 lpm en ≤ 2 s sin continuidad (artefactos).
    public static func filterSamples(_ samples: [HRSample]) -> [HRSample] {
        let sorted = samples.filter { isValidBPM($0.bpm) }.sorted { $0.time < $1.time }
        guard sorted.count > 2 else { return sorted }
        var out: [HRSample] = []
        for i in sorted.indices {
            let s = sorted[i]
            if i > 0, i < sorted.count - 1 {
                let prev = sorted[i - 1], next = sorted[i + 1]
                let jumpIn = abs(s.bpm - prev.bpm) > 40 && s.time.timeIntervalSince(prev.time) <= 2
                let jumpOut = abs(next.bpm - s.bpm) > 40 && next.time.timeIntervalSince(s.time) <= 2
                // Un pico aislado (sube y vuelve) es un artefacto; un cambio sostenido no.
                if jumpIn && jumpOut { continue }
            }
            out.append(s)
        }
        return out
    }

    /// Agrega muestras a minutos (media, mín., máx. y nº de muestras).
    public static func minutes(from samples: [HRSample], source: DataSourceKind) -> [HRMinute] {
        var buckets: [Int: [Double]] = [:]
        for s in filterSamples(samples) {
            buckets[s.time.minuteEpoch, default: []].append(s.bpm)
        }
        return buckets.keys.sorted().map { m in
            let v = buckets[m]!
            return HRMinute(minute: m, bpmAvg: v.reduce(0, +) / Double(v.count), bpmMin: v.min(), bpmMax: v.max(),
                            samples: v.count, source: source)
        }
    }

    /// Noche válida para líneas base: sueño principal con ≥ 180 min dormidos y HRV presente.
    public static func isValidNight(sleep: SleepSession?, vitals: NightlyVitals?) -> Bool {
        guard let sleep, let vitals else { return false }
        return sleep.minutesAsleep >= 180 && (vitals.hrvRmssdAvg != nil || vitals.hrvRmssdDeep != nil)
    }

    /// Cobertura de FC nocturna = minutos con FC válida / minutos dormidos.
    public static func nightCoverage(sleep: SleepSession, hr: [Int: Double]) -> Double {
        let asleep = sleep.minutesAsleep
        guard asleep > 0 else { return 0 }
        var covered = 0
        var m = sleep.start.minuteEpoch
        let end = sleep.end.minuteEpoch
        while m < end {
            if let v = hr[m], isValidBPM(v) { covered += 1 }
            m += 60
        }
        return min(1, Double(covered) / asleep)
    }
}

// MARK: - ALG-SUE-00 · Sueño principal y siestas

public enum SleepClassifier {
    /// Devuelve los identificadores de sesiones principales (una por noche como mucho).
    public static func mainSessions(_ sessions: [SleepSession]) -> Set<String> {
        var result = Set<String>()
        // Agrupa por fecha de despertar y elige una principal por día.
        let byDate = Dictionary(grouping: sessions, by: { $0.wakeDate })
        for (_, list) in byDate {
            if let flagged = list.filter({ $0.isMainFromSource == true }).max(by: { $0.minutesAsleep < $1.minutesAsleep }) {
                result.insert(flagged.id)
                continue
            }
            let candidates = list.filter { s in
                guard s.isNapFromSource != true, s.minutesAsleep >= 180 else { return false }
                let local = localHour(of: s.end, offset: s.utcOffsetSeconds)
                return local >= 3 && local < 15
            }
            if let main = candidates.max(by: { $0.minutesAsleep < $1.minutesAsleep }) {
                result.insert(main.id)
            }
        }
        return result
    }

    /// Siestas: el resto de sesiones de ≥ 15 min.
    public static func naps(_ sessions: [SleepSession], mainIDs: Set<String>) -> [SleepSession] {
        sessions.filter { !mainIDs.contains($0.id) && $0.minutesAsleep >= 15 }
    }

    static func localHour(of date: Date, offset: Int) -> Double {
        let secs = Int(date.timeIntervalSince1970) + offset
        let daySecs = ((secs % 86_400) + 86_400) % 86_400
        return Double(daySecs) / 3600
    }
}

// MARK: - ALG-CIC-01 · Ciclo fisiológico

public struct Cycle: Hashable, Codable, Sendable, Identifiable {
    public var id: String
    public var start: Date
    public var end: Date?               // nil = ciclo abierto (el actual)
    public var sleepSessionID: String?  // sueño principal que lo inicia
    public var isFallback: Bool
    public var utcOffsetSeconds: Int

    /// Día al que pertenece (fecha local de inicio).
    public var date: LocalDate { LocalDate(start, utcOffsetSeconds: utcOffsetSeconds) }

    public func range(now: Date) -> TimeRange { TimeRange(start: start, end: end ?? max(now, start)) }

    public func contains(_ date: Date, now: Date) -> Bool { range(now: now).contains(date) }
}

public enum CycleBuilder {
    /// Un ciclo va del fin de un sueño principal al fin del siguiente. Si entre los dos falta alguna noche (más de 30 h), el primero
    /// se cierra a las 04:00 locales y siguen ciclos de reserva 04:00–04:00; el de antes de la noche siguiente llega hasta que te
    /// despiertas, para que esas horas no cuenten como un día más. El último ciclo, mientras no llega la noche siguiente, también se
    /// cierra a las 04:00: por la mañana, lo de ayer no puede pasar por lo de hoy. Cuando llega la noche, todo se rehace con ella.
    public static func cycles(mainSleeps: [SleepSession], firstDay: LocalDate, now: Date, utcOffsetSeconds: Int) -> [Cycle] {
        let sleeps = mainSleeps.filter { $0.end <= now }.sorted { $0.end < $1.end }
        guard !sleeps.isEmpty else {
            let start = firstDay.startDate(utcOffsetSeconds: utcOffsetSeconds).addingTimeInterval(4 * 3600)
            return fallbacks(from: min(start, now), until: nil, now: now, offset: utcOffsetSeconds)
        }

        var out: [Cycle] = []
        for (i, s) in sleeps.enumerated() {
            var cycle = Cycle(id: "c-\(s.id)", start: s.end, end: nil, sleepSessionID: s.id, isFallback: false,
                              utcOffsetSeconds: s.utcOffsetSeconds)
            let next = i + 1 < sleeps.count ? sleeps[i + 1].end : nil
            // Las 04:00 del último día, en el huso de ahora: si has viajado, el de aquella noche ya no vale.
            let offset = next == nil ? utcOffsetSeconds : s.utcOffsetSeconds
            let close = closing(cycle, offset: offset)
            let isWhole = next.map { $0.timeIntervalSince(s.end) <= 30 * 3600 || isLastDay(closing: close, until: $0) } ?? (now < close)
            cycle.end = isWhole ? next : close
            out.append(cycle)
            if !isWhole { out += fallbacks(from: close, until: next, now: now, offset: offset) }
        }
        return out
    }

    /// Cuándo se cierra un día si no llega la noche siguiente: a las 04:00 del día siguiente en el huso en el que estás, te hayas
    /// despertado a la hora que sea. Es cuando también caducan las cifras de los *widgets* y las esferas.
    public static func closing(_ cycle: Cycle, offset: Int) -> Date {
        var next = cycle.date.adding(days: 1).startDate(utcOffsetSeconds: offset).addingTimeInterval(4 * 3600)
        while next <= cycle.start { next = next.addingTimeInterval(86_400) }
        // Si has cruzado el Pacífico hacia el este, repites fecha y ese día siguiente tarda casi dos en llegar: ya has dormido antes.
        return min(next, next0400(after: cycle.start.addingTimeInterval(12 * 3600), offset: offset))
    }

    /// Te despertaste (`wake`) menos de 12 h después de esas 04:00: aún era la noche de ese día, no otro día entero.
    private static func isLastDay(closing: Date, until wake: Date) -> Bool { wake.timeIntervalSince(closing) < 12 * 3600 }

    /// Días sin noche, de 04:00 a 04:00, desde `start` hasta `end`; sin `end`, hasta hoy, que queda abierto.
    static func fallbacks(from start: Date, until end: Date?, now: Date, offset: Int) -> [Cycle] {
        var out: [Cycle] = []
        var s = start
        while true {
            var cycle = Cycle(id: "fb-\(Int(s.timeIntervalSince1970))", start: s, end: nil, sleepSessionID: nil, isFallback: true,
                              utcOffsetSeconds: offset)
            let close = closing(cycle, offset: offset)
            let isLast = end.map { isLastDay(closing: close, until: $0) } ?? (now < close)
            cycle.end = isLast ? end : close
            out.append(cycle)
            if isLast { return out }
            s = close
        }
    }

    /// Primeras 04:00 locales estrictamente posteriores a `date`.
    public static func next0400(after date: Date, offset: Int) -> Date {
        let day = LocalDate(date, utcOffsetSeconds: offset)
        var t = day.startDate(utcOffsetSeconds: offset).addingTimeInterval(4 * 3600)
        while t <= date { t = t.addingTimeInterval(86_400) }
        return t
    }
}
