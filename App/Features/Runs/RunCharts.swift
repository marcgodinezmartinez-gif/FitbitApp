import SwiftUI
import Charts
import MapKit
import MetricsKit
import Insights
import Store
import RunKit

// Lo que se dibuja de una carrera (doc. 18 §5): la gráfica de cada medida, sus curvas, sus series, sus cuestas y la ruta.

// MARK: - Gráfica de una medida

enum RunChartMetric: String, CaseIterable, Identifiable {
    case pace, heartRate, altitude, cadence, power, stride, verticalOsc, groundContact

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pace: return "Ritmo"
        case .heartRate: return "Pulso"
        case .altitude: return "Altitud"
        case .cadence: return "Cadencia"
        case .power: return "Potencia"
        case .stride: return "Zancada"
        case .verticalOsc: return "Oscilación"
        case .groundContact: return "Contacto"
        }
    }

    var unit: String {
        switch self {
        case .pace: return "/km"
        case .heartRate: return "lpm"
        case .altitude: return "m"
        case .cadence: return "ppm"
        case .power: return "W"
        case .stride: return "m"
        case .verticalOsc: return "cm"
        case .groundContact: return "ms"
        }
    }

    /// Lo que haces al correr, en azul; el pulso, en rojo, y el terreno, en gris.
    var color: Color {
        switch self {
        case .heartRate: return Palette.recoveryLow
        case .altitude: return Palette.textSecondary
        default: return Palette.strain
        }
    }

    func value(_ p: ChartPoint) -> Double? {
        switch self {
        case .pace: return p.pace
        case .heartRate: return p.hr
        case .altitude: return p.altitude
        case .cadence: return p.cadence
        case .power: return p.power
        case .stride: return p.stride
        case .verticalOsc: return p.verticalOsc
        case .groundContact: return p.groundContact
        }
    }

    /// La media de la carrera entera. De la altitud no dice nada.
    func average(_ r: RunAnalysis) -> Double? {
        switch self {
        case .pace: return r.avgPace
        case .heartRate: return r.avgHR
        case .altitude: return nil
        case .cadence: return r.avgCadence
        case .power: return r.avgPower
        case .stride: return r.avgStride
        case .verticalOsc: return r.avgVerticalOsc
        case .groundContact: return r.avgGroundContact
        }
    }

    func format(_ v: Double) -> String {
        switch self {
        case .pace: return Format.pace(secondsPerKm: v)
        case .stride: return Format.decimal(v, digits: 2)
        case .verticalOsc: return Format.decimal(v)
        default: return "\(Int(v.rounded()))"
        }
    }
}

/// Una medida lista para dibujar, por distancia o por tiempo. El ritmo va con el signo cambiado para que lo rápido quede arriba.
struct RunPlot {
    struct Point: Identifiable {
        /// El orden: en una pausa, los segundos activos de varios puntos son los mismos.
        let id: Int
        let x: Double
        let y: Double
        /// El ritmo que valdría ese esfuerzo en llano.
        let flat: Double?
        let source: ChartPoint
    }

    let metric: RunChartMetric
    let byDistance: Bool
    let points: [Point]
    let domain: ClosedRange<Double>
    /// La media de la carrera, en la escala de la gráfica.
    let average: Double?
    /// Las marcas del ritmo, cada medio minuto o cada minuto; las demás medidas llevan las automáticas.
    let ticks: [Double]?
    let length: Double

    init(metric: RunChartMetric, analysis: RunAnalysis, byDistance: Bool) {
        let known = analysis.chart.filter { metric.value($0) != nil }
        let band = Self.band(metric, known), isPace = metric == .pace
        func plotted(_ v: Double) -> Double {
            let clamped = min(max(v, band.lowerBound), band.upperBound)
            return isPace ? -clamped : clamped
        }
        self.metric = metric
        self.byDistance = byDistance
        // Sin altitud, el ritmo en llano es el mismo: no hay segunda línea que enseñar.
        let showsFlat = isPace && analysis.hasAltitude
        points = known.enumerated().map { i, p in
            Point(id: i, x: byDistance ? p.km : p.t / 60, y: plotted(metric.value(p) ?? 0), flat: showsFlat ? p.gap.map(plotted) : nil, source: p)
        }
        domain = isPace ? -band.upperBound ... -band.lowerBound : band
        average = metric.average(analysis).map(plotted)
        let step: Double = band.upperBound - band.lowerBound > 180 ? 60 : 30
        ticks = isPace ? stride(from: band.lowerBound, through: band.upperBound, by: step).map { -$0 } : nil
        length = max(points.last?.x ?? 0, 0.01)
    }

    /// Franja que se dibuja, sin que un pico suelto (un parón, un salto del GPS) aplaste la gráfica.
    /// La del ritmo va de medio minuto en medio minuto; la del pulso, de diez en diez.
    private static func band(_ metric: RunChartMetric, _ known: [ChartPoint]) -> ClosedRange<Double> {
        let values = known.compactMap { metric.value($0) }.sorted()
        guard let first = values.first, let last = values.last else { return 0...1 }
        if metric == .altitude {
            // Al menos 20 m: en llano, los baches del GPS no parecen un puerto.
            let pad = max((last - first) * 0.12, (20 - (last - first)) / 2)
            return (first - pad)...(last + pad)
        }
        if metric == .heartRate {
            let all = known.flatMap { [$0.hr, $0.hrWatch, $0.hrFitbit] }.compactMap { $0 }
            let low = (((all.min() ?? first) - 3) / 10).rounded(.down) * 10
            return low...max(low + 40, (((all.max() ?? last) + 3) / 10).rounded(.up) * 10)
        }
        // Con pocos valores no se puede saber cuál sobra.
        let isShort = values.count < 10, top = Double(values.count - 1)
        let lo = isShort ? first : values[Int(top * 0.02)], hi = isShort ? last : values[Int(top * 0.98)]
        if metric == .pace {
            let low = ((lo - 10) / 30).rounded(.down) * 30
            return low...max(((hi + 10) / 30).rounded(.up) * 30, low + 60)
        }
        let pad = max((hi - lo) * 0.1, abs(hi) * 0.01, 0.001)
        return (lo - pad)...(hi + pad)
    }

    /// Corriste con las dos: cada una, con su línea.
    var hasTwoSources: Bool { metric == .heartRate && points.contains { $0.source.hrWatch != nil && $0.source.hrFitbit != nil } }
    var hasFlat: Bool { points.contains { $0.flat != nil } }

    func nearest(to x: Double?) -> Point? {
        guard let x else { return nil }
        return points.min { abs($0.x - x) < abs($1.x - x) }
    }

    /// De una marca del eje a su texto.
    func text(_ y: Double) -> String { metric.format(metric == .pace ? -y : y) }

    /// Dónde está un punto: «km 3,45» o «18:20».
    func place(_ p: Point) -> String { byDistance ? "km \(Format.decimal(p.source.km, digits: 2))" : RunFormat.time(p.source.t) }

    /// Lo más bajo y lo más alto, sin recortar: «612–655».
    var extremes: String? {
        let values = points.compactMap { metric.value($0.source) }
        guard let low = values.min(), let high = values.max() else { return nil }
        return "\(metric.format(low))–\(metric.format(high))"
    }
}

/// La curva de una medida a lo largo de la carrera. Quien la usa pone encima la cifra del punto elegido.
struct RunMetricChart: View {
    let plot: RunPlot
    let zones: HRZones
    let picked: RunPlot.Point?
    @Binding var selection: Double?

    private static let stroke = StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)

    var body: some View {
        Chart {
            zoneRules
            terrain
            averageRule
            flat
            curve
            marker
        }
        .chartXScale(domain: 0...plot.length)
        .chartYScale(domain: plot.domain)
        .chartLegend(.hidden)
        .chartXSelection(value: $selection)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisValueLabel(anchor: .top) {
                    if let v = value.as(Double.self) { Text(position(v)).foregroundStyle(Palette.textSecondary) }
                }
            }
        }
        .chartYAxis {
            if let ticks = plot.ticks {
                AxisMarks(position: .trailing, values: ticks) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(plot.text(v)).foregroundStyle(Palette.textSecondary) } }
                }
            } else {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(plot.text(v)).foregroundStyle(Palette.textSecondary) } }
                }
            }
        }
        // Las marcas llevan el ritmo con el signo cambiado, y son cientos: mejor lo que cuentan.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(plot.metric.label) a lo largo de la carrera")
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        let unit = plot.metric.unit
        func mean(_ name: String, _ bpm: KeyPath<ChartPoint, Double?>) -> String? {
            Stats.mean(plot.points.compactMap { $0.source[keyPath: bpm] }).map { "\(name), \(RunFormat.number($0)) \(unit) de media" }
        }
        var parts = [plot.average.map { "\(plot.text($0)) \(unit) de media" },
                     plot.extremes.map { "de " + $0.replacingOccurrences(of: "–", with: " a ") + " \(unit)" }]
        if plot.hasTwoSources { parts += [mean("Apple Watch", \.hrWatch), mean("Fitbit Air", \.hrFitbit)] }
        return parts.compactMap { $0 }.joined(separator: "; ")
    }

    private func position(_ v: Double) -> String {
        let text = Format.decimal(v, digits: v == v.rounded() ? 0 : 1)
        return plot.byDistance ? text : text + "′"
    }

    // Cada cosa, por su lado: todas juntas son demasiado para el compilador.

    /// Dónde empieza cada zona de pulso.
    @ChartContentBuilder private var zoneRules: some ChartContent {
        if plot.metric == .heartRate {
            ForEach(Array(zones.lowerBounds.enumerated()).filter { plot.domain.contains($0.element) }, id: \.offset) { i, bound in
                RuleMark(y: .value("Zona", bound))
                    .foregroundStyle(Palette.zones[min(i + 1, Palette.zones.count - 1)].opacity(0.55))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                    .annotation(position: .top, alignment: .leading, spacing: 1) {
                        Text("Z\(i + 1)").font(.caption).foregroundStyle(Palette.textSecondary)
                    }
            }
        }
    }

    @ChartContentBuilder private var terrain: some ChartContent {
        if plot.metric == .altitude {
            ForEach(plot.points) { p in
                AreaMark(x: .value("Punto", p.x), yStart: .value("Base", plot.domain.lowerBound), yEnd: .value("Altitud", p.y))
                    .foregroundStyle(LinearGradient(colors: [plot.metric.color.opacity(0.4), plot.metric.color.opacity(0.06)],
                                                    startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
            }
        }
    }

    @ChartContentBuilder private var averageRule: some ChartContent {
        if let average = plot.average {
            RuleMark(y: .value("Media", average))
                .foregroundStyle(Palette.textSecondary)
                .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
        }
    }

    @ChartContentBuilder private var flat: some ChartContent {
        if plot.hasFlat {
            ForEach(plot.points.filter { $0.flat != nil }) { p in
                LineMark(x: .value("Punto", p.x), y: .value("En llano", p.flat ?? p.y), series: .value("Serie", "en llano"))
                    .foregroundStyle(Palette.textSecondary.opacity(0.65))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
        }
    }

    @ChartContentBuilder private var curve: some ChartContent {
        if plot.hasTwoSources {
            source(.googleHealth, \.hrFitbit)
            source(.appleHealth, \.hrWatch)
        } else {
            ForEach(plot.points) { p in
                LineMark(x: .value("Punto", p.x), y: .value(plot.metric.label, p.y), series: .value("Serie", "medida"))
                    .foregroundStyle(plot.metric.color)
                    .lineStyle(Self.stroke)
                    .interpolationMethod(.monotone)
            }
        }
    }

    @ChartContentBuilder private func source(_ kind: DataSourceKind, _ bpm: KeyPath<ChartPoint, Double?>) -> some ChartContent {
        ForEach(plot.points.filter { $0.source[keyPath: bpm] != nil }) { p in
            LineMark(x: .value("Punto", p.x), y: .value("lpm", p.source[keyPath: bpm] ?? p.y), series: .value("Serie", kind.label))
                .foregroundStyle(kind.tint)
                .lineStyle(Self.stroke)
                .interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder private var marker: some ChartContent {
        if let picked {
            RuleMark(x: .value("Punto", picked.x)).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
            PointMark(x: .value("Punto", picked.x), y: .value("Valor", picked.y)).foregroundStyle(Palette.textPrimary).symbolSize(64)
        }
    }
}

// MARK: - Curvas de lo mejor que has sostenido

/// Tu mejor media (ritmo o potencia) según lo que dura: a la izquierda, lo corto; a la derecha, lo largo. Lo mejor, arriba.
struct CurveChart: View {
    let points: [CurvePoint]
    let isPace: Bool
    @State private var selected: String?

    private func label(_ seconds: Double) -> String { seconds >= 60 ? "\(Int(seconds / 60))′" : "\(Int(seconds))″" }

    private func value(_ p: CurvePoint) -> Double { isPace ? 1000 / p.value : p.value }

    private func text(_ v: Double) -> String { isPace ? Format.pace(secondsPerKm: v) : "\(Int(v.rounded()))" }

    private func length(_ p: CurvePoint) -> String { p.seconds >= 60 ? Format.duration(minutes: p.seconds / 60) : "\(Int(p.seconds)) s" }

    /// El que se está tocando o, si no, el de cinco minutos: lo que da de sí una serie larga.
    private var shown: CurvePoint? {
        if let selected, let p = points.first(where: { label($0.seconds) == selected }) { return p }
        return points.min { abs($0.seconds - 300) < abs($1.seconds - 300) }
    }

    var body: some View {
        let shown = self.shown
        VStack(alignment: .leading, spacing: 12) {
            if let shown {
                ChartReadout(value: text(value(shown)), unit: isPace ? "/km" : "W", caption: "lo mejor en \(length(shown))")
            }
            Chart {
                curve
                if let shown { marker(shown) }
            }
            .chartYScale(domain: .automatic(includesZero: false, reversed: isPace))
            .chartXSelection(value: $selected)
            .chartXAxis { AxisMarks { _ in AxisValueLabel().foregroundStyle(Palette.textSecondary) } }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(text(v)).foregroundStyle(Palette.textSecondary) } }
                }
            }
            .frame(height: 150)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(isPace ? "Tu mejor ritmo según lo que dura" : "Tu mejor potencia según lo que dura")
            .accessibilityValue(points.map { "\(length($0)), \(text(value($0)))" }.joined(separator: "; "))
        }
        .sensoryFeedback(.selection, trigger: selected)
    }

    @ChartContentBuilder private var curve: some ChartContent {
        ForEach(points, id: \.seconds) { p in
            LineMark(x: .value("Duración", label(p.seconds)), y: .value("Mejor media", value(p)))
                .foregroundStyle(Palette.strain)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
            PointMark(x: .value("Duración", label(p.seconds)), y: .value("Mejor media", value(p)))
                .foregroundStyle(Palette.strain).symbolSize(28)
        }
    }

    @ChartContentBuilder private func marker(_ p: CurvePoint) -> some ChartContent {
        if selected != nil {
            RuleMark(x: .value("Duración", label(p.seconds))).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
        }
        PointMark(x: .value("Duración", label(p.seconds)), y: .value("Mejor media", value(p))).foregroundStyle(Palette.textPrimary).symbolSize(64)
    }
}

// MARK: - Series y cuestas

/// Las series como barras: tan anchas como lo que duran y más altas cuanto más rápidas; entre ellas, el trote de recuperación.
struct IntervalShape: View {
    let reps: [DetectedRep]

    private struct Bar {
        let seconds: Double
        /// De 0 a 1.
        let level: Double
        /// El ritmo, si es una serie.
        let pace: Double?
    }

    private var bars: [Bar] {
        let paces = reps.map(\.pace).filter { $0 > 0 }
        let fastest = paces.min() ?? 0, span = max((paces.max() ?? 0) - fastest, 15)
        var out: [Bar] = []
        for (i, rep) in reps.enumerated() {
            out.append(Bar(seconds: rep.seconds, level: 1 - 0.4 * (rep.pace - fastest) / span, pace: rep.pace))
            if i + 1 < reps.count { out.append(Bar(seconds: max(0, reps[i + 1].startS - rep.endS), level: 0.24, pace: nil)) }
        }
        return out.filter { $0.seconds > 0 }
    }

    var body: some View {
        let bars = self.bars
        Canvas { context, size in draw(bars, &context, size) }
            .frame(height: 104)
            .accessibilityHidden(true)
    }

    private func draw(_ bars: [Bar], _ context: inout GraphicsContext, _ size: CGSize) {
        let total = bars.reduce(0) { $0 + $1.seconds }
        guard total > 0 else { return }
        let gap: CGFloat = bars.count > 36 ? 1 : 2, room: CGFloat = 20
        let width = size.width - gap * CGFloat(bars.count - 1)
        var x: CGFloat = 0
        for bar in bars {
            let w = max(1, width * CGFloat(bar.seconds / total)), h = (size.height - room) * CGFloat(bar.level)
            let rect = CGRect(x: x, y: size.height - h, width: w, height: h)
            context.fill(Path(roundedRect: rect, cornerRadius: min(5, w / 2)), with: .color(Palette.strain.opacity(bar.pace == nil ? 0.4 : 1)))
            if let pace = bar.pace { name(pace, over: rect, &context) }
            x += w + gap
        }
    }

    /// El ritmo, encima de su barra. Si las series son cortas no cabe: está en la tabla.
    private func name(_ pace: Double, over rect: CGRect, _ context: inout GraphicsContext) {
        let text = context.resolve(Text(RunFormat.pace(pace)).font(.footnote.weight(.semibold)).monospacedDigit().foregroundStyle(Palette.textPrimary))
        guard text.measure(in: CGSize(width: 200, height: 40)).width <= rect.width + 8 else { return }
        context.draw(text, at: CGPoint(x: rect.midX, y: rect.minY - 3), anchor: .bottom)
    }
}

/// El perfil de la carrera con las cuestas marcadas y numeradas.
struct ClimbProfile: View {
    let points: [ChartPoint]
    let climbs: [Climb]

    private struct Spot {
        let km: Double
        let altitude: Double
    }

    private var spots: [Spot] { points.compactMap { p in p.altitude.map { Spot(km: p.km, altitude: $0) } } }

    var body: some View {
        let spots = self.spots
        VStack(alignment: .leading, spacing: 4) {
            Canvas { context, size in draw(spots, &context, size) }.frame(height: 92)
            HStack {
                Text("0")
                Spacer()
                Text("\(Format.decimal(spots.last?.km ?? 0)) km")
            }
            .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .accessibilityHidden(true)
    }

    private func draw(_ spots: [Spot], _ context: inout GraphicsContext, _ size: CGSize) {
        guard spots.count > 1, let end = spots.last?.km, end > 0 else { return }
        let low = spots.map(\.altitude).min() ?? 0, high = spots.map(\.altitude).max() ?? 1
        // Al menos 20 m de alto, con sitio arriba para los números.
        let span = max(high - low, 20), top: CGFloat = 24, base: CGFloat = 8
        func place(_ s: Spot) -> CGPoint {
            CGPoint(x: size.width * CGFloat(s.km / end), y: top + (size.height - top - base) * CGFloat(1 - (s.altitude - low) / span))
        }
        let line = spots.map(place)
        context.fill(Self.area(line, bottom: size.height), with: .color(Palette.track))
        context.stroke(Path { $0.addLines(line) }, with: .color(Palette.textSecondary), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        for climb in climbs {
            let finish = climb.startKm + climb.lengthM / 1000
            let part = spots.filter { $0.km >= climb.startKm - 0.02 && $0.km <= finish + 0.02 }.map(place)
            guard part.count > 1, let peak = part.min(by: { $0.y < $1.y }) else { continue }
            context.fill(Self.area(part, bottom: size.height), with: .color(Palette.strain.opacity(0.45)))
            context.stroke(Path { $0.addLines(part) }, with: .color(Palette.strain), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            let number = Text("\(climb.index)").font(.footnote.weight(.bold)).monospacedDigit().foregroundStyle(Palette.textPrimary)
            context.draw(number, at: CGPoint(x: min(max(peak.x, 6), size.width - 6), y: peak.y - 5), anchor: .bottom)
        }
    }

    private static func area(_ line: [CGPoint], bottom: CGFloat) -> Path {
        Path { p in
            guard let first = line.first, let last = line.last else { return }
            p.move(to: CGPoint(x: first.x, y: bottom))
            for point in line { p.addLine(to: point) }
            p.addLine(to: CGPoint(x: last.x, y: bottom))
            p.closeSubpath()
        }
    }
}

// MARK: - La ruta

/// Las medidas con las que se colorea la ruta. Se llaman como las de la gráfica: al cambiar una, cambia la otra.
enum RouteColorMetric: String, CaseIterable, Identifiable {
    case pace, heartRate, altitude, power, cadence

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pace: return "Ritmo"
        case .heartRate: return "Pulso"
        case .altitude: return "Altitud"
        case .power: return "Potencia"
        case .cadence: return "Cadencia"
        }
    }

    /// Qué quiere decir cada punta de los colores.
    var ends: (low: String, high: String) {
        switch self {
        case .pace: return ("más lento", "más rápido")
        case .heartRate: return ("más bajo", "más alto")
        case .altitude: return ("más baja", "más alta")
        case .power: return ("menos", "más")
        case .cadence: return ("más lenta", "más rápida")
        }
    }

    func value(_ s: RunSeries, _ i: Int) -> Double? {
        switch self {
        case .pace: return s.moving[i] ? s.speed[i] : nil
        case .heartRate: return s.hr[i]
        case .altitude: return s.altitude[i]
        case .power: return s.power[i]
        case .cadence: return s.cadence[i]
        }
    }

    func available(in s: RunSeries) -> Bool { (0..<s.count).contains { value(s, $0) != nil } }
}

private extension RoutePoint {
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// La ruta ya troceada, con el color de cada trozo en cada medida, sus km y sus extremos. Se prepara una vez al abrir la carrera y sirve al mapa
/// de la cabecera, al grande y al trazado de la gráfica.
struct RunRoute {
    struct Piece: Identifiable {
        let id: Int
        let coordinates: [CLLocationCoordinate2D]
        /// En qué quinto de la carrera cae, de 0 (lo más bajo) a 4.
        let levels: [RouteColorMetric: Int]

        func color(_ metric: RouteColorMetric) -> Color { RunRoute.color(level: levels[metric]) }
    }

    struct KmMark: Identifiable {
        let km: Int
        let coordinate: CLLocationCoordinate2D
        var id: Int { km }
    }

    /// Una marca del mapa: la salida, la llegada o las dos si están en el mismo sitio.
    struct EndMark: Identifiable {
        let title: String
        let colors: [Color]
        let coordinate: CLLocationCoordinate2D
        var id: String { title }
    }

    /// Un punto del trazado sin mapa, en grados con la longitud encogida para que no salga achatado.
    private struct Step {
        let x: Double
        let y: Double
        /// Segundos activos, como en la gráfica.
        let active: Double
        let piece: Int
    }

    let path: [CLLocationCoordinate2D]
    let pieces: [Piece]
    let kms: [KmMark]
    let ends: [EndMark]
    /// Las medidas de las que hay datos.
    let metrics: [RouteColorMetric]
    private let steps: [Step]

    init?(route: [RoutePoint], series: RunSeries) {
        guard !route.isEmpty, series.count > 0 else { return nil }
        let points = route.filter { ($0.horizontalAccuracy ?? 0) <= 50 }
        let chunk = max(2, points.count / 120)
        path = points.map(\.coordinate)
        metrics = RouteColorMetric.allCases.filter { $0.available(in: series) }
        pieces = Self.pieces(points, chunk: chunk, series: series, metrics: metrics)
        let marks = Self.ends(route)
        ends = marks.ends
        kms = Self.kilometers(points, series: series).filter { km in
            marks.ends.allSatisfy { Self.distance($0.coordinate, km.coordinate) > marks.clearance }
        }
        steps = Self.steps(points, chunk: chunk, series: series)
    }

    static func color(level: Int?) -> Color { level.map { Palette.zones[$0 + 1] } ?? Palette.textSecondary }

    /// Unos 120 trozos, cada uno con el quinto en el que cae el valor de su mitad.
    private static func pieces(_ points: [RoutePoint], chunk: Int, series: RunSeries, metrics: [RouteColorMetric]) -> [Piece] {
        guard points.count > 2 else { return [] }
        let groups = stride(from: 0, to: points.count - 1, by: chunk).map { Array(points[$0...min(points.count - 1, $0 + chunk)]) }
        let middles = groups.map { series.index(at: $0[$0.count / 2].time) }
        var levels = [[RouteColorMetric: Int]](repeating: [:], count: groups.count)
        for metric in metrics {
            let values = middles.map { metric.value(series, $0) }
            let sorted = values.compactMap { $0 }.sorted()
            for (i, value) in values.enumerated() {
                guard let value else { continue }
                let rank = Double(sorted.firstIndex { $0 >= value } ?? sorted.count - 1) / Double(max(1, sorted.count - 1))
                levels[i][metric] = min(4, Int(rank * 5))
            }
        }
        return groups.indices.map { i in Piece(id: i, coordinates: groups[i].map(\.coordinate), levels: levels[i]) }
    }

    /// La salida y la llegada, y lo cerca que tiene que estar otra marca para taparlas: una veinteava parte de lo que ocupa la ruta.
    private static func ends(_ route: [RoutePoint]) -> (ends: [EndMark], clearance: Double) {
        guard let start = route.first?.coordinate, let finish = route.last?.coordinate else { return ([], 0) }
        let lats = route.map(\.latitude), lons = route.map(\.longitude)
        let clearance = distance(CLLocationCoordinate2D(latitude: lats.min() ?? 0, longitude: lons.min() ?? 0),
                                 CLLocationCoordinate2D(latitude: lats.max() ?? 0, longitude: lons.max() ?? 0)) / 20
        if distance(start, finish) < clearance {
            return ([EndMark(title: "Salida y llegada", colors: [Palette.recoveryHigh, Palette.recoveryLow], coordinate: finish)], clearance)
        }
        return ([EndMark(title: "Salida", colors: [Palette.recoveryHigh], coordinate: start),
                 EndMark(title: "Llegada", colors: [Palette.recoveryLow], coordinate: finish)], clearance)
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    private static func kilometers(_ points: [RoutePoint], series: RunSeries) -> [KmMark] {
        guard points.count > 2 else { return [] }
        var marks: [KmMark] = []
        var next = 1000.0
        for p in points where series.distance[series.index(at: p.time)] >= next {
            marks.append(KmMark(km: Int(next / 1000), coordinate: p.coordinate))
            next += 1000
        }
        return marks
    }

    private static func steps(_ points: [RoutePoint], chunk: Int, series: RunSeries) -> [Step] {
        guard points.count > 2 else { return [] }
        let lats = points.map(\.latitude)
        let squeeze = cos(((lats.min() ?? 0) + (lats.max() ?? 0)) / 2 * .pi / 180)
        var chosen = Array(stride(from: 0, to: points.count, by: max(1, points.count / 240)))
        if chosen.last != points.count - 1 { chosen.append(points.count - 1) }
        let lastPiece = (points.count - 2) / chunk
        return chosen.map { i in
            Step(x: points[i].longitude * squeeze, y: -points[i].latitude, active: series.activeT[series.index(at: points[i].time)],
                 piece: min(i / chunk, lastPiece))
        }
    }

    /// El trazado, encajado y centrado en un hueco: vacío si no hay con qué dibujarlo.
    func trace(in rect: CGRect) -> [CGPoint] {
        let xs = steps.map(\.x), ys = steps.map(\.y)
        guard let left = xs.min(), let right = xs.max(), let top = ys.min(), let bottom = ys.max() else { return [] }
        let scale = min(Double(rect.width) / max(right - left, 0.000_01), Double(rect.height) / max(bottom - top, 0.000_01))
        let middleX = (left + right) / 2, middleY = (top + bottom) / 2
        return steps.map { s in
            CGPoint(x: rect.midX + CGFloat((s.x - middleX) * scale), y: rect.midY + CGFloat((s.y - middleY) * scale))
        }
    }

    /// En qué quinto cae el tramo que llega hasta un punto del trazado.
    func level(step: Int, _ metric: RouteColorMetric) -> Int? { pieces[steps[step].piece].levels[metric] }

    /// El punto del trazado más cercano a un momento de la gráfica.
    func step(active seconds: Double) -> Int? { steps.indices.min { abs(steps[$0].active - seconds) < abs(steps[$1].active - seconds) } }
}

/// El trazado de la ruta al lado de la gráfica, con los colores del mapa: el punto va por donde va el dedo.
struct RouteTrace: View {
    let route: RunRoute
    /// Sin ella (la zancada, por ejemplo), el trazado va en gris.
    let metric: RouteColorMetric?
    /// Segundos activos del punto elegido en la gráfica.
    let active: Double?

    var body: some View {
        Canvas { context, size in
            let points = route.trace(in: CGRect(origin: .zero, size: size).insetBy(dx: 9, dy: 9))
            guard points.count > 1 else { return }
            for (level, line) in lines(points) {
                context.stroke(line, with: .color(RunRoute.color(level: level < 0 ? nil : level)),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
            }
            if let active, let step = route.step(active: active) {
                Self.dot(at: points[step], 8, Palette.surface, context)
                Self.dot(at: points[step], 5.5, Palette.textPrimary, context)
            } else {
                Self.dot(at: points[0], 5.5, Palette.surface, context)
                Self.dot(at: points[0], 3.5, Palette.recoveryHigh, context)
            }
        }
        .accessibilityHidden(true)
    }

    /// Un trazo por color, del más bajo al más alto (−1, sin dato).
    private func lines(_ points: [CGPoint]) -> [(level: Int, line: Path)] {
        var paths: [Int: Path] = [:]
        for i in 1..<points.count {
            let level = metric.flatMap { route.level(step: i, $0) } ?? -1
            paths[level, default: Path()].move(to: points[i - 1])
            paths[level, default: Path()].addLine(to: points[i])
        }
        return paths.keys.sorted().map { (level: $0, line: paths[$0] ?? Path()) }
    }

    private static func dot(at p: CGPoint, _ radius: CGFloat, _ color: Color, _ context: GraphicsContext) {
        context.fill(Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2)), with: .color(color))
    }
}

/// Los cinco colores de la ruta, del quinto más bajo al más alto.
struct RouteRamp: View {
    var body: some View {
        HStack(spacing: 2) {
            ForEach(1..<6, id: \.self) { Capsule().fill(Palette.zones[$0]) }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - El mapa

/// La ruta en el mapa, coloreada por la medida elegida, con sus km y la salida y la llegada.
struct RunRouteMap: View {
    let route: RunRoute
    let metric: RouteColorMetric
    /// En la cabecera no se mueve: el dedo que la toca está desplazando la pantalla.
    var isInteractive = false

    /// Las marcas que caben: en una carrera larga, cada dos, cinco o diez km. En el mapa grande, todas.
    private var every: Int {
        isInteractive ? 1 : [1, 2, 5].first { route.kms.count / $0 <= 8 } ?? 10
    }

    var body: some View {
        Map(initialPosition: .automatic, interactionModes: isInteractive ? [.zoom, .pan] : []) {
            line
            kilometers
            ends
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .accessibilityLabel("Mapa de la ruta coloreado por \(Format.inSentence(metric.label))")
    }

    @MapContentBuilder private var line: some MapContent {
        // Un reborde del color del fondo la separa de las calles.
        if !route.pieces.isEmpty {
            MapPolyline(coordinates: route.path)
                .stroke(Palette.bg.opacity(0.6), style: StrokeStyle(lineWidth: 9, lineCap: .round, lineJoin: .round))
        }
        ForEach(route.pieces) { piece in
            MapPolyline(coordinates: piece.coordinates)
                .stroke(piece.color(metric), style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
        }
    }

    @MapContentBuilder private var kilometers: some MapContent {
        ForEach(route.kms.filter { $0.km % every == 0 }) { mark in
            Annotation("Km \(mark.km)", coordinate: mark.coordinate) {
                Text("\(mark.km)").font(.system(size: 10, weight: .bold)).monospacedDigit().foregroundStyle(Palette.onColor)
                    .frame(width: 18, height: 18).background(Palette.textPrimary, in: Circle())
            }
            .annotationTitles(.hidden)
        }
    }

    @MapContentBuilder private var ends: some MapContent {
        ForEach(route.ends) { end in
            Annotation(end.title, coordinate: end.coordinate) { RouteEndMark(colors: end.colors) }
                .annotationTitles(isInteractive ? .automatic : .hidden)
        }
    }
}

/// La salida, en verde, y la llegada, en rojo: media de cada color si acabas donde empezaste.
private struct RouteEndMark: View {
    let colors: [Color]

    var body: some View {
        HStack(spacing: 0) { ForEach(Array(colors.enumerated()), id: \.offset) { $0.element } }
            .frame(width: 13, height: 13).clipShape(Circle())
            .padding(2.5).background(Palette.surface, in: Circle())
    }
}

/// El mapa de la cabecera: de lado a lado, sube por detrás de la barra y se funde con el fondo por arriba y por abajo.
struct RunHeaderMap: View {
    let route: RunRoute
    let metric: RouteColorMetric
    /// Lo que se ve entero, por debajo de la barra.
    let window: CGFloat

    /// Lo que sube por detrás de la barra.
    static let bar: CGFloat = 132
    /// Lo que sigue por debajo de las primeras cifras, ya desvaneciéndose.
    private static let tail: CGFloat = 84

    var body: some View {
        RunRouteMap(route: route, metric: metric)
            // La ruta y el aviso legal de Mapas, en la parte que se ve y por encima de los botones.
            .safeAreaPadding(EdgeInsets(top: Self.bar + 10, leading: 24, bottom: Self.tail + 32, trailing: 24))
            .overlay(alignment: .top) {
                LinearGradient(stops: [.init(color: Palette.bg, location: 0), .init(color: Palette.bg.opacity(0.82), location: 0.45),
                                       .init(color: Palette.bg.opacity(0), location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.bar + 26)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(stops: [.init(color: Palette.bg.opacity(0), location: 0), .init(color: Palette.bg.opacity(0.72), location: 0.5),
                                       .init(color: Palette.bg, location: 1)], startPoint: .top, endPoint: .bottom)
                    .frame(height: Self.tail + 18)
            }
            .frame(height: Self.bar + window + Self.tail)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// El mapa entero: aquí sí se mueve y se amplía.
struct RunMapView: View {
    let title: String
    let route: RunRoute
    @Binding var metric: RouteColorMetric
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            RunRouteMap(route: route, metric: metric, isInteractive: true)
                .safeAreaInset(edge: .bottom) { key.padding(.horizontal, Metrics.page).padding(.bottom, 8) }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cerrar") { dismiss() } }
                }
        }
    }

    /// De qué son los colores y qué quiere decir cada punta.
    private var key: some View {
        VStack(spacing: 12) {
            if route.metrics.count > 1 {
                Picker("Color de la ruta", selection: $metric) {
                    ForEach(route.metrics) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            HStack(spacing: 10) {
                Text(metric.ends.low)
                RouteRamp().frame(height: 6)
                Text(metric.ends.high)
            }
            .font(.footnote.weight(.medium)).foregroundStyle(Palette.textPrimary)
            .accessibilityElement(children: .combine)
        }
        .padding(16)
        .glassEffect(.regular, in: .rect(cornerRadius: Metrics.cardRadius))
    }
}
