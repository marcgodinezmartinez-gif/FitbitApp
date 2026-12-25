import SwiftUI
import Charts
import MapKit
import MetricsKit
import Insights
import Store
import RunKit

// MARK: - Gráficas de una carrera

enum RunChartMetric: String, CaseIterable, Identifiable {
    case pace, heartRate, altitude, cadence, power, stride, verticalOsc, groundContact

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pace: return "Ritmo"
        case .heartRate: return "FC"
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

    var color: Color {
        switch self {
        case .pace: return Palette.strain
        case .heartRate: return Palette.recoveryLow
        case .altitude: return Palette.textSecondary
        case .cadence: return Palette.sleep
        case .power: return Palette.stress
        case .stride, .verticalOsc, .groundContact: return Palette.fitbit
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

    func format(_ v: Double) -> String {
        switch self {
        case .pace: return Format.pace(secondsPerKm: v)
        case .stride: return Format.decimal(v, digits: 2)
        case .verticalOsc: return Format.decimal(v)
        default: return "\(Int(v.rounded()))"
        }
    }
}

/// Gráfica de una métrica de la carrera por distancia o por tiempo, con selección al deslizar el dedo.
struct RunMetricChart: View {
    var points: [ChartPoint]
    var metric: RunChartMetric
    var byDistance: Bool
    var zones: HRZones?
    @State private var selected: Double?

    private func x(_ p: ChartPoint) -> Double { byDistance ? p.km : p.t / 60 }

    private var valid: [ChartPoint] { points.filter { metric.value($0) != nil } }

    private var nearest: ChartPoint? {
        guard let selected else { return nil }
        return valid.min { abs(x($0) - selected) < abs(x($1) - selected) }
    }

    /// Franja que se dibuja, sin que un pico suelto (un parón, un salto del GPS) aplaste la gráfica.
    /// La del ritmo va de medio minuto en medio minuto.
    private var band: ClosedRange<Double>? {
        guard metric != .altitude, metric != .heartRate else { return nil }
        let vs = valid.compactMap { metric.value($0) }.sorted()
        guard vs.count >= 10 else { return nil }
        let lo = vs[Int(Double(vs.count - 1) * 0.02)], hi = vs[Int(Double(vs.count - 1) * 0.98)]
        if metric == .pace {
            let a = ((lo - 10) / 30).rounded(.down) * 30
            return a...max(((hi + 10) / 30).rounded(.up) * 30, a + 60)
        }
        let pad = max((hi - lo) * 0.1, abs(hi) * 0.01)
        return (lo - pad)...(hi + pad)
    }

    /// Valor que se dibuja: recortado a la franja y, en el ritmo, con el signo cambiado para que lo rápido quede arriba.
    private func plotted(_ v: Double, _ band: ClosedRange<Double>?) -> Double {
        guard let band else { return v }
        let c = min(max(v, band.lowerBound), band.upperBound)
        return metric == .pace ? -c : c
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if let p = nearest, let v = metric.value(p) {
                    Text("\(metric.format(v)) \(metric.unit)").font(.headline).monospacedDigit()
                    if metric == .heartRate, let f = p.hrFitbit, let w = p.hrWatch {
                        Text("Watch \(Int(w.rounded())) · Fitbit \(Int(f.rounded()))").font(.caption).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer()
                    Text(byDistance ? "km \(Format.decimal(p.km, digits: 2))" : RunFormat.time(p.t))
                        .font(.caption).foregroundStyle(Palette.textSecondary).monospacedDigit()
                } else {
                    Text("Desliza sobre la gráfica").font(.caption).foregroundStyle(Palette.textSecondary)
                }
            }
            chart
        }
    }

    private var chart: some View {
        let band = self.band
        return Chart {
            if metric == .heartRate, let zones {
                ForEach(Array(zones.lowerBounds.enumerated()), id: \.offset) { i, lb in
                    RuleMark(y: .value("Zona", lb))
                        .foregroundStyle(Palette.zones[min(i + 1, Palette.zones.count - 1)].opacity(0.35))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 3]))
                }
            }
            ForEach(valid, id: \.t) { p in
                if metric == .altitude {
                    AreaMark(x: .value("X", x(p)), y: .value(metric.label, metric.value(p) ?? 0))
                        .foregroundStyle(LinearGradient(colors: [metric.color.opacity(0.5), metric.color.opacity(0.05)],
                                                        startPoint: .top, endPoint: .bottom))
                } else if metric == .heartRate && p.hrWatch != nil && p.hrFitbit != nil {
                    LineMark(x: .value("X", x(p)), y: .value("lpm", p.hrWatch ?? 0), series: .value("Fuente", "Apple Watch"))
                        .foregroundStyle(by: .value("Fuente", "Apple Watch"))
                    LineMark(x: .value("X", x(p)), y: .value("lpm", p.hrFitbit ?? 0), series: .value("Fuente", "Fitbit Air"))
                        .foregroundStyle(by: .value("Fuente", "Fitbit Air"))
                } else {
                    LineMark(x: .value("X", x(p)), y: .value(metric.label, plotted(metric.value(p) ?? 0, band)))
                        .foregroundStyle(metric.color)
                        .interpolationMethod(.monotone)
                }
                if metric == .pace, let g = p.gap {
                    LineMark(x: .value("X", x(p)), y: .value("GAP", plotted(g, band)), series: .value("Serie", "GAP"))
                        .foregroundStyle(Palette.textSecondary.opacity(0.6))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            if let p = nearest {
                RuleMark(x: .value("X", x(p))).foregroundStyle(Palette.textSecondary.opacity(0.6))
            }
        }
        .chartForegroundStyleScale(["Apple Watch": Palette.recoveryLow, "Fitbit Air": Palette.fitbit])
        .chartLegend(metric == .heartRate ? .visible : .hidden)
        .chartXSelection(value: $selected)
        .modifier(RunChartYAxis(metric: metric, paceBand: metric == .pace ? band : nil))
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { value in
                AxisValueLabel {
                    if let v = value.as(Double.self) { Text(byDistance ? Format.decimal(v, digits: v == v.rounded() ? 0 : 1) : "\(Int(v))′") }
                }
            }
        }
        .frame(height: 200)
    }
}

/// Eje Y de las gráficas de una carrera. El ritmo va con lo rápido arriba y una marca cada medio minuto (o cada minuto).
private struct RunChartYAxis: ViewModifier {
    var metric: RunChartMetric
    var paceBand: ClosedRange<Double>?

    @ViewBuilder func body(content: Content) -> some View {
        if let band = paceBand {
            let step: Double = band.upperBound - band.lowerBound > 180 ? 60 : 30
            let ticks: [Double] = stride(from: band.lowerBound, through: band.upperBound, by: step).map { -$0 }
            content
                .chartYScale(domain: -band.upperBound ... -band.lowerBound)
                .chartYAxis {
                    AxisMarks(values: ticks) { value in
                        AxisGridLine().foregroundStyle(Palette.separator)
                        AxisValueLabel { if let v = value.as(Double.self) { Text(metric.format(-v)) } }
                    }
                }
        } else {
            content
                .chartYScale(domain: .automatic(includesZero: false, reversed: metric == .pace))
                .chartYAxis {
                    AxisMarks { value in
                        AxisGridLine().foregroundStyle(Palette.separator)
                        AxisValueLabel { if let v = value.as(Double.self) { Text(metric.format(v)) } }
                    }
                }
        }
    }
}

/// Curva de mejores medias (ritmo o potencia) por duración.
struct CurveChart: View {
    var points: [CurvePoint]
    var isPace: Bool

    private func label(_ seconds: Double) -> String { seconds >= 60 ? "\(Int(seconds / 60))′" : "\(Int(seconds))″" }

    var body: some View {
        Chart(points, id: \.seconds) { p in
            LineMark(x: .value("Duración", label(p.seconds)), y: .value("Valor", isPace ? 1000 / p.value : p.value))
                .foregroundStyle(isPace ? Palette.strain : Palette.stress)
            PointMark(x: .value("Duración", label(p.seconds)), y: .value("Valor", isPace ? 1000 / p.value : p.value))
                .foregroundStyle(isPace ? Palette.strain : Palette.stress)
                .annotation(position: .top) {
                    Text(isPace ? Format.pace(secondsPerKm: 1000 / p.value) : "\(Int(p.value.rounded()))")
                        .font(.caption2).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
        }
        .chartYScale(domain: .automatic(includesZero: false, reversed: isPace))
        .chartYAxis(.hidden)
        .frame(height: 150)
    }
}

// MARK: - Mapa

enum RouteColorMetric: String, CaseIterable, Identifiable {
    case pace, heartRate, altitude, power, cadence

    var id: String { rawValue }

    var label: String {
        switch self {
        case .pace: return "Ritmo"
        case .heartRate: return "FC"
        case .altitude: return "Altitud"
        case .power: return "Potencia"
        case .cadence: return "Cadencia"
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

/// Ruta coloreada por la métrica elegida (5 tramos de color por quintiles), con marcas de cada km.
struct RunRouteMap: View {
    var route: [RoutePoint]
    var series: RunSeries
    var metric: RouteColorMetric

    struct Segment {
        var coordinates: [CLLocationCoordinate2D]
        var color: Color
    }

    struct KmMark: Identifiable {
        var km: Int
        var coordinate: CLLocationCoordinate2D
        var id: Int { km }
    }

    /// Una marca del mapa: la salida, la llegada o las dos si están en el mismo sitio.
    struct EndMark: Identifiable {
        var title: String
        var colors: [Color]
        var coordinate: CLLocationCoordinate2D
        var id: String { title }
    }

    /// La salida y la llegada, y lo cerca que tiene que estar otra marca para taparlas: una veinteava parte de lo que ocupa la ruta.
    private var ends: (marks: [EndMark], clearance: Double) {
        guard let first = route.first, let last = route.last else { return ([], 0) }
        let lats = route.map(\.latitude), lons = route.map(\.longitude)
        let extent = CLLocation(latitude: lats.min() ?? 0, longitude: lons.min() ?? 0)
            .distance(from: CLLocation(latitude: lats.max() ?? 0, longitude: lons.max() ?? 0))
        let start = CLLocationCoordinate2D(latitude: first.latitude, longitude: first.longitude)
        let finish = CLLocationCoordinate2D(latitude: last.latitude, longitude: last.longitude)
        if Self.distance(start, finish) < extent / 20 {
            return ([EndMark(title: "Salida y llegada", colors: [Palette.recoveryHigh, Palette.recoveryLow], coordinate: finish)], extent / 20)
        }
        return ([EndMark(title: "Salida", colors: [Palette.recoveryHigh], coordinate: start),
                 EndMark(title: "Llegada", colors: [Palette.recoveryLow], coordinate: finish)], extent / 20)
    }

    private static func distance(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    private var content: (segments: [Segment], kms: [KmMark]) {
        let pts = route.filter { ($0.horizontalAccuracy ?? 0) <= 50 }
        guard pts.count > 2 else { return ([], []) }
        let chunk = max(2, pts.count / 120)
        var groups: [[RoutePoint]] = []
        var i = 0
        while i < pts.count - 1 {
            groups.append(Array(pts[i...min(pts.count - 1, i + chunk)]))
            i += chunk
        }
        let values: [Double?] = groups.map { g in
            let idx = series.index(at: g[g.count / 2].time)
            return metric.value(series, idx)
        }
        let sorted = values.compactMap { $0 }.sorted()
        func color(_ v: Double?) -> Color {
            guard let v, !sorted.isEmpty else { return Palette.textSecondary }
            let rank = Double(sorted.firstIndex { $0 >= v } ?? sorted.count - 1) / Double(max(1, sorted.count - 1))
            let colors = [Palette.zones[1], Palette.zones[2], Palette.zones[3], Palette.zones[4], Palette.zones[5]]
            return colors[min(4, Int(rank * 5))]
        }
        let segments = zip(groups, values).map { g, v in
            Segment(coordinates: g.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }, color: color(v))
        }
        var kms: [KmMark] = []
        var next = 1000.0
        for p in pts {
            let d = series.distance[series.index(at: p.time)]
            if d >= next {
                kms.append(KmMark(km: Int(next / 1000), coordinate: CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude)))
                next += 1000
            }
        }
        return (segments, kms)
    }

    var body: some View {
        let c = content, ends = self.ends
        Map(initialPosition: .automatic, interactionModes: [.zoom, .pan]) {
            ForEach(Array(c.segments.enumerated()), id: \.offset) { _, seg in
                MapPolyline(coordinates: seg.coordinates)
                    .stroke(seg.color, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            ForEach(c.kms.filter { km in ends.marks.allSatisfy { Self.distance($0.coordinate, km.coordinate) > ends.clearance } }) { km in
                Annotation("", coordinate: km.coordinate) {
                    Text("\(km.km)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 16, height: 16).background(Circle().fill(Color.black.opacity(0.7)))
                }
            }
            ForEach(ends.marks) { end in
                Annotation(end.title, coordinate: end.coordinate) {
                    // Media de cada color si acabas donde empezaste.
                    HStack(spacing: 0) { ForEach(Array(end.colors.enumerated()), id: \.offset) { $0.element } }
                        .frame(width: 12, height: 12).clipShape(Circle()).overlay(Circle().stroke(.white, lineWidth: 2))
                }
            }
        }
        .mapStyle(.standard(elevation: .realistic, emphasis: .muted, pointsOfInterest: .excludingAll))
        .accessibilityLabel("Mapa de la ruta coloreado por \(Format.inSentence(metric.label))")
    }
}
