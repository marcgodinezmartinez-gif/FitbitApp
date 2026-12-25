import SwiftUI
import UIKit
import MetricsKit

// Tokens del doc. 11 §9.1 (oscuro primero, claro igual de cuidado).

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}

extension Color {
    /// Color que cambia con el tema (claro u oscuro).
    init(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) {
        self.init(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? UIColor(hex: dark, alpha: darkAlpha) : UIColor(hex: light, alpha: lightAlpha)
        })
    }
}

/// El color informa: el verde, el amarillo y el rojo son de la recuperación y de lo que va bien o mal; el morado, del sueño; el azul, de la
/// carga y el naranja, del estrés. Los botones, los enlaces y lo elegido van en `accent`, que no significa nada.
enum Palette {
    static let recoveryHigh = Color(light: 0x157F3B, dark: 0x3DDC84)
    static let recoveryMedium = Color(light: 0x8A6A00, dark: 0xFFD23F)
    static let recoveryLow = Color(light: 0xB3261E, dark: 0xFF5C5C)
    // El morado y el azul se distinguen también con daltonismo (ΔE ≥ 8; con los de antes, menos de 3).
    static let sleep = Color(light: 0x7435D9, dark: 0xA57AFE)
    static let strain = Color(light: 0x005DA0, dark: 0x4BB6F2)
    static let stress = Color(light: 0xA65A00, dark: 0xFF9F43)

    static let bg = Color(light: 0xF2F3F6, dark: 0x050608)
    static let surface = Color(light: 0xFFFFFF, dark: 0x14161B)
    /// Lo que va dentro de una tarjeta (una casilla, una etiqueta, un aviso).
    static let nested = Color(light: 0xF2F3F6, dark: 0x1F2229)
    /// Filo de luz de las tarjetas.
    static let hairline = Color(light: 0x0B0D10, dark: 0xFFFFFF, lightAlpha: 0.05, darkAlpha: 0.07)
    /// El carril vacío de una barra, un anillo o un medidor.
    static let track = Color(light: 0x0B0D10, dark: 0xFFFFFF, lightAlpha: 0.09, darkAlpha: 0.11)
    /// La banda de lo habitual, encima del carril.
    static let band = Color(light: 0x0B0D10, dark: 0xFFFFFF, lightAlpha: 0.18, darkAlpha: 0.24)
    static let separator = Color(light: 0x0B0D10, dark: 0xFFFFFF, lightAlpha: 0.08, darkAlpha: 0.09)

    static let textPrimary = Color(light: 0x0B0D10, dark: 0xF5F6F8)
    static let textSecondary = Color(light: 0x5B616B, dark: 0x9BA1AC)
    /// Botones, enlaces y lo elegido.
    static let accent = Color(light: 0x0B0D10, dark: 0xF5F6F8)
    /// Texto encima de `accent` o de un color de la paleta: en el tema oscuro son claros y el blanco no se leería.
    static let onColor = Color(light: 0xFFFFFF, dark: 0x07080A)
    /// Un interruptor encendido (el verde de siempre en iOS).
    static let switchOn = Color(light: 0x2FA84F, dark: 0x30B257)
    /// Las constantes de la noche: un gris azulado, para que la línea no parezca decir si van bien o mal.
    static let vital = Color(light: 0x4A5563, dark: 0xAEBACB)
    static let fitbit = Color(light: 0x00796B, dark: 0x4DD0C8)
    static let watch = Color(light: 0x0B0D10, dark: 0xF5F6F8)

    /// Fases del sueño: una rampa del morado (cuanto más profundo, más intenso) y, aparte, el rato despierto.
    static let stageAwake = Color(light: 0xC2571B, dark: 0xFFAA80)
    static let stageREM = Color(light: 0xA183E3, dark: 0xDCCBFF)
    static let stageLight = Color(light: 0x7038D2, dark: 0xA57AFE)
    static let stageDeep = Color(light: 0x37137E, dark: 0x6B45E6)

    static func recovery(_ zone: RecoveryZone?) -> Color {
        switch zone {
        case .high?: return recoveryHigh
        case .medium?: return recoveryMedium
        case .low?: return recoveryLow
        case nil: return textSecondary
        }
    }

    static func recovery(score: Int?) -> Color {
        guard let score else { return textSecondary }
        return score >= 67 ? recoveryHigh : (score >= 34 ? recoveryMedium : recoveryLow)
    }

    /// Colores de las zonas de FC Z0…Z5.
    static let zones: [Color] = [
        Color(light: 0xA9AFB8, dark: 0x4A505B), Color(light: 0x4F86C6, dark: 0x6FA8E8), Color(light: 0x1F8F5C, dark: 0x3DDC84),
        Color(light: 0xB98A00, dark: 0xFFD23F), Color(light: 0xD06400, dark: 0xFF9F43), Color(light: 0xC62828, dark: 0xFF5C5C),
    ]
}

extension RecoveryZone {
    /// Forma asociada a la zona (color + texto + forma, RNF-ACC-02).
    var symbol: String {
        switch self {
        case .high: return "circle.fill"
        case .medium: return "diamond.fill"
        case .low: return "triangle.fill"
        }
    }
}

extension Font {
    /// Cifras protagonistas: SF Pro Rounded con cifras tabulares.
    static func metric(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .rounded)
    }
}

extension DataSourceKind {
    var label: String {
        switch self {
        case .googleHealth: return "Fitbit Air"
        case .appleHealth: return "Apple Watch"
        case .manual: return "Manual"
        }
    }

    var symbol: String {
        switch self {
        case .googleHealth: return "circle.inset.filled"
        case .appleHealth: return "applewatch"
        case .manual: return "hand.draw"
        }
    }

    var tint: Color {
        switch self {
        case .googleHealth: return Palette.fitbit
        case .appleHealth: return Palette.watch
        case .manual: return Palette.textSecondary
        }
    }
}

enum Haptics {
    static func soft() { UIImpactFeedbackGenerator(style: .soft).impactOccurred() }
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func selection() { UISelectionFeedbackGenerator().selectionChanged() }
}
