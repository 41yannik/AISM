import Foundation

/// Structured hook invocation. Keeping the executable separate from argv
/// avoids shell parsing and makes application paths with spaces or quotes
/// unambiguous.
public struct RelayInvocation: Equatable, Sendable {
    public var executable: String
    public var arguments: [String]

    public init(executable: String, arguments: [String] = ["relay"]) {
        self.executable = URL(fileURLWithPath: executable).standardizedFileURL.path
        self.arguments = arguments
    }

    public var displayCommand: String {
        ([executable] + arguments).map(Self.shellQuoted).joined(separator: " ")
    }

    /// Value after the last `--socket` in `arguments`, or nil if absent or
    /// the flag has no following value.
    public var socketPathArgument: String? {
        guard let index = arguments.lastIndex(of: "--socket"),
            index + 1 < arguments.count
        else { return nil }
        return arguments[index + 1]
    }

    /// First shell token of a display command, inverse of `shellQuoted`.
    /// Returns nil only for empty or whitespace-only input. The result is
    /// path-normalized the same way as `init(executable:arguments:)`.
    public static func executableToken(ofDisplayCommand command: String) -> String? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let token: String
        if trimmed.first == "'" {
            token = parseSingleQuotedToken(trimmed)
        } else if trimmed.first == "\"" {
            token = parseDoubleQuotedToken(trimmed)
        } else {
            token = parseUnquotedToken(trimmed)
        }
        guard !token.isEmpty else { return nil }
        return URL(fileURLWithPath: token).standardizedFileURL.path
    }

    public static func parsingLegacyCommand(_ command: String) -> RelayInvocation? {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasSuffix(" relay") else { return nil }
        var executable = String(trimmed.dropLast(" relay".count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if executable.count >= 2,
            executable.first == "\"" && executable.last == "\""
                || executable.first == "'" && executable.last == "'"
        {
            executable.removeFirst()
            executable.removeLast()
        }
        guard !executable.isEmpty else { return nil }
        return RelayInvocation(executable: executable)
    }

    private static func shellQuoted(_ value: String) -> String {
        guard value.contains(where: { $0.isWhitespace || "'\"\\$`".contains($0) }) else {
            return value
        }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Parse a single-quoted token, resolving the `'\''` escape that
    /// `shellQuoted` emits for embedded apostrophes.
    private static func parseSingleQuotedToken(_ input: String) -> String {
        var index = input.index(after: input.startIndex)
        var result = ""
        while index < input.endIndex {
            if input[index] == "'" {
                // shellQuoted escape: close, backslash-quote, reopen → `'\''`
                let afterQuote = input.index(after: index)
                if afterQuote < input.endIndex,
                    input[afterQuote] == "\\",
                    input.index(after: afterQuote) < input.endIndex
                {
                    let escapedQuote = input.index(after: afterQuote)
                    if input[escapedQuote] == "'",
                        input.index(after: escapedQuote) < input.endIndex
                    {
                        let reopen = input.index(after: escapedQuote)
                        if input[reopen] == "'" {
                            result.append("'")
                            index = input.index(after: reopen)
                            continue
                        }
                    }
                }
                break
            }
            result.append(input[index])
            index = input.index(after: index)
        }
        return result
    }

    private static func parseDoubleQuotedToken(_ input: String) -> String {
        var index = input.index(after: input.startIndex)
        var result = ""
        while index < input.endIndex {
            if input[index] == "\"" { break }
            result.append(input[index])
            index = input.index(after: index)
        }
        return result
    }

    private static func parseUnquotedToken(_ input: String) -> String {
        if let end = input.firstIndex(where: { $0.isWhitespace }) {
            return String(input[..<end])
        }
        return input
    }
}
