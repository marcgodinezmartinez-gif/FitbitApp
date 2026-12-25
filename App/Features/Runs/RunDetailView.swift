import SwiftUI
import MetricsKit
import Insights
import Store
import RunKit
import CoachKit

/// Las tres partes de una carrera: cómo fue, cómo la corriste y cómo respondió tu cuerpo.
enum RunDetailSection: String, CaseIterable, Identifiable {
    case summary, pace, body

    var id: String { rawValue }

    var label: String {
        switch self {
        case .summary: return "Resumen"
        case .pace: return "Ritmo"
        case .body: return "Cuerpo"
        }
    }

    /// Dónde está cada tarjeta que piden las capturas («run-charts», «run-form»…).
    init?(card: String) {
        switch card {
        case "ai": self = .summary
        case "charts", "splits", "intervals", "segments": self = .pace
        case "form": self = .body
        default: return nil
        }
    }
}

/// Análisis completo de una carrera con todo lo que dan el Apple Watch y la Fitbit Air (doc. 18 §5): la ruta y las tres cifras que importan, lo
/// que tuvo de especial y, debajo, tres apartados cortos. Nunca se envían coordenadas a la IA.
struct RunDetailView: View {
    let runID: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var loaded: LoadedRun?
    @State private var loading = true
    @State private var route: RunRoute?
    @State private var section: RunDetailSection = .summary
    @State private var mapMetric: RouteColorMetric = .pace
    @State private var chartMetric: RunChartMetric = .pace
    @State private var byDistance = true
    @State private var showMap = false
    // Aquí y no en su tarjeta: al cambiar de apartado no se pierden.
    @State private var report = RunReportState()
    @State private var rpe: Double?
    @State private var confirmDelete = false
    @State private var gpxURL: URL?

    var run: FusedActivity? { model.runs.run(runID) ?? model.output?.fusedActivities.first { $0.id == runID } }

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if let run {
                    ScrollView { content(run) }
                } else {
                    ContentUnavailableView("Carrera no encontrada", systemImage: "figure.run")
                }
            }
            .screenBackground()
            .navigationTitle(run?.name ?? "Carrera")
            .navigationSubtitle(run.map(moment) ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let url = gpxURL {
                    ToolbarItem(placement: .topBarTrailing) {
                        ShareLink(item: url) { Image(systemName: "square.and.arrow.up") }
                            .accessibilityLabel("Exportar GPX")
                    }
                }
            }
            .task(id: "\(runID)-\(model.dataVersion)") { await load(proxy) }
            .fullScreenCover(isPresented: $showMap) {
                if let route { RunMapView(title: run?.name ?? "Carrera", route: route, metric: $mapMetric) }
            }
            // La ruta y la gráfica enseñan siempre la misma medida.
            .onChange(of: chartMetric) { _, new in
                if let same = RouteColorMetric(rawValue: new.rawValue), route?.metrics.contains(same) == true { mapMetric = same }
            }
            .onChange(of: mapMetric) { _, new in
                if let same = RunChartMetric(rawValue: new.rawValue) { chartMetric = same }
            }
        }
    }

    private func content(_ run: FusedActivity) -> some View {
        let summary = model.runs.summary(runID)
        return VStack(alignment: .leading, spacing: Metrics.gap) {
            RunHero(run: run, figures: RunFigures(run: run, summary: summary, analysis: loaded?.analysis), route: route,
                    expectsRoute: loading && summary?.startLat != nil, metric: $mapMetric) { showMap = true }
            if let loaded {
                RunHighlights(peers: RunPeers(of: summary, in: model.runs.history), me: summary, history: model.runs.history, spike: spike(run))
                Picker("Apartado", selection: $section.animation(.snappy)) {
                    ForEach(RunDetailSection.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.large)
                .padding(.vertical, 4)
                part(run, loaded)
            } else if loading {
                RunLoading()
            } else {
                StateCard(symbol: "exclamationmark.triangle", title: "No se pudo analizar", message: "Faltan los datos de esta carrera.")
            }
            if run.primary.source == .manual && !model.settings.demoMode { deleteButton }
        }
        .padding(.horizontal, Metrics.page)
        .padding(.bottom, 24)
    }

    @ViewBuilder
    private func part(_ run: FusedActivity, _ loaded: LoadedRun) -> some View {
        switch section {
        case .summary: RunSummarySection(run: run, analysis: loaded.analysis, report: $report, rpe: $rpe)
        case .pace: RunPaceSection(loaded: loaded, route: route, metric: $chartMetric, byDistance: $byDistance)
        case .body: RunBodySection(run: run, loaded: loaded)
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) { confirmDelete = true } label: { Text("Borrar esta actividad").frame(maxWidth: .infinity) }
            .buttonStyle(.bordered).controlSize(.large).padding(.top, 8)
            .confirmationDialog("¿Borrar esta actividad?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Borrar", role: .destructive) {
                    Task {
                        await model.deleteManualActivity(id: runID)
                        dismiss()
                    }
                }
            }
    }

    /// «Jueves 24 de diciembre · 18:30»; si es de otro año, corta y con el año.
    private func moment(_ run: FusedActivity) -> String {
        let offset = run.primary.utcOffsetSeconds, today = model.runs.today
        let day = LocalDate(run.start, utcOffsetSeconds: offset)
        let date = day.year == today.year ? Format.longDate(day) : RunFormat.shortDate(day, today: today)
        return "\(date) · \(Format.clock(run.start, utcOffsetSeconds: offset))"
    }

    private func load(_ proxy: ScrollViewProxy) async {
        guard let run else { loading = false; return }
        if model.runs.summaries.isEmpty { await model.runs.refresh(model: model) }
        loaded = await model.runs.load(run, model: model)
        if let loaded, !loaded.input.route.isEmpty {
            gpxURL = gpxFile(loaded)
            let ready = RunRoute(route: loaded.input.route, series: loaded.series)
            withAnimation(.easeOut(duration: 0.4)) { route = ready }
        }
        loading = false
        // Capturas de CI: abre el apartado de la tarjeta pedida («run-charts» → «charts») y se desplaza hasta ella.
        guard let screen = AppModel.screenshotScreen else { return }
        if screen.hasPrefix("run-") {
            let card = String(screen.dropFirst(4))
            if let wanted = RunDetailSection(card: card) { section = wanted }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            proxy.scrollTo(card, anchor: .top)
        }
        ScreenshotSignal.runIsReady = true
    }

    /// Si esta carrera fue bastante más larga que la más larga de los 30 días anteriores.
    private func spike(_ run: FusedActivity) -> SessionSpike? {
        guard let summary = model.runs.summary(run.id) else { return nil }
        return InjuryRisk.spikes(runs: model.runs.summaries, since: summary.date).first { $0.runID == run.id && $0.level != .returning }
    }

    /// GPX en un fichero temporal para compartirlo.
    private func gpxFile(_ loaded: LoadedRun) -> URL? {
        let date = LocalDate(loaded.input.activity.start, utcOffsetSeconds: loaded.input.activity.primary.utcOffsetSeconds)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Recupera-\(date.isoString).gpx")
        let text = GPXWriter.gpx(name: loaded.input.activity.name, route: loaded.input.route, series: loaded.series)
        do { try text.write(to: url, atomically: true, encoding: .utf8) } catch { return nil }
        return url
    }
}

private extension Format {
    /// Lo que cambia algo, con su signo. Si redondea a cero, sin él: «−0» no dice nada.
    static func change(_ v: Double, digits: Int = 0) -> String {
        let scale = pow(10, Double(digits)), rounded = (v * scale).rounded() / scale
        return rounded == 0 ? decimal(0, digits: digits) : signed(rounded, digits: digits)
    }
}

/// Esta carrera entre las parecidas: las de la misma zona o, si no hay, las de la misma distancia.
private struct RunPeers {
    let me: RunSummary
    /// De la más reciente a la más antigua.
    let runs: [RunSummary]

    init?(of run: RunSummary?, in history: RunHistory) {
        guard let run else { return nil }
        let similar = history.similar(to: run, limit: 5)
        guard !similar.isEmpty else { return nil }
        me = run
        runs = similar
    }

    func mean(_ value: (RunSummary) -> Double?) -> Double? { Stats.mean(runs.compactMap(value)) }

    /// Entre qué valores se mueven. Con menos de tres carreras aún no es una costumbre.
    func range(_ value: (RunSummary) -> Double?) -> ClosedRange<Double>? {
        let values = runs.compactMap(value)
        guard values.count >= 3, let low = values.min(), let high = values.max(), high > low else { return nil }
        return low...high
    }
}

/// Una cifra de esta carrera, dónde cae entre las de las parecidas y la media de ellas.
private struct PeerMeasure: View {
    let name: String
    let value: Double?
    var unit: String? = nil
    let peers: RunPeers?
    let key: (RunSummary) -> Double?
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    var caption = "en las parecidas"

    var body: some View {
        Measure(name: name, value: value.map(format), unit: unit, note: peers?.mean(key).map { "\(format($0)) \(caption)" }) {
            if let value, let band = peers?.range(key) { RangeMeter(value: value, band: band) }
        }
    }
}

// MARK: - La cabecera

/// Las cifras de la cabecera: las del análisis o, mientras llega, las que ya se sabían.
private struct RunFigures {
    struct Detail: Identifiable {
        let name: String
        let value: String
        let unit: String
        var id: String { name }
    }

    let distanceM: Double
    let movingS: Double
    let pace: Double?
    /// Las que acompañan a las tres grandes: solo las que haya.
    let details: [Detail]

    init(run: FusedActivity, summary: RunSummary?, analysis: RunAnalysis?) {
        let hr: Double?, gain: Double?, cadence: Double?, kcal: Double?
        if let r = analysis {
            distanceM = r.distanceM
            movingS = r.movingS
            pace = r.avgPace
            (hr, gain, cadence, kcal) = (r.avgHR, r.elevationGainM, r.avgCadence, r.caloriesKcal)
        } else {
            distanceM = summary?.distanceM ?? run.distanceM ?? 0
            movingS = summary?.movingS ?? run.durationMinutes * 60
            pace = summary?.avgPace ?? run.paceSecondsPerKm
            (hr, gain, cadence, kcal) = (summary?.avgHR, summary?.elevationGainM, summary?.cadence, run.caloriesKcal)
        }
        var out: [Detail] = []
        if let hr { out.append(Detail(name: "pulso medio", value: RunFormat.number(hr), unit: "lpm")) }
        if let gain { out.append(Detail(name: "desnivel", value: Format.change(gain), unit: "m")) }
        if let cadence { out.append(Detail(name: "cadencia", value: RunFormat.number(cadence), unit: "ppm")) }
        if let kcal { out.append(Detail(name: "calorías", value: Format.thousands(kcal), unit: "kcal")) }
        details = out
    }
}

/// Lo primero que se ve: la ruta de lado a lado (sin GPS, la luz azul) y las tres cifras que importan.
private struct RunHero: View {
    let run: FusedActivity
    let figures: RunFigures
    let route: RunRoute?
    /// Aún se está leyendo la ruta: su hueco ya está, para que las cifras no salten al llegar.
    let expectsRoute: Bool
    @Binding var metric: RouteColorMetric
    let openMap: () -> Void

    /// Lo que se ve del mapa por debajo de la barra.
    private static let window: CGFloat = 214

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let route {
                mapWindow(route)
            } else if expectsRoute {
                Color.clear.frame(height: Self.window)
            } else {
                IconBadge(symbol: run.kind.symbolName, color: Palette.strain, size: 52).padding(.top, 18).padding(.bottom, 6)
                    .accessibilityHidden(true)
            }
            RunHeadline(figures: figures, sources: run.sources)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.bottom, 10)
        .background(alignment: .top) { backdrop }
    }

    @ViewBuilder
    private var backdrop: some View {
        if let route {
            RunHeaderMap(route: route, metric: metric, window: Self.window)
                .padding(.horizontal, -Metrics.page).padding(.top, -RunHeaderMap.bar)
                .transition(.opacity)
        } else {
            Color.clear.glow(Palette.strain)
        }
    }

    /// El trozo despejado del mapa: al tocarlo se abre entero, que es donde se mueve y se amplía.
    private func mapWindow(_ route: RunRoute) -> some View {
        Color.clear
            .frame(height: Self.window)
            .contentShape(Rectangle())
            .onTapGesture(perform: openMap)
            .accessibilityElement()
            .accessibilityLabel("Mapa de la ruta coloreado por \(Format.inSentence(metric.label))")
            .overlay(alignment: .bottomTrailing) { controls(route).offset(y: 10) }
    }

    private func controls(_ route: RunRoute) -> some View {
        HStack(spacing: 8) {
            if route.metrics.count > 1 {
                Menu {
                    Picker("Color de la ruta", selection: $metric) {
                        ForEach(route.metrics) { Text($0.label).tag($0) }
                    }
                } label: {
                    HStack(spacing: 8) {
                        RouteRamp().frame(width: 32, height: 6)
                        Text(metric.label)
                    }
                }
                .menuStyle(.button)
                .background(Palette.surface, in: Capsule())
                .accessibilityLabel("Color de la ruta")
                .accessibilityValue(metric.label)
            }
            Button(action: openMap) { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                .buttonBorderShape(.circle)
                .background(Palette.surface, in: Circle())
                .accessibilityLabel("Ampliar el mapa")
        }
        .font(.subheadline.weight(.semibold))
        // Se desplazan con la página: sobre un fondo sólido, no de cristal.
        .buttonStyle(.bordered)
        .controlSize(.large)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
    }
}

/// Distancia, tiempo y ritmo, en grande; debajo, en pequeño, las que las acompañan. Sin distancia (en cinta, sin sensor), manda el tiempo.
private struct RunHeadline: View {
    let figures: RunFigures
    let sources: [DataSourceKind]

    var body: some View {
        let hasDistance = figures.distanceM > 0
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if hasDistance { distance } else { duration }
                Spacer(minLength: 8)
                SourceBadges(sources: sources)
            }
            if hasDistance {
                AdaptiveRow(alignment: .top, spacing: 16) {
                    Stat(name: "en movimiento", value: RunFormat.time(figures.movingS), size: 40)
                    Stat(name: "ritmo medio", value: figures.pace.map { RunFormat.pace($0) }, unit: "/km", size: 40)
                }
            }
            if !figures.details.isEmpty {
                MeasureGrid(columns: 4) {
                    ForEach(figures.details) { Stat(name: $0.name, value: $0.value, unit: $0.unit, size: 17) }
                }
                .padding(.top, 10)
            }
        }
    }

    private var distance: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            CountingNumber(value: figures.distanceM / 1000, format: { Format.decimal($0, digits: 2) }).metric(84).tracking(-2)
            Text("km").metric(34, .semibold).foregroundStyle(Palette.textSecondary)
        }
        .foregroundStyle(Palette.textPrimary)
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Distancia")
        .accessibilityValue(RunFormat.distance(figures.distanceM))
    }

    private var duration: some View {
        VStack(alignment: .leading, spacing: 0) {
            Quantity(RunFormat.time(figures.movingS), size: 84)
            Text("en movimiento").font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
        .dynamicTypeSize(...DynamicTypeSize.xLarge)
        .accessibilityElement(children: .combine)
    }
}

/// Mientras se analiza: el hueco de lo que va a salir debajo de las cifras, que ya se saben.
private struct RunLoading: View {
    var body: some View {
        VStack(spacing: Metrics.gap) {
            HStack(spacing: 10) {
                ProgressView()
                Text("Analizando la carrera…").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .frame(minHeight: 44)
            Skeleton(height: 230)
            Skeleton(height: 170)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Analizando la carrera")
    }
}

// MARK: - Lo que tuvo de especial

/// Récords, un pico de distancia y cómo salió frente a las parecidas. Si no tuvo nada, no sale.
private struct RunHighlights: View {
    let peers: RunPeers?
    let me: RunSummary?
    let history: RunHistory
    let spike: SessionSpike?

    private struct Note: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let detail: String?
        var id: String { symbol }
    }

    var body: some View {
        let notes = [me.flatMap(records), spike.map(peak), peers.flatMap(comparison)].compactMap { $0 }
        if !notes.isEmpty {
            Card(padding: 16, spacing: 14) { ForEach(notes) { row($0) } }
        }
    }

    private func row(_ note: Note) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconBadge(symbol: note.symbol, color: note.color, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(note.title).font(.headline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                if let detail = note.detail {
                    Text(detail).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    /// Los de ese día, aunque luego los hayas mejorado.
    private func records(_ me: RunSummary) -> Note? {
        let distances = history.personalRecords(in: me)
        guard let first = distances.first else { return nil }
        let title = distances.count == 1 ? "Récord en \(Format.inSentence(first.label))" : "\(distances.count) récords"
        let time = me.best(first).map { "\(RunFormat.time($0)), a \(RunFormat.pace($0 / first.rawValue * 1000)) /km" }
        let names = Format.sentenceStart(Format.list(distances.map { Format.inSentence($0.label) }))
        return Note(symbol: "trophy.fill", color: Palette.recoveryMedium, title: title, detail: distances.count == 1 ? time : names)
    }

    /// Más de un 10 % sobre la carrera más larga de los 30 días anteriores.
    private func peak(_ spike: SessionSpike) -> Note {
        var detail: String?
        if let pct = spike.increasePct, let previous = spike.previousLongestM {
            detail = "Un \(Int(pct.rounded())) % más que la más larga de los 30 días anteriores (\(RunFormat.distance(previous))). "
                + "Con picos de más del 10 % hay más lesiones: alarga poco a poco."
        }
        return Note(symbol: "exclamationmark.triangle.fill", color: spike.level == .moderate ? Palette.recoveryMedium : Palette.recoveryLow,
                    title: "\(spike.level.label) de distancia", detail: detail)
    }

    private func comparison(_ peers: RunPeers) -> Note? {
        guard let mine = peers.me.avgPace, let usual = peers.mean(\.avgPace) else { return nil }
        let gap = Int((usual - mine).rounded())
        var detail = peers.runs.count == 1 ? "Frente a tu carrera parecida" : "Frente a tus \(peers.runs.count) carreras parecidas"
        if let hr = peers.me.avgHR, let other = peers.mean(\.avgHR) {
            let beats = Int((hr - other).rounded())
            detail += beats == 0 ? ", con el mismo pulso" : ", con \(abs(beats)) lpm \(beats < 0 ? "menos" : "más")"
        }
        let title = gap == 0 ? "A tu ritmo de siempre" : "\(abs(gap)) s/km más \(gap > 0 ? "rápida" : "lenta")"
        return Note(symbol: gap == 0 ? "equal" : (gap > 0 ? "arrow.up.right" : "arrow.down.right"), color: Palette.strain, title: title,
                    detail: detail + ".")
    }
}

// MARK: - Resumen

/// Cómo fue: lo que dice el entrenador, frente a tus carreras, las demás cifras, cuánto te costó y de dónde sale todo.
private struct RunSummarySection: View {
    let run: FusedActivity
    let analysis: RunAnalysis
    @Binding var report: RunReportState
    @Binding var rpe: Double?
    @Environment(AppModel.self) private var model

    var body: some View {
        let history = model.runs.history, me = model.runs.summary(run.id)
        let peers = RunPeers(of: me, in: history)
        VStack(alignment: .leading, spacing: Metrics.gap) {
            RunAICard(run: run, analysis: analysis, state: $report).id("ai")
            if peers != nil || !analysis.bestEfforts.isEmpty { SectionTitle("Frente a tus carreras") }
            if let peers { RunSimilarCard(peers: peers) }
            if !analysis.bestEfforts.isEmpty { RunBestEffortsCard(efforts: analysis.bestEfforts, me: me, history: history) }
            RunMoreFigures(analysis: analysis)
            SectionTitle("¿Cuánto te costó?", detail: "RPE 0–10")
            RunNotesCard(run: run, rpe: $rpe)
            SectionTitle("Origen de los datos")
            if let comparison = analysis.comparison { RunComparisonCard(comparison: comparison) }
            RunSourcesCard(run: run, analysis: analysis)
        }
    }
}

/// El informe de la IA y cómo va.
private struct RunReportState {
    var report: AIReport?
    var isWriting = false
    var error: String?
}

/// Lo que dice el entrenador: el titular, el principio y lo próximo; el resto, al tocar, que si no es un muro de texto.
private struct RunAICard: View {
    let run: FusedActivity
    let analysis: RunAnalysis
    @Binding var state: RunReportState
    @Environment(AppModel.self) private var model
    @State private var isOpen = false

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Análisis del entrenador", trailing: state.report.map { $0.provider == "demo" ? "ejemplo" : "IA" }, symbol: "sparkles")
            if let report = state.report, let narrative = report.run {
                text(narrative)
                nextSession(narrative.proximaSesion)
                footer(report)
            } else if !model.settings.coachEnabled && !model.settings.demoMode {
                hint("Activa el Coach IA en Perfil para que analice cada carrera: qué salió bien, qué mejorar y tu próxima sesión.")
            } else {
                hint("Resumen, puntos fuertes, qué mejorar y tu próxima sesión, a partir de todos los datos de la carrera.")
                Button(state.isWriting ? "Analizando…" : "Analizar con IA") { Task { await write(force: false) } }
                    .buttonStyle(.primary).disabled(state.isWriting)
            }
            if let error = state.error {
                Text(error).font(.footnote).foregroundStyle(Palette.recoveryLow).fixedSize(horizontal: false, vertical: true)
            }
        }
        .task(id: run.id) {
            // En demostración no hay ninguno guardado: se queda el que ya estaba.
            if let saved = model.runs.savedReport(for: run.id, model: model) { state.report = saved }
            if state.report == nil, AppModel.screenshotScreen?.hasPrefix("run") == true { await write(force: false) }
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func text(_ n: RunNarrative) -> some View {
        Text(n.titular).font(.title3.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
        Text(n.resumen).font(.subheadline).lineLimit(isOpen ? nil : 4).fixedSize(horizontal: false, vertical: true)
        if isOpen {
            points("Lo que salió bien", n.puntosFuertes, "checkmark.circle.fill", Palette.recoveryHigh)
            points("Qué mejorar", n.aMejorar, "arrow.up.forward.circle.fill", Palette.recoveryMedium)
        }
        Button {
            withAnimation(.snappy) { isOpen.toggle() }
        } label: {
            HStack(spacing: 6) {
                Text(isOpen ? "Leer menos" : "Leer el análisis entero")
                Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
            }
            .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.accent)
            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
            .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func points(_ title: String, _ items: [String], _ symbol: String, _ color: Color) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold))
                ForEach(items, id: \.self) { Label($0, systemImage: symbol).font(.subheadline).labelStyle(TintedIconLabel(tint: color)) }
            }
        }
    }

    private func nextSession(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "calendar").font(.headline).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Tu próxima sesión").font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
                Text(text).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func footer(_ report: AIReport) -> some View {
        if let old = report.outdated(now: model.reportBasis) { hint(old) }
        if report.provider != "demo" {
            Button(state.isWriting ? "Analizando…" : "Volver a analizar", systemImage: "arrow.clockwise") { Task { await write(force: true) } }
                .buttonStyle(.bordered).disabled(state.isWriting)
        }
    }

    private func write(force: Bool) async {
        guard !state.isWriting else { return }
        state.isWriting = true
        state.error = nil
        defer { state.isWriting = false }
        do {
            state.report = try await model.runs.writeReport(run: run, analysis: analysis, model: model, force: force)
        } catch let e as LocalizedError {
            state.error = e.errorDescription ?? "No se pudo analizar."
        } catch {
            state.error = "No se pudo analizar: \(error.localizedDescription)"
        }
    }
}

/// Las carreras parecidas: dónde cae esta entre ellas y, de cada una, lo que las separa.
private struct RunSimilarCard: View {
    let peers: RunPeers

    var body: some View {
        let me = peers.me
        Card(spacing: 14) {
            SectionHeader(title: "Carreras parecidas", trailing: "misma zona o distancia")
            MeasureGrid {
                // El ritmo se coloca por velocidad: lo rápido, a la derecha.
                Measure(name: "Ritmo", value: me.avgPace.map { RunFormat.pace($0) }, unit: "/km",
                        note: peers.mean(\.avgPace).map { "\(RunFormat.pace($0)) de media" }) {
                    if let speed = me.avgSpeed, let band = peers.range(\.avgSpeed) { RangeMeter(value: speed, band: band) }
                }
                PeerMeasure(name: "Pulso", value: me.avgHR, unit: "lpm", peers: peers, key: \.avgHR, caption: "de media")
                PeerMeasure(name: "Eficiencia", value: me.efficiency, peers: peers, key: \.efficiency, format: { Format.decimal($0, digits: 2) },
                            caption: "de media")
            }
            if let text = efficiency { Text(text).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
            VStack(spacing: 0) {
                ForEach(peers.runs) { other in
                    RowDivider()
                    NavigationLink(value: DetailRoute.run(other.id)) { row(other) }.buttonStyle(.pressable)
                }
            }
            .padding(.bottom, -8)
        }
    }

    private func row(_ other: RunSummary) -> some View {
        HStack(spacing: 10) {
            AdaptiveRow(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(RunFormat.date(other)).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                    Text([RunFormat.distance(other.distanceM), other.avgHR.map { RunFormat.number($0, unit: "lpm") }].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(RunFormat.pace(other.avgPace)) /km").metric(17, .semibold).foregroundStyle(Palette.textPrimary)
                    if let gap = gap(other) { Text(gap).font(.footnote).foregroundStyle(Palette.textSecondary) }
                }
            }
            Chevron()
        }
        .monospacedDigit()
        .padding(.vertical, 9)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// Cómo fue la otra al lado de esta: «6 s más lenta».
    private func gap(_ other: RunSummary) -> String? {
        guard let mine = peers.me.avgPace, let theirs = other.avgPace else { return nil }
        let seconds = Int((theirs - mine).rounded())
        return seconds == 0 ? "igual de rápida" : "\(abs(seconds)) s más \(seconds > 0 ? "lenta" : "rápida")"
    }

    /// Qué quiere decir la eficiencia, con las dos cifras ya redondeadas: si se ven iguales, son iguales.
    private var efficiency: String? {
        guard let mine = peers.me.efficiency, let others = peers.mean(\.efficiency) else { return nil }
        let gap = Int((mine * 100).rounded()) - Int((others * 100).rounded())
        if gap == 0 { return "La misma eficiencia que en las parecidas: los mismos metros por latido." }
        return gap > 0 ? "Con más eficiencia que en las parecidas: más metros por cada latido."
            : "Con menos eficiencia que en las parecidas: menos metros por cada latido."
    }
}

/// Lo más rápido que has corrido cada distancia dentro de esta carrera, y lo que le falta para tu récord.
private struct RunBestEffortsCard: View {
    let efforts: [BestEffort]
    let me: RunSummary?
    let history: RunHistory

    var body: some View {
        let records = me.map { history.personalRecords(in: $0) } ?? []
        let best = Dictionary(history.records().map { ($0.distance, $0.seconds) }) { first, _ in first }
        Card(spacing: 16) {
            SectionHeader(title: "Mejores marcas", trailing: "dentro de esta carrera")
            MeasureGrid {
                ForEach(efforts) { e in cell(e, isRecord: records.contains(e.distance), gap: best[e.distance].map { e.seconds - $0 } ?? 0) }
            }
        }
    }

    private func cell(_ e: BestEffort, isRecord: Bool, gap: Double) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Text(e.distance.label).lineLimit(1).minimumScaleFactor(0.8)
                if isRecord { Image(systemName: "trophy.fill").font(.caption).foregroundStyle(Palette.recoveryMedium).accessibilityHidden(true) }
            }
            .font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
            Quantity(RunFormat.time(e.seconds), size: 24, weight: .semibold)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(RunFormat.pace(e.seconds / e.distance.rawValue * 1000)) /km")
                // Un récord de entonces puede tener ya otro mejor.
                if isRecord { Text(gap >= 0.5 ? "récord ese día" : "récord") }
                if gap >= 0.5 { Text(isRecord ? "ahora, a \(RunFormat.time(gap))" : "a \(RunFormat.time(gap)) del récord") }
            }
            .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

/// Las cifras que no caben arriba y el tiempo que hacía.
private struct RunMoreFigures: View {
    let analysis: RunAnalysis

    private struct Figure: Identifiable {
        let name: String
        let value: String
        var unit: String? = nil
        var id: String { name }
    }

    private var figures: [Figure] {
        let r = analysis
        var out: [Figure] = []
        if let gap = r.avgGAP, let pace = r.avgPace, abs(gap - pace) >= 2 {
            out.append(Figure(name: "ritmo ajustado por pendiente", value: RunFormat.pace(gap), unit: "/km"))
        }
        if let v = r.maxSpeed { out.append(Figure(name: "ritmo más rápido", value: RunFormat.paceFromSpeed(v), unit: "/km")) }
        if r.pausedS > 5 { out.append(Figure(name: "en total, con \(RunFormat.count(r.pauses, "pausa", "pausas"))", value: RunFormat.time(r.elapsedS))) }
        if let gain = r.elevationGainM {
            let loss = r.elevationLossM.map { "/" + Format.change(-$0) } ?? ""
            out.append(Figure(name: "subida y bajada", value: Format.change(gain) + loss, unit: "m"))
        }
        if let hr = r.maxHR { out.append(Figure(name: "pulso máximo", value: RunFormat.number(hr), unit: "lpm")) }
        if let power = r.avgPower { out.append(Figure(name: "potencia media", value: RunFormat.number(power), unit: "W")) }
        if let stride = r.avgStride { out.append(Figure(name: "zancada", value: Format.decimal(stride, digits: 2), unit: "m")) }
        return out
    }

    var body: some View {
        let figures = self.figures
        let weather = analysis.weather.flatMap { $0.isEmpty ? nil : $0 }
        if !figures.isEmpty || weather != nil {
            SectionTitle("Más cifras")
            if !figures.isEmpty {
                Card { MeasureGrid { ForEach(figures) { Stat(name: $0.name, value: $0.value, unit: $0.unit, size: 22) } } }
            }
            if let weather { RunWeatherCard(weather: weather) }
        }
    }
}

private struct RunWeatherCard: View {
    let weather: WeatherInfo

    var body: some View {
        Card {
            SectionHeader(title: "El tiempo que hacía", trailing: "según el Apple Watch")
            AdaptiveRow(alignment: .center, spacing: 14) {
                IconBadge(symbol: "cloud.sun.fill", color: Palette.textSecondary, size: 40).accessibilityHidden(true)
                if let t = weather.temperatureC { Quantity(Format.decimal(t, digits: 0), unit: "°C", size: 30, weight: .semibold) }
                VStack(alignment: .leading, spacing: 2) {
                    if let condition = weather.condition { Text(condition).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary) }
                    if let humidity = weather.humidityPct {
                        Text("\(Format.percent(humidity)) de humedad").font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            .accessibilityElement(children: .combine)
            if let t = weather.temperatureC, t >= 22 {
                Text("Con calor el pulso sube y el ritmo baja para el mismo esfuerzo: no compares esta carrera con las de días frescos.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Tu valoración del esfuerzo, de 0 a 10, que se guarda al soltar el deslizador, y las zapatillas.
private struct RunNotesCard: View {
    let run: FusedActivity
    /// La que has puesto ahora; si no, la guardada.
    @Binding var rpe: Double?
    @Environment(AppModel.self) private var model
    /// Lo que mide la cifra: sin valorar se guarda su hueco, para que al deslizar no se mueva nada bajo el dedo.
    @ScaledMetric(relativeTo: .largeTitle) private var figureHeight: CGFloat = 48

    var body: some View {
        let rated = rpe ?? run.rpe
        Card(spacing: 14) {
            AdaptiveRow(spacing: 10) {
                if let rated {
                    Quantity("\(Int(rated))", size: 40)
                    Text(RPEScale.label(rated)).font(.headline).foregroundStyle(Palette.textPrimary)
                } else {
                    Text("Desliza para valorar el esfuerzo").font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(minHeight: figureHeight, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(rated.map { "Tu valoración: \(Int($0)), \(Format.inSentence(RPEScale.label($0)))" } ?? "Sin valorar")
            slider(rated)
            if !model.runs.shoes.isEmpty {
                RowDivider()
                shoes
            }
        }
    }

    private func slider(_ rated: Double?) -> some View {
        Slider(value: Binding(get: { rated ?? 5 }, set: { rpe = $0 }), in: 0...10, step: 1) {
            Text("Esfuerzo")
        } onEditingChanged: { editing in
            guard !editing else { return }
            let value = rpe ?? rated ?? 5
            rpe = value
            Task { await model.saveRPE(value, activity: run) }
        }
        // Sin valorar, en gris: que esté a la mitad no quiere decir que sea un 5.
        .tint(rated == nil ? Palette.track : Palette.strain)
        .accessibilityValue(rated.map { "\(Int($0)) de 10" } ?? "sin valorar")
    }

    private var shoes: some View {
        let runs = model.runs
        let shoeID = runs.summary(run.id).flatMap { runs.shoeID(for: $0) } ?? runs.assignments[run.id]
        return AdaptiveRow(alignment: .center) {
            Label("Zapatillas", systemImage: "shoe.fill").labelStyle(TintedIconLabel(tint: Palette.textSecondary))
                .font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary).accessibilityHidden(true)
            Spacer(minLength: 8)
            Picker("Zapatillas", selection: Binding(get: { shoeID ?? "" }, set: { new in
                runs.assign(shoeID: new.isEmpty ? nil : new, to: run, model: model)
            })) {
                Text("Sin asignar").tag("")
                ForEach(runs.shoes.filter { !$0.retired || $0.id == shoeID }) { s in Text(s.name).tag(s.id) }
            }
            .pickerStyle(.menu)
        }
        .frame(minHeight: 44)
    }
}

/// El reloj y la pulsera a la vez en la misma carrera: cuánto se separan sus pulsos y qué midió cada uno.
private struct RunComparisonCard: View {
    let comparison: SourceComparison
    @ScaledMetric(relativeTo: .subheadline) private var column: CGFloat = 84
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let c = comparison
        Card(spacing: 16) {
            SectionHeader(title: "El reloj frente a la pulsera")
            if let bias = c.hrBias, let low = c.hrLoaLow, let high = c.hrLoaHigh, let minutes = c.overlapMinutes {
                difference(bias, min(low, high)...max(low, high), minutes)
            }
            VStack(spacing: 10) {
                if !typeSize.isAccessibilitySize { header }
                row("Distancia", c.watchDistanceM, c.fitbitDistanceM) { RunFormat.distance($0) }
                row("Pulso medio", c.watchAvgHR, c.fitbitAvgHR) { RunFormat.number($0, unit: "lpm") }
                row("Cadencia", c.watchCadence, c.fitbitCadence) { RunFormat.number($0, unit: "ppm") }
                row("Calorías", c.watchCalories, c.fitbitCalories) { "\(Format.thousands($0)) kcal" }
                if c.fitbitVO2max != nil { row("VO₂ máx. de la carrera", nil, c.fitbitVO2max) { Format.decimal($0) } }
                if c.fitbitActiveZoneMinutes != nil { row("Minutos en zona activa", nil, c.fitbitActiveZoneMinutes) { RunFormat.number($0) } }
            }
        }
    }

    /// Una escala con el cero en medio: el punto es la diferencia media y la banda, entre dónde cae casi siempre.
    private func difference(_ bias: Double, _ usual: ClosedRange<Double>, _ minutes: Double) -> some View {
        let reach = max(10, abs(usual.lowerBound), abs(usual.upperBound)) * 1.15
        return VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow(spacing: 8) {
                Quantity(Format.change(bias, digits: 1), unit: "lpm", size: 30)
                Text("de media, el Watch").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .accessibilityElement(children: .combine)
            ScaleMeter(value: bias, domain: -reach...reach, band: usual, mark: (0, "iguales"))
            Text("En \(Int(minutes.rounded())) min con las dos, el 95 % de las veces entre \(Format.change(usual.lowerBound)) y \(Format.change(usual.upperBound)) lpm.")
                .font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            ForEach([DataSourceKind.appleHealth, .googleHealth], id: \.self) { source in
                HStack(spacing: 5) {
                    Image(systemName: source.symbol).foregroundStyle(source.tint)
                    Text(source == .appleHealth ? "Watch" : "Fitbit")
                }
                .font(.caption.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                .frame(width: column, alignment: .trailing)
            }
        }
        .accessibilityHidden(true)
    }

    /// Lo que no trae ninguna no sale.
    @ViewBuilder
    private func row(_ name: String, _ watch: Double?, _ fitbit: Double?, _ format: (Double) -> String) -> some View {
        if watch != nil || fitbit != nil {
            let values = [watch.map(format) ?? "—", fitbit.map(format) ?? "—"]
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).foregroundStyle(Palette.textSecondary)
                        Text("Watch \(values[0]) · Fitbit \(values[1])").fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    HStack(spacing: 8) {
                        Text(name).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        ForEach(values.indices, id: \.self) { i in
                            Text(values[i]).fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.8).frame(width: column, alignment: .trailing)
                        }
                    }
                }
            }
            .font(.subheadline).monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(name)
            .accessibilityValue("Apple Watch, \(watch.map(format) ?? "sin dato"); Fitbit Air, \(fitbit.map(format) ?? "sin dato")")
        }
    }
}

/// De dónde sale cada cosa y a qué hora grabó cada aparato.
private struct RunSourcesCard: View {
    let run: FusedActivity
    let analysis: RunAnalysis

    var body: some View {
        Card {
            ForEach(run.members, id: \.id) { m in
                AdaptiveRow(alignment: .center) {
                    Label(m.source.label, systemImage: m.source.symbol).labelStyle(TintedIconLabel(tint: m.source.tint))
                        .foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 8)
                    Text([m.start, m.end].map { Format.clock($0, utcOffsetSeconds: m.utcOffsetSeconds) }.joined(separator: "–"))
                        .monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
            RowDivider()
            DataRow(name: "Distancia", value: analysis.distanceSource.label)
            DataRow(name: "Pulso", value: analysis.hrSource.map { $0.label } ?? "Sin datos")
            if run.members.count > 1 {
                Text("Las dos sesiones son una sola carrera: el pulso y la técnica salen del Watch, y la Fitbit completa y compara.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Ritmo

/// Cómo la corriste: la gráfica, unida a la ruta, y lo que hiciste tramo a tramo.
private struct RunPaceSection: View {
    let loaded: LoadedRun
    let route: RunRoute?
    @Binding var metric: RunChartMetric
    @Binding var byDistance: Bool

    var body: some View {
        let r = loaded.analysis, points = loaded.input.route
        VStack(alignment: .leading, spacing: Metrics.gap) {
            RunChartsCard(analysis: r, zones: loaded.input.zones, route: route, metric: $metric, byDistance: $byDistance)
                .id("charts")
            if r.intervals != nil || !r.splits.isEmpty || !r.laps.isEmpty || !points.isEmpty { SectionTitle("Tramo a tramo") }
            if let session = r.intervals { RunIntervalsCard(session: session).id("intervals") }
            if !r.splits.isEmpty { RunSplitsCard(analysis: r).id("splits") }
            if !r.laps.isEmpty { RunLapsCard(laps: r.laps, average: r.avgPace) }
            if !points.isEmpty { RunSegmentsCard(runID: loaded.input.activity.id, route: points).id("segments") }
            if !r.climbs.isEmpty { RunClimbsCard(analysis: r) }
            if r.paceCurve.count >= 2 || r.powerCurve.count >= 2 {
                SectionTitle("Lo mejor que has sostenido")
                RunCurvesCard(analysis: r)
            }
        }
    }
}

/// La gráfica de la medida que elijas. A su lado, la ruta con los mismos colores: el punto va por donde va el dedo.
private struct RunChartsCard: View {
    let analysis: RunAnalysis
    let zones: HRZones
    let route: RunRoute?
    @Binding var metric: RunChartMetric
    @Binding var byDistance: Bool
    @State private var selection: Double?

    private var available: [RunChartMetric] { RunChartMetric.allCases.filter { m in analysis.chart.contains { m.value($0) != nil } } }
    private var hasDistance: Bool { analysis.distanceSource != .none }

    var body: some View {
        let available = self.available
        if let first = available.first {
            let shown = available.contains(metric) ? metric : first
            let plot = RunPlot(metric: shown, analysis: analysis, byDistance: byDistance && hasDistance)
            VStack(alignment: .leading, spacing: Metrics.gap) {
                ChipRow(items: available, selection: Binding(get: { shown }, set: { metric = $0 })) { $0.label }
                card(plot, picked: plot.nearest(to: selection))
            }
        } else {
            Callout(symbol: "chart.xyaxis.line", title: "Sin gráfica", message: "De esta carrera solo ha llegado el resumen.")
        }
    }

    private func card(_ plot: RunPlot, picked: RunPlot.Point?) -> some View {
        Card(spacing: 14) {
            if let route, !route.pieces.isEmpty {
                AdaptiveRow(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        readout(plot, picked)
                        if hasDistance { axis }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    RouteTrace(route: route, metric: RouteColorMetric(rawValue: plot.metric.rawValue).flatMap { route.metrics.contains($0) ? $0 : nil },
                               active: picked?.source.t).frame(width: 128, height: 96)
                }
            } else {
                AdaptiveRow(alignment: .center, spacing: 12) {
                    readout(plot, picked)
                    if hasDistance { axis }
                }
            }
            RunMetricChart(plot: plot, zones: zones, picked: picked, selection: $selection).frame(height: 210)
            legend(plot, picked)
        }
        .sensoryFeedback(.selection, trigger: picked?.id)
    }

    /// La media de la carrera o, con el dedo en la gráfica, ese punto.
    @ViewBuilder
    private func readout(_ plot: RunPlot, _ picked: RunPlot.Point?) -> some View {
        let m = plot.metric
        if let picked, let value = m.value(picked.source) {
            ChartReadout(value: m.format(value), unit: m.unit, caption: plot.place(picked))
        } else if let average = m.average(analysis) {
            ChartReadout(value: m.format(average), unit: m.unit, caption: "de media")
        } else {
            ChartReadout(value: plot.extremes ?? "—", unit: m.unit, caption: "mín. y máx.")
        }
    }

    private var axis: some View {
        Picker("Eje de la gráfica", selection: $byDistance) {
            Text("km").tag(true)
            Text("min").tag(false)
        }
        .pickerStyle(.segmented).frame(width: 124)
    }

    /// Qué es cada línea y, con el dedo en la gráfica, lo que vale en ese punto.
    @ViewBuilder
    private func legend(_ plot: RunPlot, _ picked: RunPlot.Point?) -> some View {
        AdaptiveRow(alignment: .center, spacing: 14) {
            if plot.hasTwoSources {
                key("Apple Watch", Palette.watch, picked?.source.hrWatch.map { RunFormat.number($0) })
                key("Fitbit Air", Palette.fitbit, picked?.source.hrFitbit.map { RunFormat.number($0) })
            } else {
                key(plot.metric.label, plot.metric.color, nil)
            }
            if plot.hasFlat { key("en llano", Palette.textSecondary, picked?.source.gap.map { RunFormat.pace($0) }) }
            if plot.average != nil { key("media", Palette.textSecondary, nil, isDashed: true) }
        }
        .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
        .accessibilityHidden(true)
        if plot.hasFlat {
            Text("«En llano» es el ritmo que valdría ese esfuerzo sin cuestas.")
                .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func key(_ name: String, _ color: Color, _ value: String?, isDashed: Bool = false) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                ForEach(0..<(isDashed ? 3 : 1), id: \.self) { _ in
                    Capsule().fill(color).frame(width: isDashed ? 4 : 16, height: isDashed ? 1.5 : 3)
                }
            }
            Text(value.map { "\(name) \($0)" } ?? name).lineLimit(1)
        }
    }
}

/// Series detectadas en la velocidad: aunque no marcaras vueltas, cada tramo rápido con su recuperación.
private struct RunIntervalsCard: View {
    let session: IntervalSession

    var body: some View {
        Card(spacing: 16) {
            SectionHeader(title: "Series", trailing: session.label)
            IntervalShape(reps: session.reps)
            MeasureGrid {
                Stat(name: "ritmo medio", value: RunFormat.pace(session.avgRepPace), unit: "/km")
                Stat(name: "de recuperación", value: session.avgRecoverySeconds.map { RunFormat.time($0) })
                Stat(name: "de la primera a la última", value: session.fadePct.map { Format.change($0, digits: 1) }, unit: "%")
            }
            RowDivider()
            PaceTable(first: "N.º", columns: [.init(title: "Distancia", width: 58), .init(title: "Tiempo", width: 48), .init(title: "Pulso", width: 38),
                                             .init(title: "Rec.", width: 44)],
                      rows: session.reps.map(row), average: nil, fastestName: "la más rápida")
            Text(advice).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func row(_ rep: DetectedRep) -> PaceTable.Row {
        let rest = rep.recoverySeconds.map { RunFormat.time($0) }
        let spoken = ["\(RunFormat.distance(rep.distanceM)) en \(RunFormat.time(rep.seconds))", rep.avgHR.map { RunFormat.number($0, unit: "lpm") },
                      rest.map { "\($0) de recuperación" }]
        return PaceTable.Row(id: rep.index, name: "\(rep.index)", pace: rep.pace,
                             cells: [RunFormat.distance(rep.distanceM), RunFormat.time(rep.seconds), RunFormat.number(rep.avgHR), rest ?? "—"],
                             spoken: spoken.compactMap { $0 })
    }

    private var advice: String {
        let spread = session.paceSpreadPct ?? 0, fade = session.fadePct ?? 0
        if fade > 3 {
            return "Te has ido cayendo: a igual pendiente, la última fue un \(Format.decimal(fade)) % más lenta que la primera. Sal algo más despacio "
                + "o alarga la recuperación."
        }
        if fade < -3 { return "Has ido de menos a más (a igual pendiente, la última un \(Format.decimal(-fade)) % más rápida): bien dosificado." }
        if spread < 2 { return "Series muy regulares: ritmo bien controlado." }
        return "Detectadas en la velocidad ajustada por pendiente: no hace falta marcar vueltas."
    }
}

/// Los parciales: cada kilómetro, frente al ritmo medio.
private struct RunSplitsCard: View {
    let analysis: RunAnalysis
    @State private var showsAll = false

    /// Con más, primero los de siempre y el resto al tocar: una maratón entera no cabe en la pantalla.
    private static let few = 12

    var body: some View {
        let splits = analysis.splits, isLong = splits.count > Self.few + 3
        let hasHR = splits.contains { $0.avgHR != nil }
        // Sin altitud, el ritmo en llano es el mismo y no hay desnivel que contar.
        let hasHills = analysis.hasAltitude
        var columns: [PaceTable.Column] = []
        if hasHills { columns.append(.init(title: "En llano", width: 48)) }
        if hasHR { columns.append(.init(title: "Pulso", width: 36)) }
        if hasHills { columns.append(.init(title: "Desn.", width: 34)) }
        return Card(spacing: 12) {
            SectionHeader(title: "Parciales", trailing: "por km")
            PaceTable(first: "Km", columns: columns, rows: splits.map { row($0, hasHR: hasHR, hasHills: hasHills) }, average: analysis.avgPace,
                      fastestName: "el más rápido", limit: isLong && !showsAll ? Self.few : nil)
            if isLong {
                Button(showsAll ? "Ver menos" : "Ver los \(splits.count) kilómetros") { withAnimation(.snappy) { showsAll.toggle() } }
                    .buttonStyle(.bordered).frame(maxWidth: .infinity)
            }
        }
    }

    private func row(_ s: RunSplit, hasHR: Bool, hasHills: Bool) -> PaceTable.Row {
        let isWhole = s.distanceM >= 999
        // Con menos de un metro de subida y de bajada, el GPS no da para más.
        let climb = s.elevationGainM >= 1 || s.elevationLossM >= 1 ? Format.change(s.elevationGainM - s.elevationLossM) : "—"
        var cells: [String] = [], spoken: [String] = []
        if hasHills {
            cells.append(RunFormat.pace(s.gapPace))
            if let gap = s.gapPace { spoken.append("en llano, \(RunFormat.pace(gap))") }
        }
        if hasHR {
            cells.append(RunFormat.number(s.avgHR))
            if let hr = s.avgHR { spoken.append(RunFormat.number(hr, unit: "lpm")) }
        }
        if hasHills {
            cells.append(climb)
            if climb != "—" { spoken.append("desnivel \(climb) m") }
        }
        return PaceTable.Row(id: s.index, name: isWhole ? "\(s.index)" : Format.decimal(Double(s.index - 1) + s.distanceM / 1000),
                             pace: s.pace, cells: cells, spoken: spoken, isWhole: isWhole)
    }
}

/// Las vueltas que marcó el reloj o la pulsera.
private struct RunLapsCard: View {
    let laps: [RunLap]
    let average: Double?

    var body: some View {
        Card {
            SectionHeader(title: laps.first?.kind == "interval" ? "Intervalos" : "Vueltas",
                          trailing: laps.first?.source == .googleHealth ? "Fitbit Air" : "Apple Watch")
            PaceTable(first: "N.º", columns: [.init(title: "Distancia", width: 60), .init(title: "Tiempo", width: 48), .init(title: "Pulso", width: 36)],
                      rows: laps.map(row), average: average, fastestName: "la más rápida")
        }
    }

    private func row(_ lap: RunLap) -> PaceTable.Row {
        let distance = lap.distanceM.map { RunFormat.distance($0) }
        let spoken = [distance.map { "\($0) en \(RunFormat.time(lap.seconds))" } ?? RunFormat.time(lap.seconds), lap.avgHR.map { RunFormat.number($0, unit: "lpm") }]
        return PaceTable.Row(id: lap.index, name: "\(lap.index)", pace: lap.pace,
                             cells: [distance ?? "—", RunFormat.time(lap.seconds), RunFormat.number(lap.avgHR)], spoken: spoken.compactMap { $0 })
    }
}

/// Tramos de la carrera, uno por fila: su ritmo en una barra, más larga cuanto más rápido, y lo demás en columnas. La línea que las cruza de arriba
/// abajo es el ritmo medio. Con la letra grande, cada tramo ocupa lo que necesita.
private struct PaceTable: View {
    struct Column {
        let title: String
        let width: CGFloat
    }

    struct Row: Identifiable {
        let id: Int
        let name: String
        /// Segundos por km.
        let pace: Double?
        /// Uno por columna.
        let cells: [String]
        /// Para VoiceOver, detrás del ritmo.
        let spoken: [String]
        /// Un kilómetro a medias no puede ser el más rápido.
        var isWhole = true
    }

    /// Dónde llega cada barra: del más lento al más rápido de los tramos enteros.
    private struct Scale {
        let fastest: Double
        let span: Double

        init(_ rows: [Row]) {
            let whole = rows.filter(\.isWhole), paces = (whole.isEmpty ? rows : whole).compactMap(\.pace).filter { $0 > 0 }
            fastest = paces.min() ?? 0
            // Al menos 20 s: si todos van casi igual, las barras también.
            span = max((paces.max() ?? 0) - fastest, 20)
        }

        func share(_ pace: Double) -> CGFloat { CGFloat(min(1, max(0.12, 1 - 0.62 * (pace - fastest) / span))) }
    }

    let first: String
    let columns: [Column]
    let rows: [Row]
    /// Sin él no hay barras: solo la tabla.
    let average: Double?
    let fastestName: String
    /// Cuántas filas se enseñan; la escala es siempre la de todas.
    var limit: Int? = nil

    /// Los anchos crecen con la letra.
    @ScaledMetric(relativeTo: .subheadline) private var unit: CGFloat = 1
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Con la letra grande, cada tramo en sus líneas. Sin barras, que son las que ceden el sitio, antes.
    private var isStacked: Bool { typeSize >= (average == nil ? .xLarge : .xxLarge) }

    var body: some View {
        let scale = Scale(rows)
        // Con una sola fila no hay con qué comparar.
        let fastest = rows.count > 1 ? rows.filter { $0.isWhole && $0.pace == scale.fastest }.map(\.id).first : nil
        VStack(alignment: .leading, spacing: 0) {
            if !isStacked { header }
            ForEach(limit.map { Array(rows.prefix($0)) } ?? rows) { row in
                Group {
                    if isStacked { stacked(row, scale, isFastest: row.id == fastest) } else { line(row, scale, isFastest: row.id == fastest) }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(first == "Km" ? "Kilómetro" : "Número") \(row.name)")
                .accessibilityValue(spoken(row, isFastest: row.id == fastest))
            }
            legend(hasFastest: fastest != nil)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(first).frame(width: 26 * unit, alignment: .leading)
            Text("Ritmo").frame(width: 42 * unit, alignment: .leading)
            Spacer(minLength: 0)
            ForEach(columns.indices, id: \.self) { i in Text(columns[i].title).frame(width: columns[i].width * unit, alignment: .trailing) }
        }
        .font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
        .padding(.bottom, 4)
        .accessibilityHidden(true)
    }

    private func line(_ row: Row, _ scale: Scale, isFastest: Bool) -> some View {
        HStack(spacing: 8) {
            Text(row.name).foregroundStyle(Palette.textSecondary).frame(width: 26 * unit, alignment: .leading)
            Text(RunFormat.pace(row.pace)).fontWeight(isFastest ? .bold : .semibold).frame(width: 42 * unit, alignment: .leading)
            if let average {
                PaceBar(share: row.pace.map(scale.share), average: scale.share(average), isFast: (row.pace ?? .infinity) <= average, isFastest: isFastest)
                    .frame(height: 34 * unit)
            } else {
                Spacer(minLength: 0).frame(height: 34 * unit)
            }
            ForEach(columns.indices, id: \.self) { i in
                Text(row.cells[i]).foregroundStyle(Palette.textSecondary).frame(width: columns[i].width * unit, alignment: .trailing)
            }
        }
        .font(.subheadline).monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
    }

    private func stacked(_ row: Row, _ scale: Scale, isFastest: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            AdaptiveRow {
                Text("\(first) \(row.name)").font(.subheadline).foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 8)
                Text("\(RunFormat.pace(row.pace)) /km").font(.subheadline.weight(isFastest ? .bold : .semibold))
            }
            if let average {
                PaceBar(share: row.pace.map(scale.share), average: scale.share(average), isFast: (row.pace ?? .infinity) <= average, isFastest: isFastest)
                    .frame(height: 28)
            }
            Text(columns.indices.filter { row.cells[$0] != "—" }.map { "\(columns[$0].title) \(row.cells[$0])" }.joined(separator: " · "))
                .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .monospacedDigit()
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private func legend(hasFastest: Bool) -> some View {
        if let average {
            AdaptiveRow(alignment: .center, spacing: 14) {
                HStack(spacing: 6) {
                    Capsule().fill(Palette.textPrimary.opacity(0.75)).frame(width: 2, height: 12)
                    Text("tu ritmo medio, \(RunFormat.pace(average)) /km")
                }
                if hasFastest {
                    HStack(spacing: 5) {
                        Image(systemName: PaceBar.fastestSymbol).foregroundStyle(Palette.strain)
                        Text(fastestName)
                    }
                }
            }
            .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
            .padding(.top, 10)
            .accessibilityHidden(true)
        }
    }

    private func spoken(_ row: Row, isFastest: Bool) -> String {
        let pace = row.pace.map { "\(RunFormat.pace($0)) por km" + (isFastest ? ", \(fastestName)" : "") }
        return ([pace].compactMap { $0 } + row.spoken).joined(separator: "; ")
    }
}

/// El ritmo de un tramo: en azul vivo, más rápido que la media; en apagado, más lento.
private struct PaceBar: View {
    let share: CGFloat?
    let average: CGFloat
    let isFast: Bool
    let isFastest: Bool

    static let fastestSymbol = "hare.fill"

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                if let share {
                    RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Palette.strain.opacity(isFast ? 1 : 0.5))
                        .frame(width: geo.size.width * share, height: 16)
                        .overlay(alignment: .trailing) {
                            if isFastest {
                                Image(systemName: Self.fastestSymbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.onColor).padding(.trailing, 5)
                            }
                        }
                }
                Rectangle().fill(Palette.textPrimary.opacity(0.75)).frame(width: 1.5).offset(x: geo.size.width * average - 0.75)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .leading)
        }
        .accessibilityHidden(true)
    }
}

/// Las cuestas de la carrera, en su perfil y una a una.
private struct RunClimbsCard: View {
    let analysis: RunAnalysis

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Subidas", trailing: RunFormat.count(analysis.climbs.count, "cuesta", "cuestas"))
            ClimbProfile(points: analysis.chart, climbs: analysis.climbs)
            ForEach(analysis.climbs) { climb in
                RowDivider()
                row(climb)
            }
        }
    }

    private func row(_ c: Climb) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(c.index)").font(.footnote.weight(.bold)).foregroundStyle(Palette.strain).frame(minWidth: 16, alignment: .leading)
                .accessibilityHidden(true)
            AdaptiveRow {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Km \(Format.decimal(c.startKm))").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    Text("\(RunFormat.distance(c.lengthM)) en \(RunFormat.time(c.seconds)) · VAM \(Format.thousands(c.vam)) m/h")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Quantity("+\(RunFormat.number(c.gainM))", unit: "m", size: 18, weight: .semibold)
                Quantity(Format.decimal(c.avgGradePct), unit: "%", size: 18, weight: .semibold)
            }
        }
        .monospacedDigit()
        .accessibilityElement(children: .combine)
    }
}

/// Tu mejor ritmo y tu mejor potencia según lo que duran.
private struct RunCurvesCard: View {
    let analysis: RunAnalysis
    @State private var showsPower = false

    var body: some View {
        let hasPace = analysis.paceCurve.count >= 2, hasPower = analysis.powerCurve.count >= 2
        let isPace = hasPace && !(showsPower && hasPower)
        Card(spacing: 14) {
            if hasPace && hasPower {
                Picker("Curva", selection: $showsPower) {
                    Text("Ritmo").tag(false)
                    Text("Potencia").tag(true)
                }
                .pickerStyle(.segmented)
            } else {
                SectionHeader(title: isPace ? "Curva de ritmo" : "Curva de potencia")
            }
            CurveChart(points: isPace ? analysis.paceCurve : analysis.powerCurve, isPace: isPace).id(isPace)
        }
    }
}

// MARK: - Cuerpo

/// Cómo respondió tu cuerpo: el pulso, las zonas, la eficiencia, la técnica y la carga que te dejó.
private struct RunBodySection: View {
    let run: FusedActivity
    let loaded: LoadedRun
    @Environment(AppModel.self) private var model

    var body: some View {
        let r = loaded.analysis
        let peers = RunPeers(of: model.runs.summary(run.id), in: model.runs.history)
        VStack(alignment: .leading, spacing: Metrics.gap) {
            if r.avgHR == nil {
                Callout(symbol: "heart.slash", title: "Sin pulso", message: "De esta carrera no ha llegado el pulso: sin él no hay zonas de pulso, ni desacoplamiento, ni carga.")
            } else {
                RunPulseCard(analysis: r, series: loaded.series, zones: loaded.input.zones, drop: run.watchMember?.hrRecovery1Min)
            }
            RunZonesDetailCard(analysis: r, zones: loaded.input.zones)
            RunEfficiencyCard(analysis: r, peers: peers)
            if !r.form.isEmpty {
                SectionTitle("Técnica de carrera")
                RunFormCard(form: r.form, peers: peers).id("form")
            }
            RunLoadCard(analysis: r, effort: run.watchMember?.effortScore, peers: peers)
        }
    }
}

private struct RunPulseCard: View {
    let analysis: RunAnalysis
    let series: RunSeries
    let zones: HRZones
    /// Lo que bajó en el primer minuto tras acabar.
    let drop: Double?

    var body: some View {
        let samples = self.samples
        Card(spacing: 16) {
            SectionHeader(title: "Tu pulso", trailing: analysis.hrSource?.label)
            MeasureGrid {
                Stat(name: "de media", value: RunFormat.number(analysis.avgHR), unit: "lpm", size: 26)
                if let top = analysis.maxHR { Stat(name: "máximo", value: RunFormat.number(top), unit: "lpm", size: 26) }
                if let drop { Stat(name: "menos en 1 min al parar", value: RunFormat.number(drop), unit: "lpm", size: 26) }
            }
            if samples.count > 1 { HeartRateChart(samples: samples, zones: zones, height: 170) }
        }
    }

    /// Unas 300 muestras: más no caben en el ancho de la pantalla.
    private var samples: [HeartRateChart.Sample] {
        let source = series.hrSource ?? .appleHealth
        return stride(from: 0, to: series.count, by: max(1, series.count / 300)).compactMap { i in
            series.hr[i].map { HeartRateChart.Sample(time: series.start.addingTimeInterval(series.t[i]), bpm: $0, source: source) }
        }
    }
}

/// El tiempo en cada zona, de pulso, de ritmo o de potencia: de la más fuerte a la más suave.
private struct RunZonesDetailCard: View {
    let analysis: RunAnalysis
    let zones: HRZones
    @State private var kind: Kind = .heartRate

    private enum Kind: String, CaseIterable, Identifiable {
        case heartRate, pace, power

        var id: String { rawValue }

        var label: String {
            switch self {
            case .heartRate: return "Pulso"
            case .pace: return "Ritmo"
            case .power: return "Potencia"
            }
        }
    }

    private static let powerNames = ["Suave", "Moderada", "Umbral", "Intervalos", "Máxima"]

    private func seconds(_ kind: Kind) -> [Double] {
        switch kind {
        case .heartRate: return analysis.hrZoneSeconds
        case .pace: return analysis.paceZoneSeconds ?? []
        case .power: return analysis.powerZoneSeconds ?? []
        }
    }

    var body: some View {
        let available = Kind.allCases.filter { seconds($0).reduce(0, +) > 0 }
        if let first = available.first {
            let shown = available.contains(kind) ? kind : first
            Card(spacing: 16) {
                SectionHeader(title: "Tiempo en cada zona", trailing: available.count > 1 ? nil : Format.inSentence(shown.label))
                if available.count > 1 {
                    Picker("Zonas", selection: Binding(get: { shown }, set: { kind = $0 })) {
                        ForEach(available) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                switch shown {
                case .heartRate: ZoneRows(minutes: analysis.hrZoneSeconds.map { Int(($0 / 60).rounded()) }, zones: zones)
                case .pace: rows(seconds(.pace), code: "R", names: RunZonesView.paceNames, colors: Palette.zones)
                case .power: rows(seconds(.power), code: "P", names: Self.powerNames, colors: Array(Palette.zones.dropFirst()))
                }
            }
        }
    }

    /// Como las del pulso.
    private func rows(_ seconds: [Double], code: String, names: [String], colors: [Color]) -> some View {
        let top = max(seconds.max() ?? 1, 1)
        return VStack(spacing: 12) {
            ForEach(Array(seconds.indices.reversed()), id: \.self) { i in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(code)\(i + 1)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(names[min(i, names.count - 1)]).font(.subheadline).foregroundStyle(Palette.textSecondary)
                        Spacer(minLength: 8)
                        Text(Format.duration(minutes: seconds[i] / 60)).metric(16, .semibold)
                    }
                    ProgressMeter(progress: seconds[i] / top, color: colors[min(i, colors.count - 1)])
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Lo que te costó cada metro y si el pulso se fue despegando del ritmo.
private struct RunEfficiencyCard: View {
    let analysis: RunAnalysis
    let peers: RunPeers?

    var body: some View {
        let r = analysis
        if r.efficiencyFactor != nil || r.decouplingPct != nil || r.intensityFactor != nil {
            Card(spacing: 16) {
                SectionHeader(title: r.efficiencyFactor == nil && r.decouplingPct == nil ? "Intensidad" : "Eficiencia aeróbica")
                MeasureGrid(columns: 2) {
                    if let d = r.decouplingPct {
                        Measure(name: "Desacoplamiento (Pa:FC)", value: Format.change(d, digits: 1), unit: "%", note: "bien, hasta el 5 %") {
                            ScaleMeter(value: d, domain: -5...15, band: -5...5)
                        }
                    }
                    if let ef = r.efficiencyFactor {
                        PeerMeasure(name: "Eficiencia", value: ef, unit: "m/min por latido", peers: peers, key: \.efficiency,
                                    format: { Format.decimal($0, digits: 2) })
                    }
                    if let i = r.intensityFactor {
                        Measure(name: "Intensidad", value: RunFormat.number(i * 100), unit: "%", note: "de tu ritmo umbral") {
                            ScaleMeter(value: i * 100, domain: 50...120, band: nil, mark: (100, "umbral"))
                        }
                    }
                    if let drift = r.hrDriftPct {
                        Measure(name: "Deriva del pulso", value: Format.change(drift, digits: 1), unit: "%", note: "de una mitad a la otra")
                    }
                }
                if let text = verdict { Text(text).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
    }

    private var verdict: String? {
        guard let d = analysis.decouplingPct else { return nil }
        switch d {
        case ..<5: return "Menos del 5 %: buena base aeróbica para este ritmo y esta duración."
        case 5..<10: return "Entre el 5 y el 10 %: algo de deriva; puede ser el calor, la hidratación o que el ritmo roza tu límite aeróbico."
        default: return "Más del 10 %: mucha deriva. Baja el ritmo en las tiradas largas o revisa hidratación y calor."
        }
    }
}

private extension FormMetric {
    /// La escala en la que se dibuja y la franja buena. La zancada y la potencia dependen del ritmo: no la tienen.
    var scale: (domain: ClosedRange<Double>, good: ClosedRange<Double>)? {
        switch metric {
        case .cadence: return (150...190, 170...190)
        case .groundContact: return (200...320, 200...260)
        case .verticalOsc: return (5...12, 5...8.5)
        case .verticalRatio: return (5...10, 5...7.5)
        case .stride, .power: return nil
        }
    }

    var text: (value: String, unit: String) {
        switch metric {
        case .cadence: return (RunFormat.number(value), "ppm")
        case .groundContact: return (RunFormat.number(value), "ms")
        case .verticalOsc: return (Format.decimal(value), "cm")
        case .verticalRatio: return (Format.decimal(value), "%")
        case .stride: return (Format.decimal(value, digits: 2), "m")
        case .power: return (RunFormat.number(value), "W")
        }
    }
}

/// Tu técnica, cada medida en su escala con su valoración; las que dependen del ritmo, frente a tus carreras parecidas.
private struct RunFormCard: View {
    let form: [FormMetric]
    let peers: RunPeers?

    var body: some View {
        let rated = form.filter { $0.scale != nil }, others = form.filter { $0.scale == nil }
        Card(spacing: 18) {
            ForEach(rated) { f in rating(f) }
            if !others.isEmpty {
                if !rated.isEmpty { RowDivider() }
                MeasureGrid(columns: 2) {
                    ForEach(others) { f in
                        VStack(alignment: .leading, spacing: 5) {
                            PeerMeasure(name: f.metric.label, value: f.value, unit: f.text.unit, peers: peers, key: f.metric == .stride ? \.stride : \.power,
                                        format: { v in f.metric == .stride ? Format.decimal(v, digits: 2) : RunFormat.number(v) })
                            Text(f.note).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if !rated.isEmpty { legend }
        }
    }

    private func rating(_ f: FormMetric) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            AdaptiveRow {
                Text(f.metric.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                RatingBadge(rating: f.rating)
                Spacer(minLength: 8)
                Quantity(f.text.value, unit: f.text.unit, size: 22, weight: .semibold)
            }
            if let scale = f.scale { ScaleMeter(value: f.value, domain: scale.domain, band: scale.good) }
            Text(f.note).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private var legend: some View {
        HStack(spacing: 6) {
            Capsule().fill(Palette.textPrimary.opacity(0.35)).frame(width: 18, height: 6)
            Text("la franja buena de cada medida")
        }
        .font(.caption).foregroundStyle(Palette.textSecondary)
        .accessibilityHidden(true)
    }
}

/// Lo que te dejó en el cuerpo y lo que dice de tu forma.
private struct RunLoadCard: View {
    let analysis: RunAnalysis
    /// Esfuerzo según Apple, de 1 a 10.
    let effort: Double?
    let peers: RunPeers?

    var body: some View {
        let r = analysis
        if r.trimp != nil || r.stressScore != nil || r.vo2maxEstimate != nil || effort != nil {
            SectionTitle("Lo que te dejó")
            Card {
                MeasureGrid(columns: 2) {
                    if let trimp = r.trimp { PeerMeasure(name: "Carga (TRIMP)", value: trimp, peers: peers, key: \.trimp) }
                    if let stress = r.stressScore {
                        Measure(name: "Estrés (rTSS)", value: RunFormat.number(stress)) {
                            ScaleMeter(value: stress, domain: 0...max(150, stress), mark: (100, "1 h a umbral"))
                        }
                    }
                    if let vo2 = r.vo2maxEstimate {
                        PeerMeasure(name: "VO₂ máx. estimado", value: vo2, peers: peers, key: \.vo2maxEstimate, format: { Format.decimal($0) })
                    }
                    if let effort {
                        Measure(name: "Esfuerzo (Apple)", value: Format.decimal(effort), unit: "de 10") {
                            TickMeter(progress: effort / 10, color: Palette.strain)
                        }
                    }
                }
            }
        }
    }
}
