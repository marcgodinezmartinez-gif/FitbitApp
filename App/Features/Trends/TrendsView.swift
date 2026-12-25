import SwiftUI
import Charts
import MetricsKit
import Insights

// Tendencias (doc. 11 §5): cómo vas frente a los días anteriores, cada métrica sobre su rango habitual, la semana pasada, el año y lo que
// influye en tu recuperación. Y la pantalla de una métrica, con su gráfica grande.

// MARK: - Periodos

/// Los días que se miran de una vez, siempre hasta hoy.
private enum TrendPeriod: Int, CaseIterable, Identifiable {
    case week = 7, month = 30, quarter = 90, year = 365
    /// El historial completo.
    case all = 36_500

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .week: return "7 d"
        case .month: return "30 d"
        case .quarter: return "90 d"
        case .year: return "1 año"
        case .all: return "Todo"
        }
    }

    /// De cuántos días son las medias: «media de 30 días».
    var averageLabel: String {
        switch self {
        case .year: return "media de un año"
        case .all: return "media de todo"
        default: return "media de \(rawValue) días"
        }
    }

    /// Con qué se compara, detrás de «por encima» o de «a la»: «de los 30 días anteriores».
    var ofPrevious: String { self == .year ? "del año anterior" : "de los \(rawValue) días anteriores" }

    /// Cuándo fue: «50,2 ms de media los 30 días anteriores».
    var whenPrevious: String { self == .year ? "el año anterior" : "los \(rawValue) días anteriores" }

    /// Lo que se dice si todavía no hay con qué comparar.
    var noPrevious: String {
        self == .year ? "Aún no hay un año anterior con el que comparar" : "Aún no hay \(rawValue) días anteriores con los que comparar"
    }

    /// Cuántos puntos lleva la curva de una casilla: con uno por día, en un hueco tan pequeño solo se vería ruido.
    var dots: Int {
        switch self {
        case .week: return 7
        case .month: return 10
        case .quarter: return 13
        case .year, .all: return 12
        }
    }

    var dotLabel: String? {
        switch self {
        case .week: return "un punto por día"
        case .month: return "un punto cada 3 días"
        case .quarter: return "un punto por semana"
        case .year: return "un punto por mes"
        case .all: return nil
        }
    }

    /// Cuántas barras lleva la cabecera en cada periodo.
    var bars: Int {
        switch self {
        case .week: return 7
        case .month, .quarter: return 30
        case .year: return 26
        case .all: return 40
        }
    }
}

/// El periodo que se mira. Más allá de la ventana del motor hace falta el historial completo.
private struct PeriodPicker: View {
    @Binding var period: TrendPeriod
    @Environment(AppModel.self) private var model

    var body: some View {
        Picker("Periodo", selection: $period.animation(.snappy)) {
            ForEach(TrendPeriod.allCases) { Text($0.label).tag($0) }
        }
        .pickerStyle(.segmented)
        .controlSize(.large)
        .padding(.vertical, 4)
        .task(id: "\(period.rawValue)-\(model.dataVersion)") {
            if period.rawValue > 180 { await model.loadHistoryCycles() }
        }
    }
}

/// «25 nov – 24 dic», «18–24 dic» o, si cambia el año, «25 dic 2025 – 24 dic 2026».
private func dateRange(_ a: LocalDate, _ b: LocalDate) -> String {
    let last = RunFormat.shortDate(b, today: a)
    return a.year == b.year && a.month == b.month ? "\(a.day)–\(last)" : "\(RunFormat.shortDate(a, today: b)) – \(last)"
}

// MARK: - Las métricas y lo que cambian

extension DayMetric {
    var color: Color {
        switch self {
        case .recovery: return Palette.recoveryHigh
        case .hrv, .rhr, .respiratory, .spo2, .skinTemp: return Palette.vital
        case .sleep, .sleepPerformance: return Palette.sleep
        case .strain: return Palette.strain
        case .zoneMinutes: return Palette.zones[3]
        case .steps: return Palette.fitbit
        case .stress: return Palette.stress
        }
    }
}

fileprivate extension DayMetric {
    /// Para las casillas, donde hay poco sitio.
    var shortTitle: String {
        switch self {
        case .sleepPerformance: return "Rendimiento"
        case .respiratory: return "Respiración"
        case .skinTemp: return "Temperatura"
        default: return title
        }
    }

    /// Una media varía menos que un día suelto: las de la VFC y el pulso, sin un decimal, parecerían siempre la misma.
    var meanDigits: Int { self == .hrv || self == .rhr ? 1 : digits }

    /// La unidad que va junto a la cifra. El sueño ya lleva sus horas, y los pasos se llaman como su unidad.
    var figureUnit: String? { self == .sleep || self == .steps || unit.isEmpty ? nil : unit }

    /// Se cuenta día a día: va en barras. Lo que varía poco de un día a otro, en una curva.
    var isCounted: Bool {
        switch self {
        case .recovery, .sleep, .sleepPerformance, .strain, .zoneMinutes, .steps: return true
        case .hrv, .rhr, .stress, .respiratory, .spo2, .skinTemp: return false
        }
    }

    /// La cifra sin su unidad: «7 h 15», «16.989», «52,3».
    func written(_ v: Double, digits: Int) -> String {
        switch self {
        case .sleep: return DayDial.short(v * 60)
        case .steps: return Format.thousands(v)
        default: return Format.decimal(v, digits: digits)
        }
    }

    /// La cifra con su unidad: «52,3 lpm».
    func full(_ v: Double, digits: Int) -> String { [written(v, digits: digits), figureUnit].compactMap { $0 }.joined(separator: " ") }

    /// Una media, con el redondeo con el que se escribe.
    func rounded(_ v: Double) -> Double {
        let scale = self == .sleep ? 60 : pow(10, Double(meanDigits))
        return (v * scale).rounded() / scale
    }

    /// Una diferencia, sin signo. Entre porcentajes son puntos.
    func amount(_ delta: Double) -> (value: String, unit: String?) {
        let d = abs(delta)
        switch self {
        case .sleep:
            let minutes = (d * 60).rounded()
            return minutes < 60 ? ("\(Int(minutes))", "min") : (DayDial.short(minutes), nil)
        case .recovery, .sleepPerformance, .spo2:
            let text = Format.decimal(d, digits: meanDigits)
            return (text, text == "1" ? "punto" : "puntos")
        default:
            return (written(d, digits: meanDigits), figureUnit)
        }
    }
}

/// Lo que ha cambiado una media frente a la de los días anteriores.
private struct MetricChange {
    let metric: DayMetric
    let before: Double
    let now: Double
    /// Entre las dos cifras tal como se escriben: si no se ve, es cero.
    let delta: Double
    /// Medido en lo que varía de un día a otro, para saber cuál ha cambiado más.
    let size: Double
    /// Destaca sobre lo que varía de un día a otro. Solo entonces se dice que mejora o que empeora.
    let isNotable: Bool

    init?(_ metric: DayMetric, now: [Double], before: [Double]) {
        guard before.count >= 3, let a = Stats.mean(now), let b = Stats.mean(before) else { return nil }
        let delta = metric.rounded(a) - metric.rounded(b), spread = Stats.sd(now + before) ?? 0
        let size = spread > 0 ? (a - b) / spread : 0
        // Con pocos días la media baila más: hace falta más diferencia para que diga algo.
        let needed = max(0.2, 0.75 * (1 / Double(now.count) + 1 / Double(before.count)).squareRoot())
        self.metric = metric
        self.before = b
        self.now = a
        self.delta = abs(delta) < 0.0001 ? 0 : delta
        self.size = size
        isNotable = self.delta != 0 && abs(size) >= needed
    }

    /// Si es para bien. `nil`, cuando no destaca o cuando depende (la carga, la respiración…).
    var isBetter: Bool? {
        guard isNotable, let higher = metric.higherIsBetter else { return nil }
        return (delta > 0) == higher
    }

    var symbol: String { delta == 0 ? "equal" : (delta > 0 ? "arrow.up" : "arrow.down") }

    var color: Color {
        switch isBetter {
        case true?: return Palette.recoveryHigh
        case false?: return Palette.recoveryMedium
        case nil: return Palette.textSecondary
        }
    }

    /// «6 min», «3 puntos».
    var amount: String {
        let parts = metric.amount(delta)
        return [parts.value, parts.unit].compactMap { $0 }.joined(separator: " ")
    }

    /// «6 min, peor», «0,4 ms» o «igual». Hacia dónde va lo dice la flecha que lleva delante.
    var line: String {
        guard delta != 0 else { return "igual" }
        return amount + (isBetter.map { $0 ? ", mejor" : ", peor" } ?? "")
    }

    /// Lo mismo, como título: «Peor: 6 min menos», «0,4 ms más que antes».
    var headline: String {
        guard delta != 0 else { return "Igual que antes" }
        let text = "\(amount) \(delta > 0 ? "más" : "menos")"
        return isBetter.map { "\($0 ? "Mejor" : "Peor"): \(text)" } ?? "\(text) que antes"
    }
}

/// Una métrica en un periodo y en los días de antes: de aquí salen su cifra, su dibujo y lo que ha cambiado.
private struct MetricSlice: Identifiable {
    let metric: DayMetric
    let start: LocalDate
    let days: Int
    let points: [DayPoint]
    /// Los mismos días, justo antes. Vacío en «Todo».
    let previous: [DayPoint]
    let mean: Double?
    let change: MetricChange?
    /// Entre qué valores te mueves casi siempre. El de una constante de la noche es el mismo que en Salud; el de las demás, el 80 % de los días.
    let band: ClosedRange<Double>?

    var id: DayMetric { metric }

    @MainActor
    init(_ metric: DayMetric, model: AppModel, until last: LocalDate, period: TrendPeriod) {
        // Lo que se acumula durante el día no se compara hasta que el día acaba.
        let value: (CycleMetrics) -> Double? = { metric.isCumulative && $0.isOpen ? nil : metric.value($0) }
        let points = series(model, until: last, days: period.rawValue, value)
        let previous = period == .all ? [] : series(model, until: last.adding(days: -period.rawValue), days: period.rawValue, value)
        self.metric = metric
        self.points = points
        self.previous = previous
        if period == .all {
            start = points.first.map { LocalDate($0.date, timeZone: .current) } ?? last
            days = last.days(since: start) + 1
        } else {
            start = last.adding(days: 1 - period.rawValue)
            days = period.rawValue
        }
        mean = Stats.mean(points.map(\.value))
        change = MetricChange(metric, now: points.map(\.value), before: previous.map(\.value))
        // Siete días no dicen qué es lo habitual: se miran los últimos treinta.
        band = metric.usualRange(model, on: last) ?? Self.usual(period == .week ? series(model, until: last, days: TrendPeriod.month.rawValue, value) : points)
    }

    private static func usual(_ points: [DayPoint]) -> ClosedRange<Double>? {
        let values = points.map(\.value)
        guard values.count >= 14, let lo = Stats.percentile(values, 10), let hi = Stats.percentile(values, 90), hi > lo else { return nil }
        return lo...hi
    }

    /// El periodo repartido en `parts` tramos iguales, con la media de cada uno (`nil`, sin datos), para dibujarlo en pequeño.
    func averages(_ parts: Int) -> [Double?] { Self.averages(points, from: start, days: days, parts: parts) }

    func previousAverages(_ parts: Int) -> [Double?] { Self.averages(previous, from: start.adding(days: -days), days: days, parts: parts) }

    private static func averages(_ points: [DayPoint], from first: LocalDate, days: Int, parts: Int) -> [Double?] {
        let parts = max(1, min(parts, days)), origin = first.start()
        var sums = Array(repeating: 0.0, count: parts), counts = Array(repeating: 0, count: parts)
        for p in points {
            let day = Int((p.date.timeIntervalSince(origin) / 86_400).rounded())
            guard day >= 0, day < days else { continue }
            sums[day * parts / days] += p.value
            counts[day * parts / days] += 1
        }
        return sums.indices.map { counts[$0] == 0 ? nil : sums[$0] / Double(counts[$0]) }
    }
}

/// Lo que ha cambiado, en una línea: la flecha dice hacia dónde; el color y la palabra, si es para bien.
private struct ChangeLine: View {
    var symbol: String
    var color: Color = Palette.textSecondary
    var text: String

    init(_ change: MetricChange) { (symbol, color, text) = (change.symbol, change.color, change.line) }

    /// Algo que ni mejora ni empeora: solo sube o baja.
    init(delta: Double, text: String) { (symbol, self.text) = (delta > 0 ? "arrow.up" : "arrow.down", text) }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .heavy)).foregroundStyle(color)
                .accessibilityLabel(symbol == "arrow.up" ? "sube" : "baja").accessibilityHidden(symbol == "equal")
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
    }
}

/// La cifra de una métrica con su unidad en pequeño.
private struct MetricFigure: View {
    let metric: DayMetric
    let value: Double?
    let digits: Int
    let size: CGFloat

    var body: some View {
        if metric == .sleep, let value {
            Quantity(shortMinutes: value * 60, size: size, weight: .semibold)
        } else {
            Quantity(value.map { metric.written($0, digits: digits) }, unit: metric.figureUnit, size: size, weight: .semibold)
        }
    }
}

/// La protagonista de la pantalla: qué es y la cifra muy grande, centrada, con la unidad colgando a la derecha como en las esferas.
private struct HeroFigure: View {
    let title: String
    /// Al tocarla se abre su pantalla: lo dice una flecha.
    var opens = false
    let metric: DayMetric
    let value: Double?
    let digits: Int

    private static let size: CGFloat = 84

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                Text(title.uppercased()).font(.footnote.weight(.semibold)).tracking(1.1)
                if opens { Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).accessibilityHidden(true) }
            }
            .foregroundStyle(Palette.textSecondary)
            if metric == .sleep, let value {
                Quantity(shortMinutes: value * 60, size: Self.size * 0.9, weight: .semibold)
            } else {
                figure
            }
        }
        .multilineTextAlignment(.center)
    }

    private var figure: some View {
        Group {
            if let value { CountingNumber(value: value, format: { metric.written($0, digits: digits) }) } else { Text("—") }
        }
        .metric(Self.size, .semibold)
        .tracking(-Self.size * 0.03)
        .foregroundStyle(value == nil ? Palette.textSecondary : Palette.textPrimary)
        .lineLimit(1)
        .overlay(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
            if value != nil, let unit = metric.figureUnit {
                // Cuelga a la derecha: la cifra se queda en el centro.
                Text(unit).metric(Self.size * 0.32, .medium).tracking(0).foregroundStyle(Palette.textSecondary)
                    .fixedSize().padding(.leading, 5).frame(width: 0, alignment: .leading)
            }
        }
        // «12.345» a este tamaño ya llena la pantalla.
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .padding(.vertical, -6)
    }
}

// MARK: - La pestaña

struct TrendsView: View {
    @Environment(AppModel.self) private var model
    @State private var period: TrendPeriod = .month

    var body: some View {
        ScrollViewReader { proxy in
            content
                .task(id: model.dataVersion) {
                    guard AppModel.screenshotScreen == "report", model.output != nil else { return }
                    try? await Task.sleep(for: .milliseconds(600))
                    proxy.scrollTo("weekly", anchor: .top)
                }
        }
    }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if let output = model.output, let today = output.current?.date {
                    // Por encima de la luz de la cabecera, que sube por detrás.
                    PeriodPicker(period: $period).zIndex(1)
                    TrendsSummary(period: period, today: today)
                    LastWeek(output: output, monday: today.adding(days: -(today.isoWeekday - 1) - 7))
                        .id("weekly")
                    RecoveryYear(output: output, today: today)
                    HabitImpacts(impacts: output.habitImpacts)
                } else if !model.hasLoaded {
                    Skeleton(height: 40, radius: 20)
                    Skeleton(height: 260)
                    Skeleton(height: 140)
                    Skeleton(height: 420)
                } else {
                    ContentUnavailableView("Sin datos todavía", systemImage: "chart.xyaxis.line",
                                           description: Text("Las tendencias aparecen cuando haya varias noches sincronizadas."))
                }
            }
            .padding(.horizontal, Metrics.page)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Tendencias")
        .navigationSubtitle(subtitle)
        .navigationBarTitleDisplayMode(.inline)
        .detailDestinations()
    }

    /// De qué día a qué día va el periodo elegido.
    private var subtitle: String {
        guard let output = model.output, let today = output.current?.date else { return "" }
        guard period == .all else { return dateRange(today.adding(days: 1 - period.rawValue), today) }
        return (model.historyCycles.first ?? output.cycles.first).map { "desde el \(RunFormat.shortDate($0.date, today: today))" } ?? ""
    }
}

/// Lo que cambia con el periodo: la recuperación media, lo que más se ha movido y todas las métricas.
private struct TrendsSummary: View {
    @Environment(AppModel.self) private var model
    let period: TrendPeriod
    let today: LocalDate

    var body: some View {
        let slices = DayMetric.allCases.map { MetricSlice($0, model: model, until: today, period: period) }
        if let recovery = slices.first(where: { $0.metric == .recovery }) { RecoveryHero(slice: recovery, period: period) }
        Movers(changes: slices.compactMap(\.change), period: period)
        MetricsPanel(slices: Dictionary(uniqueKeysWithValues: slices.map { ($0.metric, $0) }), period: period)
    }
}

// MARK: - Cómo vas

/// La recuperación media del periodo, frente a la de los días de antes: la misma escala, un periodo al lado del otro.
private struct RecoveryHero: View {
    let slice: MetricSlice
    let period: TrendPeriod

    var body: some View {
        NavigationLink(value: DetailRoute.trend(.recovery)) {
            VStack(spacing: 16) {
                VStack(spacing: 4) {
                    HeroFigure(title: "Recuperación media", opens: true, metric: .recovery, value: slice.mean, digits: 0)
                    sentence
                }
                if slice.mean != nil {
                    BeforeAndNow(before: slice.change == nil ? [] : slice.previousAverages(period.bars), now: slice.averages(period.bars),
                                 beforeMean: slice.change?.before, nowMean: slice.mean)
                        .id(period)
                    if let change = slice.change { captions(change) }
                }
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recuperación media")
            .accessibilityValue(spoken)
        }
        .buttonStyle(.pressable)
        .zoomSource(.trend(.recovery))
        .glow(Palette.recovery(score: slice.mean.map { Int($0.rounded()) }), strength: 0.75)
    }

    private var sentence: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            if let change = slice.change, change.isNotable {
                Image(systemName: change.symbol).font(.subheadline.weight(.bold)).foregroundStyle(change.color)
            }
            Text(text).foregroundStyle(slice.change == nil ? Palette.textSecondary : Palette.textPrimary).multilineTextAlignment(.center)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var text: String {
        guard slice.mean != nil else { return "Todavía no hay datos suficientes para este periodo" }
        guard period != .all else { return "La media de todo tu historial" }
        guard let change = slice.change else { return period.noPrevious }
        guard change.isNotable else { return "Parecida a la \(period.ofPrevious)" }
        return "\(change.amount) por \(change.delta > 0 ? "encima" : "debajo") \(period.ofPrevious)"
    }

    private var spoken: String {
        guard let mean = slice.mean else { return text }
        return "\(Format.percent(mean)). \(text)" + (slice.change.map { ", \(Format.percent($0.before))" } ?? "")
    }

    /// Bajo cada mitad, qué días son y su media.
    private func captions(_ change: MetricChange) -> some View {
        AdaptiveRow {
            caption(change.before, period == .year ? "el año de antes" : "los \(period.rawValue) de antes", Palette.textSecondary)
            Spacer(minLength: 8)
            caption(change.now, period == .year ? "el último año" : "estos \(period.rawValue) días", Palette.textPrimary)
        }
        .font(.footnote)
    }

    private func caption(_ mean: Double, _ days: String, _ color: Color) -> some View {
        HStack(spacing: 4) {
            Text(Format.percent(mean)).fontWeight(.semibold).monospacedDigit().foregroundStyle(color)
            Text(days).foregroundStyle(Palette.textSecondary)
        }
    }
}

/// Las barras de la cabecera, que crecen al aparecer.
private struct BeforeAndNow: View {
    /// De 0 a 100. Sin nada con lo que comparar, vacío: las de ahora ocupan todo el ancho.
    let before: [Double?]
    let now: [Double?]
    let beforeMean: Double?
    let nowMean: Double?

    @State private var growth = 0.0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        BeforeAndNowBars(before: before, now: now, beforeMean: beforeMean, nowMean: nowMean, growth: growth)
            .frame(height: 92)
            .accessibilityHidden(true)
            .onAppear {
                if reduceMotion { growth = 1 } else { withAnimation(.ringFill) { growth = 1 } }
            }
    }
}

/// A la izquierda, a media luz, los días de antes; a la derecha, los de ahora. Cada mitad, con la línea de su media.
private struct BeforeAndNowBars: View, Animatable {
    var before: [Double?]
    var now: [Double?]
    var beforeMean: Double?
    var nowMean: Double?
    /// Cuánto han crecido, de 0 a 1.
    var growth: Double

    var animatableData: Double {
        get { growth }
        set { growth = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let half = before.isEmpty ? size.width : (size.width - 14) / 2
            if !before.isEmpty { draw(&context, before, mean: beforeMean, x: 0, size: CGSize(width: half, height: size.height), isNow: false) }
            draw(&context, now, mean: nowMean, x: size.width - half, size: CGSize(width: half, height: size.height), isNow: true)
        }
    }

    private func draw(_ context: inout GraphicsContext, _ values: [Double?], mean: Double?, x: CGFloat, size: CGSize, isNow: Bool) {
        let slot = size.width / CGFloat(max(values.count, 1)), width = min(slot * 0.62, 18)
        for (i, value) in values.enumerated() {
            let height = value == nil ? 2 : max(3, size.height * CGFloat(min(1, max(0, growth)) * (value ?? 0) / 100))
            let rect = CGRect(x: x + slot * (CGFloat(i) + 0.5) - width / 2, y: size.height - height, width: width, height: height)
            let color = value.map { Palette.recovery(score: Int($0.rounded())).opacity(isNow ? 1 : 0.32) } ?? Palette.track
            context.fill(Path(roundedRect: rect, cornerRadius: min(4, width / 2, height / 2)), with: .color(color))
        }
        guard let mean else { return }
        var line = Path()
        let y = size.height * CGFloat(1 - mean / 100)
        line.move(to: CGPoint(x: x, y: y))
        line.addLine(to: CGPoint(x: x + size.width, y: y))
        context.stroke(line, with: .color(isNow ? Palette.textPrimary : Palette.textSecondary),
                       style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: isNow ? [] : [3, 5]))
    }
}

/// Lo que más ha mejorado y lo que más ha empeorado, de todo lo que destaca.
private struct Movers: View {
    let changes: [MetricChange]
    let period: TrendPeriod
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let best = changes.filter { $0.isBetter == true }.max { abs($0.size) < abs($1.size) }
        let worst = changes.filter { $0.isBetter == false }.max { abs($0.size) < abs($1.size) }
        if best != nil || worst != nil {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: Metrics.gap))
                : AnyLayout(HStackLayout(alignment: .top, spacing: Metrics.gap))
            layout {
                MoverTile(title: "Lo que más mejora", change: best)
                MoverTile(title: "Lo que más empeora", change: worst)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else if let change = changes.filter(\.isNotable).max(by: { abs($0.size) < abs($1.size) }) {
            // La carga o la respiración no son mejores ni peores, pero también cambian.
            InsightCard(text: "\(change.metric.title): \(change.amount) \(change.delta > 0 ? "más" : "menos") de media que \(period.whenPrevious). "
                        + "Es lo que más cambia.", symbol: change.symbol)
        } else if !changes.isEmpty {
            InsightCard(text: "Nada se aparta mucho \(period.ofPrevious).", symbol: "equal", tint: Palette.textSecondary)
        }
    }
}

/// Hacia dónde va, cuánto y de qué cifra a cuál.
private struct MoverTile: View {
    let title: String
    /// `nil`, si nada destaca en ese sentido.
    let change: MetricChange?

    var body: some View {
        if let change {
            let amount = change.metric.amount(change.delta)
            NavigationLink(value: DetailRoute.trend(change.metric)) {
                tile(tint: change.color) {
                    HStack(spacing: 8) {
                        Image(systemName: change.symbol).font(.title3.weight(.bold)).foregroundStyle(change.color)
                            .accessibilityLabel(change.delta > 0 ? "sube" : "baja")
                        Quantity(amount.value, unit: amount.unit, size: 32, weight: .semibold)
                    }
                    Text(change.metric.title).font(.headline).foregroundStyle(Palette.textPrimary)
                    Text("de \(text(change.before)) a \(text(change.now))").font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
            }
            .buttonStyle(.pressable)
        } else {
            tile(tint: nil) {
                Image(systemName: "equal").font(.title3.weight(.bold)).foregroundStyle(Palette.textSecondary).frame(minHeight: 38).accessibilityHidden(true)
                Text("Nada que destaque").font(.headline).foregroundStyle(Palette.textPrimary)
            }
        }
    }

    private func text(_ v: Double) -> String { change.map { $0.metric.written(v, digits: $0.metric.meanDigits) } ?? "" }

    private func tile(tint: Color?, @ViewBuilder _ content: () -> some View) -> some View {
        Card(padding: 16, tint: tint) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                content()
            }
            .fixedSize(horizontal: false, vertical: true)
            // Las dos miden lo mismo, aunque una lleve un nombre de dos líneas.
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Las métricas

/// Todas las métricas a la vez: la media del periodo, su curva sobre lo habitual y lo que ha cambiado. La recuperación ya va en la cabecera.
private struct MetricsPanel: View {
    let slices: [DayMetric: MetricSlice]
    let period: TrendPeriod
    @Environment(\.dynamicTypeSize) private var typeSize

    /// La noche, el sueño, el movimiento y las constantes que casi no cambian. En el hueco que queda va la leyenda.
    private static let rows: [[DayMetric]] = [[.hrv, .rhr, .respiratory], [.sleep, .sleepPerformance, .stress], [.strain, .zoneMinutes, .steps],
                                              [.spo2, .skinTemp]]

    var body: some View {
        SectionTitle("Tus métricas", detail: period.averageLabel)
        Card(spacing: 16) {
            ForEach(Self.rows, id: \.self) { row in
                if row != Self.rows.first { RowDivider() }
                // Con la letra grande, tres por fila no caben.
                MeasureGrid(columns: typeSize > .xLarge ? 2 : 3) {
                    ForEach(row) { metric in if let slice = slices[metric] { MetricCell(slice: slice, period: period) } }
                    if row == Self.rows.last { legend }
                }
            }
        }
    }

    private var legend: some View {
        VStack(alignment: .leading, spacing: 4) {
            BandLegend().fixedSize(horizontal: false, vertical: true)
            if let label = period.dotLabel { Text(label).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityHidden(true)
    }
}

private struct MetricCell: View {
    let slice: MetricSlice
    let period: TrendPeriod

    var body: some View {
        NavigationLink(value: DetailRoute.trend(slice.metric)) {
            VStack(alignment: .leading, spacing: 4) {
                Text(slice.metric.shortTitle).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.8)
                MetricFigure(metric: slice.metric, value: slice.mean, digits: slice.metric.meanDigits, size: 22)
                // `BandSparkline` guarda 38 puntos a la derecha para escribir los límites: en una casilla no caben y se dejan fuera.
                BandSparkline(values: slice.averages(period.dots), band: slice.band)
                    .padding(.trailing, slice.band == nil ? 0 : -38)
                    .frame(height: 34)
                    .clipped()
                if let change = slice.change {
                    ChangeLine(change)
                } else if slice.mean == nil {
                    Text("sin datos").font(.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.pressable)
        .zoomSource(.trend(slice.metric))
    }
}

// MARK: - La semana pasada

/// El informe de la semana pasada (RF-INF): las cifras frente a la semana de antes, cómo te levantaste cada día y qué hacer ahora. Debajo, el
/// que redacta el Coach. Lo mejor de la semana (el día, la noche, las carreras) va dibujado: contado con palabras, ya lo está en el del Coach.
private struct LastWeek: View {
    @Environment(AppModel.self) private var model
    let output: MetricsOutput
    let monday: LocalDate

    var body: some View {
        let report = WeeklyReportBuilder.build(output: output, weekStart: monday)
        let days = cycles(from: monday)
        VStack(alignment: .leading, spacing: Metrics.gap) {
            SectionTitle("Semana pasada", detail: RunFormat.week(monday))
            Card(spacing: 18) {
                WeekFigures(report: report, before: WeeklyReportBuilder.build(output: output, weekStart: monday.adding(days: -7)),
                            days: days, daysBefore: cycles(from: monday.adding(days: -7)))
                RowDivider()
                WeekMornings(monday: monday, days: days)
                if !report.recommendations.isEmpty {
                    RowDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(report.recommendations, id: \.self) { text in
                            Label(text, systemImage: "arrow.forward.circle.fill").font(.subheadline)
                                .labelStyle(TintedIconLabel(tint: Palette.textSecondary))
                        }
                    }
                }
                if let plan = model.planProgress(weekStart: monday) {
                    RowDivider()
                    VStack(alignment: .leading, spacing: 10) {
                        SectionHeader(title: "Plan semanal", trailing: "\(plan.percent) % cumplido", symbol: "checklist")
                        ProgressMeter(progress: plan.overall, color: plan.color)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            AIWeeklyReportCard(weekStart: monday)
        }
    }

    private func cycles(from day: LocalDate) -> [CycleMetrics] {
        output.cycles.filter { $0.date >= day && $0.date < day.adding(days: 7) }
    }
}

/// Las tres o cuatro cifras de la semana, cada una en su escala y con la marca de la semana de antes.
private struct WeekFigures: View {
    let report: WeeklyReport
    let before: WeeklyReport
    let days: [CycleMetrics]
    let daysBefore: [CycleMetrics]

    var body: some View {
        // Sin carreras son tres: en una fila, para que no quede un hueco.
        let hasRuns = report.runs > 0, size: CGFloat = hasRuns ? 34 : 26
        MeasureGrid(columns: hasRuns ? 2 : 3) {
            cell("Recuperación", Quantity(report.avgRecovery.map { "\(Int($0.rounded()))" }, unit: "%", size: size, weight: .semibold),
                 before: report.previousAvgRecovery.map { Format.percent($0) }) {
                meter(report.avgRecovery, before: report.previousAvgRecovery, 0...100, Palette.recovery(score: report.avgRecovery.map { Int($0.rounded()) })) {
                    Format.percent($0)
                }
                change(.recovery)
            }
            cell("Sueño por noche", sleep(size), before: before.avgSleepMin.map { DayDial.short($0) }) {
                // Las noches van casi siempre entre cuatro y diez horas: desde cero no se vería la diferencia.
                meter(report.avgSleepMin, before: before.avgSleepMin, 240...600, Palette.sleep) { DayDial.short($0) }
                change(.sleep)
                if let longest = days.compactMap(\.sleep?.asleepMin).max() {
                    Text("la más larga, \(DayDial.short(longest))").font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
            }
            cell("Carga media", Quantity(report.avgStrain.map { Format.decimal($0) }, size: size, weight: .semibold),
                 before: report.previousAvgStrain.map { Format.decimal($0) }) {
                meter(report.avgStrain, before: report.previousAvgStrain, 0...21, Palette.strain) { Format.decimal($0) }
                change(.strain)
            }
            if hasRuns {
                cell(RunFormat.count(report.runs, "carrera", "carreras"),
                     Quantity(Format.decimal(report.runDistanceKm), unit: "km", size: size, weight: .semibold),
                     before: before.runs > 0 ? Format.km(before.runDistanceKm * 1000) : nil) { runs }
            }
        }
    }

    private func sleep(_ size: CGFloat) -> Quantity {
        report.avgSleepMin.map { Quantity(shortMinutes: $0, size: size, weight: .semibold) } ?? Quantity(nil, size: size, weight: .semibold)
    }

    /// `before`: la cifra de la semana de antes, que VoiceOver no puede leer en el medidor.
    private func cell(_ name: String, _ quantity: Quantity, before: String?, @ViewBuilder _ detail: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            quantity
            detail()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(before.map { "la semana de antes, \($0)" } ?? "")
    }

    @ViewBuilder
    private func meter(_ value: Double?, before: Double?, _ domain: ClosedRange<Double>, _ color: Color, _ text: (Double) -> String) -> some View {
        if let value { ScaleMeter(value: value, domain: domain, mark: before.map { ($0, "antes \(text($0))") }, color: color) }
    }

    @ViewBuilder
    private func change(_ metric: DayMetric) -> some View {
        if let change = MetricChange(metric, now: days.compactMap { metric.value($0) }, before: daysBefore.compactMap { metric.value($0) }) {
            ChangeLine(change)
        }
    }

    @ViewBuilder
    private var runs: some View {
        let km = report.runDistanceKm, old = before.runDistanceKm, delta = km - old
        meter(km, before: before.runs > 0 ? old : nil, 0...max(km, old, 1) * 1.25, Palette.strain) { Format.decimal($0) }
        if before.runs > 0, abs(delta) >= 0.05 { ChangeLine(delta: delta, text: "\(Format.decimal(abs(delta))) km") }
    }
}

/// Con qué recuperación te levantaste cada día: la altura, el color y la forma de su zona. El mejor día, destacado; al tocar uno se abre.
private struct WeekMornings: View {
    let monday: LocalDate
    let days: [CycleMetrics]

    /// Lo que mide la barra de un 100 %.
    private static let full: CGFloat = 64

    var body: some View {
        let best = days.filter { $0.recovery.score != nil }.max { ($0.recovery.score ?? 0) < ($1.recovery.score ?? 0) }?.date
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Cómo te levantaste", trailing: best.map { "el mejor día, el \(Format.weekdayName($0))" })
            HStack(spacing: 0) {
                ForEach(0..<7, id: \.self) { i in
                    let date = monday.adding(days: i)
                    column(date, cycle: days.first { $0.date == date }, isBest: date == best)
                }
            }
            // Como en «Tu semana»: con la letra más grande, siete días no cabrían.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    private func column(_ date: LocalDate, cycle: CycleMetrics?, isBest: Bool) -> some View {
        let score = cycle?.recovery.score, zone = cycle?.recovery.zone, color = Palette.recovery(zone)
        return NavigationLink(value: DetailRoute.recovery(date)) {
            VStack(spacing: 8) {
                VStack(spacing: 3) {
                    Text(score.map { "\($0)" } ?? "—").metric(15, .semibold).foregroundStyle(isBest ? Palette.textPrimary : Palette.textSecondary)
                    if let zone, let score {
                        Image(systemName: zone.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(color)
                        Capsule().fill(color.opacity(isBest ? 1 : 0.6)).frame(width: 3, height: max(4, Self.full * CGFloat(score) / 100))
                    } else {
                        Circle().strokeBorder(Palette.textSecondary.opacity(0.5), lineWidth: 1.5).frame(width: 8, height: 8)
                    }
                }
                .frame(height: Self.full + 40, alignment: .bottom)
                VStack(spacing: 1) {
                    Text(Format.weekdayLetter(date)).font(.footnote.weight(.semibold))
                    Text("\(date.day)").font(.caption).monospacedDigit()
                }
                .foregroundStyle(isBest ? Palette.textPrimary : Palette.textSecondary)
            }
            .lineLimit(1)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(isBest ? Palette.nested : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(cycle == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Format.weekdayName(date)) \(date.day)")
        .accessibilityValue(score.map { "recuperación \($0) %\(isBest ? ", el mejor día" : "")" } ?? "sin datos")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - El año

/// El año de un vistazo: cada mes, con su recuperación media y cómo se reparten sus días. Debajo, el mes elegido, día a día.
private struct RecoveryYear: View {
    @Environment(AppModel.self) private var model
    let output: MetricsOutput
    let today: LocalDate
    /// Meses hacia atrás desde el actual (0 = este mes).
    @State private var back = 0

    private var current: Int { today.year * 12 + today.month - 1 }

    var body: some View {
        // De los días anteriores a la ventana del motor se sabe la zona, pero no hay detalle que abrir.
        let opens = output.cycles.first?.date ?? today
        let cycles = model.historyCycles.filter { $0.date < opens } + output.cycles
        let months = Dictionary(grouping: cycles.filter { $0.recovery.zone != nil }) { $0.date.year * 12 + $0.date.month - 1 }
        let shown = current - back
        SectionTitle("Tu año", detail: "recuperación en \(String(shown / 12))")
            .task(id: model.dataVersion) { await model.loadHistoryCycles() }
        Card(spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 6), spacing: 4) {
                ForEach(0..<12, id: \.self) { i in
                    let month = shown / 12 * 12 + i
                    MonthTile(month: i + 1, days: months[month] ?? [], isOn: month == shown) { show(month) }
                }
            }
            RowDivider()
            header(shown, days: months[shown] ?? [], first: cycles.first?.date)
            MonthGrid(first: LocalDate(year: shown / 12, month: shown % 12 + 1, day: 1), days: months[shown] ?? [], opens: opens, today: today)
        }
        // Siete días por fila: con la letra más grande no cabrían.
        .dynamicTypeSize(...DynamicTypeSize.xxLarge)
    }

    private func show(_ month: Int) {
        withAnimation(.snappy) { back = current - month }
        Haptics.selection()
    }

    private func header(_ month: Int, days: [CycleMetrics], first: LocalDate?) -> some View {
        let hasEarlier = first.map { $0.year * 12 + $0.month - 1 < month } ?? false
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Format.sentenceStart(Format.monthName(month % 12 + 1))).font(.headline).foregroundStyle(Palette.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 10) {
                    count(.high, days, "alto", "altos")
                    count(.medium, days, "medio", "medios")
                    count(.low, days, "bajo", "bajos")
                }
                .font(.footnote).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 4)
            step("chevron.left", "Mes anterior", to: month - 1, isOn: hasEarlier)
            step("chevron.right", "Mes siguiente", to: month + 1, isOn: month < current)
        }
    }

    private func count(_ zone: RecoveryZone, _ days: [CycleMetrics], _ one: String, _ many: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: zone.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.recovery(zone)).accessibilityHidden(true)
            Text(RunFormat.count(days.filter { $0.recovery.zone == zone }.count, one, many)).monospacedDigit()
        }
    }

    private func step(_ symbol: String, _ label: String, to month: Int, isOn: Bool) -> some View {
        Button { show(month) } label: {
            Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                .frame(width: 44, height: 44)
                .background(Palette.track, in: Circle())
        }
        .buttonStyle(.pressable)
        .disabled(!isOn)
        .opacity(isOn ? 1 : 0.35)
        .accessibilityLabel(label)
    }
}

/// Un mes: su recuperación media y qué parte de los días fueron altos, medios y bajos.
private struct MonthTile: View {
    let month: Int
    let days: [CycleMetrics]
    let isOn: Bool
    var action: () -> Void

    private func count(_ zone: RecoveryZone) -> Int { days.filter { $0.recovery.zone == zone }.count }

    var body: some View {
        let mean = Stats.mean(days.compactMap { $0.recovery.score.map(Double.init) })
        let zones: [RecoveryZone] = [.high, .medium, .low]
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Format.monthName(month).prefix(3)).font(.footnote.weight(.semibold))
                    .foregroundStyle(isOn ? Palette.textPrimary : Palette.textSecondary)
                Text(mean.map { "\(Int($0.rounded()))" } ?? "—").metric(17, .semibold)
                    .foregroundStyle(mean == nil ? Palette.textSecondary : Palette.textPrimary)
                ShareBar(values: zones.map { Double(count($0)) }, colors: zones.map { Palette.recovery($0) }, height: 5)
            }
            .lineLimit(1)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isOn {
                    let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                    shape.fill(Palette.nested).overlay { shape.strokeBorder(Palette.band, lineWidth: 1) }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(mean == nil)
        .opacity(mean == nil && !isOn ? 0.5 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Format.monthName(month))
        .accessibilityValue(mean.map { "recuperación media \(Format.percent($0))" } ?? "sin datos")
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
    }
}

/// Los días de un mes, con el color y la forma de su zona. Al tocar uno se abre su recuperación.
private struct MonthGrid: View {
    let first: LocalDate
    let days: [CycleMetrics]
    /// Desde qué día hay detalle.
    let opens: LocalDate
    let today: LocalDate

    var body: some View {
        let byDate = Dictionary(days.map { ($0.date, $0) }, uniquingKeysWith: { _, b in b })
        let dates = (0..<31).map { first.adding(days: $0) }.filter { $0.month == first.month }
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 7), spacing: 4) {
            ForEach(["L", "M", "X", "J", "V", "S", "D"], id: \.self) { d in
                Text(d).font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            }
            ForEach(0..<(first.isoWeekday - 1), id: \.self) { _ in Color.clear.frame(height: 1).accessibilityHidden(true) }
            ForEach(dates, id: \.self) { date in cell(date, byDate[date]) }
        }
    }

    private func cell(_ date: LocalDate, _ cycle: CycleMetrics?) -> some View {
        let zone = cycle?.recovery.zone, shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return NavigationLink(value: DetailRoute.recovery(date)) {
            VStack(spacing: 4) {
                Text("\(date.day)").font(.footnote.weight(.medium)).monospacedDigit().foregroundStyle(zone == nil ? Palette.textSecondary : Palette.textPrimary)
                if let zone { Image(systemName: zone.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.recovery(zone)) }
            }
            .frame(maxWidth: .infinity, minHeight: 46)
            .background(zone == nil ? Color.clear : Palette.recovery(zone).opacity(0.15), in: shape)
            .overlay { if date == today { shape.strokeBorder(Palette.textSecondary, lineWidth: 1.5) } }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
        .disabled(zone == nil || date < opens)
        .opacity(zone == nil && date != today ? 0.55 : 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Format.dayMonth(date))
        .accessibilityValue(zone.map { "recuperación \($0.label.lowercased()), \(cycle?.recovery.score ?? 0) %" } ?? "sin datos")
        .accessibilityAddTraits(.isButton)
    }
}

// MARK: - Los hábitos

/// Lo que hace cada hábito del diario con la recuperación del día siguiente: cuántos puntos, entre qué valores y con cuántos días.
private struct HabitImpacts: View {
    let impacts: [HabitImpact]

    var body: some View {
        let shown = impacts.filter { $0.status != .needMoreData }
        let early = impacts.filter { $0.status == .needMoreData && $0.nYes > 0 }
        SectionTitle("Qué influye en tu recuperación")
        Card(spacing: 16) {
            ForEach(shown, id: \.questionKey) { h in
                if h.questionKey != shown.first?.questionKey { RowDivider() }
                HabitRow(impact: h)
            }
            if shown.isEmpty {
                Text("Responde el diario cada día. Con \(HabitImpact.minEach) días con un hábito, \(HabitImpact.minEach) sin él y cuatro semanas en total, aquí verás si te afecta.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if !early.isEmpty {
                RowDivider()
                VStack(alignment: .leading, spacing: 14) {
                    Text("Aún es pronto para saberlo").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    ForEach(early, id: \.questionKey) { h in EarlyHabitRow(impact: h) }
                }
            }
        }
    }
}

fileprivate extension HabitImpact {
    var name: String { Format.sentenceStart(JournalCatalog.labels[questionKey] ?? questionKey) }
}

private struct HabitRow: View {
    let impact: HabitImpact

    var body: some View {
        let effect = impact.effect ?? 0
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: symbol, color: impact.status == .effect ? color : Palette.textSecondary, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                AdaptiveRow {
                    Text(impact.name).font(.headline).foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 8)
                    if impact.status == .effect {
                        Quantity(Format.signed(effect), unit: abs(effect).rounded() == 1 ? "punto" : "puntos", size: 22, weight: .semibold)
                    } else {
                        Text(verdict).font(.footnote.weight(impact.status == .hint ? .semibold : .regular))
                            .foregroundStyle(impact.status == .hint ? Palette.textPrimary : Palette.textSecondary)
                    }
                }
                if impact.status == .effect, let lo = impact.ciLow, let hi = impact.ciHigh {
                    let reach = max(15, abs(lo), abs(hi))
                    ScaleMeter(value: effect, domain: -reach...reach, band: lo...hi, mark: (0, "sin efecto"), color: color)
                }
                Text(detail).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private var color: Color { (impact.effect ?? 0) >= 0 ? Palette.recoveryHigh : Palette.recoveryLow }

    private var symbol: String {
        switch impact.status {
        case .effect, .hint: return (impact.effect ?? 0) >= 0 ? "plus" : "minus"
        case .notSeparable: return "questionmark"
        case .noClearEffect, .needMoreData: return "equal"
        }
    }

    private var verdict: String {
        switch impact.status {
        case .hint: return (impact.effect ?? 0) >= 0 ? "parece que suma" : "parece que resta"
        case .notSeparable: return "no se puede saber"
        case .effect, .noClearEffect, .needMoreData: return "sin efecto claro"
        }
    }

    private var detail: String {
        if impact.status == .notSeparable { return "Coincide casi siempre con el fin de semana o con tu carga: no se distingue cuál es" }
        let days = "\(impact.nYes) días con él, \(impact.nNo) sin él"
        guard impact.status == .effect, let lo = impact.ciLow, let hi = impact.ciHigh else { return days }
        return "entre \(Format.signed(lo)) y \(Format.signed(hi)) · \(days)"
    }
}

/// Lo que lleva de lo que hace falta: «4 de 10 días con él».
private struct EarlyHabitRow: View {
    let impact: HabitImpact

    var body: some View {
        let (have, need, what) = progress
        VStack(alignment: .leading, spacing: 6) {
            AdaptiveRow {
                Text(impact.name).font(.subheadline).foregroundStyle(Palette.textPrimary)
                Spacer(minLength: 8)
                Text("\(have) de \(need) \(what)").font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            ProgressMeter(progress: Double(have) / Double(need), color: Palette.textSecondary, height: 6)
        }
        .accessibilityElement(children: .combine)
    }

    private var progress: (have: Int, need: Int, what: String) {
        if impact.nYes < HabitImpact.minEach { return (impact.nYes, HabitImpact.minEach, "días con él") }
        if impact.nNo < HabitImpact.minEach { return (impact.nNo, HabitImpact.minEach, "días sin él") }
        return (impact.nYes + impact.nNo, HabitImpact.minDays, "días")
    }
}

// MARK: - La pantalla de una métrica

/// Una métrica: lo último frente a lo habitual en ti, cuánto ha cambiado en el periodo, su gráfica grande y las cifras de apoyo.
struct MetricTrendView: View {
    let metric: DayMetric
    @Environment(AppModel.self) private var model
    @State private var period: TrendPeriod = .month

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if let output = model.output, let today = output.current?.date {
                    let slice = MetricSlice(metric, model: model, until: today, period: period)
                    LatestFigure(summary: MetricSummary.build(metric, cycles: output.cycles, until: today), today: today,
                                 band: MetricSlice(metric, model: model, until: today, period: .month).band)
                    PeriodPicker(period: $period)
                    Card(spacing: 18) {
                        comparison(slice)
                        chart(slice, today: today)
                    }
                    if slice.points.count >= 2 { PeriodFigures(slice: slice, today: today) }
                } else if !model.hasLoaded {
                    Skeleton(height: 220)
                    Skeleton(height: 40, radius: 20)
                    Skeleton(height: 380)
                } else {
                    ContentUnavailableView("Sin datos todavía", systemImage: metric.symbolName,
                                           description: Text("Las tendencias aparecen cuando haya varias noches sincronizadas."))
                }
            }
            .padding(.horizontal, Metrics.page)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(metric.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func comparison(_ slice: MetricSlice) -> some View {
        if let change = slice.change {
            HStack(spacing: 14) {
                IconBadge(symbol: change.symbol, color: change.color, size: 36).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(change.headline).font(.headline).foregroundStyle(Palette.textPrimary)
                    Text("\(metric.full(change.before, digits: metric.meanDigits)) de media \(period.whenPrevious)")
                        .font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        } else if period != .all, slice.points.count >= 2 {
            Text("\(period.noPrevious).").font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func chart(_ slice: MetricSlice, today: LocalDate) -> some View {
        if slice.points.count < 2 {
            Text("Todavía no hay datos suficientes para este periodo.").font(.subheadline).foregroundStyle(Palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else if metric.isCounted {
            PeriodBars(metric: metric, bars: PeriodBar.build(slice.points, today: soFar(today), days: slice.days), mean: slice.mean, band: slice.band,
                       days: period == .week ? [] : slice.points)
        } else {
            // En un historial de años, un punto por semana.
            let isLong = slice.days > 400
            TrendChart(points: isLong ? PeriodBar.build(slice.points, step: .week).map { DayPoint(date: $0.start, value: $0.value) } : slice.points,
                       color: metric.color, band: slice.band, showAverage: period != .week && !isLong, yDomain: metric.domain, unit: metric.figureUnit ?? "",
                       height: 240, format: { metric.written($0, digits: metric.meanDigits) },
                       caption: isLong ? { "semana del " + RunFormat.shortDate(LocalDate($0, timeZone: .current), today: today) } : nil, mean: slice.mean)
            if isLong { Text("Cada punto, una semana").font(.caption).foregroundStyle(Palette.textSecondary) }
        }
    }

    /// Lo que llevas hoy de algo que se sigue acumulando: sale en la gráfica, pero no cuenta en la media.
    private func soFar(_ today: LocalDate) -> DayPoint? {
        guard metric.isCumulative, let cycle = model.output?.current, cycle.isOpen, let value = metric.value(cycle) else { return nil }
        return DayPoint(date: today.start(), value: value)
    }
}

/// Lo último que hay y dónde cae en lo habitual en ti.
private struct LatestFigure: View {
    let summary: MetricSummary
    let today: LocalDate
    /// Entre qué valores te has movido casi siempre en los últimos 30 días.
    let band: ClosedRange<Double>?

    private var metric: DayMetric { summary.metric }

    var body: some View {
        VStack(spacing: 14) {
            HeroFigure(title: title, metric: metric, value: summary.latest, digits: metric.digits)
            VStack(spacing: 6) {
                if let usual = summary.usual {
                    Text("Lo habitual\(summary.inProgress ? " al acabar el día" : " en ti"): \(metric.full(usual, digits: metric.digits))")
                        .foregroundStyle(Palette.textPrimary).multilineTextAlignment(.center)
                }
                // Un día a medias no se compara con días enteros.
                if let value = summary.latest, let band, !summary.inProgress {
                    VStack(spacing: 2) {
                        RangeMeter(value: value, band: band, surface: Palette.bg)
                        // La banda ocupa la mitad central: sus límites quedan justo en medio de cada mitad.
                        HStack(spacing: 0) {
                            Text(metric.written(band.lowerBound, digits: metric.digits)).frame(maxWidth: .infinity)
                            Text(metric.written(band.upperBound, digits: metric.digits)).frame(maxWidth: .infinity)
                        }
                        .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
                        .accessibilityHidden(true)
                    }
                    .frame(maxWidth: 260)
                }
            }
        }
        .padding(.top, 8).padding(.bottom, 14)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
        .accessibilityValue(spokenRange)
        .glow(metric.color, strength: 0.75)
    }

    /// Lo que dibuja el medidor.
    private var spokenRange: String {
        guard let band, !summary.inProgress else { return "" }
        return "casi siempre, de \(metric.written(band.lowerBound, digits: metric.digits)) a \(metric.full(band.upperBound, digits: metric.digits))"
    }

    /// «Hoy», «Ayer», «Martes 22» o «Hoy, hasta ahora».
    private var title: String {
        guard let date = summary.latestDate else { return "Sin datos" }
        return DayNavigation.name(date, today: today) + (summary.inProgress ? ", hasta ahora" : "")
    }
}

/// Las cifras del periodo: la media y los dos extremos, con su día.
private struct PeriodFigures: View {
    let slice: MetricSlice
    let today: LocalDate

    var body: some View {
        let metric = slice.metric, better = metric.higherIsBetter
        let top = slice.points.max { $0.value < $1.value }, bottom = slice.points.min { $0.value < $1.value }
        Card {
            MeasureGrid {
                cell("Media", slice.mean, digits: metric.meanDigits, note: RunFormat.count(slice.points.count, "día", "días"))
                cell(better == nil ? "Máximo" : "Mejor", (better == false ? bottom : top)?.value, digits: metric.digits, note: day(better == false ? bottom : top))
                cell(better == nil ? "Mínimo" : "Peor", (better == false ? top : bottom)?.value, digits: metric.digits, note: day(better == false ? top : bottom))
            }
        }
    }

    private func day(_ point: DayPoint?) -> String {
        point.map { RunFormat.shortDate(LocalDate($0.date, timeZone: .current), today: today) } ?? ""
    }

    private func cell(_ name: String, _ value: Double?, digits: Int, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(name).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
            MetricFigure(metric: slice.metric, value: value, digits: digits, size: 24)
            Text(note).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Las barras de un periodo

/// Una barra: un día o, en los periodos largos, la media de una semana o de un mes. Con cientos de días no se distinguiría ninguno.
private struct PeriodBar: Identifiable, Hashable {
    enum Step { case day, week, month }

    let start: Date
    let end: Date
    let value: Double
    /// «mar 22 dic», «semana del 14 dic» o «dic 2026».
    let label: String
    /// El día aún no ha acabado.
    var isOpen = false

    var id: Date { start }

    /// `today`: lo que llevas hoy, si se sigue acumulando.
    @MainActor static func build(_ points: [DayPoint], today: DayPoint?, days: Int) -> [PeriodBar] {
        guard days <= 100 else { return build(points, step: days <= 900 ? .week : .month) }
        return build(points, step: .day) + (today.map { [bar(LocalDate($0.date, timeZone: .current), .day, $0.value, isOpen: true)] } ?? [])
    }

    @MainActor static func build(_ points: [DayPoint], step: Step) -> [PeriodBar] {
        let groups = Dictionary(grouping: points) { (p: DayPoint) -> LocalDate in
            let d = LocalDate(p.date, timeZone: .current)
            switch step {
            case .day: return d
            case .week: return d.adding(days: 1 - d.isoWeekday)
            case .month: return LocalDate(year: d.year, month: d.month, day: 1)
            }
        }
        return groups.sorted { $0.key < $1.key }.map { bar($0.key, step, $0.value.map(\.value).reduce(0, +) / Double($0.value.count)) }
    }

    @MainActor private static func bar(_ first: LocalDate, _ step: Step, _ value: Double, isOpen: Bool = false) -> PeriodBar {
        let day = "\(first.day) \(Format.monthName(first.month).prefix(3))"
        let (next, label): (LocalDate, String) = {
            switch step {
            case .day: return (first.adding(days: 1), "\(Format.weekdayName(first).prefix(3)) \(day)")
            case .week: return (first.adding(days: 7), "semana del " + RunFormat.shortDate(first, today: LocalDate(AppModel.now, timeZone: .current)))
            case .month:
                let end = first.adding(days: 31)
                return (LocalDate(year: end.year, month: end.month, day: 1), "\(Format.monthName(first.month).prefix(3)) \(String(first.year))")
            }
        }()
        return PeriodBar(start: first.start(), end: next.start(), value: value, label: label, isOpen: isOpen)
    }
}

/// Lo que se cuenta día a día, en grande: una barra por día, su media de 7 días y la banda de lo habitual; con el dedo, la cifra de cada una.
private struct PeriodBars: View {
    let metric: DayMetric
    let bars: [PeriodBar]
    let mean: Double?
    let band: ClosedRange<Double>?
    /// Los días con los que se hace la media de 7 días. Vacío, no sale.
    let days: [DayPoint]

    @State private var selected: Date?

    private var isDaily: Bool { bars.first.map { $0.end.timeIntervalSince($0.start) < 2 * 86_400 } ?? true }

    /// En los periodos largos cada barra ya es una media.
    private var line: [DayPoint] {
        guard isDaily, days.count >= 14 else { return [] }
        return days.indices.dropFirst(6).map { i in
            DayPoint(date: days[i].date.addingTimeInterval(43_200), value: days[(i - 6)...i].map(\.value).reduce(0, +) / 7)
        }
    }

    var body: some View {
        let picked = selected.flatMap { t in bars.last { $0.start <= t } ?? bars.first }
        VStack(alignment: .leading, spacing: 12) {
            readout(picked)
            chart(picked, line: line).frame(height: 240)
            legend
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    @ViewBuilder
    private func readout(_ picked: PeriodBar?) -> some View {
        if let picked {
            ChartReadout(value: metric.written(picked.value, digits: isDaily ? metric.digits : metric.meanDigits), unit: metric.figureUnit ?? "",
                         caption: picked.isOpen ? "hoy, hasta ahora" : picked.label)
        } else if let mean {
            ChartReadout(value: metric.written(mean, digits: metric.meanDigits), unit: metric.figureUnit ?? "", caption: "de media")
        }
    }

    private func color(_ bar: PeriodBar) -> Color { metric == .recovery ? Palette.recovery(score: Int(bar.value.rounded())) : metric.color }

    /// Hoy, a medias, y las que no se están mirando, a media luz.
    private func opacity(_ bar: PeriodBar, _ picked: PeriodBar?) -> Double {
        if let picked { return picked == bar ? 1 : 0.35 }
        return bar.isOpen ? 0.45 : 1
    }

    private func chart(_ picked: PeriodBar?, line: [DayPoint]) -> some View {
        // Con la banda dentro: es de días sueltos y las barras largas, medias de semanas o de meses.
        let top = max(bars.map(\.value).max() ?? 1, band?.upperBound ?? 0)
        let domain = metric.domain ?? 0...max(1, top * 1.08)
        // Pocas barras y muy anchas pesarían demasiado.
        let margin = bars.count > 10 ? 0.16 : 0.27
        return Chart {
            if let band, let first = bars.first?.start, let last = bars.last?.end {
                RectangleMark(xStart: .value("Inicio", first), xEnd: .value("Fin", last),
                              yStart: .value("Mínimo habitual", band.lowerBound), yEnd: .value("Máximo habitual", band.upperBound))
                    .foregroundStyle(Palette.track.opacity(0.7))
                    .cornerRadius(4)
            }
            ForEach(bars) { bar in
                let inset = bar.end.timeIntervalSince(bar.start) * margin
                RectangleMark(xStart: .value("Desde", bar.start.addingTimeInterval(inset)), xEnd: .value("Hasta", bar.end.addingTimeInterval(-inset)),
                              yStart: .value("Base", 0), yEnd: .value("Valor", bar.value))
                    .foregroundStyle(color(bar).opacity(opacity(bar, picked)))
                    .cornerRadius(bars.count > 45 ? 1.5 : 4)
            }
            ForEach(line) { p in
                LineMark(x: .value("Día", p.date), y: .value("Media de 7 días", p.value))
                    .foregroundStyle(Palette.textPrimary.opacity(0.85))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
        }
        .chartYScale(domain: domain)
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: ticks) { _ in
                AxisValueLabel(format: axisFormat, anchor: .top).foregroundStyle(Palette.textSecondary)
            }
        }
        .chartYAxis {
            if let levels {
                AxisMarks(position: .trailing, values: levels) { mark in level(mark) }
            } else {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { mark in level(mark) }
            }
        }
    }

    @AxisMarkBuilder
    private func level(_ mark: AxisValue) -> some AxisMark {
        AxisGridLine().foregroundStyle(Palette.separator)
        AxisValueLabel {
            if let v = mark.as(Double.self) { Text(metric == .steps ? Format.thousands(v) : "\(Int(v.rounded()))").foregroundStyle(Palette.textSecondary) }
        }
    }

    /// Los límites de las zonas, los tercios de la carga o unas horas redondas. Las demás se ajustan solas.
    private var levels: [Double]? {
        switch metric {
        case .recovery: return [34, 67, 100]
        case .sleepPerformance: return [50, 100]
        case .strain: return [7, 14, 21]
        case .sleep: return [4, 8]
        default: return nil
        }
    }

    /// En el centro de su barra: la de un día empieza a medianoche.
    private var ticks: [Date] { dayTicks(bars.map(\.start)).map { isDaily ? $0.addingTimeInterval(43_200) : $0 } }

    /// Más de 10 meses: el eje enseña el mes y el año.
    private var axisFormat: Date.FormatStyle {
        guard let a = bars.first?.start, let b = bars.last?.start, b.timeIntervalSince(a) > 300 * 86_400 else {
            return .dateTime.day().month(.abbreviated)
        }
        return .dateTime.month(.abbreviated).year(.twoDigits)
    }

    private var legend: some View {
        AdaptiveRow(alignment: .center, spacing: 14) {
            if band != nil { BandLegend() }
            if !line.isEmpty {
                HStack(spacing: 5) {
                    Capsule().fill(Palette.textPrimary.opacity(0.85)).frame(width: 14, height: 2)
                    Text("Media de 7 días")
                }
            }
            if !isDaily { Text("Cada barra, \(bars.first.map { $0.end.timeIntervalSince($0.start) > 10 * 86_400 } == true ? "un mes" : "una semana")") }
        }
        .font(.caption).foregroundStyle(Palette.textSecondary)
        .accessibilityHidden(true)
    }
}
