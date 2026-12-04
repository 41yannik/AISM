import XCTest
@testable import InstallerKit

final class StatusLineInstallerTests: XCTestCase {

    var directory: URL!
    var settingsURL: URL!
    let executable = "/Applications/AI Session Monitor.app/Contents/MacOS/AISessionMonitor"

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-statusline-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settingsURL = directory.appendingPathComponent("settings.json")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func write(_ object: [String: Any]) throws {
        try JSONSerialization.data(withJSONObject: object).write(to: settingsURL)
    }

    private func json() throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: settingsURL)) as? [String: Any])
    }

    private func statusLine() throws -> [String: Any]? {
        try json()["statusLine"] as? [String: Any]
    }

    func testFreshInstallWritesOurCommandAndKeepsOtherSettings() throws {
        try write(["model": "opus", "hooks": ["Stop": []]])

        let outcome = try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)

        XCTAssertTrue(outcome.changed)
        let entry = try XCTUnwrap(statusLine())
        XCTAssertEqual(entry["type"] as? String, "command")
        XCTAssertEqual(
            entry["command"] as? String,
            "'/Applications/AI Session Monitor.app/Contents/MacOS/AISessionMonitor' statusline")
        XCTAssertEqual(try json()["model"] as? String, "opus")
        XCTAssertNotNil(try json()["hooks"])
        XCTAssertEqual(
            StatusLineInstaller.status(settingsURL: settingsURL, executable: executable),
            .installed(wrapsForeign: false))
    }

    func testInstallIsIdempotentAndWritesNoSecondBackup() throws {
        _ = try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)
        let before = try Data(contentsOf: settingsURL)

        let second = try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)

        XCTAssertFalse(second.changed)
        XCTAssertNil(second.backupURL)
        XCTAssertEqual(try Data(contentsOf: settingsURL), before)
    }

    func testForeignStatusLineIsWrappedAndRestoredExactly() throws {
        let foreign = "~/.claude/statusline.sh --style 'fancy one'"
        try write(["statusLine": ["type": "command", "command": foreign, "padding": 0]])

        let installed = try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)
        XCTAssertTrue(installed.changed)
        let wrapped = try XCTUnwrap(statusLine())
        let command = try XCTUnwrap(wrapped["command"] as? String)
        XCTAssertTrue(command.hasSuffix(" statusline --wrap " + StatusLineInstaller.wrapToken(foreign)!))
        XCTAssertEqual(wrapped["padding"] as? Int, 0, "unrelated keys survive the wrap")
        XCTAssertEqual(
            StatusLineInstaller.status(settingsURL: settingsURL, executable: executable),
            .installed(wrapsForeign: true))
        XCTAssertFalse(
            try StatusLineInstaller.install(
                settingsURL: settingsURL, executable: executable
            ).changed,
            "a wrapped install is stable; it must never wrap itself again")

        let removed = try StatusLineInstaller.uninstall(settingsURL: settingsURL, executable: executable)
        XCTAssertTrue(removed.changed)
        let restored = try XCTUnwrap(statusLine())
        XCTAssertEqual(restored["command"] as? String, foreign)
        XCTAssertEqual(restored["padding"] as? Int, 0)
        XCTAssertEqual(StatusLineInstaller.status(settingsURL: settingsURL, executable: executable), .foreign)
    }

    func testUninstallRemovesOurUnwrappedEntryAndLeavesForeignOnesAlone() throws {
        _ = try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)
        XCTAssertTrue(try StatusLineInstaller.uninstall(settingsURL: settingsURL, executable: executable).changed)
        XCTAssertNil(try statusLine())
        XCTAssertEqual(StatusLineInstaller.status(settingsURL: settingsURL, executable: executable), .missing)

        try write(["statusLine": ["type": "command", "command": "echo mine"]])
        XCTAssertFalse(try StatusLineInstaller.uninstall(settingsURL: settingsURL, executable: executable).changed)
        XCTAssertEqual(try statusLine()?["command"] as? String, "echo mine")
    }

    func testStaleInstallFromAnotherBundleLocationIsRecognizedAndRepointed() throws {
        let old = "'/old/place/AISessionMonitor.app/Contents/MacOS/aism' statusline --wrap " + StatusLineInstaller.wrapToken("echo old")!
        try write(["statusLine": ["type": "command", "command": old]])

        let outcome = try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)

        XCTAssertTrue(outcome.changed)
        let command = try XCTUnwrap(try statusLine()?["command"] as? String)
        XCTAssertTrue(command.hasPrefix("'/Applications/AI Session Monitor.app"))
        XCTAssertTrue(command.hasSuffix(StatusLineInstaller.wrapToken("echo old")!), "the wrapped foreign command is kept")
    }

    /// 2026-10-01: the status line named a bundle inside a deleted worktree,
    /// which also silenced the user's own wrapped status line. The repair
    /// moves it to the stable relay copy and keeps the wrapped command.
    func testBundleStatusLineMovesToTheStableRelayCopyKeepingTheWrappedCommand() throws {
        let foreign = "bash ~/.claude/statusline-command.sh"
        let old = StatusLineInstaller.command(
            executable: "/Users/x/repo/.claude/worktrees/w/dist/AISessionMonitor.app/Contents/MacOS/AISessionMonitor",
            wrapping: foreign)
        try write(["statusLine": ["type": "command", "command": old]])
        let stable = "/Users/x/.config/ai-session-monitor/bin/aism-relay"

        XCTAssertTrue(try StatusLineInstaller.install(settingsURL: settingsURL, executable: stable).changed)

        XCTAssertEqual(
            try statusLine()?["command"] as? String,
            StatusLineInstaller.command(executable: stable, wrapping: foreign))
        XCTAssertEqual(
            StatusLineInstaller.status(settingsURL: settingsURL, executable: stable),
            .installed(wrapsForeign: true))
    }

    func testBridgeExecutableIsTheStableRelayCopyWhenHooksUseIt() {
        let stable = RelayInvocation(
            executable: "/Users/x/.config/ai-session-monitor/bin/aism-relay",
            arguments: ["--socket", "/Users/x/.config/ai-session-monitor/events.sock"])
        XCTAssertEqual(StatusLineInstaller.bridgeExecutable(for: stable), stable.executable)

        let legacy = RelayInvocation(executable: "/tmp/build/aism", arguments: ["relay"])
        XCTAssertEqual(
            StatusLineInstaller.bridgeExecutable(for: legacy), CurrentExecutablePath.live(),
            "without a relay binary the bridge stays the running binary")
    }

    func testDevelopmentBinaryRequiresTheActualExecutablePath() {
        let command = StatusLineInstaller.command(executable: "/tmp/build/aism")
        let parsed = StatusLineInstaller.parseOurs(command, executable: "/tmp/build/aism")
        XCTAssertTrue(parsed.ours)
        XCTAssertNil(parsed.wrapped)
        XCTAssertFalse(
            StatusLineInstaller.parseOurs(command, executable: executable).ours,
            "basename alone is not ownership")
        let foreign = StatusLineInstaller.parseOurs("/tmp/build/aism relay", executable: executable)
        XCTAssertFalse(foreign.ours)
    }

    func testMalformedStatusLineIsRefusedWithoutWriting() throws {
        try write(["statusLine": "not an object"])
        let before = try Data(contentsOf: settingsURL)

        XCTAssertThrowsError(try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)) {
            XCTAssertEqual($0 as? StatusLineInstaller.InstallerError, .malformedStatusLine)
        }
        XCTAssertEqual(try Data(contentsOf: settingsURL), before)
        XCTAssertEqual(StatusLineInstaller.status(settingsURL: settingsURL, executable: executable), .malformed)
    }

    func testMissingSettingsFileStartsFresh() throws {
        let outcome = try StatusLineInstaller.install(settingsURL: settingsURL, executable: executable)
        XCTAssertTrue(outcome.changed)
        XCTAssertNil(outcome.backupURL, "nothing existed, nothing to back up")
        XCTAssertNotNil(try statusLine())
    }

    func testShellTokenizerRoundTripsQuotedPaths() {
        let command = StatusLineInstaller.command(executable: "/a b/it's here/aism", wrapping: "x y")
        let tokens = StatusLineInstaller.shellTokens(command)
        XCTAssertEqual(tokens[0], "/a b/it's here/aism")
        XCTAssertEqual(tokens[1], "statusline")
        XCTAssertEqual(tokens[2], "--wrap")
        XCTAssertEqual(StatusLineInstaller.unwrapCommand(tokens[3]), "x y")
    }
}
