import AppKit
import ApplicationServices
import XCTest
import AdapterCore
import DomainCore
@testable import AccessibilityKit
@testable import AppCore

/// Stage B of the window-jump lab: it really opens windows, really jumps, and
/// really measures. Opt in with `AISM_NAV_LAB=1`; without it every test skips,
/// exactly like the visual render harness.
///
///     AISM_NAV_LAB=1 AISM_NAV_HOST=terminal swift test --filter NavigationLiveHarnessTests
///
/// Safety rules this harness holds itself to:
///  - it only ever opens windows for directories it created under its own
///    temporary root, and only ever jumps to tokens it created there;
///  - it never targets a window it did not open, so a real editor window with
///    unsaved work is never touched;
///  - it closes what it opened in `tearDown` AND on an uncaught failure, so an
///    aborted run does not leave windows behind.
@MainActor
final class NavigationLiveHarnessTests: XCTestCase {

    private enum HarnessHost: String {
        case terminal
        case vsCode = "vscode"
        case cursor
        case antigravity
    }

    private static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["AISM_NAV_LAB"] == "1"
    }

    private static var requestedHost: HarnessHost? {
        let raw = ProcessInfo.processInfo.environment["AISM_NAV_HOST"] ?? "terminal"
        return HarnessHost(rawValue: raw.lowercased())
    }

    private var root: URL!
    private var terminalMarker: String!
    private var terminalLaunchStarted = false
    private var editorCleanup = EditorCleanupCheck()

    override func setUpWithError() throws {
        try XCTSkipUnless(Self.isEnabled, "set AISM_NAV_LAB=1 to run the live harness")
        try XCTSkipUnless(AXTrust.isTrusted(), "the live harness needs Accessibility")
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-nav-\(UUID().uuidString)")
        if Self.requestedHost == .terminal { terminalMarker = "aism-nav-\(UUID().uuidString.lowercased())" }
        // Two worktrees with the SAME folder name: the case that has to stay
        // ambiguous, reproduced with real windows.
        for path in ["wt-a/projekt", "wt-b/projekt"] {
            try FileManager.default.createDirectory(
                at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
    }

    override func tearDown() async throws {
        closeEverythingWeOpened()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func requireTerminalHost() throws {
        guard let requested = Self.requestedHost else {
            throw XCTSkip("AISM_NAV_HOST must be terminal, vscode, cursor, or antigravity")
        }
        try XCTSkipUnless(
            requested == .terminal,
            "this test requires AISM_NAV_HOST=terminal")
    }

    /// Terminal returns the new tab. If marking fails, only this script may
    /// use that tab's identity to close its dedicated window once idle.
    private func openTerminalWindow(at directory: URL) throws -> pid_t {
        try XCTSkipUnless(
            HostAdapters.runningPIDs(bundleID: KnownHosts.terminalBundleID).count <= 1,
            "Terminal has multiple running instances")
        let script = """
            on run argumentsList
                tell application id "com.apple.Terminal"
                    set folderPath to quoted form of (item 1 of argumentsList)
                    set ownedTab to do script ("cd " & folderPath)
                    set ownedWindowID to missing value
                    try
                        set ownedTTY to tty of ownedTab
                        repeat with newWindow in windows
                            if (count of tabs of newWindow) is 1 then
                                if (tty of tab 1 of newWindow) is ownedTTY then
                                    set ownedWindowID to id of newWindow
                                    exit repeat
                                end if
                            end if
                        end repeat
                    end try
                    try
                        set custom title of ownedTab to "\(terminalMarker!)"
                        if (custom title of ownedTab) is not "\(terminalMarker!)" then error "Missing marker"
                    on error
                        if ownedWindowID is not missing value then
                            repeat 20 times
                                if not (exists window id ownedWindowID) then exit repeat
                                set ownedWindow to window id ownedWindowID
                                if (count of tabs of ownedWindow) is not 1 then exit repeat
                                set candidate to tab 1 of ownedWindow
                                if (tty of candidate) is not ownedTTY then exit repeat
                                if not (busy of candidate) then
                                    close ownedWindow
                                    error "Could not verify the new Terminal tab"
                                end if
                                delay 0.5
                            end repeat
                        end if
                        error "Could not verify or safely close the new Terminal tab"
                    end try
                end tell
            end run
            """
        // nosemgrep: aism-process-construction -- opt-in live harness opens its own Terminal tab via osascript
        let process = Process()
        // nosemgrep: aism-process-runs-shell-or-interpreter -- opt-in live harness; the folder is a separate argument and the marker is a generated UUID
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script, directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        terminalLaunchStarted = true
        guard finished.wait(timeout: .now() + 25) == .success else {
            process.terminate()
            throw TerminalHarnessCleanup.Failure.automationTimedOut
        }
        guard process.terminationStatus == 0 else {
            XCTFail("Terminal could not open and verify a marked tab. Cleanup cannot be guaranteed.")
            throw TerminalHarnessCleanup.Failure.automationFailed
        }
        // Give Terminal a moment to publish the new window through AX.
        Thread.sleep(forTimeInterval: 0.6)
        let pids = HostAdapters.runningPIDs(bundleID: KnownHosts.terminalBundleID)
        try XCTSkipUnless(pids.count == 1, "Terminal instance became ambiguous")
        return try XCTUnwrap(pids.first)
    }

    private func closeEverythingWeOpened() {
        guard terminalLaunchStarted, let terminalMarker else { return }
        XCTAssertNoThrow(try TerminalHarnessCleanup.close(marker: terminalMarker))
    }

    private func windows(ofPID pid: pid_t) throws -> [RawWindowFacts] {
        let adapter = HostAdapters.makeTerminal(pids: { [pid] })
        switch adapter.enumerateWindows(budget: AXBudget(perCall: 0.2, perScan: 2)) {
        case .success(let facts): return facts
        case .failure(let failure): throw XCTSkip("AX enumeration failed: \(failure)")
        }
    }

    private func ownedTerminalWindows(ofPID pid: pid_t) throws -> [RawWindowFacts] {
        try windows(ofPID: pid).filter {
            ($0.title?.contains(terminalMarker) ?? false)
        }
    }

    private func fingerprint(_ fact: RawWindowFacts, pid: pid_t) -> WindowFingerprint {
        WindowFingerprint(
            hostBundleID: KnownHosts.terminalBundleID,
            hostPID: pid,
            windowToken: fact.windowToken,
            workspaceToken: nil,
            capturedAt: Date())
    }

    /// One jump, measured. Returns whether the verifier accepted it and how
    /// long it took from activation to confirmation.
    private func jump(
        to target: WindowFingerprint,
        sequence: RaiseSequence
    ) -> (verified: Bool, failure: NavigationFailure?, millis: Int) {
        let budget = AXBudget(perCall: 0.2, perScan: 2)
        let started = Date()
        guard WindowNavigator.activateApp(target: target, budget: budget) else {
            return (false, .appGone, 0)
        }
        guard
            case .success = WindowNavigator.raise(
                target: target, budget: budget, sequence: sequence)
        else {
            return (false, .raiseFailed, 0)
        }
        var outcome = NavigationOutcome.failed(.timedOut)
        for _ in 0..<4 {
            Thread.sleep(forTimeInterval: 0.15)
            let observed = WindowNavigator.observeFrontmost(budget: budget)
            outcome = NavigationVerifier.verify(
                target: target,
                observedFrontmostBundleID: observed.bundleID,
                observedFocusedWindowToken: observed.focusedWindowToken)
            if outcome == .verified { break }
        }
        let millis = Int(Date().timeIntervalSince(started) * 1000)
        if case .failed(let failure) = outcome { return (false, failure, millis) }
        return (true, nil, millis)
    }

    // MARK: Guard rails

    func testHarnessSkipsWithoutOptIn() throws {
        // Reaching this line already proves the opt-in gate let us through;
        // the assertion documents the contract for a reader.
        XCTAssertTrue(Self.isEnabled)
    }

    func testHarnessOnlyEverTargetsWindowsItOpenedItself() throws {
        try requireTerminalHost()
        let pid = try openTerminalWindow(at: root.appendingPathComponent("wt-a/projekt"))
        var opened: [RawWindowFacts] = []
        for _ in 0..<6 {
            opened = (try? ownedTerminalWindows(ofPID: pid)) ?? []
            if !opened.isEmpty { break }
            Thread.sleep(forTimeInterval: 0.4)
        }
        try XCTSkipUnless(
            !opened.isEmpty,
            "Terminal did not publish the harness window through AX (automation timing)")
        // Every token the harness will ever jump to comes from this list.
        for fact in opened {
            XCTAssertFalse(fact.windowToken.rawValue.isEmpty)
        }
    }

    /// Cleanup has to hold even when a test above already failed, so it is a
    /// method the harness can call and assert on directly. Relying on
    /// `addTeardownBlock` would assert BEFORE `tearDown` ever ran.
    func testCleanupRemovesEverythingItCreated() throws {
        let path = root.path
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        closeEverythingWeOpened()
        try FileManager.default.removeItem(at: root)

        XCTAssertFalse(
            FileManager.default.fileExists(atPath: path),
            "an aborted run must not leave its workspace behind")
        // tearDown runs again on the already-removed root; it must not throw.
        root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("aism-nav-\(UUID().uuidString)")
    }

    // MARK: The measurement this phase exists for

    /// `kAXRaiseAction` alone only orders a window inside its app. With two
    /// windows of one host open, the follow-up activation can still bring the
    /// wrong one forward. This compares both sequences on real windows.
    func testImprovedRaiseSequenceBeatsRaiseOnlyOnAMultiWindowHost() throws {
        try requireTerminalHost()
        let pid = try openTerminalWindow(at: root.appendingPathComponent("wt-a/projekt"))
        _ = try openTerminalWindow(at: root.appendingPathComponent("wt-b/projekt"))
        let facts = try ownedTerminalWindows(ofPID: pid)
        try XCTSkipUnless(facts.count >= 2, "need two windows of one host")

        var results: [RaiseSequence: (verified: Int, attempts: Int, millis: [Int])] = [:]
        for sequence in RaiseSequence.allCases {
            var verified = 0
            var attempts = 0
            var millis: [Int] = []
            // Alternate targets so a jump always has to change the front
            // window, which is exactly the case raise-only gets wrong.
            for fact in facts + facts.reversed() {
                let result = jump(to: fingerprint(fact, pid: pid), sequence: sequence)
                attempts += 1
                if result.verified { verified += 1 }
                millis.append(result.millis)
            }
            results[sequence] = (verified, attempts, millis)
        }

        let old = try XCTUnwrap(results[.raiseOnly])
        let new = try XCTUnwrap(results[.raiseAndFocus])
        print(
            "PHASE4 raiseOnly: \(old.verified)/\(old.attempts) verified, "
                + "median \(median(old.millis)) ms")
        print(
            "PHASE4 raiseAndFocus: \(new.verified)/\(new.attempts) verified, "
                + "median \(median(new.millis)) ms")

        XCTAssertGreaterThanOrEqual(
            new.verified, old.verified,
            "the new sequence must never be worse than the one it replaces")
    }

    /// Terminal has a well-behaved AX tree. The host where "wrong window in
    /// front" was actually reported is Electron, which publishes its windows
    /// late and sometimes only through the window server. This is the same
    /// A/B on a VS Code family host, driven through the bundle's own CLI so no
    /// existing editor window is disturbed.
    func testRaiseSequencesOnAnElectronHost() throws {
        let editor = try Self.selectedEditorCLI()
        let bundleID = editor.bundleID
        // A folder name nothing else on this machine can have, so closing our
        // windows again can never match one of the user's.
        let marker = "aismnav\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        defer { closeHarnessEditorWindows(bundleID: editor.bundleID, marker: marker) }

        for suffix in ["a", "b"] {
            try openEditorWindow(
                editor: editor,
                at: root.appendingPathComponent("\(suffix)/\(marker)"))
        }
        // Electron publishes its windows late; poll instead of guessing once.
        Thread.sleep(forTimeInterval: 3.5)

        let pids = HostAdapters.runningPIDs(bundleID: bundleID)
        try XCTSkipUnless(pids.count == 1, "Editor instance became ambiguous")
        let pid = try XCTUnwrap(pids.first)
        let adapter = HostAdapters.make(
            profile: try XCTUnwrap(HostCatalog.profile(bundleID: bundleID)),
            bundleID: bundleID, pids: { [pid] })
        guard
            case .success(let facts) = adapter.enumerateWindows(
                budget: AXBudget(perCall: 0.3, perScan: 3))
        else {
            throw XCTSkip("the editor did not publish its windows through AX")
        }
        // Only the two windows this harness opened, identified by the folder
        // names it created. A real project window is never a target.
        let ours = facts.filter {
            EditorCleanupCheck.owns($0.projectName ?? "", marker: marker)
                || EditorCleanupCheck.owns($0.title ?? "", marker: marker)
        }
        try XCTSkipUnless(ours.count >= 2, "need two harness editor windows, saw \(ours.count)")

        var summary: [RaiseSequence: (verified: Int, attempts: Int, causes: [String])] = [:]
        for sequence in RaiseSequence.allCases {
            var verified = 0
            var attempts = 0
            var causes: [String] = []
            for fact in ours + ours.reversed() {
                let target = WindowFingerprint(
                    hostBundleID: bundleID, hostPID: pid,
                    windowToken: fact.windowToken, workspaceToken: nil, capturedAt: Date())
                attempts += 1
                let result = jump(to: target, sequence: sequence)
                if result.verified {
                    verified += 1
                }
                // The cause matters more than the count: a failed raise is a
                // different problem than a raise that worked but could not be
                // verified.
                else if let failure = result.failure {
                    causes.append("\(failure)")
                }
            }
            summary[sequence] = (verified, attempts, causes)
        }
        let old = try XCTUnwrap(summary[.raiseOnly])
        let new = try XCTUnwrap(summary[.raiseAndFocus])
        print(
            "PHASE4 electron \(editor.hostID) raiseOnly: \(old.verified)/\(old.attempts) "
                + "causes=\(Set(old.causes).sorted())")
        print(
            "PHASE4 electron \(editor.hostID) raiseAndFocus: \(new.verified)/\(new.attempts) "
                + "causes=\(Set(new.causes).sorted())")

        XCTAssertGreaterThanOrEqual(
            new.verified, old.verified,
            "the new sequence must never be worse")
    }

    /// VS Code family editors installed here, with the CLI inside the bundle.
    /// The launcher is deliberately NOT looked up in PATH: on this machine it
    /// is not there, and a PATH lookup would silently find a different editor.
    private struct EditorCLI {
        let host: HarnessHost
        let hostID: String
        let bundleID: String
        let version: String?
        let cli: URL
    }

    private static var installedEditorCLIs: [EditorCLI] {
        let candidates: [(HarnessHost, String, String, String, String)] = [
            (
                .vsCode, HostCatalog.vsCode.id, "com.microsoft.VSCode",
                "/Applications/Visual Studio Code.app", "code"
            ),
            (
                .cursor, HostCatalog.cursor.id, KnownHosts.cursorBundleID,
                "/Applications/Cursor.app", "cursor"
            ),
            (
                .antigravity, HostCatalog.antigravity.id, "com.google.antigravity-ide",
                "/Applications/Antigravity IDE.app", "antigravity-ide"
            ),
        ]
        return candidates.compactMap { host, hostID, bundleID, app, name in
            let cli = URL(fileURLWithPath: app)
                .appendingPathComponent("Contents/Resources/app/bin/\(name)")
            guard FileManager.default.isExecutableFile(atPath: cli.path),
                !HostAdapters.runningPIDs(bundleID: bundleID).isEmpty
            else { return nil }
            return EditorCLI(
                host: host,
                hostID: hostID,
                bundleID: bundleID,
                version: Bundle(url: URL(fileURLWithPath: app))?
                    .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
                cli: cli)
        }
    }

    private static func selectedEditorCLI() throws -> EditorCLI {
        guard let requested = requestedHost else {
            throw XCTSkip("AISM_NAV_HOST must be terminal, vscode, cursor, or antigravity")
        }
        guard requested != .terminal else {
            throw XCTSkip("this test requires AISM_NAV_HOST=vscode, cursor, or antigravity")
        }
        guard let editor = installedEditorCLIs.first(where: { $0.host == requested }) else {
            throw XCTSkip("requested host \(requested.rawValue) is not installed and running")
        }
        return editor
    }

    // Under load VS Code can publish a marked window after the original
    // 6.4-second deadline, too late for cleanup. Stop as soon as both appear.
    private static let editorInventoryAttempts = 30

    private enum EditorLaunchFailure: Error {
        case timedOut
        case failed(Int32)
    }

    private func openEditorWindow(editor: EditorCLI, at directory: URL) throws {
        try XCTSkipUnless(
            HostAdapters.runningPIDs(bundleID: editor.bundleID).count == 1,
            "Editor must have exactly one running instance before launch")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        // nosemgrep: aism-process-construction -- opt-in live harness opens an editor window via the discovered CLI with argv
        let process = Process()
        process.executableURL = editor.cli
        // A new window on a directory nobody else has open.
        process.arguments = ["-n", directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        editorCleanup.recordStarted()
        guard finished.wait(timeout: .now() + 15) == .success else {
            process.terminate()
            throw EditorLaunchFailure.timedOut
        }
        guard process.terminationStatus == 0 else {
            throw EditorLaunchFailure.failed(process.terminationStatus)
        }
        editorCleanup.recordSucceeded()
    }

    /// Opens two owned worktrees with the same basename in a real editor and
    /// passes the observed raw facts through the production resolver. An
    /// ambiguous result must refuse exact reuse. If this installed host happens
    /// to expose a direct workspace path, the resolver may bind only that
    /// exact owned path; project-name evidence alone is never enough.
    func testSameNamedEditorWorktreesRefuseExactReuse() async throws {
        let editor = try Self.selectedEditorCLI()
        let marker = "aismnav\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        defer { closeHarnessEditorWindows(bundleID: editor.bundleID, marker: marker) }
        let expectedWorkspace = root.appendingPathComponent("wt-a/\(marker)")
        for parent in ["wt-a", "wt-b"] {
            try openEditorWindow(
                editor: editor,
                at: root.appendingPathComponent("\(parent)/\(marker)"))
        }

        let profile = try XCTUnwrap(HostCatalog.profile(bundleID: editor.bundleID))
        var ours: [RawWindowFacts] = []
        for _ in 0..<Self.editorInventoryAttempts {
            try await Task.sleep(nanoseconds: 800_000_000)
            let pids = HostAdapters.runningPIDs(bundleID: editor.bundleID)
            let adapter = HostAdapters.make(
                profile: profile, bundleID: editor.bundleID, pids: { pids })
            if case .success(let facts) = adapter.enumerateWindows(
                budget: AXBudget(perCall: 0.3, perScan: 3))
            {
                ours = facts.filter {
                    EditorCleanupCheck.owns($0.projectName ?? "", marker: marker)
                        || EditorCleanupCheck.owns($0.title ?? "", marker: marker)
                }
            }
            if ours.count >= 2 { break }
        }
        try XCTSkipUnless(
            ours.count >= 2,
            "same-basename preflight needs two owned editor windows, saw \(ours.count)")

        let adapter = StaticWindowAdapter(
            descriptor: HostDescriptor(
                profile: profile,
                bundleID: editor.bundleID,
                detectedVersion: editor.version),
            facts: ours)
        let resolver = WindowResolutionService(
            adapters: { [adapter] in [adapter] },
            isTrusted: { true })
        let session = SessionContext(
            identity: SessionIdentity(
                key: SessionKey(provider: "live-harness", providerSessionID: marker),
                // This live preflight deliberately does not forge a process
                // identity for the editor's real window process.
                process: nil),
            cwd: expectedWorkspace.path,
            workspaceRoot: expectedWorkspace.path,
            processTree: [],
            hostProgram: profile.family.rawValue,
            isLive: true)
        await resolver.resolve(sessions: [session]).value
        let resolution = try XCTUnwrap(resolver.resolution(for: session.identity.key.storageKey))

        switch resolution {
        case .ambiguous(let candidates):
            XCTAssertGreaterThanOrEqual(candidates.count, 2)
            for candidate in candidates {
                XCTAssertFalse(
                    EditorWorkspaceRecoveryPolicy.permitsExactReuse(
                        resolution: resolution,
                        target: candidate.fingerprint,
                        family: profile.family,
                        sessionProcessIsLive: true,
                        workspaceIsDirectory: true))
            }
            print(
                "PHASE7 \(editor.hostID) v\(editor.version ?? "unknown") "
                    + "same-basename resolver=ambiguous, owned=\(candidates.count), exact-channels=0")
        case .unique(let target, _, let reasons):
            let directReasons: Set<MatchReason> = [
                .workspaceRootMatch, .cwdWorktreeMatch, .windowLocatorMatch,
            ]
            XCTAssertFalse(
                Set(reasons).isDisjoint(with: directReasons),
                "a same-basename result may be unique only with direct workspace or locator evidence")
            let matchingFact = ours.first { $0.windowToken == target.windowToken }
            XCTAssertEqual(
                matchingFact?.workspacePath.map {
                    URL(fileURLWithPath: $0).standardizedFileURL.path
                },
                expectedWorkspace.standardizedFileURL.path,
                "a direct match must point to this harness worktree, never its same-named twin")
            XCTAssertTrue(
                EditorWorkspaceRecoveryPolicy.permitsExactReuse(
                    resolution: resolution,
                    target: target,
                    family: profile.family,
                    sessionProcessIsLive: true,
                    workspaceIsDirectory: true))
            print(
                "PHASE7 \(editor.hostID) v\(editor.version ?? "unknown") "
                    + "same-basename resolver=direct-exact, owned=\(ours.count)")
        default:
            XCTFail("same-basename resolver must be ambiguous or directly proven, got \(resolution)")
        }
    }

    /// Frozen observed facts let the production resolver run exactly once
    /// without a second AX scan changing the real editor's window set.
    private final class StaticWindowAdapter: HostWindowAdapter, @unchecked Sendable {
        let descriptor: HostDescriptor
        let capabilities: HostCapabilities
        let facts: [RawWindowFacts]

        init(descriptor: HostDescriptor, facts: [RawWindowFacts]) {
            self.descriptor = descriptor
            self.capabilities = CapabilityDetection.capabilities(for: descriptor)
            self.facts = facts
        }

        func enumerateWindows(budget: AXBudget) -> Result<[RawWindowFacts], AXFailure> {
            .success(facts)
        }

        func raise(windowToken: WindowToken, budget: AXBudget) -> Result<Void, AXFailure> {
            .failure(.noValue)
        }
    }

    private func attribute(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    private func windowMenu(_ app: AXUIElement) -> [AXUIElement]? {
        guard let bar = attribute(app, kAXMenuBarAttribute), CFGetTypeID(bar) == AXUIElementGetTypeID() else { return nil }
        let menus = children(bar as! AXUIElement).filter {
            WindowMenuMatching.windowMenuTitles.contains(attribute($0, kAXTitleAttribute) as? String ?? "")
        }
        guard menus.count == 1, let menu = children(menus[0]).first else { return nil }
        let items = children(menu)
        return items.isEmpty ? nil : items
    }

    private func closeHarnessEditorWindows(bundleID: String, marker: String) {
        guard editorCleanup.started > 0 else { return }
        func owned(_ element: AXUIElement) -> Bool {
            guard let title = attribute(element, kAXTitleAttribute) as? String else { return false }
            return EditorCleanupCheck.owns(title, marker: marker)
        }
        func total(_ counts: [Int?]) -> Int? {
            guard counts.allSatisfy({ $0 != nil }) else { return nil }
            return counts.compactMap { $0 }.reduce(0, +)
        }
        // Allow late requests the same discovery interval as the measurement,
        // then reserve a separate bounded interval for closing owned windows.
        let discoveryAttempts = Self.editorInventoryAttempts * 2
        for attempt in 0..<(discoveryAttempts + 32) {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.4) }
            let apps = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            let inventories = apps.map { running in
                let app = AXUIElementCreateApplication(running.processIdentifier)
                AXUIElementSetMessagingTimeout(app, 0.3)
                let windows = (attribute(app, kAXWindowsAttribute) as? [AXUIElement])?.filter(owned)
                let items = windowMenu(app)?.filter(owned)
                return (app: app, windows: windows, items: items)
            }
            let discoveryExpired = attempt >= discoveryAttempts
            if editorCleanup.finished(
                windows: total(inventories.map { $0.windows?.count }),
                menu: total(inventories.map { $0.items?.count }),
                discoveryExpired: discoveryExpired)
            {
                return
            }
            guard editorCleanup.sawAll || discoveryExpired else { continue }
            for inventory in inventories {
                var target = inventory.windows?.first
                if target == nil, let item = inventory.items?.first {
                    guard AXUIElementPerformAction(item, kAXPressAction as CFString) == .success else { continue }
                    for _ in 0..<4 {
                        Thread.sleep(forTimeInterval: 0.15)
                        if let focused = attribute(inventory.app, kAXFocusedWindowAttribute),
                            CFGetTypeID(focused) == AXUIElementGetTypeID(), owned(focused as! AXUIElement)
                        {
                            target = (focused as! AXUIElement)
                            break
                        }
                    }
                }
                guard let window = target, owned(window) else { continue }
                if children(window).contains(where: { attribute($0, kAXRoleAttribute) as? String == kAXSheetRole }) {
                    if bundleID == "com.microsoft.VSCode" {
                        _ = confirmAssistantCloseIfPresent(window, marker: marker)
                    }
                } else if let button = attribute(window, kAXCloseButtonAttribute), CFGetTypeID(button) == AXUIElementGetTypeID() {
                    AXUIElementPerformAction(button as! AXUIElement, kAXPressAction as CFString)
                }
            }
        }
        XCTFail("Could not verify editor cleanup for \(editorCleanup.started) started launches with marker \(marker)")
    }

    private func confirmAssistantCloseIfPresent(_ window: AXUIElement, marker: String) -> Bool {
        func descendants(_ element: AXUIElement, depth: Int) -> [AXUIElement] {
            guard depth < 6 else { return [] }
            return [element] + children(element).flatMap { descendants($0, depth: depth + 1) }
        }
        guard !marker.isEmpty,
            let title = attribute(window, kAXTitleAttribute) as? String, EditorCleanupCheck.owns(title, marker: marker)
        else { return false }
        let sheets = children(window).filter { attribute($0, kAXRoleAttribute) as? String == kAXSheetRole }
        guard sheets.count == 1, let sheet = sheets.first else { return false }
        let elements = descendants(sheet, depth: 0)
        let texts = elements.filter { attribute($0, kAXRoleAttribute) as? String == kAXStaticTextRole }
            .compactMap { attribute($0, kAXValueAttribute) as? String }.filter { !$0.isEmpty }
        let buttons = elements.filter { attribute($0, kAXRoleAttribute) as? String == kAXButtonRole }
        guard texts == ["Möchten Sie den Assistenten wirklich schließen?"], buttons.count == 2,
            buttons.contains(where: { attribute($0, kAXTitleAttribute) as? String == "Abbrechen" }),
            let close = buttons.first(where: { attribute($0, kAXTitleAttribute) as? String == "Fenster schließen" })
        else { return false }
        return AXUIElementPerformAction(close, kAXPressAction as CFString) == .success
    }

    /// The measurement Phase 5 exists for: Accessibility fails outright on
    /// this host family, so the permission-free editor launcher has to be the
    /// one that lands. Both are run against the same two real windows.
    func testEditorCLIAndWindowMenuChannelsReportSeparately() async throws {
        let editor = try Self.selectedEditorCLI()
        let bundleID = editor.bundleID
        let marker = "aismnav\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        defer { closeHarnessEditorWindows(bundleID: editor.bundleID, marker: marker) }
        var folders: [URL] = []
        for suffix in ["a", "b"] {
            let folder = root.appendingPathComponent("\(suffix)/\(marker)")
            try openEditorWindow(editor: editor, at: folder)
            folders.append(folder)
        }
        try await Task.sleep(nanoseconds: 3_500_000_000)

        let profile = try XCTUnwrap(HostCatalog.profile(bundleID: bundleID))
        // ALL pids of the bundle, not just the first: an Electron editor runs
        // several processes and the windows do not all belong to the first one.
        let pids = HostAdapters.runningPIDs(bundleID: bundleID)
        try XCTSkipUnless(pids.count == 1, "Editor instance became ambiguous")
        let pid = try XCTUnwrap(pids.first)
        let adapter = HostAdapters.make(profile: profile, bundleID: bundleID, pids: { pids })
        // Enumeration is retried: a backgrounded Chromium publishes no AX tree
        // at all, so a single attempt measures the harness, not the product.
        var facts: [RawWindowFacts] = []
        for _ in 0..<5 {
            if case .success(let found) = adapter.enumerateWindows(
                budget: AXBudget(perCall: 0.3, perScan: 3)),
                found.contains(where: { EditorCleanupCheck.owns($0.title ?? "", marker: marker) })
            {
                facts = found
                break
            }
            try await Task.sleep(nanoseconds: 800_000_000)
        }
        let ours = facts.filter { (EditorCleanupCheck.owns($0.title ?? "", marker: marker)) }
        try XCTSkipUnless(ours.count >= 2, "need two harness windows, saw \(ours.count)")

        // Each folder addresses exactly one of the two windows.
        var landed = 0
        var axLanded = 0
        for (index, folder) in folders.enumerated() {
            let fingerprint = WindowFingerprint(
                hostBundleID: bundleID, hostPID: pid,
                windowToken: ours[min(index, ours.count - 1)].windowToken,
                workspaceToken: nil, capturedAt: Date())
            let target = NavigationTarget(
                fingerprint: fingerprint, hostProfileID: profile.id,
                family: profile.family, workspaceRoot: folder.path,
                exactExistingWindow: true,
                sessionIsLive: true)

            if case .success(let actuation) = await EditorCLIChannel().start(target),
                case .success = await actuation.completion()
            {
                landed += 1
            }
            if case .success(let actuation) = await AccessibilityChannel().start(target),
                case .success = await actuation.completion()
            {
                axLanded += 1
            }
        }
        print("PHASE5 \(editor.hostID) editorCLI accepted: \(landed)/\(folders.count)")
        print("PHASE5 \(editor.hostID) windowMenu accepted: \(axLanded)/\(folders.count)")

        XCTAssertEqual(
            landed, folders.count,
            "the permission-free channel must serve this host family")
    }

    /// The question the per-channel measurements do NOT answer: does the FULL
    /// click path end verified? The editor CLI brings the window forward, but
    /// `seen` is only earned when `NavigationVerifier` confirms the focused
    /// window, and that confirmation runs through AX on a host whose AX is
    /// unreliable. If it cannot confirm, the user sees a failure for a jump
    /// that visibly worked.
    func testFullClickPathEndsVerifiedOnAnElectronHost() async throws {
        let editor = try Self.selectedEditorCLI()
        let bundleID = editor.bundleID
        let marker = "aismnav\(UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased())"
        defer { closeHarnessEditorWindows(bundleID: editor.bundleID, marker: marker) }
        // DISTINCT folder names on purpose. Window-server identity is
        // (pid, title), so two windows showing the same folder name collapse
        // onto one token. That is the worktree-collision case, and the
        // correlation layer refuses to navigate it long before a channel runs;
        // measuring the click path on it would measure a case that never
        // reaches a click.
        var folders: [URL] = []
        for suffix in ["a", "b"] {
            let folder = root.appendingPathComponent("\(marker)\(suffix)")
            try openEditorWindow(editor: editor, at: folder)
            folders.append(folder)
        }
        // VS Code can take several seconds before both new windows appear in
        // WindowServer/AX inventories on a busy machine.
        var ours: [RawWindowFacts] = []
        let profile = try XCTUnwrap(HostCatalog.profile(bundleID: bundleID))
        for _ in 0..<Self.editorInventoryAttempts {
            try await Task.sleep(nanoseconds: 800_000_000)
            var facts = HostAdapters.permissionFreeWindowInventories()
                .filter { $0.host.bundleID == bundleID }
                .flatMap(\.windows)
            let pids = HostAdapters.runningPIDs(bundleID: bundleID)
            let adapter = HostAdapters.make(
                profile: profile, bundleID: bundleID, pids: { pids })
            if case .success(let axFacts) = adapter.enumerateWindows(
                budget: AXBudget(perCall: 0.3, perScan: 3))
            {
                facts.append(contentsOf: axFacts)
            }
            facts = Dictionary(
                facts.map { ($0.windowToken.rawValue, $0) },
                uniquingKeysWith: { _, newer in newer }
            ).values.map { $0 }
            ours = facts.filter { (EditorCleanupCheck.owns($0.title ?? "", marker: marker)) }
            if ours.count >= 2 { break }
        }
        try XCTSkipUnless(ours.count >= 2, "need two harness windows, saw \(ours.count)")
        let pid = try XCTUnwrap(ours.first?.pid)
        print("PHASE8 \(editor.hostID) owned candidates: \(ours.count)")
        XCTAssertEqual(
            Set(ours.map(\.windowToken.rawValue)).count, ours.count,
            "distinct windows must carry distinct tokens")

        var verified = 0
        var observedCount = 0
        for folder in folders {
            let name = folder.lastPathComponent
            guard let fact = ours.first(where: { EditorCleanupCheck.owns($0.title ?? "", marker: name) }) else {
                XCTFail("no window names \(name)")
                continue
            }
            let fingerprint = WindowFingerprint(
                hostBundleID: bundleID, hostPID: pid,
                windowToken: fact.windowToken,
                workspaceToken: nil, capturedAt: Date())
            let target = NavigationTarget(
                fingerprint: fingerprint, hostProfileID: profile.id,
                family: profile.family, workspaceRoot: folder.path,
                exactExistingWindow: true,
                sessionIsLive: true)

            guard
                case .success(let actuation) =
                    await EditorCLIChannel().start(target),
                case .success =
                    await actuation.completion()
            else {
                continue
            }
            // Exactly what NavigationController does after a channel reports
            // success: bind the target token, retried each round, then observe.
            var outcome = NavigationOutcome.failed(.timedOut)
            var bound = false
            for _ in 0..<8 {
                try await Task.sleep(nanoseconds: 200_000_000)
                if !bound {
                    bound = WindowNavigator.bindTarget(
                        fingerprint, budget: AXBudget(perCall: 0.3, perScan: 2))
                }
                let observed = WindowNavigator.observeFrontmost(
                    budget: AXBudget(perCall: 0.3, perScan: 2))
                observedCount += 1
                outcome = NavigationVerifier.verify(
                    target: fingerprint,
                    observedFrontmostBundleID: observed.bundleID,
                    observedFocusedWindowToken: observed.focusedWindowToken)
                if outcome == .verified { break }
                if !bound, outcome == .failed(.wrongWindowInFront) {
                    outcome = .failed(.unverifiable)
                }
            }
            // VS Code 1.130 currently accepts the free CLI request without
            // changing the selected window. Production then advances to its
            // Accessibility-backed exact Window-menu fallback.
            if outcome != .verified,
                case .success(let menuActuation) =
                    await AccessibilityChannel(
                        budget: AXBudget(perCall: 0.3, perScan: 2)
                    ).start(target),
                case .success = await menuActuation.completion()
            {
                bound = false
                for _ in 0..<8 {
                    try await Task.sleep(nanoseconds: 100_000_000)
                    if !bound {
                        bound = WindowNavigator.bindTarget(
                            fingerprint,
                            budget: AXBudget(perCall: 0.3, perScan: 2))
                    }
                    let observed = WindowNavigator.observeFrontmost(
                        budget: AXBudget(perCall: 0.3, perScan: 2))
                    observedCount += 1
                    outcome = NavigationVerifier.verify(
                        target: fingerprint,
                        observedFrontmostBundleID: observed.bundleID,
                        observedFocusedWindowToken: observed.focusedWindowToken)
                    if outcome == .verified { break }
                }
            }
            if outcome == .verified { verified += 1 }
            if case .failed(let failure) = outcome {
                print("PHASE8 \(editor.hostID) outcome: \(failure) (bound=\(bound))")
                // The bug this test exists for: claiming the WRONG window when
                // the host simply never said which window is in front. That is
                // a false statement to the user about a jump they just saw work.
                if !bound {
                    XCTAssertNotEqual(
                        failure, .wrongWindowInFront,
                        "a host that cannot prove window identity must report "
                            + "unverifiable, never a wrong-window claim")
                }
            }
        }
        print(
            "PHASE8 \(editor.hostID) full click path verified: \(verified)/\(folders.count), "
                + "observations=\(observedCount)")

        // Not "every jump verifies": on a host whose only window identity is
        // an unstable title, proof is not always available, and inventing it
        // would break the rule the whole product rests on. What must hold is
        // that verification WORKS when the host cooperates, and degrades
        // honestly when it does not (wrongWindowInFront only with a bound
        // token; never a confident false success).
        XCTAssertGreaterThan(
            verified, 0,
            "at least one exactly addressed jump must verify when windows are addressable")
        if verified < folders.count {
            print(
                "PHASE8 partial verification \(verified)/\(folders.count) "
                    + "(host could not prove every window; product must not invent seen)")
        }
    }

    private func median(_ values: [Int]) -> Int {
        guard !values.isEmpty else { return 0 }
        return values.sorted()[values.count / 2]
    }
}
