import Darwin
import Foundation

/// Best-effort one-shot sender with a hard deadline. Any failure is silent:
/// the relay must never block or fail the calling hook.
enum SocketClient {
    static let deliveryAckByte: UInt8 = 0x06

    static func send(_ data: Data, to path: String, deadline: TimeInterval) -> Bool {
        guard deadline > 0 else { return false }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }

        let descriptorFlags = fcntl(fd, F_GETFD, 0)
        if descriptorFlags >= 0 {
            _ = fcntl(fd, F_SETFD, descriptorFlags | FD_CLOEXEC)
        }

        // A vanished peer must not raise SIGPIPE and kill the relay.
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))

        // Non-blocking connect, write and 1-byte delivery ACK share ONE hard
        // deadline, so the total never exceeds `deadline`.
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        let absoluteDeadline = monotonicNow() + deadline

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return false }
        withUnsafeMutableBytes(of: &address.sun_path) { raw in
            path.utf8CString.withUnsafeBytes { src in
                raw.copyBytes(from: src.prefix(raw.count))
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        if connected != 0 {
            guard errno == EINPROGRESS else { return false }
            while true {
                let remaining = absoluteDeadline - monotonicNow()
                guard remaining > 0 else { return false }
                let remainingMillis = Int32(min(Double(Int32.max), max(1, ceil(remaining * 1_000))))
                var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                let rc = poll(&descriptor, 1, remainingMillis)
                if rc == 1 { break }
                if rc < 0 && errno == EINTR { continue }
                return false
            }
            var socketError: Int32 = 0
            var length = socklen_t(MemoryLayout<Int32>.size)
            getsockopt(fd, SOL_SOCKET, SO_ERROR, &socketError, &length)
            guard socketError == 0 else { return false }
        }

        return sendConnected(data, fd: fd, absoluteDeadline: absoluteDeadline)
    }

    static func sendOverConnectedDescriptor(
        _ data: Data,
        fd: Int32,
        deadline: TimeInterval
    ) -> Bool {
        guard deadline > 0, fd >= 0 else { return false }
        var one: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }
        return sendConnected(data, fd: fd, absoluteDeadline: monotonicNow() + deadline)
    }

    private static func sendConnected(
        _ data: Data,
        fd: Int32,
        absoluteDeadline: TimeInterval
    ) -> Bool {
        let wroteAll = data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> Bool in
            guard let base = raw.baseAddress else { return raw.isEmpty }
            var offset = 0
            while offset < raw.count {
                let remaining = absoluteDeadline - monotonicNow()
                guard remaining > 0 else { return false }
                let written = write(fd, base.advanced(by: offset), raw.count - offset)
                if written > 0 {
                    offset += written
                } else if errno == EINTR {
                    continue
                } else if errno == EAGAIN || errno == EWOULDBLOCK {
                    let waitMillis = Int32(min(100, max(1, ceil(remaining * 1_000))))
                    var descriptor = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                    _ = poll(&descriptor, 1, waitMillis)
                } else {
                    return false
                }
            }
            return true
        }
        guard wroteAll else { return false }

        _ = shutdown(fd, SHUT_WR)

        var ack: UInt8 = 0
        while true {
            let readCount = read(fd, &ack, 1)
            if readCount == 1 {
                return ack == Self.deliveryAckByte
            }
            if readCount == 0 {
                // Closed before ACK (e.g. server worker pool at capacity).
                return false
            }
            if errno == EINTR {
                continue
            }
            guard errno == EAGAIN || errno == EWOULDBLOCK else {
                return false
            }
            let remaining = absoluteDeadline - monotonicNow()
            guard remaining > 0 else { return false }
            let waitMillis = Int32(min(100, max(1, ceil(remaining * 1_000))))
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let polled = poll(&descriptor, 1, waitMillis)
            if polled < 0 && errno != EINTR {
                return false
            }
        }
    }

    private static func monotonicNow() -> TimeInterval {
        var value = timespec()
        clock_gettime(CLOCK_MONOTONIC, &value)
        return TimeInterval(value.tv_sec) + TimeInterval(value.tv_nsec) / 1_000_000_000
    }
}
