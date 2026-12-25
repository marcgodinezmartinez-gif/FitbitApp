import SwiftUI
import MetricsKit
import Insights
import Store
import SyncKit

// MARK: - Perfil

/// «Perfil»: de dónde vienen tus datos y cuándo llegaron; debajo, lo que se puede cambiar y cómo se calcula cada métrica (doc. 11 §3).
struct ProfileView: View {
    @Environment(AppModel.self) private var model
    @State private var showSources = false
    @State private var showFaces = false
    @State private var showEditor = false

    var body: some View {
        AppForm {
            Section {
                Button { showSources = true } label: { DataStatus() }
                    .buttonStyle(.pressable)
                    .accessibilityHint("Abre las fuentes de datos")
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(TwinGlow(left: light(.googleHealth), right: light(.appleHealth)))
            }
            Section("Datos y privacidad") {
                NavigationLink { ProfileEditor() } label: { SettingRow(title: "Tus datos", symbol: "person.text.rectangle", value: proposals) }
                NavigationLink { SourcesView() } label: { SettingRow(title: "Fuentes de datos", symbol: "antenna.radiowaves.left.and.right") }
                NavigationLink { HowWeCalculateView() } label: { SettingRow(title: "Cómo calculamos", symbol: "function") }
                NavigationLink { PrivacyView() } label: { SettingRow(title: "Privacidad", symbol: "lock.shield") }
            }
            theApp
            demo
            about
        }
        .navigationTitle("Perfil")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(isPresented: $showSources) { SourcesView() }
        .navigationDestination(isPresented: $showFaces) { FacesView() }
        .navigationDestination(isPresented: $showEditor) { ProfileEditor() }
        .onAppear {
            if let screen = AppModel.screenshotScreen, screen == "faces" || screen == "face-editor" { showFaces = true }
            if AppModel.screenshotScreen == "my-data" { showEditor = true }
        }
    }

    private var theApp: some View {
        Section {
            NavigationLink { SettingsView() } label: { SettingRow(title: "Ajustes", symbol: "gearshape") }
            NavigationLink { CoachSettingsView() } label: {
                SettingRow(title: "Coach IA", symbol: "sparkles", value: model.settings.coachEnabled ? "Activado" : "Desactivado")
            }
            NavigationLink { FacesView() } label: { SettingRow(title: "Esferas del Apple Watch", symbol: "applewatch.watchface") }
        } header: {
            Text("La app")
        } footer: {
            Text("Diseña tus esferas (al estilo del Ultra, de recuperación, clásicas…) y llévalas al reloj.")
        }
    }

    private var demo: some View {
        Section {
            Toggle(isOn: Binding(get: { model.settings.demoMode }, set: { v in Task { await model.setDemoMode(v) } })) {
                SettingLabel(title: "Modo demostración", symbol: "wand.and.stars")
            }
            .switchTint()
        } footer: {
            Text("90 días de datos sintéticos para probar la app sin conectar nada. No toca tus datos reales.")
        }
    }

    private var about: some View {
        Section {
            LabeledContent("Versión", value: version)
            if let expiry = BuildExpiry.current {
                LabeledContent("Se abre hasta", value: Format.dayMonth(expiry.lastDay))
            }
            LabeledContent("Algoritmos", value: model.output?.algorithmVersion ?? AlgorithmParams.currentVersion)
        } footer: {
            Text("Recupera es una app personal de bienestar. No es un producto sanitario ni sustituye el consejo de un profesional.")
        }
    }

    /// Lo que la app ha aprendido de ti y espera que contestes.
    private var proposals: String? {
        let count = (model.hrMaxProposal == nil ? 0 : 1) + (model.sleepBaseProposal == nil ? 0 : 1)
        return count == 0 ? nil : count == 1 ? "1 propuesta" : "\(count) propuestas"
    }

    /// Cada fuente pone su luz; apagada, gris.
    private func light(_ source: DataSourceKind) -> Color { model.state(of: source) == .off ? Palette.textSecondary : source.tint }

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(v) (\(b))"
    }
}

/// Cómo está una fuente. Siempre con su palabra y su símbolo, además del color.
private enum SourceState {
    case connected, importing, expired, revoked, off, demo

    var label: String {
        switch self {
        case .connected: return "Conectado"
        case .importing: return "Trayendo el histórico"
        case .expired: return "Permiso caducado"
        case .revoked: return "Acceso retirado"
        case .off: return "Sin conectar"
        case .demo: return "Datos de ejemplo"
        }
    }

    var symbol: String {
        switch self {
        case .connected: return "checkmark"
        case .importing: return "arrow.down"
        case .expired, .revoked: return "exclamationmark"
        case .off: return "minus"
        case .demo: return "wand.and.stars"
        }
    }

    var color: Color {
        switch self {
        case .connected: return Palette.recoveryHigh
        case .importing: return Palette.textPrimary
        case .expired, .revoked: return Palette.recoveryMedium
        case .off, .demo: return Palette.textSecondary
        }
    }
}

private extension AppModel {
    /// La conexión de verdad, también en el modo demostración: es la que se arregla en «Fuentes de datos».
    func connectionState(of source: DataSourceKind) -> SourceState {
        guard source == .googleHealth else {
            guard settings.healthKitEnabled else { return .off }
            return historyRunning && history?.phase == .apple ? .importing : .connected
        }
        switch connection.googleStatus {
        case .disconnected: return .off
        case .needsReauth: return .expired
        case .revoked: return .revoked
        case .active:
            let isHistory = historyRunning && (history?.phase == .googleDaily || history?.phase == .googleMinutes)
            return importProgress != nil || isHistory ? .importing : .connected
        }
    }

    /// De dónde sale lo que se está viendo.
    func state(of source: DataSourceKind) -> SourceState { settings.demoMode ? .demo : connectionState(of: source) }

    /// Cuándo llegó lo último: de la Fitbit, cuando ella envió datos, que es lo que cuenta.
    func lastArrival(of source: DataSourceKind) -> Date? {
        source == .googleHealth ? connection.deviceLastSyncAt ?? connection.lastSuccessSyncAt : connection.healthKitLastImportAt
    }
}

/// La cabecera de «Perfil»: la Fitbit y el Watch, cada uno a un lado del iPhone, con lo último que ha llegado de cada uno y si va todo bien.
private struct DataStatus: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize

    private let sources: [DataSourceKind] = [.googleHealth, .appleHealth]

    var body: some View {
        let summary = self.summary
        VStack(spacing: 20) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(sources, id: \.self) { source in
                        HStack(spacing: 14) {
                            SourceMedal(source: source, state: model.state(of: source))
                            caption(source, alignment: .leading)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                picture
            }
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text(summary.title).font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary)
                    Chevron()
                }
                if let detail = summary.detail { Text(detail).font(.subheadline).foregroundStyle(Palette.textSecondary) }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.top, 18).padding(.bottom, 22)
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var picture: some View {
        ZStack(alignment: .top) {
            DottedLine().stroke(Palette.textSecondary.opacity(0.7), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, dash: [0.1, 8]))
                .frame(height: SourceMedal.size).padding(.horizontal, 60)
                .accessibilityHidden(true)
            HStack(alignment: .top, spacing: 0) {
                column(.googleHealth)
                Image(systemName: "iphone").font(.system(size: 24, weight: .medium)).foregroundStyle(Palette.textPrimary)
                    .frame(width: 52, height: 52)
                    .background { Medal(size: 52) }
                    .frame(maxWidth: .infinity, minHeight: SourceMedal.size)
                    .accessibilityHidden(true)
                column(.appleHealth)
            }
        }
    }

    private func column(_ source: DataSourceKind) -> some View {
        VStack(spacing: 8) {
            SourceMedal(source: source, state: model.state(of: source))
            caption(source, alignment: .center)
        }
        .frame(width: 124)
    }

    private func caption(_ source: DataSourceKind, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(source.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            Text(arrival(source)).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .multilineTextAlignment(alignment == .center ? .center : .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// Cuándo llegó lo último o, si no llega nada, por qué.
    private func arrival(_ source: DataSourceKind) -> String {
        let state = model.state(of: source)
        guard state == .connected || state == .importing else { return state.label }
        guard let date = model.lastArrival(of: source) else { return "Aún sin datos" }
        let hour = date.formatted(.dateTime.hour().minute())
        if Calendar.current.isDateInToday(date) { return "Hoy, \(hour)" }
        if Calendar.current.isDateInYesterday(date) { return "Ayer, \(hour)" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }

    /// Si va todo bien o, si no, qué falta.
    private var summary: (title: String, detail: String?) {
        if model.settings.demoMode { return ("Modo demostración", nil) }
        let fitbit = model.state(of: .googleHealth), watch = model.state(of: .appleHealth)
        if fitbit == .expired || fitbit == .revoked { return ("Vuelve a conectar la Fitbit", "Hasta entonces no llegará nada nuevo de ella") }
        if fitbit == .off, watch == .off { return ("Conecta tus datos", "De la Fitbit, del Apple Watch o de los dos") }
        if let p = model.importProgress { return ("Trayendo tus datos…", "\(p.phase) · \(Format.percent(p.fraction * 100))") }
        if model.isSyncing { return ("Sincronizando…", nil) }
        if model.syncMessage != nil { return ("Sincronización incompleta", "Toca para ver qué ha fallado") }
        // La Fitbit es la que cuenta el día entero; el Watch, si es lo único que hay.
        let last = model.lastArrival(of: fitbit == .off ? .appleHealth : .googleHealth)
        let isFresh = last.map(Calendar.current.isDateInToday) == true
        let history = model.historyRunning ? model.history.map { "Trayendo tu historial: paso \($0.step) de 4" } : nil
        return (isFresh ? "Todo al día" : "Sin datos nuevos hoy", history)
    }
}

/// El disco de un aparato, encima de la línea que lo une con el iPhone.
private struct Medal: View {
    var tint: Color?
    var size: CGFloat

    var body: some View {
        ZStack {
            Circle().fill(Palette.surface)
            if let tint { Circle().fill(tint.opacity(0.16)) }
            Circle().strokeBorder(Palette.hairline, lineWidth: 1)
        }
        .frame(width: size, height: size)
    }
}

/// Una fuente, con la marca de cómo está.
private struct SourceMedal: View {
    static let size: CGFloat = 68

    let source: DataSourceKind
    let state: SourceState
    @Environment(AppModel.self) private var model

    var body: some View {
        Image(systemName: source.symbol).font(.system(size: 28, weight: .semibold))
            .symbolEffect(.pulse, isActive: model.isSyncing && state != .off)
            .foregroundStyle(state == .off ? Palette.textSecondary : source.tint)
            .frame(width: Self.size, height: Self.size)
            .background { Medal(tint: state == .off ? nil : source.tint, size: Self.size) }
            .overlay(alignment: .bottomTrailing) {
                Image(systemName: state.symbol).font(.system(size: 10, weight: .heavy)).foregroundStyle(Palette.onColor)
                    .frame(width: 22, height: 22)
                    .background(state.color, in: Circle())
                    .background(Circle().fill(Palette.bg).padding(-3))
            }
            .accessibilityHidden(true)
    }
}

private struct DottedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return path
    }
}

// MARK: - Tus datos

/// Perfil físico: afecta a las zonas de FC, la necesidad de sueño y la edad fisiológica.
struct ProfileEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var draft = UserProfile()
    @State private var birth = Date(timeIntervalSince1970: 631_152_000)
    @State private var hasBirth = false
    @State private var wake = Date()
    @State private var sportsText = ""
    @State private var heightText = ""
    @State private var weightText = ""
    @State private var hrMaxText = ""
    /// Horas que necesitas, en minutos; 0, las de tu edad.
    @State private var sleepBase = 0
    @State private var waistText = ""
    @State private var answersQuestionnaire = false
    @State private var frequency: ActivityQuestionnaire.Frequency = .twoToThreeWeekly
    @State private var intensity: ActivityQuestionnaire.Intensity = .breathless
    @State private var duration: ActivityQuestionnaire.Duration = .from30to60
    @FocusState private var focus: Field?

    private enum Field: Hashable { case height, weight, sports, hrMax, waist }

    var body: some View {
        AppForm {
            Section { results }
            aboutYou
            sleep
            heart
            vo2
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("Tus datos")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Guardar") { save() }.disabled(edited == model.profile)
            }
        }
        .onAppear(perform: load)
    }

    /// Lo que sale de tus datos, al momento: se mueve según los cambias.
    private var results: some View {
        let need = SleepCalculator.baseNeed(profile: edited, date: today, params: .default)
        return VStack(spacing: 16) {
            AdaptiveRow(alignment: .top, spacing: 12) {
                result("Sueño que necesitas") { Quantity(minutes: need, size: 38) }
                result("Pulso máximo") { Quantity("\(usedHRMax)", unit: "lpm", size: 38) }
            }
            Text("Con ellos se calculan tus zonas, tu carga y tu sueño.").font(.subheadline).foregroundStyle(Palette.textSecondary)
                .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .animation(.snappy, value: need).animation(.snappy, value: usedHRMax)
        .listRowInsets(EdgeInsets())
        .listRowBackground(TwinGlow(left: Palette.sleep, right: Palette.strain))
    }

    private func result(_ name: String, @ViewBuilder figure: () -> some View) -> some View {
        VStack(spacing: 2) {
            figure()
            Text(name).font(.footnote).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Apartados

    private var aboutYou: some View {
        Section("Sobre ti") {
            Toggle(isOn: $hasBirth.animation()) { SettingLabel(title: "Indicar fecha de nacimiento", symbol: "birthday.cake") }.switchTint()
            if hasBirth {
                DatePicker(selection: $birth, displayedComponents: .date) { SettingLabel(title: "Nacimiento", symbol: "calendar") }
            }
            Picker(selection: $draft.sex) {
                Text("Hombre").tag(Sex.male)
                Text("Mujer").tag(Sex.female)
                Text("Prefiero no decirlo").tag(Sex.unspecified)
            } label: {
                SettingLabel(title: "Sexo", symbol: "person.fill")
            }
            numberField(.height, "Altura", unit: "cm", symbol: "figure.stand", text: $heightText)
            numberField(.weight, "Peso", unit: "kg", symbol: "scalemass.fill", text: $weightText)
            fieldRow(.sports, "Deportes", symbol: "figure.run") {
                TextField("separados por comas", text: $sportsText)
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    .focused($focus, equals: .sports)
                    .accessibilityLabel("Deportes, separados por comas")
            }
        }
    }

    private var sleep: some View {
        Section {
            DatePicker(selection: $wake, displayedComponents: .hourAndMinute) {
                SettingLabel(title: "Hora habitual de despertar", symbol: "alarm.fill", tint: Palette.sleep)
            }
            Picker(selection: $sleepBase) {
                Text("\(Format.duration(minutes: recommendedSleep)) (tu edad)").tag(0)
                ForEach(Array(stride(from: 360, through: 600, by: 15)), id: \.self) { m in
                    Text(Format.duration(minutes: Double(m))).tag(m)
                }
            } label: {
                SettingLabel(title: "Horas que necesitas", symbol: "bed.double.fill", tint: Palette.sleep)
            }
            SleepBaseProposalView { p in
                sleepBase = Int(p.minutes)
                draft.sleepBaseOverrideMin = p.minutes
            }
        } header: {
            Text("Sueño")
        } footer: {
            Text("Las de un día normal: la app les suma lo que pidan la carga de ayer y el sueño que arrastres. Si te levantas bien y siempre te sale deuda, bájalas.")
        }
    }

    private var heart: some View {
        Section {
            // Vacío, enseña en gris la que se está usando.
            numberField(.hrMax, "FC máxima", unit: "lpm", symbol: "heart.fill", tint: Palette.strain, text: $hrMaxText, placeholder: "\(usedHRMax)")
            if isHRMaxIgnored { OutcomeLine(text: "Tiene que estar entre 120 y 230 lpm: esta no se usa.", tone: .notice) }
            HRMaxProposalView { p in
                hrMaxText = ""
                draft.observedHRMaxConfirmed = Double(p.bpm)
            }
            if let used = draft.observedHRMaxConfirmed, edited.hrMaxOverride == nil {
                Button { forgetObserved(used) } label: { SettingLabel(title: "Volver a la de tu edad", symbol: "arrow.uturn.backward") }
            }
        } header: {
            Text("Frecuencia cardiaca")
        } footer: {
            Text("Se usa \(HRMaxProposal.origin(profile: edited, on: today)). Ponla aquí si la conoces por una prueba de esfuerzo. Si en dos entrenos pasas de ella, te propondré otra.")
        }
    }

    private var vo2: some View {
        Section {
            numberField(.waist, "Perímetro de cintura", unit: "cm", symbol: "ruler", text: $waistText)
            Toggle(isOn: $answersQuestionnaire.animation()) {
                SettingLabel(title: "Responder el cuestionario de actividad", symbol: "checklist")
            }
            .switchTint()
            if answersQuestionnaire {
                question("¿Con qué frecuencia haces ejercicio?", $frequency, options: ActivityQuestionnaire.Frequency.allCases, label: \.label)
                question("¿Cuánto te esfuerzas?", $intensity, options: ActivityQuestionnaire.Intensity.allCases, label: \.label)
                question("¿Cuánto dura cada sesión?", $duration, options: ActivityQuestionnaire.Duration.allCases, label: \.label)
            }
        } header: {
            Text("VO₂ máx. sin ejercicio (opcional)")
        } footer: {
            Text("Para estimarlo con el modelo del estudio HUNT si no llega del Apple Watch ni de Google. Hacen falta también tu fecha de nacimiento y tu sexo. Mide la cintura a la altura del ombligo, al final de una espiración.")
        }
    }

    // MARK: Filas

    /// El nombre y lo que escribes, que con la letra muy grande va debajo. Se escribe tocando en cualquier punto de la fila.
    private func fieldRow(_ field: Field, _ title: String, symbol: String, tint: Color = Palette.textPrimary,
                          @ViewBuilder input: () -> some View) -> some View {
        AdaptiveRow(alignment: .center) {
            // El campo ya lleva su nombre para VoiceOver.
            SettingLabel(title: title, symbol: symbol, tint: tint).accessibilityHidden(true)
            Spacer(minLength: 8)
            input()
        }
        .contentShape(Rectangle())
        .onTapGesture { focus = field }
    }

    private func numberField(_ field: Field, _ title: String, unit: String, symbol: String, tint: Color = Palette.textPrimary,
                             text: Binding<String>, placeholder: String = "—") -> some View {
        fieldRow(field, title, symbol: symbol, tint: tint) {
            HStack(spacing: 6) {
                TextField(placeholder, text: text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .focused($focus, equals: field)
                    .accessibilityLabel("\(title) (\(unit))")
                Text(unit).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
            }
            .frame(maxWidth: typeSize.isAccessibilitySize ? .infinity : 104)
        }
    }

    /// La pregunta y, debajo, lo que has contestado: al lado no caben, y en un selector de iOS quedarían descolocadas.
    private func question<Answer: Hashable>(_ title: String, _ selection: Binding<Answer>, options: [Answer],
                                            label: KeyPath<Answer, String>) -> some View {
        Menu {
            Picker(title, selection: selection) {
                ForEach(options, id: \.self) { Text($0[keyPath: label]).tag($0) }
            }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.footnote).foregroundStyle(Palette.textSecondary)
                    Text(selection.wrappedValue[keyPath: label]).foregroundStyle(Palette.textPrimary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: "chevron.up.chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
    }

    // MARK: Lo que hay escrito

    private func number(_ text: String) -> Double? {
        Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
    }

    private func text(_ value: Double?) -> String {
        value.map { $0 == $0.rounded() ? String(Int($0)) : Format.decimal($0) } ?? ""
    }

    private var today: LocalDate { LocalDate(Date(), utcOffsetSeconds: TimeZone.current.secondsFromGMT()) }

    private var recommendedSleep: Double { SleepCalculator.recommendedNeed(age: edited.age(on: today), params: .default) }

    private var usedHRMax: Int { Int(StrainCalculator.hrMax(profile: edited, on: today).rounded()) }

    /// Has escrito una que no puede ser. Mientras la escribes no se dice: «18» va camino de ser 185.
    private var isHRMaxIgnored: Bool { focus != .hrMax && number(hrMaxText) != nil && edited.hrMaxOverride == nil }

    /// Vuelve a la de tu edad y no propone otra hasta que pases de lo que ya has visto. El botón solo sale con el campo vacío, así que la
    /// que hubiera puesta a mano también se quita: si no, seguiría mandando ella.
    private func forgetObserved(_ bpm: Double) {
        draft.observedHRMaxConfirmed = nil
        draft.hrMaxOverride = nil
        hrMaxText = ""
        model.updateSettings { $0.dismissedHRMax = max($0.dismissedHRMax ?? 0, bpm) }
        var saved = model.profile
        saved.observedHRMaxConfirmed = nil
        saved.hrMaxOverride = nil
        Task { await model.saveProfile(saved) }
    }

    private func load() {
        draft = AppModel.screenshotScreen == nil ? model.profile : model.displayProfile
        if let b = draft.birthDate {
            hasBirth = true
            birth = b.startDate(utcOffsetSeconds: TimeZone.current.secondsFromGMT()).addingTimeInterval(12 * 3600)
        }
        let cal = Calendar.current
        wake = cal.date(bySettingHour: draft.usualWakeMinutes / 60, minute: draft.usualWakeMinutes % 60, second: 0, of: Date()) ?? Date()
        sportsText = draft.sports.joined(separator: ", ")
        heightText = text(draft.heightCm)
        weightText = text(draft.weightKg)
        hrMaxText = text(draft.hrMaxOverride)
        sleepBase = Int(draft.sleepBaseOverrideMin ?? 0)
        waistText = text(draft.waistCm)
        if let q = draft.activityQuestionnaire {
            answersQuestionnaire = true
            frequency = q.frequency
            intensity = q.intensity
            duration = q.duration
        }
    }

    /// Tus datos con lo que has escrito.
    private var edited: UserProfile {
        var p = draft
        p.birthDate = hasBirth ? LocalDate(birth, timeZone: .current) : nil
        let c = Calendar.current.dateComponents([.hour, .minute], from: wake)
        p.usualWakeMinutes = (c.hour ?? 7) * 60 + (c.minute ?? 0)
        p.sports = sportsText.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        p.heightCm = number(heightText)
        p.weightKg = number(weightText)
        // Fuera de estos límites es un error al escribir, y con él las zonas no tendrían sentido.
        p.hrMaxOverride = number(hrMaxText).flatMap { (120...230).contains($0) ? $0 : nil }
        p.sleepBaseOverrideMin = sleepBase == 0 ? nil : Double(sleepBase)
        p.waistCm = number(waistText)
        p.activityQuestionnaire = answersQuestionnaire
            ? ActivityQuestionnaire(frequency: frequency, intensity: intensity, duration: duration) : nil
        return p
    }

    private func save() {
        focus = nil
        let p = edited
        Task {
            await model.saveProfile(p)
            Haptics.success()
        }
    }
}

// MARK: - Fuentes de datos

/// Fuentes de datos: estado de cada una, preferencia de FC y cómo se evitan duplicados (RF-FUS-07/10, RF-CON-09).
struct SourcesView: View {
    @Environment(AppModel.self) private var model
    /// Las que se están conectando: conectar una no impide conectar la otra.
    @State private var working: Set<DataSourceKind> = []
    /// Cómo ha ido la última conexión: se cuenta junto a su aparato.
    @State private var outcome: (source: DataSourceKind, text: String, tone: OutcomeLine.Tone)?
    @State private var confirmDisconnect = false

    var body: some View {
        AppForm {
            if model.settings.demoMode {
                Section {
                    Label("En el modo demostración no se sincroniza nada. Estas son tus conexiones de verdad.", systemImage: "wand.and.stars")
                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                        .listRowBackground(Color.clear)
                }
            }
            fitbit
            watch
            both
            HistoryImportSection()
            Section {
                NavigationLink { SyncLogView() } label: { SettingRow(title: "Registro de sincronización", symbol: "list.bullet") }
            }
        }
        .navigationTitle("Fuentes de datos")
        .navigationBarTitleDisplayMode(.inline)
    }

    // MARK: Cada aparato

    private var fitbit: some View {
        Section {
            SourceHeader(source: .googleHealth, service: "Google Health", state: model.connectionState(of: .googleHealth))
            if let p = model.importProgress, model.connection.googleStatus == .active {
                VStack(alignment: .leading, spacing: 8) {
                    DataRow(name: "Últimos 6 meses · \(p.phase)", value: Format.percent(p.fraction * 100))
                    ProgressMeter(progress: p.fraction, color: Palette.accent)
                }
                .padding(.vertical, 4)
            }
            if !fitbitFacts.isEmpty { SourceFacts(facts: fitbitFacts) }
            if let error = model.connection.lastError { OutcomeLine(text: error, tone: .failure) }
            fitbitConnection
            if let outcome, outcome.source == .googleHealth { OutcomeLine(text: outcome.text, tone: outcome.tone) }
            Link(destination: URL(string: "https://www.fitbit.com/in-app/today")!) {
                SettingLabel(title: "Abrir Google Health", symbol: "arrow.up.right")
            }
            if model.googleAvailable, model.connection.googleStatus == .active { disconnectGoogle }
        } footer: {
            Text("Aporta sueño con fases, VFC, FC en reposo y de todo el día, SpO₂, respiración, temperatura, pasos y actividades.")
        }
    }

    private var fitbitFacts: [SourceFacts.Fact] {
        let c = model.connection
        return [
            c.deviceLastSyncAt.map { .init(name: "La pulsera sincronizó", value: Self.ago($0)) },
            c.lastSuccessSyncAt.map { .init(name: "Última descarga", value: Self.ago($0)) },
            c.deviceBattery.map { .init(name: "Batería", value: "\($0) %") },
        ].compactMap { $0 }
    }

    @ViewBuilder
    private var fitbitConnection: some View {
        if !model.googleAvailable {
            OutcomeLine(text: "Falta configurar el cliente OAuth de Google en la compilación (GOOGLE_IOS_CLIENT_ID).", tone: .notice)
        } else if model.connection.googleStatus == .active {
            Button { Task { await model.sync(.pull) } } label: {
                HStack(spacing: 8) {
                    SettingLabel(title: model.isSyncing ? "Sincronizando…" : "Sincronizar ahora", symbol: "arrow.clockwise")
                    Spacer(minLength: 8)
                    if model.isSyncing { ProgressView() }
                }
            }
        } else {
            let title = model.connection.googleStatus == .needsReauth ? "Volver a conectar" : "Conectar Google Health"
            connectButton(title, .googleHealth) { await connectGoogle() }.disabled(working.contains(.googleHealth))
        }
    }

    private var disconnectGoogle: some View {
        Button(role: .destructive) { confirmDisconnect = true } label: {
            SettingLabel(title: "Desconectar Google Health", symbol: "minus.circle", isDestructive: true)
        }
        .confirmationDialog("¿Desconectar Google Health?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
            Button("Desconectar", role: .destructive) {
                outcome = nil
                Task { await model.disconnectGoogle() }
            }
        } message: {
            Text("Se revoca el acceso en Google y se borran los tokens. Tus datos ya descargados se quedan en el iPhone.")
        }
    }

    private var watch: some View {
        Section {
            SourceHeader(source: .appleHealth, service: "Apple Health", state: model.connectionState(of: .appleHealth))
            if let d = model.connection.healthKitLastImportAt { SourceFacts(facts: [.init(name: "Última importación", value: Self.ago(d))]) }
            if model.settings.healthKitEnabled, let error = model.appleSyncError { OutcomeLine(text: error, tone: .failure) }
            if !model.settings.healthKitEnabled {
                connectButton("Conectar Apple Health", .appleHealth) { await connectApple() }.disabled(working.contains(.appleHealth) || !model.healthKit.isAvailable)
            }
            if let outcome, outcome.source == .appleHealth { OutcomeLine(text: outcome.text, tone: outcome.tone) }
            if model.settings.healthKitEnabled {
                Button(role: .destructive) {
                    outcome = nil
                    model.disconnectAppleHealth()
                } label: {
                    SettingLabel(title: "Desactivar Apple Health", symbol: "minus.circle", isDestructive: true)
                }
            }
        } footer: {
            Text("Aporta tus carreras: ruta, ritmo, parciales, cadencia, potencia, FC cada pocos segundos y de recuperación, y VO₂ máx. Si no llegan, revisa Salud › Compartir › Apps › Recupera.")
        }
    }

    private func connectButton(_ title: String, _ source: DataSourceKind, action: @escaping () async -> Void) -> some View {
        Button { Task { await action() } } label: {
            HStack(spacing: 8) {
                if working.contains(source) { ProgressView() }
                Text(title)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.primary).controlSize(.large)
        .padding(.vertical, 6)
        .fullWidthSeparator()
    }

    // MARK: Si llevas los dos

    private var both: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                SettingLabel(title: "FC en entrenamientos del Watch", detail: "De cuál se toma si llevas los dos",
                             symbol: "heart.fill", tint: Palette.strain)
                Picker("FC en entrenamientos del Watch", selection: Binding(get: { model.settings.hrWorkoutPriority },
                                                                           set: { model.setWorkoutPulse($0) })) {
                    Text("Apple Watch").tag("apple_watch")
                    Text("Fitbit Air").tag("fitbit_air")
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 4)
            if let agreement = model.output?.agreementSummary { AgreementRow(agreement: agreement) }
        } header: {
            Text("Cómo evitamos duplicados")
        } footer: {
            Text("Una carrera con los dos es una sola actividad: distancia y ritmo del Watch, la FC que elijas y la carga contada una vez. Lo que Google Health importa de Apple Health se descarta.")
        }
    }

    private static func ago(_ date: Date) -> String { date.formatted(.relative(presentation: .named)) }

    private func connectGoogle() async {
        working.insert(.googleHealth)
        defer { working.remove(.googleHealth) }
        do {
            try await model.connectGoogle()
            let rest = model.history?.isComplete == true ? "" : " Importando tu historial…"
            outcome = (.googleHealth, "Google Health conectado." + rest, .good)
            Haptics.success()
        } catch {
            outcome = (.googleHealth, error.localizedDescription, .failure)
        }
    }

    private func connectApple() async {
        working.insert(.appleHealth)
        defer { working.remove(.appleHealth) }
        do {
            try await model.connectAppleHealth()
            outcome = (.appleHealth, "Apple Health conectado.", .good)
            Haptics.success()
        } catch {
            outcome = (.appleHealth, error.localizedDescription, .failure)
        }
    }
}

/// La cabecera de la tarjeta de un aparato: cuál es, por dónde llegan sus datos y cómo está.
private struct SourceHeader: View {
    let source: DataSourceKind
    let service: String
    let state: SourceState

    var body: some View {
        AdaptiveRow(alignment: .center, spacing: 12) {
            IconBadge(symbol: source.symbol, color: source.tint, size: 46).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.label).font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                Text(service).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 8)
            Pill(text: state.label, symbol: state.symbol, color: state.color)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
        .fullWidthSeparator()
    }
}

/// Los datos de una conexión, juntos en una sola fila de la tarjeta.
private struct SourceFacts: View {
    struct Fact: Identifiable {
        var name: String
        var value: String
        var id: String { name }
    }

    let facts: [Fact]

    var body: some View {
        VStack(spacing: 10) { ForEach(facts) { DataRow(name: $0.name, value: $0.value) } }.padding(.vertical, 4)
    }
}

/// Cuánto se separa el pulso del Watch del de la Fitbit en tus carreras: el punto, de media; la banda, casi siempre.
private struct AgreementRow: View {
    let agreement: HRAgreement

    var body: some View {
        let low = min(agreement.loaLow, agreement.loaHigh), high = max(agreement.loaLow, agreement.loaHigh)
        // El cero, en el centro: a la izquierda, el Watch marca menos; a la derecha, más.
        let reach = max(6, abs(low), abs(high)) * 1.25
        let minutes = Format.thousands(Double(agreement.minutes))
        let range = "entre \(Format.signed(low, digits: 1)) y \(Format.signed(high, digits: 1)) lpm"
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            ScaleMeter(value: agreement.bias, domain: -reach...reach, band: low...high, mark: (0, "iguales"))
            Text("En tus últimas carreras (\(minutes) min comparados). El 95 % de los minutos, \(range).")
                .font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var title: String {
        guard abs(agreement.bias) >= 0.05 else { return "De media, los dos marcan lo mismo" }
        return "El Watch marca de media \(Format.decimal(abs(agreement.bias))) lpm \(agreement.bias > 0 ? "más" : "menos") que la Fitbit"
    }
}

/// Historial completo: todo lo anterior a la primera importación, de las dos fuentes, hacia atrás y en segundo plano.
struct HistoryImportSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            if let h = model.history {
                if h.isComplete {
                    OutcomeLine(text: h.oldestData == nil && h.workouts == 0 ? "Nada anterior que importar" : "Completo", tone: .good)
                } else {
                    progress(h)
                }
                let facts = Self.facts(h)
                if !facts.isEmpty { SourceFacts(facts: facts) }
                if let e = h.lastError, !h.isComplete { OutcomeLine(text: e, tone: .notice).lineLimit(3) }
                if !h.isComplete && !model.historyRunning {
                    Button { model.continueHistoryImport() } label: { SettingLabel(title: "Continuar ahora", symbol: "arrow.down.circle") }
                }
            } else {
                Text("Empieza cuando termine la primera importación.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        } header: {
            Text("Historial completo")
        } footer: {
            Text("Trae de la Fitbit y del Apple Watch todo lo anterior a los últimos 6 meses y recalcula tus métricas del pasado. Avanza con la app abierta y por la noche, mientras el iPhone se carga; si la cierras, sigue donde se quedó.")
        }
        .task { await model.loadHistoryState() }
    }

    private func progress(_ h: HistoryImportState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(h.phaseLabel).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if model.historyRunning { ProgressView().controlSize(.small) }
                Text("Paso \(h.step) de 4").font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            ProgressMeter(progress: h.fraction, color: Palette.accent)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private static func facts(_ h: HistoryImportState) -> [SourceFacts.Fact] {
        [
            h.oldestData.map { .init(name: "Datos desde", value: $0.formatted(.dateTime.month(.wide).year())) },
            h.workouts > 0 ? .init(name: "Entrenamientos antiguos", value: Format.thousands(Double(h.workouts))) : nil,
        ].compactMap { $0 }
    }
}

/// Últimas sincronizaciones con su resultado y los avisos no fatales (datos secundarios que fallaron, puntos ilegibles).
struct SyncLogView: View {
    @Environment(AppModel.self) private var model
    /// `nil` hasta leerlas: si no, se vería un momento que no hay ninguna.
    @State private var entries: [SyncLogEntry]?

    var body: some View {
        AppForm {
            Section {
                ForEach(Array((entries ?? []).enumerated()), id: \.offset) { _, e in SyncLogRow(entry: e) }
            }
        }
        .overlay {
            if entries?.isEmpty == true {
                ContentUnavailableView("Aún no hay sincronizaciones registradas", systemImage: "clock.arrow.circlepath")
            }
        }
        .navigationTitle("Registro")
        .navigationBarTitleDisplayMode(.inline)
        .task { entries = (try? model.db?.recentSyncLog(limit: 40)) ?? [] }
    }
}

private struct SyncLogRow: View {
    let entry: SyncLogEntry

    private var isOK: Bool { entry.status == "ok" }

    var body: some View {
        let origin = Self.origin(entry.source)
        HStack(alignment: .top, spacing: 12) {
            IconBadge(symbol: origin.symbol, color: origin.tint, size: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                AdaptiveRow {
                    Text(origin.name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 8)
                    Text(entry.startedAt.formatted(date: .abbreviated, time: .shortened)).font(.footnote).monospacedDigit()
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Image(systemName: isOK ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(!isOK ? Palette.recoveryLow : entry.error == nil ? Palette.recoveryHigh : Palette.recoveryMedium)
                        .accessibilityHidden(true)
                    Text("\(isOK ? "Correcta" : "Con error") · \(Self.kind(entry.kind)) · \(Format.thousands(Double(entry.records))) registros")
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = entry.error { Text(error).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
            .font(.footnote)
            .foregroundStyle(Palette.textSecondary)
        }
        .padding(.vertical, 2)
    }

    private static func origin(_ s: String) -> (name: String, symbol: String, tint: Color) {
        switch s {
        case "google_health": return ("Google Health", DataSourceKind.googleHealth.symbol, DataSourceKind.googleHealth.tint)
        case "apple_health": return ("Apple Health", DataSourceKind.appleHealth.symbol, DataSourceKind.appleHealth.tint)
        case "history": return ("Historial completo", "clock.arrow.circlepath", Palette.textPrimary)
        default: return ("Cálculo de métricas", "function", Palette.textPrimary)
        }
    }

    private static func kind(_ k: String) -> String {
        switch k {
        case "backfill": return "importación inicial"
        case "open": return "al abrir"
        case "pull": return "manual"
        case "background": return "en segundo plano"
        case "nightly": return "nocturna"
        case "healthKitDelivery": return "aviso de Salud"
        case "apple": return "entrenamientos del Watch"
        case "googleDaily": return "noches y entrenamientos de la Fitbit"
        case "googleMinutes": return "FC y pasos por minuto"
        case "metrics": return "métricas del pasado"
        default: return k
        }
    }
}

// MARK: - Ajustes

/// Ajustes generales: tema, avisos y horas de silencio.
struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    @State private var areAllowed = false

    private struct Notice: Identifiable {
        let id: String
        var name: String
        var detail: String? = nil
        var symbol: String
        var tint: Color = Palette.textPrimary
    }

    private static let daily = [
        Notice(id: "NOT-01", name: "Recuperación lista", symbol: "bolt.heart.fill", tint: Palette.recoveryHigh),
        Notice(id: "NOT-02", name: "Hora de acostarse", symbol: "bed.double.fill", tint: Palette.sleep),
        Notice(id: "NOT-03", name: "Carga objetivo alcanzada", symbol: "flame.fill", tint: Palette.strain),
    ]
    private static let unusual = [
        Notice(id: "NOT-04", name: "Vitales fuera de tu rango", symbol: "heart.text.square"),
        Notice(id: "NOT-09", name: "Estrés alto sostenido", symbol: "waveform.path.ecg", tint: Palette.stress),
        Notice(id: "NOT-06", name: "Sin datos en 24 h", symbol: "antenna.radiowaves.left.and.right"),
    ]
    private static let training = [
        Notice(id: "NOT-12", name: "Carrera del Apple Watch importada", symbol: "figure.run", tint: Palette.strain),
        Notice(id: "NOT-05", name: "Informe semanal listo", symbol: "calendar"),
        Notice(id: "NOT-11", name: "Revisión del plan semanal", detail: "Los viernes", symbol: "checklist"),
    ]

    var body: some View {
        AppForm {
            Section("Apariencia") {
                VStack(alignment: .leading, spacing: 12) {
                    SettingLabel(title: "Tema", symbol: "circle.lefthalf.filled")
                    Picker("Tema", selection: Binding(get: { model.settings.theme }, set: { v in model.updateSettings { $0.theme = v } })) {
                        Text("Oscuro").tag(AppSettings.Theme.dark)
                        Text("Claro").tag(AppSettings.Theme.light)
                        Text("Como iOS").tag(AppSettings.Theme.system)
                    }
                    .pickerStyle(.segmented)
                }
                .padding(.vertical, 4)
            }
            Section("Avisos de cada día") { notices(Self.daily) }
            Section("Avisos si algo no es lo normal") { notices(Self.unusual) }
            Section("Avisos de tus carreras y tu semana") { notices(Self.training) }
            Section {
                Toggle(isOn: Binding(get: { model.settings.lockscreenShowsValues },
                                     set: { v in model.updateSettingsEverywhere { $0.lockscreenShowsValues = v } })) {
                    SettingLabel(title: "Cifras en la pantalla de bloqueo", detail: "En los avisos y los widgets", symbol: "lock.iphone")
                }
                .switchTint()
                Button { Task { await allowNotifications() } } label: {
                    SettingLabel(title: "Permitir avisos", symbol: "bell.badge")
                }
                if areAllowed { OutcomeLine(text: "Los avisos están permitidos.", tone: .good) }
            } footer: {
                Text("Como mucho 3 al día. De 22:30 a 7:00 solo suenan la recuperación, la hora de acostarse y los críticos. Casi todos salen cuando la app sincroniza, abierta o en segundo plano.")
            }
        }
        .navigationTitle("Ajustes")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// iOS solo pregunta una vez: si ya habías dicho que no, se cambia en sus ajustes.
    private func allowNotifications() async {
        if await LocalNotifications.wasDenied() {
            if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
        } else if await LocalNotifications.requestAuthorization() {
            withAnimation { areAllowed = true }
            Haptics.success()
        }
    }

    private func notices(_ list: [Notice]) -> some View {
        ForEach(list) { n in
            Toggle(isOn: Binding(get: { model.settings.isOn(n.id) }, set: { v in model.updateSettings { $0.notifications[n.id] = v } })) {
                SettingLabel(title: n.name, detail: n.detail, symbol: n.symbol, tint: n.tint)
            }
            .switchTint()
        }
    }
}

// MARK: - Privacidad

/// Privacidad: qué sale del iPhone, exportar, borrar todo y copia de iCloud (doc. 12).
struct PrivacyView: View {
    @Environment(AppModel.self) private var model
    @State private var archive: URL?
    @State private var exporting = false
    @State private var exportError: String?
    @State private var confirmWipe = false

    var body: some View {
        AppForm {
            Section { promise }
            Section("Solo salen del iPhone hacia") {
                SettingLabel(title: "Google", detail: "Para descargar tus datos", symbol: "arrow.down.circle")
                SettingLabel(title: "El proveedor de IA que elijas",
                             detail: model.settings.coachEnabled ? "Porque tienes activado el Coach" : "Solo si activas el Coach", symbol: "sparkles")
                SettingLabel(title: "Open-Meteo", detail: "Para el tiempo: la ciudad de tu carrera y, si una esfera lo enseña, dónde está el reloj", symbol: "cloud.sun")
            }
            exportSection
            Section {
                Toggle(isOn: Binding(get: { !model.settings.excludeFromICloudBackup }, set: { v in model.setExcludedFromBackup(!v) })) {
                    SettingLabel(title: "Incluir en la copia de iCloud", symbol: "icloud")
                }
                .switchTint()
            } footer: {
                Text("Si cambias de iPhone, las noches y las carreras se vuelven a descargar; el diario, el plan, los ajustes y el Coach solo vuelven si están en la copia. Google y la clave de la IA habrá que ponerlos otra vez.")
            }
            Section {
                Button(role: .destructive) { confirmWipe = true } label: {
                    SettingLabel(title: "Borrar todos los datos", symbol: "trash", isDestructive: true)
                }
                .confirmationDialog("¿Borrar todos los datos de Recupera?", isPresented: $confirmWipe, titleVisibility: .visible) {
                    Button("Borrar todo", role: .destructive) { Task { await model.wipeAll() } }
                }
            } footer: {
                Text("Desconecta Google Health, borra la base de datos, las claves del Llavero y la información de los widgets. No se puede deshacer.")
            }
        }
        .navigationTitle("Privacidad")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var promise: some View {
        VStack(spacing: 14) {
            IconBadge(symbol: "lock.shield", color: Palette.recoveryHigh, size: 72).accessibilityHidden(true)
            VStack(spacing: 4) {
                Text("Tus datos se quedan aquí").font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                Text("Se guardan solo en este iPhone, cifrados por iOS. No hay servidor ni cuentas.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .listRowInsets(EdgeInsets())
        .listRowBackground(Glow(color: Palette.recoveryHigh, strength: 0.8))
    }

    private var exportSection: some View {
        Section {
            if let archive {
                ShareLink(item: archive) {
                    SettingLabel(title: "Compartir la exportación", detail: "El archivo ya está listo", symbol: "square.and.arrow.up")
                }
            } else if exporting {
                HStack(spacing: 12) {
                    ProgressView().frame(width: 32, height: 32)
                    Text("Preparando el archivo…").foregroundStyle(Palette.textSecondary)
                }
            } else {
                Button { Task { await export() } } label: {
                    SettingLabel(title: "Exportar mis datos", detail: "En un archivo .zip", symbol: "square.and.arrow.up")
                }
            }
            if let exportError { OutcomeLine(text: exportError, tone: .failure) }
        } footer: {
            Text("Todo lo que guarda la app: pulso, noches, carreras con su ruta, diario, ajustes y charlas con el Coach.")
        }
    }

    private func export() async {
        exporting = true
        defer { exporting = false }
        exportError = nil
        do { archive = try await model.exportArchive() } catch { exportError = error.localizedDescription }
    }
}

// MARK: - Cómo calculamos

/// «Cómo calculamos»: cada métrica en una frase y, al tocarla, la cuenta entera, con las mismas cifras que usa la app (RNF-ACC-07).
struct HowWeCalculateView: View {
    @Environment(AppModel.self) private var model
    /// El primero, abierto: así se ve que los demás también se abren.
    @State private var open: Set<String> = ["Recuperación"]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                Text("Cada métrica, en una frase. Tócala para ver la cuenta.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4)
                ForEach(CalculationTopic.all(sex: model.displayProfile.sex)) { topic in
                    TopicCard(topic: topic, isOpen: open.contains(topic.id)) {
                        withAnimation(.snappy) { open.formSymmetricDifference([topic.id]) }
                        Haptics.selection()
                    }
                }
                Callout(symbol: "exclamationmark.bubble", title: "Límites", message: "Son sensores de muñeca y estimaciones de bienestar: pueden fallar con la pulsera floja, frío o movimiento. No diagnostican nada. Si te encuentras mal, consulta a un profesional sanitario.")
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Cómo calculamos")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CalculationTopic: Identifiable {
    /// Una parte de la mezcla, de 0 a 1.
    struct Part: Identifiable {
        var name: String
        var share: Double
        var id: String { name }
    }

    /// Lo que pone cada aparato.
    struct Source: Identifiable {
        var kind: DataSourceKind
        var gives: String
        var id: DataSourceKind { kind }
    }

    var title: String
    var symbol: String
    var color: Color = Palette.textPrimary
    var idea: String
    var parts: [Part] = []
    var sources: [Source] = []
    var formula: [String] = []
    var points: [String]
    var id: String { title }

    /// Con los parámetros de los algoritmos, para que lo que se explica sea lo que se calcula.
    static func all(sex: Sex) -> [CalculationTopic] {
        let p = AlgorithmParams.default
        return [recovery(p), strain(p, sex: sex), sleep(p), stress(p), vo2(p, sex: sex), fusion(p)]
    }

    private static func recovery(_ p: AlgorithmParams) -> CalculationTopic {
        let r = p.recovery, b = p.baseline
        let usual = Format.percent(100 * Stats.normalCDF(-r.c0 / r.sInitial))
        return CalculationTopic(
            title: "Recuperación", symbol: "heart.circle", color: Palette.recoveryHigh,
            idea: "Cómo ha ido tu noche comparada con tus últimas \(b.shortWindow).",
            parts: [Part(name: "VFC", share: r.wHrv), Part(name: "FC en reposo", share: r.wRhr), Part(name: "Sueño", share: r.wSleep)],
            formula: ["C = \(n(r.wHrv)) × VFC + \(n(r.wRhr)) × FC en reposo + \(n(r.wSleep)) × sueño − \(n(r.wPenalties)) × avisos",
                      "Recuperación = 100 × Φ((C + \(n(-r.c0))) ÷ s)"],
            points: ["Cada medida cuenta por lo lejos que queda de tu mediana.",
                     "Los avisos son la respiración y la temperatura, si suben, y la SpO₂, si baja: solo restan.",
                     "Φ es la curva normal y s, lo que suele variar tu mezcla. Una noche corriente da cerca de un \(usual).",
                     "Desde \(Int(r.zones.high)) es alta y hasta \(Int(r.zones.low)), baja. Necesita \(b.minNights) noches para empezar y \(b.fullNights) para tener toda la confianza."])
    }

    private static func strain(_ p: AlgorithmParams, sex: Sex) -> CalculationTopic {
        let s = p.strain, k = p.banisterCoefficients(for: sex)
        return CalculationTopic(
            title: "Carga", symbol: "flame", color: Palette.strain,
            idea: "Cuánto ha trabajado tu corazón en todo el día, de 0 a 21.",
            formula: ["x = (FC − reposo) ÷ (máxima − reposo)",
                      "Cada minuto suma x × \(n(k.a)) × e^(\(n(k.b)) × x)",
                      "Carga = 21 × (1 − e^(−(suma ÷ \(Int(s.tau)))^\(n(s.gamma))))"],
            points: ["Es el TRIMP de Banister: un minuto cerca de tu máxima pesa mucho más que uno suave. Por debajo de x = \(n(s.xMin)) no cuenta.",
                     "Cuanto más alta, más cuesta que suba. Hasta 9 es ligera; de 10 a 13, moderada; de 14 a 17, alta; desde 18, máxima.",
                     "En tus carreras con el Apple Watch se usa su FC, más precisa en movimiento, si no eliges la otra en Fuentes de datos."])
    }

    private static func sleep(_ p: AlgorithmParams) -> CalculationTopic {
        let s = p.sleep, w = s.performanceWeights
        let adult = Format.duration(minutes: s.baseByAge["18-64"] ?? 480), senior = Format.duration(minutes: s.baseByAge["65+"] ?? 450)
        let strain = "La carga de ayer suma \(Int(s.strainAdjPerPoint)) min por punto sobre tu media, hasta \(Int(s.strainAdjMax))"
        let debt = "la deuda, un \(Format.percent(s.debtRepayFraction * 100)), hasta \(Int(s.debtRepayMax)) min"
        return CalculationTopic(
            title: "Sueño", symbol: "moon.stars", color: Palette.sleep,
            idea: "Lo que dormiste frente a lo que necesitabas esa noche.",
            parts: [Part(name: "Horas", share: w.sufficiency), Part(name: "Eficiencia", share: w.efficiency),
                    Part(name: "Constancia", share: w.consistency)],
            formula: ["Necesidad = tu base + carga de ayer + deuda − siestas",
                      "Rendimiento = \(n(w.sufficiency)) × horas + \(n(w.efficiency)) × eficiencia + \(n(w.consistency)) × constancia"],
            points: ["Tu base son \(adult), \(senior) desde los 65, o las que pongas en Tus datos.",
                     "\(strain); \(debt).",
                     "Eficiencia: cuánto dormiste del rato en la cama. Constancia: lo parecidos que son tus horarios.",
                     "Desde un \(Int(s.bands.optimal)) % es óptimo y desde un \(Int(s.bands.sufficient)) %, suficiente."])
    }

    private static func stress(_ p: AlgorithmParams) -> CalculationTopic {
        let s = p.stress
        let after = "los \(s.zeroStepsLookbackMin) min después de moverte ni las \(s.postExerciseExclusionMin / 60) h después de entrenar"
        return CalculationTopic(
            title: "Estrés", symbol: "waveform.path.ecg", color: Palette.stress,
            idea: "Cuánto sube tu FC en los ratos de reposo del día, de 0 a 3.",
            formula: ["Nivel = 3 × (FC − calma) ÷ margen"],
            points: ["Va de \(s.windowMin) en \(s.windowMin) min. No cuentan el sueño, \(after).",
                     "La calma es tu FC más baja en esos ratos (percentil \(Int(s.calmPercentile)) de \(s.baselineDays) días).",
                     "El margen es un \(Format.percent(s.deltaRefHrrFraction * 100)) de lo que va de tu reposo a tu máxima, y \(Int(s.deltaRefMinBpm)) lpm como mínimo.",
                     "No usa la VFC: la pulsera solo la mide de noche."])
    }

    private static func vo2(_ p: AlgorithmParams, sex: Sex) -> CalculationTopic {
        let men = "100,27 − 0,296 × edad − 0,369 × cintura − 0,155 × FC en reposo + 0,226 × actividad"
        let women = "74,74 − 0,247 × edad − 0,259 × cintura − 0,114 × FC en reposo + 0,198 × actividad"
        let maxAge = p.fusion.vo2maxWatchMaxAgeDays
        return CalculationTopic(
            title: "VO₂ máx.", symbol: "lungs",
            idea: "El del Apple Watch o, si no hay, el de Google. Sin ninguno, una estimación.",
            formula: sex == .male ? [men] : sex == .female ? [women] : ["Hombres: \(men)", "Mujeres: \(women)"],
            points: ["El del Watch sale de tus carreras y caminatas al aire libre. Pasados \(maxAge) días manda el de Google; nunca se hace la media.",
                     "La cuenta es la de la estimación, del estudio HUNT, y es orientativa. La actividad va de 0 a 15: frecuencia × intensidad × duración.",
                     "Para estimarlo hacen falta tu fecha de nacimiento, tu sexo, la cintura y el cuestionario de actividad: si falta algo, no se calcula."])
    }

    private static func fusion(_ p: AlgorithmParams) -> CalculationTopic {
        CalculationTopic(
            title: "Fusión de fuentes", symbol: "arrow.triangle.merge",
            idea: "Cada minuto lo cuenta un solo aparato: nada se suma dos veces.",
            sources: [Source(kind: .googleHealth, gives: "La noche, los vitales, los pasos y la FC de todo el día"),
                      Source(kind: .appleHealth, gives: "La ruta, la distancia, el ritmo y la FC de tus carreras")],
            points: ["Dos sesiones que coinciden al menos en el \(Format.percent(p.fusion.matchOverlap * 100)) de la más corta son la misma actividad.",
                     "Si a uno le falta el pulso de un minuto, lo pone el otro."])
    }

    /// Con los decimales justos: «0,8», «0,55», «1,795».
    private static func n(_ value: Double) -> String {
        var digits = 0, scaled = value
        while digits < 3, abs(scaled - scaled.rounded()) > 0.001 {
            digits += 1
            scaled *= 10
        }
        return Format.decimal(value, digits: digits)
    }
}

/// Un tema: la idea siempre a la vista y, desplegado, cuánto pesa cada parte, la fórmula y lo que hace falta para entenderla.
private struct TopicCard: View {
    let topic: CalculationTopic
    let isOpen: Bool
    var onTap: () -> Void

    var body: some View {
        Card(padding: 0, spacing: 0) {
            // El margen va dentro del botón: se abre tocando en cualquier punto de la tarjeta.
            Button(action: onTap) { header.padding(Metrics.card).contentShape(Rectangle()) }
                .buttonStyle(.pressable)
                .accessibilityValue(isOpen ? "Desplegado" : "Plegado")
            if isOpen { detail.padding([.horizontal, .bottom], Metrics.card).transition(.opacity) }
        }
        // Al desplegarse, el texto no se sale de la tarjeta mientras crece.
        .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: topic.symbol, color: topic.color, size: 40).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(topic.title).font(.headline).foregroundStyle(Palette.textPrimary)
                Text(topic.idea).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                .rotationEffect(.degrees(isOpen ? 180 : 0)).padding(.top, 5).accessibilityHidden(true)
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 16) {
            if !topic.parts.isEmpty { weights }
            VStack(alignment: .leading, spacing: 12) {
                ForEach(topic.formula, id: \.self) { Text($0).font(.footnote.monospaced()).foregroundStyle(Palette.textPrimary) }
                ForEach(topic.sources) { contribution($0) }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
            VStack(alignment: .leading, spacing: 10) {
                ForEach(topic.points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Circle().fill(topic.color).frame(width: 5, height: 5)
                            .alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                            .accessibilityHidden(true)
                        Text(point).font(.subheadline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func contribution(_ source: CalculationTopic.Source) -> some View {
        HStack(alignment: .top, spacing: 12) {
            IconBadge(symbol: source.kind.symbol, color: source.kind.tint, size: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(source.kind.label).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                Text(source.gives).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Cuánto pesa cada parte: la misma tinta, cada vez más suave.
    private var weights: some View {
        VStack(alignment: .leading, spacing: 10) {
            ShareBar(values: topic.parts.map(\.share), colors: topic.parts.indices.map(shade))
            AdaptiveRow(alignment: .top, spacing: 12) {
                ForEach(Array(topic.parts.enumerated()), id: \.element.id) { i, part in
                    ShareLegendItem(name: part.name, value: Format.percent(part.share * 100), color: shade(i))
                }
            }
        }
    }

    private func shade(_ i: Int) -> Color { topic.color.opacity([1, 0.6, 0.35][min(i, 2)]) }
}

// MARK: - Piezas de estas pantallas y de los ajustes del Coach

/// Un ajuste con su icono y, debajo, lo que hace falta saber: para interruptores, selectores y botones. Lo que se abre va en `SettingRow`.
struct SettingLabel: View {
    var title: String
    var detail: String? = nil
    var symbol: String
    var tint: Color = Palette.textPrimary
    var isDestructive = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            // Con la letra muy grande, el sitio es para el texto.
            if !typeSize.isAccessibilitySize {
                IconBadge(symbol: symbol, color: isDestructive ? Palette.recoveryLow : tint, size: 32).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(isDestructive ? Palette.recoveryLow : Palette.textPrimary)
                if let detail { Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary) }
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        // Con sus propios colores, iOS no la apaga sola cuando no se puede tocar.
        .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Cómo ha ido lo que acabas de pedir (conectar, probar, exportar) o algo que hay que saber, con su símbolo.
struct OutcomeLine: View {
    enum Tone { case good, notice, failure }

    var text: String
    var tone: Tone

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).accessibilityHidden(true)
            Text(text).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    private var symbol: String {
        switch tone {
        case .good: return "checkmark.circle.fill"
        case .notice: return "exclamationmark.circle.fill"
        case .failure: return "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch tone {
        case .good: return Palette.recoveryHigh
        case .notice: return Palette.recoveryMedium
        case .failure: return Palette.recoveryLow
        }
    }
}

/// Dos luces que se cruzan, una por lado. Se apagan antes de llegar al borde, así que valen de fondo de una fila sin que se vea el corte.
struct TwinGlow: View {
    var left: Color
    var right: Color

    var body: some View {
        ZStack {
            Glow(color: left).scaleEffect(x: 0.72, anchor: .leading)
            Glow(color: right).scaleEffect(x: 0.72, anchor: .trailing)
        }
    }
}

extension View {
    /// La línea de debajo de una fila, de lado a lado: iOS la empieza en el primer texto, y en una fila con un campo y un botón sería el del botón.
    func fullWidthSeparator() -> some View { alignmentGuide(.listRowSeparatorLeading) { $0[.leading] } }
}
