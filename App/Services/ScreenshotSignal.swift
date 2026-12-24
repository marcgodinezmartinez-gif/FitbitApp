import Foundation

/// Capturas de CI: la app deja un fichero cuando la pantalla pedida ya está puesta, y `scripts/screenshots.sh` la captura entonces. Un tiempo
/// fijo no vale para todas: en los Mac con Intel, el simulador tarda mucho más.
@MainActor
enum ScreenshotSignal {
    /// El análisis de una carrera se calcula fuera del hilo principal: su pantalla avisa al terminar y desplazarse.
    static var runIsReady = false

    static func watch(_ model: AppModel) async {
        guard let screen = AppModel.screenshotScreen else { return }
        let opensRun = screen == "run" || screen.hasPrefix("run-") || screen == "activity"
        func isLoaded() -> Bool {
            if screen == "onboarding" { return model.phase == .onboarding }
            guard model.phase == .ready, model.hasLoaded else { return false }
            if opensRun { return runIsReady }
            return !screen.hasPrefix("runs") || model.runs.hasLoaded
        }
        // Tres segundos seguidos sin nada por cargar y con el hilo principal libre.
        var calm = 0
        while calm < 15, !Task.isCancelled {
            let start = ContinuousClock.now
            try? await Task.sleep(for: .milliseconds(200))
            let isLate = start.duration(to: .now) > .milliseconds(400)
            calm = isLoaded() && !isLate ? calm + 1 : 0
        }
        try? Data().write(to: URL.temporaryDirectory.appending(path: "captura-lista"))
    }
}
