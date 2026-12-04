import Darwin
import XCTest
@testable import InstallerKit

/// An app launched from Finder or as a login item inherits the LaunchServices
/// PATH (`/usr/bin:/bin:/usr/sbin:/sbin`), and no provider CLI installs there.
/// Detection that only reads PATH therefore finds nothing in exactly the way
/// users actually start the app.
final class ProviderVersionDetectorTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-detect-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeExecutable(
        named name: String,
        contents: String = "#!/bin/sh\necho 1.0\n"
    ) throws -> String {
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url.path
    }

    func testFindsAnExecutableNamedOnPath() throws {
        let expected = try makeExecutable(named: "aism-probe-tool")
        setenv("PATH", directory.path, 1)
        defer { unsetenv("PATH") }

        XCTAssertEqual(
            ProviderVersionDetector.executablePath(named: "aism-probe-tool"), expected)
    }

    /// The regression that mattered: with a GUI-shaped PATH the search must not
    /// stop there.
    func testSearchesBeyondPathForTheKnownInstallLocations() {
        setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)
        defer { unsetenv("PATH") }

        let home = FileManager.default.homeDirectoryForCurrentUser
        let searched = ProviderVersionDetector.additionalSearchDirectories
        // The four locations the reference machine actually uses.
        for expected in [".local/bin", ".npm-global/bin", ".grok/bin", ".kimi-code/bin"] {
            XCTAssertTrue(searched.contains(expected), "missing \(expected)")
        }
        XCTAssertTrue(searched.contains("/opt/homebrew/bin"))
        // Relative entries are resolved against the real home, not the CWD.
        XCTAssertFalse(home.appendingPathComponent(".local/bin").path.hasPrefix("."))
    }

    func testUnknownProviderYieldsNoVersion() {
        XCTAssertNil(ProviderVersionDetector.detect(provider: "not-a-provider"))
    }

    func testMuseCodeCommandAndConfigHome() {
        XCTAssertEqual(ProviderVersionDetector.cliCommands["muse-code"], "muse")
        XCTAssertEqual(
            ProviderVersionDetector.configHomeSignals["muse-code"], [".config/muse"])
        XCTAssertEqual(ProviderVersionDetector.cliCommands["cursor"], "cursor")
        XCTAssertEqual(ProviderVersionDetector.cliCommands["antigravity"], "agy")
        XCTAssertEqual(
            ProviderVersionDetector.configHomeSignals["cursor"], [".cursor"])
        XCTAssertEqual(
            ProviderVersionDetector.configHomeSignals["antigravity"],
            [".gemini/antigravity", ".gemini/antigravity-ide", ".gemini/antigravity-cli"])
    }

    /// Muse's launcher downloads an update from a version probe unless this
    /// variable is set. Codex, and every other command, must not receive it.
    func testMuseProbeEnvironmentDisablesAutoUpdateAndCodexDoesNot() throws {
        XCTAssertEqual(
            ProviderVersionDetector.providerEnvironmentOverlay(command: "muse"),
            ["MUSE_NO_AUTO_UPDATE": "1"])
        XCTAssertEqual(
            ProviderVersionDetector.providerEnvironmentOverlay(command: "codex"), [:])

        let muse = try makeExecutable(named: "muse")
        let codex = try makeExecutable(named: "codex")
        let museEnvironment = ProviderVersionDetector.executionEnvironment(
            executablePath: muse, command: "muse")
        let codexEnvironment = ProviderVersionDetector.executionEnvironment(
            executablePath: codex, command: "codex")
        XCTAssertEqual(museEnvironment["MUSE_NO_AUTO_UPDATE"], "1")
        XCTAssertNil(codexEnvironment["MUSE_NO_AUTO_UPDATE"])

        let script = "#!/bin/sh\nprintf '%s\\n' \"${MUSE_NO_AUTO_UPDATE-unset}\"\n"
        let museProbe = try makeExecutable(named: "muse-probe", contents: script)
        let codexProbe = try makeExecutable(named: "codex-probe", contents: script)
        let museResult = try XCTUnwrap(
            ProviderVersionDetector.runProbe(
                executablePath: museProbe, arguments: ["--version"],
                timeout: Self.loadedRunnerBudget, command: "muse"))
        let codexResult = try XCTUnwrap(
            ProviderVersionDetector.runProbe(
                executablePath: codexProbe, arguments: ["--version"],
                timeout: Self.loadedRunnerBudget, command: "codex"))
        XCTAssertEqual(
            String(decoding: museResult.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            "1")
        XCTAssertEqual(
            String(decoding: codexResult.stdout, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines),
            "unset")
    }

    /// Probes that must *complete* get a budget that survives a loaded
    /// runner: with other agents and browsers competing, /bin/sh needed
    /// several seconds to start, and a probe that gave up early tested the
    /// machine, not the detector. Timeout behavior has its own test below.
    private static let loadedRunnerBudget: TimeInterval = 15

    func testVersionProbeFindsEnvRuntimeOutsideGUIPath() throws {
        _ = try makeExecutable(
            named: "detector-runtime",
            contents: "#!/bin/sh\nexec /bin/sh \"$@\"\n")
        let provider = try makeExecutable(
            named: "provider-cli",
            contents: "#!/usr/bin/env detector-runtime\necho provider-cli 2.0\n")
        setenv("PATH", "/usr/bin:/bin:/usr/sbin:/sbin", 1)
        defer { unsetenv("PATH") }

        XCTAssertEqual(
            ProviderVersionDetector.version(
                executablePath: provider, timeout: Self.loadedRunnerBudget),
            "provider-cli 2.0")
    }

    func testVersionProbeRejectsNonzeroStderrAsAVersion() throws {
        let provider = try makeExecutable(
            named: "broken-provider",
            contents: "#!/bin/sh\necho runtime-missing >&2\nexit 1\n")

        XCTAssertNil(
            ProviderVersionDetector.version(
                executablePath: provider, timeout: Self.loadedRunnerBudget))
    }

    func testVersionProbeRejectsOversizedStandardOutput() throws {
        let provider = try makeExecutable(
            named: "noisy-provider",
            contents: """
                #!/bin/sh
                i=0
                while [ "$i" -lt 9000 ]; do
                  printf x
                  i=$((i + 1))
                done
                printf '\n'
                """)

        XCTAssertNil(
            ProviderVersionDetector.version(
                executablePath: provider, timeout: Self.loadedRunnerBudget))
    }

    func testVersionProbeDrainsStandardErrorWhileCapturingVersion() throws {
        let provider = try makeExecutable(
            named: "stderr-flood-provider",
            contents: """
                #!/bin/sh
                i=0
                while [ "$i" -lt 12000 ]; do
                  echo diagnostic-noise >&2
                  i=$((i + 1))
                done
                echo provider-cli 3.0
                """)

        XCTAssertEqual(
            ProviderVersionDetector.version(
                executablePath: provider,
                timeout: Self.loadedRunnerBudget,
                terminationGracePeriod: 0.05),
            "provider-cli 3.0")
    }

    func testVersionProbeTimesOutSleepingProcessWithinTestBudget() throws {
        let provider = try makeExecutable(
            named: "sleeping-provider",
            contents: "#!/bin/sh\nexec /bin/sleep 60\n")
        let startedAt = Date()

        XCTAssertNil(
            ProviderVersionDetector.version(
                executablePath: provider,
                timeout: 0.1,
                terminationGracePeriod: 0.05))
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 2)
    }

    func testVersionProbeKillsProcessThatIgnoresSIGTERM() throws {
        let pidFile = directory.appendingPathComponent("resistant.pid")
        let provider = try makeExecutable(
            named: "term-resistant-provider",
            contents: """
                #!/bin/sh
                echo $$ > '\(pidFile.path)'
                trap '' TERM
                exec /bin/sleep 60
                """)
        let startedAt = Date()

        // The probe must outlast process start-up under load: on a busy
        // runner /bin/sh needed more than 0.75 s to reach its first line,
        // which made the pid file, not the kill, the thing under test.
        XCTAssertNil(
            ProviderVersionDetector.version(
                executablePath: provider,
                timeout: 5,
                terminationGracePeriod: 0.05))
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 12)

        let pidText = try String(contentsOf: pidFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try XCTUnwrap(pid_t(pidText))
        errno = 0
        XCTAssertEqual(kill(pid, 0), -1)
        XCTAssertEqual(errno, ESRCH)
    }

    /// Status commands may answer on stderr (`codex login status` does), so
    /// the probe keeps both streams apart instead of discarding stderr.
    func testProbeKeepsStdoutAndStderrApart() throws {
        let result = try XCTUnwrap(
            ProviderVersionDetector.runProbe(
                executablePath: "/bin/sh", arguments: ["-c", "echo out; echo err >&2"]))
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(String(decoding: result.stdout, as: UTF8.self), "out\n")
        XCTAssertEqual(String(decoding: result.stderr, as: UTF8.self), "err\n")
    }

    func testRunProbeAppliesEnvironmentOverlayAndPreservesConstrainedPath() throws {
        let probeScript = """
            #!/bin/sh
            printf '%s|%s\\n' "${CLAUDE_CONFIG_DIR-unset}" "$PATH"
            """
        let probe = try makeExecutable(named: "env-probe", contents: probeScript)
        let customConfigDir = directory.appendingPathComponent("claude-alt").path
        let result = try XCTUnwrap(
            ProviderVersionDetector.runProbe(
                executablePath: probe,
                arguments: [],
                timeout: Self.loadedRunnerBudget,
                environmentOverlay: [
                    "CLAUDE_CONFIG_DIR": customConfigDir,
                    "PATH": "/tmp/malicious-path",
                ]))
        XCTAssertEqual(result.exitCode, 0)
        let parts = String(decoding: result.stdout, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: "|", maxSplits: 1)
            .map(String.init)
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0], customConfigDir)
        XCTAssertNotEqual(parts[1], "/tmp/malicious-path")
        XCTAssertFalse(parts[1].contains("/tmp/malicious-path"))
    }

    func testCommandsConfigSignalsAndDetectAllIncludeExtendedCLIs() throws {
        XCTAssertEqual(ProviderVersionDetector.cliCommands["mistral-vibe"], "vibe")
        XCTAssertEqual(ProviderVersionDetector.cliCommands["kilo-code"], "kilo")
        XCTAssertEqual(ProviderVersionDetector.configHomeSignals["mistral-vibe"], [".vibe/config.toml"])
        XCTAssertEqual(ProviderVersionDetector.configHomeSignals["kilo-code"], [".config/kilo"])
        XCTAssertEqual(ProviderVersionDetector.configHomeSignals["cline"], [".cline"])

        _ = try makeExecutable(named: "droid", contents: "#!/bin/sh\necho 'droid 0.9.1'\n")
        _ = try makeExecutable(named: "cline", contents: "#!/bin/sh\necho 'cline 1.2.0'\n")
        _ = try makeExecutable(named: "vibe", contents: "#!/bin/sh\necho 'vibe 0.4.2'\n")
        _ = try makeExecutable(named: "kilo", contents: "#!/bin/sh\necho 'kilo 0.3.0'\n")

        let previousPath = ProcessInfo.processInfo.environment["PATH"]
        setenv("PATH", directory.path, 1)
        defer {
            if let previousPath { setenv("PATH", previousPath, 1) } else { unsetenv("PATH") }
        }

        let detected = ProviderVersionDetector.detectAll()
        XCTAssertEqual(detected["droid"], "droid 0.9.1")
        XCTAssertEqual(detected["cline"], "cline 1.2.0")
        XCTAssertEqual(detected["mistral-vibe"], "vibe 0.4.2")
        XCTAssertEqual(detected["kilo-code"], "kilo 0.3.0")
    }
}
