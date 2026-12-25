import ActivityKit
import SwiftUI
import WidgetKit

/// Entrenamiento en curso en la pantalla de bloqueo y la Dynamic Island (RF-WID-03). El dibujo está en `Shared/WidgetViews.swift`.
struct WorkoutLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: WorkoutActivityAttributes.self) { context in
            WidgetWorkoutView(attributes: context.attributes, state: context.state)
                .activityBackgroundTint(WidgetPalette.activityBackground)
                .activitySystemActionForegroundColor(WidgetPalette.activityText)
        } dynamicIsland: { context in
            DynamicIsland {
                // El icono y el nombre, a los lados de la cámara; el cronómetro, a lo ancho debajo, donde cabe en grande.
                DynamicIslandExpandedRegion(.leading) {
                    WidgetWorkoutIcon(symbol: context.attributes.symbolName)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.attributes.kindName)
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(WidgetPalette.activityText)
                        .multilineTextAlignment(.trailing)
                        .lineLimit(2)
                        .minimumScaleFactor(0.8)
                        .frame(minHeight: 36)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 0) {
                        WidgetElapsedText(start: context.state.startedAt, size: 46)
                        WidgetStrainContext(state: context.state)
                    }
                    .padding(.horizontal, 4)
                    .environment(\.colorScheme, .dark)
                }
            } compactLeading: {
                Image(systemName: context.attributes.symbolName)
                    .foregroundStyle(WidgetPalette.activityTint)
            } compactTrailing: {
                WidgetElapsedText(start: context.state.startedAt, size: 15, color: WidgetPalette.activityTint)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 58)
            } minimal: {
                Image(systemName: context.attributes.symbolName)
                    .foregroundStyle(WidgetPalette.activityTint)
            }
            .keylineTint(WidgetPalette.activityTint)
        }
    }
}
