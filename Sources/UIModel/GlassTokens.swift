import CoreGraphics

/// How black the glass is. The tint is the share of `base` laid over whatever
/// is behind the surface; the rest is the blurred desktop.
///
/// `floor` is the smallest tint at which every signal colour keeps 3:1 against
/// the worst backdrop (a pure white window, no credit for the material's own
/// darkening). `standard` is higher because secondary text needs 4.5:1.
/// GlassTintTests holds both numbers to that rule.
public enum GlassTint {
    public static let base = SignalColor(hex: 0x08090B)
    public static let floor = 0.80
    public static let standard = 0.85

    /// A requested tint, kept between the floor and fully opaque. Nothing a
    /// caller or a launch override asks for can make a signal unreadable.
    public static func resolved(requested: Double?) -> Double {
        guard let requested, requested.isFinite else { return standard }
        return min(max(requested, floor), 1)
    }

    /// `base` at `tint` composited over pure white.
    public static func worstCaseBackdrop(tint: Double) -> SignalColor {
        let share = min(max(tint, 0), 1)
        return SignalColor(
            red: base.red * share + (1 - share),
            green: base.green * share + (1 - share),
            blue: base.blue * share + (1 - share))
    }
}

/// One radius per level (Stilbook 18.3).
public enum GlassRadius {
    public static let control: CGFloat = 6
    public static let card: CGFloat = 10
    public static let surface: CGFloat = 14
    public static let window: CGFloat = 22
}

/// White opacities of the lit edge and of dividers.
public enum GlassEdge {
    public static let top = 0.28
    public static let bottom = 0.06
    public static let increasedContrast = 0.34
    public static let hairline = 0.08
}

/// White opacities of fills that sit on the glass.
public enum GlassFill {
    public static let card = 0.045
    public static let control = 0.07
    public static let controlPressed = 0.15
    public static let pill = 0.12
}

/// The brand accents. Chrome only; a session state never uses either.
public enum BrandAccent {
    /// The panel's accent.
    public static let yellow = SignalColor(hex: 0xFFD84D)
    /// The accent of the settings, onboarding and diagnostics windows
    /// (operator decision 2026-10-06): enabled toggles, primary actions,
    /// progress and granted marks. System green #30D158, deliberately not the
    /// status green #00FF7A, so a window control never reads as a session
    /// signal. Primary-action labels on it are dark (GlassTintTests).
    public static let affirmative = SignalColor(hex: 0x30D158)
}
