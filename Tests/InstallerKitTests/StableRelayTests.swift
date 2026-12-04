import XCTest
@testable import InstallerKit

final class StableRelayTests: XCTestCase {
    private var root: URL!
    private var bundleMacOS: URL!
    private var source: URL!
    private var relay: StableRelay!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("StableRelayTests-\(UUID().uuidString)")
        bundleMacOS = root.appendingPathComponent("AISessionMonitor.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: bundleMacOS, withIntermediateDirectories: true)
        source = bundleMacOS.appendingPathComponent("aism-relay")
        try writeExecutable(Data("relay-v1".utf8), to: source)
        relay = StableRelay(directory: root.appendingPathComponent("config"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func writeExecutable(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    private func inode(_ url: URL) throws -> UInt64 {
        try XCTUnwrap(StableRelay.FileIdentity(path: url.path)).inode
    }

    func testFirstSyncInstallsAnExecutableCopyOutsideTheBundle() throws {
        XCTAssertEqual(relay.sync(source: source), .installed)
        XCTAssertEqual(try Data(contentsOf: relay.destination), Data("relay-v1".utf8))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: relay.destination.path))
        XCTAssertFalse(relay.destination.path.hasPrefix(bundleMacOS.path))
        let directory = try FileManager.default.attributesOfItem(
            atPath: relay.destination.deletingLastPathComponent().path)
        XCTAssertEqual((directory[.posixPermissions] as? NSNumber)?.intValue, 0o700)
    }

    func testUnchangedSourceIsNotRewritten() throws {
        XCTAssertEqual(relay.sync(source: source), .installed)
        let before = try inode(relay.destination)
        XCTAssertEqual(relay.sync(source: source), .current)
        XCTAssertEqual(
            try inode(relay.destination), before,
            "a health tick must not rewrite an identical copy")
    }

    func testRebuiltSourceReplacesTheCopy() throws {
        XCTAssertEqual(relay.sync(source: source), .installed)
        try FileManager.default.removeItem(at: source)
        try writeExecutable(Data("relay-v2-longer".utf8), to: source)
        XCTAssertEqual(relay.sync(source: source), .installed)
        XCTAssertEqual(try Data(contentsOf: relay.destination), Data("relay-v2-longer".utf8))
    }

    /// The 2026-10-01 incident: the bundle is deleted while the app runs. The
    /// hooks must keep a working target.
    func testDeletedBundleKeepsTheExistingCopy() throws {
        XCTAssertEqual(relay.sync(source: source), .installed)
        try FileManager.default.removeItem(at: root.appendingPathComponent("AISessionMonitor.app"))
        XCTAssertEqual(relay.sync(source: source), .current)
        XCTAssertTrue(relay.isUsable)
    }

    func testDeletedBundleAndDeletedCopyAreRestoredFromTheHeldDescriptor() throws {
        XCTAssertEqual(relay.sync(source: source), .installed)
        try FileManager.default.removeItem(at: root.appendingPathComponent("AISessionMonitor.app"))
        try FileManager.default.removeItem(at: relay.destination)
        XCTAssertEqual(relay.sync(source: source), .restoredFromRetainedSource)
        XCTAssertEqual(try Data(contentsOf: relay.destination), Data("relay-v1".utf8))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: relay.destination.path))
    }

    func testRestoreUsesTheRebuiltRelayNotTheFirstOne() throws {
        XCTAssertEqual(relay.sync(source: source), .installed)
        try FileManager.default.removeItem(at: source)
        try writeExecutable(Data("relay-v2".utf8), to: source)
        XCTAssertEqual(relay.sync(source: source), .installed)
        try FileManager.default.removeItem(at: source)
        try FileManager.default.removeItem(at: relay.destination)
        XCTAssertEqual(relay.sync(source: source), .restoredFromRetainedSource)
        XCTAssertEqual(try Data(contentsOf: relay.destination), Data("relay-v2".utf8))
    }

    func testNothingToCopyFromIsUnavailable() throws {
        try FileManager.default.removeItem(at: source)
        XCTAssertEqual(relay.sync(source: source), .unavailable)
        XCTAssertFalse(relay.isUsable)
    }

    func testNonExecutableCopyIsReplaced() throws {
        XCTAssertEqual(relay.sync(source: source), .installed)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o644],
            ofItemAtPath: relay.destination.path)
        XCTAssertEqual(relay.sync(source: source), .installed)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: relay.destination.path))
    }

    /// Provider tools execute whatever this path names, so a redirected
    /// directory must never receive the copy.
    func testSymlinkedBinDirectoryIsRefused() throws {
        let config = root.appendingPathComponent("config")
        let elsewhere = root.appendingPathComponent("elsewhere")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: config.appendingPathComponent("bin"), withDestinationURL: elsewhere)
        XCTAssertEqual(relay.sync(source: source), .unavailable)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: elsewhere.appendingPathComponent("aism-relay").path))
    }

    func testDefaultLocationIsBesideTheSocket() {
        let stable = StableRelay.beside(socketPath: "/Users/x/.config/ai-session-monitor/events.sock")
        XCTAssertEqual(
            stable.destination.path,
            "/Users/x/.config/ai-session-monitor/bin/aism-relay")
    }

    /// The copy keeps the basename installers recognise as ours, so the switch
    /// from the bundle path is a repair of our own entry, not a second hook.
    func testStableCommandIsRecognisedAsAnAISMRelay() throws {
        let settings = root.appendingPathComponent("settings.json")
        let invocation = RelayInvocation(
            executable: relay.destination.path, arguments: ["--socket", "/tmp/s.sock"])
        _ = try HookInstaller.install(settingsURL: settings, relayInvocation: invocation)
        XCTAssertEqual(
            HookInstaller.installedRelayCommands(settingsURL: settings),
            [invocation.displayCommand])
    }

    /// Migration of an existing install: the bundle-path entry written by an
    /// older build is replaced in place by the stable entry.
    func testRepairMovesABundleEntryToTheStableCopyWithoutDuplicates() throws {
        let settings = root.appendingPathComponent("settings.json")
        let old = RelayInvocation(
            executable: "/gone/worktree/dist/AISessionMonitor.app/Contents/MacOS/AISessionMonitor",
            arguments: ["relay", "--socket", "/tmp/s.sock"])
        _ = try HookInstaller.install(settingsURL: settings, relayInvocation: old)
        let stable = RelayInvocation(
            executable: relay.destination.path, arguments: ["--socket", "/tmp/s.sock"])
        XCTAssertTrue(try HookInstaller.repair(settingsURL: settings, relayInvocation: stable).changed)
        XCTAssertEqual(
            HookInstaller.installedRelayCommands(settingsURL: settings),
            [stable.displayCommand])
        XCTAssertEqual(HookInstaller.status(settingsURL: settings, relayInvocation: stable), .complete)
    }
}
