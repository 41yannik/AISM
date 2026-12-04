import AppKit
import SwiftUI
import UIModel

/// The dark glass treatment for a titled window. The window itself turns
/// clear and dark; `glassWindowBackground()` on its root view draws the glass.
/// Dark is set on the window, not with `preferredColorScheme`, so the title
/// bar and every native control follow.
enum GlassWindow {
    @MainActor
    static func configure(_ window: NSWindow) {
        window.appearance = NSAppearance(named: .darkAqua)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.hasShadow = true
    }
}

extension View {
    /// The glass behind a whole window, under the title bar as well. The
    /// content is dark too, like `glassSurface()`: dark text on the black
    /// glass would be unreadable if a host ever asked for a light scheme.
    /// Native controls take the window green, not the panel yellow.
    func glassWindowBackground() -> some View {
        background(GlassBackground(cornerRadius: nil).ignoresSafeArea())
            .tint(WindowPalette.windowTint)
            .environment(\.colorScheme, .dark)
    }

    /// A native grouped form that lets the window's glass show.
    func glassForm() -> some View {
        formStyle(.grouped).scrollContentBackground(.hidden)
    }
}

/// The accent of the titled windows (settings, onboarding, diagnostics).
/// The panel keeps `PanelPalette.accent`.
enum WindowPalette {
    static let affirmative = BrandAccent.affirmative.swiftUI
    /// The `.tint` that `glassWindowBackground()` gives native controls.
    static let windowTint = affirmative
}

/// The primary action: the window green with dark text. `borderedProminent`
/// would set white text on it, which stays near 2:1 (GlassTintTests).
struct GlassProminentButtonStyle: ButtonStyle {
    /// The button's fill and label colours; GlassSurfaceTests pins both.
    static let fill = WindowPalette.affirmative
    static let label = GlassTint.base.swiftUI

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(BrandTypography.label(13))
            .foregroundStyle(Self.label)
            .padding(.horizontal, 12)
            .frame(minHeight: 24)
            .background(
                Self.fill.opacity(configuration.isPressed ? 0.8 : 1),
                in: RoundedRectangle(cornerRadius: GlassRadius.control, style: .continuous)
            )
            .opacity(isEnabled ? 1 : 0.4)
    }
}
