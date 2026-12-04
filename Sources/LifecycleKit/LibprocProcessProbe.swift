import Darwin
import Foundation
import DomainCore

/// libproc-based probe: alive means same PID AND same start time.
public struct LibprocProcessProbe: ProcessProbing {
    public init() {}

    public func isAlive(_ identity: ProcessIdentity) -> Bool {
        guard let info = LibprocBSDInfo.read(identity.pid) else { return false }
        let startMicros =
            Int64(info.pbi_start_tvsec) * 1_000_000
            + Int64(info.pbi_start_tvusec)
        return startMicros == identity.startTimeMicros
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
