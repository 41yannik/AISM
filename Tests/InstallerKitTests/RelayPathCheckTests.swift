import XCTest
@testable import InstallerKit

final class RelayPathCheckTests: XCTestCase {

    let expected = "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor relay"
    let stale = "/old/path/aism relay"

    /// Probe stub: everything is a healthy executable unless overridden.
    private func probe(_ overrides: [String: ExecutableProbe] = [:]) -> (String) -> ExecutableProbe {
        { path in overrides[path] ?? .ok }
    }

    // MARK: evaluate (pure)

    func testMatchesWhenExpectedCommandInstalledAndExecutable() {
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [expected], expected: expected,
                probe: probe()),
            .matches)
    }

    func testMatchesWinsOverAdditionalStaleEntries() {
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [stale, expected], expected: expected,
                probe: probe()),
            .matches)
    }

    func testPointsElsewhereReportsFirstInstalledCommand() {
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [stale], expected: expected,
                probe: probe()),
            .pointsElsewhere(installed: stale))
    }

    func testNotInstalledWhenNoRelayCommands() {
        XCTAssertEqual(
            RelayPathCheck.evaluate(installedRelayCommands: [], expected: expected, probe: probe()),
            .notInstalled)
    }

    // MARK: brokenTarget — the measured silent-hook-death case

    /// The exact failure this slice exists for: settings.json still names our
    /// command, but the binary behind it is gone. A string comparison reports
    /// `.matches` and every hook fails silently.
    func testBrokenTargetWhenExpectedExecutableIsMissing() {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor"
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [expected], expected: expected,
                probe: probe([executable: .missing])),
            .brokenTarget(installed: expected, reason: .missing))
    }

    func testBrokenTargetWhenExpectedExecutableIsNotExecutable() {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor"
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [expected], expected: expected,
                probe: probe([executable: .notExecutable])),
            .brokenTarget(installed: expected, reason: .notExecutable))
    }

    /// brokenTarget outranks matches even when other entries are present.
    func testBrokenTargetOutranksMatchesWithAdditionalStaleEntries() {
        let executable = "/Applications/AISessionMonitor.app/Contents/MacOS/AISessionMonitor"
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [stale, expected], expected: expected,
                probe: probe([executable: .missing])),
            .brokenTarget(installed: expected, reason: .missing))
    }

    /// A missing STALE target is still just pointsElsewhere: the user moved the
    /// app, which is a different problem with a different remedy.
    func testStaleEntryWithMissingTargetStaysPointsElsewhere() {
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [stale], expected: expected,
                probe: probe(["/old/path/aism": .missing])),
            .pointsElsewhere(installed: stale))
    }

    // MARK: executablePath

    func testExecutablePathStripsRelayArgumentAndQuotes() {
        XCTAssertEqual(
            RelayPathCheck.executablePath(ofDisplayCommand: "'/Applications/My App/aism' relay"),
            "/Applications/My App/aism")
        XCTAssertEqual(
            RelayPathCheck.executablePath(ofDisplayCommand: "/usr/local/bin/aism relay"),
            "/usr/local/bin/aism")
        // Bare path (packaged aism-relay form) is a valid first token now.
        XCTAssertEqual(
            RelayPathCheck.executablePath(ofDisplayCommand: "/usr/local/bin/aism"),
            "/usr/local/bin/aism")
        let spaced = RelayInvocation(
            executable: "/Applications/My App/aism-relay", arguments: []
        ).displayCommand
        XCTAssertEqual(
            RelayPathCheck.executablePath(ofDisplayCommand: spaced),
            "/Applications/My App/aism-relay")
        let withSocket = RelayInvocation(
            executable: "/usr/local/bin/aism-relay",
            arguments: ["--socket", "/tmp/x y/events.sock"]
        ).displayCommand
        XCTAssertEqual(
            RelayPathCheck.executablePath(ofDisplayCommand: withSocket),
            "/usr/local/bin/aism-relay")
    }

    func testBrokenTargetForPackagedZeroArgumentRelay() {
        let expected = RelayInvocation(
            executable: "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay",
            arguments: []
        ).displayCommand
        XCTAssertEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [expected],
                expected: expected,
                probe: probe([
                    "/Applications/AISessionMonitor.app/Contents/MacOS/aism-relay": .missing
                ])),
            .brokenTarget(installed: expected, reason: .missing))
    }

    func testLiveReportsBrokenTargetForDeletedZeroArgumentRelayBinary() {
        let gone = directory.appendingPathComponent("gone")
        let command = RelayInvocation(executable: gone.path, arguments: []).displayCommand
        XCTAssertEqual(
            RelayPathCheck.live(installedRelayCommands: [command], expected: command),
            .brokenTarget(installed: command, reason: .missing))
    }

    func testEmptyExpectedNeverReportsMatches() {
        XCTAssertNotEqual(
            RelayPathCheck.evaluate(
                installedRelayCommands: [""],
                expected: "",
                probe: probe()),
            .matches)
    }

    // MARK: live probe (real filesystem)

    func testLiveProbeClassifiesRealFiles() throws {
        let missing = directory.appendingPathComponent("gone")
        let notExecutable = directory.appendingPathComponent("plain")
        let executable = directory.appendingPathComponent("runnable")
        try Data("x".utf8).write(to: notExecutable)
        try Data("x".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        XCTAssertEqual(RelayPathCheck.probeExecutable(at: missing.path), .missing)
        XCTAssertEqual(RelayPathCheck.probeExecutable(at: notExecutable.path), .notExecutable)
        XCTAssertEqual(RelayPathCheck.probeExecutable(at: executable.path), .ok)
        XCTAssertEqual(RelayPathCheck.probeExecutable(at: directory.path), .notRegularFile)
    }

    func testLiveReportsBrokenTargetForDeletedBinary() {
        let command = RelayInvocation(executable: directory.appendingPathComponent("gone").path)
            .displayCommand
        XCTAssertEqual(
            RelayPathCheck.live(installedRelayCommands: [command], expected: command),
            .brokenTarget(installed: command, reason: .missing))
    }

    // MARK: installedRelayCommands (read-only settings scan)

    var directory: URL!
    var settingsURL: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-relaypath-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        settingsURL = directory.appendingPathComponent("settings.json")
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    func testInstalledRelayCommandsEmptyForMissingFile() {
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [])
    }

    func testInstalledRelayCommandsFindsInstalledCommandOnce() throws {
        _ = try HookInstaller.install(settingsURL: settingsURL, relayCommand: expected)
        // Installed on all managed events, but reported once (deduped).
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [expected])
    }

    func testInstalledRelayCommandsIgnoresForeignNonRelayCommands() throws {
        let existing: [String: Any] = [
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "other-tool notify"]]]]
            ]
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [])
    }

    func testInstalledRelayCommandsIgnoresForeignRelayTool() throws {
        let existing: [String: Any] = [
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": "other-tool relay"]]]]
            ]
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [])
    }

    func testInstalledRelayCommandsCollectsStalePathEndingInRelay() throws {
        let stale = "/old/path/aism relay"
        let existing: [String: Any] = [
            "hooks": [
                "Stop": [["hooks": [["type": "command", "command": stale]]]]
            ]
        ]
        try JSONSerialization.data(withJSONObject: existing).write(to: settingsURL)
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [stale])
    }

    func testInstalledRelayCommandsEmptyForUnreadableFile() throws {
        try Data("not json".utf8).write(to: settingsURL)
        XCTAssertEqual(HookInstaller.installedRelayCommands(settingsURL: settingsURL), [])
    }
}
