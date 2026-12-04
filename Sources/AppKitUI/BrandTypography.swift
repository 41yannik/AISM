import SwiftUI

/// The one place AppKitUI builds brand text fonts.
///
/// Interim: the canonical pair is Athelas + Vanguard (docs/design/typography.md),
/// but native embedding is blocked by the font-licensing gate documented there.
/// Until that gate is passed every role below resolves to the system face, which
/// is an explicit technical stand-in, not a claim to be Athelas or Vanguard.
/// When the gate is passed, switching the product UI over is a change in this
/// file only; call sites name roles, never families.
enum BrandTypography {
    /// `brand.display.title`: page and major section titles (Vanguard Bold).
    static func title(_ size: CGFloat = 24) -> Font {
        .system(size: size, weight: .bold)
    }

    /// `brand.ui.label`: navigation, buttons, compact labels (Vanguard Medium/SemiBold).
    static func label(_ size: CGFloat = 13, weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight)
    }

    /// `brand.text.body` / `brand.text.intro`: explanatory prose (Athelas Regular).
    static func body(_ size: CGFloat = 13) -> Font {
        .system(size: size)
    }

    /// `product.data.mono`: technical values only.
    static func mono(_ size: CGFloat = 11) -> Font {
        .system(size: size, design: .monospaced)
    }
}
