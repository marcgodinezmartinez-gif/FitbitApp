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
        /// 0 si aún no se sabe: se apunta en cuanto se calcula tu forma (`learn`).
        public var seconds: Double

        public init(goal: GoalRace, seconds: Double) {
            self.goal = goal
            self.seconds = seconds
        }

        /// Con tu forma de ahora, si ya se ha calculado. La del plan no sirve: puede ser otra, y luego parecería que la estrategia ha cambiado.
        init(goal: GoalRace, vdot: Double?) {
            self.init(goal: goal, seconds: vdot.flatMap { RaceStrategist.plan(goal: goal, vdot: $0)?.targetSeconds } ?? 0)
        }
    }

    /// Lo que puede quedarse atrás.
    public enum Part: Sendable, Hashable { case plan, strategy }

    /// Cuánto tiene que cambiar el tiempo previsto para que la estrategia del reloj ya no valga (su aviso deja ±5 s/km).
    static let raceTolerance = 0.02
    /// Los días del plan que se mandan de una vez, con el de hoy.
    public static let sentDays = 14

    public var days: [Day]
    public var race: Race?

    public init(days: [Day] = [], race: Race? = nil) {
        self.days = days
        self.race = race
    }

    /// Lo que mandó una versión que aún no lo apuntaba, visto en el propio reloj: el día y el nombre de cada entreno, y el día de la
    /// estrategia. Si ya no es lo que toca ese día, se apunta como otra cosa: así sale el aviso.
    public init(found sessions: [(date: LocalDate, title: String)], strategyOn strategyDay: LocalDate?, plan: TrainingPlan?, goal: GoalRace,
                vdot: Double?, today: LocalDate, zone: TimeZone) {
        let raceDay = LocalDate(goal.date, timeZone: zone)
        days = Dictionary(grouping: sessions.filter { $0.date != raceDay }, by: \.date).map { date, items in
            Day(date: date, workouts: items.map { item in
                plan?.sessions.first { $0.date == date && $0.workout.title == item.title }?.workout
                    ?? StructuredWorkout(id: "watch", kind: .easy, title: item.title, purpose: "", blocks: [])
            })
        }
        // Si lleva todas las del plan hasta su último entreno (la de hoy, quizá ya no), los descansos de en medio también se conocen: si luego
        // pasa ahí una sesión, no la tiene. Si le falta alguna, puede que solo mandaras una suelta, y de los demás días no se sabe nada.
        if let plan, let last = days.map(\.date).max(), last >= today {
            let onWatch = Set(days.map(\.date)), planned = Set(plan.sessions.map(\.date)).subtracting([raceDay])
            if planned.allSatisfy({ $0 <= today || $0 > last || onWatch.contains($0) }) {
                days += (0...last.days(since: today)).map { today.adding(days: $0) }
                    .filter { !onWatch.contains($0) && !planned.contains($0) && $0 != raceDay }.map { Day(date: $0, workouts: []) }
            }
        }
        days.sort { $0.date < $1.date }
        if let strategyDay {
            var sent = goal
            sent.date += Double(strategyDay.days(since: raceDay)) * 86_400
            race = Race(goal: sent, vdot: vdot)
        }
    }

    public var isEmpty: Bool { days.isEmpty && race == nil }

    /// Si un cambio del plan toca algún día, de los que se mandan, del que no se sabe qué lleva el reloj: no se mandó o se mandó suelto.
    public func isUnsure(before: TrainingPlan, after: TrainingPlan?, today: LocalDate) -> Bool {
        let known = Set(days.map(\.date)), end = today.adding(days: Self.sentDays)
        return Set(before.sessions).symmetricDifference(after?.sessions ?? []).contains { $0.date >= today && $0.date < end && !known.contains($0.date) }
    }

    /// Apunta el tiempo que persigue la estrategia si, al reconocerla o darla por buena, aún no se sabía tu forma. Dice si ha cambiado algo.
    public mutating func learn(vdot: Double?) -> Bool {
        guard let old = race, old.seconds == 0 else { return false }
        let new = Race(goal: old.goal, vdot: vdot)
        race = new
        return new != old
    }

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
    public mutating func settle(plan: TrainingPlan?, goal: GoalRace?, vdot: Double?, runs: [RunDay], today: LocalDate, zone: TimeZone,
                                todayOnly: Bool = false) {
        let raceDay = goal.map { LocalDate($0.date, timeZone: zone) }
        if let last = days.map(\.date).max() {
            let now = Self.sessions(of: plan, today: today, through: last, raceDay: raceDay, runs: runs)
            for i in days.indices where !todayOnly || days[i].date == today {
                days[i].workouts = now.filter { $0.date == days[i].date }.map(\.workout)
            }
        }
        // La estrategia de una carrera que ya has corrido no está en el reloj.
        if let old = race, let goal, !todayOnly || raceDay == today {
            race = old.goal.isAhead(today: today, runs: runs, zone: zone) ? Race(goal: goal, vdot: vdot) : nil
        }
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
            if pending.contains(where: { day in Set(day.workouts.map(\.onWatch)) != Set(now.filter { $0.date == day.date }.map(\.workout.onWatch)) }) {
                parts.insert(.plan)
            }
        }
        if let race, let goal, race.goal.isAhead(today: today, runs: runs, zone: zone), goal.isAhead(today: today, runs: runs, zone: zone),
           !(todayOnly && raceDay != today), race.isBehind(goal: goal, vdot: vdot, zone: zone) {
            parts.insert(.strategy)
        }
        return parts
    }
}

extension GoalRace {
    /// Si aún está por correr: deja de estarlo al pasar su día o, ese mismo día, con una carrera de al menos el 70 % de su distancia (un
    /// calentamiento aparte no cuenta).
    public func isAhead(today: LocalDate, runs: [RunDay], zone: TimeZone) -> Bool {
        let day = LocalDate(moved(to: zone).date, timeZone: zone)
        return day > today || (day == today && !runs.contains { $0.date == today && $0.distanceM >= PlanBuilder.doneShare * distanceM })
    }
}

extension StructuredWorkout {
    /// Lo que se ve de él en el reloj: el nombre y los pasos con su objetivo. El ritmo que la app calcula para los que no lo llevan no se manda.
    var onWatch: StructuredWorkout {
        func shown(_ step: WorkoutStepPlan) -> WorkoutStepPlan {
            var step = step
            step.expectedPace = 0
            return step
        }
        var workout = self
        workout.id = ""
        workout.purpose = ""
        workout.warmup = warmup.map(shown)
        workout.blocks = blocks.map { WorkoutBlockPlan(steps: $0.steps.map(shown), iterations: $0.iterations) }
        workout.cooldown = cooldown.map(shown)
        return workout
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
