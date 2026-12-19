import Darwin
import Foundation
import DomainCore

/// libproc-based probe: alive means same PID AND same start time.
public struct LibprocProcessProbe: ProcessProbing {
    public init() {}

    public func isAlive(_ identity: ProcessIdentity) -> Bool {
        result(for: identity) == .alive
    }

    public func result(for identity: ProcessIdentity) -> ProcessProbeResult {
        guard identity.pid > 0, identity.startTimeMicros > 0 else { return .unconfirmed }
        guard let info = LibprocBSDInfo.read(identity.pid) else {
            // A failed libproc read alone can mean denial or transient failure.
            // ESRCH proves absence; EPERM and all other failures leave doubt.
            return kill(identity.pid, 0) == -1 && errno == ESRCH ? .gone : .unconfirmed
        }
        let startMicros =
            Int64(info.pbi_start_tvsec) * 1_000_000
            + Int64(info.pbi_start_tvusec)
        guard startMicros > 0 else { return .unconfirmed }
        return startMicros == identity.startTimeMicros ? .alive : .gone
    }
}

enum LibprocBSDInfo {
    static func read(_ pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let received = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard received == expected, Int32(info.pbi_pid) == pid else { return nil }
        return info
    }
}
