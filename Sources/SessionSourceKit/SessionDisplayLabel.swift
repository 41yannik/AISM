import Foundation

/// Allowlisted short chat / thread label for UI projection.
///
/// Separate from the structural observation vocabulary in `ObservedSession`:
/// those types must stay free of conversation strings. This value carries only
/// a sanitizer-bounded provider title field (never prompt or answer bodies).
public struct SessionDisplayLabel: Equatable, Sendable {
    public var text: String
    public var source: SessionDisplayLabelSource
    public var observedAt: Date?

    public init(text: String, source: SessionDisplayLabelSource, observedAt: Date? = nil) {
        self.text = text
        self.source = source
        self.observedAt = observedAt
    }
}

/// Which allowlisted provider field produced the label.
public enum SessionDisplayLabelSource: String, Equatable, Sendable {
    case claudeAITitle
    case grokGeneratedTitle
    case codexThreadName
    /// Kimi `state.json.title`, read only when `isCustomTitle == true`.
    case kimiCustomTitle
    /// OpenCode `session.title` from the local SQLite database. This is a
    /// dedicated, client-maintained title column (auto-generated from the
    /// session, same trust class as Grok's `generated_title`); message and
    /// part tables are never opened.
    case opencodeSessionTitle
}

/// Hard bounds for session display labels (privacy + UI safety).
///
/// Reject-over-max: titles longer than `maxLength` are dropped entirely so we
/// never silently clip a title mid-word into something that looks definitive.
public enum SessionDisplayLabelSanitizer {
    /// Maximum accepted length in UTF-16 code units.
    public static let maxLength = 80

    /// Returns a trimmed label, or `nil` if empty, multiline, control-bearing,
    /// or longer than `maxLength` after trim.
    public static func sanitize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        // Bound is UTF-16 code units (same metric as many UI text APIs).
        if trimmed.utf16.count > maxLength { return nil }
        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) {
                return nil
            }
        }
        return trimmed
    }
}
