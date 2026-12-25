import SwiftUI
import Charts
import MetricsKit
import Insights

// Gráficas con un mismo aire (doc. 11 §9.3): líneas de 2 pt, barras redondeadas, rejilla muy tenue, el último dato marcado y, al pasar el
// dedo, la cifra del día arriba en vez de encima de la curva.

/// Punto de una serie diaria.
struct DayPoint: Identifiable, Hashable {
    var date: Date
    var value: Double
    var id: Date { date }
}

/// Marcas del eje de horas para unos datos. La etiqueta de cada una va centrada (`anchor: .top`): alineada al inicio, la última se corta.
func hourTicks(_ dates: [Date]) -> [Date] {
    guard let first = dates.min(), let last = dates.max() else { return [] }
    return ChartTicks.dates(from: first, to: last)
}

/// Lo mismo para una gráfica de días.
func dayTicks(_ dates: [Date]) -> [Date] {
    guard let first = dates.min(), let last = dates.max() else { return [] }
    return ChartTicks.dates(from: first, to: last, wholeDays: true)
}

/// El punto más cercano a donde está el dedo.
private func nearest(_ points: [DayPoint], to date: Date?) -> DayPoint? {
    guard let date else { return nil }
    return points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
}

/// El día sobre el que está el dedo: cada barra ocupa el suyo entero.
private func day(_ points: [DayPoint], at date: Date?) -> DayPoint? {
    guard let date else { return nil }
    return points.last { $0.date <= date } ?? points.first
}

private func shortDay(_ date: Date) -> String {
    let d = LocalDate(date, timeZone: .current)
    return "\(Format.weekdayName(d).prefix(3)) \(d.day) \(Format.monthName(d.month).prefix(3))"
}

/// Más de 10 meses: el eje enseña mes y año («mar 25»).
private func dayAxisFormat(_ points: [DayPoint]) -> Date.FormatStyle {
    guard let a = points.first?.date, let b = points.last?.date, b.timeIntervalSince(a) > 300 * 86_400 else {
        return .dateTime.day().month(.abbreviated)
    }
    return .dateTime.month(.abbreviated).year(.twoDigits)
}

/// Encima de una gráfica: la cifra que resume el periodo o, con el dedo en ella, la de ese día.
struct ChartReadout: View {
    var value: String
    var unit: String = ""
    var caption: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Quantity(value, unit: unit.isEmpty ? nil : unit, size: 24, weight: .semibold)
            Text(caption).font(.footnote).foregroundStyle(Palette.textSecondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Tendencia de algo que varía poco de un día a otro (VFC, FC en reposo, peso…): la línea, su media de 7 días y la banda de tu rango.
struct TrendChart: View {
    var points: [DayPoint]
    var color: Color
    var band: ClosedRange<Double>? = nil
    var showAverage = true
    var yDomain: ClosedRange<Double>? = nil
    var unit: String = ""
    var height: CGFloat = 170
    /// Cómo se escribe un valor («7 h 15 min»); si no, con un decimal.
    var format: ((Double) -> String)? = nil
    var bandLabel = "Tu rango habitual"
    /// Una raya que conviene no pasar, con su nombre.
    var limit: (value: Double, label: String)? = nil
    /// Cómo se llama un punto, si no es un día («semana del 14 dic»).
    var caption: ((Date) -> String)? = nil
    /// La media que se enseña, si no es la de los puntos.
    var mean: Double? = nil

    @State private var selected: Date?

    private var average: [DayPoint] {
        guard showAverage, points.count >= 14 else { return [] }
        return points.indices.compactMap { i in
            guard i >= 6 else { return nil }
            let window = points[(i - 6)...i].map(\.value)
            return DayPoint(date: points[i].date, value: window.reduce(0, +) / Double(window.count))
        }
    }

    private func text(_ v: Double) -> String { format?(v) ?? Format.decimal(v) }

    var body: some View {
        let domain = yDomain ?? autoDomain
        let picked = nearest(points, to: selected)
        VStack(alignment: .leading, spacing: 12) {
            if let picked {
                ChartReadout(value: text(picked.value), unit: unit, caption: caption?(picked.date) ?? shortDay(picked.date))
            } else if let mean = mean ?? Stats.mean(points.map(\.value)) {
                ChartReadout(value: text(mean), unit: unit, caption: "de media")
            }
            chart(domain: domain, picked: picked).frame(height: height)
            if band != nil || !average.isEmpty { legend }
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            if band != nil {
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 3).fill(Palette.track).frame(width: 14, height: 10)
                    Text(bandLabel)
                }
            }
            if !average.isEmpty {
                HStack(spacing: 5) {
                    Capsule().fill(Palette.textPrimary.opacity(0.65)).frame(width: 14, height: 2)
                    Text("Media de 7 días")
                }
            }
        }
        .font(.caption).foregroundStyle(Palette.textSecondary)
        .accessibilityElement(children: .combine)
    }

    private func chart(domain: ClosedRange<Double>, picked: DayPoint?) -> some View {
        Chart {
            if let band, let first = points.first?.date, let last = points.last?.date {
                RectangleMark(xStart: .value("Inicio", first), xEnd: .value("Fin", last),
                              yStart: .value("Mínimo habitual", max(band.lowerBound, domain.lowerBound)),
                              yEnd: .value("Máximo habitual", min(band.upperBound, domain.upperBound)))
                    .foregroundStyle(Palette.track.opacity(0.7))
                    .cornerRadius(4)
            }
            if let limit {
                RuleMark(y: .value("Límite", limit.value)).foregroundStyle(Palette.recoveryLow.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                    .annotation(position: .top, alignment: .leading, spacing: 2) {
                        Text(limit.label).font(.caption).foregroundStyle(Palette.textSecondary)
                    }
            }
            ForEach(points) { p in
                // El relleno parte del borde inferior del eje (no de 0) para no salirse del gráfico.
                AreaMark(x: .value("Día", p.date), yStart: .value("Base", domain.lowerBound), yEnd: .value("Valor", p.value))
                    .foregroundStyle(LinearGradient(colors: [color.opacity(0.26), color.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .interpolationMethod(.monotone)
                LineMark(x: .value("Día", p.date), y: .value("Valor", p.value), series: .value("Serie", "valor"))
                    .foregroundStyle(color.opacity(average.isEmpty ? 1 : 0.55))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            ForEach(average) { p in
                LineMark(x: .value("Día", p.date), y: .value("Media 7 días", p.value), series: .value("Serie", "media"))
                    .foregroundStyle(Palette.textPrimary.opacity(0.8))
                    .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                    .interpolationMethod(.monotone)
            }
            if let picked {
                RuleMark(x: .value("Día", picked.date)).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
            }
            if let p = picked ?? points.last {
                PointMark(x: .value("Día", p.date), y: .value("Valor", p.value)).foregroundStyle(Palette.surface).symbolSize(150)
                PointMark(x: .value("Día", p.date), y: .value("Valor", p.value)).foregroundStyle(color).symbolSize(64)
            }
        }
        .chartYScale(domain: domain)
        // El último punto no pisa las cifras del eje.
        .chartXScale(range: .plotDimension(startPadding: 4, endPadding: 10))
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: dayTicks(points.map(\.date))) { _ in
                AxisValueLabel(format: dayAxisFormat(points), anchor: .top).foregroundStyle(Palette.textSecondary)
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                AxisGridLine().foregroundStyle(Palette.separator)
                AxisValueLabel().foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private var autoDomain: ClosedRange<Double> {
        let values = points.map(\.value) + (band.map { [$0.lowerBound, $0.upperBound] } ?? []) + (limit.map { [$0.value] } ?? [])
        guard let lo = values.min(), let hi = values.max() else { return 0...1 }
        let pad = max((hi - lo) * 0.15, 0.5)
        return (lo - pad)...(hi + pad)
    }
}

/// Lo que se cuenta día a día (recuperación, carga, sueño, pasos): una barra por día, con el color que le toca, y la meta si la hay.
struct DayBars: View {
    var points: [DayPoint]
    var color: (Double) -> Color
    var yDomain: ClosedRange<Double>? = nil
    /// Lo que hacía falta cada día (la necesidad de sueño): una rayita en cada barra.
    var goals: [DayPoint] = []
    var band: ClosedRange<Double>? = nil
    var unit: String = ""
    var height: CGFloat = 150
    var format: ((Double) -> String)? = nil
    /// Marcas del eje, si las automáticas no caen en sitios con sentido.
    var yTicks: [Double]? = nil
    /// La recuperación de cada día: la forma de su zona, debajo de su barra.
    var zones: [Date: RecoveryZone] = [:]

    @State private var selected: Date?

    private func text(_ v: Double) -> String { format?(v) ?? Format.decimal(v, digits: 0) }

    var body: some View {
        let picked = day(points, at: selected)
        let top = yDomain?.upperBound ?? ((points + goals).map(\.value).max() ?? 1) * 1.08
        // Las formas van por debajo del cero: la barra sigue saliendo de él.
        let domain = (zones.isEmpty ? yDomain?.lowerBound ?? 0 : -top * 0.15)...max(top, 0.1)
        VStack(alignment: .leading, spacing: 12) {
            if let picked {
                let goal = goals.first { $0.date == picked.date }
                ChartReadout(value: text(picked.value), unit: unit,
                             caption: shortDay(picked.date) + (goal.map { " · de \(text($0.value))" } ?? "")
                                 + (zones[picked.date].map { " · recuperación \($0.label.lowercased())" } ?? ""))
            } else if let mean = Stats.mean(points.map(\.value)) {
                ChartReadout(value: text(mean), unit: unit, caption: "de media")
            }
            Chart {
                if let band {
                    RectangleMark(yStart: .value("Desde", band.lowerBound), yEnd: .value("Hasta", band.upperBound))
                        .foregroundStyle(Palette.track.opacity(0.7))
                }
                ForEach(points) { p in
                    BarMark(x: .value("Día", p.date, unit: .day), y: .value("Valor", p.value), width: .ratio(0.68))
                        .foregroundStyle(color(p.value).opacity(picked == nil || picked == p ? 1 : 0.35))
                        .cornerRadius(3)
                }
                goalMarks
                zoneMarks(at: domain.lowerBound * 0.6)
            }
            .chartYScale(domain: domain)
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: dayTicks(points.map(\.date))) { _ in
                    AxisValueLabel(format: dayAxisFormat(points), anchor: .top).foregroundStyle(Palette.textSecondary)
                }
            }
            .chartYAxis {
                if let yTicks {
                    AxisMarks(position: .trailing, values: yTicks) { _ in
                        AxisGridLine().foregroundStyle(Palette.separator)
                        AxisValueLabel().foregroundStyle(Palette.textSecondary)
                    }
                } else {
                    AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                        AxisGridLine().foregroundStyle(Palette.separator)
                        AxisValueLabel().foregroundStyle(Palette.textSecondary)
                    }
                }
            }
            .frame(height: height)
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    @ChartContentBuilder private var goalMarks: some ChartContent {
        ForEach(goals) { g in
            RuleMark(xStart: .value("Inicio", g.date), xEnd: .value("Fin", g.date.addingTimeInterval(86_400)), y: .value("Meta", g.value))
                .foregroundStyle(Palette.textPrimary.opacity(0.55))
                .lineStyle(StrokeStyle(lineWidth: 1.5))
        }
    }

    @ChartContentBuilder private func zoneMarks(at height: Double) -> some ChartContent {
        ForEach(points.filter { zones[$0.date] != nil }) { p in
            PointMark(x: .value("Día", p.date, unit: .day), y: .value("Recuperación", height))
                .symbol {
                    if let zone = zones[p.date] {
                        Image(systemName: zone.symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(Palette.recovery(zone))
                    }
                }
        }
    }
}

/// Mini gráfica de los últimos 7 días, con el último marcado. Lo que se acumula durante el día va en barras; lo demás, en línea.
struct Sparkline: View {
    let values: [Double?]
    let color: Color
    var bars = false
    /// Lo habitual: una línea de puntos.
    var usual: Double? = nil
    /// El color de cada barra, si depende de su valor.
    var barColor: ((Double) -> Color)? = nil

    var body: some View {
        Canvas { context, size in
            let known = values.compactMap { $0 }
            guard !known.isEmpty else { return }
            if bars { drawBars(&context, size, top: Swift.max(known.max() ?? 1, 0.0001)) } else { drawLine(&context, size, known) }
        }
        .accessibilityHidden(true)
    }

    private func drawBars(_ context: inout GraphicsContext, _ size: CGSize, top: Double) {
        let slot = size.width / CGFloat(Swift.max(values.count, 1))
        let width = Swift.min(slot * 0.62, 14)
        for (i, value) in values.enumerated() {
            let share = CGFloat((value ?? 0) / top)
            let height = value == nil ? 2 : Swift.max(3, share * size.height)
            let x = slot * (CGFloat(i) + 0.5) - width / 2
            let bar = Path(roundedRect: CGRect(x: x, y: size.height - height, width: width, height: height), cornerRadius: Swift.min(3, height / 2))
            let tint = value.flatMap { barColor?($0) } ?? color
            context.fill(bar, with: .color(value == nil ? Palette.track : tint.opacity(i == values.count - 1 ? 1 : 0.45)))
        }
    }

    private func drawLine(_ context: inout GraphicsContext, _ size: CGSize, _ known: [Double]) {
        let all = known + (usual.map { [$0] } ?? [])
        let low = all.min() ?? 0, high = all.max() ?? 1
        let span = Swift.max(high - low, 0.0001), inset: CGFloat = 5
        func point(_ i: Int, _ v: Double) -> CGPoint {
            CGPoint(x: inset + (size.width - inset * 2) * CGFloat(i) / CGFloat(Swift.max(values.count - 1, 1)),
                    y: high == low ? size.height / 2 : inset + (size.height - inset * 2) * CGFloat(1 - (v - low) / span))
        }
        if let usual {
            var path = Path()
            let y = point(0, usual).y
            path.move(to: CGPoint(x: 0, y: y))
            path.addLine(to: CGPoint(x: size.width, y: y))
            context.stroke(path, with: .color(Palette.band), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
        }
        var line = Path()
        var last: CGPoint?
        for (i, value) in values.enumerated() {
            guard let value else { continue }
            let p = point(i, value)
            if last == nil { line.move(to: p) } else { line.addLine(to: p) }
            last = p
        }
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        if let last { context.fill(Path(ellipseIn: CGRect(x: last.x - 4, y: last.y - 4, width: 8, height: 8)), with: .color(color)) }
    }
}

/// Hipnograma: cada fase en su fila, unidas por hilos para seguir la noche; con el dedo, qué fase y a qué hora.
struct Hypnogram: View {
    var stages: [SleepStageSegment]
    var height: CGFloat = 168

    @State private var selected: Date?

    /// De abajo arriba.
    static let order: [SleepStageKind] = [.deep, .light, .rem, .wake]

    static func name(_ k: SleepStageKind) -> String {
        switch k {
        case .wake: return "Despierto"
        case .rem: return "REM"
        case .light, .asleep: return "Ligero"
        case .deep: return "Profundo"
        }
    }

    static func color(_ k: SleepStageKind) -> Color {
        switch k {
        case .wake: return Palette.stageAwake
        case .rem: return Palette.stageREM
        case .light, .asleep: return Palette.stageLight
        case .deep: return Palette.stageDeep
        }
    }

    private static func row(_ k: SleepStageKind) -> Double {
        switch k {
        case .deep: return 0
        case .light, .asleep: return 1
        case .rem: return 2
        case .wake: return 3
        }
    }

    /// Los cambios de una fase a la siguiente sin hueco en medio.
    private struct Join: Identifiable {
        var time: Date
        var from: Double
        var to: Double
        var id: Date { time }
    }

    private var joins: [Join] {
        zip(stages, stages.dropFirst()).compactMap { a, b in
            let from = Self.row(a.stage), to = Self.row(b.stage)
            return from == to || abs(b.start.timeIntervalSince(a.end)) > 90 ? nil : Join(time: b.start, from: from, to: to)
        }
    }

    private var picked: SleepStageSegment? { selected.flatMap { t in stages.first { $0.start <= t && t < $0.end } } }

    var body: some View {
        let half = 0.32
        Chart {
            ForEach(Array(Self.order.indices), id: \.self) { i in
                RectangleMark(yStart: .value("Desde", Double(i) - half), yEnd: .value("Hasta", Double(i) + half))
                    .foregroundStyle(Palette.track.opacity(0.35)).cornerRadius(6)
            }
            ForEach(joins) { j in
                RuleMark(x: .value("Hora", j.time), yStart: .value("Desde", j.from), yEnd: .value("Hasta", j.to))
                    .foregroundStyle(Palette.band).lineStyle(StrokeStyle(lineWidth: 1.5))
            }
            ForEach(Array(stages.enumerated()), id: \.offset) { _, s in
                RectangleMark(xStart: .value("Inicio", s.start), xEnd: .value("Fin", s.end),
                              yStart: .value("Desde", Self.row(s.stage) - half), yEnd: .value("Hasta", Self.row(s.stage) + half))
                    .foregroundStyle(Self.color(s.stage).opacity(picked == nil || picked == s ? 1 : 0.4))
                    .cornerRadius(4)
            }
            if let selected, let picked {
                RuleMark(x: .value("Hora", selected)).foregroundStyle(Palette.textSecondary.opacity(0.6)).lineStyle(StrokeStyle(lineWidth: 1))
                    .annotation(position: .top, overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                        Text("\(Self.name(picked.stage)) · \(selected.formatted(.dateTime.hour().minute()))")
                            .font(.caption.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(Palette.nested, in: Capsule())
                    }
            }
        }
        .chartYScale(domain: -0.5...3.5)
        .chartXSelection(value: $selected)
        .chartYAxis {
            AxisMarks(position: .leading, values: [0.0, 1.0, 2.0, 3.0]) { v in
                AxisValueLabel {
                    if let i = v.as(Double.self) {
                        Text(Self.name(Self.order[Int(i)])).font(.caption).foregroundStyle(Palette.textSecondary)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: hourTicks(stages.flatMap { [$0.start, $0.end] })) { _ in
                AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top).foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(height: height)
        .sensoryFeedback(.selection, trigger: picked)
        .accessibilityLabel("Fases de la noche")
    }
}

/// El pulso a lo largo del día o de un entreno. La línea toma el color de la zona en la que está; al comparar fuentes, el de cada una.
struct HeartRateChart: View {
    struct Sample: Identifiable, Hashable {
        var time: Date
        var bpm: Double
        var source: DataSourceKind
        var id: String { "\(source.rawValue)-\(time.timeIntervalSince1970)" }
    }

    var samples: [Sample]
    var zones: HRZones?
    var compareSources = false
    var height: CGFloat = 190

    @State private var selected: Date?

    /// Una línea por fuente y rato seguido: sin la pulsera, o corriendo con el Watch, no se une lo de antes con lo de después.
    private var lines: [(id: String, samples: [Sample])] {
        Dictionary(grouping: samples, by: \.source).values.flatMap { ChartLines.stretches($0, maxGap: 15 * 60, time: \.time) }
            .map { (id: $0[0].id, samples: $0) }.sorted { ($0.samples[0].time, $0.id) < ($1.samples[0].time, $1.id) }
    }

    /// Eje ajustado a lo que hay (de 10 en 10 lpm) en vez de 0–200: en un día tranquilo la curva ocupaba una franja.
    private var domain: ClosedRange<Double> {
        guard let lo = samples.map(\.bpm).min(), let hi = samples.map(\.bpm).max() else { return 40...180 }
        let low = max(30, ((lo - 8) / 10).rounded(.down) * 10)
        return low...max(low + 40, ((hi + 8) / 10).rounded(.up) * 10)
    }

    private var picked: Sample? {
        guard let selected else { return nil }
        return samples.min { abs($0.time.timeIntervalSince(selected)) < abs($1.time.timeIntervalSince(selected)) }
    }

    /// Los colores de las zonas repartidos por la altura de la gráfica.
    private func gradient(_ range: ClosedRange<Double>) -> LinearGradient {
        guard let bounds = zones?.lowerBounds, !bounds.isEmpty else {
            return LinearGradient(colors: [Palette.textSecondary, Palette.recoveryLow], startPoint: .bottom, endPoint: .top)
        }
        let span = range.upperBound - range.lowerBound
        var stops: [Gradient.Stop] = [.init(color: Palette.textSecondary, location: 0)]
        for (i, bound) in bounds.enumerated() where range.contains(bound) {
            let at = CGFloat((bound - range.lowerBound) / span)
            let before = i == 0 ? Palette.textSecondary : Palette.zones[min(i, Palette.zones.count - 1)]
            stops.append(.init(color: before, location: max(0, at - 0.02)))
            stops.append(.init(color: Palette.zones[min(i + 1, Palette.zones.count - 1)], location: min(1, at + 0.02)))
        }
        return LinearGradient(stops: stops, startPoint: .bottom, endPoint: .top)
    }

    /// Solo las que han medido algo: la leyenda no nombra lo que no se ve.
    private var sources: [DataSourceKind] {
        let present = Set(samples.map(\.source))
        return [DataSourceKind.appleHealth, .googleHealth, .manual].filter(present.contains)
    }

    var body: some View {
        let range = domain
        let line = gradient(range)
        VStack(alignment: .leading, spacing: 12) {
            if let picked {
                ChartReadout(value: "\(Int(picked.bpm.rounded()))", unit: "lpm",
                             caption: picked.time.formatted(.dateTime.hour().minute()) + (zones.map { " · zona \($0.zone(of: picked.bpm))" } ?? ""))
            } else if let lo = samples.map(\.bpm).min(), let hi = samples.map(\.bpm).max() {
                ChartReadout(value: "\(Int(lo.rounded()))–\(Int(hi.rounded()))", unit: "lpm", caption: "mínimo y máximo")
            }
            Chart {
                ForEach(lines, id: \.id) { part in
                    ForEach(part.samples) { s in
                        if compareSources {
                            LineMark(x: .value("Hora", s.time), y: .value("lpm", s.bpm), series: .value("Tramo", part.id))
                                .foregroundStyle(by: .value("Fuente", s.source.label))
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                .interpolationMethod(.monotone)
                        } else {
                            LineMark(x: .value("Hora", s.time), y: .value("lpm", s.bpm), series: .value("Tramo", part.id))
                                .foregroundStyle(line)
                                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                                .interpolationMethod(.monotone)
                                .alignsMarkStylesWithPlotArea()
                        }
                    }
                }
                if let picked {
                    RuleMark(x: .value("Hora", picked.time)).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Hora", picked.time), y: .value("lpm", picked.bpm)).foregroundStyle(Palette.textPrimary).symbolSize(64)
                }
            }
            .chartForegroundStyleScale(domain: sources.map(\.label), range: sources.map(\.tint))
            .chartLegend(compareSources ? .visible : .hidden)
            .chartYScale(domain: range)
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: hourTicks(samples.map(\.time))) { _ in
                    AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top).foregroundStyle(Palette.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { _ in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel().foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(height: height)
        }
        .sensoryFeedback(.selection, trigger: picked)
    }
}

/// El estrés (0–3) a lo largo del día: cuanto más alto, más alta e intensa la barra.
struct StressBars: View {
    var windows: [StressWindow]
    var height: CGFloat = 72

    private var known: [StressWindow] { windows.filter { $0.level != nil } }

    private func time(_ w: StressWindow) -> Date { Date(timeIntervalSince1970: TimeInterval(w.start)) }

    var body: some View {
        Chart(known, id: \.start) { w in
            let level = w.level ?? 0
            BarMark(x: .value("Hora", time(w)), y: .value("Estrés", max(level, 0.08)), width: .fixed(3))
                .foregroundStyle(Palette.stress.opacity(level < 1 ? 0.4 : (level < 2 ? 0.7 : 1)))
                .cornerRadius(1.5)
        }
        .chartYScale(domain: 0...3)
        .chartYAxis {
            AxisMarks(position: .trailing, values: [1.0, 2.0]) { v in
                AxisGridLine().foregroundStyle(Palette.separator)
                AxisValueLabel { if let x = v.as(Double.self) { Text(x == 1 ? "medio" : "alto").font(.caption2).foregroundStyle(Palette.textSecondary) } }
            }
        }
        .chartXAxis {
            AxisMarks(values: hourTicks(known.map(time))) { _ in
                AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top).foregroundStyle(Palette.textSecondary)
            }
        }
        .frame(height: height)
        .accessibilityLabel("Estrés a lo largo del día")
    }
}
