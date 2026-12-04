import DomainCore
import Foundation
import XCTest
@testable import SessionSourceKit

final class MuseLocalSourceTests: XCTestCase {

    private let home = URL(fileURLWithPath: "/fake/home")
    private let now = Date(timeIntervalSince1970: 1_785_067_200)

    func testMuseLocalSourceParsesSessionsSuppressesSideChatsAndSetsChildEnv() throws {
        final class EnvRecorder: @unchecked Sendable {
            var capturedArgs: [String] = []
            var capturedEnv: [String: String] = [:]
        }
        let recorder = EnvRecorder()
        let payload = """
            {
              "sessions": [
                {
                  "id": "muse-main-1",
                  "cwd": "/Users/dev/project",
                  "title": "PRIVATE_MUSE_TITLE",
                  "createdAt": "2026-07-26T11:50:00Z",
                  "updatedAt": "2026-07-26T11:59:00Z",
                  "status": "running"
                },
                {
                  "id": "muse-side-1",
                  "sideOf": "muse-main-1",
                  "cwd": "/Users/dev/project",
                  "updatedAt": "2026-07-26T11:59:30Z"
                },
                {
                  "id": "../bad-id",
                  "cwd": "/Users/dev/project",
                  "updatedAt": "2026-07-26T11:59:30Z"
                }
              ]
            }
            """
        let source = MuseLocalSource(
            home: home,
            cacheLifetime: 0,
            executableResolver: { _ in "/opt/homebrew/bin/muse" },
            commandRunner: { _, args, env, _ in
                recorder.capturedArgs = args
                recorder.capturedEnv = env
                return Data(payload.utf8)
            })

        let result = source.scan(now: now)
        XCTAssertTrue(result.rosterReadable)
        XCTAssertEqual(recorder.capturedArgs, ["sessions", "--json"])
        XCTAssertEqual(recorder.capturedEnv["MUSE_NO_AUTO_UPDATE"], "1")
        XCTAssertEqual(recorder.capturedEnv["HOME"], home.path)

        XCTAssertEqual(result.sessions.map(\.key.providerSessionID), ["muse-main-1"])
        XCTAssertEqual(result.sessions.first?.phase, .indeterminate)
        XCTAssertEqual(result.sessions.first?.basis, .rosterOnly)
        XCTAssertEqual(result.sessions.first?.cwd, "/Users/dev/project")
        XCTAssertEqual(
            result.excludedSessions,
            [SessionKey(provider: "muse-code", providerSessionID: "muse-side-1")])
        XCTAssertEqual(result.diagnostics.subagentsExcluded, 1)
        XCTAssertFalse(String(reflecting: result).contains("PRIVATE_MUSE_TITLE"))
    }

    func testAnActiveStatusNeverBypassesTheLivenessWindowOrClaimsAWorkingTurn() {
        let payload = """
            [
              {"id": "muse-open-old", "cwd": "/Users/dev/p", "updatedAt": "2026-07-26T09:00:00Z",
               "status": "active"},
              {"id": "muse-open-new", "cwd": "/Users/dev/p", "updatedAt": "2026-07-26T11:59:00Z",
               "status": "active"}
            ]
            """
        let result = MuseLocalSource.parse(output: Data(payload.utf8), now: now)
        XCTAssertEqual(result.sessions.map(\.key.providerSessionID), ["muse-open-new"])
        XCTAssertEqual(result.sessions.first?.phase, .indeterminate)
        XCTAssertEqual(result.sessions.first?.basis, .rosterOnly)
    }

    func testMuseLocalSourceFailsClosedOnMissingExecutableOrMalformedJSON() {
        let missing = MuseLocalSource(home: home, executableResolver: { _ in nil })
        XCTAssertFalse(missing.scan(now: now).rosterReadable)

        let bad = MuseLocalSource(
            home: home,
            executableResolver: { _ in "/opt/homebrew/bin/muse" },
            commandRunner: { _, _, _, _ in Data("not json".utf8) })
        XCTAssertFalse(bad.scan(now: now).rosterReadable)
    }

    func testMuseUsageQuotaParsesAllowanceNotLoggedInAndFailsClosed() throws {
        let okJSON = """
            {
              "loggedIn": true,
              "limits": {
                "five_hour": {
                  "usedPercent": 42.5,
                  "resetsAt": "2026-07-26T15:00:00Z"
                },
                "weekly": {
                  "remainingPercent": 80,
                  "resetsAt": 1785600000
                }
              }
            }
            """
        guard case .reading(let reading)? = MuseUsageQuota.parse(output: Data(okJSON.utf8)) else {
            return XCTFail("expected valid MuseUsageQuota reading")
        }
        XCTAssertTrue(reading.limitsProvided)
        XCTAssertEqual(reading.windows.count, 2)
        XCTAssertEqual(reading.windows[0].windowMinutes, 300)
        XCTAssertEqual(reading.windows[0].usedPercent, 42.5, accuracy: 0.001)
        XCTAssertEqual(reading.windows[1].windowMinutes, 10_080)
        XCTAssertEqual(reading.windows[1].usedPercent, 20, accuracy: 0.001)

        XCTAssertEqual(
            MuseUsageQuota.parse(output: Data(#"{"loggedIn":false}"#.utf8)),
            .notLoggedIn)
        XCTAssertEqual(
            MuseUsageQuota.parse(output: Data(#"{"status":"unauthenticated"}"#.utf8)),
            .notLoggedIn)
        XCTAssertEqual(
            MuseUsageQuota.parse(output: Data(#"{"limitsProvided":false}"#.utf8)),
            .reading(MuseUsageQuota.Reading(windows: [], limitsProvided: false)))

        // Unknown shape, boolean utilization, or invalid reset fails closed.
        XCTAssertNil(MuseUsageQuota.parse(output: Data(#"{"unexpected":true}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(#"{"limits":{"five_hour":{"usedPercent":true}}}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(
                    #"{"limits":{"five_hour":{"usedPercent":10,"resetsAt":"invalid"}}}"#.utf8)))
    }

    /// D-02: Real `muse usage --json` `no_allowance` payload parses as
    /// `limitsProvided: false`, while absent/invalid `schemaVersion`, absent
    /// `allowance`, or unknown `reason` fail closed. Also verifies
    /// `MUSE_NO_AUTO_UPDATE=1` at the process-launch boundary.
    func testMuseUsageQuotaNoAllowanceAndChildEnvironmentBoundary() async throws {
        XCTAssertEqual(
            MuseUsageQuota.parse(
                output: Data(
                    #"{"schemaVersion":1,"allowance":null,"reason":"no_allowance","hint":null}"#.utf8)),
            .reading(MuseUsageQuota.Reading(windows: [], limitsProvided: false)))

        // Absent, boolean, or non-1 schemaVersion fails closed.
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(#"{"allowance":null,"reason":"no_allowance"}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(#"{"schemaVersion":true,"allowance":null,"reason":"no_allowance"}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(#"{"schemaVersion":2,"allowance":null,"reason":"no_allowance"}"#.utf8)))
        // Absent allowance or unknown reason fails closed.
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(#"{"schemaVersion":1,"reason":"no_allowance"}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(#"{"schemaVersion":1,"allowance":null,"reason":"api_key"}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(#"{"schemaVersion":1,"allowance":null,"reason":"server_error"}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(
                    #"{"schemaVersion":1,"allowance":null,"reason":"server_error","authenticated":false}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(
                    #"{"schemaVersion":1,"allowance":null,"reason":"server_error","limitsProvided":false}"#.utf8)))
        XCTAssertNil(
            MuseUsageQuota.parse(
                output: Data(
                    #"{"schemaVersion":1,"allowance":null,"reason":"server_error","windows":[{"window":"5h","usedPercent":10}]}"#
                        .utf8)))

        // Process-launch boundary: MuseUsageQuota.read passes MUSE_NO_AUTO_UPDATE=1.
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-muse-boundary-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let script = tempDir.appendingPathComponent("fake-muse.sh")
        let body = """
            #!/bin/sh
            if [ "$MUSE_NO_AUTO_UPDATE" = "1" ] && [ "$1" = "usage" ] && [ "$2" = "--json" ]; then
              printf '{"schemaVersion":1,"allowance":null,"reason":"no_allowance","hint":null}\\n'
              exit 0
            fi
            exit 1
            """
        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: script.path)
        let live = await MuseUsageQuota.read(
            executablePath: script.path, home: tempDir, environment: [:])
        XCTAssertEqual(
            live, .reading(MuseUsageQuota.Reading(windows: [], limitsProvided: false)))
    }
}
