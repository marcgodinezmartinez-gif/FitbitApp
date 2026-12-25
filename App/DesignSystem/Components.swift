import SwiftUI
import MetricsKit
import Insights

// Piezas comunes de las pantallas (doc. 11 §9.3).

/// Medidas que se repiten.
enum Metrics {
    static let page: CGFloat = 16
    static let card: CGFloat = 18
    static let cardRadius: CGFloat = 26
    static let nestedRadius: CGFloat = 16
    /// Entre las tarjetas de un mismo bloque.
    static let gap: CGFloat = 12
    /// Antes del título de un bloque.
    static let section: CGFloat = 30
}

// MARK: - Tarjetas

/// El fondo de una tarjeta: sólido (se lee mejor que un material), con un filo de luz y, si se pide, la luz de un color por arriba.
struct CardBackground: View {
    var tint: Color? = nil
    var radius: CGFloat = Metrics.cardRadius
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(Palette.surface)
            if let tint {
                shape.fill(LinearGradient(colors: [tint.opacity(scheme == .dark ? 0.24 : 0.13), tint.opacity(scheme == .dark ? 0.04 : 0.02)],
                                          startPoint: .topLeading, endPoint: .bottomTrailing))
            }
            shape.strokeBorder(Palette.hairline, lineWidth: 1)
        }
    }
}

struct Card<Content: View>: View {
    var padding: CGFloat = Metrics.card
    var spacing: CGFloat = 12
    var tint: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content }
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(CardBackground(tint: tint))
            .contentShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }
}

/// Título de un bloque de la pantalla, fuera de las tarjetas.
struct SectionTitle<Accessory: View>: View {
    var title: String
    @ViewBuilder var accessory: Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory.font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
        .padding(.horizontal, 4)
        .padding(.top, Metrics.section - Metrics.gap)
    }
}

extension SectionTitle where Accessory == EmptyView {
    init(_ title: String) { self.init(title: title) { EmptyView() } }
}

extension SectionTitle where Accessory == Text {
    init(_ title: String, detail: String) { self.init(title: title) { Text(detail) } }
}

/// Cabecera de una tarjeta: título, con su icono si lo lleva, y un dato corto a la derecha.
struct SectionHeader: View {
    var title: String
    var trailing: String? = nil
    var symbol: String? = nil
    var tint: Color = Palette.textSecondary
    /// La tarjeta entera se abre al tocarla.
    var opens = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // Con la letra muy grande, lo de la derecha pasa debajo: al lado, el título se partiría por la mitad de una palabra.
        let isTall = typeSize.isAccessibilitySize
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if let symbol { Image(systemName: symbol).font(.subheadline.weight(.semibold)).foregroundStyle(tint).accessibilityHidden(true) }
                Text(title).font(.headline).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if let trailing, !isTall { detail(trailing).multilineTextAlignment(.trailing) }
                if opens { Chevron() }
            }
            if let trailing, isTall { detail(trailing) }
        }
    }

    private func detail(_ text: String) -> some View {
        Text(text).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
    }
}

/// La flecha de «esto se abre».
struct Chevron: View {
    var body: some View {
        Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary.opacity(0.8))
            .accessibilityHidden(true)
    }
}

/// Última fila de una tarjeta: abre más detalle. Va dentro de un botón o de un enlace.
struct CardLinkLabel: View {
    var title: String
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let symbol { Image(systemName: symbol).accessibilityHidden(true) }
            Text(title)
            Spacer(minLength: 8)
            Chevron()
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(Palette.textPrimary)
        // Se toca en 44 puntos aunque ocupe menos.
        .frame(minHeight: 44)
        .contentShape(Rectangle())
        .padding(.vertical, -8)
    }
}

/// Separador fino entre las filas de una tarjeta.
struct RowDivider: View {
    var body: some View { Rectangle().fill(Palette.separator).frame(height: 1).accessibilityHidden(true) }
}

// MARK: - Cifras y filas

/// Cifras protagonistas: SF Pro Rounded, tabulares y que crecen con la letra del sistema.
struct MetricFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight

    init(size: CGFloat, weight: Font.Weight) {
        _size = ScaledMetric(wrappedValue: size, relativeTo: size >= 40 ? .largeTitle : (size >= 24 ? .title2 : .body))
        self.weight = weight
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: .rounded)).monospacedDigit()
    }
}

extension View {
    func metric(_ size: CGFloat, _ weight: Font.Weight = .bold) -> some View { modifier(MetricFont(size: size, weight: weight)) }
}

/// Una cifra con su unidad en pequeño: «52 lpm». Con minutos, «7 h 15 min».
struct Quantity: View {
    var parts: [(value: String, unit: String?)]
    var size: CGFloat = 28
    var weight: Font.Weight = .bold
    var color: Color = Palette.textPrimary

    init(_ value: String?, unit: String? = nil, size: CGFloat = 28, weight: Font.Weight = .bold, color: Color = Palette.textPrimary) {
        parts = [(value ?? "—", value == nil ? nil : unit)]
        (self.size, self.weight, self.color) = (size, weight, value == nil ? Palette.textSecondary : color)
    }

    init(minutes: Double?, size: CGFloat = 28, weight: Font.Weight = .bold, color: Color = Palette.textPrimary) {
        if let minutes {
            let total = Int(minutes.rounded())
            let hours = total / 60, rest = total % 60
            if hours == 0 {
                parts = [("\(rest)", "min")]
            } else {
                parts = rest == 0 ? [("\(hours)", "h")] : [("\(hours)", "h"), ("\(rest)", "min")]
            }
        } else {
            parts = [("—", nil)]
        }
        (self.size, self.weight, self.color) = (size, weight, minutes == nil ? Palette.textSecondary : color)
    }

    /// Corta, para donde hay poco sitio: «7 h 15».
    init(shortMinutes minutes: Double, size: CGFloat = 28, weight: Font.Weight = .bold, color: Color = Palette.textPrimary) {
        self.init(minutes: minutes, size: size, weight: weight, color: color)
        if parts.count == 2 { parts[1].unit = nil }
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: size * 0.1) {
            ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                HStack(alignment: .firstTextBaseline, spacing: size * 0.08) {
                    Text(part.value).metric(size, weight).contentTransition(.numericText())
                    if let unit = part.unit { Text(unit).metric(Swift.max(12, size * 0.5), .semibold).foregroundStyle(color.opacity(0.75)) }
                }
            }
        }
        .foregroundStyle(color)
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .accessibilityElement(children: .combine)
    }
}

/// Cifra grande con su unidad y una línea de contexto.
struct BigNumber: View {
    var value: String
    var unit: String? = nil
    var caption: String? = nil
    var color: Color = Palette.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Quantity(value == "—" ? nil : value, unit: unit, size: 42, color: color)
            if let caption { Text(caption).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Una cifra con su nombre debajo, para ponerlas en fila.
struct Stat: View {
    var name: String
    var value: String?
    var unit: String? = nil
    var size: CGFloat = 22
    var color: Color = Palette.textPrimary

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Quantity(value, unit: unit, size: size, weight: .semibold, color: color)
            Text(name).font(.caption).foregroundStyle(Palette.textSecondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

extension Stat {
    /// Un rato: «45 min», «7 h 30 min» y, a partir de diez horas, solo las horas.
    init(name: String, time seconds: Double, size: CGFloat = 22) {
        let minutes = Int((seconds / 60).rounded()), hours = Format.space + "h" + Format.space
        if minutes < 60 {
            self.init(name: name, value: "\(minutes)", unit: "min", size: size)
        } else if minutes < 600 {
            self.init(name: name, value: "\(minutes / 60)\(hours)\(minutes % 60)", unit: "min", size: size)
        } else {
            self.init(name: name, value: Format.thousands(seconds / 3600), unit: "h", size: size)
        }
    }
}

/// En fila y, con la letra muy grande, en columna.
struct AdaptiveRow<Content: View>: View {
    var alignment: VerticalAlignment = .firstTextBaseline
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout { content }
    }
}

/// Fila «nombre — valor».
struct DataRow: View {
    var name: String
    var value: String?
    var note: String? = nil
    var valueColor: Color = Palette.textPrimary

    var body: some View {
        AdaptiveRow {
            Text(name).foregroundStyle(Palette.textSecondary)
            Spacer(minLength: 8)
            if let note { Text(note).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary) }
            Text(value ?? "—").fontWeight(.medium).monospacedDigit().multilineTextAlignment(.trailing)
                .foregroundStyle(value == nil ? Palette.textSecondary : valueColor)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
}

/// Una constante de la noche: nombre, dónde cae frente a tu rango y cifra.
struct VitalMeterRow: View {
    var name: String
    var value: Double?
    var unit: String
    var digits = 0
    /// Tu rango y si te has salido por el lado que importa (hacen falta dos semanas de noches).
    var status: VitalStatus? = nil
    var surface: Color = Palette.surface
    @Environment(\.dynamicTypeSize) private var typeSize

    private var isOut: Bool { status?.outOfRange == true }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 4) {
                    title
                    number
                    meter
                }
            } else {
                HStack(spacing: 12) {
                    title.frame(width: 112, alignment: .leading)
                    meter.frame(maxWidth: .infinity)
                    number.frame(width: 84, alignment: .trailing)
                }
                .frame(minHeight: 34)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(spoken)
    }

    private var title: some View {
        Text(name).font(.subheadline).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
    }

    @ViewBuilder
    private var meter: some View {
        if let value, let status, status.rangeHigh > status.rangeLow {
            RangeMeter(value: value, band: status.rangeLow...status.rangeHigh, isOut: isOut, surface: surface)
        } else {
            Capsule().fill(Palette.track.opacity(0.6)).frame(height: 6)
        }
    }

    private var number: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            // Fuera del rango no se dice solo con el color.
            if isOut { Image(systemName: "exclamationmark").font(.caption.weight(.heavy)).foregroundStyle(Palette.recoveryMedium) }
            Quantity(value.map { Format.decimal($0, digits: digits) }, unit: unit, size: 18, weight: .semibold,
                     color: isOut ? Palette.recoveryMedium : Palette.textPrimary)
        }
    }

    private var spoken: String {
        guard let value else { return "sin dato" }
        let text = "\(Format.decimal(value, digits: digits)) \(unit)"
        guard let status else { return text }
        return text + ", " + status.placeText.lowercased() + " habitual"
            + ", de \(Format.decimal(status.rangeLow, digits: digits)) a \(Format.decimal(status.rangeHigh, digits: digits))"
    }
}

extension VitalStatus {
    /// Dónde cae, con palabras. Si además es para mirarlo lo dice `outOfRange`: una VFC más alta que nunca no es un aviso.
    var placeText: String {
        switch place {
        case .inside: return "En tu rango"
        case .above: return "Por encima de tu rango"
        case .below: return "Por debajo de tu rango"
        }
    }
}

// MARK: - Etiquetas

/// Etiqueta corta con color: zona, estado, aviso.
struct Pill: View {
    var text: String
    var symbol: String? = nil
    var color: Color = Palette.textSecondary

    var body: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 9, weight: .bold)).accessibilityHidden(true) }
            Text(text)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(color.opacity(0.14), in: Capsule())
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// La zona de la recuperación, con su color, su forma y su nombre.
struct ZonePill: View {
    var zone: RecoveryZone

    var body: some View { Pill(text: zone.label, symbol: zone.symbol, color: Palette.recovery(zone)) }
}

struct ConfidenceBadge: View {
    var confidence: Confidence

    var body: some View {
        if confidence != .high {
            Pill(text: confidence == .low ? "Datos parciales" : "Confianza media", symbol: "exclamationmark.circle", color: Palette.recoveryMedium)
        }
    }
}

struct SourceBadges: View {
    var sources: [DataSourceKind]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(sources, id: \.self) { s in
                Image(systemName: s.symbol).font(.caption).foregroundStyle(Palette.textSecondary)
                    .accessibilityLabel(s.label)
            }
        }
    }
}

struct ToneBadge: View {
    var tone: DayAnalysis.Tone

    var body: some View {
        let (symbol, color): (String, Color) = {
            switch tone {
            case .positivo: return ("checkmark", Palette.recoveryHigh)
            case .aVigilar: return ("exclamationmark", Palette.recoveryMedium)
            case .neutro: return ("minus", Palette.textSecondary)
            }
        }()
        IconBadge(symbol: symbol, color: color, size: 26)
            .accessibilityLabel(tone == .positivo ? "positivo" : (tone == .aVigilar ? "a vigilar" : "neutro"))
    }
}

/// Icono en un círculo de su color, suave.
struct IconBadge: View {
    var symbol: String
    var color: Color = Palette.textPrimary
    @ScaledMetric var size: CGFloat = 40

    init(symbol: String, color: Color = Palette.textPrimary, size: CGFloat = 40) {
        (self.symbol, self.color) = (symbol, color)
        _size = ScaledMetric(wrappedValue: size, relativeTo: .body)
    }

    var body: some View {
        Image(systemName: symbol).font(.system(size: size * 0.42, weight: .semibold)).foregroundStyle(color)
            .frame(width: size, height: size)
            .background(color.opacity(0.15), in: Circle())
    }
}

// MARK: - Avisos y estados

/// Un aviso o una propuesta: icono, qué pasa en una línea y, si hace falta, un detalle y sus botones.
struct Callout<Actions: View>: View {
    var symbol: String
    var title: String
    var message: String? = nil
    var tint: Color = Palette.textPrimary
    /// Se está haciendo algo: el icono gira.
    var isWorking = false
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                if isWorking { ProgressView().frame(width: 36, height: 36) } else { IconBadge(symbol: symbol, color: tint, size: 36) }
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                if let message {
                    Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                actions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(Metrics.card)
        .background(CardBackground())
    }
}

extension Callout where Actions == EmptyView {
    init(symbol: String, title: String, message: String? = nil, tint: Color = Palette.textPrimary) {
        self.init(symbol: symbol, title: title, message: message, tint: tint) { EmptyView() }
    }
}

struct InsightCard: View {
    var text: String
    var symbol = "sparkle"
    var tint: Color = Palette.textPrimary

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: symbol, color: tint, size: 36).accessibilityHidden(true)
            Text(text).font(.body).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .padding(Metrics.card)
        .background(CardBackground())
        .accessibilityElement(children: .combine)
    }
}

/// Estado especial (calibrando, sin datos, reconectar…, doc. 11 §7).
struct StateCard: View {
    var symbol: String
    var title: String
    var message: String
    var tint: Color = Palette.textPrimary
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil

    var body: some View {
        Callout(symbol: symbol, title: title, message: message, tint: tint) {
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.primary).padding(.top, 10)
            }
        }
    }
}

/// Mientras se cargan los datos: el hueco de lo que va a salir, con un brillo que pasa.
struct Skeleton: View {
    var height: CGFloat
    var radius: CGFloat = Metrics.cardRadius
    @State private var bright = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Palette.surface)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .opacity(bright ? 1 : 0.5)
            .onAppear {
                guard !reduceMotion else { return bright = true }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { bright = true }
            }
            .accessibilityHidden(true)
    }
}

// MARK: - Botones

/// El botón principal de una pantalla: el de iOS, en el color neutro de la app, con un texto que se lee encima en los dos temas.
struct PrimaryButtonStyle: PrimitiveButtonStyle {
    var glass = false

    @ViewBuilder
    func makeBody(configuration: Configuration) -> some View {
        let button = Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.font(.headline).modifier(OnColorLabel())
        }
        if glass { button.buttonStyle(.glassProminent) } else { button.buttonStyle(.borderedProminent) }
    }
}

/// Desactivado, el botón es gris y su texto lo pone iOS.
struct OnColorLabel: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        if isEnabled { content.foregroundStyle(Palette.onColor) } else { content }
    }
}

extension PrimitiveButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
    static var primaryGlass: PrimaryButtonStyle { PrimaryButtonStyle(glass: true) }
}

/// Una tarjeta o una fila que se abre: se encoge un poco al tocarla.
struct PressableStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.85 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(.snappy(duration: 0.18), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == PressableStyle {
    static var pressable: PressableStyle { PressableStyle() }
}

/// Fila de opciones de las que se elige una (el tema de una gráfica, un periodo largo…).
struct ChipRow<Item: Hashable>: View {
    var items: [Item]
    @Binding var selection: Item
    var label: (Item) -> String
    var symbol: ((Item) -> String?)? = nil

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(items, id: \.self) { item in
                        let isOn = item == selection
                        Button {
                            withAnimation(.snappy) { selection = item }
                            Haptics.selection()
                        } label: {
                            HStack(spacing: 6) {
                                if let name = symbol?(item) { Image(systemName: name).font(.footnote) }
                                Text(label(item))
                            }
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(isOn ? Palette.onColor : Palette.textPrimary)
                            .padding(.horizontal, 14).padding(.vertical, 9)
                            .background(isOn ? Palette.accent : Palette.surface, in: Capsule())
                            .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: isOn ? 0 : 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isOn ? .isSelected : [])
                        .id(item)
                    }
                }
                .padding(.horizontal, Metrics.page)
            }
            // Las opciones llegan hasta los bordes de la pantalla: se ve que hay más.
            .padding(.horizontal, -Metrics.page)
            .onAppear { proxy.scrollTo(selection, anchor: .center) }
        }
    }
}

// MARK: - Formularios

/// Un formulario de ajustes o un editor, con los mismos fondos que las tarjetas.
struct AppForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            Group { content }.listRowBackground(Palette.surface)
        }
        .scrollContentBackground(.hidden)
        .screenBackground()
    }
}

/// Una fila que abre un ajuste: icono, nombre y, a la derecha, cómo está. La flecha la pone el enlace.
struct SettingRow: View {
    var title: String
    var symbol: String
    var value: String? = nil
    var tint: Color = Palette.textPrimary

    var body: some View {
        HStack(spacing: 12) {
            IconBadge(symbol: symbol, color: tint, size: 32).accessibilityHidden(true)
            Text(title).foregroundStyle(Palette.textPrimary)
            Spacer(minLength: 8)
            if let value { Text(value).font(.subheadline).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.trailing) }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Fondo

/// La luz de color detrás de la cabecera de una pantalla. Solo degradados: los desenfoques gastan batería.
struct Glow: View {
    var color: Color
    var strength: Double = 1
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let top = (scheme == .dark ? 0.34 : 0.20) * strength
        EllipticalGradient(stops: [.init(color: color.opacity(top), location: 0), .init(color: color.opacity(top * 0.36), location: 0.45),
                                   .init(color: color.opacity(0), location: 1)],
                           center: .center, startRadiusFraction: 0, endRadiusFraction: 0.5)
            .animation(.easeInOut(duration: 0.5), value: color)
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

extension View {
    /// Fondo base de las pantallas.
    func screenBackground() -> some View {
        background(Palette.bg.ignoresSafeArea())
    }

    /// La cabecera de una pantalla, con la luz de su color detrás. La luz sube por debajo de la barra y se desplaza con el contenido.
    func glow(_ color: Color, strength: Double = 1) -> some View {
        background(alignment: .center) {
            Glow(color: color, strength: strength).padding(.horizontal, -140).padding(.vertical, -190)
        }
    }

    /// El color de los interruptores: los demás controles van en el neutro de la app, que en un interruptor no se vería.
    func switchTint() -> some View { tint(Palette.switchOn) }
}

/// Markdown en línea (negritas, listas simples) de las respuestas del Coach.
func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
}
