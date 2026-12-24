import Foundation
import WatchConnectivity
import FaceKit

/// Recibe del iPhone tus esferas y los datos del día (contexto de la app: siempre lo último).
final class PhoneLink: NSObject, WCSessionDelegate {
    static let shared = PhoneLink()

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        handle(session.receivedApplicationContext)
    }

    func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        handle(applicationContext)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        handle(userInfo)
    }

    /// Espera a que llegue todo lo pendiente (unos segundos como mucho): al terminar, el reloj vuelve a dormir la app.
    func receivePending() async {
        for _ in 0..<40 {
            let session = WCSession.default
            if session.activationState == .activated, !session.hasContentPending { break }
            try? await Task.sleep(for: .milliseconds(250))
        }
        // Lo recibido se guarda en el hilo principal: un momento más para que termine.
        try? await Task.sleep(for: .milliseconds(300))
    }

    private func handle(_ dictionary: [String: Any]) {
        guard let raw = dictionary[WatchPayload.key] as? Data, let payload = WatchPayload.decode(raw) else { return }
        Task { @MainActor in FaceStore.shared.receive(payload, raw: raw) }
    }
}
