import SwiftUI
import Insights

/// Algo que la app ha aprendido de ti y propone usar, con sus dos botones: nunca lo cambia sola.
struct ProposalView: View {
    var symbol: String
    var tint: Color = Palette.textPrimary
    var title: String
    var message: String
    var accept: String
    var onAccept: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            IconBadge(symbol: symbol, color: tint, size: 36).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
                Text(message).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                AdaptiveRow(alignment: .center, spacing: 10) {
                    Button(accept, action: onAccept).buttonStyle(.primary)
                    Button("Ahora no", action: onDismiss).buttonStyle(.bordered)
                }
                .padding(.top, 8)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 4)
    }
}

/// «Tu pulso ha llegado a 193 lpm». Si no hay nada que proponer, no ocupa sitio.
struct HRMaxProposalView: View {
    @Environment(AppModel.self) private var model
    /// Al aceptar, además de guardarla (la pantalla de «Tus datos» pone al día lo que tiene escrito).
    var onAccept: (HRMaxProposal) -> Void = { _ in }

    var body: some View {
        if let p = model.hrMaxProposal {
            ProposalView(symbol: "heart.fill", tint: Palette.strain, title: p.title, message: p.message, accept: "Usar \(p.bpm) lpm") {
                onAccept(p)
                Task { await model.use(p) }
            } onDismiss: {
                withAnimation(.snappy) { model.dismiss(p) }
            }
        }
    }
}

/// «Puede que necesites 7 h 30 min».
struct SleepBaseProposalView: View {
    @Environment(AppModel.self) private var model
    var onAccept: (SleepBaseProposal) -> Void = { _ in }

    var body: some View {
        if let p = model.sleepBaseProposal {
            ProposalView(symbol: "moon.zzz.fill", tint: Palette.sleep, title: p.title, message: p.message,
                         accept: "Usar \(Format.duration(minutes: p.minutes))") {
                onAccept(p)
                Task { await model.use(p) }
            } onDismiss: {
                withAnimation(.snappy) { model.dismiss(p) }
            }
        }
    }
}
