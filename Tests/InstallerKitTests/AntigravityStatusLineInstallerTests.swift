import XCTest
@testable import InstallerKit

final class AntigravityStatusLineInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private var relay: RelayInvocation!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-agy-statusline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
        relay = RelayInvocation(executable: "/Applications/AISM.app/Contents/MacOS/aism-relay")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeCLIDirectory() throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".gemini/antigravity-cli"),
            withIntermediateDirectories: true)
    }

    func testDoesNotCreateAntigravityCLIDirectoryWhenOnlyAntigravityExists() throws {
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(".gemini/antigravity"),
            withIntermediateDirectories: true)

        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let agy = try XCTUnwrap(results.first { $0.provider == "antigravity" })
        XCTAssertEqual(agy.state, .configured)
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: paths.antigravityStatusLine.path),
            "statusLine settings must not be created without .gemini/antigravity-cli")
        XCTAssertTrue(agy.channels.contains { $0.channel == .hooks && $0.state == .configuredUnverified })
        XCTAssertTrue(agy.channels.contains { $0.channel == .localRecovery && $0.state == .configuredUnverified })
    }

    func testInstallsWrapsRestoresAndIsIdempotentWhenCLIDirectoryExists() throws {
        try makeCLIDirectory()
        let foreign = ["statusLine": ["type": "command", "command": "starship prompt --ag"]]
        try JSONSerialization.data(withJSONObject: foreign, options: [.prettyPrinted])
            .write(to: paths.antigravityStatusLine)

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let agy = try XCTUnwrap(first.first { $0.provider == "antigravity" })
        XCTAssertEqual(agy.state, .configured)

        let writtenData = try Data(contentsOf: paths.antigravityStatusLine)
        let rootJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: writtenData) as? [String: Any])
        let statusLine = try XCTUnwrap(rootJSON["statusLine"] as? [String: Any])
        XCTAssertEqual(statusLine["type"] as? String, "command")
        XCTAssertEqual(statusLine["enabled"] as? Bool, true)
        XCTAssertEqual(statusLine["stack_with_default"] as? Bool, true)
        let command = try XCTUnwrap(statusLine["command"] as? String)
        XCTAssertTrue(command.contains("statusline --provider antigravity"))
        XCTAssertTrue(command.contains("--wrap"))

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(second.first { $0.provider == "antigravity" }?.state, .unchanged)

        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        let agyStatus = try XCTUnwrap(status.first { $0.provider == "antigravity" })
        XCTAssertEqual(agyStatus.state, .configured)
        XCTAssertTrue(agyStatus.channels.contains { $0.channel == .hooks })
        XCTAssertTrue(agyStatus.channels.contains { $0.channel == .localRecovery })

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(removed.first { $0.provider == "antigravity" }?.state, .configured)
        let restoredData = try Data(contentsOf: paths.antigravityStatusLine)
        let restoredJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: restoredData) as? [String: Any])
        let restoredLine = try XCTUnwrap(restoredJSON["statusLine"] as? [String: Any])
        XCTAssertEqual(restoredLine["command"] as? String, "starship prompt --ag")
    }

    func testAStatusLineTheUserDisabledStaysDisabled() throws {
        try makeCLIDirectory()
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        var rootJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: paths.antigravityStatusLine))
                as? [String: Any])
        var line = try XCTUnwrap(rootJSON["statusLine"] as? [String: Any])
        line["enabled"] = false
        rootJSON["statusLine"] = line
        let disabled = try JSONSerialization.data(withJSONObject: rootJSON)
        try disabled.write(to: paths.antigravityStatusLine)

        let again = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(again.first { $0.provider == "antigravity" }?.state, .unchanged)
        XCTAssertEqual(try Data(contentsOf: paths.antigravityStatusLine), disabled)
        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(status.first { $0.provider == "antigravity" }?.state, .configured)
    }

    func testRepairingADisabledStatusLineKeepsItDisabled() throws {
        try makeCLIDirectory()
        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        var rootJSON = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: paths.antigravityStatusLine))
                as? [String: Any])
        var line = try XCTUnwrap(rootJSON["statusLine"] as? [String: Any])
        line["enabled"] = false
        line.removeValue(forKey: "stack_with_default")
        rootJSON["statusLine"] = line
        try JSONSerialization.data(withJSONObject: rootJSON).write(to: paths.antigravityStatusLine)

        _ = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let after = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: paths.antigravityStatusLine))
                as? [String: Any])
        let repaired = try XCTUnwrap(after["statusLine"] as? [String: Any])
        XCTAssertEqual(repaired["enabled"] as? Bool, false)
        XCTAssertEqual(repaired["stack_with_default"] as? Bool, true)
    }

    func testMalformedStatusLineBlocksWithoutOverwriting() throws {
        try makeCLIDirectory()
        let raw = Data("{\"statusLine\": 123}".utf8)
        try raw.write(to: paths.antigravityStatusLine)

        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let agy = try XCTUnwrap(results.first { $0.provider == "antigravity" })
        XCTAssertEqual(agy.state, .blocked)
        XCTAssertEqual(agy.reason, .malformedConfiguration)
        XCTAssertEqual(try Data(contentsOf: paths.antigravityStatusLine), raw)
    }

    /// A-05 rest: uninstalling a wrapped foreign status line restores the
    /// exact original `stack_with_default` value (`false`, `true`, or absent).
    func testUninstallRestoresOriginalStackWithDefaultValue() throws {
        try makeCLIDirectory()
        let cases: [(initial: Bool?, label: String)] = [
            (false, "false"),
            (true, "true"),
            (nil, "absent"),
        ]
        for testCase in cases {
            var foreign: [String: Any] = [
                "type": "command",
                "command": "/usr/local/bin/my-status",
                "enabled": true,
            ]
            if let initial = testCase.initial {
                foreign["stack_with_default"] = initial
            }
            let raw = try JSONSerialization.data(withJSONObject: ["statusLine": foreign])
            try raw.write(to: paths.antigravityStatusLine)

            let installed = try AntigravityStatusLineInstaller.install(
                settingsURL: paths.antigravityStatusLine,
                executable: relay.executable,
                isProduction: false,
                allowRealProviders: true,
                realHome: nil)
            XCTAssertTrue(installed.changed, testCase.label)

            let during = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: paths.antigravityStatusLine))
                    as? [String: Any])
            let duringLine = try XCTUnwrap(during["statusLine"] as? [String: Any])
            XCTAssertEqual(duringLine["stack_with_default"] as? Bool, true, testCase.label)

            let uninstalled = try AntigravityStatusLineInstaller.uninstall(
                settingsURL: paths.antigravityStatusLine,
                executable: relay.executable,
                isProduction: false,
                allowRealProviders: true,
                realHome: nil)
            XCTAssertTrue(uninstalled.changed, testCase.label)

            let after = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(contentsOf: paths.antigravityStatusLine))
                    as? [String: Any])
            let restored = try XCTUnwrap(after["statusLine"] as? [String: Any])
            XCTAssertEqual(restored["command"] as? String, "/usr/local/bin/my-status", testCase.label)
            if let expected = testCase.initial {
                XCTAssertEqual(restored["stack_with_default"] as? Bool, expected, testCase.label)
            } else {
                XCTAssertNil(restored["stack_with_default"], testCase.label)
            }
        }
    }
}
