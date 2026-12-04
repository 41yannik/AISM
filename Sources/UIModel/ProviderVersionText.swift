import Foundation

/// Display form of a provider CLI's `--version` line. CLIs decorate the
/// number differently ("2.1.287 (Claude Code)", "codex-cli 0.160.0"); the
/// settings details and onboarding show only the version number. Diagnostics
/// keep the raw line.
public enum ProviderVersionText {
    /// Compiled once: `display` runs from a SwiftUI body. NSRegularExpression
    /// is immutable and safe to share across threads.
    private static let versionToken = try? NSRegularExpression(
        pattern: #"(?<![0-9A-Za-z.])v?([0-9]+(?:\.[0-9]+){1,3}(?:[-+][0-9A-Za-z.-]*[0-9A-Za-z])?)"#)

    /// The first version-like token (two to four numeric parts, optional
    /// pre-release or build suffix), else the trimmed raw line.
    public static func display(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let regex = versionToken,
            let match = regex.firstMatch(
                in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
            let range = Range(match.range(at: 1), in: trimmed)
        else { return trimmed }
        return String(trimmed[range])
    }
}
