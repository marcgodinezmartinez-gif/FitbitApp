import SwiftUI
import MetricsKit
import Insights

/// Diario: preguntas rápidas sobre un día (sí o no, cantidad, del 1 al 5) y una nota libre (doc. 11 §5).
struct JournalView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    /// Lo que has respondido de un día.
    private struct Entry: Equatable {
        var date: LocalDate
        var answers: [String: JournalAnswer] = [:]
        var note = ""
    }

    @State private var entry: Entry
    /// Lo que ya está guardado; `nil` hasta que se lee.
    @State private var stored: Entry?
    /// Si lo leído son las respuestas de ejemplo: esas no se guardan nunca, aunque luego se quite el modo demostración.
    @State private var isDemo = false

    init(date: LocalDate) {
        self.date = date
        _entry = State(initialValue: Entry(date: date))
    }

    private var questions: [JournalQuestion] {
        JournalCatalog.questions.filter { model.settings.journalEnabled[$0.key] ?? $0.enabledByDefault }
    }

    var body: some View {
        let questions = questions
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if !questions.isEmpty { progress(questions) }
                ForEach(JournalQuestion.categories(questions), id: \.name) { category in
                    Card(spacing: 16) {
                        SectionHeader(title: category.name)
                        ForEach(category.questions) { q in
                            if q.id != category.questions.first?.id { RowDivider() }
                            QuestionRow(question: q, answer: binding(for: q))
                        }
                    }
                }
                Card {
                    SectionHeader(title: "Nota del día")
                    TextField("¿Algo que destacar?", text: $entry.note, axis: .vertical)
                        .lineLimit(3...8)
                        .padding(14)
                        .background(Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
                }
                NavigationLink { JournalQuestionsSettings() } label: {
                    Card { CardLinkLabel(title: "Elegir preguntas", symbol: "checklist") }
                }
                .buttonStyle(.pressable)
                Text(model.settings.demoMode ? "En el modo demostración, el diario no se guarda."
                     : "Se guarda al salir. Con tus respuestas, Tendencias te dice qué hábitos van con una recuperación mejor o peor.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4)
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .detailTitle("Diario", date: date)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Guardar") {
                    save()
                    Haptics.success()
                    dismiss()
                }
                .disabled(model.settings.demoMode)
            }
        }
        .onAppear(perform: load)
        .onDisappear(perform: save)
        .onChange(of: scenePhase) { _, phase in if phase == .background { save() } }
    }

    /// Cada vez que aparece, porque el mismo día se puede haber respondido desde otra pestaña. Lo que llevas sin guardar no se pierde.
    private func load() {
        if let stored, entry != stored, isDemo == model.settings.demoMode { return }
        isDemo = model.settings.demoMode
        let saved = model.journal(on: date)
        entry = Entry(date: date, answers: Dictionary(saved.answers.map { ($0.questionKey, $0) }, uniquingKeysWith: { _, b in b }), note: saved.note)
        stored = entry
    }

    /// Si hay algo nuevo. Al borrar todos los datos esta pantalla también desaparece, y no puede volver a escribir nada.
    private func save() {
        guard let stored, entry != stored, !isDemo, !model.settings.demoMode, model.phase == .ready else { return }
        // Solo lo que ha cambiado.
        model.saveJournal(entry.answers.values.filter { stored.answers[$0.questionKey] != $0 },
                          note: entry.note == stored.note ? nil : entry.note, date: entry.date)
        self.stored = entry
    }

    /// Cuántas llevas: se contestan en un momento y las que no toquen se pueden dejar.
    private func progress(_ questions: [JournalQuestion]) -> some View {
        let done = questions.filter { entry.answers[$0.key]?.isAnswered == true }.count
        return VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow(spacing: 8) {
                Quantity("\(done)", unit: "de \(questions.count)", size: 40)
                Text(done == questions.count ? "todo respondido" : "respondidas").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            ProgressMeter(progress: Double(done) / Double(Swift.max(1, questions.count)), color: Palette.accent)
        }
        .padding(.horizontal, 4).padding(.bottom, 8)
        .animation(.snappy, value: done)
        .accessibilityElement(children: .combine)
    }

    private func binding(for q: JournalQuestion) -> Binding<JournalAnswer> {
        Binding(get: { entry.answers[q.key] ?? JournalAnswer(date: date, questionKey: q.key) },
                set: { entry.answers[q.key] = $0 })
    }
}

private extension JournalAnswer {
    var isAnswered: Bool { yes != nil || number != nil }
}

private extension JournalQuestion {
    /// Por temas, en el orden del catálogo.
    static func categories(_ questions: [JournalQuestion]) -> [(name: String, questions: [JournalQuestion])] {
        var out: [(name: String, questions: [JournalQuestion])] = []
        for q in questions {
            if let i = out.firstIndex(where: { $0.name == q.category }) { out[i].questions.append(q) } else { out.append((q.category, [q])) }
        }
        return out
    }
}

/// Una pregunta y su respuesta, en una fila. Al tocar otra vez lo elegido, se queda sin responder.
struct QuestionRow: View {
    let question: JournalQuestion
    @Binding var answer: JournalAnswer
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        switch question.answerType {
        case .yesNo:
            AdaptiveRow(alignment: .center, spacing: 12) {
                text
                HStack(spacing: 8) {
                    choice("Sí", isOn: answer.yes == true) { answer.yes = answer.yes == true ? nil : true }
                    choice("No", isOn: answer.yes == false) { answer.yes = answer.yes == false ? nil : false }
                }
            }
        case .number:
            AdaptiveRow(alignment: .center, spacing: 12) {
                text
                Stepper(value: Binding(get: { answer.number ?? 0 }, set: { answer.number = $0 }), in: 0...20, step: 1) {
                    Text(answer.number.map { Format.decimal($0, digits: 0) } ?? "—").metric(20, .semibold)
                }
                .fixedSize()
                .accessibilityLabel(question.text)
            }
        case .scale:
            VStack(alignment: .leading, spacing: 10) {
                text
                HStack(spacing: 8) {
                    ForEach(1...5, id: \.self) { n in
                        choice("\(n)", isOn: answer.number == Double(n), fills: true) { answer.number = answer.number == Double(n) ? nil : Double(n) }
                    }
                }
            }
        }
    }

    private var text: some View {
        Text(question.text).font(.subheadline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityHidden(true)
    }

    /// `fills`: se reparte el ancho con las demás.
    private func choice(_ title: String, isOn: Bool, fills: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation(.snappy) { action() }
            Haptics.selection()
        } label: {
            Text(title).font(.subheadline.weight(.semibold))
                .foregroundStyle(isOn ? Palette.onColor : Palette.textPrimary)
                .padding(.horizontal, typeSize.isAccessibilitySize && !fills ? 12 : 0)
                .frame(minWidth: fills ? 0 : 50, maxWidth: fills ? .infinity : nil, minHeight: 44)
                .background(isOn ? Palette.accent : Palette.nested, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(question.text) \(title)")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Qué preguntas aparecen en el diario.
struct JournalQuestionsSettings: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        AppForm {
            ForEach(JournalQuestion.categories(JournalCatalog.questions), id: \.name) { category in
                Section(category.name) {
                    ForEach(category.questions) { q in
                        Toggle(q.text, isOn: Binding(get: { model.settings.journalEnabled[q.key] ?? q.enabledByDefault },
                                                     set: { v in model.updateSettings { $0.journalEnabled[q.key] = v } }))
                            .font(.subheadline)
                            .switchTint()
                    }
                }
            }
        }
        .navigationTitle("Preguntas del diario")
        .navigationBarTitleDisplayMode(.inline)
    }
}
