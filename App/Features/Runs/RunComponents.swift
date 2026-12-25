import SwiftUI
import Charts
import MetricsKit
import Insights
import Store
import RunKit

// MARK: - Formatos

enum RunFormat {
    static func pace(_ secondsPerKm: Double?) -> String {
        guard let s = secondsPerKm, s.isFinite, s > 0 else { return "—" }
        return Format.pace(secondsPerKm: s)
    }

    static func paceFromSpeed(_ speed: Double?) -> String {
        guard let v = speed, v > 0.3 else { return "—" }
        return Format.pace(secondsPerKm: 1000 / v)
    }

    static func distance(_ meters: Double) -> String {
        meters >= 1000 ? Format.decimal(meters / 1000, digits: 2) + Format.space + "km" : "\(Int(meters.rounded()))\(Format.space)m"
    }

    /// Una distancia que se elige o se calcula, sin decimales de más: «8 km», «10,5 km», «21,1 km».
    static func planned(_ meters: Double, digits: Int = 1) -> String {
        guard meters >= 1000 else { return distance(meters) }
        var text = Format.decimal(meters / 1000, digits: digits)
        while text.contains(","), text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(",") { text.removeLast() }
        return text + Format.space + "km"
    }

    static func time(_ seconds: Double) -> String { Format.raceTime(seconds: seconds) }

    /// «1 carrera», «3 carreras».
    static func count(_ n: Int, _ singular: String, _ plural: String) -> String { "\(n) \(n == 1 ? singular : plural)" }

    static func number(_ v: Double?, digits: Int = 0, unit: String = "") -> String {
        guard let v, v.isFinite else { return "—" }
        let text = digits == 0 ? "\(Int(v.rounded()))" : Format.decimal(v, digits: digits)
        return unit.isEmpty ? text : "\(text) \(unit)"
    }

    static func date(_ s: RunSummary) -> String {
        "\(Format.sentenceStart(Format.weekdayName(s.date))) \(s.date.day) \(Format.monthName(s.date.month).prefix(3))"
    }

    /// «7 jul» (con el año si no es el actual).
    static func shortDate(_ d: LocalDate, today: LocalDate) -> String {
        let text = "\(d.day) \(Format.monthName(d.month).prefix(3))"
        return d.year == today.year ? text : "\(text) \(d.year)"
    }
}

extension FormMetric.Rating {
    var color: Color {
        switch self {
        case .excellent, .good: return Palette.recoveryHigh
        case .fair: return Palette.recoveryMedium
        case .poor: return Palette.recoveryLow
        case .info: return Palette.textSecondary
        }
    }
}

// MARK: - Piezas

/// Las cifras de una carrera, de un entreno o de un segmento, juntas en una tarjeta.
struct RunStatGrid: View {
    var items: [(String, String)]

    var body: some View {
        Card {
            MeasureGrid {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in Stat(name: item.0, value: item.1, size: 20) }
            }
        }
    }
}

/// Barra repartida por zonas (de ritmo o de potencia) con su leyenda en minutos.
struct LabeledZoneBar: View {
    var seconds: [Double]
    var labels: [String]
    var colors: [Color]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ShareBar(values: seconds, colors: colors)
            MeasureGrid {
                ForEach(seconds.indices.filter { seconds[$0] >= 30 }, id: \.self) { i in
                    ShareLegendItem(name: labels[min(i, labels.count - 1)], value: Format.duration(minutes: seconds[i] / 60), color: colors[min(i, colors.count - 1)])
                }
            }
        }
    }
}

struct RatingBadge: View {
    var rating: FormMetric.Rating

    var body: some View {
        if rating != .info { Pill(text: rating.label, color: rating.color) }
    }
}

struct PRBadge: View {
    var body: some View { Pill(text: "Récord", symbol: "trophy.fill", color: Palette.recoveryMedium) }
}

// MARK: - Gráficas del historial

/// Km de cada semana, mes o año, con su media; con el dedo, los de ese periodo. El de ahora, que está a medias, va más claro.
struct VolumeChart: View {
    var periods: [RunPeriod]
    var scale: RunVolumeScale
    /// El día de tu primera carrera.
    var firstRun: LocalDate?

    @State private var selected: String?

    /// El nombre de cada barra, con el año para que no se repita: es lo que lee VoiceOver.
    private func name(_ p: RunPeriod) -> String {
        switch scale {
        case .weeks: return "Semana del " + p.start.start().formatted(.dateTime.day().month(.wide).year())
        case .months: return p.start.start().formatted(.dateTime.month(.wide).year())
        case .years: return String(p.start.year)
        }
    }

    /// Lo que se escribe debajo. Con muchas barras, una de cada tres; la última se queda sin fecha, que no cabría entera.
    private func label(_ i: Int) -> String? {
        guard periods.indices.contains(i), periods.count <= 6 || (i < periods.count - 1 && (periods.count - 1 - i) % 3 == 0) else { return nil }
        let day = periods[i].start.start()
        switch scale {
        case .weeks: return day.formatted(.dateTime.day().month(.abbreviated))
        case .months: return day.formatted(.dateTime.month(.abbreviated))
        case .years: return String(periods[i].start.year)
        }
    }

    private func caption(_ p: RunPeriod) -> String {
        let when: String
        switch scale {
        case .weeks: when = "del \(p.start.day) al \(p.start.adding(days: 6).day) \(Format.monthName(p.start.adding(days: 6).month).prefix(3))"
        case .months: when = "\(Format.monthName(p.start.month)) \(String(p.start.year))"
        case .years: when = String(p.start.year)
        }
        return "\(when) · \(RunFormat.count(p.runs, "carrera", "carreras"))"
    }

    @ChartContentBuilder private func bars(_ picked: RunPeriod?) -> some ChartContent {
        ForEach(periods) { p in
            BarMark(x: .value("Periodo", name(p)), y: .value("Km", p.distanceM / 1000), width: .ratio(0.68))
                .foregroundStyle(Palette.strain.opacity(strength(p, picked)))
                .cornerRadius(4)
        }
    }

    private func strength(_ p: RunPeriod, _ picked: RunPeriod?) -> Double {
        if let picked { return p == picked ? 1 : 0.35 }
        return p == periods.last ? 0.55 : 1
    }

    var body: some View {
        let picked = selected.flatMap { name in periods.first { self.name($0) == name } }
        // Lo que llevas del periodo de ahora no cuenta para la media, ni los de antes de tu primera carrera. Un parón, sí.
        let closed = zip(periods, periods.dropFirst()).filter { _, next in firstRun.map { next.start > $0 } ?? false }.map(\.0.distanceM)
        let mean = (Stats.mean(closed) ?? 0) / 1000
        VStack(alignment: .leading, spacing: 12) {
            if let picked {
                ChartReadout(value: Format.decimal(picked.distanceM / 1000), unit: "km", caption: caption(picked))
            } else if closed.isEmpty, let now = periods.last {
                ChartReadout(value: Format.decimal(now.distanceM / 1000), unit: "km", caption: caption(now))
            } else {
                ChartReadout(value: Format.decimal(mean), unit: "km", caption: scale == .weeks ? "de media a la semana" : (scale == .months ? "de media al mes" : "de media al año"))
            }
            Chart {
                bars(picked)
                if mean > 0 {
                    RuleMark(y: .value("Media", mean)).foregroundStyle(Palette.textSecondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 4]))
                }
            }
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: periods.map(name)) { value in
                    AxisValueLabel(centered: true) {
                        if let text = label(value.index) { Text(text).fixedSize().foregroundStyle(Palette.textSecondary) }
                    }
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel().foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(height: 150)
        }
        .sensoryFeedback(.selection, trigger: picked)
    }
}

/// Forma y fatiga: lo que separa una línea de la otra es la frescura.
struct FitnessChart: View {
    var points: [FitnessPoint]

    @State private var selected: Date?

    @ChartContentBuilder private var gap: some ChartContent {
        ForEach(points) { p in
            AreaMark(x: .value("Día", p.date.start()), yStart: .value("Fatiga", p.fatigue), yEnd: .value("Forma", p.fitness))
                .foregroundStyle(Palette.track.opacity(0.7))
                .interpolationMethod(.monotone)
        }
    }

    @ChartContentBuilder private func line(_ name: String, _ color: Color, _ value: KeyPath<FitnessPoint, Double>) -> some ChartContent {
        ForEach(points) { p in
            LineMark(x: .value("Día", p.date.start()), y: .value(name, p[keyPath: value]), series: .value("Serie", name))
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
        }
    }

    var body: some View {
        let picked = selected.flatMap { t in points.min { abs($0.date.start().timeIntervalSince(t)) < abs($1.date.start().timeIntervalSince(t)) } }
        let ticks = dayTicks([points.first, points.last].compactMap { $0?.date.start() })
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                key("Forma", Palette.strain, picked?.fitness)
                key("Fatiga", Palette.stress, picked?.fatigue)
                Spacer(minLength: 0)
                if let picked { Text("\(picked.date.day) \(Format.monthName(picked.date.month).prefix(3)) · frescura \(Format.signed(picked.form))") }
            }
            .font(.caption).monospacedDigit().foregroundStyle(Palette.textSecondary)
            Chart {
                gap
                line("Fatiga", Palette.stress, \.fatigue)
                line("Forma", Palette.strain, \.fitness)
                if let picked {
                    RuleMark(x: .value("Día", picked.date.start())).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                }
            }
            .chartXSelection(value: $selected)
            .chartXAxis {
                AxisMarks(values: ticks) { _ in
                    AxisValueLabel(format: .dateTime.day().month(.abbreviated), anchor: .top).foregroundStyle(Palette.textSecondary)
                }
            }
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { _ in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel().foregroundStyle(Palette.textSecondary)
                }
            }
            .frame(height: 150)
        }
        .sensoryFeedback(.selection, trigger: picked)
    }

    private func key(_ name: String, _ color: Color, _ value: Double?) -> some View {
        HStack(spacing: 5) {
            Capsule().fill(color).frame(width: 14, height: 3)
            Text(value.map { "\(name) \(Int($0.rounded()))" } ?? name)
        }
    }
}

/// Serie con fecha para las tendencias.
struct DatedValue: Identifiable, Hashable {
    var date: Date
    var value: Double
    var series: String
    var id: String { "\(series)-\(date.timeIntervalSince1970)" }
}

struct DatedValueChart: View {
    var values: [DatedValue]
    var reversed = false
    var formatter: (Double) -> String = { Format.decimal($0) }
    var unit: String = ""
    var colors: KeyValuePairs<String, Color> = ["Valor": Palette.strain]
    /// Series con un valor por carrera (ruidosas): puntos tenues y, encima, su media móvil.
    var smoothed: Set<String> = []

    @State private var selected: Date?

    /// Una línea por serie: tal cual o, si es ruidosa, su media móvil de 5 valores.
    private var lines: [DatedValue] {
        Dictionary(grouping: values, by: \.series).values.flatMap { list -> [DatedValue] in
            let sorted = list.sorted { $0.date < $1.date }
            guard let series = sorted.first?.series, smoothed.contains(series), sorted.count >= 4 else { return sorted }
            return zip(sorted, RunHistory.rollingMean(sorted.map(\.value))).map { DatedValue(date: $0.date, value: $1, series: series) }
        }
    }

    /// Las fechas del eje X según lo largo que sea el periodo: días, meses o años.
    static func xFormat(span days: Double) -> Date.FormatStyle {
        switch days {
        case ..<75: return .dateTime.day().month(.abbreviated)
        case ..<400: return .dateTime.month(.abbreviated)
        case ..<1500: return .dateTime.month(.abbreviated).year(.twoDigits)
        default: return .dateTime.year()
        }
    }

    @ChartContentBuilder private var dots: some ChartContent {
        ForEach(values) { v in
            PointMark(x: .value("Fecha", v.date), y: .value("Valor", v.value))
                .foregroundStyle(by: .value("Serie", v.series))
                .symbolSize(smoothed.contains(v.series) ? 14 : 22)
                .opacity(smoothed.contains(v.series) ? 0.35 : 0.9)
        }
    }

    @ChartContentBuilder private func curves(_ lines: [DatedValue]) -> some ChartContent {
        ForEach(lines) { v in
            LineMark(x: .value("Fecha", v.date), y: .value("Valor", v.value), series: .value("Serie", v.series))
                .foregroundStyle(by: .value("Serie", v.series))
                .interpolationMethod(.monotone)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
    }

    private func caption(_ v: DatedValue, many: Bool) -> String {
        let d = LocalDate(v.date, timeZone: .current)
        let day = "\(d.day) \(Format.monthName(d.month).prefix(3)) \(String(d.year))"
        return many ? "\(v.series) · \(day)" : day
    }

    var body: some View {
        let lines = self.lines
        let dates = values.map(\.date)
        let span = (dates.max() ?? Date()).timeIntervalSince(dates.min() ?? Date()) / 86_400
        let xFormat = Self.xFormat(span: span)
        let ticks = dayTicks(dates)
        let many = Set(values.map(\.series)).count > 1
        let picked = selected.flatMap { t in values.min { abs($0.date.timeIntervalSince(t)) < abs($1.date.timeIntervalSince(t)) } }
        VStack(alignment: .leading, spacing: 10) {
            if let picked { ChartReadout(value: formatter(picked.value), unit: unit, caption: caption(picked, many: many)) }
            Chart {
                dots
                curves(lines)
                if let picked {
                    RuleMark(x: .value("Fecha", picked.date)).foregroundStyle(Palette.textSecondary.opacity(0.5)).lineStyle(StrokeStyle(lineWidth: 1))
                    PointMark(x: .value("Fecha", picked.date), y: .value("Valor", picked.value)).foregroundStyle(Palette.textPrimary).symbolSize(64)
                }
            }
            .chartForegroundStyleScale(colors)
            .chartLegend(many ? .visible : .hidden)
            .chartXSelection(value: $selected)
            .chartYScale(domain: .automatic(includesZero: false, reversed: reversed))
            .chartYAxis {
                AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { value in
                    AxisGridLine().foregroundStyle(Palette.separator)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(formatter(v)).foregroundStyle(Palette.textSecondary) } }
                }
            }
            .chartXAxis { AxisMarks(values: ticks) { _ in AxisValueLabel(format: xFormat, anchor: .top).foregroundStyle(Palette.textSecondary) } }
            .frame(height: 170)
        }
        .sensoryFeedback(.selection, trigger: picked)
    }
}
