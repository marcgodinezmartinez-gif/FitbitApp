import Foundation
import MetricsKit

/// Formato de cifras en español (guía de redacción del doc. 11 §11).
public enum Format {
    /// Un nombre dentro de una frase: «temperatura», pero «FC en reposo», «SpO₂» o «HIIT».
    public static func inSentence(_ name: String) -> String {
        guard let first = name.first, !name.prefix(while: { !$0.isWhitespace }).dropFirst().contains(where: \.isUppercase) else { return name }
        return first.lowercased() + name.dropFirst()
    }

    /// Al principio de una línea: «Estilo de vida». (`capitalized` pone en mayúscula todas las palabras, y en español no se hace.)
    public static func sentenceStart(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }

    /// «a», «a y b», «a, b y c».
    public static func list(_ items: [String]) -> String {
        items.count < 2 ? items.joined() : items.dropLast().joined(separator: ", ") + " y " + items[items.count - 1]
    }

    /// El espacio que no se parte: una cifra y su unidad van siempre en la misma línea.
    public static let space = "\u{00A0}"

    public static func duration(minutes: Double) -> String {
        let total = Int(minutes.rounded())
        let h = total / 60, m = total % 60
        if h == 0 { return "\(m)\(space)min" }
        return m == 0 ? "\(h)\(space)h" : "\(h)\(space)h\(space)\(m)\(space)min"
    }

    /// Hora del día a partir de minutos desde medianoche (admite valores negativos o > 1440).
    public static func clock(minutes: Int) -> String {
        let m = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", m / 60, m % 60)
    }

    public static func clock(_ date: Date, utcOffsetSeconds: Int) -> String {
        let secs = Int(date.timeIntervalSince1970) + utcOffsetSeconds
        return clock(minutes: ((secs % 86_400) + 86_400) % 86_400 / 60)
    }

    /// Ritmo «5:12» a partir de segundos por km.
    public static func pace(secondsPerKm: Double) -> String {
        let s = Int(secondsPerKm.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    /// Tiempo de carrera: «24:05» o «1:31:35».
    public static func raceTime(seconds: Double) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    /// Entero con separador de miles a la española («12.345»; con cuatro cifras, sin separador: «4321»).
    public static func thousands(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: v.rounded())) ?? "\(Int(v.rounded()))"
    }

    public static func decimal(_ v: Double, digits: Int = 1) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "es_ES")
        f.minimumFractionDigits = digits
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: v)) ?? String(format: "%.\(digits)f", v)
    }

    public static func km(_ meters: Double) -> String { decimal(meters / 1000, digits: 1) + space + "km" }

    public static func percent(_ v: Double) -> String { "\(Int(v.rounded()))\(space)%" }

    public static func signed(_ v: Double, digits: Int = 0) -> String {
        let s = digits == 0 ? "\(Int(abs(v).rounded()))" : decimal(abs(v), digits: digits)
        return (v >= 0 ? "+" : "−") + s
    }

    public static func weekdayName(_ d: LocalDate) -> String {
        ["lunes", "martes", "miércoles", "jueves", "viernes", "sábado", "domingo"][d.isoWeekday - 1]
    }

    /// «X» para el miércoles, que si no se confunde con el martes.
    public static func weekdayLetter(_ d: LocalDate) -> String { ["L", "M", "X", "J", "V", "S", "D"][d.isoWeekday - 1] }

    public static func monthName(_ m: Int) -> String {
        ["enero", "febrero", "marzo", "abril", "mayo", "junio", "julio", "agosto", "septiembre", "octubre", "noviembre", "diciembre"][max(0, min(11, m - 1))]
    }

    /// De cuándo es un dato, visto desde `today`: «de ayer», «del lunes», «del 3 de diciembre».
    public static func when(_ d: LocalDate, today: LocalDate) -> String {
        switch today.days(since: d) {
        case 0: return "de hoy"
        case 1: return "de ayer"
        case 2...6: return "del \(weekdayName(d))"
        default: return "del \(dayMonth(d))"
        }
    }

    /// «3 de diciembre».
    public static func dayMonth(_ d: LocalDate) -> String { "\(d.day) de \(monthName(d.month))" }

    public static func longDate(_ d: LocalDate) -> String {
        "\(sentenceStart(weekdayName(d))) \(dayMonth(d))"
    }
}
