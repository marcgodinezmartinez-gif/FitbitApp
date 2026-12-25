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
        /// Recuperación en rojo: hoy, como mucho, un trote (y la sesión de calidad, otro día).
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

    /// Si cambia lo que toca ese día (en Hoy salen solo esas).
    public func affects(_ day: LocalDate) -> Bool {
        kind != .repace && edits.contains { ($0.workoutID != nil && $0.date == day) || $0.replacement?.date == day }
    }
}

/// Un día que cambia con una propuesta: qué tocaba y qué tocaría. Sin entreno, descanso.
public struct PlanDayChange: Sendable, Hashable, Identifiable {
    public var date: LocalDate
    public var before: StructuredWorkout?
    public var after: StructuredWorkout?
    public var id: LocalDate { date }
}

extension PlanAdjustment {
    /// Los días que cambian de hoy en adelante, tal como quedarían. Al poner los ritmos al día no sale ninguno: cambian todos.
    public func changes(in plan: TrainingPlan, from today: LocalDate) -> [PlanDayChange] {
        guard kind != .repace else { return [] }
        let new = PlanAdapter.apply(self, to: plan)
        return Set(edits.flatMap { [$0.date, $0.replacement?.date].compactMap { $0 } }).filter { $0 >= today }.sorted().compactMap { day in
            let before = plan.mainSession(on: day)?.workout, after = new.mainSession(on: day)?.workout
            return before == after ? nil : PlanDayChange(date: day, before: before, after: after)
        }
    }
}

/// El plan que se adapta a ti: a tu recuperación de hoy, a lo que te saltas y a lo que mejoras.
public enum PlanAdapter {
    /// Diferencia de VDOT a partir de la cual se proponen ritmos nuevos.
    public static let vdotStep = 1.0
    /// Sesiones saltadas que se intentan recolocar (días hacia atrás).
    static let missedWindow = 3

    /// Propuestas para hoy, de la más urgente a la menos.
    public static func proposals(plan: TrainingPlan, runs: [RunDay], today: LocalDate, recovery: Int?, zone: RecoveryZone?,
                                 vdot: Double?, weekdayName: (LocalDate) -> String = defaultWeekday) -> [PlanAdjustment] {
        // El día de la carrera no se toca nada, tampoco los ritmos.
        guard raceDay(plan) != today else { return [] }
        let p = paces(plan)
        return [
            zone.flatMap { todayProposal(plan: plan, p, runs: runs, today: today, recovery: recovery, zone: $0) },
            missedProposal(plan: plan, p, runs: runs, today: today, zone: zone, weekdayName: weekdayName),
            vdot.flatMap { repaceProposal(plan: plan, p, runs: runs, today: today, vdot: $0) },
        ].compactMap { $0 }
    }

    /// Hoy, según la recuperación. Como mucho un cambio al día para cada sesión: una vez aceptado, no se vuelve a recortar.
    static func todayProposal(plan: TrainingPlan, _ p: PaceSet, runs: [RunDay], today: LocalDate, recovery: Int?, zone: RecoveryZone) -> PlanAdjustment? {
        guard let session = plan.mainSession(on: today), session.workout.kind != .race, session.adaptedOn != today,
              PlanBuilder.status(of: session, runs: runs, today: today) == .today else { return nil }
        let w = session.workout
        let score = recovery.map { " (\($0) %)" } ?? ""
        func swap(_ new: StructuredWorkout) -> PlanEdit {
            PlanEdit(date: today, workoutID: w.id, replacement: PlannedSession(date: today, workout: new, adaptedOn: today))
        }
        switch zone {
        case .low where w.kind.isQuality || w.kind == .long:
            return postponed(session, plan: plan, p, today: today, score: score)
        case .low where w.kind == .easy || w.kind == .strides:
            let jog = redDayJog(insteadOf: [w], p)
            return PlanAdjustment(kind: .easierToday, title: "Hoy, \(jog.title.lowercased()) muy suave",
                                  reason: "Tu recuperación está en rojo\(score): si sales, que sea para soltar piernas.",
                                  edits: [swap(jog)], id: "easierToday-\(today.isoString)-\(w.id)")
        case .medium where w.kind.isQuality:
            guard let short = WorkoutLibrary.shortened(w, p) else { return nil }
            return PlanAdjustment(kind: .shorterToday, title: "Hoy, versión corta: \(short.title.replacingOccurrences(of: "Fartlek: ", with: "fartlek de "))",
                                  reason: "Tu recuperación está en amarillo\(score): calidad sí, pero menos cantidad.",
                                  edits: [swap(short)], id: "shorterToday-\(today.isoString)-\(w.id)")
        default:
            return nil
        }
    }

    /// Lo máximo que se propone un día en rojo: un trote muy suave de media hora, y más corto que cualquiera de las sesiones a las
    /// que sustituye (como poco, 15 min).
    static func redDayJog(insteadOf sessions: [StructuredWorkout], _ p: PaceSet) -> StructuredWorkout {
        let shortest = sessions.map(\.estimatedSeconds).min() ?? 0
        return WorkoutLibrary.recovery(minutes: min(30, max(15, (shortest / 60 * 0.75 / 5).rounded(.down) * 5)), p)
    }

    /// En rojo, la sesión dura de hoy pasa a otro día de la semana si cabe (la tirada larga no: quedaría pegada a las demás), sin
    /// sumar días ni km: el trote de hoy sustituye al rodaje que quedaba y, si no queda ninguno o la sesión ya venía de otro día,
    /// descanso.
    private static func postponed(_ session: PlannedSession, plan: TrainingPlan, _ p: PaceSet, today: LocalDate, score: String) -> PlanAdjustment {
        let w = session.workout
        let slot = w.kind == .long ? nil : freeSlot(in: plan, after: today, raceDay: raceDay(plan), freeing: today)
        // El rodaje que el trote de hoy va a sustituir.
        let later = plan.week(containing: today)?.sessions.first {
            $0.date > today && ($0.workout.kind == .easy || $0.workout.kind == .strides)
        }
        let jog: StructuredWorkout?
        if session.adaptedOn != nil {
            jog = nil   // ya venía de otro día
        } else if slot != nil {
            jog = later.map { redDayJog(insteadOf: [w, $0.workout], p) }
        } else {
            jog = redDayJog(insteadOf: [w], p)
        }
        var edits = [PlanEdit(date: today, workoutID: w.id,
                              replacement: jog.map { PlannedSession(date: today, workout: $0, adaptedOn: today) })]
        var reason = "Tu recuperación está en rojo\(score): hoy, entrenar fuerte suma más fatiga que forma."
        if let slot {
            if jog != nil, let later { edits.append(PlanEdit(date: later.date, workoutID: later.workout.id, replacement: nil)) }
            edits.append(PlanEdit(date: slot, workoutID: nil, replacement: PlannedSession(date: slot, workout: w, adaptedOn: today)))
        } else {
            reason += w.kind == .long ? " La tirada larga se queda fuera esta semana."
                : " «\(w.title)» se queda fuera esta semana: no cabe sin juntarla con otra sesión dura."
        }
        return PlanAdjustment(kind: .easierToday, title: jog.map { "Hoy, \($0.title.lowercased()) muy suave" } ?? "Hoy, descanso",
                              reason: reason, edits: edits, id: "easierToday-\(today.isoString)-\(w.id)")
    }

    /// La última sesión de calidad que te saltaste estos días, a un hueco de la semana sin juntarla con otra dura. Hoy no, si
    /// estás en rojo o ya has corrido; en amarillo, hoy va en versión corta.
    static func missedProposal(plan: TrainingPlan, _ p: PaceSet, runs: [RunDay], today: LocalDate, zone: RecoveryZone?,
                               weekdayName: (LocalDate) -> String) -> PlanAdjustment? {
        guard let week = plan.week(containing: today) else { return nil }
        let notToday = zone == .low || runs.contains { $0.date == today }
        for session in week.sessions.reversed() where session.date < today && today.days(since: session.date) <= missedWindow
            && session.workout.kind.isQuality && session.workout.kind != .race {
            // Con los ritmos de ahora: puede que los hayas puesto al día después de saltártela.
            let w = WorkoutLibrary.rebuild(session.workout, p, goal: plan.goal) ?? session.workout
            // Si la víspera o después, un día sin sesión, corriste algo parecido, seguramente era esta.
            let doneAnotherDay = runs.contains {
                $0.date >= session.date.adding(days: -1) && $0.date <= today && plan.sessions(on: $0.date).isEmpty
                    && $0.distanceM >= PlanBuilder.doneShare * w.estimatedMeters
            }
            guard !doneAnotherDay, PlanBuilder.status(of: session, runs: runs, today: today) == .missed,
                  let slot = freeSlot(in: plan, after: notToday ? today : today.adding(days: -1), raceDay: raceDay(plan), freeing: session.date)
            else { continue }
            let when = slot == today ? "hoy" : "el \(weekdayName(slot))"
            let short = slot == today && zone == .medium ? WorkoutLibrary.shortened(w, p) : nil
            var reason = "Te la saltaste el \(weekdayName(session.date)); \(when) hay hueco sin juntarla con otra sesión dura."
            if let short { reason += " Con la recuperación en amarillo, en versión corta: \(short.title)." }
            return PlanAdjustment(kind: .moveMissed, title: "Recolocar «\(w.title)» \(when)", reason: reason,
                                  edits: [PlanEdit(date: session.date, workoutID: w.id,
                                                   replacement: PlannedSession(date: slot, workout: short ?? w, adaptedOn: today))],
                                  id: "moveMissed-\(session.date.isoString)-\(w.id)")
        }
        return nil
    }

    /// Ritmos al día en todo lo que queda por hacer si tu VDOT ha cambiado.
    static func repaceProposal(plan: TrainingPlan, _ p: PaceSet, runs: [RunDay], today: LocalDate, vdot v: Double) -> PlanAdjustment? {
        guard abs(v - plan.vdot) >= vdotStep else { return nil }
        var newPlan = plan
        newPlan.vdot = v
        let np = paces(newPlan)
        let edits = plan.sessions.compactMap { s -> PlanEdit? in
            guard s.date >= today, PlanBuilder.status(of: s, runs: runs, today: today).isPending,
                  let rebuilt = WorkoutLibrary.rebuild(s.workout, np, goal: plan.goal), rebuilt != s.workout else { return nil }
            return PlanEdit(date: s.date, workoutID: s.workout.id, replacement: PlannedSession(date: s.date, workout: rebuilt, adaptedOn: s.adaptedOn))
        }
        guard !edits.isEmpty else { return nil }
        let delta = abs(Int((p.threshold - np.threshold).rounded()))
        return PlanAdjustment(kind: .repace, title: "Ritmos al día: VDOT de \(decimal(plan.vdot)) a \(decimal(v))",
                              reason: v > plan.vdot
                                  ? "Has mejorado: tus ritmos de umbral y de series serán unos \(delta)\u{00A0}s/\u{2060}km más rápidos."
                                  : "Tus últimas carreras apuntan más abajo: ritmos unos \(delta)\u{00A0}s/\u{2060}km más suaves para no pasarte.",
                              edits: edits, newVDOT: v, id: "\(repacePrefix)\(Int((v * 10).rounded()))")
    }

    static let repacePrefix = "repace-"

    /// Si el identificador es de una propuesta de ritmos al día.
    public static func isRepace(id: String) -> Bool { id.hasPrefix(repacePrefix) }

    /// Si ya le dijiste «Ahora no». La de los ritmos no vuelve hasta que tu VDOT cambie otro punto: sube y baja unas décimas de
    /// una carrera a otra.
    public static func isDismissed(_ a: PlanAdjustment, ids: Set<String>) -> Bool {
        guard let v = a.newVDOT else { return ids.contains(a.id) }
        return ids.contains { id in
            guard id.hasPrefix(repacePrefix), let old = Double(id.dropFirst(repacePrefix.count)) else { return false }
            return abs(old / 10 - v) < vdotStep
        }
    }

    static func raceDay(_ plan: TrainingPlan) -> LocalDate? { plan.sessions.first { $0.workout.kind == .race }?.date }

    /// El plan con la propuesta hecha.
    public static func apply(_ adjustment: PlanAdjustment, to plan: TrainingPlan) -> TrainingPlan {
        var plan = plan
        for edit in adjustment.edits {
            if let id = edit.workoutID {
                let old = plan.sessions.contains { $0.date == edit.date && $0.workout.id == id }
                guard old else { continue }   // ya no está: no se añade otra
                for w in plan.weeks.indices {
                    plan.weeks[w].sessions.removeAll { $0.date == edit.date && $0.workout.id == id }
                }
            }
            if let new = edit.replacement, !plan.sessions.contains(where: { $0.id == new.id }), let w = plan.weeks.firstIndex(where: { new.date >= $0.start && new.date < $0.start.adding(days: 7) }) {
                plan.weeks[w].sessions.append(new)
                plan.weeks[w].sessions.sort { $0.date < $1.date }
            }
        }
        if let v = adjustment.newVDOT { plan.vdot = v }
        return plan
    }

    /// El plan con la carrera editada (nombre, objetivo, recorrido o tiempo previsto; el día y la distancia, los mismos): la carrera y
    /// las sesiones a ritmo de carrera que quedan, al día.
    public static func updating(_ plan: TrainingPlan, goal: GoalRace, today: LocalDate) -> TrainingPlan {
        var plan = plan
        plan.goal = goal
        let p = paces(plan)
        for w in plan.weeks.indices {
            for i in plan.weeks[w].sessions.indices {
                let s = plan.weeks[w].sessions[i]
                guard s.date >= today, s.workout.kind == .race || s.workout.kind == .racePace,
                      let new = WorkoutLibrary.rebuild(s.workout, p, goal: goal) else { continue }
                plan.weeks[w].sessions[i].workout = new
            }
        }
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
        let racePace = goal.target.map { $0 / goal.distanceM * 1000 }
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

    /// Versión corta de una sesión de calidad (un tercio menos), con los mismos ritmos; `nil` si no se puede acortar más.
    public static func shortened(_ w: StructuredWorkout, _ p: PaceSet) -> StructuredWorkout? {
        smaller(w, p).flatMap { $0.id == w.id ? nil : $0 }
    }

    private static func smaller(_ w: StructuredWorkout, _ p: PaceSet) -> StructuredWorkout? {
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

    /// La sesión de calidad con el mayor trabajo posible que no pase de `limit` metros, contando el calentamiento: menos series y, si ni así,
    /// más cortas (a igual trabajo, las más largas). Si no cabe ni la más pequeña, un rodaje con progresiones.
    static func fitted(_ w: StructuredWorkout, meters limit: Double, _ p: PaceSet) -> StructuredWorkout {
        guard w.estimatedMeters > limit, let n = parameters(w) else { return w }
        /// Las combinaciones de series que caben en el trabajo de la original, de más a menos.
        func options(_ sizes: [Int], from fewest: Int, make: (Int, Double) -> StructuredWorkout) -> [StructuredWorkout] {
            guard n.count >= 2 else { return [] }
            let work = n[0] * n[1]
            var all: [(reps: Int, size: Int)] = []
            for size in [n[1]] + sizes.filter({ $0 < n[1] }) where fewest * size <= work {
                for reps in fewest...(work / size) { all.append((reps, size)) }
            }
            all.sort { ($0.reps * $0.size, $0.size) > ($1.reps * $1.size, $1.size) }
            return all.map { make($0.reps, Double($0.size)) }
        }
        let list: [StructuredWorkout]
        switch w.kind {
        case .intervals: list = options([800, 600, 400], from: 3) { intervals(reps: $0, meters: $1, p) }
        case .threshold: list = options([2000, 1600, 1200, 1000], from: 2) { threshold(reps: $0, meters: $1, p) }
        case .racePace: list = options([3000, 2000, 1000], from: 2) { racePace(reps: $0, meters: $1, p) }
        case .repetitions: list = options([200], from: 4) { repetitions(reps: $0, meters: $1, p) }
        case .hills: list = options([], from: 4) { hills(reps: $0, seconds: $1, p) }
        case .fartlek: list = n.count < 3 ? [] : stride(from: n[0], through: 4, by: -1).map { fartlek(reps: $0, on: Double(n[1]), off: Double(n[2]), p) }
        case .tempo: list = [20, 15, 10].filter { $0 < n[0] }.map { tempo(minutes: Double($0), p) }
        case .marathonPace: list = stride(from: n[0] / 1000 * 1000, through: 4000, by: -1000).map { marathonPace(meters: Double($0), p) }
        default: return w
        }
        return list.first { $0.estimatedMeters <= limit } ?? strides(totalMeters: limit, p)
    }

    /// Un rodaje con seis progresiones que, con ellas, sume unos `total` metros.
    static func strides(totalMeters total: Double, _ p: PaceSet) -> StructuredWorkout {
        let extra = strides(meters: 0, reps: 6, p).estimatedMeters
        return strides(meters: max(2000, ((total - extra) / 500).rounded() * 500), reps: 6, p)
    }
}
