import XCTest
import AdapterCore
import DomainCore
@testable import AccessibilityKit

final class EditorCLIChannelTests: XCTestCase {

    private func target(
        bundleID: String = "com.microsoft.VSCode",
        family: HostFamily = .vsCodeFamily,
        workspaceRoot: String? = "/repo/alpha",
        exactExistingWindow: Bool = true
    ) -> NavigationTarget {
        NavigationTarget(
            fingerprint: WindowFingerprint(
                hostBundleID: bundleID,
                windowToken: WindowToken(rawValue: "w1"),
                workspaceToken: nil,
                capturedAt: Date(timeIntervalSince1970: 0)),
            hostProfileID: "vscode",
            family: family,
            workspaceRoot: workspaceRoot,
            exactExistingWindow: exactExistingWindow,
            sessionIsLive: true)
    }

    private func result(
        _ channel: EditorCLIChannel,
        target: NavigationTarget
    ) async -> Result<NavigationEvidence, NavigationChannelFailure> {
        switch await channel.start(target) {
        case .failure(let failure): return .failure(failure)
        case .success(let actuation): return await actuation.completion()
        }
    }

    private let launcher = URL(fileURLWithPath: "/tmp/fake-code")

    /// The runner closure is `@Sendable`, so what it records has to live in a
    /// reference the closure can safely reach rather than in a captured var.
    private final class Invocations: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [(URL, [String])] = []

        func record(_ executable: URL, _ arguments: [String]) {
            lock.lock(); defer { lock.unlock() }
            calls.append((executable, arguments))
        }

        var count: Int { lock.lock(); defer { lock.unlock() }; return calls.count }
        var first: (URL, [String])? { lock.lock(); defer { lock.unlock() }; return calls.first }
        var lastArguments: [String] { lock.lock(); defer { lock.unlock() }; return calls.last?.1 ?? [] }
    }
    /// The default target's folder, reported as open unless a test says otherwise.
    private let folderIsOpen: @Sendable (String) -> Set<String> = { _ in ["alpha"] }
    /// The host is present in every test that is about what the channel DOES.
    /// Whether it is really running is a separate question with its own test.
    private let hostRuns: @Sendable (String) -> Bool = { _ in true }
    /// The fixture root `/repo/alpha` exists nowhere; tests about what the
    /// channel does treat every absolute path as an existing folder.
    private let anyFolder: @Sendable (String) -> Bool = { _ in true }

    func testNeedsNoAccessibilityGrant() {
        XCTAssertEqual(EditorCLIChannel().permission, .none)
    }

    func testOnlyHandlesTheVSCodeFamily() {
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher }, runner: { _, _ in true }, directoryExists: anyFolder)

        XCTAssertTrue(channel.canHandle(target()))
        XCTAssertFalse(channel.canHandle(target(family: .appleTerminal)))
        XCTAssertFalse(channel.canHandle(target(family: .terminalEmulator)))
    }

    /// The editor addresses a window by its FOLDER. Without one there is
    /// nothing to hand it, so the channel must decline instead of guessing.
    func testWithoutAWorkspaceRootItDeclines() {
        let channel = EditorCLIChannel(launcher: { _ in self.launcher }, runner: { _, _ in true })

        XCTAssertFalse(channel.canHandle(target(workspaceRoot: nil)))
        XCTAssertFalse(channel.canHandle(target(workspaceRoot: "")))
    }

    /// A root `start` would refuse must not be planned at all: a deleted
    /// worktree folder would otherwise be recorded as an unavailable channel
    /// for a launcher that works.
    func testDeclinesARootTheLauncherWouldRefuse() {
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher }, runner: { _, _ in true },
            directoryExists: { $0 == "/repo/alpha" })

        XCTAssertTrue(channel.canHandle(target(workspaceRoot: "/repo/alpha")))
        XCTAssertFalse(channel.canHandle(target(workspaceRoot: "/repo/gone")))
        XCTAssertFalse(channel.canHandle(target(workspaceRoot: "repo/alpha")))
        XCTAssertFalse(channel.canHandle(target(workspaceRoot: "/repo/alpha/../..")))
        XCTAssertFalse(channel.canHandle(target(workspaceRoot: "-rf")))
    }

    func testDeclinesWhenTheBundleHasNoLauncher() {
        let channel = EditorCLIChannel(launcher: { _ in nil }, runner: { _, _ in true })

        XCTAssertFalse(channel.canHandle(target()))
    }

    /// `--reuse-window` is the whole mechanism: on a folder that is already
    /// open it focuses THAT window instead of opening a new one.
    func testPassesReuseWindowAndTheWorkspacePath() async throws {
        let invocations = Invocations()
        let launcher = self.launcher
        let channel = EditorCLIChannel(
            launcher: { _ in launcher },
            runner: { executable, arguments in
                invocations.record(executable, arguments)
                return true
            },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            directoryExists: anyFolder)

        _ = await result(channel, target: target())

        XCTAssertEqual(invocations.count, 1)
        XCTAssertEqual(invocations.first?.0, launcher)
        XCTAssertEqual(invocations.first?.1, ["--reuse-window", "/repo/alpha"])
    }

    /// The regression this guard exists for. Measured on VS Code 1.130:
    /// `--reuse-window` against a folder that is open nowhere REPLACES the last
    /// active window's workspace, so the command must not even be issued.
    func testNeverRunsWithoutAnExactExistingBinding() async {
        let invocations = Invocations()
        let launcher = self.launcher
        let channel = EditorCLIChannel(
            launcher: { _ in launcher },
            runner: { executable, arguments in
                invocations.record(executable, arguments)
                return true
            },
            openFolders: { _ in ["beta", "gamma"] },
            isHostRunning: hostRuns,
            directoryExists: anyFolder)

        let result = await result(
            channel, target: target(exactExistingWindow: false))

        XCTAssertEqual(
            invocations.count, 0,
            "issuing this would overwrite a foreign workspace")
        guard case .failure(let failure) = result else {
            return XCTFail("a destination that is not open must not read as success")
        }
        XCTAssertEqual(failure, .targetNotOpen)
    }

    /// A same-named worktree is explicitly not proof that the exact target is
    /// open. Running here could replace the active workspace.
    func testSameNamedWorktreeNeverAuthorizesReuseWindow() async {
        let invocations = Invocations()
        let launcher = self.launcher
        let channel = EditorCLIChannel(
            launcher: { _ in launcher },
            runner: { executable, args in
                invocations.record(executable, args)
                return true
            },
            openFolders: { _ in ["alpha"] },
            isHostRunning: hostRuns,
            directoryExists: anyFolder)

        let result = await result(
            channel,
            target: target(
                workspaceRoot: "/somewhere/else/alpha",
                exactExistingWindow: false))

        XCTAssertEqual(invocations.count, 0)
        guard case .failure(let failure) = result else {
            return XCTFail("basename equality must not authorize reuse")
        }
        XCTAssertEqual(failure, .targetNotOpen)
    }

    /// Nothing about the check may depend on Accessibility: the whole point of
    /// this channel is that it works without any grant.
    func testTheOpenFolderCheckNeedsNoAccessibility() {
        XCTAssertEqual(EditorCLIChannel(openFolders: { _ in [] }).permission, .none)
        _ = EditorCLIChannel.openFolders(bundleID: "com.microsoft.VSCode")
    }

    /// The channel reports what it did, never what it achieved. Whether the
    /// right window is in front is the caller's verification to make. It does
    /// activate the host after a successful CLI so frontmost is not left on
    /// another app (wrongAppInFront regression).
    func testSuccessClaimsCommandAndHostActivation() async throws {
        final class Activation: @unchecked Sendable {
            private let lock = NSLock()
            private var ids: [String] = []
            func record(_ id: String) { lock.lock(); ids.append(id); lock.unlock() }
            var count: Int { lock.lock(); defer { lock.unlock() }; return ids.count }
            var last: String? { lock.lock(); defer { lock.unlock() }; return ids.last }
        }
        let activation = Activation()
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            runner: { _, _ in true },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            activateHost: { id in
                activation.record(id)
                return true
            },
            directoryExists: anyFolder)

        guard
            case .success(let evidence) =
                await result(channel, target: target())
        else {
            return XCTFail("the channel should have run with everything injected")
        }
        XCTAssertTrue(evidence.commandAccepted)
        XCTAssertFalse(evidence.windowVerified, "the channel may never claim this")
        XCTAssertTrue(evidence.appActivated)
        XCTAssertEqual(activation.count, 1)
        XCTAssertEqual(activation.last, "com.microsoft.VSCode")
    }

    func testFailedCommandDoesNotActivateHost() async {
        final class Activation: @unchecked Sendable {
            private let lock = NSLock()
            private(set) var count = 0
            func record() { lock.lock(); count += 1; lock.unlock() }
        }
        let activation = Activation()
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            runner: { _, _ in false },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            activateHost: { _ in
                activation.record(); return true
            },
            directoryExists: anyFolder)

        guard case .failure = await result(channel, target: target()) else {
            return XCTFail("a non-zero exit must not read as success")
        }
        XCTAssertEqual(activation.count, 0)
    }

    /// Records host activations from `@Sendable` closures.
    private final class ActivationLog: @unchecked Sendable {
        private let lock = NSLock()
        private var ids: [String] = []
        func record(_ id: String) { lock.lock(); ids.append(id); lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return ids.count }
    }

    /// N-5: a launcher that returns only after the jump was superseded must not
    /// bring the editor forward anymore. That late activation stole focus from
    /// wherever the user had gone in the meantime.
    func testACancelledActuationNeverActivatesTheHost() async throws {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let activation = ActivationLog()
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            runner: { _, _ in
                entered.signal()
                release.wait()
                return true
            },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            activateHost: { id in
                activation.record(id); return true
            },
            directoryExists: anyFolder)

        guard case .success(let actuation) = await channel.start(target()) else {
            return XCTFail("the channel should have started")
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 5), .success)
        actuation.cancel()
        release.signal()
        let completion = await actuation.completion()

        XCTAssertEqual(activation.count, 0, "a cancelled jump must not focus the editor")
        guard case .failure = completion else {
            return XCTFail("a cancelled jump must not report success")
        }
    }

    /// Cancelling the actuation must reach the launcher process itself, not
    /// only the Swift task waiting on it.
    func testCancellingTheActuationCancelsTheLauncherExecutor() async throws {
        final class BlockingExecutor: EditorLauncherExecuting, @unchecked Sendable {
            let entered = DispatchSemaphore(value: 0)
            let cancelled = DispatchSemaphore(value: 0)
            func run(_ executable: URL, _ arguments: [String], deadline: DispatchTime) -> Bool {
                entered.signal()
                return cancelled.wait(timeout: deadline) == .timedOut
            }
            func cancel() { cancelled.signal() }
        }
        let executor = BlockingExecutor()
        let activation = ActivationLog()
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            executorFactory: { executor },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            activateHost: { id in
                activation.record(id); return true
            },
            directoryExists: anyFolder)

        guard case .success(let actuation) = await channel.start(target()) else {
            return XCTFail("the channel should have started")
        }
        XCTAssertEqual(executor.entered.wait(timeout: .now() + 5), .success)
        let startedAt = Date()
        actuation.cancel()
        _ = await actuation.completion()

        XCTAssertLessThan(
            Date().timeIntervalSince(startedAt), 1.5,
            "cancel must end the launcher, not wait for its deadline")
        XCTAssertEqual(activation.count, 0)
    }

    func testTheProcessExecutorTerminatesALauncherOnCancel() {
        let executor = EditorLauncherProcessExecutor()
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(200)) {
            executor.cancel()
        }
        let startedAt = Date()
        let succeeded = executor.run(
            URL(fileURLWithPath: "/bin/sleep"), ["10"], deadline: .now() + 10)

        XCTAssertFalse(succeeded)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 5)
    }

    func testTheProcessExecutorEndsAHungLauncherAtItsDeadline() {
        let executor = EditorLauncherProcessExecutor()
        let startedAt = Date()
        let succeeded = executor.run(
            URL(fileURLWithPath: "/bin/sleep"), ["10"],
            deadline: .now() + .milliseconds(200))

        XCTAssertFalse(succeeded)
        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 5)
    }

    func testTheProcessExecutorReportsACleanExit() {
        XCTAssertTrue(
            EditorLauncherProcessExecutor().run(
                URL(fileURLWithPath: "/usr/bin/true"), [], deadline: .now() + 5))
        XCTAssertFalse(
            EditorLauncherProcessExecutor().run(
                URL(fileURLWithPath: "/usr/bin/false"), [], deadline: .now() + 5))
    }

    func testAFailingCommandIsReported() async {
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            runner: { _, _ in false },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            directoryExists: anyFolder)

        guard
            case .failure(let failure) =
                await result(channel, target: target())
        else {
            return XCTFail("a non-zero exit must not read as success")
        }
        XCTAssertEqual(failure, .commandFailed("reuse-window"))
    }

    /// A PATH lookup could find a different editor's launcher, and on the
    /// reference machine `code` is not in PATH at all.
    /// Runs against a fake bundle so it never depends on an editor being
    /// open: a skip that comes and goes with VS Code moved the docs gate's
    /// skip count from one run to the next.
    func testLauncherIsResolvedInsideTheAppBundle() throws {
        let bundle = try fakeEditorBundle(launcher: "code", permissions: 0o755)
        defer { try? FileManager.default.removeItem(at: bundle) }

        let url = try XCTUnwrap(
            EditorCLIChannel.bundleLauncher(
                bundleID: "com.microsoft.VSCode", bundleURL: bundle))

        XCTAssertEqual(
            url.path, bundle.appendingPathComponent("Contents/Resources/app/bin/code").path)
    }

    func testANonExecutableLauncherIsNotResolved() throws {
        let bundle = try fakeEditorBundle(launcher: "code", permissions: 0o644)
        defer { try? FileManager.default.removeItem(at: bundle) }

        XCTAssertNil(
            EditorCLIChannel.bundleLauncher(
                bundleID: "com.microsoft.VSCode", bundleURL: bundle))
    }

    func testABundleWithoutALauncherNameIsNotResolved() throws {
        let bundle = try fakeEditorBundle(launcher: "code", permissions: 0o755)
        defer { try? FileManager.default.removeItem(at: bundle) }

        XCTAssertNil(
            EditorCLIChannel.bundleLauncher(bundleID: "com.example.editor", bundleURL: bundle))
    }

    private func fakeEditorBundle(launcher: String, permissions: Int) throws -> URL {
        let bundle = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-editor-\(UUID().uuidString).app")
        let bin = bundle.appendingPathComponent("Contents/Resources/app/bin")
        let file = bin.appendingPathComponent(launcher)
        do {
            try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: file)
            try FileManager.default.setAttributes(
                [.posixPermissions: permissions], ofItemAtPath: file.path)
        } catch {
            // The caller's `defer` is not registered yet when setup throws.
            try? FileManager.default.removeItem(at: bundle)
            throw error
        }
        return bundle
    }

    // MARK: Launchable paths (audit lead 3)

    /// The workspace root arrives in a hook payload or an OTLP record, so any
    /// local process can choose it. A value that is not an absolute path to a
    /// folder must never reach the launcher: `--foo` would be read as one of
    /// its options.
    private static let unlaunchableRoots = [
        "-rf", "--foo", "--install-extension=x", "relative/x", "/", "/repo/..",
    ]

    func testAnUnlaunchableRootStartsNoProcess() async {
        for root in Self.unlaunchableRoots {
            let invocations = Invocations()
            let channel = EditorCLIChannel(
                launcher: { _ in self.launcher },
                runner: { executable, arguments in
                    invocations.record(executable, arguments)
                    return true
                },
                openFolders: folderIsOpen,
                isHostRunning: hostRuns,
                directoryExists: anyFolder)

            let outcome = await result(channel, target: target(workspaceRoot: root))

            XCTAssertEqual(invocations.count, 0, "the launcher ran for \(root)")
            guard case .failure(let failure) = outcome else {
                XCTFail("\(root) must not read as success")
                continue
            }
            XCTAssertEqual(failure, .unavailable, root)
        }
    }

    func testAMissingFolderStartsNoProcess() async {
        let invocations = Invocations()
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            runner: { executable, arguments in
                invocations.record(executable, arguments)
                return true
            },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            directoryExists: { _ in false })

        let outcome = await result(channel, target: target())

        XCTAssertEqual(invocations.count, 0)
        guard case .failure(let failure) = outcome else {
            return XCTFail("a folder that does not exist must not read as success")
        }
        XCTAssertEqual(failure, .unavailable)
    }

    func testADottedRootReachesTheLauncherStandardized() async {
        let invocations = Invocations()
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            runner: { executable, arguments in
                invocations.record(executable, arguments)
                return true
            },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns,
            directoryExists: anyFolder)

        _ = await result(channel, target: target(workspaceRoot: "/repo/alpha/./sub/../"))

        XCTAssertEqual(invocations.first?.1, ["--reuse-window", "/repo/alpha"])
    }

    /// Pin: a real folder passes the default existence check unchanged.
    func testARealFolderPassesTheDefaultCheck() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-editor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let invocations = Invocations()
        let channel = EditorCLIChannel(
            launcher: { _ in self.launcher },
            runner: { executable, arguments in
                invocations.record(executable, arguments)
                return true
            },
            openFolders: folderIsOpen,
            isHostRunning: hostRuns)

        _ = await result(channel, target: target(workspaceRoot: folder.path))

        XCTAssertEqual(invocations.first?.1, ["--reuse-window", folder.path])
    }

    func testOpeningANewWindowRunsNothingForAnUnlaunchableRoot() async {
        let launcher = self.launcher
        for root in Self.unlaunchableRoots {
            let invocations = Invocations()
            let opened = await EditorCLIChannel.openInNewWindow(
                bundleID: "com.microsoft.VSCode", workspaceRoot: root,
                directoryExists: anyFolder,
                launcher: { _ in launcher },
                runner: { executable, arguments in
                    invocations.record(executable, arguments)
                    return true
                })
            XCTAssertFalse(opened, root)
            XCTAssertEqual(invocations.count, 0, "the launcher ran for \(root)")
        }
        let invocations = Invocations()
        let opened = await EditorCLIChannel.openInNewWindow(
            bundleID: "com.microsoft.VSCode", workspaceRoot: "/repo/alpha",
            directoryExists: { _ in false },
            launcher: { _ in launcher },
            runner: { executable, arguments in
                invocations.record(executable, arguments)
                return true
            })
        XCTAssertFalse(opened, "a folder that does not exist opens nothing")
        XCTAssertEqual(invocations.count, 0)
    }

    /// The path is checked before the editor's bundle is even looked up.
    func testOpeningANewWindowChecksThePathBeforeTheBundleLookup() async {
        let lookups = ActivationLog()
        let launcher = self.launcher
        _ = await EditorCLIChannel.openInNewWindow(
            bundleID: "com.microsoft.VSCode", workspaceRoot: "--foo",
            directoryExists: anyFolder,
            launcher: { bundleID in
                lookups.record(bundleID)
                return launcher
            },
            runner: { _, _ in true })
        XCTAssertEqual(lookups.count, 0)
    }

    func testOpeningANewWindowPassesTheStandardizedPath() async {
        let invocations = Invocations()
        let launcher = self.launcher
        let opened = await EditorCLIChannel.openInNewWindow(
            bundleID: "com.microsoft.VSCode", workspaceRoot: "/repo/alpha/",
            directoryExists: anyFolder,
            launcher: { _ in launcher },
            runner: { executable, arguments in
                invocations.record(executable, arguments)
                return true
            })
        XCTAssertTrue(opened)
        XCTAssertEqual(invocations.first?.1, ["--new-window", "/repo/alpha"])
    }

    func testEveryCatalogEditorHasALauncherName() {
        for profile in HostCatalog.profiles
        where profile.family == .vsCodeFamily && profile.id != "zed" {
            for bundleID in profile.bundleIDs {
                XCTAssertNotNil(
                    EditorCLIChannel.launcherNames[bundleID],
                    "no launcher name for \(bundleID)")
            }
        }
        XCTAssertEqual(EditorCLIChannel.launcherNames["com.exafunction.windsurf"], "windsurf")
        XCTAssertNil(
            EditorCLIChannel.launcherNames["dev.zed.Zed"],
            "Zed is GPUI rather than Electron and has no --reuse-window bundle launcher")
    }
}
