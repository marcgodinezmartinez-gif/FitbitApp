import SwiftUI
import MetricsKit

// Esferas: la pieza protagonista de las pantallas principales, como un reloj de instrumentos (doc. 11 §9.3). Cada marca es una parte igual
// de la escala; se encienden hasta el valor y una aguja lo señala.

/// Un tramo del bisel: una zona de recuperación, el objetivo o un día de la semana.
struct DialArc: Identifiable {
    enum Mark { case symbol(String), letter(String) }

    /// De 0 a 1, desde las doce.
    var range: ClosedRange<Double>
    var color: Color
    /// Apagado, se ve a media luz.
    var isOn = true
    /// En medio del tramo: la forma de la zona o la inicial del día.
    var mark: Mark? = nil

    var id: Double { range.lowerBound }

    /// Las tres zonas de la recuperación, con la de hoy encendida.
    static func recovery(_ zone: RecoveryZone?) -> [DialArc] {
        [(RecoveryZone.low, 0.0, 0.335), (.medium, 0.335, 0.665), (.high, 0.665, 1.0)].map { z, from, to in
            DialArc(range: from...to, color: Palette.recovery(z), isOn: z == zone, mark: .symbol(z.symbol))
        }
    }
}

extension Animation {
    /// La de las esferas, los medidores y las cifras que cuentan: van a la vez.
    static var ringFill: Animation { .spring(response: 0.9, dampingFraction: 0.86) }
}

/// Una esfera: el fondo, la escala de marcas, el bisel y lo que lleve en el centro. Ocupa un cuadrado.
struct Dial<Center: View>: View {
    /// De 0 a 1. Sin dato, las marcas se quedan apagadas.
    var progress: Double?
    var color: Color
    /// Cuántas marcas tiene y cada cuántas hay una larga.
    var ticks = 100
    var major = 10
    var bezel: [DialArc] = []
    var delay: Double = 0
    /// Recibe la unidad de medida de la esfera: un punto si midiera 330.
    @ViewBuilder var center: (CGFloat) -> Center

    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geo in
            let side = Swift.min(geo.size.width, geo.size.height)
            ZStack {
                DialPlate()
                DialScale(progress: shown, color: color, ticks: ticks, major: major)
                ForEach(bezel) { BezelArc(arc: $0, side: side) }
                center(side / 330)
            }
            .frame(width: side, height: side)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .onAppear { animate(to: progress ?? 0) }
        .onChange(of: progress) { _, new in animate(to: new ?? 0) }
    }

    private func animate(to value: Double) {
        let value = Swift.min(1, Swift.max(0, value))
        if reduceMotion { shown = value } else { withAnimation(.ringFill.delay(delay)) { shown = value } }
    }
}

/// El fondo de una esfera: metal cepillado, muy suave.
struct DialPlate: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dark = scheme == .dark
        let shine = dark ? Color.white : Color.black
        let strong = dark ? 0.045 : 0.022, weak = dark ? 0.006 : 0.0
        Circle()
            .fill(RadialGradient(colors: dark ? [Color(uiColor: UIColor(hex: 0x191C23)), Color(uiColor: UIColor(hex: 0x0B0D11))]
                                    : [Color(uiColor: UIColor(hex: 0xFFFFFF)), Color(uiColor: UIColor(hex: 0xF3F4F7))],
                                 center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: 190))
            .overlay {
                Circle().fill(AngularGradient(colors: (0..<9).map { shine.opacity($0 % 2 == 0 ? strong : weak) }, center: .center, angle: .degrees(20)))
            }
            .shadow(color: .black.opacity(dark ? 0 : 0.10), radius: 14, y: 5)
            .accessibilityHidden(true)
    }
}

/// La escala de marcas, dibujada de una vez para que la animación no cree vistas.
struct DialScale: View, Animatable {
    var progress: Double
    var color: Color
    var ticks: Int
    var major: Int
    /// Dónde acaban las marcas y cuánto miden, en partes del radio.
    var outer: CGFloat = 0.945
    var lit: CGFloat = 0.097
    var short: CGFloat = 0.042
    var long: CGFloat = 0.085
    var hasNeedle = true
    @Environment(\.colorScheme) private var scheme

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let radius = Swift.min(size.width, size.height) / 2, center = CGPoint(x: size.width / 2, y: size.height / 2)
            let top = radius * outer
            func add(_ fraction: Double, _ from: CGFloat, _ to: CGFloat, to path: inout Path) {
                let angle = fraction * 2 * Double.pi, x = CGFloat(sin(angle)), y = CGFloat(-cos(angle))
                path.move(to: CGPoint(x: center.x + x * from, y: center.y + y * from))
                path.addLine(to: CGPoint(x: center.x + x * to, y: center.y + y * to))
            }
            var on = Path(), off = Path(), marks = Path()
            for i in 0..<ticks {
                let fraction = Double(i) / Double(ticks)
                if fraction < progress - 0.0001 {
                    add(fraction, top - radius * lit, top, to: &on)
                } else if major > 0, i % major == 0 {
                    add(fraction, top - radius * long, top, to: &marks)
                } else {
                    add(fraction, top - radius * short, top, to: &off)
                }
            }
            // El grueso, para que el hueco entre marcas se vea igual en una esfera grande y en una pequeña.
            let step = 2 * CGFloat.pi * top / CGFloat(ticks)
            context.stroke(off, with: .color(Palette.textSecondary.opacity(0.42)), lineWidth: Swift.min(1.2, step * 0.3))
            context.stroke(marks, with: .color(Palette.textSecondary), lineWidth: Swift.min(1.6, step * 0.4))
            guard progress > 0.0001 else { return }
            var light = context
            if scheme == .dark { light.addFilter(.shadow(color: color.opacity(0.65), radius: radius * 0.026)) }
            light.stroke(on, with: .conicGradient(Gradient(stops: [.init(color: color.opacity(0.62), location: 0), .init(color: color, location: Swift.max(0.01, progress)),
                                                                  .init(color: color, location: 1)]),
                                                  center: center, angle: .degrees(-90)),
                         lineWidth: Swift.min(2.4, step * 0.46))
            if hasNeedle {
                var needle = Path()
                add(progress, top - radius * (lit + 0.042), top + radius * 0.006, to: &needle)
                context.stroke(needle, with: .color(Palette.textPrimary), style: StrokeStyle(lineWidth: Swift.max(2, radius * 0.016), lineCap: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Una luz que da vueltas por las marcas mientras se busca algo. Con «Reducir movimiento», no sale.
struct DialSweep: View {
    var color: Color
    var ticks = 100

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let tail = 0.24

    var body: some View {
        if !reduceMotion {
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                let head = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.6) / 2.6
                Canvas { context, size in
                    let radius = Swift.min(size.width, size.height) / 2, top = radius * 0.945
                    let center = CGPoint(x: size.width / 2, y: size.height / 2)
                    let width = Swift.min(2.4, 2 * CGFloat.pi * top / CGFloat(ticks) * 0.46)
                    for i in 0..<ticks {
                        let behind = (head - Double(i) / Double(ticks) + 1).truncatingRemainder(dividingBy: 1)
                        guard behind < Self.tail else { continue }
                        let angle = Double(i) / Double(ticks) * 2 * Double.pi, x = CGFloat(sin(angle)), y = CGFloat(-cos(angle))
                        var tick = Path()
                        tick.move(to: CGPoint(x: center.x + x * (top - radius * 0.097), y: center.y + y * (top - radius * 0.097)))
                        tick.addLine(to: CGPoint(x: center.x + x * top, y: center.y + y * top))
                        context.stroke(tick, with: .color(color.opacity(1 - behind / Self.tail)), lineWidth: width)
                    }
                }
            }
            .accessibilityHidden(true)
        }
    }
}

/// Un tramo del bisel, partido por su marca.
private struct BezelArc: View {
    let arc: DialArc
    let side: CGFloat

    var body: some View {
        let width = Swift.max(2, side * 0.0091)
        let from = arc.range.lowerBound + 0.0028, to = arc.range.upperBound - 0.0028, middle = (from + to) / 2
        // Un tramo muy corto no tiene sitio para la marca.
        let mark = to - from > 0.05 ? arc.mark : nil
        let gap = mark == nil ? 0 : 0.0125
        let angle = middle * 2 * Double.pi, radius = side / 2 - width / 2
        ZStack {
            piece(from, middle - gap, width)
            piece(middle + gap, to, width)
            Group {
                switch mark {
                case .symbol(let name)?: Image(systemName: name).font(.system(size: side * 0.034, weight: .bold)).foregroundStyle(arc.color)
                case .letter(let text)?:
                    Text(text).font(.system(size: side * 0.042, weight: .bold, design: .rounded)).foregroundStyle(arc.isOn ? Palette.textPrimary : Palette.textSecondary)
                case nil: EmptyView()
                }
            }
            .offset(x: radius * CGFloat(sin(angle)), y: -radius * CGFloat(cos(angle)))
        }
        .accessibilityHidden(true)
    }

    /// El apagado, además de a media luz, más fino: en el tema claro el color solo no bastaría.
    private func piece(_ from: Double, _ to: Double, _ width: CGFloat) -> some View {
        Circle().inset(by: width / 2).trim(from: CGFloat(from), to: CGFloat(Swift.max(from, to)))
            .stroke(arc.color.opacity(arc.isOn ? 1 : 0.5), lineWidth: arc.isOn ? width : width * 0.55)
            .rotationEffect(.degrees(-90))
    }
}

/// Una esfera pequeña dentro de otra, como los contadores de un cronógrafo.
struct SubDial: View {
    var name: String
    var value: String
    var note: String?
    var progress: Double?
    var color: Color
    var ticks = 60
    var target: ClosedRange<Double>? = nil
    /// Al tocarla se abre su pantalla: lo dice una flecha.
    var opens = false
    /// La unidad de medida de la esfera grande.
    var unit: CGFloat
    var delay: Double = 0.15

    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let side = 106 * unit
        ZStack {
            Circle().fill(scheme == .dark ? Color(uiColor: UIColor(hex: 0x090B0E)) : Palette.surface)
            Circle().strokeBorder(Palette.hairline.opacity(1.6), lineWidth: 1)
            if let target {
                Circle().inset(by: 2.2 * unit).trim(from: CGFloat(Swift.max(0, target.lowerBound)), to: CGFloat(Swift.min(1, target.upperBound)))
                    .stroke(color, lineWidth: 2.4 * unit).rotationEffect(.degrees(-90))
            }
            DialScale(progress: shown, color: color, ticks: ticks, major: 0, outer: 0.905, lit: 0.115, short: 0.115, hasNeedle: false)
            VStack(spacing: 0) {
                Text(name.uppercased()).font(.system(size: Swift.max(11, 12 * unit), weight: .semibold)).tracking(0.6)
                    .foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.75)
                Text(value).font(.system(size: 25 * unit, weight: .semibold, design: .rounded)).monospacedDigit()
                    .foregroundStyle(Palette.textPrimary).lineLimit(1).minimumScaleFactor(0.6)
                if let note {
                    HStack(spacing: 3 * unit) {
                        Text(note).font(.system(size: Swift.max(11, 13 * unit), weight: .medium)).monospacedDigit()
                        if opens { Image(systemName: "chevron.right").font(.system(size: 8 * unit, weight: .bold)) }
                    }
                    .foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.75)
                }
            }
            .frame(width: side * 0.72)
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .onAppear { animate(to: progress ?? 0) }
        .onChange(of: progress) { _, new in animate(to: new ?? 0) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue([value, note].compactMap { $0 }.joined(separator: ", "))
    }

    private func animate(to value: Double) {
        let value = Swift.min(1, Swift.max(0, value))
        if reduceMotion { shown = value } else { withAnimation(.ringFill.delay(delay)) { shown = value } }
    }
}

/// Lo que lleva una esfera en el centro: qué es, la cifra y una línea debajo.
struct DialCenter<Note: View>: View {
    var title: String
    var value: Double?
    var format: (Double) -> String = { "\(Int($0.rounded()))" }
    var suffix: String? = nil
    var unit: CGFloat
    var size: CGFloat = 92
    @ViewBuilder var note: Note

    /// «100» con su unidad no cabe al tamaño de «73»: se encoge un poco para no tocar las marcas.
    private var scale: CGFloat { suffix != nil && (value.map(format) ?? "").count > 2 ? 0.85 : 1 }

    /// La coma cuelga por debajo de las cifras: con ella, la línea siguiente se aparta un poco.
    private var descent: CGFloat { value.map(format)?.contains(",") == true ? 0.02 : 0.1 }

    var body: some View {
        VStack(spacing: 0) {
            Text(title.uppercased()).font(.system(size: Swift.max(11, 12 * unit), weight: .semibold)).tracking(1.1).foregroundStyle(Palette.textSecondary)
            Group {
                if let value { CountingNumber(value: value, format: format) } else { Text("—") }
            }
            .font(.system(size: size * scale * unit, weight: .semibold, design: .rounded)).monospacedDigit().tracking(-0.03 * size * unit)
            .foregroundStyle(value == nil ? Palette.textSecondary : Palette.textPrimary)
            .lineLimit(1)
            // La unidad cuelga a la derecha: la cifra se queda en el centro de la esfera.
            .overlay(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
                if let suffix, value != nil {
                    Text(suffix).font(.system(size: size * 0.32 * scale * unit, weight: .medium, design: .rounded)).tracking(0).foregroundStyle(Palette.textSecondary)
                        .fixedSize().padding(.leading, 4 * unit).frame(width: 0, alignment: .leading)
                }
            }
            .padding(.top, -size * 0.1 * unit).padding(.bottom, -size * descent * unit)
            note.font(.system(size: Swift.max(12, 15 * unit), weight: .semibold)).foregroundStyle(Palette.textSecondary)
        }
        .fixedSize()
    }
}

/// Un dato corto en una esquina de la esfera, como la complicación de un reloj.
struct DialNote {
    var value: String
    var caption: String
    var route: DetailRoute? = nil
}

/// La esfera de una pantalla, con hasta cuatro datos en las esquinas. Con letra grande, los datos pasan debajo.
struct DialStage<Content: View>: View {
    var color: Color
    var topLeading: DialNote? = nil
    var topTrailing: DialNote? = nil
    var bottomLeading: DialNote? = nil
    var bottomTrailing: DialNote? = nil
    /// Lo más que mide la esfera.
    var side: CGFloat = 380
    @ViewBuilder var dial: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    private var notes: [DialNote] { [topLeading, topTrailing, bottomLeading, bottomTrailing].compactMap { $0 } }

    var body: some View {
        VStack(spacing: 16) {
            if typeSize > .xLarge {
                dial.frame(maxWidth: side).frame(maxWidth: .infinity).glow(color, strength: 0.7)
                if !notes.isEmpty {
                    LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)], alignment: .leading, spacing: 14) {
                        ForEach(Array(notes.enumerated()), id: \.offset) { _, note in link(note, .leading) }
                    }
                }
            } else {
                dial.frame(maxWidth: side).padding(.horizontal, 20).padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .glow(color, strength: 0.7)
                    .overlay(alignment: .topLeading) { if let topLeading { link(topLeading, .leading) } }
                    .overlay(alignment: .topTrailing) { if let topTrailing { link(topTrailing, .trailing) } }
                    .overlay(alignment: .bottomLeading) { if let bottomLeading { link(bottomLeading, .leading) } }
                    .overlay(alignment: .bottomTrailing) { if let bottomTrailing { link(bottomTrailing, .trailing) } }
            }
        }
    }

    @ViewBuilder
    private func link(_ note: DialNote, _ side: HorizontalAlignment) -> some View {
        let text = VStack(alignment: side, spacing: 0) {
            Text(note.value).metric(19, .semibold).foregroundStyle(Palette.textPrimary).contentTransition(.numericText())
            Text(note.caption).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
        }
        .lineLimit(1)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        if let route = note.route {
            NavigationLink(value: route) { text }.buttonStyle(.plain)
        } else {
            text
        }
    }
}

/// Una cifra que cuenta hasta su valor al aparecer y cuando cambia, a la vez que se llena su esfera.
struct CountingNumber: View {
    var value: Double
    var delay: Double = 0
    var format: (Double) -> String = { "\(Int($0.rounded()))" }

    @State private var shown: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(format(value))
            .hidden()
            .modifier(CountingText(value: shown, format: format))
            .onAppear { animate(to: value) }
            .onChange(of: value) { _, new in animate(to: new) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(format(value))
    }

    private func animate(to new: Double) {
        if reduceMotion { shown = new } else { withAnimation(.ringFill.delay(delay)) { shown = new } }
    }
}

/// Dibuja en cada fotograma el valor por el que va. Ocupa siempre el hueco de la cifra final: lo de alrededor no baila.
private struct CountingText: ViewModifier, Animatable {
    var value: Double
    var format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    func body(content: Content) -> some View {
        content.overlay { Text(format(value)).fixedSize() }
    }
}
