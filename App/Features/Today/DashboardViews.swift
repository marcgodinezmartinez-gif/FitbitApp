import SwiftUI
import MetricsKit
import Insights

/// «Mi panel»: tarjetas de métricas elegibles y reordenables; cada una abre su tendencia (doc. 11 §4).
struct DashboardSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    let date: LocalDate
    @State private var editing = false

    var body: some View {
        let metrics = DayMetric.dashboard(model.settings.dashboardMetrics)
        let cycles = model.output?.cycles ?? []
        // Con letra muy grande, una por fila: dos no caben.
        let columns = Array(repeating: GridItem(.flexible(), spacing: Metrics.gap), count: typeSize.isAccessibilitySize ? 1 : 2)
        VStack(alignment: .leading, spacing: Metrics.gap) {
            SectionTitle(title: "Mi panel") {
                Button("Editar") { editing = true }.fontWeight(.semibold).foregroundStyle(Palette.accent)
            }
            if metrics.isEmpty {
                Button { editing = true } label: {
                    Card { CardLinkLabel(title: "Elige qué quieres ver aquí", symbol: "square.grid.2x2") }
                }
                .buttonStyle(.pressable)
            }
            LazyVGrid(columns: columns, spacing: Metrics.gap) {
                ForEach(metrics) { m in
                    NavigationLink(value: DetailRoute.trend(m)) {
                        DashboardTile(summary: MetricSummary.build(m, cycles: cycles, until: date), date: date, today: cycles.last?.date ?? date)
                    }
                    .buttonStyle(.pressable)
                    .zoomSource(.trend(m))
                }
            }
        }
        .sheet(isPresented: $editing) { DashboardEditor() }
    }
}

struct DashboardTile: View {
    let summary: MetricSummary
    /// El día que se ve: si no tiene ese dato, se enseña el último y se dice de cuándo es.
    let date: LocalDate
    /// Desde hoy: «de ayer» es la víspera de hoy, no la del día que se mira.
    let today: LocalDate

    var body: some View {
        let m = summary.metric
        VStack(alignment: .leading, spacing: 4) {
            Text(m.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary).lineLimit(1).minimumScaleFactor(0.8)
            if m == .sleep {
                Quantity(minutes: summary.latest.map { $0 * 60 }, size: 26, weight: .semibold)
            } else {
                // «Pasos» ya lo dice el título.
                Quantity(summary.latest.map { m.formatted($0) }, unit: m == .steps || m.unit.isEmpty ? nil : m.unit, size: 26, weight: .semibold)
            }
            Sparkline(values: summary.last7, color: m.color, bars: m.isCumulative, usual: m.isCumulative ? nil : summary.usual,
                      barColor: m == .recovery ? { Palette.recovery(score: Int($0.rounded())) } : nil)
                .frame(height: 34)
                .padding(.vertical, 4)
            Text(deltaText).font(.caption).monospacedDigit().foregroundStyle(deltaColor).lineLimit(1).minimumScaleFactor(0.8)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(CardBackground(radius: 22))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private var deltaText: String {
        if let latest = summary.latestDate, latest != date { return Format.when(latest, today: today) }
        if summary.inProgress { return "hoy, en curso" }
        guard let d = summary.delta else { return "sin referencia aún" }
        let m = summary.metric
        if summary.isLikeUsual { return "como siempre" }
        if m == .sleep { return "\(d < 0 ? "−" : "+")\(Format.duration(minutes: abs(d) * 60)) que de costumbre" }
        let amount = m == .steps ? (d < 0 ? "−" : "+") + Format.thousands(abs(d)) : Format.signed(d, digits: m.digits)
        return "\(amount)\(m.unit.isEmpty || m == .steps ? "" : Format.space + m.unit) que de costumbre"
    }

    private var deltaColor: Color {
        if summary.inProgress || summary.latestDate != date { return Palette.textSecondary }
        switch summary.isImprovement {
        case true?: return Palette.recoveryHigh
        case false?: return Palette.recoveryMedium
        case nil: return Palette.textSecondary
        }
    }
}

/// Elegir y ordenar las tarjetas de «Mi panel».
struct DashboardEditor: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var selected: [DayMetric] = []

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(selected) { m in
                        Label(m.title, systemImage: m.symbolName)
                    }
                    .onMove { selected.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { selected.remove(atOffsets: $0) }
                } header: {
                    Text("En tu panel")
                } footer: {
                    Text("Arrastra para ordenar. Cada tarjeta abre la tendencia de su métrica.")
                }
                .listRowBackground(Palette.surface)
                Section("Añadir") {
                    ForEach(DayMetric.allCases.filter { !selected.contains($0) }) { m in
                        Button {
                            withAnimation { selected.append(m) }
                        } label: {
                            Label(m.title, systemImage: "plus.circle.fill")
                        }
                        .buttonStyle(.borderless)
                        .moveDisabled(true)
                        .deleteDisabled(true)
                    }
                }
                .listRowBackground(Palette.surface)
            }
            .scrollContentBackground(.hidden)
            .screenBackground()
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Mi panel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        model.updateSettings { $0.dashboardMetrics = selected.map(\.rawValue) }
                        dismiss()
                    }
                }
            }
            .onAppear { selected = DayMetric.dashboard(model.settings.dashboardMetrics) }
        }
    }
}
