import XCTest
import DomainCore
@testable import SessionSourceKit

/// Mechanical enforcement of the privacy boundary.
///
/// The rule "read structure, never content" is only as good as the types that
/// carry the result. These tests walk the observation vocabulary with `Mirror`
/// and fail if anyone ever adds a free-text field, which is the shape every
/// accidental leak would have to take.
final class SchemaShapeTests: XCTestCase {

    /// Paths are the only strings the domain already carries anyway.
    let allowedStringProperties: Set<String> = ["cwd", "workspaceRoot"]

    private func stringProperties(of value: Any, path: String = "") -> [String] {
        let mirror = Mirror(reflecting: value)
        var found: [String] = []
        for child in mirror.children {
            let label = child.label ?? "?"
            let fullPath = path.isEmpty ? label : "\(path).\(label)"
            // SessionKey is an identifier pair the domain owns.
            if child.value is SessionKey { continue }
            // A nil optional of ANY type satisfies `is String?` in Swift, so
            // the dynamic type decides whether this field is string-typed at
            // all; without this check every nil field would read as a leak.
            let typeName = String(describing: type(of: child.value))
            let isStringTyped = typeName == "String" || typeName == "Optional<String>"
            if child.value is String || isStringTyped {
                let unwrapped = Mirror(reflecting: child.value)
                let isOptionalNil =
                    unwrapped.displayStyle == .optional
                    && unwrapped.children.isEmpty
                if child.value is String || !isOptionalNil || true {
                    if !allowedStringProperties.contains(label) { found.append(fullPath) }
                }
                continue
            }
            if child.value is Date || child.value is Date? { continue }
            if let displayStyle = Mirror(reflecting: child.value).displayStyle,
                displayStyle == .struct || displayStyle == .class
            {
                found += stringProperties(of: child.value, path: fullPath)
            }
        }
        return found
    }

    /// Self-check: a detector that never fires proves nothing.
    func testTheDetectorActuallyFindsFreeTextFields() {
        struct Leaky {
            let cwd = "/repo"  // allowed
            let key = SessionKey(provider: "p", providerSessionID: "s")  // allowed
            let at = Date()  // allowed
            let promptPreview = "LEAK"  // must be reported
            let nested = Nested()
        }
        struct Nested { let title = "ALSO-LEAK" }

        XCTAssertEqual(
            stringProperties(of: Leaky()).sorted(),
            ["nested.title", "promptPreview"])
    }

    func testObservedSessionCarriesNoFreeTextField() {
        let session = ObservedSession(
            key: SessionKey(provider: "claude-code", providerSessionID: "s1"),
            pid: 1, processStartTimeMicros: 2, cwd: "/repo", workspaceRoot: "/repo",
            startedAt: Date(), phase: .toolRunning, phaseAt: Date(),
            transcriptAdvancedAt: Date(), transcriptSize: 3, basis: .structural,
            backgroundActivityAt: Date())
        XCTAssertEqual(stringProperties(of: session), [])
    }

    func testTranscriptSignalCarriesNoFreeTextField() {
        let signal = TranscriptSignal(
            phase: .toolRunning, at: Date(),
            isSidechain: false, shape: [.toolUse])
        XCTAssertEqual(stringProperties(of: signal), [])
    }

    func testTranscriptOutcomeCarriesNoFreeTextField() {
        let outcome = TranscriptTail.Outcome(
            signal: TranscriptSignal(
                phase: .turnFinished, at: Date(),
                isSidechain: false, shape: [.text]),
            linesScanned: 1)
        XCTAssertEqual(stringProperties(of: outcome), [])
    }

    func testSourceDiagnosticsAreCountersOnly() {
        XCTAssertEqual(stringProperties(of: SourceDiagnostics()), [])
    }

    /// The usage vocabulary may carry numeric counters and bounded model
    /// identifiers (the `totalsByModel` keys), but no free-text field. The
    /// `DerivedAccountMode` enum is payload-free by construction: the raw
    /// Codex plan string is mapped onto cases at parse time and dropped.
    func testUsageVocabularyCarriesNoFreeTextField() {
        let window = UsageWindow(
            validatedPercent: 83, windowMinutes: 10_080,
            resetsAtEpochSeconds: 1_787_301_745)!
        XCTAssertEqual(stringProperties(of: window), [])

        let sample = SessionUsageSample(
            totalsByModel: [
                "claude-sonnet-5": UsageTokenTotals(inputTokens: 1, outputTokens: 2)
            ],
            scope: .sinceObservationStart,
            derivedAccountMode: .apiCredits,
            windows: [window],
            quotaObservedAt: Date(),
            observedAt: Date())
        XCTAssertEqual(stringProperties(of: sample), [])

        let accumulator = UsageAccumulator(
            byteOffset: 12,
            totalsByModel: ["gpt-5.6-sol": UsageTokenTotals(inputTokens: 3)],
            scope: .providerSessionTotal,
            derivedAccountMode: .subscription,
            windows: [window],
            lastUsageAt: Date())
        XCTAssertEqual(stringProperties(of: accumulator), [])
    }

    /// A full scan of a realistic fixture must not surface a single token from
    /// the input, whatever shape the parser takes internally.
    func testAFullScanLeaksNothingFromTheInput() {
        let home = URL(fileURLWithPath: "/fake/home")
        let fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".claude/sessions"))
        fs.addDirectory(home.appendingPathComponent(".claude/projects"))
        fs.addFile(
            home.appendingPathComponent(".claude/sessions/1.json"),
            json: [
                "pid": 1, "sessionId": "s1", "cwd": "/repo", "startedAt": 3_000_000_000.0,
                "name": "LEAK-NAME", "nameSource": "derived",
            ])
        fs.addJSONL(
            home.appendingPathComponent(".claude/projects/-repo/s1.jsonl"),
            lines: [
                [
                    "type": "user", "timestamp": "2026-07-26T13:00:00.000Z",
                    "message": ["role": "user", "content": [["type": "text", "text": "LEAK-PROMPT"]]],
                ],
                [
                    "type": "assistant", "timestamp": "2026-07-26T13:00:05.000Z",
                    "message": [
                        "role": "assistant", "stop_reason": "tool_use",
                        "content": [
                            [
                                "type": "tool_use", "name": "Bash",
                                "input": ["command": "LEAK-COMMAND"],
                            ]
                        ],
                    ],
                ],
            ])

        let source = ClaudeCodeLocalSource(
            home: home, fileSystem: fs.system,
            processStartTime: FakeProcessStartTime(startTimes: [1: 3_000_000_000_000]))
        let result = source.scan(now: Date(timeIntervalSince1970: 3_000_100))
        XCTAssertEqual(result.sessions.first?.phase, .toolRunning)

        let output = LocalSourceScanner.diff(
            previous: .empty, results: [("claude-code", result)],
            knownKeys: [], endedKeys: [], now: Date(timeIntervalSince1970: 3_000_100))

        for needle in ["LEAK-NAME", "LEAK-PROMPT", "LEAK-COMMAND", "Bash"] {
            XCTAssertFalse(String(describing: result).contains(needle), needle)
            XCTAssertFalse(String(describing: output.events).contains(needle), needle)
            XCTAssertFalse(String(describing: output.ledger).contains(needle), needle)
        }
    }
}
