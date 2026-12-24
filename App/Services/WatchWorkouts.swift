import Foundation
import HealthKit
import WorkoutKit
import MetricsKit
import RunKit

/// Entrenos estructurados en el Apple Watch (WorkoutKit): cada paso con su objetivo (distancia o tiempo) y su aviso de ritmo
/// o de zona de FC. Se programan para un día y aparecen en la app Entreno del reloj, con el nombre de Recupera.
enum WatchWorkouts {
    static var isSupported: Bool { WorkoutScheduler.isSupported }

    static func goal(_ g: StepGoal) -> WorkoutGoal {
        switch g {
        case .distance(let m): return .distance(m, .meters)
        case .time(let s): return .time(s, .seconds)
        case .open: return .open
        }
    }

    /// Aviso de ritmo (rango de velocidad) o de zona de FC, si el reloj lo admite en una carrera al aire libre.
    static func alert(_ t: WorkoutTarget) -> (any WorkoutAlert)? {
        if let fast = t.paceFast, let slow = t.paceSlow, fast > 0, slow > fast {
            let lo = Measurement(value: 1000 / slow, unit: UnitSpeed.metersPerSecond)
            let hi = Measurement(value: 1000 / fast, unit: UnitSpeed.metersPerSecond)
            let a = SpeedRangeAlert(target: lo...hi, metric: .current)
            return CustomWorkout.supportsAlert(a, activity: .running, location: .outdoor) ? a : nil
        }
        if let z = t.heartRateZone {
            let a = HeartRateZoneAlert(zone: z)
            return CustomWorkout.supportsAlert(a, activity: .running, location: .outdoor) ? a : nil
        }
        return nil
    }

    static func step(_ s: WorkoutStepPlan) -> WorkoutStep {
        WorkoutStep(goal: goal(s.goal), alert: alert(s.target), displayName: s.label)
    }

    static func custom(_ w: StructuredWorkout) -> CustomWorkout {
        let blocks = w.blocks.map { b in
            IntervalBlock(steps: b.steps.map { IntervalStep($0.purpose == .recovery ? .recovery : .work, step: step($0)) },
                          iterations: max(1, b.iterations))
        }
        return CustomWorkout(activity: .running, location: .outdoor, displayName: w.title, warmup: w.warmup.map(step),
                             blocks: blocks, cooldown: w.cooldown.map(step))
    }

    static func plan(_ w: StructuredWorkout) -> WorkoutPlan { WorkoutPlan(.custom(custom(w))) }

    /// Así empieza el identificador de las sesiones del plan («RECU» en ASCII): al volver a mandarlo se quitan todas, también las
    /// de días que se han quedado sin sesión, y no los entrenos sueltos.
    private static let planMark = "52454355"

    private static func isPlanSession(_ plan: WorkoutPlan) -> Bool { plan.id.uuidString.hasPrefix(planMark) }

    private static func planSession(_ w: StructuredWorkout) -> WorkoutPlan {
        let id = UUID(uuidString: planMark + String(UUID().uuidString.dropFirst(planMark.count)))
        return WorkoutPlan(.custom(custom(w)), id: id ?? UUID())
    }

    private static func matches(_ plan: WorkoutPlan, _ day: LocalDate, _ sessions: [PlannedSession]) -> Bool {
        sessions.contains { $0.date == day && $0.workout.title == title(plan) }
    }

    private static func isStrategy(_ plan: WorkoutPlan) -> Bool { title(plan)?.hasSuffix(RaceStrategy.titleSuffix) ?? false }

    enum Failure: LocalizedError {
        case notSupported, denied, demo, full

        var errorDescription: String? {
            switch self {
            case .notSupported: return "Este iPhone no puede enviar entrenos al Apple Watch (hace falta un Watch emparejado con watchOS 10 o posterior)."
            case .demo: return "En el modo demostración no se manda nada al reloj."
            case .full: return "El Apple Watch ya tiene el máximo de entrenos programados: quita alguno en el reloj y vuelve a probar."
            case .denied: return "Recupera no tiene permiso para programar entrenos en el Watch. Actívalo en Ajustes › Privacidad y seguridad."
            }
        }
    }

    /// Permiso para programar entrenos (se pide la primera vez).
    static func authorize() async throws {
        guard isSupported else { throw Failure.notSupported }
        let scheduler = WorkoutScheduler.shared
        var state = await scheduler.authorizationState
        if state != .authorized { state = await scheduler.requestAuthorization() }
        guard state == .authorized else { throw Failure.denied }
    }

    /// Las sesiones del plan salen a las 7 (en el reloj se pueden empezar a cualquier hora del día).
    static func components(_ date: LocalDate, hour: Int = 7, minute: Int = 0) -> DateComponents {
        var c = DateComponents()
        c.year = date.year
        c.month = date.month
        c.day = date.day
        c.hour = hour
        c.minute = minute
        return c
    }

    /// Una hora antes de la salida, el mismo día.
    static func raceTime(_ goal: GoalRace, on date: LocalDate) -> DateComponents {
        let c = Calendar.current.dateComponents([.hour, .minute], from: goal.date)
        let minutes = max(0, (c.hour ?? 8) * 60 + (c.minute ?? 0) - 60)
        return components(date, hour: minutes / 60, minute: minutes % 60)
    }

    static func title(_ plan: WorkoutPlan) -> String? {
        if case .custom(let c) = plan.workout { return c.displayName }
        return nil
    }

    /// El día de un entreno programado.
    private static func day(_ c: DateComponents) -> LocalDate? {
        guard let y = c.year, let m = c.month, let d = c.day else { return nil }
        return LocalDate(year: y, month: m, day: d)
    }

    /// Quita lo que Recupera tenga programado y cumpla la condición, y lo de días ya pasados: volver a mandar sustituye en vez de
    /// duplicar.
    private static func clear(before today: LocalDate, where replaced: (WorkoutPlan, LocalDate) -> Bool) async {
        let scheduler = WorkoutScheduler.shared
        for item in await scheduler.scheduledWorkouts {
            guard let day = day(item.date) else { continue }
            if day < today || replaced(item.plan, day) { await scheduler.remove(item.plan, at: item.date) }
        }
    }

    /// Programa el entreno para ese día: aparece en Entreno › Programados del Watch. Si es la sesión del plan de ese día (`planned`),
    /// sustituye a la que hubiera, que puede ser la de antes de un cambio; si es uno suelto, solo a él mismo.
    static func schedule(_ w: StructuredWorkout, on date: LocalDate, today: LocalDate, planned: Bool = false) async throws {
        try await authorize()
        await clear(before: today) { plan, day in
            day == date && (title(plan) == w.title || (planned && !isStrategy(plan)))
        }
        await WorkoutScheduler.shared.schedule(planned ? planSession(w) : plan(w), at: components(date))
    }

    /// Programa la estrategia para el día de la carrera, en vez de lo que hubiera ese día (la carrera del plan) y de cualquier otra
    /// estrategia, por si has cambiado la carrera de fecha o de nombre.
    static func schedule(_ strategy: RaceStrategy, for goal: GoalRace, on date: LocalDate, today: LocalDate) async throws {
        try await authorize()
        await clear(before: today) { plan, day in day == date || isStrategy(plan) }
        await WorkoutScheduler.shared.schedule(plan(strategy.workout(for: goal)), at: raceTime(goal, on: date))
    }

    /// Programa las sesiones del plan en vez de las que hubiera y, el día de la carrera, la estrategia. La carrera cuenta si cae antes
    /// de `last` o si el reloj ya llevaba una estrategia (`afterRace`: la de la carrera que has corrido hoy no): si la has aplazado, no puede
    /// quedarse la de antes. El reloj admite un máximo: se mandan las más cercanas. `old`: las que tenía el plan antes, que pudo mandar una
    /// versión que no las marcaba. Devuelve lo que ha entrado.
    static func schedule(_ sessions: [PlannedSession], replacing old: [PlannedSession],
                         race: (strategy: RaceStrategy, goal: GoalRace, day: LocalDate)?, afterRace: Bool, through last: LocalDate,
                         today: LocalDate) async throws -> (sessions: [PlannedSession], strategy: Bool) {
        try await authorize()
        let scheduler = WorkoutScheduler.shared
        let pending = afterRace ? today.adding(days: 1) : today
        let hasStrategy = (await scheduler.scheduledWorkouts).contains { isStrategy($0.plan) && (day($0.date) ?? today) >= pending }
        let race = race.flatMap { $0.day <= last || hasStrategy ? $0 : nil }
        let days = Set(sessions.map(\.date) + (race.map { [$0.day] } ?? []))
        await clear(before: today) { plan, day in
            isStrategy(plan) ? race != nil : days.contains(day) || isPlanSession(plan) || matches(plan, day, old)
        }
        let free = WorkoutScheduler.maxAllowedScheduledWorkoutCount - (await scheduler.scheduledWorkouts).count
        guard free > 0 || (sessions.isEmpty && race == nil) else { throw Failure.full }
        let sent = Array(sessions.sorted { $0.date < $1.date }.prefix(max(0, free)))
        for s in sent { await scheduler.schedule(planSession(s.workout), at: components(s.date)) }
        guard let race, sent.count < free else { return (sent, false) }
        await scheduler.schedule(plan(race.strategy.workout(for: race.goal)), at: raceTime(race.goal, on: race.day))
        return (sent, true)
    }

    /// Lo que el reloj tiene programado de hoy en adelante: las sesiones del plan (las marcadas y las de versiones que no las marcaban, si
    /// están en él) y el día de la estrategia. Sin permiso no hay nada.
    static func scheduled(from today: LocalDate, plan sessions: [PlannedSession]) async -> (sessions: [(date: LocalDate, title: String)], strategyDay: LocalDate?) {
        guard isSupported, await WorkoutScheduler.shared.authorizationState == .authorized else { return ([], nil) }
        var found: [(date: LocalDate, title: String)] = [], strategyDay: LocalDate?
        for item in await WorkoutScheduler.shared.scheduledWorkouts {
            guard let day = day(item.date), day >= today, let title = title(item.plan) else { continue }
            if isStrategy(item.plan) { strategyDay = day } else if isPlanSession(item.plan) || matches(item.plan, day, sessions) { found.append((day, title)) }
        }
        return (found, strategyDay)
    }

    /// Quita del Watch lo que quede del plan y, si ya no hay carrera, su estrategia. Sin permiso no hay nada que quitar.
    static func removePlan(_ sessions: [PlannedSession], andStrategy: Bool, today: LocalDate) async {
        guard isSupported, await WorkoutScheduler.shared.authorizationState == .authorized else { return }
        await clear(before: today) { plan, day in
            isStrategy(plan) ? andStrategy : isPlanSession(plan) || matches(plan, day, sessions)
        }
    }

    /// Quita del Watch todo lo que haya programado Recupera.
    static func removeAll() async {
        guard isSupported, await WorkoutScheduler.shared.authorizationState == .authorized else { return }
        await WorkoutScheduler.shared.removeAllWorkouts()
    }
}
