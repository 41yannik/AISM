import Foundation

/// Reads the newest allowlisted Claude Code chat title from a transcript tail.
///
/// Source of truth: lines with `type == "ai-title"` and field `aiTitle` in
/// `~/.claude/projects/<slug>/<sessionId>.jsonl`. The reader never opens
/// `history.jsonl` or `sessions-index.json`, and never decodes message bodies,
/// `content`, or `firstPrompt` — only `type` and `aiTitle`.
///
/// Prefer the **last** title in the bounded tail window (titles update). Path
/// resolution stays with the caller (same URL as `ClaudeCodeLocalSource`).
public enum ClaudeSessionLabelReader {

    /// Only the named title keys. Unknown JSON keys are ignored by the decoder.
    private struct AITitleLine: Decodable {
        let type: String
        let aiTitle: String?
    }

    /// Loads a transcript tail via `LocalFileSystem.readTail` and returns a
    /// sanitized label, or `nil` when missing, unreadable, or out of bounds.
    public static func read(
        transcriptURL: URL,
        fileSystem: LocalFileSystem,
        window: TranscriptTail.Window = .init()
    ) -> SessionDisplayLabel? {
        guard let tail = fileSystem.readTail(transcriptURL, window.tailBytes) else {
            return nil
        }
        let observedAt = fileSystem.attributes(transcriptURL)?.modifiedAt
        return read(
            tail: tail.data,
            startsAtFileStart: tail.startsAtFileStart,
            window: window,
            observedAt: observedAt)
    }

    /// Pure path for tests and callers that already hold tail bytes.
    public static func read(
        tail: Data,
        startsAtFileStart: Bool = true,
        window: TranscriptTail.Window = .init(),
        observedAt: Date? = nil
    ) -> SessionDisplayLabel? {
        var lines = tail.split(separator: 0x0A, omittingEmptySubsequences: false)
        // Mid-file window starts inside a line; that fragment is not JSON.
        if !startsAtFileStart, !lines.isEmpty { lines.removeFirst() }
        // Live append can end without a newline; drop the incomplete last line.
        if let last = lines.last, last.isEmpty {
            lines.removeLast()
        } else if !lines.isEmpty {
            lines.removeLast()
        }

        var scanned = 0
        for line in lines.reversed() {
            if scanned >= window.maxLinesScanned { break }
            if line.isEmpty { continue }
            if line.count > window.maxLineBytes { continue }
            scanned += 1
            guard let decoded = try? JSONDecoder().decode(AITitleLine.self, from: Data(line)),
                decoded.type == "ai-title",
                let raw = decoded.aiTitle,
                let text = SessionDisplayLabelSanitizer.sanitize(raw)
            else {
                continue
            }
            return SessionDisplayLabel(
                text: text,
                source: .claudeAITitle,
                observedAt: observedAt)
        }
        return nil
    }
}
