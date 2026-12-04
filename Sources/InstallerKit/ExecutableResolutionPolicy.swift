import Darwin
import Foundation

/// Which file a provider command name may resolve to, and which directories its
/// child process may search.
///
/// AISM runs provider CLIs itself: a version probe, a status command and the
/// browser sign-in. The first file that merely looked executable used to win,
/// so a binary planted in a shared user directory (`~/.local/bin`,
/// `~/.npm-global/bin`, ...) shadowed the provider's own install and ran as a
/// child of AISM. The policy below is pure: it decides from facts that
/// `ExecutableResolver` reads from the filesystem, so every row is testable.
public enum ExecutableResolutionPolicy {

    /// What `lstat`/`stat` reported for one entry.
    public struct EntryFacts: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case regularFile, directory, symlink, other }

        public var kind: Kind
        public var ownerID: uid_t
        public var groupID: gid_t
        /// Permission bits only (`mode & 0o7777`).
        public var mode: UInt16

        public init(kind: Kind, ownerID: uid_t, groupID: gid_t = 20, mode: UInt16) {
            self.kind = kind
            self.ownerID = ownerID
            self.groupID = groupID
            self.mode = mode
        }
    }

    /// A candidate path with the facts that decide it. `file` is what the path
    /// resolves to after following every symlink.
    public struct Candidate: Equatable, Sendable {
        public var file: EntryFacts
        /// The directory the candidate path lives in.
        public var directory: EntryFacts
        /// The directory the resolved file lives in (differs for symlinks).
        public var fileDirectory: EntryFacts
        public var isExecutable: Bool

        public init(
            file: EntryFacts, directory: EntryFacts, fileDirectory: EntryFacts,
            isExecutable: Bool = true
        ) {
            self.file = file
            self.directory = directory
            self.fileDirectory = fileDirectory
            self.isExecutable = isExecutable
        }
    }

    /// Group `admin`. Homebrew on Intel macs makes `/usr/local/bin` writable
    /// for it; that is the one group write permission a directory may carry.
    public static let adminGroupID: gid_t = 80

    /// System directories every child may use.
    public static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"

    private static let writableByGroup: UInt16 = 0o020
    private static let writableByOthers: UInt16 = 0o002

    private static func trustedOwner(_ id: uid_t, currentUser: uid_t) -> Bool {
        id == currentUser || id == 0
    }

    /// A regular file, executable, owned by the user or root, writable by
    /// nobody else.
    public static func fileIsSafe(_ file: EntryFacts, isExecutable: Bool, currentUser: uid_t) -> Bool {
        file.kind == .regularFile
            && isExecutable
            && trustedOwner(file.ownerID, currentUser: currentUser)
            && file.mode & (writableByGroup | writableByOthers) == 0
    }

    /// Owned by the user or root and not writable by others. Group write is
    /// refused unless the group is `admin`.
    public static func directoryIsSafe(_ directory: EntryFacts, currentUser: uid_t) -> Bool {
        guard directory.kind == .directory,
            trustedOwner(directory.ownerID, currentUser: currentUser),
            directory.mode & writableByOthers == 0
        else { return false }
        return directory.mode & writableByGroup == 0 || directory.groupID == adminGroupID
    }

    public static func accepts(_ candidate: Candidate, currentUser: uid_t) -> Bool {
        fileIsSafe(candidate.file, isExecutable: candidate.isExecutable, currentUser: currentUser)
            && directoryIsSafe(candidate.directory, currentUser: currentUser)
            && directoryIsSafe(candidate.fileDirectory, currentUser: currentUser)
    }

    /// Directories a provider installs into itself, searched before anything
    /// shared. Relative to the home directory.
    public static let providerDirectories: [String: [String]] = [
        "claude": [".claude/local", ".local/bin"],
        "codex": [".codex/bin"],
        "grok": [".grok/bin"],
        "kimi": [".kimi-code/bin"],
        "opencode": [".opencode/bin"],
        "mimo": [".mimocode/bin"],
        "muse": [".local/bin"],
    ]

    /// The order a command is looked up in: the provider's own directories,
    /// then the process `PATH`, then the shared install locations. Empty and
    /// relative entries are skipped (they would mean the working directory).
    public static func searchOrder(
        command: String,
        home: String,
        pathEntries: [String],
        extraDirectories: [String],
        providerDirectories: [String: [String]] = ExecutableResolutionPolicy.providerDirectories
    ) -> [String] {
        func absolute(_ entry: String) -> String? {
            if entry.hasPrefix("/") { return entry }
            return nil
        }
        let own = (providerDirectories[command] ?? []).map { entry in
            entry.hasPrefix("/") ? entry : home + "/" + entry
        }
        let extras = extraDirectories.map { entry in
            entry.hasPrefix("/") ? entry : home + "/" + entry
        }
        var seen = Set<String>()
        return (own + pathEntries.compactMap(absolute) + extras)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// The first directory in `order` whose `command` the policy accepts.
    public static func resolve(
        command: String,
        order: [String],
        currentUser: uid_t,
        facts: (String) -> Candidate?
    ) -> String? {
        guard !command.isEmpty, !command.contains("/") else { return nil }
        for directory in order {
            let path = directory + "/" + command
            if let candidate = facts(path), accepts(candidate, currentUser: currentUser) {
                return path
            }
        }
        return nil
    }

    /// The runtime a `#!/usr/bin/env <runtime>` script asks `env` to find, or
    /// nil for any other first line. Options (`-S`, `-i`) and `NAME=value`
    /// assignments before the runtime are skipped. A name with a slash is not
    /// searched for.
    public static func envRuntime(fromShebang line: String) -> String? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard let first = parts.first, first.hasPrefix("#!") else { return nil }
        var interpreter = String(first.dropFirst(2))
        var rest = Array(parts.dropFirst())
        if interpreter.isEmpty, !rest.isEmpty { interpreter = rest.removeFirst() }
        guard interpreter == "/usr/bin/env" || interpreter == "/bin/env" else { return nil }
        for token in rest {
            if token.hasPrefix("-") || token.contains("=") { continue }
            guard !token.contains("/"),
                token.range(of: "^[A-Za-z0-9._+-]+$", options: .regularExpression) != nil
            else { return nil }
            return token
        }
        return nil
    }

    /// The child's `PATH`: the vetted executable's directory, the vetted
    /// directories of the runtime it needs, then the system directories.
    public static func childPath(executableDirectory: String, runtimeDirectories: [String]) -> String {
        var seen = Set<String>()
        return ([executableDirectory] + runtimeDirectories + systemPath.split(separator: ":").map(String.init))
            .filter { !$0.isEmpty && $0.hasPrefix("/") && seen.insert($0).inserted }
            .joined(separator: ":")
    }
}

/// Reads the filesystem facts the policy decides on.
enum ExecutableResolver {

    static func facts(of statBuffer: stat) -> ExecutableResolutionPolicy.EntryFacts {
        let kind: ExecutableResolutionPolicy.EntryFacts.Kind
        switch statBuffer.st_mode & S_IFMT {
        case S_IFREG: kind = .regularFile
        case S_IFDIR: kind = .directory
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        return ExecutableResolutionPolicy.EntryFacts(
            kind: kind, ownerID: statBuffer.st_uid, groupID: statBuffer.st_gid,
            mode: UInt16(statBuffer.st_mode & 0o7777))
    }

    private static func entry(_ path: String) -> ExecutableResolutionPolicy.EntryFacts? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        return facts(of: info)
    }

    private static func resolvedPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Follows every symlink (a loop or dangling link gives nil) and reports
    /// the target file and both directories.
    static func candidate(atPath path: String) -> ExecutableResolutionPolicy.Candidate? {
        guard let resolved = resolvedPath(path),
            let file = entry(resolved),
            let directory = entry((path as NSString).deletingLastPathComponent),
            let fileDirectory = entry((resolved as NSString).deletingLastPathComponent)
        else { return nil }
        return ExecutableResolutionPolicy.Candidate(
            file: file, directory: directory, fileDirectory: fileDirectory,
            isExecutable: access(path, X_OK) == 0)
    }

    /// The first line of the resolved file when it starts with `#!`, else nil.
    static func shebangLine(atPath path: String) -> String? {
        guard let resolved = resolvedPath(path),
            let handle = FileHandle(forReadingAtPath: resolved)
        else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 256), data.starts(with: Data("#!".utf8)) else {
            return nil
        }
        let line = data.split(separator: 0x0A, maxSplits: 1, omittingEmptySubsequences: false).first
        return line.flatMap { String(data: Data($0), encoding: .utf8) }
    }
}
