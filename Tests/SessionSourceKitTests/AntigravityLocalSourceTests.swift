import DomainCore
import Foundation
import XCTest
@testable import SessionSourceKit

final class AntigravityLocalSourceTests: XCTestCase {

    let home = URL(fileURLWithPath: "/fake/home")
    let now = Date(timeIntervalSince1970: 1_785_067_200)
    var fs: FakeFileSystem!

    override func setUp() {
        fs = FakeFileSystem()
        fs.addDirectory(home.appendingPathComponent(".gemini/antigravity/brain"))
    }

    private func transcriptURL(
        root: String = ".gemini/antigravity/brain",
        sessionID: String
    ) -> URL {
        home.appendingPathComponent(root)
            .appendingPathComponent(sessionID)
            .appendingPathComponent(".system_generated/logs/transcript.jsonl")
    }

    private func addBrainSession(
        root: String = ".gemini/antigravity/brain",
        sessionID: String,
        lines: [[String: Any]],
        modifiedAt: Date? = nil
    ) {
        let dir = home.appendingPathComponent(root).appendingPathComponent(sessionID)
        fs.addDirectory(home.appendingPathComponent(root))
        fs.addDirectory(dir)
        fs.addJSONL(
            transcriptURL(root: root, sessionID: sessionID),
            lines: lines,
            modifiedAt: modifiedAt ?? now.addingTimeInterval(-30))
    }

    // MARK: AntigravityLocalSource

    func testScansAllThreeBrainDirectoriesAndMapsStructuralPhases() throws {
        addBrainSession(
            root: ".gemini/antigravity/brain",
            sessionID: "ag-main",
            lines: [
                [
                    "step_index": 0, "source": "USER_EXPLICIT", "type": "USER_INPUT",
                    "status": "DONE", "created_at": "2026-07-26T11:58:00Z",
                    "content": "PRIVATE_PROMPT_CANARY",
                ],
                [
                    "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE",
                    "status": "DONE", "created_at": "2026-07-26T11:59:00Z",
                    "content": "PRIVATE_ANSWER_CANARY",
                    "thinking": "PRIVATE_THINKING_CANARY",
                ],
            ])
        addBrainSession(
            root: ".gemini/antigravity-ide/brain",
            sessionID: "ag-ide",
            lines: [
                [
                    "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE",
                    "status": "DONE", "created_at": "2026-07-26T11:59:10Z",
                    "tool_calls": [["name": "run_command", "args": ["cmd": "PRIVATE_CMD"]]],
                ]
            ])
        addBrainSession(
            root: ".gemini/antigravity-cli/brain",
            sessionID: "ag-cli",
            lines: [
                [
                    "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE",
                    "status": "DONE", "created_at": "2026-07-26T11:59:20Z",
                    "tool_calls": [["name": "ask_permission"]],
                ]
            ])

        let source = AntigravityLocalSource(home: home, fileSystem: fs.system)
        let result = source.scan(now: now)
        XCTAssertTrue(result.rosterReadable)
        XCTAssertEqual(result.sessions.count, 3)

        let byID = Dictionary(
            uniqueKeysWithValues: result.sessions.map { ($0.key.providerSessionID, $0) })
        XCTAssertEqual(byID["ag-main"]?.phase, .turnFinished)
        XCTAssertEqual(byID["ag-main"]?.basis, .structural)
        XCTAssertEqual(byID["ag-ide"]?.phase, .toolRunning)
        XCTAssertEqual(byID["ag-cli"]?.phase, .awaitingUserPermission)

        let dumped = String(reflecting: result)
        for canary in [
            "PRIVATE_PROMPT_CANARY", "PRIVATE_ANSWER_CANARY",
            "PRIVATE_THINKING_CANARY", "PRIVATE_CMD",
        ] {
            XCTAssertFalse(dumped.contains(canary), canary)
        }
    }

    func testSubagentConversationsAreSuppressedAndRollUpBackgroundActivity() throws {
        let childModified = now.addingTimeInterval(-5)
        addBrainSession(
            sessionID: "parent-1",
            lines: [
                [
                    "step_index": 1, "source": "MODEL", "type": "PLANNER_RESPONSE",
                    "status": "DONE", "created_at": "2026-07-26T11:58:00Z",
                    "tool_calls": [
                        ["name": "send_message", "args": ["Recipient": "child-1"]]
                    ],
                ],
                [
                    "step_index": 2, "source": "MODEL", "type": "PLANNER_RESPONSE",
                    "status": "DONE", "created_at": "2026-07-26T11:59:00Z",
                ],
            ],
            modifiedAt: now.addingTimeInterval(-60))
        addBrainSession(
            sessionID: "child-1",
            lines: [
                [
                    "step_index": 0, "source": "MODEL", "type": "PLANNER_RESPONSE",
                    "status": "DONE", "created_at": "2026-07-26T11:59:55Z",
                ]
            ],
            modifiedAt: childModified)

        let source = AntigravityLocalSource(home: home, fileSystem: fs.system)
        let result = source.scan(now: now)

        XCTAssertEqual(result.sessions.map(\.key.providerSessionID), ["parent-1"])
        XCTAssertEqual(result.sessions.first?.backgroundActivityAt, childModified)
        XCTAssertEqual(
            result.excludedSessions,
            [SessionKey(provider: "antigravity", providerSessionID: "child-1")])
        XCTAssertEqual(result.diagnostics.subagentsExcluded, 1)

        // Unchanged scan retains tail-discovered child links instead of flapping child-1 back in.
        let knownFacts: KnownFileFacts = [
            SessionKey(provider: "antigravity", providerSessionID: "parent-1").storageKey:
                FileFacts(size: result.sessions[0].transcriptSize!, modifiedAt: now.addingTimeInterval(-60))
        ]
        let second = source.scan(now: now, previous: knownFacts)
        XCTAssertEqual(second.sessions.map(\.key.providerSessionID), ["parent-1"])
        XCTAssertEqual(
            second.excludedSessions,
            [SessionKey(provider: "antigravity", providerSessionID: "child-1")])
    }

    // MARK: AntigravityQuotaFile & AntigravityStatusLineBridge

    func testQuotaSnapshotParsesRemainingFractionResetTimeAndAllowlistedPlanTier() throws {
        let json: [String: Any] = [
            "plan_tier": "Ultra",
            "quota": [
                "five_hour": [
                    "remaining_fraction": 0.25,
                    "reset_time": "2026-07-26T15:00:00Z",
                ],
                "seven_day": [
                    "remaining_fraction": 0.6,
                    "reset_time": "2026-08-02T00:00:00Z",
                ],
            ],
        ]
        let snapshot = try XCTUnwrap(
            AntigravityQuotaFile.snapshot(fromStatusLineJSON: json, now: now))
        XCTAssertEqual(snapshot.planTier, .ultra)
        let windows = AntigravityQuotaFile.usageWindows(from: snapshot, now: now)
        XCTAssertEqual(windows.count, 2)
        XCTAssertEqual(windows[0].windowMinutes, 300)
        XCTAssertEqual(windows[0].usedPercent, 75, accuracy: 0.001)
        XCTAssertEqual(windows[1].windowMinutes, 10_080)
        XCTAssertEqual(windows[1].usedPercent, 40, accuracy: 0.001)

        // Unknown plan tier and boolean/out-of-range remaining fractions fail closed.
        let bad: [String: Any] = [
            "plan_tier": "SECRET-INTERNAL-TIER",
            "quota": [
                "five_hour": ["remaining_fraction": true],
                "seven_day": ["remaining_fraction": 1.5],
                "daily": ["remaining_fraction": 0.5, "reset_time": "not-a-date"],
            ],
        ]
        XCTAssertNil(AntigravityQuotaFile.snapshot(fromStatusLineJSON: bad, now: now))
    }

    func testQuotaFileWriteSetsOwnerOnlyPermissionsAndSessionTokensExposeUsage() throws {
        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-ag-quota-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }

        let quotaURL = AntigravityQuotaFile.url(home: tempHome)
        let sessionUsageURL = AntigravityQuotaFile.sessionUsageURL(home: tempHome)
        let payload: [String: Any] = [
            "plan_tier": "Pro",
            "session_id": "ag-live-1",
            "cwd": "/tmp/project",
            "model": ["id": "gemini-3-pro", "display_name": "Gemini 3 Pro"],
            "quota": [
                "five_hour": [
                    "remaining_fraction": 0.4,
                    "reset_time": "2026-07-26T15:00:00Z",
                ]
            ],
            "context_window": [
                "total_input_tokens": 12_000,
                "total_output_tokens": 3_400,
                "current_usage": [
                    "cache_read_input_tokens": 500,
                    "cache_creation_input_tokens": 100,
                ],
            ],
        ]

        let snapshot = try XCTUnwrap(
            AntigravityQuotaFile.snapshot(fromStatusLineJSON: payload, now: now))
        try AntigravityQuotaFile.write(snapshot, to: quotaURL)
        try AntigravityQuotaFile.recordSessionTokens(
            fromStatusLineJSON: payload, to: sessionUsageURL, now: now)

        let quotaPerms =
            try FileManager.default.attributesOfItem(atPath: quotaURL.path)[.posixPermissions]
            as? NSNumber
        XCTAssertEqual(quotaPerms?.intValue, 0o600)

        let sessionPerms =
            try FileManager.default.attributesOfItem(atPath: sessionUsageURL.path)[
                .posixPermissions] as? NSNumber
        XCTAssertEqual(sessionPerms?.intValue, 0o600)

        let source = AntigravityLocalSource(home: tempHome, fileSystem: .live)
        let usage = source.scanUsage(now: now, previous: .empty)
        XCTAssertTrue(usage.sourceReadable)
        let sample = try XCTUnwrap(usage.samples["antigravity#ag-live-1"])
        XCTAssertEqual(sample.derivedAccountMode, .subscription)
        XCTAssertEqual(sample.windows.count, 1)
        XCTAssertEqual(sample.windows[0].usedPercent, 60, accuracy: 0.001)
        XCTAssertEqual(
            sample.totalsByModel["gemini-3-pro"],
            UsageTokenTotals(
                inputTokens: 12_000, outputTokens: 3_400,
                cacheReadTokens: 500, cacheWriteTokens: 100))
    }

    func testStatusLineBridgeMatchesAntigravityAliasesOnly() {
        XCTAssertTrue(AntigravityStatusLineBridge.handlesProvider("antigravity"))
        XCTAssertTrue(AntigravityStatusLineBridge.handlesProvider("agy"))
        XCTAssertFalse(AntigravityStatusLineBridge.handlesProvider("claude-code"))
        XCTAssertFalse(AntigravityStatusLineBridge.handlesProvider(nil))
    }
}
