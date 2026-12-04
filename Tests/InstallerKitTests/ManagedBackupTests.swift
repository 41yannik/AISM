import XCTest
@testable import InstallerKit

/// AISM copies a configuration file before it changes it, and had no counterpart
/// that ever removed one. On the reference machine that had produced 391 files
/// of about 130 MB under `~/.claude/`. The bound is an operator decision
/// (2026-08-18): keep the five most recent of our own copies per target file,
/// and skip a copy that would duplicate the newest one.
final class ManagedBackupTests: XCTestCase {

    private var directory: URL!
    private var target: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-backup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        target = directory.appendingPathComponent("settings.json")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func ownBackups() throws -> [String] {
        try FileManager.default
            .contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("settings.\(ManagedBackup.namePrefix)") }
            .sorted()
    }

    private func write(_ contents: String) throws {
        try contents.data(using: .utf8)!.write(to: target)
    }

    func testBackupsAreCappedAtFive() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for step in 0..<8 {
            try write("{\"step\": \(step)}")
            _ = try ManagedBackup.write(
                for: target, now: base.addingTimeInterval(Double(step)))
        }

        XCTAssertEqual(try ownBackups().count, ManagedBackup.keep)
    }

    func testCapKeepsTheNewestCopiesAndDropsTheOldest() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for step in 0..<8 {
            try write("{\"step\": \(step)}")
            _ = try ManagedBackup.write(
                for: target, now: base.addingTimeInterval(Double(step)))
        }

        let survivingContents = try ownBackups().map {
            try String(contentsOf: directory.appendingPathComponent($0), encoding: .utf8)
        }
        // Steps 3 to 7 were the last five states copied; step 0 to 2 are gone.
        XCTAssertEqual(
            Set(survivingContents),
            Set((3..<8).map { "{\"step\": \($0)}" }))
    }

    func testUnchangedContentWritesNoSecondCopy() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try write("{\"stable\": true}")
        let first = try ManagedBackup.write(for: target, now: base)
        XCTAssertNotNil(first)

        let second = try ManagedBackup.write(for: target, now: base.addingTimeInterval(60))
        let third = try ManagedBackup.write(for: target, now: base.addingTimeInterval(120))

        XCTAssertNil(second, "an identical state must not be copied again")
        XCTAssertNil(third)
        XCTAssertEqual(try ownBackups().count, 1)
    }

    func testChangedContentAfterAnUnchangedRunIsCopiedAgain() throws {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        try write("{\"stable\": true}")
        _ = try ManagedBackup.write(for: target, now: base)
        _ = try ManagedBackup.write(for: target, now: base.addingTimeInterval(1))
        try write("{\"stable\": false}")
        _ = try ManagedBackup.write(for: target, now: base.addingTimeInterval(2))

        XCTAssertEqual(try ownBackups().count, 2)
    }

    func testForeignBackupsAreNeverTouched() throws {
        // Real neighbours in ~/.claude that are not ours. The cap must not treat
        // a file as its own just because the name contains "backup".
        let foreign = [
            "settings.backup-pre-devkit-2026.json",
            "settings.backup.json",
            "settings.backup-notanumber-11111111-1111-1111-1111-111111111111.json",
            "settings.backup-1700000000-not-a-uuid.json",
            "other.backup-1700000000-\(UUID().uuidString).json",
            // The pre-cap shape: ours in spirit, but out of scope per E3.
            "settings.backup-1700000000-\(UUID().uuidString).json",
        ]
        for name in foreign {
            try "keep me".data(using: .utf8)!
                .write(to: directory.appendingPathComponent(name))
        }

        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for step in 0..<8 {
            try write("{\"step\": \(step)}")
            _ = try ManagedBackup.write(
                for: target, now: base.addingTimeInterval(Double(step)))
        }

        for name in foreign {
            XCTAssertTrue(
                FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent(name).path),
                "foreign file \(name) must survive")
        }
    }

    func testMissingTargetProducesNoBackup() throws {
        XCTAssertNil(
            try ManagedBackup.write(
                for: directory.appendingPathComponent("absent.json"), now: Date()))
    }

    func testBackupIsOwnerReadableOnly() throws {
        try write("{}")
        let backup = try XCTUnwrap(try ManagedBackup.write(for: target, now: Date()))
        let mode =
            try FileManager.default
            .attributesOfItem(atPath: backup.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(mode?.int16Value, 0o600)
    }

    /// Files without an extension are a real case for the provider manager,
    /// whose targets are not all `.json`.
    func testExtensionlessTargetsAreCappedToo() throws {
        let plain = directory.appendingPathComponent("config")
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        for step in 0..<8 {
            try "step \(step)".data(using: .utf8)!.write(to: plain)
            _ = try ManagedBackup.write(for: plain, now: base.addingTimeInterval(Double(step)))
        }

        let copies = try FileManager.default
            .contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix("config.\(ManagedBackup.namePrefix)") }
        XCTAssertEqual(copies.count, ManagedBackup.keep)
    }

    /// The installer path must inherit the cap, not just the helper.
    func testRepeatedInstallUninstallCyclesStayBounded() throws {
        let relay = "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor relay"
        try JSONSerialization.data(withJSONObject: ["hooks": [:]])
            .write(to: target)

        for step in 0..<10 {
            let now = Date(timeIntervalSince1970: 1_700_000_000 + Double(step * 2))
            _ = try HookInstaller.install(
                settingsURL: target, relayCommand: relay, now: now)
            _ = try HookInstaller.uninstall(
                settingsURL: target, relayCommand: relay,
                now: now.addingTimeInterval(1))
        }

        XCTAssertLessThanOrEqual(try ownBackups().count, ManagedBackup.keep)
    }

    // MARK: The pre-existing stock must stay out of reach

    /// Decision E3 says the backup copies that existed before the cap was
    /// introduced stay untouched: deleting files in the operator's home is not
    /// an agent action. The first implementation could not honour that, because
    /// the old naming (`settings.backup-<stamp>-<uuid>.json`, written by
    /// HookInstaller before 31c9a40) is character-for-character the same shape
    /// the new one produces. Counted against the real directory, 388 of 428
    /// files were recognised as ours, so the next changing write would have
    /// deleted 383 of them.
    ///
    /// The fix is structural rather than careful: our copies carry a name only
    /// this type writes, so anything older is out of reach by construction
    /// instead of by a date constant nobody maintains.
    func testCopiesFromBeforeTheCapAreNeverPruned() throws {
        let legacyNames = (0..<9).map { index in
            "settings.backup-\(1_700_000_000 + index)-\(UUID().uuidString).json"
        }
        for name in legacyNames {
            try Data("legacy".utf8).write(to: directory.appendingPathComponent(name))
        }

        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for step in 0..<8 {
            try write("{\"step\": \(step)}")
            _ = try ManagedBackup.write(
                for: target, now: base.addingTimeInterval(Double(step)))
        }

        for name in legacyNames {
            XCTAssertTrue(
                FileManager.default.fileExists(
                    atPath: directory.appendingPathComponent(name).path),
                "a copy from before the cap was deleted: \(name)")
        }
    }

    /// Counter-check: the cap still works on what this type writes, so the fix
    /// does not simply switch pruning off.
    func testOwnCopiesAreStillCapped() throws {
        let base = Date(timeIntervalSince1970: 1_800_000_000)
        for step in 0..<8 {
            try write("{\"step\": \(step)}")
            _ = try ManagedBackup.write(
                for: target, now: base.addingTimeInterval(Double(step)))
        }

        let ours = try FileManager.default
            .contentsOfDirectory(atPath: directory.path)
            .filter { ManagedBackup.stamp(ofManagedBackup: $0, base: "settings", ext: "json") != nil }
        XCTAssertEqual(ours.count, ManagedBackup.keep)
    }

    /// The two generations must be distinguishable by name alone, otherwise the
    /// guarantee above rests on luck.
    func testOurNameIsDistinguishableFromTheOldOne() throws {
        try write("{}")
        let backup = try XCTUnwrap(try ManagedBackup.write(for: target, now: Date()))
        let name = backup.lastPathComponent

        XCTAssertNotNil(
            ManagedBackup.stamp(ofManagedBackup: name, base: "settings", ext: "json"),
            "we must recognise our own copy")
        XCTAssertNil(
            ManagedBackup.stamp(
                ofManagedBackup: "settings.backup-1700000000-\(UUID().uuidString).json",
                base: "settings", ext: "json"),
            "the pre-cap shape must not be recognised as ours")
    }

    func testBackupAndConfigWritesKeepOwnerOnlyModeUnderUmask022() throws {
        let previous = umask(0o022)
        defer { umask(previous) }

        try write("{\"first\": true}")
        let backup = try XCTUnwrap(try ManagedBackup.write(for: target, now: Date()))
        let backupAttrs = try FileManager.default.attributesOfItem(atPath: backup.path)
        XCTAssertEqual((backupAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let claudeSettings = directory.appendingPathComponent("claude-settings.json")
        let relay = RelayInvocation(executable: "/usr/bin/true")
        _ = try HookInstaller.install(settingsURL: claudeSettings, relayInvocation: relay)
        let settingsAttrs = try FileManager.default.attributesOfItem(atPath: claudeSettings.path)
        XCTAssertEqual((settingsAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let opencodePlugin = directory.appendingPathComponent("plugins/aism-session-monitor.js")
        _ = try OpenCodePluginInstaller.install(at: opencodePlugin, relayInvocation: relay, now: Date())
        let pluginAttrs = try FileManager.default.attributesOfItem(atPath: opencodePlugin.path)
        XCTAssertEqual((pluginAttrs[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }
}
