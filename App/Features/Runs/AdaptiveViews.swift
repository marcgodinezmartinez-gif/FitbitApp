import SwiftUI
import Charts
import MetricsKit
import Insights
import RunKit

// Plan que se adapta a ti y estrategia de carrera (doc. 18 §7–8).

/// Lo que propone el plan hoy: más suave si no has recuperado, recolocar una sesión que te saltaste o ritmos al día.
/// Nunca cambia nada solo: con «Cambiar» se aplica (y se puede deshacer) y con «Ahora no» se deja. También avisa si el Apple Watch
/// se ha quedado con lo de antes.
struct PlanAdjustmentsCard: View {
    @Environment(AppModel.self) private var model
    let runs: RunsModel
    /// En Hoy: solo lo que cambia lo de hoy.
    var todayOnly = false
    @State private var sending = false
    @State private var message: String?

    var body: some View {
        let today = runs.today
        let list = runs.adjustments(model: model).filter { !todayOnly || $0.affects(today) }
        let change = runs.lastChange.flatMap { $0.day == today && (!todayOnly || $0.affectsToday) ? $0 : nil }
        let behind = runs.watchChanges(model: model, todayOnly: todayOnly)
        if !list.isEmpty || change != nil || !behind.isEmpty || message != nil {
            Card(spacing: 16) {
                SectionHeader(title: list.isEmpty && change == nil ? "Tu plan en el Watch" : todayOnly ? "Tu plan de hoy" : "Tu plan se adapta")
                ForEach(list) { a in row(a) }
                if let change {
                    changed(change, behind: behind)
                } else if !behind.isEmpty {
                    outdatedWatch(behind)
                } else if let message {
                    updatedWatch(message)
                }
            }
        }
    }

    private func row(_ a: PlanAdjustment) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(a.title).font(.title3.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                Text(a.reason).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            if let plan = runs.plan {
                let changes = a.changes(in: plan, from: runs.today)
                if !changes.isEmpty { PlanChanges(changes: changes, today: runs.today) }
            }
            AdaptiveRow(alignment: .center, spacing: 10) {
                Button("Cambiar") {
                    withAnimation(.snappy) { runs.accept(a, model: model) }
                    message = nil
                    Haptics.success()
                }
                .buttonStyle(.primary)
                Button("Ahora no") { withAnimation(.snappy) { runs.dismiss(a, model: model) } }
                    .buttonStyle(.bordered)
            }
        }
    }

    /// El icono a la izquierda y, a su derecha, qué pasa, por qué y los botones.
    private func line<Actions: View>(_ title: String, detail: String?, symbol: String, color: Color, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: symbol, color: color, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
                actions().padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Lo que acabas de cambiar: mandarlo al reloj o volver atrás.
    private func changed(_ change: RunsModel.PlanChange, behind: Set<WatchPlan.Part>) -> some View {
        notice("Hecho · \(change.text)", symbol: "checkmark.circle.fill", color: Palette.recoveryHigh, detail: message,
               canSend: !behind.isEmpty || runs.isUnsureOnWatch(change), canUndo: true) {
            runs.setLastChange(nil, model: model)
            runs.ignoreWatchChanges(model: model, todayOnly: todayOnly)
        }
    }

    /// El reloj lleva lo de antes de un cambio: sigue saliendo hasta que lo mandes o digas que no hace falta.
    private func outdatedWatch(_ behind: Set<WatchPlan.Part>) -> some View {
        let what = behind == [.plan] ? "Tu plan ha cambiado desde que lo mandaste."
            : behind == [.strategy] ? "Tu estrategia de carrera ha cambiado desde que la mandaste."
            : "Tu plan y tu estrategia de carrera han cambiado desde que los mandaste."
        return notice("El Apple Watch no está al día", symbol: "applewatch", color: Palette.recoveryMedium, detail: message ?? what,
                      canSend: true, canUndo: false) { runs.ignoreWatchChanges(model: model, todayOnly: todayOnly) }
    }

    /// Mandado: la confirmación se va sola.
    private func updatedWatch(_ message: String) -> some View {
        notice("El Apple Watch está al día", symbol: "checkmark.circle.fill", color: Palette.recoveryHigh, detail: message,
               canSend: false, canUndo: false) {}
            .task(id: message) {
                try? await Task.sleep(for: .seconds(10))
                if !Task.isCancelled { withAnimation(.snappy) { self.message = nil } }
            }
    }

    private func notice(_ text: String, symbol: String, color: Color, detail: String?, canSend: Bool, canUndo: Bool,
                        close: @escaping () -> Void) -> some View {
        line(text, detail: detail, symbol: symbol, color: color) {
            if canSend && WatchWorkouts.isSupported || canUndo {
                AdaptiveRow(alignment: .center, spacing: 10) {
                    if canSend && WatchWorkouts.isSupported {
                        Button {
                            Task { await send() }
                        } label: {
                            Label(sending ? "Mandando…" : "Actualizar en el Watch", systemImage: "applewatch")
                        }
                        .buttonStyle(.primary)
                        .disabled(sending)
                    }
                    if canUndo {
                        Button("Deshacer") {
                            withAnimation(.snappy) { runs.undoLastChange(model: model) }
                            message = nil
                        }
                        .buttonStyle(.bordered)
                        .disabled(sending)
                    }
                }
            }
        }
        // Sitio para la X, que va en la esquina.
        .padding(.trailing, 26)
        .overlay(alignment: .topTrailing) {
            Button {
                withAnimation(.snappy) {
                    close()
                    message = nil
                }
            } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, -10)
            .padding(.trailing, -12)
            .accessibilityLabel("Cerrar")
            .disabled(sending)
        }
    }

    private func send() async {
        sending = true
        defer { sending = false }
        do {
            let text = RunFormat.sentToWatch(try await runs.sendPlanToWatch(model: model))
            withAnimation(.snappy) { message = text }
            Haptics.success()
        } catch {
            message = error.localizedDescription
        }
    }

}

/// Lo que cambia: hoy, lo que tocaba y lo que se propone, con sus formas a la misma escala de tiempo; los demás días, en una línea.
private struct PlanChanges: View {
    let changes: [PlanDayChange]
    let today: LocalDate

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let main = changes.first(where: { $0.date == today }) {
                let longest = max(main.before?.estimatedSeconds ?? 0, main.after?.estimatedSeconds ?? 0, 1)
                AdaptiveRow(alignment: .top, spacing: 16) {
                    side("Tocaba", main.before, longest, isNew: false)
                    side("Propuesta", main.after, longest, isNew: true)
                }
                .padding(.bottom, 2)
            }
            ForEach(changes.filter { $0.date != today }) { change in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(RunFormat.day(change.date, today: today)).fontWeight(.semibold).frame(minWidth: 82, alignment: .leading)
                    Text(change.before?.kind.label ?? "Descanso").foregroundStyle(Palette.textSecondary)
                    Image(systemName: "arrow.right").font(.caption.weight(.semibold)).foregroundStyle(Palette.textSecondary).accessibilityLabel("pasa a")
                    Text(change.after?.kind.label ?? "Descanso").fontWeight(.semibold)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
    }

    private func side(_ title: String, _ workout: StructuredWorkout?, _ longest: Double, isNew: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
            if let workout {
                WorkoutShape(workout: workout, height: 40, color: isNew ? Palette.strain : Palette.textSecondary, share: workout.estimatedSeconds / longest)
            } else {
                Capsule().fill(Palette.track).frame(height: 4).frame(height: 40, alignment: .bottom)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(workout?.title ?? "Descanso").font(.subheadline.weight(.semibold)).foregroundStyle(isNew ? Palette.textPrimary : Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let workout { Text(RunFormat.size(workout)).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Estrategia de carrera

/// Cómo correr la carrera objetivo: el tiempo que persigues, el ritmo de cada km, consejos, el entreno para el Watch y una tira de
/// ritmos para llevar.
struct RaceStrategyView: View {
    @Environment(AppModel.self) private var model
    let runs: RunsModel
    @State private var sending = false
    @State private var message: String?
    @State private var band: Image?

    var body: some View {
        let strategy = runs.strategy
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    if let goal = runs.goal, let strategy {
                        hero(goal, strategy)
                        if !strategy.tips.isEmpty { tipsCard(strategy.tips) }
                        watchCard(goal, strategy)
                        if let band { bandCard(goal, band).id("band") }
                        SplitsCard(strategy: strategy)
                    } else {
                        StateCard(symbol: "flag.checkered", title: "Falta tu carrera o tu forma",
                                  message: "Añade tu carrera objetivo y alguna carrera con FC o una marca de 3 km o más: con eso sale tu estrategia.")
                    }
                }
                .padding(.horizontal, Metrics.page).padding(.bottom, 24)
            }
            .screenBackground()
            .navigationTitle("Estrategia de carrera")
            .navigationSubtitle(runs.goal?.title ?? "")
            .navigationBarTitleDisplayMode(.inline)
            .task(id: strategy) {
                renderBand(strategy)
                // Capturas de CI: se desplaza a la tira de ritmos.
                guard AppModel.screenshotScreen == "runs-band" else { return }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                proxy.scrollTo("band", anchor: .top)
            }
        }
    }

    private func hero(_ goal: GoalRace, _ s: RaceStrategy) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 0) {
                Text(s.isUserTarget ? "Tu objetivo" : "Tu predicción").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.strain)
                Quantity(RunFormat.time(s.targetSeconds), size: 68)
                Text("\(RunFormat.planned(goal.distanceM, digits: 2)) a \(RunFormat.pace(s.averagePace)) /km"
                    + (s.isUserTarget ? " · hoy harías \(RunFormat.time(s.predictedSeconds))" : ""))
                    .font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if s.splits.count > 2 { PacePlanChart(strategy: s) }
            Text(s.hasHills ? "A esfuerzo constante: más despacio en las subidas, algo más rápido en las bajadas y con una salida prudente."
                : "A ritmo constante, con una salida prudente.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 14)
        .glow(Palette.strain, strength: 0.8)
    }

    private func tipsCard(_ tips: [String]) -> some View {
        Card(spacing: 14) {
            SectionHeader(title: "Consejos")
            ForEach(tips, id: \.self) { tip in
                Label(tip, systemImage: "lightbulb").labelStyle(TintedIconLabel(tint: Palette.textSecondary)).font(.subheadline)
            }
        }
    }

    private func watchCard(_ goal: GoalRace, _ s: RaceStrategy) -> some View {
        Card(spacing: 14) {
            SectionHeader(title: "En el Apple Watch", trailing: RunFormat.count(s.segments.count, "tramo", "tramos"))
            ForEach(s.segments) { seg in DataRow(name: seg.label, value: RunFormat.planned(seg.distanceM, digits: 2)) }
            Button {
                Task { await send(goal, s) }
            } label: {
                Label(sending ? "Mandando…" : "Mandar al Apple Watch", systemImage: "applewatch").frame(maxWidth: .infinity)
            }
            .buttonStyle(.primary).controlSize(.large)
            .disabled(sending || !WatchWorkouts.isSupported || (runs.raceDay ?? runs.today) < runs.today)
            if let message { Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true) }
            Text("Empiézalo al cruzar la salida: no lleva calentamiento. El reloj avisa si te sales del ritmo de cada tramo por más de 5\u{00A0}s/\u{2060}km.")
                .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// La tira de ritmos tal como se comparte.
    private func bandCard(_ goal: GoalRace, _ band: Image) -> some View {
        Card(spacing: 14) {
            SectionHeader(title: "Tira de ritmos", trailing: "para la muñeca o el dorsal")
            band.resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxHeight: 280)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Tira con el ritmo y el tiempo de paso de cada km")
            ShareLink(item: band, preview: SharePreview("Tira de ritmos · \(goal.title)", image: band)) {
                Label("Compartir la tira", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).controlSize(.large)
        }
    }

    private func send(_ goal: GoalRace, _ s: RaceStrategy) async {
        sending = true
        defer { sending = false }
        do {
            try await runs.send(s, for: goal, model: model)
            message = "Listo: el día de la carrera estará en Entreno › Programados del Watch."
            Haptics.success()
        } catch {
            message = error.localizedDescription
        }
    }

    /// La tira de ritmos como imagen, para compartirla o imprimirla.
    @MainActor
    private func renderBand(_ strategy: RaceStrategy?) {
        guard let goal = runs.goal, let strategy else {
            band = nil
            return
        }
        let renderer = ImageRenderer(content: PaceBandView(goal: goal, strategy: strategy))
        renderer.scale = 3
        band = renderer.uiImage.map { Image(uiImage: $0) }
    }
}

/// El ritmo de cada km frente al medio: hacia arriba, más rápido; hacia abajo, más lento.
private struct PacePlanChart: View {
    let strategy: RaceStrategy
    @State private var selected: String?

    var body: some View {
        let splits = strategy.splits.filter { !$0.isTail }
        let average = strategy.averagePace
        let most = max(6, (splits.map { abs($0.paceSeconds - average) }.max() ?? 0).rounded(.up))
        let picked = selected.flatMap { label in splits.first { $0.label == label } }
        VStack(alignment: .leading, spacing: 8) {
            if let picked {
                ChartReadout(value: RunFormat.pace(picked.paceSeconds), unit: "/km", caption: caption(picked))
            } else {
                ChartReadout(value: RunFormat.pace(average), unit: "/km", caption: "de media · cada barra, un km")
            }
            Chart {
                bars(splits, picked)
                RuleMark(y: .value("Media", 0)).foregroundStyle(Palette.textSecondary).lineStyle(StrokeStyle(lineWidth: 1))
            }
            .chartXSelection(value: $selected)
            .chartYScale(domain: -most...most)
            .chartXAxis {
                AxisMarks(values: splits.map(\.label)) { value in
                    AxisValueLabel(centered: true) {
                        if splits.count <= 12 || (value.index + 1) % 5 == 0 { Text("\(value.index + 1)").foregroundStyle(Palette.textSecondary) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: [-most, 0, most]) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(RunFormat.pace(average - v)).monospacedDigit().foregroundStyle(Palette.textSecondary) }
                    }
                }
            }
            .frame(height: 150)
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    @ChartContentBuilder private func bars(_ splits: [StrategySplit], _ picked: StrategySplit?) -> some ChartContent {
        ForEach(splits) { split in
            BarMark(x: .value("Km", split.label), yStart: .value("Media", 0.0),
                    yEnd: .value("Frente a la media", strategy.averagePace - split.paceSeconds), width: .ratio(0.7))
                .foregroundStyle(Palette.strain.opacity(picked == nil || picked == split ? 1 : 0.35))
                .cornerRadius(3)
        }
    }

    private func caption(_ split: StrategySplit) -> String {
        ["km \(split.label)", abs(split.gradePct) >= 1 ? Format.signed(split.gradePct, digits: 1) + " %" : nil,
         "paso en \(RunFormat.time(split.cumulativeSeconds))"].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Km a km: el ritmo, la cuesta y el tiempo de paso.
private struct SplitsCard: View {
    let strategy: RaceStrategy

    var body: some View {
        Card(spacing: 12) {
            SectionHeader(title: "Km a km", trailing: "ritmo · paso")
            ForEach(strategy.splits) { split in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(split.label).font(.subheadline.weight(.bold)).frame(minWidth: 40, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        if abs(split.gradePct) >= 1 {
                            Label(Format.signed(split.gradePct, digits: 1) + " %", systemImage: split.gradePct > 0 ? "arrow.up.right" : "arrow.down.right")
                                .labelStyle(.titleAndIcon).monospacedDigit()
                        }
                        if let note = split.note { Text(note).fixedSize(horizontal: false, vertical: true) }
                    }
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                    Spacer(minLength: 8)
                    Text(RunFormat.pace(split.paceSeconds)).metric(17, .semibold)
                    Text(RunFormat.time(split.cumulativeSeconds)).font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary)
                        .frame(minWidth: 58, alignment: .trailing)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

/// Una sesión del plan: la carrera enseña su estrategia, que es lo que va al reloj; lo demás, su entreno.
struct PlannedSessionView: View {
    let session: PlannedSession
    let runs: RunsModel

    var body: some View {
        if session.workout.kind == .race, session.date == runs.raceDay, runs.strategy != nil {
            RaceStrategyView(runs: runs)
        } else {
            WorkoutDetailView(workout: session.workout, date: session.date)
        }
    }
}

/// Tira de ritmos para llevar en la muñeca o en el dorsal: tiempo de paso de cada km.
struct PaceBandView: View {
    let goal: GoalRace
    let strategy: RaceStrategy

    var body: some View {
        let columns = strategy.splits.count > 22 ? 2 : 1
        let perColumn = (strategy.splits.count + columns - 1) / columns
        VStack(alignment: .leading, spacing: 6) {
            Text(goal.title).font(.system(size: 15, weight: .bold, design: .rounded)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Text("\(RunFormat.time(strategy.targetSeconds)) · \(RunFormat.pace(strategy.averagePace)) /km de media")
                .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<columns, id: \.self) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(strategy.splits.dropFirst(c * perColumn).prefix(perColumn)) { split in row(split) }
                    }
                    .frame(width: 146)
                }
            }
        }
        .frame(width: CGFloat(columns) * 146 + CGFloat(columns - 1) * 14, alignment: .leading)
        .padding(14)
        .foregroundStyle(.black)
        .background(Color.white)
    }

    private func row(_ split: StrategySplit) -> some View {
        HStack(spacing: 6) {
            Text(split.label).font(.system(size: 11, weight: .bold, design: .rounded)).frame(width: 30, alignment: .leading)
            Text(RunFormat.pace(split.paceSeconds)).font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(RunFormat.time(split.cumulativeSeconds)).font(.system(size: 12, weight: .semibold, design: .rounded))
        }
        .monospacedDigit()
    }
}
