import Darwin
import Foundation

/// Runs a provider's own login command without a visible window.
///
/// Until 2026-10-01 AISM wrote a `.command` script and opened it in
/// Terminal, which stayed open after the browser sign-in finished. The CLI
/// still does the sign-in itself (it opens the provider's web page and stores
/// its own credential, ADR-021 §1); AISM only starts it and waits. A
/// pseudo-terminal stands in for Terminal, because some CLIs refuse to run or
/// open the browser without one. Output is drained and discarded: it can
/// contain an account name or e-mail address and is never evidence.
///
/// The child is spawned via `posix_spawn` in its own process group
/// (`POSIX_SPAWN_SETPGROUP`) so cancel and timeout terminate the entire
/// subprocess tree via `killpg`, never leaving orphaned helper processes
/// holding the pseudo-terminal open (D-07).
public enum CLILoginRunner {
    public enum Outcome: Equatable, Sendable {
        case exited(Int32)
        /// Did not finish within the timeout and was terminated.
        case timedOut
        case cancelled
        case launchFailed
    }

    /// A started login that can be cancelled.
    public final class Handle: @unchecked Sendable {
        private let lock = NSLock()
        private var reaped = false
        private var cancelled = false
        private var onCancel: (() -> Void)?

        public init() {}

        public func cancel() {
            lock.lock()
            cancelled = true
            let callback = reaped ? nil : onCancel
            lock.unlock()
            callback?()
        }

        fileprivate func canStart() -> Bool {
            lock.lock(); defer { lock.unlock() }
            return !cancelled
        }

        fileprivate func attach(onCancel: @escaping () -> Void) -> Bool {
            lock.lock(); defer { lock.unlock() }
            guard !cancelled else { return false }
            self.onCancel = onCancel
            return true
        }

        fileprivate func markReaped() {
            lock.lock(); defer { lock.unlock() }
            reaped = true
            onCancel = nil
        }

        fileprivate var isCancelled: Bool {
            lock.lock(); defer { lock.unlock() }
            return cancelled
        }
    }

    /// How long a child gets to leave after SIGTERM before it is killed.
    public static let terminationGrace: TimeInterval = 2

    /// `stdinPayload`: bytes the command reads from a pipe on its standard
    /// input instead of the pseudo-terminal, closed right after they are
    /// written (`codex login --with-api-key`, ADR-021 A1: the key goes on
    /// stdin, never into arguments, environment or logs). Output still goes
    /// to the pseudo-terminal and is discarded.
    public static func run(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval = 600,
        terminationGrace: TimeInterval = CLILoginRunner.terminationGrace,
        handle: Handle = Handle(),
        stdinPayload: Data? = nil
    ) async -> Outcome {
        guard handle.canStart() else { return .cancelled }

        var primary: Int32 = -1
        var secondary: Int32 = -1
        guard openpty(&primary, &secondary, nil, nil, nil) == 0 else { return .launchFailed }
        let primaryHandle = FileHandle(fileDescriptor: primary, closeOnDealloc: true)
        let secondaryHandle = FileHandle(fileDescriptor: secondary, closeOnDealloc: true)

        let stdinPipe = stdinPayload.map { _ in Pipe() }
        if let stdinPipe {
            // Writing to a child that already left must fail, not raise SIGPIPE.
            _ = fcntl(stdinPipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        }
        let childStdinFD = stdinPipe?.fileHandleForReading.fileDescriptor ?? secondary

        var env = environment
        env["TERM"] = env["TERM"] ?? "xterm-256color"

        guard
            let pid = spawnInOwnProcessGroup(
                executablePath: executablePath,
                arguments: arguments,
                environment: env,
                workingDirectory: workingDirectory,
                stdinFD: childStdinFD,
                stdoutFD: secondary,
                stderrFD: secondary)
        else {
            try? stdinPipe?.fileHandleForReading.close()
            try? stdinPipe?.fileHandleForWriting.close()
            try? secondaryHandle.close()
            try? primaryHandle.close()
            return .launchFailed
        }

        // The child holds its own copies; ours would keep the pty or pipe open.
        try? secondaryHandle.close()
        try? stdinPipe?.fileHandleForReading.close()

        // Drain until the child side closes; a full pty buffer would stall
        // the CLI mid-login.
        let drained = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            while let chunk = try? primaryHandle.read(upToCount: 4_096), !chunk.isEmpty {}
            drained.signal()
        }

        let runState = RunState()

        // If cancel() raced with spawn, record cancellation so the supervisor
        // immediately terminates the process group using the same grace path.
        if !handle.attach(onCancel: { runState.requestCancel() }) {
            runState.requestCancel()
        }

        if let stdinPipe, let stdinPayload {
            // Off the caller's executor: a child that never reads would
            // block the write until the timeout ends it.
            DispatchQueue.global(qos: .utility).async {
                try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinPayload)
                try? stdinPipe.fileHandleForWriting.close()
            }
        }

        let outcome: Outcome = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                var rawStatus: Int32 = 0
                var waitResult: pid_t = -1
                while true {
                    waitResult = waitpid(pid, &rawStatus, 0)
                    if waitResult >= 0 || errno != EINTR { break }
                }
                handle.markReaped()
                if waitResult >= 0 {
                    runState.markReaped(exitCode: exitCode(from: rawStatus))
                } else {
                    runState.markWaitFailed()
                }
            }

            DispatchQueue.global(qos: .utility).async {
                let deadline = Date().addingTimeInterval(max(0, timeout))
                let trigger = runState.waitForExitOrTrigger(until: deadline)
                switch trigger {
                case .exited(let code):
                    continuation.resume(returning: handle.isCancelled ? .cancelled : .exited(code))
                case .waitFailed:
                    continuation.resume(returning: handle.isCancelled ? .cancelled : .launchFailed)
                case .cancelled:
                    terminateProcessGroup(pid, grace: terminationGrace, state: runState)
                    continuation.resume(returning: .cancelled)
                case .timedOut:
                    terminateProcessGroup(pid, grace: terminationGrace, state: runState)
                    continuation.resume(returning: .timedOut)
                }
            }
        }

        // The reader ends once the child side is gone; close after it, off
        // the caller's executor.
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            DispatchQueue.global(qos: .utility).async {
                _ = drained.wait(timeout: .now() + 1)
                try? primaryHandle.close()
                continuation.resume()
            }
        }
        return outcome
    }

    /// Terminates the entire process group with SIGTERM, then escalates to
    /// SIGKILL if either the group leader or any descendant in the group
    /// survives past `grace` (D-07). Guarding `ESRCH` ensures we never signal
    /// a process group once all members have exited.
    private static func terminateProcessGroup(
        _ pgid: pid_t,
        grace: TimeInterval,
        state: RunState
    ) {
        guard pgid > 1 else { return }
        let graceDeadline = Date().addingTimeInterval(max(0, grace))
        if killpg(pgid, SIGTERM) != 0 && errno == ESRCH {
            _ = state.waitForReap(until: Date().addingTimeInterval(2))
            return
        }

        // Wait for the group leader to be reaped within the grace window.
        let leaderReaped = state.waitForReap(until: graceDeadline)
        if !leaderReaped {
            _ = killpg(pgid, SIGKILL)
            _ = state.waitForReap(until: Date().addingTimeInterval(2))
            return
        }

        // The group leader exited on SIGTERM, but a descendant in the same
        // process group may still ignore SIGTERM and hold the pty open. While
        // any member remains in `pgid`, the kernel does not reuse `pgid`.
        while processGroupHasMembers(pgid) {
            let remaining = graceDeadline.timeIntervalSinceNow
            if remaining <= 0 {
                _ = killpg(pgid, SIGKILL)
                break
            }
            Thread.sleep(forTimeInterval: min(0.02, remaining))
        }
    }

    private static func processGroupHasMembers(_ pgid: pid_t) -> Bool {
        if killpg(pgid, 0) == 0 {
            return true
        }
        return errno == EPERM
    }

    private final class RunState: @unchecked Sendable {
        enum Trigger {
            case exited(Int32)
            case waitFailed
            case cancelled
            case timedOut
        }

        private let condition = NSCondition()
        private var reaped = false
        private var exitCode: Int32?
        private var waitFailed = false
        private var cancelled = false

        func requestCancel() {
            condition.lock()
            cancelled = true
            condition.broadcast()
            condition.unlock()
        }

        func markReaped(exitCode: Int32) {
            condition.lock()
            self.reaped = true
            self.exitCode = exitCode
            condition.broadcast()
            condition.unlock()
        }

        func markWaitFailed() {
            condition.lock()
            self.reaped = true
            self.waitFailed = true
            condition.broadcast()
            condition.unlock()
        }

        func waitForExitOrTrigger(until deadline: Date) -> Trigger {
            condition.lock()
            defer { condition.unlock() }
            while !reaped && !cancelled {
                if !condition.wait(until: deadline) {
                    break
                }
            }
            if reaped {
                if waitFailed { return .waitFailed }
                return .exited(exitCode ?? -1)
            }
            if cancelled { return .cancelled }
            return .timedOut
        }

        func waitForReap(until deadline: Date) -> Bool {
            condition.lock()
            defer { condition.unlock() }
            while !reaped {
                if !condition.wait(until: deadline) {
                    break
                }
            }
            return reaped
        }
    }

    private static func exitCode(from rawStatus: Int32) -> Int32 {
        let low7 = rawStatus & 0x7f
        if low7 == 0 {
            return (rawStatus >> 8) & 0xff
        }
        return 128 + low7
    }

    private static func spawnInOwnProcessGroup(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL?,
        stdinFD: Int32,
        stdoutFD: Int32,
        stderrFD: Int32
    ) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }

        guard posix_spawn_file_actions_adddup2(&actions, stdinFD, STDIN_FILENO) == 0,
            posix_spawn_file_actions_adddup2(&actions, stdoutFD, STDOUT_FILENO) == 0,
            posix_spawn_file_actions_adddup2(&actions, stderrFD, STDERR_FILENO) == 0
        else { return nil }

        // A GUI app runs in `/`. MiMo Code refuses that as its project
        // directory ("filesystem root is not a valid project directory",
        // its own log of the 2026-10-02 sign-in attempts) and exits at once.
        if let workingDirectory,
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path) != 0
        {
            return nil
        }

        let flags =
            POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT
            | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var allSignals = sigset_t()
        sigfillset(&allSignals)
        guard posix_spawnattr_setflags(&attributes, Int16(flags)) == 0,
            posix_spawnattr_setpgroup(&attributes, 0) == 0,
            posix_spawnattr_setsigmask(&attributes, &noSignals) == 0,
            posix_spawnattr_setsigdefault(&attributes, &allSignals) == 0
        else { return nil }

        let argv = ([executablePath] + arguments).map { strdup($0) } + [nil]
        let variables = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            variables.forEach { free($0) }
        }
        var pid: pid_t = 0
        // nosemgrep: aism-process-construction -- catalog provider CLI on a pty, direct posix_spawn with explicit argv and constrained environment, own process group, timeout and termination grace
        guard posix_spawn(&pid, executablePath, &actions, &attributes, argv, variables) == 0,
            pid > 1
        else { return nil }
        return pid
    }
}
