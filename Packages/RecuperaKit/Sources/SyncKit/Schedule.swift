import Foundation

/// Cuándo pedir a iOS las tareas en segundo plano. El momento exacto lo decide él.
public enum BackgroundSchedule {
    /// El refresco de la mañana: 20 min después de tu hora habitual de despertar. Si a esa hora falta la noche, media hora después de cada
    /// intento, para que llegue sola aunque no abras la app; antes de esa hora aún estás durmiendo y no hay nada que buscar.
    public static func nextRefresh(now: Date, usualWakeMinutes: Int, waitingForNight: Bool, calendar: Calendar = .current) -> Date {
        let morning = calendar.startOfDay(for: now).addingTimeInterval(TimeInterval((usualWakeMinutes + 20) * 60))
        if waitingForNight { return max(morning, now.addingTimeInterval(30 * 60)) }
        return morning > now ? morning : morning.addingTimeInterval(86_400)
    }

    /// La próxima vez que sean esas horas y minutos (en minutos desde medianoche).
    public static func next(minutes: Int, after now: Date, calendar: Calendar = .current) -> Date {
        let today = calendar.startOfDay(for: now).addingTimeInterval(TimeInterval(minutes * 60))
        return today > now ? today : today.addingTimeInterval(86_400)
    }
}
