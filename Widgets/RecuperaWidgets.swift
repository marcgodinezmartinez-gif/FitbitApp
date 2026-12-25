import WidgetKit
import SwiftUI
import MetricsKit

// Widgets de inicio y de pantalla de bloqueo (doc. 11 §10). Leen solo la instantánea ligera del App Group.

struct SnapshotEntry: TimelineEntry {
    var date: Date
    var snapshot: WidgetSnapshot
}

enum SnapshotStore {
    static var url: URL? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "RecuperaAppGroup") as? String, !group.contains("$(") else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("widget-snapshot.json")
    }

    static func load() -> WidgetSnapshot? {
        guard let url, let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(WidgetSnapshot.self, from: data)
    }
}

struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry {
        SnapshotEntry(date: Date(), snapshot: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        // Las cifras de ejemplo, solo en la galería.
        completion(context.isPreview ? SnapshotEntry(date: Date(), snapshot: SnapshotStore.load() ?? .placeholder) : entry(at: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let now = Date()
        var entries = [entry(at: now)]
        // A las 04:00 las cifras dejan de ser de hoy: hasta que llegue la noche, sin cifras.
        if let change = SnapshotStore.load()?.expires(), change > now { entries.append(entry(at: change)) }
        // La app recarga los widgets al sincronizar; aquí solo se refresca de vez en cuando.
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(3 * 3600))))
    }

    private func entry(at date: Date) -> SnapshotEntry {
        SnapshotEntry(date: date, snapshot: SnapshotStore.load()?.current(at: date) ?? .empty("Abre Recupera para ver aquí tu día."))
    }
}

/// Elige el dibujo según el tamaño y le pone detrás la luz de la zona; el dibujo está en `Shared/WidgetViews.swift`.
struct HomeWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        let isMedium = family == .systemMedium
        Group {
            if isMedium { WidgetMediumView(snapshot: entry.snapshot) } else { WidgetSmallView(snapshot: entry.snapshot) }
        }
        .containerBackground(for: .widget) {
            WidgetBackground(zone: entry.snapshot.zone, light: isMedium ? WidgetMediumView.light : WidgetSmallView.light)
        }
    }
}

struct LockScreenView: View {
    @Environment(\.widgetFamily) private var family
    let entry: SnapshotEntry

    var body: some View {
        switch family {
        case .accessoryCircular: WidgetCircularView(snapshot: entry.snapshot)
        default: WidgetRectangularView(snapshot: entry.snapshot)
        }
    }
}

struct RingsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RecuperaRings", provider: SnapshotProvider()) { entry in
            HomeWidgetView(entry: entry)
        }
        .configurationDisplayName("Tu día")
        .description("Sueño, recuperación y carga de hoy.")
        .supportedFamilies([.systemSmall, .systemMedium])
        // Los márgenes los pone el dibujo: la esfera se acerca más al borde que el texto.
        .contentMarginsDisabled()
    }
}

struct LockScreenWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RecuperaLock", provider: SnapshotProvider()) { entry in
            LockScreenView(entry: entry)
                .containerBackground(.clear, for: .widget)
        }
        .configurationDisplayName("Recuperación")
        .description("Tu recuperación en la pantalla de bloqueo.")
        .supportedFamilies([.accessoryCircular, .accessoryRectangular])
    }
}

@main
struct RecuperaWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RingsWidget()
        LockScreenWidget()
        WorkoutLiveActivity()
    }
}
