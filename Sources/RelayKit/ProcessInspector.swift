import Foundation
import Darwin

public struct ProcessEnrichment: Sendable {
    public var parentPID: Int32?
    public var processTree: [Int32]
    public var tty: String?
    /// Start time of the hook parent / agent (Unix epoch microseconds).
    /// Kept for wire compatibility; equals `agentStartTimeMicros` when the
    /// agent is the immediate parent (the normal hook path).
    public var parentStartTimeMicros: Int64?
    /// Agent (worker) PID used as the session liveness subject.
    /// For hooks this is `getppid()`: the process that spawned the hook
    /// command, typically the agent CLI, not a deeper editor host.
    public var agentPID: Int32?
    /// Start time of `agentPID` (Unix epoch microseconds), PID-reuse safe.
    public var agentStartTimeMicros: Int64?
    /// Lowercased executable base names along `processTree` (`[agent, ...]`).
    /// Contains only process names, never arguments or paths.
    public var ancestorNames: [String]

    public init(
        parentPID: Int32?,
        processTree: [Int32],
        tty: String?,
        parentStartTimeMicros: Int64? = nil,
        agentPID: Int32? = nil,
        agentStartTimeMicros: Int64? = nil,
        ancestorNames: [String] = []
    ) {
        self.parentPID = parentPID
        self.processTree = processTree
        self.tty = tty
        self.parentStartTimeMicros = parentStartTimeMicros
        self.agentPID = agentPID
        self.agentStartTimeMicros = agentStartTimeMicros
        self.ancestorNames = ancestorNames
    }
}

public enum ProcessInspector {

    /// Walks the ancestry of the current process (the hook command spawned by
    /// the agent host) so the receiver can later correlate a session with its
    /// terminal or editor window.
    ///
    /// Tree order is `[agent, …ancestors]`. The liveness subject is the agent
    /// (tree.first / hook parent), not a deeper long-lived editor host.
    /// Correlation keeps the full ancestor chain in `processTree`.
    public static func current() -> ProcessEnrichment {
        let agent = getppid()
        var tree: [Int32] = []
        var names: [String] = []
        var pid = agent
        var depth = 0
        while pid > 1 && depth < 10 {
            tree.append(pid)
            if let name = processName(of: pid) {
                names.append(name)
            }
            pid = parentPID(of: pid) ?? 0
            depth += 1
        }
        let agentStart = startTimeMicros(of: agent)
        return ProcessEnrichment(
            parentPID: agent,
            processTree: tree,
            tty: resolveTTY(
                own: controllingTTY(), agent: controllingTTY(of: agent),
                environment: ProcessInfo.processInfo.environment),
            parentStartTimeMicros: agentStart,
            agentPID: agent,
            agentStartTimeMicros: agentStart,
            ancestorNames: names
        )
    }

    /// Reads only the executable base name for `pid`, never arguments or full
    /// user paths.
    static func processName(of pid: Int32) -> String? {
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let pathLength = proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count))
        if pathLength > 0 {
            let fullPath = pathBuffer.withUnsafeBufferPointer { buffer in
                String(cString: buffer.baseAddress!)
            }
            let base = URL(fileURLWithPath: fullPath).lastPathComponent
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if !base.isEmpty { return base }
        }
        var nameBuffer = [CChar](repeating: 0, count: 256)
        let nameLength = proc_name(pid, &nameBuffer, UInt32(nameBuffer.count))
        if nameLength > 0 {
            let name = nameBuffer.withUnsafeBufferPointer { buffer in
                String(cString: buffer.baseAddress!)
            }
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            if !name.isEmpty { return name }
        }
        return nil
    }

    static func parentPID(of pid: Int32) -> Int32? {
        guard let info = bsdInfo(of: pid) else { return nil }
        let parent = Int32(info.pbi_ppid)
        return parent > 0 ? parent : nil
    }

    static func startTimeMicros(of pid: Int32) -> Int64? {
        guard let info = bsdInfo(of: pid) else { return nil }
        return Int64(info.pbi_start_tvsec) * 1_000_000
            + Int64(info.pbi_start_tvusec)
    }

    /// `sysctl(KERN_PROC_PID)` is not a fixed-size `kinfo_proc` query on all
    /// supported macOS versions. macOS 26 currently reports space for six
    /// records (3,888 bytes) even though `kinfo_proc` is 648 bytes; passing a
    /// single stack value can corrupt the caller. `proc_pidinfo` has an exact,
    /// documented `proc_bsdinfo` contract and reports the bytes it initialized.
    private static func bsdInfo(of pid: Int32) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let expected = Int32(MemoryLayout<proc_bsdinfo>.stride)
        let received = proc_pidinfo(
            pid, PROC_PIDTBSDINFO, 0, &info, expected)
        guard received == expected, Int32(info.pbi_pid) == pid else { return nil }
        return info
    }

    /// The agent's terminal names a host tab only in a plain Apple Terminal.
    /// Under tmux or screen it is the multiplexer's, which no tab carries, and
    /// no other host is addressed by tty.
    static func resolveTTY(
        own: String?, agent: String?, environment: [String: String]
    ) -> String? {
        if let own { return own }
        guard environment["TERM_PROGRAM"] == "Apple_Terminal",
            environment["TMUX"] == nil, environment["STY"] == nil
        else { return nil }
        return agent
    }

    /// A hook command's own stdio is pipes, so the terminal is read from the
    /// agent process. `nil` when the process has no controlling terminal.
    static func controllingTTY(of pid: Int32) -> String? {
        guard let info = bsdInfo(of: pid),
            info.pbi_flags & UInt32(PROC_FLAG_CONTROLT) != 0
        else { return nil }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard
            devname_r(
                dev_t(bitPattern: info.e_tdev), mode_t(S_IFCHR),
                &buffer, Int32(buffer.count)) != nil
        else { return nil }
        let name = String(cString: buffer)
        return name.hasPrefix("ttys") ? "/dev/" + name : nil
    }

    static func controllingTTY() -> String? {
        for fd: Int32 in [0, 1, 2] {
            if let name = ttyname(fd) { return String(cString: name) }
        }
        return nil
    }
}
