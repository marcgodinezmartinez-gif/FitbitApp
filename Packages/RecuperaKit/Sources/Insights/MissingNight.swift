import Foundation
import MetricsKit

/// Lo que cuenta «Hoy» mientras falta la noche: qué pasa y qué se puede hacer.
public struct MissingNightNote: Sendable, Hashable {
    public var title: String
    public var message: String
    /// Abrir Google Health hace que la pulsera envíe sus datos.
    public var offersGoogleHealth: Bool
    /// Google aún no ha contestado si la tiene.
    public var isSearching = false

    /// `lastUpload`: cuándo envió datos la pulsera por última vez. `searching`: se espera la noche y Google aún no ha contestado, así que no
    /// se sabe si falta de verdad. `nil` si no falta nada.
    public static func make(for cycle: CycleMetrics, lastUpload: Date?, searching: Bool = false, now: Date,
                            utcOffsetSeconds: Int) -> MissingNightNote? {
        guard let missing = cycle.missingNight else { return nil }
        let waiting = cycle.isWaitingForNight(now: now)
        if searching {
            return MissingNightNote(title: missing == .all ? "Buscando tu noche…" : "Buscando lo que falta de tu noche…",
                                    message: "Preguntando a Google si ya la tiene.", offersGoogleHealth: false, isSearching: true)
        }
        switch missing {
        case .vitals:
            return MissingNightNote(title: waiting ? "Falta lo último de tu noche" : "Sin recuperación hoy",
                                    message: waiting
                                        ? "Tu sueño ya está. La VFC y el pulso en reposo suelen llegar unos minutos después, y con ellos tu recuperación."
                                        : "Ha llegado tu sueño, pero no la VFC de la noche. Si al final llega, tu recuperación aparecerá aquí.",
                                    offersGoogleHealth: false)
        case .all where !waiting:
            return MissingNightNote(title: "Hoy no ha llegado tu noche",
                                    message: "Si dormiste con la pulsera, abre Google Health para que la envíe. Si no la llevabas, hoy no hay recuperación.",
                                    offersGoogleHealth: true)
        case .all:
            // Si ya ha enviado algo esta mañana, lo que falta es que Google termine de calcular el sueño.
            if let lastUpload, lastUpload >= cycle.cycle.start.addingTimeInterval(3600), now.timeIntervalSince(lastUpload) < 3600 {
                return MissingNightNote(title: "Aún no ha llegado tu noche",
                                        message: "La pulsera ha enviado datos a las \(Format.clock(lastUpload, utcOffsetSeconds: utcOffsetSeconds)), pero el sueño todavía no está. Suele tardar unos minutos y aparecerá aquí solo.",
                                        offersGoogleHealth: true)
            }
            let last = lastUpload.map { "La pulsera envió datos por última vez \(moment($0, now: now, utcOffsetSeconds: utcOffsetSeconds)). " } ?? ""
            return MissingNightNote(title: "Aún no ha llegado tu noche",
                                    message: last + "Abre Google Health para que envíe la noche y vuelve: aparecerá aquí sola.", offersGoogleHealth: true)
        }
    }

    /// «a las 7:45», «ayer a las 23:10», «el lunes a las 8:02», «el 3 de diciembre».
    static func moment(_ date: Date, now: Date, utcOffsetSeconds: Int) -> String {
        let day = LocalDate(date, utcOffsetSeconds: utcOffsetSeconds)
        let clock = "a las \(Format.clock(date, utcOffsetSeconds: utcOffsetSeconds))"
        switch LocalDate(now, utcOffsetSeconds: utcOffsetSeconds).days(since: day) {
        case ...0: return clock
        case 1: return "ayer \(clock)"
        case 2...6: return "el \(Format.weekdayName(day)) \(clock)"
        default: return "el \(day.day) de \(Format.monthName(day.month))"
        }
    }
}
