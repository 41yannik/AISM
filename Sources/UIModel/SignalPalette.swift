import Foundation
import DomainCore

/// A colour, expressed without importing SwiftUI so the whole palette stays in
/// the pure module and can be unit tested. AppKitUI converts at the boundary.
public struct SignalColor: Equatable, Hashable, Sendable {
    public let red, green, blue, opacity: Double

    public init(red: Double, green: Double, blue: Double, opacity: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.opacity = opacity
    }

    /// 0xRRGGBB.
    public init(hex: UInt32, opacity: Double = 1) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: opacity)
    }

    public func withOpacity(_ value: Double) -> SignalColor {
        SignalColor(red: red, green: green, blue: blue, opacity: value)
    }

    /// WCAG relative luminance of the opaque colour.
    public var relativeLuminance: Double {
        func channel(_ value: Double) -> Double {
            value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(red) + 0.7152 * channel(green) + 0.0722 * channel(blue)
    }

    /// Luminance after compositing over `background`, so a colour that leans on
    /// its opacity is judged the way it is actually seen.
    public func luminance(over background: SignalColor) -> Double {
        relativeLuminance * opacity + background.relativeLuminance * (1 - opacity)
    }

    /// WCAG contrast ratio against a background, opacity included.
    public func contrastRatio(over background: SignalColor) -> Double {
        let own = luminance(over: background)
        let other = background.relativeLuminance
        let lighter = max(own, other)
        let darker = min(own, other)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// Which surface a signal is drawn on. The panel is always dark; the menu bar
/// follows the system, and a colour tuned for black is close to invisible on a
/// light menu bar.
public enum SignalBackground: String, Sendable {
    case dark, light

    public var color: SignalColor {
        switch self {
        case .dark: return SignalColor(hex: 0x1F2124)
        case .light: return SignalColor(hex: 0xF5F5F5)
        }
    }
}

public enum SignalRole: String, CaseIterable, Sendable {
    case working, needsInput, finished, idle, error, uncertain, inactive
    case backgroundActive
    case surfaceVoid, surfaceGlass, textPrimary, textSecondary, hairline
}

/// Scan buckets for panel session dots. Red, yellow and green describe the
/// live session state; neutral is reserved for unavailable evidence. Chrome
/// roles are not status buckets.
///
/// `inactive` is a bucket of its own rather than a member of `ready` or
/// `neutral`: it is a vouched state, so it cannot share the grey that means
/// "no usable evidence", and the board's ratio bar tints by bucket while the
/// legend swatches show the state's own signal colour, so folding it into
/// `ready` would erase the distinction on exactly the two surfaces built to
/// show the mix at a glance.
/// `background` is likewise its own bucket: it means "work is running", but
/// folding it into `busy` would count delegated background work as a blocked
/// main turn on the two mix surfaces, and the whole point of the state is
/// that the user COULD type while it runs.
public enum SignalBucket: String, Sendable {
    case ready, attention, busy, neutral, inactive, background
}

public enum ContrastMode: String, Sendable {
    case standard, increased
}

/// One breathing cycle of a signal button: the glow travels between the two
/// opacities in the state's own rhythm. The dot never changes size — a growing
/// and shrinking dot made the rail restless without saying anything the rhythm
/// did not already say.
public struct PulseSpec: Equatable, Sendable {
    /// Seconds for one full breath.
    public var period: TimeInterval
    public var minGlowOpacity, maxGlowOpacity: Double

    public init(period: TimeInterval, minGlowOpacity: Double, maxGlowOpacity: Double) {
        self.period = period
        self.minGlowOpacity = minGlowOpacity
        self.maxGlowOpacity = maxGlowOpacity
    }
}

/// Everything the circular signal button needs, with no literals left in the
/// view. The shape is always a circle, so every distinction lives here.
public struct BeaconStyle: Equatable, Sendable {
    public var core: SignalColor
    public var haloOpacity: Double
    /// Relative to the ring diameter. Zero means no ring at all, which is the
    /// normal case: a status light is a lit dot, not a lens assembly.
    public var ringWidth: Double
    /// Empty means solid.
    public var ringDash: [Double]
    public var glowRadius: Double
    /// nil means static.
    public var pulse: PulseSpec?

    public init(
        core: SignalColor, haloOpacity: Double,
        ringWidth: Double, ringDash: [Double], glowRadius: Double, pulse: PulseSpec?
    ) {
        self.core = core
        self.haloOpacity = haloOpacity
        self.ringWidth = ringWidth
        self.ringDash = ringDash
        self.glowRadius = glowRadius
        self.pulse = pulse
    }
}

/// The single source of colour for every surface.
///
/// Before this there were three encodings that had already drifted apart: the
/// panel's own palette, a second one in onboarding with different greens and
/// reds, and emoji in the menu bar. None of them was reachable from a test.
public enum SignalPalette {

    public static func color(
        _ role: SignalRole, contrast: ContrastMode = .standard,
        on background: SignalBackground = .dark
    ) -> SignalColor {
        let base = background == .light ? lightSurface(role) : darkSurface(role)
        guard contrast == .increased else { return base }
        return base.withOpacity(1)
    }

    /// Maps a role onto the visible scan buckets. Chrome roles (surface/text/hairline)
    /// are not status signals; callers should only use this for status roles.
    public static func bucket(for role: SignalRole) -> SignalBucket {
        switch role {
        case .working:
            return .busy
        case .needsInput, .error:
            return .attention
        case .finished, .idle:
            return .ready
        case .inactive:
            return .inactive
        case .backgroundActive:
            return .background
        case .uncertain,
            .surfaceVoid, .surfaceGlass, .textPrimary, .textSecondary, .hairline:
            return .neutral
        }
    }

    public static func bucket(for state: SessionSignalState) -> SignalBucket {
        bucket(for: role(for: state))
    }

    /// The panel and a dark menu bar: green means ready, yellow means the
    /// user must act, orange reports a failure, red means the agent is
    /// currently busy. Uncertain evidence is deliberately neutral so red never
    /// means an error or an unknown state.
    private static func darkSurface(_ role: SignalRole) -> SignalColor {
        switch role {
        case .working:
            return SignalColor(hex: 0xFF5261)
        case .needsInput:
            return SignalColor(hex: 0xFFE600)
        // Orange instead of the attention yellow: the bucket stays `.attention`
        // (both states ask for a look), but a failure must not read as "the
        // user is waited on". Yellow keeps meaning needsInput.
        case .error:
            return SignalColor(hex: 0xFF9500)
        case .finished, .idle:
            return SignalColor(hex: 0x00FF7A)
        // Violet, the one hue the status set had left: a fourth family keeps
        // "free but cold" from being read as either a fresh result (green) or
        // as evidence nobody can vouch for (grey). The Stilbook reserved this
        // hue for "Limit erreicht", which the app renders as needsInput yellow
        // and has never shipped in violet, so the reservation is reassigned
        // here rather than doubled up (see adr-017).
        case .inactive:
            return SignalColor(hex: 0xA78BFA)
        // Saturated signal blue: the earlier pastel sky blue bloomed toward
        // cyan-white under the halo at the rail's nine-point size. This base
        // stays unmistakably blue while work is happening, but remains apart
        // from the red that means "the main turn is running".
        case .backgroundActive:
            return SignalColor(hex: 0x0A84FF)
        case .uncertain:
            return SignalColor(hex: 0x8A8F94)
        case .surfaceVoid: return SignalColor(hex: 0x050505)
        case .surfaceGlass: return SignalColor(hex: 0x111214)
        case .textPrimary: return SignalColor(hex: 0xF7F7F5)
        case .textSecondary: return SignalColor(hex: 0xA9AAA8, opacity: 0.9)
        case .hairline: return SignalColor(hex: 0xFFFFFF, opacity: 0.12)
        }
    }

    /// Light menu bar: the same semantic buckets with darker bases so each
    /// clears 3:1 on near-white.
    private static func lightSurface(_ role: SignalRole) -> SignalColor {
        switch role {
        case .working:
            return SignalColor(hex: 0xC41020)
        case .needsInput:
            return SignalColor(hex: 0x9A7000)
        // Same hue family, darker base for the light menu bar: 0xB25000 clears
        // 3:1 on near-white where the dark-surface orange would wash out.
        case .error:
            return SignalColor(hex: 0xB25000)
        case .finished, .idle:
            return SignalColor(hex: 0x008C42)
        // Same hue, darker base: 0xA78BFA is a pastel and clears barely 1.8:1
        // on near-white, so the light menu bar gets the deep violet instead.
        case .inactive:
            return SignalColor(hex: 0x6D28D9)
        // Same saturated hue, darker base for the light menu bar.
        case .backgroundActive:
            return SignalColor(hex: 0x0064D8)
        case .uncertain:
            return SignalColor(hex: 0x4A4C4E)
        case .surfaceVoid: return SignalColor(hex: 0xF5F5F5)
        case .surfaceGlass: return SignalColor(hex: 0xE9E9EA)
        case .textPrimary: return SignalColor(hex: 0x111214)
        case .textSecondary: return SignalColor(hex: 0x4A4C4E, opacity: 0.9)
        case .hairline: return SignalColor(hex: 0x000000, opacity: 0.18)
        }
    }

    public static func role(for state: SessionSignalState) -> SignalRole {
        switch state {
        case .working: return .working
        case .needsInput: return .needsInput
        case .finished: return .finished
        case .idle: return .idle
        case .error: return .error
        case .uncertain: return .uncertain
        case .inactive: return .inactive
        case .backgroundActive: return .backgroundActive
        }
    }
}

/// Builds the circular button's appearance from state, confidence and the
/// user's accessibility settings.
public enum BeaconStyleFactory {

    public static func style(
        for state: SessionSignalState,
        confidence: Confidence = .exact,
        reduceMotion: Bool = false,
        contrast: ContrastMode = .standard,
        differentiateWithoutColor: Bool = false
    ) -> BeaconStyle {
        // Evidence nobody can vouch for any more is shown as uncertain
        // regardless of what the last known activity was (STATE-001).
        let effective: SessionSignalState = confidence == .unknown ? .uncertain : state
        let role = SignalPalette.role(for: effective)
        let color = SignalPalette.color(role, contrast: contrast)

        // Two tiers, not a ladder: a coloured dot is a vouched live status and
        // always burns at full strength; the grey `uncertain` dot is the only
        // reduced one, and it reduces by hue and stillness rather than by a
        // weaker glow. The earlier ladder dimmed and washed out heuristic and
        // resting rows, but at the 9-point dot the panel draws, "slightly
        // dimmer" was not a distinction anyone could read. It only made the
        // rail look uneven. Heuristic therefore shares the exact dot, and the
        // row text says "geschätzt". Stale or unvouched evidence still becomes
        // the grey dot, one step above in `PanelViewModel.signalState` and in
        // the `unknown` override here.
        let glow = 9.0 * (contrast == .increased ? 1.2 : 1)
        let haloOpacity = 0.72

        var style = BeaconStyle(
            core: color,
            haloOpacity: contrast == .increased ? min(1, haloOpacity + 0.15) : haloOpacity,
            ringWidth: ringWidth(
                for: effective, contrast: contrast,
                differentiateWithoutColor: differentiateWithoutColor),
            ringDash: ringDash(for: effective, differentiateWithoutColor: differentiateWithoutColor),
            glowRadius: glow,
            pulse: reduceMotion ? nil : pulse(for: effective))
        if contrast == .increased { style.core = style.core.withOpacity(1) }
        return style
    }

    /// Rhythm is the second non-colour channel. Every animated state has its
    /// own period so the states stay distinguishable when hue does not help,
    /// and the breath is glow brightness only: needsInput swings widest because
    /// it is the one state waiting for the user, error is the fastest.
    private static func pulse(for state: SessionSignalState) -> PulseSpec? {
        switch state {
        case .working:
            return PulseSpec(period: 1.45, minGlowOpacity: 0.62, maxGlowOpacity: 1)
        case .needsInput:
            return PulseSpec(period: 1.6, minGlowOpacity: 0.50, maxGlowOpacity: 1)
        case .error:
            return PulseSpec(period: 0.7, minGlowOpacity: 0.60, maxGlowOpacity: 1)
        // The calmest active breath: it reaches the full halo so the blue
        // reads clearly, but takes longer than a main turn because nothing is
        // waiting for the user and nothing blocks them.
        case .backgroundActive:
            return PulseSpec(period: 2.4, minGlowOpacity: 0.55, maxGlowOpacity: 1)
        case .finished, .idle, .uncertain, .inactive:
            return nil
        }
    }

    /// Zero unless the user asked to differentiate without colour. The ring is
    /// a substitute channel, not decoration: with hue available, a plain
    /// glowing dot reads faster and cleaner.
    private static func ringWidth(
        for state: SessionSignalState, contrast: ContrastMode,
        differentiateWithoutColor: Bool
    ) -> Double {
        guard differentiateWithoutColor else { return 0 }
        // Widths are a weak channel: at the 9-point dot the panel draws, the
        // whole range used to span half a pixel. They stay as a secondary hint
        // and are thick enough to survive; the distinction is carried by the
        // dash count below.
        var width: Double
        switch state {
        case .working: width = 0.090
        case .needsInput: width = 0.110
        case .error: width = 0.100
        case .finished: width = 0.080
        case .idle: width = 0.070
        case .uncertain: width = 0.090
        case .inactive: width = 0.075
        case .backgroundActive: width = 0.085
        }
        if contrast == .increased { width *= 1.25 }
        return width
    }

    /// Dash patterns as fractions of the diameter.
    ///
    /// The gap must stay clearly wider than the ring is thick, otherwise the
    /// stroke closes it and the pattern disappears. Since
    /// `differentiateWithoutColor` thickens the ring by 1.4x, the gaps are
    /// widened by the same factor there: a mode whose whole purpose is to make
    /// states more distinguishable must not make them converge.
    ///
    /// Each state gets its own **countable** number of dashes around the
    /// circumference (`π / period`), because that is the one thing still
    /// readable on the panel's 9-point dot. `idle` used to share the plain
    /// solid ring with `working` and was told apart only by the pulse, which is
    /// absent under Reduce Motion and while the panel is hidden.
    ///
    ///     working          solid
    ///     inactive         2 arcs           duty 0.32
    ///     finished         3 long arcs      duty 0.60
    ///     backgroundActive 9 dashes         duty 0.45
    ///     needsInput       5 dashes         duty 0.49
    ///     error            7 dashes         duty 0.40
    ///     idle             5 short ticks    duty 0.15
    ///     uncertain        11 fine ticks    duty 0.34
    private static func ringDash(
        for state: SessionSignalState,
        differentiateWithoutColor: Bool
    ) -> [Double] {
        guard differentiateWithoutColor else { return [] }
        switch state {
        case .working: return []
        case .needsInput: return [0.31, 0.32]
        case .error: return [0.18, 0.27]
        case .finished: return [0.63, 0.42]
        // Two arcs is the lowest countable number after solid, but 2-vs-3 alone
        // is under the "countable at 9 points" bar next to `finished`, so the
        // coverage carries the rest of the distance: a third of the ring lit
        // against finished's two thirds.
        case .inactive: return [0.50, 1.07]
        // Nine dashes: two more than error's seven and two fewer than
        // uncertain's eleven, the countable distance the chip-size rule
        // demands, with a near-half duty that keeps the ring clearly busier
        // than idle's sparse ticks.
        case .backgroundActive: return [0.157, 0.192]
        case .idle: return [0.094, 0.534]
        case .uncertain: return [0.097, 0.189]
        }
    }
}
