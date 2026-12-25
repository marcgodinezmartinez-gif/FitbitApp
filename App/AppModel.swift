import SwiftUI
import UIKit
import Observation
import MetricsKit
import HealthAPI
import Store
import Insights
import CoachKit
import SyncKit

/// Estado global de la app. Todo vive en el iPhone: BD local, Llavero y las dos fuentes (doc. 08).
@MainActor
@Observable
final class AppModel {
    enum Phase: Equatable {
        case loading, onboarding, ready
        /// Borrando todos los datos: no se empieza a traer ni a calcular nada, y no hay pantalla que lo pida.
        case wiping
        case failed(String)
    }

    var phase: Phase = .loading
    var output: MetricsOutput?
    /// Ya se ha calculado algo desde que se abrió la app. Antes, que no haya nada que enseñar no quiere decir que no haya datos.
    private(set) var hasLoaded = false
    var settings = AppSettings()
    var profile = UserProfile()
    var connection = ConnectionState()
    var isSyncing = false
    /// Google aún no ha contestado si está la noche: hasta entonces no se sabe si falta de verdad.
    private(set) var isLookingForNight = false
    var syncMessage: String?
    /// Por qué no se ha podido leer Apple Health la última vez (el de Google va en `connection`).
    private(set) var appleSyncError: String?
    /// Primera importación del historial en curso (fase y fracción), para la barra de progreso de Hoy.
    var importProgress: ImportProgress?
    /// Día que se está viendo en «Hoy» (`nil` = ciclo actual).
    var selectedDate: LocalDate?
    var coachMonthSpend: Double = 0
    /// Se incrementa cada vez que cambian los datos (las vistas que leen de la BD se recargan).
    var dataVersion = 0
    /// Plan semanal (en el modo demostración, uno de ejemplo que no se guarda).
    var weeklyPlan = WeeklyPlan()
    /// Resumen matinal de hoy e informe de la semana pasada redactados por la IA.
    var morningReport: AIReport?
    var weeklyAIReport: AIReport?
    var isWritingReport = false
    /// Respiración guiada abierta desde un aviso (NOT-09) o desde «+».
    var showBreathing = false
    let liveWorkout = LiveWorkout()
    /// Apartado «Correr»: resúmenes, historial y análisis de cada carrera (doc. 18).
    let runs = RunsModel()
    /// Importación del historial completo (todo lo anterior a la primera importación), en segundo plano.
    var history: HistoryImportState?
    /// Importaciones del historial en marcha o esperando turno: la de la noche y la de la app abierta pueden coincidir.
    private var historyImports = 0
    var historyRunning: Bool { historyImports > 0 }
    /// Ciclos anteriores a la ventana del motor (tendencias de un año o de siempre), cargados al pedirlos.
    var historyCycles: [CycleMetrics] = []

    let db: AppDatabase?
    let keychain = Keychain(service: "recupera.secrets")
    let googleConfig: OAuthConfig
    let healthKit = HealthKitProvider()
    @ObservationIgnored private(set) var google: GoogleHealthClient?
    @ObservationIgnored private(set) var syncEngine: SyncEngine?
    @ObservationIgnored private(set) var coach: CoachEngine?
    @ObservationIgnored private let auth = GoogleAuthSession()
    @ObservationIgnored private var deliveryStarted = false
    @ObservationIgnored private var demoProfile = UserProfile()
    @ObservationIgnored private var demoJournal: [JournalAnswer] = []
    /// VO₂ máx. de los datos de ejemplo (la pestaña Correr los dibuja como si vinieran del reloj).
    @ObservationIgnored private(set) var demoVO2: [VO2MaxValue] = []
    @ObservationIgnored private var demoStrength: [String: [StrengthSet]] = [:]
    @ObservationIgnored private var historyTask: Task<Void, Never>?
    @ObservationIgnored private var reportsTask: Task<Void, Never>?
    /// Sube al borrar los datos: lo que empezó antes ya no vale.
    @ObservationIgnored private var wipes = 0
    @ObservationIgnored private var historyCyclesVersion = -1
    /// Cuántas llamadas a `sync` están esperando.
    @ObservationIgnored private var syncsRunning = 0
    @ObservationIgnored private var lastHistoryRefresh = Date.distantPast
    /// Último intento fallido de cada informe (no se reintenta antes de 3 h) y si hay uno en curso.
    @ObservationIgnored private var reportFailures: [String: Date] = [:]
    @ObservationIgnored private var reportsInFlight = false

    init() {
        let info = Bundle.main.infoDictionary ?? [:]
        googleConfig = OAuthConfig(clientID: info["RecuperaGoogleClientID"] as? String ?? "",
                                   reversedClientID: info["RecuperaGoogleReversedClientID"] as? String ?? "")
        var openError: String?
        let database: AppDatabase?
        do {
            database = try Self.openDatabase()
        } catch {
            database = nil
            openError = error.localizedDescription
        }
        db = database
        if let database {
            if googleConfig.isConfigured {
                google = GoogleHealthClient(config: googleConfig, tokens: KeychainTokenStore(keychain: keychain))
            }
            syncEngine = SyncEngine(db: database, google: google, apple: healthKit)
            let keychain = self.keychain
            coach = CoachEngine(db: database, keys: { provider in keychain.string("ai.\(provider)") })
        }
        if let openError { phase = .failed(openError) }
    }

    // MARK: Capturas de pantalla (CI)

    /// Valor de un argumento de arranque (`-Nombre valor`).
    static func argument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    /// Pantallas pedidas por `scripts/screenshots.sh` (`-RecuperaScreenshots -RecuperaScreen today,sleep…`); vacío en uso normal.
    static let screenshotList: [String] = {
        guard ProcessInfo.processInfo.arguments.contains("-RecuperaScreenshots") else { return [] }
        return (argument("-RecuperaScreen") ?? "today").split(separator: ",").map(String.init)
    }()

    /// La que toca capturar, sin sus variantes («today» en «today-claro»); `nil` en uso normal. La cambia `ScreenshotSignal`.
    static var screenshotScreen: String? = screenshotList.first.map(ScreenshotSignal.base)

    /// La hora, salvo en la captura de una mañana sin la noche: allí son siempre las 8:10.
    static var now: Date {
        screenshotScreen == "waiting" ? Calendar.current.startOfDay(for: Date()).addingTimeInterval(8 * 3600 + 600) : Date()
    }

    /// Capturas automáticas en CI: datos de demostración, sin conexiones y sin guardar nada. Cada pantalla se ve como recién abierta la app.
    func prepareScreenshot(_ screen: String, previous: String?) async {
        showBreathing = false
        selectedDate = nil
        if liveWorkout.isRunning { await liveWorkout.discard() }
        guard !screen.hasPrefix("onboarding") else {
            settings.demoMode = false
            phase = .onboarding
            return
        }
        settings.demoMode = true
        settings.onboardingCompleted = true
        phase = .ready
        // La mañana sin la noche tiene otros datos.
        if output == nil || (previous == "waiting") != (screen == "waiting") {
            connection = ConnectionState()
            await loadDemo()
        }
    }

    static var initialTab: AppTab {
        switch screenshotScreen {
        case "trends"?, "report"?: return .trends
        case let screen? where screen.hasPrefix("run"): return .runs
        case "coach"?: return .coach
        case "hub"?, "vitals"?, "day-activity"?: return .health
        default: return .today
        }
    }

    /// En las capturas del perfil y de las esferas, «Hoy» abre el perfil (ya no es una pestaña).
    static var opensProfile: Bool {
        switch screenshotScreen {
        case "profile"?, "my-data"?, "faces"?, "face-editor"?: return true
        default: return false
        }
    }

    static func databaseDirectory() throws -> URL {
        try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("Recupera", isDirectory: true)
    }

    /// BD con protección de datos de iOS (disponible en segundo plano tras el primer desbloqueo) y fuera de la copia de iCloud, salvo que
    /// se haya pedido lo contrario en «Privacidad».
    static func openDatabase() throws -> AppDatabase {
        let dir = try databaseDirectory()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        let db = try AppDatabase.open(at: dir.appendingPathComponent("recupera.sqlite"))
        dir.excludeFromBackup((try? db.settings())?.excludeFromICloudBackup ?? true)
        return db
    }

    // MARK: Arranque y sincronización

    func bootstrap() async {
        if case .failed = phase { return }
        reloadState()
        if let screen = Self.screenshotScreen {
            await prepareScreenshot(screen, previous: nil)
            return
        }
        if settings.onboardingCompleted, !settings.demoMode {
            isLookingForNight = connection.googleStatus == .active
            await showLastOutput()
        }
        phase = settings.onboardingCompleted ? .ready : .onboarding
        if settings.demoMode {
            await loadDemo()
            return
        }
        // Si falta la noche, lo primero es preguntar a Google: lo último que se calculó ya está a la vista, y recalcularlo antes solo la
        // retrasaría.
        if phase == .ready, isWaitingForNight { hasLoaded = true } else { await recompute() }
        DataExport.removeLeftovers()
        if phase == .ready { await askForMissingHealthPermission() }
        startHealthKitDeliveryIfNeeded()
        if phase == .ready { await sync(.open) }
        BackgroundSync.schedule(usualWakeMinutes: profile.usualWakeMinutes, waitingForNight: isWaitingForNight)
    }

    /// Si iOS aún no ha preguntado por Salud en este iPhone, se pregunta y se vuelve a leer todo: hasta dónde se había leído solo vale en el
    /// iPhone en que se leyó.
    private func askForMissingHealthPermission() async {
        guard settings.healthKitEnabled, await healthKit.needsAuthorization() else { return }
        try? await healthKit.requestAuthorization()
        for type in ["workouts", "vo2max"] { try? db?.setAnchor(nil, for: type) }
        await restartHistory(google: false, apple: true)
    }

    /// Lo último que se calculó, al instante: calcular con meses de datos tarda unos segundos.
    private func showLastOutput() async {
        if output == nil, let db {
            let saved = await Task.detached(priority: .userInitiated) { try? db.lastOutput() }.value
            if output == nil { output = saved }
        }
        rollDay()
    }

    /// Si ya es otro día, lo de ayer deja de ser «Hoy» sin esperar a que se recalcule.
    private func rollDay() {
        guard let out = output, !settings.demoMode else { return }
        let rolled = out.rolled(to: Date(), utcOffsetSeconds: TimeZone.current.secondsFromGMT())
        guard rolled.current?.id != out.current?.id else { return }
        output = rolled
        selectedDate = nil
        dataVersion += 1
    }

    func reloadState() {
        guard let db else { return }
        settings = (try? db.settings()) ?? AppSettings()
        profile = (try? db.profile()) ?? UserProfile()
        connection = (try? db.connection()) ?? ConnectionState()
        if !settings.demoMode { weeklyPlan = (try? db.weeklyPlan()) ?? WeeklyPlan() }
        refreshCoachSpend()
    }

    /// Sincroniza las dos fuentes a la vez (Apple Health aparece al instante; Google en cuanto llega) y recalcula.
    /// En segundo plano (`awaitReports`) espera también a los informes de la IA antes de dar la tarea por terminada. `quietly`: cuando la
    /// app vuelve a mirar sola si ha llegado la noche, sin decir otra vez que la está buscando.
    func sync(_ requested: SyncReason, awaitReports: Bool = false, quietly: Bool = false) async {
        guard let syncEngine, !settings.demoMode, phase != .wiping else { return }
        rollDay()
        // Si la primera importación no llegó a terminar (un error, la app cerrada a medias…), se retoma al volver a la app.
        let resume = (requested == .open || requested == .pull) && connection.googleStatus == .active && !connection.backfillCompleted
        let reason = resume ? SyncReason.backfill : requested
        // La primera vez se importan 6 meses (lo que usa la edad fisiológica) y se enseña cada fase en cuanto está.
        let firstImport = reason == .backfill
        isSyncing = true
        syncsRunning += 1
        if !quietly { isLookingForNight = connection.googleStatus == .active }
        defer {
            // Si has vuelto a la app con la anterior a medias, la de ahora puede seguir buscando tu noche; y si la que acaba no es la primera
            // importación, esa puede seguir en marcha.
            syncsRunning -= 1
            if firstImport || syncsRunning == 0 { importProgress = nil }
            if syncsRunning == 0 {
                isSyncing = false
                isLookingForNight = false
            }
        }
        var handler: ImportProgressHandler?
        if firstImport {
            importProgress = ImportProgress(phase: "Conectando", fraction: 0.05)
            handler = { [weak self] p in await self?.applyImportProgress(p) }
        }
        let started = wipes
        let report = await syncEngine.sync(reason, backfillDays: firstImport ? 180 : 90, progress: handler) { [weak self] step in
            await self?.applyStep(step, started: started)
        }
        // Si mientras tanto has borrado tus datos, no pueden volver.
        guard started == wipes else { return }
        show(report.output, notifications: report.notifications, snapshot: report.snapshot)
        if report.google.cut || report.apple.cut || (awaitReports && Task.isCancelled) {
            // iOS ha cortado la tarea en segundo plano: lo que ya había llegado está guardado y a la vista, y no hay ningún problema que
            // contar. Si ha sido justo al abrir la app, se empieza otra vez.
            if !awaitReports { await sync(requested, quietly: quietly) }
            return
        }
        if awaitReports {
            await generateReportsIfNeeded()
        } else {
            // Con la app abierta, los informes de la IA se redactan aparte para no alargar la sincronización.
            reportsTask = Task { await generateReportsIfNeeded() }
        }
        var problems: [String] = []
        if let e = report.google.error { problems.append("Google Health: \(e)") }
        if let e = report.apple.error { problems.append("Apple Health: \(e)") }
        syncMessage = problems.isEmpty ? nil : problems.joined(separator: "\n")
        appleSyncError = report.apple.error
        if requested == .pull { Haptics.soft() }
        // Con la app abierta, después sigue trayendo el historial completo (en segundo plano lo hace la tarea nocturna).
        if !awaitReports { continueHistoryImport() }
    }

    /// Lo que se puede enseñar sin esperar a que termine la sincronización: tu noche en cuanto llega, o un entreno del reloj.
    private func applyStep(_ step: SyncStep, started: Int) {
        guard started == wipes, !settings.demoMode else { return }
        if step.nightChecked {
            // Con la última vez que la pulsera envió datos, que es lo que cuenta la tarjeta si la noche no está.
            connection = (try? db?.connection()) ?? connection
            isLookingForNight = false
        }
        if let out = step.output { show(out, notifications: step.notifications, snapshot: step.snapshot) }
    }

    /// Enseña lo que acaba de calcular una sincronización, en la app y fuera de ella. Si mientras acababa has cambiado algo (tus datos, el
    /// diario) y ya se ha recalculado, lo suyo es lo de antes: no lo pisa.
    private func show(_ out: MetricsOutput?, notifications: [PlannedNotification], snapshot: WidgetSnapshot?) {
        let isLatest = out.map { $0.order >= output?.order ?? 0 } ?? true
        if let out, isLatest, !settings.demoMode {
            output = out
            dataVersion += 1
        }
        reloadState()
        LocalNotifications.deliver(notifications)
        if let snapshot, isLatest { SharedSnapshot.write(snapshot) }
        scheduleBedtimeReminder()
        loadReports()
        // En segundo plano no hay pantalla que mande lo nuevo al Watch (RecuperaApp).
        if UIApplication.shared.applicationState != .active { WatchLink.shared.push(model: self) }
    }

    /// Para la sincronización en marcha (iOS se queda sin tiempo que darle en segundo plano).
    func stopSync() async { await syncEngine?.stop() }

    // MARK: Historial completo

    /// Sigue importando el historial mientras la app está abierta; se para al pasar a segundo plano y se retoma al volver.
    func continueHistoryImport() {
        guard let syncEngine, !settings.demoMode, phase != .wiping, historyTask == nil else { return }
        // Primero, la primera importación de Google (180 días); el historial va detrás.
        guard connection.googleStatus != .active || connection.backfillCompleted else { return }
        historyTask = Task { [weak self] in
            await self?.importHistory(engine: syncEngine, budget: .infinity)
            // Si la han pausado, `historyTask` puede ser ya la siguiente.
            if !Task.isCancelled { self?.historyTask = nil }
        }
    }

    func pauseHistoryImport() {
        historyTask?.cancel()
        historyTask = nil
    }

    /// Al vincular una fuente, su historial empieza de nuevo: se suelta la importación en marcha y, tras sincronizar, empieza otra.
    private func restartHistory(google: Bool, apple: Bool) async {
        pauseHistoryImport()
        await syncEngine?.resetHistory(google: google, apple: apple)
    }

    /// Tarea nocturna (cargando y con Wi-Fi): hasta `budget` segundos o que iOS la corte. Si un aviso de Salud ya había empezado a traerlo,
    /// sigue ella: tiene que esperar a que avance, o iOS suspendería la app.
    func importHistoryInBackground(budget: TimeInterval) async {
        // Si iOS ya ha cortado la tarea, no se para la que tenga en marcha la app abierta.
        guard !Task.isCancelled, let syncEngine, settings.onboardingCompleted, !settings.demoMode, phase != .wiping else { return }
        guard connection.googleStatus != .active || connection.backfillCompleted else { return }
        pauseHistoryImport()
        await importHistory(engine: syncEngine, budget: budget)
    }

    private func importHistory(engine: SyncEngine, budget: TimeInterval) async {
        let started = wipes
        let before = await engine.prepareHistory()
        guard started == wipes else { return }
        history = before
        guard !before.isComplete else { return }
        historyImports += 1
        defer { historyImports -= 1 }
        let state = await engine.importHistory(budget: budget) { [weak self] s, newData in
            await self?.applyHistoryProgress(s, newData: newData, started: started)
        }
        // Si mientras tanto has borrado tus datos, no pueden volver.
        guard started == wipes, !settings.demoMode else { return }
        history = state
        if state.workouts != before.workouts || state.metricsUntil != before.metricsUntil || state.isComplete {
            historyCyclesVersion = -1
            await recompute()
        }
    }

    private func applyHistoryProgress(_ s: HistoryImportState, newData: Bool, started: Int) {
        guard started == wipes, !settings.demoMode else { return }
        history = s
        // Lo que llega se enseña sin esperar al final (como mucho cada 20 s): carreras antiguas, récords y tendencias.
        guard newData, Date().timeIntervalSince(lastHistoryRefresh) > 20 else { return }
        lastHistoryRefresh = Date()
        historyCyclesVersion = -1
        dataVersion += 1
    }

    func loadHistoryState() async {
        guard let syncEngine, !settings.demoMode else { return }
        history = await syncEngine.historyState()
    }

    /// Ciclos anteriores a la ventana del motor, para las tendencias largas (una vez por versión de los datos).
    func loadHistoryCycles() async {
        guard !settings.demoMode, let db, historyCyclesVersion != dataVersion else { return }
        let started = wipes
        historyCyclesVersion = dataVersion
        let before = output?.cycles.first?.cycle.start ?? Date()
        let cycles = await Task.detached(priority: .userInitiated) { (try? db.cycleHistory(before: before)) ?? [] }.value
        guard started == wipes, !settings.demoMode else { return }
        historyCycles = cycles
    }

    private func forgetHistoryCycles() {
        historyCycles = []
        historyCyclesVersion = -1
    }

    private func applyImportProgress(_ p: ImportProgress) {
        importProgress = ImportProgress(phase: p.phase, fraction: p.fraction)
        if let out = p.output, !settings.demoMode, out.order >= output?.order ?? 0 {
            output = out
            dataVersion += 1
        }
    }

    func recompute() async {
        if settings.demoMode {
            await loadDemo()
            return
        }
        guard let syncEngine, phase != .wiping else { return }
        let started = wipes
        if let out = try? await syncEngine.recompute(), !settings.demoMode, started == wipes {
            if out.order >= output?.order ?? 0 {
                output = out
                dataVersion += 1
            }
            loadReports()
            await refreshOutside()
        }
        hasLoaded = true
    }

    /// Lleva lo que ha cambiado sin sincronizar (un entreno, el diario, el perfil, un ajuste) a los *widgets* y al aviso de
    /// acostarte. El Watch lo recibe al cambiar `dataVersion` (RecuperaApp).
    private func refreshOutside() async {
        guard !settings.demoMode, let syncEngine, let output else { return }
        let started = wipes
        let snapshot = await syncEngine.makeSnapshot(output)
        // Si mientras tanto has borrado tus datos, no pueden volver.
        guard started == wipes else { return }
        if let snapshot { SharedSnapshot.write(snapshot) }
        scheduleBedtimeReminder()
    }

    /// Un ajuste que también cambia lo que se ve fuera de la app: los *widgets*, el aviso de acostarte y el Watch.
    func updateSettingsEverywhere(_ change: (inout AppSettings) -> Void) {
        updateSettings(change)
        Task {
            await refreshOutside()
            WatchLink.shared.push(model: self)
        }
    }

    // MARK: Conexiones

    var googleAvailable: Bool { googleConfig.isConfigured }

    func connectGoogle() async throws {
        guard googleConfig.isConfigured, let syncEngine else { throw HealthAPIError.notConfigured }
        let (code, pkce) = try await auth.authorize(config: googleConfig)
        let fromScratch = try await syncEngine.connectGoogle(code: code, pkce: pkce)
        if fromScratch { await restartHistory(google: true, apple: false) }
        reloadState()
        await sync(fromScratch ? .backfill : .open)
    }

    func disconnectGoogle() async {
        await syncEngine?.disconnectGoogle()
        reloadState()
    }

    func connectAppleHealth() async throws {
        try await healthKit.requestAuthorization()
        updateSettings { $0.healthKitEnabled = true }
        await restartHistory(google: false, apple: true)
        startHealthKitDeliveryIfNeeded()
        await sync(.open)
    }

    func disconnectAppleHealth() {
        updateSettings { $0.healthKitEnabled = false }
        try? db?.recordPrivacyEvent("desactivación Apple Health")
    }

    func startHealthKitDeliveryIfNeeded() {
        guard settings.healthKitEnabled, healthKit.isAvailable, !deliveryStarted else { return }
        deliveryStarted = true
        healthKit.startBackgroundDelivery { [weak self] in
            await self?.healthDataArrived()
        }
    }

    /// Nada más arrancar: cuando el reloj guarda un entreno, iOS puede abrir la app sin pantalla, y si no encuentra a nadie escuchando
    /// acaba por dejar de avisar.
    func listenToHealthAtLaunch() {
        guard phase == .loading, Self.screenshotScreen == nil, let saved = try? db?.settings(), saved.onboardingCompleted, !saved.demoMode
        else { return }
        settings = saved
        startHealthKitDeliveryIfNeeded()
    }

    private func healthDataArrived() async {
        if phase == .loading {
            // Con pantalla, el arranque ya trae lo que haya; sin ella, nadie ha leído todavía los ajustes.
            guard UIApplication.shared.applicationState == .background else { return }
            reloadState()
        }
        // En la bienvenida (la primera vez, o recién borrados los datos) solo se trae algo si lo pides.
        guard settings.onboardingCompleted else { return }
        await sync(.healthKitDelivery)
    }

    // MARK: Ajustes y perfil

    func updateSettings(_ change: (inout AppSettings) -> Void) {
        change(&settings)
        try? db?.saveSettings(settings)
    }

    func saveProfile(_ p: UserProfile) async {
        let pastChanges = p.changesPastDays(from: profile, on: today)
        let hoursChange = p.sleepBaseOverrideMin != profile.sleepBaseOverrideMin, asked = sleepBaseProposal
        if pastChanges { try? db?.noteReportBasis(ReportBasis(profile: profile, on: today)) }
        profile = p
        // Si cambias las horas, con la propuesta o a mano, ya has contestado, también a la que saldría justo por haberlas cambiado: un cuarto de
        // hora arriba o abajo de una semana a otra no es para volver a preguntar.
        if hoursChange, let asked = asked ?? sleepBaseProposal { dismiss(asked) }
        try? db?.saveProfile(p)
        BackgroundSync.schedule(usualWakeMinutes: p.usualWakeMinutes, waitingForNight: isWaitingForNight)
        await recompute()
        if pastChanges { await redoThePast() }
    }

    /// Qué reloj da el pulso de tus entrenos, si llevas los dos.
    func setWorkoutPulse(_ source: String) {
        guard source != settings.hrWorkoutPriority else { return }
        updateSettings { $0.hrWorkoutPriority = source }
        Task {
            await recompute()
            await redoThePast()
        }
    }

    /// Lo de hace más de seis meses se calculó con los datos de antes: se rehace por detrás, o en las gráficas largas quedaría un escalón. Si la
    /// app se cierra antes, o estás en la demostración, se rehace la próxima vez (`SyncEngine.prepareHistory`).
    private func redoThePast() async {
        guard !settings.demoMode else { return }
        await restartHistory(google: false, apple: false)
        forgetHistoryCycles()
        continueHistoryImport()
    }

    // MARK: Propuestas de «Tus datos»

    /// En el modo demostración no las hay: acabarían en tu perfil cifras inventadas (en las capturas sí: allí no hay perfil de nadie).
    private var canPropose: Bool { !settings.demoMode || Self.screenshotScreen != nil }
    private var today: LocalDate { LocalDate(Self.now, utcOffsetSeconds: TimeZone.current.secondsFromGMT()) }

    /// Tu pulso ha pasado en dos entrenos de la FC máxima que se usa.
    var hrMaxProposal: HRMaxProposal? {
        guard canPropose, let output else { return nil }
        return HRMaxProposal.make(peaks: output.observedHRPeaks, profile: displayProfile, dismissed: settings.dismissedHRMax, today: today)
    }

    /// Las horas que duermes los fines de semana dicen que necesitas más o menos que las que se usan.
    var sleepBaseProposal: SleepBaseProposal? {
        guard canPropose, let output else { return nil }
        return SleepBaseProposal.make(cycles: output.cycles, profile: displayProfile, dismissed: settings.dismissedSleepBaseMin, today: today)
    }

    func use(_ p: HRMaxProposal) async {
        var new = profile
        new.hrMaxOverride = nil
        new.observedHRMaxConfirmed = Double(p.bpm)
        await saveProfile(new)
        Haptics.success()
    }

    func use(_ p: SleepBaseProposal) async {
        var new = profile
        new.sleepBaseOverrideMin = p.minutes
        await saveProfile(new)
        Haptics.success()
    }

    func dismiss(_ p: HRMaxProposal) { updateSettings { $0.dismissedHRMax = Double(p.bpm) } }

    func dismiss(_ p: SleepBaseProposal) { updateSettings { $0.dismissedSleepBaseMin = p.minutes } }

    func completeOnboarding() async {
        updateSettings {
            $0.onboardingCompleted = true
            $0.disclaimerVersionAccepted = 1
        }
        phase = .ready
        if !settings.demoMode { await sync(connection.backfillCompleted ? .open : .backfill) }
    }

    func setExcludedFromBackup(_ excluded: Bool) {
        updateSettings { $0.excludeFromICloudBackup = excluded }
        try? Self.databaseDirectory().excludeFromBackup(excluded)
    }

    // MARK: Modo demostración (datos sintéticos, sin conexiones)

    func setDemoMode(_ on: Bool) async {
        updateSettings { $0.demoMode = on }
        pauseHistoryImport()
        forgetHistoryCycles()
        runs.reset()
        selectedDate = nil
        morningReport = nil
        weeklyAIReport = nil
        if on {
            await loadDemo()
        } else {
            output = nil
            weeklyPlan = (try? db?.weeklyPlan()) ?? WeeklyPlan()
            await recompute()
            await sync(.open)
        }
    }

    func loadDemo() async {
        let offset = TimeZone.current.secondsFromGMT()
        let now = Self.now
        let waiting = Self.screenshotScreen == "waiting"
        if waiting {
            // Captura de una mañana sin la noche: la pulsera no envía nada desde anoche.
            connection.googleStatus = .active
            connection.deviceLastSyncAt = Calendar.current.startOfDay(for: now).addingTimeInterval(-50 * 60)
        }
        let result = await Task.detached(priority: .userInitiated) { () -> (MetricsInput, MetricsOutput) in
            var input = SyntheticData.generate(days: 90, endingAt: now, utcOffsetSeconds: offset)
            if waiting {
                let from = now.addingTimeInterval(-8 * 3600)
                input.sleepSessions.removeAll { $0.end > from }
                input.vitals.removeAll { $0.date == LocalDate(now, utcOffsetSeconds: offset) }
                input.hrFitbit.removeAll { $0.minute > from.minuteEpoch }
                input.fitbitMinutes.removeAll { $0.minute > from.minuteEpoch }
            }
            return (input, MetricsEngine.run(input))
        }.value
        // Si mientras tanto has salido de la demostración, sus datos no pueden acabar entre los tuyos.
        guard settings.demoMode else { return }
        demoProfile = result.0.profile
        demoJournal = result.0.journal
        demoVO2 = result.0.vo2max
        output = result.1
        if Self.screenshotScreen != nil {
            // Los entrenos de ejemplo no llevan FC de alta resolución: sin esto no se vería la propuesta de FC máxima.
            let day = LocalDate(now, utcOffsetSeconds: offset)
            output?.observedHRPeaks = [HRPeak(date: day.adding(days: -9), bpm: 195, source: .appleHealth),
                                       HRPeak(date: day.adding(days: -31), bpm: 193, source: .appleHealth)]
        }
        weeklyPlan = WeeklyPlan(goals: WeeklyPlan.goals(for: .fitness), template: .fitness, createdAt: Date())
        loadDemoReports()
        hasLoaded = true
        dataVersion += 1
    }

    var displayProfile: UserProfile { settings.demoMode ? demoProfile : profile }

    // MARK: Días y referencias

    var displayedCycle: CycleMetrics? {
        guard let output else { return nil }
        if let d = selectedDate, let c = output.cycle(on: d) { return c }
        return output.current
    }

    /// Datos ampliados de la pulsera de un día (en el modo demostración, de ejemplo).
    func dayExtras(_ date: LocalDate) -> DayExtras? {
        if settings.demoMode {
            guard let c = output?.cycle(on: date) else { return nil }
            let share = min(1, max(0, Self.now.timeIntervalSince(date.start()) / 86_400))
            return DayExtras.demo(date: date, sleepStart: c.sleepSession?.start, sleepEnd: c.sleepSession?.end,
                                  hrv: c.vitals?.hrvRmssdAvg, restingHR: c.vitals?.restingHR, strain: c.strain.strain, share: share)
        }
        guard let db else { return nil }
        return try? db.dayExtras(on: date)
    }

    /// Falta la noche de hoy (o sus vitales) y puede llegar en cualquier momento.
    var isWaitingForNight: Bool {
        connection.googleStatus == .active && output?.current?.isWaitingForNight(now: Self.now) == true
    }

    var isShowingToday: Bool { selectedDate == nil || selectedDate == output?.current?.date }

    func shiftDay(_ delta: Int) {
        guard let output, let current = output.current else { return }
        let target = (selectedDate ?? current.date).adding(days: delta)
        guard target <= current.date, let first = output.cycles.first?.date, target >= first else { return }
        selectedDate = target == current.date ? nil : target
        Haptics.selection()
    }

    /// Mediana de las 30 noches anteriores (la «referencia» que se muestra junto a cada vital).
    func usualVital(_ key: KeyPath<NightlyVitals, Double?>, before date: LocalDate) -> Double? {
        guard let output else { return nil }
        let values = output.cycles.filter { $0.date < date }.suffix(30).compactMap { $0.vitals?[keyPath: key] }
        guard values.count >= 5 else { return nil }
        return Stats.median(values)
    }

    /// Hora de acostarte esta noche: la misma en Hoy, el planificador, el aviso, los *widgets*, el Watch y el Coach.
    var bedtimePlan: BedtimePlan? {
        output?.bedtimePlan(profile: displayProfile, goal: settings.sleepGoal, now: Self.now)
    }

    /// Mientras se espera la noche no se enseña ninguna hora, pero el aviso se deja puesto con lo que se sabe hasta ahora: si no llega y no
    /// vuelves a abrir la app, suena igual. Cuando llega, se rehace.
    func scheduleBedtimeReminder() {
        guard !settings.demoMode else { return }
        guard settings.bedtimeReminder, settings.isOn("NOT-02") else { return LocalNotifications.cancelBedtime() }
        guard let plan = output?.bedtimePlan(profile: displayProfile, goal: settings.sleepGoal, now: Self.now, evenIfWaiting: true) else { return }
        LocalNotifications.scheduleBedtime(at: plan.minutes, body: "Para dormir \(Format.duration(minutes: plan.sleepMin)), acuéstate a las \(Format.clock(minutes: plan.minutes)).")
    }

    /// El pulso de un día, con la fuente que toca en cada minuto. Recién abierta la app, lo último que se calculó no lo lleva (ocupa mucho) y
    /// se lee de la base de datos.
    func heartRate(of cycle: CycleMetrics) -> [FusedHRMinute] {
        let range = cycle.cycle.range(now: Self.now)
        let lo = range.start.minuteEpoch, hi = range.end.minuteEpoch
        let known = (output?.fusedHR ?? []).filter { $0.minute >= lo && $0.minute < hi }
        guard known.isEmpty, !settings.demoMode, let db else { return known }
        return (try? db.fusedHeartRate(of: cycle, now: Self.now)) ?? []
    }

    // MARK: Diario y anotaciones

    func journal(on date: LocalDate) -> (answers: [JournalAnswer], note: String) {
        if settings.demoMode { return (demoJournal.filter { $0.date == date }, "") }
        guard let db else { return ([], "") }
        return ((try? db.journalAnswers(on: date)) ?? [], (try? db.journalNote(on: date)) ?? "")
    }

    /// Escribe en el momento, porque la app puede estar pasando a segundo plano, y luego recalcula. `note`: `nil` si no ha cambiado.
    func saveJournal(_ answers: [JournalAnswer], note: String?, date: LocalDate) {
        guard let db else { return }
        for a in answers { try? db.saveJournalAnswer(a) }
        if let note { try? db.saveJournalAnswer(JournalAnswer(date: date, questionKey: "note"), note: note) }
        Task { await recompute() }
    }

    // MARK: Plan semanal

    func saveWeeklyPlan(_ plan: WeeklyPlan) {
        weeklyPlan = plan
        if !settings.demoMode { try? db?.saveWeeklyPlan(plan) }
    }

    func planProgress(weekStart: LocalDate) -> WeeklyPlanProgress? {
        let offset = TimeZone.current.secondsFromGMT()
        guard weeklyPlan.covers(weekStart: weekStart, utcOffsetSeconds: offset), let output, let today = output.current?.date else { return nil }
        let end = min(today, weekStart.adding(days: 6))
        let journal: [JournalAnswer] = settings.demoMode
            ? demoJournal.filter { $0.date >= weekStart && $0.date <= end }
            : ((try? db?.journalAnswers(from: weekStart, to: end)) ?? [])
        return WeeklyPlanner.progress(plan: weeklyPlan, cycles: output.cycles, journal: journal, weekStart: weekStart, today: end)
    }

    /// Progreso de esta semana.
    var planProgress: WeeklyPlanProgress? {
        guard let today = output?.current?.date else { return nil }
        return planProgress(weekStart: WeeklyPlanner.weekStart(of: today))
    }

    var planAvailable: Bool { WeeklyPlanner.isAvailable(cycles: output?.cycles ?? []) }

    // MARK: Fuerza y entrenamientos creados en la app

    /// Series registradas de una actividad (en la anotación de cualquiera de sus fuentes).
    func strengthSets(for activity: FusedActivity) -> [StrengthSet] {
        if settings.demoMode { return demoStrength[activity.id] ?? Self.demoSets(for: activity) }
        for member in activity.members {
            if let sets = (try? db?.annotation(for: member.id))?.strengthSets, !sets.isEmpty { return sets }
        }
        return []
    }

    func saveStrength(_ sets: [StrengthSet], rpe: Double?, for activity: FusedActivity) async {
        if settings.demoMode {
            demoStrength[activity.id] = sets
            dataVersion += 1
            return
        }
        guard let db else { return }
        let id = activity.primary.id
        var a = (try? db.annotation(for: id)) ?? ActivityAnnotation(activityID: id)
        a.strengthSets = sets
        if let rpe { a.rpe = rpe }
        try? db.saveAnnotation(a)
        await recompute()
    }

    /// Actividad de las pulseras del mismo tipo que se solapa al menos la mitad con un intervalo (para no duplicarla).
    func overlappingActivity(kind: ActivityKind, start: Date, end: Date) -> FusedActivity? {
        let range = TimeRange(start: start, end: end)
        return output?.fusedActivities.first { a in
            guard a.primary.source != .manual, a.kind == kind || (a.kind.isStrength && kind.isStrength) else { return false }
            let shorter = Swift.min(a.range.duration, range.duration)
            return shorter > 0 && a.range.overlap(with: range) >= shorter / 2
        }
    }

    /// Crea una actividad en la app (fin del entrenamiento con la Live Activity o una sesión de fuerza). Si el Apple Watch o la
    /// Fitbit ya registraron la misma sesión, se anota esa (RPE, notas y series) en lugar de duplicarla. Devuelve su id.
    @discardableResult
    func saveManualActivity(kind: ActivityKind, start: Date, end: Date, rpe: Double?, notes: String? = nil,
                            sets: [StrengthSet]? = nil) async -> String? {
        guard !settings.demoMode, let db else { return nil }
        if let existing = overlappingActivity(kind: kind, start: start, end: end) {
            let id = existing.primary.id
            var a = (try? db.annotation(for: id)) ?? ActivityAnnotation(activityID: id)
            if let rpe { a.rpe = rpe }
            if let notes { a.notes = notes }
            if let sets, !sets.isEmpty { a.strengthSets = sets }
            try? db.saveAnnotation(a)
            await recompute()
            return existing.id
        }
        let session = ActivitySession(source: .manual, sourceRecordID: UUID().uuidString, kind: kind, start: start, end: end,
                                      utcOffsetSeconds: TimeZone.current.secondsFromGMT(for: start), isManual: true, rpe: rpe,
                                      notes: notes)
        try? db.saveManualActivity(session, strengthSets: sets)
        await recompute()
        return session.id
    }

    func deleteManualActivity(id: String) async {
        guard !settings.demoMode else { return }
        try? db?.deleteManualActivity(id: id)
        await recompute()
    }

    /// Mejor 1RM estimado de cada ejercicio antes de una fecha (para marcar récords).
    func previousBests(before date: Date) -> [String: Double] {
        if settings.demoMode {
            let earlier = (output?.fusedActivities ?? []).filter { $0.kind.isStrength && $0.start < date }
            return StrengthRecords.bestOneRepMax(earlier.map { demoStrength[$0.id] ?? Self.demoSets(for: $0) })
        }
        let sessions = (try? db?.strengthSessions(before: date)) ?? []
        return StrengthRecords.bestOneRepMax(sessions.map(\.sets))
    }

    /// Series de ejemplo para las sesiones de fuerza del modo demostración (con una progresión suave).
    static func demoSets(for activity: FusedActivity) -> [StrengthSet] {
        guard activity.kind.isStrength else { return [] }
        let week = Double(LocalDate(activity.start, utcOffsetSeconds: activity.primary.utcOffsetSeconds).dayNumber / 7 % 12)
        func sets(_ name: String, _ count: Int, _ reps: Int, _ kg: Double?) -> [StrengthSet] {
            (0..<count).map { i in StrengthSet(id: "\(activity.id)-\(name)-\(i)", exercise: name, reps: reps, weightKg: kg) }
        }
        return sets("Sentadilla", 4, 5, 90 + 1.25 * week) + sets("Press de banca", 4, 6, 67.5 + week)
            + sets("Remo con barra", 3, 8, 60 + week) + sets("Dominadas", 3, 8, nil)
    }

    func saveRPE(_ rpe: Double?, activity: FusedActivity) async {
        // En la demostración, la pantalla recuerda lo que pones, pero no se guarda nada.
        guard let db, !settings.demoMode else { return }
        for member in activity.members {
            var a = (try? db.annotation(for: member.id)) ?? ActivityAnnotation(activityID: member.id)
            a.rpe = rpe
            try? db.saveAnnotation(a)
        }
        await recompute()
    }

    // MARK: Coach

    func aiKey(_ provider: String) -> String? { keychain.string("ai.\(provider)") }

    func setAIKey(_ key: String?, provider: String) { keychain.setString(key, "ai.\(provider)") }

    // MARK: Informes redactados por la IA (RF-COA-05/06)

    var lastWeekStart: LocalDate? {
        output?.current.map { WeeklyPlanner.weekStart(of: $0.date).adding(days: -7) }
    }

    /// Tus datos de ahora: los informes que se escribieron con otros se rehacen, o dicen con cuáles se escribieron.
    var reportBasis: ReportBasis { ReportBasis(profile: displayProfile, on: today) }

    func loadReports() {
        guard !settings.demoMode, let db, let today = output?.current?.date else { return }
        morningReport = db.aiReport(.morning, periodStart: today)
        weeklyAIReport = lastWeekStart.flatMap { db.aiReport(.weekly, periodStart: $0) }
    }

    /// Tras sincronizar: resumen de esta mañana (cuando ya hay recuperación) e informe de la semana pasada, si están activados. Se rehacen
    /// si cambia la recuperación o los datos tuyos con los que se escribieron. Un intento fallido no se repite hasta pasadas 3 horas.
    func generateReportsIfNeeded() async {
        guard !reportsInFlight, !settings.demoMode, settings.coachEnabled, settings.coachMode == .personal,
              let cur = output?.current else { return }
        reportsInFlight = true
        defer { reportsInFlight = false }
        if settings.aiMorningSummary, cur.sleep != nil, let score = cur.recovery.score,
           morningReport?.periodStart != cur.date.isoString || morningReport?.recoveryScore != score
            || morningReport?.outdated(now: reportBasis) != nil {
            let key = "morning:\(cur.date.isoString):\(score)"
            if canRetry(key), let error = await writeMorningSummary(force: false), !error.isEmpty, !Task.isCancelled {
                reportFailures[key] = Date()
            }
        }
        if settings.aiWeeklyReport, let monday = lastWeekStart, isLastWeekComplete,
           weeklyAIReport?.periodStart != monday.isoString || weeklyAIReport?.outdated(now: reportBasis) != nil {
            let key = "weekly:\(monday.isoString)"
            if canRetry(key), let error = await writeWeeklyReport(force: false), !error.isEmpty, !Task.isCancelled {
                reportFailures[key] = Date()
            }
        }
    }

    /// El informe se redacta una vez por semana: el lunes se espera a que llegue lo que faltaba del domingo.
    var isLastWeekComplete: Bool { output.map { WeeklyReportBuilder.isLastWeekComplete(output: $0, connection: connection) } ?? true }

    private func canRetry(_ key: String) -> Bool {
        reportFailures[key].map { Date().timeIntervalSince($0) >= 3 * 3600 } ?? true
    }

    /// Las cifras de la app ya salen de tus datos de ahora. Al cambiarlos tardan unos segundos, y un informe redactado entretanto se quedaría con
    /// las de antes.
    private var isUpToDate: Bool {
        guard let output else { return true }
        let now = reportBasis
        return Int(output.hrMax.rounded()) == now.hrMax && output.tonightNeed.map { Int($0.baseMin.rounded()) == now.sleepBaseMin } ?? true
    }

    /// Redacta (o rehace) el resumen de esta mañana. Devuelve el error para mostrarlo, si lo hay.
    func writeMorningSummary(force: Bool) async -> String? {
        guard let coach else { return "Todavía no hay datos." }
        isWritingReport = true
        defer { isWritingReport = false }
        if !isUpToDate { await recompute() }
        guard let snapshot = coachSnapshot() else { return "Todavía no hay datos." }
        do {
            morningReport = try await coach.morningSummary(snapshot: snapshot, force: force)
            refreshCoachSpend()
            return nil
        } catch {
            refreshCoachSpend()
            return error.localizedDescription
        }
    }

    func writeWeeklyReport(force: Bool) async -> String? {
        guard let coach else { return "Todavía no hay datos." }
        isWritingReport = true
        defer { isWritingReport = false }
        if !isUpToDate { await recompute() }
        guard let snapshot = coachSnapshot(), let monday = lastWeekStart else { return "Todavía no hay datos." }
        do {
            weeklyAIReport = try await coach.weeklyNarrative(snapshot: snapshot, weekStart: monday, plan: planProgress(weekStart: monday),
                                                             force: force)
            refreshCoachSpend()
            return nil
        } catch {
            refreshCoachSpend()
            return error.localizedDescription
        }
    }

    /// Textos de ejemplo del modo demostración (se marcan como ejemplo; no se llama a ninguna IA).
    private func loadDemoReports() {
        guard let output, let cur = output.current else { return }
        let score = cur.recovery.score ?? 0
        let zone = cur.recovery.zone ?? .medium
        let title: String
        let activity: String
        switch zone {
        case .high:
            title = "Llegas con buena energía"
            activity = "buen día para un entrenamiento exigente"
        case .medium:
            title = "Día para mantener"
            activity = "encaja un rodaje suave o técnica"
        case .low:
            title = "Hoy toca recuperar"
            activity = "mejor algo suave: paseo, movilidad o descanso"
        }
        var summary = "Tu recuperación es del \(score) %"
        if let s = cur.sleep {
            summary += " tras dormir \(Format.duration(minutes: s.asleepMin)) de las \(Format.duration(minutes: s.need.totalMin)) que necesitabas"
        }
        summary += "."
        if let worst = cur.recovery.components.min(by: { $0.z < $1.z }), worst.z < -0.5 {
            let some = worst.nuance(cur.health)
            switch worst.kind {
            case .hrv: summary += " Tu VFC está \(some)por debajo de lo habitual."
            case .restingHR: summary += " Tu FC en reposo está \(some)por encima de lo habitual."
            case .sleep: summary += " Lo que más te resta es el sueño."
            case .respiratoryRate: summary += " Tu frecuencia respiratoria está \(some)por encima de lo habitual."
            case .skinTemp: summary += " Tu temperatura nocturna está \(some)por encima de lo habitual."
            case .spo2: summary += " Tu SpO₂ está \(some)por debajo de lo habitual."
            }
        } else {
            summary += " Tus vitales nocturnos están en tu rango habitual."
        }
        let target = cur.target.map { "Carga objetivo de \(Format.decimal($0.low)) a \(Format.decimal($0.high)): \(activity)." }
            ?? "Aún no hay carga objetivo: muévete a tu ritmo."
        let bed = bedtimePlan.map { "Acuéstate a las \(Format.clock(minutes: $0.minutes)) para dormir \(Format.duration(minutes: $0.sleepMin))." }
            ?? "Intenta acostarte a tu hora de siempre."
        let morning = MorningSummary(titulo: title, resumen: summary, cargaObjetivo: target, horaAcostarse: bed)
        morningReport = AIReport(kind: .morning, periodStart: cur.date.isoString, createdAt: Date(), provider: "demo", model: "ejemplo",
                                 costUSD: 0, morning: morning, recoveryScore: cur.recovery.score)
        if let monday = lastWeekStart {
            let r = WeeklyReportBuilder.build(output: output, weekStart: monday)
            let rec = r.avgRecovery.map { "\(Int($0.rounded())) %" } ?? "—"
            var logros = Array(r.best.prefix(3))
            if logros.count < 3 { logros.append("Constancia en la hora de despertar") }
            let narrative = WeeklyNarrative(
                resumen: "Semana equilibrada: recuperación media del \(rec) y \(r.runs) carreras sin acumular fatiga.",
                logros: logros,
                mejoras: ["Acuéstate 20 min antes el domingo", "Añade 10 min de movilidad tras la fuerza", "Evita la cafeína después de las 14:00"],
                comparacion: "Recuperación y carga muy parecidas a la semana anterior.")
            weeklyAIReport = AIReport(kind: .weekly, periodStart: monday.isoString, createdAt: Date(), provider: "demo", model: "ejemplo",
                                      costUSD: 0, weekly: narrative)
        }
    }

    func refreshCoachSpend() {
        let today = LocalDate(Date(), utcOffsetSeconds: TimeZone.current.secondsFromGMT())
        let monthStart = LocalDate(year: today.year, month: today.month, day: 1)
        coachMonthSpend = (try? db?.coachSpend(fromDay: monthStart.isoString))?.costUSD ?? 0
    }

    /// Datos que el Coach puede consultar con sus herramientas (solo lectura).
    func coachSnapshot() -> CoachDataSnapshot? {
        guard let output else { return nil }
        let now = Date()
        let offset = TimeZone.current.secondsFromGMT()
        let today = LocalDate(now, utcOffsetSeconds: offset)
        let from = today.adding(days: -180)
        let journal: [JournalAnswer] = settings.demoMode ? demoJournal : ((try? db?.journalAnswers(from: from, to: today)) ?? [])
        let notes: [String: String] = settings.demoMode ? [:] : ((try? db?.journalNotes(from: from, to: today)) ?? [:])
        let memory: [CoachMemoryItem] = (try? db?.memory()) ?? []
        return CoachDataSnapshot(output: output, profile: displayProfile, params: .default, journal: journal, journalNotes: notes,
                                 memory: memory, sleepGoal: settings.sleepGoal, now: now, utcOffsetSeconds: offset)
    }

    // MARK: Privacidad

    /// Con meses de pulso son cientos de miles de filas: se prepara fuera del hilo principal.
    func exportArchive() async throws -> URL {
        guard let db else { throw CocoaError(.fileReadUnknown) }
        try? db.recordPrivacyEvent("exportación de datos")
        return try await Task.detached(priority: .userInitiated) { try DataExport.makeArchive(of: db) }.value
    }

    /// «Borrar todos los datos» (RF-PRI-02): desconecta Google, vacía la BD, el Llavero y la instantánea de los *widgets*.
    func wipeAll() async {
        guard phase != .wiping else { return }
        wipes += 1
        phase = .wiping
        // Antes se corta lo que esté trayendo, calculando o redactando algo, y no empieza nada más: si no, lo escribiría después de borrar.
        pauseHistoryImport()
        reportsTask?.cancel()
        await coach?.discardPending()
        await syncEngine?.close()
        await syncEngine?.disconnectGoogle()
        output = nil
        runs.reset()
        await runs.finish()
        if let db { await Task.detached(priority: .userInitiated) { try? db.wipeAll() }.value }
        keychain.removeAll()
        await syncEngine?.reopen()
        DataExport.removeLeftovers()
        URLCache.shared.removeAllCachedResponses()
        SharedSnapshot.clear()
        LocalNotifications.removeAll()
        SleepAlarm.cancel()
        await liveWorkout.discard()
        await WatchWorkouts.removeAll()
        selectedDate = nil
        morningReport = nil
        weeklyAIReport = nil
        weeklyPlan = WeeklyPlan()
        reportFailures = [:]
        history = nil
        forgetHistoryCycles()
        syncMessage = nil
        appleSyncError = nil
        reloadState()
        try? Self.databaseDirectory().excludeFromBackup(settings.excludeFromICloudBackup)
        // El reloj también se queda sin tus datos.
        WatchLink.shared.push(model: self)
        phase = .onboarding
    }
}
