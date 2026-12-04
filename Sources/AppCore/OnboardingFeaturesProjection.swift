import Foundation
import AdapterCore
import UIModel

public enum OnboardingFeatureStatus: Equatable, Sendable {
    case granted, notGranted, askedOnUse, checking
    case on, off, awaitingApproval, unavailable
}

public struct OnboardingFeatureRow: Equatable, Identifiable, Sendable {
    public let feature: OnboardingFeature
    public let status: OnboardingFeatureStatus
    public let statusText: String
    /// Extra honesty the status alone does not carry, e.g. the restart note.
    public let note: String?
    public var id: String { feature.id }
}

/// What the features page shows per choice, derived from the live permission
/// models. Pure: the view passes the current values in.
public enum OnboardingFeaturesProjection {
    public static let restartNote =
        "macOS übernimmt eine neu erteilte Freigabe erst nach einem Neustart von AISM."

    public static func rows(
        accessibility: AXTrustState,
        screenRecordingGranted: Bool,
        loginStart: LoginStartState,
        signalPresentation: SignalPresentation
    ) -> [OnboardingFeatureRow] {
        OnboardingChoices.features.map { feature in
            switch feature.kind {
            case .windowJump:
                switch accessibility {
                case .granted: return row(feature, .granted, "Erteilt")
                case .denied: return row(feature, .notGranted, "Nicht erteilt")
                case .unknown: return row(feature, .checking, "Wird geprüft …")
                }
            case .terminalTab:
                // No live status on purpose: macOS cannot be asked for it
                // without the Apple-events entitlement, and a guessed "nicht
                // erteilt" would be worse than saying when the question comes.
                return row(feature, .askedOnUse, "Frage erscheint beim ersten Sprung")
            case .windowTitles:
                return screenRecordingGranted
                    ? row(feature, .granted, "Erteilt")
                    : row(feature, .notGranted, "Nicht erteilt", note: restartNote)
            case .startAtLogin:
                switch loginStart {
                case .enabled: return row(feature, .on, "An")
                case .disabled: return row(feature, .off, "Aus")
                case .requiresApproval:
                    return row(feature, .awaitingApproval, "Wartet auf deine Freigabe")
                case .notSupported:
                    return row(feature, .unavailable, "Nur als signierte App verfügbar")
                }
            case .signalPresentation:
                return row(feature, .on, signalPresentation.label)
            }
        }
    }

    private static func row(
        _ feature: OnboardingFeature, _ status: OnboardingFeatureStatus,
        _ text: String, note: String? = nil
    ) -> OnboardingFeatureRow {
        OnboardingFeatureRow(feature: feature, status: status, statusText: text, note: note)
    }
}
