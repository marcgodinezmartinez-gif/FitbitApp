import SwiftUI
import MetricsKit
import Insights
import Store
import CoachKit

// MARK: - Pestaña

/// Pestaña «Coach» (doc. 06): lo primero, preguntarle; debajo, tus conversaciones, que se guardan en el iPhone.
struct CoachHomeView: View {
    @Environment(AppModel.self) private var model
    @State private var threads: [CoachThread] = []
    @State private var openThread: ChatTarget?
    @State private var showSettings = false
    @State private var question = ""
    /// La clave está en el Llavero, que no avisa de los cambios: se mira cada vez que se vuelve a esta pantalla.
    @State private var hasKey = true
    @FocusState private var isAsking: Bool

    private var need: CoachNeed? { CoachNeed(model.settings, hasKey: hasKey) }

    var body: some View {
        Group {
            if let need, threads.isEmpty || !model.settings.coachEnabled {
                CoachIntro(need: need) { showSettings = true }
            } else {
                home
            }
        }
        .navigationTitle("Coach")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if need == nil {
                    Button { openThread = ChatTarget() } label: { Image(systemName: "square.and.pencil") }
                        .accessibilityLabel("Nueva conversación")
                }
                Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Ajustes del Coach")
            }
        }
        .navigationDestination(item: $openThread) { target in
            CoachChatView(threadID: target.threadID, initialQuestion: target.initial)
        }
        .navigationDestination(isPresented: $showSettings) { CoachSettingsView() }
        .onAppear { reload() }
        .onChange(of: openThread) { _, value in if value == nil { reload() } }
    }

    private var home: some View {
        AppForm {
            if let need {
                Section {
                    Callout(symbol: "key.fill", title: need.title, message: need.message) {
                        Button(need.action) { showSettings = true }.buttonStyle(.primary).padding(.top, 10)
                    }
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }
            } else {
                Section { ask }
                Section("Por ejemplo") {
                    ForEach(CoachSuggestions.questions(for: model.output?.current, mode: model.settings.coachMode), id: \.self) { text in
                        Button { fill(text) } label: { SuggestionLabel(text: text) }
                            .accessibilityHint("La pone en el cuadro de texto")
                    }
                }
            }
            if !threads.isEmpty { conversations }
        }
    }

    /// La protagonista: el cuadro para escribirle, quién contesta y cuánto llevas gastado.
    private var ask: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("¿Qué quieres saber?").font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                .padding(.horizontal, 4)
            QuestionField(text: $question, focus: $isAsking) {
                // Sin soltar el cuadro, el teclado volvería a salir al cerrar la conversación.
                isAsking = false
                openThread = ChatTarget(initial: question)
                question = ""
            }
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: QuestionField.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: QuestionField.radius, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
            CoachSpend().padding(.horizontal, 4)
        }
        .padding(.vertical, 14)
        .listRowInsets(EdgeInsets())
        .listRowBackground(TwinGlow(left: Palette.sleep, right: Palette.strain))
    }

    private var conversations: some View {
        Section {
            ForEach(threads) { t in
                Button { openThread = ChatTarget(threadID: t.id) } label: { ThreadLabel(thread: t) }
            }
            .onDelete { idx in
                for i in idx { try? model.db?.deleteThread(id: threads[i].id) }
                reload()
            }
        } header: {
            Text("Conversaciones")
        } footer: {
            Text("Se guardan en tu iPhone. Desliza una para borrarla.")
        }
    }

    /// Una pregunta sugerida no se manda sola: se pone en el cuadro, por si la quieres cambiar.
    private func fill(_ text: String) {
        question = text
        isAsking = true
    }

    private func reload() {
        threads = (try? model.db?.threads()) ?? []
        hasKey = model.aiKey(model.settings.coachProvider.rawValue) != nil
        model.refreshCoachSpend()
    }
}

/// La conversación que se abre: una guardada, o una nueva con su primera pregunta o en blanco.
private struct ChatTarget: Hashable {
    var threadID: String?
    var initial: String?
}

/// Lo que le falta al Coach para poder contestar, cómo se cuenta y el botón que lo arregla.
private enum CoachNeed {
    case activation, key(AppSettings.CoachProvider), billing

    init?(_ settings: AppSettings, hasKey: Bool) {
        if !settings.coachEnabled {
            self = .activation
        } else if !hasKey {
            self = .key(settings.coachProvider)
        } else if settings.coachProvider == .gemini, !settings.geminiPaidTierConfirmed {
            self = .billing
        } else {
            return nil
        }
    }

    var title: String {
        switch self {
        case .activation: return "Pregunta por tus datos"
        case .key(let provider): return "Falta tu clave de \(provider.name)"
        case .billing: return "Falta confirmar tu clave de Gemini"
        }
    }

    var message: String {
        switch self {
        case .activation: return "Analiza tu día, compara semanas y te ayuda a planificar entrenos y sueño."
        case .key: return "Con ella contesta el Coach. Se guarda en el Llavero de tu iPhone y pagas solo lo que uses."
        case .billing: return "En el nivel gratuito, Google puede usar y revisar lo que preguntes. Confirma que la tuya es de un proyecto con facturación."
        }
    }

    var action: String {
        switch self {
        case .activation: return "Activar el Coach"
        case .key: return "Añadir tu clave"
        case .billing: return "Revisar tu clave"
        }
    }
}

private extension AppSettings.CoachProvider {
    var name: String { self == .gemini ? "Gemini" : "Claude" }
}

private extension AppSettings {
    /// El modelo con el que se abren las conversaciones nuevas.
    var coachModelID: String {
        coachModel[coachProvider.rawValue] ?? (coachProvider == .gemini ? ModelCatalog.defaultGeminiModel : ModelCatalog.defaultAnthropicModel)
    }
}

/// El Coach sin encender o sin su clave: qué hace, qué necesita y un solo botón.
private struct CoachIntro: View {
    @Environment(AppModel.self) private var model
    let need: CoachNeed
    var onSetUp: () -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: Metrics.gap) {
                header
                Card(spacing: 14) {
                    SectionHeader(title: "Podrás preguntarle")
                    ForEach(CoachSuggestions.questions(for: model.output?.current, mode: model.settings.coachMode), id: \.self) { text in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "bubble.left").font(.footnote).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
                            Text(text).font(.subheadline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 24)
        }
        .screenBackground()
    }

    private var header: some View {
        VStack(spacing: 18) {
            CoachEmblem(size: 108)
            VStack(spacing: 10) {
                Text(need.title).font(.title.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                Text(need.message).foregroundStyle(Palette.textPrimary)
                if case .activation = need {
                    Text("Necesita tu propia clave de Claude o de Gemini: pagas solo lo que uses.")
                        .font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            Button(action: onSetUp) { Text(need.action).frame(maxWidth: .infinity) }
                .buttonStyle(.primary).controlSize(.large)
            if case .activation = need {
                Label("Está desactivado: no se envía ningún dato a ninguna IA.", systemImage: "lock.fill")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(.top, 32).padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .background { TwinGlow(left: Palette.sleep, right: Palette.strain).padding(.horizontal, -120).padding(.vertical, -170) }
    }
}

/// El Coach: un anillo con los colores de lo que mira (tu sueño, tu recuperación y tu carga).
private struct CoachEmblem: View {
    var size: CGFloat

    private static let colors = [Palette.recoveryHigh, Palette.strain, Palette.sleep]

    var body: some View {
        let line = size * 0.06
        ZStack {
            Circle().fill(Palette.surface)
            ForEach(Self.colors.indices, id: \.self) { i in
                Circle().trim(from: 0.035, to: 0.298)
                    .stroke(Self.colors[i], style: StrokeStyle(lineWidth: line, lineCap: .round))
                    .rotationEffect(.degrees(Double(i) * 120 - 90))
            }
            .padding(line / 2)
            Image(systemName: "sparkles").font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(Palette.textPrimary)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Una pregunta que se puede poner en el cuadro de texto.
private struct SuggestionLabel: View {
    let text: String

    var body: some View {
        HStack(spacing: 12) {
            Text(text).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.left").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }
}

private struct ThreadLabel: View {
    let thread: CoachThread

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(thread.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary).lineLimit(2)
                Text("\(ModelCatalog.displayName(thread.model)) · \(thread.updatedAt.formatted(.relative(presentation: .named)))")
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            Chevron()
        }
        .contentShape(Rectangle())
    }
}

/// Quién contesta y lo que llevas gastado este mes (es una estimación), frente al máximo que has puesto.
private struct CoachSpend: View {
    @Environment(AppModel.self) private var model
    var showsModel = true

    var body: some View {
        let spent = model.coachMonthSpend, budget = model.settings.coachMonthlyBudgetUSD
        let share = spent / max(budget, 0.01)
        let amount = "≈ \(Format.decimal(spent, digits: 2)) $ de \(Format.decimal(budget, digits: 0)) $"
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                Text(showsModel ? ModelCatalog.displayName(model.settings.coachModelID) : "Gasto estimado este mes")
                Spacer(minLength: 8)
                Text(showsModel ? amount + " este mes" : amount).monospacedDigit()
            }
            .font(.footnote).foregroundStyle(Palette.textSecondary)
            // Sin color mientras va bien: el amarillo y el rojo avisan de que se acaba.
            ProgressMeter(progress: share, color: share >= 1 ? Palette.recoveryLow : share >= 0.8 ? Palette.recoveryMedium : Palette.textPrimary,
                          height: 4)
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Escribirle

/// El cuadro para escribirle, con el botón de enviar dentro. El fondo lo pone quien lo usa: en el chat, cristal; en la pestaña, sólido.
private struct QuestionField: View {
    static let radius: CGFloat = 23

    @Binding var text: String
    var focus: FocusState<Bool>.Binding
    var isBusy = false
    var onSend: () -> Void

    var body: some View {
        let isReady = !isBusy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        HStack(alignment: .bottom, spacing: 4) {
            TextField("Pregunta al Coach", text: $text, axis: .vertical)
                .lineLimit(1...5)
                .focused(focus)
                .padding(.leading, 18).padding(.vertical, 12)
            Button(action: onSend) {
                Image(systemName: "arrow.up").font(.system(size: 16, weight: .bold))
                    .foregroundStyle(isReady ? Palette.onColor : Palette.textSecondary)
                    .frame(width: 34, height: 34)
                    .background(isReady ? Palette.accent : Palette.track, in: Circle())
                    // El círculo es pequeño, pero se toca en 46 puntos.
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!isReady)
            .accessibilityLabel("Enviar")
        }
        .animation(.snappy(duration: 0.2), value: isReady)
    }
}

// MARK: - Conversación

/// Chat con respuestas en *streaming*, «Datos usados», etiqueta de IA y valoración (RF-COA-01/03/09/11).
struct CoachChatView: View {
    @Environment(AppModel.self) private var model
    @State var threadID: String?
    var initialQuestion: String? = nil
    var screenContext: String? = nil

    /// Los que se enseñan: las llamadas a herramientas y sus resultados se guardan, pero no se ven.
    @State private var messages: [CoachMessageRecord] = []
    @State private var title = "Nueva conversación"
    /// Lo que ya está en la memoria: una propuesta guardada no se vuelve a ofrecer.
    @State private var remembered: Set<String> = []
    @State private var input = ""
    @State private var live = ""
    @State private var status = "Pensando…"
    @State private var sending = false
    @State private var failure: CoachFailure?
    @State private var sentInitial = false
    @FocusState private var focused: Bool

    init(threadID: String?, initialQuestion: String? = nil, screenContext: String? = nil) {
        _threadID = State(initialValue: threadID)
        self.initialQuestion = initialQuestion
        self.screenContext = screenContext
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if messages.isEmpty, !sending { empty }
                    ForEach(messages) { m in
                        MessageBubble(message: m, remembered: remembered) { rate(m, $0) } onAccept: { accept($0) }
                    }
                    if sending { LiveAnswer(text: live, status: status).id("live") }
                    if let failure { FailureCallout(failure: failure) }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, Metrics.page).padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: messages.count) { _, _ in withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } }
            .onChange(of: failure) { _, new in if new != nil { withAnimation { proxy.scrollTo("bottom", anchor: .bottom) } } }
            .onChange(of: live) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
        }
        .safeAreaInset(edge: .bottom) {
            QuestionField(text: $input, focus: $focused, isBusy: sending) { send(input) }
                .glassEffect(.regular, in: .rect(cornerRadius: QuestionField.radius))
                .padding(.horizontal, 12).padding(.bottom, 8)
        }
        .screenBackground()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            reload()
            if let initialQuestion, !sentInitial {
                sentInitial = true
                send(initialQuestion)
            }
        }
    }

    /// Una conversación nueva: qué puede mirar y por dónde empezar.
    private var empty: some View {
        VStack(spacing: 24) {
            VStack(spacing: 10) {
                CoachEmblem(size: 84).padding(.bottom, 6)
                Text("¿Qué quieres saber?").font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                Text(model.settings.coachMode == .personal ? "Mira tus datos antes de contestar: tu sueño, tu recuperación, tu carga y tus entrenos."
                     : "En modo educativo contesta en general, sin mirar tus datos.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.center)
            .padding(.top, 28)
            .frame(maxWidth: .infinity)
            .background { TwinGlow(left: Palette.sleep, right: Palette.strain).padding(.horizontal, -120).padding(.vertical, -130) }
            Card(padding: 8, spacing: 0) {
                ForEach(CoachSuggestions.questions(for: model.output?.current, mode: model.settings.coachMode), id: \.self) { text in
                    Button {
                        input = text
                        focused = true
                    } label: {
                        SuggestionLabel(text: text).padding(.horizontal, 10).padding(.vertical, 8).frame(minHeight: 46)
                    }
                    .buttonStyle(.pressable)
                    .accessibilityHint("La pone en el cuadro de texto")
                }
            }
        }
    }

    private func reload() {
        remembered = Set(((try? model.db?.memory()) ?? []).map(\.value))
        // Desde aquí se llega a los ajustes, donde se puede borrar el historial: lo siguiente será una conversación nueva.
        if let id = threadID, let db = model.db, (try? db.thread(id: id)) == nil {
            threadID = nil
            title = "Nueva conversación"
            failure = nil
        }
        guard let threadID else { return messages = [] }
        title = (try? model.db?.thread(id: threadID))?.title ?? "Nueva conversación"
        messages = ((try? model.db?.messages(threadID: threadID)) ?? []).filter { m in
            m.role != "tool" && CoachMessageMeta.decode(m.metaJSON)?.hidden != true
        }
    }

    private func rate(_ message: CoachMessageRecord, _ rating: Int) {
        try? model.db?.rateMessage(id: message.id, rating: rating)
        Haptics.selection()
        reload()
    }

    private func accept(_ proposal: GoalProposal) {
        Task {
            try? await model.coach?.accept(proposal)
            Haptics.success()
            reload()
        }
    }

    private func send(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !sending, let coach = model.coach else { return }
        guard let snapshot = model.coachSnapshot() else {
            failure = CoachFailure(message: "Todavía no hay datos para el Coach.")
            if input.isEmpty { input = question }
            return
        }
        input = ""
        failure = nil
        live = ""
        status = "Pensando…"
        sending = true
        Task {
            var isSaved = false, problem: Error?
            let asked = CoachQuestion(threadID: threadID, text: question, screenContext: screenContext)
            do {
                for try await event in coach.ask(asked, snapshot: snapshot) {
                    switch event {
                    case .threadReady(let t):
                        threadID = t.id
                    case .userMessage:
                        isSaved = true
                        live = ""
                        reload()
                    case .notice, .assistantMessage, .stepSaved:
                        live = ""
                        reload()
                    case .started, .thinking:
                        status = "Pensando…"
                    case .text(let t):
                        live += t
                        status = "Escribiendo…"
                    case .tool(let label):
                        status = label + "…"
                    case .proposal:
                        break // Llega también con la respuesta, y es ahí donde se ofrece.
                    }
                }
            } catch {
                problem = error
            }
            sending = false
            live = ""
            reload()
            model.refreshCoachSpend()
            guard let problem else { return }
            failure = CoachFailure(problem)
            // Si no llegó ni a guardarse, la pregunta vuelve al cuadro: no hay que escribirla otra vez.
            if !isSaved, input.isEmpty { input = question }
        }
    }
}

/// Por qué no ha contestado y si se arregla en sus ajustes.
private struct CoachFailure: Equatable {
    var message: String
    var isFixedInSettings = false

    init(message: String) { self.message = message }

    init(_ error: Error) {
        message = error.localizedDescription
        switch error as? CoachError {
        case .disabled?, .missingKey?, .geminiNotConfirmed?, .dailyLimit?, .budgetReached?: isFixedInSettings = true
        case .provider(let e)?:
            switch e {
            case .missingKey, .invalidKey: isFixedInSettings = true
            default: break
            }
        default: break
        }
    }
}

private struct FailureCallout: View {
    let failure: CoachFailure

    var body: some View {
        Callout(symbol: "exclamationmark.triangle.fill", title: "No ha podido contestar", message: failure.message, tint: Palette.recoveryLow) {
            if failure.isFixedInSettings {
                NavigationLink("Ajustes del Coach") { CoachSettingsView() }.buttonStyle(.bordered).padding(.top, 10)
            }
        }
    }
}

/// La respuesta que se está escribiendo y, debajo, qué está haciendo.
private struct LiveAnswer: View {
    let text: String
    let status: String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !text.isEmpty { AnswerText(text: text) }
            HStack(spacing: 8) {
                Image(systemName: "sparkles").symbolEffect(.pulse).accessibilityHidden(true)
                Text(status).contentTransition(.opacity)
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Palette.textSecondary)
            .animation(.snappy, value: status)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.updatesFrequently)
        }
    }
}

private struct MessageBubble: View {
    let message: CoachMessageRecord
    let remembered: Set<String>
    var onRate: (Int) -> Void
    var onAccept: (GoalProposal) -> Void

    var body: some View {
        let meta = CoachMessageMeta.decode(message.metaJSON)
        switch message.role {
        case "user", "local_user":
            HStack(spacing: 0) {
                Spacer(minLength: 56)
                Text(message.displayText).foregroundStyle(Palette.onColor)
                    .padding(.horizontal, 16).padding(.vertical, 11)
                    .background(Palette.accent, in: UnevenRoundedRectangle(topLeadingRadius: 22, bottomLeadingRadius: 22, bottomTrailingRadius: 7,
                                                                           topTrailingRadius: 22, style: .continuous))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tú: \(message.displayText)")
        case "notice":
            NoticeCard(text: message.displayText, isUrgent: meta?.kind == "urgency")
        default:
            VStack(alignment: .leading, spacing: 14) {
                if meta?.kind == "analysis", message.role == "assistant",
                   let analysis = try? JSONDecoder().decode(DayAnalysis.self, from: Data(message.displayText.utf8)) {
                    AnalysisContent(analysis: analysis)
                } else {
                    AnswerText(text: message.displayText)
                }
                if message.role == "assistant" { footer(meta) }
            }
        }
    }

    @ViewBuilder
    private func footer(_ meta: CoachMessageMeta?) -> some View {
        if let p = meta?.proposal {
            Callout(symbol: "tray.and.arrow.down", title: p.text, message: "Si lo guardas, lo tendrá en cuenta en las conversaciones nuevas.") {
                Group {
                    if remembered.contains(p.text) {
                        Label("Guardado en la memoria", systemImage: "checkmark").font(.subheadline.weight(.semibold))
                    } else {
                        Button("Guardar en la memoria") { onAccept(p) }.buttonStyle(.bordered)
                    }
                }
                .padding(.top, 10)
            }
        }
        VStack(alignment: .leading, spacing: 6) {
            if let used = meta?.dataUsed, !used.isEmpty { usedData(used) }
            if meta?.filtered == true {
                Label("Respuesta sustituida por seguridad", systemImage: "shield.lefthalf.filled")
            }
            HStack(spacing: 0) {
                Text(aiLabel(meta)).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                rating(1, "hand.thumbsup", "Útil")
                rating(-1, "hand.thumbsdown", "No me sirve")
            }
        }
        .font(.footnote)
        .foregroundStyle(Palette.textSecondary)
    }

    private func usedData(_ used: [CoachDataRef]) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(used, id: \.self) { d in DataRow(name: d.label, value: d.dates) }
            }
            .padding(.top, 10)
        } label: {
            Text("Datos usados").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading).contentShape(Rectangle())
        }
        .tint(Palette.textSecondary)
    }

    /// Etiqueta de IA con el modelo que respondió (RF-COA-11).
    private func aiLabel(_ meta: CoachMessageMeta?) -> String {
        let modelID: String = meta?.model ?? message.model ?? ""
        let fallback: String = meta?.usedFallback == true ? " (modelo de reserva)" : ""
        return "Respuesta generada por IA · " + ModelCatalog.displayName(modelID) + fallback
    }

    private func rating(_ value: Int, _ symbol: String, _ label: String) -> some View {
        let isOn = message.rating == value
        return Button { onRate(value) } label: {
            Image(systemName: isOn ? symbol + ".fill" : symbol).font(.footnote)
                .foregroundStyle(isOn ? Palette.textPrimary : Palette.textSecondary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Un aviso que no viene de la IA: una posible urgencia, con sus teléfonos, o una pregunta que el proveedor no quiere contestar.
private struct NoticeCard: View {
    let text: String
    let isUrgent: Bool

    var body: some View {
        Card(tint: isUrgent ? Palette.recoveryLow : nil) {
            HStack(alignment: .top, spacing: 14) {
                IconBadge(symbol: isUrgent ? "exclamationmark.triangle.fill" : "info.circle",
                          color: isUrgent ? Palette.recoveryLow : Palette.textPrimary, size: 36)
                    .accessibilityHidden(true)
                AnswerText(text: text).padding(.top, 6)
            }
        }
    }
}

/// Lo que escribe el Coach: párrafos y listas con su sangría. Las negritas las pone `markdown(_:)`.
private struct AnswerText: View {
    let text: String

    private enum Block {
        case paragraph(String), heading(String)
        case item(marker: String, text: String, level: Int)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(Self.blocks(text).enumerated()), id: \.offset) { _, block in row(block) }
        }
        .foregroundStyle(Palette.textPrimary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func row(_ block: Block) -> some View {
        switch block {
        case .paragraph(let line): Text(markdown(line)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        case .heading(let line): Text(markdown(line)).font(.headline).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
        case .item(let marker, let line, let level):
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(marker).monospacedDigit().foregroundStyle(Palette.textSecondary)
                Text(markdown(line)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(level) * 18)
            .accessibilityElement(children: .combine)
        }
    }

    /// Un párrafo o un punto de una lista sigue hasta la línea en blanco o hasta el punto siguiente.
    private static func blocks(_ text: String) -> [Block] {
        var out: [Block] = [], isNew = true
        for raw in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                isNew = true
                continue
            }
            if let point = item(line) {
                out.append(.item(marker: point.marker, text: point.text, level: min(2, raw.prefix(while: \.isWhitespace).count / 2)))
            } else if line.hasPrefix("#") {
                out.append(.heading(line.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            } else if !isNew, case .paragraph(let before)? = out.last {
                out[out.count - 1] = .paragraph(before + "\n" + line)
            } else if !isNew, case .item(let marker, let before, let level)? = out.last {
                out[out.count - 1] = .item(marker: marker, text: before + "\n" + line, level: level)
            } else {
                out.append(.paragraph(line))
            }
            isNew = false
        }
        return out
    }

    /// «- », «* », «• » o «1. » al empezar la línea.
    private static func item(_ line: String) -> (marker: String, text: String)? {
        if let first = line.first, "-*•".contains(first), line.dropFirst().first == " " { return ("•", String(line.dropFirst(2))) }
        let number = line.prefix(while: \.isNumber), rest = line.dropFirst(number.count)
        guard (1...2).contains(number.count), rest.hasPrefix(". ") || rest.hasPrefix(") ") else { return nil }
        return ("\(number).", String(rest.dropFirst(2)))
    }
}

// MARK: - Ajustes

/// Ajustes del Coach: proveedor, modelo, clave en el Llavero, prueba de conexión, límites y memoria (RF-COA-21).
struct CoachSettingsView: View {
    @Environment(AppModel.self) private var model
    /// Si hay una clave guardada: la clave no se enseña nunca.
    @State private var hasKey = false
    @State private var keyDraft = ""
    @State private var testing = false
    @State private var testResult: (text: String, tone: OutcomeLine.Tone)?
    @State private var customModel = ""
    @State private var memory: [CoachMemoryItem] = []
    @State private var newMemory = ""
    @State private var newCategory = "objetivos"
    @State private var confirmWipe = false

    private var provider: String { model.settings.coachProvider.rawValue }

    var body: some View {
        AppForm {
            activation
            keySection
            modelSection
            reports
            limits
            memorySection
            wipe
        }
        .navigationTitle("Coach IA")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            loadKey()
            loadMemory()
            model.refreshCoachSpend()
        }
    }

    // MARK: Encenderlo

    private var activation: some View {
        Section {
            Toggle(isOn: Binding(get: { model.settings.coachEnabled }, set: { v in
                model.updateSettings {
                    $0.coachEnabled = v
                    if v { $0.coachConsentVersion = 1 }
                }
                try? model.db?.recordPrivacyEvent(v ? "Coach activado" : "Coach desactivado")
            })) {
                SettingLabel(title: "Activar el Coach IA", symbol: "sparkles")
            }
            .switchTint()
            VStack(alignment: .leading, spacing: 12) {
                SettingLabel(title: "Modo", detail: model.settings.coachMode == .personal ? "Contesta con tus datos"
                             : "Contesta en general, sin mirar tus datos", symbol: "person.text.rectangle")
                Picker("Modo", selection: setting(\.coachMode)) {
                    Text("Personal").tag(AppSettings.CoachMode.personal)
                    Text("Solo educativo").tag(AppSettings.CoachMode.educational)
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 4)
        } footer: {
            Text("En modo personal se envían al proveedor que elijas tu perfil (edad, sexo, altura, peso, deportes y hora de despertar), lo que haya en la memoria del Coach, las respuestas y notas de tu diario y los resúmenes de tus métricas que hagan falta para contestarte o redactar los informes. Nunca, tus coordenadas, tu nombre ni tu correo. En modo educativo solo se envía lo que escribas.")
        }
    }

    // MARK: Proveedor y clave

    private var keySection: some View {
        Section {
            Picker("Proveedor", selection: Binding(get: { model.settings.coachProvider }, set: { v in
                model.updateSettings { $0.coachProvider = v }
                keyDraft = ""
                testResult = nil
                loadKey()
            })) {
                Text("Claude (Anthropic)").tag(AppSettings.CoachProvider.anthropic)
                Text("Gemini (Google)").tag(AppSettings.CoachProvider.gemini)
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                SettingLabel(title: "Clave de \(model.settings.coachProvider.name)",
                             detail: hasKey ? "Guardada en el Llavero" : "Sin ella no puede contestar", symbol: "key.fill")
                Spacer(minLength: 8)
                Image(systemName: hasKey ? "checkmark.circle.fill" : "exclamationmark.circle.fill").imageScale(.large)
                    .foregroundStyle(hasKey ? Palette.recoveryHigh : Palette.recoveryMedium).accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 12) {
                SecureField(hasKey ? "Pega otra para cambiarla" : "Pega aquí tu clave", text: $keyDraft)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Guardar") {
                    model.setAIKey(keyDraft, provider: provider)
                    keyDraft = ""
                    testResult = ("Clave guardada en el Llavero.", .good)
                    loadKey()
                }
                .buttonStyle(.bordered)
                .disabled(keyDraft.trimmingCharacters(in: .whitespaces).isEmpty)
                .accessibilityLabel("Guardar clave")
            }
            .fullWidthSeparator()
            if model.settings.coachProvider == .gemini {
                Toggle(isOn: setting(\.geminiPaidTierConfirmed)) {
                    SettingLabel(title: "Mi clave es de un proyecto con facturación activada", symbol: "checkmark.shield")
                }
                .switchTint()
            }
            Button { Task { await test() } } label: {
                HStack(spacing: 8) {
                    SettingLabel(title: testing ? "Probando…" : "Probar conexión", symbol: "antenna.radiowaves.left.and.right")
                    Spacer(minLength: 8)
                    if testing { ProgressView() }
                }
            }
            .disabled(testing || !hasKey)
            if let testResult { OutcomeLine(text: testResult.text, tone: testResult.tone) }
            if hasKey {
                Button(role: .destructive) {
                    model.setAIKey(nil, provider: provider)
                    testResult = nil
                    loadKey()
                } label: {
                    SettingLabel(title: "Borrar clave", symbol: "trash", isDestructive: true)
                }
            }
        } header: {
            Text("Proveedor y clave")
        } footer: {
            Text(model.settings.coachProvider == .gemini
                 ? "Usa solo una clave del nivel de pago: en el gratuito Google puede usar y revisar el contenido. Restringe la clave a la API de Gemini y pon un límite de gasto en Google Cloud."
                 : "Crea la clave en la consola de Anthropic y pon allí un límite de gasto. Si Claude declina una pregunta por sus filtros de seguridad, contesta el modelo de reserva que recomienda Anthropic y la respuesta lo indica.")
        }
    }

    // MARK: Modelo

    private var modelSection: some View {
        Section {
            ForEach(ModelCatalog.options(for: provider)) { option in
                let cost = ModelCatalog.estimatedCostPerQuestion(provider: provider, model: option.id)
                modelRow(option.name, note: "\(option.note)\n≈ \(Format.decimal(cost, digits: 3)) $ por pregunta", id: option.id)
            }
            if !ModelCatalog.options(for: provider).contains(where: { $0.id == model.settings.coachModelID }) {
                modelRow(model.settings.coachModelID, note: "Puesto a mano", id: model.settings.coachModelID)
            }
            HStack(spacing: 12) {
                TextField("Otro modelo (ID exacto)", text: $customModel)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                Button("Usar") {
                    let id = customModel.trimmingCharacters(in: .whitespaces)
                    if !id.isEmpty { model.updateSettings { $0.coachModel[provider] = id } }
                    customModel = ""
                }
                .buttonStyle(.bordered)
                .disabled(customModel.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .fullWidthSeparator()
            VStack(alignment: .leading, spacing: 12) {
                SettingLabel(title: "Esfuerzo de razonamiento", detail: "Con más, piensa mejor, pero tarda y cuesta más",
                             symbol: "gauge.with.dots.needle.50percent")
                Picker("Esfuerzo de razonamiento", selection: setting(\.coachEffort)) {
                    Text("Bajo").tag("low")
                    Text("Medio").tag("medium")
                    Text("Alto").tag("high")
                }
                .pickerStyle(.segmented)
            }
            .padding(.vertical, 4)
        } header: {
            Text("Modelo")
        } footer: {
            Text("Si cambias de proveedor o de modelo, vale para las conversaciones nuevas: cada una sigue con el que la empezó.")
        }
    }

    private func modelRow(_ name: String, note: String, id: String) -> some View {
        let isOn = model.settings.coachModelID == id
        return Button {
            model.updateSettings { $0.coachModel[provider] = id }
            Haptics.selection()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).fontWeight(isOn ? .semibold : .regular).foregroundStyle(Palette.textPrimary)
                    Text(note).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 8)
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle").imageScale(.large)
                    .foregroundStyle(isOn ? Palette.accent : Palette.textSecondary.opacity(0.5)).accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    // MARK: Informes y límites

    private var reports: some View {
        Section {
            Toggle(isOn: setting(\.aiMorningSummary)) {
                SettingLabel(title: "Resumen matinal redactado", detail: "Cada día, en cuanto llega tu sueño", symbol: "sunrise.fill")
            }
            .switchTint()
            Toggle(isOn: setting(\.aiWeeklyReport)) {
                SettingLabel(title: "Informe semanal redactado", detail: "Los lunes, el de la semana pasada", symbol: "calendar")
            }
            .switchTint()
        } header: {
            Text("Informes de la IA")
        } footer: {
            Text("Son peticiones cortas, solo con las cifras ya calculadas. Cuentan para el gasto del mes, pero no como preguntas. Mientras no estén, verás los textos automáticos de siempre.")
        }
    }

    private var limits: some View {
        Section("Límites") {
            Stepper(value: setting(\.coachDailyLimit), in: 1...200) {
                limitLabel("Preguntas al día", "bubble.left", "\(model.settings.coachDailyLimit)")
            }
            Stepper(value: setting(\.coachMonthlyBudgetUSD), in: 1...100, step: 1) {
                limitLabel("Gasto al mes", "creditcard", "\(Int(model.settings.coachMonthlyBudgetUSD)) $")
            }
            CoachSpend(showsModel: false).padding(.vertical, 4).fullWidthSeparator()
        }
    }

    private func limitLabel(_ title: String, _ symbol: String, _ value: String) -> some View {
        AdaptiveRow(alignment: .center, spacing: 8) {
            SettingLabel(title: title, symbol: symbol)
            Spacer(minLength: 4)
            Text(value).metric(17, .semibold).foregroundStyle(Palette.textPrimary).contentTransition(.numericText())
        }
    }

    // MARK: Memoria e historial

    private var memorySection: some View {
        Section {
            ForEach(memory) { item in
                SettingLabel(title: item.value, detail: Self.categoryName(item.category), symbol: Self.categorySymbol(item.category))
                    .accessibilityElement(children: .combine)
            }
            .onDelete { idx in
                for i in idx { try? model.db?.deleteMemory(category: memory[i].category, key: memory[i].key) }
                loadMemory()
            }
            Picker(selection: $newCategory) {
                ForEach(CoachTools.memoryCategories, id: \.self) { Text(Self.categoryName($0)).tag($0) }
            } label: {
                SettingLabel(title: "Categoría", symbol: Self.categorySymbol(newCategory))
            }
            HStack(spacing: 12) {
                TextField("«Quiero correr un 10K en mayo»", text: $newMemory).accessibilityLabel("Algo que deba recordar")
                Button("Añadir") {
                    Task {
                        try? await model.coach?.accept(GoalProposal(category: newCategory, text: newMemory))
                        newMemory = ""
                        loadMemory()
                    }
                }
                .buttonStyle(.bordered)
                .disabled(newMemory.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .fullWidthSeparator()
        } header: {
            Text("Memoria del Coach")
        } footer: {
            Text("Se guarda en tu iPhone y, en modo personal, se envía a la IA al empezar cada conversación. Desliza una línea para borrarla.")
        }
    }

    private var wipe: some View {
        Section {
            Button(role: .destructive) { confirmWipe = true } label: {
                SettingLabel(title: "Borrar todo el historial del Coach", symbol: "trash", isDestructive: true)
            }
            .confirmationDialog("¿Borrar todas las conversaciones?", isPresented: $confirmWipe, titleVisibility: .visible) {
                Button("Borrar", role: .destructive) {
                    try? model.db?.deleteAllThreads()
                    try? model.db?.recordPrivacyEvent("historial del Coach borrado")
                }
            }
        }
    }

    /// «Estilo de vida» en lugar de «estilo_de_vida».
    private static func categoryName(_ id: String) -> String { Format.sentenceStart(id.replacingOccurrences(of: "_", with: " ")) }

    private static func categorySymbol(_ id: String) -> String {
        switch id {
        case "objetivos": return "target"
        case "estilo_de_vida": return "leaf.fill"
        case "preferencias": return "slider.horizontal.3"
        case "eventos": return "calendar"
        default: return "heart.text.square"
        }
    }

    // MARK: Lo que hace cada fila

    /// Un ajuste que se guarda en cuanto se cambia.
    private func setting<Value>(_ key: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings[keyPath: key] }, set: { v in model.updateSettings { $0[keyPath: key] = v } })
    }

    private func loadKey() { hasKey = model.aiKey(provider) != nil }

    private func loadMemory() { memory = (try? model.db?.memory()) ?? [] }

    private func test() async {
        guard let coach = model.coach, let key = model.aiKey(provider) else { return }
        testing = true
        defer { testing = false }
        let modelID = model.settings.coachModelID
        do {
            try await coach.testConnection(provider: provider, model: modelID, key: key)
            testResult = ("Conexión correcta con \(ModelCatalog.displayName(modelID)).", .good)
            Haptics.success()
        } catch {
            testResult = (error.localizedDescription, .failure)
        }
    }
}
