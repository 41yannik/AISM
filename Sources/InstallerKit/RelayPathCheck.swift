import Foundation

/// What the filesystem says about a relay executable path.
public enum ExecutableProbe: String, Equatable, Sendable {
    case ok
    case missing
    case notExecutable
    case notRegularFile
}

/// Result of comparing the relay command installed in settings.json with the
/// command the currently running installation would install.
public enum IntegrationStatus: Equatable {
    case matches
    /// An AISM relay entry exists but points at a different executable
    /// (moved bundle, old dev binary). Carries the first such command.
    case pointsElsewhere(installed: String)
    case notInstalled
    /// The installed command is textually ours, but the file behind it is gone
    /// or not executable. This is the silent-hook-death case: every hook the
    /// provider fires fails without a diagnostic, and a string-only comparison
    /// reports `.matches` because the *text* is still correct. Distinct from
    /// `pointsElsewhere`: the user did not move the app, the app moved out from
    /// under settings.json.
    case brokenTarget(installed: String, reason: ExecutableProbe)
}

/// Pure evaluation plus one explicit I/O convenience. The pure form takes the
/// filesystem answer as a closure so the whole decision table is testable
/// without touching disk.
public enum RelayPathCheck {

    /// - Parameter probe: answers for an EXECUTABLE PATH, never for the
    ///   shell-quoted display command.
    public static func evaluate(
        installedRelayCommands: [String],
        expected: String,
        probe: (String) -> ExecutableProbe
    ) -> IntegrationStatus {
        guard !installedRelayCommands.isEmpty else { return .notInstalled }
        if installedRelayCommands.contains(expected) {
            // brokenTarget deliberately outranks matches: a correct string in
            // front of a deleted binary is the failure, not the success.
            // Unparseable evidence must never report healthy (correctness over
            // coverage). After executableToken this branch is only reachable
            // for empty expected strings.
            guard let executable = executablePath(ofDisplayCommand: expected) else {
                return .brokenTarget(installed: expected, reason: .missing)
            }
            let result = probe(executable)
            if result == .ok { return .matches }
            return .brokenTarget(installed: expected, reason: result)
        }
        return .pointsElsewhere(installed: installedRelayCommands[0])
    }

    /// Extracts the executable path from a shell-quoted display command,
    /// reusing the quoting rules that produced it.
    public static func executablePath(ofDisplayCommand command: String) -> String? {
        RelayInvocation.executableToken(ofDisplayCommand: command)
    }

    public static func probeExecutable(at path: String) -> ExecutableProbe {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) else {
            return .missing
        }
        if isDirectory.boolValue { return .notRegularFile }
        return FileManager.default.isExecutableFile(atPath: path) ? .ok : .notExecutable
    }

    /// The single I/O-bound convenience used by the composition roots.
    public static func live(installedRelayCommands: [String], expected: String) -> IntegrationStatus {
        evaluate(
            installedRelayCommands: installedRelayCommands, expected: expected,
            probe: probeExecutable(at:))
    }
}
