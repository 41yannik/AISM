import XCTest
@testable import InstallerKit

final class MistralVibeHookInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private var relay: RelayInvocation!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-vibe-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
        relay = RelayInvocation(executable: "/Applications/AISM.app/Contents/MacOS/aism-relay")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testNotDetectedLeavesVibeHomeUntouched() {
        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(results.first { $0.provider == "mistral-vibe" }?.state, .notDetected)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: paths.mistralVibe.deletingLastPathComponent().path))
    }

    func testInstallsPostAgentBlockPreservesUserConfigAndUninstalls() throws {
        try FileManager.default.createDirectory(
            at: paths.mistralVibe.deletingLastPathComponent(), withIntermediateDirectories: true)
        let initial = "active_model = \"devstral\"\n"
        try Data(initial.utf8).write(to: paths.mistralVibe)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(first.first { $0.provider == "mistral-vibe" }?.state, .configured)

        let written = try String(contentsOf: paths.mistralVibe, encoding: .utf8)
        XCTAssertTrue(written.contains("active_model = \"devstral\""))
        XCTAssertTrue(written.contains("event = \"post_agent\""))
        XCTAssertTrue(written.contains("--provider mistral-vibe"))

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(second.first { $0.provider == "mistral-vibe" }?.state, .unchanged)

        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(status.first { $0.provider == "mistral-vibe" }?.state, .configured)

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(removed.first { $0.provider == "mistral-vibe" }?.state, .configured)
        let after = try String(contentsOf: paths.mistralVibe, encoding: .utf8)
        XCTAssertTrue(after.contains("active_model = \"devstral\""))
        XCTAssertFalse(after.contains("post_agent"))
    }

    func testForeignHookConfigurationFailsClosedWithoutOverwriting() throws {
        try FileManager.default.createDirectory(
            at: paths.mistralVibe.deletingLastPathComponent(), withIntermediateDirectories: true)
        let foreign = """
            [[hooks]]
            event = "post_agent"
            command = "/usr/local/bin/custom-notify"
            """
        try Data(foreign.utf8).write(to: paths.mistralVibe)

        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let vibe = try XCTUnwrap(results.first { $0.provider == "mistral-vibe" })
        XCTAssertEqual(vibe.state, .blocked)
        XCTAssertEqual(vibe.reason, .configurationConflict)
        XCTAssertEqual(try String(contentsOf: paths.mistralVibe, encoding: .utf8), foreign)
    }

    func testCommentedHooksAllowInstallWhileWhitespaceTableHeaderFailsClosed() throws {
        try FileManager.default.createDirectory(
            at: paths.mistralVibe.deletingLastPathComponent(), withIntermediateDirectories: true)
        let commented = """
            # [[hooks]]
            # event = "post_agent"
            active_model = "devstral"
            """
        try Data(commented.utf8).write(to: paths.mistralVibe)

        let allowed = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(allowed.first { $0.provider == "mistral-vibe" }?.state, .configured)

        let spacedForeign = """
            [ [ hooks ] ]
            event = "custom_event"
            command = "/usr/local/bin/other"
            """
        try Data(spacedForeign.utf8).write(to: paths.mistralVibe)

        let blocked = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let vibe = try XCTUnwrap(blocked.first { $0.provider == "mistral-vibe" })
        XCTAssertEqual(vibe.state, .blocked)
        XCTAssertEqual(vibe.reason, .configurationConflict)
    }
}
