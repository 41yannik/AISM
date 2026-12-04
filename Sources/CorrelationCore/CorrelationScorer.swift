import Foundation
import DomainCore

/// One observed window, fully normalized by the (Phase D) adapter layer.
/// CorrelationCore never touches AX; it only scores facts.
public struct WindowCandidate: Equatable {
    public var fingerprint: WindowFingerprint
    public var processIdentity: ProcessIdentity?
    public var ancestorPIDs: [Int32]
    public var workspaceRoot: String?
    public var cwd: String?
    public var projectName: String?
    public var hostBundleID: String
    public var hasFreshFocus: Bool
    public var sessionID: String?
    /// Opaque per-window token the host itself published, matched against the
    /// one the relay recorded at hook time. The only signal that can tell two
    /// windows of the SAME project apart.
    public var windowLocatorToken: String?
    /// The tty this window's shell is attached to, when the host exposes one.
    public var tty: String?

    public init(
        fingerprint: WindowFingerprint, processIdentity: ProcessIdentity?,
        ancestorPIDs: [Int32], workspaceRoot: String?, cwd: String?,
        projectName: String?, hostBundleID: String, hasFreshFocus: Bool,
        sessionID: String?, windowLocatorToken: String? = nil,
        tty: String? = nil
    ) {
        self.fingerprint = fingerprint
        self.processIdentity = processIdentity
        self.ancestorPIDs = ancestorPIDs
        self.workspaceRoot = workspaceRoot
        self.cwd = cwd
        self.projectName = projectName
        self.hostBundleID = hostBundleID
        self.hasFreshFocus = hasFreshFocus
        self.sessionID = sessionID
        self.windowLocatorToken = windowLocatorToken
        self.tty = tty
    }
}

public struct CorrelationInput: Equatable {
    public var session: SessionIdentity
    public var cwd: String?
    public var tty: String?
    public var candidates: [WindowCandidate]
    public var now: Date
    /// Optional context the adapter may know (Phase D): expected host apps
    /// and the session's workspace root.
    public var expectedHostBundleIDs: [String]? = nil
    public var workspaceRoot: String? = nil
    /// The window token the relay recorded when this session started.
    public var hostWindowToken: String? = nil

    public init(
        session: SessionIdentity, cwd: String?, tty: String?,
        candidates: [WindowCandidate], now: Date
    ) {
        self.session = session
        self.cwd = cwd
        self.tty = tty
        self.candidates = candidates
        self.now = now
    }
}

/// Weights and thresholds. projectNameMatch (15) alone always stays below
/// uniqueThreshold (60): a project name must never suffice ON ITS OWN. With a
/// host bundle match it reaches 40, still short of the threshold, so a name
/// alone never binds. Together with process ancestry it reaches 70, which is
/// what tells two windows of one editor apart when the editor names the
/// project but not its path.
public struct CorrelationPolicy: Equatable {
    public var uniqueThreshold = 60
    /// A sole candidate with process ancestry is safe even when a terminal
    /// exposes neither a workspace path nor a per-tab identifier.
    public var soleDirectThreshold = 40
    public var minimumLead = 20
    public var sessionIDMatch = 100
    /// As strong as process identity: the host published this token for this
    /// window and the relay recorded the same one inside it. It is an exact
    /// statement about the window, not an inference from a name or a path.
    public var windowLocatorMatch = 60
    /// The controlling terminal is exact for terminal hosts. It was carried
    /// through the pipeline but never scored, so it did nothing at all.
    public var ttyMatch = 50
    public var processIdentityMatch = 60
    public var ancestorMatch = 30
    public var workspaceRootMatch = 30
    public var cwdWorktreeMatch = 25
    /// As strong as a workspace path, because for Electron editors it is the
    /// only thing there is: VS Code and Cursor expose an empty AXDocument and
    /// put just the folder name in the title. Two windows of the same project
    /// name still score identically, so two worktrees of one repository stay
    /// ambiguous, which is the case this number is guarded against.
    public var projectNameMatch = 30
    public var hostBundleIDMatch = 10
    public var freshFocus = 10

    public init() {}
}

public enum CorrelationScorer {

    public static func resolve(
        _ input: CorrelationInput,
        policy: CorrelationPolicy = CorrelationPolicy()
    ) -> WindowResolution {
        guard !input.candidates.isEmpty else { return .unbound }

        var ranked: [RankedCandidate] = []
        for candidate in input.candidates {
            guard let scored = score(candidate, input: input, policy: policy) else { continue }
            ranked.append(scored)
        }
        guard !ranked.isEmpty else { return .unbound }

        // Deterministic order: score desc, then window number asc.
        ranked.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.fingerprint.windowToken.rawValue < $1.fingerprint.windowToken.rawValue
        }

        let best = ranked[0]
        let runnerUp = ranked.count > 1 ? ranked[1].score : 0
        if ranked.count == 1,
            best.score >= policy.soleDirectThreshold,
            best.reasons.contains(where: {
                $0 == .sessionIDMatch
                    || $0 == .windowLocatorMatch || $0 == .ttyMatch
                    || $0 == .processIdentityMatch || $0 == .ancestorMatch
            })
        {
            let exactIdentity: Set<MatchReason> = [
                .sessionIDMatch, .windowLocatorMatch, .ttyMatch, .processIdentityMatch,
            ]
            if let source = input.candidates.first(where: {
                $0.fingerprint.windowToken == best.fingerprint.windowToken
            }), !best.reasons.contains(where: { exactIdentity.contains($0) }),
                isStrictParentOverlap(input, source)
            {
                // Ancestry plus a home directory that merely contains the
                // other path is not a window identity. One visible window
                // on the current Space must not steal the jump.
                return .ambiguous(candidates: ranked)
            }
            return .unique(candidate: best.fingerprint, score: best.score, reasons: best.reasons)
        }
        if best.score >= policy.uniqueThreshold, best.score - runnerUp >= policy.minimumLead {
            return .unique(candidate: best.fingerprint, score: best.score, reasons: best.reasons)
        }
        return .ambiguous(candidates: ranked)
    }

    /// nil = hard-negative disqualification.
    private static func score(
        _ candidate: WindowCandidate, input: CorrelationInput, policy: CorrelationPolicy
    ) -> RankedCandidate? {
        // Hard negatives first (spec 10.3): they exclude, they never just subtract.
        if let expected = input.expectedHostBundleIDs, !expected.contains(candidate.hostBundleID) {
            return nil
        }
        if let sessionProcess = input.session.process,
            let candidateProcess = candidate.processIdentity,
            sessionProcess.pid == candidateProcess.pid,
            sessionProcess.startTimeMicros != candidateProcess.startTimeMicros
        {
            return nil  // PID reuse: same pid, different life
        }
        if let root = input.workspaceRoot, let candidateRoot = candidate.workspaceRoot,
            !pathsOverlap(root, candidateRoot), candidate.sessionID == nil
        {
            // Definitely another repository and no direct session claim.
            return nil
        }

        var total = 0
        var reasons: [MatchReason] = []
        func add(_ points: Int, _ reason: MatchReason) {
            total += points
            reasons.append(reason)
        }

        if candidate.sessionID == input.session.key.providerSessionID {
            add(policy.sessionIDMatch, .sessionIDMatch)
        }
        if let expected = input.hostWindowToken, !expected.isEmpty,
            candidate.windowLocatorToken == expected
        {
            add(policy.windowLocatorMatch, .windowLocatorMatch)
        }
        if let sessionTTY = input.tty, !sessionTTY.isEmpty,
            candidate.tty == sessionTTY
        {
            add(policy.ttyMatch, .ttyMatch)
        }
        if let sessionProcess = input.session.process,
            candidate.processIdentity == sessionProcess
        {
            add(policy.processIdentityMatch, .processIdentityMatch)
        }
        if let sessionProcess = input.session.process,
            candidate.ancestorPIDs.contains(sessionProcess.pid)
        {
            add(policy.ancestorMatch, .ancestorMatch)
        }
        if let root = input.workspaceRoot, let candidateRoot = candidate.workspaceRoot,
            normalizedPath(candidateRoot) == normalizedPath(root)
        {
            add(policy.workspaceRootMatch, .workspaceRootMatch)
        }
        if let cwd = input.cwd, let candidateCwd = candidate.cwd,
            normalizedPath(cwd) == normalizedPath(candidateCwd)
        {
            add(policy.cwdWorktreeMatch, .cwdWorktreeMatch)
        }
        // An editor window titles itself after the folder it has OPEN, which
        // is the session's workspace root, not its current directory. A
        // session that `cd`'d into `mono/app` must not score a name match
        // on an unrelated window that happens to have a folder `app` open:
        // together with the process ancestry every window of that editor
        // shares, that alone made the wrong window unique.
        if let folder = input.workspaceRoot ?? input.cwd,
            let name = candidate.projectName,
            URL(fileURLWithPath: folder).lastPathComponent == name
        {
            add(policy.projectNameMatch, .projectNameMatch)
        }
        if let expected = input.expectedHostBundleIDs, expected.contains(candidate.hostBundleID) {
            add(policy.hostBundleIDMatch, .hostBundleIDMatch)
        }
        if candidate.hasFreshFocus {
            add(policy.freshFocus, .freshFocus)
        }
        return RankedCandidate(fingerprint: candidate.fingerprint, score: total, reasons: reasons)
    }

    /// True when a session path and a candidate path nest and are not equal.
    private static func isStrictParentOverlap(
        _ input: CorrelationInput, _ candidate: WindowCandidate
    ) -> Bool {
        let sessionPaths = [input.workspaceRoot, input.cwd].compactMap { $0 }.map(normalizedPath)
        let candidatePaths = [candidate.workspaceRoot, candidate.cwd].compactMap { $0 }.map(normalizedPath)
        guard !sessionPaths.isEmpty, !candidatePaths.isEmpty else { return false }
        if sessionPaths.contains(where: { session in candidatePaths.contains(session) }) {
            return false
        }
        return sessionPaths.contains { session in
            candidatePaths.contains { candidate in
                isContained(candidate, in: session) || isContained(session, in: candidate)
            }
        }
    }

    private static func normalizedPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func pathsOverlap(_ lhs: String, _ rhs: String) -> Bool {
        let left = normalizedPath(lhs)
        let right = normalizedPath(rhs)
        if left == right { return true }
        return isContained(left, in: right) || isContained(right, in: left)
    }

    /// Component-safe containment. The filesystem root is deliberately not a
    /// container here: treating "/" as a parent would make every candidate
    /// overlap every session and silently disable the different-repository
    /// hard negative.
    private static func isContained(_ path: String, in container: String) -> Bool {
        guard container != "/" else { return false }
        return path.hasPrefix(container + "/")
    }
}
