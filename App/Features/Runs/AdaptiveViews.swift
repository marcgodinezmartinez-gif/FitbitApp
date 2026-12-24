import SwiftUI
import MetricsKit
import Insights
import RunKit

// Plan que se adapta a ti y estrategia de carrera (doc. 18 §7–8).

/// Lo que propone el plan hoy: más suave si no has recuperado, recolocar una sesión que te saltaste o ritmos al día.
/// Nunca cambia nada solo: con «Cambiar» se aplica y con «Ahora no» se deja.
struct PlanAdjustmentsCard: View {
    @Environment(AppModel.self) private var model
    let runs: RunsModel
    /// En Hoy: solo lo de hoy.
    var todayOnly = false
    @State private var changed = false
    @State private var sending = false
    @State private var message: String?

    var body: some View {
        let list = runs.adjustments(model: model).filter { !todayOnly || $0.kind == .easierToday || $0.kind == .shorterToday }
        if !list.isEmpty || changed {
            Card {
                SectionHeader(title: todayOnly ? "Tu plan de hoy" : "Tu plan se adapta", trailing: nil)
                ForEach(list) { a in row(a) }
                if changed {
                    if WatchWorkouts.isSupported {
                        Button {
                            Task { await resend() }
                        } label: {
                            Label(sending ? "Mandando…" : "Actualizar en el Apple Watch", systemImage: "applewatch").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .disabled(sending)
                    }
                    if let message {
                        Text(message).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func row(_ a: PlanAdjustment) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text(a.title).font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: symbol(a.kind)).foregroundStyle(color(a.kind))
            }
            Text(a.reason).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Cambiar") {
                    withAnimation(.snappy) {
                        runs.accept(a, model: model)
                        changed = true
                        message = nil
                    }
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

    /// Manda al reloj las dos próximas semanas con los cambios (sustituye lo de esos días).
    private func resend() async {
        guard let plan = runs.plan else { return }
        sending = true
        defer { sending = false }
        let today = runs.today
        let upcoming = plan.sessions.filter { $0.date >= today && $0.date <= today.adding(days: 13) }
        do {
            let n = try await WatchWorkouts.schedule(upcoming, today: today)
            message = "\(RunFormat.count(n, "sesión actualizada", "sesiones actualizadas")) en el Watch."
            changed = false
            Haptics.success()
        } catch {
            message = error.localizedDescription
        }
    }
}

// MARK: - Estrategia de carrera

/// Cómo correr la carrera objetivo: el ritmo de cada km a esfuerzo constante, tiempos de paso, consejos, el entreno para
/// el Watch y una tira de ritmos para llevar.
struct RaceStrategyView: View {
    @Environment(AppModel.self) private var model
    let runs: RunsModel
    @State private var sending = false
    @State private var message: String?
    @State private var band: Image?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let goal = runs.goal, let vdot = runs.context.vdot, let s = RaceStrategist.plan(goal: goal, vdot: vdot) {
                    header(goal, s)
                    if !s.tips.isEmpty {
                        Card {
                            SectionHeader(title: "Consejos", trailing: nil)
                            ForEach(s.tips, id: \.self) { tip in
                                Label { Text(tip).font(.subheadline).fixedSize(horizontal: false, vertical: true) } icon: {
                                    Image(systemName: "lightbulb").foregroundStyle(Palette.recoveryMedium)
                                }
                            }
                        }
                    }
                    watchCard(goal, s)
                    splitsCard(s)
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
        .task(id: runs.goal) { renderBand() }
    }

    private func header(_ goal: GoalRace, _ s: RaceStrategy) -> some View {
        Card {
            SectionHeader(title: goal.name, trailing: RunFormat.distance(goal.distanceM))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(RunFormat.time(s.targetSeconds)).font(.metric(44, weight: .bold)).monospacedDigit()
                Text(s.isUserTarget ? "tu objetivo" : "predicción").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            Text("A \(RunFormat.pace(s.averagePace)) /km de media, con el ritmo de cada km ajustado al desnivel y al calor y una salida prudente.")
                .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            if s.isUserTarget {
                Text("Tu forma predice \(RunFormat.time(s.predictedSeconds)).").font(.caption).foregroundStyle(Palette.textSecondary)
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
            Text("El reloj te avisa si te sales del ritmo de cada tramo (± 5 s/km).").font(.caption).foregroundStyle(Palette.textSecondary)
            let raceDay = LocalDate(goal.date, utcOffsetSeconds: runs.offset)
            Button {
                Task { await send(goal, s, on: raceDay) }
            } label: {
                Label(sending ? "Mandando…" : "Mandar al Apple Watch", systemImage: "applewatch").frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(sending || !WatchWorkouts.isSupported || raceDay < runs.today)
            if let band {
                ShareLink(item: band, preview: SharePreview("Tira de ritmos · \(goal.name)", image: band)) {
                    Label("Compartir la tira de ritmos", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            if let message {
                Text(message).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func splitsCard(_ s: RaceStrategy) -> some View {
        Card {
            SectionHeader(title: "Km a km", trailing: "ritmo · paso")
            ForEach(s.splits) { split in
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("\(split.km)").font(.subheadline.weight(.bold)).frame(width: 28, alignment: .leading)
                        if abs(split.gradePct) >= 1 {
                            Text("\(split.gradePct > 0 ? "+" : "")\(Format.decimal(split.gradePct, digits: 1)) %")
                                .font(.caption).foregroundStyle(split.gradePct > 0 ? Palette.recoveryLow : Palette.recoveryHigh)
                        }
                        Spacer()
                        Text("\(RunFormat.pace(split.paceSeconds)) /km").font(.subheadline.weight(.semibold)).monospacedDigit()
                        Text(RunFormat.time(split.cumulativeSeconds)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                            .monospacedDigit().frame(width: 72, alignment: .trailing)
                    }
                    if let note = split.note {
                        Text(note).font(.caption).foregroundStyle(Palette.textSecondary).padding(.leading, 28)
                    }
                }
            }
        }
    }

    private func send(_ goal: GoalRace, _ s: RaceStrategy, on day: LocalDate) async {
        sending = true
        defer { sending = false }
        // El día de la carrera, una hora antes de la salida.
        let hour = max(5, Calendar.current.component(.hour, from: goal.date) - 1)
        do {
            try await WatchWorkouts.schedule(s.workout(for: goal), on: day, today: runs.today, hour: hour)
            message = "Listo: el día de la carrera estará en Entreno › Programados del Watch."
            Haptics.success()
        } catch {
            message = error.localizedDescription
        }
    }

    /// La tira de ritmos como imagen, para compartirla o imprimirla.
    @MainActor
    private func renderBand() {
        guard let goal = runs.goal, let vdot = runs.context.vdot, let s = RaceStrategist.plan(goal: goal, vdot: vdot) else {
            band = nil
            return
        }
        let renderer = ImageRenderer(content: PaceBandView(goal: goal, strategy: s))
        renderer.scale = 3
        band = renderer.uiImage.map { Image(uiImage: $0) }
    }
}

/// Tira de ritmos para llevar en la muñeca o en el dorsal: tiempo de paso de cada km.
struct PaceBandView: View {
    let goal: GoalRace
    let strategy: RaceStrategy

    var body: some View {
        let columns = strategy.splits.count > 21 ? 2 : 1
        let perColumn = Int((Double(strategy.splits.count) / Double(columns)).rounded(.up))
        VStack(alignment: .leading, spacing: 6) {
            Text(goal.name).font(.system(size: 15, weight: .bold, design: .rounded))
            Text("\(RunFormat.time(strategy.targetSeconds)) · \(RunFormat.pace(strategy.averagePace)) /km de media")
                .font(.system(size: 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 14) {
                ForEach(0..<columns, id: \.self) { c in
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(strategy.splits.dropFirst(c * perColumn).prefix(perColumn)) { split in
                            HStack(spacing: 6) {
                                Text("\(split.km)").font(.system(size: 11, weight: .bold, design: .rounded)).frame(width: 22, alignment: .leading)
                                Text(RunFormat.pace(split.paceSeconds)).font(.system(size: 11, design: .rounded)).foregroundStyle(.secondary)
                                Spacer(minLength: 4)
                                Text(RunFormat.time(split.cumulativeSeconds)).font(.system(size: 12, weight: .semibold, design: .rounded))
                            }
                            .monospacedDigit()
                        }
                    }
                    .frame(width: 140)
                }
            }
        }
        .padding(14)
        .foregroundStyle(.black)
        .background(Color.white)
    }
}
