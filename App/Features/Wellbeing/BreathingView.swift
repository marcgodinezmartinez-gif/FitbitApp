import SwiftUI
import UIKit
import Insights

/// Respiración guiada (RF-EST-05): respiración lenta a 6/min o suspiro cíclico, con temporizador y háptica. Se presenta siempre en oscuro.
struct BreathingView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pattern = BreathingPattern.slow
    @State private var minutes = 3
    @State private var startedAt: Date?
    @State private var finished = false

    var body: some View {
        NavigationStack {
            ZStack {
                if let startedAt {
                    BreathingSession(pattern: pattern, minutes: minutes, start: startedAt, onEnd: finish).transition(.opacity)
                } else if finished {
                    done.transition(.opacity)
                } else {
                    BreathingSetup(pattern: $pattern, minutes: $minutes, begin: begin).transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .screenBackground()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cerrar") { close() }
                }
            }
            .navigationTitle("Respiración")
            .navigationBarTitleDisplayMode(.inline)
        }
        .onAppear {
            if AppModel.screenshotScreen == "breathing" { begin() }
        }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// Al acabar, el orbe se queda en calma y en verde.
    private var done: some View {
        VStack(spacing: 10) {
            BreathingOrb(air: BreathingOrb.still(0.7), color: Palette.recoveryHigh, deep: Palette.recoveryHigh.mix(with: Palette.bg, by: 0.45))
                .overlay { Image(systemName: "checkmark").font(.system(size: 50, weight: .bold)).foregroundStyle(Palette.recoveryHigh) }
                .frame(maxWidth: 256, maxHeight: 256)
                .glow(Palette.recoveryHigh, strength: 0.6)
                .accessibilityHidden(true)
            Text("Hecho").font(.largeTitle.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            Text("\(minutes) min de \(Format.inSentence(pattern.title)). Vuelve cuando lo necesites.")
                .font(.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 10) {
                Button { begin() } label: { Text("Otra vez").frame(maxWidth: .infinity) }
                    .buttonStyle(.glass)
                Button { close() } label: { Text("Cerrar").frame(maxWidth: .infinity) }
                    .buttonStyle(.primaryGlass)
            }
            .controlSize(.extraLarge)
            .padding(.horizontal, Metrics.page).padding(.bottom, 8)
        }
    }

    private func begin() {
        withAnimation(.easeInOut(duration: 0.5)) {
            finished = false
            startedAt = Date()
        }
        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func finish() {
        withAnimation(.easeInOut(duration: 0.8)) {
            startedAt = nil
            finished = true
        }
        UIApplication.shared.isIdleTimerDisabled = false
        Haptics.success()
        UIAccessibility.post(notification: .screenChanged, argument: "Hecho")
    }

    private func close() {
        UIApplication.shared.isIdleTimerDisabled = false
        dismiss()
    }
}

// MARK: - Antes de empezar

/// El orbe ya respira al ritmo elegido: se ve cómo es antes de empezar.
private struct BreathingSetup: View {
    @Binding var pattern: BreathingPattern
    @Binding var minutes: Int
    var begin: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        ScrollView {
            VStack(spacing: 20) {
                hero
                choices
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            VStack(spacing: 12) {
                Text("Si te mareas, vuelve a respirar con normalidad.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
                Button(action: begin) { Label("Empezar", systemImage: "play.fill").frame(maxWidth: .infinity) }
                    .buttonStyle(.primaryGlass).controlSize(.extraLarge)
            }
            .padding(.horizontal, Metrics.page).padding(.top, 20).padding(.bottom, 8)
            // Con letra grande, las opciones pasan por debajo: se funden.
            .background {
                LinearGradient(stops: [.init(color: Palette.bg.opacity(0), location: 0), .init(color: Palette.bg, location: 0.15)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
        }
    }

    private var hero: some View {
        VStack(spacing: 6) {
            ZStack {
                TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                    BreathingOrb(air: BreathingOrb.air(pattern, at: timeline.date.timeIntervalSinceReferenceDate))
                }
                // Al cambiar de ritmo, uno se funde con el otro en lugar de dar un salto.
                .id(pattern).transition(.opacity)
                Image(systemName: "wind").font(.system(size: 44, weight: .semibold)).foregroundStyle(Palette.sleep)
            }
            .frame(width: 256, height: 256)
            .frame(maxWidth: .infinity)
            .glow(Palette.sleep, strength: 0.7)
            .accessibilityHidden(true)
            Text("Un momento para bajar revoluciones").font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 24)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var choices: some View {
        VStack(spacing: 10) {
            row(alignment: .top) { ForEach(BreathingPattern.all) { technique($0) } }
                // Las dos, igual de altas.
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Técnica")
            row(alignment: .center) { ForEach([1, 3, 5], id: \.self) { duration($0) } }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Duración")
        }
    }

    /// En fila y, con la letra muy grande, en columna.
    private func row<Content: View>(alignment: VerticalAlignment, @ViewBuilder content: () -> Content) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(alignment: alignment, spacing: 10))
        return layout { content() }
    }

    private func technique(_ item: BreathingPattern) -> some View {
        let isOn = item == pattern
        return Button { choose { pattern = item } } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .top, spacing: 8) {
                    BreathCurve(pattern: item)
                        .stroke(isOn ? Palette.onColor : Palette.sleep, style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
                        .frame(maxWidth: 104).frame(height: 30)
                    Spacer(minLength: 0)
                    if isOn { Image(systemName: "checkmark.circle.fill").font(.title3) }
                }
                .padding(.bottom, 8)
                .accessibilityHidden(true)
                Text(item.title).font(.headline)
                Text(item.subtitle).font(.footnote).foregroundStyle(isOn ? Palette.onColor.opacity(0.75) : Palette.textSecondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .modifier(OptionTile(isOn: isOn, radius: 22))
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func duration(_ value: Int) -> some View {
        let isOn = value == minutes
        return Button { choose { minutes = value } } label: {
            Quantity("\(value)", unit: "min", size: 26, color: isOn ? Palette.onColor : Palette.textPrimary)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, minHeight: 58)
                .modifier(OptionTile(isOn: isOn, radius: 18))
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func choose(_ change: () -> Void) {
        withAnimation(.snappy) { change() }
        Haptics.selection()
    }
}

/// Una opción de las que se elige una: la elegida, en el neutro de la app.
private struct OptionTile: ViewModifier {
    var isOn: Bool
    var radius: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .foregroundStyle(isOn ? Palette.onColor : Palette.textPrimary)
            .background(isOn ? Palette.accent : Palette.surface, in: shape)
            .overlay(shape.strokeBorder(Palette.hairline, lineWidth: isOn ? 0 : 1))
            .contentShape(shape)
    }
}

/// El ritmo de una técnica dibujado: el aire que entra y el que sale en dos respiraciones.
private struct BreathCurve: Shape {
    let pattern: BreathingPattern

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 0...80 {
            let share = Double(i) / 80, air = pattern.scale(at: share * pattern.cycleSeconds * 2)
            let point = CGPoint(x: rect.minX + rect.width * CGFloat(share), y: rect.maxY - rect.height * CGFloat(air))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}

// MARK: - La sesión

/// El orbe crece al inspirar y encoge al espirar; dentro, qué toca y cuántos segundos quedan, y alrededor, cuánto llevas de la sesión.
private struct BreathingSession: View {
    let pattern: BreathingPattern
    let minutes: Int
    let start: Date
    var onEnd: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    private static let ticks = 120

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60)) { timeline in
            // Al acabar se queda en el último instante: si no, justo ahí empezaría otra inspiración.
            let since = timeline.date.timeIntervalSince(start), total = Double(minutes * 60), elapsed = Swift.min(since, total - 0.001)
            let state = pattern.state(at: elapsed), phase = pattern.phases[state.index]
            let word = Self.word(phase.kind), left = Swift.max(1, Int((phase.seconds * (1 - state.progress)).rounded(.up)))
            // Cambia con cada fase: marca el ritmo de la vibración y de lo que dice VoiceOver.
            let turn = state.cycle * 10 + state.index
            VStack(spacing: 30) {
                // Dentro del orbe la letra no puede crecer: si es muy grande, lo que toca sale también fuera.
                if typeSize.isAccessibilitySize { Text(word).font(.title.weight(.bold)).foregroundStyle(Palette.textPrimary) }
                orb(elapsed: elapsed, total: total, word: word, left: left)
                progress(left: total - elapsed, breath: state.cycle + 1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 24)
            .sensoryFeedback(.impact(weight: .light), trigger: turn)
            .onChange(of: turn, initial: true) { UIAccessibility.post(notification: .announcement, argument: word) }
            .onChange(of: since >= total) { _, over in
                if over { onEnd() }
            }
        }
    }

    private func orb(elapsed: Double, total: Double, word: String, left: Int) -> some View {
        GeometryReader { geo in
            let side = Swift.min(geo.size.width, geo.size.height), u = side / 330
            // De marca en marca: la escala solo se vuelve a dibujar cuando se enciende una.
            let lit = (elapsed / total * Double(Self.ticks)).rounded(.down) / Double(Self.ticks)
            ZStack {
                DialScale(progress: lit, color: Palette.sleep, ticks: Self.ticks, major: 10, outer: 0.985, lit: 0.05, short: 0.028, long: 0.05,
                          hasNeedle: false)
                BreathingOrb(air: BreathingOrb.air(pattern, at: elapsed))
                VStack(spacing: -4 * u) {
                    Text(word).font(.system(size: 22 * u, weight: .semibold)).minimumScaleFactor(0.7)
                        .contentTransition(.opacity).animation(.easeInOut(duration: 0.4), value: word)
                    Text("\(left)").font(.system(size: 62 * u, weight: .semibold, design: .rounded)).monospacedDigit()
                        .contentTransition(reduceMotion ? .identity : .numericText(countsDown: true)).animation(.snappy(duration: 0.3), value: left)
                }
                .lineLimit(1)
                .foregroundStyle(Palette.textPrimary)
                .frame(width: 110 * u)
            }
            .frame(width: side, height: side)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 340)
        .glow(Palette.sleep, strength: 0.8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(word)
        .accessibilityValue("\(left) s")
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func progress(left: Double, breath: Int) -> some View {
        let cycles = pattern.cycles(inMinutes: Double(minutes)), time = Format.raceTime(seconds: Swift.max(0, left.rounded(.up)))
        let count = "\(Swift.min(breath, cycles)) de \(cycles)"
        return VStack(spacing: 2) {
            Text(time).metric(44, .semibold).foregroundStyle(Palette.textPrimary)
            Text("Respiración \(count)").font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Quedan \(time), respiración \(count)")
    }

    private static func word(_ kind: BreathingPattern.PhaseKind) -> String {
        switch kind {
        case .inhale: return "Inspira"
        case .topUp: return "Un poco más"
        case .hold: return "Mantén"
        case .exhale: return "Espira"
        }
    }
}

// MARK: - El orbe

/// Círculos de luz concéntricos alrededor de un núcleo oscuro en el que se lee. Crecen con el aire y encogen sin él, cada uno un poco después
/// que el de dentro, como una onda. Con «Reducir movimiento» no cambian de tamaño: solo sube y baja su luz.
private struct BreathingOrb: View {
    /// Cuánto aire hay, de 0 a 1, en cada círculo, de dentro afuera.
    var air: [Double]
    var color = Palette.sleep
    var deep = Palette.stageDeep
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static func air(_ pattern: BreathingPattern, at elapsed: Double) -> [Double] {
        (0..<5).map { pattern.scale(at: elapsed - 0.16 * Double($0)) }
    }

    static func still(_ value: Double) -> [Double] { Array(repeating: value, count: 5) }

    var body: some View {
        let light = reduceMotion ? 0.45 + 0.55 * air[0] : 1
        let sizes = reduceMotion ? Self.still(0.55) : air
        Canvas { context, size in
            let radius = Swift.min(size.width, size.height) / 2, center = CGPoint(x: size.width / 2, y: size.height / 2)
            // Se suman unos a otros, como la luz: donde coinciden más, brilla más.
            var glow = context
            glow.blendMode = .plusLighter
            for i in sizes.indices.reversed() { ring(i, air: sizes[i], light: light, radius: radius, center: center, in: glow) }
            core(air: sizes[0], radius: radius, center: center, in: context)
        }
        .background { Glow(color: color, strength: (0.85 + 0.5 * sizes[0]) * light).padding(-24) }
    }

    /// Un disco casi transparente con el borde encendido; los de fuera, más tenues y más oscuros.
    private func ring(_ i: Int, air: Double, light: Double, radius: CGFloat, center: CGPoint, in context: GraphicsContext) {
        let depth = Double(i + 1) / 5
        let edge = radius * CGFloat(0.435 + 0.015 * depth + (0.03 + 0.42 * depth) * air)
        let outer = edge + radius * 0.018, inner = edge - radius * CGFloat(0.055 * (1 + 1.2 * air))
        let tone = color.mix(with: deep, by: depth), fade = (1 - 0.55 * depth * air) * light
        let gradient = Gradient(stops: [
            .init(color: tone.opacity(0.085 * light), location: 0), .init(color: tone.opacity(0.085 * fade), location: inner / outer),
            .init(color: tone.opacity(0.34 * fade), location: edge / outer), .init(color: tone.opacity(0), location: 1),
        ])
        fill(outer, gradient, center: center, in: context)
    }

    private func core(air: Double, radius: CGFloat, center: CGPoint, in context: GraphicsContext) {
        let gradient = Gradient(stops: [
            .init(color: deep.mix(with: Palette.bg, by: 0.93), location: 0), .init(color: deep.mix(with: Palette.bg, by: 0.86), location: 0.68),
            .init(color: deep.mix(with: Palette.bg, by: 0.6), location: 0.9), .init(color: deep, location: 0.985),
            .init(color: color.mix(with: Palette.textPrimary, by: 0.6), location: 1),
        ])
        fill(radius * CGFloat(0.425 + 0.03 * air), gradient, center: center, in: context)
    }

    private func fill(_ radius: CGFloat, _ gradient: Gradient, center: CGPoint, in context: GraphicsContext) {
        let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
        context.fill(circle, with: .radialGradient(gradient, center: center, startRadius: 0, endRadius: radius))
    }
}
