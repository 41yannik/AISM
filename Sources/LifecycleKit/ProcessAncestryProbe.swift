import Darwin
import Foundation

/// Reads a live process ancestry without shelling out to `ps`.
///
/// Window correlation uses this at resolution/click time so a persisted,
/// partial roster observation cannot hide the editor process that owns the
/// session. PID lifetime is validated separately through `ProcessProbing`.
public struct ProcessAncestryProbe: Sendable {
    public init() {}

    public func ancestry(ofPID initialPID: Int32, maximumDepth: Int = 16) -> [Int32] {
        guard initialPID > 1, maximumDepth > 0 else { return [] }
        var result: [Int32] = []
        var pid = initialPID
        var visited = Set<Int32>()

        while pid > 1, result.count < maximumDepth, visited.insert(pid).inserted {
            result.append(pid)
            guard let parent = parentPID(of: pid), parent > 1 else { break }
            pid = parent
        }
        return result
    }

    private func parentPID(of pid: Int32) -> Int32? {
        guard let info = LibprocBSDInfo.read(pid) else { return nil }
        let parent = Int32(info.pbi_ppid)
        return parent > 0 ? parent : nil
    }
}
