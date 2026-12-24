import SwiftUI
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
            Card {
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
        VStack(alignment: .leading, spacing: 6) {
            title(a.title, symbol: symbol(a.kind), color: color(a.kind)).font(.subheadline.weight(.semibold))
            Text(a.reason).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Cambiar") {
                    withAnimation(.snappy) { runs.accept(a, model: model) }
                    message = nil
                    Haptics.success()
                }
                .buttonStyle(.borderedProminent)
                Button("Ahora no") { withAnimation(.snappy) { runs.dismiss(a, model: model) } }
                    .buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.semibold))
        }
        .padding(.vertical, 2)
    }

    /// El icono, siempre con el mismo ancho para que los títulos queden alineados.
    private func title(_ text: String, symbol: String, color: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(color).frame(width: 26).accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Lo que acabas de cambiar: mandarlo al reloj o volver atrás.
    private func changed(_ change: RunsModel.PlanChange, behind: Set<WatchPlan.Part>) -> some View {
        notice("Hecho · \(change.text)", symbol: "checkmark.circle.fill", color: Palette.recoveryHigh, detail: message,
               canSend: !behind.isEmpty || runs.onWatch?.covers(runs.today) != true, canUndo: true) {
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
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                title(text, symbol: symbol, color: color).font(.subheadline)
                Spacer(minLength: 8)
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
                .padding(.top, -12)
                .padding(.trailing, -12)
                .accessibilityLabel("Cerrar")
                .disabled(sending)
            }
            if let detail {
                Text(detail).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if canSend && WatchWorkouts.isSupported || canUndo {
                HStack(spacing: 10) {
                    if canSend && WatchWorkouts.isSupported {
                        Button {
                            Task { await send() }
                        } label: {
                            Label(sending ? "Mandando…" : "Actualizar en el Watch", systemImage: "applewatch")
                        }
                        .buttonStyle(.borderedProminent)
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
                .font(.subheadline.weight(.semibold))
            }
        }
        .padding(.vertical, 2)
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

    private func symbol(_ kind: PlanAdjustment.Kind) -> String {
        switch kind {
        case .easierToday: return "bed.double"
        case .shorterToday: return "gauge.with.dots.needle.33percent"
        case .moveMissed: return "calendar.badge.clock"
        case .repace: return "speedometer"
        }
    }

    private func color(_ kind: PlanAdjustment.Kind) -> Color {
        switch kind {
        case .easierToday: return Palette.recoveryLow
        case .shorterToday: return Palette.recoveryMedium
        case .moveMissed: return Palette.strain
        case .repace: return Palette.recoveryHigh
        }
    }
}

// MARK: - Estrategia de carrera

/// Cómo correr la carrera objetivo: consejos, el entreno para el Watch, una tira de ritmos para llevar y, km a km, el ritmo a
/// esfuerzo constante y el tiempo de paso.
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
                VStack(alignment: .leading, spacing: 16) {
                    if let goal = runs.goal, let strategy {
                        header(goal, strategy)
                        if !strategy.tips.isEmpty { tipsCard(strategy.tips) }
                        watchCard(goal, strategy)
                        if let band { bandCard(goal, band).id("band") }
                        splitsCard(strategy)
                    } else {
                        StateCard(symbol: "flag.checkered", title: "Falta tu carrera o tu forma",
                                  message: "Añade tu carrera objetivo y alguna carrera con FC o una marca de 3 km o más: con eso sale tu estrategia.")
                    }
                }
                .padding(16)
            }
            .screenBackground()
            .navigationTitle("Estrategia de carrera")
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

    private func header(_ goal: GoalRace, _ s: RaceStrategy) -> some View {
        Card {
            SectionHeader(title: goal.title, trailing: RunFormat.distance(goal.distanceM))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(RunFormat.time(s.targetSeconds)).font(.metric(44, weight: .bold)).monospacedDigit()
                Text(s.isUserTarget ? "tu objetivo" : "predicción").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            Text(s.hasHills
                ? "A \(RunFormat.pace(s.averagePace)) /km de media, a esfuerzo constante: más despacio en las subidas, algo más rápido en las bajadas y con una salida prudente."
                : "A \(RunFormat.pace(s.averagePace)) /km de media, a ritmo constante y con una salida prudente.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if s.isUserTarget {
                Text("Tu forma predice \(RunFormat.time(s.predictedSeconds)).").font(.caption).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func tipsCard(_ tips: [String]) -> some View {
        Card {
            SectionHeader(title: "Consejos")
            ForEach(tips, id: \.self) { tip in
                Label {
                    Text(tip).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "lightbulb").foregroundStyle(Palette.recoveryMedium)
                }
            }
        }
    }

    private func watchCard(_ goal: GoalRace, _ s: RaceStrategy) -> some View {
        Card {
            SectionHeader(title: "En el Apple Watch", trailing: RunFormat.count(s.segments.count, "tramo", "tramos"))
            ForEach(s.segments) { seg in
                HStack {
                    Text(seg.label).font(.subheadline.weight(.semibold)).monospacedDigit()
                    Spacer()
                    Text(RunFormat.distance(seg.distanceM)).font(.subheadline).foregroundStyle(Palette.textSecondary).monospacedDigit()
                }
            }
            Text("Empiézalo al cruzar la salida: no lleva calentamiento. El reloj te avisa si te sales del ritmo de cada tramo por más de 5\u{00A0}s/\u{2060}km.")
                .font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            Button {
                Task { await send(goal, s) }
            } label: {
                Label(sending ? "Mandando…" : "Mandar al Apple Watch", systemImage: "applewatch").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(sending || !WatchWorkouts.isSupported || (runs.raceDay ?? runs.today) < runs.today)
            if let message {
                Text(message).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// La tira de ritmos tal como se comparte.
    private func bandCard(_ goal: GoalRace, _ band: Image) -> some View {
        Card {
            SectionHeader(title: "Tira de ritmos", trailing: "para imprimir o llevar")
            band.resizable().scaledToFit()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .frame(maxHeight: 280)
                .frame(maxWidth: .infinity)
                .accessibilityLabel("Tira con el ritmo y el tiempo de paso de cada km")
            ShareLink(item: band, preview: SharePreview("Tira de ritmos · \(goal.title)", image: band)) {
                Label("Compartir la tira de ritmos", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private func splitsCard(_ s: RaceStrategy) -> some View {
        Card {
            SectionHeader(title: "Km a km", trailing: "ritmo · paso")
            ForEach(s.splits) { split in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text(split.label).font(.subheadline.weight(.bold)).frame(width: 44, alignment: .leading)
                        if abs(split.gradePct) >= 1 {
                            Text(Format.signed(split.gradePct, digits: 1) + " %")
                                .font(.caption).foregroundStyle(split.gradePct > 0 ? Palette.recoveryLow : Palette.recoveryHigh)
                        }
                        Spacer()
                        Text("\(RunFormat.pace(split.paceSeconds)) /km").font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(RunFormat.time(split.cumulativeSeconds)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                            .monospacedDigit().frame(width: 72, alignment: .trailing)
                    }
                    if let note = split.note {
                        Text(note).font(.caption).foregroundStyle(Palette.textSecondary).padding(.leading, 44)
                    }
                }
            }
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
