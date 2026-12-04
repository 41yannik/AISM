import XCTest
@testable import InstallerKit

final class DroidHookInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private var relay: RelayInvocation!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-droid-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
        relay = RelayInvocation(executable: "/Applications/AISM.app/Contents/MacOS/aism-relay")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testDoesNotCreateFactoryDirectoryWhenDroidNotDetected() {
        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(results.first { $0.provider == "droid" }?.state, .notDetected)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: paths.droid.deletingLastPathComponent().path))
    }

    func testMergesPreservesForeignAndUninstallsCleanly() throws {
        try FileManager.default.createDirectory(
            at: paths.droid.deletingLastPathComponent(), withIntermediateDirectories: true)
        let foreign = """
            {
              "theme": "dark",
              "hooks": {
                "SessionStart": [{
                  "matcher": "*",
                  "hooks": [{"name": "foreign", "type": "command", "command": "/bin/true"}]
                }]
              }
            }
            """
        try Data(foreign.utf8).write(to: paths.droid)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(first.first { $0.provider == "droid" }?.state, .configured)

        let data = try Data(contentsOf: paths.droid)
        let rootJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(rootJSON["theme"] as? String, "dark")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("--provider droid"))

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(second.first { $0.provider == "droid" }?.state, .unchanged)

        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(status.first { $0.provider == "droid" }?.state, .configured)

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(removed.first { $0.provider == "droid" }?.state, .configured)
        let afterText = try String(contentsOf: paths.droid, encoding: .utf8)
        XCTAssertTrue(afterText.contains("/bin/true"))
        XCTAssertFalse(afterText.contains("--provider droid"))
    }
}
