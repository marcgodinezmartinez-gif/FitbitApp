import SwiftUI
import Charts
import MapKit
import MetricsKit
import Insights
import Store
import RunKit

// Segmentos: tus tramos de siempre (una cuesta, una recta) y lo que has tardado en ellos cada vez (doc. 18 §8).

// MARK: - Tarjeta en «Correr»

/// Tus segmentos: en cada uno, tu mejor tiempo, cómo vas cambiando y cuántas veces has pasado.
struct SegmentsCard: View {
    let runs: RunsModel

    @Environment(AppModel.self) private var model
    /// Las últimas pasadas de cada segmento, en orden de fecha.
    @State private var recent: [String: [SegmentEffort]] = [:]

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Segmentos", trailing: runs.segments.isEmpty ? nil : RunFormat.count(runs.segments.count, "tramo", "tramos"))
            if runs.segments.isEmpty {
                Text("Tu cuesta o tu recta de siempre: abre una carrera, marca el tramo y la app busca todas las veces que lo has corrido.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(runs.segments.enumerated()), id: \.element.id) { i, seg in
                if i > 0 { RowDivider() }
                NavigationLink {
                    SegmentDetailView(segmentID: seg.id)
                } label: {
                    SegmentRow(segment: seg, best: runs.segmentBests[seg.id], count: runs.segmentCounts[seg.id] ?? 0, recent: recent[seg.id] ?? [])
                }
                .buttonStyle(.pressable)
            }
        }
        // El número de pasadas cambia cuando acaba la búsqueda de un segmento recién creado.
        .task(id: "\(model.dataVersion)-\(runs.segments.count)-\(runs.segmentCounts.values.reduce(0, +))") {
            let lists = runs.segments.map { seg in
                (seg.id, Array(runs.efforts(segmentID: seg.id, model: model).sorted { $0.start < $1.start }.suffix(40)))
            }
            recent = Dictionary(lists) { first, _ in first }
        }
    }
}

private struct SegmentRow: View {
    let segment: Segment
    let best: SegmentEffort?
    let count: Int
    let recent: [SegmentEffort]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(segment.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                    Text(segment.summary).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
                Spacer(minLength: 8)
                Chevron()
            }
            if let best {
                AdaptiveRow(alignment: .bottom, spacing: 16) {
                    // Con un ancho mínimo, las curvas de todas las filas empiezan en el mismo sitio.
                    figure(RunFormat.time(best.seconds), size: 30, name: "tu mejor").frame(minWidth: 84, alignment: .leading)
                    EffortSparkline(seconds: recent.map(\.seconds), best: best.seconds).frame(height: 46)
                    figure("\(count)", size: 20, name: count == 1 ? "pasada" : "pasadas")
                }
            } else {
                Text("Aún no hay pasadas por este tramo.").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(segment.name)
        .accessibilityValue(spoken)
    }

    private func figure(_ value: String, size: CGFloat, name: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Quantity(value, size: size, weight: .semibold)
            Text(name).font(.caption).foregroundStyle(Palette.textSecondary)
        }
        .fixedSize()
    }

    private var spoken: String {
        guard let best else { return "\(segment.summary). Aún no hay pasadas" }
        return "Tu mejor tiempo, \(RunFormat.time(best.seconds)). \(RunFormat.count(count, "pasada", "pasadas")). \(segment.summary)"
    }
}

private extension Segment {
    /// «799 m · pendiente +2,4 %».
    var summary: String {
        [RunFormat.distance(lengthM), gradePct.map { "pendiente \(Format.signed($0, digits: 1)) %" }].compactMap { $0 }.joined(separator: " · ")
    }
}

private extension SegmentEffort {
    var day: LocalDate { LocalDate(start, timeZone: .current) }

    /// «5:28 /km · 164 lpm».
    var effortText: String {
        ["\(RunFormat.pace(pace)) /km", avgHR.map { "\(Int($0.rounded())) lpm" }].compactMap { $0 }.joined(separator: " · ")
    }

    /// «a 0:19 de la mejor», o que la iguala.
    func gapText(to best: SegmentEffort) -> String {
        let gap = seconds - best.seconds
        return gap < 0.5 ? "igual que la mejor" : "a \(RunFormat.time(gap)) de la mejor"
    }
}

/// Hasta qué tiempo llega el dibujo de unas pasadas: una con un parón no aplasta a las demás, se queda en el borde.
private func slowest(_ seconds: [Double], best: Double) -> Double {
    let usual = Stats.percentile(seconds, 90) ?? best
    return max(best + 5, min(seconds.max() ?? best, best + (usual - best) * 1.4))
}

/// Tus pasadas en pequeño: cada punto es una, la línea es su media y la de rayas, tu mejor tiempo. Lo rápido, arriba.
private struct EffortSparkline: View {
    /// En orden de fecha.
    var seconds: [Double]
    var best: Double

    var body: some View {
        Canvas { context, size in
            guard !seconds.isEmpty else { return }
            let span = slowest(seconds, best: best) - best, inset: CGFloat = 6
            func point(_ i: Int, _ s: Double) -> CGPoint {
                let along = seconds.count == 1 ? 1 : CGFloat(i) / CGFloat(seconds.count - 1)
                return CGPoint(x: inset + (size.width - inset * 2) * along,
                               y: inset + (size.height - inset * 2) * CGFloat(min(1, max(0, (s - best) / span))))
            }
            var top = Path()
            top.move(to: CGPoint(x: 0, y: inset))
            top.addLine(to: CGPoint(x: size.width, y: inset))
            context.stroke(top, with: .color(Palette.textSecondary.opacity(0.7)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            for (i, s) in seconds.enumerated() {
                let p = point(i, s)
                context.fill(Path(ellipseIn: CGRect(x: p.x - 1.5, y: p.y - 1.5, width: 3, height: 3)), with: .color(Palette.strain.opacity(0.5)))
            }
            let average = RunHistory.rollingMean(seconds)
            var line = Path()
            for (i, s) in average.enumerated() {
                if i == 0 { line.move(to: point(i, s)) } else { line.addLine(to: point(i, s)) }
            }
            context.stroke(line, with: .color(Palette.strain), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            let now = point(average.count - 1, average[average.count - 1])
            context.fill(Path(ellipseIn: CGRect(x: now.x - 6, y: now.y - 6, width: 12, height: 12)), with: .color(Palette.surface))
            context.fill(Path(ellipseIn: CGRect(x: now.x - 4, y: now.y - 4, width: 8, height: 8)), with: .color(Palette.strain))
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Detalle de un segmento

struct SegmentDetailView: View {
    let segmentID: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// De la más rápida a la más lenta. Hasta que se leen, `nil`.
    @State private var efforts: [SegmentEffort]?
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmDelete = false

    var body: some View {
        Group {
            if let seg = model.runs.segments.first(where: { $0.id == segmentID }) {
                content(seg)
            } else {
                ContentUnavailableView("Segmento no encontrado", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
            }
        }
        .screenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: model.dataVersion) { efforts = model.runs.efforts(segmentID: segmentID, model: model) }
    }

    private func content(_ seg: Segment) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                // Por encima de la luz de la cifra, que sube por detrás.
                SegmentMap(segment: seg).zIndex(1)
                if let efforts {
                    if let best = efforts.first {
                        SegmentHero(efforts: efforts, best: best, today: model.runs.today)
                        SectionTitle("Clasificación", detail: RunFormat.count(efforts.count, "pasada", "pasadas"))
                        EffortRanking(efforts: efforts, best: best, today: model.runs.today)
                        SectionTitle("El tramo")
                    } else {
                        Callout(symbol: "figure.run", title: "Aún no hay pasadas por este tramo",
                                message: "Cuando lo corras en el mismo sentido, aquí saldrá tu tiempo.")
                    }
                }
                StretchCard(segment: seg)
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .navigationTitle(seg.name)
        .navigationSubtitle(seg.summary)
        .toolbar { ToolbarItem(placement: .topBarTrailing) { options(seg) } }
        .alert("Nombre del segmento", isPresented: $renaming) {
            TextField("Nombre", text: $newName)
            Button("Guardar") { model.runs.renameSegment(seg, to: newName.trimmingCharacters(in: .whitespaces), model: model) }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func options(_ seg: Segment) -> some View {
        Menu {
            Button {
                newName = seg.name
                renaming = true
            } label: { Label("Cambiar el nombre", systemImage: "pencil") }
            Button(role: .destructive) { confirmDelete = true } label: { Label("Borrar el segmento", systemImage: "trash") }
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Opciones del segmento")
        .confirmationDialog("¿Borrar este segmento?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) {
                model.runs.deleteSegment(seg, model: model)
                dismiss()
            }
        } message: {
            Text("Se borran también sus pasadas; tus carreras no cambian.")
        }
    }
}

/// Lo primero que se lee: tu mejor tiempo, qué tal la última vez y cómo vas cambiando.
private struct SegmentHero: View {
    /// De la más rápida a la más lenta.
    let efforts: [SegmentEffort]
    let best: SegmentEffort
    let today: LocalDate

    var body: some View {
        let byDate = efforts.sorted { $0.start < $1.start }
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Tu mejor tiempo").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                Quantity(RunFormat.time(best.seconds), size: 80)
                Text("\(RunFormat.shortDate(best.day, today: today)) · \(best.effortText)")
                    .font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
            if let last = byDate.last { latest(last) }
            if efforts.count >= 3 { EffortChart(efforts: byDate, best: best, today: today) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 14)
        .glow(Palette.strain, strength: 0.8)
    }

    /// La última vez, frente a la mejor.
    private func latest(_ last: SegmentEffort) -> some View {
        AdaptiveRow(alignment: .center, spacing: 10) {
            if last == best, efforts.count > 1 { PRBadge() }
            Text(text(last)).font(.body).monospacedDigit().foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func text(_ last: SegmentEffort) -> String {
        if efforts.count == 1 { return "Es tu única pasada: la próxima ya tendrá con qué compararse." }
        let when = Format.when(last.day, today: today)
        if last == best { return "Es tu última pasada, \(when)." }
        return "La última, \(when): \(RunFormat.time(last.seconds)), \(last.gapText(to: best))."
    }
}

/// Tus pasadas por fecha: cada punto es una; con seis o más, la línea es la media de cada cinco, que no baila. Lo rápido, arriba.
private struct EffortChart: View {
    /// En orden de fecha.
    let efforts: [SegmentEffort]
    let best: SegmentEffort
    let today: LocalDate
    @State private var selected: Date?

    private var isSmoothed: Bool { efforts.count >= 6 }

    private var picked: SegmentEffort? {
        guard let selected else { return nil }
        return efforts.min { abs($0.start.timeIntervalSince(selected)) < abs($1.start.timeIntervalSince(selected)) }
    }

    private var line: [DatedValue] {
        let seconds = efforts.map(\.seconds)
        return zip(efforts, isSmoothed ? RunHistory.rollingMean(seconds) : seconds).map { DatedValue(date: $0.start, value: $1, series: "Media") }
    }

    var body: some View {
        let picked = self.picked
        let dates = efforts.map(\.start), ticks = dayTicks(dates)
        let days = (dates.last ?? best.start).timeIntervalSince(dates.first ?? best.start) / 86_400
        let format = DatedValueChart.xFormat(span: days)
        VStack(alignment: .leading, spacing: 12) {
            readout(picked)
            Chart {
                record
                curve
                dots
                selection(picked)
            }
            .chartYScale(domain: .automatic(includesZero: false, reversed: true))
            .chartXSelection(value: $selected)
            .chartXAxis { AxisMarks(values: ticks) { _ in AxisValueLabel(format: format, anchor: .top).foregroundStyle(Palette.textSecondary) } }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(RunFormat.time(v)).foregroundStyle(Palette.textSecondary) } }
                }
            }
            .frame(height: 180)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Evolución de tus tiempos")
            .accessibilityValue(spoken)
            legend
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    /// La media de las últimas o, con el dedo en la gráfica, esa pasada.
    @ViewBuilder
    private func readout(_ picked: SegmentEffort?) -> some View {
        if let picked {
            ChartReadout(value: RunFormat.time(picked.seconds),
                         caption: RunFormat.shortDate(picked.day, today: today) + " · " + (picked == best ? "la mejor" : picked.gapText(to: best)))
        } else {
            ChartReadout(value: RunFormat.time(average), caption: averageCaption)
        }
    }

    private var average: Double { Stats.mean(efforts.suffix(5).map(\.seconds)) ?? best.seconds }
    private var averageCaption: String { efforts.count > 5 ? "de media en las cinco últimas" : "de media" }

    private var spoken: String { "\(RunFormat.time(average)) \(averageCaption). La mejor, \(RunFormat.time(best.seconds))" }

    // Cada cosa, por su lado: todas juntas son demasiado para el compilador.

    @ChartContentBuilder private var record: some ChartContent {
        RuleMark(y: .value("Tiempo", best.seconds))
            .foregroundStyle(Palette.textSecondary.opacity(0.7))
            .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
        PointMark(x: .value("Fecha", best.start), y: .value("Tiempo", best.seconds))
            .symbol { Image(systemName: "trophy.fill").font(.system(size: 13, weight: .bold)).foregroundStyle(Palette.recoveryMedium) }
    }

    @ChartContentBuilder private var curve: some ChartContent {
        ForEach(line) { p in
            LineMark(x: .value("Fecha", p.date), y: .value("Tiempo", p.value))
                .foregroundStyle(Palette.strain)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder private var dots: some ChartContent {
        ForEach(efforts.filter { $0 != best }) { e in
            PointMark(x: .value("Fecha", e.start), y: .value("Tiempo", e.seconds))
                .foregroundStyle(Palette.strain.opacity(isSmoothed ? 0.5 : 1))
                .symbolSize(isSmoothed ? 18 : 40)
        }
    }

    @ChartContentBuilder private func selection(_ picked: SegmentEffort?) -> some ChartContent {
        if let picked {
            RuleMark(x: .value("Fecha", picked.start)).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
            PointMark(x: .value("Fecha", picked.start), y: .value("Tiempo", picked.seconds)).foregroundStyle(Palette.textPrimary).symbolSize(64)
        }
    }

    private var legend: some View {
        AdaptiveRow(alignment: .center, spacing: 14) {
            HStack(spacing: 5) {
                Circle().fill(Palette.strain.opacity(isSmoothed ? 0.6 : 1)).frame(width: 7, height: 7)
                Text("cada pasada")
            }
            if isSmoothed {
                HStack(spacing: 5) {
                    Capsule().fill(Palette.strain).frame(width: 14, height: 2)
                    Text("media de cinco")
                }
            }
            HStack(spacing: 5) {
                Image(systemName: "trophy.fill").foregroundStyle(Palette.recoveryMedium)
                Text("la mejor")
            }
        }
        .font(.caption).foregroundStyle(Palette.textSecondary)
        .accessibilityHidden(true)
    }
}

/// Tus diez mejores pasadas y, si se ha quedado fuera, la última. Cada una abre su carrera.
private struct EffortRanking: View {
    /// De la más rápida a la más lenta.
    let efforts: [SegmentEffort]
    let best: SegmentEffort
    let today: LocalDate

    private static let shown = 10

    var body: some View {
        let last = efforts.max { $0.start < $1.start }
        let place = last.flatMap { efforts.firstIndex(of: $0) } ?? 0
        Card(padding: 8, spacing: 0) {
            ForEach(Array(efforts.prefix(Self.shown).enumerated()), id: \.element.id) { i, e in row(i + 1, e, isLast: e == last) }
            if let last, place >= Self.shown {
                RowDivider().padding(.horizontal, 10).padding(.vertical, 4)
                row(place + 1, last, isLast: true)
            }
        }
    }

    private func row(_ place: Int, _ e: SegmentEffort, isLast: Bool) -> some View {
        NavigationLink(value: DetailRoute.run(e.runID)) {
            HStack(spacing: 12) {
                number(place)
                AdaptiveRow(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(RunFormat.shortDate(e.day, today: today) + (isLast && efforts.count > 1 ? " · la última" : ""))
                            .font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        Text(e.effortText).font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(RunFormat.time(e.seconds)).metric(19, .semibold).foregroundStyle(Palette.textPrimary)
                        if place > 1 { Text("+\(RunFormat.time(e.seconds - best.seconds))").font(.footnote).foregroundStyle(Palette.textSecondary) }
                    }
                }
                Chevron()
            }
            .monospacedDigit()
            .padding(.horizontal, 10).padding(.vertical, 7)
            .frame(minHeight: 52)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.pressable)
    }

    @ViewBuilder
    private func number(_ place: Int) -> some View {
        Group {
            if place == 1 {
                Image(systemName: "trophy.fill").foregroundStyle(Palette.recoveryMedium).accessibilityLabel("1")
            } else {
                Text("\(place)").foregroundStyle(Palette.textSecondary)
            }
        }
        .font(.subheadline.weight(.semibold))
        .frame(minWidth: 24)
    }
}

/// El tramo: su perfil, lo que mide y lo que sube.
private struct StretchCard: View {
    let segment: Segment

    var body: some View {
        let profile = AltitudeProfile.samples(segment.points)
        let length = lengthParts(segment.lengthM)
        Card(spacing: 14) {
            if let first = profile.first, let last = profile.last, profile.count > 2 {
                VStack(spacing: 4) {
                    AltitudeProfile(samples: profile).frame(height: 76)
                    HStack {
                        Text("Sales a \(Int(first.altitude.rounded())) m")
                        Spacer(minLength: 8)
                        Text("Llegas a \(Int(last.altitude.rounded())) m")
                    }
                    .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
            }
            MeasureGrid {
                Stat(name: "longitud", value: length.value, unit: length.unit)
                Stat(name: "pendiente media", value: segment.gradePct.map { Format.signed($0, digits: 1) }, unit: "%")
                Stat(name: "desnivel positivo", value: "\(Int(segment.elevationGainM.rounded()))", unit: "m")
            }
        }
    }
}

/// La cifra y su unidad, por separado: «799» y «m», o «1,20» y «km».
private func lengthParts(_ meters: Double) -> (value: String, unit: String) {
    meters >= 1000 ? (Format.decimal(meters / 1000, digits: 2), "km") : ("\(Int(meters.rounded()))", "m")
}

/// La altitud a lo largo de un tramo. Si solo se ha elegido un trozo, el resto se queda en gris, como en el mapa.
private struct AltitudeProfile: View {
    struct Sample {
        /// Metros desde la salida.
        var distance: Double
        var altitude: Double
    }

    var samples: [Sample]
    var selection: ClosedRange<Double>? = nil

    static func samples(_ points: [GeoPoint]) -> [Sample] {
        var out: [Sample] = [], total = 0.0
        for (i, p) in points.enumerated() {
            if i > 0 { total += Geo.distance(points[i - 1].lat, points[i - 1].lon, p.lat, p.lon) }
            if let altitude = p.alt { out.append(Sample(distance: total, altitude: altitude)) }
        }
        return out
    }

    var body: some View {
        Canvas { context, size in
            guard let first = samples.first, let last = samples.last, last.distance > first.distance else { return }
            let low = samples.map(\.altitude).min() ?? 0, high = samples.map(\.altitude).max() ?? 0
            // Al menos 20 m de alto: en llano, un par de metros no parecen una montaña.
            let span = max(high - low, 20)
            func x(_ distance: Double) -> CGFloat { size.width * CGFloat((distance - first.distance) / (last.distance - first.distance)) }
            func y(_ altitude: Double) -> CGFloat { 3 + (size.height - 10) * CGFloat(1 - (altitude - low) / span) }
            var line = Path()
            for (i, s) in samples.enumerated() {
                let p = CGPoint(x: x(s.distance), y: y(s.altitude))
                if i == 0 { line.move(to: p) } else { line.addLine(to: p) }
            }
            var area = line
            area.addLine(to: CGPoint(x: size.width, y: size.height))
            area.addLine(to: CGPoint(x: 0, y: size.height))
            area.closeSubpath()
            func draw(_ color: Color, in context: GraphicsContext) {
                context.fill(area, with: .linearGradient(Gradient(colors: [color.opacity(0.35), color.opacity(0.06)]),
                                                         startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
                context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            }
            guard let selection else { return draw(Palette.strain, in: context) }
            draw(Palette.textSecondary.opacity(0.7), in: context)
            var chosen = context
            let from = x(selection.lowerBound), to = x(selection.upperBound)
            chosen.clip(to: Path(CGRect(x: from, y: 0, width: max(0, to - from), height: size.height)))
            draw(Palette.strain, in: chosen)
        }
        .accessibilityHidden(true)
    }
}

/// El tramo en el mapa, con su salida y su llegada.
private struct SegmentMap: View {
    let segment: Segment

    var body: some View {
        let line = segment.points.map { CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon) }
        Map(initialPosition: .automatic, interactionModes: [.zoom, .pan]) {
            MapPolyline(coordinates: line).stroke(Palette.strain, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            if let first = line.first { Annotation("Salida", coordinate: first) { RouteEnd(color: Palette.recoveryHigh) } }
            if let last = line.last { Annotation("Llegada", coordinate: last) { RouteEnd(color: Palette.recoveryLow) } }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        .accessibilityLabel("Mapa del tramo")
    }
}

/// Un extremo del tramo en el mapa: el nombre lo pone la anotación.
private struct RouteEnd: View {
    let color: Color

    var body: some View {
        Circle().fill(color).frame(width: 12, height: 12).padding(2.5).background(Palette.surface, in: Circle())
    }
}

// MARK: - En cada carrera

/// Los segmentos por los que pasa una carrera: tu tiempo, tu puesto y lo que te faltó para tu mejor marca.
struct RunSegmentsCard: View {
    let runID: String
    let route: [RoutePoint]

    @Environment(AppModel.self) private var model
    /// Las pasadas de esta carrera. Hasta que se leen, `nil`.
    @State private var efforts: [SegmentEffort]?
    /// Todas las de cada segmento, de la más rápida a la más lenta.
    @State private var all: [String: [SegmentEffort]] = [:]
    @State private var creating = false

    var body: some View {
        let runs = model.runs
        Card(spacing: 14) {
            SectionHeader(title: "Segmentos")
            if let efforts {
                ForEach(Array(efforts.enumerated()), id: \.element.id) { i, e in
                    if let seg = runs.segments.first(where: { $0.id == e.segmentID }) {
                        if i > 0 { RowDivider() }
                        NavigationLink {
                            SegmentDetailView(segmentID: seg.id)
                        } label: {
                            RunSegmentRow(segment: seg, effort: e, all: all[seg.id] ?? [e])
                        }
                        .buttonStyle(.pressable)
                    }
                }
                if efforts.isEmpty { empty(runs.segments.isEmpty) }
            }
            if route.count > 2 {
                RowDivider()
                Button { creating = true } label: { CardLinkLabel(title: "Crear un segmento con un tramo", symbol: "plus") }.buttonStyle(.pressable)
            }
        }
        .task(id: "\(runID)-\(model.dataVersion)-\(runs.segments.count)") {
            let mine = runs.efforts(runID: runID, model: model)
            all = Dictionary(Set(mine.map(\.segmentID)).map { ($0, runs.efforts(segmentID: $0, model: model)) }) { first, _ in first }
            efforts = mine
        }
        .sheet(isPresented: $creating) { SegmentCreatorView(route: route, runID: runID) }
    }

    private func empty(_ hasNone: Bool) -> some View {
        Text(hasNone ? "Marca tu cuesta o tu recta de siempre: verás tu tiempo y tu puesto cada vez que pases."
            : "Esta carrera no pasa por ninguno de tus segmentos.")
            .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}

private struct RunSegmentRow: View {
    let segment: Segment
    let effort: SegmentEffort
    /// De la más rápida a la más lenta.
    let all: [SegmentEffort]

    private var rank: Int { SegmentLibrary.rank(of: effort, in: all) }
    private var isRecord: Bool { rank == 1 && all.count > 1 }

    /// Lo que te faltó para tu mejor pasada o, si es esta, lo que le sacas a la siguiente.
    private var gap: (value: String, name: String) {
        let other = isRecord ? all.first { $0 != effort } : all.first
        let seconds = effort.seconds - (other?.seconds ?? effort.seconds)
        // Dos iguales son las dos la primera: sin signo.
        let sign = abs(seconds) < 0.5 ? "" : (seconds < 0 ? "−" : "+")
        return (sign + RunFormat.time(abs(seconds)), isRecord ? "frente a la 2.ª" : "sobre tu mejor")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Text(segment.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                if isRecord { PRBadge() }
                Spacer(minLength: 8)
                Chevron()
            }
            if all.count > 1 {
                MeasureGrid {
                    Stat(name: "tu tiempo", value: RunFormat.time(effort.seconds), size: 24)
                    Stat(name: "de \(all.count) pasadas", value: "\(rank).ª", size: 24)
                    Stat(name: gap.name, value: gap.value, size: 24)
                }
                VStack(spacing: 3) {
                    EffortStrip(seconds: all.map(\.seconds), current: effort.seconds)
                    HStack {
                        Text("\(RunFormat.time(all[0].seconds)), la mejor")
                        Spacer(minLength: 8)
                        Text("más lentas")
                    }
                    .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
            } else {
                Stat(name: "tu única pasada", value: RunFormat.time(effort.seconds), size: 24)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(segment.name)
        .accessibilityValue("\(RunFormat.time(effort.seconds)). \(spokenRank)")
    }

    private var spokenRank: String {
        guard all.count > 1, let best = all.first else { return "Tu única pasada" }
        return isRecord ? "Tu mejor pasada de \(all.count)" : "\(rank).ª de \(all.count) pasadas, \(effort.gapText(to: best))"
    }
}

/// Dónde cae esta pasada entre las tuyas: una rayita por cada una, la más rápida a la izquierda, y el punto en esta.
private struct EffortStrip: View {
    /// De la más rápida a la más lenta.
    var seconds: [Double]
    var current: Double

    var body: some View {
        Canvas { context, size in
            guard let best = seconds.first else { return }
            let span = slowest(seconds, best: best) - best, inset: CGFloat = 9, middle = size.height / 2
            func x(_ s: Double) -> CGFloat { inset + (size.width - inset * 2) * CGFloat(min(1, max(0, (s - best) / span))) }
            var marks = Path()
            for s in seconds.dropFirst() {
                marks.move(to: CGPoint(x: x(s), y: middle - 6))
                marks.addLine(to: CGPoint(x: x(s), y: middle + 6))
            }
            context.stroke(marks, with: .color(Palette.textSecondary.opacity(0.55)), lineWidth: 1.5)
            var first = Path()
            first.move(to: CGPoint(x: x(best), y: middle - 9))
            first.addLine(to: CGPoint(x: x(best), y: middle + 9))
            context.stroke(first, with: .color(Palette.textPrimary), lineWidth: 2)
            context.fill(Path(ellipseIn: CGRect(x: x(current) - 9, y: middle - 9, width: 18, height: 18)), with: .color(Palette.surface))
            context.fill(Path(ellipseIn: CGRect(x: x(current) - 6.5, y: middle - 6.5, width: 13, height: 13)), with: .color(Palette.strain))
        }
        .frame(height: 20)
        .accessibilityHidden(true)
    }
}

// MARK: - Crear un segmento

/// Elegir un tramo de una carrera: el mapa, dónde empieza, dónde acaba y su nombre.
struct SegmentCreatorView: View {
    let route: [RoutePoint]
    let runID: String
    private let track: RouteTrack
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var from = 0.0
    @State private var to: Double
    @State private var name = ""
    @State private var saving = false
    @State private var message: String?

    init(route: [RoutePoint], runID: String) {
        (self.route, self.runID) = (route, runID)
        let track = RouteTrack(route)
        self.track = track
        _to = State(initialValue: min(track.length, 1000))
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationStack {
            AppForm {
                Section { map.listRowInsets(EdgeInsets()) }
                Section {
                    stretch
                    edge("Empieza", $from, in: 0...max(1, track.length - 200))
                    edge("Acaba", $to, in: min(200, track.length)...max(200, track.length))
                } footer: {
                    Text("Al menos 200 m. Cuenta en el sentido en que lo corriste.")
                }
                Section {
                    TextField("Nombre (p. ej. La cuesta del parque)", text: $name)
                } footer: {
                    Text("Al guardarlo, la app busca tus pasadas en todas las carreras con GPS.")
                }
                if let message {
                    Section { Label(message, systemImage: "exclamationmark.triangle").font(.subheadline) }
                }
            }
            .navigationTitle("Nuevo segmento")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saving ? "Buscando…" : "Guardar") { Task { await save() } }
                        .disabled(saving || to - from < 200 || trimmedName.isEmpty)
                }
            }
            // Un extremo empuja al otro: siempre quedan 200 m.
            .onChange(of: from) { _, v in if to < v + 200 { to = min(track.length, v + 200) } }
            .onChange(of: to) { _, v in if from > v - 200 { from = max(0, v - 200) } }
        }
    }

    private var map: some View {
        let chosen = track.coordinates(from: from, to: to)
        return Map(initialPosition: .automatic, interactionModes: [.zoom, .pan]) {
            MapPolyline(coordinates: track.coordinates)
                .stroke(Palette.textSecondary.opacity(0.6), style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            MapPolyline(coordinates: chosen).stroke(Palette.strain, style: StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round))
            if let first = chosen.first { Annotation("Salida", coordinate: first) { RouteEnd(color: Palette.recoveryHigh) } }
            if let last = chosen.last { Annotation("Llegada", coordinate: last) { RouteEnd(color: Palette.recoveryLow) } }
        }
        .mapStyle(.standard(emphasis: .muted, pointsOfInterest: .excludingAll))
        .frame(height: 260)
        .accessibilityLabel("Mapa de la carrera con el tramo elegido")
    }

    /// Lo que mide el tramo y, si se sabe, qué trozo del perfil es.
    private var stretch: some View {
        let length = lengthParts(max(0, to - from))
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Longitud").font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
                Quantity(length.value, unit: length.unit, size: 40)
            }
            .accessibilityElement(children: .combine)
            if track.altitudes.count > 2 { AltitudeProfile(samples: track.altitudes, selection: from...max(from, to)).frame(height: 60) }
        }
        .padding(.vertical, 4)
    }

    private func edge(_ title: String, _ value: Binding<Double>, in range: ClosedRange<Double>) -> some View {
        let km = Format.decimal(value.wrappedValue / 1000, digits: 2)
        // De 10 en 10 metros, a mano: con `step`, el deslizador dibuja una marca por paso y serían cientos.
        let stepped = Binding<Double>(get: { value.wrappedValue },
                                      set: { value.wrappedValue = min(range.upperBound, max(range.lowerBound, ($0 / 10).rounded() * 10)) })
        return VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(title) en el km").font(.subheadline).foregroundStyle(Palette.textSecondary)
                Spacer(minLength: 8)
                Text(km).metric(20, .semibold).foregroundStyle(Palette.textPrimary)
            }
            .accessibilityHidden(true)
            Slider(value: stepped, in: range, label: { Text(title) }).tint(Palette.strain).accessibilityValue("kilómetro \(km)")
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        guard await model.runs.createSegment(name: trimmedName, route: route, fromM: from, toM: to, runID: runID, model: model) != nil else {
            message = "No se ha podido crear el segmento con ese tramo."
            return
        }
        Haptics.success()
        dismiss()
    }
}

/// La ruta de la carrera, sin los puntos malos, con los metros que llevabas en cada uno.
private struct RouteTrack {
    var coordinates: [CLLocationCoordinate2D] = []
    var distances: [Double] = []
    /// Para el perfil: unas doscientas bastan.
    var altitudes: [AltitudeProfile.Sample] = []

    var length: Double { distances.last ?? 0 }

    init(_ route: [RoutePoint]) {
        let points = route.filter { ($0.horizontalAccuracy ?? 0) <= 50 }
        var total = 0.0
        for (i, p) in points.enumerated() {
            if i > 0 { total += Geo.distance(points[i - 1].latitude, points[i - 1].longitude, p.latitude, p.longitude) }
            coordinates.append(CLLocationCoordinate2D(latitude: p.latitude, longitude: p.longitude))
            distances.append(total)
            if let altitude = p.altitude, i % max(1, points.count / 200) == 0 {
                altitudes.append(AltitudeProfile.Sample(distance: total, altitude: altitude))
            }
        }
    }

    func coordinates(from: Double, to: Double) -> [CLLocationCoordinate2D] {
        zip(coordinates, distances).filter { $0.1 >= from && $0.1 <= to }.map { $0.0 }
    }
}
