import SwiftUI
import Charts
import MetricsKit
import Insights
import Store

/// Pestaña «Salud»: el sueño, las constantes, el estrés y el movimiento del día que se ve, con todo lo que mide la pulsera a mano.
struct HealthHubView: View {
    @Environment(AppModel.self) private var model
    @State private var route: DetailRoute?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                if let cycle = model.displayedCycle {
                    let extras = model.dayExtras(cycle.date)
                    SleepSummaryCard(cycle: cycle)
                    VitalsCard(cycle: cycle)
                    DayActivityCard(cycle: cycle, extras: extras)
                    NavigationLink(value: DetailRoute.health(cycle.date)) { StressCard(cycle: cycle, opens: true) }.buttonStyle(.pressable)
                    HealthLinksCard(cycle: cycle)
                } else if !model.hasLoaded {
                    VStack(spacing: Metrics.gap) {
                        Skeleton(height: 240)
                        Skeleton(height: 240)
                        Skeleton(height: 160)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Preparando tus datos")
                } else {
                    ContentUnavailableView("Sin datos todavía", systemImage: "heart.text.square",
                                           description: Text("Conecta tu Fitbit Air en el perfil o prueba el modo demostración."))
                }
            }
            .padding(.horizontal, Metrics.page)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .screenBackground()
        .modifier(DayNavigation(title: "Salud"))
        .modifier(ProfileButton())
        .detailDestinations()
        .navigationDestination(item: $route) { r in DetailDestination(route: r) }
        .refreshable { await model.sync(.pull) }
        .task(id: model.dataVersion) {
            // En las capturas automáticas, abre la pantalla pedida.
            guard route == nil, let date = model.displayedCycle?.date else { return }
            if AppModel.screenshotScreen == "vitals" { route = .vitals(date) }
            if AppModel.screenshotScreen == "day-activity" { route = .dayActivity(date) }
        }
    }
}

/// Curva de una constante durante la noche (VFC o SpO₂ muestra a muestra); con el dedo, la cifra de cada momento.
struct NightCurve: View {
    var samples: [DayExtras.Sample]
    var color: Color
    var label: String
    var unit = ""
    var digits = 0

    @State private var selected: Date?

    var body: some View {
        let picked = selected.flatMap { t in samples.min { abs($0.t.timeIntervalSince(t)) < abs($1.t.timeIntervalSince(t)) } }
        let values = samples.map(\.v), low = values.min() ?? 0, high = values.max() ?? 1
        VStack(alignment: .leading, spacing: 10) {
            if let picked {
                ChartReadout(value: Format.decimal(picked.v, digits: digits), unit: unit, caption: picked.t.formatted(.dateTime.hour().minute()))
            } else {
                ChartReadout(value: "\(Format.decimal(low, digits: digits))–\(Format.decimal(high, digits: digits))", unit: unit, caption: "durante la noche")
            }
            Chart {
                ForEach(samples, id: \.t) { s in
                    LineMark(x: .value("Hora", s.t), y: .value(label, s.v))
                        .foregroundStyle(color)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                }
                if let picked {
                    RuleMark(x: .value("Hora", picked.t)).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Hora", picked.t), y: .value(label, picked.v)).foregroundStyle(color).symbolSize(64)
                }
            }
            .chartYScale(domain: .automatic(includesZero: false))
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: hourTicks(samples.map(\.t))) { _ in
                    AxisValueLabel(format: .dateTime.hour().minute(), anchor: .top).foregroundStyle(Palette.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel().foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(height: 120)
        }
        .sensoryFeedback(.selection, trigger: picked)
        .accessibilityLabel("\(label) durante la noche")
    }
}

// MARK: - Tarjetas de la pestaña

struct SleepSummaryCard: View {
    let cycle: CycleMetrics

    var body: some View {
        NavigationLink(value: DetailRoute.sleep(cycle.date)) {
            Card(spacing: 14) {
                SectionHeader(title: "Sueño", symbol: "moon.fill", tint: Palette.sleep, opens: true)
                if let s = cycle.sleep {
                    AdaptiveRow(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 0) {
                            Quantity(minutes: s.asleepMin, size: 38)
                            Text("de \(Format.duration(minutes: s.need.totalMin)) que necesitabas").font(.subheadline).foregroundStyle(Palette.textSecondary)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 0) {
                            Quantity("\(Int(s.performance.rounded()))", unit: "%", size: 24, weight: .semibold)
                            Text("rendimiento").font(.footnote).foregroundStyle(Palette.textSecondary)
                        }
                    }
                    let parts: [(kind: SleepStageKind, minutes: Double)] = [(.deep, s.deepMin), (.rem, s.remMin), (.light, s.lightMin), (.wake, s.wasoMin)]
                    if cycle.sleepSession?.hasStages == true {
                        ShareBar(values: parts.map(\.minutes), colors: parts.map { Hypnogram.color($0.kind) })
                        MeasureGrid(columns: 4) {
                            ForEach(parts, id: \.kind) { ShareLegendItem(name: Hypnogram.name($0.kind), value: DayDial.short($0.minutes), color: Hypnogram.color($0.kind)) }
                        }
                    } else {
                        ProgressMeter(progress: s.performance / 100, color: Palette.sleep)
                    }
                } else {
                    Text(cycle.isOpen ? "Aún no ha llegado el sueño de esta noche." : "No hay sueño registrado de esa noche.").font(.subheadline)
                        .foregroundStyle(Palette.textSecondary)
                }
            }
        }
        .buttonStyle(.pressable)
        .zoomSource(.sleep(cycle.date))
    }
}

struct DayActivityCard: View {
    let cycle: CycleMetrics
    let extras: DayExtras?

    var body: some View {
        NavigationLink(value: DetailRoute.dayActivity(cycle.date)) {
            Card(spacing: 14) {
                SectionHeader(title: "Movimiento", symbol: "figure.walk", tint: Palette.fitbit, opens: true)
                MeasureGrid(columns: 4) {
                    Stat(name: "pasos", value: cycle.totals.map { Format.thousands(Double($0.steps)) }, size: 20)
                    Stat(name: "km", value: cycle.totals.map { Format.decimal($0.distanceM / 1000) }, size: 20)
                    Stat(name: "kcal", value: cycle.totals.map { Format.thousands($0.caloriesKcal) }, size: 20)
                    Stat(name: "min en zona", value: extras?.azmTotal.map { "\($0)" }, size: 20)
                }
                if let levels = extras?.levelMinutes, !levels.isEmpty {
                    ShareBar(values: DayExtras.levelOrder.map { levels[$0] ?? 0 }, colors: ActivityDayView.levelColors)
                    MeasureGrid(columns: 2) {
                        ForEach(Array(DayExtras.levelOrder.enumerated()), id: \.element) { i, key in
                            if let minutes = levels[key] {
                                ShareLegendItem(name: DayExtras.zoneLabel(key), value: Format.duration(minutes: minutes), color: ActivityDayView.levelColors[i])
                            }
                        }
                    }
                }
            }
        }
        .buttonStyle(.pressable)
        .zoomSource(.dayActivity(cycle.date))
    }
}

struct HealthLinksCard: View {
    let cycle: CycleMetrics

    var body: some View {
        Card(padding: 8, spacing: 0) {
            link("Recuperación", "bolt.heart.fill", cycle.recovery.score.map { "\($0) %" }, .recovery(cycle.date))
            link("Carga y frecuencia cardiaca", "flame.fill", cycle.shownStrain.map { Format.decimal($0) }, .strain(cycle.date))
            link("Edad fisiológica y VO₂ máx.", "figure.mind.and.body", nil, .health(cycle.date))
            link("Diario de hábitos", "book.closed.fill", nil, .journal(cycle.date))
        }
    }

    private func link(_ title: String, _ symbol: String, _ value: String?, _ route: DetailRoute) -> some View {
        NavigationLink(value: route) {
            HStack(spacing: 10) {
                Image(systemName: symbol).frame(width: 26).foregroundStyle(Palette.textSecondary).accessibilityHidden(true)
                Text(title).foregroundStyle(Palette.textPrimary)
                Spacer(minLength: 8)
                if let value { Text(value).monospacedDigit().foregroundStyle(Palette.textSecondary) }
                Chevron()
            }
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 10).frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pressable)
    }
}

// MARK: - Constantes vitales al detalle

/// Todas las constantes de la noche: su cifra frente a tu rango, la curva de la noche si la hay y el último mes.
struct VitalsDetailView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model

    var body: some View {
        let cycle = model.output?.cycle(on: date)
        let v = cycle?.vitals
        let x = model.dayExtras(date)
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                card(.hrv, "Variabilidad de la FC", cycle, curve: x?.hrvSamples) {
                    Measure(name: "En sueño profundo", value: v?.hrvRmssdDeep.map { Format.decimal($0, digits: 0) }, unit: "ms", size: 20)
                    Measure(name: "Entropía", value: x?.hrvEntropy.map { Format.decimal($0, digits: 2) }, size: 20)
                }
                card(.restingHR, "Corazón en reposo", cycle) {
                    if let nrem = v?.nremHR { Measure(name: "En sueño no REM", value: Format.decimal(nrem, digits: 0), unit: "lpm", size: 20) }
                    Measure(name: "Mínima del día", value: x?.hrMin.map { Format.decimal($0, digits: 0) }, unit: "lpm", size: 20)
                    Measure(name: "Media del día", value: x?.hrAvg.map { Format.decimal($0, digits: 0) }, unit: "lpm", size: 20)
                    Measure(name: "Máxima del día", value: x?.hrMax.map { Format.decimal($0, digits: 0) }, unit: "lpm", size: 20)
                }
                card(.respiratoryRate, "Respiración", cycle) {
                    Measure(name: "Sueño ligero", value: x?.respLight.map { Format.decimal($0) }, unit: "rpm", size: 20)
                    Measure(name: "Sueño profundo", value: x?.respDeep.map { Format.decimal($0) }, unit: "rpm", size: 20)
                    Measure(name: "REM", value: x?.respRem.map { Format.decimal($0) }, unit: "rpm", size: 20)
                }
                card(.spo2, "Oxígeno en sangre (SpO₂)", cycle, curve: x?.spo2Samples) {
                    // Con la curva, el rango ya se lee encima de ella.
                    if (x?.spo2Samples?.count ?? 0) < 4, let low = x?.spo2Lower, let high = x?.spo2Upper {
                        Measure(name: "Rango de la noche", value: "\(Format.decimal(low))–\(Format.decimal(high))", unit: "%", size: 20)
                    }
                    Measure(name: "Variación", value: x?.spo2Stddev.map { "± \(Format.decimal($0))" }, unit: "%", size: 20)
                }
                card(.skinTemp, "Temperatura de la piel", cycle) {
                    Measure(name: "Frente a tu referencia", value: x?.tempDeviation(nightlyC: v?.skinTempC).map { Format.signed($0, digits: 1) }, unit: "°C", size: 20)
                    Measure(name: "Tu referencia", value: x?.tempBaselineC.map { Format.decimal($0) }, unit: "°C", size: 20)
                    Measure(name: "Variación habitual", value: x?.tempStddevC.map { "± \(Format.decimal($0, digits: 2))" }, unit: "°C", size: 20)
                }
                if x?.hasNight != true {
                    Text("Las curvas de la noche y el detalle por fase aparecen tras la próxima sincronización con Google Health.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .detailTitle("Constantes de la noche", date: date)
    }

    private func card<Rows: View>(_ kind: VitalKind, _ title: String, _ cycle: CycleMetrics?, curve: [DayExtras.Sample]? = nil,
                                  @ViewBuilder rows: () -> Rows) -> some View {
        let value = cycle?.vitals?[keyPath: kind.key], status = cycle?.health?.vitals.first { $0.kind == kind }
        let month = series(model, until: date, days: 30) { $0.vitals?[keyPath: kind.key] }
        return Card(spacing: 16) {
            SectionHeader(title: title)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Quantity(value.map { Format.decimal($0, digits: kind.digits) }, unit: kind.unit, size: 38)
                    Spacer(minLength: 8)
                    if let status {
                        Pill(text: status.placeText, symbol: status.outOfRange ? "exclamationmark" : (status.place == .inside ? "checkmark" : nil),
                             color: status.outOfRange ? Palette.recoveryMedium : (status.place == .inside ? Palette.recoveryHigh : Palette.textSecondary))
                    }
                }
                if let value, let status, status.rangeHigh > status.rangeLow {
                    RangeMeter(value: value, band: status.rangeLow...status.rangeHigh, isOut: status.outOfRange)
                    HStack {
                        Text("Lo habitual en ti")
                        Spacer(minLength: 8)
                        Text("\(Format.decimal(status.rangeLow, digits: kind.digits))–\(Format.decimal(status.rangeHigh, digits: kind.digits)) \(kind.unit)").monospacedDigit()
                    }
                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            }
            if let curve, curve.count >= 4 {
                NightCurve(samples: curve, color: kind.metric.color, label: kind.title, unit: kind.unit, digits: kind.digits)
            }
            if month.count >= 5 {
                SectionHeader(title: "Últimos 30 días")
                TrendChart(points: month, color: kind.metric.color, band: status.map { $0.rangeLow...$0.rangeHigh }, showAverage: false, unit: kind.unit, height: 120,
                           format: { Format.decimal($0, digits: kind.digits) })
            }
            MeasureGrid(columns: 2) { rows() }
            RowDivider()
            NavigationLink(value: DetailRoute.trend(kind.metric)) { CardLinkLabel(title: "Ver la tendencia", symbol: "chart.xyaxis.line") }.buttonStyle(.pressable)
        }
    }
}

// MARK: - Actividad del día al detalle

/// Todo el movimiento del día: pasos, distancia, calorías, minutos en zona activa, minutos activos por intensidad,
/// tiempo y calorías por zona de FC, nivel de actividad y sedentarismo.
struct ActivityDayView: View {
    let date: LocalDate
    @Environment(AppModel.self) private var model

    /// De menos a más: del gris al azul de la carga.
    static let levelColors: [Color] = [Palette.zones[0], Palette.strain.opacity(0.4), Palette.strain.opacity(0.7), Palette.strain]
    static let zoneColors: [Color] = [Palette.zones[1], Palette.zones[2], Palette.zones[4], Palette.zones[5]]
    private static let intensityColors: [Color] = [Palette.strain.opacity(0.4), Palette.strain.opacity(0.7), Palette.strain]

    var body: some View {
        let cycle = model.output?.cycle(on: date)
        let totals = cycle?.totals
        let x = model.dayExtras(date)
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.gap) {
                Card(spacing: 14) {
                    SectionHeader(title: "Pasos")
                    Quantity(totals.map { Format.thousands(Double($0.steps)) }, size: 46)
                    DayBars(points: series(model, until: date, days: 14) { $0.isPartial ? nil : $0.totals.map { Double($0.steps) } }, color: { _ in Palette.fitbit },
                            height: 110, format: { Format.thousands($0) })
                    MeasureGrid {
                        Measure(name: "Distancia", value: totals.map { Format.decimal($0.distanceM / 1000, digits: 2) }, unit: "km", size: 20)
                        if let floors = x?.floors, floors > 0 { Measure(name: "Pisos", value: "\(floors)", size: 20) }
                        if let gain = x?.elevationGainM, gain > 0 { Measure(name: "Desnivel", value: "\(Int(gain.rounded()))", unit: "m", size: 20) }
                    }
                    trend(.steps)
                }
                Card(spacing: 14) {
                    SectionHeader(title: "Calorías")
                    Quantity(totals.map { Format.thousands($0.caloriesKcal) }, unit: "kcal", size: 38)
                    if let total = totals?.caloriesKcal, let active = x?.activeKcal, total > active {
                        // De las cifras redondeadas, para que las dos sumen el total.
                        let rest = total.rounded() - active.rounded()
                        ShareBar(values: [active, rest], colors: [Palette.strain, Palette.zones[0]])
                        MeasureGrid(columns: 2) {
                            ShareLegendItem(name: "Moviéndote", value: "\(Format.thousands(active)) kcal", color: Palette.strain)
                            ShareLegendItem(name: "En reposo", value: "\(Format.thousands(rest)) kcal", color: Palette.zones[0])
                        }
                    } else if let active = x?.activeKcal {
                        DataRow(name: "Moviéndote", value: "\(Format.thousands(active)) kcal")
                    }
                }
                Card(spacing: 14) {
                    SectionHeader(title: "Minutos en zona activa")
                    Quantity(x?.azmTotal.map { "\($0)" }, unit: "min", size: 38)
                    MeasureGrid {
                        Measure(name: "Quema de grasa", value: x?.azmFatBurn.map { "\($0)" }, unit: "min", size: 20)
                        Measure(name: "Cardio", value: x?.azmCardio.map { "\($0)" }, unit: "min", size: 20)
                        Measure(name: "Pico", value: x?.azmPeak.map { "\($0)" }, unit: "min", size: 20)
                    }
                    Text("Los de cardio y pico cuentan doble.").font(.footnote).foregroundStyle(Palette.textSecondary)
                    trend(.zoneMinutes)
                }
                Card(spacing: 14) {
                    SectionHeader(title: "Tiempo por zona de FC")
                    let minutes = x?.zoneMinutes ?? [:]
                    if !minutes.isEmpty {
                        ShareBar(values: DayExtras.zoneOrder.map { minutes[$0] ?? 0 }, colors: Self.zoneColors)
                    }
                    ForEach(Array(DayExtras.zoneOrder.enumerated()), id: \.element) { i, key in
                        row(zoneName(key, x), minutes[key], Self.zoneColors[i], note: x?.zoneKcal?[key].map { "\(Format.thousands($0)) kcal" })
                    }
                    RowDivider()
                    NavigationLink(value: DetailRoute.strain(date)) { CardLinkLabel(title: "Ver la carga y la curva de FC", symbol: "flame") }.buttonStyle(.pressable)
                }
                Card(spacing: 14) {
                    SectionHeader(title: "Minutos activos", trailing: x?.activeMinTotal.map { "\($0) min" })
                    let parts: [(name: String, minutes: Int?)] = [("Suave", x?.activeMinLight), ("Moderada", x?.activeMinModerate), ("Alta", x?.activeMinVigorous)]
                    if x?.activeMinTotal != nil { ShareBar(values: parts.map { Double($0.minutes ?? 0) }, colors: Self.intensityColors) }
                    ForEach(Array(parts.enumerated()), id: \.offset) { i, part in
                        row("Intensidad \(part.name.lowercased())", part.minutes.map(Double.init), Self.intensityColors[i])
                    }
                }
                Card(spacing: 14) {
                    SectionHeader(title: "Nivel de actividad")
                    let levels = x?.levelMinutes ?? [:]
                    if !levels.isEmpty {
                        ShareBar(values: DayExtras.levelOrder.map { levels[$0] ?? 0 }, colors: Self.levelColors)
                    }
                    ForEach(Array(DayExtras.levelOrder.enumerated()), id: \.element) { i, key in
                        row(DayExtras.zoneLabel(key), levels[key], Self.levelColors[i])
                    }
                    DataRow(name: "Tiempo sedentario seguido", value: x?.sedentaryMin.map { Format.duration(minutes: $0) })
                }
                if let cycle, !cycle.activities.isEmpty { ActivitiesCard(activities: cycle.activities) }
                if x?.hasDay != true {
                    Text("El desglose por intensidad aparece tras la próxima sincronización con Google Health.")
                        .font(.footnote).foregroundStyle(Palette.textSecondary).padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, Metrics.page).padding(.top, 8).padding(.bottom, 24)
        }
        .screenBackground()
        .detailTitle("Movimiento", date: date)
    }

    /// Un tramo de la barra de arriba, con su color.
    private func row(_ name: String, _ minutes: Double?, _ color: Color, note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true)
            DataRow(name: name, value: minutes.map { Format.duration(minutes: $0) }, note: note)
        }
    }

    /// «Moderada · 115–137 lpm» si Google da los límites de tus zonas.
    private func zoneName(_ key: String, _ x: DayExtras?) -> String {
        guard let z = x?.hrZones?.first(where: { $0.name == key }) else { return DayExtras.zoneLabel(key) }
        return "\(DayExtras.zoneLabel(key)) · \(z.min)–\(z.max) lpm"
    }

    @ViewBuilder
    private func trend(_ metric: DayMetric) -> some View {
        RowDivider()
        NavigationLink(value: DetailRoute.trend(metric)) { CardLinkLabel(title: "Ver la tendencia", symbol: "chart.xyaxis.line") }.buttonStyle(.pressable)
    }
}
