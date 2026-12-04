import XCTest
import DomainCore
@testable import SessionSourceKit

/// Runs the Grok classifier against a REAL `events.jsonl` instead of a fixture.
///
/// Synthetic lines prove the logic; they cannot prove that the logic matches
/// what the provider actually writes. This closes that gap on a machine that
/// has Grok installed, and skips everywhere else, which is why the file itself
/// is never checked in: it carries tool names and command arguments.
///
/// Enable with the path to a real events.jsonl:
///
///     AISM_GROK_EVENTS=~/.grok/sessions/<encoded-cwd>/<id>/events.jsonl swift test
///
/// To exercise the pending-approval branch, point it at a copy truncated after
/// a `permission_requested` line, which is byte-for-byte the state of a prompt
/// nobody has answered yet.
final class GrokRealDataLabTests: XCTestCase {

    private var eventsURL: URL? {
        guard let path = ProcessInfo.processInfo.environment["AISM_GROK_EVENTS"],
            !path.isEmpty
        else { return nil }
        return URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
    }

    func testRealEventsFileClassifiesIntoAKnownPhase() throws {
        guard let url = eventsURL else {
            throw XCTSkip("set AISM_GROK_EVENTS to a real events.jsonl")
        }
        let data = try Data(contentsOf: url)
        // Same bounded window the adapter uses, taken from the end of the file.
        let window = TranscriptTail.Window()
        let tail = data.suffix(window.tailBytes)
        let outcome = GrokLocalSource.classify(
            tail: Data(tail),
            startsAtFileStart: data.count <= window.tailBytes,
            window: window)

        let phase = try XCTUnwrap(outcome.signal?.phase, "real file produced no phase at all")
        XCTAssertNotEqual(phase, .indeterminate)
        print("AISM_GROK_EVENTS phase: \(phase.rawValue) at \(outcome.signal?.at as Any)")

        // The privacy boundary, checked on data the parser did not choose.
        let dump = String(describing: outcome)
        for needle in ["tool_name", "command", "arguments", "decision", "content"] {
            XCTAssertFalse(dump.contains(needle), "\(needle) reached the outcome")
        }
    }

    func testTruncatedAfterARequestMeansWaiting() throws {
        guard let url = eventsURL else {
            throw XCTSkip("set AISM_GROK_EVENTS to a real events.jsonl")
        }
        let data = try Data(contentsOf: url)
        var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
        // Walk back to the newest permission_requested and cut right after it.
        var cut: Int?
        for (index, line) in lines.enumerated() {
            guard
                let object = try? JSONSerialization.jsonObject(with: Data(line))
                    as? [String: Any]
            else { continue }
            if object["type"] as? String == "permission_requested" { cut = index }
        }
        guard let cut else {
            throw XCTSkip("this file holds no permission_requested line")
        }
        lines = Array(lines.prefix(cut + 1))
        let truncated = Data(lines.joined(separator: [0x0A]) + [0x0A])

        let outcome = GrokLocalSource.classify(
            tail: truncated, startsAtFileStart: true)
        XCTAssertEqual(
            outcome.signal?.phase, .awaitingUserPermission,
            "an unanswered request in real data must read as waiting")
    }
}
