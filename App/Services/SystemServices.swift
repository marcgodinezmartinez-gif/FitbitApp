import Foundation
import BackgroundTasks
import UserNotifications
import WidgetKit
import MetricsKit
import Store
import SyncKit

/// Tareas en segundo plano (ADR 007): refresco matinal tras tu hora de despertar y revisión nocturna cargando.
enum BackgroundSync {
    static var refreshID: String { (Bundle.main.bundleIdentifier ?? "recupera") + ".refresh" }
    static var nightlyID: String { (Bundle.main.bundleIdentifier ?? "recupera") + ".nightly" }

    @MainActor
    static func register(model: AppModel) {
        // En la cola principal: el manejador hereda el aislamiento de @MainActor de esta función.
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: refreshID, using: .main) { task in
            run(task, reason: .background, model: model)
        }
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: nightlyID, using: .main) { task in
            run(task, reason: .nightly, model: model)
        }
    }

    private static func run(_ task: BGTask, reason: SyncReason, model: AppModel) {
        let end = TaskEnd(task)
        let work = Task { @MainActor in
            // iOS puede abrir la app solo para esto, sin pantalla: hay que leer antes los ajustes. Y la siguiente se deja programada ya, por si
            // corta esta a medias.
            if model.phase == .loading { model.reloadState() }
            guard model.settings.onboardingCompleted else { return end.finish(success: true) }
            schedule(usualWakeMinutes: model.profile.usualWakeMinutes)
            await model.sync(reason, awaitReports: true)
            // Por la noche (cargando y con Wi-Fi) avanza también el historial completo.
            if reason == .nightly { await model.importHistoryInBackground(budget: 8 * 60) }
            schedule(usualWakeMinutes: model.profile.usualWakeMinutes, waitingForNight: model.isWaitingForNight)
            end.finish(success: !Task.isCancelled)
        }
        // iOS avisa unos segundos antes de cortar. La noche, que es lo primero que se pide, ya está guardada. Se espera a que lo que quedaba
        // la enseñe y deje programado el siguiente refresco: al darla por terminada, iOS puede suspender la app. Pero no más de esos segundos.
        task.expirationHandler = {
            work.cancel()
            Task { @MainActor in
                await model.stopSync()
                await work.value
                end.finish(success: false)
            }
            Task {
                try? await Task.sleep(for: .seconds(4))
                end.finish(success: false)
            }
        }
    }

    /// Da la tarea por terminada una sola vez, acabe a tiempo o la corte iOS.
    private final class TaskEnd: @unchecked Sendable {
        private let lock = NSLock()
        private var task: BGTask?

        init(_ task: BGTask) { self.task = task }

        func finish(success: Bool) {
            let pending = lock.withLock {
                defer { task = nil }
                return task
            }
            pending?.setTaskCompleted(success: success)
        }
    }

    /// Programa el refresco de la mañana y la revisión de las 3:00 (iOS decide el momento exacto).
    static func schedule(usualWakeMinutes: Int, waitingForNight: Bool = false, now: Date = Date()) {
        let refresh = BGAppRefreshTaskRequest(identifier: refreshID)
        refresh.earliestBeginDate = BackgroundSchedule.nextRefresh(now: now, usualWakeMinutes: usualWakeMinutes, waitingForNight: waitingForNight)
        try? BGTaskScheduler.shared.submit(refresh)

        let nightly = BGProcessingTaskRequest(identifier: nightlyID)
        nightly.requiresExternalPower = true
        nightly.requiresNetworkConnectivity = true
        nightly.earliestBeginDate = BackgroundSchedule.next(minutes: 3 * 60, after: now)
        try? BGTaskScheduler.shared.submit(nightly)
    }
}

/// Avisos locales (doc. 11 §8). No hay servidor: solo se emiten al sincronizar en primer o segundo plano.
enum LocalNotifications {
    /// Ya dijiste que no: iOS no lo vuelve a preguntar.
    static func wasDenied() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }

    static func requestAuthorization() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
    }

    static func deliver(_ list: [PlannedNotification]) {
        for n in list {
            let content = UNMutableNotificationContent()
            content.title = n.title
            content.body = n.body
            content.sound = .default
            content.threadIdentifier = n.id
            if n.id == "NOT-09" { content.userInfo = ["route": "breathing"] }
            let request = UNNotificationRequest(identifier: n.key, content: content, trigger: nil)
            UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
        }
    }

    static func cancelBedtime() {
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["NOT-02"])
    }

    /// NOT-02 · recordatorio de la hora de acostarse (30 min antes). Sustituye al que hubiera.
    static func scheduleBedtime(at bedtimeMinutes: Int, body: String) {
        let reminder = ((bedtimeMinutes - 30) % 1440 + 1440) % 1440
        var components = DateComponents()
        components.hour = reminder / 60
        components.minute = reminder % 60
        let content = UNMutableNotificationContent()
        content.title = "Hora de ir preparándote"
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: "NOT-02", content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }

    /// Quita los avisos programados y los que sigan en el centro de notificaciones (al borrar los datos: llevan cifras tuyas).
    static func removeAll() {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
    }
}

/// Abre la pantalla que corresponde al tocar un aviso (p. ej. NOT-09 → respiración guiada) y muestra los avisos con la app abierta.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    weak var model: AppModel?

    @MainActor
    static func install(model: AppModel) {
        shared.model = model
        UNUserNotificationCenter.current().delegate = shared
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let route = response.notification.request.content.userInfo["route"] as? String
        await MainActor.run {
            if route == "breathing" { self.model?.showBreathing = true }
        }
    }
}

/// Instantánea para los *widgets* en el contenedor del App Group (doc. 08 §3).
enum SharedSnapshot {
    static var groupID: String? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "RecuperaAppGroup") as? String, !id.contains("$(") else { return nil }
        return id
    }

    static var url: URL? {
        groupID.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }?
            .appendingPathComponent("widget-snapshot.json")
    }

    static func write(_ snapshot: WidgetSnapshot) {
        guard let url else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        // Se vuelve a escribir solo: no hace falta en la copia de iCloud. Al reescribir el fichero, la marca se pierde.
        url.excludeFromBackup(true)
        WidgetCenter.shared.reloadAllTimelines()
    }

    static func clear() {
        if let url { try? FileManager.default.removeItem(at: url) }
        WidgetCenter.shared.reloadAllTimelines()
    }
}

extension URL {
    /// Dentro o fuera de la copia de seguridad del iPhone (iCloud u ordenador).
    func excludeFromBackup(_ excluded: Bool) {
        var url = self
        var values = URLResourceValues()
        values.isExcludedFromBackup = excluded
        try? url.setResourceValues(values)
    }
}

/// «Exportar mis datos» (RF-PRI-01): un .zip con un fichero por tabla, creado con `NSFileCoordinator`.
enum DataExport {
    private static let prefix = "Recupera-"

    static func makeArchive(of db: AppDatabase) throws -> URL {
        let fm = FileManager.default
        removeLeftovers(ending: ".zip")
        let stamp = ISO8601DateFormatter().string(from: Date()).prefix(10)
        let folder = fm.temporaryDirectory.appendingPathComponent("\(prefix)\(stamp)", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        try db.export(to: folder)
        let readme = """
        Exportación de Recupera (\(stamp)).

        Un fichero por cada tabla de la app: JSON y, para lo que va minuto a minuto o segundo a segundo, CSV.
        - hr_minute.csv y hr_sample.csv: pulso por minuto y, en los entrenos, por muestra.
        - activity_minute.csv: pasos y metros por minuto.
        - route_point.csv: rutas de los entrenos (latitud, longitud, altitud, velocidad y precisión).
        - activity_metric_sample.csv: cadencia, potencia y demás series de cada entreno.
        - activity.json, sleep_session.json y vitals.json: lo que llega de Google y de Salud.
        - cycle_metrics.json, fused_activity.json y run_summary.json: lo que calcula la app.
        - journal_answer.json, activity_annotation.json y app_state.json: tu diario, tus notas y tus ajustes.

        Las horas (minute, ts, start_ts, end_ts…) son segundos desde el 1 de enero de 1970, en hora UTC.
        No incluye los permisos de Google ni las claves de la IA.
        """
        try Data(readme.utf8).write(to: folder.appendingPathComponent("LEEME.txt"))

        var archive: URL?
        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [.forUploading], error: &coordinationError) { zipURL in
            let destination = fm.temporaryDirectory.appendingPathComponent("\(prefix)\(stamp).zip")
            do {
                try fm.copyItem(at: zipURL, to: destination)
                archive = destination
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        guard let archive else { throw CocoaError(.fileWriteUnknown) }
        return archive
    }

    /// Lo exportado en otras ocasiones (también los GPX compartidos): son copias de tus datos, y iOS tarda días en borrarlas.
    static func removeLeftovers(ending: String = "") {
        let fm = FileManager.default
        for url in (try? fm.contentsOfDirectory(at: fm.temporaryDirectory, includingPropertiesForKeys: nil)) ?? []
        where url.lastPathComponent.hasPrefix(prefix) && (ending.isEmpty || url.lastPathComponent.hasSuffix(ending)) {
            try? fm.removeItem(at: url)
        }
    }
}
