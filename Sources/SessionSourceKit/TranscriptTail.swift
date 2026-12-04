import Foundation

/// Classifies the newest meaningful line of a provider transcript.
///
/// Transcripts reach tens of megabytes on a normal machine (66 MB measured),
/// so there is deliberately no whole-file entry point anywhere in this module:
/// `classify` only ever sees a tail window.
///
/// The parser reads an allowlist of structural keys and returns a type that
/// cannot express text. Prompt content, tool arguments and file names are
/// dropped inside this function and never reach a caller.
public enum TranscriptTail {

    public struct Window: Equatable, Sendable {
        public var tailBytes: Int
        public var maxLineBytes: Int
        public var maxLinesScanned: Int

        public init(
            tailBytes: Int = 64 * 1024,
            maxLineBytes: Int = 512 * 1024,
            maxLinesScanned: Int = 64
        ) {
            self.tailBytes = tailBytes
            self.maxLineBytes = maxLineBytes
            self.maxLinesScanned = maxLinesScanned
        }
    }

    public struct Outcome: Equatable, Sendable {
        public var signal: TranscriptSignal?
        public var linesScanned: Int
        public var linesTooLarge: Int
        public var linesUnparsable: Int

        public init(
            signal: TranscriptSignal? = nil, linesScanned: Int = 0,
            linesTooLarge: Int = 0, linesUnparsable: Int = 0
        ) {
            self.signal = signal
            self.linesScanned = linesScanned
            self.linesTooLarge = linesTooLarge
            self.linesUnparsable = linesUnparsable
        }
    }

    /// - Parameters:
    /// What a per-provider classifier wants done with the line it was handed.
    public enum ScanStep: Equatable, Sendable {
        /// This line answers the question; stop walking backwards.
        case take(TranscriptSignal)
        /// This line says nothing (or nothing yet); keep going to older lines.
        case skip
    }

    /// Walks the tail backwards, newest line first, and hands each parsed line
    /// to `body`. Splitting, the mid-file fragment, the partially written last
    /// line and all three bounds live here so every provider gets the same
    /// treatment; only the meaning of a line differs between them.
    ///
    /// - Parameters:
    ///   - tail: the last bytes of a JSONL file, or the whole file when it is
    ///     smaller than the window.
    ///   - startsAtFileStart: false when the window was cut mid-file, in which
    ///     case the leading fragment is not a complete line.
    public static func scan(
        tail: Data, startsAtFileStart: Bool, window: Window = .init(),
        body: ([String: Any]) -> ScanStep
    ) -> Outcome {
        var lines = tail.split(separator: 0x0A, omittingEmptySubsequences: false)
        // A window cut mid-file starts inside a line; that fragment is not JSON.
        if !startsAtFileStart, !lines.isEmpty { lines.removeFirst() }
        // A file being appended to right now can end without a newline.
        if let last = lines.last, last.isEmpty {
            lines.removeLast()
        } else if !lines.isEmpty {
            lines.removeLast()
        }

        var outcome = Outcome()
        for line in lines.reversed() {
            if outcome.linesScanned >= window.maxLinesScanned { break }
            if line.isEmpty { continue }
            if line.count > window.maxLineBytes {
                // A single tool result can be megabytes. Counting is enough;
                // parsing it would defeat the point of a bounded read.
                outcome.linesTooLarge += 1
                continue
            }
            outcome.linesScanned += 1
            guard
                let object = try? JSONSerialization.jsonObject(with: Data(line))
                    as? [String: Any]
            else {
                outcome.linesUnparsable += 1
                continue
            }
            if case .take(let signal) = body(object) {
                outcome.signal = signal
                return outcome
            }
        }
        return outcome
    }

    public static func classify(
        tail: Data, startsAtFileStart: Bool, window: Window = .init(),
        now: Date? = nil, maxFutureSkew: TimeInterval = QuotaClock.futureTolerance
    ) -> Outcome {
        scan(tail: tail, startsAtFileStart: startsAtFileStart, window: window) { object in
            // Sub-agent traffic belongs to its own transcript. Attributing it to
            // the parent would make an idle parent look busy.
            if object["isSidechain"] as? Bool == true { return .skip }
            guard let signal = signal(from: object, now: now, maxFutureSkew: maxFutureSkew)
            else { return .skip }
            // Claude's transcript has many lines with no phase meaning; keep
            // walking past them. Grok instead reports its permission wait as a
            // phase of its own, which is why it can `.take` where this skips.
            if signal.phase == .indeterminate { return .skip }
            return .take(signal)
        }
    }

    // MARK: Classification

    private static func signal(
        from object: [String: Any], now: Date?, maxFutureSkew: TimeInterval
    ) -> TranscriptSignal? {
        guard let type = object["type"] as? String else { return nil }
        let at = timestamp(object["timestamp"], now: now, maxFutureSkew: maxFutureSkew)
        let message = object["message"] as? [String: Any]
        let shape = blockShape(of: message?["content"])

        switch type {
        case "assistant":
            switch message?["stop_reason"] as? String {
            case "tool_use":
                return signal(.toolRunning, at, shape)
            case "end_turn", "stop_sequence":
                return signal(.turnFinished, at, shape)
            case "max_tokens":
                return signal(.sessionLimitReached, at, shape)
            default:
                return signal(.indeterminate, at, shape)
            }
        case "user":
            if isInterruption(message?["content"]) { return signal(.interrupted, at, .text) }
            // A tool result means the model was called back; plain text means a
            // fresh user turn that no assistant line has answered yet.
            return signal(
                shape.contains(.toolResult) ? .modelCallInFlight : .userTurnStarted,
                at, shape)
        default:
            // attachment, ai-title, system, queue-operation, last-prompt,
            // file-history-*, mode, permission-mode, bridge-session, pr-link
            // and anything a future version adds.
            return signal(.indeterminate, at, shape)
        }
    }

    private static func signal(_ phase: TurnPhase, _ at: Date?, _ shape: BlockShape)
        -> TranscriptSignal?
    {
        guard let at else { return nil }
        return TranscriptSignal(phase: phase, at: at, isSidechain: false, shape: shape)
    }

    /// The two lines Claude Code writes when the user presses ESC, exactly as
    /// found in local transcripts on 2026-11-25.
    static let interruptionMarkers: Set<String> = [
        "[Request interrupted by user]",
        "[Request interrupted by user for tool use]",
    ]

    /// Whether a user line is nothing but Claude Code's interruption marker.
    /// The one place a text value is read: it is compared with two constants
    /// and dropped (owner decision 2026-11-25, ADR-026).
    private static func isInterruption(_ content: Any?) -> Bool {
        guard let blocks = content as? [[String: Any]], blocks.count == 1,
            blocks[0]["type"] as? String == "text",
            let value = blocks[0]["text"] as? String
        else { return false }
        return interruptionMarkers.contains(value)
    }

    /// Only the `type` of each block. The value is never touched.
    static func blockShape(of content: Any?) -> BlockShape {
        guard let blocks = content as? [[String: Any]] else {
            return content is String ? .text : []
        }
        var shape: BlockShape = []
        for block in blocks {
            switch block["type"] as? String {
            case "text": shape.insert(.text)
            case "tool_use": shape.insert(.toolUse)
            case "tool_result": shape.insert(.toolResult)
            case "image": shape.insert(.image)
            case "thinking", "redacted_thinking": shape.insert(.thinking)
            default: shape.insert(.other)
            }
        }
        return shape
    }

    private static let formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter = ISO8601DateFormatter()

    static func timestamp(
        _ value: Any?,
        now: Date? = nil,
        maxFutureSkew: TimeInterval = QuotaClock.futureTolerance
    ) -> Date? {
        guard let text = value as? String,
            let parsed = formatter.date(from: text) ?? plainFormatter.date(from: text)
        else { return nil }
        return boundedDate(parsed, now: now, maxFutureSkew: maxFutureSkew)
    }

    /// Epoch milliseconds, which is what Kimi writes in its `time` field. Kept
    /// separate from the ISO-8601 parse so a provider cannot accidentally read
    /// a number where a date string was expected, and bounded to a plausible
    /// range so a counter or a byte offset cannot pass for a timestamp.
    static func epochMilliseconds(
        _ value: Any?,
        now: Date? = nil,
        maxFutureSkew: TimeInterval = QuotaClock.futureTolerance
    ) -> Date? {
        let milliseconds: Double
        switch value {
        case let number as Double: milliseconds = number
        case let number as Int: milliseconds = Double(number)
        case let number as NSNumber:
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            milliseconds = number.doubleValue
        default: return nil
        }
        // 2001-09-09 to 2286-11-20 in epoch milliseconds.
        guard milliseconds >= 1_000_000_000_000, milliseconds < 10_000_000_000_000 else {
            return nil
        }
        let parsed = Date(timeIntervalSince1970: milliseconds / 1000)
        return boundedDate(parsed, now: now, maxFutureSkew: maxFutureSkew)
    }

    private static func boundedDate(
        _ parsed: Date, now: Date?, maxFutureSkew: TimeInterval
    ) -> Date? {
        guard let now else { return parsed }
        guard parsed <= now.addingTimeInterval(maxFutureSkew) else { return nil }
        return min(parsed, now)
    }
}
