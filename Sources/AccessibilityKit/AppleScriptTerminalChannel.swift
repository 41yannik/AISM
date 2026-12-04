import AppKit
import Foundation
import AdapterCore
import DomainCore

/// Whether this process may drive one specific application through AppleEvents.
///
/// Checked without prompting, so the status can be shown any time. The system
/// dialog is only ever triggered by an explicit user action, mirroring the
/// Accessibility rule in the MVP plan §10.6.
public enum AutomationTrust {
    public enum Status: Equatable, Sendable {
        case granted
        case denied
        /// Not decided yet: asking would show the system dialog.
        case undetermined
    }

    public static func status(bundleID: String) -> Status {
        var target = AEAddressDesc()
        guard let identifier = bundleID.data(using: .utf8) else { return .denied }
        let created = identifier.withUnsafeBytes { buffer -> OSErr in
            AECreateDesc(
                AEKeyword(typeApplicationBundleID),
                buffer.baseAddress,
                buffer.count,
                &target)
        }
        guard created == noErr else { return .denied }
        defer { AEDisposeDesc(&target) }
        // askUserIfNeeded: false — a status check must never surprise the user
        // with a permission dialog.
        switch AEDeterminePermissionToAutomateTarget(
            &target, AEEventClass(typeWildCard), AEEventID(typeWildCard), false)
        {
        case noErr: return .granted
        case OSStatus(errAEEventNotPermitted): return .denied
        case OSStatus(procNotFound): return .denied
        default: return .undetermined
        }
    }

    /// Triggers the system dialog. Only ever called straight out of a click.
    @discardableResult
    public static func request(bundleID: String) -> Status {
        var target = AEAddressDesc()
        guard let identifier = bundleID.data(using: .utf8) else { return .denied }
        let created = identifier.withUnsafeBytes { buffer -> OSErr in
            AECreateDesc(
                AEKeyword(typeApplicationBundleID),
                buffer.baseAddress,
                buffer.count,
                &target)
        }
        guard created == noErr else { return .denied }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(
            &target, AEEventClass(typeWildCard), AEEventID(typeWildCard), true) == noErr
            ? .granted : .denied
    }
}

/// The only TAB-precise jump available on this machine.
///
/// Terminal's scripting dictionary exposes `tty` as a read-only property of a
/// tab, which is exactly the identifier the relay already records for every
/// session. That turns what would be a heuristic over window titles into an
/// exact lookup: find the tab whose tty matches, select it, raise its window.
///
/// Measured against three real windows: three of three jumps landed on the
/// requested tty, and an unknown tty reported "not found" instead of guessing.
/// Runs one `osascript` process at a time and can terminate it from a
/// competing navigation attempt. The deadline is monotonic and shared by the
/// action and its read-only verification, so a late script cannot focus a tab
/// after the controller has moved on.
private final class CancelMark: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func mark() {
        lock.lock()
        value = true
        lock.unlock()
    }
    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public protocol AppleScriptExecuting: AnyObject, Sendable {
    func run(_ script: String, deadline: DispatchTime) -> String?
    func cancel()
}

public final class AppleScriptProcessExecutor: AppleScriptExecuting, @unchecked Sendable {
    private let lock = NSLock()
    private var process: Process?
    private var cancelled = false

    public init() {}

    public func run(_ script: String, deadline: DispatchTime) -> String? {
        guard DispatchTime.now() < deadline else { return nil }
        // nosemgrep: aism-process-construction -- fixed /usr/bin/osascript with an argv array, stderr to null device, stdout is the script's short fixed answer, run and terminated under the caller's deadline
        let process = Process()
        // nosemgrep: aism-process-runs-shell-or-interpreter -- the only value interpolated into the AppleScript (script(tty:), verificationScript(tty:)) is a tty that isPlausibleTTY already accepted: `/dev/ttys` plus 1-6 ASCII digits, checked bytewise
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        lock.lock()
        if cancelled { lock.unlock(); return nil }
        self.process = process
        lock.unlock()
        do {
            try process.run()
        } catch {
            clear(process)
            return nil
        }
        if DispatchTime.now() >= deadline || finished.wait(timeout: deadline) == .timedOut {
            process.terminate()
            _ = finished.wait(timeout: .now() + .milliseconds(50))
            clear(process)
            return nil
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        let succeeded = process.terminationStatus == 0
        clear(process)
        guard succeeded, !isCancelled else { return nil }
        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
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

public struct AppleScriptTerminalChannel: NavigationChannel {
    public let id = NavigationChannelID.appleScriptTerminal
    /// The reason this channel exists. No other path here reaches a tab.
    public let precision = NavigationPrecision.tab
    public let permission = NavigationPermission.automation(
        bundleID: HostCatalog.appleTerminal.bundleIDs[0])
    /// The tty is the session's own controlling terminal, matched by Terminal
    /// itself. No other tab can carry it.
    public let addressesWindowExactly = true

    private let trust: @Sendable (String) -> AutomationTrust.Status
    private let executorFactory: @Sendable () -> any AppleScriptExecuting
    private let isRunning: @Sendable (String) -> Bool

    public init(
        trust: @escaping @Sendable (String) -> AutomationTrust.Status = {
            AutomationTrust.status(bundleID: $0)
        },
        executorFactory: @escaping @Sendable () -> any AppleScriptExecuting = {
            AppleScriptProcessExecutor()
        },
        isRunning: @escaping @Sendable (String) -> Bool = {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
    ) {
        self.trust = trust
        self.executorFactory = executorFactory
        self.isRunning = isRunning
    }

    /// There is deliberately NO onboarding step for this grant.
    ///
    /// The rule is "prompt only after an explicit user action" (MVP plan
    /// §10.6). A click on a Terminal session IS that action, and it is the
    /// moment the permission is actually needed, for the one app it is needed
    /// for. Asking during setup would ask earlier, more vaguely, and for users
    /// who never run an agent in Terminal at all. The first Terminal jump
    /// triggers the system dialog by itself. A denial is surfaced as a
    /// structured channel failure so the UI can offer the matching Automation
    /// settings instead of silently dropping the only exact tab selector.
    public func canHandle(_ target: NavigationTarget) -> Bool {
        guard target.family == .appleTerminal else { return false }
        // Without a tty there is nothing to match on, and matching on a title
        // is exactly what this channel exists to avoid.
        guard let tty = target.tty, Self.isPlausibleTTY(tty) else { return false }
        guard target.sessionIsLive else { return false }
        // Keep a denied channel in the plan: `start` reports the precise
        // failure and the controller can still continue with free fallbacks.
        return true
    }

    public func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        // `start` is public and therefore must uphold the same safety
        // preconditions as `canHandle`: callers are not required to go
        // through a planner before starting an actuation.
        guard target.family == .appleTerminal,
            target.sessionIsLive,
            let tty = target.tty,
            Self.isPlausibleTTY(tty)
        else {
            return .failure(.unavailable)
        }
        let bundleID = HostCatalog.appleTerminal.bundleIDs[0]
        guard trust(bundleID) != .denied else { return .failure(.permissionDenied) }
        guard isRunning(bundleID) else {
            return .failure(.appGone)
        }
        let executor = executorFactory()
        let deadline = DispatchTime.now() + .milliseconds(900)
        // Set before the executor is released. `Task.isCancelled` can still
        // be false for the moment between unblocking the script and
        // cancelling the task, and that moment used to read as a generic
        // script failure.
        let cancelled = CancelMark()
        let markCancelled: @Sendable () -> Void = {
            cancelled.mark()
            executor.cancel()
        }
        let task: Task<Result<NavigationEvidence, NavigationChannelFailure>, Never> = Task.detached {
            await withTaskCancellationHandler(
                operation: {
                    let output = executor.run(Self.script(tty: tty), deadline: deadline)
                    let wasCancelled = Task.isCancelled || cancelled.isSet
                    if let failure = Self.actuationFailure(
                        output: output, cancelled: wasCancelled,
                        pastDeadline: DispatchTime.now() >= deadline)
                    {
                        return .failure(failure)
                    }
                    let verified =
                        executor.run(Self.verificationScript(tty: tty), deadline: deadline)
                        == "verified" && !Task.isCancelled
                    return .success(
                        NavigationEvidence(
                            exactlyAddressed: true,
                            commandAccepted: true,
                            appActivated: true,
                            windowVerified: verified,
                            tabSelectedUnverified: !verified))
                },
                onCancel: {
                    markCancelled()
                })
        }
        return .success(NavigationActuation(completion: task, cancellation: markCancelled))
    }

    /// Why the selecting script did not answer "ok", or nil when it did.
    ///
    /// These used to collapse into one `commandFailed`, shown as "Aktivierung
    /// abgelehnt", which sent the user to permission settings for a tab that
    /// was simply gone or a Terminal that did not answer in time.
    static func actuationFailure(
        output: String?, cancelled: Bool, pastDeadline: Bool
    ) -> NavigationChannelFailure? {
        if cancelled { return .cancelled }
        switch output {
        case "ok": return nil
        // The script's own answer: no tab carries this TTY any more.
        case "not-found": return .targetNotOpen
        case nil where pastDeadline: return .timedOut
        default: return .commandFailed("applescript")
        }
    }

    /// `/dev/ttys` plus 1 to 6 ASCII digits, the shape Terminal reports.
    /// Anything else is refused rather than interpolated: this value ends up
    /// inside a script. Checked on UTF-8 bytes, never on Characters: a Unicode
    /// Prepend scalar glues a following `"` into one letter Character.
    static func isPlausibleTTY(_ value: String) -> Bool {
        let prefix = "/dev/ttys".utf8
        let bytes = value.utf8
        guard bytes.starts(with: prefix) else { return false }
        let digits = bytes.dropFirst(prefix.count)
        return (1...6).contains(digits.count)
            && digits.allSatisfy { $0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9") }
    }

    /// Returns "ok" only when a tab with this tty existed. "not-found" is a
    /// real answer, not an error to be smoothed over: it means the session's
    /// terminal is gone.
    static func script(tty: String) -> String {
        """
        tell application "Terminal"
          repeat with w in windows
            repeat with t in tabs of w
              if tty of t is "\(tty)" then
                set selected of t to true
                set index of w to 1
                activate
                return "ok"
              end if
            end repeat
          end repeat
          return "not-found"
        end tell
        """
    }

    /// Read-only confirmation that Terminal is frontmost and its frontmost
    /// window selected exactly the requested structured TTY. Titles, window
    /// names, and workspace text deliberately never participate.
    static func verificationScript(tty: String) -> String {
        """
        tell application "Terminal"
          if not frontmost then return "unverified"
          repeat with w in windows
            if frontmost of w then
              try
                if tty of selected tab of w is "\(tty)" then return "verified"
              end try
            end if
          end repeat
          return "unverified"
        end tell
        """
    }

}
