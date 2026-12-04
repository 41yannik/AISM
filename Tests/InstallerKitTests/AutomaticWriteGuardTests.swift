import XCTest
@testable import InstallerKit

/// The 60-second reconcile tick wrote to files AISM does not own with no rate
/// limit and no audit trail, while the only existing brake
/// (`IntegrationGuardian`) is structurally Claude-only. This guards the brake
/// that now sits where every provider passes.
final class AutomaticWriteGuardTests: XCTestCase {

    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    func testFirstRunIsPermitted() {
        let guardian = AutomaticWriteGuard()
        XCTAssertNil(guardian.permitWrites(now: start))
    }

    func testASecondWriteWithinTheMinimumIntervalIsRefused() {
        let guardian = AutomaticWriteGuard()
        guardian.recordWrite(now: start)

        XCTAssertEqual(
            guardian.permitWrites(now: start.addingTimeInterval(60)), .tooSoon)
        XCTAssertEqual(
            guardian.permitWrites(now: start.addingTimeInterval(299)), .tooSoon)
        XCTAssertNil(guardian.permitWrites(now: start.addingTimeInterval(300)))
    }

    func testDailyBudgetIsExhaustedAfterThreeWrites() {
        let guardian = AutomaticWriteGuard()
        for step in 0..<3 {
            guardian.recordWrite(now: start.addingTimeInterval(Double(step) * 400))
        }

        XCTAssertEqual(
            guardian.permitWrites(now: start.addingTimeInterval(2_000)),
            .dailyBudgetExhausted)
        // The window rolls: a day after the first write there is room again.
        XCTAssertNil(guardian.permitWrites(now: start.addingTimeInterval(86_400 + 900)))
    }

    /// The backstop: even a caller that spaces its writes far enough apart to
    /// satisfy interval and daily budget cannot write forever.
    func testProcessBudgetIsAFinalCeiling() {
        let guardian = AutomaticWriteGuard()
        var now = start
        for _ in 0..<20 {
            XCTAssertNil(guardian.permitWrites(now: now))
            guardian.recordWrite(now: now)
            now = now.addingTimeInterval(86_400)  // never hits day or interval
        }

        XCTAssertEqual(guardian.writeCount, 20)
        XCTAssertEqual(
            guardian.permitWrites(now: now.addingTimeInterval(86_400)),
            .processBudgetExhausted)
        // And it never comes back, which is the point of a process ceiling.
        XCTAssertEqual(
            guardian.permitWrites(now: now.addingTimeInterval(86_400 * 400)),
            .processBudgetExhausted)
    }

    func testQuietRunsCostNothing() {
        let guardian = AutomaticWriteGuard()
        for step in 0..<100 {
            XCTAssertNil(
                guardian.permitWrites(now: start.addingTimeInterval(Double(step) * 60)),
                "a run that changes nothing must never be rationed")
        }
        XCTAssertEqual(guardian.writeCount, 0)
    }

    func testRefusalIsVisibleInTheReconcileResultRatherThanSilent() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let settings = directory.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: ["hooks": [:]]).write(to: settings)
        let before = try Data(contentsOf: settings)

        let guardian = AutomaticWriteGuard(
            limits: .init(minimumInterval: 300, maxWritesPerDay: 3, maxWritesPerProcess: 0))
        let results = ProviderIntegrationManager.reconcile(
            paths: ProviderConfigurationPaths(root: directory, claude: settings),
            relayInvocation: RelayInvocation(executable: "/usr/bin/true"),
            now: start,
            writeGuard: guardian)

        XCTAssertFalse(results.isEmpty)
        for result in results {
            XCTAssertEqual(result.state, .blocked)
            XCTAssertEqual(result.reason, .automaticWriteBudgetExhausted)
        }
        XCTAssertEqual(
            try Data(contentsOf: settings), before,
            "a refused run must not touch the file at all")
    }

    /// Passing no guard still means no rationing, and that is now reserved for
    /// tests and one-off tooling.
    ///
    /// The first version of this test described the production state: two
    /// unattended callers passed no guard, so this test quietly certified the
    /// very gap it was meant to guard against. Every production caller now
    /// passes `.shared`; what remains here is the behaviour of the parameter
    /// itself, not a statement about the app.
    func testNoGuardMeansNoRationing() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = directory.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: ["hooks": [:]]).write(to: settings)

        for _ in 0..<5 {
            let results = ProviderIntegrationManager.reconcile(
                paths: ProviderConfigurationPaths(root: directory, claude: settings),
                relayInvocation: RelayInvocation(executable: "/usr/bin/true"),
                now: start)
            XCTAssertFalse(results.contains { $0.reason == .automaticWriteBudgetExhausted })
        }
    }

    /// B-6: a refused run must name providers the way the rest of the product
    /// does, otherwise the entry cannot be matched against status or audit.
    func testRefusalUsesTheProductWideProviderIdentifiers() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-guard-names-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = directory.appendingPathComponent("settings.json")
        try JSONSerialization.data(withJSONObject: ["hooks": [:]]).write(to: settings)

        let exhausted = AutomaticWriteGuard(
            limits: .init(minimumInterval: 300, maxWritesPerDay: 3, maxWritesPerProcess: 0))
        let refused = ProviderIntegrationManager.reconcile(
            paths: ProviderConfigurationPaths(root: directory, claude: settings),
            relayInvocation: RelayInvocation(executable: "/usr/bin/true"),
            now: start,
            writeGuard: exhausted)

        let names = Set(refused.map(\.provider))
        XCTAssertEqual(
            names,
            [
                "claude-code", "codex", "gemini-cli", "grok", "kimi-code",
                "qwen-code", "opencode", "mimo-code", "muse-code", "cursor",
                "antigravity", "cline", "droid", "mistral-vibe",
            ])
    }

    /// The distinction the app makes between triggers, tested where it is
    /// decidable: a run that passes no guard writes, one whose guard is
    /// exhausted does not. The app maps `manual` to the first and `launch`,
    /// `wake` and `relayPathChange` to the second.
    ///
    /// Without this, the silent-refusal defect had no test at all: routing a
    /// user's repair through an exhausted guard looked exactly like a quiet
    /// success.
    func testAnExhaustedGuardRefusesWhileNoGuardStillWrites() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-trigger-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let settings = directory.appendingPathComponent("settings.json")
        let relay = RelayInvocation(executable: "/usr/bin/true")

        func reconcile(withGuard guardian: AutomaticWriteGuard?) -> [ProviderIntegrationResult] {
            ProviderIntegrationManager.reconcile(
                paths: ProviderConfigurationPaths(root: directory, claude: settings),
                relayInvocation: relay,
                now: start,
                writeGuard: guardian)
        }

        try JSONSerialization.data(withJSONObject: ["hooks": [:]]).write(to: settings)
        let exhausted = AutomaticWriteGuard(
            limits: .init(minimumInterval: 300, maxWritesPerDay: 3, maxWritesPerProcess: 0))

        let refused = reconcile(withGuard: exhausted)
        XCTAssertTrue(
            refused.allSatisfy { $0.reason == .automaticWriteBudgetExhausted },
            "an unattended trigger with an exhausted budget must not write")
        let afterRefusal = try Data(contentsOf: settings)

        let allowed = reconcile(withGuard: nil)
        XCTAssertTrue(
            allowed.contains { $0.state == .configured },
            "a user action passes no guard and must be able to write")
        XCTAssertNotEqual(
            try Data(contentsOf: settings), afterRefusal,
            "the unguarded run is the one that changed the file")
    }
}
