import Darwin
import Foundation

/// Content-free host/window short labels for the board "Fenster" column.
///
/// Prefer explicit hostProgram / tty from evidence; otherwise classify a live
/// process path from the session process tree (editor/terminal host).
public enum HostWindowLabel {
    /// Best available label: "VS Code", "Terminal · ttys002", or "—".
    public static func make(
        hostProgram: String?,
        tty: String?,
        processTree: [Int32]
    ) -> String {
        let host =
            displayName(forProgram: hostProgram)
            ?? hostName(fromProcessTree: processTree)
        let ttyValue =
            tty?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !ttyValue.isEmpty {
            let short = ttyValue.split(separator: "/").last.map(String.init) ?? ttyValue
            return "\(host ?? "Terminal") · \(short)"
        }
        return host ?? "—"
    }

    public static func displayName(forProgram raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
            !raw.isEmpty
        else { return nil }
        switch raw.lowercased() {
        case "vscodefamily": return "VS Code"
        case "appleterminal": return "Terminal"
        case "antigravity", "antigravity-ide": return "Antigravity"
        case "windsurf": return "Windsurf"
        case "zed": return "Zed"
        case "cursor": return "Cursor"
        case "vscode": return "VS Code"
        case "iterm", "iterm2": return "iTerm2"
        case "wezterm": return "WezTerm"
        case "kitty": return "Kitty"
        case "tmux": return "tmux"
        case "ghostty": return "Ghostty"
        case "alacritty": return "Alacritty"
        case "warp": return "Warp"
        case "cmux": return "cmux"
        case "jetbrains", "intellij", "pycharm", "webstorm", "goland", "rider", "clion",
            "phpstorm", "rubymine", "datagrip", "fleet":
            return "JetBrains"
        case "claude", "claude-desktop": return "Claude Desktop"
        case "codex", "codex-app": return "Codex"
        default:
            // Already a display string or unknown class: show as-is if short.
            return raw.count <= 24 ? raw : nil
        }
    }

    /// Walk process tree from root host (last) to leaf; first classifiable path wins.
    public static func hostName(fromProcessTree pids: [Int32]) -> String? {
        for pid in pids.reversed() where pid > 0 {
            guard let path = processPath(pid: pid) else { continue }
            if let name = classifyExecutablePath(path) { return name }
        }
        return nil
    }

    public static func classifyExecutablePath(_ path: String) -> String? {
        let lower = path.lowercased()
        if lower.contains("antigravity") {
            return "Antigravity"
        }
        if lower.contains("windsurf") {
            return "Windsurf"
        }
        if lower.contains("zed.app") || lower.hasSuffix("/zed") {
            return "Zed"
        }
        if lower.contains("visual studio code") || lower.hasSuffix("/code")
            || lower.contains("code helper")
        {
            return "VS Code"
        }
        if lower.contains("cursor.app") || lower.contains("/cursor") {
            return "Cursor"
        }
        if lower.contains("terminal.app") {
            return "Terminal"
        }
        if lower.contains("iterm") {
            return "iTerm2"
        }
        if lower.contains("warp.app") || lower.hasSuffix("/warp") {
            return "Warp"
        }
        if lower.contains("ghostty") {
            return "Ghostty"
        }
        if lower.contains("wezterm") {
            return "WezTerm"
        }
        if lower.contains("alacritty") {
            return "Alacritty"
        }
        if lower.contains("kitty") {
            return "Kitty"
        }
        if lower.contains("cmux") {
            return "cmux"
        }
        if lower.contains("jetbrains") || lower.contains("intellij")
            || lower.contains("pycharm") || lower.contains("webstorm")
            || lower.contains("goland") || lower.contains("clion")
            || lower.contains("phpstorm") || lower.contains("rubymine")
            || lower.contains("datagrip") || lower.contains("rider.app")
        {
            return "JetBrains"
        }
        if lower.contains("claude.app") {
            return "Claude Desktop"
        }
        if lower.contains("codex.app") {
            return "Codex"
        }
        return nil
    }

    /// Live path for a PID via libproc; nil when the process is gone.
    public static func processPath(pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard n > 0 else { return nil }
        return String(cString: buffer)
    }
}
