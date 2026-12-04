import Darwin
import Foundation

/// Runs a provider's own CLI for one quota question and returns its answer:
/// `codex app-server` (ADR-021 amendment 2026-10-07) and Claude Code's
/// `get_usage` control request (amendment 2026-10-08). The provider answers
/// with its own credential; AISM reads no token and opens no connection.
///
/// The child is the leader of its own process group, so an npm wrapper and
/// the native binary it starts are ended together: stdin closed, SIGTERM to
/// the group, SIGKILL to the group after the grace. stdout and stderr are
/// read with `poll` against a deadline on one thread, so a descendant that
/// keeps a pipe open cannot hold the read; every descriptor is closed exactly
/// once. stderr is drained and discarded.
enum QuotaChildProcess {
    /// What one stdout line means to a reader.
    enum LineOutcome<Answer: Equatable>: Equatable {
        /// A notification, another request's answer or unreadable text.
        case unrelated
        /// The answer to the quota request; nil when it is an error or
        /// carries no valid value.
        case answer(Answer?)
    }

    /// The answer is a few kilobytes at most; more than this is not the
    /// provider.
    static let maxOutputBytes = 1_048_576
    /// How long the child gets to leave after SIGTERM before it is killed.
    static let terminationGrace: TimeInterval = 2

    /// Starts `executablePath arguments…`, writes `input` to its stdin and
    /// returns the first answer `classify` recognizes, or nil on any failure.
    /// Runs off the caller's executor and returns within `timeout` plus the
    /// termination grace and a short reap.
    static func run<Answer: Equatable & Sendable>(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL?,
        input: Data,
        timeout: TimeInterval,
        classify: @escaping @Sendable (Data) -> LineOutcome<Answer>
    ) async -> Answer? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    returning: runBlocking(
                        executablePath: executablePath, arguments: arguments,
                        environment: environment, workingDirectory: workingDirectory,
                        input: input, timeout: timeout, classify: classify))
            }
        }
    }

    /// Runs a short-lived one-shot CLI (`muse sessions --json`, `muse usage --json`)
    /// in its own process group, collecting bounded stdout until EOF or deadline.
    static func runCollectingOutputAsync(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval
    ) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(
                    returning: runCollectingOutput(
                        executablePath: executablePath, arguments: arguments,
                        environment: environment, workingDirectory: workingDirectory,
                        timeout: timeout))
            }
        }
    }

    /// Blocking variant of `runCollectingOutputAsync`, bounded by `timeout` and
    /// `maxOutputBytes`, reusing the single vetted `posix_spawn` launcher.
    static func runCollectingOutput(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL? = nil,
        timeout: TimeInterval
    ) -> Data? {
        var parent = ParentDescriptors()
        var childEnds: [Int32] = []
        defer {
            childEnds.forEach { _ = Darwin.close($0) }
            parent.closeAll()
        }
        guard let stdinPipe = makePipe() else { return nil }
        parent.stdinWrite = stdinPipe.write
        childEnds.append(stdinPipe.read)
        guard let output = makePipe() else { return nil }
        parent.stdoutRead = output.read
        childEnds.append(output.write)
        guard let errors = makePipe() else { return nil }
        parent.stderrRead = errors.read
        childEnds.append(errors.write)
        _ = fcntl(parent.stdinWrite, F_SETNOSIGPIPE, 1)
        for descriptor in [parent.stdinWrite, parent.stdoutRead, parent.stderrRead] {
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        }

        guard
            let pid = spawn(
                executablePath: executablePath, arguments: arguments, environment: environment,
                workingDirectory: workingDirectory,
                stdin: stdinPipe.read, stdout: output.write, stderr: errors.write)
        else { return nil }
        childEnds.forEach { _ = Darwin.close($0) }
        childEnds = []
        // One-shot commands read no stdin; closing it immediately prevents hangs.
        parent.closeStdin()

        var collected = Data()
        var overflowed = false
        let deadline = monotonicNow() + max(0, timeout)
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while parent.stdoutRead >= 0 || parent.stderrRead >= 0 {
            let remaining = deadline - monotonicNow()
            guard remaining > 0 else { break }
            var fds = [parent.stdoutRead, parent.stderrRead]
                .filter { $0 >= 0 }
                .map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let ready = poll(&fds, nfds_t(fds.count), Int32(min(remaining * 1_000 + 1, 1_000)))
            if ready < 0 {
                if errno == EINTR { continue }
                parent.closeStdout()
                parent.closeStderr()
                break
            }
            for entry in fds where entry.revents != 0 {
                var taken = 0
                while taken < 65_536 {
                    let count = Darwin.read(entry.fd, &buffer, buffer.count)
                    if count > 0 {
                        taken += count
                        if entry.fd == parent.stdoutRead {
                            if collected.count + count > maxOutputBytes {
                                overflowed = true
                                parent.closeStdout()
                                break
                            }
                            collected.append(contentsOf: buffer[0..<count])
                        }
                        continue
                    }
                    if count < 0, errno == EINTR { continue }
                    if count < 0, errno == EAGAIN { break }
                    if entry.fd == parent.stdoutRead {
                        parent.closeStdout()
                    } else {
                        parent.closeStderr()
                    }
                    break
                }
            }
        }
        let timedOut = parent.stdoutRead >= 0 && !overflowed

        _ = killpg(pid, SIGTERM)
        let graceEnd = monotonicNow() + terminationGrace
        while monotonicNow() < graceEnd {
            if hasExited(pid) { break }
            usleep(10_000)
        }
        _ = killpg(pid, SIGKILL)
        reap(pid)
        guard !overflowed, !timedOut, !collected.isEmpty else { return nil }
        return collected
    }

    /// Collects stdout into lines until the answer arrives. Used by one
    /// thread only.
    private struct LineCollector<Answer: Equatable> {
        let classify: (Data) -> LineOutcome<Answer>
        private var buffer = Data()
        private var total = 0
        private(set) var outcome: Answer??

        init(classify: @escaping (Data) -> LineOutcome<Answer>) {
            self.classify = classify
        }

        var isDone: Bool { outcome != nil }
        var result: Answer? { outcome ?? nil }

        mutating func feed(_ chunk: Data) {
            guard outcome == nil else { return }
            total += chunk.count
            guard total <= QuotaChildProcess.maxOutputBytes else { return finish(nil) }
            buffer.append(chunk)
            while let newline = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<newline]
                buffer = Data(buffer[buffer.index(after: newline)...])
                if case .answer(let answer) = classify(Data(line)) {
                    return finish(answer)
                }
            }
        }

        /// End of output without an answer.
        mutating func close() {
            if outcome == nil { finish(nil) }
        }

        private mutating func finish(_ answer: Answer?) {
            outcome = .some(answer)
            buffer = Data()
        }
    }

    /// The parent's ends of the three pipes. Each is closed exactly once.
    private struct ParentDescriptors {
        var stdinWrite: Int32 = -1
        var stdoutRead: Int32 = -1
        var stderrRead: Int32 = -1

        mutating func closeStdin() { Self.close(&stdinWrite) }
        mutating func closeStdout() { Self.close(&stdoutRead) }
        mutating func closeStderr() { Self.close(&stderrRead) }
        mutating func closeAll() { closeStdin(); closeStdout(); closeStderr() }

        private static func close(_ descriptor: inout Int32) {
            guard descriptor >= 0 else { return }
            _ = Darwin.close(descriptor)
            descriptor = -1
        }
    }

    /// A pipe whose two ends do not leak into other children.
    private static func makePipe() -> (read: Int32, write: Int32)? {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return nil }
        for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
        return (ends[0], ends[1])
    }

    private static func monotonicNow() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Starts the child with the given pipe ends as its stdin, stdout and
    /// stderr, as the leader of a new process group. Nil when it cannot start.
    private static func spawn(
        executablePath: String, arguments: [String], environment: [String: String],
        workingDirectory: URL?, stdin: Int32, stdout: Int32, stderr: Int32
    ) -> pid_t? {
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { return nil }
        defer { posix_spawn_file_actions_destroy(&actions) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return nil }
        defer { posix_spawnattr_destroy(&attributes) }

        guard posix_spawn_file_actions_adddup2(&actions, stdin, STDIN_FILENO) == 0,
            posix_spawn_file_actions_adddup2(&actions, stdout, STDOUT_FILENO) == 0,
            posix_spawn_file_actions_adddup2(&actions, stderr, STDERR_FILENO) == 0
        else { return nil }
        if let workingDirectory,
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory.path) != 0
        {
            return nil
        }
        // Own process group (pgid = child pid) so the whole tree can be
        // signalled; no other descriptor of this app reaches the child;
        // default signal handling and an empty mask, as `Process` sets them.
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
        // nosemgrep: aism-process-construction -- direct posix_spawn of the vetted executable with explicit argv and environment vectors, own process group, no shell
        guard posix_spawn(&pid, executablePath, &actions, &attributes, argv, variables) == 0,
            pid > 1
        else { return nil }
        return pid
    }

    /// Whether the child has exited, without reaping it: while the leader is
    /// unreaped its pid, and so the group id, cannot be reused.
    private static func hasExited(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0
            && info.si_pid == pid
    }

    /// Reads stdout and stderr until `deadline`, until both reached EOF or
    /// until `stop` says so. Never blocks past the deadline.
    private static func pump<Answer>(
        _ descriptors: inout ParentDescriptors, into collector: inout LineCollector<Answer>,
        until deadline: TimeInterval, stop: (LineCollector<Answer>) -> Bool
    ) {
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while descriptors.stdoutRead >= 0 || descriptors.stderrRead >= 0, !stop(collector) {
            let remaining = deadline - monotonicNow()
            guard remaining > 0 else { return }
            var fds = [descriptors.stdoutRead, descriptors.stderrRead]
                .filter { $0 >= 0 }
                .map { pollfd(fd: $0, events: Int16(POLLIN), revents: 0) }
            let ready = poll(&fds, nfds_t(fds.count), Int32(min(remaining * 1_000 + 1, 1_000)))
            if ready < 0 {
                if errno == EINTR { continue }
                descriptors.closeStdout()
                descriptors.closeStderr()
                return
            }
            for entry in fds where entry.revents != 0 {
                // Read what is there now, at most 64 KiB per wakeup so a fast
                // writer cannot hold the loop past the deadline; the ends are
                // non-blocking.
                var taken = 0
                while taken < 65_536 {
                    let count = Darwin.read(entry.fd, &buffer, buffer.count)
                    if count > 0 {
                        taken += count
                        if entry.fd == descriptors.stdoutRead {
                            collector.feed(Data(buffer[0..<count]))
                        }
                        continue
                    }
                    if count < 0, errno == EINTR { continue }
                    if count < 0, errno == EAGAIN { break }
                    // EOF or an error: this stream is done.
                    if entry.fd == descriptors.stdoutRead {
                        descriptors.closeStdout()
                    } else {
                        descriptors.closeStderr()
                    }
                    break
                }
            }
        }
    }

    private static func runBlocking<Answer: Equatable>(
        executablePath: String,
        arguments: [String],
        environment: [String: String],
        workingDirectory: URL?,
        input: Data,
        timeout: TimeInterval,
        classify: @escaping (Data) -> LineOutcome<Answer>
    ) -> Answer? {
        var parent = ParentDescriptors()
        var childEnds: [Int32] = []
        defer {
            childEnds.forEach { _ = Darwin.close($0) }
            parent.closeAll()
        }
        guard let stdinPipe = makePipe() else { return nil }
        parent.stdinWrite = stdinPipe.write
        childEnds.append(stdinPipe.read)
        guard let output = makePipe() else { return nil }
        parent.stdoutRead = output.read
        childEnds.append(output.write)
        guard let errors = makePipe() else { return nil }
        parent.stderrRead = errors.read
        childEnds.append(errors.write)
        // Writing to a child that already left must fail, not raise SIGPIPE.
        _ = fcntl(parent.stdinWrite, F_SETNOSIGPIPE, 1)
        for descriptor in [parent.stdinWrite, parent.stdoutRead, parent.stderrRead] {
            _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        }

        guard
            let pid = spawn(
                executablePath: executablePath, arguments: arguments, environment: environment,
                workingDirectory: workingDirectory,
                stdin: stdinPipe.read, stdout: output.write, stderr: errors.write)
        else { return nil }
        // The child holds its own copies; ours would keep EOF from arriving.
        childEnds.forEach { _ = Darwin.close($0) }
        childEnds = []

        var collector = LineCollector(classify: classify)
        if writeAll(input, to: parent.stdinWrite) {
            pump(&parent, into: &collector, until: monotonicNow() + max(0, timeout)) { $0.isDone }
        }
        collector.close()

        // Always end the whole group: stdin EOF, SIGTERM, then SIGKILL.
        parent.closeStdin()
        _ = killpg(pid, SIGTERM)
        let graceEnd = monotonicNow() + terminationGrace
        while monotonicNow() < graceEnd {
            if parent.stdoutRead < 0, parent.stderrRead < 0 {
                if hasExited(pid) { break }
                usleep(10_000)
            } else {
                // Keep draining so a chatty child never blocks on a full pipe.
                pump(&parent, into: &collector, until: min(graceEnd, monotonicNow() + 0.05)) { _ in false }
            }
        }
        // Whatever of the group is left (a descendant that ignored SIGTERM
        // or still holds a pipe) is killed; the leader is still unreaped, so
        // the group id cannot belong to anyone else yet.
        _ = killpg(pid, SIGKILL)
        reap(pid)
        return collector.result
    }

    /// Writes every byte of `data`, across partial writes and EINTR. The
    /// request is a few hundred bytes and fits an empty pipe, so a full pipe
    /// (EAGAIN) or any other error means the child is not reading: false.
    private static func writeAll(_ data: Data, to descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let base = bytes.baseAddress else { return true }
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(descriptor, base + offset, bytes.count - offset)
                if written > 0 {
                    offset += written
                } else if written < 0, errno == EINTR {
                    continue
                } else {
                    return false
                }
            }
            return true
        }
    }

    /// Reaps the killed leader; a leader that does not go within a second is
    /// reaped in the background so no zombie stays behind.
    private static func reap(_ pid: pid_t) {
        let reapEnd = monotonicNow() + 1
        var status: Int32 = 0
        while monotonicNow() < reapEnd {
            let result = waitpid(pid, &status, WNOHANG)
            if result == pid || (result < 0 && errno != EINTR) { return }
            usleep(5_000)
        }
        DispatchQueue.global(qos: .utility).async {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        }
    }
}
