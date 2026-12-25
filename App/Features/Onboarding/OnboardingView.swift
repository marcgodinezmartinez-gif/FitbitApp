import SwiftUI
import MetricsKit
import Insights

/// Onboarding en menos de 3 minutos (doc. 11 §6): bienvenida, aviso, perfil, conexiones y avisos. Arriba, por qué paso vas; abajo, siempre en el
/// mismo sitio, el botón para seguir.
struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    /// En las capturas, «onboarding-3» abre el tercer paso.
    @State private var step = AppModel.screenshotScreen.flatMap { $0.hasPrefix("onboarding-") ? Int($0.dropFirst(11)) : nil }.map { $0 - 1 } ?? 0
    /// Cuándo se llegó a este paso. El botón no se mueve de sitio: sin esto, dos toques seguidos se saltarían uno.
    @State private var arrival = Date.distantPast
    @State private var busy = false
    @State private var message: String?

    // Perfil
    @State private var birth = Calendar.current.date(byAdding: .year, value: -35, to: Date()) ?? Date()
    @State private var sex: Sex = .unspecified
    @State private var heightText = ""
    @State private var weightText = ""
    @State private var wake = Calendar.current.date(bySettingHour: 7, minute: 0, second: 0, of: Date()) ?? Date()
    @FocusState private var typing: Field?

    private enum Field { case height, weight }

    /// La luz de cada paso.
    private static let colors = [Palette.recoveryHigh, Palette.recoveryHigh, Palette.strain, Palette.fitbit, Palette.recoveryMedium]

    var body: some View {
        VStack(spacing: 0) {
            progress
            TabView(selection: $step) {
                welcome.tag(0)
                disclaimer.tag(1)
                profile.tag(2)
                connections.tag(3)
                notifications.tag(4)
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            bottom
        }
        .animation(.snappy, value: step)
        .background { light }
        .screenBackground()
        .onChange(of: step) { old, _ in
            typing = nil
            arrival = Date()
            // Se pasa de página también con el dedo: lo que has puesto se guarda igual.
            if old == 2 { Task { await saveProfile() } }
        }
    }

    // MARK: El marco

    private var progress: some View {
        HStack(spacing: 6) {
            ForEach(Self.colors.indices, id: \.self) { i in
                Capsule().fill(i <= step ? Palette.accent : Palette.track).frame(height: 4)
            }
        }
        .padding(.horizontal, Metrics.page).padding(.vertical, 10)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Paso \(step + 1) de \(Self.colors.count)")
    }

    /// Está detrás de todo y no en cada página: al pasar de una a otra se queda en su sitio y cambia de color.
    private var light: some View {
        GeometryReader { geo in
            Glow(color: Self.colors[step])
                .frame(width: 600, height: 650)
                // En la bienvenida, detrás de la esfera; en los demás pasos, del símbolo.
                .position(x: geo.size.width / 2, y: step == 0 ? geo.size.height / 2 - 120 : 72)
        }
        .animation(.easeInOut(duration: 0.5), value: step)
    }

    private var bottom: some View {
        VStack(spacing: 4) {
            Button(action: next) { Text(action).contentTransition(.opacity).frame(maxWidth: .infinity) }
                .buttonStyle(.primaryGlass).controlSize(.extraLarge)
                .disabled(step == 4 && busy)
            // El hueco está en todos los pasos: así el botón no se mueve de sitio.
            ZStack {
                if step == 0 {
                    Button(action: tryDemo) {
                        Text("Probar con datos de demostración").multilineTextAlignment(.center).frame(minHeight: 44).contentShape(Rectangle())
                    }
                    .font(.subheadline)
                }
            }
            .frame(minHeight: typing == nil ? 44 : 4)
        }
        .padding(.horizontal, Metrics.page).padding(.top, 12)
        .background(alignment: .top) {
            // Lo que no cabe en la página se funde antes de llegar al botón.
            LinearGradient(colors: [Palette.bg.opacity(0), Palette.bg], startPoint: .top, endPoint: .bottom).frame(height: 20).offset(y: -20)
                .allowsHitTesting(false)
        }
    }

    private var action: String {
        switch step {
        case 0: return "Empezar"
        case 1: return "Entendido"
        case 4: return busy ? "Preparando…" : "Ver mi día"
        default: return "Continuar"
        }
    }

    private func next() {
        guard Date().timeIntervalSince(arrival) > 0.5 else { return }
        switch step {
        case 4:
            Task {
                busy = true
                await model.completeOnboarding()
                busy = false
            }
        default: step += 1
        }
    }

    private func tryDemo() {
        Task {
            await model.setDemoMode(true)
            await model.completeOnboarding()
        }
    }

    // MARK: Pasos

    /// En el centro de la página y, si la letra es tan grande que no cabe, se desplaza.
    private var welcome: some View {
        GeometryReader { geo in
            ScrollView {
                VStack(spacing: 28) {
                    WelcomeDial().frame(maxWidth: typeSize.isAccessibilitySize ? 180 : 300).padding(.horizontal, 30)
                    VStack(spacing: 10) {
                        Text("Recupera").font(.metric(40))
                        Text("Tu sueño, tu recuperación y tu carga, con los datos de tu Fitbit Air y tu Apple Watch. "
                             + "Sin suscripciones y sin salir de tu iPhone.")
                            .font(.body).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 24)
                    }
                }
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, minHeight: geo.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var disclaimer: some View {
        OnboardingPage(symbol: "heart.text.square.fill", color: Self.colors[1], title: "Bienestar, no medicina",
                       text: "Recupera te ayuda a entender tu descanso y tu entrenamiento.") {
            Card(spacing: 14) {
                FactRow(symbol: "stethoscope", title: "No es un producto sanitario",
                        text: "No diagnostica nada y no sustituye el consejo de un profesional.")
                RowDivider()
                FactRow(symbol: "phone.fill", color: Palette.recoveryLow, title: "Si te encuentras mal",
                        text: "Consulta a un profesional sanitario; en una urgencia, llama al 112.")
                RowDivider()
                FactRow(symbol: "iphone", color: Palette.recoveryHigh, title: "Tus datos se quedan en tu iPhone", text: "No hay servidor ni cuentas.")
            }
        }
    }

    private var profile: some View {
        OnboardingPage(symbol: "person.fill", color: Self.colors[2], title: "Sobre ti",
                       text: "Con esto calculamos tus zonas de FC y tu necesidad de sueño.") {
            Card(spacing: 8) {
                DatePicker("Nacimiento", selection: $birth, displayedComponents: .date).frame(minHeight: 44)
                RowDivider()
                sexRow
                RowDivider()
                DatePicker("Hora habitual de despertar", selection: $wake, displayedComponents: .hourAndMinute).frame(minHeight: 44)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Metrics.gap), count: typeSize.isAccessibilitySize ? 1 : 2),
                      spacing: Metrics.gap) {
                bodyField("Altura", unit: "cm", text: $heightText, field: .height)
                bodyField("Peso", unit: "kg", text: $weightText, field: .weight)
            }
        }
    }

    private static let sexes: [(sex: Sex, name: String)] = [(.male, "Hombre"), (.female, "Mujer"), (.unspecified, "Prefiero no decirlo")]

    private var sexRow: some View {
        let name = Self.sexes.first { $0.sex == sex }?.name ?? ""
        return AdaptiveRow(alignment: .center) {
            Text("Sexo").accessibilityHidden(true)
            Spacer(minLength: 8)
            Menu {
                Picker("Sexo", selection: $sex) { ForEach(Self.sexes, id: \.sex) { Text($0.name).tag($0.sex) } }
            } label: {
                // Como las fechas de encima y de debajo.
                HStack(spacing: 6) {
                    Text(name)
                    Image(systemName: "chevron.up.chevron.down").font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                .foregroundStyle(Palette.textPrimary)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(Palette.track, in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("Sexo")
            .accessibilityValue(name)
        }
    }

    /// Una medida que se escribe, en grande. Se puede tocar en cualquier sitio de su tarjeta.
    private func bodyField(_ name: String, unit: String, text: Binding<String>, field: Field) -> some View {
        Card(padding: 16, spacing: 2) {
            Text(name).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                TextField("—", text: text).keyboardType(field == .height ? .numberPad : .decimalPad).focused($typing, equals: field)
                    .metric(34).foregroundStyle(Palette.textPrimary)
                    // La unidad va pegada a la cifra; con una demasiado larga, el campo se desplaza por dentro y no se sale de la tarjeta.
                    .fixedSize(horizontal: text.wrappedValue.count < 6, vertical: true)
                    .accessibilityLabel("\(name) (\(unit))")
                Text(unit).metric(17, .semibold).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            }
        }
        .onTapGesture { typing = field }
    }

    private var connections: some View {
        OnboardingPage(symbol: "antenna.radiowaves.left.and.right", color: Self.colors[3], title: "Conecta tus dispositivos",
                       text: "La pulsera, todo el día. El reloj, para correr.") {
            if let message {
                Callout(symbol: "exclamationmark.triangle.fill", title: "No se ha podido conectar", message: message, tint: Palette.recoveryMedium)
            }
            connectionCard(.googleHealth, title: "Fitbit Air",
                           text: "Tu sueño, VFC, pulso de todo el día y actividad llegan desde Google Health. "
                               + "Se abre el consentimiento de Google en el navegador del sistema.",
                           done: model.connection.googleStatus == .active, action: "Conectar Google Health", enabled: model.googleAvailable) {
                await run { try await model.connectGoogle() }
            }
            if !model.googleAvailable {
                Text("Esta compilación no tiene configurado el cliente OAuth de Google. "
                     + "Puedes seguir con el modo demostración o añadirlo en la configuración de CI.")
                    .font(.footnote).foregroundStyle(Palette.recoveryMedium).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
            connectionCard(.appleHealth, title: "Apple Watch (opcional)",
                           text: "¿Corres con el Apple Watch? Leemos tus entrenamientos, rutas y FC de Salud para fusionarlos con la Fitbit. "
                               + "Nunca escribimos en Salud.",
                           done: model.settings.healthKitEnabled, action: "Conectar Apple Health", enabled: model.healthKit.isAvailable) {
                await run { try await model.connectAppleHealth() }
            }
        }
        .animation(.snappy, value: message)
    }

    private func connectionCard(_ source: DataSourceKind, title: String, text: String, done: Bool, action: String, enabled: Bool,
                                perform: @escaping () async -> Void) -> some View {
        Card(padding: 16, spacing: 8) {
            HStack(spacing: 12) {
                IconBadge(symbol: source.symbol, color: source.tint, size: 36).accessibilityHidden(true)
                Text(title).font(.headline).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            }
            Text(text).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if done {
                Label("Conectado", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(Palette.recoveryHigh)
                    .frame(maxWidth: .infinity, minHeight: 50)
            } else {
                Button { Task { await perform() } } label: { Text(action).fontWeight(.semibold).frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered).controlSize(.large)
                    .disabled(busy || !enabled)
            }
        }
        .animation(.snappy, value: done)
    }

    private var notifications: some View {
        OnboardingPage(symbol: "bell.badge.fill", color: Self.colors[4], title: "Avisos útiles, sin ruido",
                       text: "Como mucho 3 al día y nunca de noche.") {
            Card(spacing: 14) {
                SectionHeader(title: "Te avisamos")
                FactRow(symbol: "heart.fill", color: Palette.recoveryHigh, title: "Cuando tu recuperación está lista")
                FactRow(symbol: "bed.double.fill", color: Palette.sleep, title: "Cuando es hora de acostarte")
                FactRow(symbol: "exclamationmark.triangle.fill", color: Palette.recoveryMedium, title: "Si algo necesita tu atención",
                        text: "Como volver a conectar Google.")
                Button { Task { _ = await LocalNotifications.requestAuthorization() } } label: {
                    Text("Permitir avisos").fontWeight(.semibold).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    // MARK: Acciones

    private func run(_ work: () async throws -> Void) async {
        busy = true
        defer { busy = false }
        do {
            try await work()
            message = nil
            Haptics.success()
        } catch {
            message = error.localizedDescription
        }
    }

    private func saveProfile() async {
        var p = model.profile
        p.birthDate = LocalDate(birth, timeZone: .current)
        p.sex = sex
        p.heightCm = Double(heightText.replacingOccurrences(of: ",", with: "."))
        p.weightKg = Double(weightText.replacingOccurrences(of: ",", with: "."))
        let c = Calendar.current.dateComponents([.hour, .minute], from: wake)
        p.usualWakeMinutes = (c.hour ?? 7) * 60 + (c.minute ?? 0)
        await model.saveProfile(p)
    }
}

// MARK: - Piezas

/// Un paso: el símbolo en grande (la luz la pone el fondo), una frase y, en tarjetas, lo que hay que saber o hacer.
private struct OnboardingPage<Content: View>: View {
    var symbol: String
    var color: Color
    var title: String
    var text: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: Metrics.gap) {
                VStack(spacing: 6) {
                    Image(systemName: symbol).font(.system(size: 64, weight: .medium)).symbolRenderingMode(.hierarchical).foregroundStyle(color)
                        .frame(height: 72).padding(.bottom, 4).accessibilityHidden(true)
                    Text(title).font(.title.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                    Text(text).font(.body).foregroundStyle(Palette.textSecondary)
                }
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 12).padding(.top, 12).padding(.bottom, 10)
                content
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
    }
}

/// Una cosa que saber: su símbolo, qué es y, si hace falta, el detalle.
private struct FactRow: View {
    var symbol: String
    var color: Color = Palette.textPrimary
    var title: String
    var text: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: symbol, color: color, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline).foregroundStyle(Palette.textPrimary)
                if let text { Text(text).font(.subheadline).foregroundStyle(Palette.textSecondary) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

/// La esfera de «Hoy» con un día de muestra: lo primero que se ve de la app.
private struct WelcomeDial: View {
    var body: some View {
        GeometryReader { geo in
            let u = Swift.min(geo.size.width, geo.size.height) / 330
            ZStack {
                Dial(progress: 0.82, color: Palette.recoveryHigh, ticks: 200, major: 20, bezel: DialArc.recovery(.high)) { u in
                    DialCenter(title: "Recuperación", value: 82, suffix: "%", unit: u) {
                        Label(RecoveryZone.high.label, systemImage: RecoveryZone.high.symbol).foregroundStyle(Palette.recoveryHigh)
                    }
                    .offset(y: -58 * u)
                }
                SubDial(name: "Sueño", value: "91 %", note: "7 h 40", progress: 0.91, color: Palette.sleep, unit: u).offset(x: -61 * u, y: 61 * u)
                SubDial(name: "Carga", value: "9,4", note: "de 21", progress: 9.4 / 21, color: Palette.strain, ticks: 63,
                        target: (10.0 / 21)...(14.0 / 21), unit: u, delay: 0.25)
                    .offset(x: 61 * u, y: 61 * u)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
