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

    func testOverflowPollsBoundReadsAndEventuallyReachOlderWork() {
        for index in 0..<100 {
            addBrainSession(
                sessionID: "work-\(index)",
                lines: [["type": "USER_INPUT", "created_at": "2026-07-26T11:58:00Z"]],
                modifiedAt: now.addingTimeInterval(-Double(index)))
        }
        let source = AntigravityLocalSource(home: home, fileSystem: fs.system)
        var seen = Set<SessionKey>()
        for tick in 0..<5 {
            let before = fs.tailReadCalls
            let poll = source.scanForPoll(now: now.addingTimeInterval(Double(tick)), previous: [:])
            seen.formUnion(poll.status.sessions.map(\.key))
            _ = poll.usage(.empty)
            XCTAssertLessThanOrEqual(fs.tailReadCalls - before, 32)
        }
        XCTAssertEqual(seen.count, 100)
        XCTAssertEqual(fs.tailReadCalls, 100)
    }

    func testChangedCachedSessionRefreshesFairlyDuringPersistentOverflow() throws {
        let count = 320
        for index in 0..<count {
            addBrainSession(
                sessionID: "work-\(index)",
                lines: [["type": "USER_INPUT", "created_at": "2026-07-26T11:58:00Z"]],
                modifiedAt: now.addingTimeInterval(-Double(index)))
        }
        let refreshedKey = SessionKey(provider: "antigravity", providerSessionID: "work-0")
        let deferredKey = SessionKey(provider: "antigravity", providerSessionID: "work-319")
        let previous = [
            refreshedKey.storageKey: try XCTUnwrap(fs.system.attributes(transcriptURL(sessionID: "work-0"))),
            deferredKey.storageKey: try XCTUnwrap(fs.system.attributes(transcriptURL(sessionID: "work-319"))),
        ]
        let quota = AntigravityQuotaSnapshot(
            observedAt: now.timeIntervalSince1970, planTier: .pro,
            windows: [.init(minutes: 300, usedPercent: 40, resetsAt: nil)])
        fs.addFile(AntigravityQuotaFile.url(home: home), try JSONEncoder().encode(quota))
        let source = AntigravityLocalSource(home: home, fileSystem: fs.system)
        var seen = Set<SessionKey>()
        for tick in 0..<12 {
            let stamp = now.addingTimeInterval(Double(tick))
            if tick >= 9 {
                addBrainSession(
                    sessionID: "work-0",
                    lines: [["type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-07-26T11:59:00Z"]],
                    modifiedAt: stamp)
            }
            let reads = fs.tailReadCalls
            let poll = source.scanForPoll(now: stamp, previous: tick >= 9 ? previous : [:])
            let usage = poll.usage(.empty)
            seen.formUnion(poll.status.sessions.map(\.key))
            XCTAssertLessThanOrEqual(fs.tailReadCalls - reads, AntigravityLocalSource.maxSessions)
            XCTAssertEqual(poll.status.diagnostics.transcriptsRead, fs.tailReadCalls - reads)
            if tick >= 9 {
                XCTAssertEqual(poll.status.sessions.first { $0.key == refreshedKey }?.phase, .turnFinished)
                XCTAssertFalse(poll.status.deferredSessions.contains(refreshedKey))
                XCTAssertNotNil(usage.samples[deferredKey.storageKey])
            }
        }
        XCTAssertEqual(seen.count, count)
    }

    func testOverflowRetainsChildLinkAndInvalidatesChangedTranscript() throws {
        let parent = "parent"
        let child = "child"
        let childKey = SessionKey(provider: "antigravity", providerSessionID: child)
        addBrainSession(
            sessionID: parent,
            lines: [
                [
                    "type": "PLANNER_RESPONSE", "created_at": "2026-07-26T11:58:00Z",
                    "tool_calls": [["name": "send_message", "args": ["Recipient": child]]],
                ]
            ])
        addBrainSession(sessionID: child, lines: [["type": "USER_INPUT"]])
        let source = AntigravityLocalSource(home: home, fileSystem: fs.system)
        XCTAssertTrue(source.scanForPoll(now: now, previous: [:]).status.excludedSessions.contains(childKey))

        for index in 0..<40 {
            addBrainSession(
                sessionID: "new-\(index)", lines: [["type": "USER_INPUT"]],
                modifiedAt: now.addingTimeInterval(-1))
        }
        let first = source.scanForPoll(now: now, previous: [:]).status
        XCTAssertTrue(first.deferredSessions.contains(childKey))
        let second = source.scanForPoll(now: now, previous: [:]).status
        XCTAssertTrue(second.excludedSessions.contains(childKey))
        XCTAssertFalse(second.sessions.contains { $0.key == childKey })

        let before = fs.tailReadCalls
        addBrainSession(
            sessionID: "new-0",
            lines: [
                [
                    "type": "PLANNER_RESPONSE", "status": "DONE", "created_at": "2026-07-26T11:59:00Z",
                ]
            ], modifiedAt: now)
        let updated = source.scanForPoll(now: now, previous: [:]).status
        XCTAssertEqual(fs.tailReadCalls - before, 1)
        XCTAssertEqual(updated.sessions.first { $0.key.providerSessionID == "new-0" }?.phase, .turnFinished)
    }

    func testKnownDeferredChildKeepsQuietParentInOverflowRoster() {
        let parentKey = SessionKey(provider: "antigravity", providerSessionID: "parent")
        let childKey = SessionKey(provider: "antigravity", providerSessionID: "child")
        addBrainSession(
            sessionID: "parent",
            lines: [
                [
                    "type": "PLANNER_RESPONSE", "created_at": "2026-07-26T11:58:00Z",
                    "tool_calls": [["name": "send_message", "args": ["Recipient": "child"]]],
                ]
            ], modifiedAt: now)
        let childAt = now.addingTimeInterval(-30)
        addBrainSession(sessionID: "child", lines: [["type": "USER_INPUT"]], modifiedAt: childAt)
        let source = AntigravityLocalSource(home: home, fileSystem: fs.system)
        _ = source.scanForPoll(now: now, previous: [:])
        for index in 0..<40 {
            addBrainSession(sessionID: "other-\(index)", lines: [["type": "USER_INPUT"]], modifiedAt: now.addingTimeInterval(-1))
        }
        let overflow = source.scanForPoll(now: now, previous: [:]).status
        XCTAssertTrue(overflow.deferredSessions.contains(childKey))
        XCTAssertEqual(overflow.sessions.first { $0.key == parentKey }?.backgroundActivityAt, childAt)

        let later = now.addingTimeInterval(AntigravityLocalSource.defaultLivenessWindow + 1)
        addBrainSession(sessionID: "child", lines: [["type": "USER_INPUT"]], modifiedAt: later)
        for index in 0..<40 {
            addBrainSession(sessionID: "other-\(index)", lines: [["type": "USER_INPUT"]], modifiedAt: later)
        }
        let stillPresent = source.scanForPoll(now: later, previous: [:]).status
        XCTAssertEqual(stillPresent.sessions.first { $0.key == parentKey }?.backgroundActivityAt, later)
    }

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
        let poll = source.scanForPoll(now: now, previous: [:])
        XCTAssertEqual(poll.usage(.empty).samples, usage.samples)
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

extension AntigravityLocalSourceTests {
    func testDriverSharesRosterAndKeepsUnchangedStatusUncertain() async throws {
        addBrainSession(sessionID: "sample", lines: [["type": "USER_INPUT", "source": "USER_EXPLICIT"]])
        let source = AntigravityLocalSource(home: home, fileSystem: fs.system)
        let status = source.scan(now: now)
        _ = source.scanUsage(now: now, previous: .empty)
        XCTAssertEqual(fs.listCalls, 2)
        XCTAssertEqual(fs.firstLineReadCalls, 2)
        XCTAssertEqual(fs.tailReadCalls, 2)

        let driver = LocalSourceDriver(
            sources: [source], snapshot: { .init(known: [], ended: []) },
            apply: { _ in }, now: { [now] in now })
        await driver.poll()
        XCTAssertEqual(fs.listCalls, 3)
        XCTAssertEqual(fs.firstLineReadCalls, 3)
        XCTAssertEqual(fs.tailReadCalls, 3)

        let file = transcriptURL(sessionID: "sample")
        let storageKey = try XCTUnwrap(status.sessions.first?.key.storageKey)
        let facts = [storageKey: try XCTUnwrap(fs.system.attributes(file))]
        let unchanged = source.scanForPoll(now: now, previous: facts)
        let direct = source.scan(now: now, previous: facts)
        XCTAssertEqual(unchanged.status.sessions, direct.sessions)
        XCTAssertEqual(unchanged.status.excludedSessions, direct.excludedSessions)
        XCTAssertEqual(unchanged.status.deferredSessions, direct.deferredSessions)
        XCTAssertEqual(unchanged.status.diagnostics.transcriptsRead, 1)
        XCTAssertEqual(direct.diagnostics.transcriptsRead, 0)
        XCTAssertEqual(unchanged.status.sessions.first?.basis, .unchanged)
        XCTAssertEqual(unchanged.status.sessions.first?.phase, .indeterminate)
        _ = unchanged.usage(.empty)
        XCTAssertEqual(fs.tailReadCalls, 4)
    }
}
