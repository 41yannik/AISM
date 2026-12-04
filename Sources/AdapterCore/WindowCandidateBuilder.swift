import CryptoKit
import Foundation
import DomainCore
import CorrelationCore

/// A normalized candidate plus the window's owner PID. WindowCandidate itself
/// is frozen in CorrelationCore and carries no PID; the owner PID is needed
/// for the per-session ancestry enrichment below.
public struct BuiltCandidate: Equatable {
    public var candidate: WindowCandidate
    public var ownerPID: Int32

    public init(candidate: WindowCandidate, ownerPID: Int32) {
        self.candidate = candidate
        self.ownerPID = ownerPID
    }
}

/// The privacy boundary: raw window facts (including the raw title) enter,
/// only normalized, content-free values leave. The title is deliberately
/// never read into any output field.
public enum WindowCandidateBuilder {

    public static func build(_ facts: RawWindowFacts, host: HostDescriptor, now: Date) -> BuiltCandidate {
        let normalizedPath = facts.workspacePath.map {
            URL(fileURLWithPath: $0).standardizedFileURL.path
        }
        let candidate = WindowCandidate(
            fingerprint: WindowFingerprint(
                hostBundleID: host.bundleID,
                hostPID: facts.pid,
                windowToken: facts.windowToken,
                workspaceToken: normalizedPath.map(workspaceToken(for:)),
                capturedAt: now),
            processIdentity: facts.processStartTimeMicros.map {
                ProcessIdentity(pid: facts.pid, startTimeMicros: $0)
            },
            ancestorPIDs: [],
            workspaceRoot: normalizedPath,
            cwd: normalizedPath,
            // A path names the project best, but Electron editors expose only
            // the folder name, and without it two of their windows are
            // indistinguishable.
            projectName: normalizedPath.map { URL(fileURLWithPath: $0).lastPathComponent }
                ?? facts.projectName,
            hostBundleID: host.bundleID,
            hasFreshFocus: facts.isFocused,
            sessionID: nil,
            windowLocatorToken: validatedWindowLocatorToken(
                facts.windowLocatorToken, rawTitle: facts.title),
            tty: validatedTTY(facts.tty))
        return BuiltCandidate(candidate: candidate, ownerPID: facts.pid)
    }

    private static func validatedWindowLocatorToken(
        _ raw: String?,
        rawTitle: String?
    ) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !trimmed.isEmpty,
            trimmed.utf8.count <= 128,
            trimmed != rawTitle
        else { return nil }
        let parts = trimmed.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
            !parts[0].isEmpty,
            parts[0].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else { return nil }
        let payload = parts[1]
        let isHex = payload.count == 16 && payload.allSatisfy(\.isHexDigit)
        let isDigits = !payload.isEmpty && payload.count <= 10 && payload.allSatisfy(\.isNumber)
        return (isHex || isDigits) ? trimmed : nil
    }

    private static func validatedTTY(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            trimmed.hasPrefix("/dev/tty"),
            !trimmed.contains("..")
        else { return nil }
        let suffix = trimmed.dropFirst("/dev/tty".count)
        guard !suffix.isEmpty,
            suffix.count <= 32,
            suffix.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") })
        else { return nil }
        return trimmed
    }

    /// Per-session ancestry linkage: if the window's owner process appears in
    /// the session's ancestor chain, inject the session's own pid into the
    /// candidate's ancestorPIDs. That is exactly the signal
    /// CorrelationPolicy.ancestorMatch (30) scores; sessions without a
    /// ProcessIdentity get no ancestry signal (workspace/cwd only).
    public static func enrich(
        _ built: [BuiltCandidate],
        sessionProcess: ProcessIdentity?,
        sessionProcessTree: [Int32]
    ) -> [WindowCandidate] {
        built.map { item in
            var candidate = item.candidate
            if let sessionProcess, sessionProcessTree.contains(item.ownerPID) {
                candidate.ancestorPIDs.append(sessionProcess.pid)
            }
            return candidate
        }
    }

    /// "ws:" + first 16 hex chars of SHA256(path): stable, deterministic,
    /// never cleartext.
    static func workspaceToken(for normalizedPath: String) -> String {
        let digest = SHA256.hash(data: Data(normalizedPath.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "ws:" + String(hex.prefix(16))
    }
}
