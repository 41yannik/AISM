import DomainCore
import Foundation

/// Resolves a stable, content-free project root without launching a child
/// process. Explicit client roots win only when they contain the reported
/// CWD; otherwise the nearest Git worktree boundary is used.
enum WorkspaceRootResolver {
    private static let explicitRootKeys = [
        "CLAUDE_PROJECT_DIR", "CODEX_WORKSPACE_ROOT", "GEMINI_PROJECT_DIR",
        "QWEN_PROJECT_DIR", "GROK_PROJECT_DIR", "KIMI_PROJECT_DIR",
        "VIBE_PROJECT_DIR",
    ]

    static func resolve(
        cwd: String?,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default
    ) -> String? {
        guard let cwd = normalizedAbsolute(cwd) else { return nil }

        for key in explicitRootKeys {
            guard let root = normalizedAbsolute(environment[key]), contains(root, cwd) else { continue }
            return root
        }

        var cursor = URL(fileURLWithPath: cwd, isDirectory: true).standardizedFileURL
        while true {
            if cursor.path != "/",
                fileManager.fileExists(atPath: cursor.appendingPathComponent(".git").path)
            {
                return cursor.path
            }
            let parent = cursor.deletingLastPathComponent()
            if parent.path == cursor.path { break }
            cursor = parent
        }
        return cwd
    }

    static func resolve(fromHookJSON data: Data, provider: String? = nil) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let canonical = provider.flatMap(AIProviderCatalog.canonicalID)
        // Antigravity invokes hooks with CWD set to ~/.gemini/config, so a
        // single declared workspace path takes precedence over CWD fallback.
        if canonical == "antigravity" {
            if let paths = object["workspacePaths"] as? [String] {
                guard paths.count == 1 else { return nil }
                return normalizedAbsolute(paths[0])
            }
            if object["conversationId"] != nil {
                return nil
            }
        }
        let rawCWD = object["cwd"] as? String
        if let cwd = normalizedAbsolute(rawCWD),
            let explicit = normalizedAbsolute(object["workspace_root"] as? String),
            contains(explicit, cwd)
        {
            return explicit
        }
        return resolve(cwd: rawCWD)
    }

    /// The filesystem root is rejected on purpose: "/" distinguishes nothing,
    /// and accepting it as a workspace root would make the correlation scorer
    /// treat every window as a possible match for this session.
    private static func normalizedAbsolute(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
            value.hasPrefix("/")
        else { return nil }
        let path = URL(fileURLWithPath: value).standardizedFileURL.path
        return path == "/" ? nil : path
    }

    private static func contains(_ root: String, _ child: String) -> Bool {
        if root == child { return true }
        return child.hasPrefix(root + "/")
    }
}
