import Foundation
import MetricsKit

/// Un cambio en una sesión del plan: se quita la que había (día y entreno) y, si hay, se pone otra.
public struct PlanEdit: Sendable, Hashable {
    /// Día y entreno de la sesión que cambia; sin entreno, solo se añade la nueva.
    public var date: LocalDate
    public var workoutID: String?
    /// Lo que la sustituye (otro entreno u otro día); `nil` la quita.
    public var replacement: PlannedSession?

    public init(date: LocalDate, workoutID: String?, replacement: PlannedSession?) {
        self.date = date
        self.workoutID = workoutID
        self.replacement = replacement
    }
}

/// Una propuesta para el plan (doc. 18 §8): nunca se aplica sola; la aceptas o no.
public struct PlanAdjustment: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable {
        /// Recuperación en rojo: hoy suave (y la sesión de calidad, otro día).
        case easierToday
        /// Recuperación en amarillo: la sesión de calidad, en versión corta.
        case shorterToday
        /// Una sesión de calidad que te saltaste, en un hueco de la semana.
        case moveMissed
        /// Ha cambiado tu VDOT: los ritmos de lo que queda, al día.
        case repace
    }

    public var kind: Kind
    public var title: String
    public var reason: String
    public var edits: [PlanEdit]
    /// VDOT nuevo del plan (al poner los ritmos al día).
    public var newVDOT: Double?
    /// Estable mientras la situación sea la misma (para «ahora no»).
    public var id: String

    public init(kind: Kind, title: String, reason: String, edits: [PlanEdit], newVDOT: Double? = nil, id: String) {
        self.kind = kind
        self.title = title
        self.reason = reason
        self.edits = edits
        self.newVDOT = newVDOT
        self.id = id
    }
}

/// El plan que se adapta a ti: a tu recuperación de hoy, a lo que te saltas y a lo que mejoras.
public enum PlanAdapter {
    /// Diferencia de VDOT a partir de la cual se proponen ritmos nuevos.
    public static let vdotStep = 1.0
    /// Sesiones saltadas que se intentan recolocar (días hacia atrás).
    static let missedWindow = 3

    /// Propuestas para hoy, de la más urgente a la menos.
    public static func proposals(plan: TrainingPlan, runs: [RunSummary], today: LocalDate, recovery: Int?, zone: RecoveryZone?,
                                 vdot: Double?, weekdayName: (LocalDate) -> String = defaultWeekday) -> [PlanAdjustment] {
        var out: [PlanAdjustment] = []
        let p = paces(plan)
        let raceDay = plan.sessions.first { $0.workout.kind == .race }?.date

        // 1 · Hoy, según la recuperación.
        let pending = plan.sessions(on: today).filter {
            switch PlanBuilder.status(of: $0, runs: runs, today: today) {
            case .done, .partial: return false
            default: return $0.workout.kind != .race
            }
        }
        if let session = pending.first, let zone {
            let w = session.workout
            let score = recovery.map { " (\($0) %)" } ?? ""
            switch zone {
            case .low where w.kind.isQuality || w.kind == .long:
                let km = min(8000, max(4000, (w.estimatedMeters * 0.5 / 500).rounded() * 500))
                let easy = WorkoutLibrary.easy(meters: km, p)
                var edits = [PlanEdit(date: today, workoutID: w.id, replacement: PlannedSession(date: today, workout: easy))]
                var reason = "Tu recuperación está en rojo\(score): hoy, entrenar fuerte suma más fatiga que forma."
                if w.kind == .long {
                    reason += " La tirada larga, mejor la semana que viene."
                } else if let slot = freeSlot(in: plan, after: today, raceDay: raceDay, freeing: today) {
                    edits.append(PlanEdit(date: slot, workoutID: nil, replacement: PlannedSession(date: slot, workout: w)))
                    reason += " «\(w.title)» pasa al \(weekdayName(slot))."
                } else {
                    reason += " «\(w.title)» se queda fuera esta semana: mejor que juntarla con otra sesión dura."
                }
                out.append(PlanAdjustment(kind: .easierToday, title: "Hoy, \(easy.title.lowercased())", reason: reason,
                                          edits: edits, id: "easierToday-\(today.isoString)-\(w.id)"))
            case .low where w.kind == .easy:
                let trot = WorkoutLibrary.recovery(minutes: 30, p)
                out.append(PlanAdjustment(kind: .easierToday, title: "Hoy, \(trot.title.lowercased()) muy suave",
                                          reason: "Tu recuperación está en rojo\(score): si sales, que sea para soltar piernas.",
                                          edits: [PlanEdit(date: today, workoutID: w.id, replacement: PlannedSession(date: today, workout: trot))],
                                          id: "easierToday-\(today.isoString)-\(w.id)"))
            case .medium where w.kind.isQuality:
                if let short = WorkoutLibrary.shortened(w, p), short.estimatedMeters < w.estimatedMeters - 1 {
                    out.append(PlanAdjustment(kind: .shorterToday, title: "Hoy, versión corta: \(short.title)",
                                              reason: "Tu recuperación está en amarillo\(score): calidad sí, pero menos cantidad.",
                                              edits: [PlanEdit(date: today, workoutID: w.id, replacement: PlannedSession(date: today, workout: short))],
                                              id: "shorterToday-\(today.isoString)-\(w.id)"))
                }
            default:
                break
            }
        }

        // 2 · Sesiones de calidad saltadas estos días, a un hueco de la semana sin juntarlas con otra dura.
        if let week = plan.week(containing: today) {
            for session in week.sessions where session.date < today && today.days(since: session.date) <= missedWindow
                && session.workout.kind.isQuality && session.workout.kind != .race {
                guard case .missed = PlanBuilder.status(of: session, runs: runs, today: today) else { continue }
                guard let slot = freeSlot(in: plan, after: today.adding(days: -1), raceDay: raceDay, freeing: session.date),
                      slot < week.start.adding(days: 7) else { continue }
                let when = slot == today ? "hoy" : "el \(weekdayName(slot))"
                out.append(PlanAdjustment(kind: .moveMissed, title: "Recolocar «\(session.workout.title)» \(when)",
                                          reason: "Te la saltaste el \(weekdayName(session.date)); \(when) hay hueco sin juntarla con otra sesión dura.",
                                          edits: [PlanEdit(date: session.date, workoutID: session.workout.id,
                                                           replacement: PlannedSession(date: slot, workout: session.workout))],
                                          id: "moveMissed-\(session.date.isoString)-\(session.workout.id)"))
            }
        }

        // 3 · Ritmos al día si tu VDOT ha cambiado.
        if let v = vdot, abs(v - plan.vdot) >= vdotStep {
            var newPlan = plan
            newPlan.vdot = v
            let np = paces(newPlan)
            let edits = plan.sessions.filter { $0.date >= today }.compactMap { s -> PlanEdit? in
                guard let rebuilt = WorkoutLibrary.rebuild(s.workout, np, goal: plan.goal), rebuilt != s.workout else { return nil }
                return PlanEdit(date: s.date, workoutID: s.workout.id, replacement: PlannedSession(date: s.date, workout: rebuilt))
            }
            if !edits.isEmpty {
                let delta = Int((p.threshold - np.threshold).rounded())
                let faster = v > plan.vdot
                let reason = faster
                    ? "Has mejorado: tus ritmos de umbral y de series serán unos \(abs(delta)) s/km más rápidos."
                    : "Tus últimas carreras apuntan más abajo: ritmos unos \(abs(delta)) s/km más suaves para no pasarte."
                out.append(PlanAdjustment(kind: .repace,
                                          title: "Ritmos al día: VDOT de \(decimal(plan.vdot)) a \(decimal(v))",
                                          reason: reason, edits: edits, newVDOT: v, id: "repace-\(Int((v * 10).rounded()))"))
            }
        }
        return out
    }

    /// El plan con la propuesta hecha.
    public static func apply(_ adjustment: PlanAdjustment, to plan: TrainingPlan) -> TrainingPlan {
        var plan = plan
        for edit in adjustment.edits {
            if let id = edit.workoutID {
                for w in plan.weeks.indices {
                    plan.weeks[w].sessions.removeAll { $0.date == edit.date && $0.workout.id == id }
                }
            }
            if let new = edit.replacement, let w = plan.weeks.firstIndex(where: { new.date >= $0.start && new.date < $0.start.adding(days: 7) }) {
                plan.weeks[w].sessions.append(new)
                plan.weeks[w].sessions.sort { $0.date < $1.date }
            }
        }
        if let v = adjustment.newVDOT { plan.vdot = v }
        return plan
    }

    /// Primer día libre después de `after`, en la misma semana del plan, antes de la carrera y sin una sesión dura (calidad o
    /// tirada larga) ni el día antes ni el después. `freeing`: un día cuya sesión dura se va a quitar.
    static func freeSlot(in plan: TrainingPlan, after: LocalDate, raceDay: LocalDate?, freeing: LocalDate?) -> LocalDate? {
        guard let week = plan.week(containing: max(after, plan.weeks.first?.start ?? after)) else { return nil }
        let end = week.start.adding(days: 6)
        func hard(_ d: LocalDate) -> Bool {
            d != freeing && plan.sessions(on: d).contains { $0.workout.kind.isQuality || $0.workout.kind == .long }
        }
        var d = after.adding(days: 1)
        while d <= end {
            if let raceDay, d >= raceDay.adding(days: -2) { return nil }
            if plan.sessions(on: d).isEmpty, !hard(d.adding(days: -1)), !hard(d.adding(days: 1)) { return d }
            d = d.adding(days: 1)
        }
        return nil
    }

    /// Ritmos del plan (los del VDOT del plan y, para la carrera, tu objetivo o la predicción).
    public static func paces(_ plan: TrainingPlan) -> PaceSet {
        let goal = plan.goal
        let racePace = goal.targetSeconds.map { $0 / goal.distanceM * 1000 }
            ?? RacePredictor.predict(race: goal, vdot: plan.vdot).map { $0.totalSeconds / goal.distanceM * 1000 }
        return PaceSet(vdot: plan.vdot, racePace: racePace)
    }

    public static func defaultWeekday(_ d: LocalDate) -> String {
        ["lunes", "martes", "miércoles", "jueves", "viernes", "sábado", "domingo"][max(0, min(6, d.isoWeekday - 1))]
    }

    static func decimal(_ x: Double) -> String { String(format: "%.1f", x).replacingOccurrences(of: ".", with: ",") }
}

extension WorkoutLibrary {
    /// Los números con los que se hizo el entreno (están en su identificador: «intervals-6x800», «long-16000-4000»…).
    static func parameters(_ w: StructuredWorkout) -> [Int]? {
        let prefix = w.kind.rawValue + "-"
        guard w.id.hasPrefix(prefix) else { return nil }
        let numbers = w.id.dropFirst(prefix.count).split(whereSeparator: { $0 == "x" || $0 == "-" }).compactMap { Int($0) }
        return numbers.isEmpty ? nil : numbers
    }

    /// El mismo entreno con otros ritmos; `nil` si no se sabe rehacer.
    public static func rebuild(_ w: StructuredWorkout, _ p: PaceSet, goal: GoalRace? = nil) -> StructuredWorkout? {
        guard let n = parameters(w) else { return nil }
        func at(_ i: Int) -> Int? { n.indices.contains(i) ? n[i] : nil }
        switch w.kind {
        case .easy: return at(0).map { easy(meters: Double($0), p) }
        case .recovery: return at(0).map { recovery(minutes: Double($0), p) }
        case .long: return at(0).map { long(meters: Double($0), finishAtMarathonPace: Double(at(1) ?? 0), p) }
        case .tempo: return at(0).map { tempo(minutes: Double($0), p) }
        case .progression: return at(0).map { progression(meters: Double($0), p) }
        case .marathonPace: return at(0).map { marathonPace(meters: Double($0), p) }
        case .threshold, .intervals, .repetitions, .racePace, .hills:
            guard let reps = at(0), let size = at(1) else { return nil }
            switch w.kind {
            case .threshold: return threshold(reps: reps, meters: Double(size), p)
            case .intervals: return intervals(reps: reps, meters: Double(size), p)
            case .repetitions: return repetitions(reps: reps, meters: Double(size), p)
            case .racePace: return racePace(reps: reps, meters: Double(size), p)
            default: return hills(reps: reps, seconds: Double(size), p)
            }
        case .fartlek:
            guard let reps = at(0), let on = at(1), let off = at(2) else { return nil }
            return fartlek(reps: reps, on: Double(on), off: Double(off), p)
        case .strides:
            guard let meters = at(0), let reps = at(1) else { return nil }
            return strides(meters: Double(meters), reps: reps, p)
        case .race:
            return goal.map { race($0, p) }
        }
    }

    /// Versión corta de una sesión de calidad (un tercio menos), con los mismos ritmos; `nil` si no se puede acortar.
    public static func shortened(_ w: StructuredWorkout, _ p: PaceSet) -> StructuredWorkout? {
        guard let n = parameters(w) else { return nil }
        func fewer(_ reps: Int) -> Int { max(2, Int((Double(reps) * 0.67).rounded())) }
        func round(_ meters: Double, to step: Double) -> Double { max(step, (meters / step).rounded() * step) }
        switch w.kind {
        case .threshold where n.count >= 2: return threshold(reps: fewer(n[0]), meters: Double(n[1]), p)
        case .intervals where n.count >= 2: return intervals(reps: fewer(n[0]), meters: Double(n[1]), p)
        case .repetitions where n.count >= 2: return repetitions(reps: fewer(n[0]), meters: Double(n[1]), p)
        case .racePace where n.count >= 2: return racePace(reps: fewer(n[0]), meters: Double(n[1]), p)
        case .hills where n.count >= 2: return hills(reps: fewer(n[0]), seconds: Double(n[1]), p)
        case .fartlek where n.count >= 3: return fartlek(reps: fewer(n[0]), on: Double(n[1]), off: Double(n[2]), p)
        case .tempo: return tempo(minutes: max(10, (Double(n[0]) * 0.67 / 5).rounded() * 5), p)
        case .progression: return progression(meters: round(Double(n[0]) * 0.67, to: 1000), p)
        case .marathonPace: return marathonPace(meters: round(Double(n[0]) * 0.67, to: 1000), p)
        default: return nil
        }
    }
}
