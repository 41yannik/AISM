import Darwin
import Foundation

/// The Claude Code status-line bridge, shared by `aism statusline` and
/// `aism-relay statusline`. Since 2026-10-01 the installed status line names
/// the stable relay copy, so a deleted app bundle no longer takes the user's
/// own status line down with it.
///
/// Claude Code runs this with its status-line JSON on stdin, once per
/// debounced update. Keep only the subscription windows (numbers) for the
/// usage scan; print either the wrapped foreign status line's output or a
/// minimal line. Never fail: a broken status line costs the user their footer,
/// not us a fact.
public enum ClaudeStatusLineBridge {
    public static let wrapFlag = "--wrap"

    /// Runs the bridge and returns the process exit status (always 0).
    public static func run(arguments: [String], home: URL, shouldCapture: () -> Bool) -> Int32 {
        guard shouldCapture() else { return passThroughStatusLine(arguments: arguments) }
        let input = FileHandle.standardInput.readDataToEndOfFile().prefix(1_048_576)
        let object = (try? JSONSerialization.jsonObject(with: input)) as? [String: Any]
        if let object,
            let snapshot = ClaudeQuotaFile.snapshot(fromStatusLineJSON: object, now: Date()),
            shouldCapture()
        {
            let quotaURL =
                value(of: "--quota-file", in: arguments)
                .map(URL.init(fileURLWithPath:))
                ?? ClaudeQuotaFile.url(home: home)
            try? ClaudeQuotaFile.write(snapshot, to: quotaURL)
        }
        return finishStatusLine(input: Data(input), object: object, arguments: arguments)
    }

    /// Runs a wrapped user status-line command if configured, or prints the
    /// minimal status line unless `suppressMinimalLine` is true. Shared with
    /// `AntigravityStatusLineBridge` so the relay stays on a single Process and
    /// stdout site.
    static func finishStatusLine(
        input: Data,
        object: [String: Any]?,
        arguments: [String],
        suppressMinimalLine: Bool = false
    ) -> Int32 {
        if let command = wrappedCommand(arguments) {
            return runWrapped(command, input: input)
        }
        if !suppressMinimalLine {
            print(minimalLine(object))
        }
        return 0
    }

    static func passThroughStatusLine(arguments: [String]) -> Int32 {
        guard let command = wrappedCommand(arguments) else { return 0 }
        return runWrapped(command, input: nil)
    }

    private static func wrappedCommand(_ arguments: [String]) -> String? {
        value(of: wrapFlag, in: arguments).flatMap(unwrapCommand)
    }

    private static func runWrapped(_ foreign: String, input: Data?) -> Int32 {
        // nosemgrep: aism-process-construction -- runs the status-line command the user configured
        let process = Process()
        // nosemgrep: aism-process-runs-shell-or-interpreter -- preserves the shell syntax of the user's configured status line
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", foreign]
        let stdinPipe = input.map { _ in Pipe() }
        let writer = stdinPipe?.fileHandleForWriting
        let canWrite = writer.map { fcntl($0.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 } ?? false
        process.standardInput = stdinPipe.map { $0 as Any } ?? FileHandle.standardInput
        process.standardOutput = FileHandle.standardOutput
        process.standardError = FileHandle.standardError
        do {
            try process.run()
        } catch {
            return 0
        }
        // The wrapped command may close stdin while it still has output to write.
        if let writer {
            if canWrite, let input { try? writer.write(contentsOf: input) }
            try? writer.close()
        }
        process.waitUntilExit()
        return 0
    }

    public static func minimalLine(_ object: [String: Any]?) -> String {
        var line = ""
        if let model = object?["model"] as? [String: Any],
            let name = model["display_name"] as? String, !name.isEmpty
        {
            line = "[\(name)]"
        }
        if let context = object?["context_window"] as? [String: Any],
            let used = context["used_percentage"] as? NSNumber
        {
            line += (line.isEmpty ? "" : " ") + "ctx \(Int(used.doubleValue.rounded())) %"
        }
        return line
    }

    /// Inverse of `StatusLineInstaller.wrapToken` (InstallerKit), kept here so
    /// the relay does not link the installer.
    public static func unwrapCommand(_ token: String) -> String? {
        guard let data = Data(base64Encoded: token),
            let command = String(data: data, encoding: .utf8),
            !command.isEmpty
        else { return nil }
        return command
    }

    private static func value(of flag: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else {
            return nil
        }
        return arguments[index + 1]
    }
}
