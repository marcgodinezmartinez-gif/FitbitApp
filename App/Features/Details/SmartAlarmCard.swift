import SwiftUI
import MetricsKit
import Insights

/// «Alarma por necesidad cumplida» (RF-SUE-12): al acostarte se calcula cuándo habrás dormido lo que necesitas y la alarma del
/// iPhone suena entonces, dentro de tu ventana de despertar. No hay fases en tiempo real ni vibración de la pulsera.
struct SmartAlarmCard: View {
    @Environment(AppModel.self) private var model
    @State private var scheduled: Date? = SleepAlarm.scheduledDate
    @State private var error: String?
    @State private var working = false

    var body: some View {
        Card(spacing: 14) {
            SectionHeader(title: "Alarma inteligente", trailing: "en el iPhone", symbol: "alarm.fill", tint: Palette.sleep)
            if let scheduled {
                AdaptiveRow(alignment: .bottom) {
                    time("Sonará a las", scheduled)
                    Spacer(minLength: 8)
                    Button("Cancelar", role: .destructive) {
                        SleepAlarm.cancel()
                        withAnimation(.snappy) { self.scheduled = nil }
                    }
                    .buttonStyle(.bordered)
                }
                Text("Suena aunque el iPhone esté en silencio.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            } else if let plan = plan(bedtime: Date()) {
                time("Si te acuestas ahora, sonaría a las", plan.alarm)
                Text(plan.needMet ? "Habrás dormido lo que necesitas. Suena aunque el iPhone esté en silencio."
                     : "Es el final de tu ventana: no te da tiempo a dormir lo que necesitas. Suena aunque el iPhone esté en silencio.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                Button {
                    Task { await schedule() }
                } label: {
                    Label("Me voy a dormir", systemImage: "moon.zzz.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.primary)
                .controlSize(.large)
                .disabled(working || model.settings.demoMode)
                if model.settings.demoMode {
                    Text("En el modo demostración no se programa ninguna alarma.").font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            } else {
                Text("Suena cuando hayas dormido lo que necesitas, dentro de tu ventana. Para calcularlo hace falta al menos una noche con datos.")
                    .fixedSize(horizontal: false, vertical: true).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            RowDivider()
            Stepper(value: Binding(get: { model.settings.smartAlarmWindowMin }, set: { v in model.updateSettings { $0.smartAlarmWindowMin = v } }), in: 15...90, step: 15) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Ventana de \(model.settings.smartAlarmWindowMin) min")
                    Text("Puede sonar antes de las \(Format.clock(minutes: model.displayProfile.usualWakeMinutes))").font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            }
            .font(.subheadline)
            if let error { Text(error).font(.footnote).foregroundStyle(Palette.recoveryLow) }
        }
        .onAppear { scheduled = SleepAlarm.scheduledDate }
    }

    /// Ventana de despertar: la próxima hora habitual de despertar (al menos 1 h después de acostarse) y los minutos elegidos antes.
    private func plan(bedtime: Date) -> SmartAlarmPlan? {
        guard let output = model.output, let need = output.tonightNeed else { return nil }
        let wake = model.displayProfile.usualWakeMinutes
        guard var end = Calendar.current.date(bySettingHour: wake / 60, minute: wake % 60, second: 0, of: bedtime) else { return nil }
        if end <= bedtime.addingTimeInterval(3600) {
            // Día siguiente a la misma hora de reloj (correcto también en las noches de cambio de hora).
            guard let next = Calendar.current.date(byAdding: .day, value: 1, to: end) else { return nil }
            end = next
        }
        let start = end.addingTimeInterval(-Double(model.settings.smartAlarmWindowMin) * 60)
        return SleepCalculator.smartAlarm(bedtime: bedtime, needMin: need.totalMin, goal: model.settings.sleepGoal,
                                          usualEfficiency: output.usualEfficiency,
                                          usualLatency: output.usualLatency, windowStart: start, windowEnd: end, params: .default)
    }

    private func time(_ caption: String, _ date: Date) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(caption).font(.footnote).foregroundStyle(Palette.textSecondary)
            Text(clock(date)).metric(40, .semibold).contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
    }

    private func clock(_ date: Date) -> String {
        Format.clock(date, utcOffsetSeconds: TimeZone.current.secondsFromGMT(for: date))
    }

    private func schedule() async {
        guard let p = plan(bedtime: Date()) else { return }
        working = true
        defer { working = false }
        do {
            try await SleepAlarm.schedule(at: p.alarm)
            scheduled = p.alarm
            error = nil
            Haptics.success()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
