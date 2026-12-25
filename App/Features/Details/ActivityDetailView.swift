import SwiftUI
import MapKit
import Charts
import MetricsKit
import Insights
import Store

/// Una actividad que no es una carrera (esas abren su análisis completo): la carga que te dejó, tu pulso y, según lo que sea, el recorrido
/// o las series de fuerza (doc. 11 §5, RF-FUS-10). Nunca se envían coordenadas al Coach.
struct ActivityDetailView: View {
    let activityID: String
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmDelete = false
    @State private var route: ActivityRoute?
    /// `nil` hasta que se lee.
    @State private var heartRate: [HeartRateChart.Sample]?

    /// El día de la actividad: sus zonas de pulso son las de entonces, no las de hoy.
    private var cycle: CycleMetrics? { model.output?.cycles.first { $0.activities.contains { $0.id == activityID } } }

    var body: some View {
        Group {
            if let cycle, let metrics = cycle.activities.first(where: { $0.id == activityID }) {
                content(metrics, zones: cycle.zones)
            } else {
                ContentUnavailableView("Actividad no encontrada", systemImage: "figure.run").navigationTitle("Actividad")
            }
        }
        .screenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: "\(activityID)-\(model.dataVersion)") { load() }
    }

    private func content(_ a: ActivityMetrics, zones: HRZones) -> some View {
        let f = a.activity, offset = f.primary.utcOffsetSeconds
        let day = Format.longDate(LocalDate(f.start, utcOffsetSeconds: offset))
        return ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                hero(a)
                notices(a)
                if f.kind.isStrength {
                    StrengthSetsCard(activity: f)
                    effort(a)
                }
                ActivityRouteCard(activity: f, route: route)
                if let splits = route?.splits, !splits.isEmpty { ActivitySplitsCard(splits: splits) }
                if let dynamics = f.watchMember?.dynamics { DynamicsCard(dynamics: dynamics) }
                pulse(a, zones)
                if !f.kind.isStrength { effort(a) }
                if let notes = f.notes, !notes.isEmpty {
                    Card {
                        SectionHeader(title: "Notas")
                        Text(notes).font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
                origin(f)
                if f.primary.source == .manual && !model.settings.demoMode { deleteButton.padding(.top, 8) }
            }
            .padding(.horizontal, Metrics.page).padding(.bottom, 24)
        }
        .navigationTitle(f.name)
        .navigationSubtitle("\(day) · \(Format.clock(f.start, utcOffsetSeconds: offset))")
    }

    // MARK: La carga que te dejó

    private func hero(_ a: ActivityMetrics) -> some View {
        let f = a.activity, strain = a.knownStrain
        let mean = f.watchMember?.avgHR ?? f.primary.avgHR, top = f.watchMember?.maxHR ?? f.primary.maxHR
        return VStack(alignment: .leading, spacing: 14) {
            DialStage(color: Palette.strain,
                      topLeading: DialNote(value: DayDial.short(f.durationMinutes), caption: "duración"),
                      topTrailing: f.caloriesKcal.map { DialNote(value: Format.thousands($0), caption: "kcal") },
                      bottomLeading: mean.map { DialNote(value: "\(Int($0.rounded())) lpm", caption: "pulso medio") },
                      bottomTrailing: top.map { DialNote(value: "\(Int($0.rounded())) lpm", caption: "pulso máximo") }) {
                Dial(progress: strain.map { $0 / 21 }, color: Palette.strain, ticks: 147, major: 21) { u in
                    ZStack {
                        Image(systemName: f.kind.symbolName).font(.system(size: 28 * u, weight: .semibold)).foregroundStyle(Palette.strain)
                            .offset(y: -90 * u).accessibilityHidden(true)
                        DialCenter(title: "Carga", value: strain, format: { Format.decimal($0) }, unit: u, size: 98) { Text("de 21") }
                    }
                }
                .accessibilityElement(children: .combine)
            }
            if let text = mostTime(a.strain.zoneMinutes) {
                Text(text).font(.body).monospacedDigit().foregroundStyle(Palette.textPrimary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4)
            }
        }
    }

    /// Dónde pasaste más rato, que es lo que explica la carga.
    private func mostTime(_ minutes: [Int]) -> String? {
        guard let zone = minutes.indices.max(by: { minutes[$0] < minutes[$1] }), minutes[zone] > 0 else { return nil }
        let name = Format.inSentence(ZoneRows.names[min(zone, ZoneRows.names.count - 1)])
        let place = zone == 0 ? "por debajo de la zona 1" : "en la zona \(zone), \(name)"
        return "Más rato \(place): \(Format.duration(minutes: Double(minutes[zone])))."
    }

    @ViewBuilder
    private func notices(_ a: ActivityMetrics) -> some View {
        let f = a.activity
        if a.knownStrain == nil {
            Callout(symbol: "heart.slash", title: "No se sabe la carga", message: "Se calcula con tu pulso, y el de este rato no ha llegado.")
        }
        if f.sourcesDisagree {
            let used = f.hrSource == .googleHealth ? "de la Fitbit Air" : "del Apple Watch"
            Callout(symbol: "exclamationmark.triangle.fill", title: "El reloj y la pulsera no coinciden",
                    message: "En esta actividad miden pulsos distintos. Usamos el \(used).", tint: Palette.recoveryMedium)
        }
    }

    // MARK: Tu pulso

    @ViewBuilder
    private func pulse(_ a: ActivityMetrics, _ zones: HRZones) -> some View {
        let f = a.activity, drop = f.watchMember?.hrRecovery1Min
        let isKnown = a.knownStrain != nil
        // Si no hay ni pulso ni carga, ya lo dice el aviso de arriba.
        if heartRate?.isEmpty != true || isKnown || drop != nil { SectionTitle("Tu pulso") }
        if heartRate?.isEmpty != true {
            let samples = heartRate ?? []
            Card { HeartRateChart(samples: samples, zones: zones, compareSources: Set(samples.map(\.source)).count > 1) }
        } else if isKnown {
            Card { Text("Sin muestras de pulso para esta actividad.").font(.subheadline).foregroundStyle(Palette.textSecondary) }
        }
        if isKnown {
            Card(spacing: 16) {
                SectionHeader(title: "Tiempo en cada zona")
                ZoneRows(minutes: a.strain.zoneMinutes, zones: zones)
            }
        }
        if let drop { PulseRecoveryCard(drop: drop, others: otherRecoveries(f)) }
    }

    /// La recuperación del pulso en tus demás actividades del mismo tipo.
    private func otherRecoveries(_ f: FusedActivity) -> [Double] {
        (model.output?.fusedActivities ?? []).filter { $0.kind == f.kind && $0.id != f.id }.compactMap { $0.watchMember?.hrRecovery1Min }
    }

    // MARK: Lo demás

    @ViewBuilder
    private func effort(_ a: ActivityMetrics) -> some View {
        SectionTitle("¿Cuánto te costó?", detail: "RPE 0–10")
        PerceivedEffortCard(metrics: a)
    }

    @ViewBuilder
    private func origin(_ f: FusedActivity) -> some View {
        SectionTitle("Origen de los datos")
        if let watch = f.watchMember, let band = f.fitbitMember { DevicesCard(activity: f, watch: watch, band: band) }
        Card {
            ForEach(f.members, id: \.id) { m in
                AdaptiveRow(alignment: .center) {
                    Label(m.source.label, systemImage: m.source.symbol).labelStyle(TintedIconLabel(tint: m.source.tint))
                        .foregroundStyle(Palette.textPrimary)
                    Spacer(minLength: 8)
                    let clock = [m.start, m.end].map { Format.clock($0, utcOffsetSeconds: m.utcOffsetSeconds) }
                    Text(clock.joined(separator: "–")).monospacedDigit().foregroundStyle(Palette.textSecondary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
            if f.members.count > 1 {
                if let source = f.hrSource { DataRow(name: "Pulso y carga", value: source.label) }
                Text("Cuentan como una sola actividad, para no sumar dos veces la carga.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var deleteButton: some View {
        Button(role: .destructive) { confirmDelete = true } label: { Text("Borrar esta actividad").frame(maxWidth: .infinity) }
            .buttonStyle(.bordered).controlSize(.large)
            .confirmationDialog("¿Borrar esta actividad?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Borrar", role: .destructive) {
                    Task {
                        await model.deleteManualActivity(id: activityID)
                        dismiss()
                    }
                }
            } message: {
                Text("Se borran la actividad, tu valoración y sus series de fuerza. El pulso que midieron tus aparatos no se toca.")
            }
    }

    private func load() {
        guard let f = cycle?.activities.first(where: { $0.id == activityID })?.activity else { return }
        var points: [RoutePoint] = [], samples: [HeartRateChart.Sample] = []
        if let db = model.db, !model.settings.demoMode {
            if let watch = f.watchMember { points = (try? db.route(activityID: watch.id)) ?? [] }
            let minutes = (try? db.hrMinutes(from: f.start, to: f.end)) ?? []
            samples = minutes.map { sample($0.minute, $0.bpmAvg, $0.source) }
        }
        if samples.isEmpty, let output = model.output {
            let lo = f.start.minuteEpoch, hi = f.end.minuteEpoch
            samples = output.fusedHR.filter { $0.minute >= lo && $0.minute <= hi }.map { sample($0.minute, $0.bpm, $0.source) }
        }
        route = ActivityRoute(points)
        heartRate = samples
    }

    private func sample(_ minute: Int, _ bpm: Double, _ source: DataSourceKind) -> HeartRateChart.Sample {
        HeartRateChart.Sample(time: Date(timeIntervalSince1970: TimeInterval(minute)), bpm: bpm, source: source)
    }
}

extension ActivityMetrics {
    /// La carga, si llegó tu pulso: sin él, un 0,0 parecería un dato.
    var knownStrain: Double? { strain.validHours > 0 ? strain.strain : nil }
}

/// Una cifra con su unidad y su nombre.
private struct Figure: Identifiable {
    var name: String
    var value: String
    var unit: String
    var id: String { name }
}

private struct FigureGrid: View {
    let figures: [Figure]
    var size: CGFloat = 22

    var body: some View {
        MeasureGrid { ForEach(figures) { Stat(name: $0.name, value: $0.value, unit: $0.unit, size: size) } }
    }
}

// MARK: - El pulso al parar

/// Lo que bajó tu pulso en el primer minuto tras acabar, frente a lo que te suele bajar con esta actividad.
private struct PulseRecoveryCard: View {
    let drop: Double
    let others: [Double]

    /// Del 20 % al 80 % de las demás: con menos de ocho, aún no dice nada.
    private var usual: ClosedRange<Double>? {
        guard others.count >= 8, let low = Stats.percentile(others, 20), let high = Stats.percentile(others, 80) else { return nil }
        return low...max(low, high)
    }

    var body: some View {
        Card {
            SectionHeader(title: "Recuperación del pulso")
            AdaptiveRow(spacing: 8) {
                Quantity("\(Int(drop.rounded()))", unit: "lpm", size: 34)
                Text("menos en el primer minuto").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .accessibilityElement(children: .combine)
            if let usual { RangeMeter(value: drop, band: usual) }
            Text(note).font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var note: String {
        let better = "Cuanto más baje, mejor."
        guard let usual else { return better }
        return "Te suele bajar entre \(Int(usual.lowerBound.rounded())) y \(Int(usual.upperBound.rounded())). \(better)"
    }
}

// MARK: - Cuánto te costó

/// Tu valoración del esfuerzo, de 0 a 10: se guarda al soltar el deslizador. En fuerza, de ella sale la carga de tus músculos.
private struct PerceivedEffortCard: View {
    let metrics: ActivityMetrics
    @Environment(AppModel.self) private var model
    @State private var rpe: Double
    @State private var isRated: Bool
    /// Lo que mide la cifra: sin valorar se guarda su hueco, para que al deslizar no se mueva nada bajo el dedo.
    @ScaledMetric(relativeTo: .largeTitle) private var figureHeight: CGFloat = 48

    init(metrics: ActivityMetrics) {
        self.metrics = metrics
        _rpe = State(initialValue: metrics.activity.rpe ?? 5)
        _isRated = State(initialValue: metrics.activity.rpe != nil)
    }

    var body: some View {
        let activity = metrics.activity
        Card(spacing: 14) {
            AdaptiveRow(spacing: 10) {
                if isRated {
                    Quantity("\(Int(rpe))", size: 40)
                    Text(RPEScale.label(rpe)).font(.headline).foregroundStyle(Palette.textPrimary)
                } else {
                    Text("Desliza para valorar el esfuerzo").font(.subheadline).foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(minHeight: figureHeight, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            Slider(value: $rpe, in: 0...10, step: 1) {
                Text("Esfuerzo")
            } onEditingChanged: { editing in
                isRated = true
                if !editing { Task { await model.saveRPE(rpe, activity: activity) } }
            }
            // Sin valorar, en gris: que esté a la mitad no quiere decir que sea un 5.
            .tint(isRated ? Palette.strain : Palette.track)
            .accessibilityValue(isRated ? "\(Int(rpe)) de 10" : "sin valorar")
            if let effort = activity.watchMember?.effortScore { DataRow(name: "Esfuerzo según Apple", value: Format.decimal(effort)) }
            if activity.kind.isStrength {
                RowDivider()
                StrengthLoads(metrics: metrics)
            }
        }
        .onChange(of: activity.rpe) { _, new in
            guard let new else { return }
            rpe = new
            isRated = true
        }
    }

    private var spoken: String {
        isRated ? "Tu valoración: \(Int(rpe)), \(Format.inSentence(RPEScale.label(rpe)))" : "Sin valorar"
    }
}

// MARK: - Fuerza

/// Tus series, agrupadas por ejercicio.
private struct StrengthSetsCard: View {
    let activity: FusedActivity
    @Environment(AppModel.self) private var model
    /// `nil` hasta que se leen.
    @State private var sets: [StrengthSet]?
    @State private var isEditing = false

    var body: some View {
        let summary = StrengthSummary.of(sets ?? [])
        Card(spacing: 14) {
            SectionHeader(title: "Tus series", trailing: exercises(summary.exercises.count))
            if !summary.exercises.isEmpty {
                MeasureGrid {
                    Stat(name: summary.totalSets == 1 ? "serie" : "series", value: "\(summary.totalSets)", size: 26)
                    Stat(name: "repeticiones", value: "\(summary.totalReps)", size: 26)
                    Stat(name: "volumen", value: Format.thousands(summary.volumeKg), unit: "kg", size: 26)
                }
                VStack(spacing: 8) {
                    ForEach(summary.exercises) { e in
                        RowDivider()
                        ExerciseRow(name: e.exercise, sets: sets(of: e))
                    }
                }
                editButton("Editar series").buttonStyle(.bordered)
            } else if sets != nil {
                Text("Registra ejercicios, series, repeticiones y peso para ver el volumen y tus récords.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                editButton("Registrar series").buttonStyle(.primary)
            }
        }
        .task(id: model.dataVersion) { sets = model.strengthSets(for: activity) }
        .sheet(isPresented: $isEditing) { StrengthLogView(activity: activity) }
    }

    private func exercises(_ count: Int) -> String? {
        count == 0 ? nil : "\(count) \(count == 1 ? "ejercicio" : "ejercicios")"
    }

    /// Con el mismo criterio que el resumen: da igual cómo se escribiera el nombre, y las series sin repeticiones no cuentan.
    private func sets(of e: ExerciseSummary) -> [StrengthSet] {
        let key = StrengthCatalog.normalized(e.exercise)
        return (sets ?? []).filter { $0.reps > 0 && StrengthCatalog.normalized($0.exercise) == key }
    }

    private func editButton(_ title: String) -> some View {
        Button { isEditing = true } label: { Label(title, systemImage: "dumbbell.fill") }
    }
}

/// Un ejercicio en una línea («4 × 8 · 60 kg») y, al desplegarlo, cada una de sus series.
private struct ExerciseRow: View {
    let name: String
    let sets: [StrengthSet]
    @State private var isExpanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $isExpanded) {
            VStack(spacing: 10) {
                ForEach(Array(sets.enumerated()), id: \.element.id) { i, s in
                    DataRow(name: "Serie \(i + 1)", value: "\(s.reps) × \(s.weightKg.map { "\(kilos($0)) kg" } ?? "peso corporal")")
                }
            }
            .padding(.vertical, 8)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                    Text(summary).font(.subheadline).monospacedDigit().foregroundStyle(Palette.textSecondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                SetBars(sets: sets)
            }
            .padding(.trailing, 8)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
        }
        .tint(Palette.textSecondary)
    }

    /// «4 × 8 · 60 kg»; si cambian de una serie a otra, «4 × 6–10 · 50–60 kg».
    private var summary: String { "\(sets.count) × \(reps) · \(weight)" }

    private var reps: String {
        let low = sets.map(\.reps).min() ?? 0, high = sets.map(\.reps).max() ?? 0
        return low == high ? "\(low)" : "\(low)–\(high)"
    }

    private var weight: String {
        let weights = sets.compactMap(\.weightKg)
        guard let low = weights.min(), let high = weights.max() else { return "peso corporal" }
        // Unas con lastre y otras sin él.
        if weights.count < sets.count { return "hasta \(kilos(high)) kg" }
        return low == high ? "\(kilos(low)) kg" : "\(kilos(low))–\(kilos(high)) kg"
    }
}

/// «60», «62,5» o «61,25»: solo los decimales que hagan falta.
private func kilos(_ kg: Double) -> String {
    let hundredths = Int((kg * 100).rounded())
    return Format.decimal(kg, digits: hundredths % 100 == 0 ? 0 : (hundredths % 10 == 0 ? 1 : 2))
}

/// Una barra por serie, más alta cuantos más kilos moviste en ella (sin peso, cuantas más repeticiones).
private struct SetBars: View {
    let sets: [StrengthSet]

    private var values: [Double] {
        sets.allSatisfy { $0.weightKg != nil } ? sets.map(\.volumeKg) : sets.map { Double($0.reps) }
    }

    var body: some View {
        let values = self.values
        let top = max(values.max() ?? 1, 1)
        HStack(alignment: .bottom, spacing: 3) {
            ForEach(Array(values.prefix(12).enumerated()), id: \.offset) { _, v in
                RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Palette.strain).frame(width: 7, height: 26 * CGFloat(max(0.2, v / top)))
            }
        }
        .frame(height: 26, alignment: .bottom)
        .accessibilityHidden(true)
    }
}

/// La carga de tu corazón y la de tus músculos. La del pulso se queda corta con las pesas: la otra sale de tu valoración y de lo que duró.
private struct StrengthLoads: View {
    let metrics: ActivityMetrics

    var body: some View {
        let f = metrics.activity, cardio = metrics.knownStrain
        let muscular = StrengthSummary.muscularLoad(rpe: f.rpe, minutes: f.durationMinutes)?.strain
        MeasureGrid(columns: 2) {
            load("Carga cardiovascular", cardio, note: cardio == nil ? "no llegó tu pulso" : "por tu pulso")
            load("Carga muscular", muscular, note: f.rpe == nil ? "valora tu esfuerzo" : "tu esfuerzo × minutos")
        }
        if cardio != nil, muscular != nil {
            Text("Para tu día cuenta la mayor de las dos.").font(.footnote).foregroundStyle(Palette.textSecondary)
        }
    }

    private func load(_ name: String, _ value: Double?, note: String) -> some View {
        Measure(name: name, value: value.map { Format.decimal($0) }, note: note) {
            TickMeter(progress: (value ?? 0) / 21, color: Palette.strain, count: 21, height: 12)
        }
    }
}

// MARK: - Recorrido

/// Lo que se saca de la ruta: los tramos del mapa, con lo rápido que ibas, y el tiempo de cada kilómetro.
private struct ActivityRoute {
    struct Piece {
        var coordinates: [CLLocationCoordinate2D]
        /// 0, más lento que tu ritmo de ese día; 1, como siempre; 2, más rápido.
        var speed: Int
    }

    struct Split: Identifiable {
        var km: Int
        var seconds: Double
        var id: Int { km }
    }

    var pieces: [Piece]
    var splits: [Split]

    init?(_ points: [RoutePoint]) {
        guard points.count > 2 else { return nil }
        pieces = Self.pieces(points)
        splits = Self.splits(points)
    }

    private static func distance(_ a: RoutePoint, _ b: RoutePoint) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude).distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    /// Tiempo de cada kilómetro completo.
    private static func splits(_ points: [RoutePoint]) -> [Split] {
        var out: [Split] = []
        var total = 0.0
        var kmStart = points[0].time
        var nextKm = 1000.0
        for i in 1..<points.count {
            total += distance(points[i - 1], points[i])
            if total >= nextKm {
                out.append(Split(km: Int(nextKm / 1000), seconds: points[i].time.timeIntervalSince(kmStart)))
                kmStart = points[i].time
                nextKm += 1000
            }
        }
        return out
    }

    /// Tramos de unos 200 m, según el ritmo de cada uno frente a la mediana.
    private static func pieces(_ points: [RoutePoint]) -> [Piece] {
        var chunks: [[RoutePoint]] = [[points[0]]]
        var length = 0.0
        for i in 1..<points.count {
            length += distance(points[i - 1], points[i])
            chunks[chunks.count - 1].append(points[i])
            if length >= 200 {
                chunks.append([points[i]])
                length = 0
            }
        }
        let paces: [Double] = chunks.map { c in
            guard let a = c.first, let b = c.last, c.count > 1 else { return 0 }
            let d = zip(c, c.dropFirst()).reduce(0.0) { $0 + distance($1.0, $1.1) }
            return d > 0 ? b.time.timeIntervalSince(a.time) / d : 0
        }
        let valid = paces.filter { $0 > 0 }.sorted()
        let median = valid.isEmpty ? 0 : valid[valid.count / 2]
        return zip(chunks, paces).map { chunk, pace in
            let ratio = median > 0 && pace > 0 ? median / pace : 1   // > 1 = más rápido que la mediana
            return Piece(coordinates: chunk.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) },
                         speed: ratio > 1.05 ? 2 : (ratio < 0.95 ? 0 : 1))
        }
    }
}

/// Por dónde fuiste y cuánto: el mapa, si hay ruta, y debajo la distancia, el ritmo y el desnivel.
private struct ActivityRouteCard: View {
    let activity: FusedActivity
    let route: ActivityRoute?

    private var figures: [Figure] {
        let f = activity
        var out: [Figure] = []
        if let d = f.distanceM, d > 0 { out.append(Figure(name: "distancia", value: Format.decimal(d / 1000), unit: "km")) }
        // El ritmo, a pie: en bici, los minutos por kilómetro no dicen nada.
        if let pace = f.paceSecondsPerKm, f.kind.isRun || f.kind == .walking || f.kind == .hiking {
            out.append(Figure(name: "ritmo medio", value: Format.pace(secondsPerKm: pace), unit: "/km"))
        }
        if let gain = f.watchMember?.elevationGainM ?? f.primary.elevationGainM, gain > 0 {
            out.append(Figure(name: "desnivel", value: "\(Int(gain.rounded()))", unit: "m"))
        }
        return out
    }

    var body: some View {
        let figures = self.figures
        if route != nil || !figures.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                if let route {
                    RouteMap(pieces: route.pieces).frame(height: 250)
                    SpeedKey().padding(.horizontal, Metrics.card).padding(.top, 12)
                }
                if !figures.isEmpty { FigureGrid(figures: figures, size: 26).padding(Metrics.card) }
            }
            .padding(.bottom, figures.isEmpty ? 14 : 0)
            .background(CardBackground())
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous))
        }
    }
}

/// Del azul apagado de lo lento al vivo de lo rápido.
private let speedColors = [Color(light: 0x758BA0, dark: 0x5E7388), Color(light: 0x3F7DAD, dark: 0x5296BE), Palette.strain]

private struct RouteMap: View {
    let pieces: [ActivityRoute.Piece]

    var body: some View {
        Map(initialPosition: .automatic, interactionModes: [.zoom, .pan]) {
            ForEach(Array(pieces.enumerated()), id: \.offset) { _, piece in
                MapPolyline(coordinates: piece.coordinates)
                    .stroke(speedColors[piece.speed], style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
            }
            if let start = pieces.first?.coordinates.first {
                Annotation("Salida", coordinate: start) {
                    Circle().fill(Palette.recoveryHigh).frame(width: 12, height: 12).padding(2.5).background(Palette.surface, in: Circle())
                }
            }
        }
        .mapStyle(.standard(elevation: .flat, emphasis: .muted, pointsOfInterest: .excludingAll))
        .accessibilityLabel("Mapa de la ruta")
    }
}

/// Qué dice el color de la ruta.
private struct SpeedKey: View {
    var body: some View {
        HStack(spacing: 8) {
            Text("más lento")
            HStack(spacing: 2) {
                ForEach(speedColors.indices, id: \.self) { i in Capsule().fill(speedColors[i]).frame(width: 18, height: 5) }
            }
            Text("más rápido")
        }
        .font(.caption).foregroundStyle(Palette.textSecondary)
        .accessibilityHidden(true)
    }
}

/// El ritmo de cada kilómetro completo. Lo rápido, arriba.
private struct ActivitySplitsCard: View {
    let splits: [ActivityRoute.Split]
    @State private var selected: Double?

    private var picked: ActivityRoute.Split? {
        guard let selected else { return nil }
        return splits.min { abs(Double($0.km) - selected) < abs(Double($1.km) - selected) }
    }

    var body: some View {
        let mean = Stats.mean(splits.map(\.seconds)) ?? 0
        let picked = self.picked
        Card {
            SectionHeader(title: "Ritmo de cada kilómetro")
            if splits.count < 2 {
                ForEach(splits) { s in DataRow(name: "Kilómetro \(s.km)", value: "\(Format.pace(secondsPerKm: s.seconds)) /km") }
            } else {
                ChartReadout(value: Format.pace(secondsPerKm: picked?.seconds ?? mean), unit: "/km",
                             caption: picked.map { "kilómetro \($0.km)" } ?? "de media")
                chart(picked, mean: mean)
            }
        }
        .sensoryFeedback(.selection, trigger: picked?.km)
    }

    private func chart(_ picked: ActivityRoute.Split?, mean: Double) -> some View {
        Chart {
            RuleMark(y: .value("Media", mean)).foregroundStyle(Palette.textSecondary.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
            curve
            if let picked {
                RuleMark(x: .value("Km", Double(picked.km))).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                PointMark(x: .value("Km", Double(picked.km)), y: .value("Ritmo", picked.seconds)).foregroundStyle(Palette.textPrimary).symbolSize(64)
            }
        }
        .chartXScale(domain: 0.7...(Double(splits.count) + 0.3))
        .chartYScale(domain: .automatic(includesZero: false, reversed: true))
        .chartXSelection(value: $selected)
        .chartXAxis {
            AxisMarks(values: kilometers) { value in
                AxisValueLabel { if let km = value.as(Double.self) { Text("\(Int(km))").foregroundStyle(Palette.textSecondary) } }
            }
        }
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Palette.separator)
                AxisValueLabel { if let s = value.as(Double.self) { Text(Format.pace(secondsPerKm: s)).foregroundStyle(Palette.textSecondary) } }
            }
        }
        .frame(height: 160)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Ritmo de cada kilómetro")
        .accessibilityValue(spoken)
    }

    private var spoken: String {
        guard let fast = splits.min(by: { $0.seconds < $1.seconds }), let slow = splits.max(by: { $0.seconds < $1.seconds }) else { return "" }
        let best = "el más rápido, el \(fast.km), a \(Format.pace(secondsPerKm: fast.seconds))"
        return "\(best); el más lento, el \(slow.km), a \(Format.pace(secondsPerKm: slow.seconds))"
    }

    @ChartContentBuilder private var curve: some ChartContent {
        ForEach(splits) { s in
            LineMark(x: .value("Km", Double(s.km)), y: .value("Ritmo", s.seconds))
                .foregroundStyle(Palette.strain)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            PointMark(x: .value("Km", Double(s.km)), y: .value("Ritmo", s.seconds)).foregroundStyle(Palette.strain).symbolSize(36)
        }
    }

    /// Con muchos kilómetros, uno de cada tantos: que quepan los números.
    private var kilometers: [Double] {
        let every = max(1, Int((Double(splits.count) / 10).rounded(.up)))
        return splits.map(\.km).filter { $0 % every == 0 }.map(Double.init)
    }
}

/// Tu técnica, según el reloj.
private struct DynamicsCard: View {
    let dynamics: RunningDynamics

    private var figures: [Figure] {
        let d = dynamics
        var out: [Figure] = []
        if let v = d.avgCadenceSpm { out.append(Figure(name: "cadencia", value: "\(Int(v.rounded()))", unit: "ppm")) }
        if let v = d.avgPowerW { out.append(Figure(name: "potencia", value: "\(Int(v.rounded()))", unit: "W")) }
        if let v = d.avgStrideM { out.append(Figure(name: "zancada", value: Format.decimal(v, digits: 2), unit: "m")) }
        if let v = d.avgVerticalOscillationCm { out.append(Figure(name: "oscilación vertical", value: Format.decimal(v), unit: "cm")) }
        if let v = d.avgGroundContactMs { out.append(Figure(name: "contacto con el suelo", value: "\(Int(v.rounded()))", unit: "ms")) }
        return out
    }

    var body: some View {
        let figures = self.figures
        if !figures.isEmpty {
            Card(spacing: 14) {
                SectionHeader(title: "Dinámica de carrera", trailing: "Apple Watch")
                FigureGrid(figures: figures)
            }
        }
    }
}

// MARK: - Los dos aparatos

/// El reloj y la pulsera, a la vez en la misma actividad: cuánto se separan sus pulsos y qué midió cada uno.
private struct DevicesCard: View {
    let activity: FusedActivity
    let watch: ActivitySession
    let band: ActivitySession

    var body: some View {
        Card(spacing: 16) {
            SectionHeader(title: "El reloj frente a la pulsera")
            if let agreement = activity.agreement {
                difference(agreement)
                RowDivider()
            }
            MeasureGrid(columns: 2) {
                device(watch, with: band)
                device(band, with: watch)
            }
        }
    }

    /// Una escala con el cero en medio: el punto es la diferencia media y la banda, entre dónde cae casi siempre.
    private func difference(_ a: HRAgreement) -> some View {
        let low = min(a.loaLow, a.loaHigh), high = max(a.loaLow, a.loaHigh)
        let reach = max(10, abs(low), abs(high)) * 1.15
        return VStack(alignment: .leading, spacing: 10) {
            AdaptiveRow(spacing: 8) {
                Quantity(Format.signed(a.bias, digits: 1), unit: "lpm", size: 34)
                Text("de media").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            .accessibilityElement(children: .combine)
            ScaleMeter(value: a.bias, domain: -reach...reach, band: low...high, mark: (0, "iguales"),
                       color: activity.sourcesDisagree ? Palette.recoveryMedium : Palette.textPrimary)
            Text("En \(a.minutes) min con los dos: casi siempre, entre \(Format.signed(low)) y \(Format.signed(high)) lpm.")
                .font(.footnote).monospacedDigit().foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func device(_ session: ActivitySession, with other: ActivitySession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(session.source.label, systemImage: session.source.symbol).labelStyle(TintedIconLabel(tint: session.source.tint))
                .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            figure("pulso medio", "lpm", session.avgHR, other.avgHR)
            figure("pulso máximo", "lpm", session.maxHR, other.maxHR)
            figure("calorías", "kcal", session.caloriesKcal, other.caloriesKcal)
        }
    }

    /// Lo que no trae ninguno de los dos no sale; lo que solo trae uno, sale vacío en el otro.
    @ViewBuilder
    private func figure(_ name: String, _ unit: String, _ value: Double?, _ other: Double?) -> some View {
        if value != nil || other != nil { Stat(name: name, value: value.map { Format.thousands($0) }, unit: unit, size: 20) }
    }
}
