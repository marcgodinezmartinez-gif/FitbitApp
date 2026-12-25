import SwiftUI
import MetricsKit
import Insights

/// Qué día se está viendo y cómo cambiar de día: el título de la pantalla (con los últimos días en su menú), el botón para volver a hoy y
/// deslizar en horizontal. Lo comparten «Hoy» y «Salud».
struct DayNavigation: ViewModifier {
    @Environment(AppModel.self) private var model
    /// El título de la pantalla; si no lo lleva, es el día.
    var title: String? = nil

    private var today: LocalDate { model.output?.current?.date ?? LocalDate(Date(), timeZone: .current) }
    private var shown: LocalDate { model.displayedCycle?.date ?? today }

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                // Deslizar en horizontal para ver otros días (doc. 11 §4).
                DragGesture(minimumDistance: 40).onEnded { value in
                    let dx = value.translation.width, dy = value.translation.height
                    guard abs(dx) > 90, abs(dx) > abs(dy) * 2 else { return }
                    withAnimation(.snappy) { model.shiftDay(dx > 0 ? -1 : 1) }
                }
            )
            .navigationTitle(title ?? Self.name(shown, today: today))
            .navigationSubtitle(subtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarTitleMenu {
                Button("Día anterior", systemImage: "chevron.backward") { withAnimation(.snappy) { model.shiftDay(-1) } }
                Button("Día siguiente", systemImage: "chevron.forward") { withAnimation(.snappy) { model.shiftDay(1) } }
                    .disabled(shown >= today)
                Divider()
                // Una semana que acompaña al día que se ve, como la de «Tu semana».
                let end = min(shown.adding(days: 3), today)
                ForEach(0..<7, id: \.self) { back in
                    let date = end.adding(days: -back)
                    if let cycle = model.output?.cycle(on: date) {
                        Button {
                            withAnimation(.snappy) { model.selectedDate = date == today ? nil : date }
                        } label: {
                            let text = Self.name(date, today: today) + (cycle.recovery.score.map { " · \($0) %" } ?? "")
                            if date == shown { Label(text, systemImage: "checkmark") } else { Text(text) }
                        }
                    }
                }
            }
            .toolbar {
                if !model.isShowingToday {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Hoy") { withAnimation(.snappy) { model.selectedDate = nil } }
                            .accessibilityLabel("Volver a hoy")
                    }
                }
            }
    }

    private var subtitle: String {
        guard model.output != nil else { return model.isSyncing ? "actualizando…" : "" }
        let date = "\(Format.weekdayName(shown)) \(shown.day) \(Format.monthName(shown.month).prefix(3))"
        return (title != nil && shown == today ? "hoy, \(date)" : date) + (model.isSyncing ? " · actualizando…" : "")
    }

    /// «Hoy», «Ayer» o «Martes 22».
    static func name(_ date: LocalDate, today: LocalDate) -> String {
        if date == today { return "Hoy" }
        if date == today.adding(days: -1) { return "Ayer" }
        return "\(Format.weekdayName(date).prefix(1).uppercased())\(Format.weekdayName(date).dropFirst()) \(date.day)"
    }
}

/// La semana de un vistazo: la recuperación de siete días, con la altura, el color y la forma de su zona. Al tocar uno se abre ese día.
struct WeekCard: View {
    @Environment(AppModel.self) private var model

    /// Lo que mide la barra de un 100 %.
    private static let full: CGFloat = 74

    var body: some View {
        if let output = model.output, let today = output.current?.date, let shown = model.displayedCycle?.date {
            // La ventana acompaña al día que se ve (con tres días por delante si los hay) y nunca pasa de hoy.
            let ahead = shown.adding(days: 3)
            let end = ahead <= today ? ahead : today
            let days = (0..<7).map { end.adding(days: $0 - 6) }
            let scores = days.compactMap { output.cycle(on: $0)?.recovery.score }
            Card(padding: 14, spacing: 10) {
                SectionHeader(title: "Tu semana", trailing: scores.isEmpty ? nil : "media \(Format.percent(Double(scores.reduce(0, +)) / Double(scores.count)))")
                    .padding(.horizontal, 4)
                HStack(spacing: 0) {
                    ForEach(days, id: \.self) { date in
                        column(date, cycle: output.cycle(on: date), selected: date == shown, today: today)
                    }
                }
            }
            // Las barras no crecen con la letra: con la más grande, las cifras de los siete días no cabrían.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
    }

    private func column(_ date: LocalDate, cycle: CycleMetrics?, selected: Bool, today: LocalDate) -> some View {
        let score = cycle?.recovery.score, zone = cycle?.recovery.zone
        let color = Palette.recovery(zone)
        return Button {
            withAnimation(.snappy) { model.selectedDate = date == today ? nil : date }
            Haptics.selection()
        } label: {
            VStack(spacing: 8) {
                VStack(spacing: 3) {
                    Text(score.map { "\($0)" } ?? "—").metric(15, .semibold).foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                    if let zone, let score {
                        Image(systemName: zone.symbol).font(.system(size: 11, weight: .bold)).foregroundStyle(color)
                        Capsule().fill(color.opacity(selected ? 1 : 0.6)).frame(width: 3, height: Swift.max(4, Self.full * CGFloat(score) / 100))
                    } else {
                        Circle().strokeBorder(Palette.textSecondary.opacity(0.5), lineWidth: 1.5).frame(width: 8, height: 8)
                    }
                }
                .frame(height: Self.full + 40, alignment: .bottom)
                VStack(spacing: 1) {
                    Text(Format.weekdayName(date).prefix(1).uppercased()).font(.footnote.weight(.semibold)).foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                    Text("\(date.day)").font(.caption).monospacedDigit().foregroundStyle(selected ? Palette.textPrimary : Palette.textSecondary)
                }
            }
            .lineLimit(1)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity)
            .background(selected ? Palette.nested : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(cycle == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(Format.weekdayName(date)) \(date.day)")
        .accessibilityValue(score.map { "recuperación \($0) %" } ?? "sin datos")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
