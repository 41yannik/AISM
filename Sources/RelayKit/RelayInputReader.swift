import Darwin
import Foundation

/// Bounded, monotonic stdin reader for hook processes. A caller that leaves
/// the pipe open without sending bytes cannot hold the provider indefinitely.
public enum RelayInputReader {
    public static func read(
        from handle: FileHandle = .standardInput,
        maxBytes: Int = 1_048_576,
        timeout: TimeInterval = 0.25
    ) -> Data {
        read(from: handle, maxBytes: maxBytes, deadline: MonotonicDeadline(budget: timeout))
    }

    /// Deadline-carrying form. The caller owns ONE budget for the whole relay
    /// invocation, so reading, sending and spooling cannot each spend their own
    /// timeout and add up to three times the promised worst case.
    public static func read(
        from handle: FileHandle = .standardInput,
        maxBytes: Int = 1_048_576,
        deadline budget: MonotonicDeadline
    ) -> Data {
        let fd = dup(handle.fileDescriptor)
        guard fd >= 0 else { return Data() }
        defer { close(fd) }
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while result.count < maxBytes {
            let remaining = budget.remaining
            guard remaining > 0 else { break }
            var descriptor = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
            let milliseconds = Int32(min(Double(Int32.max), max(1, remaining * 1_000)))
            let pollResult = poll(&descriptor, 1, milliseconds)
            guard pollResult > 0 else { break }

            let count = min(buffer.count, maxBytes - result.count)
            let bytesRead = Darwin.read(fd, &buffer, count)
            if bytesRead > 0 {
                result.append(contentsOf: buffer[0..<bytesRead])
            } else if bytesRead == 0 {
                break
            } else if errno != EAGAIN && errno != EWOULDBLOCK {
                break
            }
        }
        return result
    }
}
