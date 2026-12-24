import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import HealthAPI
@testable import Insights
@testable import MetricsKit
@testable import Store
@testable import SyncKit

final class CannedTransport: HTTPTransport, @unchecked Sendable {
    let responses: [String: String]
    init(_ r: [String: String]) { responses = r }
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path
        let key = responses.keys.sorted { $0.count > $1.count }.first { path.hasSuffix($0) }
        let body = key.map { responses[$0]! } ?? "{}"
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

struct FakeWatch: AppleHealthProvider {
    let imp: AppleHealthImport
    var isAvailable: Bool { true }
    func requestAuthorization() async throws {}
    func importChanges(anchors: AnchorStore, backfillDays: Int) async throws -> AppleHealthImport { imp }
}

/// Un reloj que tarda: avisa de que ha empezado y se queda esperando. Si `listens`, al cortarlo no devuelve nada; si no, lo que tenía.
struct SlowWatch: AppleHealthProvider {
    let imp: AppleHealthImport
    let started: AsyncStream<Void>.Continuation
    let listens: Bool
    var isAvailable: Bool { true }
    func requestAuthorization() async throws {}
    func importChanges(anchors: AnchorStore, backfillDays: Int) async throws -> AppleHealthImport {
        started.yield()
        do { try await Task.sleep(for: .seconds(20)) } catch { if listens { throw error } }
        return imp
    }
}

@Suite struct FirstLaunchTests {
    @Test func emptyDatabaseRecomputesAndSyncsWithoutSources() async throws {
        let db = try AppDatabase.inMemory()
        let engine = SyncEngine(db: db, google: nil, apple: nil)
        let out = try await engine.recompute()
        #expect(out.cycles.isEmpty || out.current != nil)
        let report = await engine.sync(.open)
        #expect(report.google.skipped && report.apple.skipped)
        #expect(report.notifications.isEmpty)
    }

    /// Un iPhone nuevo con la copia de iCloud: están los datos, pero no el permiso de Google. Se dice, en vez de esperar una noche que no llega.
    @Test func aRestoredCopyAsksToConnectGoogleAgain() async throws {
        let db = try AppDatabase.inMemory()
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), tokens: InMemoryTokenStore(nil))
        let engine = SyncEngine(db: db, google: google, apple: nil)
        _ = await engine.sync(.open)
        #expect(try db.connection().googleStatus == .disconnected)
        try db.updateConnection { $0.googleStatus = .active }
        _ = await engine.sync(.nightly)
        #expect(try db.connection().googleStatus == .needsReauth)
    }
}

@Suite struct MappingTests {
    @Test func skipsHealthKitPlatformAndMapsSleep() throws {
        let json = """
        {"dataPoints":[
         {"name":"a","dataSource":{"platform":"HEALTH_KIT"},"exercise":{"exerciseType":"RUNNING","interval":{"startTime":"2026-09-28T16:00:00Z","endTime":"2026-09-28T16:45:00Z"}}},
         {"name":"b","dataSource":{"platform":"FITBIT"},"exercise":{"exerciseType":"RUNNING","displayName":"Correr","interval":{"startTime":"2026-09-28T16:02:00Z","endTime":"2026-09-28T16:44:00Z","startUtcOffset":"7200s"},
           "metricsSummary":{"distanceMillimeters":8100000,"averageHeartRateBeatsPerMinute":"151","steps":"6900"}}},
         {"name":"s","sleep":{"interval":{"startTime":"2026-09-27T21:10:00Z","endTime":"2026-09-28T05:00:00Z","startUtcOffset":"7200s"},"metadata":{"mainSleep":true},
           "stages":[{"type":"LIGHT","startTime":"2026-09-27T21:10:00Z","endTime":"2026-09-27T23:00:00Z"},{"type":"RESTLESS","startTime":"2026-09-27T23:00:00Z","endTime":"2026-09-27T23:05:00Z"}]}}
        ]}
        """
        let r = try JSONDecoder().decode(ListDataPointsResponse.self, from: Data(json.utf8))
        let acts = GoogleMapping.activities(r.dataPoints!)
        #expect(acts.count == 1)
        #expect(acts[0].kind == .running && acts[0].distanceM == 8100 && acts[0].avgHR == 151 && acts[0].utcOffsetSeconds == 7200)
        let sleeps = GoogleMapping.sleepSessions(r.dataPoints!)
        #expect(sleeps.count == 1 && sleeps[0].isMainFromSource == true)
        #expect(sleeps[0].stages.last?.stage == .wake)
    }

    /// Parciales, vueltas, pausas, dinámica de carrera, zonas y VO₂ máx. de una carrera de la Fitbit (doc. 18).
    @Test func fitbitRunDetails() throws {
        let json = """
        {"dataPoints":[{"name":"users/me/dataTypes/exercise/dataPoints/r1","dataSource":{"platform":"FITBIT"},
         "exercise":{"exerciseType":"RUNNING","displayName":"Carrera","activeDuration":"1500s",
          "interval":{"startTime":"2026-09-28T07:00:00Z","endTime":"2026-09-28T07:26:00Z","startUtcOffset":"7200s"},
          "metricsSummary":{"distanceMillimeters":5000000,"runVo2Max":51.2,"activeZoneMinutes":"31",
           "heartRateZoneDurations":{"moderateTime":"600s","vigorousTime":"840s","peakTime":"60s"},
           "mobilityMetrics":{"avgCadenceStepsPerMinute":172.5,"avgVerticalOscillationMillimeters":"84",
            "avgGroundContactTimeDuration":"0.245s","avgStrideLengthMillimeters":"1160","avgVerticalRatio":7.2}},
          "splits":[{"startTime":"2026-09-28T07:00:00Z","endTime":"2026-09-28T07:05:10Z","activeDuration":"310s","splitType":"DISTANCE",
                     "metricsSummary":{"distanceMillimeters":1000000,"averageHeartRateBeatsPerMinute":"148",
                                       "mobilityMetrics":{"avgCadenceStepsPerMinute":170}}}],
          "splitSummaries":[{"startTime":"2026-09-28T07:00:00Z","endTime":"2026-09-28T07:13:00Z","splitType":"MANUAL",
                             "metricsSummary":{"distanceMillimeters":2500000}}],
          "exerciseEvents":[{"eventTime":"2026-09-28T07:00:00Z","exerciseEventType":"START"},
                            {"eventTime":"2026-09-28T07:10:00Z","exerciseEventType":"AUTO_PAUSE"},
                            {"eventTime":"2026-09-28T07:11:40Z","exerciseEventType":"AUTO_RESUME"},
                            {"eventTime":"2026-09-28T07:26:00Z","exerciseEventType":"STOP"}]}}]}
        """
        let r = try JSONDecoder().decode(ListDataPointsResponse.self, from: Data(json.utf8))
        let d = try #require(GoogleMapping.activityDetails(r.dataPoints!).first)
        #expect(d.activityID == "google_health:users/me/dataTypes/exercise/dataPoints/r1")
        #expect(d.splits.count == 1 && d.splits[0].distanceM == 1000 && d.splits[0].avgHR == 148 && d.splits[0].avgCadence == 170)
        #expect(d.laps.count == 1 && d.laps[0].kind == "manual" && d.laps[0].distanceM == 2500)
        #expect(d.events.count == 1 && d.events[0].automatic && d.events[0].end.timeIntervalSince(d.events[0].start) == 100)
        #expect(d.activeSeconds == 1500 && d.activeZoneMinutes == 31 && d.vo2max == 51.2)
        #expect(d.zoneSeconds?["vigorous"] == 840 && d.zoneSeconds?["light"] == nil)
        #expect(d.mobility?.avgCadenceSpm == 172.5 && d.mobility?.avgStrideM == 1.16 && d.mobility?.avgVerticalOscillationCm == 8.4)
        #expect(d.mobility?.avgGroundContactMs == 245 && d.verticalRatioPct == 7.2)
    }

    @Test func vitalsPreferFitbit() throws {
        let json = """
        {"dataPoints":[
         {"dataSource":{"platform":"FITBIT"},"dailyRestingHeartRate":{"date":{"year":2026,"month":9,"day":28},"beatsPerMinute":"52"}},
         {"dataSource":{"platform":"GOOGLE_WEB_API"},"dailyRestingHeartRate":{"date":{"year":2026,"month":9,"day":28},"beatsPerMinute":"60"}}
        ]}
        """
        let r = try JSONDecoder().decode(ListDataPointsResponse.self, from: Data(json.utf8))
        let v = GoogleMapping.vitals(hrv: [], rhr: r.dataPoints!, spo2: [], rr: [], temp: [])
        #expect(v.first?.restingHR == 52)
    }
}

@Suite struct SyncEngineTests {
    let now = Date(timeIntervalSince1970: 1_790_000_000)

    @Test func syncsBothSourcesAndPlansRunNotification() async throws {
        let db = try AppDatabase.inMemory()
        var s = AppSettings()
        s.healthKitEnabled = true
        s.quietHoursStart = 0
        s.quietHoursEnd = 0
        try db.saveSettings(s)
        let synthetic = SyntheticData.generate(days: 20, endingAt: now, utcOffsetSeconds: 7200)
        // La Fitbit ya está en la BD; el Watch llega por Salud con una carrera nueva.
        try db.saveProfile(synthetic.profile)
        try db.upsertSleepSessions(synthetic.sleepSessions)
        try db.mergeVitals(synthetic.vitals)
        try db.upsertHRMinutes(synthetic.hrFitbit)
        try db.upsertActivityMinutes(synthetic.fitbitMinutes)
        try db.upsertActivities(synthetic.activities.filter { $0.source == .googleHealth })
        let watch = synthetic.activities.filter { $0.source == .appleHealth }
        let fake = FakeWatch(imp: AppleHealthImport(workouts: watch, heartRateMinutes: synthetic.hrWatch, anchors: ["workouts": Data([1])]))
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"),
                                        transport: CannedTransport(["pairedDevices": #"{"pairedDevices":[{"deviceType":"TRACKER","deviceVersion":"Fitbit Air","lastSyncTime":"2026-09-21T13:00:00Z","batteryLevel":80}]}"#]),
                                        tokens: tokens, sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: fake, now: { now }, utcOffset: { 7200 })
        let report = await engine.sync(.open)
        #expect(report.apple.ok && !report.apple.skipped)
        #expect(report.google.ok && !report.google.skipped)
        #expect(report.newWatchWorkoutIDs.count == watch.count)
        #expect(report.output?.fusedActivities.contains { $0.sources == [.appleHealth, .googleHealth] } == true)
        #expect(report.notifications.contains { $0.id == "NOT-12" })
        #expect(report.snapshot != nil)
        #expect(try db.anchor(for: "workouts") == Data([1]))
        #expect(try db.connection().deviceName == "Fitbit Air")
        // Segunda sincronización: nada nuevo que avisar.
        let again = await engine.sync(.pull)
        #expect(!again.notifications.contains { $0.id == "NOT-12" })
    }

    /// «Borrar todos los datos» con una sincronización en marcha: después de pararla ya nada escribe, haga caso o no quien lee Salud.
    @Test(arguments: [true, false]) func nothingIsWrittenAfterStopping(listens: Bool) async throws {
        let db = try AppDatabase.inMemory()
        var s = AppSettings()
        s.healthKitEnabled = true
        try db.saveSettings(s)
        let watch = SyntheticData.generate(days: 5, endingAt: now, utcOffsetSeconds: 7200).activities.filter { $0.source == .appleHealth }
        #expect(!watch.isEmpty)
        let (started, signal) = AsyncStream<Void>.makeStream()
        let slow = SlowWatch(imp: AppleHealthImport(workouts: watch), started: signal, listens: listens)
        let engine = SyncEngine(db: db, google: nil, apple: slow, now: { now }, utcOffset: { 7200 })
        let running = Task { await engine.sync(.open) }
        for await _ in started { break }
        await engine.close()
        #expect(try db.metricsInput(now: now, utcOffsetSeconds: 7200).activities.isEmpty == listens)
        // Hasta que se termina de borrar no empieza nada, ni un cálculo que estuviera esperando turno.
        let refused = await engine.sync(.open)
        #expect(refused.apple.cut && refused.google.cut && refused.output == nil)
        await #expect(throws: CancellationError.self) { try await engine.recompute() }
        try db.wipeAll()
        await engine.reopen()
        let report = await running.value
        #expect(report.apple.ok != listens && report.apple.cut == listens)
        #expect(try db.metricsInput(now: now, utcOffsetSeconds: 7200).activities.isEmpty)
        // Y el motor sigue sirviendo.
        #expect(await engine.sync(.open).apple.skipped)
    }

    @Test func notificationLimits() {
        var settings = AppSettings()
        settings.quietHoursStart = 22 * 60 + 30
        settings.quietHoursEnd = 7 * 60
        let many = (0..<5).map { PlannedNotification(id: "NOT-12", key: "k\($0)", title: "t", body: "b") }
        let noon = Date(timeIntervalSince1970: TimeInterval(1_790_000_000 - (1_790_000_000 % 86_400) + 12 * 3600))
        #expect(NotificationPlanner.limit(many, sent: [:], now: noon, settings: settings, utcOffsetSeconds: 0).count == 3)
        let night = noon.addingTimeInterval(11 * 3600) // 23:00
        #expect(NotificationPlanner.limit(many, sent: [:], now: night, settings: settings, utcOffsetSeconds: 0).isEmpty)
        let critical = [PlannedNotification(id: "NOT-07", key: "x", title: "t", body: "b", critical: true)]
        #expect(NotificationPlanner.limit(critical, sent: [:], now: night, settings: settings, utcOffsetSeconds: 0).count == 1)
    }
}

/// Reloj que se mueve a mano.
final class ManualClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date: Date
    init(_ date: Date) { self.date = date }
    var now: Date { lock.withLock { date } }
    func advance(_ seconds: TimeInterval) { lock.withLock { date += seconds } }
}

@Suite struct MorningSyncTests {
    /// Las 08:10 (UTC+2) y la noche sin llegar: ni cifras de ayer ni avisos, y Google se vuelve a mirar antes de un minuto.
    @Test func waitsForTheNightAndLooksAgainSoon() async throws {
        let clock = ManualClock(ISO8601DateFormatter().date(from: "2026-09-29T06:10:00Z")!)
        let today = LocalDate(year: 2026, month: 9, day: 29)
        let db = try AppDatabase.inMemory()
        var s = AppSettings()
        s.quietHoursStart = 0
        s.quietHoursEnd = 0
        try db.saveSettings(s)
        let synthetic = SyntheticData.generate(days: 30, endingAt: clock.now, utcOffsetSeconds: 7200)
        let night = synthetic.sleepSessions.filter { $0.wakeDate == today }
        #expect(night.count == 1)
        try db.saveProfile(synthetic.profile)
        try db.upsertSleepSessions(synthetic.sleepSessions.filter { $0.wakeDate != today })
        try db.mergeVitals(synthetic.vitals.filter { $0.date != today })
        try db.upsertHRMinutes(synthetic.hrFitbit.filter { $0.minute < Int(clock.now.timeIntervalSince1970) - 8 * 3600 })
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: CannedTransport([:]),
                                        tokens: tokens, sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: nil, now: { clock.now }, utcOffset: { 7200 })

        let first = await engine.sync(.open)
        #expect(!first.google.skipped && first.output?.current?.missingNight == .all)
        let snapshot = try #require(first.snapshot)
        #expect(snapshot.date == "2026-09-29" && snapshot.recovery == nil && snapshot.sleepPerformance == nil && snapshot.strain == nil)
        #expect(snapshot.bedtime == nil && snapshot.recommendation.hasPrefix("Aún no ha llegado tu noche"))
        #expect(!first.notifications.contains { $0.id == "NOT-01" })
        clock.advance(5)
        #expect(await engine.sync(.open).google.skipped)
        #expect(await engine.sync(.pull).google.skipped)
        clock.advance(7)
        #expect(await engine.sync(.open).google.skipped == false)

        // Llega la noche: cifras, aviso, y Google otra vez como mucho una vez por minuto, salvo que lo pidas tú.
        try db.upsertSleepSessions(night)
        try db.mergeVitals(synthetic.vitals.filter { $0.date == today })
        try db.upsertHRMinutes(synthetic.hrFitbit)
        clock.advance(20)
        let arrived = await engine.sync(.open)
        #expect(arrived.snapshot?.recovery != nil && arrived.snapshot?.strain != nil && arrived.snapshot?.bedtime != nil)
        #expect(arrived.notifications.contains { $0.id == "NOT-01" })
        // El widget usa el objetivo del planificador, como el resto de la app.
        s.plannerGoal = 2
        try db.saveSettings(s)
        let out = try #require(arrived.output)
        let minimum = try #require(out.bedtimePlan(profile: synthetic.profile, goal: .minimum, now: clock.now))
        let updated = await engine.makeSnapshot(out)
        #expect(updated?.bedtime == Format.clock(minutes: minimum.minutes) && updated?.bedtime != arrived.snapshot?.bedtime)
        #expect(updated?.recommendation.contains("Acuéstate a las \(Format.clock(minutes: minimum.minutes)).") == true)
        clock.advance(20)
        #expect(await engine.sync(.open).google.skipped)
        #expect(await engine.sync(.pull).google.skipped == false)
        clock.advance(61)
        #expect(await engine.sync(.open).google.skipped == false)
    }

    /// Treinta días con la última noche a medias: te has desvelado a las 05:13 y son las 05:53.
    private func halfANight(_ clock: ManualClock) throws -> AppDatabase {
        let db = try AppDatabase.inMemory()
        let synthetic = SyntheticData.generate(days: 30, endingAt: clock.now.addingTimeInterval(3 * 3600), utcOffsetSeconds: 7200)
        #expect(synthetic.profile.usualWakeMinutes == 7 * 60)
        try db.saveProfile(synthetic.profile)
        let awake = clock.now.addingTimeInterval(-40 * 60)
        var nights = synthetic.sleepSessions
        let last = try #require(nights.indices.last)
        nights[last].end = awake
        nights[last].stages.removeAll { $0.end > awake }
        #expect(nights[last].wakeDate == LocalDate(year: 2026, month: 9, day: 29) && nights[last].minutesAsleep > 180)
        try db.upsertSleepSessions(nights)
        try db.mergeVitals(synthetic.vitals)
        try db.upsertHRMinutes(synthetic.hrFitbit.filter { $0.minute < Int(awake.timeIntervalSince1970) })
        return db
    }

    /// Con la app cerrada, «Recuperación lista» espera a que te levantes: la pulsera puede haber enviado media noche.
    @Test(arguments: [SyncReason.background, .nightly, .healthKitDelivery])
    func halfANightIsNotAnnouncedWhileYouSleep(_ reason: SyncReason) async throws {
        let clock = ManualClock(ISO8601DateFormatter().date(from: "2026-09-29T03:53:00Z")!)
        let db = try halfANight(clock)
        let engine = SyncEngine(db: db, google: nil, apple: nil, now: { clock.now }, utcOffset: { 7200 })
        let early = await engine.sync(reason)
        #expect(early.output?.current?.recovery.score != nil && early.snapshot?.recovery != nil)
        #expect(!early.notifications.contains { NotificationPlanner.aboutTheNight.contains($0.id) })
        // Desde media hora antes de tu hora sí, y una sola vez.
        clock.advance(40 * 60)
        #expect(await engine.sync(reason).notifications.contains { $0.id == "NOT-01" })
        clock.advance(40 * 60)
        #expect(await !engine.sync(reason).notifications.contains { $0.id == "NOT-01" })
    }

    /// Si la abres antes de tu hora, es que te has levantado.
    @Test func openingTheAppEarlyAnnouncesTheNight() async throws {
        let clock = ManualClock(ISO8601DateFormatter().date(from: "2026-09-29T03:53:00Z")!)
        let engine = SyncEngine(db: try halfANight(clock), google: nil, apple: nil, now: { clock.now }, utcOffset: { 7200 })
        #expect(await engine.sync(.open).notifications.contains { $0.id == "NOT-01" })
    }

    /// Pasada la una ya no se espera, pero al volver de Google Health se mira igual de pronto.
    @Test func afterOneItStillLooksAgainSoon() async throws {
        let clock = ManualClock(ISO8601DateFormatter().date(from: "2026-09-29T11:35:00Z")!)   // las 13:35
        let today = LocalDate(year: 2026, month: 9, day: 29)
        let db = try AppDatabase.inMemory()
        let synthetic = SyntheticData.generate(days: 10, endingAt: clock.now, utcOffsetSeconds: 7200)
        try db.upsertSleepSessions(synthetic.sleepSessions.filter { $0.wakeDate != today })
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: CannedTransport([:]),
                                        tokens: tokens, sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: nil, now: { clock.now }, utcOffset: { 7200 })
        let first = await engine.sync(.open)
        #expect(first.output?.current?.missingNight == .all && first.output?.current?.isWaitingForNight(now: clock.now) == false)
        clock.advance(40)
        #expect(await engine.sync(.open).google.skipped == false)
    }
}

/// Google de mentira que apunta en qué orden le preguntan y puede tardar, fallar o quedarse esperando en una petición.
final class OrderedTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    let responses: [String: String]
    let statuses: [String: Int]
    /// Se llama al llegar a la petición que acaba así, que se queda esperando: todas, o solo la primera (`stopOnce`).
    let stopAt: String?
    let stopOnce: Bool
    let reached: AsyncStream<Void>.Continuation?
    private var stopped = false

    init(_ responses: [String: String], statuses: [String: Int] = [:], stopAt: String? = nil, stopOnce: Bool = false,
         reached: AsyncStream<Void>.Continuation? = nil) {
        self.responses = responses
        self.statuses = statuses
        self.stopAt = stopAt
        self.stopOnce = stopOnce
        self.reached = reached
    }

    var paths: [String] { lock.withLock { log } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let path = request.url!.path.replacingOccurrences(of: "/v4/users/me/", with: "")
        lock.withLock { log.append(path) }
        if let stopAt, path.hasSuffix(stopAt), lock.withLock({ defer { stopped = true }; return !(stopOnce && stopped) }) {
            reached?.yield()
            // Al cortarla acaba en un fallo de red, como con URLSession.
            do { try await Task.sleep(for: .seconds(20)) } catch { throw HealthAPIError.network("cancelado") }
        }
        let status = statuses.first { path.hasSuffix($0.key) }?.value ?? 200
        let body = responses.first { path.hasSuffix($0.key) }?.value ?? "{}"
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

/// Al renovar el permiso falla unas cuantas veces, luego se queda esperando hasta que la cortan y después va bien.
actor StoppedRenewalTransport: HTTPTransport {
    private var left: Int
    private var stopped = false
    let reached: AsyncStream<Void>.Continuation
    let rest: OrderedTransport

    init(failures: Int, reached: AsyncStream<Void>.Continuation, responses: [String: String]) {
        left = failures
        self.reached = reached
        rest = OrderedTransport(responses)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard request.url!.path.hasSuffix("token") else { return try await rest.send(request) }
        if left > 0 {
            left -= 1
            throw HealthAPIError.network("La conexión de red se perdió.")
        }
        if !stopped {
            stopped = true
            reached.yield()
            do { try await Task.sleep(for: .seconds(20)) } catch { throw HealthAPIError.network("cancelado") }
        }
        let body = #"{"access_token":"b","expires_in":3600}"#
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

actor StepLog {
    var items: [(step: SyncStep, requests: Int)] = []
    func add(_ s: SyncStep, _ requests: Int) { items.append((s, requests)) }
}

/// La noche es lo primero que se pide a Google y se enseña sin esperar a lo demás.
@Suite struct NightFirstTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-29T06:10:00Z")!
    let today = LocalDate(year: 2026, month: 9, day: 29)
    /// Anoche a las 23:10: se piden los dos últimos días.
    var lastSync: Date { now.addingTimeInterval(-9 * 3600) }

    static let night = """
    {"dataPoints":[{"name":"users/me/dataTypes/sleep/dataPoints/n1","dataSource":{"platform":"FITBIT"},"sleep":{"interval":{"startTime":"2026-09-28T21:10:00Z","startUtcOffset":"7200s","endTime":"2026-09-29T05:05:00Z","endUtcOffset":"7200s"},"type":"STAGES","stages":[{"startTime":"2026-09-28T21:10:00Z","endTime":"2026-09-29T02:10:00Z","type":"LIGHT"},{"startTime":"2026-09-29T02:10:00Z","endTime":"2026-09-29T03:40:00Z","type":"DEEP"},{"startTime":"2026-09-29T03:40:00Z","endTime":"2026-09-29T05:05:00Z","type":"REM"}],"metadata":{"processed":true}}}]}
    """
    static func daily(_ field: String, _ value: String) -> String {
        #"{"dataPoints":[{"dataSource":{"platform":"FITBIT"},""# + field + #"":{"date":{"year":2026,"month":9,"day":29},"# + value + "}}]}"
    }
    static let responses = [
        "dataTypes/sleep/dataPoints:reconcile": night,
        "daily-heart-rate-variability/dataPoints": daily("dailyHeartRateVariability", #""averageHeartRateVariabilityMilliseconds":52.0"#),
        "daily-resting-heart-rate/dataPoints": daily("dailyRestingHeartRate", #""beatsPerMinute":"50""#),
        "daily-respiratory-rate/dataPoints": daily("dailyRespiratoryRate", #""breathsPerMinute":14.2"#),
    ]

    /// Una mañana a las 8:10 con un mes de datos y sin la última noche.
    func engine(_ transport: HTTPTransport, apple: AppleHealthProvider? = nil, permission: Date = .distantFuture) throws -> (SyncEngine, AppDatabase) {
        let db = try AppDatabase.inMemory()
        var s = AppSettings()
        s.quietHoursStart = 0
        s.quietHoursEnd = 0
        s.healthKitEnabled = apple != nil
        try db.saveSettings(s)
        let synthetic = SyntheticData.generate(days: 30, endingAt: now, utcOffsetSeconds: 7200)
        try db.saveProfile(synthetic.profile)
        try db.upsertSleepSessions(synthetic.sleepSessions.filter { $0.wakeDate != today })
        try db.mergeVitals(synthetic.vitals.filter { $0.date < today })
        try db.upsertHRMinutes(synthetic.hrFitbit.filter { $0.minute < Int(now.timeIntervalSince1970) - 9 * 3600 })
        try db.setSynced("google", until: lastSync)
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: permission, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: transport, tokens: tokens,
                                        sleep: { _ in })
        return (SyncEngine(db: db, google: google, apple: apple, now: { now }, utcOffset: { 7200 }), db)
    }

    @Test func theNightIsShownBeforeTheRest() async throws {
        let transport = OrderedTransport(Self.responses)
        let (engine, _) = try engine(transport)
        let log = StepLog()
        let report = await engine.sync(.open, step: { await log.add($0, transport.paths.count) })
        // Dispositivo, sueño, los cinco vitales de la noche, el pulso y los pasos (sin ellos, andar parecería estrés); el resto, después.
        #expect(transport.paths.prefix(10).map { $0.replacingOccurrences(of: "dataTypes/", with: "") } == [
            "pairedDevices", "sleep/dataPoints:reconcile", "daily-heart-rate-variability/dataPoints", "daily-resting-heart-rate/dataPoints",
            "daily-respiratory-rate/dataPoints", "daily-oxygen-saturation/dataPoints", "daily-sleep-temperature-derivations/dataPoints",
            "heart-rate/dataPoints:rollUp", "steps/dataPoints:rollUp", "distance/dataPoints:rollUp"])
        let steps = await log.items
        #expect(steps.count == 1 && steps[0].requests == 10 && transport.paths.count > 25)
        let step = try #require(steps.first?.step)
        #expect(step.nightChecked && step.output?.current?.date == today && step.output?.current?.recovery.score != nil)
        #expect(step.snapshot?.recovery == step.output?.current?.recovery.score && step.notifications.contains { $0.id == "NOT-01" })
        // El aviso no se repite al terminar, y lo de antes y lo de después es lo mismo.
        #expect(!report.notifications.contains { $0.id == "NOT-01" })
        #expect(report.output?.current?.recovery.score == step.output?.current?.recovery.score)
    }

    /// Llega el sueño a media mañana y la VFC no: se espera desde que llegó, no desde que te despertaste, y volver a mirar no lo alarga.
    @Test func vitalsAreExpectedSinceTheSleepArrived() async throws {
        let clock = ManualClock(now.addingTimeInterval(3 * 3600))   // las 11:10; te despertaste a las 07:05
        let db = try AppDatabase.inMemory()
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let transport = OrderedTransport(["dataTypes/sleep/dataPoints:reconcile": Self.night])
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: transport, tokens: tokens,
                                        sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: nil, now: { clock.now }, utcOffset: { 7200 })
        let arrival = clock.now
        let first = try #require(await engine.sync(.open).output?.current)
        #expect(first.missingNight == .vitals && first.isWaitingForNight(now: clock.now))
        clock.advance(2 * 3600)
        let second = try #require(await engine.sync(.open).output?.current)
        #expect(second.sleepSession?.arrivedAt == arrival && second.isWaitingForNight(now: arrival.addingTimeInterval(2.9 * 3600)))
        #expect(!second.isWaitingForNight(now: arrival.addingTimeInterval(3 * 3600)))
    }

    /// Si la noche no está, se sabe enseguida; y no se recalcula nada hasta el final.
    @Test func withoutTheNightItSaysSoAtOnce() async throws {
        let transport = OrderedTransport([:])
        let (engine, _) = try engine(transport)
        let log = StepLog()
        let report = await engine.sync(.open, step: { await log.add($0, transport.paths.count) })
        let steps = await log.items
        #expect(steps.count == 1 && steps[0].step.nightChecked && steps[0].step.output == nil)
        #expect(report.output?.current?.missingNight == .all)
    }

    /// Google rechaza la VFC: el pulso, los pasos y lo demás se traen igual, y el error se cuenta.
    @Test func aRejectedVitalDoesNotStopTheRest() async throws {
        let transport = OrderedTransport(Self.responses, statuses: ["daily-heart-rate-variability/dataPoints": 403])
        let (engine, db) = try engine(transport)
        let report = await engine.sync(.open)
        #expect(!report.google.ok && report.google.error?.contains("403") == true && !report.google.cut)
        #expect(transport.paths.contains { $0.hasSuffix("steps/dataPoints:rollUp") } && transport.paths.contains { $0.hasSuffix("exercise/dataPoints") })
        #expect(try db.syncedUntil("google") == lastSync)
    }

    /// Al cortarla no sale ni una petición más, no se da por completa y lo que ya había llegado se queda.
    @Test func stoppingStopsAskingGoogle() async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = OrderedTransport(Self.responses, stopAt: "steps/dataPoints:rollUp", stopOnce: true, reached: signal)
        let (engine, db) = try engine(transport)
        let running = Task { await engine.sync(.open) }
        for await _ in reached { break }
        await engine.stop()
        let report = await running.value
        #expect(report.google.cut && transport.paths.last?.hasSuffix("steps/dataPoints:rollUp") == true)
        #expect(try db.syncedUntil("google") == lastSync && db.connection().lastError == nil)
        #expect(report.output?.current?.recovery.score != nil)
        #expect(try db.recentSyncLog().first { $0.source == "google_health" }?.error == "Cortada antes de terminar")
        // Una cortada no cuenta como hecha: la siguiente pregunta otra vez y trae lo que faltaba, sin esperar al minuto.
        let again = await engine.sync(.open)
        #expect(!again.google.skipped && again.google.ok)
        #expect(try db.syncedUntil("google") == now)
    }

    /// Cortarla mientras renueva el permiso tampoco es un fallo, ni aunque fuera ya el último intento.
    @Test(arguments: [0, 3]) func stoppingWhileRenewingThePermissionIsNotAFailure(failures: Int) async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = StoppedRenewalTransport(failures: failures, reached: signal, responses: Self.responses)
        let (engine, db) = try engine(transport, permission: .distantPast)
        let running = Task {
            defer { signal.finish() }   // si acaba antes de llegar ahí, que falle y no se quede esperando
            return await engine.sync(.open)
        }
        for await _ in reached { break }
        await engine.stop()
        let report = await running.value
        #expect(report.google.cut && report.google.error == "Cortada antes de terminar")
        #expect(try db.connection().lastError == nil && db.syncedUntil("google") == lastSync)
        let again = await engine.sync(.open)
        #expect(again.google.ok && !again.google.skipped && again.output?.current?.recovery.score != nil)
    }

    /// Un entreno nuevo del reloj se ve sin esperar a Google.
    @Test func aWatchWorkoutDoesNotWaitForGoogle() async throws {
        let workout = try #require(SyntheticData.generate(days: 30, endingAt: now, utcOffsetSeconds: 7200).activities
            .last { $0.source == .appleHealth })
        let (engine, _) = try engine(OrderedTransport([:]), apple: FakeWatch(imp: AppleHealthImport(workouts: [workout])))
        let log = StepLog()
        _ = await engine.sync(.open, step: { await log.add($0, 0) })
        let steps = await log.items.map(\.step)
        #expect(steps.contains { !$0.nightChecked && $0.output?.fusedActivities.contains { $0.sources.contains(.appleHealth) } == true })
        #expect(steps.contains { $0.nightChecked })
    }
}

@Suite struct PlanNotificationTests {
    /// Viernes 2 de octubre de 2026 a las 12:00 UTC (14:00 en UTC+2).
    let friday = ISO8601DateFormatter().date(from: "2026-10-02T12:00:00Z")!

    @Test func fridayReviewAndMondayReport() throws {
        let db = try AppDatabase.inMemory()
        let input = SyntheticData.generate(days: 30, endingAt: friday, utcOffsetSeconds: 7200)
        let out = MetricsEngine.run(input)
        let today = LocalDate(friday, utcOffsetSeconds: 7200)
        // Un plan creado el mismo viernes no tiene revisión esa semana.
        try db.saveWeeklyPlan(WeeklyPlan(goals: WeeklyPlan.goals(for: .fitness), template: .fitness, createdAt: friday))
        #expect(try db.weeklyPlanProgress(output: out, today: today, utcOffsetSeconds: 7200) == nil)
        try db.saveWeeklyPlan(WeeklyPlan(goals: WeeklyPlan.goals(for: .fitness), template: .fitness,
                                         createdAt: friday.addingTimeInterval(-10 * 86_400)))
        let progress = try #require(try db.weeklyPlanProgress(output: out, today: today, utcOffsetSeconds: 7200))
        #expect(progress.weekStart == LocalDate(year: 2026, month: 9, day: 28))
        #expect(progress.daysElapsed == 5)

        var settings = AppSettings()
        settings.notifications["NOT-01"] = false
        let planned = NotificationPlanner.plan(output: out, newWatchWorkoutIDs: [], connection: ConnectionState(), settings: settings,
                                               sent: [:], now: friday, utcOffsetSeconds: 7200, weeklyPlan: progress)
        let review = try #require(planned.first { $0.id == "NOT-11" })
        #expect(review.body.hasPrefix("Vas al"))
        #expect(review.key == "NOT-11:2026-09-28")
        // Ya enviado: no se repite.
        let again = NotificationPlanner.plan(output: out, newWatchWorkoutIDs: [], connection: ConnectionState(), settings: settings,
                                             sent: [review.key: friday], now: friday, utcOffsetSeconds: 7200, weeklyPlan: progress)
        #expect(!again.contains { $0.id == "NOT-11" })

        // El lunes siguiente avisa del informe semanal (NOT-05).
        let monday = friday.addingTimeInterval(3 * 86_400)
        let mondayInput = SyntheticData.generate(days: 30, endingAt: monday, utcOffsetSeconds: 7200)
        let mondayOut = MetricsEngine.run(mondayInput)
        let weekly = NotificationPlanner.plan(output: mondayOut, newWatchWorkoutIDs: [], connection: ConnectionState(), settings: settings,
                                              sent: [:], now: monday, utcOffsetSeconds: 7200)
        #expect(weekly.contains { $0.id == "NOT-05" && $0.key == "NOT-05:2026-09-28" })
        #expect(!weekly.contains { $0.id == "NOT-11" })
        // En cuanto llega la noche, antes de tener los totales de ayer, solo se avisa de ella: el porcentaje del plan saldría mal.
        settings.notifications["NOT-01"] = true
        func ids(_ out: MetricsOutput, _ now: Date, _ progress: WeeklyPlanProgress?, _ only: Set<String>?) -> [String] {
            NotificationPlanner.plan(output: out, newWatchWorkoutIDs: [], connection: ConnectionState(), settings: settings, sent: [:], now: now,
                                     utcOffsetSeconds: 7200, weeklyPlan: progress, only: only).map(\.id)
        }
        #expect(ids(out, friday, progress, nil).contains("NOT-11") && ids(mondayOut, monday, nil, nil).contains("NOT-05"))
        #expect(ids(out, friday, progress, NotificationPlanner.aboutTheNight) == ["NOT-01"])
        #expect(ids(mondayOut, monday, nil, NotificationPlanner.aboutTheNight) == ["NOT-01"])
    }

    /// «Tu informe semanal está listo» no se dice con el domingo a medias: ese lunes la tarjeta aún lo está esperando.
    @Test func theWeeklyNoticeWaitsForSunday() {
        let sunday = friday.addingTimeInterval(2 * 86_400 + 3 * 3600), monday = friday.addingTimeInterval(3 * 86_400 - 6.25 * 3600)   // 17:00 y 07:45
        func keys(_ now: Date, upload: Date?, download: Date? = nil, status: ConnectionState.Status = .active, sent: [String: Date] = [:]) -> [String] {
            var input = SyntheticData.generate(days: 30, endingAt: now, utcOffsetSeconds: 7200)
            input.sleepSessions.removeAll { $0.end > sunday }
            var connection = ConnectionState(), settings = AppSettings()
            connection.googleStatus = status
            connection.deviceLastSyncAt = upload
            connection.lastSuccessSyncAt = download ?? now
            settings.quietHoursStart = 0
            settings.quietHoursEnd = 0
            return NotificationPlanner.plan(output: MetricsEngine.run(input), newWatchWorkoutIDs: [], connection: connection, settings: settings, sent: sent,
                                            now: now, utcOffsetSeconds: 7200).map(\.key).filter { $0.hasPrefix("NOT-05") }
        }
        let key = "NOT-05:2026-09-28", tuesday = monday.addingTimeInterval(86_400)
        #expect(keys(monday, upload: sunday).isEmpty && keys(monday, upload: monday.addingTimeInterval(-300)) == [key])
        // Sin Google no hay nada que esperar; y si la pulsera no envía nada, el martes no se espera más.
        #expect(keys(monday, upload: nil, status: .disconnected) == [key] && keys(tuesday, upload: sunday) == [key])
        #expect(keys(tuesday, upload: sunday, sent: [key: monday]).isEmpty && keys(tuesday.addingTimeInterval(86_400), upload: sunday).isEmpty)
        // Con el permiso de Google caducado o la descarga a medias, el domingo sigue incompleto: se espera igual, hasta el martes.
        #expect(keys(monday, upload: sunday, download: sunday, status: .needsReauth).isEmpty)
        #expect(keys(monday, upload: monday.addingTimeInterval(-300), download: sunday).isEmpty)
        #expect(keys(tuesday, upload: sunday, download: sunday, status: .needsReauth) == [key])
        // El domingo de madrugada aún es sábado, y el lunes, domingo.
        #expect(keys(monday.addingTimeInterval(-6 * 3600), upload: monday).isEmpty)
    }

    /// El día llega hasta las 04:00: de madrugada no se repite un aviso de ayer ni se gasta el de hoy.
    @Test func noticesBelongToTheirDay() throws {
        let night = friday.addingTimeInterval(11 * 3600)   // la 01:00 del sábado
        var out = MetricsEngine.run(SyntheticData.generate(days: 30, endingAt: night, utcOffsetSeconds: 7200))
        let index = out.cycles.count - 1
        #expect(out.cycles[index].date == LocalDate(friday, utcOffsetSeconds: 7200))
        out.cycles[index].target = TargetBand(low: 0, high: 4, center: 2)
        out.cycles[index].stress.sustainedHigh = true
        var settings = AppSettings()
        settings.quietHoursStart = 0
        settings.quietHoursEnd = 0
        for id in ["NOT-03", "NOT-09"] { settings.notifications[id] = true }
        func keys(_ sent: [String: Date]) -> [String] {
            NotificationPlanner.plan(output: out, newWatchWorkoutIDs: [], connection: ConnectionState(), settings: settings, sent: sent, now: night,
                                     utcOffsetSeconds: 7200).map(\.key).filter { $0.hasPrefix("NOT-03") || $0.hasPrefix("NOT-09") }
        }
        #expect(keys([:]) == ["NOT-03:2026-10-02", "NOT-09:2026-10-02"])
        let evening = friday.addingTimeInterval(-20 * 3600)
        #expect(keys(["NOT-03:2026-10-02": evening, "NOT-09:2026-10-02": evening]).isEmpty)
    }

    @Test func noPlanNoReview() throws {
        let db = try AppDatabase.inMemory()
        let out = MetricsEngine.run(SyntheticData.generate(days: 20, endingAt: friday, utcOffsetSeconds: 7200))
        #expect(try db.weeklyPlanProgress(output: out, today: LocalDate(friday, utcOffsetSeconds: 7200), utcOffsetSeconds: 7200) == nil)
    }
}

/// Recoge los avisos de progreso de la importación.
actor ProgressLog {
    var items: [ImportProgress] = []
    func add(_ p: ImportProgress) { items.append(p) }
}

@Suite struct BackfillTests {
    @Test func firstImportGoesInPhasesWithMetricsAfterEach() async throws {
        let db = try AppDatabase.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: CannedTransport([:]),
                                        tokens: tokens, sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: nil, now: { now }, utcOffset: { 7200 })
        let log = ProgressLog()
        let report = await engine.sync(.backfill, backfillDays: 45) { p in await log.add(p) }
        #expect(report.google.ok && !report.google.skipped)
        let phases = await log.items
        // Noches y vitales → últimos 14 días → el resto en tramos de 14 días (31 días: 3 tramos).
        #expect(phases.map(\.phase) == ["Tus noches y vitales", "Tus últimos 14 días", "El resto de tu historial",
                                         "El resto de tu historial", "El resto de tu historial"])
        #expect(phases.map(\.fraction) == phases.map(\.fraction).sorted())
        #expect(phases.last?.fraction == 1)
        #expect(phases[0].output != nil && phases[1].output != nil && phases.last?.output != nil)
        #expect(phases[2].output == nil)
        #expect(try db.connection().backfillCompleted)
        // Una sincronización normal no informa de fases.
        let quiet = ProgressLog()
        _ = await engine.sync(.pull) { p in await quiet.add(p) }
        #expect(await quiet.items.isEmpty)
    }

    /// Un "NaN" en la temperatura y un dato secundario que falla (aquí el SpO₂) no impiden guardar la VFC y la FC en
    /// reposo ni cerrar la primera importación; el fallo queda en el registro.
    @Test func secondaryDataCannotBlockTheImport() async throws {
        let db = try AppDatabase.inMemory()
        let now = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!
        let day = #"{"year":2026,"month":9,"day":28}"#
        func point(_ field: String, _ value: String) -> String {
            #"{"dataPoints":[{"dataSource":{"platform":"FITBIT"},""# + field + #"":{"date":"# + day + "," + value + "}}]}"
        }
        let transport = CannedTransport([
            "daily-heart-rate-variability/dataPoints": point("dailyHeartRateVariability", #""averageHeartRateVariabilityMilliseconds":48.2"#),
            "daily-resting-heart-rate/dataPoints": point("dailyRestingHeartRate", #""beatsPerMinute":"52""#),
            "daily-sleep-temperature-derivations/dataPoints":
                point("dailySleepTemperatureDerivations", #""nightlyTemperatureCelsius":34.2,"baselineTemperatureCelsius":"NaN""#),
            "daily-oxygen-saturation/dataPoints": "[]",
        ])
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: transport,
                                        tokens: tokens, sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: nil, now: { now }, utcOffset: { 7200 })
        let report = await engine.sync(.backfill, backfillDays: 20)
        #expect(report.google.ok && report.google.error == nil)
        #expect(try db.connection().backfillCompleted)
        let vitals = try db.metricsInput(now: now, utcOffsetSeconds: 7200).vitals
        let v = try #require(vitals.first { $0.date == LocalDate(year: 2026, month: 9, day: 28) })
        #expect(v.hrvRmssdAvg == 48.2 && v.restingHR == 52 && v.skinTempC == 34.2 && v.spo2Avg == nil)
        let log = try #require(try db.recentSyncLog().first { $0.source == "google_health" })
        #expect(log.status == "ok" && log.error?.contains("daily-oxygen-saturation") == true)
    }
}

/// Salud con años de entrenamientos: la importación del historial los pide por tramos hacia atrás.
actor HistoryCalls {
    var ranges: [(Date, Date)] = []
    func add(_ from: Date, _ to: Date) { ranges.append((from, to)) }
}

struct FakeHistoryWatch: AppleHealthProvider {
    let workouts: [ActivitySession]
    let calls: HistoryCalls
    var isAvailable: Bool { true }
    func requestAuthorization() async throws {}
    func importChanges(anchors: AnchorStore, backfillDays: Int) async throws -> AppleHealthImport { AppleHealthImport() }
    func importHistory(from: Date, to: Date) async throws -> AppleHealthImport {
        await calls.add(from, to)
        return AppleHealthImport(workouts: workouts.filter { $0.start >= from && $0.start < to })
    }
    func earliestSampleDate() async -> Date? { workouts.map(\.start).min() }
}

@Suite struct HistoryImportTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!

    func run(_ daysAgo: Double) -> ActivitySession {
        let start = now.addingTimeInterval(-daysAgo * 86_400)
        return ActivitySession(source: .appleHealth, sourceRecordID: "old-\(Int(daysAgo))", kind: .running, start: start,
                               end: start.addingTimeInterval(1800), utcOffsetSeconds: 7200, avgHR: 150, distanceM: 6000, hasRoute: false)
    }

    @Test func appleHistoryGoesBackInChunksToTheFirstWorkout() async throws {
        let db = try AppDatabase.inMemory()
        var settings = AppSettings()
        settings.healthKitEnabled = true
        try db.saveSettings(settings)
        try db.updateConnection { $0.healthKitConnectedAt = self.now }
        // Una carrera dentro de lo que ya cubrió la primera importación y tres del historial (hasta hace 3 años).
        let workouts = [run(30), run(200), run(400), run(1100)]
        let calls = HistoryCalls()
        let engine = SyncEngine(db: db, google: nil, apple: FakeHistoryWatch(workouts: workouts, calls: calls),
                                now: { now }, utcOffset: { 7200 })
        let state = await engine.importHistory()
        #expect(state.isComplete && state.appleDone && state.googleDailyDone && state.googleMinutesDone && state.metricsDone)
        #expect(state.workouts == 3 && state.finishedAt != nil)
        // Tramos contiguos de 120 días, del más reciente al más antiguo, sin huecos.
        let ranges = await calls.ranges
        #expect(ranges.first?.1 == now.addingTimeInterval(-175 * 86_400))
        for (a, b) in zip(ranges, ranges.dropFirst()) { #expect(b.1 == a.0) }
        #expect(ranges.last!.0 <= workouts.last!.start)
        #expect(try db.activityIDs(source: .appleHealth).count == 3)
        #expect(state.oldestData == workouts.last!.start)
        // Terminado: otra llamada no hace nada.
        #expect(await engine.importHistory().workouts == 3)
        #expect(await calls.ranges.count == ranges.count)
    }

    @Test func googleHistoryStopsAfterTwoEmptyYearsAndRespectsTheBudget() async throws {
        let db = try AppDatabase.inMemory()
        try db.updateConnection {
            $0.googleStatus = .active
            $0.connectedAt = self.now
            $0.backfillCompleted = true
        }
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: CannedTransport([:]),
                                        tokens: tokens, sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: nil, now: { now }, utcOffset: { 7200 })
        // Sin tiempo: no avanza.
        let paused = await engine.importHistory(budget: 0)
        #expect(!paused.isComplete && paused.googleDailyUntil == nil)
        let log = HistoryProgress()
        let state = await engine.importHistory { s, _ in await log.add(s) }
        #expect(state.isComplete && state.googleEmptyChunks == SyncEngine.googleEmptyChunksToStop)
        #expect(state.googleDailyUntil == now.addingTimeInterval(-(175 + 8 * 90) * 86_400))
        let items = await log.items
        #expect(items.map(\.phase).first == .googleDaily && items.last?.isComplete == true)
        #expect(items.map(\.fraction) == items.map(\.fraction).sorted())
    }

    @Test func metricsOfThePastAreComputedInChunksWithoutTouchingRecentOnes() async throws {
        let db = try AppDatabase.inMemory()
        // Dos meses de datos de hace casi un año y los 30 últimos días.
        let old = SyntheticData.generate(days: 60, endingAt: now.addingTimeInterval(-300 * 86_400), utcOffsetSeconds: 7200)
        let recent = SyntheticData.generate(days: 30, endingAt: now, utcOffsetSeconds: 7200)
        try db.saveProfile(recent.profile)
        for input in [old, recent] {
            try db.upsertSleepSessions(input.sleepSessions)
            try db.mergeVitals(input.vitals)
            try db.upsertHRMinutes(input.hrFitbit)
            try db.upsertActivityMinutes(input.fitbitMinutes)
            try db.upsertActivities(input.activities)
        }
        let engine = SyncEngine(db: db, google: nil, apple: nil, now: { now }, utcOffset: { 7200 })
        let current = try await engine.recompute()
        let recentCount = try db.cycleHistory(before: now).count
        #expect(recentCount >= 28)
        let state = await engine.importHistory()
        #expect(state.isComplete && state.metricsDone)
        let history = try db.cycleHistory(before: now.addingTimeInterval(-195 * 86_400))
        #expect(history.count >= 55 && history.count <= 62)
        #expect(history.filter { $0.recovery.score != nil }.count >= 40 && history.contains { $0.strain.loadRaw > 0 })
        // Los ciclos recientes siguen ahí, sin cambios.
        #expect(try db.cycleHistory(before: now).count == recentCount + history.count)
        #expect(try db.cycleHistory(before: now, since: current.cycles.first!.cycle.start).count == current.cycles.filter { !$0.isOpen }.count)
        // Las carreras de hace un año están entre las actividades fusionadas guardadas.
        #expect(try db.oldestDataDate()! < now.addingTimeInterval(-350 * 86_400))
    }

    /// Cada día sale uno de los 200 que se recalculan, y se queda guardado como estaba: con su recuperación, su objetivo y su deuda de sueño.
    @Test func daysLeavingTheWindowKeepTheirNumbers() async throws {
        let db = try AppDatabase.inMemory()
        let clock = ManualClock(now.addingTimeInterval(-12 * 86_400))
        let data = SyntheticData.generate(days: 265, endingAt: now, utcOffsetSeconds: 7200)
        try db.saveProfile(data.profile)
        // Sin el pulso de cada minuto, que aquí no cambia nada y tarda mucho.
        func arrive() throws {
            let sleeps = data.sleepSessions.filter { $0.end <= clock.now }, days = Set(sleeps.map(\.wakeDate))
            try db.upsertSleepSessions(sleeps)
            try db.mergeVitals(data.vitals.filter { days.contains($0.date) })
        }
        try arrive()
        let engine = SyncEngine(db: db, google: nil, apple: nil, now: { clock.now }, utcOffset: { 7200 })
        _ = try await engine.recompute()
        #expect(await engine.importHistory().isComplete)
        clock.advance(12 * 86_400)
        try arrive()
        let shown = try await engine.recompute().cycles
        #expect(shown.count >= 199 && shown[0].cycle.start >= now.addingTimeInterval(-200 * 86_400) && shown[0].recovery.score != nil)
        let whole = MetricsEngine.run(try db.metricsInput(now: now, utcOffsetSeconds: 7200, days: 400)).cycles.dropLast()
        let stored = try db.cycleHistory(before: now)
        #expect(stored.map(\.date) == whole.map(\.date))
        // Como si se calculara todo de una vez; la recuperación, con un punto de margen al redondear.
        func sameNumbers(_ a: CycleMetrics, _ b: CycleMetrics) -> Bool {
            abs((a.recovery.score ?? -9) - (b.recovery.score ?? -9)) <= 1 && (a.target == nil) == (b.target == nil)
                && abs((a.sleep?.debtMin ?? 0) - (b.sleep?.debtMin ?? 0)) < 1
        }
        let different = zip(stored, whole).filter { !sameNumbers($0, $1) }.map(\.0.date.isoString)
        #expect(different.isEmpty)
    }

    /// Cambias tus datos y la app se cierra antes de rehacer el pasado, o a medio rehacerlo: al volver se rehace entero.
    @Test func thePastIsRedoneWithYourDataOfNow() async throws {
        let db = try AppDatabase.inMemory()
        let old = SyntheticData.generate(days: 40, endingAt: now.addingTimeInterval(-500 * 86_400), utcOffsetSeconds: 7200)
        try db.saveProfile(old.profile)
        try db.upsertSleepSessions(old.sleepSessions)
        try db.mergeVitals(old.vitals)
        try db.upsertHRMinutes(old.hrFitbit)
        let engine = SyncEngine(db: db, google: nil, apple: nil, now: { now }, utcOffset: { 7200 })
        func maxima() throws -> Set<Double> { Set(try db.cycleHistory(before: now).map(\.zones.hrMax)) }
        func change(_ hrMax: Double) throws {
            var p = try db.profile()
            p.observedHRMaxConfirmed = hrMax
            try db.saveProfile(p)
        }
        try change(185)
        #expect(await engine.importHistory().isComplete)
        #expect(try maxima() == [185] && db.cycleHistory(before: now).count >= 35)
        // Sin cambios no se rehace nada.
        #expect(await engine.prepareHistory().isComplete)
        // Cerrada justo después de guardar.
        try change(193)
        #expect(await engine.prepareHistory().phase == .metrics)
        #expect(await engine.importHistory().isComplete)
        #expect(try maxima() == [193])
        #expect(await engine.prepareHistory().isComplete)
        // Con el pasado a medio rehacer (el primer tramo, hecho) vuelves a cambiarlos.
        try change(199)
        let half = await engine.prepareHistory()
        #expect(half.metricsStart == nil)
        var started = half
        _ = try await engine.historyStep(&started)
        try db.writeState(SyncEngine.historyKey, started)
        #expect(started.phase == .metrics && started.metricsUntil != nil)
        #expect(await engine.prepareHistory() == started)
        try change(201)
        #expect(await engine.prepareHistory().metricsUntil == nil)
        #expect(await engine.importHistory().isComplete)
        #expect(try maxima() == [201])
        // Lo que recalculó la versión anterior, con otras reglas y sin apuntarlo, se rehace una vez. Y qué reloj da el pulso también cuenta.
        var before = await engine.historyState()
        before.metricsBasis = nil
        try db.writeState(SyncEngine.historyKey, before)
        #expect(await engine.prepareHistory().phase == .metrics)
        #expect(await engine.importHistory().isComplete)
        #expect(await engine.prepareHistory().isComplete)
        var settings = try db.settings()
        settings.hrWorkoutPriority = "fitbit_air"
        try db.saveSettings(settings)
        #expect(await engine.prepareHistory().phase == .metrics)
        // Un tramo que falla tres veces y se salta no vuelve a empezar desde el principio cada vez.
        var skipped = await engine.prepareHistory()
        await engine.skipChunk(&skipped)
        try db.writeState(SyncEngine.historyKey, skipped)
        #expect(await engine.prepareHistory() == skipped)
    }
}

/// Salud con años de entrenamientos que avisa al empezar cada tramo del historial y no lo entrega hasta que se le dice (o se corta).
actor HistoryGate {
    private(set) var ranges: [(from: Date, to: Date)] = []
    /// Tramos que se estaban leyendo a la vez, como mucho.
    private(set) var maxAtOnce = 0
    private var inside = 0
    private var open = false
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var arrivals: [CheckedContinuation<Void, Never>] = []

    func enter(_ from: Date, _ to: Date) async {
        ranges.append((from, to))
        inside += 1
        maxAtOnce = max(maxAtOnce, inside)
        arrivals.forEach { $0.resume() }
        arrivals = []
        if !open { await withCheckedContinuation { waiting.append($0) } }
        inside -= 1
    }

    /// Espera a que se pida el primer tramo.
    func reached() async { if ranges.isEmpty { await withCheckedContinuation { arrivals.append($0) } } }

    func release() {
        open = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}

struct GatedWatch: AppleHealthProvider {
    let workouts: [ActivitySession]
    let gate: HistoryGate
    var isAvailable: Bool { true }
    func requestAuthorization() async throws {}
    func importChanges(anchors: AnchorStore, backfillDays: Int) async throws -> AppleHealthImport { AppleHealthImport() }
    func importHistory(from: Date, to: Date) async throws -> AppleHealthImport {
        await withTaskCancellationHandler { await gate.enter(from, to) } onCancel: { Task { await gate.release() } }
        try Task.checkCancellation()
        return AppleHealthImport(workouts: workouts.filter { $0.start >= from && $0.start < to })
    }
    func earliestSampleDate() async -> Date? { workouts.map(\.start).min() }
}

/// Borrar los datos, vincular una fuente o volver a la app con el historial en marcha.
@Suite struct HistoryOwnershipTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!

    func run(_ daysAgo: Double) -> ActivitySession {
        let start = now.addingTimeInterval(-daysAgo * 86_400)
        return ActivitySession(source: .appleHealth, sourceRecordID: "old-\(Int(daysAgo))", kind: .running, start: start,
                               end: start.addingTimeInterval(1800), utcOffsetSeconds: 7200, avgHR: 150, distanceM: 6000, hasRoute: false)
    }

    func database(healthKit: Bool = true, google: Bool = false) throws -> AppDatabase {
        let db = try AppDatabase.inMemory()
        var s = AppSettings()
        s.healthKitEnabled = healthKit
        try db.saveSettings(s)
        try db.updateConnection {
            if healthKit { $0.healthKitConnectedAt = self.now }
            guard google else { return }
            $0.googleStatus = .active
            $0.connectedAt = self.now
            $0.backfillCompleted = true
        }
        return db
    }

    func google(_ transport: HTTPTransport, connected: Bool = true) -> GoogleHealthClient {
        let tokens = connected ? TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil) : nil
        return GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: transport, tokens: InMemoryTokenStore(tokens),
                                  sleep: { _ in })
    }

    func watchRuns(_ db: AppDatabase) throws -> Int { try db.activityIDs(source: .appleHealth).count }

    /// La de la noche no la empezó la pantalla: al borrar hay que cortarla igual, y no puede empezar otra hasta terminar.
    @Test func closingStopsTheHistoryWhoeverStartedIt() async throws {
        let db = try database()
        let gate = HistoryGate()
        let engine = SyncEngine(db: db, google: nil, apple: GatedWatch(workouts: [run(200), run(400)], gate: gate), now: { now }, utcOffset: { 7200 })
        let nightly = Task { await engine.importHistory() }
        await gate.reached()
        await engine.close()
        #expect(await engine.importHistory().workouts == 0)
        try db.wipeAll()
        await engine.reopen()
        _ = await nightly.value
        #expect(try watchRuns(db) == 0 && (db.connection()) == ConnectionState())
        #expect(await engine.historyState() == HistoryImportState())
        // Con todo vacío no hay nada que traer: se da por terminada sin resucitar nada.
        #expect(await engine.importHistory().workouts == 0)
        #expect(try watchRuns(db) == 0)
    }

    /// Sales de la app y vuelves: la nueva espera a que la anterior pare, y ningún tramo se pierde ni se pide a la vez dos veces.
    @Test func onlyOneImportAtATime() async throws {
        let db = try database()
        let gate = HistoryGate()
        let workouts = [run(200), run(400), run(1100)]
        let engine = SyncEngine(db: db, google: nil, apple: GatedWatch(workouts: workouts, gate: gate), now: { now }, utcOffset: { 7200 })
        let first = Task { await engine.importHistory() }
        await gate.reached()
        let second = Task { await engine.importHistory() }
        // Tiempo de sobra para que la segunda pidiera algo, si no esperase su turno.
        try await Task.sleep(for: .milliseconds(100))
        first.cancel()
        let paused = await first.value
        #expect(!paused.isComplete)
        let state = await second.value
        #expect(state.isComplete && state.workouts == 3)
        #expect(try watchRuns(db) == 3)
        #expect(await gate.maxAtOnce == 1)
        let ranges = await gate.ranges
        #expect(ranges[0] == ranges[1])
        for (a, b) in zip(ranges.dropFirst(), ranges.dropFirst(2)) { #expect(b.to == a.from) }
    }

    /// El orden de la bienvenida: Google, y con su historial ya en marcha, Salud. Lo del reloj de hace más de seis meses también se pide.
    @Test func connectingHealthLaterAsksForItsHistory() async throws {
        let db = try database(healthKit: false, google: true)
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = OrderedTransport([:], stopAt: "sleep/dataPoints:reconcile", reached: signal)
        let gate = HistoryGate()
        await gate.release()
        let engine = SyncEngine(db: db, google: google(transport), apple: GatedWatch(workouts: [run(200), run(400)], gate: gate), now: { now },
                                utcOffset: { 7200 })
        let running = Task { await engine.importHistory() }
        for await _ in reached { break }
        // A Salud ya le había tocado: no estaba conectada.
        #expect(await engine.historyState().appleDone)
        try db.updateSettings { $0.healthKitEnabled = true }
        await engine.resetHistory(google: false, apple: true)
        _ = await running.value
        let s = await engine.historyState()
        #expect(!s.appleDone && s.appleStart == nil && s.googleDailyUntil == nil)
        let next = Task { await engine.importHistory() }
        for await _ in reached { break }
        #expect(try watchRuns(db) == 2)
        #expect(await engine.historyState().appleDone)
        next.cancel()
        _ = await next.value
    }

    /// Instalaciones de antes: el historial figura completo, pero a una fuente no se le llegó a pedir nada.
    @Test func aSourceThatWasSkippedIsAskedLater() async throws {
        let db = try database(google: true)
        var old = HistoryImportState()
        old.appleDone = true
        old.googleDailyUntil = now.addingTimeInterval(-900 * 86_400)
        old.googleDailyDone = true
        old.googleMinutesDone = true
        old.metricsDone = true
        old.workouts = 12
        try db.writeState("history_import", old)
        let gate = HistoryGate()
        await gate.release()
        let watch = GatedWatch(workouts: [run(30), run(200), run(400)], gate: gate)
        let engine = SyncEngine(db: db, google: google(CannedTransport([:])), apple: watch, now: { now }, utcOffset: { 7200 })
        let s = await engine.prepareHistory()
        #expect(!s.isComplete && s.phase == .apple && s.googleDailyDone && s.googleMinutesDone && !s.metricsDone)
        let done = await engine.importHistory()
        #expect(done.isComplete && done.workouts == 14)
        #expect(try watchRuns(db) == 2)
        // Ya pedido de verdad: no se repite.
        #expect(await engine.prepareHistory() == done)

        // Y al revés: primero Salud y después Google.
        var reverse = done
        reverse.googleDailyUntil = nil
        try db.writeState("history_import", reverse)
        #expect(await engine.prepareHistory().phase == .googleDaily)
        // Sin entrenamientos en Salud, o sin conectarla, no hay nada que repetir.
        let empty = SyncEngine(db: db, google: nil, apple: GatedWatch(workouts: [], gate: gate), now: { now }, utcOffset: { 7200 })
        try db.writeState("history_import", old)
        #expect(await empty.prepareHistory() == old)
        try db.updateSettings { $0.healthKitEnabled = false }
        #expect(await engine.prepareHistory() == old)
    }

    /// Traer otra vez los mismos entrenamientos al volver a conectar Salud no los cuenta dos veces.
    @Test func reconnectingDoesNotCountWorkoutsTwice() async throws {
        let db = try database()
        let gate = HistoryGate()
        await gate.release()
        let engine = SyncEngine(db: db, google: nil, apple: GatedWatch(workouts: [run(200), run(400)], gate: gate), now: { now }, utcOffset: { 7200 })
        #expect(await engine.importHistory().workouts == 2)
        await engine.resetHistory(google: false, apple: true)
        let again = await engine.importHistory()
        #expect(again.isComplete && again.workouts == 2)
    }

    static let account = ["token": #"{"access_token":"b","refresh_token":"s","expires_in":3600,"scope":"x"}"#, "identity": #"{"healthUserId":"u1"}"#]
    static let pkce = PKCE()

    /// Cada siete días caduca el permiso si el proyecto de Google está en «Prueba»: al volver a entrar no se baja todo otra vez.
    @Test func renewingThePermissionKeepsWhatIsAlreadyThere() async throws {
        let db = try database(healthKit: false, google: true)
        let connected = now.addingTimeInterval(-30 * 86_400)
        try db.updateConnection {
            $0.googleStatus = .needsReauth
            $0.connectedAt = connected
            $0.healthUserId = "u1"
            $0.grantedScopes = ["x", "y"]
            $0.lastError = "caducado"
        }
        try db.setSynced("google", until: now.addingTimeInterval(-2 * 86_400))
        let engine = SyncEngine(db: db, google: google(CannedTransport(Self.account), connected: false), apple: nil, now: { now }, utcOffset: { 7200 })
        #expect(try await engine.connectGoogle(code: "c", pkce: Self.pkce) == false)
        var c = try db.connection()
        #expect(c.googleStatus == .active && c.connectedAt == connected && c.backfillCompleted && c.lastError == nil)

        // Demasiado tiempo sin conectar para que una sincronización normal llegue a lo último que se trajo: desde el principio.
        try db.setSynced("google", until: now.addingTimeInterval(-120 * 86_400))
        #expect(try await engine.connectGoogle(code: "c", pkce: Self.pkce))
        c = try db.connection()
        #expect(c.connectedAt == now && !c.backfillCompleted)

        // Otra cuenta, un permiso que antes no diste (de eso no hay nada traído), o si la desconectaste tú: también.
        try db.setSynced("google", until: now)
        try db.updateConnection { $0.backfillCompleted = true; $0.healthUserId = "u2" }
        #expect(try await engine.connectGoogle(code: "c", pkce: Self.pkce))
        try db.updateConnection { $0.backfillCompleted = true; $0.grantedScopes = ["y"] }
        #expect(try await engine.connectGoogle(code: "c", pkce: Self.pkce))
        try db.updateConnection { $0.backfillCompleted = true }
        #expect(try await engine.connectGoogle(code: "c", pkce: Self.pkce) == false)
        await engine.disconnectGoogle()
        #expect(try db.connection().googleStatus == .disconnected)
        #expect(try await engine.connectGoogle(code: "c", pkce: Self.pkce))
    }

    /// Una sincronización que se cuela mientras se vuelve a conectar solo trae los últimos 90 días: no tapa el hueco de los que hay antes.
    @Test func theGapIsMeasuredBeforeReconnecting() async throws {
        let db = try database(healthKit: false, google: true)
        try db.updateConnection {
            $0.healthUserId = "u1"
            $0.grantedScopes = ["x"]
        }
        try db.setSynced("google", until: now.addingTimeInterval(-120 * 86_400))
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: "identity", reached: signal, responses: Self.account)
        let engine = SyncEngine(db: db, google: google(transport), apple: nil, now: { now }, utcOffset: { 7200 })
        let connecting = Task { try await engine.connectGoogle(code: "c", pkce: Self.pkce) }
        for await _ in reached { break }
        #expect(await engine.sync(.open).google.ok)
        #expect(try db.syncedUntil("google") == now)
        transport.release()
        #expect(try await connecting.value)
    }

    /// Restauras la copia en otro iPhone a mitad del historial: sin permiso, Google no contesta. Al volver a entrar sigue por donde iba.
    @Test func aRestoredCopyGoesOnWhereItWas() async throws {
        let db = try database(healthKit: false, google: true)
        let tokens = InMemoryTokenStore(nil)
        let client = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: CannedTransport([:]), tokens: tokens,
                                        sleep: { _ in })
        let engine = SyncEngine(db: db, google: client, apple: nil, now: { now }, utcOffset: { 7200 })
        let until = now.addingTimeInterval(-500 * 86_400)
        var daily = HistoryImportState()
        daily.appleDone = true
        daily.googleDailyUntil = until
        var minutes = daily
        minutes.googleDailyDone = true
        minutes.googleMinutesStart = now
        minutes.googleMinutesUntil = until
        for (saved, phase) in [(daily, HistoryImportState.Phase.googleDaily), (minutes, .googleMinutes)] {
            await tokens.clear()
            try db.writeState("history_import", saved)
            let alone = await engine.importHistory()
            #expect(alone.isComplete)
            #expect(await engine.prepareHistory() == alone)
            await tokens.save(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
            let s = await engine.prepareHistory()
            #expect(s.phase == phase && !s.googleMinutesDone && !s.metricsDone)
            #expect(s.googleDailyUntil == until && s.googleMinutesUntil == saved.googleMinutesUntil)
            #expect(await engine.importHistory().isComplete)
            #expect(await engine.prepareHistory().isComplete)
        }
    }

    /// Con mala red, avisar a Google tarda. Lo que se sincronice mientras tanto (la app repite la que se cortó) ni le pregunta ni pide
    /// volver a conectar.
    @Test func disconnectingLeavesNothingAskingToReconnect() async throws {
        let db = try database(healthKit: false, google: true)
        try db.updateConnection { $0.lastError = "algo" }
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: "revoke", reached: signal)
        let engine = SyncEngine(db: db, google: google(transport), apple: nil, now: { now }, utcOffset: { 7200 })
        let leaving = Task { await engine.disconnectGoogle() }
        for await _ in reached { break }
        let r = await engine.sync(.open)
        #expect(r.google.skipped && r.google.error == nil && r.notifications.isEmpty)
        #expect(try db.connection().googleStatus == .disconnected && (db.connection()).lastError == nil)
        transport.release()
        await leaving.value
        #expect(try db.connection().googleStatus == .disconnected && (db.connection()).lastError == nil)
    }
}

/// Lo que se pide con otra sincronización en marcha.
@Suite struct JoinedSyncTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!

    /// Vuelves de Google Health y la sincronización de antes, que ya había preguntado por tu noche, sigue con lo demás: se pregunta otra vez.
    @Test func comingBackForTheNightAsksForItAgain() async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: "steps/dataPoints:rollUp", reached: signal)
        let (engine, _) = try NightFirstTests().engine(transport)
        let before = StepLog()
        let first = Task { await engine.sync(.open, step: { await before.add($0, 0) }) }
        for await _ in reached { break }
        transport.answer(NightFirstTests.responses)
        let log = StepLog()
        let second = Task { await engine.sync(.open, step: { await log.add($0, 0) }) }
        // Un entreno que guarda el reloj no viene a por la noche.
        let workout = Task { await engine.sync(.healthKitDelivery) }
        try await Task.sleep(for: .milliseconds(50))
        transport.release()
        #expect(await first.value.output?.current?.missingNight == .all)
        #expect(await second.value.output?.current?.recovery.score != nil)
        #expect(await log.items.contains { $0.step.nightChecked && $0.step.output?.current?.recovery.score != nil })
        // Mientras tanto no se ha dicho que no ha llegado: se iba a preguntar otra vez.
        #expect(await before.items.allSatisfy { !$0.step.nightChecked })
        _ = await workout.value
        #expect(transport.count("sleep/dataPoints:reconcile") == 2)
    }

    /// Volver antes de que haya preguntado, o un aviso de Salud, no retrasa la respuesta.
    @Test(arguments: [SyncReason.open, .healthKitDelivery]) func whoeverJoinsDoesNotDelayTheAnswer(reason: SyncReason) async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: reason == .open ? "pairedDevices" : "daily-heart-rate-variability/dataPoints", reached: signal)
        let (engine, _) = try NightFirstTests().engine(transport)
        let log = StepLog()
        let first = Task { await engine.sync(.open, step: { await log.add($0, 0) }) }
        for await _ in reached { break }
        let second = Task { await engine.sync(reason) }
        try await Task.sleep(for: .milliseconds(50))
        transport.release()
        _ = await (first.value, second.value)
        #expect(await log.items.contains { $0.step.nightChecked })
        #expect(transport.count("sleep/dataPoints:reconcile") == 1)
    }

    /// Si aún no había preguntado por ella, o la noche ya está, basta con esperar a la que está en marcha.
    @Test(arguments: ["pairedDevices", "steps/dataPoints:rollUp"]) func otherwiseItWaitsForTheRunningOne(at: String) async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: at, reached: signal, responses: at == "pairedDevices" ? [:] : NightFirstTests.responses)
        let (engine, _) = try NightFirstTests().engine(transport)
        let first = Task { await engine.sync(.open) }
        for await _ in reached { break }
        let second = Task { await engine.sync(.open) }
        try await Task.sleep(for: .milliseconds(50))
        transport.release()
        _ = await (first.value, second.value)
        #expect(transport.count("sleep/dataPoints:reconcile") == 1)
    }

    /// La revisión de cada noche no se da por hecha porque un aviso de Salud ya hubiera empezado una sincronización normal.
    @Test func theNightlyReviewWaitsItsTurn() async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: "sleep/dataPoints:reconcile", reached: signal)
        let (engine, db) = try engine(transport)
        let first = Task { await engine.sync(.healthKitDelivery) }
        for await _ in reached { break }
        let second = Task { await engine.sync(.nightly) }
        try await Task.sleep(for: .milliseconds(50))
        transport.release()
        _ = await (first.value, second.value)
        #expect(try db.recentSyncLog().filter { $0.source == "google_health" }.map(\.kind).sorted() == ["healthKitDelivery", "nightly"])
    }

    func engine(_ transport: HTTPTransport, apple: AppleHealthProvider? = nil) throws -> (SyncEngine, AppDatabase) {
        let db = try AppDatabase.inMemory()
        try db.updateConnection { $0.googleStatus = .active }
        try db.setSynced("google", until: now.addingTimeInterval(-3600))
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: transport, tokens: tokens, sleep: { _ in })
        return (SyncEngine(db: db, google: google, apple: apple, now: { now }, utcOffset: { 7200 }), db)
    }

    /// Conectas Salud mientras Google sigue bajando: lo del reloj llega al acabar, sin tener que volver a abrir la app.
    @Test func healthConnectedDuringASyncIsReadAfterIt() async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: "pairedDevices", reached: signal)
        let workout = try #require(SyntheticData.generate(days: 30, endingAt: now, utcOffsetSeconds: 7200).activities.last { $0.source == .appleHealth })
        let (engine, db) = try engine(transport, apple: FakeWatch(imp: AppleHealthImport(workouts: [workout])))
        let first = Task { await engine.sync(.open) }
        for await _ in reached { break }
        try db.updateSettings { $0.healthKitEnabled = true }
        let second = Task { await engine.sync(.open) }
        transport.release()
        #expect(await first.value.apple.skipped)
        let report = await second.value
        #expect(report.apple.ok && !report.apple.skipped && report.newWatchWorkoutIDs == [workout.id])
        #expect(try db.recentSyncLog().filter { $0.source == "google_health" }.count == 1)
    }

    /// La primera importación no se da por hecha porque hubiera una sincronización normal en marcha.
    @Test func theFirstImportWaitsItsTurn() async throws {
        let (reached, signal) = AsyncStream<Void>.makeStream()
        let transport = GateTransport(at: "sleep/dataPoints:reconcile", reached: signal)
        let (engine, db) = try engine(transport)
        let first = Task { await engine.sync(.open) }
        for await _ in reached { break }
        let second = Task { await engine.sync(.backfill, backfillDays: 180) }
        transport.release()
        _ = await (first.value, second.value)
        #expect(try db.connection().backfillCompleted)
        #expect(try db.recentSyncLog().filter { $0.source == "google_health" }.map(\.kind).sorted() == ["backfill", "open"])
    }
}

/// Google de mentira que retiene la primera petición que acaba así hasta que se le dice.
final class GateTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var open = false
    private var waiting: CheckedContinuation<Void, Never>?
    private var responses: [String: String]
    private var log: [String] = []
    let at: String
    let reached: AsyncStream<Void>.Continuation

    init(at: String, reached: AsyncStream<Void>.Continuation, responses: [String: String] = [:]) {
        self.at = at
        self.reached = reached
        self.responses = responses
    }

    /// Lo que Google contesta desde ahora.
    func answer(_ r: [String: String]) { lock.withLock { responses = r } }

    func count(_ suffix: String) -> Int { lock.withLock { log.filter { $0.hasSuffix(suffix) }.count } }

    func release() {
        let next = lock.withLock {
            open = true
            defer { waiting = nil }
            return waiting
        }
        next?.resume()
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { log.append(request.url!.path) }
        if request.url!.path.hasSuffix(at) {
            reached.yield()
            await withCheckedContinuation { c in
                let now = lock.withLock {
                    if !open { waiting = c }
                    return open
                }
                if now { c.resume() }
            }
        }
        let body = lock.withLock { responses }.first { request.url!.path.hasSuffix($0.key) }?.value ?? "{}"
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

/// Google de mentira que apunta lo que le piden y se queda sin conexión en las peticiones que acaban así.
final class PatchyTransport: HTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URL] = []
    let offline: [String]

    init(offline: [String] = []) { self.offline = offline }

    var urls: [URL] { lock.withLock { log } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.withLock { log.append(request.url!) }
        if offline.contains(where: { request.url!.path.hasSuffix($0) }) { throw HealthAPIError.network("sin conexión") }
        return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite struct SyncReachTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-30T01:00:00Z")!   // las 3:00

    func engine(_ transport: HTTPTransport, lastSync: String?) throws -> (SyncEngine, AppDatabase) {
        let db = try AppDatabase.inMemory()
        try db.updateConnection {
            $0.googleStatus = .active
            $0.backfillCompleted = true
        }
        if let lastSync { try db.setSynced("google", until: ISO8601DateFormatter().date(from: lastSync)!) }
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: transport, tokens: tokens, sleep: { _ in })
        return (SyncEngine(db: db, google: google, apple: nil, now: { now }, utcOffset: { 7200 }), db)
    }

    /// La revisión de las 3:00 repasa siete días y, si la última que fue bien es más antigua, llega hasta ella: lo de en medio no se
    /// volvería a pedir nunca.
    @Test(arguments: [("2026-09-29T20:00:00Z", "2026-09-23"), ("2026-09-15T20:00:00Z", "2026-09-13"), ("2026-02-01T20:00:00Z", "2026-07-02"), (nil, "2026-07-02")]
        as [(String?, String)]) func theNightlyReviewLeavesNoGap(last: String?, from: String) async throws {
        let transport = PatchyTransport()
        let (engine, db) = try engine(transport, lastSync: last)
        #expect(await engine.sync(.nightly).google.ok)
        let sleep = try #require(transport.urls.first { $0.path.hasSuffix("sleep/dataPoints:reconcile") })
        #expect(sleep.absoluteString.removingPercentEncoding?.contains(from) == true, "\(sleep.absoluteString.removingPercentEncoding ?? "")")
        #expect(try db.syncedUntil("google") == now)
    }

    /// Sin conexión se dice tras los cuatro intentos de la primera petición, no de tres; si solo falla la pulsera, se sigue.
    @Test func withoutConnectionItGivesUpAtOnce() async throws {
        let all = PatchyTransport(offline: ["pairedDevices", "reconcile", "dataPoints"])
        let (engine, _) = try engine(all, lastSync: "2026-09-29T20:00:00Z")
        let report = await engine.sync(.open)
        #expect(!report.google.ok && report.google.error?.hasPrefix("Sin conexión") == true)
        #expect(all.urls.count == 4 && all.urls.allSatisfy { $0.path.hasSuffix("pairedDevices") })

        let onlySleep = PatchyTransport(offline: ["sleep/dataPoints:reconcile"])
        let (other, _) = try self.engine(onlySleep, lastSync: "2026-09-29T20:00:00Z")
        #expect(await other.sync(.open).google.ok == false)
        #expect(onlySleep.urls.count == 5 && !onlySleep.urls.contains { $0.path.hasSuffix("sleep/dataPoints") })
    }
}

@Suite struct BackgroundScheduleTests {
    let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 7200)!
        return c
    }()

    /// La hora local de aquel día.
    func at(_ day: Int, _ time: String) -> Date { ISO8601DateFormatter().date(from: "2026-09-\(day)T\(time):00+02:00")! }

    @Test(arguments: [("04:47", true, 29, "07:20"), ("07:03", true, 29, "07:33"), ("07:21", true, 29, "07:51"), ("12:10", true, 29, "12:40"),
                      ("03:10", false, 29, "07:20"), ("07:21", false, 30, "07:20")] as [(String, Bool, Int, String)])
    func looksForTheNightFromTheTimeYouWakeUp(time: String, waiting: Bool, day: Int, next: String) {
        let t = BackgroundSchedule.nextRefresh(now: at(29, time), usualWakeMinutes: 420, waitingForNight: waiting, calendar: calendar)
        #expect(t == at(day, next))
    }

    @Test func theNightlyReviewIsAtThree() {
        #expect(BackgroundSchedule.next(minutes: 180, after: at(29, "02:00"), calendar: calendar) == at(29, "03:00"))
        #expect(BackgroundSchedule.next(minutes: 180, after: at(29, "03:10"), calendar: calendar) == at(30, "03:00"))
    }
}

/// Transporte que falla siempre: sin red o con un error de Google.
struct FailingTransport: HTTPTransport {
    let status: Int?
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        guard let status else { throw HealthAPIError.network("sin conexión") }
        return (Data("{}".utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}

@Suite struct HistoryFailureTests {
    let now = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!

    func engine(status: Int?) throws -> SyncEngine {
        let db = try AppDatabase.inMemory()
        try db.updateConnection {
            $0.googleStatus = .active
            $0.connectedAt = self.now
            $0.backfillCompleted = true
        }
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: FailingTransport(status: status),
                                        tokens: tokens, sleep: { _ in })
        return SyncEngine(db: db, google: google, apple: nil, now: { now }, utcOffset: { 7200 })
    }

    /// Sin red, con Google caído o limitando peticiones, el tramo se reintenta siempre: nunca se salta.
    @Test(arguments: [nil, 503, 429] as [Int?]) func transientFailuresNeverSkipAChunk(status: Int?) async throws {
        let engine = try engine(status: status)
        for _ in 0..<5 {
            let s = await engine.importHistory()
            #expect(s.failures == 0 && s.googleDailyUntil == nil && s.googleEmptyChunks == 0 && s.lastError != nil)
        }
    }

    /// Un tramo que Google rechaza una y otra vez se salta al tercer intento para no bloquear el resto.
    @Test func aBrokenChunkIsSkippedAfterThreeFailures() async throws {
        let engine = try engine(status: 400)
        #expect(await engine.importHistory().failures == 1)
        #expect(await engine.importHistory().failures == 2)
        let s = await engine.importHistory()
        // Se salta solo ese tramo: la fase sigue abierta desde el anterior.
        #expect(s.failures == 0 && s.googleEmptyChunks == 1 && !s.googleDailyDone)
        #expect(s.googleDailyUntil == now.addingTimeInterval(-(175 + 90) * 86_400))
    }

    @Test func classifiesTransientErrors() {
        #expect(SyncEngine.isTransient(HealthAPIError.network("x")) && SyncEngine.isTransient(HealthAPIError.rateLimited(retryAfter: nil)))
        #expect(SyncEngine.isTransient(HealthAPIError.http(status: 502, message: nil)) && SyncEngine.isTransient(CancellationError()))
        #expect(SyncEngine.isTransient(NSError(domain: "com.apple.healthkit", code: 6)))
        #expect(!SyncEngine.isTransient(HealthAPIError.http(status: 400, message: nil)) && !SyncEngine.isTransient(HealthAPIError.decoding("x")))
    }
}

@Suite struct DayExtrasTests {
    let day = LocalDate(year: 2026, month: 9, day: 29)

    @Test func mapsNightDetailAndActivityByIntensity() throws {
        let points = """
        {"dataPoints":[
         {"dataSource":{"platform":"FITBIT"},"dailyHeartRateVariability":{"date":{"year":2026,"month":9,"day":29},"averageHeartRateVariabilityMilliseconds":52,"entropy":2.9}},
         {"dataSource":{"platform":"FITBIT"},"dailyOxygenSaturation":{"date":{"year":2026,"month":9,"day":29},"averagePercentage":96,"lowerBoundPercentage":93,"upperBoundPercentage":99,"standardDeviationPercentage":1.1}},
         {"dataSource":{"platform":"FITBIT"},"dailySleepTemperatureDerivations":{"date":{"year":2026,"month":9,"day":29},"nightlyTemperatureCelsius":33.9,"baselineTemperatureCelsius":33.5,"relativeNightlyStddev30dCelsius":"NaN"}},
         {"dataSource":{"platform":"FITBIT"},"respiratoryRateSleepSummary":{"sampleTime":{"physicalTime":"2026-09-29T05:00:00Z","utcOffset":"7200s"},"deepSleepStats":{"breathsPerMinute":13.8},"lightSleepStats":{"breathsPerMinute":14.9},"remSleepStats":{"breathsPerMinute":15.6}}},
         {"dataSource":{"platform":"FITBIT"},"heartRateVariability":{"sampleTime":{"physicalTime":"2026-09-28T22:30:00Z","utcOffset":"7200s"},"rootMeanSquareOfSuccessiveDifferencesMilliseconds":48.5}},
         {"dataSource":{"platform":"FITBIT"},"heartRateVariability":{"sampleTime":{"physicalTime":"2026-09-29T02:30:00Z","utcOffset":"7200s"},"rootMeanSquareOfSuccessiveDifferencesMilliseconds":61}},
         {"dataSource":{"platform":"HEALTH_KIT"},"heartRateVariability":{"sampleTime":{"physicalTime":"2026-09-29T03:00:00Z"},"rootMeanSquareOfSuccessiveDifferencesMilliseconds":99}},
         {"dataSource":{"platform":"FITBIT"},"oxygenSaturation":{"sampleTime":{"physicalTime":"2026-09-29T01:00:00Z","utcOffset":"7200s"},"percentage":95.5}},
         {"dataSource":{"platform":"FITBIT"},"dailyHeartRateZones":{"date":{"year":2026,"month":9,"day":29},"heartRateZones":[{"heartRateZoneType":"MODERATE","minBeatsPerMinute":"115","maxBeatsPerMinute":"137"},{"heartRateZoneType":"LIGHT","minBeatsPerMinute":"95","maxBeatsPerMinute":"114"}]}}
        ]}
        """
        let rollups = """
        {"rollupDataPoints":[
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"activeZoneMinutes":{"sumInFatBurnHeartZone":"12","sumInCardioHeartZone":"20","sumInPeakHeartZone":"4"}},
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"activeMinutes":{"activeMinutesRollupByActivityLevel":[{"activityLevel":"LIGHT","activeMinutesSum":"140"},{"activityLevel":"VIGOROUS","activeMinutesSum":"25"}]}},
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"timeInHeartRateZone":{"timeInHeartRateZones":[{"heartRateZone":"LIGHT","duration":"5400s"},{"heartRateZone":"PEAK","duration":"120s"}]}},
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"sedentaryPeriod":{"durationSum":"36000s"}},
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"activityLevel":{"activityLevelRollupsByActivityLevelType":[{"activityLevelType":"VERY_ACTIVE","totalDuration":"1800s"}]}},
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"activeEnergyBurned":{"kcalSum":640.5}},
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"heartRate":{"beatsPerMinuteAvg":71,"beatsPerMinuteMin":48,"beatsPerMinuteMax":172}},
         {"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"floors":{"countSum":"0"}}
        ]}
        """
        let p = try JSONDecoder().decode(ListDataPointsResponse.self, from: Data(points.utf8)).dataPoints!
        let r = try JSONDecoder().decode(RollUpResponse.self, from: Data(rollups.utf8)).rollupDataPoints!
        let out = GoogleMapping.dayExtras(hrv: p, spo2: p, temp: p, respSummary: p, hrvSamples: p, spo2Samples: p, zones: p, rollups: r)
        #expect(out.count == 1)
        let x = try #require(out.first)
        #expect(x.date == day && x.hrvEntropy == 2.9 && x.spo2Lower == 93 && x.spo2Upper == 99 && x.spo2Stddev == 1.1)
        #expect(x.tempBaselineC == 33.5 && x.tempStddevC == nil && abs((x.tempDeviation(nightlyC: 33.9) ?? 0) - 0.4) < 1e-9)
        #expect(x.respDeep == 13.8 && x.respLight == 14.9 && x.respRem == 15.6)
        // Las dos muestras de la noche (una antes de medianoche) van al día en que te levantas; la de HealthKit, fuera.
        #expect(x.hrvSamples?.map(\.v) == [48.5, 61] && x.spo2Samples?.count == 1)
        #expect(x.hrZones?.map(\.name) == ["LIGHT", "MODERATE"] && x.hrZones?.first?.max == 114)
        #expect(x.azmTotal == 36 && x.activeMinLight == 140 && x.activeMinModerate == 0 && x.activeMinTotal == 165)
        #expect(x.zoneMinutes == ["LIGHT": 90, "PEAK": 2] && x.sedentaryMin == 600 && x.levelMinutes == ["VERY_ACTIVE": 30])
        #expect(x.activeKcal == 640.5 && x.hrMin == 48 && x.hrAvg == 71 && x.hrMax == 172 && x.floors == nil)
        #expect(x.hasNight && x.hasDay)
    }

    @Test func mergingKeepsWhatDoesNotArriveAgain() throws {
        let db = try AppDatabase.inMemory()
        var a = DayExtras(date: day)
        a.azmFatBurn = 10
        a.hrvSamples = [DayExtras.Sample(t: Date(timeIntervalSince1970: 1_000), v: 50)]
        try db.mergeDayExtras([a])
        var b = DayExtras(date: day)
        b.azmFatBurn = 14
        b.sedentaryMin = 500
        try db.mergeDayExtras([b])
        let x = try #require(try db.dayExtras(on: day))
        #expect(x.azmFatBurn == 14 && x.sedentaryMin == 500 && x.hrvSamples?.first?.v == 50)
        #expect(try db.dayExtras(from: day.adding(days: -1), to: day).count == 1)
        #expect(try db.dayExtras(on: day.adding(days: 1)) == nil)
    }

    /// La sincronización normal los descarga y guarda; si un tipo falla o viene vacío, lo demás sigue.
    @Test func syncStoresExtras() async throws {
        let now = ISO8601DateFormatter().date(from: "2026-09-29T19:00:00Z")!
        let db = try AppDatabase.inMemory()
        try db.updateConnection {
            $0.googleStatus = .active
            $0.connectedAt = now
            $0.backfillCompleted = true
        }
        let transport = CannedTransport([
            "dataTypes/active-zone-minutes/dataPoints:dailyRollUp":
                #"{"rollupDataPoints":[{"civilStartTime":{"date":{"year":2026,"month":9,"day":29}},"activeZoneMinutes":{"sumInFatBurnHeartZone":"7"}}]}"#,
            "dataTypes/oxygen-saturation/dataPoints":
                #"{"dataPoints":[{"dataSource":{"platform":"FITBIT"},"oxygenSaturation":{"sampleTime":{"physicalTime":"2026-09-29T01:00:00Z","utcOffset":"7200s"},"percentage":96}}]}"#,
        ])
        let tokens = InMemoryTokenStore(TokenSet(accessToken: "a", refreshToken: "r", expiresAt: .distantFuture, scope: nil))
        let google = GoogleHealthClient(config: OAuthConfig(clientID: "c", reversedClientID: "r"), transport: transport, tokens: tokens, sleep: { _ in })
        let engine = SyncEngine(db: db, google: google, apple: nil, now: { now }, utcOffset: { 7200 })
        let report = await engine.sync(.pull)
        #expect(report.google.ok)
        let x = try #require(try db.dayExtras(on: LocalDate(year: 2026, month: 9, day: 29)))
        #expect(x.azmFatBurn == 7 && x.azmTotal == 7 && x.spo2Samples?.first?.v == 96)
    }

    @Test func demoDayIsStableAndComplete() {
        let start = Date(timeIntervalSince1970: 1_790_000_000)
        let a = DayExtras.demo(date: day, sleepStart: start, sleepEnd: start.addingTimeInterval(7 * 3600), hrv: 60, restingHR: 52, strain: 12)
        let b = DayExtras.demo(date: day, sleepStart: start, sleepEnd: start.addingTimeInterval(7 * 3600), hrv: 60, restingHR: 52, strain: 12)
        #expect(a == b && a.hasNight && a.hasDay && (a.hrvSamples?.count ?? 0) > 50 && (a.azmTotal ?? 0) > 0)
    }
}

actor HistoryProgress {
    var items: [HistoryImportState] = []
    func add(_ s: HistoryImportState) { items.append(s) }
}
