import Foundation
import DomainCore

/// The fixed, made-up sessions the welcome page shows in its miniature of the
/// panel. Generic names only: the preview must never show a real project,
/// path or any other user data, so nothing here is read from the store.
public enum OnboardingPanelSample {
    /// One session per state the welcome page explains, in rail order.
    /// The last one is grey on purpose: AISM says "unklar" instead of guessing.
    public static var rows: [SessionRowModel] {
        [
            row("web-app", .working, "arbeitet", "4m", "exakt"),
            row("api", .needsInput, "braucht Freigabe", "2m", "exakt", acknowledgeable: true),
            row("docs", .finished, "fertig", "12m", "exakt", acknowledgeable: true),
            row("scripts", .uncertain, "unklar", "48m", "veraltet", confidence: .unknown),
        ]
    }

    /// The session whose hover card the preview shows next to the rail.
    public static var hoveredRow: SessionRowModel { rows[1] }

    /// Exactly the lines the real hover card shows for a hook-only session.
    public static let hoverDetail = SessionDetail(lines: [
        ("Status", "braucht Freigabe"),
        ("Status seit", "2m"),
        ("Projekt", "api"),
        ("KI", "Claude Code"),
        ("Sitzung", "18m"),
    ])

    private static func row(
        _ name: String, _ state: SessionSignalState, _ activity: String,
        _ duration: String, _ confidenceText: String,
        acknowledgeable: Bool = false, confidence: Confidence = .exact
    ) -> SessionRowModel {
        SessionRowModel(
            id: "sample.\(name)", signalState: state, name: name, providerName: "Claude Code",
            activityLabel: activity, durationText: duration, confidenceText: confidenceText,
            accessibilityLabel: "\(name), \(activity)", canAcknowledge: acknowledgeable,
            confidence: confidence)
    }
}
