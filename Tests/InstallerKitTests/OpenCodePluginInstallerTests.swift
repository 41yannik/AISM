import XCTest
@testable import InstallerKit

/// The OpenCode plugin bridge is wholly AISM-owned, like the Grok hook
/// document: install writes the exact expected content, a foreign file at
/// the managed path is a conflict and is never overwritten or deleted, and
/// uninstall removes only a file that carries AISM's marker.
final class OpenCodePluginInstallerTests: XCTestCase {
    private var root: URL!
    private var paths: ProviderConfigurationPaths!
    private let relay = RelayInvocation(
        executable: "/Applications/AISM.app/Contents/MacOS/aism-relay",
        arguments: ["--socket", "/tmp/aism-test.sock"])

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-opencode-plugin-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = ProviderConfigurationPaths(root: root)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }

    private func reconcile() -> [ProviderIntegrationResult] {
        ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay)
    }

    func testInstallWritesMarkerContentAndIsIdempotent() throws {
        try FileManager.default.createDirectory(
            at: paths.opencodeHome, withIntermediateDirectories: true)

        let first = reconcile()
        let opencode = try XCTUnwrap(first.first { $0.provider == "opencode" })
        XCTAssertEqual(opencode.state, .configured)

        let content = try String(contentsOf: paths.opencode, encoding: .utf8)
        XCTAssertTrue(content.contains("aism-session-monitor-plugin-marker"))
        XCTAssertTrue(content.contains("\"opencode\""))
        XCTAssertTrue(content.contains("AISM_RELAY"))
        XCTAssertTrue(
            content.contains(String(relay.executable.split(separator: "/").last!)),
            "the relay binary name must be embedded")
        XCTAssertTrue(content.contains("SessionStart"))
        XCTAssertTrue(content.contains("PermissionRequest"))
        XCTAssertTrue(content.contains("PermissionResult"))
        XCTAssertTrue(content.contains("StopFailure"))
        XCTAssertTrue(content.contains("SessionEnd"))
        // v4: the remembered directory rides on every send because
        // session.status/session.idle carry no info.directory.
        XCTAssertTrue(content.contains("rememberDirectory"))
        XCTAssertTrue(content.contains("directory(event) || knownDirectory(event)"))

        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay, probe: { _ in .ok })
        XCTAssertEqual(
            status.first { $0.provider == "opencode" }?.state, .configured)

        let second = reconcile()
        XCTAssertEqual(
            second.first { $0.provider == "opencode" }?.state, .unchanged)
    }

    func testReconcileRepairsADriftedPluginAndLeavesABackup() throws {
        try FileManager.default.createDirectory(
            at: paths.opencodeHome, withIntermediateDirectories: true)
        _ = reconcile()

        let drifted = try String(contentsOf: paths.opencode, encoding: .utf8)
            .replacingOccurrences(
                of: "-plugin-marker v\(OpenCodePluginInstaller.pluginVersion)",
                with: "-plugin-marker v\(OpenCodePluginInstaller.pluginVersion - 1)")
        try Data(drifted.utf8).write(to: paths.opencode)

        let result = reconcile()
        XCTAssertEqual(
            result.first { $0.provider == "opencode" }?.state, .configured)
        XCTAssertEqual(
            try String(contentsOf: paths.opencode, encoding: .utf8),
            OpenCodePluginInstaller.pluginContent(relayInvocation: relay))
    }

    func testRepairArchiveIsPrivateIdempotentAndSupportsIsolatedRollback() throws {
        _ = try OpenCodePluginInstaller.install(at: paths.opencode, relayInvocation: relay, now: Date())
        let expected = Data(OpenCodePluginInstaller.pluginContent(relayInvocation: relay).utf8)
        let prior = expected + Data("\n// prior owned revision\n".utf8)
        try prior.write(to: paths.opencode)
        let sibling = paths.opencode.deletingLastPathComponent().appendingPathComponent("foreign.js")
        try Data("foreign".utf8).write(to: sibling)
        guard
            case .changed(let backup) = try OpenCodePluginInstaller.install(
                at: paths.opencode, relayInvocation: relay, now: Date(timeIntervalSince1970: 100))
        else {
            return XCTFail("repair must change the owned plugin")
        }
        let copy = try XCTUnwrap(backup)
        let archive = OpenCodePluginInstaller.backupDirectory(for: paths.opencode)
        XCTAssertEqual(copy.deletingLastPathComponent(), archive)
        XCTAssertNotEqual(archive, paths.opencode.deletingLastPathComponent())
        XCTAssertEqual(try Data(contentsOf: copy), prior)
        for (url, permissions) in [(archive, 0o700), (copy, 0o600)] {
            let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, permissions)
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(
                atPath: paths.opencode.deletingLastPathComponent().path
            ).sorted(),
            [paths.opencode.lastPathComponent, "foreign.js"].sorted())
        // Roll back only our isolated active candidate after checking its identity.
        XCTAssertEqual(try Data(contentsOf: paths.opencode), expected)
        try Data(contentsOf: copy).write(to: paths.opencode)
        guard
            case .changed(let duplicate) = try OpenCodePluginInstaller.install(
                at: paths.opencode, relayInvocation: relay, now: Date(timeIntervalSince1970: 101))
        else {
            return XCTFail("rolled-back revision must be repairable")
        }
        XCTAssertNil(duplicate, "identical prior bytes already have a backup")
        XCTAssertEqual(try Data(contentsOf: paths.opencode), expected)
        XCTAssertEqual(try Data(contentsOf: sibling), Data("foreign".utf8))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: archive.path).count, 1)
        guard
            case .unchanged = try OpenCodePluginInstaller.install(
                at: paths.opencode, relayInvocation: relay, now: Date())
        else {
            return XCTFail("current candidate must be unchanged")
        }
    }

    func testArchiveRetentionPreservesHistoricalCopiesAndNonregularEntries() throws {
        _ = try OpenCodePluginInstaller.install(at: paths.opencode, relayInvocation: relay, now: Date())
        let expected = Data(OpenCodePluginInstaller.pluginContent(relayInvocation: relay).utf8)
        let directory = paths.opencode.deletingLastPathComponent()
        let base = paths.opencode.deletingPathExtension().lastPathComponent
        let ext = paths.opencode.pathExtension
        let historical = directory.appendingPathComponent("\(base).aism-backup-1-\(UUID().uuidString).\(ext)")
        try (expected + Data("// historical drift".utf8)).write(to: historical)
        let archive = OpenCodePluginInstaller.backupDirectory(for: paths.opencode)
        try FileManager.default.createDirectory(
            at: archive, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        let foreign = archive.appendingPathComponent("foreign.js")
        try Data("foreign".utf8).write(to: foreign)
        let link = archive.appendingPathComponent("\(base).aism-backup-0-\(UUID().uuidString).\(ext)")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: foreign)
        let folder = archive.appendingPathComponent("\(base).aism-backup-0-\(UUID().uuidString).\(ext)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        for stamp in 100..<108 {
            try (expected + Data("// revision \(stamp)".utf8)).write(to: paths.opencode)
            _ = try OpenCodePluginInstaller.install(
                at: paths.opencode, relayInvocation: relay,
                now: Date(timeIntervalSince1970: Double(stamp)))
        }
        let entries = try FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)
        let managedRegular = try entries.filter {
            let attributes = try FileManager.default.attributesOfItem(atPath: $0.path)
            return attributes[.type] as? FileAttributeType == .typeRegular
                && ManagedBackup.stamp(ofManagedBackup: $0.lastPathComponent, base: base, ext: ext) != nil
        }
        XCTAssertEqual(managedRegular.count, ManagedBackup.keep)
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.path))
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), foreign.path)
        XCTAssertEqual(try Data(contentsOf: foreign), Data("foreign".utf8))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: historical.path),
            "historical AISM backup should be migrated out of plugins/")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 1)
    }

    func testInstallMigratesHistoricalBackupsAndLeavesForeignFilesUntouched() throws {
        let directory = paths.opencode.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let expected = Data(OpenCodePluginInstaller.pluginContent(relayInvocation: relay).utf8)
        let historicalAISM = directory.appendingPathComponent(
            "aism-session-monitor.aism-backup-1-\(UUID().uuidString).js")
        let historicalLegacy = directory.appendingPathComponent(
            "aism-session-monitor.backup-2-\(UUID().uuidString).js")
        let foreignBackupLike = directory.appendingPathComponent(
            "aism-session-monitor.aism-backup-3-foreign.js")
        let siblingPlugin = directory.appendingPathComponent("other-plugin.js")

        try (expected + Data("// old-aism".utf8)).write(to: historicalAISM)
        try Data("// aism-session-monitor-plugin-marker\nexport default () => ({});\n".utf8).write(to: historicalLegacy)
        try Data("// foreign plugin content\n".utf8).write(to: foreignBackupLike)
        try Data("// user plugin\n".utf8).write(to: siblingPlugin)

        _ = try OpenCodePluginInstaller.install(
            at: paths.opencode, relayInvocation: relay, now: Date())

        XCTAssertFalse(FileManager.default.fileExists(atPath: historicalAISM.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: historicalLegacy.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: foreignBackupLike.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingPlugin.path))

        let archive = OpenCodePluginInstaller.backupDirectory(for: paths.opencode)
        let archiveNames = try FileManager.default.contentsOfDirectory(atPath: archive.path)
        XCTAssertTrue(archiveNames.contains(historicalAISM.lastPathComponent))
        XCTAssertTrue(archiveNames.contains(historicalLegacy.lastPathComponent))
        for name in [historicalAISM.lastPathComponent, historicalLegacy.lastPathComponent] {
            let attrs = try FileManager.default.attributesOfItem(
                atPath: archive.appendingPathComponent(name).path)
            XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        }
    }

    func testSymlinkManagedPathIsNeverReadRepairedOrRemoved() throws {
        try FileManager.default.createDirectory(
            at: paths.opencode.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let target = root.appendingPathComponent("foreign-target.js")
        let bytes = Data(OpenCodePluginInstaller.pluginContent(relayInvocation: relay).utf8)
        try bytes.write(to: target)
        try FileManager.default.createSymbolicLink(at: paths.opencode, withDestinationURL: target)
        XCTAssertEqual(OpenCodePluginInstaller.status(at: paths.opencode, relayInvocation: relay), .blocked)
        guard
            case .foreign = try OpenCodePluginInstaller.install(
                at: paths.opencode,
                relayInvocation: relay, now: Date())
        else { return XCTFail("symlink must be foreign") }
        guard case .foreign = try OpenCodePluginInstaller.uninstall(at: paths.opencode) else {
            return XCTFail("symlink must not be removed")
        }
        XCTAssertEqual(try Data(contentsOf: target), bytes)
        try FileManager.default.removeItem(at: target)
        guard
            case .foreign = try OpenCodePluginInstaller.install(
                at: paths.opencode,
                relayInvocation: relay, now: Date())
        else { return XCTFail("dangling link must be foreign") }
    }

    func testUnsafeArchiveRefusesRepairWithoutChangingActiveBytes() throws {
        _ = try OpenCodePluginInstaller.install(at: paths.opencode, relayInvocation: relay, now: Date())
        let prior = Data((OpenCodePluginInstaller.pluginContent(relayInvocation: relay) + "// drift").utf8)
        try prior.write(to: paths.opencode)
        let archive = OpenCodePluginInstaller.backupDirectory(for: paths.opencode)
        try FileManager.default.createDirectory(
            at: archive, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o755])
        XCTAssertThrowsError(
            try OpenCodePluginInstaller.install(
                at: paths.opencode,
                relayInvocation: relay, now: Date()))
        XCTAssertEqual(try Data(contentsOf: paths.opencode), prior)
        try FileManager.default.removeItem(at: archive)
        try FileManager.default.createSymbolicLink(at: archive, withDestinationURL: root)
        XCTAssertThrowsError(
            try OpenCodePluginInstaller.install(
                at: paths.opencode,
                relayInvocation: relay, now: Date()))
        XCTAssertEqual(try Data(contentsOf: paths.opencode), prior)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: archive.path), root.path)
    }

    func testForeignFileAtManagedPathIsNeverOverwrittenOrDeleted() throws {
        try FileManager.default.createDirectory(
            at: paths.opencode.deletingLastPathComponent(),
            withIntermediateDirectories: true)
        let foreign = "// a completely different plugin\nexport default () => ({});\n"
        try Data(foreign.utf8).write(to: paths.opencode)

        let reconciled = reconcile()
        XCTAssertEqual(
            reconciled.first { $0.provider == "opencode" }?.state, .blocked)
        XCTAssertEqual(
            reconciled.first { $0.provider == "opencode" }?.reason,
            .configurationConflict)
        XCTAssertEqual(
            try String(contentsOf: paths.opencode, encoding: .utf8), foreign)

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            removed.first { $0.provider == "opencode" }?.state, .blocked)
        XCTAssertEqual(
            try String(contentsOf: paths.opencode, encoding: .utf8), foreign)
    }

    func testUninstallRemovesOnlyTheManagedFile() throws {
        try FileManager.default.createDirectory(
            at: paths.opencodeHome, withIntermediateDirectories: true)
        _ = reconcile()
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.opencode.path))

        let sibling = paths.opencode.deletingLastPathComponent()
            .appendingPathComponent("something-else.js")
        try Data("// sibling\n".utf8).write(to: sibling)

        let removed = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            removed.first { $0.provider == "opencode" }?.state, .configured)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.opencode.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: sibling.path))

        let again = ProviderIntegrationManager.uninstallAll(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            again.first { $0.provider == "opencode" }?.state, .unchanged)
    }

    func testOnlyDetectedDoesNotCreateTheOpenCodeHome() throws {
        let result = ProviderIntegrationManager.reconcile(
            paths: paths, relayInvocation: relay, onlyDetected: true)
        XCTAssertEqual(
            result.first { $0.provider == "opencode" }?.state, .notDetected)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.opencode.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.opencodeHome.path))
    }

    func testStatusWithoutHomeIsNotDetected() {
        let status = ProviderIntegrationManager.status(
            paths: paths, relayInvocation: relay)
        XCTAssertEqual(
            status.first { $0.provider == "opencode" }?.state, .notDetected)
    }

    /// The generated plugin must not contain anything content-shaped: only
    /// lifecycle vocabulary, identifiers and the two embedded configuration
    /// string literals.
    func testPluginContentStaysWithinTheAllowlistedVocabulary() throws {
        let content = OpenCodePluginInstaller.pluginContent(relayInvocation: relay)
        // Banned content-bearing field names. "prompt" as a substring is
        // allowed only inside the lifecycle event name UserPromptSubmit, so
        // it is asserted via the full field shape instead.
        for banned in [
            "tool_input", "transcript", "Bearer",
            "api_key", "password", "Authorization",
            "\"prompt\"", "prompt:",
        ] {
            XCTAssertFalse(
                content.lowercased().contains(banned.lowercased()),
                "\(banned) must not appear in the plugin")
        }
        for allowed in [
            "SessionStart", "UserPromptSubmit", "Stop", "StopFailure",
            "Interrupt", "SessionEnd", "PermissionRequest", "PermissionResult",
        ] {
            XCTAssertTrue(content.contains(allowed), allowed)
        }
    }
}
