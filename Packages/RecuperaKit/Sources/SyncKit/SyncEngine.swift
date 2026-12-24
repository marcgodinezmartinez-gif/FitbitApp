import Foundation
import HealthAPI
import Insights
import MetricsKit
import Store

public enum SyncReason: String, Sendable {
    case open, pull, background, nightly, backfill, healthKitDelivery
}

public struct SourceResult: Sendable, Hashable {
    public var ok: Bool
    public var records: Int
    public var error: String?
    public var skipped: Bool
    /// La ha cortado iOS o el borrado de los datos: no ha fallado nada, solo está a medias.
    public var cut = false

    public static let skippedResult = SourceResult(ok: true, records: 0, error: nil, skipped: true)
}

/// Avance de la primera importación del historial (RF-SYN-01): fase, fracción y, tras cada fase, las métricas recalculadas
/// para que la app enseñe tus datos sin esperar al final.
public struct ImportProgress: Sendable {
    public var phase: String
    public var fraction: Double
    public var output: MetricsOutput?

    public init(phase: String, fraction: Double, output: MetricsOutput? = nil) {
        self.phase = phase
        self.fraction = fraction
        self.output = output
    }
}

public typealias ImportProgressHandler = @Sendable (ImportProgress) async -> Void

/// Lo que se puede enseñar sin esperar a que termine la sincronización: la noche en cuanto Google la da, o un entreno del reloj.
public struct SyncStep: Sendable {
    /// Google ya ha contestado si está tu noche.
    public var nightChecked = false
    /// Métricas recalculadas; `nil` si no ha llegado nada nuevo.
    public var output: MetricsOutput?
    public var notifications: [PlannedNotification] = []
    public var snapshot: WidgetSnapshot?
}

public typealias SyncStepHandler = @Sendable (SyncStep) async -> Void

public struct SyncReport: Sendable {
    public var google: SourceResult
    public var apple: SourceResult
    public var output: MetricsOutput?
    public var newWatchWorkoutIDs: [String]
    public var notifications: [PlannedNotification]
    public var snapshot: WidgetSnapshot?
}

/// Versión de lo que se lee de cada entreno del Apple Watch: al subirla se releen una vez los del periodo.
struct DetailVersion: Codable, Sendable {
    static let current = 2
    var version = 0
}

/// Motor de sincronización: las dos fuentes a la vez y recálculo (RF-SYN-09, doc. 16 §6).
public actor SyncEngine {
    public let db: AppDatabase
    let google: GoogleHealthClient?
    let apple: AppleHealthProvider?
    let now: @Sendable () -> Date
    let utcOffset: @Sendable () -> Int
    private var lastGoogleRun: Date?
    /// Tras el último cálculo faltaba la noche de hoy (o sus vitales), se siga esperando o no.
    private var isNightMissing = false
    private var inFlight: (reason: SyncReason, task: Task<SyncReport, Never>)?
    /// La que está en marcha ya ha preguntado por el sueño: lo que llegue a Google desde entonces no lo trae.
    private var nightAsked = false
    /// Alguien ha vuelto a por la noche después de eso: al acabar se pregunta otra vez, y hasta entonces no se puede decir que no ha llegado.
    private var asksAgain = false
    /// La importación del historial en marcha: solo una a la vez, porque leen y guardan el mismo estado.
    var historyRun: Task<HistoryImportState, Never>?
    /// Se están borrando los datos: hasta `reopen` no empieza nada.
    private(set) var isClosed = false
    /// Se está desconectando Google: lo que empiece mientras tanto ya no le pregunta.
    private var isLeavingGoogle = false
    /// Cuántas veces se ha calculado todo.
    private var computed = 0
    /// Avisos no fatales de la sincronización de Google en curso (datos secundarios que fallaron, puntos ilegibles).
    private var googleWarnings: [String] = []

    public init(db: AppDatabase, google: GoogleHealthClient?, apple: AppleHealthProvider?,
                now: @escaping @Sendable () -> Date = { Date() },
                utcOffset: @escaping @Sendable () -> Int = { TimeZone.current.secondsFromGMT() }) {
        self.db = db
        self.google = google
        self.apple = apple
        self.now = now
        self.utcOffset = utcOffset
    }

    /// Sincroniza las dos fuentes en paralelo, recalcula y decide los avisos. Si ya hay una en curso, espera a esa.
    /// En la primera importación (`.backfill`), `progress` recibe cada fase con las métricas ya recalculadas. En las demás, `step` recibe
    /// lo que ya se puede enseñar antes de que acabe.
    public func sync(_ reason: SyncReason, backfillDays: Int = 90, progress: ImportProgressHandler? = nil,
                     step: SyncStepHandler? = nil) async -> SyncReport {
        if let running = inFlight {
            // Vuelves de Google Health a por tu noche, y la que está en marcha ya había preguntado por ella antes de que llegara.
            let late = nightAsked && reason != .healthKitDelivery
            if late { asksAgain = true }
            let r = await finish(running.task)
            guard !r.google.cut, !r.apple.cut, !Task.isCancelled else { return r }
            // La que estaba en marcha no traía lo que se pide: la primera importación, los siete días que se repasan cada noche, o el reloj si
            // has conectado Salud después.
            if reason == .backfill, running.reason != .backfill {
                return await sync(reason, backfillDays: backfillDays, progress: progress, step: step)
            }
            if reason == .nightly, running.reason != .nightly, running.reason != .backfill { return await sync(reason, step: step) }
            if late, isNightMissing, r.google.ok, !r.google.skipped {
                lastGoogleRun = nil
                return await sync(reason == .backfill ? .open : reason, step: step)
            }
            return r.apple.skipped && readsAppleHealth ? await sync(.healthKitDelivery, step: step) : r
        }
        guard !isClosed else {
            let cut = SourceResult(ok: false, records: 0, error: nil, skipped: true, cut: true)
            return SyncReport(google: cut, apple: cut, output: nil, newWatchWorkoutIDs: [], notifications: [], snapshot: nil)
        }
        nightAsked = false
        asksAgain = false
        let task = Task { await self.run(reason, backfillDays: backfillDays, progress: progress, step: reason == .backfill ? nil : step) }
        inFlight = (reason, task)
        return await finish(task)
    }

    private func finish(_ task: Task<SyncReport, Never>) async -> SyncReport {
        let r = await task.value
        if inFlight?.task == task { inFlight = nil }
        return r
    }

    /// Corta la sincronización en curso y espera a que pare.
    public func stop() async {
        while let task = inFlight?.task {
            task.cancel()
            _ = await finish(task)
        }
    }

    /// Para poder borrar los datos sin que nada los vuelva a escribir: corta la sincronización y el historial, los haya empezado quien los
    /// haya empezado, espera a que paren y no deja empezar nada más hasta `reopen`.
    public func close() async {
        isClosed = true
        historyRun?.cancel()
        await stop()
        await stopHistory()
    }

    public func reopen() { isClosed = false }

    /// Salud está conectada: hay que leer lo que traiga el reloj.
    private var readsAppleHealth: Bool {
        apple?.isAvailable == true && (try? db.settings())?.healthKitEnabled == true
    }

    private func run(_ reason: SyncReason, backfillDays: Int, progress: ImportProgressHandler?, step: SyncStepHandler?) async -> SyncReport {
        let start = now()
        let settings = (try? db.settings()) ?? AppSettings()
        let googleDue = isGoogleDue(reason, at: start)
        async let appleResult = runApple(settings: settings, backfillDays: backfillDays, reason: reason, step: googleDue ? step : nil)
        async let googleResult: SourceResult = googleDue
            ? runGoogle(settings: settings, reason: reason, backfillDays: backfillDays, progress: progress, step: step) : .skippedResult
        let (a, g) = await (appleResult, googleResult)
        // Si la han cortado a medias, la siguiente vuelve a preguntar sin esperar.
        if googleDue, !g.cut { lastGoogleRun = start }

        var output: MetricsOutput?
        var outside: (notifications: [PlannedNotification], snapshot: WidgetSnapshot?) = ([], nil)
        do {
            let out = try recompute()
            output = out
            outside = whatGoesOutside(out, newWatchWorkoutIDs: a.newIDs, settings: settings, reason: reason)
        } catch {
            try? db.log(SyncLogEntry(startedAt: start, finishedAt: now(), source: "engine", kind: reason.rawValue, status: "error",
                                     records: 0, error: String(describing: error)))
        }
        return SyncReport(google: g, apple: a.result, output: output, newWatchWorkoutIDs: a.newIDs, notifications: outside.notifications,
                          snapshot: outside.snapshot)
    }

    /// Los avisos que tocan (ya anotados como enviados) y lo que enseñan los *widgets*. `justTheNight`: aún faltan los totales y el ejercicio
    /// de ayer, así que solo se avisa de lo que sale de la noche.
    private func whatGoesOutside(_ out: MetricsOutput, newWatchWorkoutIDs: [String], settings: AppSettings, reason: SyncReason,
                                 justTheNight: Bool = false) -> (notifications: [PlannedNotification], snapshot: WidgetSnapshot?) {
        let conn = (try? db.connection()) ?? ConnectionState()
        let today = LocalDate(now(), utcOffsetSeconds: utcOffset())
        let week = justTheNight ? nil : try? db.weeklyPlanProgress(output: out, today: today, utcOffsetSeconds: utcOffset())
        let planned = NotificationPlanner.plan(output: out, newWatchWorkoutIDs: newWatchWorkoutIDs, connection: conn, settings: settings,
                                               sent: sentNotifications(), now: now(), utcOffsetSeconds: utcOffset(), weeklyPlan: week,
                                               only: justTheNight ? NotificationPlanner.aboutTheNight : nil,
                                               except: isProbablyAsleep(reason) ? NotificationPlanner.aboutTheNight : [])
        markSent(planned)
        return (planned, makeSnapshot(out))
    }

    /// Con la app cerrada y antes de tu hora de despertar, lo que ha llegado puede ser media noche (te has desvelado un rato y la pulsera
    /// lo ha enviado): «Recuperación lista» se deja para la mañana, cuando esté entera.
    private func isProbablyAsleep(_ reason: SyncReason) -> Bool {
        guard reason == .background || reason == .nightly || reason == .healthKitDelivery, let profile = try? db.profile() else { return false }
        return NotificationPlanner.minuteOfDay(now(), utcOffsetSeconds: utcOffset()) < profile.usualWakeMinutes - 30
    }

    /// Google ya ha contestado si está la noche (si se le va a preguntar otra vez, aún no se da por contestado). Si ha llegado algo de ella,
    /// se enseña y se avisa sin esperar a todo lo demás.
    private func nightChecked(before: String?, settings: AppSettings, reason: SyncReason, step: SyncStepHandler) async {
        var s = SyncStep(nightChecked: !asksAgain)
        if let mark = try? db.nightMark(), mark != before, let out = try? recompute() {
            let outside = whatGoesOutside(out, newWatchWorkoutIDs: [], settings: settings, reason: reason, justTheNight: true)
            s.output = out
            s.notifications = outside.notifications
            s.snapshot = outside.snapshot
        }
        await step(s)
    }

    /// Google, como mucho una vez por minuto al volver a la app (RF-SYN-03). Si lo pides tú, o si falta la noche (vienes de abrir
    /// Google Health y la estás esperando), basta con que hayan pasado 10 s.
    private func isGoogleDue(_ reason: SyncReason, at start: Date) -> Bool {
        switch reason {
        case .backfill, .nightly, .background:
            return true
        case .open, .pull, .healthKitDelivery:
            guard let last = lastGoogleRun else { return true }
            return start.timeIntervalSince(last) >= (reason == .pull || isNightMissing ? 10 : 60)
        }
    }

    // MARK: Recalcular

    @discardableResult
    public func recompute() throws -> MetricsOutput {
        guard !isClosed else { throw CancellationError() }
        let n = now()
        let input = try db.metricsInput(now: n, utcOffsetSeconds: utcOffset(), days: Int(Self.windowDays + Self.warmUpDays))
        var out = MetricsEngine.run(input).since(n.addingTimeInterval(-Self.windowDays * 86_400))
        computed += 1
        out.order = computed
        isNightMissing = out.current?.missingNight != nil
        try db.saveMetrics(out, computedAt: n)
        return out
    }

    /// Minuto del día en la hora local.
    func localMinutes() -> Int {
        let t = Int(now().timeIntervalSince1970) + utcOffset()
        return (t % 86_400 + 86_400) % 86_400 / 60
    }

    /// Lo que enseñan los *widgets*.
    public func makeSnapshot(_ out: MetricsOutput) -> WidgetSnapshot? {
        guard let cur = out.current, let profile = try? db.profile() else { return nil }
        let settings = (try? db.settings()) ?? AppSettings()
        let bedtime = out.bedtimePlan(profile: profile, goal: settings.sleepGoal, now: now())
        return WidgetSnapshot(date: cur.date.isoString, updatedAt: now(), sleepPerformance: cur.sleep.map { Int($0.performance.rounded()) },
                              recovery: cur.recovery.score, recoveryZone: cur.recovery.zone?.rawValue, strain: cur.shownStrain,
                              targetLow: cur.target?.low, targetHigh: cur.target?.high,
                              recommendation: TodayRecommendation.text(for: cur, bedtime: bedtime, nowMinutes: localMinutes()),
                              bedtime: bedtime.map { Format.clock(minutes: $0.minutes) },
                              showValuesOnLockScreen: settings.lockscreenShowsValues)
    }

    func sentNotifications() -> [String: Date] {
        let raw = (try? db.readState("notified", default: [String: Double]())) ?? [:]
        return raw.mapValues { Date(timeIntervalSince1970: $0) }
    }

    func markSent(_ list: [PlannedNotification]) {
        guard !list.isEmpty else { return }
        var raw = (try? db.readState("notified", default: [String: Double]())) ?? [:]
        let t = now().timeIntervalSince1970
        for n in list { raw[n.key] = t }
        raw = raw.filter { t - $0.value < 14 * 86_400 }
        try? db.writeState("notified", raw)
    }

    private static let cutMessage = "Cortada antes de terminar"

    // MARK: Apple Health (Apple Watch)

    private func runApple(settings: AppSettings, backfillDays: Int, reason: SyncReason,
                          step: SyncStepHandler?) async -> (result: SourceResult, newIDs: [String]) {
        guard let apple, apple.isAvailable, settings.healthKitEnabled else { return (.skippedResult, []) }
        let start = now()
        do {
            // Si esta versión lee más datos de cada entreno (doc. 18), se vuelven a leer una vez todos los del periodo.
            let detailVersion = (try? db.readState("apple_detail_version", default: DetailVersion())) ?? DetailVersion()
            if detailVersion.version < DetailVersion.current { try db.setAnchor(nil, for: "workouts") }
            let imp = try await apple.importChanges(anchors: db, backfillDays: max(backfillDays, 180))
            let known = (try? db.activityIDs(source: .appleHealth)) ?? []
            try saveApple(imp)
            for (type, anchor) in imp.anchors { try db.setAnchor(anchor, for: type) }
            if detailVersion.version < DetailVersion.current { try db.writeState("apple_detail_version", DetailVersion(version: DetailVersion.current)) }
            try db.updateConnection {
                $0.healthKitLastImportAt = self.now()
                if $0.healthKitConnectedAt == nil { $0.healthKitConnectedAt = self.now() }
                $0.healthKitEarliestAuthorized = imp.earliestAuthorized
            }
            let records = imp.workouts.count + imp.heartRateMinutes.count + imp.vo2max.count
            try? db.log(SyncLogEntry(startedAt: start, finishedAt: now(), source: "apple_health", kind: reason.rawValue, status: "ok", records: records))
            let newIDs = imp.workouts.map(\.id).filter { !known.contains($0) }
            // Un entreno nuevo del reloj se ve ya, sin esperar a que Google conteste.
            if let step, !newIDs.isEmpty, let out = try? recompute() { await step(SyncStep(output: out)) }
            return (SourceResult(ok: true, records: records, error: nil, skipped: false), newIDs)
        } catch {
            // Como con Google: si la han cortado, no ha fallado nada.
            let message = Task.isCancelled ? Self.cutMessage : String(describing: error)
            try? db.log(SyncLogEntry(startedAt: start, finishedAt: now(), source: "apple_health", kind: reason.rawValue, status: "error",
                                     records: 0, error: message))
            return (SourceResult(ok: false, records: 0, error: message, skipped: false, cut: Task.isCancelled), [])
        }
    }

    /// Guarda lo que llega de Salud: entrenamientos con su FC, ruta, series y detalle, y VO₂ máx.
    func saveApple(_ imp: AppleHealthImport) throws {
        try db.upsertActivities(imp.workouts)
        try db.deleteActivities(source: .appleHealth, sourceRecordIDs: imp.deletedWorkoutIDs)
        try db.upsertHRMinutes(imp.heartRateMinutes)
        for (rid, samples) in imp.workoutHeartRate { try db.upsertHRSamples(samples, activityID: "apple_health:\(rid)") }
        for (rid, points) in imp.routes { try db.saveRoute(points, activityID: "apple_health:\(rid)") }
        for (rid, ms) in imp.metricSamples { try db.saveMetricSamples(ms, activityID: "apple_health:\(rid)") }
        try db.saveActivityDetails(Array(imp.details.values))
        try db.upsertVO2(imp.vo2max)
    }

    // MARK: Google Health (Fitbit Air)

    private func runGoogle(settings: AppSettings, reason: SyncReason, backfillDays: Int, progress: ImportProgressHandler?,
                           step: SyncStepHandler?) async -> SourceResult {
        guard let google, !isLeavingGoogle else { return .skippedResult }
        guard await google.isConnected() else {
            // La copia de iCloud restaurada en otro iPhone trae los datos, pero no el permiso de Google: hay que volver a entrar.
            if (try? db.connection())?.googleStatus == .active { try? db.updateConnection { $0.googleStatus = .needsReauth } }
            return .skippedResult
        }
        let start = now()
        let night = try? db.nightMark()
        let off = utcOffset()
        let lastSynced = try? db.syncedUntil("google")
        let oldest = start.addingTimeInterval(-Double(backfillDays) * 86_400)
        // Siempre se llega hasta la última que fue bien, con margen: lo de en medio no se volvería a pedir nunca.
        let since = lastSynced.map { max($0.addingTimeInterval(-48 * 3600), oldest) } ?? oldest
        let from: Date
        switch reason {
        case .backfill: from = oldest
        case .nightly: from = min(start.addingTimeInterval(-7 * 86_400), since)
        default: from = min(start.addingTimeInterval(-48 * 3600), since)
        }
        googleWarnings = []
        let skippedBefore = await google.skippedPoints
        do {
            let records = reason == .backfill
                ? try await backfillGoogle(google, from: from, to: start, utcOffset: off, progress: progress)
                : try await importGoogle(google, from: from, to: start, utcOffset: off) {
                    if let step { await nightChecked(before: night, settings: settings, reason: reason, step: step) }
                }
            let skipped = await google.skippedPoints - skippedBefore
            if skipped > 0 { googleWarnings.append("\(skipped) puntos ilegibles descartados") }
            try db.setSynced("google", until: start)
            try db.updateConnection {
                $0.googleStatus = .active
                $0.lastSuccessSyncAt = self.now()
                $0.lastError = nil
                if reason == .backfill { $0.backfillCompleted = true }
            }
            try? db.log(SyncLogEntry(startedAt: start, finishedAt: now(), source: "google_health", kind: reason.rawValue, status: "ok", records: records,
                                     error: googleWarnings.isEmpty ? nil : googleWarnings.joined(separator: "; ")))
            return SourceResult(ok: true, records: records, error: nil, skipped: false)
        } catch let e as HealthAPIError where !Task.isCancelled {
            try? db.updateConnection {
                if e == .reauthorizationRequired { $0.googleStatus = .needsReauth }
                $0.lastError = e.errorDescription
            }
            try? db.log(SyncLogEntry(startedAt: start, finishedAt: now(), source: "google_health", kind: reason.rawValue, status: "error",
                                     records: 0, error: e.errorDescription))
            return SourceResult(ok: false, records: 0, error: e.errorDescription, skipped: false)
        } catch {
            // Si la ha cortado iOS (o el borrado de los datos), no hay nada roto que contar: la próxima sigue donde se quedó.
            let cut = Task.isCancelled || error is CancellationError
            let message = cut ? Self.cutMessage : String(describing: error)
            if !cut { try? db.updateConnection { $0.lastError = message } }
            try? db.log(SyncLogEntry(startedAt: start, finishedAt: now(), source: "google_health", kind: reason.rawValue, status: "error",
                                     records: 0, error: message))
            return SourceResult(ok: false, records: 0, error: message, skipped: false, cut: cut)
        }
    }

    /// Sincronización normal: primero la noche y los minutos (pulso y pasos), que es lo que esperas al abrir la app (diez peticiones);
    /// entonces se llama a `nightReady`, y después llega el resto (unas veinte). Sin los pasos, andar parecería estrés. Si Google contesta
    /// mal a algo de la noche, lo demás se trae igual y el error se cuenta al final.
    func importGoogle(_ g: GoogleHealthClient, from: Date, to: Date, utcOffset off: Int, nightReady: () async -> Void) async throws -> Int {
        var night = NightImport()
        var failure: HealthAPIError?
        do { night = try await importGoogleNight(g, from: from, to: to, utcOffset: off) } catch let e as HealthAPIError where e.isAboutOneRequest {
            failure = e
        }
        var records = try await night.records + importGoogleMinutes(g, from: from, to: to)
        await nightReady()
        records += try await importGoogleDay(g, from: from, to: to, utcOffset: off, night: night)
        if let failure { throw failure }
        return records
    }

    /// Primera importación por fases (doc. 10 §5): 1) noches, vitales, entrenamientos y totales de todo el periodo (pocas
    /// peticiones: el sueño y la recuperación aparecen en segundos); 2) FC y pasos por minuto de los últimos 14 días (carga y
    /// estrés de hoy); 3) el resto de minutos, de lo más reciente a lo más antiguo. Tras cada fase se recalcula.
    func backfillGoogle(_ g: GoogleHealthClient, from: Date, to: Date, utcOffset off: Int,
                        progress: ImportProgressHandler?) async throws -> Int {
        let fortnight: TimeInterval = 14 * 86_400
        var records = try await importGoogleDaily(g, from: from, to: to, utcOffset: off)
        await progress?(ImportProgress(phase: "Tus noches y vitales", fraction: 0.25, output: try? recompute()))
        let recent = max(from, to.addingTimeInterval(-fortnight))
        records += try await importGoogleMinutes(g, from: recent, to: to)
        await progress?(ImportProgress(phase: "Tus últimos 14 días", fraction: 0.4, output: try? recompute()))
        let older = recent.timeIntervalSince(from)
        var end = recent
        while end > from {
            let start = max(from, end.addingTimeInterval(-fortnight))
            records += try await importGoogleMinutes(g, from: start, to: end)
            end = start
            let done = older > 0 ? recent.timeIntervalSince(end) / older : 1
            await progress?(ImportProgress(phase: "El resto de tu historial", fraction: 0.4 + 0.6 * done,
                                           output: end <= from ? try? recompute() : nil))
        }
        return records
    }

    /// Totales diarios que se piden además de pasos, distancia y calorías.
    static let extraDailyTypes: [HealthDataType] = [.activeMinutes, .activeZoneMinutes, .timeInHeartRateZone, .caloriesInHeartRateZone,
                                                    .sedentaryPeriod, .activityLevel, .activeEnergyBurned, .floors, .altitude, .heartRate]

    /// FC, pasos y distancia por minuto.
    func importGoogleMinutes(_ g: GoogleHealthClient, from: Date, to: Date) async throws -> Int {
        let hr = GoogleMapping.hrMinutes(try await g.rollUp(.heartRate, from: from, to: to))
        try db.upsertHRMinutes(hr)
        let steps = try await g.rollUp(.steps, from: from, to: to)
        let dist = try await g.rollUp(.distance, from: from, to: to)
        let mins = GoogleMapping.activityMinutes(steps: steps, distance: dist)
        try db.upsertActivityMinutes(mins)
        return hr.count + mins.count
    }

    /// Dispositivo, sueño, entrenamientos, vitales diarios, VO₂ máx. y totales del día.
    func importGoogleDaily(_ g: GoogleHealthClient, from: Date, to: Date, utcOffset off: Int, devices readDevices: Bool = true) async throws -> Int {
        let night = try await importGoogleNight(g, from: from, to: to, utcOffset: off, devices: readDevices)
        return try await night.records + importGoogleDay(g, from: from, to: to, utcOffset: off, night: night)
    }

    /// Lo que se ha leído con la noche y hace falta también para los datos ampliados del día.
    struct NightImport {
        var records = 0
        var hrv: [APIDataPoint] = [], spo2: [APIDataPoint] = [], temp: [APIDataPoint] = []
    }

    /// Los datos diarios se piden con margen: la fecha es la del día en que te despiertas.
    private static func dailyRange(from: Date, to: Date) -> (from: Date, to: Date) {
        (from.addingTimeInterval(-3 * 86_400), to.addingTimeInterval(86_400))
    }

    private func daily(_ g: GoogleHealthClient, _ t: HealthDataType, from: Date, to: Date, utcOffset off: Int) async throws -> [APIDataPoint] {
        let r = Self.dailyRange(from: from, to: to)
        return try await g.list(t, filter: HealthFilter.make(t, from: r.from, to: r.to, utcOffsetSeconds: off))
    }

    /// Datos secundarios (SpO₂, temperatura y VO₂ máx.): si fallan, se sigue sin ellos y queda anotado en el registro.
    private func secondary(_ g: GoogleHealthClient, _ t: HealthDataType, from: Date, to: Date, utcOffset off: Int) async -> [APIDataPoint] {
        do { return try await daily(g, t, from: from, to: to, utcOffset: off) } catch {
            googleWarnings.append("\(t.rawValue): \(String(describing: error).prefix(160))")
            return []
        }
    }

    /// Lo que hace falta para tu recuperación: cuándo envió datos la pulsera, el sueño y los vitales de la noche.
    func importGoogleNight(_ g: GoogleHealthClient, from: Date, to: Date, utcOffset off: Int, devices readDevices: Bool = true) async throws -> NightImport {
        if readDevices {
            // Si falla solo esto, se sigue. Sin conexión no: lo demás tampoco llegaría, y se tardaría el triple en decirlo.
            let devices: [PairedDevice]?
            do { devices = try await g.pairedDevices() } catch let e as HealthAPIError where e.isNetwork { throw e } catch { devices = nil }
            if let devices {
                let tracker = devices.first { $0.deviceType == "TRACKER" } ?? devices.first
                try db.updateConnection {
                    $0.deviceLastSyncAt = GoogleTime.date(tracker?.lastSyncTime) ?? $0.deviceLastSyncAt
                    $0.deviceBattery = tracker?.batteryLevel ?? $0.deviceBattery
                    $0.deviceName = tracker?.deviceVersion ?? $0.deviceName
                }
            }
            // Lo siguiente que se pregunta es el sueño. (El historial, que pide noches antiguas, no pasa por aquí.)
            nightAsked = true
        }

        let sleepFilter = HealthFilter.make(.sleep, from: from, to: to.addingTimeInterval(3600), utcOffsetSeconds: off)
        let sleepPoints: [APIDataPoint]
        do { sleepPoints = try await g.reconcile(.sleep, filter: sleepFilter) } catch let e as HealthAPIError where e.isNetwork { throw e } catch {
            sleepPoints = try await g.list(.sleep, filter: sleepFilter)
        }
        let sleeps = GoogleMapping.sleepSessions(sleepPoints)
        try db.upsertSleepSessions(sleeps, now: now())

        var night = NightImport()
        night.hrv = try await daily(g, .dailyHeartRateVariability, from: from, to: to, utcOffset: off)
        let rhr = try await daily(g, .dailyRestingHeartRate, from: from, to: to, utcOffset: off)
        let rr = try await daily(g, .dailyRespiratoryRate, from: from, to: to, utcOffset: off)
        night.spo2 = await secondary(g, .dailyOxygenSaturation, from: from, to: to, utcOffset: off)
        night.temp = await secondary(g, .dailySleepTemperatureDerivations, from: from, to: to, utcOffset: off)
        try Task.checkCancellation()
        let vit = GoogleMapping.vitals(hrv: night.hrv, rhr: rhr, spo2: night.spo2, rr: rr, temp: night.temp)
        try db.mergeVitals(vit)
        night.records = sleeps.count + vit.count
        return night
    }

    /// El resto de lo que se guarda por día: entrenamientos, VO₂ máx., totales y datos ampliados.
    private func importGoogleDay(_ g: GoogleHealthClient, from: Date, to: Date, utcOffset off: Int, night: NightImport) async throws -> Int {
        let exercisePoints = try await g.list(.exercise, filter: HealthFilter.make(.exercise, from: from, to: to, utcOffsetSeconds: off))
        let exercises = GoogleMapping.activities(exercisePoints)
        try db.upsertActivities(exercises)
        try db.saveActivityDetails(GoogleMapping.activityDetails(exercisePoints))
        // FC segundo a segundo: de todas las carreras que aún no la tienen (análisis de carreras) y de los últimos entrenos.
        var hrTargets = exercises.filter { $0.kind.isRun && $0.durationMinutes >= 5 }
        for e in exercises.suffix(8) where e.durationMinutes >= 10 && !hrTargets.contains(where: { $0.id == e.id }) { hrTargets.append(e) }
        var fetched = 0
        for e in hrTargets.reversed() where fetched < 60 {
            let have = (try? db.hrSampleCount(source: .googleHealth, from: e.start, to: e.end)) ?? 0
            if have >= max(1, Int(e.durationMinutes / 2)) { continue }
            fetched += 1
            let pts = try? await g.list(.heartRate, filter: HealthFilter.make(.heartRate, from: e.start, to: e.end, utcOffsetSeconds: off),
                                        pageSize: 10_000, maxPages: 3)
            try db.upsertHRSamples(GoogleMapping.hrSamples(pts ?? []), activityID: e.id)
        }
        try db.upsertVO2(GoogleMapping.vo2(await secondary(g, .dailyVo2Max, from: from, to: to, utcOffset: off)))

        let (dFrom, dTo) = Self.dailyRange(from: from, to: to)
        let a = LocalDate(dFrom, utcOffsetSeconds: off), b = LocalDate(dTo, utcOffsetSeconds: off)
        let range = ((a.year, a.month, a.day), (b.year, b.month, b.day))
        // Totales del día (pasos, distancia, calorías): si fallan, la importación sigue con los minutos y queda anotado.
        do {
            let totals = GoogleMapping.dailyTotals(steps: try await g.dailyRollUp(.steps, from: range.0, to: range.1),
                                                   distance: try await g.dailyRollUp(.distance, from: range.0, to: range.1),
                                                   calories: try await g.dailyRollUp(.totalCalories, from: range.0, to: range.1))
            try db.upsertDailyTotals(totals, source: .googleHealth)
        } catch {
            googleWarnings.append("totales diarios: \(String(describing: error).prefix(160))")
        }

        // Datos ampliados de la pulsera: nada de esto entra en las puntuaciones, así que cada tipo que falle se anota y se sigue.
        var rollups: [RollupDataPoint] = []
        for t in Self.extraDailyTypes {
            do { rollups += try await g.dailyRollUp(t, from: range.0, to: range.1) } catch {
                googleWarnings.append("\(t.rawValue): \(String(describing: error).prefix(160))")
            }
        }
        func samples(_ t: HealthDataType, from a: Date) async -> [APIDataPoint] {
            do { return try await g.list(t, filter: HealthFilter.make(t, from: a, to: dTo, utcOffsetSeconds: off), maxPages: 20) } catch {
                googleWarnings.append("\(t.rawValue): \(String(describing: error).prefix(160))")
                return []
            }
        }
        // Las curvas de la noche (VFC y SpO₂ muestra a muestra) solo de las dos últimas semanas: son muchas muestras.
        let recent = to > now().addingTimeInterval(-3 * 86_400)
        let curvesFrom = max(dFrom, to.addingTimeInterval(-14 * 86_400))
        let extras = GoogleMapping.dayExtras(hrv: night.hrv, spo2: night.spo2, temp: night.temp,
                                             respSummary: await samples(.respiratoryRateSleepSummary, from: dFrom),
                                             hrvSamples: recent ? await samples(.heartRateVariability, from: curvesFrom) : [],
                                             spo2Samples: recent ? await samples(.oxygenSaturation, from: curvesFrom) : [],
                                             zones: await secondary(g, .dailyHeartRateZones, from: from, to: to, utcOffset: off), rollups: rollups)
        // Los datos secundarios no lanzan errores: si se ha cortado a medias, esto no puede darse por traído.
        try Task.checkCancellation()
        try db.mergeDayExtras(extras)
        return exercises.count
    }

    // MARK: Conexión

    /// Devuelve si hay que traerlo todo desde el principio. Si solo había caducado el permiso, es la misma cuenta y no concede nada que antes
    /// faltara, no: lo que ya se trajo sigue valiendo y una sincronización normal pide lo que falta desde la última.
    @discardableResult
    public func connectGoogle(code: String, pkce: PKCE) async throws -> Bool {
        guard let google else { throw HealthAPIError.notConfigured }
        let before = try db.connection()
        let sinceLast = try db.syncedUntil("google").map { now().timeIntervalSince($0) } ?? .infinity
        let tokens = try await google.exchange(code: code, pkce: pkce)
        // Una que hubiera empezado sin permiso acabaría diciendo que hay que volver a conectar.
        await stop()
        let identity = try? await google.identity()
        let settings = try? await google.settings()
        let sameAccount = before.healthUserId != nil && before.healthUserId == identity?.healthUserId
        let nothingNew = Set(tokens.grantedScopes).isSubset(of: before.grantedScopes)
        let goesOn = sameAccount && nothingNew && before.backfillCompleted && sinceLast < Self.normalSyncReach
        try db.updateConnection {
            $0.googleStatus = .active
            if !goesOn {
                $0.connectedAt = self.now()
                $0.backfillCompleted = false
            }
            $0.grantedScopes = tokens.grantedScopes
            $0.healthUserId = identity?.healthUserId
            $0.timeZone = settings?.timeZone
            $0.lastError = nil
        }
        // La próxima pregunta a Google aunque la anterior, sin permiso, sea de hace un momento.
        lastGoogleRun = nil
        try db.recordPrivacyEvent("vinculación Google Health")
        return !goesOn
    }

    /// Hasta dónde llega hacia atrás una sincronización normal (90 días), con margen.
    private static let normalSyncReach: TimeInterval = 80 * 86_400

    public func disconnectGoogle() async {
        // Lo que esté en marcha no puede seguir pidiendo, ni darla otra vez por conectada al terminar. Y revocar el permiso puede tardar: antes
        // queda dicho que está desconectada, para que nadie pida volver a conectar.
        isLeavingGoogle = true
        defer { isLeavingGoogle = false }
        await stop()
        await stopHistory()
        try? db.updateConnection {
            $0.googleStatus = .disconnected
            $0.healthUserId = nil
            $0.grantedScopes = []
            $0.lastError = nil
        }
        await google?.disconnect()
        try? db.recordPrivacyEvent("desvinculación Google Health")
    }
}
