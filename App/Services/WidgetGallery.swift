import SwiftUI
import UIKit
import WidgetKit
import MetricsKit

/// Solo para las capturas automáticas («widgets»): cada widget a su tamaño real en un iPhone 17 Pro, en la pantalla de inicio oscura, clara y
/// teñida, y la de bloqueo con un entreno en curso. El dibujo es el mismo que usan los widgets (`Shared/WidgetViews.swift`).
struct WidgetGallery: View {
    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                HomeExamples(name: "Inicio, tema oscuro", wallpaper: [0x22304F, 0x2B1B33])
                    .environment(\.colorScheme, .dark)
                HomeExamples(name: "Inicio, tema claro", wallpaper: [0xC9DCF5, 0xF3DCCD])
                    .environment(\.colorScheme, .light)
                HomeExamples(name: "Inicio, teñido o transparente", wallpaper: [0x2F5D48, 0x14323B])
                    .environment(\.colorScheme, .dark)
                    .environment(\.widgetRenderingMode, .accented)
                LockExamples(name: "Pantalla de bloqueo", wallpaper: [0x3A4668, 0x6B4A5E])
                    .environment(\.colorScheme, .dark)
            }
        }
        .screenBackground()
    }
}

private extension WidgetSnapshot {
    /// Lo que queda a las 04:00, con las cifras ya caducadas.
    static let waiting = WidgetSnapshot.placeholder.current(at: .distantFuture)

    /// El día con más texto: cifras largas, el objetivo pasado y tarde para acostarse.
    static let long = WidgetSnapshot(date: "2026-09-29", updatedAt: Date(timeIntervalSince1970: 1_790_000_000), sleepPerformance: 100, recovery: 55,
                                     recoveryZone: "medium", strain: 16.2, targetLow: 9, targetHigh: 12,
                                     recommendation: "Día para mantener. Has superado tu objetivo: prioriza descansar. "
                                         + "Lo ideal era acostarte a las 23:10: acuéstate en cuanto puedas.",
                                     bedtime: "23:10")

    /// Mientras se calibra: hay noche y carga, pero todavía no recuperación.
    static let learning = WidgetSnapshot(date: "2026-09-29", updatedAt: Date(timeIntervalSince1970: 1_790_000_000), sleepPerformance: 81,
                                         recovery: nil, recoveryZone: nil, strain: 6.1, targetLow: nil, targetHigh: nil,
                                         recommendation: "Estamos conociendo tu cuerpo: 2 de 4 noches. Acuéstate a las 23:10.", bedtime: "23:10")

    /// Con las cifras de la pantalla de bloqueo a la vista u ocultas.
    func onLockScreen(showsValues: Bool) -> WidgetSnapshot {
        var copy = self
        copy.showValuesOnLockScreen = showsValues
        return copy
    }
}

/// Un trozo de fondo de pantalla con su nombre arriba.
private struct Wallpaper<Content: View>: View {
    var name: String
    var colors: [UInt32]
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 24) {
            Text(name).font(.footnote.weight(.semibold)).foregroundStyle(Palette.textPrimary)
            content
        }
        .padding(.vertical, 24)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: colors.map { Color(uiColor: UIColor(hex: $0)) }, startPoint: .topLeading, endPoint: .bottomTrailing))
    }
}

private struct HomeExamples: View {
    var name: String
    var wallpaper: [UInt32]
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        Wallpaper(name: name, colors: wallpaper) {
            HStack(spacing: 24) {
                small(.placeholder)
                small(.waiting)
            }
            medium(.placeholder)
            medium(.long)
            medium(.learning)
            medium(.waiting)
        }
    }

    private func small(_ snapshot: WidgetSnapshot) -> some View {
        home(WidgetSmallView(snapshot: snapshot), width: 170, snapshot: snapshot, light: WidgetSmallView.light)
    }

    private func medium(_ snapshot: WidgetSnapshot) -> some View {
        home(WidgetMediumView(snapshot: snapshot), width: 364, snapshot: snapshot, light: WidgetMediumView.light)
    }

    private func home(_ widget: some View, width: CGFloat, snapshot: WidgetSnapshot, light: UnitPoint) -> some View {
        widget
            .frame(width: width, height: 170)
            .background {
                // Teñido o transparente, el fondo lo pone iOS: aquí, un cristal parecido.
                if mode == .fullColor { WidgetBackground(zone: snapshot.zone, light: light) } else { Palette.textPrimary.opacity(0.14) }
            }
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}

private struct LockExamples: View {
    var name: String
    var wallpaper: [UInt32]

    var body: some View {
        Wallpaper(name: name, colors: wallpaper) {
            VStack(spacing: 20) {
                HStack(spacing: 20) {
                    circular(.placeholder, showsValues: true)
                    circular(.placeholder, showsValues: false)
                    rectangular(.placeholder, showsValues: true)
                }
                HStack(spacing: 20) {
                    circular(.long, showsValues: true)
                    circular(.waiting, showsValues: true)
                    rectangular(.placeholder, showsValues: false)
                }
                HStack(spacing: 20) {
                    rectangular(.waiting, showsValues: true)
                    rectangular(.learning, showsValues: false)
                }
            }
            .environment(\.widgetRenderingMode, .vibrant)
            workout(.running)
            workout(.trailRunning)
        }
    }

    private func circular(_ snapshot: WidgetSnapshot, showsValues: Bool) -> some View {
        WidgetCircularView(snapshot: snapshot.onLockScreen(showsValues: showsValues)).frame(width: 76, height: 76)
    }

    private func rectangular(_ snapshot: WidgetSnapshot, showsValues: Bool) -> some View {
        WidgetRectangularView(snapshot: snapshot.onLockScreen(showsValues: showsValues)).frame(width: 172, height: 76)
    }

    private func workout(_ kind: ActivityKind) -> some View {
        let attributes = WorkoutActivityAttributes(kindName: kind.displayName, symbolName: kind.symbolName)
        let start = Date().addingTimeInterval(-1476)
        return WidgetWorkoutView(attributes: attributes, state: .init(startedAt: start, dayStrain: 8.4, targetLow: 12, targetHigh: 15))
            .frame(width: 371)
            .background(WidgetPalette.activityBackground, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}
