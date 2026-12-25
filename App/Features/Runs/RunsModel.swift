import Foundation
import Observation
import MetricsKit
import Insights
import Store
import RunKit
import CoachKit

/// Carrera ya analizada: el análisis, lo que se leyó de la base de datos y la serie segundo a segundo (mapa y GPX).
struct LoadedRun: @unchecked Sendable {
    var analysis: RunAnalysis
    var input: RunInput
    var series: RunSeries
}

extension GoalRace {
    /// La salida a la misma hora de reloj en el huso en el que estás: si has viajado, sigue siendo ese día a esa hora.
    var inCurrentZone: GoalRace { moved(to: .current) }
}

/// Datos del apartado «Correr» (doc. 18): resúmenes de todas las carreras, historial, zapatillas y análisis de cada una.
@Observable
final class RunsModel {
    var summaries: [RunSummary] = []
    var history = RunHistory(summaries: [])
    var context = RunContext()
    var shoes: [Shoe] = []
    var assignments: [String: String] = [:]
    var vo2: [VO2MaxValue] = []
    var isLoading = false
    /// Si ya se han analizado una vez: hasta entonces no se sabe si hay carreras o no.
    private(set) var hasLoaded = false
    /// Carreras que fueron récord el día que se corrieron (para marcarlas en la lista).
    var recordIDs: Set<String> = []
    /// Riesgo de lesión: carga de todo el día (aguda frente a crónica) y picos de distancia.
    var risk: InjuryRisk?
    /// Carrera objetivo y plan de entrenamiento hacia ella (doc. 18 §7).
    var goal: GoalRace?
    var plan: TrainingPlan?
    /// Si el plan no llega a la tirada larga que conviene para la carrera, y qué lo arreglaría.
    private(set) var shortfall: PlanShortfall?
    /// Propuestas del plan que has dejado para otro momento («Ahora no»).
    private(set) var dismissed = DismissedState()
    /// El último cambio del plan que has aceptado, para deshacerlo.
    private(set) var lastChange: PlanChange?
    /// Lo que lleva el Watch desde la última vez que le mandaste algo del plan: así se sabe si se ha quedado atrás.
    private(set) var onWatch: WatchPlan?
    /// Las sesiones que ha tenido el plan desde el último envío al Watch: al volver a mandarlo se quitan de allí.
    @ObservationIgnored private var replaced: [PlannedSession] = []
    /// Segmentos propios con tu mejor pasada y cuántas llevas (doc. 18 §8).
    var segments: [Segment] = []
    var segmentBests: [String: SegmentEffort] = [:]
    var segmentCounts: [String: Int] = [:]
    /// En el modo demostración, las pasadas se calculan al vuelo (no se guardan).
    @ObservationIgnored private var demoEfforts: [SegmentEffort] = []
    /// Todas las carreras (también las del historial completo), para abrir cualquiera.
    @ObservationIgnored private var runsByID: [String: FusedActivity] = [:]
    @ObservationIgnored private var loadedVersion = -1
    /// Cambia al vaciar el modelo: lo que se estuviera calculando de antes ya no vale.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var refreshAgain = false
    /// Búsquedas de tus pasadas por un segmento recién creado.
    @ObservationIgnored private var scans = 0
    /// Quien espera a que acabe lo que está en marcha (`finish`).
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    var today: LocalDate { LocalDate(Date(), utcOffsetSeconds: TimeZone.current.secondsFromGMT()) }

    func summary(_ id: String) -> RunSummary? { summaries.first { $0.id == id } }

    func run(_ id: String) -> FusedActivity? { runsByID[id] }

    /// Recalcula lo que falte (en segundo plano) cuando cambian los datos. Si ya hay un cálculo en curso (la primera vez
    /// con años de historial puede tardar), se repite al terminar en vez de lanzar otro a la vez.
    @MainActor
    func refresh(model: AppModel, force: Bool = false) async {
        guard model.output != nil, force || loadedVersion != model.dataVersion else { return }
        if refreshing {
            refreshAgain = true
            return
        }
        refreshing = true
        defer {
            refreshing = false
            isLoading = false
            wakeWaiting()
        }
        repeat {
            refreshAgain = false
            guard let output = model.output else { return }
            loadedVersion = model.dataVersion
            let started = generation
            isLoading = summaries.isEmpty
            loadPlanIfNeeded(model: model)
            let profile = model.displayProfile
            let demo = model.settings.demoMode
            let db = model.db
            let result: ([RunSummary], [FusedActivity]) = await Task.detached(priority: .userInitiated) {
                guard !demo, let db else { return (RunDemo.summaries(output: output, profile: profile), RunLibrary.runs(in: output)) }
                return (try? RunLibrary.refreshAll(db: db, output: output, profile: profile)) ?? ([], RunLibrary.runs(in: output))
            }.value
            // Si mientras tanto has entrado o salido del modo demostración o has borrado tus datos, esto ya no vale.
            guard generation == started else {
                refreshAgain = true
                continue
            }
            summaries = result.0
            runsByID = Dictionary(result.1.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            history = RunHistory(summaries: result.0)
            recordIDs = history.recordRunIDs()
            context = history.context(today: today)
            let loads = Dictionary(output.cycles.filter { !$0.isOpen && $0.hasLoadData }.map { ($0.date, $0.strain.loadRaw) }, uniquingKeysWith: +)
            risk = InjuryRisk.assess(dailyLoads: loads, loadToday: output.current.flatMap { $0.isOpen ? $0.strain.loadRaw : nil },
                                     runs: result.0, today: today)
            if !demo, let db {
                shoes = (try? db.shoes()) ?? []
                assignments = (try? db.shoeAssignments()) ?? [:]
                vo2 = (try? db.vo2maxValues()) ?? []
                readPlan(db)
            } else {
                shoes = Self.demoShoes
                vo2 = model.demoVO2
                if goal == nil { goal = Self.demoGoal(today: today) }
                if plan == nil, let goal, let v = context.vdot {
                    // El de ejemplo se hizo con un VDOT algo más bajo: así se ve cómo el plan pone sus ritmos al día.
                    plan = PlanBuilder.build(goal: goal, vdot: v - 1.5, history: history, today: today, utcOffsetSeconds: offset,
                                             daysPerWeek: 4, longRunWeekday: 7)
                }
            }
            updateShortfall(model: model)
            isLoading = false
            hasLoaded = true
            await adoptWatch(model: model)
            await refreshSegments(model: model, runs: result.1)
        } while refreshAgain
    }

    /// Espera a que acabe lo que esté en marcha: guarda resúmenes y segmentos, y al borrar los datos no puede hacerlo después.
    @MainActor
    func finish() async {
        guard refreshing || scans > 0 else { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    @MainActor
    private func wakeWaiting() {
        guard !refreshing, scans == 0 else { return }
        waiting.forEach { $0.resume() }
        waiting = []
    }

    var offset: Int { TimeZone.current.secondsFromGMT() }

    /// Al entrar o salir del modo demostración, o al borrar tus datos, se empieza de cero: un plan de ejemplo no puede acabar
    /// guardado como tuyo.
    @MainActor
    func reset() {
        generation += 1
        summaries = []
        history = RunHistory(summaries: [])
        context = RunContext()
        shoes = []
        assignments = [:]
        vo2 = []
        recordIDs = []
        risk = nil
        goal = nil
        plan = nil
        shortfall = nil
        hasLoaded = false
        dismissed = DismissedState()
        lastChange = nil
        onWatch = nil
        replaced = []
        segments = []
        segmentBests = [:]
        segmentCounts = [:]
        demoEfforts = []
        runsByID = [:]
        loadedVersion = -1
    }

    // MARK: Carrera objetivo y plan

    static let goalKey = "goal_race"
    static let planKey = "training_plan"

    /// Envoltorios guardados en `app_state` (el estado se fusiona con los valores por defecto: no admite un opcional suelto).
    struct GoalState: Codable { var race: GoalRace? }
    struct PlanState: Codable { var plan: TrainingPlan? }

    /// Predicción para la carrera objetivo con tu VDOT, ajustada a su desnivel y al tiempo.
    var goalPrediction: RacePrediction? {
        guard let goal, let v = context.vdot else { return nil }
        return RacePredictor.predict(race: goal, vdot: v)
    }

    /// Cómo correrla (ritmo de cada km y tramos del reloj). Sin las carreras cargadas todavía, con el VDOT del plan.
    var strategy: RaceStrategy? {
        guard let goal, let v = context.vdot ?? plan?.vdot else { return nil }
        return RaceStrategist.plan(goal: goal, vdot: v)
    }

    var raceDay: LocalDate? { goal.map { LocalDate($0.date, utcOffsetSeconds: offset) } }

    /// Has cambiado la carrera desde que hiciste el plan.
    var isPlanOutdated: Bool {
        guard let goal, let plan else { return false }
        return plan.isOutdated(for: goal, utcOffsetSeconds: offset)
    }

    /// Por qué conviene rehacer el plan, si conviene.
    var rebuildReason: String? {
        if isPlanOutdated { return "Has cambiado la carrera desde que hiciste el plan: rehazlo para que apunte a la nueva." }
        guard plan?.isLopsided(today: today) == true else { return nil }
        return "Este plan pone algunas series más largas que la tirada larga: es demasiado para tus km. Si lo rehaces, saldrán a tu medida."
    }

    /// Días por semana que caben en el plan con los km que corres ahora.
    var maxPlanDays: Int { PlanBuilder.maxDays(history: history, today: today) }

    @MainActor
    private func updateShortfall(model: AppModel) {
        shortfall = plan.flatMap {
            PlanBuilder.shortfall(of: $0, vdot: currentVDOT ?? $0.vdot, history: history, runs: runDays(model: model), today: today, utcOffsetSeconds: offset)
        }
    }

    /// Guarda la carrera. Si no cambia de día ni de distancia, el plan se pone al día con ella (nombre, objetivo, recorrido…); si
    /// cambia, `isPlanOutdated` lo avisa.
    @MainActor
    func saveGoal(_ race: GoalRace?, model: AppModel) {
        goal = race
        if !model.settings.demoMode { try? model.db?.writeState(Self.goalKey, GoalState(race: race)) }
        guard let race else {
            deletePlan(model: model)
            return
        }
        if let plan { save(updated(plan, for: race), model: model) } else { WatchLink.shared.push(model: model) }
    }

    private func updated(_ plan: TrainingPlan, for race: GoalRace) -> TrainingPlan {
        plan.isOutdated(for: race, utcOffsetSeconds: offset) ? plan : PlanAdapter.updating(plan, goal: race, today: today)
    }

    /// Si se sabe tu forma: sin ella no hay ritmos con los que hacer un plan.
    var canBuildPlan: Bool { goal != nil && currentVDOT != nil }

    private var currentVDOT: Double? { context.vdot ?? history.vdot(today: today)?.value }

    @MainActor
    func createPlan(daysPerWeek: Int, longRunWeekday: Int, model: AppModel) {
        guard let goal, let v = currentVDOT else { return }
        setLastChange(nil, model: model)
        // Lo que dejaste para otro momento era del plan anterior.
        setDismissed(DismissedState(), model: model)
        save(PlanBuilder.build(goal: goal, vdot: v, history: history, today: today, utcOffsetSeconds: offset,
                               daysPerWeek: daysPerWeek, longRunWeekday: longRunWeekday), model: model)
    }

    /// Borra el plan, también lo que quede de él en el Watch (y la estrategia, si ya no hay carrera).
    @MainActor
    func deletePlan(model: AppModel) {
        setLastChange(nil, model: model)
        save(nil, model: model)
        guard !model.settings.demoMode else { return }
        let noRace = goal == nil, today = self.today, old = replaced
        replaced = []
        setOnWatch(noRace ? nil : onWatch.map { WatchPlan(race: $0.race) }, model: model)
        Task { await WatchWorkouts.removePlan(old, andStrategy: noRace, today: today) }
    }

    /// Guarda el plan y avisa a las esferas del Watch, que enseñan el entreno de hoy.
    @MainActor
    private func save(_ plan: TrainingPlan?, model: AppModel) {
        replaced += self.plan?.sessions ?? []
        self.plan = plan
        updateShortfall(model: model)
        if !model.settings.demoMode { try? model.db?.writeState(Self.planKey, PlanState(plan: plan)) }
        WatchLink.shared.push(model: model)
    }

    private func readPlan(_ db: AppDatabase) {
        let savedGoal = (try? db.readState(Self.goalKey, default: GoalState()))?.race
        let savedPlan = (try? db.readState(Self.planKey, default: PlanState()))?.plan
        goal = savedGoal?.inCurrentZone
        if let goal, var new = savedPlan {
            new.goal = new.goal.inCurrentZone
            // Planes de versiones anteriores: editar la carrera no los ponía al día y un «1:45» se leía como 1 min 45 s.
            plan = updated(new, for: goal)
        } else {
            plan = savedPlan
        }
        if goal != savedGoal { try? db.writeState(Self.goalKey, GoalState(race: goal)) }
        if plan != savedPlan { try? db.writeState(Self.planKey, PlanState(plan: plan)) }
        dismissed = ((try? db.readState(Self.dismissedKey, default: DismissedState())) ?? DismissedState()).recent(today: today)
        let change = (try? db.readState(Self.changeKey, default: ChangeState()))?.change
        lastChange = change?.day == today ? change : nil
        onWatch = (try? db.readState(Self.watchKey, default: WatchState()))?.plan
    }

    /// Las carreras de cada día, para saber qué sesiones están hechas. Las recientes salen de los datos ya fusionados, así que
    /// están al día aunque no se haya abierto Correr desde la última.
    @MainActor
    func runDays(model: AppModel) -> [RunDay] {
        summaries.map(\.day) + (model.output.map { RunLibrary.days(in: $0) } ?? [])
    }

    func status(of session: PlannedSession, runs days: [RunDay]) -> SessionStatus {
        PlanBuilder.status(of: session, runs: days, today: today)
    }

    // MARK: En el Watch

    static let watchKey = "plan_on_watch"

    struct WatchState: Codable { var plan: WatchPlan? }

    @MainActor
    private func setOnWatch(_ state: WatchPlan?, model: AppModel) {
        onWatch = state.flatMap { $0.isEmpty ? nil : $0 }
        if !model.settings.demoMode { try? model.db?.writeState(Self.watchKey, WatchState(plan: onWatch)) }
    }

    /// Si no hay nada apuntado, mira lo que lleva el Watch: lo pudo mandar una versión que no lo apuntaba, y sin eso no se podría avisar al
    /// rehacer el plan o cambiar la carrera.
    @MainActor
    func adoptWatch(model: AppModel) async {
        guard !model.settings.demoMode, let goal else { return }
        if var known = onWatch {
            if known.learn(vdot: context.vdot) { setOnWatch(known, model: model) }
            return
        }
        let started = generation, plan = self.plan
        let found = await WatchWorkouts.scheduled(from: today, plan: plan?.sessions ?? [])
        guard generation == started, onWatch == nil else { return }
        // Sin plan, lo que quede de él se está quitando del reloj.
        setOnWatch(WatchPlan(found: plan == nil ? [] : found.sessions, strategyOn: found.strategyDay, plan: plan, goal: goal, vdot: context.vdot,
                             today: today, zone: .current), model: model)
    }

    /// Qué ha cambiado en el plan o en la carrera desde que lo mandaste al Watch. En Hoy (`todayOnly`), solo si es lo de hoy.
    @MainActor
    func watchChanges(model: AppModel, todayOnly: Bool = false) -> Set<WatchPlan.Part> {
        onWatch?.changes(plan: plan, goal: goal, vdot: context.vdot, runs: runDays(model: model), today: today, zone: .current,
                         todayOnly: todayOnly) ?? []
    }

    /// Lo dejas como está en el Watch: no se vuelve a avisar hasta el próximo cambio.
    @MainActor
    func ignoreWatchChanges(model: AppModel, todayOnly: Bool = false) {
        guard var state = onWatch else { return }
        state.settle(plan: plan, goal: goal, vdot: context.vdot, runs: runDays(model: model), today: today, zone: .current, todayOnly: todayOnly)
        setOnWatch(state, model: model)
    }

    /// Si el último cambio puede no estar en el Watch, aunque no se sepa que se haya quedado atrás.
    func isUnsureOnWatch(_ change: PlanChange) -> Bool {
        (onWatch ?? WatchPlan()).isUnsure(before: change.before, after: plan, today: today)
    }

    /// Manda al Watch lo que queda por hacer en las dos próximas semanas: sustituye a lo que hubiera del plan. El día de la
    /// carrera va tu estrategia, no un ritmo único; si el Watch ya llevaba una, se pone al día aunque la carrera quede más lejos.
    @MainActor
    func sendPlanToWatch(model: AppModel) async throws -> Int {
        guard !model.settings.demoMode else { throw WatchWorkouts.Failure.demo }
        // La estrategia sale de tu forma de ahora, que desde Hoy puede no estar calculada todavía.
        if refreshing { await finish() } else { await refresh(model: model) }
        let started = generation, plan = self.plan, today = self.today
        let last = today.adding(days: WatchPlan.sentDays - 1)
        let days = runDays(model: model)
        let sessions = WatchPlan.sessions(of: plan, today: today, through: last, raceDay: raceDay, runs: days)
        var race: (strategy: RaceStrategy, goal: GoalRace, day: LocalDate)?
        if let goal, let day = raceDay, let strategy, goal.isAhead(today: today, runs: days, zone: .current) {
            race = (strategy, goal, day)
        }
        let ran = onWatch?.race.map { !$0.goal.isAhead(today: today, runs: days, zone: .current) } ?? false
        let sent = try await WatchWorkouts.schedule(sessions, replacing: replaced + (lastChange?.before.sessions ?? []), race: race,
                                                    afterRace: ran, through: last, today: today)
        // Si mientras se mandaba has borrado tus datos, no se apunta nada.
        guard generation == started else { return sent.sessions.count }
        // Sin carrera que mandar, la estrategia que llevara sigue allí.
        var state = WatchPlan(race: onWatch?.race)
        if let race { state.race = sent.strategy ? WatchPlan.Race(goal: race.goal, seconds: race.strategy.targetSeconds) : nil }
        // Si no han cabido todas, hasta la última que ha entrado.
        let end = sent.sessions.count == sessions.count ? last : sent.sessions.last?.date ?? today
        state.set(sent.sessions, from: today, through: end, today: today)
        setOnWatch(state, model: model)
        // Si mientras se mandaba has aceptado otro cambio, las de antes se quitan al volver a mandar.
        if self.plan == plan { replaced = [] }
        return sent.sessions.count + (sent.strategy ? 1 : 0)
    }

    /// Manda un entreno al Watch. Si es la sesión del plan de ese día (`planned`), sustituye a la que hubiera.
    @MainActor
    func send(_ workout: StructuredWorkout, on day: LocalDate, planned: Bool, model: AppModel) async throws {
        guard !model.settings.demoMode else { throw WatchWorkouts.Failure.demo }
        let started = generation
        try await WatchWorkouts.schedule(workout, on: day, today: today, planned: planned)
        guard planned, generation == started else { return }
        var state = onWatch ?? WatchPlan()
        state.set([PlannedSession(date: day, workout: workout)], from: day, through: day, today: today)
        setOnWatch(state, model: model)
    }

    /// Manda la estrategia al Watch para el día de la carrera, en vez de lo que hubiera ese día.
    @MainActor
    func send(_ strategy: RaceStrategy, for goal: GoalRace, model: AppModel) async throws {
        guard !model.settings.demoMode else { throw WatchWorkouts.Failure.demo }
        let started = generation, day = LocalDate(goal.date, utcOffsetSeconds: offset)
        try await WatchWorkouts.schedule(strategy, for: goal, on: day, today: today)
        guard generation == started else { return }
        var state = onWatch ?? WatchPlan()
        for i in state.days.indices where state.days[i].date == day { state.days[i].workouts = [] }
        state.race = WatchPlan.Race(goal: goal, seconds: strategy.targetSeconds)
        setOnWatch(state, model: model)
    }

    // MARK: Plan que se adapta (doc. 18 §8)

    static let dismissedKey = "plan_dismissed"
    static let changeKey = "plan_last_change"

    /// Propuestas a las que dijiste «Ahora no» y qué día.
    struct DismissedState: Codable {
        var ids: [String: String] = [:]

        /// Las de las dos últimas semanas: las de antes eran de días que ya han pasado. La de los ritmos no caduca (vuelve si tu VDOT
        /// cambia otro punto o al rehacer el plan).
        func recent(today: LocalDate) -> DismissedState {
            let limit = today.adding(days: -14).isoString
            return DismissedState(ids: ids.filter { $0.value >= limit || PlanAdapter.isRepace(id: $0.key) })
        }
    }

    @MainActor
    private func setDismissed(_ state: DismissedState, model: AppModel) {
        dismissed = state
        if !model.settings.demoMode { try? model.db?.writeState(Self.dismissedKey, state) }
    }

    struct ChangeState: Codable { var change: PlanChange? }

    struct PlanChange: Codable {
        var text: String
        /// El plan de antes.
        var before: TrainingPlan
        var day: LocalDate
        var affectsToday: Bool
    }

    /// También se guarda: el día del cambio se puede deshacer aunque iOS haya cerrado la app.
    @MainActor
    func setLastChange(_ change: PlanChange?, model: AppModel) {
        lastChange = change
        if !model.settings.demoMode { try? model.db?.writeState(Self.changeKey, ChangeState(change: change)) }
    }

    /// El plan y la carrera sin esperar al análisis de las carreras (para Hoy, si aún no se ha abierto Correr).
    @MainActor
    func loadPlanIfNeeded(model: AppModel) {
        let travelled = goal.map { $0.inCurrentZone != $0 } ?? false
        guard plan == nil || travelled, !model.settings.demoMode, let db = model.db else { return }
        readPlan(db)
    }

    /// Lo que propone el plan hoy: según tu recuperación de hoy, lo que te saltaste y tu VDOT de ahora.
    @MainActor
    func adjustments(model: AppModel) -> [PlanAdjustment] {
        guard let plan, let cycle = model.output?.current else { return [] }
        // Hasta que no llegan los datos de esta noche no se sabe cómo has recuperado ni si ayer corriste. Si a la una no han llegado, el
        // plan sigue sin ellos.
        let fresh = cycle.date == today && !cycle.isWaitingForNight(now: Date())
        return PlanAdapter.proposals(plan: plan, runs: runDays(model: model), today: today, recovery: fresh ? cycle.recovery.score : nil,
                                     zone: fresh ? cycle.recovery.zone : nil, vdot: context.vdot,
                                     weekdayName: { Format.weekdayName($0) })
            .filter { (fresh || $0.kind == .repace) && !PlanAdapter.isDismissed($0, ids: Set(dismissed.ids.keys)) }
    }

    @MainActor
    func accept(_ adjustment: PlanAdjustment, model: AppModel) {
        guard let plan else { return }
        setLastChange(PlanChange(text: adjustment.title, before: plan, day: today, affectsToday: adjustment.affects(today)), model: model)
        // Con otros ritmos en el plan, el «Ahora no» a unos de antes ya no cuenta.
        if adjustment.kind == .repace { setDismissed(DismissedState(ids: dismissed.ids.filter { !PlanAdapter.isRepace(id: $0.key) }), model: model) }
        save(PlanAdapter.apply(adjustment, to: plan), model: model)
    }

    /// Vuelve al plan de antes del último cambio, con la carrera como esté ahora (puedes haberla editado después).
    @MainActor
    func undoLastChange(model: AppModel) {
        guard let before = lastChange?.before else { return }
        setLastChange(nil, model: model)
        save(goal.map { updated(before, for: $0) } ?? before, model: model)
    }

    @MainActor
    func dismiss(_ adjustment: PlanAdjustment, model: AppModel) {
        var state = dismissed.recent(today: today)
        state.ids[adjustment.id] = today.isoString
        setDismissed(state, model: model)
    }

    static func demoGoal(today: LocalDate) -> GoalRace {
        // Un 10K dentro de 10 semanas, con algo de desnivel y un día templado.
        let day = today.adding(days: 70 + (7 - today.isoWeekday))
        return GoalRace(name: "10K de ejemplo", date: day.startDate(utcOffsetSeconds: TimeZone.current.secondsFromGMT()).addingTimeInterval(9 * 3600),
                        distanceM: 10_000, elevationGainM: 60, elevationLossM: 60, temperatureC: 16, humidityPct: 65,
                        weatherSource: "ejemplo")
    }

    // MARK: Segmentos

    @MainActor
    private func refreshSegments(model: AppModel, runs: [FusedActivity]) async {
        let started = generation
        let demo = model.settings.demoMode
        let db = model.db
        let list = summaries
        let byID = runsByID
        let output = model.output
        let profile = model.displayProfile
        let (segs, efforts): ([Segment], [SegmentEffort]) = await Task.detached(priority: .utility) {
            if !demo, let db {
                _ = try? SegmentLibrary.scan(db: db, summaries: list, runs: byID)
                let segs = (try? SegmentLibrary.segments(db: db)) ?? []
                return (segs, segs.flatMap { (try? SegmentLibrary.efforts(segmentID: $0.id, db: db)) ?? [] })
            }
            guard let output else { return ([], []) }
            return RunDemo.segments(output: output, profile: profile)
        }.value
        guard generation == started else { return }
        segments = segs
        demoEfforts = demo ? efforts : []
        var bests: [String: SegmentEffort] = [:]
        var counts: [String: Int] = [:]
        for e in efforts {
            counts[e.segmentID, default: 0] += 1
            if e.seconds < bests[e.segmentID]?.seconds ?? .infinity { bests[e.segmentID] = e }
        }
        segmentBests = bests
        segmentCounts = counts
    }

    @MainActor
    func efforts(segmentID: String, model: AppModel) -> [SegmentEffort] {
        if model.settings.demoMode { return demoEfforts.filter { $0.segmentID == segmentID }.sorted { $0.seconds < $1.seconds } }
        return (try? model.db.map { try SegmentLibrary.efforts(segmentID: segmentID, db: $0) }) ?? []
    }

    @MainActor
    func efforts(runID: String, model: AppModel) -> [SegmentEffort] {
        if model.settings.demoMode { return demoEfforts.filter { $0.runID == runID } }
        return (try? model.db.map { try SegmentLibrary.efforts(runID: runID, db: $0) }) ?? []
    }

    /// Crea un segmento con un tramo de la carrera y busca tus pasadas en todas las demás.
    @MainActor
    func createSegment(name: String, route: [RoutePoint], fromM: Double, toM: Double, runID: String, model: AppModel) async -> Segment? {
        guard let segment = SegmentMatcher.make(name: name, route: route, fromM: fromM, toM: toM, runID: runID) else { return nil }
        if model.settings.demoMode {
            segments.append(segment)
            return segment
        }
        guard let db = model.db else { return nil }
        try? db.saveSegment(segment, id: segment.id)
        scans += 1
        defer {
            scans -= 1
            wakeWaiting()
        }
        await refreshSegments(model: model, runs: Array(runsByID.values))
        return segment
    }

    @MainActor
    func renameSegment(_ segment: Segment, to name: String, model: AppModel) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let i = segments.firstIndex(where: { $0.id == segment.id }) else { return }
        segments[i].name = name
        if !model.settings.demoMode { try? model.db?.saveSegment(segments[i], id: segment.id) }
    }

    @MainActor
    func deleteSegment(_ segment: Segment, model: AppModel) {
        segments.removeAll { $0.id == segment.id }
        segmentBests[segment.id] = nil
        segmentCounts[segment.id] = nil
        if !model.settings.demoMode { try? model.db?.deleteSegment(id: segment.id) }
    }

    /// Lee y analiza una carrera (con el contexto del historial: VDOT, umbral y potencia crítica).
    @MainActor
    func load(_ run: FusedActivity, model: AppModel) async -> LoadedRun? {
        guard let output = model.output else { return nil }
        let zones = RunLibrary.zones(for: run, output: output)
        let profile = model.displayProfile
        let demo = model.settings.demoMode
        let db = model.db
        let context = self.context
        return await Task.detached(priority: .userInitiated) { () -> LoadedRun? in
            let input: RunInput
            if !demo, let db {
                guard let read = try? RunLibrary.input(for: run, db: db, zones: zones, profile: profile) else { return nil }
                input = read
            } else {
                input = RunDemo.input(for: run, zones: zones, profile: profile)
            }
            let series = RunSeriesBuilder.build(input)
            return LoadedRun(analysis: RunAnalyzer.analyze(series: series, input: input, context: context), input: input, series: series)
        }.value
    }

    // MARK: Zapatillas

    @MainActor
    func saveShoes(_ list: [Shoe], model: AppModel) {
        var list = list
        // Solo un par predeterminado.
        if let firstDefault = list.firstIndex(where: \.isDefault) {
            for i in list.indices where i != firstDefault { list[i].isDefault = false }
        }
        shoes = list
        if !model.settings.demoMode { try? model.db?.saveShoes(list) }
    }

    @MainActor
    func assign(shoeID: String?, to run: FusedActivity, model: AppModel) {
        // «Ninguna» se guarda vacía: sin nada, valdrían las predeterminadas.
        assignments[run.id] = shoeID ?? ""
        guard !model.settings.demoMode, let db = model.db else { return }
        for member in run.members {
            var a = (try? db.annotation(for: member.id)) ?? ActivityAnnotation(activityID: member.id)
            a.shoeID = shoeID ?? ""
            try? db.saveAnnotation(a)
        }
    }

    func shoeID(for summary: RunSummary) -> String? {
        RunHistory.shoeID(for: summary, shoes: shoes, assignments: assignments)
    }

    static let demoShoes: [Shoe] = [
        Shoe(id: "demo-1", name: "Pegasus 41", startKm: 180, isDefault: true, addedAt: Date().addingTimeInterval(-200 * 86_400)),
        Shoe(id: "demo-2", name: "Vaporfly 3", startKm: 90, limitKm: 400, addedAt: Date().addingTimeInterval(-200 * 86_400)),
    ]

    // MARK: Análisis con IA

    @MainActor
    func savedReport(for runID: String, model: AppModel) -> AIReport? {
        model.settings.demoMode ? nil : model.db?.aiRunReport(activityID: runID)
    }

    @MainActor
    func writeReport(run: FusedActivity, analysis: RunAnalysis, model: AppModel, force: Bool) async throws -> AIReport {
        if model.settings.demoMode { return Self.demoReport(run: run, analysis: analysis) }
        guard let coach = model.coach, let snapshot = model.coachSnapshot() else { throw CoachError.disabled }
        let now = Date()
        let recovery = model.output?.cycles.last { $0.cycle.contains(run.start, now: now) }?.recovery.score
        let facts = RunFacts.make(run: run, analysis: analysis, history: history, today: today, recoveryScore: recovery,
                                  rpe: run.rpe, notes: run.notes)
        return try await coach.runAnalysis(runID: run.id, facts: facts, snapshot: snapshot, force: force)
    }

    /// Texto de ejemplo del modo demostración (no llama a ninguna IA).
    static func demoReport(run: FusedActivity, analysis r: RunAnalysis) -> AIReport {
        let pace = r.avgPace.map { Format.pace(secondsPerKm: $0) } ?? "—"
        let decoupling = r.decouplingPct.map { "\(Format.decimal($0)) %" } ?? "bajo"
        let series = r.intervals.map { "Series de \($0.label), \(($0.fadePct ?? 0) < 0 ? "de menos a más" : "bien repartidas")" }
        let narrative = RunNarrative(
            titular: series ?? "Rodaje controlado con buen reparto del esfuerzo",
            resumen: "Has corrido \(Format.km(r.distanceM)) a \(pace) /km de media, casi todo en zonas 2 y 3. "
                + "El desacoplamiento (\(decoupling)) indica que tu base aeróbica aguanta bien este ritmo.",
            puntosFuertes: [series == nil ? "Parciales regulares, sin cebarte al principio" : "Series parejas, sin cebarte en la primera",
                            "Cadencia de \(Int((r.avgCadence ?? 170).rounded())) ppm con poco rebote"],
            aMejorar: ["En los repechos sube la cadencia y acorta la zancada para no disparar la FC"],
            proximaSesion: "Mañana, 40 minutos suaves en zona 2. Las próximas series, 5 × 1 km a ritmo de umbral, con la recuperación en verde.")
        return AIReport(kind: .run, periodStart: run.id, createdAt: Date(), provider: "demo", model: "ejemplo", costUSD: 0, run: narrative)
    }
}
