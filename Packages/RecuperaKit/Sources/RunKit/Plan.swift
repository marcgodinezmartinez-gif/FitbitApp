import Foundation
import MetricsKit

public enum PlanPhase: String, Codable, Sendable {
    case base, build, peak, taper, race

    public var label: String {
        switch self {
        case .base: return "Base"
        case .build: return "Desarrollo"
        case .peak: return "Específica"
        case .taper: return "Afinamiento"
        case .race: return "Semana de la carrera"
        }
    }

    public var purpose: String {
        switch self {
        case .base: return "Volumen suave, cuestas y progresiones: construir el motor."
        case .build: return "Umbral y series: subir el nivel."
        case .peak: return "Lo más específico para tu carrera."
        case .taper: return "Menos volumen, algo de ritmo: llegar fresco."
        case .race: return "Poco y suave; el día de la carrera, a disfrutar."
        }
    }
}

public struct PlannedSession: Codable, Sendable, Hashable, Identifiable {
    public var date: LocalDate
    public var workout: StructuredWorkout
    /// Día en que la cambiaste con una propuesta del plan (`PlanAdapter`): ese día no se propone nada más para ella.
    public var adaptedOn: LocalDate?
    public var id: String { "\(date.isoString)-\(workout.id)" }

    public init(date: LocalDate, workout: StructuredWorkout, adaptedOn: LocalDate? = nil) {
        self.date = date
        self.workout = workout
        self.adaptedOn = adaptedOn
    }
}

/// Lo justo de una carrera para saber si una sesión del plan está hecha: qué día y cuántos metros.
public struct RunDay: Sendable, Hashable, Identifiable {
    public var id: String
    public var date: LocalDate
    public var distanceM: Double

    public init(id: String, date: LocalDate, distanceM: Double) {
        self.id = id
        self.date = date
        self.distanceM = distanceM
    }
}

public struct PlanWeek: Codable, Sendable, Hashable, Identifiable {
    public var index: Int
    public var start: LocalDate
    public var phase: PlanPhase
    public var targetKm: Double
    public var isCutback: Bool
    public var sessions: [PlannedSession]
    public var id: Int { index }

    /// Los km que suman sus sesiones, con los cambios que hayas aceptado (`targetKm` es el objetivo con el que se hizo).
    public var plannedKm: Double { sessions.reduce(0) { $0 + $1.workout.estimatedMeters } / 1000 }
}

/// Plan de entrenamiento hacia la carrera objetivo (doc. 18 §7), con entrenos estructurados y tus ritmos del VDOT.
public struct TrainingPlan: Codable, Sendable, Hashable {
    public var goal: GoalRace
    public var createdAt: Date
    public var daysPerWeek: Int
    /// 1 = lunes … 7 = domingo.
    public var longRunWeekday: Int
    public var vdot: Double
    public var weeks: [PlanWeek]

    public var sessions: [PlannedSession] { weeks.flatMap(\.sessions) }

    public func week(containing date: LocalDate) -> PlanWeek? {
        weeks.first { date >= $0.start && date < $0.start.adding(days: 7) }
    }

    /// Los km de la semana de `today`: los que toca según el plan y los que ya llevabas al hacerlo, si fue a mitad de semana (de los días
    /// anteriores no tiene sesiones, pero lo corrido cuenta igual). `nil` si el plan no tiene nada esa semana.
    public func weekKm(containing today: LocalDate, history: RunHistory, utcOffsetSeconds: Int) -> (before: Double, planned: Double)? {
        guard let week = week(containing: today), !week.sessions.isEmpty else { return nil }
        let created = LocalDate(createdAt, utcOffsetSeconds: utcOffsetSeconds)
        let before = created > week.start && created < week.start.adding(days: 7)
            ? history.totals(from: week.start, to: created.adding(days: -1)).distanceM / 1000 : 0
        return (before, week.sessions.reduce(0) { $0 + $1.workout.estimatedMeters } / 1000)
    }

    public func sessions(on date: LocalDate) -> [PlannedSession] { sessions.filter { $0.date == date } }

    /// Lo que toca ese día: si es el de la carrera, la carrera.
    public func mainSession(on date: LocalDate) -> PlannedSession? {
        let day = sessions(on: date)
        return day.first { $0.workout.kind == .race } ?? day.first
    }

    /// Si la carrera ha cambiado de día o de distancia después de hacer el plan: hay que rehacerlo. Lo demás se pone al día solo
    /// (`PlanAdapter.updating`).
    public func isOutdated(for goal: GoalRace, utcOffsetSeconds: Int) -> Bool {
        LocalDate(goal.date, utcOffsetSeconds: utcOffsetSeconds) != LocalDate(self.goal.date, utcOffsetSeconds: utcOffsetSeconds)
            || abs(goal.distanceM - self.goal.distanceM) > 1
    }

    /// Tirada larga más larga del plan (km), si la hay.
    public var longestLongKm: Double? {
        sessions.filter { $0.workout.kind == .long }.map { $0.workout.estimatedMeters / 1000 }.max()
    }

    /// Si no se va a llegar a la tirada larga que conviene para esa carrera (ni al 90 % ni a la distancia de la carrera): hasta cuánto se
    /// llega y cuánto conviene. Cuentan las que quedan en el plan y lo que ya has corrido (`runs`) en los 45 días de antes de la carrera: a
    /// diez días de una media no te faltan los 17 km que acabas de hacer, y sí los que te saltaste. Lo corrido, con un margen del 5 %: el GPS
    /// no clava los 10 km. No se mira cuando ya no queda ninguna.
    public func shortfall(today: LocalDate, runs: [RunDay] = []) -> (longestKm: Double, wantedKm: Double)? {
        let left = sessions.filter { $0.date >= today && $0.workout.kind == .long }
        guard let planned = left.map({ $0.workout.estimatedMeters / 1000 }).max() else { return nil }
        let race = PlanAdapter.raceDay(self) ?? today
        let done = (runs.filter { $0.date <= today && race.days(since: $0.date) <= 45 }.map(\.distanceM).max() ?? 0) / 1000
        guard max(planned, done * 1.05) < PlanBuilder.enoughLong(goal) else { return nil }
        return (max(planned, done), PlanBuilder.wantedLong(goal.standardDistance))
    }

    /// Si a alguna semana que queda le tocan unas series más largas que su tirada larga. Pasaba en los planes con pocos km hechos con la
    /// versión anterior: hay que rehacerlos.
    public func isLopsided(today: LocalDate) -> Bool {
        weeks.contains { week in
            guard week.start.adding(days: 7) > today, let long = week.sessions.first(where: { $0.workout.kind == .long }) else { return false }
            return week.sessions.contains { $0.workout.kind.isQuality && $0.workout.kind != .race && $0.workout.estimatedMeters > long.workout.estimatedMeters }
        }
    }

    /// Próxima sesión desde hoy (incluida).
    public func next(from today: LocalDate) -> PlannedSession? { sessions.filter { $0.date >= today }.min { $0.date < $1.date } }
}

/// El plan no llega a la tirada larga que conviene para su carrera, y qué la alargaría.
public struct PlanShortfall: Sendable, Hashable {
    public enum Remedy: Sendable, Hashable {
        /// Rehacerlo tal cual: ahora corres más que cuando se hizo.
        case rebuild(longestKm: Double)
        /// Salir más días por semana.
        case moreDays(Int, longestKm: Double)
        /// Más semanas hasta la carrera.
        case moreWeeks
        /// Con lo que corres ahora no se llega ni con más días por semana ni con más semanas: antes hacen falta más km.
        case moreKm
    }

    /// Hasta cuánto llega la más larga y cuánto conviene (km).
    public var longestKm: Double
    public var wantedKm: Double
    public var remedy: Remedy
}

public enum SessionStatus: Hashable, Sendable {
    case done(runID: String)
    case partial(runID: String)
    case missed
    case today
    case upcoming

    /// Si aún está por hacer.
    public var isPending: Bool { self == .today || self == .upcoming }
}

public enum PlanBuilder {
    /// Volumen de la semana punta según la distancia (km) y la tirada más larga del plan.
    static func minPeak(_ d: RaceDistance) -> Double {
        switch d {
        case .k5: return 25
        case .k10: return 32
        case .half: return 40
        default: return 55
        }
    }

    static func maxLong(_ d: RaceDistance) -> Double {
        switch d {
        case .k5: return 14
        case .k10: return 18
        case .half: return 21
        default: return 32
        }
    }

    /// La tirada larga a la que conviene llegar para esa carrera (km).
    static func wantedLong(_ d: RaceDistance) -> Double {
        switch d {
        case .k5: return 8
        case .k10: return 12
        case .half: return 17
        default: return 29
        }
    }

    /// Con una tirada así ya se llega bien a la carrera: el 90 % de la que conviene o la distancia entera (km).
    static func enoughLong(_ goal: GoalRace) -> Double { min(0.9 * wantedLong(goal.standardDistance), goal.distanceM / 1000) }

    /// Si el plan se queda corto, qué lo arreglaría: se prueba a rehacerlo cambiando una sola cosa cada vez. Gana lo primero que llegue a la
    /// tirada que conviene; si nada llega, lo que más la alargue (un 10 % al menos). Darle más semanas solo se aconseja si con eso se llega:
    /// si no, aplazarías la carrera y el aviso seguiría ahí.
    public static func shortfall(of plan: TrainingPlan, vdot: Double, history: RunHistory, runs: [RunDay], today: LocalDate,
                                 utcOffsetSeconds: Int) -> PlanShortfall? {
        guard let short = plan.shortfall(today: today, runs: runs) else { return nil }
        func longest(days: Int, weeksLater: Int = 0) -> Double {
            var goal = plan.goal
            goal.date += Double(weeksLater) * 7 * 86_400
            return build(goal: goal, vdot: vdot, history: history, today: today, utcOffsetSeconds: utcOffsetSeconds, daysPerWeek: days,
                         longRunWeekday: plan.longRunWeekday).longestLongKm ?? 0
        }
        let same = longest(days: plan.daysPerWeek)
        var options: [(remedy: PlanShortfall.Remedy, km: Double)] = [(.rebuild(longestKm: same), same)]
        let most = maxDays(history: history, today: today)
        if most > plan.daysPerWeek {
            options += ((plan.daysPerWeek + 1)...most).map { days in
                let km = longest(days: days)
                return (.moreDays(days, longestKm: km), km)
            }
        }
        // El plan más largo es de 24 semanas.
        let weeks = RunHistory.weekStart(LocalDate(plan.goal.date, utcOffsetSeconds: utcOffsetSeconds)).days(since: RunHistory.weekStart(today)) / 7 + 1
        if weeks < 24 { options.append((.moreWeeks, longest(days: plan.daysPerWeek, weeksLater: 24 - weeks))) }
        let best = options.first { $0.km >= enoughLong(plan.goal) }
            ?? options.filter { $0.remedy != .moreWeeks && $0.km >= short.longestKm * 1.1 }.max { $0.km < $1.km }
        return PlanShortfall(longestKm: short.longestKm, wantedKm: short.wantedKm, remedy: best?.remedy ?? .moreKm)
    }

    static func growth(_ d: RaceDistance) -> Double {
        switch d {
        case .k5: return 1.2
        case .k10: return 1.25
        case .half: return 1.3
        default: return 1.35
        }
    }

    /// Días de la semana (desplazamientos respecto a la tirada larga) de las sesiones, de la primera a la tirada.
    static func offsets(days: Int) -> [(kind: String, offset: Int)] {
        switch days {
        case ...3: return [("q1", -5), ("easy", -3), ("long", 0)]
        case 4: return [("q1", -5), ("q2", -3), ("easy", -1), ("long", 0)]
        case 5: return [("q1", -5), ("easy", -4), ("q2", -3), ("easy", -1), ("long", 0)]
        default: return [("easy", -6), ("q1", -5), ("easy", -4), ("q2", -3), ("easy", -1), ("long", 0)]
        }
    }

    /// Lo que corres por semana: la media de las 4 últimas semanas completas (la de hoy va a medias), y 10 km como poco.
    static func currentKm(_ history: RunHistory, today: LocalDate) -> Double {
        let recent = history.weeks(count: 5, today: today).dropLast().map { $0.distanceM / 1000 }
        return max(10, recent.reduce(0, +) / Double(max(1, recent.count)))
    }

    /// Los días por semana que dan de sí tus km (unos 5 por salida): con más, los rodajes serían de 3 km o el volumen subiría de golpe.
    public static func maxDays(history: RunHistory, today: LocalDate) -> Int {
        min(6, max(3, Int((currentKm(history, today: today) / 5).rounded())))
    }

    public static func build(goal: GoalRace, vdot: Double, history: RunHistory, today: LocalDate, utcOffsetSeconds: Int,
                             daysPerWeek: Int, longRunWeekday: Int, createdAt: Date = Date()) -> TrainingPlan {
        let days = min(maxDays(history: history, today: today), max(3, daysPerWeek))
        let d = goal.standardDistance
        let raceDay = LocalDate(goal.date, utcOffsetSeconds: utcOffsetSeconds)
        let racePace = goal.target.map { $0 / goal.distanceM * 1000 }
            ?? RacePredictor.predict(race: goal, vdot: vdot).map { $0.totalSeconds / goal.distanceM * 1000 }
        let p = PaceSet(vdot: vdot, racePace: racePace)

        // Semanas (lunes a domingo) desde esta hasta la de la carrera, como mucho 24.
        let raceMonday = RunHistory.weekStart(raceDay)
        var firstMonday = RunHistory.weekStart(today)
        var count = max(1, raceMonday.days(since: firstMonday) / 7 + 1)
        if count > 24 {
            firstMonday = raceMonday.adding(days: -7 * 23)
            count = 24
        }
        // Afinamiento antes de la semana de la carrera: dos semanas para el maratón, una para lo demás.
        let taper = min(max(0, count - 1), d == .marathon ? 2 : 1)
        let buildWeeks = max(0, count - 1 - taper)

        // Punto de partida: tu volumen y tu tirada más larga del mes.
        let current = currentKm(history, today: today)
        let longest30 = max(5, (history.summaries.filter { today.days(since: $0.date) <= 30 }.map(\.distanceM).max() ?? 5000) / 1000)
        let peak = min(max(current * growth(d), minPeak(d)), current * 1.8, Double(days) * 14)

        var volumes: [Double] = []
        var cutbacks: [Bool] = []
        var lastFull = current
        for w in 0..<buildWeeks {
            let cut = w > 0 && (w + 1) % 4 == 0 && w < buildWeeks - 1
            if cut {
                volumes.append(lastFull * 0.8)
            } else {
                lastFull = min(peak, w == 0 ? current * 1.05 : lastFull * 1.08)
                volumes.append(lastFull)
            }
            cutbacks.append(cut)
        }
        let top = volumes.max() ?? current
        let taperShares: [Double] = d == .marathon ? [0.75, 0.6] : [0.7]
        for k in 0..<taper {
            volumes.append(top * taperShares[min(k, taperShares.count - 1)])
            cutbacks.append(false)
        }
        if count > buildWeeks + taper {
            volumes.append(top * (d == .marathon ? 0.45 : 0.5))
            cutbacks.append(false)
        }

        var weeks: [PlanWeek] = []
        var longSoFar = longest30
        // Si la tirada larga de esta semana ya ha pasado (o es hoy y ya has corrido), no va a correrse: la siguiente crece desde lo hecho.
        let firstLeft = history.summaries.contains { $0.date == today } ? today.adding(days: 1) : today
        // Lo que suman de verdad la última semana entera y la mayor: con pocos días y muchos km, no todo el volumen cabe, y la descarga y el
        // afinamiento tienen que bajar de ahí.
        var lastPlanned = Double.infinity, topPlanned = 0.0
        for w in 0..<count {
            let start = firstMonday.adding(days: 7 * w)
            let isRaceWeek = w == count - 1
            let phase: PlanPhase
            if isRaceWeek { phase = .race } else if w >= buildWeeks { phase = .taper } else {
                let f = Double(w) / Double(max(1, buildWeeks))
                phase = f < 0.4 ? .base : (f < 0.8 ? .build : .peak)
            }
            var target = volumes[w]
            if cutbacks[w] { target = min(target, lastPlanned * 0.8) } else if w >= buildWeeks, topPlanned > 0 { target *= min(1, topPlanned / top) }
            let k = weeks.filter { $0.phase == phase }.count   // semana dentro de la fase
            var sessions: [PlannedSession] = []
            let slots = offsets(days: days)
            let minEasy = target < 20 ? 3.0 : 4

            // Tirada larga, la sesión más larga de la semana: una parte del volumen o, si la carrera pide más, lo que toque para llegar a
            // `wantedLong` al acabar la fase específica (hasta el 45 % de la semana). Con techo por distancia y sin subir más de un 10 %
            // sobre la más larga reciente.
            let share = days == 3 ? 0.35 : (days == 4 ? 0.3 : 0.28)
            let ramp = longest30 + (wantedLong(d) - longest30) * Double(w + 1) / Double(max(1, buildWeeks))
            var longCap = min(maxLong(d), longSoFar * 1.1)
            if cutbacks[w] || phase == .taper { longCap = min(longCap, longSoFar * 0.8) }
            var longKm = min(longCap, max(6, target * share, min(ramp, target * 0.45)))

            // Series que quepan en tus km: cada sesión, como mucho un cuarto de la semana (el 30 % si solo hay una) y siempre más corta que
            // la tirada larga. Con pocos km solo hay una; en las semanas de descarga, además, un tercio menos.
            var (q1, q2) = quality(d, phase: phase, k: k, p: p, goal: goal)
            var easyCount = slots.filter { $0.kind == "easy" }.count
            if days < 4 || isRaceWeek {
                q2 = nil
            } else if (target - longKm - minEasy * Double(easyCount)) / 2 < 4.5 {
                q2 = nil
                easyCount += 1
            }
            let qualityCount = q2 == nil ? 1.0 : 2
            let room = (target - longKm - minEasy * Double(easyCount)) / qualityCount
            let limit = isRaceWeek ? target * 0.35
                : min(max(room, min(6, target * 0.22)), target * (qualityCount == 1 ? 0.3 : 0.25), longKm * 0.9)
            func fit(_ w: StructuredWorkout?, cut: Bool) -> StructuredWorkout? {
                w.map { WorkoutLibrary.fitted(cut ? WorkoutLibrary.shortened($0, p) ?? $0 : $0, meters: limit * 1000, p) }
            }
            q1 = fit(q1, cut: cutbacks[w])
            q2 = fit(q2, cut: cutbacks[w])
            let qualityKm = [q1, q2].compactMap { $0?.estimatedMeters }.reduce(0, +) / 1000

            // En descarga y afinamiento, si no quedan km para todos los rodajes, sobra alguno: mejor un día de descanso que trotar 3 km.
            let spare = cutbacks[w] || w >= buildWeeks ? max(0, easyCount - max(1, Int((target - longKm - qualityKm) / minEasy + 0.25))) : 0
            easyCount -= spare
            var toSkip = spare

            // Los rodajes, como mucho el 80 % de la tirada larga: si el resto del volumen no cabe, la tirada crece hasta su techo
            // (y si aun así no cabe, la semana se queda algo por debajo).
            let easyShare = 0.8
            if easyCount > 0, (target - longKm - qualityKm) / Double(easyCount) > easyShare * longKm {
                longKm = min(longCap, max(longKm, (target - qualityKm) / (1 + easyShare * Double(easyCount))))
            }
            longKm = min((longKm * 2).rounded(), (longCap * 2).rounded(.down)) / 2
            if !cutbacks[w], phase != .taper, !isRaceWeek, start.adding(days: longRunWeekday - 1) >= firstLeft {
                longSoFar = max(longSoFar, longKm)
            }
            let easyKm = max(minEasy, (min((target - longKm - qualityKm) / Double(max(1, easyCount)), easyShare * longKm) * 2).rounded() / 2)
            if w < buildWeeks, !cutbacks[w] {
                lastPlanned = longKm + qualityKm + easyKm * Double(easyCount)
                topPlanned = max(topPlanned, lastPlanned)
            }
            for slot in slots {
                if slot.kind == "easy", toSkip > 0 {
                    toSkip -= 1
                    continue
                }
                let weekday = ((longRunWeekday - 1 + slot.offset) % 7 + 7) % 7
                let date = start.adding(days: weekday)
                if date < today { continue }
                if isRaceWeek && date >= raceDay { continue }   // ese día, solo la carrera
                var workout: StructuredWorkout?
                switch slot.kind {
                case "long":
                    workout = isRaceWeek ? nil : (phase == .peak && d == .marathon && k >= 1
                        ? WorkoutLibrary.long(meters: longKm * 1000, finishAtMarathonPace: min(10, 4 + 2 * Double(k), (longKm * 0.4).rounded(.down)) * 1000, p)
                        : WorkoutLibrary.long(meters: longKm * 1000, p))
                case "q1": workout = q1
                case "q2" where q2 != nil || days < 4 || isRaceWeek: workout = q2
                default:
                    workout = phase == .base && slot.offset == -1 && days >= 5
                        ? WorkoutLibrary.strides(totalMeters: easyKm * 1000, p)
                        : WorkoutLibrary.easy(meters: (isRaceWeek ? min(easyKm, 6) : easyKm) * 1000, p)
                }
                // Los días antes de la carrera, que si es en lunes o martes caen en la semana anterior: la víspera, un trote corto; dos
                // días antes, nada; y en los cinco últimos no hay tirada larga, sino un rodaje.
                let before = raceDay.days(since: date)
                if before == 1 {
                    workout = WorkoutLibrary.recovery(minutes: 20, p)
                } else if before == 2 {
                    workout = nil
                } else if before <= 5, workout?.kind == .long {
                    workout = WorkoutLibrary.easy(meters: min(easyKm, 8) * 1000, p)
                }
                if let workout { sessions.append(PlannedSession(date: date, workout: workout)) }
            }
            if isRaceWeek && raceDay >= today {
                sessions.append(PlannedSession(date: raceDay, workout: WorkoutLibrary.race(goal, p)))
            }
            sessions.sort { $0.date < $1.date }
            weeks.append(PlanWeek(index: w + 1, start: start, phase: phase, targetKm: (target * 10).rounded() / 10,
                                  isCutback: cutbacks[w], sessions: sessions))
        }
        return TrainingPlan(goal: goal, createdAt: createdAt, daysPerWeek: days, longRunWeekday: longRunWeekday, vdot: vdot, weeks: weeks)
    }

    /// Las dos sesiones de calidad de la semana según la distancia, la fase y la semana dentro de ella (se van alargando).
    static func quality(_ d: RaceDistance, phase: PlanPhase, k: Int, p: PaceSet, goal: GoalRace) -> (StructuredWorkout?, StructuredWorkout?) {
        let step = min(k, 3)
        switch phase {
        case .base:
            let hills = WorkoutLibrary.hills(reps: 6 + step, seconds: 60, p)
            let second = d == .half || d == .marathon ? WorkoutLibrary.tempo(minutes: Double(15 + 3 * step), p)
                : WorkoutLibrary.fartlek(reps: 6 + step, on: 60, off: 60, p)
            return (hills, second)
        case .build:
            switch d {
            case .k5: return (WorkoutLibrary.intervals(reps: 5 + min(step, 1), meters: 1000, p),
                              WorkoutLibrary.threshold(reps: 3 + min(step, 1), meters: 1600, p))
            case .k10: return (WorkoutLibrary.intervals(reps: 5 + min(step, 1), meters: 1000, p),
                               WorkoutLibrary.threshold(reps: 3 + min(step, 2), meters: 1600, p))
            case .half: return (WorkoutLibrary.threshold(reps: 4 + min(step, 1), meters: 1600, p),
                                WorkoutLibrary.intervals(reps: 5, meters: 1000, p))
            default: return (WorkoutLibrary.threshold(reps: 3 + min(step, 1), meters: 2000, p),
                             WorkoutLibrary.marathonPace(meters: Double(8 + 2 * step) * 1000, p))
            }
        case .peak:
            switch d {
            case .k5: return (WorkoutLibrary.repetitions(reps: 10, meters: 400, p), WorkoutLibrary.racePace(reps: 4 + min(step, 1), meters: 1000, p))
            case .k10: return (WorkoutLibrary.intervals(reps: 6, meters: 1000, p), WorkoutLibrary.racePace(reps: 3, meters: 2000, p))
            case .half: return (WorkoutLibrary.threshold(reps: 3, meters: 3000, p), WorkoutLibrary.racePace(reps: 3, meters: 4000, p))
            default: return (WorkoutLibrary.threshold(reps: 4, meters: 2000, p), WorkoutLibrary.marathonPace(meters: Double(14 + 2 * step) * 1000, p))
            }
        case .taper:
            return (WorkoutLibrary.threshold(reps: 3, meters: 1000, p), WorkoutLibrary.racePace(reps: 3, meters: d == .marathon || d == .half ? 2000 : 1000, p))
        case .race:
            return (WorkoutLibrary.racePace(reps: 3, meters: d == .k5 ? 400 : 1000, p), nil)
        }
    }

    /// Parte de la distancia prevista a partir de la cual una sesión cuenta como hecha.
    static let doneShare = 0.7

    /// Cómo va una sesión: hecha (≥ 70 % de la distancia prevista), a medias, saltada, hoy o por hacer.
    public static func status(of session: PlannedSession, runs: [RunDay], today: LocalDate) -> SessionStatus {
        let sameDay = runs.filter { $0.date == session.date }
        if let best = sameDay.max(by: { $0.distanceM < $1.distanceM }) {
            let planned = session.workout.estimatedMeters
            return planned <= 0 || best.distanceM >= doneShare * planned ? .done(runID: best.id) : .partial(runID: best.id)
        }
        if session.date < today { return .missed }
        return session.date == today ? .today : .upcoming
    }

    /// Sesiones hechas de las que ya han pasado (0–1).
    public static func adherence(_ plan: TrainingPlan, runs: [RunDay], today: LocalDate) -> Double? {
        let past = plan.sessions.filter { $0.date < today }
        guard !past.isEmpty else { return nil }
        let done = past.filter { if case .done = status(of: $0, runs: runs, today: today) { return true } else { return false } }
        return Double(done.count) / Double(past.count)
    }
}
