import Foundation
import MetricsKit

/// Recomendación corta de la pantalla Hoy (plantillas deterministas, F1–F2).
public enum TodayRecommendation {
    /// `nowMinutes`: minuto del día local; si la hora de acostarse ya ha pasado, se dice que es hora de dormir.
    public static func text(for cycle: CycleMetrics, bedtime: BedtimePlan?, nowMinutes: Int? = nil) -> String {
        guard cycle.isOpen else { return pastText(cycle) }
        // Sin la noche no hay nada que aconsejar todavía: lo único útil es saber cómo traerla.
        let waiting = nowMinutes.map { isWaitingForNight(cycle, nowMinutes: $0) }
        if cycle.missingNight == .all, waiting == true {
            return "Aún no ha llegado tu noche: abre Google Health para que la pulsera la envíe."
        }
        var parts: [String] = []
        switch cycle.recovery.zone {
        case .high?: parts.append("Buen día para apretar.")
        case .medium?: parts.append("Día para mantener.")
        case .low?: parts.append("Hoy toca recuperar.")
        case nil:
            if case .calibrating(let n, let needed) = cycle.recovery.status {
                parts.append("Estamos conociendo tu cuerpo: \(n) de \(needed) noches.")
            } else if cycle.missingNight == .vitals {
                parts.append(waiting == false ? "Hoy no hay recuperación: no ha llegado la VFC de la noche."
                    : "Tu sueño ya está; faltan la VFC y el pulso de la noche para tu recuperación.")
            } else {
                parts.append("Hoy no hay recuperación.")
            }
        }
        if let t = cycle.target {
            switch cycle.targetStatus {
            case .below, nil: parts.append("Objetivo de carga \(Format.decimal(t.low, digits: 0))–\(Format.decimal(t.high, digits: 0)).")
            case .within: parts.append("Ya estás en tu objetivo de carga.")
            case .above: parts.append("Has superado tu objetivo: prioriza descansar.")
            }
        }
        if let bedtime {
            if let nowMinutes, bedtime.hasPassed(nowMinutes: nowMinutes) {
                parts.append("Lo ideal era acostarte a las \(Format.clock(minutes: bedtime.minutes)): acuéstate en cuanto puedas.")
            } else {
                parts.append("Acuéstate a las \(Format.clock(minutes: bedtime.minutes)).")
            }
        }
        return parts.joined(separator: " ")
    }

    /// De un día que ya ha terminado se cuenta cómo fue: ni consejos, ni «hoy», ni «esta noche».
    private static func pastText(_ cycle: CycleMetrics) -> String {
        var parts: [String] = []
        if let zone = cycle.recovery.zone {
            parts.append("Recuperación \(zone.label.lowercased()).")
        } else if case .calibrating(let n, let needed) = cycle.recovery.status {
            parts.append("Aún te estábamos conociendo: \(n) de \(needed) noches.")
        } else {
            parts.append("Ese día no hubo recuperación: no llegó \(cycle.sleepSession == nil ? "la noche" : "la VFC de la noche").")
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
            parts.append(load + ".")
        }
        return parts.joined(separator: " ")
    }

    /// Como `CycleMetrics.isWaitingForNight(now:)`, con el minuto del día.
    private static func isWaitingForNight(_ cycle: CycleMetrics, nowMinutes: Int) -> Bool {
        let start = Int(cycle.cycle.start.timeIntervalSince1970) + cycle.cycle.utcOffsetSeconds
        let elapsed = ((nowMinutes - start / 60) % 1440 + 1440) % 1440
        return cycle.isWaitingForNight(now: cycle.cycle.start.addingTimeInterval(Double(elapsed) * 60))
    }

    /// Explicación en lenguaje natural de cada componente de la recuperación (RF-REC-04). `isPast`: la de un día que ya ha terminado.
    public static func explain(_ c: RecoveryComponent, isPast: Bool = false) -> String {
        DayAnalyzer.componentSentence(c, isPast: isPast) ?? {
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
            best.append("Mejor recuperación: \(s) % el \(Format.weekdayName(top.date)).")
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
            recs.append("Intenta acostarte y levantarte a horas más parecidas (constancia \(Int(c)) %).")
        }
        if (zones["low"] ?? 0) >= 3 { recs.append("Varios días en rojo: reserva un día de descanso completo.") }
        if (zones["high"] ?? 0) >= 4, let s = Stats.mean(strains), s < 10 { recs.append("Te has recuperado bien: hay margen para subir la carga.") }
        if recs.isEmpty { recs.append("Sigue así: tu semana ha sido equilibrada.") }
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
        q("sick", "¿Te sentías enfermo?", "enfermedad", "Salud", true),
        q("meditation", "¿Meditaste?", "meditación", "Recuperación", false),
        q("stretching", "¿Estiraste o hiciste movilidad?", "estiramientos", "Recuperación", false),
        q("sauna", "¿Fuiste a la sauna?", "sauna", "Recuperación", false),
        q("cold_exposure", "¿Te diste un baño o una ducha fría?", "frío", "Recuperación", false),
        q("supplements", "¿Tomaste suplementos?", "suplementos", "Nutrición", false),
        q("hydration", "¿Bebiste suficiente agua?", "hidratación", "Nutrición", false),
        q("sugar", "¿Tomaste mucho azúcar?", "azúcar", "Nutrición", false),
        q("reading_in_bed", "¿Leíste en papel antes de dormir?", "lectura", "Sueño", false),
        q("nap", "¿Echaste la siesta?", "siesta", "Sueño", false),
        q("shared_bed", "¿Dormiste acompañado?", "cama compartida", "Sueño", false),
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
        JournalQuestion(key: "energy", text: "¿Cómo de recuperado te sientes? (1–5)", shortLabel: "autoevaluación",
                        category: "Autoevaluación", answerType: .scale, enabledByDefault: true),
    ]

    static func q(_ key: String, _ text: String, _ label: String, _ cat: String, _ on: Bool) -> JournalQuestion {
        JournalQuestion(key: key, text: text, shortLabel: label, category: cat, answerType: .yesNo, enabledByDefault: on)
    }

    public static var labels: [String: String] { Dictionary(questions.map { ($0.key, $0.shortLabel) }, uniquingKeysWith: { a, _ in a }) }
}
