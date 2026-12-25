import SwiftUI
import UniformTypeIdentifiers
import MetricsKit
import Insights
import RunKit

// Tu carrera objetivo (doc. 18 §7).

/// Cuánto falta, qué tiempo marcas hoy y qué te separa de tu objetivo.
struct GoalRaceCard: View {
    let runs: RunsModel
    @State private var editing = false

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.gap) {
            if let goal = runs.goal {
                SectionTitle(title: "Tu carrera") {
                    Button("Editar") { editing = true }.fontWeight(.semibold).foregroundStyle(Palette.accent)
                }
                card(goal)
            } else {
                Callout(symbol: "flag.checkered", title: "¿Tienes una carrera a la vista?",
                        message: "Verás tu tiempo previsto, con su desnivel y el tiempo que haga, y un plan para llegar en forma.") {
                    Button("Añadir carrera") { editing = true }.buttonStyle(.primary).padding(.top, 10)
                }
            }
        }
        .sheet(isPresented: $editing) { GoalRaceEditor(goal: runs.goal) }
    }

    private func card(_ goal: GoalRace) -> some View {
        let days = LocalDate(goal.date, utcOffsetSeconds: runs.offset).days(since: runs.today)
        return Card(spacing: 16) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(goal.title).font(.title3.weight(.bold)).fixedSize(horizontal: false, vertical: true)
                    Text(Self.when(goal)).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                if days > 0 {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("\(days)").metric(28)
                        Text(days == 1 ? "día" : "días").font(.caption).foregroundStyle(Palette.textSecondary)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Faltan \(RunFormat.count(days, "día", "días"))")
                } else if days == 0 {
                    Pill(text: "Hoy", symbol: "flag.checkered", color: Palette.textPrimary)
                }
            }
            if let p = runs.goalPrediction {
                RacePredictionView(goal: goal, prediction: p)
                RowDivider()
                NavigationLink { RaceStrategyView(runs: runs) } label: { CardLinkLabel(title: "Estrategia y tira de ritmos") }.buttonStyle(.pressable)
            } else {
                Text("Con alguna carrera más con FC, o una marca de 3 km o más, calcularemos tu predicción.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// «Domingo 7 de marzo» y, debajo, «9:00 · 10 km».
    static func when(_ goal: GoalRace) -> String {
        let day = LocalDate(goal.date, timeZone: .current)
        let hour = Format.clock(goal.date, utcOffsetSeconds: TimeZone.current.secondsFromGMT(for: goal.date))
        return "\(Format.longDate(day))\n\(hour) · \(RunFormat.planned(goal.distanceM, digits: 2))"
    }
}

/// ¿Llego? El tiempo que marcas hoy frente a tu objetivo, y lo que le añaden el desnivel y el calor.
private struct RacePredictionView: View {
    let goal: GoalRace
    let prediction: RacePrediction

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            AdaptiveRow(spacing: 14) {
                Measure(name: "Hoy harías", value: RunFormat.time(prediction.totalSeconds),
                        note: "a \(RunFormat.pace(prediction.totalSeconds / goal.distanceM * 1000)) /km", size: 44)
                if let target = goal.target {
                    Measure(name: "Tu objetivo", value: RunFormat.time(target), note: "a \(RunFormat.pace(target / goal.distanceM * 1000)) /km", size: 28)
                }
            }
            RaceTimeScale(prediction: prediction, target: goal.target)
            MeasureGrid {
                ShareLegendItem(name: "En llano", value: RunFormat.time(prediction.flatSeconds), color: Palette.strain)
                if prediction.hillSeconds >= 1 {
                    ShareLegendItem(name: "Desnivel", value: "+" + RunFormat.time(prediction.hillSeconds),
                                    share: "+\(Int(goal.elevationGainM)) / −\(Int(goal.elevationLossM)) m", color: Palette.textSecondary)
                }
                if prediction.heatSeconds >= 1 {
                    ShareLegendItem(name: "Calor", value: "+" + RunFormat.time(prediction.heatSeconds),
                                    share: "+\(Format.decimal(prediction.heatSlowdownPct)) %", color: Palette.stress)
                }
            }
            if let target = goal.target { verdict(target - prediction.totalSeconds) }
            if prediction.tooHot {
                Label("Demasiado calor para ir a tope: sal más despacio y bebe.", systemImage: "thermometer.sun.fill")
                    .labelStyle(TintedIconLabel(tint: Palette.stress)).font(.subheadline.weight(.medium))
            }
            if let text = conditions {
                Text(text).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func verdict(_ gap: Double) -> some View {
        Label(gap >= 0 ? "Llegas a tu objetivo, con \(RunFormat.time(gap)) de margen." : "Hoy te quedarías a \(RunFormat.time(-gap)) de tu objetivo.",
              systemImage: gap >= 0 ? "checkmark.circle.fill" : "arrow.up.right.circle.fill")
            .labelStyle(TintedIconLabel(tint: gap >= 0 ? Palette.recoveryHigh : Palette.recoveryMedium))
            .font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
    }

    private var conditions: String? {
        guard let t = goal.temperatureC else { return nil }
        var text = "Con \(Int(t.rounded())) °C"
        if let h = goal.humidityPct { text += " y \(Int(h.rounded())) % de humedad" }
        if let dew = prediction.dewPointC { text += " (rocío \(Int(dew.rounded())) °C)" }
        if let source = goal.weatherSource { text += " · " + source }
        return text + "."
    }
}

/// Una escala de tiempo: lo que marcas en llano, lo que añaden el desnivel y el calor hasta tu predicción, y tu objetivo.
private struct RaceTimeScale: View {
    let prediction: RacePrediction
    let target: Double?

    private var domain: (low: Double, high: Double) {
        let values = [prediction.flatSeconds, prediction.totalSeconds] + [target].compactMap { $0 }
        let low = values.min() ?? 0, high = values.max() ?? 1
        let margin = max(12, (high - low) * 0.3)
        return (low - margin, high + margin)
    }

    var body: some View {
        let domain = self.domain
        let hills = prediction.flatSeconds + prediction.hillSeconds
        GeometryReader { geo in
            // Sin objetivo no hay nada que escribir encima.
            let width = geo.size.width, middle: CGFloat = target == nil ? 11 : 31
            let x = { (seconds: Double) -> CGFloat in width * CGFloat((seconds - domain.low) / (domain.high - domain.low)) }
            ZStack(alignment: .topLeading) {
                Capsule().fill(Palette.track).frame(height: 8).offset(y: middle - 4)
                piece(from: x(prediction.flatSeconds), to: x(hills), color: Palette.textSecondary, at: middle)
                piece(from: x(hills), to: x(prediction.totalSeconds), color: Palette.stress, at: middle)
                dot(Palette.strain, size: 12).position(x: x(prediction.flatSeconds), y: middle)
                dot(Palette.textPrimary, size: 18).position(x: x(prediction.totalSeconds), y: middle)
                label("hoy", at: x(prediction.totalSeconds), y: geo.size.height - 8, width: width)
                if let target {
                    Capsule().fill(Palette.textPrimary).frame(width: 3, height: 22).position(x: x(target), y: middle)
                    label("objetivo", at: x(target), y: 8, width: width)
                }
            }
        }
        .frame(height: target == nil ? 42 : 62)
        .accessibilityHidden(true)
    }

    private func piece(from: CGFloat, to: CGFloat, color: Color, at y: CGFloat) -> some View {
        Rectangle().fill(color).frame(width: max(0, to - from), height: 8).offset(x: from, y: y - 4)
    }

    private func dot(_ color: Color, size: CGFloat) -> some View {
        Circle().fill(color).frame(width: size, height: size).overlay(Circle().strokeBorder(Palette.surface, lineWidth: 2))
    }

    /// Encima, el objetivo y debajo, lo de hoy: aunque caigan juntos, no se tapan.
    private func label(_ text: String, at x: CGFloat, y: CGFloat, width: CGFloat) -> some View {
        Text(text).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize().dynamicTypeSize(...DynamicTypeSize.xLarge)
            .position(x: min(max(x, 28), width - 28), y: y)
    }
}

/// Alta y edición de la carrera objetivo: distancia, fecha, recorrido (desnivel o GPX) y tiempo el día de la carrera.
struct GoalRaceEditor: View {
    let goal: GoalRace?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum Preset: String, CaseIterable, Identifiable {
        case k5, k10, half, marathon, other
        var id: String { rawValue }
        var label: String {
            switch self {
            case .k5: return "5 km"
            case .k10: return "10 km"
            case .half: return "Media"
            case .marathon: return "Maratón"
            case .other: return "Otra"
            }
        }
        var meters: Double? {
            switch self {
            case .k5: return 5000
            case .k10: return 10_000
            case .half: return 21_097.5
            case .marathon: return 42_195
            case .other: return nil
            }
        }
    }

    @State private var name = ""
    @State private var date = Calendar.current.date(byAdding: .day, value: 56, to: Date()) ?? Date()
    @State private var preset: Preset = .k10
    @State private var customKm = ""
    /// La distancia exacta de la que se enseña redondeada (la guardada o la del GPX), mientras no la cambies a mano.
    @State private var exactKm: (text: String, meters: Double)?
    @State private var gain = 0.0
    @State private var loss = 0.0
    @State private var profile: [CoursePoint]?
    @State private var courseInfo: String?
    @State private var temperature = 15.0
    @State private var humidity = 60.0
    @State private var hasWeather = false
    @State private var weatherSource: String?
    @State private var location: RaceLocation?
    @State private var query = ""
    @State private var places: [RaceLocation] = []
    @State private var target = ""
    @State private var importing = false
    @State private var working = false
    @State private var message: String?
    @State private var saveError: String?
    @State private var confirmDelete = false

    private var distanceM: Double? {
        if let meters = preset.meters { return meters }
        if let exactKm, exactKm.text == customKm { return exactKm.meters }
        return Double(customKm.replacingOccurrences(of: ",", with: ".")).map { $0 * 1000 }
    }

    private func setCustomDistance(_ meters: Double) {
        customKm = Format.decimal(meters / 1000, digits: 2)
        exactKm = (customKm, meters)
    }

    var body: some View {
        NavigationStack {
            AppForm {
                Section {
                    TextField("Nombre (p. ej. 10K de Valencia)", text: $name)
                    DatePicker("Salida", selection: $date, in: Date()..., displayedComponents: [.date, .hourAndMinute])
                    Picker("Distancia", selection: $preset) {
                        ForEach(Preset.allCases) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    if preset == .other {
                        TextField("Km", text: $customKm).keyboardType(.decimalPad)
                    }
                } header: {
                    Text("Carrera")
                } footer: {
                    Text("Pon la hora de allí: si la carrera es en otro huso, al viajar se mantiene.")
                }
                Section {
                    Stepper("Subida: \(Int(gain)) m", value: $gain, in: 0...5000, step: 10)
                    Stepper("Bajada: \(Int(loss)) m", value: $loss, in: 0...5000, step: 10)
                    Button {
                        importing = true
                    } label: {
                        Label(profile == nil ? "Importar el recorrido (GPX)" : "Cambiar el recorrido (GPX)", systemImage: "map")
                    }
                    if let courseInfo { Text(courseInfo).font(.footnote).foregroundStyle(Palette.textSecondary) }
                } header: {
                    Text("Recorrido")
                } footer: {
                    Text("Con el GPX de la carrera tendrás el ritmo de cada km, con sus subidas y bajadas.")
                }
                Section {
                    Toggle("Tener en cuenta el tiempo", isOn: $hasWeather).switchTint()
                    if hasWeather {
                        Stepper("Temperatura: \(Int(temperature)) °C", value: $temperature, in: -10...45)
                        Stepper("Humedad: \(Int(humidity)) %", value: $humidity, in: 5...100, step: 5)
                        HStack {
                            TextField("Ciudad de la carrera", text: $query).submitLabel(.search).onSubmit { Task { await search() } }
                            Button("Buscar") { Task { await search() } }.disabled(query.trimmingCharacters(in: .whitespaces).count < 2)
                        }
                        ForEach(places) { p in
                            Button {
                                location = p
                                places = []
                                query = p.name
                            } label: {
                                VStack(alignment: .leading) {
                                    Text(p.name)
                                    if let d = p.detail { Text(d).font(.footnote).foregroundStyle(Palette.textSecondary) }
                                }
                            }
                        }
                        if let location {
                            Button(working ? "Buscando…" : "Usar el tiempo previsto en \(location.name)") { Task { await fetchWeather(location) } }
                                .disabled(working)
                        }
                        if let weatherSource { Text("Ahora: \(weatherSource).").font(.footnote).foregroundStyle(Palette.textSecondary) }
                    }
                } header: {
                    Text("Tiempo el día de la carrera")
                } footer: {
                    Text("La previsión, si faltan 16 días o menos; si no, lo que hizo ese día en los últimos tres años. Datos de Open-Meteo.com: solo se envía la ciudad.")
                }
                Section {
                    TextField("h:mm:ss (opcional)", text: $target).keyboardType(.numbersAndPunctuation)
                } header: {
                    Text("Tu objetivo")
                } footer: {
                    // Lo que se ha entendido, para verlo antes de guardar.
                    if let meters = distanceM, let seconds = RaceTime.parse(target, meters: meters) {
                        Text("\(RunFormat.time(seconds)), a \(RunFormat.pace(seconds / meters * 1000)) /km.")
                    }
                }
                if let message {
                    Section { Text(message).font(.footnote) }
                }
                if goal != nil {
                    Section {
                        Button("Quitar la carrera objetivo", role: .destructive) { confirmDelete = true }
                    }
                }
            }
            .navigationTitle(goal == nil ? "Carrera objetivo" : "Editar carrera")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Guardar") { save() }.disabled(distanceM == nil) }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml]) { result in
                if case .success(let url) = result { importGPX(url) }
            }
            .confirmationDialog("¿Quitar la carrera objetivo?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Quitar", role: .destructive) {
                    model.runs.saveGoal(nil, model: model)
                    dismiss()
                }
            } message: {
                Text("También se borra el plan de entrenamiento.")
            }
            .alert("Revisa la carrera", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("Vale", role: .cancel) {}
            } message: {
                Text(saveError ?? "")
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let g = goal else { return }
        name = g.name
        date = g.date
        preset = Preset.allCases.first { $0.meters.map { abs($0 - g.distanceM) < 1 } ?? false } ?? .other
        if preset == .other { setCustomDistance(g.distanceM) }
        gain = g.elevationGainM
        loss = g.elevationLossM
        profile = g.profile
        if g.profile != nil { courseInfo = "Recorrido importado." }
        if let t = g.temperatureC {
            hasWeather = true
            temperature = t
            humidity = g.humidityPct ?? humidity
        }
        weatherSource = g.weatherSource
        location = g.location
        query = g.location?.name ?? ""
        target = g.target.map { RunFormat.time($0) } ?? ""
    }

    private func save() {
        guard let meters = distanceM, meters >= 1000 else {
            saveError = "Pon una distancia de al menos 1 km."
            return
        }
        let goalTime = RaceTime.parse(target, meters: meters)
        guard goalTime != nil || target.allSatisfy(\.isWhitespace) else {
            saveError = "No se entiende tu objetivo para \(RunFormat.planned(meters, digits: 2)). Escríbelo como 45:30 o 1:45:00, o déjalo vacío."
            return
        }
        let race = GoalRace(name: name.trimmingCharacters(in: .whitespaces), date: date, distanceM: meters, elevationGainM: gain,
                            elevationLossM: loss, profile: profile, temperatureC: hasWeather ? temperature : nil,
                            humidityPct: hasWeather ? humidity : nil, weatherSource: hasWeather ? (weatherSource ?? "lo pones tú") : nil,
                            location: location, targetSeconds: goalTime, utcOffsetSeconds: TimeZone.current.secondsFromGMT(for: date))
        model.runs.saveGoal(race, model: model)
        Haptics.success()
        dismiss()
    }

    private func importGPX(_ url: URL) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let course = GPXReader.course(from: data, name: name.isEmpty ? "Salida" : name) else {
            message = "No se ha podido leer el recorrido del GPX."
            return
        }
        profile = course.profile.isEmpty ? nil : course.profile
        gain = (course.gainM / 5).rounded() * 5
        loss = (course.lossM / 5).rounded() * 5
        if preset == .other || distanceM == nil { setCustomDistance(course.distanceM) }
        courseInfo = "GPX: \(RunFormat.distance(course.distanceM)), +\(Int(course.gainM)) / −\(Int(course.lossM)) m\(course.profile.isEmpty ? " (sin altitud)" : "")."
        message = nil
    }

    private func search() async {
        guard let url = OpenMeteo.searchURL(query) else { return }
        working = true
        defer { working = false }
        guard let response = try? await URLSession.shared.data(from: url) else {
            message = "No se ha podido buscar la ciudad (¿sin conexión?)."
            return
        }
        places = OpenMeteo.places(from: response.0)
        if places.isEmpty { message = "No encuentro esa ciudad." }
    }

    private func fetchWeather(_ loc: RaceLocation) async {
        working = true
        defer { working = false }
        let calendar = Calendar.current
        let hour = calendar.component(.hour, from: date)
        let day = LocalDate(date, utcOffsetSeconds: TimeZone.current.secondsFromGMT(for: date))
        let daysAway = day.days(since: LocalDate(Date(), utcOffsetSeconds: TimeZone.current.secondsFromGMT()))
        var list: [RaceConditions] = []
        if daysAway <= OpenMeteo.forecastDays, let url = OpenMeteo.forecastURL(loc, day: day),
           let response = try? await URLSession.shared.data(from: url), let c = OpenMeteo.conditions(from: response.0, hour: hour) {
            list = [c]
            weatherSource = "previsión para \(loc.name)"
        } else {
            for back in 1...3 {
                let past = LocalDate(year: day.year - back, month: day.month, day: min(day.day, 28))
                guard let url = OpenMeteo.archiveURL(loc, day: past), let response = try? await URLSession.shared.data(from: url),
                      let c = OpenMeteo.conditions(from: response.0, hour: hour) else { continue }
                list.append(c)
            }
            weatherSource = "lo típico en \(loc.name) ese día (últimos \(list.count) años)"
        }
        guard let avg = OpenMeteo.average(list) else {
            weatherSource = nil
            message = "No hay datos del tiempo para ese día y sitio."
            return
        }
        temperature = avg.temperatureC.rounded()
        humidity = (avg.humidityPct / 5).rounded() * 5
        message = nil
    }
}
