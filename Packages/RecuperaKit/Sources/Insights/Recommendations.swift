import Foundation
import MetricsKit

/// Lo que dice Hoy, por piezas: un titular y, debajo, lo que hay que hacer.
public struct TodayFocus: Sendable, Hashable {
    public enum Kind: Sendable, Hashable { case headline, load, bedtime, note }

    public struct Item: Sendable, Hashable {
        public var kind: Kind
        public var text: String

        /// Para un título o una fila: sin el punto final.
        public var title: String { text.hasSuffix(".") ? String(text.dropLast()) : text }
    }

    public var items: [Item]

    public var headline: String { items.first { $0.kind == .headline }?.title ?? "" }
    public var details: [Item] { items.filter { $0.kind != .headline } }

    /// Todo seguido, para los *widgets*, el Watch y los avisos.
    public var text: String { items.map(\.text).joined(separator: " ") }
}

/// Recomendación corta de la pantalla Hoy (plantillas deterministas, F1–F2).
public enum TodayRecommendation {
    /// `nowMinutes`: minuto del día local; si la hora de acostarse ya ha pasado, se dice que es hora de dormir.
    public static func text(for cycle: CycleMetrics, bedtime: BedtimePlan?, nowMinutes: Int? = nil) -> String {
        focus(for: cycle, bedtime: bedtime, nowMinutes: nowMinutes).text
    }

    public static func focus(for cycle: CycleMetrics, bedtime: BedtimePlan?, nowMinutes: Int? = nil) -> TodayFocus {
        guard cycle.isOpen else { return pastFocus(cycle) }
        // Sin la noche no hay nada que aconsejar todavía: lo único útil es saber cómo traerla.
        let waiting = nowMinutes.map { isWaitingForNight(cycle, nowMinutes: $0) }
        if cycle.missingNight == .all, waiting == true {
            return TodayFocus(items: [.init(kind: .headline, text: "Aún no ha llegado tu noche: abre Google Health para que la pulsera la envíe.")])
        }
        var items: [TodayFocus.Item] = []
        func add(_ kind: TodayFocus.Kind, _ text: String) { items.append(.init(kind: kind, text: text)) }
        switch cycle.recovery.zone {
        case .high?: add(.headline, "Buen día para apretar.")
        case .medium?: add(.headline, "Día para mantener.")
        case .low?: add(.headline, "Hoy toca recuperar.")
        case nil:
            if case .calibrating(let n, let needed) = cycle.recovery.status {
                add(.headline, "Estamos conociendo tu cuerpo: \(n) de \(needed) noches.")
            } else if cycle.missingNight == .vitals {
                add(.headline, waiting == false ? "Hoy no hay recuperación: no ha llegado la VFC de la noche."
                    : "Tu sueño ya está; faltan la VFC y el pulso de la noche para tu recuperación.")
            } else {
                add(.headline, "Hoy no hay recuperación.")
            }
        }
        if let t = cycle.target {
            switch cycle.targetStatus {
            case .below, nil: add(.load, "Objetivo de carga \(Format.decimal(t.low, digits: 0))–\(Format.decimal(t.high, digits: 0)).")
            case .within: add(.load, "Ya estás en tu objetivo de carga.")
            case .above: add(.load, "Has superado tu objetivo: prioriza descansar.")
            }
        }
        if let bedtime {
            if let nowMinutes, bedtime.hasPassed(nowMinutes: nowMinutes) {
                add(.bedtime, "Lo ideal era acostarte a las \(Format.clock(minutes: bedtime.minutes)): acuéstate en cuanto puedas.")
            } else {
                add(.bedtime, "Acuéstate a las \(Format.clock(minutes: bedtime.minutes)).")
            }
        }
        return TodayFocus(items: items)
    }

    /// De un día que ya ha terminado se cuenta cómo fue: ni consejos, ni «hoy», ni «esta noche».
    private static func pastFocus(_ cycle: CycleMetrics) -> TodayFocus {
        var items: [TodayFocus.Item] = []
        if let zone = cycle.recovery.zone {
            items.append(.init(kind: .headline, text: "Recuperación \(zone.label.lowercased())."))
        } else if case .calibrating(let n, let needed) = cycle.recovery.status {
            items.append(.init(kind: .headline, text: "Aún te estábamos conociendo: \(n) de \(needed) noches."))
        } else {
            items.append(.init(kind: .headline, text: "Ese día no hubo recuperación: no llegó \(cycle.sleepSession == nil ? "la noche" : "la VFC de la noche")."))
        }
        if let strain = cycle.shownStrain {
            var load = "Tu carga fue de \(Format.decimal(strain))"
            if let t = cycle.target {
                let how = switch t.status(of: strain) {
                case .below: "por debajo"
                case .within: "dentro"
                case .above: "por encima"
                }
                load += ", \(how) de tu objetivo (\(Format.decimal(t.low))–\(Format.decimal(t.high)))"
            }
            items.append(.init(kind: .load, text: load + "."))
        }
        return TodayFocus(items: items)
    }

    /// Lo que más explica la recuperación de ese día, en una frase corta y sin punto: «Tu VFC está un 12 % más baja de lo habitual y te han
    /// faltado 1 h 52 min de sueño». `nil` si nada se sale de lo habitual.
    public static func reason(for cycle: CycleMetrics) -> String? {
        guard let zone = cycle.recovery.zone else { return nil }
        // Un día alto se explica por lo que suma y uno bajo, por lo que resta; uno medio, por lo que más pesa.
        let causes = cycle.recovery.components
            .filter { abs($0.z) >= 0.5 && (zone == .medium || ($0.contribution > 0) == (zone == .high)) }
            .sorted { abs($0.contribution) > abs($1.contribution) }
            .compactMap { cause($0, cycle) }
        guard let first = causes.first else { return nil }
        var text = first.text
        // Lo segundo, sin repetir «está» ni «de lo habitual».
        if causes.count > 1 { text += " y " + (first.short == nil ? causes[1].text : causes[1].short ?? causes[1].text) }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    /// Una causa y, si se compara con lo habitual, cómo se dice detrás de otra que también.
    private static func cause(_ c: RecoveryComponent, _ cycle: CycleMetrics) -> (text: String, short: String?)? {
        let isPast = !cycle.isOpen, verb = isPast ? "estaba" : "está"
        func usual(_ what: String, _ difference: String) -> (String, String?) {
            ("\(what) \(verb) \(difference) de lo habitual", "\(what), \(difference)")
        }
        let some = c.nuance(cycle.health)
        switch c.kind {
        case .hrv:
            guard let v = c.value, let b = c.baseline, b > 0, abs(v / b - 1) >= 0.03 else { return nil }
            return usual("tu VFC", "un \(Int((abs(v / b - 1) * 100).rounded()))\(Format.space)% más \(v > b ? "alta" : "baja")")
        case .restingHR:
            guard let v = c.value, let b = c.baseline, abs(v - b) >= 1 else { return nil }
            return usual("tu pulso en reposo", "\(Int(abs(v - b).rounded())) lpm más \(v > b ? "alto" : "bajo")")
        case .respiratoryRate:
            let what = isPast ? "respirabas" : "respiras"
            return ("\(what) \(some)más rápido de lo habitual", "\(what) \(some)más rápido")
        case .skinTemp: return usual("tu temperatura", "\(some)más alta")
        case .spo2: return usual("tu SpO₂", "\(some)más baja")
        case .sleep:
            if c.z > 0 {
                let enough = (c.value ?? 0) >= 98
                return ("\(isPast ? "dormiste" : "has dormido") \(enough ? "lo" : "casi todo lo") que necesitabas", nil)
            }
            guard let s = cycle.sleep, s.need.totalMin - s.asleepMin >= 10 else { return nil }
            return ("te \(isPast ? "faltaron" : "han faltado") \(Format.duration(minutes: s.need.totalMin - s.asleepMin)) de sueño", nil)
        }
    }

    /// Como `CycleMetrics.isWaitingForNight(now:)`, con el minuto del día.
    private static func isWaitingForNight(_ cycle: CycleMetrics, nowMinutes: Int) -> Bool {
        let start = Int(cycle.cycle.start.timeIntervalSince1970) + cycle.cycle.utcOffsetSeconds
        let elapsed = ((nowMinutes - start / 60) % 1440 + 1440) % 1440
        return cycle.isWaitingForNight(now: cycle.cycle.start.addingTimeInterval(Double(elapsed) * 60))
    }

    /// Explicación en lenguaje natural de cada componente de la recuperación (RF-REC-04). `isPast`: la de un día que ya ha terminado.
    public static func explain(_ c: RecoveryComponent, health: HealthCheck? = nil, isPast: Bool = false) -> String {
        DayAnalyzer.componentSentence(c, health: health, isPast: isPast) ?? {
            let verb = isPast ? "estaba" : "está"
            switch c.kind {
            case .respiratoryRate: return "Tu frecuencia respiratoria \(verb) en tu rango habitual."
            case .skinTemp: return "Tu temperatura nocturna \(verb) en tu rango habitual."
            case .spo2: return "Tu SpO₂ \(verb) en tu rango habitual."
            default: return ""
            }
        }()
    }
}

extension RecoveryComponent {
    /// «algo », si se aparta de lo habitual sin salirse del rango que se enseña en Constantes; vacío, si se sale. Con pocas noches todavía
    /// no hay rango, y lo dice la puntuación.
    public func nuance(_ health: HealthCheck?) -> String {
        let vital: VitalKind? = switch kind {
        case .hrv: .hrv
        case .restingHR: .restingHR
        case .respiratoryRate: .respiratoryRate
        case .skinTemp: .skinTemp
        case .spo2: .spo2
        case .sleep: nil
        }
        let isOut = health?.vitals.first { $0.kind == vital }?.outOfRange ?? (abs(z) >= 2)
        return isOut ? "" : "algo "
    }
}

extension TodayRecommendation {
    /// Cuánto se aparta un componente, para debajo de su cifra: «12 % bajo tu media», «85 % de lo que necesitabas». `night`: la VFC de la
    /// noche entera, que es la que se enseña; la recuperación usa la del sueño profundo cuando la hay, y entonces se dice.
    public static func amount(_ c: RecoveryComponent, night: Double? = nil, health: HealthCheck? = nil) -> String? {
        switch c.kind {
        case .hrv:
            guard let v = c.value, let b = c.baseline, b > 0 else { return nil }
            let share = (v / b - 1) * 100
            let text = abs(share) < 3 ? "en tu media" : "\(Format.percent(abs(share))) \(share > 0 ? "sobre" : "bajo") tu media"
            if let night, abs(night - v) >= 0.5 { return "la del sueño profundo, \(text)" }
            return text
        case .restingHR:
            guard let v = c.value, let b = c.baseline else { return nil }
            return abs(v - b) < 1 ? "en tu media" : "\(Int(abs(v - b).rounded()))\(Format.space)lpm \(v > b ? "sobre" : "bajo") tu media"
        case .sleep: return c.value.map { "\(Format.percent($0)) de lo que necesitabas" }
        case .respiratoryRate, .skinTemp: return c.z < -0.5 ? "\(c.nuance(health))alta" : "lo habitual en ti"
        case .spo2: return c.z < -0.5 ? "\(c.nuance(health))baja" : "lo habitual en ti"
        }
    }
}

/// Informe semanal (RF-INF-01), determinista.
public struct WeeklyReport: Codable, Sendable, Hashable {
    public var periodStart: String
    public var periodEnd: String
    public var avgRecovery: Double?
    public var avgStrain: Double?
    public var totalLoad: Double
    public var avgSleepMin: Double?
    public var avgNeedMin: Double?
    public var zoneDays: [String: Int]     // high/medium/low
    public var best: [String]
    public var recommendations: [String]
    public var previousAvgRecovery: Double?
    public var previousAvgStrain: Double?
    public var runs: Int
    public var runDistanceKm: Double
}

public enum WeeklyReportBuilder {
    public static func build(output: MetricsOutput, weekStart: LocalDate) -> WeeklyReport {
        let week = output.cycles.filter { $0.date >= weekStart && $0.date < weekStart.adding(days: 7) }
        let prev = output.cycles.filter { $0.date >= weekStart.adding(days: -7) && $0.date < weekStart }
        let recoveries = week.compactMap { $0.recovery.score.map(Double.init) }
        // Un día sin la pulsera no es un día con carga cero.
        let strains = week.compactMap(\.shownStrain)
        var zones: [String: Int] = ["high": 0, "medium": 0, "low": 0]
        for c in week { if let z = c.recovery.zone { zones[z.rawValue, default: 0] += 1 } }
        let sleeps = week.compactMap(\.sleep)
        var best: [String] = []
        if let top = week.max(by: { ($0.recovery.score ?? -1) < ($1.recovery.score ?? -1) }), let s = top.recovery.score {
            best.append("Mejor recuperación: \(s)\(Format.space)% el \(Format.weekdayName(top.date)).")
        }
        if let longest = sleeps.max(by: { $0.asleepMin < $1.asleepMin }) {
            best.append("Noche más larga: \(Format.duration(minutes: longest.asleepMin)).")
        }
        let runs = week.flatMap(\.activities).filter { $0.activity.kind.isRun }
        let km = runs.compactMap(\.activity.distanceM).reduce(0, +) / 1000
        if !runs.isEmpty { best.append("\(runs.count) carreras, \(Format.decimal(km)) km en total.") }

        var recs: [String] = []
        let avgSleep = Stats.mean(sleeps.map(\.asleepMin))
        let avgNeed = Stats.mean(sleeps.map(\.need.totalMin))
        if let s = avgSleep, let n = avgNeed, s < n - 20 {
            recs.append("Duerme más: te faltaron de media \(Format.duration(minutes: n - s)) por noche.")
        }
        if let c = Stats.mean(sleeps.compactMap(\.consistency)), c < 70 {
            recs.append("Intenta acostarte y levantarte a horas más parecidas (constancia \(Int(c))\(Format.space)%).")
        }
        if (zones["low"] ?? 0) >= 3 { recs.append("Varios días en rojo: reserva un día de descanso completo.") }
        if (zones["high"] ?? 0) >= 4, let s = Stats.mean(strains), s < 10 { recs.append("Te has recuperado bien: hay margen para subir la carga.") }
        if recs.isEmpty, !(recoveries.isEmpty && strains.isEmpty && sleeps.isEmpty) { recs.append("Sigue así: tu semana ha sido equilibrada.") }
        return WeeklyReport(periodStart: weekStart.isoString, periodEnd: weekStart.adding(days: 6).isoString,
                            avgRecovery: Stats.mean(recoveries), avgStrain: Stats.mean(strains),
                            totalLoad: week.reduce(0) { $0 + $1.strain.loadRaw }, avgSleepMin: avgSleep, avgNeedMin: avgNeed,
                            zoneDays: zones, best: best, recommendations: Array(recs.prefix(3)),
                            previousAvgRecovery: Stats.mean(prev.compactMap { $0.recovery.score.map(Double.init) }),
                            previousAvgStrain: Stats.mean(prev.compactMap(\.shownStrain)), runs: runs.count, runDistanceKm: km)
    }

    /// La semana pasada ya está entera. El lunes, el domingo está a medias (su carga es la de la última vez que envió datos) hasta que la
    /// pulsera envía algo esa mañana y se descarga entero: la noche llega antes que el pulso. El martes ya no se espera más. `lastUpload`:
    /// cuándo envió datos la pulsera; `lastDownload`, la última descarga que terminó bien (`nil`, nunca).
    public static func isLastWeekComplete(output: MetricsOutput, lastUpload: Date?, lastDownload: Date?) -> Bool {
        guard let today = output.current else { return false }
        guard today.date.isoWeekday == 1 else { return true }
        func isFromToday(_ date: Date?) -> Bool { date.map { $0 >= today.cycle.start } ?? false }
        return isFromToday(lastDownload) && (today.missingNight != .all || isFromToday(lastUpload))
    }
}

/// Catálogo de preguntas del diario (RF-DIA-01).
public struct JournalQuestion: Codable, Sendable, Hashable, Identifiable {
    public enum AnswerType: String, Codable, Sendable { case yesNo = "bool", number, scale = "scale_1_5" }

    public var key: String
    public var text: String
    public var shortLabel: String
    public var category: String
    public var answerType: AnswerType
    public var enabledByDefault: Bool
    public var id: String { key }
}

public enum JournalCatalog {
    public static let questions: [JournalQuestion] = [
        q("alcohol", "¿Tomaste alcohol?", "alcohol", "Estilo de vida", true),
        q("late_caffeine", "¿Tomaste cafeína después de las 14:00?", "cafeína tarde", "Estilo de vida", true),
        q("late_meal", "¿Cenaste menos de 2 h antes de acostarte?", "cena tardía", "Nutrición", true),
        q("screens_in_bed", "¿Usaste pantallas en la cama?", "pantallas en la cama", "Sueño", true),
        q("work_stress", "¿Tuviste un día estresante en el trabajo?", "estrés laboral", "Salud mental", true),
        q("travel", "¿Viajaste?", "viaje", "Estilo de vida", false),
        q("sick", "¿Te encontrabas mal?", "enfermedad", "Salud", true),
        q("meditation", "¿Meditaste?", "meditación", "Recuperación", false),
        q("stretching", "¿Estiraste o hiciste movilidad?", "estiramientos", "Recuperación", false),
        q("sauna", "¿Fuiste a la sauna?", "sauna", "Recuperación", false),
        q("cold_exposure", "¿Te diste un baño o una ducha fría?", "frío", "Recuperación", false),
        q("supplements", "¿Tomaste suplementos?", "suplementos", "Nutrición", false),
        q("hydration", "¿Bebiste suficiente agua?", "hidratación", "Nutrición", false),
        q("sugar", "¿Tomaste mucho azúcar?", "azúcar", "Nutrición", false),
        q("reading_in_bed", "¿Leíste en papel antes de dormir?", "lectura", "Sueño", false),
        q("nap", "¿Echaste la siesta?", "siesta", "Sueño", false),
        q("shared_bed", "¿Compartiste la cama?", "cama compartida", "Sueño", false),
        q("dark_room", "¿Dormiste a oscuras?", "habitación a oscuras", "Sueño", false),
        q("outdoor_light", "¿Tomaste luz natural por la mañana?", "luz natural", "Estilo de vida", false),
        q("social", "¿Tuviste un plan social?", "plan social", "Salud mental", false),
        q("sex", "¿Tuviste relaciones sexuales?", "relaciones", "Estilo de vida", false),
        q("injury", "¿Tienes alguna molestia o lesión?", "molestia", "Salud", false),
        q("medication", "¿Tomaste medicación?", "medicación", "Salud", false),
        q("late_workout", "¿Entrenaste menos de 2 h antes de acostarte?", "entreno tardío", "Entrenamiento", false),
        q("strength_training", "¿Hiciste fuerza?", "fuerza", "Entrenamiento", false),
        q("big_meal", "¿Comiste mucho?", "comida copiosa", "Nutrición", false),
        q("fasting", "¿Hiciste ayuno?", "ayuno", "Nutrición", false),
        q("nicotine", "¿Consumiste nicotina?", "nicotina", "Estilo de vida", false),
        q("cannabis", "¿Consumiste cannabis?", "cannabis", "Estilo de vida", false),
        JournalQuestion(key: "energy", text: "¿Cuánto crees que te has recuperado? (1–5)", shortLabel: "autoevaluación",
                        category: "Autoevaluación", answerType: .scale, enabledByDefault: true),
    ]

    static func q(_ key: String, _ text: String, _ label: String, _ cat: String, _ on: Bool) -> JournalQuestion {
        JournalQuestion(key: key, text: text, shortLabel: label, category: cat, answerType: .yesNo, enabledByDefault: on)
    }

    public static var labels: [String: String] { Dictionary(questions.map { ($0.key, $0.shortLabel) }, uniquingKeysWith: { a, _ in a }) }
}
