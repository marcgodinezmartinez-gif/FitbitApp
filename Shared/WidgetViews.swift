import SwiftUI
import UIKit
import WidgetKit
import MetricsKit

// El dibujo de los widgets y de la actividad en directo (doc. 11 §10), con el lenguaje de las esferas de la app. Está en `Shared/` para que la app
// pueda enseñarlo en las capturas (`WidgetGallery`). Los widgets solo llevan MetricsKit: aquí no llegan ni el sistema de diseño ni `Format`.
// Un widget no crece con la letra del sistema: todo se mide en partes de su altura y nada baja de 11 puntos.

// MARK: - Colores

/// Los mismos que `Palette` (App/DesignSystem/Theme.swift): si cambia uno allí, cambia aquí.
enum WidgetPalette {
    static let recoveryHigh = color(light: 0x157F3B, dark: 0x3DDC84)
    static let recoveryMedium = color(light: 0x8A6A00, dark: 0xFFD23F)
    static let recoveryLow = color(light: 0xB3261E, dark: 0xFF5C5C)
    static let sleep = color(light: 0x7435D9, dark: 0xA57AFE)
    static let strain = color(light: 0x005DA0, dark: 0x4BB6F2)
    static let surface = color(light: 0xFFFFFF, dark: 0x14161B)
    static let textPrimary = color(light: 0x0B0D10, dark: 0xF5F6F8)
    static let textSecondary = color(light: 0x5B616B, dark: 0x9BA1AC)
    /// La placa de la esfera, de arriba abajo.
    static let plateTop = color(light: 0xFFFFFF, dark: 0x191C23)
    static let plateBottom = color(light: 0xF1F2F5, dark: 0x0B0D11)

    /// La actividad en directo y la Dynamic Island son oscuras con los dos temas.
    static let activityBackground = Color(uiColor: rgb(0x0B0D11))
    static let activityText = Color(uiColor: rgb(0xF5F6F8))
    static let activityTint = Color(uiColor: rgb(0x4BB6F2))

    private static func color(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }

    private static func rgb(_ hex: UInt32) -> UIColor {
        UIColor(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Con qué se pinta según dónde esté el widget. En la pantalla de inicio, con los colores de la app. Teñido o transparente, iOS lo pone todo
/// blanco y solo respeta la transparencia. En la de bloqueo lo que cuenta es el brillo: lo secundario va en gris.
struct WidgetInk {
    var mode: WidgetRenderingMode

    var isFlat: Bool { mode != .fullColor }
    var text: Color { isFlat ? .white : WidgetPalette.textPrimary }
    var secondary: Color { isFlat ? shade(0.68) : WidgetPalette.textSecondary }
    /// Las marcas apagadas de una escala.
    var off: Color { isFlat ? shade(0.36) : WidgetPalette.textSecondary.opacity(0.42) }

    func color(_ color: Color) -> Color { isFlat ? .white : color }

    private func shade(_ level: Double) -> Color { mode == .vibrant ? Color(white: level) : Color.white.opacity(level) }
}

extension RecoveryZone {
    /// La zona va siempre con color, forma y nombre.
    var widgetColor: Color {
        switch self {
        case .high: return WidgetPalette.recoveryHigh
        case .medium: return WidgetPalette.recoveryMedium
        case .low: return WidgetPalette.recoveryLow
        }
    }

    var widgetSymbol: String {
        switch self {
        case .high: return "circle.fill"
        case .medium: return "diamond.fill"
        case .low: return "triangle.fill"
        }
    }

    /// Su tramo del bisel, en partes de la vuelta.
    var widgetArc: ClosedRange<Double> {
        switch self {
        case .low: return 0...0.335
        case .medium: return 0.335...0.665
        case .high: return 0.665...1
        }
    }
}

// MARK: - Lo que se cuenta

enum WidgetFormat {
    /// «8,4».
    static func decimal(_ value: Double) -> String { String(format: "%.1f", value).replacingOccurrences(of: ".", with: ",") }

    /// «12–15».
    static func target(_ range: ClosedRange<Double>) -> String {
        "\(String(format: "%.0f", range.lowerBound))–\(String(format: "%.0f", range.upperBound))"
    }

    /// El objetivo de carga, si están sus dos límites y en orden.
    static func range(_ low: Double?, _ high: Double?) -> ClosedRange<Double>? {
        guard let low, let high, low <= high else { return nil }
        return low...high
    }

    /// Un dato como se lee en voz alta: «72 %» o «sin dato».
    static func spoken(_ value: String?, unit: String?) -> String {
        guard let value else { return "sin dato" }
        guard let unit else { return value }
        return "\(value) \(unit)"
    }

    /// La recuperación en voz alta, con su zona: «72 %, alta».
    static func spoken(recovery: Int?, zone: RecoveryZone?) -> String {
        guard let recovery else { return "sin dato" }
        guard let zone else { return "\(recovery) %" }
        return "\(recovery) %, \(zone.label.lowercased())"
    }

    /// Una carga (0–21) en partes de su escala.
    static func share(_ range: ClosedRange<Double>) -> ClosedRange<Double> {
        let low = Swift.min(1, Swift.max(0, range.lowerBound / 21))
        return low...Swift.max(low, Swift.min(1, range.upperBound / 21))
    }
}

extension WidgetSnapshot {
    var zone: RecoveryZone? { recoveryZone.flatMap(RecoveryZone.init(rawValue:)) }
    var hasNoData: Bool { recovery == nil && sleepPerformance == nil && strain == nil }
    var target: ClosedRange<Double>? { WidgetFormat.range(targetLow, targetHigh) }
    var showsValues: Bool { showValuesOnLockScreen ?? false }

    /// Qué toca hoy. El titular es la primera frase; de las demás se quita, como en «Hoy», lo que ya se ve al lado con su cifra: la hora de
    /// acostarse y, si se dibuja, el objetivo de carga.
    func advice(drawsTarget: Bool) -> (headline: String, detail: String?) {
        var sentences = recommendation.components(separatedBy: ". ").filter { !$0.isEmpty }
        guard !sentences.isEmpty else { return ("", nil) }
        // Al partir, solo la última conserva su punto.
        for i in sentences.indices.dropLast() { sentences[i] += "." }
        let hidesTarget = drawsTarget && target != nil, hidesBedtime = bedtime != nil
        let rest = sentences.dropFirst().filter { sentence in
            !(hidesTarget && sentence.hasPrefix("Objetivo de carga")) && !(hidesBedtime && sentence.hasPrefix("Acuéstate a las"))
        }
        return (sentences[0], rest.isEmpty ? nil : rest.joined(separator: " "))
    }
}

// MARK: - Escalas

private extension CGRect {
    /// Un punto de una esfera: a tantas partes de la vuelta desde las doce y a tantas del radio desde el centro.
    func onDial(_ turn: Double, _ distance: CGFloat) -> CGPoint {
        let radius = Swift.min(width, height) / 2 * distance, angle = turn * 2 * Double.pi
        return CGPoint(x: midX + radius * CGFloat(sin(angle)), y: midY - radius * CGFloat(cos(angle)))
    }
}

/// Las marcas de una esfera que comparten trazo. Van por separado para que solo las encendidas lleven su color, su luz y el acento del sistema.
struct WidgetTicks: Shape {
    enum Kind { case lit, long, short }

    var kind: Kind
    /// De 0 a 1.
    var progress: Double
    var count = 100
    /// Cada cuántas hay una larga; con 0, ninguna.
    var major = 10
    /// Dónde acaban y cuánto miden, en partes del radio.
    var outer: CGFloat
    var length: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 0..<count {
            let turn = Double(i) / Double(count), isLong = major > 0 && i % major == 0
            let own: Kind = turn < progress - 0.0001 ? .lit : (isLong ? .long : .short)
            guard own == kind else { continue }
            path.move(to: rect.onDial(turn, outer - length))
            path.addLine(to: rect.onDial(turn, outer))
        }
        return path
    }
}

/// La aguja, justo donde acaba lo encendido.
struct WidgetNeedle: Shape {
    var progress: Double
    var outer: CGFloat
    var length: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: rect.onDial(progress, outer - length))
        path.addLine(to: rect.onDial(progress, outer))
        return path
    }
}

/// Las marcas de una escala recta que comparten trazo, como en `WidgetTicks`.
struct WidgetRuler: Shape {
    enum Kind { case lit, target, off }

    var kind: Kind
    /// De 0 a 1, igual que el objetivo.
    var progress: Double
    var target: ClosedRange<Double>?
    var count: Int

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step = rect.width / CGFloat(count)
        for i in 0..<count {
            let here = (Double(i) + 0.5) / Double(count), isTarget = target?.contains(here) ?? false
            let own: Kind = here <= progress ? .lit : (isTarget ? .target : .off)
            guard own == kind else { continue }
            let x = rect.minX + step * (CGFloat(i) + 0.5)
            path.move(to: CGPoint(x: x, y: rect.minY))
            path.addLine(to: CGPoint(x: x, y: rect.maxY))
        }
        return path
    }
}

/// La escala de la esfera, en recto. Una raya debajo señala el objetivo.
struct WidgetMeter: View {
    /// De 0 a 1.
    var progress: Double?
    var color: Color
    var target: ClosedRange<Double>? = nil
    var count: Int
    var height: CGFloat = 9
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let ink = WidgetInk(mode: mode), tint = ink.color(color)
        VStack(spacing: height * 0.28) {
            GeometryReader { geo in
                let step = geo.size.width / CGFloat(count), thin = Swift.min(1.3, step * 0.45)
                ZStack {
                    ruler(.off).stroke(ink.off, lineWidth: thin)
                    ruler(.target).stroke(tint.opacity(0.55), lineWidth: thin)
                    ruler(.lit).stroke(tint, lineWidth: Swift.min(2.2, step * 0.55)).widgetAccentable()
                }
            }
            .frame(height: height)
            if let target {
                GeometryReader { geo in
                    Capsule().fill(tint)
                        .frame(width: Swift.max(4, geo.size.width * CGFloat(target.upperBound - target.lowerBound)))
                        .offset(x: geo.size.width * CGFloat(target.lowerBound))
                }
                .frame(height: height * 0.28)
            }
        }
        .accessibilityHidden(true)
    }

    private func ruler(_ kind: WidgetRuler.Kind) -> WidgetRuler {
        WidgetRuler(kind: kind, progress: progress ?? -1, target: target, count: count)
    }
}

// MARK: - Cifras

/// Una cifra con su unidad en pequeño; «—» si no hay dato.
struct WidgetNumber: View {
    var value: String?
    var unit: String? = nil
    var size: CGFloat
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let ink = WidgetInk(mode: mode)
        HStack(alignment: .firstTextBaseline, spacing: size * 0.07) {
            Text(value ?? "—").font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
                .foregroundStyle(value == nil ? ink.secondary : ink.text)
            if let unit, value != nil {
                Text(unit).font(.system(size: size * 0.66, weight: .semibold, design: .rounded)).foregroundStyle(ink.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
    }
}

/// Un dato corto con su nombre debajo, como los de las esquinas de las esferas.
struct WidgetFigure: View {
    var name: String
    var symbol: String
    var color: Color
    var value: String?
    var unit: String? = nil
    var side: HorizontalAlignment = .leading
    var size: CGFloat
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        let ink = WidgetInk(mode: mode)
        VStack(alignment: side, spacing: 0) {
            WidgetNumber(value: value, unit: unit, size: size)
            HStack(spacing: size * 0.17) {
                Image(systemName: symbol).font(.system(size: size * 0.5, weight: .bold)).foregroundStyle(ink.color(color)).widgetAccentable()
                Text(name).font(.system(size: Swift.max(11, size * 0.67), weight: .medium)).foregroundStyle(ink.secondary)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(WidgetFormat.spoken(value, unit: unit))
    }
}

// MARK: - La esfera

/// La recuperación en una esfera: cien marcas que se encienden hasta la cifra, una aguja y, en el bisel, las tres zonas con la de hoy encendida.
struct WidgetDial: View {
    var side: CGFloat
    var score: Int?
    var zone: RecoveryZone?
    /// Lo que se lee debajo de «—» cuando falta la cifra.
    var missing: String? = nil
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.colorScheme) private var scheme

    private static let outer: CGFloat = 0.925

    private var ink: WidgetInk { WidgetInk(mode: mode) }
    private var progress: Double { Swift.min(1, Swift.max(0, Double(score ?? 0) / 100)) }

    var body: some View {
        ZStack {
            // Teñido o transparente, iOS pinta de blanco todo lo opaco: con la placa no se vería la esfera.
            if !ink.isFlat { plate }
            scale
            bezel
            center
        }
        .frame(width: side, height: side)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recuperación")
        .accessibilityValue(WidgetFormat.spoken(recovery: score, zone: zone))
    }

    private var plate: some View {
        let metal = RadialGradient(colors: [WidgetPalette.plateTop, WidgetPalette.plateBottom], center: UnitPoint(x: 0.5, y: 0.3),
                                   startRadius: 0, endRadius: side * 0.7)
        return Circle().fill(metal).shadow(color: .black.opacity(scheme == .dark ? 0 : 0.10), radius: side * 0.04, y: side * 0.015)
    }

    private var scale: some View {
        // El grueso, para que el hueco entre marcas se vea igual en el pequeño y en el mediano.
        let step = CGFloat.pi * side * Self.outer / 100
        let color = ink.color(zone?.widgetColor ?? WidgetPalette.textSecondary)
        return ZStack {
            WidgetTicks(kind: .short, progress: progress, outer: Self.outer, length: 0.045)
                .stroke(ink.off, lineWidth: Swift.min(1.2, step * 0.32))
            WidgetTicks(kind: .long, progress: progress, outer: Self.outer, length: 0.09)
                .stroke(ink.secondary, lineWidth: Swift.min(1.6, step * 0.42))
            if score != nil {
                WidgetTicks(kind: .lit, progress: progress, outer: Self.outer, length: 0.105)
                    .stroke(light(color), lineWidth: Swift.min(2.4, step * 0.5))
                    .shadow(color: color.opacity(scheme == .dark && !ink.isFlat ? 0.65 : 0), radius: side * 0.013)
                    .widgetAccentable()
                WidgetNeedle(progress: progress, outer: Self.outer + 0.01, length: 0.16)
                    .stroke(ink.text, style: StrokeStyle(lineWidth: Swift.max(2, side * 0.015), lineCap: .round))
            }
        }
    }

    /// Más luz cuanto más cerca de la aguja. Empieza un poco antes de las doce para que la primera marca no quede partida en dos tonos.
    private func light(_ color: Color) -> AngularGradient {
        AngularGradient(stops: [.init(color: color.opacity(0.62), location: 0), .init(color: color, location: CGFloat(Swift.max(0.02, progress))),
                                .init(color: color, location: 1)],
                        center: .center, startAngle: .degrees(-94), endAngle: .degrees(266))
    }

    /// Las zonas que no son la de hoy, a media luz y más finas: el color solo no bastaría.
    private var bezel: some View {
        let width = Swift.max(2, side * 0.0165)
        return ForEach([RecoveryZone.low, .medium, .high], id: \.self) { arc in
            let isToday = arc == zone
            Circle().inset(by: width / 2).trim(from: CGFloat(arc.widgetArc.lowerBound) + 0.008, to: CGFloat(arc.widgetArc.upperBound) - 0.008)
                .stroke(ink.color(arc.widgetColor).opacity(isToday ? 1 : 0.5), lineWidth: isToday ? width : width * 0.55)
                .rotationEffect(.degrees(-90))
        }
    }

    private var center: some View {
        ZStack {
            Image(systemName: "bolt.heart.fill").font(.system(size: side * 0.1, weight: .semibold)).foregroundStyle(ink.secondary)
                .offset(y: side * -0.27)
            if let score {
                number(score)
            } else {
                Text("—").font(.system(size: side * 0.26, weight: .semibold, design: .rounded)).foregroundStyle(ink.secondary)
            }
            Group {
                if let zone {
                    HStack(spacing: side * 0.03) {
                        Image(systemName: zone.widgetSymbol).font(.system(size: side * 0.075, weight: .bold))
                        Text(zone.label).font(.system(size: Swift.max(12, side * 0.105), weight: .semibold))
                    }
                    .foregroundStyle(ink.color(zone.widgetColor))
                } else if score == nil, let missing {
                    Text(missing).font(.system(size: Swift.max(11, side * 0.095), weight: .medium)).foregroundStyle(ink.secondary)
                }
            }
            .offset(y: side * 0.255)
        }
        .lineLimit(1)
        .fixedSize()
    }

    /// El «%» cuelga a la derecha: la cifra se queda en el centro de la esfera.
    private func number(_ score: Int) -> some View {
        let size = side * (score > 99 ? 0.3 : 0.4)
        return Text("\(score)")
            .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit().tracking(-0.03 * size)
            .foregroundStyle(ink.text)
            .overlay(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
                Text("%").font(.system(size: size * 0.34, weight: .medium, design: .rounded)).foregroundStyle(ink.secondary)
                    .fixedSize().alignmentGuide(.trailing) { $0[.leading] - side * 0.01 }
            }
    }
}

// MARK: - Pantalla de inicio

/// El fondo de los widgets de inicio: la luz de la zona, detrás de la esfera. Teñido o transparente, iOS lo quita y pone el suyo.
struct WidgetBackground: View {
    var zone: RecoveryZone?
    /// Dónde está el centro de la esfera.
    var light: UnitPoint
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let color = zone?.widgetColor ?? WidgetPalette.textSecondary, top = scheme == .dark ? 0.32 : 0.18
        GeometryReader { geo in
            ZStack {
                WidgetPalette.surface
                RadialGradient(stops: [.init(color: color.opacity(top), location: 0), .init(color: color.opacity(top * 0.36), location: 0.5),
                                       .init(color: color.opacity(0), location: 1)],
                               center: light, startRadius: 0, endRadius: geo.size.height * 0.95)
            }
        }
    }
}

/// Pequeño: la recuperación en su esfera y, en las esquinas de abajo, el sueño y la carga.
struct WidgetSmallView: View {
    var snapshot: WidgetSnapshot
    @Environment(\.widgetRenderingMode) private var mode

    static let light = UnitPoint(x: 0.5, y: 0.39)

    var body: some View {
        GeometryReader { geo in
            // La unidad: un punto en el iPhone 17 Pro, donde mide 170 de alto.
            let u = geo.size.height / 170
            Group {
                if snapshot.hasNoData { waiting(u) } else { day(u) }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private func day(_ u: CGFloat) -> some View {
        WidgetDial(side: 114 * u, score: snapshot.recovery, zone: snapshot.zone, missing: "sin dato")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .overlay(alignment: .bottomLeading) { WidgetFigure.sleep(snapshot, size: 18 * u) }
            .overlay(alignment: .bottomTrailing) { WidgetFigure.strain(snapshot, side: .trailing, size: 18 * u) }
            .padding(.horizontal, 14 * u).padding(.top, 10 * u).padding(.bottom, 12 * u)
    }

    private func waiting(_ u: CGFloat) -> some View {
        VStack(spacing: 9 * u) {
            WidgetDial(side: 98 * u)
            Text(message).font(.system(size: 12 * u, weight: .medium)).foregroundStyle(WidgetInk(mode: mode).text)
                .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.9)
        }
        .padding(.horizontal, 14 * u)
    }

    /// Aquí no cabe una frase larga: se queda lo de delante de los dos puntos.
    private var message: String {
        let headline = snapshot.advice(drawsTarget: false).headline
        return headline.count > 48 ? String(headline.prefix { $0 != ":" && $0 != ";" }) : headline
    }
}

/// Mediano: la esfera y, a su lado, qué toca hoy, cuánta carga llevas frente a tu objetivo, el sueño y la hora de acostarse.
struct WidgetMediumView: View {
    var snapshot: WidgetSnapshot
    @Environment(\.widgetRenderingMode) private var mode

    static let light = UnitPoint(x: 0.233, y: 0.5)

    var body: some View {
        GeometryReader { geo in
            let u = geo.size.height / 170
            HStack(spacing: 16 * u) {
                WidgetDial(side: 142 * u, score: snapshot.recovery, zone: snapshot.zone, missing: snapshot.hasNoData ? nil : "sin dato")
                detail(u).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
            .padding(14 * u)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    @ViewBuilder
    private func detail(_ u: CGFloat) -> some View {
        if snapshot.hasNoData {
            advice(u, drawsTarget: false)
        } else {
            // Si hoy hay más que decir, la escala de la carga deja su sitio al texto y se queda en su cifra; su objetivo pasa a leerse.
            ViewThatFits(in: .vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    advice(u, drawsTarget: true)
                    Spacer(minLength: 6 * u)
                    strain(u)
                    Spacer(minLength: 6 * u)
                    HStack(alignment: .top, spacing: 0) {
                        WidgetFigure.sleep(snapshot, size: 18 * u)
                        Spacer(minLength: 4 * u)
                        WidgetFigure.bedtime(snapshot, name: "a la cama", side: .trailing, size: 18 * u)
                    }
                }
                VStack(alignment: .leading, spacing: 0) {
                    advice(u, drawsTarget: false)
                    Spacer(minLength: 6 * u)
                    HStack(alignment: .top, spacing: 0) {
                        WidgetFigure.strain(snapshot, size: 18 * u)
                        Spacer(minLength: 4 * u)
                        WidgetFigure.sleep(snapshot, size: 18 * u)
                        Spacer(minLength: 4 * u)
                        WidgetFigure.bedtime(snapshot, name: "cama", size: 18 * u)
                    }
                }
            }
        }
    }

    private func advice(_ u: CGFloat, drawsTarget: Bool) -> some View {
        let ink = WidgetInk(mode: mode), advice = snapshot.advice(drawsTarget: drawsTarget)
        // Una frase larga va con menos cuerpo, para que quepa en tres líneas.
        let size: CGFloat = advice.headline.count > 50 ? 13.5 : (advice.headline.count > 34 ? 15 : 17)
        return VStack(alignment: .leading, spacing: 3 * u) {
            Text(advice.headline).font(.system(size: size * u, weight: .semibold)).foregroundStyle(ink.text).lineLimit(4)
            if let detail = advice.detail {
                Text(detail).font(.system(size: 12 * u, weight: .medium)).foregroundStyle(ink.secondary).lineLimit(4)
            }
        }
        .minimumScaleFactor(0.85)
        .accessibilityElement(children: .combine)
    }

    private func strain(_ u: CGFloat) -> some View {
        let ink = WidgetInk(mode: mode)
        return VStack(alignment: .leading, spacing: 4 * u) {
            HStack(alignment: .firstTextBaseline, spacing: 4 * u) {
                Image(systemName: "flame.fill").font(.system(size: 10 * u, weight: .bold)).foregroundStyle(ink.color(WidgetPalette.strain))
                    .widgetAccentable().accessibilityHidden(true)
                WidgetNumber(value: snapshot.strain.map(WidgetFormat.decimal), size: 18 * u)
                Text("carga")
                Spacer(minLength: 4 * u)
                Text(snapshot.target.map { "objetivo \(WidgetFormat.target($0))" } ?? "de 21")
            }
            .font(.system(size: 12 * u, weight: .medium)).foregroundStyle(ink.secondary).lineLimit(1)
            // Dos marcas por cada punto de carga.
            WidgetMeter(progress: snapshot.strain.map { $0 / 21 }, color: WidgetPalette.strain, target: snapshot.target.map(WidgetFormat.share),
                        count: 42, height: 9 * u)
        }
        .accessibilityElement(children: .combine)
    }
}

private extension WidgetFigure {
    static func sleep(_ s: WidgetSnapshot, size: CGFloat) -> WidgetFigure {
        let value = s.sleepPerformance.map { "\($0)" }
        return WidgetFigure(name: "sueño", symbol: "moon.fill", color: WidgetPalette.sleep, value: value, unit: "%", size: size)
    }

    static func strain(_ s: WidgetSnapshot, side: HorizontalAlignment = .leading, size: CGFloat) -> WidgetFigure {
        let value = s.strain.map(WidgetFormat.decimal)
        return WidgetFigure(name: "carga", symbol: "flame.fill", color: WidgetPalette.strain, value: value, side: side, size: size)
    }

    @ViewBuilder
    static func bedtime(_ s: WidgetSnapshot, name: String, side: HorizontalAlignment = .leading, size: CGFloat) -> some View {
        if let bedtime = s.bedtime {
            WidgetFigure(name: name, symbol: "bed.double.fill", color: WidgetPalette.sleep, value: bedtime, side: side, size: size)
        }
    }
}

// MARK: - Pantalla de bloqueo

/// Redondo: un medidor con la recuperación. Sin color, la zona la dice su forma.
struct WidgetCircularView: View {
    var snapshot: WidgetSnapshot
    @Environment(\.widgetRenderingMode) private var mode
    @Environment(\.redactionReasons) private var redaction

    /// Con las cifras ocultas y el iPhone bloqueado no se enciende ninguna marca: iOS tapa los textos, pero no lo dibujado a mano.
    private var progress: Double? {
        guard let score = snapshot.recovery, snapshot.showsValues || !redaction.contains(.privacy) else { return nil }
        return Swift.min(1, Swift.max(0, Double(score) / 100))
    }

    var body: some View {
        GeometryReader { geo in
            let side = Swift.min(geo.size.width, geo.size.height)
            ZStack {
                AccessoryWidgetBackground().clipShape(Circle())
                scale(side)
                center(side)
            }
            .frame(width: side, height: side)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .privacySensitive(!snapshot.showsValues)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Recuperación")
        .accessibilityValue(spoken)
    }

    private func scale(_ side: CGFloat) -> some View {
        let ink = WidgetInk(mode: mode)
        return ZStack {
            WidgetTicks(kind: .short, progress: progress ?? 0, count: 50, major: 0, outer: 0.96, length: 0.105)
                .stroke(ink.off, lineWidth: side * 0.018)
            if let progress {
                WidgetTicks(kind: .lit, progress: progress, count: 50, major: 0, outer: 0.96, length: 0.175)
                    .stroke(ink.text, lineWidth: side * 0.028).widgetAccentable()
                WidgetNeedle(progress: progress, outer: 0.97, length: 0.22)
                    .stroke(ink.text, style: StrokeStyle(lineWidth: side * 0.036, lineCap: .round))
            }
        }
    }

    private func center(_ side: CGFloat) -> some View {
        let ink = WidgetInk(mode: mode)
        let text = snapshot.showsValues ? (snapshot.recovery.map { "\($0)" } ?? "—") : "·"
        return ZStack {
            Image(systemName: "bolt.heart.fill").font(.system(size: side * 0.13, weight: .semibold)).foregroundStyle(ink.secondary)
                .offset(y: side * -0.265)
            Text(text).font(.system(size: side * (text.count > 2 ? 0.3 : 0.37), weight: .bold, design: .rounded)).monospacedDigit()
                .foregroundStyle(ink.text)
            if snapshot.showsValues, let zone = snapshot.zone {
                Image(systemName: zone.widgetSymbol).font(.system(size: side * 0.1, weight: .bold)).foregroundStyle(ink.text)
                    .offset(y: side * 0.265)
            }
        }
        .fixedSize()
    }

    private var spoken: String {
        guard snapshot.recovery == nil || snapshot.showsValues else { return "tu día está listo" }
        return WidgetFormat.spoken(recovery: snapshot.recovery, zone: snapshot.zone)
    }
}

/// Rectangular: los tres datos del día y la hora de acostarse o, si no se enseñan las cifras, cómo va el día.
struct WidgetRectangularView: View {
    var snapshot: WidgetSnapshot
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        Group {
            if snapshot.hasNoData {
                message("Aún no ha llegado tu noche")
            } else if snapshot.showsValues {
                figures
            } else {
                message(snapshot.recovery == nil ? "Aún sin recuperación" : "Tu día está listo")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .privacySensitive(!snapshot.showsValues)
    }

    private func message(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("Recupera").font(.system(size: 16, weight: .semibold)).foregroundStyle(WidgetInk(mode: mode).text).widgetAccentable()
            Text(text).font(.system(size: 14, weight: .medium)).foregroundStyle(WidgetInk(mode: mode).secondary).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }

    private var figures: some View {
        let ink = WidgetInk(mode: mode)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 7) {
                percent("recup.", spoken: "Recuperación", snapshot.recovery)
                percent("sueño", spoken: "Sueño", snapshot.sleepPerformance)
                figure("carga", spoken: "Carga", value: snapshot.strain.map(WidgetFormat.decimal), progress: snapshot.strain.map { $0 / 21 })
            }
            if let bedtime = snapshot.bedtime {
                HStack(spacing: 4) {
                    Image(systemName: "bed.double.fill").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true)
                    Text("a la cama")
                    Text(bedtime).fontWeight(.semibold).monospacedDigit().foregroundStyle(ink.text)
                }
                .font(.system(size: 12, weight: .medium)).foregroundStyle(ink.secondary)
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func percent(_ name: String, spoken: String, _ value: Int?) -> some View {
        figure(name, spoken: spoken, value: value.map { "\($0)" }, unit: "%", progress: value.map { Double($0) / 100 })
    }

    private func figure(_ name: String, spoken: String, value: String?, unit: String? = nil, progress: Double?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            WidgetNumber(value: value, unit: unit, size: 21)
            WidgetMeter(progress: progress, color: .white, count: 14, height: 5)
            Text(name).font(.system(size: 12, weight: .medium)).foregroundStyle(WidgetInk(mode: mode).secondary)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
        .accessibilityValue(WidgetFormat.spoken(value, unit: unit))
    }
}

// MARK: - Entreno en curso

/// La actividad en directo en la pantalla de bloqueo: manda el cronómetro y, debajo, con cuánta carga empezabas. Mide menos de los 160 puntos
/// de alto a los que iOS la recorta.
struct WidgetWorkoutView: View {
    var attributes: WorkoutActivityAttributes
    var state: WorkoutActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                WidgetWorkoutIcon(symbol: attributes.symbolName)
                VStack(alignment: .leading, spacing: 0) {
                    Text(attributes.kindName).font(.system(size: 17, weight: .semibold)).foregroundStyle(WidgetPalette.textPrimary)
                    Text("Recupera · entrenamiento en curso").font(.system(size: 13, weight: .medium)).foregroundStyle(WidgetPalette.textSecondary)
                }
                .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            WidgetElapsedText(start: state.startedAt, size: 48).padding(.top, 4)
            WidgetStrainContext(state: state)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        // Su fondo es oscuro también con el tema claro.
        .environment(\.colorScheme, .dark)
    }
}

struct WidgetWorkoutIcon: View {
    var symbol: String

    var body: some View {
        Image(systemName: symbol).font(.system(size: 16, weight: .semibold)).foregroundStyle(WidgetPalette.activityTint)
            .frame(width: 36, height: 36).background(WidgetPalette.activityTint.opacity(0.2), in: Circle())
            .accessibilityHidden(true)
    }
}

/// Cronómetro que avanza solo (lo dibuja el sistema, sin actualizar la actividad). Ocupa todo el ancho que se le da.
struct WidgetElapsedText: View {
    var start: Date
    var size: CGFloat
    var color: Color = WidgetPalette.activityText

    var body: some View {
        Text(timerInterval: start...Date.distantFuture, countsDown: false)
            .font(.system(size: size, weight: .semibold, design: .rounded)).monospacedDigit()
            .foregroundStyle(color)
            .lineLimit(1)
            // Las cifras no tienen rabos: se recorta el aire que la línea les deja arriba y abajo.
            .padding(.vertical, size * -0.1)
    }
}

/// Contexto del día: con cuánta carga empezabas y a cuánta apuntabas (sin FC en vivo no se sabe la del entreno, RF-ENT-07).
struct WidgetStrainContext: View {
    var state: WorkoutActivityAttributes.ContentState

    var body: some View {
        let target = WidgetFormat.range(state.targetLow, state.targetHigh)
        if state.dayStrain != nil || target != nil {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if let strain = state.dayStrain {
                        Text("Carga del día al empezar")
                        Text(WidgetFormat.decimal(strain)).font(.system(size: 16, weight: .semibold, design: .rounded)).monospacedDigit()
                            .foregroundStyle(WidgetPalette.textPrimary)
                    }
                    Spacer(minLength: 8)
                    if let target { Text("objetivo \(WidgetFormat.target(target))") }
                }
                .font(.system(size: 13, weight: .medium)).foregroundStyle(WidgetPalette.textSecondary)
                .lineLimit(1).minimumScaleFactor(0.8)
                // Cuatro marcas por cada punto de carga.
                WidgetMeter(progress: state.dayStrain.map { $0 / 21 }, color: WidgetPalette.strain, target: target.map(WidgetFormat.share), count: 84)
            }
            .accessibilityElement(children: .combine)
        }
    }
}
