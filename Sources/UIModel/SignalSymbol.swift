import Foundation
import DomainCore

/// How a session signal is drawn. The glowing dot stays the default; the
/// symbol mode is an opt-in alternative that carries the state in a shape as
/// well as in the colour.
public enum SignalPresentation: String, CaseIterable, Sendable {
    case dot, symbol

    public var label: String {
        switch self {
        case .dot: return "Punkte"
        case .symbol: return "Symbole"
        }
    }
}

/// The motion a state symbol plays. Each animated state keeps its own kind of
/// movement, so the states stay apart even where hue does not help, the same
/// job the pulse rhythm does for the dot.
public enum SignalSymbolMotion: Equatable, Sendable {
    /// Static.
    case none
    /// Continuous rotation, one full turn per `period` seconds.
    case spin(period: TimeInterval)
    /// A repeating bounce, `pause` seconds between bounces.
    case bounce(pause: TimeInterval)
    /// A repeating wiggle, `pause` seconds between wiggles.
    case wiggle(pause: TimeInterval)
    /// One bounce when the symbol appears, then still: a fresh result is
    /// announced once and does not keep asking for attention.
    case settle
}

/// Everything the symbol view needs, with no literals left in AppKitUI.
public struct SignalSymbolSpec: Equatable, Sendable {
    /// SF Symbols name.
    public var systemName: String
    public var color: SignalColor
    public var motion: SignalSymbolMotion

    public init(systemName: String, color: SignalColor, motion: SignalSymbolMotion) {
        self.systemName = systemName
        self.color = color
        self.motion = motion
    }
}

/// Builds the symbol variant of a signal from the same inputs as
/// `BeaconStyleFactory`, so both presentations agree on colour, on the
/// `unknown` override and on when motion is allowed.
public enum SignalSymbolFactory {

    public static func spec(
        for state: SessionSignalState,
        confidence: Confidence = .exact,
        reduceMotion: Bool = false,
        contrast: ContrastMode = .standard
    ) -> SignalSymbolSpec {
        // Same rule as the dot (STATE-001): evidence nobody can vouch for is
        // shown as uncertain, whatever the last known activity was.
        let effective: SessionSignalState = confidence == .unknown ? .uncertain : state
        let color = BeaconStyleFactory.style(
            for: effective, reduceMotion: true, contrast: contrast
        ).core
        return SignalSymbolSpec(
            systemName: systemName(for: effective),
            color: color,
            motion: reduceMotion ? .none : motion(for: effective))
    }

    /// `finished` and `idle` share the check because both mean "ready"; the
    /// filled disc marks the fresh, unseen result, the outline the one that
    /// has been resting.
    public static func systemName(for state: SessionSignalState) -> String {
        switch state {
        case .working: return "arrow.triangle.2.circlepath"
        case .needsInput: return "hand.raised.fill"
        case .error: return "exclamationmark.triangle.fill"
        case .backgroundActive: return "gearshape.fill"
        case .finished: return "checkmark.circle.fill"
        case .idle: return "checkmark.circle"
        case .inactive: return "moon.zzz.fill"
        case .uncertain: return "questionmark.circle"
        }
    }

    /// Only states that describe something happening right now move. The grey
    /// `uncertain` symbol never animates: motion would claim a liveness the
    /// evidence does not support.
    private static func motion(for state: SessionSignalState) -> SignalSymbolMotion {
        switch state {
        case .working: return .spin(period: 1.6)
        // Slower than a main turn, mirroring the dot's calmer blue breath:
        // nothing waits for the user and nothing blocks them.
        case .backgroundActive: return .spin(period: 3.2)
        case .needsInput: return .bounce(pause: 0.9)
        case .error: return .wiggle(pause: 0.6)
        case .finished: return .settle
        case .idle, .inactive, .uncertain: return .none
        }
    }
}
