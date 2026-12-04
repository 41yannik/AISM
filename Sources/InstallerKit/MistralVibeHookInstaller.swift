import Foundation

/// Installs AISM's managed `post_agent` hook block into Mistral Vibe's
/// `~/.vibe/config.toml`.
///
/// Fails closed if `~/.vibe/config.toml` already contains foreign hook entries
/// (`post_agent`, `[[hooks]]`, or `[hooks]`) or malformed AISM block markers.
public enum MistralVibeHookInstaller {
    public static let provider = "mistral-vibe"
    public static let managedEvent = "post_agent"

    public static func configURL(home: URL) -> URL {
        home.appendingPathComponent(".vibe/config.toml")
    }

    public static func isDetected(configURL: URL) -> Bool {
        let directory = configURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: configURL.path)
            || FileManager.default.fileExists(atPath: directory.path)
        {
            return true
        }
        let configuredRoot = directory.deletingLastPathComponent().standardizedFileURL
        let actualHome = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
        guard configuredRoot == actualHome else { return false }
        return ProviderVersionDetector.executablePath(named: "vibe") != nil
    }

    static func block(command: String, blockStart: String, blockEnd: String) -> String {
        [
            blockStart,
            "[[hooks]]",
            "event = \(tomlString(managedEvent))",
            "command = \(tomlString(command))",
            "timeout = 5",
            blockEnd,
        ].joined(separator: "\n")
    }

    static func hasForeignHookConfiguration(outsideManagedBlock text: String) -> Bool {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let uncommented = stripTOMLComment(String(rawLine))
                .trimmingCharacters(in: .whitespaces)
            if uncommented.isEmpty { continue }
            if uncommented.contains("post_agent") {
                return true
            }
            if uncommented.hasPrefix("[") && uncommented.hasSuffix("]") {
                var inner = uncommented.dropFirst().dropLast()
                    .trimmingCharacters(in: .whitespaces)
                if inner.hasPrefix("[") && inner.hasSuffix("]") {
                    inner = inner.dropFirst().dropLast()
                        .trimmingCharacters(in: .whitespaces)
                }
                if inner == "hooks" || inner.hasPrefix("hooks.") { return true }
            } else if let eq = uncommented.firstIndex(of: "=") {
                let key = uncommented[..<eq].trimmingCharacters(in: .whitespaces)
                if key == "hooks" || key.hasPrefix("hooks.") { return true }
            }
        }
        return false
    }

    private static func stripTOMLComment(_ line: String) -> String {
        var inDouble = false
        var inSingle = false
        var escaped = false
        var out = ""
        for ch in line {
            if escaped {
                out.append(ch)
                escaped = false
                continue
            }
            if inDouble && ch == "\\" {
                out.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" && !inSingle {
                inDouble.toggle()
                out.append(ch)
                continue
            }
            if ch == "'" && !inDouble {
                inSingle.toggle()
                out.append(ch)
                continue
            }
            if ch == "#" && !inDouble && !inSingle {
                break
            }
            out.append(ch)
        }
        return out
    }

    private static func tomlString(_ value: String) -> String {
        let escaped =
            value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }
}
