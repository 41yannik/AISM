import AppKit
import Foundation
import AdapterCore
import DomainCore

/// Runs the editor launcher once, bounded by a deadline, and can be ended from
/// another thread while it runs. Mirrors `AppleScriptExecuting`: a superseded
/// or timed-out jump must not leave a launcher behind that focuses the editor
/// after the controller has moved on.
public protocol EditorLauncherExecuting: AnyObject, Sendable {
    /// True only when the launcher exited with status 0 before the deadline
    /// and was not cancelled.
    func run(_ executable: URL, _ arguments: [String], deadline: DispatchTime) -> Bool
    func cancel()
}

public final class EditorLauncherProcessExecutor: EditorLauncherExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    public init() {}

    public func run(_ executable: URL, _ arguments: [String], deadline: DispatchTime) -> Bool {
        guard DispatchTime.now() < deadline else { return false }
        // nosemgrep: aism-process-construction -- discovered editor launcher, argv array, stdio to null device, cancellable with deadline
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // The launcher is a shell script that must not inherit our pipes.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        lock.lock()
        if cancelled { lock.unlock(); return false }
        self.process = process
        lock.unlock()
        do {
            try process.run()
        } catch {
            clear(process)
            return false
        }
        if finished.wait(timeout: deadline) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + .milliseconds(50))
            clear(process)
            return false
        }
        let succeeded = process.terminationStatus == 0
        clear(process)
        return succeeded && !isCancelled
    }

    public func cancel() {
        lock.lock()
        cancelled = true
        let current = process
        lock.unlock()
        current?.terminate()
    }

    private var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return cancelled
    }

    private func clear(_ completed: Process) {
        lock.lock(); defer { lock.unlock() }
        if process === completed { process = nil }
    }
}

/// Adapts an injected synchronous runner. It cannot interrupt the runner, but
/// the channel still refuses to activate the host once it was cancelled.
private final class ClosureLauncherExecutor: EditorLauncherExecuting, @unchecked Sendable {
    private let runner: @Sendable (URL, [String]) -> Bool

    init(_ runner: @escaping @Sendable (URL, [String]) -> Bool) {
        self.runner = runner
    }

    func run(_ executable: URL, _ arguments: [String], deadline: DispatchTime) -> Bool {
        runner(executable, arguments)
    }

    func cancel() {}
}

/// Brings a VS Code family window forward through the editor's own launcher.
///
/// This exists because Accessibility does NOT work for this host family. The
/// live harness measured `kAXRaiseAction` failing 0/4 on VS Code 1.130, with
/// `raiseFailed` as the cause, i.e. the raise never even got as far as being
/// verifiable. `--reuse-window` was measured switching the window's z-order
/// reliably in the same setting, and it needs no permission whatsoever.
///
/// The launcher is resolved from INSIDE the app bundle, never from `PATH`:
/// on the reference machine `code` is not in `PATH` at all, and a `PATH` lookup
/// could silently find a different editor's launcher.
public struct EditorCLIChannel: NavigationChannel {
    public let id = NavigationChannelID.editorCLI
    /// A folder addresses a window, not a tab. The editor decides which file
    /// inside it is shown.
    public let precision = NavigationPrecision.window
    public let permission = NavigationPermission.none
    /// The editor resolves the folder itself, so there is no window this can
    /// land on other than the one holding that exact path.
    public let addressesWindowExactly = true

    /// Launcher names per bundle identifier, all under
    /// `Contents/Resources/app/bin/`.
    static let launcherNames: [String: String] = [
        "com.microsoft.VSCode": "code",
        "com.google.antigravity-ide": "antigravity-ide",
        "com.google.antigravity": "antigravity",
        "com.todesktop.230313mzl4w4u92": "cursor",
        "com.exafunction.windsurf": "windsurf",
    ]

    /// Upper bound for one `--reuse-window` launcher run. The controller's
    /// verification budget is 1.2 s and it cancels the actuation when that
    /// ends; this deadline only guarantees that a hung launcher can never
    /// hold its task, or focus the editor, indefinitely.
    static let launcherDeadline = DispatchTimeInterval.seconds(2)

    private let executorFactory: @Sendable () -> any EditorLauncherExecuting
    private let launcher: @Sendable (String) -> URL?
    private let isHostRunning: @Sendable (String) -> Bool
    private let activateHost: @Sendable (String) -> Bool
    private let directoryExists: @Sendable (String) -> Bool

    public init(
        // Wrapped rather than passed by reference: a bare static-method value
        // is not Sendable, and the conversion warning is a real hint that the
        // closure could capture isolation it should not.
        launcher: @escaping @Sendable (String) -> URL? = {
            EditorCLIChannel.bundleLauncher(bundleID: $0)
        },
        // A synchronous test double. When given, it replaces the process
        // executor; it cannot be interrupted, but cancellation still stops
        // the host activation that would follow it.
        runner: (@Sendable (URL, [String]) -> Bool)? = nil,
        executorFactory: @escaping @Sendable () -> any EditorLauncherExecuting = {
            EditorLauncherProcessExecutor()
        },
        openFolders: @escaping @Sendable (String) -> Set<String> = {
            EditorCLIChannel.openFolders(bundleID: $0)
        },
        // Injectable like the rest. Without it the channel could only be
        // exercised on a machine that happens to have the editor open, which
        // made its tests pass locally and fail on a clean runner: the guard
        // below returned `appGone` before any of the behaviour under test ran.
        isHostRunning: @escaping @Sendable (String) -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        },
        // `--reuse-window` focuses a window inside the editor process but does
        // not always steal frontmost from another app (measured: Safari stays
        // front → wrongAppInFront). Activate after a successful command so the
        // verifier sees the host without needing the AX fallback.
        activateHost: @escaping @Sendable (String) -> Bool = {
            bundleID in
            NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                .first?.activate(options: []) == true
        },
        // Injectable so a fixture root like `/repo/alpha` needs no real folder.
        directoryExists: @escaping @Sendable (String) -> Bool = {
            EditorCLIChannel.isDirectory($0)
        }
    ) {
        self.launcher = launcher
        if let runner {
            self.executorFactory = { ClosureLauncherExecutor(runner) }
        } else {
            self.executorFactory = executorFactory
        }
        // Kept as an initializer parameter for source compatibility with
        // integrations compiled against the first channel version. It is not a
        // safety proof: two different worktrees may share the same basename.
        _ = openFolders
        self.isHostRunning = isHostRunning
        self.activateHost = activateHost
        self.directoryExists = directoryExists
    }

    public func canHandle(_ target: NavigationTarget) -> Bool {
        guard target.family == .vsCodeFamily else { return false }
        // Without a workspace path there is nothing to address. The editor has
        // no notion of "the window with token X". A root `start` would refuse
        // (relative, `/`, gone) is declined here, so a deleted worktree folder
        // is not recorded as an unavailable channel.
        guard let root = target.workspaceRoot,
            Self.launchablePath(root, directoryExists: directoryExists) != nil,
            target.exactExistingWindow
        else { return false }
        return launcher(target.fingerprint.hostBundleID) != nil
    }

    public func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        guard let workspaceRoot = target.workspaceRoot,
            let root = Self.launchablePath(workspaceRoot, directoryExists: directoryExists),
            let executable = launcher(target.fingerprint.hostBundleID)
        else {
            return .failure(.unavailable)
        }
        guard isHostRunning(target.fingerprint.hostBundleID) else {
            return .failure(.appGone)
        }
        // `--reuse-window` on a folder that is already open focuses THAT window
        // instead of opening a new one. That is the whole mechanism, and it is
        // only half the behaviour: measured on VS Code 1.130, the same flag
        // against a folder that is open NOWHERE does what its name says and
        // REPLACES the last active window's workspace. A window titled "offen"
        // became "nichtoffen" without any warning, taking the user's editor
        // context with it.
        //
        // A title/basename is not evidence that THIS root is open: two
        // worktrees commonly end in the same folder name. Correlation must
        // already have bound the exact existing target before reuse is legal.
        guard target.exactExistingWindow else {
            return .failure(.targetNotOpen)
        }
        let activateHost = activateHost
        let bundleID = target.fingerprint.hostBundleID
        let executor = executorFactory()
        let deadline = DispatchTime.now() + Self.launcherDeadline
        let task: Task<Result<NavigationEvidence, NavigationChannelFailure>, Never> =
            Task.detached {
                await withTaskCancellationHandler(
                    operation: {
                        guard !Task.isCancelled else { return .failure(.timedOut) }
                        let succeeded = executor.run(
                            executable, ["--reuse-window", root], deadline: deadline)
                        // A cancelled jump was superseded or already given up by
                        // the controller. Activating now would steal focus late,
                        // the bug that was fixed for the AppleScript channel.
                        guard !Task.isCancelled else { return .failure(.timedOut) }
                        guard succeeded else {
                            return DispatchTime.now() >= deadline
                                ? .failure(.timedOut)
                                : .failure(.commandFailed("reuse-window"))
                        }
                        // Window focus inside the editor is not the same as app
                        // frontmost. Activate after the CLI so verification does
                        // not fail with wrongAppInFront when the user clicked
                        // from another app.
                        let activated = activateHost(bundleID)
                        return .success(
                            NavigationEvidence(
                                exactlyAddressed: true,
                                commandAccepted: true,
                                appActivated: activated))
                    },
                    onCancel: {
                        executor.cancel()
                    })
            }
        // Verification starts now while the launcher runs. The initial
        // evidence deliberately does not claim that the process has succeeded.
        return .success(
            NavigationActuation(
                completion: task, cancellation: { executor.cancel() }))
    }

    // MARK: Defaults

    public static func bundleLauncher(bundleID: String) -> URL? {
        guard
            let app =
                NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID).first,
            let bundleURL = app.bundleURL
        else { return nil }
        return bundleLauncher(bundleID: bundleID, bundleURL: bundleURL)
    }

    /// The launcher inside a given bundle, separate from the running-app
    /// lookup so the path rule is testable without an open editor.
    static func bundleLauncher(bundleID: String, bundleURL: URL) -> URL? {
        guard let name = launcherNames[bundleID] else { return nil }
        let url = bundleURL.appendingPathComponent("Contents/Resources/app/bin/\(name)")
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// The folder names this host currently shows, read from the window server
    /// so it needs no Accessibility and stays correct while the app is in the
    /// background. Titles are inspected transiently and never leave this call:
    /// only the trailing "… — folder" segment is compared, nothing is stored.
    public static func openFolders(bundleID: String) -> Set<String> {
        let pids = Set(
            NSRunningApplication
                .runningApplications(withBundleIdentifier: bundleID)
                .map(\.processIdentifier))
        guard !pids.isEmpty else { return [] }
        let options: CGWindowListOption = [.optionAll, .excludeDesktopElements]
        guard
            let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
                as? [[String: Any]]
        else { return [] }

        var folders: Set<String> = []
        for window in list {
            guard let pid = (window[kCGWindowOwnerPID as String] as? Int).map(pid_t.init),
                pids.contains(pid),
                (window[kCGWindowLayer as String] as? Int) == 0,
                let title = window[kCGWindowName as String] as? String,
                let name = HostAdapters.electronProjectName(from: title)
            else { continue }
            folders.insert(name)
        }
        return folders
    }

    public static func run(_ executable: URL, _ arguments: [String]) -> Bool {
        // nosemgrep: aism-process-construction -- discovered editor launcher, argv array, stdio to null device
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        // The launcher is a shell script that must not inherit our pipes.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Explicit second-step action for a destination that is not open. It is
    /// intentionally separate from `start`: a signal click must never create
    /// or replace a workspace on its own.
    public static func openInNewWindow(
        bundleID: String,
        workspaceRoot: String,
        directoryExists: @escaping @Sendable (String) -> Bool = {
            EditorCLIChannel.isDirectory($0)
        },
        launcher: @escaping @Sendable (String) -> URL? = {
            EditorCLIChannel.bundleLauncher(bundleID: $0)
        },
        runner: @escaping @Sendable (URL, [String]) -> Bool = {
            EditorCLIChannel.run($0, $1)
        }
    ) async -> Bool {
        guard let path = launchablePath(workspaceRoot, directoryExists: directoryExists),
            let executable = launcher(bundleID)
        else {
            return false
        }
        return await Task.detached {
            runner(executable, ["--new-window", path])
        }.value
    }

    /// The only form of a workspace root a launcher may receive. The root
    /// arrives in a hook payload or an OTLP record, which any local process can
    /// write, so it must be absolute as given (a relative value would resolve
    /// against AISM's own directory), standardized, not `/`, and an existing
    /// folder. A standardized absolute path starts with `/`, so no value can
    /// reach the launcher as one of its options. No `--` separator is passed:
    /// how each editor's launcher treats it is unverified.
    static func launchablePath(
        _ root: String, directoryExists: (String) -> Bool
    ) -> String? {
        guard root.hasPrefix("/") else { return nil }
        let path = URL(fileURLWithPath: root).standardizedFileURL.path
        guard path.hasPrefix("/"), path != "/", directoryExists(path) else { return nil }
        return path
    }

    /// Whether `path` names an existing directory, symlinks followed.
    public static func isDirectory(_ path: String) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
