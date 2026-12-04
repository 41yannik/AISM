import XCTest
@testable import InstallerKit

final class ClineHookInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private var relay: RelayInvocation!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-cline-hooks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
        relay = RelayInvocation(executable: "/Applications/AISM.app/Contents/MacOS/aism-relay")
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testReconcileOnlyDetectedCreatesNothingWhenClineIsAbsent() {
        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let cline = results.first { $0.provider == "cline" }
        XCTAssertEqual(cline?.state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.clineHooksDirectory.path))
    }

    func testInstallCreatesOwnerOnlyScriptsBackupsOutsideAutoloadAndUninstallPreservesForeign() throws {
        try FileManager.default.createDirectory(
            at: paths.clineHooksDirectory, withIntermediateDirectories: true)
        let foreign = paths.clineHooksDirectory.appendingPathComponent("CustomHook")
        try Data("#!/bin/sh\necho keep\n".utf8).write(to: foreign)

        let previous = umask(0o022)
        defer { umask(previous) }

        let first = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let cline = try XCTUnwrap(first.first { $0.provider == "cline" })
        XCTAssertEqual(cline.state, .configured)

        for name in ClineHookInstaller.managedHookNames {
            let script = paths.clineHooksDirectory.appendingPathComponent(name)
            XCTAssertTrue(FileManager.default.fileExists(atPath: script.path), name)
            let attrs = try FileManager.default.attributesOfItem(atPath: script.path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o700, name)
        }

        // Simulate drift on one managed hook to verify backup lands outside hooks/.
        let taskStart = paths.clineHooksDirectory.appendingPathComponent("TaskStart")
        let prior = try Data(contentsOf: taskStart) + Data("# drift\n".utf8)
        try prior.write(to: taskStart)

        let second = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let clineRepair = try XCTUnwrap(second.first { $0.provider == "cline" })
        XCTAssertEqual(clineRepair.state, .configured)
        XCTAssertNotNil(clineRepair.backupURL)
        XCTAssertEqual(
            clineRepair.backupURL?.deletingLastPathComponent(),
            ClineHookInstaller.backupDirectory(forHooksDirectory: paths.clineHooksDirectory))
        XCTAssertFalse(
            try FileManager.default.contentsOfDirectory(atPath: paths.clineHooksDirectory.path)
                .contains { $0.contains("aism-backup") })

        let idempotent = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(idempotent.first { $0.provider == "cline" }?.state, .unchanged)

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(removed.first { $0.provider == "cline" }?.state, .configured)
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreign.path))
        for name in ClineHookInstaller.managedHookNames {
            XCTAssertFalse(
                FileManager.default.fileExists(
                    atPath: paths.clineHooksDirectory.appendingPathComponent(name).path))
        }
    }

    func testForeignHookAtManagedNameBlocksWithoutOverwriting() throws {
        try FileManager.default.createDirectory(
            at: paths.clineHooksDirectory, withIntermediateDirectories: true)
        let foreign = Data("#!/bin/sh\necho foreign\n".utf8)
        let managed = paths.clineHooksDirectory.appendingPathComponent("TaskStart")
        try foreign.write(to: managed)

        let results = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        let cline = try XCTUnwrap(results.first { $0.provider == "cline" })
        XCTAssertEqual(cline.state, .blocked)
        XCTAssertEqual(cline.reason, .configurationConflict)
        XCTAssertEqual(try Data(contentsOf: managed), foreign)

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(removed.first { $0.provider == "cline" }?.state, .blocked)
        XCTAssertEqual(try Data(contentsOf: managed), foreign)
    }
}
