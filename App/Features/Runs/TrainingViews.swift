import SwiftUI
import WorkoutKit
import MetricsKit
import Insights
import RunKit

// El plan de entrenamiento y los entrenos estructurados (doc. 18 §7).

// MARK: - Formatos

extension RunFormat {
    static func goal(_ g: StepGoal) -> String {
        switch g {
        case .distance(let m): return planned(m, digits: 2)
        case .time(let s): return s >= 60 && s.truncatingRemainder(dividingBy: 60) == 0 ? "\(Int(s / 60)) min" : time(s)
        case .open: return "Libre"
        }
    }

    static func target(_ t: WorkoutTarget) -> String? {
        if let f = t.paceFast, let s = t.paceSlow { return "\(pace(f))–\(pace(s)) /km" }
        if let z = t.heartRateZone { return "Zona \(z) de FC" }
        return nil
    }

    static func weekday(_ d: LocalDate) -> String { Format.sentenceStart(Format.weekdayName(d)) }

    /// «Hoy», «Mañana» o «Sábado 26».
    static func day(_ d: LocalDate, today: LocalDate) -> String {
        switch d.days(since: today) {
        case 0: return "Hoy"
        case 1: return "Mañana"
        default: return "\(weekday(d)) \(d.day)"
        }
    }

    /// «21–27 dic» o «28 dic – 3 ene».
    static func week(_ start: LocalDate) -> String {
        let end = start.adding(days: 6)
        let last = "\(end.day) \(Format.monthName(end.month).prefix(3))"
        return start.month == end.month ? "\(start.day)–\(last)" : "\(start.day) \(Format.monthName(start.month).prefix(3)) – \(last)"
    }

    /// Lo que mide un entreno: «4,7 km · 28 min».
    static func size(_ w: StructuredWorkout) -> String { planned(w.estimatedMeters) + " · " + Format.duration(minutes: w.estimatedSeconds / 60) }

    /// Lo que se ha mandado del plan al Watch.
    static func sentToWatch(_ n: Int) -> String {
        n == 0 ? "No queda ninguna sesión en las dos próximas semanas."
            : "\(count(n, "sesión mandada", "sesiones mandadas")) al Watch: \(n == 1 ? "está" : "están") en Entreno › Programados."
    }
}

extension SessionKind {
    var symbol: String {
        switch self {
        case .easy, .recovery: return "figure.walk.motion"
        case .long: return "road.lanes"
        case .strides: return "hare"
        case .hills: return "mountain.2"
        case .race: return "flag.checkered"
        default: return "bolt.heart"
        }
    }
}

extension StructuredWorkout {
    /// El ritmo que le da nombre: el de su primer paso fuerte o, si no lo tiene, el del rodaje.
    var mainTarget: String? {
        let steps = blocks.flatMap(\.steps)
        return (steps.first { $0.purpose == .work } ?? steps.first).flatMap { RunFormat.target($0.target) }
    }

    /// Todo a un ritmo (un rodaje suave) no tiene forma que enseñar: sería una barra plana.
    var hasShape: Bool {
        [warmup, cooldown].compactMap { $0 }.count + blocks.reduce(0) { $0 + max(1, $1.iterations) * $1.steps.count } > 1
    }
}

// MARK: - La forma de un entreno

/// Cada paso, una barra tan ancha como lo que dura y tan alta como su intensidad: se ve si son series, una tirada o un progresivo.
struct WorkoutShape: View {
    let workout: StructuredWorkout
    var height: CGFloat = 52
    var color: Color = Palette.strain
    /// Qué parte del ancho ocupa: para comparar dos a la misma escala de tiempo.
    var share: Double = 1

    private struct Step {
        var seconds: Double
        /// De 0 a 1.
        var level: Double
        var isWork: Bool
    }

    private var steps: [Step] {
        var all: [WorkoutStepPlan] = [workout.warmup].compactMap { $0 }
        for block in workout.blocks {
            for _ in 0..<max(1, block.iterations) { all += block.steps }
        }
        all += [workout.cooldown].compactMap { $0 }
        let paces = all.filter { $0.purpose == .work }.map { $0.target.paceMid ?? $0.expectedPace }
        let fastest = paces.min() ?? 0, slowest = paces.max() ?? 0
        return all.filter { $0.seconds > 0 }.map { Step(seconds: $0.seconds, level: level($0, fastest: fastest, slowest: slowest), isWork: $0.purpose == .work) }
    }

    /// Lo fuerte, arriba (en un progresivo, cada tramo más que el anterior); el trote entre series, abajo.
    private func level(_ step: WorkoutStepPlan, fastest: Double, slowest: Double) -> Double {
        switch step.purpose {
        case .recovery: return 0.24
        case .warmup, .cooldown: return 0.38
        case .steady: return 0.52
        case .work:
            guard slowest - fastest > 8 else { return 1 }
            return 0.74 + 0.26 * (slowest - (step.target.paceMid ?? step.expectedPace)) / (slowest - fastest)
        }
    }

    var body: some View {
        let steps = self.steps
        Canvas { context, size in
            let total = steps.reduce(0) { $0 + $1.seconds }
            guard total > 0 else { return }
            let gap: CGFloat = steps.count > 36 ? 1 : 2
            let width = size.width * CGFloat(share) - gap * CGFloat(steps.count - 1)
            var x: CGFloat = 0
            for step in steps {
                let w = max(1, width * CGFloat(step.seconds / total)), h = size.height * CGFloat(step.level)
                let bar = Path(roundedRect: CGRect(x: x, y: size.height - h, width: w, height: h), cornerRadius: min(5, w / 2))
                context.fill(bar, with: .color(color.opacity(step.isWork ? 1 : 0.4)))
                x += w + gap
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

// MARK: - En «Correr»

/// Lo próximo que toca y la semana del plan; sin plan, cómo tener uno.
struct TrainingCard: View {
    @Environment(AppModel.self) private var model
    let runs: RunsModel
    @State private var settingUp = false

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            if let plan = runs.plan {
                let days = runs.runDays(model: model)
                let week = plan.week(containing: runs.today)
                SectionTitle("Tu plan", detail: week.map { "semana \($0.index) de \(plan.weeks.count) · \($0.phase.label)" } ?? "")
                if let next = plan.sessions.sorted(by: { $0.date < $1.date }).first(where: { runs.status(of: $0, runs: days).isPending }) {
                    NextSessionCard(session: next, runs: runs)
                }
                weekCard(plan, week, days)
            } else {
                Callout(symbol: "calendar.badge.plus", title: "Un plan a tu medida", message: runs.goal == nil
                    ? "Añade una carrera objetivo y tendrás semanas con rodajes, tirada larga y series a tus ritmos."
                    : "Semanas con rodajes, tirada larga y series a tus ritmos, que puedes mandar al Apple Watch.") {
                    if runs.goal != nil {
                        Button("Crear mi plan") { settingUp = true }.buttonStyle(.primary).disabled(runs.context.vdot == nil).padding(.top, 10)
                    }
                }
                if runs.context.vdot != nil { Card(padding: 8, spacing: 0) { library } }
            }
        }
        .sheet(isPresented: $settingUp) { PlanSetupSheet() }
    }

    private func weekCard(_ plan: TrainingPlan, _ week: PlanWeek?, _ days: [RunDay]) -> some View {
        Card(spacing: 14) {
            if let week {
                let done = week.sessions.filter { if case .done = runs.status(of: $0, runs: days) { return true } else { return false } }.count
                SectionHeader(title: "Esta semana", trailing: "\(done) de \(week.sessions.count) hechos")
                ForEach(week.sessions) { s in
                    NavigationLink { PlannedSessionView(session: s, runs: runs) } label: {
                        SessionRow(session: s, status: runs.status(of: s, runs: days), today: runs.today)
                    }
                    .buttonStyle(.pressable)
                }
            }
            PlanNotice(plan: plan, runs: runs) { settingUp = true }
            RowDivider()
            NavigationLink { PlanView() } label: { CardLinkLabel(title: "El plan completo", symbol: "calendar") }.buttonStyle(.pressable)
            if runs.context.vdot != nil {
                NavigationLink { WorkoutLibraryView() } label: { CardLinkLabel(title: "Entrenos sueltos", symbol: "applewatch") }.buttonStyle(.pressable)
            }
        }
    }

    private var library: some View {
        NavigationLink { WorkoutLibraryView() } label: { RunLinkRow(title: "Entrenos sueltos para el Watch", symbol: "applewatch") }.buttonStyle(.pressable)
    }
}

/// Lo próximo del plan, en grande: qué es, cuánto mide, a qué ritmo y su forma.
private struct NextSessionCard: View {
    let session: PlannedSession
    let runs: RunsModel

    var body: some View {
        let w = session.workout
        NavigationLink { PlannedSessionView(session: session, runs: runs) } label: {
            Card(spacing: 14, tint: Palette.strain) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(RunFormat.day(session.date, today: runs.today)).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.strain)
                        Spacer(minLength: 8)
                        Chevron()
                    }
                    Text(w.title).font(.title2.weight(.bold)).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                    Text([RunFormat.size(w), w.mainTarget].compactMap { $0 }.joined(separator: " · "))
                        .font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                if w.hasShape { WorkoutShape(workout: w) }
            }
        }
        .buttonStyle(.pressable)
    }
}

/// Lo que hay que saber del plan: que conviene rehacerlo o que no llega a la tirada larga que pide la carrera, y qué lo arregla.
private struct PlanNotice: View {
    let plan: TrainingPlan
    let runs: RunsModel
    let rebuild: () -> Void

    var body: some View {
        if let reason = runs.rebuildReason {
            notice(reason, canRebuild: true)
        } else if let s = runs.shortfall {
            notice(text(s), canRebuild: canRebuild(s))
        }
    }

    private func notice(_ text: String, canRebuild: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(text, systemImage: "exclamationmark.triangle.fill")
                .labelStyle(TintedIconLabel(tint: Palette.recoveryMedium)).font(.subheadline)
            if canRebuild { Button("Rehacer el plan", action: rebuild).buttonStyle(.bordered) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
    }

    private func canRebuild(_ s: PlanShortfall) -> Bool {
        switch s.remedy {
        case .rebuild, .moreDays: return true
        case .moreWeeks, .moreKm: return false
        }
    }

    private func text(_ s: PlanShortfall) -> String {
        func km(_ value: Double) -> String { RunFormat.planned(value * 1000) }
        let reach = "tu tirada más larga será de \(km(s.longestKm)), y para esta carrera conviene llegar a unos \(Int(s.wantedKm))\(Format.space)km."
        switch s.remedy {
        case .rebuild(let longest):
            return "En este plan, \(reach) Con lo que corres ahora, si lo rehaces llegará a \(km(longest))."
        case .moreDays(let days, let longest):
            return "Con \(plan.daysPerWeek) días por semana, \(reach) Con \(days) llegaría a \(km(longest)): puedes cambiarlo al rehacer el plan."
        case .moreWeeks:
            return "Con los km que corres ahora y las semanas que quedan, \(reach) Subir más deprisa sería arriesgado: si puedes, date más semanas o prepara antes una más corta."
        case .moreKm:
            return "Con los km que corres ahora, \(reach) Subir más deprisa sería arriesgado: conviene sumar antes más km por semana o preparar una más corta."
        }
    }
}

/// Una sesión del plan: su día, qué es, cuánto mide y cómo quedó.
struct SessionRow: View {
    let session: PlannedSession
    let status: SessionStatus
    let today: LocalDate

    var body: some View {
        let isToday = session.date == today
        HStack(spacing: 12) {
            VStack(spacing: -1) {
                Text(Format.weekdayLetter(session.date)).font(.caption.weight(.semibold)).opacity(0.75)
                Text("\(session.date.day)").metric(17, .semibold)
            }
            .foregroundStyle(isToday ? Palette.onColor : Palette.textPrimary)
            .frame(minWidth: 42, minHeight: 46)
            .background(isToday ? Palette.accent : Palette.nested, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(session.workout.title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).lineLimit(2)
                Text(RunFormat.size(session.workout)).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 4)
            mark
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(RunFormat.day(session.date, today: today)): \(session.workout.title), \(RunFormat.size(session.workout))")
        .accessibilityValue(spoken)
    }

    @ViewBuilder private var mark: some View {
        switch status {
        case .done: Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Palette.recoveryHigh)
        case .partial: Image(systemName: "circle.lefthalf.filled").font(.title3).foregroundStyle(Palette.recoveryMedium)
        case .missed: Image(systemName: "minus.circle").font(.title3).foregroundStyle(Palette.textSecondary)
        case .today, .upcoming: Image(systemName: session.workout.kind.symbol).font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
    }

    private var spoken: String {
        switch status {
        case .done: return "hecha"
        case .partial: return "hecha en parte"
        case .missed: return "sin hacer"
        case .today, .upcoming: return "pendiente"
        }
    }
}

// MARK: - El plan completo

struct PlanSetupSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var days = 4
    @State private var longDay = 7

    var body: some View {
        let ready = model.runs.canBuildPlan
        let most = model.runs.maxPlanDays
        NavigationStack {
            AppForm {
                if !ready {
                    Section {
                        Label("Hace falta alguna carrera reciente con FC, o una marca de 3 km o más, para saber tus ritmos. En cuanto la tengas, podrás hacer el plan.",
                              systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                    }
                }
                Section {
                    if most > 3 {
                        Picker("Días de carrera a la semana", selection: $days) {
                            ForEach(Array(3...most), id: \.self) { Text("\($0)").tag($0) }
                        }
                        .pickerStyle(.segmented)
                    } else {
                        LabeledContent("Días de carrera a la semana", value: "3")
                    }
                } header: {
                    Text("Días de carrera a la semana")
                } footer: {
                    if most < 6 { Text("Con los km que corres ahora caben hasta \(most): con más, los rodajes serían demasiado cortos.") }
                }
                Section {
                    Picker("Tirada larga", selection: $longDay) {
                        // 28/9/2026 fue lunes: de ahí, los siete días.
                        ForEach(1...7, id: \.self) { d in
                            Text(RunFormat.weekday(LocalDate(year: 2026, month: 9, day: 28).adding(days: d - 1))).tag(d)
                        }
                    }
                } footer: {
                    Text("Parte de lo que has corrido las últimas 4 semanas y sube poco a poco, con una semana de descarga cada cuatro. La tirada larga crece como mucho un 10 % y las series nunca son más largas que ella.")
                }
            }
            .navigationTitle("Tu plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Crear") {
                        model.runs.createPlan(daysPerWeek: days, longRunWeekday: longDay, model: model)
                        Haptics.success()
                        dismiss()
                    }
                    .disabled(!ready)
                }
            }
            .onAppear {
                if let plan = model.runs.plan {
                    days = plan.daysPerWeek
                    longDay = plan.longRunWeekday
                }
                days = min(days, most)
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// El plan de principio a fin: los km de cada semana, sus fases y, dentro de cada semana, las sesiones.
struct PlanView: View {
    @Environment(AppModel.self) private var model
    @State private var settingUp = false
    @State private var confirmDelete = false
    @State private var sending = false
    @State private var message: String?

    private struct Phase: Identifiable {
        var phase: PlanPhase
        var weeks: [PlanWeek]
        var id: Int { weeks.first?.index ?? 0 }
    }

    private static func phases(_ plan: TrainingPlan) -> [Phase] {
        var out: [Phase] = []
        for week in plan.weeks {
            if out.last?.phase == week.phase { out[out.count - 1].weeks.append(week) } else { out.append(Phase(phase: week.phase, weeks: [week])) }
        }
        return out
    }

    var body: some View {
        let runs = model.runs
        ScrollView {
            LazyVStack(alignment: .leading, spacing: Metrics.gap) {
                if let plan = runs.plan {
                    let days = runs.runDays(model: model)
                    let current = plan.week(containing: runs.today)?.index
                    overview(plan, current: current, days: days, runs: runs)
                    if let message { Callout(symbol: "applewatch", title: message) }
                    ForEach(Self.phases(plan)) { group in
                        SectionTitle(group.phase.label, detail: Self.span(group.weeks))
                        Text(group.phase.purpose).font(.subheadline).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4)
                            .fixedSize(horizontal: false, vertical: true)
                        ForEach(group.weeks) { week in
                            PlanWeekCard(week: week, runs: runs, days: days, isCurrent: week.index == current)
                        }
                    }
                } else {
                    StateCard(symbol: "calendar.badge.exclamationmark", title: "No hay plan", message: "Créalo desde Correr, con tu carrera objetivo.")
                }
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Plan de entrenamiento")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        Task { await sendUpcoming() }
                    } label: { Label("Mandar las próximas sesiones al Watch", systemImage: "applewatch") }
                        .disabled(sending || !WatchWorkouts.isSupported)
                    Button { settingUp = true } label: { Label("Rehacer el plan", systemImage: "arrow.clockwise") }
                    Button(role: .destructive) { confirmDelete = true } label: { Label("Borrar el plan", systemImage: "trash") }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .accessibilityLabel("Opciones del plan")
            }
        }
        .sheet(isPresented: $settingUp) { PlanSetupSheet() }
        .confirmationDialog("¿Borrar el plan?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Borrar", role: .destructive) { model.runs.deletePlan(model: model) }
        } message: {
            Text("También se quitan del Apple Watch las sesiones que le hayas mandado.")
        }
    }

    /// «semanas 1–4» o «semana 11».
    private static func span(_ weeks: [PlanWeek]) -> String {
        guard let first = weeks.first?.index, let last = weeks.last?.index else { return "" }
        return first == last ? "semana \(first)" : "semanas \(first)–\(last)"
    }

    private func overview(_ plan: TrainingPlan, current: Int?, days: [RunDay], runs: RunsModel) -> some View {
        let raceDay = LocalDate(plan.goal.date, utcOffsetSeconds: runs.offset)
        return Card(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(plan.goal.name.isEmpty ? RunFormat.planned(plan.goal.distanceM, digits: 2) : plan.goal.name)
                    .font(.title2.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                Text("\(Format.longDate(raceDay)) · \(plan.daysPerWeek) días por semana").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            PlanVolumeBars(plan: plan, current: current, done: Self.done(plan, days))
            MeasureGrid {
                Stat(name: "semana", value: current.map { "\($0) de \(plan.weeks.count)" })
                Stat(name: "hecho hasta hoy", value: PlanBuilder.adherence(plan, runs: days, today: runs.today).map { "\(Int(($0 * 100).rounded()))" }, unit: "%")
                Stat(name: "tirada más larga", value: plan.longestLongKm.map { Format.decimal($0, digits: 0) }, unit: "km")
            }
            PlanNotice(plan: plan, runs: runs) { settingUp = true }
        }
    }

    /// Los km corridos en cada semana del plan, sin contar dos veces la misma carrera.
    private static func done(_ plan: TrainingPlan, _ days: [RunDay]) -> [Int: Double] {
        var seen: Set<String> = []
        var km: [Int: Double] = [:]
        for run in days where seen.insert(run.id).inserted {
            if let week = plan.week(containing: run.date) { km[week.index, default: 0] += run.distanceM / 1000 }
        }
        return km
    }

    private func sendUpcoming() async {
        sending = true
        defer { sending = false }
        do {
            message = RunFormat.sentToWatch(try await model.runs.sendPlanToWatch(model: model))
            Haptics.success()
        } catch {
            message = error.localizedDescription
        }
    }
}

/// Los km de cada semana del plan: lo que toca, a media luz, y lo que llevas, encima. La semana de la carrera acaba en la bandera.
private struct PlanVolumeBars: View {
    let plan: TrainingPlan
    let current: Int?
    let done: [Int: Double]

    var body: some View {
        let top = max(1, plan.weeks.map(\.plannedKm).max() ?? 1, done.values.max() ?? 0)
        VStack(spacing: 6) {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(plan.weeks) { week in bar(week, top: top) }
            }
            HStack(spacing: 4) {
                ForEach(plan.weeks) { week in
                    Group {
                        if week.phase == .race { Image(systemName: "flag.checkered") } else { Text("\(week.index)") }
                    }
                    .font(.caption.weight(week.index == current ? .bold : .regular)).monospacedDigit()
                    .foregroundStyle(week.index == current ? Palette.textPrimary : Palette.textSecondary)
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(maxWidth: .infinity)
                }
            }
            .dynamicTypeSize(...DynamicTypeSize.large)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Km de cada semana del plan")
        .accessibilityValue(plan.weeks.map { "semana \($0.index), \(Int($0.plannedKm.rounded())) km" }.joined(separator: "; "))
    }

    private func bar(_ week: PlanWeek, top: Double) -> some View {
        let height: Double = 88
        let planned = height * week.plannedKm / top, run = height * min(top, done[week.index] ?? 0) / top
        return ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Palette.strain.opacity(week.index == current ? 0.45 : 0.25))
                .frame(height: max(3, planned))
            RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Palette.strain).frame(height: run)
        }
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .bottom)
    }
}

/// Una semana del plan: cerrada, sus días de un vistazo; abierta, sus sesiones. La de ahora sale abierta.
private struct PlanWeekCard: View {
    let week: PlanWeek
    let runs: RunsModel
    let days: [RunDay]
    let isCurrent: Bool
    @State private var isOpen: Bool
    @Environment(\.dynamicTypeSize) private var typeSize

    init(week: PlanWeek, runs: RunsModel, days: [RunDay], isCurrent: Bool) {
        self.week = week
        self.runs = runs
        self.days = days
        self.isCurrent = isCurrent
        _isOpen = State(initialValue: isCurrent)
    }

    var body: some View {
        Card(spacing: 14) {
            Button {
                withAnimation(.snappy) { isOpen.toggle() }
            } label: {
                header
            }
            .buttonStyle(.plain)
            .accessibilityHint(isOpen ? "Cierra la semana" : "Enseña sus sesiones")
            if isOpen {
                ForEach(week.sessions) { s in
                    NavigationLink { PlannedSessionView(session: s, runs: runs) } label: {
                        SessionRow(session: s, status: runs.status(of: s, runs: days), today: runs.today)
                    }
                    .buttonStyle(.pressable)
                }
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("Semana \(week.index)").font(.headline).foregroundStyle(Palette.textPrimary).lineLimit(1).fixedSize()
                    if isCurrent { Pill(text: "Ahora", color: Palette.strain) }
                }
                Group {
                    Text("\(RunFormat.week(week.start)) · \(Int(week.plannedKm.rounded()))\(Format.space)km")
                    if week.isCutback { Text("Semana de descarga") }
                }
                .font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: 8)
            if !isOpen, !typeSize.isAccessibilitySize { dots }
            Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                .rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    /// Los siete días: con sesión, su inicial en un círculo (lleno si está hecha); sin ella, un punto.
    private var dots: some View {
        HStack(spacing: 3) {
            ForEach(0..<7, id: \.self) { i in
                if let s = week.sessions.first(where: { $0.date == week.start.adding(days: i) }) {
                    let isDone = Self.isDone(runs.status(of: s, runs: days))
                    Text(Format.weekdayLetter(s.date)).font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(isDone ? Palette.onColor : Palette.strain)
                        .frame(width: 18, height: 18)
                        .background(isDone ? Palette.strain : Palette.strain.opacity(0.16), in: Circle())
                } else {
                    Circle().fill(Palette.track).frame(width: 4, height: 4).frame(width: 10, height: 18)
                }
            }
        }
        .accessibilityHidden(true)
    }

    private static func isDone(_ status: SessionStatus) -> Bool {
        switch status {
        case .done, .partial: return true
        case .missed, .today, .upcoming: return false
        }
    }
}

// MARK: - Un entreno

struct WorkoutDetailView: View {
    let workout: StructuredWorkout
    var date: LocalDate?
    @Environment(AppModel.self) private var model
    @State private var preview = false
    @State private var sending = false
    @State private var message: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                hero
                actions.padding(.bottom, 8)
                steps
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle(workout.kind.label)
        .navigationSubtitle(date.map { RunFormat.day($0, today: model.runs.today) } ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .workoutPreview(WatchWorkouts.plan(workout), isPresented: $preview)
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 6) {
                Text(workout.title).font(.largeTitle.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                Text(workout.purpose).font(.body).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if workout.hasShape { WorkoutShape(workout: workout, height: 124) }
            MeasureGrid {
                Stat(name: "distancia", value: Format.decimal(workout.estimatedMeters / 1000), unit: "km", size: 26)
                Stat(name: "duración", time: workout.estimatedSeconds, size: 26)
                if let target = workout.mainTarget {
                    Stat(name: target.hasSuffix(" /km") ? "por km" : "intensidad", value: target.replacingOccurrences(of: " /km", with: ""), size: 26)
                }
            }
        }
        .padding(.vertical, 14)
        .glow(Palette.strain, strength: 0.8)
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow(alignment: .center, spacing: 10) {
                Button {
                    Task { await send() }
                } label: {
                    Label(sending ? "Mandando…" : "Mandar al Watch", systemImage: "applewatch").lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .disabled(sending || !WatchWorkouts.isSupported)
                Button("Vista previa") { preview = true }.buttonStyle(.bordered)
            }
            .controlSize(.large)
            if !WatchWorkouts.isSupported {
                Text("Hace falta un Apple Watch emparejado con watchOS 10 o posterior.").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            if let message { Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
        }
    }

    private var steps: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Paso a paso")
            if let w = workout.warmup { step(w) }
            ForEach(Array(workout.blocks.enumerated()), id: \.offset) { _, block in
                if block.iterations > 1 {
                    HStack(alignment: .center, spacing: 14) {
                        Text("\(block.iterations) ×").metric(22).foregroundStyle(Palette.strain).accessibilityLabel("Repite \(block.iterations) veces")
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(Array(block.steps.enumerated()), id: \.offset) { _, s in step(s) }
                        }
                    }
                    .padding(14)
                    .background(Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
                } else {
                    ForEach(Array(block.steps.enumerated()), id: \.offset) { _, s in step(s) }
                }
            }
            if let c = workout.cooldown { step(c) }
        }
    }

    private func step(_ s: WorkoutStepPlan) -> some View {
        HStack(spacing: 12) {
            Capsule().fill(Palette.strain.opacity(s.purpose == .work ? 1 : 0.35)).frame(width: 4).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.label).font(.subheadline.weight(.semibold))
                if let t = RunFormat.target(s.target) { Text(t).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary) }
            }
            Spacer(minLength: 8)
            Text(RunFormat.goal(s.goal)).metric(17, .semibold)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }

    private func send() async {
        sending = true
        defer { sending = false }
        let day = date.map { max($0, model.runs.today) } ?? model.runs.today
        do {
            try await model.runs.send(workout, on: day, planned: date == day, model: model)
            message = "Listo: en el Watch, en Entreno › Programados (\(Format.inSentence(RunFormat.day(day, today: model.runs.today))))."
            Haptics.success()
        } catch {
            message = error.localizedDescription
        }
    }
}

/// Entrenos sin plan, con tus ritmos de hoy: los de calidad y los suaves.
struct WorkoutLibraryView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let vdot = model.runs.context.vdot ?? 40
        let all = WorkoutLibrary.templates(vdot: vdot)
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                Text("Con tus ritmos de hoy (VDOT \(Format.decimal(vdot))). El reloj avisa si te sales del ritmo o de la zona de cada paso.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4).fixedSize(horizontal: false, vertical: true)
                section("Para ir más rápido", all.filter(\.kind.isQuality))
                section("Suaves y largos", all.filter { !$0.kind.isQuality })
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .navigationTitle("Entrenos sueltos")
        .navigationBarTitleDisplayMode(.inline)
    }

    @ViewBuilder
    private func section(_ title: String, _ list: [StructuredWorkout]) -> some View {
        SectionTitle(title)
        ForEach(list) { w in
            NavigationLink { WorkoutDetailView(workout: w, date: nil) } label: {
                Card(spacing: 12) {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(w.title).font(.headline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                            Text([RunFormat.size(w), w.mainTarget].compactMap { $0 }.joined(separator: " · "))
                                .font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary)
                        }
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 8)
                        Chevron().padding(.top, 4)
                    }
                    if w.hasShape { WorkoutShape(workout: w, height: 34) }
                }
            }
            .buttonStyle(.pressable)
        }
    }
}
