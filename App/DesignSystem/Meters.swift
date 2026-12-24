import SwiftUI
import MetricsKit
import Insights

// Medidores: cada cifra, con su contexto (doc. 11 §9.3). Todos llevan al lado la cifra escrita, así que VoiceOver se los salta.

/// Dónde cae un valor frente a lo habitual en ti: la banda clara es tu rango y el punto, lo de hoy.
struct RangeMeter: View {
    var value: Double
    var band: ClosedRange<Double>
    /// Fuera de tu rango por el lado que importa.
    var isOut = false
    /// El color de la tarjeta en la que va: separa el punto de la banda.
    var surface: Color = Palette.surface

    private static let dot: CGFloat = 12

    /// La banda ocupa la mitad central del carril; un valor muy alejado se queda en el borde.
    private var position: CGFloat {
        let width = Swift.max(band.upperBound - band.lowerBound, 0.0001)
        return CGFloat(Swift.min(1, Swift.max(0, 0.25 + 0.5 * (value - band.lowerBound) / width)))
    }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track).frame(height: 6)
                Capsule().fill(Palette.band).frame(width: width / 2, height: 6).offset(x: width / 4)
                Circle().fill(isOut ? Palette.recoveryMedium : Palette.textPrimary)
                    .frame(width: Self.dot, height: Self.dot)
                    .background(Circle().fill(surface).padding(-3))
                    .offset(x: position * (width - Self.dot))
            }
            .frame(maxHeight: .infinity)
        }
        .frame(height: 18)
        .accessibilityHidden(true)
    }
}

/// Cuánto llevas de una meta y, si los hay, la banda a la que se apunta y dónde tocaría ir ya.
struct ProgressMeter: View {
    /// De 0 a 1.
    var progress: Double
    var color: Color
    var target: ClosedRange<Double>? = nil
    var expected: Double? = nil
    var height: CGFloat = 8

    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static func clamp(_ v: Double) -> CGFloat { CGFloat(Swift.min(1, Swift.max(0, v))) }

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.track)
                if let target {
                    let from = Self.clamp(target.lowerBound), to = Self.clamp(target.upperBound)
                    Capsule().fill(color.opacity(0.35))
                        .frame(width: Swift.max(height, (to - from) * width)).offset(x: from * width)
                }
                Capsule().fill(LinearGradient(colors: [color.opacity(0.7), color], startPoint: .leading, endPoint: .trailing))
                    .frame(width: Swift.max(height, Self.clamp(shown) * width))
                    // Vacío no se pinta ni la punta: parecería que hay algo.
                    .opacity(shown > 0 ? 1 : 0)
                if let expected {
                    Capsule().fill(Palette.textPrimary.opacity(0.7)).frame(width: 2, height: height + 8)
                        .offset(x: Self.clamp(expected) * (width - 2), y: 0)
                }
            }
            .frame(height: height)
        }
        .frame(height: height)
        .onAppear { animate(to: progress) }
        .onChange(of: progress) { _, new in animate(to: new) }
        .accessibilityHidden(true)
    }

    private func animate(to value: Double) {
        if reduceMotion { shown = value } else { withAnimation(.spring(response: 0.8, dampingFraction: 0.85)) { shown = value } }
    }
}

/// Barra repartida en tramos de color proporcionales, con las puntas redondeadas.
struct ShareBar: View {
    var values: [Double]
    var colors: [Color]
    var height: CGFloat = 12

    var body: some View {
        let total = values.reduce(0, +)
        let shown = values.indices.filter { values[$0] > 0 }
        GeometryReader { geo in
            let free = geo.size.width - CGFloat(Swift.max(0, shown.count - 1)) * 2
            HStack(spacing: 2) {
                ForEach(shown, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 3, style: .continuous).fill(colors[i % colors.count])
                        .frame(width: Swift.max(3, free * CGFloat(values[i] / Swift.max(total, 0.0001))))
                }
            }
        }
        .frame(height: height)
        .background(shown.isEmpty ? Palette.track : Color.clear)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

/// Un trozo de un total: punto de color, nombre, cifra y qué parte es. Es también la leyenda de una `ShareBar`.
struct ShareLegendItem: View {
    var name: String
    var value: String
    var share: String? = nil
    var color: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 5) {
                Circle().fill(color).frame(width: 8, height: 8)
                Text(name).font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            }
            Text(value).metric(17, .semibold).foregroundStyle(Palette.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
            if let share { Text(share).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// Minutos por zona de FC, de un vistazo: la barra repartida y, debajo, cada zona con sus minutos.
struct ZoneBar: View {
    /// Z0…Z5.
    var minutes: [Int]

    private var labelIndices: [Int] { Array(minutes.indices.dropFirst()) }

    private var accessibilityText: String {
        labelIndices.map { "zona \($0): \(minutes[$0]) minutos" }.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ShareBar(values: minutes.map(Double.init), colors: Palette.zones)
            HStack(alignment: .top, spacing: 6) {
                ForEach(labelIndices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 4) {
                            Circle().fill(Palette.zones[Swift.min(i, Palette.zones.count - 1)]).frame(width: 7, height: 7)
                            Text("Z\(i)").font(.caption).foregroundStyle(Palette.textSecondary)
                        }
                        Text("\(minutes[i])′").metric(16, .semibold).foregroundStyle(Palette.textPrimary).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
    }
}

/// Minutos por zona de FC, una fila por zona: el detalle de un día o de un entreno.
struct ZoneRows: View {
    /// Z0…Z5.
    var minutes: [Int]
    var zones: HRZones? = nil

    static let names = ["Reposo", "Muy suave", "Suave", "Media", "Fuerte", "Máxima"]

    var body: some View {
        let rows = Array(minutes.indices.dropFirst())
        let top = Swift.max(1, rows.map { minutes[$0] }.max() ?? 1)
        VStack(spacing: 12) {
            ForEach(rows.reversed(), id: \.self) { i in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Z\(i)").font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(Self.names[Swift.min(i, Self.names.count - 1)]).font(.subheadline).foregroundStyle(Palette.textSecondary)
                        if let range = range(i) { Text(range).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary) }
                        Spacer(minLength: 8)
                        Text(Format.duration(minutes: Double(minutes[i]))).metric(16, .semibold)
                    }
                    ProgressMeter(progress: Double(minutes[i]) / Double(top), color: Palette.zones[Swift.min(i, Palette.zones.count - 1)])
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// «142–158 lpm», si se saben los límites.
    private func range(_ i: Int) -> String? {
        guard let bounds = zones?.lowerBounds, i >= 1, i <= bounds.count else { return nil }
        let low = Int(bounds[i - 1].rounded())
        return i < bounds.count ? "\(low)–\(Int(bounds[i].rounded()) - 1) lpm" : "desde \(low) lpm"
    }
}

/// La escala de la esfera, en recto: marcas que se encienden hasta el valor.
struct TickMeter: View {
    /// De 0 a 1.
    var progress: Double
    var color: Color = Palette.textPrimary
    var count = 25
    var height: CGFloat = 10

    var body: some View {
        Canvas { context, size in
            let step = size.width / CGFloat(count), width = Swift.min(2.2, step * 0.5)
            var on = Path(), off = Path()
            for i in 0..<count {
                let x = step * (CGFloat(i) + 0.5)
                let isOn = (Double(i) + 0.5) / Double(count) <= progress
                let line = Path { p in
                    p.move(to: CGPoint(x: x, y: 0))
                    p.addLine(to: CGPoint(x: x, y: size.height))
                }
                if isOn { on.addPath(line) } else { off.addPath(line) }
            }
            context.stroke(off, with: .color(Palette.textSecondary.opacity(0.4)), lineWidth: Swift.min(1.2, width))
            context.stroke(on, with: .color(color), lineWidth: width)
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

/// Las últimas noches de una constante sobre la banda de tu rango, con la última marcada. A la derecha, los límites del rango.
struct BandSparkline: View {
    var values: [Double?]
    var band: ClosedRange<Double>? = nil
    var isOut = false
    var digits = 0
    /// El fondo en el que va: separa el punto de la línea.
    var surface: Color = Palette.surface

    var body: some View {
        Canvas { context, size in
            let known = values.compactMap { $0 }
            guard !known.isEmpty else { return }
            let all = known + (band.map { [$0.lowerBound, $0.upperBound] } ?? [])
            let low = all.min() ?? 0, high = all.max() ?? 1, span = Swift.max(high - low, 0.0001)
            let width = size.width - (band == nil ? 0 : 38), inset: CGFloat = 6
            func y(_ v: Double) -> CGFloat { inset + (size.height - inset * 2) * CGFloat(1 - (v - low) / span) }
            func x(_ i: Int) -> CGFloat { inset + (width - inset * 2) * CGFloat(i) / CGFloat(Swift.max(values.count - 1, 1)) }
            if let band {
                let top = y(band.upperBound), bottom = y(band.lowerBound)
                context.fill(Path(CGRect(x: 0, y: top, width: width, height: bottom - top)), with: .color(Palette.track.opacity(0.7)))
                for (edge, value) in [(top, band.upperBound), (bottom, band.lowerBound)] {
                    context.fill(Path(CGRect(x: 0, y: edge - 0.5, width: width, height: 1)), with: .color(Palette.band))
                    context.draw(Text(Format.decimal(value, digits: digits)).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary),
                                 at: CGPoint(x: width + 6, y: edge), anchor: .leading)
                }
            }
            var line = Path(), last: CGPoint?
            for (i, value) in values.enumerated() {
                guard let value else { continue }
                let p = CGPoint(x: x(i), y: y(value))
                if last == nil { line.move(to: p) } else { line.addLine(to: p) }
                last = p
            }
            context.stroke(line, with: .color(Palette.textSecondary), style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
            if let last {
                context.fill(Path(ellipseIn: CGRect(x: last.x - 6.5, y: last.y - 6.5, width: 13, height: 13)), with: .color(surface))
                context.fill(Path(ellipseIn: CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)), with: .color(isOut ? Palette.recoveryMedium : Palette.textPrimary))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Una medida con su contexto: nombre, cifra, un dibujo pequeño y una línea. Para ponerlas en rejilla dentro de una tarjeta.
struct Measure<Visual: View>: View {
    var name: String
    var value: String?
    var unit: String? = nil
    var note: String? = nil
    var size: CGFloat = 24
    @ViewBuilder var visual: Visual

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(name).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            Quantity(value, unit: unit, size: size, weight: .semibold)
            visual
            if let note { Text(note).font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .accessibilityElement(children: .combine)
    }
}

extension Measure where Visual == EmptyView {
    init(name: String, value: String?, unit: String? = nil, note: String? = nil, size: CGFloat = 24) {
        self.init(name: name, value: value, unit: unit, note: note, size: size) { EmptyView() }
    }
}

/// Rejilla de medidas; con letra muy grande, una por fila.
struct MeasureGrid<Content: View>: View {
    var columns = 3
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14, alignment: .topLeading), count: typeSize.isAccessibilitySize ? 1 : columns),
                  alignment: .leading, spacing: 18) { content }
    }
}

/// Una escala con su valor marcado; si se dan, la banda del margen y una marca con la que compararlo.
struct ScaleMeter: View {
    var value: Double
    var domain: ClosedRange<Double>
    var band: ClosedRange<Double>? = nil
    var mark: (value: Double, label: String)? = nil
    var color: Color = Palette.textPrimary
    var surface: Color = Palette.surface

    private func share(_ v: Double) -> CGFloat {
        CGFloat(Swift.min(1, Swift.max(0, (v - domain.lowerBound) / Swift.max(domain.upperBound - domain.lowerBound, 0.0001))))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track).frame(height: 8)
                    if let band {
                        Capsule().fill(color.opacity(0.35)).frame(width: Swift.max(8, (share(band.upperBound) - share(band.lowerBound)) * width), height: 8)
                            .offset(x: share(band.lowerBound) * width)
                    }
                    if let mark {
                        Capsule().fill(Palette.textSecondary).frame(width: 2, height: 20).offset(x: share(mark.value) * (width - 2))
                    }
                    Circle().fill(color).frame(width: 16, height: 16).background(Circle().fill(surface).padding(-3)).offset(x: share(value) * (width - 16))
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 22)
            if let mark {
                GeometryReader { geo in
                    // La etiqueta, debajo de su marca y sin salirse por los lados.
                    Text(mark.label).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize()
                        .alignmentGuide(.leading) { d in -Swift.min(Swift.max(0, share(mark.value) * geo.size.width - d.width / 2), Swift.max(0, geo.size.width - d.width)) }
                        .frame(width: geo.size.width, alignment: .leading)
                }
                .frame(height: 16)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Lo que suma o resta algo, desde el centro: a la izquierda, a favor; a la derecha, en contra.
struct DivergingBar: View {
    /// De −1 a 1.
    var share: Double
    var color: Color

    var body: some View {
        GeometryReader { geo in
            let half = geo.size.width / 2, width = Swift.max(3, half * CGFloat(Swift.min(1, abs(share))))
            Capsule().fill(Palette.track).frame(height: 6).frame(maxHeight: .infinity)
            Capsule().fill(color).frame(width: width, height: 6).offset(x: share < 0 ? half - width : half).frame(maxHeight: .infinity)
            Rectangle().fill(Palette.textSecondary).frame(width: 1.5, height: 14).offset(x: half - 0.75).frame(maxHeight: .infinity)
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}
