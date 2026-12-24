import Foundation
import MetricsKit

/// Lo que lleva el Apple Watch desde la última vez que le mandaste algo del plan (doc. 18 §8). Comparado con el plan y la carrera de
/// ahora, dice si se ha quedado atrás, sea por lo que sea: una propuesta aceptada o deshecha, la carrera editada, el plan rehecho…
public struct WatchPlan: Codable, Sendable, Hashable {
    /// Lo que se mandó del plan para un día; vacío si ese día no tocaba nada.
    public struct Day: Codable, Sendable, Hashable {
        public var date: LocalDate
        public var workouts: [StructuredWorkout]
    }

    /// La estrategia que se mandó: la carrera como era entonces y el tiempo que perseguía.
    public struct Race: Codable, Sendable, Hashable {
        public var goal: GoalRace
        public var seconds: Double

        public init(goal: GoalRace, seconds: Double) {
            self.goal = goal
            self.seconds = seconds
        }
    }

    /// Lo que puede quedarse atrás.
    public enum Part: Sendable, Hashable { case plan, strategy }

    /// Cuánto tiene que cambiar el tiempo previsto para que la estrategia del reloj ya no valga (su aviso deja ±5 s/km).
    static let raceTolerance = 0.02

    public var days: [Day]
    public var race: Race?

    public init(days: [Day] = [], race: Race? = nil) {
        self.days = days
        self.race = race
    }

    public var isEmpty: Bool { days.isEmpty && race == nil }

    /// Si de ese día se sabe lo que lleva el reloj (aunque no sea nada).
    public func covers(_ day: LocalDate) -> Bool { days.contains { $0.date == day } }

    /// Las sesiones del plan que van al reloj hasta `last`: las que quedan por hacer. El día de la carrera va la estrategia.
    public static func sessions(of plan: TrainingPlan?, today: LocalDate, through last: LocalDate, raceDay: LocalDate?, runs: [RunDay]) -> [PlannedSession] {
        // Si hoy ya has corrido, lo de hoy ya está.
        let first = runs.contains { $0.date == today } ? today.adding(days: 1) : today
        return (plan?.sessions ?? []).filter {
            $0.date >= first && $0.date <= last && $0.date != raceDay && $0.workout.kind != .race
        }
    }

    /// Apunta lo que lleva el reloj de `first` a `last`: los días que no salen en `sessions` se quedan sin nada. Lo pasado se olvida.
    public mutating func set(_ sessions: [PlannedSession], from first: LocalDate, through last: LocalDate, today: LocalDate) {
        days.removeAll { $0.date < today || ($0.date >= first && $0.date <= last) }
        guard first <= last else { return }
        days += (0...last.days(since: first)).map { offset in
            let date = first.adding(days: offset)
            return Day(date: date, workouts: sessions.filter { $0.date == date }.map(\.workout))
        }
        days.sort { $0.date < $1.date }
    }

    /// Da por bueno lo que lleva, aunque no sea lo de ahora: no hay nada que avisar hasta el próximo cambio. Con `todayOnly`, solo lo
    /// de hoy: lo de otros días ni se ha visto.
    public mutating func settle(plan: TrainingPlan?, goal: GoalRace?, strategy: RaceStrategy?, runs: [RunDay], today: LocalDate, zone: TimeZone,
                                todayOnly: Bool = false) {
        let raceDay = goal.map { LocalDate($0.date, timeZone: zone) }
        if let last = days.map(\.date).max() {
            let now = Self.sessions(of: plan, today: today, through: last, raceDay: raceDay, runs: runs)
            for i in days.indices where !todayOnly || days[i].date == today {
                days[i].workouts = now.filter { $0.date == days[i].date }.map(\.workout)
            }
        }
        if race != nil, let goal, let strategy, !todayOnly || raceDay == today { race = Race(goal: goal, seconds: strategy.targetSeconds) }
    }

    /// Lo que ha cambiado desde que lo mandaste y aún está por hacer. `vdot`: el de ahora, si ya se ha calculado; sin él, de la
    /// estrategia solo se mira la carrera. `todayOnly`: solo lo que toca hoy.
    public func changes(plan: TrainingPlan?, goal: GoalRace?, vdot: Double?, runs: [RunDay], today: LocalDate, zone: TimeZone,
                        todayOnly: Bool = false) -> Set<Part> {
        let raceDay = goal.map { LocalDate($0.date, timeZone: zone) }
        let ranToday = runs.contains { $0.date == today }
        var parts: Set<Part> = []
        let pending = days.filter { $0.date >= today && !(ranToday && $0.date == today) && !(todayOnly && $0.date != today) }
        if let last = pending.map(\.date).max() {
            let now = Self.sessions(of: plan, today: today, through: last, raceDay: raceDay, runs: runs)
            if pending.contains(where: { day in Set(day.workouts) != Set(now.filter { $0.date == day.date }.map(\.workout)) }) {
                parts.insert(.plan)
            }
        }
        if let race, let goal, let raceDay, raceDay >= today, !(ranToday && raceDay == today), !(todayOnly && raceDay != today),
           race.isBehind(goal: goal, vdot: vdot, zone: zone) {
            parts.insert(.strategy)
        }
        return parts
    }
}

extension WatchPlan.Race {
    /// Si la estrategia de ahora es otra: has cambiado la carrera, o tu forma ya da un tiempo bastante distinto.
    func isBehind(goal now: GoalRace, vdot: Double?, zone: TimeZone) -> Bool {
        let before = goal.moved(to: zone), now = now.moved(to: zone)
        func minute(_ g: GoalRace) -> Int { Int((g.date.timeIntervalSince1970 / 60).rounded(.down)) }
        guard minute(before) == minute(now) else { return true }
        if before != now {
            // Con la misma forma para las dos, solo cuenta lo que hayas cambiado de la carrera y se note en el reloj.
            let v = vdot ?? 45
            let old = RaceStrategist.plan(goal: before, vdot: v)?.workout(for: before)
            guard old == RaceStrategist.plan(goal: now, vdot: v)?.workout(for: now) else { return true }
        }
        guard let vdot, let current = RaceStrategist.plan(goal: now, vdot: vdot), seconds > 0 else { return false }
        return abs(current.targetSeconds - seconds) > WatchPlan.raceTolerance * seconds
    }
}
