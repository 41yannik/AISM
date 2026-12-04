import XCTest
import DomainCore
@testable import SessionSourceKit

/// The status-line bridge file is numbers only and fails closed: nothing in
/// it can carry text, and nothing malformed becomes a bar.
final class ClaudeQuotaFileTests: XCTestCase {

    /// The bridge's quota file and the usage probe directory follow the
    /// provider home the caller passes. In production that is the user's
    /// home; in development `EnvironmentPaths.providerHome` is a sandbox
    /// under the development data root (a literal here, SessionSourceKit does
    /// not depend on UIModel). `main.swift`'s statusline case cites this test.
    func testTheQuotaFileAndTheProbeDirectoryFollowThePassedProviderHome() {
        let rows: [(profile: String, providerHome: String)] = [
            ("production", "/Users/fixture"),
            ("development", "/Users/fixture/Library/Application Support/AISessionMonitor-Dev/provider-home"),
            ("test", "/tmp/aism-fixture-root/provider-home"),
        ]
        for row in rows {
            let home = URL(fileURLWithPath: row.providerHome, isDirectory: true)
            XCTAssertEqual(
                ClaudeQuotaFile.url(home: home).path,
                row.providerHome + "/.config/ai-session-monitor/quota/claude-code.json", row.profile)
            XCTAssertEqual(
                ClaudeUsageQuota.probeDirectory(home: home).path,
                row.providerHome + "/.config/ai-session-monitor/claude-usage", row.profile)
        }
        let production = URL(fileURLWithPath: rows[0].providerHome, isDirectory: true)
        let development = URL(fileURLWithPath: rows[1].providerHome, isDirectory: true)
        XCTAssertNotEqual(ClaudeQuotaFile.url(home: production), ClaudeQuotaFile.url(home: development))
        XCTAssertFalse(
            ClaudeQuotaFile.url(home: development).path.hasPrefix("/Users/fixture/.config/"),
            "a development quota file never lies in the real ~/.config")
    }

    private let now = Date(timeIntervalSince1970: 1_757_000_000)

    private func statusLineJSON(rateLimits: [String: Any]?) -> [String: Any] {
        var object: [String: Any] = [
            "session_id": "6a6b50ea-24fa-400f-af89-499dc7bbf3ec",
            "model": ["display_name": "Opus", "id": "claude-opus-5"],
            "context_window": ["used_percentage": 23.5],
            "cost": ["total_cost_usd": 1.23],
            "transcript_path": "/Users/someone/.claude/projects/x/y.jsonl",
        ]
        if let rateLimits { object["rate_limits"] = rateLimits }
        return object
    }

    func testSnapshotKeepsOnlyTheTwoDocumentedWindows() throws {
        let snapshot = try XCTUnwrap(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "five_hour": ["used_percentage": 23.5, "resets_at": 1_757_003_600],
                    "seven_day": ["used_percentage": 41, "resets_at": 1_757_400_000],
                    "spend_limit": ["used_percentage": 162.8, "resets_at": 1_760_000_000],
                ]), now: now))

        XCTAssertEqual(snapshot.version, ClaudeQuotaSnapshot.currentVersion)
        XCTAssertEqual(snapshot.observedAt, now.timeIntervalSince1970)
        XCTAssertEqual(
            snapshot.windows,
            [
                .init(minutes: 300, usedPercent: 23.5, resetsAt: 1_757_003_600),
                .init(minutes: 10_080, usedPercent: 41, resetsAt: 1_757_400_000),
            ])
    }

    func testSnapshotIsNilWithoutWindowsSoAPIAccountsWriteNothing() {
        XCTAssertNil(ClaudeQuotaFile.snapshot(fromStatusLineJSON: statusLineJSON(rateLimits: nil), now: now))
        XCTAssertNil(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: ["spend_limit": ["used_percentage": 12]]),
                now: now))
        XCTAssertNil(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: ["five_hour": ["used_percentage": "23"]]),
                now: now), "a string percentage is not a number and is not read")
    }

    func testOneWindowAloneIsKeptExactlyAsReported() throws {
        let snapshot = try XCTUnwrap(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "seven_day": ["used_percentage": 80]
                ]), now: now))
        XCTAssertEqual(snapshot.windows, [.init(minutes: 10_080, usedPercent: 80, resetsAt: nil)])
    }

    /// A JSON boolean is an NSNumber too, but `true` is not 1 % and not a
    /// reset: such a window is dropped, never read as a number (core rule 1).
    func testBooleanNumbersNeverBecomeAWindow() {
        XCTAssertNil(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "five_hour": ["used_percentage": true, "resets_at": 1_757_003_600]
                ]), now: now))
        XCTAssertNil(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "seven_day": ["used_percentage": 41, "resets_at": true]
                ]), now: now))
    }

    /// A reset the bridge cannot read as a positive epoch number is not "no
    /// reset": the window goes, so the expired-window guard is never bypassed.
    /// The scope is that one window; the `get_usage` reader in
    /// `ClaudeUsageQuota` voids its whole answer instead.
    func testAnUnreadableResetDropsTheWindowInsteadOfHidingTheReset() {
        let unreadable: [Any] = ["2026-10-08T10:59:59Z", "soon", 0, -60, 1e15, true]
        for reset in unreadable {
            XCTAssertNil(
                ClaudeQuotaFile.snapshot(
                    fromStatusLineJSON: statusLineJSON(rateLimits: [
                        "five_hour": ["used_percentage": 23.5, "resets_at": reset]
                    ]), now: now), "resets_at \(reset)")
        }
    }

    /// A fractional epoch is not a whole second the reset can be read as:
    /// only that window is dropped, the other one stays.
    func testAFractionalResetDropsOnlyItsWindow() throws {
        let snapshot = try XCTUnwrap(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "five_hour": ["used_percentage": 23.5, "resets_at": 1_757_003_600.5],
                    "seven_day": ["used_percentage": 41, "resets_at": 1_757_400_000],
                ]), now: now))
        XCTAssertEqual(snapshot.windows, [.init(minutes: 10_080, usedPercent: 41, resetsAt: 1_757_400_000)])
    }

    func testOneUnreadableWindowDoesNotShadowAValidOne() throws {
        let snapshot = try XCTUnwrap(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "five_hour": ["used_percentage": true],
                    "seven_day": ["used_percentage": 41, "resets_at": 1_757_400_000],
                ]), now: now))
        XCTAssertEqual(snapshot.windows, [.init(minutes: 10_080, usedPercent: 41, resetsAt: 1_757_400_000)])
    }

    func testAMissingOrNullResetStaysUnknown() throws {
        let snapshot = try XCTUnwrap(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "five_hour": ["used_percentage": 23.5],
                    "seven_day": ["used_percentage": 41, "resets_at": NSNull()],
                ]), now: now))
        XCTAssertEqual(
            snapshot.windows,
            [
                .init(minutes: 300, usedPercent: 23.5, resetsAt: nil),
                .init(minutes: 10_080, usedPercent: 41, resetsAt: nil),
            ])
    }

    func testEncodedFileCarriesNumbersOnly() throws {
        let snapshot = try XCTUnwrap(
            ClaudeQuotaFile.snapshot(
                fromStatusLineJSON: statusLineJSON(rateLimits: [
                    "five_hour": ["used_percentage": 23.5, "resets_at": 1_757_003_600]
                ]), now: now))
        let data = try ClaudeQuotaFile.encode(snapshot)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])

        XCTAssertEqual(Set(object.keys), ["version", "observedAt", "windows"])
        let windows = try XCTUnwrap(object["windows"] as? [[String: Any]])
        XCTAssertEqual(Set(windows[0].keys), ["minutes", "usedPercent", "resetsAt"])
        for value in windows[0].values {
            XCTAssertTrue(value is NSNumber, "only numbers may be written: \(value)")
        }
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("6a6b50ea"))
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("Opus"))
        XCTAssertEqual(ClaudeQuotaFile.decode(data), snapshot)
    }

    func testDecodeFailsClosedOnWrongVersionTextOrOversize() throws {
        let wrongVersion = Data(
            """
            {"version":2,"observedAt":1757000000,"windows":[{"minutes":300,"usedPercent":10}]}
            """.utf8)
        XCTAssertNil(ClaudeQuotaFile.decode(wrongVersion))

        let text = Data(
            """
            {"version":1,"observedAt":1757000000,"windows":[{"minutes":300,"usedPercent":"10"}]}
            """.utf8)
        XCTAssertNil(ClaudeQuotaFile.decode(text))

        let oversize = Data(repeating: 0x20, count: ClaudeQuotaFile.maxBytes + 1)
        XCTAssertNil(ClaudeQuotaFile.decode(oversize))

        let zero = Data(
            """
            {"version":1,"observedAt":0,"windows":[]}
            """.utf8)
        XCTAssertNil(ClaudeQuotaFile.decode(zero))
    }

    func testUsageWindowsDropOutOfRangeValuesAndSortShortToLong() {
        let snapshot = ClaudeQuotaSnapshot(
            observedAt: now.timeIntervalSince1970,
            windows: [
                .init(minutes: 10_080, usedPercent: 41, resetsAt: 1_757_400_000),
                .init(minutes: 300, usedPercent: 123, resetsAt: nil),
                .init(minutes: 300, usedPercent: 23.5, resetsAt: 1_757_003_600),
                .init(minutes: 0, usedPercent: 5, resetsAt: nil),
            ])
        let windows = ClaudeQuotaFile.usageWindows(from: snapshot)

        XCTAssertEqual(windows.map(\.windowMinutes), [300, 10_080])
        XCTAssertEqual(windows.first?.remainingPercent, 76.5)
        XCTAssertEqual(windows.first?.resetsAt, Date(timeIntervalSince1970: 1_757_003_600))
    }

    func testWriteCreatesUserOnlyFile() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-quota-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("quota/claude-code.json")
        let snapshot = ClaudeQuotaSnapshot(
            observedAt: now.timeIntervalSince1970,
            windows: [.init(minutes: 300, usedPercent: 10, resetsAt: nil)])

        try ClaudeQuotaFile.write(snapshot, to: url)

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? Int) ?? 0 & 0o777, 0o600)
        XCTAssertEqual(ClaudeQuotaFile.decode(try Data(contentsOf: url)), snapshot)
        XCTAssertEqual(
            ClaudeQuotaFile.url(home: URL(fileURLWithPath: "/h")).path,
            "/h/.config/ai-session-monitor/quota/claude-code.json")
    }

    // MARK: Leftovers of interrupted atomic writes

    private func leftoverFixture() throws -> (directory: URL, url: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-quota-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("quota")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (directory, directory.appendingPathComponent("claude-code.json"))
    }

    @discardableResult
    private func place(_ name: String, in directory: URL, bytes: Int = 0, age: TimeInterval) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data(repeating: 0x20, count: bytes).write(to: url)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func names(in directory: URL) throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    private var snapshot: ClaudeQuotaSnapshot {
        ClaudeQuotaSnapshot(
            observedAt: now.timeIntervalSince1970,
            windows: [.init(minutes: 300, usedPercent: 10, resetsAt: nil)])
    }

    func testWriteRemovesOnlyStaleEmptyAtomicLeftovers() throws {
        let (directory, url) = try leftoverFixture()
        try place("claude-code.json.sb-74801549-EoQFg9", in: directory, age: 7_200)
        try place("claude-code.json.sb-1-fresh", in: directory, age: 600)
        try place("claude-code.json.sb-2-full", in: directory, bytes: 12, age: 7_200)
        try place("claude-code.json.sb", in: directory, age: 7_200)
        try place("other.json.sb-3-x", in: directory, age: 7_200)
        try place("xclaude-code.json.sb-4-y", in: directory, age: 7_200)
        try place("unrelated", in: directory, age: 7_200)

        try ClaudeQuotaFile.write(snapshot, to: url, now: now)

        XCTAssertEqual(
            try names(in: directory),
            [
                "claude-code.json", "claude-code.json.sb-1-fresh", "claude-code.json.sb-2-full",
                "claude-code.json.sb", "other.json.sb-3-x", "xclaude-code.json.sb-4-y", "unrelated",
            ])
        XCTAssertEqual(ClaudeQuotaFile.decode(try Data(contentsOf: url)), snapshot)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(((attributes[.posixPermissions] as? Int) ?? 0) & 0o777, 0o600)
    }

    /// A custom `--quota-file` target is not ours to tidy: its own `.sb-`
    /// siblings and the default name's stay.
    func testCustomTargetNameKeepsItsLeftovers() throws {
        let (directory, _) = try leftoverFixture()
        let custom = directory.appendingPathComponent("other.json")
        try place("other.json.sb-1-old", in: directory, age: 7_200)
        try place("claude-code.json.sb-2-old", in: directory, age: 7_200)

        try ClaudeQuotaFile.write(snapshot, to: custom, now: now)

        XCTAssertEqual(
            try names(in: directory),
            ["other.json", "other.json.sb-1-old", "claude-code.json.sb-2-old"])
    }

    /// A link is not a leftover: neither it nor its (old, empty) target goes.
    func testSymlinkedLeftoverAndItsTargetStay() throws {
        let (directory, url) = try leftoverFixture()
        let target = try place("target", in: directory.deletingLastPathComponent(), age: 7_200)
        let link = directory.appendingPathComponent("claude-code.json.sb-5-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)

        try ClaudeQuotaFile.write(snapshot, to: url, now: now)

        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: link.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testLeftoverCleanupOnAMissingDirectoryIsQuiet() {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-quota-missing-\(UUID().uuidString)/claude-code.json")
        ClaudeQuotaFile.removeStaleAtomicLeftovers(of: url, now: now)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.deletingLastPathComponent().path))
    }
}
