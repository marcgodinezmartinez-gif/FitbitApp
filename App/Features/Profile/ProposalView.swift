import SwiftUI
import Insights

/// Algo que la app ha aprendido de ti y propone usar, con sus dos botones: nunca lo cambia sola.
struct ProposalView: View {
    var symbol: String
    var title: String
    var message: String
    var accept: String
    var onAccept: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: symbol).foregroundStyle(Palette.recoveryHigh).accessibilityHidden(true)
                Text(title).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.semibold))
            Text(message).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button(accept, action: onAccept).buttonStyle(.borderedProminent)
                Button("Ahora no", action: onDismiss).buttonStyle(.bordered)
            }
            .font(.subheadline.weight(.semibold))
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
            ProposalView(symbol: "heart.fill", title: p.title, message: p.message, accept: "Usar \(p.bpm) lpm") {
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
            ProposalView(symbol: "moon.zzz.fill", title: p.title, message: p.message, accept: "Usar \(Format.duration(minutes: p.minutes))") {
                onAccept(p)
                Task { await model.use(p) }
            } onDismiss: {
                withAnimation(.snappy) { model.dismiss(p) }
            }
        }
    }
}
