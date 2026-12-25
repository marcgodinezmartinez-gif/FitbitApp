import SwiftUI
import MetricsKit
import Insights

/// Escala de esfuerzo percibido (RPE 0–10, Borg CR-10 simplificada).
enum RPEScale {
    static func label(_ v: Double) -> String {
        switch Int(v.rounded()) {
        case 0: return "Reposo"
        case 1: return "Muy, muy suave"
        case 2: return "Suave"
        case 3: return "Moderado"
        case 4: return "Algo duro"
        case 5, 6: return "Duro"
        case 7, 8: return "Muy duro"
        case 9: return "Casi al máximo"
        default: return "Máximo"
        }
    }

    /// De dos en dos, los colores de las zonas de pulso: 1 y 2, el de la Z1; 9 y 10, el de la Z5.
    static func color(_ v: Double) -> Color { Palette.zones[Swift.min(5, Swift.max(0, (Int(v.rounded()) + 1) / 2))] }
}

// MARK: - Empezar un entrenamiento (con Live Activity)

/// Elegir de un vistazo y empezar: las que más haces, primero y en grande.
struct StartWorkoutView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var kind: ActivityKind = .running
    /// Se ordenan al abrir y ya no se mueven: una casilla que cambia de sitio bajo el dedo hace fallar.
    @State private var order = StartWorkoutView.kinds
    @ScaledMetric(relativeTo: .title3) private var bigTile: CGFloat = 112
    @ScaledMetric(relativeTo: .subheadline) private var smallTile: CGFloat = 84

    static let kinds: [ActivityKind] = [.running, .strength, .cycling, .walking, .hiit, .swimming, .rowing, .yoga, .sports, .other]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    header
                    grid(order.prefix(4), columns: 2, isBig: true)
                    grid(order.dropFirst(4), columns: 3, isBig: false)
                    notes
                }
                .padding(.horizontal, Metrics.page).padding(.bottom, 16)
            }
            .screenBackground()
            .navigationTitle("Empezar entrenamiento")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                BottomBar {
                    Button(action: start) {
                        Label("Empezar \(Format.inSentence(kind.displayName))", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.primaryGlass)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
            }
        }
        .onAppear(perform: sortByUse)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("¿Qué vas a hacer?").font(.title.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            if let today { Text(today).font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 4).padding(.top, 6).padding(.bottom, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glow(Palette.strain, strength: 0.6)
    }

    /// Lo que llevas hoy y a cuánto apuntas, que es lo que ayuda a decidir.
    private var today: String? {
        let cycle = model.output?.current
        let target = cycle?.target.map { "\(Format.decimal($0.low))–\(Format.decimal($0.high))" }
        switch (cycle?.shownStrain.map { Format.decimal($0) }, target) {
        case (let strain?, let target?): return "Hoy llevas \(strain) de carga; tu objetivo es \(target)."
        case (let strain?, nil): return "Hoy llevas \(strain) de carga."
        case (nil, let target?): return "Tu objetivo de carga de hoy es \(target)."
        case (nil, nil): return nil
        }
    }

    // MARK: Las actividades

    private func grid(_ items: ArraySlice<ActivityKind>, columns: Int, isBig: Bool) -> some View {
        let count = typeSize.isAccessibilitySize ? 1 : columns
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: count), spacing: 10) {
            ForEach(items, id: \.self) { tile($0, isBig: isBig) }
        }
    }

    private func tile(_ item: ActivityKind, isBig: Bool) -> some View {
        let isOn = item == kind, isRow = typeSize.isAccessibilitySize
        let layout = isRow ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
        return Button {
            withAnimation(.snappy) { kind = item }
            Haptics.selection()
        } label: {
            layout {
                Image(systemName: item.symbolName).font((isBig ? Font.largeTitle : .title2).weight(.medium))
                    .foregroundStyle(isOn ? Palette.onColor : Palette.strain).accessibilityHidden(true)
                if !isRow { Spacer(minLength: 4) }
                Text(item.displayName).font((isBig ? Font.title3 : .subheadline).weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(isBig ? 16 : 12)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .frame(height: isRow ? nil : (isBig ? bigTile : smallTile))
            .modifier(OptionTile(isOn: isOn, radius: isBig ? 22 : 18))
            .overlay(alignment: .topTrailing) {
                if isOn {
                    Image(systemName: "checkmark.circle.fill").font(.title3).foregroundStyle(Palette.onColor)
                        .padding(isBig ? 14 : 10).accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(.pressable)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    /// Solo cuentan las que has puesto en marcha o valorado: los paseos que la pulsera detecta sola ganarían siempre.
    private func sortByUse() {
        var uses: [ActivityKind: Int] = [:]
        for activity in model.output?.fusedActivities ?? [] where activity.members.contains(where: { $0.source != .googleHealth || $0.rpe != nil }) {
            uses[Self.tileKind(activity.kind), default: 0] += 1
        }
        order = Self.kinds.enumerated().sorted { a, b in
            let x = uses[a.element] ?? 0, y = uses[b.element] ?? 0
            return x == y ? a.offset < b.offset : x > y
        }.map(\.element)
        kind = order[0]
    }

    /// En qué casilla cae: correr en cinta es correr.
    private static func tileKind(_ kind: ActivityKind) -> ActivityKind {
        switch kind {
        case .trailRunning, .treadmill: return .running
        case .indoorCycling: return .cycling
        case .hiking: return .walking
        default: return kinds.contains(kind) ? kind : .other
        }
    }

    // MARK: Lo que pasa después

    private var notes: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("El cronómetro sigue en la pantalla de bloqueo y en la Dynamic Island.", systemImage: "timer")
            Label("Al terminar valoras el esfuerzo, y la carga se calcula con la FC que registren tus pulseras en ese rato.",
                  systemImage: "heart.fill")
            if model.settings.demoMode { Label("En el modo demostración el entrenamiento no se guarda al terminar.", systemImage: "info.circle") }
        }
        .labelStyle(TintedIconLabel(tint: Palette.textSecondary))
        .footnoteStyle()
        .padding(.horizontal, 4).padding(.top, 8)
    }

    private func start() {
        let cur = model.output?.current
        model.liveWorkout.start(kind: kind, dayStrain: cur?.shownStrain, target: cur?.target)
        Haptics.success()
        dismiss()
    }
}

// MARK: - En curso

/// En «Hoy», mientras hay un entrenamiento en curso: un cronógrafo con el tiempo enorme y, debajo, el botón de terminar.
struct LiveWorkoutBanner: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let session: LiveWorkout.Session
    var onFinish: (LiveWorkout.Finished) -> Void

    private struct Pulse {
        var bpm: Int
        var time: String
        var zone: Int?
    }

    /// Las pulseras mandan el pulso al sincronizar, no en directo: es el último que ha llegado desde que empezaste, y va con su hora.
    private var pulse: Pulse? {
        guard let output = model.output, let last = output.fusedHR.last, last.minute >= session.start.minuteEpoch else { return nil }
        return Pulse(bpm: Int(last.bpm.rounded()), time: clock(Date(timeIntervalSince1970: TimeInterval(last.minute))),
                     zone: output.current?.zones.zone(of: last.bpm))
    }

    private var target: DialNote? {
        model.output?.current?.target.map { DialNote(value: "\(Format.decimal($0.low))–\(Format.decimal($0.high))", caption: "carga objetivo") }
    }

    var body: some View {
        let pulse = self.pulse
        VStack(spacing: Metrics.gap) {
            DialStage(color: Palette.strain, topLeading: DialNote(value: clock(session.start), caption: "empezaste"), topTrailing: target,
                      bottomLeading: pulse.map { DialNote(value: "\($0.bpm) lpm", caption: "a las \($0.time)") },
                      bottomTrailing: pulse?.zone.map { DialNote(value: "Zona \($0)", caption: Format.inSentence(ZoneRows.names[$0])) }) {
                TimelineView(.periodic(from: session.start, by: 1)) { timeline in
                    // Puede avisar una pizca antes de que se cumpla el segundo.
                    chronograph(seconds: Swift.max(0, (timeline.date.timeIntervalSince(session.start) + 0.05).rounded(.down)), zone: pulse?.zone)
                }
            }
            Button(action: finish) {
                Label("Terminar", systemImage: "stop.fill").font(.title3.weight(.semibold)).frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.primary).controlSize(.extraLarge)
            .tint(Palette.recoveryLow)
        }
        .padding(.bottom, Metrics.section - Metrics.gap)
    }

    /// Las marcas y la aguja dan una vuelta por minuto; en el bisel, las zonas de pulso con la tuya encendida.
    private func chronograph(seconds: Double, zone: Int?) -> some View {
        // En el segundo cero, un pelo más: con cero justo, o con el rebote al volver, la aguja no se pintaría.
        Dial(progress: Swift.max(0.0055, seconds.truncatingRemainder(dividingBy: 60) / 60), color: Palette.strain, ticks: 180, major: 15,
             bezel: zone.map(Self.bezel) ?? []) { u in
            VStack(spacing: 0) {
                Image(systemName: session.kind.symbolName).font(.system(size: 32 * u, weight: .semibold)).foregroundStyle(Palette.strain)
                    .symbolEffect(.pulse, isActive: !reduceMotion).padding(.bottom, 6 * u)
                Text(session.kind.displayName.uppercased()).font(.system(size: Swift.max(11, 12 * u), weight: .semibold)).tracking(1.1)
                    .foregroundStyle(Palette.textSecondary)
                Text(Format.raceTime(seconds: seconds))
                    .font(.system(size: 94 * u, weight: .semibold, design: .rounded)).monospacedDigit().tracking(-2 * u)
                    .foregroundStyle(Palette.textPrimary)
                    .contentTransition(reduceMotion ? .identity : .numericText()).animation(.snappy(duration: 0.25), value: seconds)
                    // A partir de una hora hacen falta más cifras.
                    .lineLimit(1).minimumScaleFactor(0.4).frame(width: 250 * u, height: 104 * u)
            }
            // El tiempo, en el centro de la esfera; el símbolo y el nombre, por encima.
            .offset(y: -24 * u)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Entrenamiento en curso: \(Format.inSentence(session.kind.displayName))")
        .accessibilityValue("\(Int(seconds) / 60) min \(Int(seconds) % 60) s")
        .accessibilityAddTraits(.updatesFrequently)
    }

    private static func bezel(_ zone: Int) -> [DialArc] {
        (1...5).map { z in
            let from = Double(z - 1) / 5
            return DialArc(range: from...(from + 0.2), color: Palette.zones[z], isOn: z == zone, mark: .letter("Z\(z)"))
        }
    }

    private func finish() {
        Task {
            if let finished = await model.liveWorkout.finish() { onFinish(finished) }
        }
    }
}

// MARK: - Al terminar

/// Al terminar: esfuerzo percibido y notas; se guarda como actividad manual (RF-ENT-04).
struct FinishWorkoutView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let finished: LiveWorkout.Finished
    @State private var rpe: Double? = 6
    @State private var notes = ""
    @State private var saving = false
    @State private var confirmDiscard = false

    /// Si es tan corto que no se guarda, no hay nada que perder.
    private var isWorthKeeping: Bool { finished.minutes >= 1 }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Metrics.gap) {
                    WorkoutHero(symbol: finished.kind.symbolName, name: finished.kind.displayName,
                                note: "De \(clock(finished.start)) a \(clock(finished.end))") {
                        Quantity(minutes: finished.minutes, size: 88)
                    }
                    if !isWorthKeeping {
                        Callout(symbol: "stopwatch", title: "Ha durado menos de un minuto", message: "Es demasiado corto para guardarlo.")
                    }
                    Card(spacing: 14) {
                        SectionHeader(title: "¿Cuánto te ha costado?", trailing: "RPE 1–10")
                        EffortPicker(value: $rpe)
                        Text("La carga se calcula con tu FC en ese rato; el esfuerzo se guarda con el entreno.").footnoteStyle()
                    }
                    Card(spacing: 8) {
                        SectionHeader(title: "Notas")
                        TextField("Opcional", text: $notes, axis: .vertical).lineLimit(2...8).accessibilityLabel("Notas, opcional")
                    }
                    if model.settings.demoMode { DemoNote() }
                }
                .padding(.horizontal, Metrics.page).padding(.bottom, 16)
            }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .navigationTitle("Resumen")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                BottomBar {
                    Button(action: save) { Label("Guardar", systemImage: "checkmark").frame(maxWidth: .infinity) }
                        .buttonStyle(.primaryGlass)
                        .disabled(saving || !isWorthKeeping)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Descartar", role: .destructive) {
                        if isWorthKeeping { confirmDiscard = true } else { dismiss() }
                    }
                    .confirmationDialog("¿Descartar este entreno?", isPresented: $confirmDiscard, titleVisibility: .visible) {
                        Button("Descartar", role: .destructive) { dismiss() }
                        Button("Seguir aquí", role: .cancel) {}
                    } message: {
                        Text("No se guardará y no se puede recuperar.")
                    }
                }
            }
            // Solo está aquí: al bajar la hoja con el dedo se perdería.
            .interactiveDismissDisabled(isWorthKeeping)
        }
    }

    private func save() {
        saving = true
        Task {
            await model.saveManualActivity(kind: finished.kind, start: finished.start, end: finished.end, rpe: rpe,
                                           notes: notes.isEmpty ? nil : notes)
            Haptics.success()
            dismiss()
        }
    }
}

// MARK: - Registro de fuerza (RF-ENT-05)

/// Una sesión de fuerza: arriba, el volumen; debajo, cada ejercicio con sus series. Repetir la última es un toque.
struct StrengthLogView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    /// Actividad existente (p. ej. «Fuerza» del Apple Watch) o `nil` para una sesión nueva.
    let activity: FusedActivity?
    @State private var start: Date
    @State private var durationMin: Int
    @State private var sets: [StrengthSet] = []
    /// Lo que se guarda, para saber si has cambiado algo.
    private struct Draft: Equatable {
        var sets: [StrengthSet]
        var rpe: Double?
        var start: Date
        var minutes: Int
    }

    /// Como estaba al abrir.
    @State private var stored: Draft?
    @State private var confirmLeave = false
    /// Viene de un entreno que se acaba de terminar y que solo está aquí.
    private let isFromWorkout: Bool
    /// La serie que se está cambiando.
    @State private var editing: String?
    @FocusState private var typesWeight: Bool
    /// Tu mejor 1RM de cada ejercicio antes de esta sesión, para marcar los récords.
    @State private var bests: [String: Double] = [:]
    /// En una actividad ya existente, vacío hasta que la valores: solo se guarda si lo tocas o si ya tenía uno.
    @State private var rpe: Double?
    @State private var asksName = false
    @State private var newName = ""
    @State private var saving = false
    @State private var loaded = false

    init(activity: FusedActivity?, start: Date? = nil, end: Date? = nil) {
        self.activity = activity
        isFromWorkout = activity == nil && start != nil
        let s = activity?.start ?? start ?? Date().addingTimeInterval(-3600)
        let e = activity?.end ?? end ?? Date()
        _start = State(initialValue: s)
        _durationMin = State(initialValue: Swift.max(0, Int((e.timeIntervalSince(s) / 60).rounded())))
        _rpe = State(initialValue: activity == nil ? 7 : activity?.rpe)
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                content
                    .onChange(of: editing) { _, id in
                        // La serie que se abre, a la vista con todo su ejercicio.
                        guard let item = sets.first(where: { $0.id == id }) else { return }
                        withAnimation(.snappy) { proxy.scrollTo(StrengthCatalog.normalized(item.exercise)) }
                    }
            }
            .navigationTitle(activity?.name ?? "Registrar fuerza")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") {
                        if hasUnsaved { confirmLeave = true } else { dismiss() }
                    }
                    .confirmationDialog("¿Salir sin guardar?", isPresented: $confirmLeave, titleVisibility: .visible) {
                        Button("Salir sin guardar", role: .destructive) { dismiss() }
                        Button("Seguir aquí", role: .cancel) {}
                    } message: {
                        Text(isFromWorkout ? "Se perderá el entreno que acabas de terminar." : "Se perderá lo que has cambiado.")
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Listo") { typesWeight = false }
                }
            }
            .alert("Añadir ejercicio", isPresented: $asksName) {
                TextField("Nombre del ejercicio", text: $newName)
                Button("Cancelar", role: .cancel) { newName = "" }
                Button("Añadir") {
                    add(newName)
                    newName = ""
                }
            }
            .onAppear(perform: load)
            .onChange(of: start) { _, new in bests = model.previousBests(before: new) }
            .interactiveDismissDisabled(hasUnsaved)
        }
    }

    private var draft: Draft { Draft(sets: sets, rpe: rpe, start: start, minutes: durationMin) }

    private var hasUnsaved: Bool { stored != nil && draft != stored || isFromWorkout && isLongEnough }

    /// Empezado sin querer y parado en unos segundos, no es un entreno (salvo que le pongas tú la duración).
    private var isLongEnough: Bool { activity != nil || durationMin >= 1 }

    private var content: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                exercises
                addExercise
                SectionTitle("La sesión")
                if activity == nil { when }
                effort
                if model.settings.demoMode { DemoNote() }
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 16)
        }
        .scrollDismissesKeyboard(.interactively)
        .screenBackground()
        .safeAreaInset(edge: .bottom) {
            // Con el teclado abierto, «Guardar» taparía la serie que se está cambiando.
            if !typesWeight {
                BottomBar {
                    Button(action: save) { Label("Guardar", systemImage: "checkmark").frame(maxWidth: .infinity) }
                        .buttonStyle(.primaryGlass)
                        .disabled(saving || !isLongEnough)
                }
            }
        }
    }

    // MARK: Los ejercicios

    @ViewBuilder
    private var exercises: some View {
        let summary = StrengthSummary.of(sets)
        if summary.exercises.isEmpty {
            empty
        } else {
            let records = StrengthRecords.newRecords(session: sets, previousBest: bests)
            let series = RunFormat.count(summary.totalSets, "serie", "series")
            // Con el peso corporal no hay volumen: cuentan las repeticiones.
            if summary.volumeKg > 0 {
                WorkoutHero(symbol: "dumbbell.fill", name: "Volumen",
                            note: "\(series) · \(RunFormat.count(summary.totalReps, "repetición", "repeticiones"))") {
                    Quantity(Format.thousands(summary.volumeKg), unit: "kg", size: 80)
                }
            } else {
                WorkoutHero(symbol: "dumbbell.fill", name: "Repeticiones", note: series) { Quantity("\(summary.totalReps)", size: 80) }
            }
            ForEach(summary.exercises) { e in
                ExerciseCard(summary: e, isRecord: records.contains(e.exercise), sets: $sets, editing: $editing, focus: $typesWeight)
                    .id(StrengthCatalog.normalized(e.exercise))
            }
            if summary.exercises.contains(where: { $0.bestOneRepMax != nil }) {
                Text("El 1RM, lo que levantarías una sola vez, es una estimación (Epley).").footnoteStyle().padding(.horizontal, 4)
            }
        }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            Image(systemName: "dumbbell.fill").font(.system(size: 60, weight: .medium)).foregroundStyle(Palette.strain).accessibilityHidden(true)
                .padding(.bottom, 8)
            Text("¿Qué has entrenado?").font(.title.weight(.bold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            Text("Elige un ejercicio. Después, cada serie es un toque.").font(.body).foregroundStyle(Palette.textSecondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity)
        .padding(.top, 24).padding(.bottom, 20)
        .glow(Palette.strain)
    }

    private var addExercise: some View {
        Menu {
            Button("Escribir otro…", systemImage: "pencil") { asksName = true }
            Divider()
            ForEach(StrengthCatalog.common, id: \.self) { name in Button(name) { add(name) } }
        } label: {
            Label("Añadir ejercicio", systemImage: "plus").font(.headline).frame(maxWidth: .infinity)
        }
        .menuOrder(.fixed)
        .menuStyle(.button).buttonStyle(.bordered).controlSize(.extraLarge)
    }

    /// La primera serie de un ejercicio nuevo se queda abierta para ponerle las repeticiones y el peso. Si ya estaba, es otra igual que la última.
    private func add(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let key = StrengthCatalog.normalized(name), last = sets.last { StrengthCatalog.normalized($0.exercise) == key }
        let new = StrengthSet(exercise: last?.exercise ?? name, reps: last?.reps ?? sets.last?.reps ?? 8, weightKg: last?.weightKg)
        withAnimation(.snappy) {
            sets.append(new)
            editing = new.id
        }
        Haptics.selection()
    }

    // MARK: La sesión

    private var when: some View {
        Card(spacing: 8) {
            DatePicker(selection: $start) { Text("Inicio").font(.subheadline).foregroundStyle(Palette.textSecondary) }.frame(minHeight: 44)
            RowDivider()
            BigStepper(name: "Duración", canLower: durationMin > 5, canRaise: durationMin < 240) { sign in
                durationMin = Swift.min(240, Swift.max(5, durationMin + sign * 5))
            } value: {
                Quantity("\(durationMin)", unit: "min", size: 28, weight: .semibold)
            }
            if !isLongEnough { Text("Ha durado menos de un minuto: pon cuánto entrenaste para guardarlo.").footnoteStyle() }
        }
    }

    private var effort: some View {
        Card(spacing: 14) {
            SectionHeader(title: "¿Cuánto te ha costado?", trailing: "RPE 1–10")
            EffortPicker(value: $rpe)
            if let rpe, let load = StrengthSummary.muscularLoad(rpe: rpe, minutes: Double(minutes)) {
                RowDivider()
                VStack(alignment: .leading, spacing: 8) {
                    AdaptiveRow {
                        Text("Carga muscular").font(.subheadline).foregroundStyle(Palette.textSecondary)
                        Spacer(minLength: 8)
                        Quantity(Format.decimal(load.strain), unit: "de 21", size: 24, weight: .semibold)
                    }
                    TickMeter(progress: load.strain / 21, color: Palette.strain, count: 42, height: 12)
                    Text("\(Int(rpe)) × \(minutes) min = \(Int(load.srpe)) de sRPE").monospacedDigit().footnoteStyle()
                }
                .accessibilityElement(children: .combine)
                Text("Si tu FC fue moderada, la carga del día suma la parte muscular que no refleja el pulso.").footnoteStyle()
            } else if rpe == nil {
                Text("Toca un número: con él se calcula tu carga muscular.").footnoteStyle()
            }
        }
    }

    private var minutes: Int {
        if let activity { return Int(activity.durationMinutes.rounded()) }
        return durationMin
    }

    private func load() {
        guard !loaded else { return }
        loaded = true
        if let activity { sets = model.strengthSets(for: activity) }
        stored = draft
        bests = model.previousBests(before: start)
    }

    private func save() {
        saving = true
        Task {
            if let activity {
                await model.saveStrength(sets, rpe: rpe, for: activity)
            } else {
                let end = start.addingTimeInterval(TimeInterval(durationMin * 60))
                await model.saveManualActivity(kind: .strength, start: start, end: end, rpe: rpe, sets: sets.isEmpty ? nil : sets)
            }
            Haptics.success()
            dismiss()
        }
    }
}

/// Un ejercicio y sus series. Al tocar una serie se cambia; el botón de abajo añade otra igual que la última.
private struct ExerciseCard: View {
    let summary: ExerciseSummary
    let isRecord: Bool
    /// Todas las de la sesión: aquí solo se ven las de este ejercicio.
    @Binding var sets: [StrengthSet]
    @Binding var editing: String?
    let focus: FocusState<Bool>.Binding
    /// Lo que mide, como poco, la casilla de una serie.
    @ScaledMetric(relativeTo: .title2) private var tileSide: CGFloat = 76
    /// La de un peso largo, como «101,25 kg».
    @ScaledMetric(relativeTo: .title2) private var wideTile: CGFloat = 96

    /// Todas las casillas miden lo mismo: lo que pida el peso más largo.
    private var isWide: Bool { own.contains { $0.weightKg.map { kilos($0).count > 4 } ?? false } }

    private var own: [StrengthSet] {
        let key = StrengthCatalog.normalized(summary.exercise)
        return sets.filter { StrengthCatalog.normalized($0.exercise) == key }
    }

    var body: some View {
        let own = self.own
        Card(spacing: 14) {
            header
            LazyVGrid(columns: [GridItem(.adaptive(minimum: isWide ? wideTile : tileSide), spacing: 8)], alignment: .leading, spacing: 8) {
                ForEach(Array(own.enumerated()), id: \.element.id) { i, item in tile(item, number: i + 1) }
            }
            if let item = own.first(where: { $0.id == editing }) {
                SetEditor(item: binding(item), focus: focus, remove: { remove(item) }, close: { withAnimation(.snappy) { editing = nil } })
                    .id(item.id)
                    .transition(.opacity)
            }
            if let last = own.last {
                Button { repeatLast(last) } label: {
                    Label("Otra serie · \(last.reps) × \(last.weightKg.map { "\(kilos($0)) kg" } ?? "peso corporal")", systemImage: "plus")
                        .font(.subheadline.weight(.semibold)).monospacedDigit().frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered).controlSize(.large)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            AdaptiveRow(alignment: .center) {
                Text(summary.exercise).font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                if isRecord { Pill(text: "Récord", symbol: "trophy.fill", color: Palette.recoveryMedium) }
            }
            Text(figures).font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// «4 series · 20 rep. · máx. 100 kg · 1RM ≈ 117 kg».
    private var figures: String {
        [RunFormat.count(summary.sets, "serie", "series"), "\(summary.reps) rep.", summary.topWeightKg.map { "máx.\(Format.space)\(kilos($0))\(Format.space)kg" },
         summary.bestOneRepMax.map { "1RM\(Format.space)≈\(Format.space)\(Format.decimal($0, digits: 0))\(Format.space)kg" }].compactMap { $0 }.joined(separator: " · ")
    }

    private func tile(_ item: StrengthSet, number: Int) -> some View {
        let isOn = item.id == editing, ink = isOn ? Palette.onColor : Palette.textPrimary
        return Button {
            withAnimation(.snappy) { editing = isOn ? nil : item.id }
            Haptics.selection()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                Quantity("\(item.reps)", unit: "×", size: 28, color: ink)
                if let kg = item.weightKg {
                    Quantity(kilos(kg), unit: "kg", size: isWide ? 17 : 20, weight: .semibold, color: ink)
                } else {
                    Text("corporal").font(.subheadline.weight(.semibold)).foregroundStyle(ink.opacity(0.75)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: tileSide, alignment: .leading)
            .background(isOn ? Palette.accent : Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("Serie \(number): \(item.reps) repeticiones, \(item.weightKg.map { "\(kilos($0)) kg" } ?? "peso corporal")")
        .accessibilityHint("Abre sus repeticiones y su peso")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func binding(_ item: StrengthSet) -> Binding<StrengthSet> {
        Binding {
            sets.first { $0.id == item.id } ?? item
        } set: { new in
            if let i = sets.firstIndex(where: { $0.id == item.id }) { sets[i] = new }
        }
    }

    private func repeatLast(_ last: StrengthSet) {
        withAnimation(.snappy) {
            sets.append(StrengthSet(exercise: last.exercise, reps: last.reps, weightKg: last.weightKg))
            editing = nil
        }
        Haptics.selection()
    }

    private func remove(_ item: StrengthSet) {
        withAnimation(.snappy) {
            editing = nil
            sets.removeAll { $0.id == item.id }
        }
    }
}

/// Cambiar una serie. El peso, además de subirlo y bajarlo, se puede escribir; vacío, es el peso corporal.
private struct SetEditor: View {
    @Binding var item: StrengthSet
    let focus: FocusState<Bool>.Binding
    var remove: () -> Void
    var close: () -> Void
    @State private var weight: String

    init(item: Binding<StrengthSet>, focus: FocusState<Bool>.Binding, remove: @escaping () -> Void, close: @escaping () -> Void) {
        _item = item
        self.focus = focus
        self.remove = remove
        self.close = close
        _weight = State(initialValue: item.wrappedValue.weightKg.map(kilos) ?? "")
    }

    var body: some View {
        VStack(spacing: 6) {
            BigStepper(name: "Repeticiones", canLower: item.reps > 1, canRaise: item.reps < 50) { sign in
                item.reps = Swift.min(50, Swift.max(1, item.reps + sign))
            } value: {
                Text("\(item.reps)").metric(30, .semibold).contentTransition(.numericText())
            }
            BigStepper(name: "Peso (kg)", canLower: item.weightKg != nil, canRaise: true) { sign in
                let kg = Swift.max(0, (item.weightKg ?? 0) + 2.5 * Double(sign))
                weight = kg > 0 ? kilos(kg) : ""
            } value: {
                weightField
            }
            HStack {
                Button(role: .destructive, action: remove) { Text("Quitar la serie").frame(minHeight: 44).contentShape(Rectangle()) }
                    .foregroundStyle(Palette.recoveryLow)
                Spacer(minLength: 8)
                Button(action: close) { Text("Listo").frame(minWidth: 44, minHeight: 44, alignment: .trailing).contentShape(Rectangle()) }
                    .foregroundStyle(Palette.textPrimary)
            }
            .buttonStyle(.plain)
            .font(.subheadline.weight(.semibold))
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 2)
        .background(Palette.nested, in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
        .onChange(of: weight) { _, text in
            let kg = Double(text.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces))
            item.weightKg = (kg ?? 0) > 0 ? kg : nil
        }
    }

    private var weightField: some View {
        TextField("", text: $weight).keyboardType(.decimalPad).focused(focus)
            .multilineTextAlignment(.center).metric(30, .semibold)
            .overlay {
                if weight.isEmpty, !focus.wrappedValue {
                    Text("corporal").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                        .allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .accessibilityLabel("Peso en kilos")
            .accessibilityHint("Vacío, el peso corporal")
    }
}

// MARK: - Piezas

/// «20:11», en la hora de donde estás.
private func clock(_ date: Date) -> String { Format.clock(date, utcOffsetSeconds: TimeZone.current.secondsFromGMT(for: date)) }

/// «60», «62,5» o «61,25»: solo los decimales que hacen falta.
private func kilos(_ kg: Double) -> String {
    let hundredths = Int((kg * 100).rounded())
    return Format.decimal(kg, digits: hundredths % 100 == 0 ? 0 : (hundredths % 10 == 0 ? 1 : 2))
}

/// La cabecera de un entreno: qué es, su cifra enorme y una línea, con la luz de la carga detrás.
private struct WorkoutHero<Figure: View>: View {
    var symbol: String
    var name: String
    var note: String
    @ViewBuilder var figure: Figure

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Palette.strain).accessibilityHidden(true)
                Text(name).foregroundStyle(Palette.textSecondary)
            }
            .font(.title3.weight(.semibold))
            figure
            Text(note).font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 10).padding(.bottom, 18)
        .glow(Palette.strain)
        .accessibilityElement(children: .combine)
    }
}

/// El esfuerzo, de 1 a 10, con un toque. Cada número lleva el color de su intensidad; arriba, el elegido y lo que significa.
private struct EffortPicker: View {
    /// Vacío, sin valorar.
    @Binding var value: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveRow(spacing: 10) {
                Quantity(value.map { "\(Int($0.rounded()))" }, size: 52)
                Text(value.map { RPEScale.label($0) } ?? "Sin valorar").font(.title2.weight(.bold))
                    .foregroundStyle(value == nil ? Palette.textSecondary : Palette.textPrimary).contentTransition(.opacity)
            }
            .accessibilityElement(children: .combine)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
                ForEach(1...10, id: \.self) { button($0) }
            }
        }
    }

    private func button(_ n: Int) -> some View {
        let chosen = value.map { Int($0.rounded()) } ?? 0, isOn = n == chosen
        // Hasta el elegido, a media luz: se ve cuánto es, como en una escala.
        let light = isOn ? 1 : (n < chosen ? 0.34 : 0.14)
        return Button {
            withAnimation(.snappy) { value = Double(n) }
            Haptics.selection()
        } label: {
            Text("\(n)").metric(24).lineLimit(1).minimumScaleFactor(0.6)
                .foregroundStyle(isOn ? Palette.onColor : Palette.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 54)
                .background(RPEScale.color(Double(n)).opacity(light), in: RoundedRectangle(cornerRadius: Metrics.nestedRadius, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityLabel("\(n), \(Format.inSentence(RPEScale.label(Double(n))))")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Una cifra con su menos y su más, grandes: se aciertan con la mano sudada y, si se dejan pulsados, siguen.
private struct BigStepper<Value: View>: View {
    var name: String
    var canLower: Bool
    var canRaise: Bool
    /// Recibe −1 o 1.
    var change: (Int) -> Void
    @ViewBuilder var value: Value
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        AdaptiveRow(alignment: .center) {
            Text(name).font(.subheadline).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                button("minus", "Menos", by: -1).disabled(!canLower)
                value.foregroundStyle(Palette.textPrimary).lineLimit(1).minimumScaleFactor(0.6)
                    .frame(minWidth: 92, maxWidth: typeSize.isAccessibilitySize ? .infinity : 92)
                button("plus", "Más", by: 1).disabled(!canRaise)
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func button(_ symbol: String, _ word: String, by sign: Int) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { change(sign) }
            Haptics.selection()
        } label: {
            Image(systemName: symbol).font(.headline).frame(width: 22, height: 22)
        }
        .buttonStyle(.bordered).buttonBorderShape(.circle).controlSize(.large)
        .buttonRepeatBehavior(.enabled)
        .accessibilityLabel("\(word), \(Format.inSentence(name))")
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

/// El botón principal, siempre abajo y a mano: lo que se desplaza se funde por detrás.
private struct BottomBar<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        content
            .controlSize(.extraLarge)
            .padding(.horizontal, Metrics.page).padding(.top, 24).padding(.bottom, 8)
            .background {
                LinearGradient(stops: [.init(color: Palette.bg.opacity(0), location: 0), .init(color: Palette.bg, location: 0.5)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            }
    }
}

private struct DemoNote: View {
    var body: some View {
        Label("En el modo demostración no se guarda nada.", systemImage: "info.circle").labelStyle(TintedIconLabel(tint: Palette.textSecondary))
            .footnoteStyle().padding(.horizontal, 4)
    }
}

private extension View {
    func footnoteStyle() -> some View {
        font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
    }
}
