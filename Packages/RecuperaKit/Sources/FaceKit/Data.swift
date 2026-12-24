import Foundation

/// Lo que enseñan las esferas: lo que calcula el iPhone (recuperación, carga, sueño, plan…) y lo que mide el propio reloj
/// (pulso, pasos, anillos, batería, brújula, el tiempo). Todo opcional: lo que falte sale como «–».
public struct FaceData: Codable, Sendable, Hashable {
    /// Cuándo mandó el iPhone sus datos.
    public var updatedAt: Date?

    // Del iPhone.
    /// Día de las cifras de abajo («2026-12-24»): valen hasta las 04:00 del siguiente, como en el iPhone.
    public var day: String?
    public var recovery: Int?
    /// «high», «medium» o «low» (como en los widgets).
    public var recoveryZone: String?
    public var strain: Double?
    public var strainTargetLow: Double?
    public var strainTargetHigh: Double?
    public var sleepPerformance: Int?
    public var sleepMinutes: Int?
    public var hrv: Double?
    public var restingHR: Double?
    /// «23:10».
    public var bedtime: String?
    /// Lo que toca según tu plan, de hoy en adelante; `nil` si no tienes plan.
    public var plan: [FacePlanDay]?
    public var race: FaceRace?

    // Del reloj.
    public var heartRate: Double?
    public var heartRateAt: Date?
    /// Pulso de la última hora, del más antiguo al último (un valor cada pocos minutos).
    public var heartRateTrend: [Double]?
    public var steps: Int?
    public var rings: FaceRings?
    /// 0–1.
    public var battery: Double?
    /// Grados desde el norte.
    public var heading: Double?
    public var weather: FaceWeather?

    public init(updatedAt: Date? = nil, day: String? = nil, recovery: Int? = nil, recoveryZone: String? = nil, strain: Double? = nil,
                strainTargetLow: Double? = nil, strainTargetHigh: Double? = nil, sleepPerformance: Int? = nil, sleepMinutes: Int? = nil,
                hrv: Double? = nil, restingHR: Double? = nil, bedtime: String? = nil, plan: [FacePlanDay]? = nil, race: FaceRace? = nil,
                heartRate: Double? = nil, heartRateAt: Date? = nil, heartRateTrend: [Double]? = nil, steps: Int? = nil,
                rings: FaceRings? = nil, battery: Double? = nil, heading: Double? = nil, weather: FaceWeather? = nil) {
        self.updatedAt = updatedAt
        self.day = day
        self.recovery = recovery
        self.recoveryZone = recoveryZone
        self.strain = strain
        self.strainTargetLow = strainTargetLow
        self.strainTargetHigh = strainTargetHigh
        self.sleepPerformance = sleepPerformance
        self.sleepMinutes = sleepMinutes
        self.hrv = hrv
        self.restingHR = restingHR
        self.bedtime = bedtime
        self.plan = plan
        self.race = race
        self.heartRate = heartRate
        self.heartRateAt = heartRateAt
        self.heartRateTrend = heartRateTrend
        self.steps = steps
        self.rings = rings
        self.battery = battery
        self.heading = heading
        self.weather = weather
    }

    /// Los datos del iPhone con lo que ha medido el reloj encima (lo del reloj manda si lo tiene).
    public func merged(withWatch w: FaceData) -> FaceData {
        var d = self
        d.heartRate = w.heartRate ?? heartRate
        d.heartRateAt = w.heartRateAt ?? heartRateAt
        d.heartRateTrend = w.heartRateTrend ?? heartRateTrend
        d.steps = w.steps ?? steps
        d.rings = w.rings ?? rings
        d.battery = w.battery ?? battery
        d.heading = w.heading ?? heading
        d.weather = w.weather ?? weather
        return d
    }

    /// Solo lo que manda el iPhone (lo del reloj se mide allí).
    public var phoneOnly: FaceData {
        var d = self
        d.heartRate = nil
        d.heartRateAt = nil
        d.heartRateTrend = nil
        d.steps = nil
        d.rings = nil
        d.battery = nil
        d.heading = nil
        d.weather = nil
        return d
    }

    // MARK: Hasta cuándo valen

    /// Cuándo dejan de ser de hoy las cifras del iPhone: a las 04:00 del día siguiente al suyo.
    public func expires(calendar: Calendar = .current) -> Date? {
        let start = day.flatMap { Self.date($0, calendar: calendar) }
            ?? updatedAt.map { calendar.startOfDay(for: $0.addingTimeInterval(-4 * 3600)) }
        return start.flatMap { calendar.date(byAdding: .day, value: 1, to: $0) }
            .flatMap { calendar.date(bySettingHour: 4, minute: 0, second: 0, of: $0) }
    }

    /// Lo que vale en `now`: si ya es otro día y el iPhone no ha mandado nada, sin las cifras de antes. La sesión del plan y la carrera van
    /// por fecha, así que siguen siendo buenas.
    public func current(at now: Date, calendar: Calendar = .current) -> FaceData {
        guard let limit = expires(calendar: calendar), now >= limit else { return self }
        var d = self
        d.recovery = nil
        d.recoveryZone = nil
        d.strain = nil
        d.strainTargetLow = nil
        d.strainTargetHigh = nil
        d.sleepPerformance = nil
        d.sleepMinutes = nil
        d.hrv = nil
        d.restingHR = nil
        d.bedtime = nil
        return d
    }

    /// Momentos en que cambia lo que se ve sin que llegue nada nuevo: cuando caducan las cifras y a medianoche (otra sesión del plan, un
    /// día menos para la carrera). Para la línea de tiempo de las complicaciones.
    public func changes(after now: Date, days: Int = 2, calendar: Calendar = .current) -> [Date] {
        let today = calendar.startOfDay(for: now)
        let midnights = (1...max(1, days)).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        return ([expires(calendar: calendar)].compactMap { $0 } + midnights).filter { $0 > now }.sorted()
    }

    /// Lo que toca un día según el plan que mandó el iPhone.
    public enum Planned: Sendable, Hashable {
        case session(FaceWorkout), rest
        /// No tienes plan.
        case noPlan
        /// El plan que llegó no alcanza ese día.
        case unknown
    }

    public func planned(on date: Date, calendar: Calendar = .current) -> Planned {
        guard let plan else { return day == nil ? .unknown : .noPlan }
        let iso = Self.iso(date, calendar: calendar)
        guard let day = plan.first(where: { $0.date == iso }) else { return .unknown }
        return day.workout.map { .session($0) } ?? .rest
    }

    /// «2026-12-24».
    public static func iso(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func date(_ iso: String, calendar: Calendar) -> Date? {
        let p = iso.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))
    }

    /// Datos de ejemplo para el modo demostración y las capturas.
    public static func demo(now: Date = Date(), calendar: Calendar = .current) -> FaceData {
        FaceData(updatedAt: now, day: iso(now.addingTimeInterval(-4 * 3600), calendar: calendar), recovery: 72, recoveryZone: "high",
                 strain: 11.4, strainTargetLow: 12, strainTargetHigh: 15, sleepPerformance: 92, sleepMinutes: 442, hrv: 64, restingHR: 51, bedtime: "23:10",
                 plan: [FacePlanDay(date: iso(now, calendar: calendar),
                                    workout: FaceWorkout(title: "Series 6 × 800 m", detail: "8,5 km · 50 min", symbol: "bolt.heart.fill"))],
                 race: FaceRace(name: "10K de Valencia", date: now.addingTimeInterval(74 * 86_400), distanceText: "10 km"),
                 heartRate: 64, heartRateAt: now,
                 heartRateTrend: [58, 60, 59, 63, 72, 95, 118, 124, 121, 104, 86, 74, 68, 66, 64],
                 steps: 8_412, rings: FaceRings(move: 0.72, exercise: 0.85, stand: 0.58), battery: 0.82, heading: 38,
                 weather: FaceWeather(temperatureC: 19, code: 2, isDay: true, updatedAt: now))
    }
}

/// Un día de tu plan: la sesión, o descanso si no hay ninguna.
public struct FacePlanDay: Codable, Sendable, Hashable {
    /// «2026-12-24».
    public var date: String
    public var workout: FaceWorkout?

    public init(date: String, workout: FaceWorkout? = nil) {
        self.date = date
        self.workout = workout
    }
}

/// Una sesión de tu plan.
public struct FaceWorkout: Codable, Sendable, Hashable {
    public var title: String
    public var detail: String?
    /// Símbolo SF del tipo de sesión.
    public var symbol: String?
    public var done: Bool

    public init(title: String, detail: String? = nil, symbol: String? = nil, done: Bool = false) {
        self.title = title
        self.detail = detail
        self.symbol = symbol
        self.done = done
    }
}

/// Tu carrera objetivo.
public struct FaceRace: Codable, Sendable, Hashable {
    public var name: String
    public var date: Date
    public var distanceText: String?

    public init(name: String, date: Date, distanceText: String? = nil) {
        self.name = name
        self.date = date
        self.distanceText = distanceText
    }
}

/// Anillos de actividad (fracción del objetivo; pueden pasar de 1).
public struct FaceRings: Codable, Sendable, Hashable {
    public var move: Double
    public var exercise: Double
    public var stand: Double

    public init(move: Double, exercise: Double, stand: Double) {
        self.move = move
        self.exercise = exercise
        self.stand = stand
    }
}

/// El tiempo que hace ahora donde está el reloj (Open-Meteo).
public struct FaceWeather: Codable, Sendable, Hashable {
    public var temperatureC: Double
    /// Código WMO.
    public var code: Int
    public var isDay: Bool
    public var updatedAt: Date

    public init(temperatureC: Double, code: Int, isDay: Bool, updatedAt: Date) {
        self.temperatureC = temperatureC
        self.code = code
        self.isDay = isDay
        self.updatedAt = updatedAt
    }

    public var symbol: String { FaceWeatherService.describe(code: code, isDay: isDay).symbol }
    public var text: String { FaceWeatherService.describe(code: code, isDay: isDay).text }
}
