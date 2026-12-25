import SwiftUI
import Charts
import MetricsKit
import Insights
import Store
import RunKit
import SyncKit

/// Las tres partes de «Correr»: lo que toca, cómo vas y lo que has corrido.
enum RunsSection: String, CaseIterable, Identifiable {
    case training, progress, runs

    var id: String { rawValue }

    var label: String {
        switch self {
        case .training: return "Entreno"
        case .progress: return "Progreso"
        case .runs: return "Carreras"
        }
    }

    /// Dónde está cada tarjeta que piden las capturas («runs-risk», «runs-records»…).
    init?(card: String) {
        switch card {
        case "training", "goal", "risk": self = .training
        case "performance": self = .progress
        case "records", "segments": self = .runs
        default: return nil
        }
    }
}

/// Pestaña «Correr» (doc. 18): la semana en una esfera y, debajo, el entreno, el progreso o las carreras.
struct RunsHubView: View {
    @Environment(AppModel.self) private var model
    @State private var section: RunsSection = .training
    @State private var openRun: String?
    @State private var openSession: PlannedSession?
    @State private var showStrategy = false
    // Lo elegido en «Progreso» se queda al cambiar de apartado.
    @State private var progress = RunProgressChoice()

    var body: some View {
        let runs = model.runs
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    if runs.summaries.isEmpty {
                        if runs.isLoading || !model.hasLoaded || (model.output != nil && !runs.hasLoaded) {
                            RunsSkeleton()
                        } else {
                            StateCard(symbol: "figure.run", title: "Aún no hay carreras",
                                      message: "Cuando corras con el Apple Watch o con la Fitbit Air, aquí verás cada carrera analizada al detalle, tu forma, tus récords y tus predicciones.")
                        }
                    } else {
                        if model.historyRunning, let h = model.history, !h.isComplete {
                            HistoryBanner(state: h)
                        }
                        RunWeekDial(runs: runs)
                        Picker("Apartado", selection: $section.animation(.snappy)) {
                            ForEach(RunsSection.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        .controlSize(.large)
                        .padding(.vertical, 4)
                        switch section {
                        case .training: RunTrainingSection(runs: runs)
                        case .progress: RunProgressSection(runs: runs, choice: $progress)
                        case .runs: RunLogSection(runs: runs)
                        }
                    }
                }
                .padding(.horizontal, Metrics.page)
                .padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Correr")
            .navigationSubtitle(subtitle(runs))
            .navigationBarTitleDisplayMode(.inline)
            .detailDestinations()
            .navigationDestination(item: $openRun) { id in RunDetailView(runID: id) }
            .navigationDestination(item: $openSession) { s in WorkoutDetailView(workout: s.workout, date: s.date) }
            .navigationDestination(isPresented: $showStrategy) { RaceStrategyView(runs: runs) }
            .task(id: model.dataVersion) {
                await runs.refresh(model: model)
                await openScreenshotScreen(runs, proxy)
            }
            .refreshable { await model.sync(.pull) }
        }
    }

    private func subtitle(_ runs: RunsModel) -> String {
        guard !runs.summaries.isEmpty else { return "" }
        let today = runs.today
        let year = runs.history.totals(from: LocalDate(year: today.year, month: 1, day: 1), to: today)
        return "\(Format.thousands(year.distanceM / 1000)) km en \(String(today.year))"
    }

    /// En las capturas automáticas de CI, abre la pantalla pedida por argumento.
    private func openScreenshotScreen(_ runs: RunsModel, _ proxy: ScrollViewProxy) async {
        guard let screen = AppModel.screenshotScreen else { return }
        if screen == "run" || screen.hasPrefix("run-"), openRun == nil {
            // Para la captura de las series, una carrera de series; para la de segmentos, una que pase por alguno.
            var wanted: RunSummary?
            if screen == "run-intervals" { wanted = runs.summaries.last { $0.intervalLabel != nil && $0.startLat != nil } }
            if screen == "run-segments" { wanted = runs.summaries.last { !runs.efforts(runID: $0.id, model: model).isEmpty } }
            openRun = wanted?.id ?? runs.summaries.last { $0.startLat != nil }?.id ?? runs.summaries.last?.id
        } else if screen == "runs-strategy" || screen == "runs-band", !showStrategy, runs.goal != nil {
            showStrategy = true
        } else if screen == "runs-workout", openSession == nil, let plan = runs.plan {
            // El próximo entreno de calidad del plan, con sus pasos y ritmos.
            let upcoming = plan.sessions.filter { $0.date >= runs.today }
            openSession = upcoming.first { $0.workout.kind.isQuality && $0.workout.kind != .race } ?? upcoming.first
        } else if screen.hasPrefix("runs-"), let wanted = RunsSection(card: String(screen.dropFirst(5))) {
            section = wanted
            try? await Task.sleep(nanoseconds: 600_000_000)
            proxy.scrollTo(String(screen.dropFirst(5)), anchor: .top)
        }
    }
}

/// Mientras se analizan las carreras: el hueco de la esfera y de lo que va debajo.
private struct RunsSkeleton: View {
    var body: some View {
        VStack(spacing: Metrics.gap) {
            Dial(progress: nil, color: Palette.textSecondary, ticks: 160, major: 20) { u in
                Text("Analizando tus carreras…").font(.system(size: max(13, 15 * u), weight: .medium)).foregroundStyle(Palette.textSecondary)
            }
            .frame(maxWidth: 380).padding(.horizontal, 20).padding(.vertical, 14)
            Skeleton(height: 220)
            Skeleton(height: 160)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Analizando tus carreras")
    }
}

/// Mientras llega el historial completo: las carreras antiguas van apareciendo.
struct HistoryBanner: View {
    let state: HistoryImportState

    private var detail: String {
        var text = "Paso \(state.step) de 4 · " + state.phaseLabel
        if let oldest = state.oldestData { text += " · desde " + oldest.formatted(.dateTime.year()) }
        return text
    }

    var body: some View {
        Callout(symbol: "arrow.down.circle", title: "Trayendo tu historial completo", message: detail, isWorking: true) { EmptyView() }
    }
}

// MARK: - Entreno

/// Lo que toca: el plan, la carrera objetivo, hasta dónde puedes cargar y tus ritmos.
private struct RunTrainingSection: View {
    @Environment(AppModel.self) private var model
    let runs: RunsModel

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                PlanAdjustmentsCard(runs: runs)
                TrainingCard(runs: runs)
            }
            .id("training")
            GoalRaceCard(runs: runs).id("goal")
            if let risk = runs.risk { RunRiskCard(risk: risk, runs: runs).id("risk") }
            if model.hrMaxProposal != nil { Card { HRMaxProposalView() } }
            Card(padding: 8, spacing: 0) {
                NavigationLink { RunZonesView(runs: runs) } label: { RunLinkRow(title: "Tus zonas y ritmos", symbol: "speedometer") }
                NavigationLink(value: DetailRoute.shoes) {
                    RunLinkRow(title: "Zapatillas", symbol: "shoe.fill", value: worn.map { "\($0) pide cambio" } ?? shoes, warns: worn != nil)
                }
            }
            .buttonStyle(.pressable)
        }
    }

    /// El par que ya ha pasado de sus km, si lo hay.
    private var worn: String? {
        let km = runs.history.shoeKilometers(shoes: runs.shoes, assignments: runs.assignments)
        return runs.shoes.first { !$0.retired && (km[$0.id] ?? $0.startKm) >= $0.limitKm }?.name
    }

    /// «428 de 700 km» de las que usas.
    private var shoes: String? {
        let active = runs.shoes.filter { !$0.retired }
        guard let shoe = active.first(where: \.isDefault) ?? active.first else { return nil }
        let used = runs.history.shoeKilometers(shoes: runs.shoes, assignments: runs.assignments)[shoe.id] ?? shoe.startKm
        return "\(Format.thousands(used)) de \(Format.thousands(shoe.limitKm)) km"
    }
}

/// Una fila que abre otra pantalla, con su dato a la derecha si lo tiene.
struct RunLinkRow: View {
    var title: String
    var symbol: String
    var value: String? = nil
    /// Hay algo que mirar: el dato, en ámbar y con su aviso.
    var warns = false

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).frame(width: 26).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            Text(title).foregroundStyle(Palette.textPrimary)
            Spacer(minLength: 8)
            if let value {
                HStack(spacing: 5) {
                    if warns { Image(systemName: "exclamationmark.triangle.fill").accessibilityHidden(true) }
                    Text(value).monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
                .font(.footnote).foregroundStyle(warns ? Palette.recoveryMedium : Palette.textSecondary)
            }
            Chevron()
        }
        .font(.subheadline.weight(.medium))
        .padding(.horizontal, 10).frame(minHeight: 46)
        .contentShape(Rectangle())
    }
}

extension LoadRiskLevel {
    var color: Color {
        switch self {
        case .low: return Palette.textSecondary
        case .optimal: return Palette.recoveryHigh
        case .caution: return Palette.recoveryMedium
        case .high: return Palette.recoveryLow
        }
    }

    var symbol: String {
        switch self {
        case .low: return "arrow.down"
        case .optimal: return "checkmark"
        case .caution: return "exclamationmark"
        case .high: return "exclamationmark.triangle.fill"
        }
    }
}

struct RunRiskCard: View {
    let risk: InjuryRisk
    let runs: RunsModel

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Riesgo de lesión", trailing: risk.ratio == nil ? nil : risk.includesToday ? "con lo de hoy" : "hasta ayer")
            AdaptiveRow(spacing: 12) {
                Quantity(risk.ratio.map { Format.decimal($0, digits: 2) }, size: 38)
                if let level = risk.level { Pill(text: level.label, symbol: level.symbol, color: level.color) }
            }
            Text(risk.advice).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            let points = risk.points.compactMap { p in p.ratio.map { DayPoint(date: p.date.start(), value: min($0, 2)) } }
            if points.count >= 7 {
                TrendChart(points: points, color: Palette.textPrimary, band: 0.8...1.3, showAverage: false, yDomain: 0.4...2, height: 120,
                           format: { Format.decimal($0, digits: 2) }, bandLabel: "Zona óptima, de 0,8 a 1,3", limit: (1.5, "Riesgo alto"))
            }
            if let safe = risk.safeLongRunM {
                RowDivider()
                VStack(alignment: .leading, spacing: 2) {
                    DataRow(name: "Tu próxima tirada larga", value: "hasta \(RunFormat.planned(safe))")
                    Text("Un 10\(Format.space)% más que la más larga del último mes.").font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            }
            if !risk.spikes.isEmpty {
                RowDivider()
                Text("Carreras más largas de lo que venías haciendo").font(.subheadline.weight(.semibold))
                ForEach(risk.spikes) { spike in
                    NavigationLink(value: DetailRoute.run(spike.runID)) {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.up.right").font(.footnote.weight(.bold))
                                .foregroundStyle(spike.level == .moderate || spike.level == .returning ? Palette.recoveryMedium : Palette.recoveryLow).accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                AdaptiveRow(spacing: 8) {
                                    Text(RunFormat.distance(spike.distanceM)).fontWeight(.medium).foregroundStyle(Palette.textPrimary)
                                    Spacer(minLength: 8)
                                    Text(RunFormat.shortDate(spike.date, today: runs.today)).foregroundStyle(Palette.textSecondary)
                                }
                                Text(spike.increasePct.map { "\(spike.level.label) · +\(Format.percent($0))" } ?? spike.level.label)
                                    .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                            Chevron()
                        }
                        .font(.subheadline).monospacedDigit()
                        .frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .buttonStyle(.pressable)
                }
            }
            Text("Tu carga de los últimos 7 días entre la de los últimos 28, con todo el día y no solo lo que corres.")
                .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Tus zonas de pulso, de ritmo y de potencia, y para qué sirve cada ritmo de entrenamiento.
struct RunZonesView: View {
    @Environment(AppModel.self) private var model
    let runs: RunsModel

    static let paceNames = ["Recuperación", "Suave (E)", "Maratón (M)", "Umbral (T)", "Intervalos (I)", "Repeticiones (R)"]
    private static let powerNames = ["Suave", "Moderada", "Umbral", "Intervalos", "Máxima"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if let vdot = runs.context.vdot {
                    Card(spacing: 14) {
                        SectionHeader(title: "Ritmos de entrenamiento", trailing: "VDOT \(Format.decimal(vdot))")
                        ForEach(RunPhysiology.trainingPaces(vdot: vdot), id: \.zone) { p in
                            VStack(alignment: .leading, spacing: 2) {
                                AdaptiveRow {
                                    Text(p.zone.label).font(.subheadline.weight(.semibold))
                                    Spacer(minLength: 8)
                                    Text(paceRange(p)).metric(17, .semibold)
                                }
                                Text(p.zone.purpose).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                if let z = model.output?.current?.zones {
                    Card(spacing: 12) {
                        SectionHeader(title: "Zonas de pulso")
                        ForEach((1...5).reversed(), id: \.self) { i in
                            let lower = Int(z.lowerBounds[i - 1].rounded())
                            let upper = i < 5 ? Int(z.lowerBounds[i].rounded()) - 1 : Int(z.hrMax.rounded())
                            row("Z\(i)", ZoneRows.names[i], "\(lower)–\(upper) lpm", Palette.zones[i])
                        }
                        Text("Se mueven con tu pulso en reposo. FC máxima: \(HRMaxProposal.origin(profile: model.displayProfile, on: runs.today)). Se cambia en Perfil › Tus datos.")
                            .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let vdot = runs.context.vdot {
                    let bounds = RunPhysiology.paceZoneBounds(vdot: vdot)
                    Card(spacing: 12) {
                        SectionHeader(title: "Zonas de ritmo")
                        ForEach((0..<6).reversed(), id: \.self) { i in
                            let slow = i == 0 ? nil : bounds[i - 1], fast = i < 5 ? bounds[i] : nil
                            row("R\(i + 1)", Self.paceNames[i], fast == nil ? "< \(RunFormat.paceFromSpeed(slow))" : (slow == nil ? "> \(RunFormat.paceFromSpeed(fast))"
                                : "\(RunFormat.paceFromSpeed(slow))–\(RunFormat.paceFromSpeed(fast))"), Palette.zones[i])
                        }
                    }
                }
                if let cp = runs.context.criticalPower {
                    let factors = [0.0, 0.80, 0.90, 1.00, 1.15]
                    Card(spacing: 12) {
                        SectionHeader(title: "Zonas de potencia", trailing: "crítica ≈ \(Int(cp.rounded())) W")
                        ForEach((0..<5).reversed(), id: \.self) { i in
                            row("P\(i + 1)", Self.powerNames[i], i < 4 ? "\(Int((factors[i] * cp).rounded()))–\(Int((factors[i + 1] * cp).rounded())) W"
                                : "> \(Int((factors[4] * cp).rounded())) W", Palette.zones[i + 1])
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Tus zonas y ritmos")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ code: String, _ name: String, _ value: String, _ color: Color) -> some View {
        HStack(spacing: 10) {
            Capsule().fill(color).frame(width: 4, height: 22).accessibilityHidden(true)
            Text(code).fontWeight(.semibold).monospacedDigit()
            DataRow(name: name, value: value)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private func paceRange(_ p: TrainingPace) -> String {
        p.slowSpeed == p.fastSpeed ? RunFormat.paceFromSpeed(p.fastSpeed) + " /km"
            : "\(RunFormat.paceFromSpeed(p.fastSpeed))–\(RunFormat.paceFromSpeed(p.slowSpeed)) /km"
    }
}

// MARK: - Progreso

/// Cómo vas: volumen, forma, lo que puedes correr y cómo cambia cada medida.
private struct RunProgressSection: View {
    let runs: RunsModel
    @Binding var choice: RunProgressChoice

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            RunVolumeCard(runs: runs, scale: $choice.scale)
            RunFitnessCard(runs: runs)
            RunPerformanceCard(runs: runs).id("performance")
            RunVO2Card(runs: runs, range: $choice.vo2Range)
            RunTrendsCard(runs: runs, metric: $choice.metric, range: $choice.range)
        }
    }
}

/// Qué se está mirando en «Progreso».
struct RunProgressChoice {
    var scale: RunVolumeScale = .weeks
    var vo2Range: RunRange = .halfYear
    var metric: RunTrendMetric = .efficiency
    var range: RunRange = .halfYear
}

/// Escala del volumen: semanas, meses o años.
enum RunVolumeScale: String, CaseIterable, Identifiable {
    case weeks, months, years
    var id: String { rawValue }
    var label: String {
        switch self {
        case .weeks: return "Semanas"
        case .months: return "Meses"
        case .years: return "Años"
        }
    }
}

/// Periodo de las gráficas largas (VO₂ máx. y tendencias).
enum RunRange: Int, CaseIterable, Identifiable {
    case halfYear = 180, year = 365, all = 36_500
    var id: Int { rawValue }
    var label: String {
        switch self {
        case .halfYear: return "6 meses"
        case .year: return "1 año"
        case .all: return "Todo"
        }
    }
}

struct RunVolumeCard: View {
    let runs: RunsModel
    @Binding var scale: RunVolumeScale

    private var streak: String? {
        let weeks = runs.history.weekStreak(today: runs.today)
        return weeks > 1 ? "\(weeks) semanas seguidas" : nil
    }

    private var periods: [RunPeriod] {
        switch scale {
        case .weeks: return runs.history.weeks(count: 12, today: runs.today)
        case .months: return runs.history.months(count: 12, today: runs.today)
        case .years:
            let first = runs.summaries.first?.date.year ?? runs.today.year
            return runs.history.years(count: max(2, min(15, runs.today.year - first + 1)), today: runs.today)
        }
    }

    var body: some View {
        let list = periods
        Card(spacing: 14) {
            SectionHeader(title: "Volumen", trailing: streak)
            Picker("Periodo", selection: $scale) {
                ForEach(RunVolumeScale.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            VolumeChart(periods: list, scale: scale, firstRun: runs.summaries.first?.date)
            if let last = list.last {
                MeasureGrid {
                    Stat(name: scale == .weeks ? "esta semana" : (scale == .months ? "este mes" : "este año"), value: Format.decimal(last.distanceM / 1000), unit: "km", size: 20)
                    if let before = list.dropLast().last {
                        Stat(name: scale == .weeks ? "la anterior" : "el anterior", value: Format.decimal(before.distanceM / 1000), unit: "km", size: 20)
                    }
                    Stat(name: last.runs == 1 ? "carrera" : "carreras", value: "\(last.runs)", size: 20)
                    if last.runs > 0 {
                        Stat(name: "corriendo", time: last.movingS, size: 20)
                        Stat(name: "la más larga", value: Format.decimal(last.longestM / 1000), unit: "km", size: 20)
                        Stat(name: "de desnivel", value: Format.thousands(last.elevationM), unit: "m", size: 20)
                    }
                }
            }
        }
    }
}

struct RunFitnessCard: View {
    let runs: RunsModel

    static func advice(_ points: [FitnessPoint]) -> String {
        guard let last = points.last else { return "" }
        let week = points.count > 7 ? last.fitness - points[points.count - 8].fitness : 0
        var text: String
        switch last.form {
        case 5...: text = "Estás fresco: buen momento para competir o para una sesión exigente."
        case -10..<5: text = "En equilibrio: la carga y el descanso están compensados."
        case -30 ..< -10: text = "Cargando: estás construyendo forma. Cuida el sueño y los días suaves."
        default: text = "Mucha fatiga acumulada: baja el volumen unos días para asimilarlo."
        }
        if week > 6 { text += " Tu forma sube muy deprisa: vigila el riesgo de lesión." }
        return text
    }

    var body: some View {
        let points = runs.history.fitness(days: 90, today: runs.today)
        Card(spacing: 14) {
            SectionHeader(title: "Forma y fatiga", trailing: "90 días")
            if let last = points.last {
                MeasureGrid {
                    Stat(name: "forma", value: "\(Int(last.fitness.rounded()))", size: 28)
                    Stat(name: "fatiga", value: "\(Int(last.fatigue.rounded()))", size: 28)
                    Stat(name: "frescura", value: Format.signed(last.form), size: 28)
                }
                Text(Self.advice(points)).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                FitnessChart(points: points)
                Text("Con la carga de tus carreras: la forma es la de las seis últimas semanas y la fatiga, la de la última.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct RunPerformanceCard: View {
    let runs: RunsModel

    private func basis(_ v: VDOTEstimate) -> String {
        if v.fromEstimates { return "Según el VO₂ máx. estimado de tus últimas carreras." }
        guard let d = v.distance, let s = v.seconds, let date = v.date else { return "" }
        let effort = "tus \(d.label) en \(RunFormat.time(s)) (\(RunFormat.shortDate(date, today: runs.today)))"
        // Las marcas de entrenamiento se quedan cortas: si el VO₂ estimado apunta más alto, el VDOT es la media de ambos.
        return v.blended ? "Por \(effort) y por el VO₂ máx. estimado de tus últimas carreras." : "Por \(effort)."
    }

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Lo que puedes correr hoy")
            if let v = runs.history.vdot(today: runs.today) {
                MeasureGrid(columns: 2) {
                    ForEach(runs.history.predictions(vdot: v.value), id: \.distance) { p in
                        Measure(name: p.distance.label, value: RunFormat.time(p.seconds), note: RunFormat.pace(p.seconds / p.distance.rawValue * 1000) + " /km", size: 26)
                    }
                }
                RowDivider()
                DataRow(name: "VDOT de Daniels", value: Format.decimal(v.value))
                Text(basis(v)).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Corre 3 km o más a tope, o varias carreras con FC, y calcularemos tus predicciones y tus ritmos.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
    }
}

struct RunVO2Card: View {
    let runs: RunsModel
    @Binding var range: RunRange

    private struct Plot {
        var values: [DatedValue] = []
        /// Series con un valor por carrera: se dibuja su media móvil.
        var smoothed: Set<String> = ["Estimado"]
    }

    private var data: Plot {
        let from = runs.today.adding(days: -range.rawValue)
        let recent = runs.summaries.filter { $0.date >= from }
        var d = Plot()
        let measured = runs.vo2.filter { $0.date >= from }.map { v in
            DatedValue(date: v.date.start(), value: v.value, series: v.source == .appleHealth ? "Apple Watch" : "Fitbit Air")
        }
        d.values = measured + recent.compactMap { s in s.vo2maxEstimate.map { DatedValue(date: s.start, value: $0, series: "Estimado") } }
        // El que da la Fitbit en cada carrera, solo si no llega el diario (es casi el mismo dato y la línea iría en zigzag).
        if !measured.contains(where: { $0.series == "Fitbit Air" }) {
            d.values += recent.compactMap { s in s.fitbitVO2max.map { DatedValue(date: s.start, value: $0, series: "Fitbit Air") } }
            d.smoothed.insert("Fitbit Air")
        }
        d.values.sort { $0.date < $1.date }
        return d
    }

    /// El último valor de cada fuente (en las de cada carrera, la media de las 5 últimas).
    private func latest(_ d: Plot) -> [(series: String, value: Double)] {
        ["Apple Watch", "Fitbit Air", "Estimado"].compactMap { series in
            let list = d.values.filter { $0.series == series }.map(\.value)
            guard let last = list.last else { return nil }
            return (series, d.smoothed.contains(series) ? (Stats.mean(Array(list.suffix(5))) ?? last) : last)
        }
    }

    var body: some View {
        let d = data
        if !d.values.isEmpty {
            Card(spacing: 14) {
                SectionHeader(title: "VO₂ máx.", trailing: "ml/kg/min")
                MeasureGrid {
                    ForEach(latest(d), id: \.series) { item in Stat(name: item.series, value: Format.decimal(item.value), size: 24) }
                }
                Picker("Periodo", selection: $range) {
                    ForEach(RunRange.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
                DatedValueChart(values: d.values, formatter: { Format.decimal($0) },
                                colors: ["Apple Watch": Palette.watch, "Fitbit Air": Palette.fitbit, "Estimado": Palette.textSecondary],
                                smoothed: d.smoothed)
                Text("«Estimado» sale del ritmo y la FC de cada carrera: los puntos son cada una y la línea, la media de cinco.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct RunTrendsCard: View {
    let runs: RunsModel
    @Binding var metric: RunTrendMetric
    @Binding var range: RunRange

    private var values: [DatedValue] {
        runs.history.trend(metric, days: range.rawValue, today: runs.today).map { DatedValue(date: $0.date, value: $0.value, series: "Valor") }
    }

    private func format(_ v: Double) -> String {
        switch metric {
        case .pace: return Format.pace(secondsPerKm: v)
        case .efficiency, .stride: return Format.decimal(v, digits: 2)
        case .vo2max, .verticalOsc: return Format.decimal(v)
        case .decoupling: return Format.decimal(v) + " %"
        default: return "\(Int(v.rounded()))"
        }
    }

    private func change(_ list: [DatedValue]) -> (text: String, isGood: Bool?)? {
        guard list.count >= 4 else { return nil }
        let third = max(1, list.count / 3)
        guard let a = Stats.mean(list.prefix(third).map(\.value)), let b = Stats.mean(list.suffix(third).map(\.value)), a != 0 else { return nil }
        let better = metric.higherIsBetter ? b > a : b < a
        let pct = abs(b - a) / abs(a) * 100
        if pct < 1 { return ("Estable: \(format(b))", nil) }
        return ("\(better ? "Mejora" : "Empeora") un \(Format.decimal(pct)) %: de \(format(a)) a \(format(b))", better)
    }

    var body: some View {
        let list = values
        Card(spacing: 14) {
            SectionHeader(title: "Cómo cambia tu carrera")
            Menu {
                Picker("Medida", selection: $metric) {
                    ForEach(RunTrendMetric.allCases) { m in Text(m.label).tag(m) }
                }
            } label: {
                HStack(spacing: 6) {
                    Text(metric.label)
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).accessibilityHidden(true)
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Palette.nested, in: Capsule())
            }
            Picker("Periodo", selection: $range) {
                ForEach(RunRange.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            if list.count >= 2 {
                if let change = change(list) {
                    Label(change.text, systemImage: change.isGood == nil ? "equal" : (change.isGood == true ? "arrow.up.right" : "arrow.down.right"))
                        .font(.subheadline)
                        .labelStyle(TintedIconLabel(tint: change.isGood == nil ? Palette.textSecondary : (change.isGood == true ? Palette.recoveryHigh : Palette.recoveryMedium)))
                }
                DatedValueChart(values: list, reversed: !metric.higherIsBetter, formatter: format, smoothed: ["Valor"])
                if metric == .efficiency {
                    Text("Eficiencia: metros por minuto (ajustados por pendiente) por cada latido. Si sube, corres más rápido con el mismo pulso.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Hacen falta al menos dos carreras con este dato.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
    }
}

// MARK: - Carreras

/// Lo que has corrido: las últimas, los récords y tus segmentos.
private struct RunLogSection: View {
    let runs: RunsModel
    /// En la pestaña, las últimas; el resto, en «Todas tus carreras».
    private static let shown = 6

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            Card(spacing: 14) {
                SectionHeader(title: "Últimas carreras")
                ForEach(Array(runs.summaries.suffix(Self.shown).reversed())) { s in
                    NavigationLink(value: DetailRoute.run(s.id)) { RunListRow(summary: s, isRecord: runs.recordIDs.contains(s.id)) }.buttonStyle(.pressable)
                }
                if runs.summaries.count > Self.shown {
                    RowDivider()
                    NavigationLink { AllRunsView() } label: { CardLinkLabel(title: "Todas tus carreras (\(runs.summaries.count))") }.buttonStyle(.pressable)
                }
            }
            RunRecordsCard(runs: runs).id("records")
            SegmentsCard(runs: runs).id("segments")
        }
    }
}

struct RunRecordsCard: View {
    let runs: RunsModel
    static let shown: [RaceDistance] = [.k1, .mile, .k3, .k5, .k10, .half, .marathon]

    private func row(_ name: String, value: String, date: LocalDate, runID: String) -> some View {
        NavigationLink(value: DetailRoute.run(runID)) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(name).foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 8)
                Text(RunFormat.shortDate(date, today: runs.today)).font(.footnote).foregroundStyle(Palette.textSecondary)
                Text(value).metric(18, .semibold).foregroundStyle(Palette.textPrimary)
                Chevron()
            }
            .font(.subheadline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }

    var body: some View {
        let records = runs.history.records().filter { Self.shown.contains($0.distance) }
        if !records.isEmpty {
            Card(spacing: 14) {
                SectionHeader(title: "Tus récords", symbol: "trophy.fill", tint: Palette.recoveryMedium)
                ForEach(records) { r in row(r.distance.label, value: RunFormat.time(r.seconds), date: r.date, runID: r.runID) }
                RowDivider()
                if let longest = runs.history.longestRun {
                    row("La más larga", value: RunFormat.distance(longest.distanceM), date: longest.date, runID: longest.id)
                }
                if let climb = runs.history.biggestClimb, let gain = climb.elevationGainM {
                    row("Más desnivel", value: "\(Int(gain.rounded())) m", date: climb.date, runID: climb.id)
                }
            }
        }
    }
}

/// Las carreras de un mes, con lo que suman.
struct RunMonthSection: View {
    struct Month: Identifiable {
        var id: String
        var title: String
        var items: [RunSummary]
    }

    let month: Month
    let recordIDs: Set<String>

    static func months(_ summaries: [RunSummary]) -> [Month] {
        var out: [Month] = []
        for s in summaries.reversed() {
            let key = "\(s.date.year)-\(s.date.month)"
            if out.last?.id == key { out[out.count - 1].items.append(s) } else {
                out.append(Month(id: key, title: "\(Format.sentenceStart(Format.monthName(s.date.month))) \(String(s.date.year))", items: [s]))
            }
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            SectionTitle(month.title, detail: "\(Format.decimal(month.items.reduce(0) { $0 + $1.distanceM } / 1000)) km · \(RunFormat.count(month.items.count, "carrera", "carreras"))")
            Card(spacing: 14) {
                ForEach(month.items) { s in
                    NavigationLink(value: DetailRoute.run(s.id)) { RunListRow(summary: s, isRecord: recordIDs.contains(s.id)) }.buttonStyle(.pressable)
                }
            }
        }
    }
}

/// Todas tus carreras, por meses y con filtro por año y distancia (con años de historial, la lista se carga al desplazarte).
struct AllRunsView: View {
    @Environment(AppModel.self) private var model
    @State private var year: Int?
    /// Filtro por distancia (índice en `bands`).
    @State private var band: Int?
    static let bands: [(title: String, range: Range<Double>)] = [
        ("< 5 km", 0..<5000), ("5–10 km", 5000..<10_000), ("10–21 km", 10_000..<21_000), ("> 21 km", 21_000..<Double.infinity),
    ]

    var body: some View {
        let runs = model.runs
        let years = Array(Set(runs.summaries.map(\.date.year))).sorted(by: >)
        let list = runs.summaries.filter { s in
            (year == nil || s.date.year == year) && (band.map { Self.bands[$0].range.contains(s.distanceM) } ?? true)
        }
        let totals = RunHistory(summaries: list).totals(from: list.first?.date ?? runs.today, to: list.last?.date ?? runs.today)
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.gap, pinnedViews: []) {
                ChipRow(items: [nil] + years.map(Optional.some), selection: $year) { $0.map { String($0) } ?? "Todos los años" }
                ChipRow(items: [nil] + Self.bands.indices.map(Optional.some), selection: $band) { $0.map { Self.bands[$0].title } ?? "Cualquier distancia" }
                if list.isEmpty {
                    Text("Ninguna carrera con ese filtro.").font(.subheadline).foregroundStyle(Palette.textSecondary).padding(4)
                } else {
                    Card {
                        MeasureGrid {
                            Stat(name: "km", value: Format.thousands(totals.distanceM / 1000), size: 26)
                            Stat(name: totals.runs == 1 ? "carrera" : "carreras", value: "\(totals.runs)", size: 26)
                            Stat(name: "corriendo", time: totals.movingS, size: 26)
                        }
                    }
                }
                ForEach(RunMonthSection.months(list)) { month in
                    RunMonthSection(month: month, recordIDs: runs.recordIDs)
                }
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Todas tus carreras")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct RunListRow: View {
    let summary: RunSummary
    let isRecord: Bool

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(symbol: isRecord ? "trophy.fill" : summary.kind.symbolName, color: isRecord ? Palette.recoveryMedium : Palette.strain, size: 38).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).lineLimit(1)
                Text(detail).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Quantity(Format.decimal(summary.distanceM / 1000), unit: "km", size: 19, weight: .semibold)
                SourceBadges(sources: summary.sources)
            }
            .layoutPriority(1)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(isRecord ? "con récord" : "")
    }

    private var detail: String {
        let day = "\(Format.weekdayName(summary.date).prefix(3)) \(summary.date.day) \(Format.monthName(summary.date.month).prefix(3))"
        return [day, summary.intervalLabel ?? "\(RunFormat.pace(summary.avgPace)) /km", summary.avgHR.map { "\(Int($0.rounded())) lpm" }].compactMap { $0 }.joined(separator: " · ")
    }
}
