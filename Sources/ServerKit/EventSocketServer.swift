import Darwin
import DomainCore
import Foundation
import HookContract
import SessionStoreKit

public enum ServerError: Error, Equatable {
    case socketFailed(Int32)
    case bindFailed(Int32)
    case listenFailed(Int32)
    case chmodFailed(Int32)
    case pathTooLong
}

public struct RateLimit: Sendable {
    public var maxEvents: Int
    public var perSeconds: TimeInterval

    public init(maxEvents: Int = 200, perSeconds: TimeInterval = 10) {
        self.maxEvents = maxEvents
        self.perSeconds = perSeconds
    }
}

public struct ServerDiagnostics: Equatable, Sendable {
    public var accepted = 0
    public var dropped = 0
    public var deferred = 0
    public var droppedInvalid = 0
    public var droppedCapacity = 0
    public var lastError: String?
    public var lastEventAt: Date?
    public var enqueued = 0
    public var applied = 0
    // Granular split so a healthy "accepted" count can never mask lost state.
    public var linesRead = 0
    public var oversized = 0
    public var decoded = 0
    public var invalid = 0

    public init() {}
}

/// Unix domain socket receiver. Owner-only file permissions, NDJSON framing,
/// strict validation, bounded payload size and rate. There is no TCP port.
public final class EventSocketServer: @unchecked Sendable {
    private let socketPath: String
    private let store: SessionStore
    private let maxLineBytes: Int
    private let rateLimit: RateLimit
    private let readTimeout: TimeInterval
    private let maxConnectionLifetime: TimeInterval
    private let maxConnections: Int
    /// Concurrent connections currently being read; only touched on `queue`.
    private var activeConnections = 0
    /// Tracks accepted read workers separately from the ingestion queue.
    /// Shutdown first prevents new `enter`s, then waits for every accepted
    /// connection to finish decoding/enqueueing before it closes that queue.
    /// An accepted connection owns the server for as long as it stands in this
    /// barrier: it holds a strong reference until its descriptor is closed and
    /// it has left the group, so the group can never be released mid-`enter`.
    private let connectionGroup = DispatchGroup()
    private let now: @Sendable () -> Date
    /// Lossless overflow for valid events. ServerHost supplies the owner-only
    /// spool; tests/embedded users may omit it and observe droppedCapacity.
    private let deferValid: @Sendable (Data) -> Bool
    /// Serializes accept handling, diagnostics and rate limiting.
    private let queue = DispatchQueue(label: "aism.socket-server")
    /// Lets `stop()` tell whether it is already running on `queue`.
    private static let queueKey = DispatchSpecificKey<ObjectIdentifier>()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var recentEventTimes: [Date] = []
    private var recentAttemptTimes: [Date] = []
    private var diagnostics = ServerDiagnostics()
    /// Readers must never enter `queue`: the health view is refreshed from the
    /// main actor, and anything slow on that queue (spool I/O above all) would
    /// block the UI for its full duration. The queue keeps ownership of
    /// `diagnostics`; readers get this published copy under a short lock.
    private let snapshotLock = NSLock()
    private var publishedDiagnostics = ServerDiagnostics()
    /// Single ordered ingestion channel: `processLine` enqueues, exactly one
    /// consumer task drains it and applies events in `ingestSequence` order.
    private let queue2: IngestionQueue
    private var ingestSequence: UInt64 = 0
    private var consumerTask: Task<Void, Never>?
    private var shutdownTask: Task<Void, Never>?
    /// Guards the shutdown barrier below; only touched on `queue`.
    private enum RunState {
        case running
        case stopping
        case stopped
    }
    private var runState: RunState = .running
    /// A self-test sends exactly one probe per connection; anything beyond
    /// this budget is treated as abuse of the counter-free probe path.
    static let maxProbesPerConnection = 4
    static let deliveryAckByte: UInt8 = 0x06

    private enum LineDisposition {
        case delivered
        case droppedCapacity
        case droppedInvalid
    }

    private enum SocketWaitOutcome {
        case ready
        case timedOut
        case failed
    }

    public init(
        socketPath: String,
        store: SessionStore,
        maxLineBytes: Int = 32_768,
        rateLimit: RateLimit = RateLimit(),
        readTimeout: TimeInterval = 5,
        maxConnectionLifetime: TimeInterval = 10,
        maxConnections: Int = 16,
        deferValid: @escaping @Sendable (Data) -> Bool = { _ in false },
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.socketPath = socketPath
        self.store = store
        self.maxLineBytes = maxLineBytes
        self.rateLimit = rateLimit
        self.readTimeout = readTimeout
        self.maxConnectionLifetime = maxConnectionLifetime
        self.maxConnections = maxConnections
        self.deferValid = deferValid
        self.now = now
        self.queue2 = IngestionQueue()
        queue.setSpecific(key: Self.queueKey, value: ObjectIdentifier(self))
    }

    deinit {
        acceptSource?.cancel()
        queue2.finish()
        unlink(socketPath)
    }

    public func start() throws {
        unlink(socketPath)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ServerError.socketFailed(errno) }
        var noSigpipe: Int32 = 1
        setsockopt(
            fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
        let descriptorFlags = fcntl(fd, F_GETFD, 0)
        if descriptorFlags >= 0 {
            _ = fcntl(fd, F_SETFD, descriptorFlags | FD_CLOEXEC)
        }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard socketPath.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            close(fd)
            throw ServerError.pathTooLong
        }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            socketPath.utf8CString.withUnsafeBytes { src in
                raw.copyBytes(from: src.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        // Create the socket node with owner-only perms from the start; a
        // post-bind chmod alone leaves a umask-dependent window in which other
        // users could connect.
        let previousUmask = umask(0o077)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        umask(previousUmask)
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw ServerError.bindFailed(code)
        }
        guard chmod(socketPath, 0o600) == 0 else {
            let code = errno
            close(fd)
            unlink(socketPath)
            throw ServerError.chmodFailed(code)
        }
        guard listen(fd, 128) == 0 else {
            let code = errno
            close(fd)
            throw ServerError.listenFailed(code)
        }
        listenFD = fd
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptClient() }
        // Own the listen fd's lifetime through the source: close it only after
        // cancellation, on `queue`, so the accept handler never races stop().
        source.setCancelHandler { [weak self] in
            close(fd)
            self?.listenFD = -1
        }
        source.resume()
        acceptSource = source
        // Capture `store` and `queue2` directly so already-enqueued events
        // finish draining even if `stop()` drops the server reference early.
        let store = store
        let queue2 = queue2
        consumerTask = Task { [weak self] in
            await queue2.run { [weak self] event in
                await store.apply(event)
                self?.queue.async {
                    self?.diagnostics.applied += 1
                    self?.publishDiagnostics()
                }
            }
        }
    }

    public func stop() {
        var source: DispatchSourceRead?
        let markStopping = {
            if self.runState == .running {
                self.runState = .stopping
            }
            source = self.acceptSource
            self.acceptSource = nil
        }
        if DispatchQueue.getSpecific(key: Self.queueKey) == ObjectIdentifier(self) {
            markStopping()
        } else {
            queue.sync(execute: markStopping)
        }
        source?.cancel()
        // Close the ingestion stream only after accepted workers leave the
        // barrier, without cancelling `consumerTask`, so already-enqueued
        // events drain cleanly.
        let queue2 = queue2
        connectionGroup.notify(queue: .global(qos: .utility)) {
            queue2.finish()
        }
        unlink(socketPath)
    }

    /// Awaitable, idempotent shutdown barrier: stops accepting, closes the
    /// ingestion queue, and awaits the consumer draining every already-enqueued
    /// event (apply+persist) before unlinking the socket. Calling `shutdown()`
    /// after `stop()` still awaits the in-flight drain.
    public func shutdown() async {
        let drainTask: Task<Void, Never>? = queue.sync {
            if runState == .stopped { return nil }
            if let existing = shutdownTask { return existing }
            runState = .stopping
            let source = acceptSource
            acceptSource = nil
            source?.cancel()
            let connectionGroup = connectionGroup
            let queue2 = queue2
            let consumerTask = consumerTask
            let socketPath = socketPath
            let task = Task { [weak self] in
                await withCheckedContinuation { continuation in
                    connectionGroup.notify(queue: .global(qos: .utility)) {
                        continuation.resume()
                    }
                }
                queue2.finish()
                await consumerTask?.value
                self?.queue.sync {
                    self?.runState = .stopped
                    self?.shutdownTask = nil
                }
                unlink(socketPath)
            }
            shutdownTask = task
            return task
        }
        await drainTask?.value
    }

    public func diagnosticsSnapshot() -> ServerDiagnostics {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        return publishedDiagnostics
    }

    /// Runs on `queue`; publishes a consistent copy for readers that must never
    /// enter the socket queue. Call it as the last statement of a queue block.
    private func publishDiagnostics() {
        snapshotLock.lock()
        publishedDiagnostics = diagnostics
        snapshotLock.unlock()
    }

    /// Runs on `queue` (accept source handler).
    private func acceptClient() {
        let clientFD = accept(listenFD, nil, nil)
        guard clientFD >= 0 else { return }
        handleAcceptedClient(clientFD)
    }

    /// Internal seam so socketpair-based tests can exercise the exact worker
    /// cap, connection deadline and ACK path even inside sandboxes that deny
    /// filesystem `connect(AF_UNIX)`.
    func acceptConnectedDescriptorForTesting(_ clientFD: Int32) {
        queue.async {
            self.handleAcceptedClient(clientFD)
        }
    }

    /// Runs on `queue`.
    private func handleAcceptedClient(_ clientFD: Int32) {
        let descriptorFlags = fcntl(clientFD, F_GETFD, 0)
        if descriptorFlags >= 0 {
            _ = fcntl(clientFD, F_SETFD, descriptorFlags | FD_CLOEXEC)
        }
        guard runState == .running else {
            close(clientFD)
            return
        }
        var noSigpipe: Int32 = 1
        setsockopt(
            clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSigpipe,
            socklen_t(MemoryLayout<Int32>.size))
        // Cap concurrent connections so many silent/invalid peers cannot exhaust
        // the worker pool. We reject excess connections before reading them.
        // The relay drops unacknowledged events without a disk fallback.
        guard activeConnections < maxConnections else {
            close(clientFD)
            diagnostics.droppedCapacity += 1
            recordDrop("too many connections")
            publishDiagnostics()
            return
        }
        let statusFlags = fcntl(clientFD, F_GETFL, 0)
        if statusFlags >= 0 {
            _ = fcntl(clientFD, F_SETFL, statusFlags | O_NONBLOCK)
        }
        activeConnections += 1
        connectionGroup.enter()
        let connectionDeadline = Self.monotonicNow() + max(0.01, maxConnectionLifetime)
        DispatchQueue.global(qos: .utility).async {
            self.readAndClose(clientFD, connectionDeadline: connectionDeadline)
        }
    }

    private func readAndClose(_ fd: Int32, connectionDeadline: TimeInterval) {
        dispatchPrecondition(condition: .notOnQueue(queue))
        defer {
            close(fd)
            queue.sync { self.activeConnections -= 1 }
            connectionGroup.leave()
        }
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        var timedOut = false
        var endedByNewline = false
        while buffer.count <= maxLineBytes {
            switch waitForSocket(fd: fd, events: Int16(POLLIN), connectionDeadline: connectionDeadline) {
            case .ready:
                break
            case .timedOut:
                timedOut = true
            case .failed:
                return
            }
            if timedOut { break }
            let count = read(fd, &chunk, chunk.count)
            if count > 0 {
                buffer.append(contentsOf: chunk[0..<count])
                if chunk[0..<count].contains(0x0A) {
                    endedByNewline = true
                    break
                }
            } else if count == 0 {
                break
            } else if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
                continue
            } else {
                return
            }
        }
        guard buffer.count <= maxLineBytes else {
            queue.sync {
                self.diagnostics.oversized += 1
                self.diagnostics.droppedInvalid += 1
                self.recordDrop("payload too large")
                self.publishDiagnostics()
            }
            return
        }
        if timedOut {
            guard let lastNewline = buffer.lastIndex(of: 0x0A) else {
                if !buffer.isEmpty {
                    queue.sync {
                        self.diagnostics.droppedInvalid += 1
                        self.recordDrop("connection timed out")
                        self.publishDiagnostics()
                    }
                }
                return
            }
            buffer = buffer.prefix(through: lastNewline)
        } else if endedByNewline, let lastNewline = buffer.lastIndex(of: 0x0A) {
            // The read stopped at the first newline-bearing chunk, so bytes
            // after the last newline are an unfinished fragment. Delivering
            // or ACKing a fragment would confirm bytes that were never read.
            buffer = buffer.prefix(through: lastNewline)
        }
        var probesAnswered = 0
        var deliveredCount = 0
        var droppedCapacityCount = 0
        for line in buffer.split(separator: 0x0A) where !line.isEmpty {
            let data = Data(line)
            if let response = HealthProbeProtocol.responseData(for: data) {
                probesAnswered += 1
                guard probesAnswered <= Self.maxProbesPerConnection else {
                    queue.sync {
                        self.diagnostics.droppedInvalid += 1
                        self.recordDrop("probe budget exceeded")
                        self.publishDiagnostics()
                    }
                    return
                }
                guard writeAll(fd: fd, data: response, connectionDeadline: connectionDeadline) else {
                    return
                }
                continue
            }
            let disposition = queue.sync { () -> LineDisposition in
                self.diagnostics.linesRead += 1
                let outcome = self.processLine(data)
                self.publishDiagnostics()
                return outcome
            }
            switch disposition {
            case .delivered:
                deliveredCount += 1
            case .droppedCapacity:
                droppedCapacityCount += 1
            case .droppedInvalid:
                break
            }
        }
        if deliveredCount > 0 && droppedCapacityCount == 0 {
            _ = writeAll(
                fd: fd,
                data: Data([Self.deliveryAckByte]),
                connectionDeadline: connectionDeadline)
        }
    }

    private func waitForSocket(
        fd: Int32,
        events: Int16,
        connectionDeadline: TimeInterval
    ) -> SocketWaitOutcome {
        while true {
            let remainingLifetime = connectionDeadline - Self.monotonicNow()
            guard remainingLifetime > 0 else { return .timedOut }
            let stepTimeout = min(max(0.001, readTimeout), remainingLifetime)
            let millis = Int32(min(Double(Int32.max), max(1, ceil(stepTimeout * 1_000))))
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            let rc = poll(&descriptor, 1, millis)
            if rc > 0 {
                if descriptor.revents & Int16(POLLNVAL) != 0 {
                    return .failed
                }
                if events == Int16(POLLOUT),
                    descriptor.revents & Int16(POLLERR | POLLHUP) != 0,
                    descriptor.revents & Int16(POLLOUT) == 0
                {
                    return .failed
                }
                return .ready
            }
            if rc == 0 {
                return .timedOut
            }
            if errno == EINTR {
                continue
            }
            return .failed
        }
    }

    private func writeAll(
        fd: Int32,
        data: Data,
        connectionDeadline: TimeInterval
    ) -> Bool {
        data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return raw.isEmpty }
            var offset = 0
            while offset < raw.count {
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    guard
                        case .ready = waitForSocket(
                            fd: fd,
                            events: Int16(POLLOUT),
                            connectionDeadline: connectionDeadline)
                    else { return false }
                } else {
                    return false
                }
            }
            return true
        }
    }

    /// Runs on `queue`.
    private func processLine(_ data: Data) -> LineDisposition {
        let timestamp = now()
        recentAttemptTimes.removeAll {
            timestamp.timeIntervalSince($0) > rateLimit.perSeconds
        }
        // Invalid input cannot force unbounded JSON decoding. This cap is
        // intentionally above the valid processing budget so a legitimate
        // burst can still be decoded and deferred losslessly.
        let hardIngressLimit = max(rateLimit.maxEvents, rateLimit.maxEvents * 4)
        guard recentAttemptTimes.count < hardIngressLimit else {
            diagnostics.droppedCapacity += 1
            recordDrop("hard ingress capacity exceeded")
            return .droppedCapacity
        }
        recentAttemptTimes.append(timestamp)

        let decoder = JSONDecoder()
        guard let wire = try? decoder.decode(WireEvent.self, from: data),
            let event = try? HookEventMapper.sessionEvent(
                from: wire, receivedAt: timestamp)
        else {
            diagnostics.invalid += 1
            diagnostics.droppedInvalid += 1
            recordDrop("invalid or unknown event")
            return .droppedInvalid
        }
        diagnostics.decoded += 1
        diagnostics.accepted += 1
        diagnostics.lastEventAt = timestamp

        recentEventTimes.removeAll { timestamp.timeIntervalSince($0) > rateLimit.perSeconds }
        guard recentEventTimes.count < rateLimit.maxEvents else {
            if deferValid(data) {
                diagnostics.deferred += 1
                return .delivered
            }
            diagnostics.droppedCapacity += 1
            recordDrop("valid event capacity exceeded")
            return .droppedCapacity
        }
        recentEventTimes.append(timestamp)
        ingestSequence += 1
        let envelope = EventEnvelope(event: event, ingestSequence: ingestSequence, receivedAt: timestamp)
        if queue2.enqueue(envelope) {
            diagnostics.enqueued += 1
            return .delivered
        }
        if deferValid(data) {
            diagnostics.deferred += 1
            return .delivered
        }
        diagnostics.droppedCapacity += 1
        recordDrop("ingestion backpressure")
        return .droppedCapacity
    }

    /// Runs on `queue`.
    private func recordDrop(_ reason: String) {
        diagnostics.dropped += 1
        diagnostics.lastError = reason
    }

    private static func monotonicNow() -> TimeInterval {
        var value = timespec()
        clock_gettime(CLOCK_MONOTONIC, &value)
        return TimeInterval(value.tv_sec) + TimeInterval(value.tv_nsec) / 1_000_000_000
    }
}
