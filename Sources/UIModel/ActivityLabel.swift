import Foundation
import DomainCore

/// German user-facing labels for activity states. UI text is German (per the
/// spec examples); code and comments stay English.
public enum ActivityLabel {

    /// Short label for a single panel row.
    public static func short(_ activity: ActivityState) -> String {
        switch activity {
        case .working: return "arbeitet"
        case .needsInput(let reason):
            switch reason {
            case .permission: return "braucht Freigabe"
            case .question: return "braucht Antwort"
            case .elicitation: return "braucht Eingabe"
            case .sessionLimit: return "Limit erreicht"
            case .interrupted: return "unterbrochen"
            }
        case .turnFinished: return "fertig"
        case .idle: return "bereit"
        case .error: return "Fehler"
        case .unknown: return "unklar"
        }
    }

    /// Label for a finished turn that has aged past `finishedInactiveAfter`.
    ///
    /// Not part of `short(_:)` because it is not an `ActivityState`: the stored
    /// claim is still `.turnFinished` and only the projection knows the age.
    /// Distinct from `.idle`'s "bereit", which says a session is ready right
    /// now rather than that it has been ready for a while.
    public static let inactive = "inaktiv"

    /// Label for a finished turn whose sub-agents are still appending. Also
    /// not part of `short(_:)`: the stored claim stays `.turnFinished`, and
    /// only the projection knows about the background evidence. Deliberately
    /// not plain "arbeitet": the main turn IS finished and the user could
    /// type; what runs is delegated work behind it. The compact noun fits the
    /// board legend and remains the same on every surface.
    public static let backgroundActive = "Hintergrundarbeit"

    /// Secondary qualifier for a session whose main turn ended while
    /// background work was observed, and nothing verified that work's
    /// completion (`SessionSort.isBackgroundCompletionUnverified`). Appended
    /// after the primary label, never instead of it, so "braucht Freigabe"
    /// and "Fehler" stay the first words a reader or VoiceOver hears.
    public static let backgroundCompletionUnverified = "Hintergrundstatus unklar"

    /// Plural category stem for the status-item summary, or nil for states the
    /// counter does not surface (idle and unknown).
    public static func category(_ activity: ActivityState, attention: AttentionState) -> String? {
        switch activity {
        case .working: return "arbeiten"
        case .needsInput: return "braucht Eingabe"
        case .turnFinished: return "fertig"
        case .error: return "Fehler"
        case .idle, .unknown: return nil
        }
    }
}
