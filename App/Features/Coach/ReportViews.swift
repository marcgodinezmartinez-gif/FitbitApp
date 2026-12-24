import SwiftUI
import MetricsKit
import Insights
import CoachKit

/// Etiqueta de los textos redactados por la IA, con el proveedor y el modelo (RNF de transparencia, doc. 06).
struct AIReportLabel: View {
    let report: AIReport

    var body: some View {
        Label(text, systemImage: "sparkles")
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
        HStack {
            AIReportLabel(report: report)
            Spacer()
            if report.provider != "demo" {
                Button {
                    Task { error = await rewrite() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.isWritingReport)
                .accessibilityLabel("Volver a redactar")
            }
        }
        if let old = report.outdated(now: model.reportBasis) {
            Text(old).font(.caption).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        if let error { Text(error).font(.caption).foregroundStyle(Palette.recoveryLow) }
    }
}

/// Informe semanal redactado por la IA (RF-COA-06), bajo el informe determinista.
struct AIWeeklyReportCard: View {
    @Environment(AppModel.self) private var model
    let weekStart: LocalDate
    @State private var error: String?

    var body: some View {
        if let report = model.weeklyAIReport, report.periodStart == weekStart.isoString, let w = report.weekly {
            Card {
                SectionHeader(title: "Tu semana, en palabras")
                Text(w.resumen).font(.body).fixedSize(horizontal: false, vertical: true)
                Text("Logros").font(.subheadline.weight(.semibold)).padding(.top, 4)
                ForEach(w.logros, id: \.self) { l in
                    Label(l, systemImage: "checkmark.seal.fill").font(.subheadline).labelStyle(TintedIconLabel(tint: Palette.recoveryHigh))
                }
                Text("Para esta semana").font(.subheadline.weight(.semibold)).padding(.top, 4)
                ForEach(w.mejoras, id: \.self) { m in
                    Label(m, systemImage: "arrow.forward.circle.fill").font(.subheadline).labelStyle(TintedIconLabel(tint: Palette.strain))
                }
                if !w.comparacion.isEmpty {
                    Text(w.comparacion).font(.footnote).foregroundStyle(Palette.textSecondary).padding(.top, 2)
                }
                AIReportFooter(report: report) { await model.writeWeeklyReport(force: true) }
            }
        } else if model.settings.coachEnabled && model.settings.coachMode == .personal && !model.settings.demoMode {
            Card {
                SectionHeader(title: "Tu semana, en palabras")
                if model.isLastWeekComplete { offer } else { waiting }
            }
        }
    }

    /// Ahora saldría con el domingo a medias, y se redacta una sola vez.
    private var waiting: some View {
        Text(model.settings.aiWeeklyReport ? "El Coach lo redactará en cuanto llegue lo que falta del domingo."
             : "Podrás pedírselo al Coach en cuanto llegue lo que falta del domingo.")
            .font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var offer: some View {
        Text("El Coach puede redactar el resumen de la semana pasada con 3 logros y 3 cosas que mejorar.")
            .font(.footnote).foregroundStyle(Palette.textSecondary)
        Button {
            Task { error = await model.writeWeeklyReport(force: false) }
        } label: {
            Label(model.isWritingReport ? "Redactando…" : "Redactar con IA", systemImage: "sparkles")
        }
        .buttonStyle(.glass)
        .disabled(model.isWritingReport)
        if let error { Text(error).font(.caption).foregroundStyle(Palette.recoveryLow) }
    }
}
