import SwiftUI
import UIKit
import MetricsKit
import Insights
import SyncKit

/// «Hoy»: una esfera y un consejo que explican el día en diez segundos (doc. 11 §4).
struct TodayView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var showAnalysis = false
    @State private var menuRoute: DetailRoute?
    @State private var showStartWorkout = false
    @State private var finishedWorkout: LiveWorkout.Finished?
    @State private var strengthWorkout: LiveWorkout.Finished?
    @State private var showStrengthLog = false
    @State private var strengthActivity: FusedActivity?
    @State private var scrollTarget: String?

    var body: some View {
        ScrollViewReader { proxy in
            content
                .onChange(of: scrollTarget) { _, target in
                    if let target { withAnimation { proxy.scrollTo(target, anchor: .top) } }
                }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if model.selectedDate == nil, let notice = BuildExpiry.current?.notice(today: today) {
                    StateCard(symbol: "hourglass", title: notice.title, message: notice.message, actionTitle: "Abrir TestFlight") {
                        if let url = URL(string: "itms-beta://") { openURL(url) }
                    }
                }
                if let p = model.importProgress, model.output != nil {
                    ImportProgressCard(progress: p)
                }
                if let session = model.liveWorkout.session {
                    LiveWorkoutBanner(session: session) { finished in
                        if finished.kind.isStrength { strengthWorkout = finished } else { finishedWorkout = finished }
                    }
                }
                if model.connection.needsReconnecting, !model.settings.demoMode, model.displayedCycle != nil {
                    ReconnectCard()
                } else if let message = model.syncMessage {
                    StateCard(symbol: "exclamationmark.arrow.triangle.2.circlepath", title: "Sincronización incompleta", message: message, tint: Palette.recoveryMedium)
                }
                if let cycle = model.displayedCycle {
                    DayContent(cycle: cycle, showAnalysis: $showAnalysis)
                } else if !model.hasLoaded {
                    TodaySkeleton()
                } else if model.output == nil && model.isSyncing {
                    if let p = model.importProgress {
                        ImportProgressCard(progress: p)
                    } else {
                        StateCard(symbol: "arrow.triangle.2.circlepath", title: "Importando tus datos",
                                  message: "Estamos descargando tu historial de la Fitbit Air y del Apple Watch. Puede tardar un minuto.")
                    }
                } else {
                    EmptyToday()
                }
            }
            .padding(.horizontal, Metrics.page)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .refreshable { await model.sync(.pull) }
        .modifier(DayNavigation())
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { actions }
        }
        .modifier(ProfileButton(opensAtStart: AppModel.opensProfile))
        .detailDestinations()
        .navigationDestination(item: $menuRoute) { route in DetailDestination(route: route) }
        .task(id: model.dataVersion) {
            openScreenshotScreen()
            // El plan, para la propuesta de hoy, aunque aún no se haya abierto Correr (el de ejemplo se hace al analizar las
            // carreras de ejemplo).
            if model.settings.demoMode {
                await model.runs.refresh(model: model)
            } else {
                model.runs.loadPlanIfNeeded(model: model)
                await model.runs.adoptWatch(model: model)
            }
        }
        .sheet(isPresented: $showAnalysis) {
            if let date = model.displayedCycle?.date {
                DayAnalysisView(date: date)
            }
        }
        .sheet(isPresented: $showStartWorkout) { StartWorkoutView() }
        .sheet(item: $finishedWorkout) { f in FinishWorkoutView(finished: f) }
        .sheet(item: $strengthWorkout) { f in StrengthLogView(activity: nil, start: f.start, end: f.end) }
        .sheet(isPresented: $showStrengthLog) { StrengthLogView(activity: nil) }
        .sheet(item: $strengthActivity) { a in StrengthLogView(activity: a) }
    }

    /// Lo que se puede hacer desde Hoy.
    private var actions: some View {
        Menu {
            Button("Empezar entrenamiento", systemImage: "play.circle") { showStartWorkout = true }
                .disabled(model.liveWorkout.isRunning)
            Button("Registrar fuerza", systemImage: "dumbbell") { showStrengthLog = true }
            Button("Respiración guiada", systemImage: "wind") { model.showBreathing = true }
            Button("Plan semanal", systemImage: "checklist") { menuRoute = .weeklyPlan }
            Divider()
            Button("Diario de ayer", systemImage: "book.closed") {
                menuRoute = .journal((model.displayedCycle?.date ?? today).adding(days: model.isShowingToday ? -1 : 0))
            }
            Button("Fuentes de datos", systemImage: "antenna.radiowaves.left.and.right") { menuRoute = .sources }
        } label: {
            Image(systemName: "plus")
        }
        .accessibilityLabel("Acciones")
    }

    private var today: LocalDate { LocalDate(Date(), utcOffsetSeconds: TimeZone.current.secondsFromGMT()) }

    /// En las capturas automáticas de CI, abre la pantalla pedida por argumento.
    private func openScreenshotScreen() {
        guard let screen = AppModel.screenshotScreen, let output = model.output, let cycle = output.current, menuRoute == nil else { return }
        switch screen {
        case "recovery": menuRoute = .recovery(cycle.date)
        case "sleep": menuRoute = .sleep(output.cycles.last(where: { $0.sleep != nil })?.date ?? cycle.date)
        case "strain": menuRoute = .strain(cycle.date)
        case "health": menuRoute = .health(cycle.date)
        case "activity":
            let runs = output.cycles.reversed().flatMap(\.activities).filter { $0.activity.kind.isRun }
            if let run = runs.first { menuRoute = .activity(run.id) }
        case "analysis": showAnalysis = true
        case "plan": menuRoute = .weeklyPlan
        case "alarm": menuRoute = .sleep(output.cycles.last(where: { $0.sleep != nil })?.date ?? cycle.date)
        case "vo2": menuRoute = .health(cycle.date)
        case "breathing": model.showBreathing = true
        case "panel": scrollTarget = "panel"
        case "workout":
            if !model.liveWorkout.isRunning { model.liveWorkout.start(kind: .running, dayStrain: cycle.strain.strain, target: cycle.target) }
        case "strength":
            strengthActivity = output.fusedActivities.last { $0.kind.isStrength }
        default: break
        }
    }
}

/// Al abrir la app, hasta que termina el primer cálculo: el hueco de la esfera y de las primeras tarjetas.
struct TodaySkeleton: View {
    var body: some View {
        VStack(spacing: Metrics.gap) {
            Dial(progress: nil, color: Palette.textSecondary, ticks: 200, major: 20) { _ in EmptyView() }
                .frame(maxWidth: 380).padding(.horizontal, 20).padding(.vertical, 14)
            Skeleton(height: 150)
            Skeleton(height: 220)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preparando tu día")
    }
}

/// Barra de la primera importación: los datos aparecen por fases (noches y vitales, últimos 14 días y el resto).
struct ImportProgressCard: View {
    let progress: ImportProgress

    var body: some View {
        Card {
            SectionHeader(title: "Importando tu historial", trailing: "\(Int((progress.fraction * 100).rounded())) %", symbol: "arrow.down.circle")
            ProgressMeter(progress: progress.fraction, color: Palette.accent)
            Text("\(progress.phase) · 6 meses de la Fitbit Air y del Apple Watch. Puedes usar la app mientras tanto.")
                .font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .animation(.snappy, value: progress.fraction)
    }
}

struct DayContent: View {
    @Environment(AppModel.self) private var model
    let cycle: CycleMetrics
    @Binding var showAnalysis: Bool

    var body: some View {
        // Sin la noche, lo que sale de ella (el consejo, los vitales, el estrés, la hora de acostarse) aún no puede decir nada.
        let waiting = cycle.missingNight == .all && cycle.isWaitingForNight(now: AppModel.now)
        VStack(alignment: .leading, spacing: Metrics.gap) {
            DayDial(cycle: cycle)
            if case .calibrating(let n, let needed) = cycle.recovery.status {
                StateCard(symbol: "hourglass", title: "Estamos conociendo tu cuerpo",
                          message: "Llevamos \(n) de \(needed) noches. La recuperación se afina con cada noche que duermes con la pulsera.")
            }
            if cycle.missingNight != nil, model.importProgress == nil { MissingNightCard(cycle: cycle) }
            if !waiting { FocusCard(cycle: cycle, showAnalysis: $showAnalysis) }
            if model.selectedDate == nil { PlanAdjustmentsCard(runs: model.runs, todayOnly: true) }
            WeekCard()
            if DayCard.hasContent(cycle) { DayCard(cycle: cycle) }
            if !waiting { VitalsCard(cycle: cycle) }
            if model.isShowingToday, let progress = model.planProgress {
                WeeklyPlanCard(progress: progress)
            }
            DashboardSection(date: cycle.date)
                .id("panel")
            SourcesLine()
        }
    }
}

/// Falta la noche de hoy, o sus vitales: qué pasa y qué puedes hacer. Mientras se ve, vuelve a mirar sola.
struct MissingNightCard: View {
    @Environment(AppModel.self) private var model
    let cycle: CycleMetrics
    @State private var openedGoogleHealthAt: Date?

    var body: some View {
        switch model.connection.googleStatus {
        case .active:
            if let note = MissingNightNote.make(for: cycle, lastUpload: model.connection.deviceLastSyncAt,
                                                searching: model.isLookingForNight && isExpected, now: AppModel.now,
                                                utcOffsetSeconds: TimeZone.current.secondsFromGMT()) {
                Callout(symbol: "moon.zzz.fill", title: note.title, message: note.message, tint: Palette.sleep, isWorking: note.isSearching) {
                    AdaptiveRow(alignment: .center, spacing: 10) {
                        if note.offersGoogleHealth {
                            Button("Abrir Google Health") {
                                openedGoogleHealthAt = Date()
                                if let url = URL(string: "https://www.fitbit.com/in-app/today") { UIApplication.shared.open(url) }
                            }
                            .buttonStyle(.primary)
                        }
                        Button("Ver ayer") { withAnimation(.snappy) { model.shiftDay(-1) } }
                            .buttonStyle(.bordered)
                    }
                    .padding(.top, 10)
                }
                .task(id: openedGoogleHealthAt) { await lookAgain() }
            }
        case .needsReauth, .revoked: EmptyView() // Lo dice, con su botón, la tarjeta de arriba.
        case .disconnected:
            ConnectGoogleCard()
        }
    }

    /// Aún es pronto para darla por perdida, o acabas de abrir Google Health para que llegue.
    private var isExpected: Bool {
        model.isWaitingForNight || openedGoogleHealthAt.map { Date().timeIntervalSince($0) < 30 * 60 } == true
    }

    /// La pulsera envía la noche al abrir Google Health, y Google tarda unos minutos en calcular el sueño.
    private func lookAgain() async {
        for seconds in [45, 60, 60, 120, 180, 300, 300, 600] {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, isExpected, model.output?.current?.missingNight != nil else { return }
            await model.sync(.open, quietly: true)
        }
    }
}

/// Google ha dejado de dar permiso: se dice arriba del todo, con el botón que lleva a arreglarlo.
struct ReconnectCard: View {
    var body: some View {
        Callout(symbol: "link", title: "Vuelve a conectar Google Health",
                message: "La app se ha quedado sin permiso de Google y, sin él, no llega nada de la pulsera. Solo hay que volver a entrar.",
                tint: Palette.recoveryLow) {
            NavigationLink(value: DetailRoute.sources) { Text("Volver a conectar") }
                .buttonStyle(.primary)
                .padding(.top, 10)
        }
    }
}

/// Sin Google Health conectado: cómo conectarlo o probar la app con datos de ejemplo.
struct ConnectGoogleCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: Metrics.gap) {
            StateCard(symbol: "link", title: "Conecta tu Fitbit Air",
                      message: "Vincula Google Health para ver tu sueño, recuperación y carga. También puedes probar la app con datos de demostración.")
            NavigationLink(value: DetailRoute.sources) {
                Label("Fuentes de datos", systemImage: "antenna.radiowaves.left.and.right").frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary)
            Button { Task { await model.setDemoMode(true) } } label: { Text("Probar con datos de demostración").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
        }
        .controlSize(.large)
    }
}

struct EmptyToday: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 16) {
            if model.connection.googleStatus != .active && !model.settings.demoMode {
                ConnectGoogleCard()
            } else {
                StateCard(symbol: "moon.zzz", title: "Sin datos todavía",
                          message: "Duerme con la Fitbit Air y sincroniza Google Health. En cuanto haya una noche, verás aquí tu día.")
            }
        }
    }
}
