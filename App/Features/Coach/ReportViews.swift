import SwiftUI
import MetricsKit
import Insights
import CoachKit

// Lo que redacta la IA (RF-COA-06): va siempre detrás de las cifras, firmado y con el botón de volver a hacerlo.

/// Etiqueta de los textos redactados por la IA, con el proveedor y el modelo (RNF de transparencia, doc. 06).
struct AIReportLabel: View {
    let report: AIReport

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "sparkles").accessibilityHidden(true)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(Palette.textSecondary)
    }

    private var text: String {
        if report.provider == "demo" { return "IA · ejemplo del modo demostración" }
        var t = "Redactado por IA · \(ModelCatalog.displayName(report.model))"
        if report.usedFallback == true { t += " (reserva)" }
        return t
    }
}

/// Quién lo ha redactado y el botón para volver a hacerlo, y con qué datos tuyos si ya son otros. `rewrite` devuelve el error, si lo hay.
struct AIReportFooter: View {
    @Environment(AppModel.self) private var model
    let report: AIReport
    let rewrite: () async -> String?
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AIReportLabel(report: report)
                Spacer(minLength: 8)
                if report.provider != "demo" { rewriteButton }
            }
            if let old = report.outdated(now: model.reportBasis) {
                Text(old).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            }
            if let error { ReportError(text: error) }
        }
    }

    private var rewriteButton: some View {
        Button {
            Task { error = await rewrite() }
        } label: {
            Group {
                if model.isWritingReport { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
            }
            .font(.footnote.weight(.semibold))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        // Se toca en 44 puntos sin separar las líneas, y la flecha queda en el borde de la tarjeta.
        .padding(.vertical, -14).padding(.trailing, -14)
        .disabled(model.isWritingReport)
        .accessibilityLabel(model.isWritingReport ? "Redactando…" : "Volver a redactar")
    }
}

/// Por qué no se ha podido redactar. Sin explicación, no sale.
private struct ReportError: View {
    let text: String

    var body: some View {
        if !text.isEmpty {
            Label(text, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(Palette.textPrimary)
                .labelStyle(TintedIconLabel(tint: Palette.recoveryLow))
        }
    }
}

/// La semana pasada, contada por el Coach (RF-COA-06), bajo las cifras del informe.
struct AIWeeklyReportCard: View {
    @Environment(AppModel.self) private var model
    let weekStart: LocalDate
    @State private var error: String?

    private static let title = "Tu semana, en palabras"

    var body: some View {
        if let report = model.weeklyAIReport, report.periodStart == weekStart.isoString, let week = report.weekly {
            Card(spacing: 16) {
                SectionHeader(title: Self.title, symbol: "sparkles")
                Text(week.resumen).font(.body).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true)
                list("Logros", week.logros, "checkmark.seal.fill", Palette.recoveryHigh)
                list("Para esta semana", week.mejoras, "arrow.forward.circle.fill", Palette.textSecondary)
                if !week.comparacion.isEmpty {
                    Text(week.comparacion).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                RowDivider()
                AIReportFooter(report: report) { await model.writeWeeklyReport(force: true) }
            }
        } else if model.settings.coachEnabled && model.settings.coachMode == .personal && !model.settings.demoMode {
            if model.isLastWeekComplete { offer } else { waiting }
        }
    }

    @ViewBuilder
    private func list(_ title: String, _ items: [String], _ symbol: String, _ color: Color) -> some View {
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
                ForEach(items, id: \.self) { text in
                    Label(text, systemImage: symbol).font(.subheadline).foregroundStyle(Palette.textPrimary).labelStyle(TintedIconLabel(tint: color))
                }
            }
        }
    }

    /// Ahora saldría con el domingo a medias, y se redacta una sola vez.
    private var waiting: some View {
        Callout(symbol: "sparkles", title: Self.title,
                message: model.settings.aiWeeklyReport ? "El Coach lo redactará en cuanto llegue lo que falta del domingo."
                    : "Podrás pedírselo al Coach en cuanto llegue lo que falta del domingo.")
    }

    private var offer: some View {
        Callout(symbol: "sparkles", title: Self.title,
                message: "El Coach puede redactar el resumen de la semana pasada con 3 logros y 3 cosas que mejorar.",
                isWorking: model.isWritingReport) {
            VStack(alignment: .leading, spacing: 10) {
                Button(model.isWritingReport ? "Redactando…" : "Redactar con IA") {
                    Task { error = await model.writeWeeklyReport(force: false) }
                }
                .buttonStyle(.bordered)
                .disabled(model.isWritingReport)
                if let error { ReportError(text: error) }
            }
            .padding(.top, 10)
        }
    }
}
