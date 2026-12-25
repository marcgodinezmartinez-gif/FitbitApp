import SwiftUI
import MetricsKit
import Insights
import RunKit

/// La semana de carreras en una esfera: los km en las marcas y las sesiones del plan en el bisel. A los lados, tu carrera objetivo.
struct RunWeekDial: View {
    let runs: RunsModel
    @Environment(AppModel.self) private var model

    var body: some View {
        let week = runs.history.weeks(count: 1, today: runs.today).last
        let done = (week?.distanceM ?? 0) / 1000
        let sessions = (runs.plan?.week(containing: runs.today)?.sessions ?? []).sorted { $0.date < $1.date }
        let goal = goalKm(sessions)
        DialStage(color: Palette.strain, bottomLeading: countdown ?? runsNote(week?.runs ?? 0), bottomTrailing: prediction ?? streak, side: 300) {
            Dial(progress: goal.map { done / $0 } ?? 0, color: Palette.strain, ticks: 160, major: 20, bezel: bezel(sessions, total: goal ?? 1)) { u in
                DialCenter(title: "Esta semana", value: done, format: { Format.decimal($0) }, suffix: "km", unit: u, size: 104) {
                    Text(goal.map { sessions.isEmpty ? "sueles hacer \(Format.decimal($0, digits: 0))" : "de \(Format.decimal($0, digits: 0)) km" } ?? "")
                        .font(.system(size: max(13, 18 * u), weight: .semibold))
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// Lo que toca esta semana según el plan; sin plan, lo que sueles hacer (la media de las cuatro últimas).
    private func goalKm(_ sessions: [PlannedSession]) -> Double? {
        let planned = sessions.reduce(0) { $0 + $1.workout.estimatedMeters } / 1000
        if planned > 0 { return planned }
        let closed = runs.history.weeks(count: 5, today: runs.today).dropLast().map { $0.distanceM / 1000 }.filter { $0 > 0 }
        return Stats.mean(Array(closed))
    }

    /// Un tramo por sesión, tan largo como sus km, con la inicial de su día. Hechas, encendidas.
    private func bezel(_ sessions: [PlannedSession], total: Double) -> [DialArc] {
        let days = runs.runDays(model: model)
        var from = 0.0
        var arcs: [DialArc] = []
        for s in sessions {
            let to = min(1, from + s.workout.estimatedMeters / 1000 / total)
            var isDone = false
            switch runs.status(of: s, runs: days) {
            case .done, .partial: isDone = true
            case .missed, .today, .upcoming: break
            }
            arcs.append(DialArc(range: from...max(from, to), color: isDone ? Palette.strain : Palette.textSecondary, isOn: isDone,
                                mark: .letter(["L", "M", "X", "J", "V", "S", "D"][s.date.isoWeekday - 1])))
            from = max(from, to)
        }
        return arcs
    }

    // MARK: A los lados: tu carrera objetivo o, sin ella, tu constancia

    private var countdown: DialNote? {
        guard let goal = runs.goal else { return nil }
        let days = LocalDate(goal.date, utcOffsetSeconds: runs.offset).days(since: runs.today)
        return days >= 0 ? DialNote(value: days == 0 ? "Hoy" : RunFormat.count(days, "día", "días"), caption: "para tu carrera") : nil
    }

    private var prediction: DialNote? {
        guard countdown != nil, let seconds = runs.goalPrediction?.totalSeconds else { return nil }
        return DialNote(value: RunFormat.time(seconds), caption: "hoy harías")
    }

    private func runsNote(_ count: Int) -> DialNote { DialNote(value: "\(count)", caption: count == 1 ? "carrera" : "carreras") }

    private var streak: DialNote? {
        let weeks = runs.history.weekStreak(today: runs.today)
        return weeks > 1 ? DialNote(value: "\(weeks) sem.", caption: "seguidas") : nil
    }
}
