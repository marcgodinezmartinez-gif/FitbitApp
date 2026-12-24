import Foundation
import MetricsKit

/// TestFlight deja de abrir cada versión a los 90 días de subirla. Se avisa antes: quien la borra para instalar otra pierde los datos, y si
/// no hay ninguna más nueva hay que subirla.
public struct BuildExpiry: Hashable, Sendable {
    /// Días que dura una versión en TestFlight, y con cuántos de margen se avisa.
    static let lifetime = 90, notice = 14

    /// Último día en que se abre seguro.
    public let lastDay: LocalDate

    /// `builtOn`: día en que se compiló para TestFlight («2026-12-24»); vacío o ausente en las demás compilaciones, que no caducan así.
    public init?(builtOn: String?) {
        guard let day = builtOn.flatMap(LocalDate.init(isoString:)) else { return nil }
        lastDay = day.adding(days: Self.lifetime - 1)
    }

    /// La de esta app (`RecuperaBuiltOn` del Info.plist, que rellena la compilación para TestFlight).
    public static let current = BuildExpiry(builtOn: Bundle.main.object(forInfoDictionaryKey: "RecuperaBuiltOn") as? String)

    /// El aviso de Hoy, las dos últimas semanas.
    public func notice(today: LocalDate) -> (title: String, message: String)? {
        let left = lastDay.days(since: today)
        guard left <= Self.notice else { return nil }
        let title = left <= 0 ? "Esta versión deja de abrirse hoy" : "Esta versión se abre hasta el \(Format.dayMonth(lastDay))"
        return (title, "Instala la nueva desde TestFlight, encima de esta. No borres la app: se borrarían también tus datos. "
                + "Si TestFlight no te ofrece otra, primero hay que subirla desde GitHub (unos 20 minutos).")
    }
}
