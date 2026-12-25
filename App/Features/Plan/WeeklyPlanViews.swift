import SwiftUI
import MetricsKit
import Insights

extension WeeklyPlanProgress {
    /// Verde si vas al día o por delante; amarillo si te estás quedando atrás.
    var color: Color { overall >= expected ? Palette.recoveryHigh : Palette.recoveryMedium }

    /// «Vas por delante», «vas al día»…
    var pace: String {
        if overall >= 1 { return "Plan cumplido" }
        let gap = overall - expected
        return gap >= 0.05 ? "Vas por delante" : (gap >= -0.02 ? "Vas al día" : "Vas algo por detrás")
    }
}

/// Tarjeta de «Hoy» con el progreso del plan (RF-PLA-02).
struct WeeklyPlanCard: View {
    let progress: WeeklyPlanProgress

    var body: some View {
        NavigationLink(value: DetailRoute.weeklyPlan) {
            Card(spacing: 12) {
                SectionHeader(title: "Plan semanal", trailing: "día \(progress.daysElapsed) de 7", opens: true)
                AdaptiveRow(spacing: 10) {
                    Quantity("\(progress.percent)", unit: "%", size: 32)
                    Text(progress.pace).font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
                ProgressMeter(progress: progress.overall, color: progress.color, expected: progress.overall >= 1 ? nil : progress.expected)
                if let behind = progress.mostBehind {
                    Text("Lo que más falta: \(Format.inSentence(behind.title)), \(behind.detail).")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .buttonStyle(.pressable)
        .zoomSource(.weeklyPlan)
    }
}

/// Pantalla del plan: progreso de la semana, objetivos y edición (RF-PLA-01…03).
struct WeeklyPlanView: View {
    @Environment(AppModel.self) private var model
    @State private var editing = false
    @State private var removing = false
    @State private var draftTemplate: WeeklyPlan.Template?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if !model.planAvailable {
                    StateCard(symbol: "hourglass", title: "Disponible tras 7 noches",
                              message: "El plan semanal se activa cuando haya al menos 7 noches con datos: así los objetivos parten de tu realidad.")
                } else if let progress = model.planProgress {
                    summary(progress)
                    Card(spacing: 18) {
                        SectionHeader(title: model.weeklyPlan.template == .custom ? "Objetivos" : model.weeklyPlan.template.title, trailing: "todos pesan igual")
                        ForEach(progress.items) { goalRow($0, expected: progress.expected) }
                    }
                    if let monday = model.lastWeekStart, let last = model.planProgress(weekStart: monday) {
                        Card {
                            SectionHeader(title: "Semana pasada", trailing: "\(last.percent) %")
                            ProgressMeter(progress: last.overall, color: Palette.textSecondary)
                        }
                    }
                    Text("El viernes te avisamos de cómo vas (si el aviso está activado) y el lunes el plan aparece en el informe semanal.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4)
                } else {
                    Text("Elige por dónde empezar; luego puedes ajustar cada objetivo.")
                        .font(.body).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4).padding(.bottom, 4)
                    ForEach(WeeklyPlan.Template.allCases) { t in
                        Button { draftTemplate = t } label: { templateCard(t) }.buttonStyle(.pressable)
                    }
                }
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Plan semanal")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if model.planAvailable, model.planProgress != nil {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button { editing = true } label: { Label("Editar el plan", systemImage: "slider.horizontal.3") }
                        Button(role: .destructive) { removing = true } label: { Label("Quitar el plan", systemImage: "trash") }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                    .accessibilityLabel("Opciones del plan")
                    .confirmationDialog("¿Quitar el plan semanal?", isPresented: $removing, titleVisibility: .visible) {
                        Button("Quitar el plan", role: .destructive) { withAnimation(.snappy) { model.saveWeeklyPlan(WeeklyPlan()) } }
                    }
                }
            }
        }
        .sheet(isPresented: $editing) {
            WeeklyPlanEditor(plan: model.weeklyPlan)
        }
        .sheet(item: $draftTemplate) { t in
            WeeklyPlanEditor(plan: WeeklyPlan(goals: WeeklyPlan.goals(for: t), template: t, createdAt: Date()))
        }
    }

    /// El bisel marca hasta dónde tocaría haber llegado hoy.
    private func summary(_ p: WeeklyPlanProgress) -> some View {
        let done = p.items.filter(\.isDone).count
        return DialStage(color: p.color, bottomLeading: DialNote(value: "\(done) de \(p.items.count)", caption: "objetivos cumplidos"),
                         bottomTrailing: DialNote(value: "\(Int((p.expected * 100).rounded())) %", caption: "tocaría hoy")) {
            Dial(progress: p.overall, color: p.color, ticks: 140, major: 20, bezel: [DialArc(range: 0...Swift.min(1, p.expected), color: Palette.textSecondary)]) { u in
                DialCenter(title: "Día \(p.daysElapsed) de 7", value: Double(p.percent), suffix: "%", unit: u, size: 98) { Text(p.pace) }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func goalRow(_ item: WeeklyPlanProgress.Item, expected: Double) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            AdaptiveRow {
                Label(item.title, systemImage: item.isDone ? "checkmark.circle.fill" : item.goal.kind.symbolName)
                    .labelStyle(TintedIconLabel(tint: item.isDone ? Palette.recoveryHigh : Palette.textSecondary))
                    .fontWeight(.medium)
                Spacer(minLength: 8)
                Text(item.detail).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            .font(.subheadline)
            ProgressMeter(progress: item.fraction, color: item.isDone ? Palette.recoveryHigh : Palette.strain, expected: item.isDone ? nil : expected)
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(item.isDone ? "cumplido" : "")
    }

    private func templateCard(_ t: WeeklyPlan.Template) -> some View {
        Card {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(t.title).font(.headline).foregroundStyle(Palette.textPrimary)
                    Text(t.summary).font(.subheadline).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                Chevron()
            }
        }
    }
}

/// Editor de objetivos: meta semanal, umbral diario y hábito del diario.
struct WeeklyPlanEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var plan: WeeklyPlan

    init(plan: WeeklyPlan) {
        _plan = State(initialValue: plan)
    }

    var body: some View {
        NavigationStack {
            AppForm {
                ForEach($plan.goals) { $goal in
                    Section(goal.kind.label) {
                        goalEditor($goal)
                        Button("Quitar este objetivo", role: .destructive) {
                            let id = goal.id
                            withAnimation { plan.goals.removeAll { $0.id == id } }
                        }
                    }
                }
                Section {
                    Menu {
                        ForEach(WeeklyPlan.Goal.Kind.allCases) { kind in
                            Button(kind.label) {
                                var g = WeeklyPlan.Goal(kind: kind)
                                if kind == .habitDays { g.habitKey = "alcohol"; g.habitDesired = false }
                                plan.goals.append(g)
                            }
                        }
                    } label: {
                        Label("Añadir objetivo", systemImage: "plus.circle.fill")
                    }
                } footer: {
                    if model.settings.demoMode {
                        Text("En el modo demostración el plan no se guarda.")
                    }
                }
            }
            .navigationTitle(plan.template.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        var p = plan
                        if p.createdAt.timeIntervalSince1970 == 0 { p.createdAt = Date() }
                        model.saveWeeklyPlan(p)
                        Haptics.success()
                        dismiss()
                    }
                    .disabled(plan.goals.isEmpty)
                }
            }
        }
    }

    @ViewBuilder
    private func goalEditor(_ goal: Binding<WeeklyPlan.Goal>) -> some View {
        let kind = goal.wrappedValue.kind
        if kind.countsDays {
            Stepper("\(Int(goal.wrappedValue.target)) \(kind == .sleepNights ? "noches" : "días") por semana",
                    value: goal.target, in: 1...7, step: 1)
        } else {
            Stepper("\(Int(goal.wrappedValue.target)) min por semana", value: goal.target, in: 10...900, step: 10)
        }
        switch kind {
        case .sleepNights:
            Stepper("Dormir \(Format.decimal(goal.wrappedValue.threshold ?? 7)) h o más",
                    value: Binding(get: { goal.wrappedValue.threshold ?? 7 }, set: { goal.wrappedValue.threshold = $0 }),
                    in: 5...10, step: 0.5)
        case .stepDays:
            Stepper("\(Format.thousands(goal.wrappedValue.threshold ?? 8000)) pasos o más",
                    value: Binding(get: { goal.wrappedValue.threshold ?? 8000 }, set: { goal.wrappedValue.threshold = $0 }),
                    in: 2000...25_000, step: 500)
        case .habitDays:
            Picker("Hábito", selection: Binding(get: { goal.wrappedValue.habitKey ?? "alcohol" }, set: { goal.wrappedValue.habitKey = $0 })) {
                ForEach(JournalCatalog.questions.filter { $0.answerType == .yesNo }) { q in
                    Text(Format.sentenceStart(q.shortLabel)).tag(q.key)
                }
            }
            Picker("Objetivo", selection: Binding(get: { goal.wrappedValue.habitDesired ?? true }, set: { goal.wrappedValue.habitDesired = $0 })) {
                Text("Hacerlo").tag(true)
                Text("Evitarlo").tag(false)
            }
            .pickerStyle(.segmented)
        default:
            EmptyView()
        }
    }
}
