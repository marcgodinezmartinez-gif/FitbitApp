import SwiftUI
import UIKit
import MetricsKit

/// Capturas de CI (`scripts/screenshots.sh`). La app pone una a una las pantallas pedidas (`-RecuperaScreen today,sleep,today-claro…`) y las
/// recorre de arriba abajo. En cada página deja un fichero y espera a que el script, ya con la captura hecha, lo quite: un tiempo fijo no vale
/// para todas, y en los Mac con Intel el simulador tarda mucho más. El fichero dice qué se ve y por dónde va, para unir después las páginas
/// (`scripts/join_screenshots.py`).
///
/// Variantes, al final del nombre: `-claro` (tema claro) y `-grande` (letra muy grande).
@MainActor
@Observable
final class ScreenshotSignal {
    static let shared = ScreenshotSignal()
    /// El análisis de una carrera se calcula fuera del hilo principal: su pantalla avisa al terminar y desplazarse.
    static var runIsReady = false

    /// Cambia con cada pantalla: la app empieza de cero, como recién abierta.
    private(set) var turn = 0
    private(set) var bigText = AppModel.screenshotList.first?.contains("-grande") == true

    private static let ready = URL.temporaryDirectory.appending(path: "captura-lista")
    private static let finished = URL.temporaryDirectory.appending(path: "captura-fin")

    nonisolated static func base(_ name: String) -> String {
        name.replacingOccurrences(of: "-claro", with: "").replacingOccurrences(of: "-grande", with: "")
    }

    static func watch(_ model: AppModel) async {
        let names = AppModel.screenshotList
        guard !names.isEmpty else { return }
        for (i, name) in names.enumerated() {
            if i > 0 { await shared.show(name, model: model) }
            model.settings.theme = name.contains("-claro") ? .light : .dark
            await waitUntilCalm(model, isFirst: i == 0)
            await shared.shootPages(name)
            if Task.isCancelled { return }
        }
        try? Data().write(to: finished)
    }

    /// Deja la app como recién abierta en otra pantalla, sin volver a calcular los datos de ejemplo.
    private func show(_ name: String, model: AppModel) async {
        let previous = AppModel.screenshotScreen, screen = Self.base(name)
        Self.window?.rootViewController?.dismiss(animated: false)
        AppModel.screenshotScreen = screen
        Self.runIsReady = false
        bigText = name.contains("-grande")
        await model.prepareScreenshot(screen, previous: previous)
        turn += 1
    }

    /// Sin nada por cargar y con el hilo principal libre durante un rato seguido.
    private static func waitUntilCalm(_ model: AppModel, isFirst: Bool) async {
        guard let screen = AppModel.screenshotScreen else { return }
        let opensRun = screen == "run" || screen.hasPrefix("run-") || screen == "activity"
        // Los mapas tardan más en llegar.
        let seconds = isFirst || opensRun || screen == "runs-segments" ? 3.5 : 1.4
        func isLoaded() -> Bool {
            if screen.hasPrefix("onboarding") { return model.phase == .onboarding }
            guard model.phase == .ready, model.hasLoaded else { return false }
            if opensRun { return runIsReady }
            return !screen.hasPrefix("runs") || model.runs.hasLoaded
        }
        var calm = 0
        while Double(calm) * 0.2 < seconds, !Task.isCancelled {
            let start = ContinuousClock.now
            try? await Task.sleep(for: .milliseconds(200))
            let isLate = start.duration(to: .now) > .milliseconds(400)
            calm = isLoaded() && !isLate ? calm + 1 : 0
        }
    }

    // MARK: Recorrer la pantalla

    private func shootPages(_ name: String) async {
        let pages = AppModel.argument("-RecuperaPages").flatMap(Int.init) ?? 1
        let start = Self.mainScroll?.contentOffset.y ?? 0
        for page in 1...max(1, pages) {
            if page > 1 {
                guard Self.scrollDown() else { return }
                try? await Task.sleep(for: .milliseconds(700))
            }
            let offset = (Self.mainScroll?.contentOffset.y ?? start) - start
            let line = "\(name) \(page) \(Int(offset.rounded())) \(Int(Self.window?.bounds.height ?? 0))\n"
            guard (try? Data(line.utf8).write(to: Self.ready, options: .atomic)) != nil else { return }
            while FileManager.default.fileExists(atPath: Self.ready.path), !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        }
    }

    /// Baja lo que se ve entre la barra de arriba y la de pestañas; `false` si ya estaba al final.
    private static func scrollDown() -> Bool {
        guard let scroll = mainScroll, let window else { return false }
        let end = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
        let next = min(end, scroll.contentOffset.y + window.bounds.height - 260)
        guard next > scroll.contentOffset.y + 4 else { return false }
        scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: next), animated: false)
        return true
    }

    private static var window: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow)
    }

    /// La lista o el desplazamiento vertical más grande de la pantalla que está encima.
    private static var mainScroll: UIScrollView? {
        var top = window?.rootViewController
        while let next = top?.presentedViewController { top = next }
        func scrolls(in view: UIView) -> [UIScrollView] {
            guard !view.isHidden, view.alpha > 0.01 else { return [] }
            var found: [UIScrollView] = []
            if let scroll = view as? UIScrollView, !(scroll is UITextView), scroll.contentSize.width <= scroll.bounds.width + 1 { found.append(scroll) }
            for child in view.subviews { found += scrolls(in: child) }
            return found
        }
        guard let view = top?.viewIfLoaded else { return nil }
        return scrolls(in: view).max { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }
    }
}

/// En las capturas, cada pantalla empieza de cero y con el tamaño de letra pedido; en uso normal no cambia nada.
struct ScreenshotVariant: ViewModifier {
    func body(content: Content) -> some View {
        if AppModel.screenshotList.isEmpty {
            content
        } else {
            content
                .id(ScreenshotSignal.shared.turn)
                .dynamicTypeSize(ScreenshotSignal.shared.bigText ? .accessibility2 : .large)
        }
    }
}

/// Pantallas que las capturas abren directamente, sin pasar por las que llevan a ellas.
struct ScreenshotRoot: View {
    let screen: String
    @Environment(AppModel.self) private var model

    static let screens: Set<String> = ["journal", "journal-questions", "sources", "settings", "coach-settings", "privacy", "calculate", "shoes",
                                       "start-workout", "finish-workout", "runs-plan", "runs-library", "runs-all", "runs-zones", "goal-editor", "panel-editor",
                                       "metric", "plan-editor", "chat", "widgets"]

    var body: some View {
        switch screen {
        case "start-workout": StartWorkoutView()
        case "finish-workout": FinishWorkoutView(finished: LiveWorkout.Finished(kind: .running, start: Date().addingTimeInterval(-2400), end: Date()))
        case "goal-editor": GoalRaceEditor(goal: model.runs.goal)
        case "panel-editor": DashboardEditor()
        case "plan-editor": WeeklyPlanEditor(plan: model.weeklyPlan)
        case "widgets": WidgetGallery()
        default: NavigationStack { pushed.detailDestinations() }
        }
    }

    @ViewBuilder private var pushed: some View {
        switch screen {
        case "journal": if let day = model.output?.current?.date { JournalView(date: day.adding(days: -1)) }
        case "journal-questions": JournalQuestionsSettings()
        case "sources": SourcesView()
        case "settings": SettingsView()
        case "coach-settings": CoachSettingsView()
        case "privacy": PrivacyView()
        case "calculate": HowWeCalculateView()
        case "shoes": ShoesView()
        case "chat": CoachChatView(threadID: nil)
        case "runs-plan": PlanView().task { await model.runs.refresh(model: model) }
        case "runs-library": WorkoutLibraryView().task { await model.runs.refresh(model: model) }
        case "runs-all": AllRunsView().task { await model.runs.refresh(model: model) }
        case "runs-zones": RunZonesView(runs: model.runs).task { await model.runs.refresh(model: model) }
        default: MetricTrendView(metric: .hrv)
        }
    }
}
