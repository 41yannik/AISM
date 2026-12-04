import AccountKit
import DomainCore
import InstallerKit
import SessionSourceKit
import XCTest

/// Opt-in live acceptance: asks the installed provider clients through AISM's
/// own sign-in parsers and quota readers. Prints states and percentages only.
/// Run: AISM_LIVE_PROBE=1 swift test --filter ZZLiveProbeTests
final class ZZLiveProbeTests: XCTestCase {
    func testLive() async throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["AISM_LIVE_PROBE"] == "1",
            "set AISM_LIVE_PROBE=1 to ask the installed clients")
        let home = FileManager.default.homeDirectoryForCurrentUser
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("aism-live-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func environment(_ path: String) -> [String: String] {
            var value = ProviderVersionDetector.executionEnvironment(executablePath: path)
            value["HOME"] = home.path
            return value
        }
        func show(_ windows: [UsageWindow]?) -> String {
            windows.map { $0.map { "\($0.windowMinutes)min \(Int($0.usedPercent))% used" }.joined(separator: ", ") } ?? "nil"
        }
        var signedIn: Set<String> = []
        func status(_ command: String, _ arguments: [String], _ parse: (Int32, String, String) -> AccountSignInState) {
            guard let path = ProviderVersionDetector.executablePath(named: command) else {
                print("LIVE \(command): not installed")
                return
            }
            let result = ProviderVersionDetector.runProbe(
                executablePath: path, arguments: arguments, timeout: 5,
                command: command == "muse" ? "muse" : nil, environmentOverlay: ["HOME": home.path])
            guard let result else {
                print("LIVE \(command): checkFailed (no answer)")
                return
            }
            let state = parse(
                result.exitCode, String(decoding: result.stdout, as: UTF8.self),
                String(decoding: result.stderr, as: UTF8.self))
            if case .signedIn = state { signedIn.insert(command) }
            print("LIVE \(command) sign-in: \(state)")
        }
        status("claude", ["auth", "status"]) { code, out, _ in AccountCLIStatusParser.claude(exitCode: code, stdout: out) }
        status("codex", ["login", "status"], AccountCLIStatusParser.codex)
        status("agy", ["models"], AccountCLIStatusParser.antigravity)
        status("opencode", ["auth", "list"], AccountCLIStatusParser.openCodeAuthList)
        status("cursor-agent", ["status"], AccountCLIStatusParser.cursorAgent)
        for round in 1...2 {
            if let path = ProviderVersionDetector.executablePath(named: "claude") {
                let value = await ClaudeUsageQuota.read(
                    executablePath: path, environment: environment(path), workingDirectory: directory)
                print("LIVE \(round) claude quota: \(show(value?.windows))")
            }
            if let path = ProviderVersionDetector.executablePath(named: "codex") {
                let value = await CodexAppServerQuota.read(
                    executablePath: path, environment: environment(path), workingDirectory: directory,
                    clientVersion: "0")
                print("LIVE \(round) codex quota: \(show(value?.windows))")
            }
            // Signed out, `/usage` would open the browser.
            if signedIn.contains("agy"), let path = ProviderVersionDetector.executablePath(named: "agy") {
                let value = await AntigravityUsageQuota.read(
                    executablePath: path, environment: environment(path), workingDirectory: directory)
                print("LIVE \(round) agy quota: \(show(value))")
            }
            if let path = ProviderVersionDetector.executablePath(named: "muse") {
                let value = await MuseUsageQuota.read(executablePath: path, home: home)
                print("LIVE \(round) muse quota: \(value == nil ? "nil" : "answered")")
            }
        }
    }
}
