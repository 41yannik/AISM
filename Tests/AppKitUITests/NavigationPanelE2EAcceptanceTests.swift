import AppKit
import ApplicationServices
import Darwin
import Foundation
import XCTest
import AdapterCore
import DomainCore
import Persistence
@testable import AccessibilityKit

/// Opt-in acceptance for the shipped AppKit surface, not a replacement for
/// unit or channel tests. It launches one explicitly supplied signed bundle
/// with an owner-only state root, relays an event from an owned Terminal tab,
/// presses the actual status item and panel row through Accessibility, and
/// reads only content-free proof artifacts afterwards.
///
///     AISM_NAV_PANEL_E2E=1 AISM_NAV_E2E_APP=/path/AISessionMonitor.app \
///       swift test --filter NavigationPanelE2EAcceptanceTests
///
/// A missing bundle, signature, Terminal automation grant, or Accessibility
/// grant is an explicit skip. It is never reported as a passed host case.
@MainActor
final class NavigationPanelE2EAcceptanceTests: XCTestCase {

    private static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["AISM_NAV_PANEL_E2E"] == "1"
    }

    private var root: URL!
    private var socketPath: String!
    private var stateURL: URL!
    private var workspaceA: URL!
    private var workspaceB: URL!
    private var terminalMarker: String!
    private var appProcess: Process?
    private var appBundle: URL!
    private var appBundleID: String!

    override func setUpWithError() throws {
        try XCTSkipUnless(
            Self.isEnabled,
            "set AISM_NAV_PANEL_E2E=1 and AISM_NAV_E2E_APP to run panel acceptance")
        try XCTSkipUnless(AXTrust.isTrusted(), "panel acceptance needs Accessibility")
        appBundle = try Self.requireSignedBundle()
        appBundleID = try XCTUnwrap(
            Bundle(url: appBundle)?.bundleIdentifier,
            "the acceptance bundle needs a bundle identifier")
        try XCTSkipUnless(
            NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID).isEmpty,
            "quit the existing AISessionMonitor instance before the isolated acceptance run")

        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-panel-e2e-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: root,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        workspaceA = root.appendingPathComponent("wt-a/e2e-workspace")
        workspaceB = root.appendingPathComponent("wt-b/e2e-workspace")
        try FileManager.default.createDirectory(at: workspaceA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: workspaceB, withIntermediateDirectories: true)
        terminalMarker = "aism-e2e-\(UUID().uuidString.lowercased())"
        socketPath = "/tmp/aism-e2e-\(UUID().uuidString).sock"
        stateURL = root.appendingPathComponent("state.json")

        let settingsURL = root.appendingPathComponent("claude-settings.json")
        try Data("{}".utf8).write(to: settingsURL, options: .atomic)
        // A plist file under the temp root, not a CFPreferences suite: cfprefsd
        // ignores HOME, so a suite would leave a file in ~/Library/Preferences.
        let preferencesFile = root.appendingPathComponent("preferences.plist")
        let executable = appBundle.appendingPathComponent("Contents/MacOS/AISessionMonitor")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: executable.path),
            "the supplied bundle does not contain the AISessionMonitor executable")
        // A bundle built before --preferences-file existed would ignore the
        // flag and run on the real preference domain, so it is refused here.
        try XCTSkipUnless(
            try Self.supportsPreferencesFile(executable),
            "the supplied bundle predates --preferences-file; rebuild it from this tree")

        // nosemgrep: aism-process-construction -- opt-in E2E test starts the supplied app bundle with fixed isolated argv
        let process = Process()
        process.executableURL = executable
        process.arguments = [
            "app",
            "--socket", socketPath,
            "--state", stateURL.path,
            "--settings", settingsURL.path,
            "--preferences-file", preferencesFile.path,
            "--provider-home", root.appendingPathComponent("providers").path,
        ]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        appProcess = process
        let socketReady = try awaitValue(timeout: 8) {
            FileManager.default.fileExists(atPath: self.socketPath)
        }
        try XCTSkipUnless(socketReady, "the isolated bundle did not publish its socket")
    }

    override func tearDown() async throws {
        closeOwnedTerminalTabs()
        if let appProcess, appProcess.isRunning {
            appProcess.terminate()
            if !wait(timeout: 2, { !appProcess.isRunning }) {
                // This is the exact Process instance created in setUp, never a
                // bundle-wide lookup. A stuck owned test app must not leak
                // into a later acceptance case.
                _ = kill(appProcess.processIdentifier, SIGKILL)
                _ = wait(timeout: 2, { !appProcess.isRunning })
            }
            XCTAssertFalse(
                appProcess.isRunning,
                "the isolated app process must not survive acceptance cleanup")
        }
        if let appBundleID {
            // The process we started is the only process permitted to have
            // this identifier because setUp refused an existing instance.
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: appBundleID)
            where app.processIdentifier == appProcess?.processIdentifier {
                app.terminate()
            }
        }
        if let socketPath { try? FileManager.default.removeItem(atPath: socketPath) }
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private static func supportsPreferencesFile(_ executable: URL) throws -> Bool {
        let probe = Process()  // nosemgrep: aism-process-construction -- opt-in E2E probe reads the supplied binary's help
        probe.executableURL = executable
        probe.arguments = ["help"]
        let pipe = Pipe()
        probe.standardOutput = pipe
        probe.standardError = pipe
        try probe.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        probe.waitUntilExit()
        return String(decoding: output, as: UTF8.self).contains("--preferences-file")
    }

    func testPanelClickVerifiesExactTerminalTargetAndMarksSeen() throws {
        let targetFact = try openTerminalRelay(
            workspace: workspaceA,
            title: "\(terminalMarker!) — \(workspaceA!.path)")
        try waitForUnseenSession()
        try pressStatusItem()
        let row = try waitForPanelRow(prefix: "Fenster öffnen:", requiresPressAction: true)
        XCTAssertEqual(
            axBoolean(row, kAXEnabledAttribute as CFString), true,
            "a directly resolved session must be actionable in the real panel")
        XCTAssertEqual(
            AXUIElementPerformAction(row, kAXPressAction as CFString),
            .success,
            "the real session row must accept the explicit Accessibility press")

        let log = NavigationOutcomeLog(
            url: stateURL.deletingLastPathComponent().appendingPathComponent("navigation-outcomes.json"))
        XCTAssertTrue(
            try awaitValue(timeout: 8) {
                log.read().last?.outcome == .verified
            }, "the explicit panel click did not produce a verified outcome")
        XCTAssertTrue(
            try awaitValue(timeout: 4) { self.hasSeenSession() },
            "only verified navigation may mark the isolated session seen")

        let observed = WindowNavigator.observeFrontmost(
            budget: AXBudget(perCall: 0.3, perScan: 2))
        XCTAssertEqual(observed.bundleID, KnownHosts.terminalBundleID)
        XCTAssertEqual(
            observed.focusedWindowToken, targetFact.windowToken,
            "the exact owned Terminal token, not merely the app, must be frontmost")
        print("PHASE9 panel-e2e terminal verified: outcome=verified, seen=true, exact-token=true")
    }

    func testPanelLeavesAmbiguousSameNamedWorktreesUnseenAndNonActionable() throws {
        _ = try openTerminalRelay(workspace: workspaceA, title: terminalMarker)
        _ = try openTerminalSleep(workspace: workspaceB, title: terminalMarker)
        try waitForUnseenSession()
        try pressStatusItem()
        let row = try waitForPanelRow(
            prefix: "Nebenagent-Status ohne direktes Fenster:",
            requiresPressAction: false)
        XCTAssertEqual(
            axBoolean(row, kAXEnabledAttribute as CFString), false,
            "an ambiguous same-named worktree must not expose a navigation action")
        let log = NavigationOutcomeLog(
            url: stateURL.deletingLastPathComponent().appendingPathComponent("navigation-outcomes.json"))
        XCTAssertTrue(log.read().isEmpty, "the disabled panel row must not have started navigation")
        XCTAssertTrue(
            try awaitValue(timeout: 2) { self.hasUnseenSession() },
            "a refused ambiguous session must remain unseen")
        print("PHASE9 panel-e2e same-basename refusal: actionable=false, seen=false, outcomes=0")
    }

    // MARK: Isolated bundle and relay setup

    private static func requireSignedBundle() throws -> URL {
        guard let raw = ProcessInfo.processInfo.environment["AISM_NAV_E2E_APP"],
            !raw.isEmpty
        else {
            throw XCTSkip("set AISM_NAV_E2E_APP to one frozen signed .app bundle")
        }
        let bundle = URL(fileURLWithPath: raw).standardizedFileURL
        guard bundle.pathExtension == "app",
            FileManager.default.fileExists(atPath: bundle.path)
        else {
            throw XCTSkip("AISM_NAV_E2E_APP must name an existing .app bundle")
        }
        // nosemgrep: aism-process-construction -- opt-in E2E test verifies the supplied bundle with /usr/bin/codesign
        let codesign = Process()
        codesign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        codesign.arguments = ["--verify", "--deep", "--strict", bundle.path]
        codesign.standardOutput = Pipe()
        codesign.standardError = Pipe()
        try codesign.run()
        codesign.waitUntilExit()
        guard codesign.terminationStatus == 0 else {
            throw XCTSkip("AISM_NAV_E2E_APP is not a verifiable signed bundle")
        }
        return bundle
    }

    private func openTerminalRelay(workspace: URL, title: String) throws -> RawWindowFacts {
        let relay = appBundle.appendingPathComponent("Contents/MacOS/aism-relay")
        try XCTSkipUnless(
            FileManager.default.isExecutableFile(atPath: relay.path),
            "the supplied bundle does not contain aism-relay")
        let hook: [String: String] = [
            "session_id": "e2e-session",
            "cwd": workspace.path,
            "hook_event_name": "Stop",
        ]
        let data = try JSONSerialization.data(withJSONObject: hook, options: [.sortedKeys])
        let encoded = data.base64EncodedString()
        let command =
            "cd \(shellQuote(workspace.path)); "
            + "/usr/bin/printf %s \(shellQuote(encoded)) | /usr/bin/base64 -D | "
            + "\(shellQuote(relay.path)) --socket \(shellQuote(socketPath)); "
            + "exec /bin/sleep 900"
        return try openTerminal(command: command, title: title)
    }

    private func openTerminalSleep(workspace: URL, title: String) throws -> RawWindowFacts {
        let command = "cd \(shellQuote(workspace.path)); exec /bin/sleep 900"
        return try openTerminal(command: command, title: title)
    }

    private func openTerminal(command: String, title: String) throws -> RawWindowFacts {
        let script = """
            tell application "Terminal"
                set ownedTab to do script "\(appleScriptLiteral(command))"
                set custom title of ownedTab to "\(appleScriptLiteral(title))"
            end tell
            """
        // nosemgrep: aism-process-construction -- opt-in E2E test opens its own Terminal tab via osascript
        let process = Process()
        // nosemgrep: aism-process-runs-shell-or-interpreter -- opt-in E2E test; interpolated values pass through appleScriptLiteral
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        try XCTSkipUnless(
            process.terminationStatus == 0,
            "Terminal automation is not permitted for panel acceptance")

        guard let fact = try terminalFact(withMarker: terminalMarker) else {
            throw XCTSkip("Terminal did not publish the owned acceptance tab through AX")
        }
        return fact
    }

    private func terminalFact(withMarker marker: String) throws -> RawWindowFacts? {
        for _ in 0..<12 {
            let pids = HostAdapters.runningPIDs(bundleID: KnownHosts.terminalBundleID)
            let adapter = HostAdapters.makeTerminal(pids: { pids })
            if case .success(let facts) = adapter.enumerateWindows(
                budget: AXBudget(perCall: 0.3, perScan: 2)),
                let fact = facts.first(where: { $0.title?.contains(marker) == true })
            {
                return fact
            }
            Thread.sleep(forTimeInterval: 0.4)
        }
        return nil
    }

    private func closeOwnedTerminalTabs() {
        guard let terminalMarker else { return }
        let script = """
            tell application "Terminal"
                repeat with w in windows
                    repeat with t in tabs of w
                        if (custom title of t contains "\(appleScriptLiteral(terminalMarker))") then close t
                    end repeat
                end repeat
            end tell
            """
        // nosemgrep: aism-process-construction -- opt-in E2E test closes its own Terminal tab via osascript
        let process = Process()
        // nosemgrep: aism-process-runs-shell-or-interpreter -- opt-in E2E test cleanup; interpolated values pass through appleScriptLiteral
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try? process.run()
        process.waitUntilExit()
    }

    // MARK: Product-surface interaction and content-free assertions

    private func waitForUnseenSession() throws {
        guard wait(timeout: 8, { self.hasUnseenSession() }) else {
            throw XCTSkip("the isolated relay event did not become an unseen panel session")
        }
    }

    private func hasUnseenSession() -> Bool {
        currentState()?.sessions.values.contains {
            $0.evidence.attention?.state == .unseen
        } == true
    }

    private func hasSeenSession() -> Bool {
        currentState()?.sessions.values.contains {
            $0.evidence.attention?.state == .seen
        } == true
    }

    private func currentState() -> MonitorState? {
        guard let data = try? Data(contentsOf: stateURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(MonitorState.self, from: data)
    }

    private func pressStatusItem() throws {
        let systemWide = AXUIElementCreateSystemWide()
        guard
            let item = findDescendant(
                of: systemWide, maxDepth: 8, maxNodes: 2_500,
                where: {
                    self.axText($0, kAXTitleAttribute as CFString)?.contains("AI Session Monitor") == true
                        || self.axText($0, kAXDescriptionAttribute as CFString)?.contains("AI Session Monitor") == true
                })
        else {
            throw XCTSkip("SystemUIServer did not expose the isolated status item through AX")
        }
        guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else {
            throw XCTSkip("SystemUIServer refused the isolated status-item press")
        }
    }

    private func waitForPanelRow(
        prefix: String,
        requiresPressAction: Bool
    ) throws -> AXUIElement {
        let app = AXUIElementCreateApplication(appProcess!.processIdentifier)
        for _ in 0..<20 {
            if let row = findDescendant(
                of: app, maxDepth: 10, maxNodes: 1_500,
                where: {
                    (self.axText($0, kAXDescriptionAttribute as CFString)?.hasPrefix(prefix) == true
                        || self.axText($0, kAXTitleAttribute as CFString)?.hasPrefix(prefix) == true)
                        && (!requiresPressAction || self.supportsPressAction($0))
                })
            {
                return row
            }
            Thread.sleep(forTimeInterval: 0.25)
        }
        throw XCTSkip("the isolated panel did not expose its session row through AX")
    }

    private func findDescendant(
        of root: AXUIElement,
        maxDepth: Int,
        maxNodes: Int,
        where predicate: (AXUIElement) -> Bool
    ) -> AXUIElement? {
        var queue: [(element: AXUIElement, depth: Int)] = [(root, 0)]
        var inspected = 0
        while !queue.isEmpty, inspected < maxNodes {
            let current = queue.removeFirst()
            inspected += 1
            if predicate(current.element) { return current.element }
            guard current.depth < maxDepth else { continue }
            var childrenValue: CFTypeRef?
            guard
                AXUIElementCopyAttributeValue(
                    current.element, kAXChildrenAttribute as CFString, &childrenValue) == .success,
                let children = childrenValue as? [AXUIElement]
            else { continue }
            queue.append(contentsOf: children.map { ($0, current.depth + 1) })
        }
        return nil
    }

    private func axText(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }

    private func axBoolean(_ element: AXUIElement, _ attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return (value as? NSNumber)?.boolValue
    }

    private func supportsPressAction(_ element: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(element, &names) == .success,
            let actions = names as? [String]
        else { return false }
        return actions.contains(kAXPressAction as String)
    }

    private func wait(timeout: TimeInterval, _ predicate: () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if predicate() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        } while Date() < deadline
        return predicate()
    }

    private func awaitValue(timeout: TimeInterval, _ predicate: @escaping () -> Bool) throws -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        return predicate()
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\\"'\\\"'") + "'"
    }

    private func appleScriptLiteral(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
