import XCTest
import DomainCore
@testable import InstallerKit

/// MiMo Code receives the same AISM-owned plugin bridge as OpenCode, under
/// `~/.config/mimocode/plugins`, relaying as `mimo-code`. Unlike OpenCode it
/// is written only where its home already exists, even on an explicit run.
final class MiMoCodePluginInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private let relay = RelayInvocation(
        executable: "/Applications/AISM.app/Contents/MacOS/aism-relay",
        arguments: ["--socket", "/tmp/aism-test.sock"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-mimo-plugin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func state(_ results: [ProviderIntegrationResult]) -> ProviderConfigurationState? {
        results.first { $0.provider == "mimo-code" }?.state
    }

    func testPathsPointAtTheMiMoConfigurationHome() {
        XCTAssertEqual(
            paths.mimoCode.path,
            root.appendingPathComponent(".config/mimocode/plugins/aism-session-monitor.js").path)
        XCTAssertEqual(
            paths.mimoCodeHome.path,
            root.appendingPathComponent(".config/mimocode").path)
        XCTAssertEqual(
            paths.opencodeHome.path,
            root.appendingPathComponent(".config/opencode").path)
    }

    func testExplicitRunWithoutMiMoCreatesNothing() {
        let results = ProviderIntegrationManager.reconcile(paths: paths, relayInvocation: relay)
        XCTAssertEqual(state(results), .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.mimoCodeHome.path))
    }

    func testInstallStatusAndUninstallRelayAsMiMo() throws {
        try FileManager.default.createDirectory(
            at: paths.mimoCodeHome, withIntermediateDirectories: true)

        XCTAssertEqual(
            state(
                ProviderIntegrationManager.reconcile(
                    paths: paths, relayInvocation: relay, onlyDetected: true)), .configured)
        let content = try String(contentsOf: paths.mimoCode, encoding: .utf8)
        XCTAssertTrue(content.contains("aism-session-monitor-plugin-marker"))
        XCTAssertTrue(content.contains("[\"--provider\", \"mimo-code\""))
        XCTAssertFalse(content.contains("\"opencode\""))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: paths.opencode.path),
            "MiMo's install must not touch OpenCode's managed file")

        XCTAssertEqual(
            state(
                ProviderIntegrationManager.status(
                    paths: paths, relayInvocation: relay, probe: { _ in .ok })), .configured)
        XCTAssertEqual(
            state(
                ProviderIntegrationManager.reconcile(
                    paths: paths, relayInvocation: relay, onlyDetected: true)), .unchanged)

        XCTAssertEqual(
            state(
                ProviderIntegrationManager.uninstallAll(
                    paths: paths, relayInvocation: relay)), .configured)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.mimoCode.path))
    }

    func testAnOpenCodePluginAtMiMosPathIsDriftNotAConflict() throws {
        try FileManager.default.createDirectory(
            at: paths.mimoCode.deletingLastPathComponent(), withIntermediateDirectories: true)
        try OpenCodePluginInstaller.pluginContent(relayInvocation: relay)
            .write(to: paths.mimoCode, atomically: true, encoding: .utf8)
        XCTAssertEqual(
            state(
                ProviderIntegrationManager.status(
                    paths: paths, relayInvocation: relay, probe: { _ in .ok })), .missing)
        XCTAssertEqual(
            state(
                ProviderIntegrationManager.reconcile(
                    paths: paths, relayInvocation: relay, onlyDetected: true)), .configured)
        XCTAssertTrue(
            try String(contentsOf: paths.mimoCode, encoding: .utf8)
                .contains("\"mimo-code\""))
    }

    func testInstallerClientsMirrorTheDomainFamily() {
        XCTAssertEqual(
            OpenCodePluginInstaller.clients.map(\.providerID),
            AIProviderCatalog.openCodeFamily.map(\.providerID))
        for client in OpenCodePluginInstaller.clients {
            let member = AIProviderCatalog.openCodeFamilyMember(client.providerID)
            XCTAssertEqual(client.configDirectory, ".config/\(member?.directoryName ?? "")")
            XCTAssertTrue(ProviderIntegrationManager.supportedProviders.contains(client.providerID))
        }
    }

    func testDetectorKnowsTheMiMoBinaryAndHome() {
        XCTAssertEqual(ProviderVersionDetector.cliCommands["mimo-code"], "mimo")
        XCTAssertEqual(ProviderVersionDetector.configHomeSignals["mimo-code"], [".config/mimocode"])
        XCTAssertTrue(ProviderVersionDetector.additionalSearchDirectories.contains(".mimocode/bin"))
    }
}
