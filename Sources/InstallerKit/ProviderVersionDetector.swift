import Darwin
import Foundation

private final class BoundedProbeOutput: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var storage = Data()
    private var exceededLimit = false

    init(limit: Int) {
        self.limit = limit
    }

    func append(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }

        let remaining = max(0, limit + 1 - storage.count)
        if remaining > 0 {
            storage.append(data.prefix(remaining))
        }
        if storage.count > limit || data.count > remaining {
            exceededLimit = true
        }
    }

    func snapshot() -> (data: Data, exceededLimit: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (storage, exceededLimit)
    }
}

public enum ProviderVersionDetector {
    public static func detectAll() -> [String: String] {
        var result: [String: String] = [:]
        let providers = Set(ProviderIntegrationManager.supportedProviders)
            .union(cliCommands.keys)
        for provider in providers.sorted() {
            if let version = detect(provider: provider) {
                result[provider] = version
            }
        }
        return result
    }

    public static func detect(provider: String) -> String? {
        guard let command = cliCommands[provider] else { return nil }
        guard let executable = executablePath(named: command) else { return nil }
        return version(executablePath: executable, command: command)
    }

    /// Command presence is independent of whether a version probe succeeds.
    static let cliCommands: [String: String] = [
        "claude-code": "claude", "codex": "codex", "gemini-cli": "gemini",
        "grok": "grok", "kimi-code": "kimi", "qwen-code": "qwen",
        "opencode": "opencode", "droid": "droid", "cline": "cline",
        "mimo-code": "mimo", "muse-code": "muse",
        "cursor": "cursor", "antigravity": "agy",
        "mistral-vibe": "vibe", "kilo-code": "kilo",
    ]

    /// Editor-extension footprints supplement CLI presence where available.
    public static let editorExtensionIdentifiers: [String: String] = [
        "cline": "saoudrizwan.claude-dev",
        "kilo-code": "kilocode.kilo-code",
    ]

    private static let editorExtensionRoots = [
        ".vscode/extensions", ".cursor/extensions", ".windsurf/extensions",
    ]

    /// Configuration evidence retained separately from client installation.
    /// A leftover configuration home does not prove that a client is present.
    public static let configHomeSignals: [String: [String]] = [
        "claude-code": [".claude"],
        "codex": [".codex"],
        "gemini-cli": [".gemini/settings.json"],
        "grok": [".grok"],
        "kimi-code": [".kimi-code"],
        "qwen-code": [".qwen/settings.json"],
        "opencode": [".config/opencode"],
        "mimo-code": [".config/mimocode"],
        "muse-code": [".config/muse"],
        "cursor": [".cursor"],
        "antigravity": [".gemini/antigravity", ".gemini/antigravity-ide", ".gemini/antigravity-cli"],
        "droid": [".factory/settings.json"],
        "cline": [".cline"],
        "mistral-vibe": [".vibe/config.toml"],
        "kilo-code": [".config/kilo"],
    ]

    /// Extra environment for one resolved command. Muse's launcher checks for
    /// an update on every invocation, including `--version`, and downloads in
    /// the background unless this is set. A version probe must not start that
    /// download. Other commands get nothing.
    public static func providerEnvironmentOverlay(command: String) -> [String: String] {
        command == "muse" ? ["MUSE_NO_AUTO_UPDATE": "1"] : [:]
    }

    /// Detects executable or editor-extension presence without launching a client.
    /// Configuration alone and presence alone never imply observable sessions.
    public static func isClientDetected(
        provider: String,
        home: URL = FileManager.default.homeDirectoryForCurrentUser,
        executableLookup: (String) -> String? = { executablePath(named: $0) }
    ) -> Bool {
        if let command = cliCommands[provider], executableLookup(command) != nil { return true }
        guard let identifier = editorExtensionIdentifiers[provider] else { return false }
        for root in editorExtensionRoots {
            let directory = home.appendingPathComponent(root)
            guard isRealDirectory(directory),
                let contents = try? FileManager.default.contentsOfDirectory(
                    at: directory, includingPropertiesForKeys: nil,
                    options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles])
            else { continue }
            if contents.contains(where: {
                isRealDirectory($0) && matchesExtension($0.lastPathComponent, identifier: identifier)
            }) {
                return true
            }
        }
        return false
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return false
        }
        return attributes[.type] as? FileAttributeType == .typeDirectory
    }

    private static func matchesExtension(_ name: String, identifier: String) -> Bool {
        if name == identifier { return true }
        guard name.hasPrefix(identifier + "-") else { return false }
        var version = String(name.dropFirst(identifier.count + 1))
        let targets = [
            "darwin-arm64", "darwin-x64", "linux-arm64", "linux-armhf", "linux-x64",
            "alpine-arm64", "alpine-x64", "win32-arm64", "win32-ia32", "win32-x64", "web",
        ]
        if let target = targets.first(where: { version.hasSuffix("-" + $0) }) {
            version.removeLast(target.count + 1)
        }
        // Stable numeric SemVer only in this bounded footprint detector.
        // Prerelease/build footprints remain unsupported pending installation evidence.
        let number = "(?:0|[1-9][0-9]*)"
        let pattern = "^" + number + "\\." + number + "\\." + number + "$"
        return version.range(of: pattern, options: .regularExpression) != nil
    }

    /// Runs a discovered provider executable under the same constrained
    /// environment a Finder-launched app sees. npm-installed CLIs commonly use
    /// `#!/usr/bin/env node`; finding the CLI is insufficient unless its runtime
    /// can also be resolved. A failed launch must never turn stderr into a
    /// provider version.
    static func version(
        executablePath: String,
        timeout: TimeInterval = 3,
        terminationGracePeriod: TimeInterval = 0.25,
        command: String? = nil
    ) -> String? {
        guard
            let result = runProbe(
                executablePath: executablePath, arguments: ["--version"],
                timeout: timeout, terminationGracePeriod: terminationGracePeriod,
                command: command),
            result.exitCode == 0,
            let version = String(data: result.stdout, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n").first.map(String.init),
            !version.isEmpty,
            version.unicodeScalars.allSatisfy({
                !CharacterSet.controlCharacters.contains($0)
            })
        else { return nil }
        return version
    }

    /// Exit status and bounded output of one completed probe. Version probes
    /// read stdout only; stderr is kept for status commands whose documented
    /// channel it is (`codex login status` answers on stderr).
    public struct ProbeResult: Equatable, Sendable {
        public let exitCode: Int32
        public let stdout: Data
        /// Empty when stderr exceeded the output limit.
        public let stderr: Data

        public init(exitCode: Int32, stdout: Data, stderr: Data = Data()) {
            self.exitCode = exitCode
            self.stdout = stdout
            self.stderr = stderr
        }
    }

    /// Runs a discovered provider executable with fixed arguments under the
    /// same constrained environment as the version probe. Nil when it cannot
    /// launch, times out, or writes more than `outputLimit` bytes.
    public static func runProbe(
        executablePath: String,
        arguments: [String],
        timeout: TimeInterval = 3,
        terminationGracePeriod: TimeInterval = 0.25,
        outputLimit: Int = 8_192,
        command: String? = nil,
        environmentOverlay: [String: String] = [:]
    ) -> ProbeResult? {
        // nosemgrep: aism-process-construction -- discovered provider CLI, fixed argv, constrained PATH via executionEnvironment, output bounded by outputLimit and timeout
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        // Own pipes only: concurrent tests that share `FileHandle.nullDevice`
        // for stderr have been observed to hang or drop probes under full-suite
        // load (version appears nil, never a real missing CLI).
        process.standardOutput = stdout
        process.standardError = stderr
        process.standardInput = FileHandle.nullDevice
        var environment = executionEnvironment(
            executablePath: executablePath, command: command)
        for (key, value) in environmentOverlay
        where key != "PATH" && !isBlockedChildEnvironmentKey(key) {
            environment[key] = value
        }
        process.environment = environment
        let completed = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in completed.signal() }
        let output = BoundedProbeOutput(limit: outputLimit)
        let errorOutput = BoundedProbeOutput(limit: outputLimit)
        let readers = DispatchGroup()

        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            drain(stdout.fileHandleForReading) { output.append($0) }
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global(qos: .utility).async {
            drain(stderr.fileHandleForReading) { errorOutput.append($0) }
            readers.leave()
        }

        do {
            try process.run()
        } catch {
            stdout.fileHandleForWriting.closeFile()
            stderr.fileHandleForWriting.closeFile()
            readers.wait()
            return nil
        }

        // `Process` transfers the child ends during launch. Closing the parent
        // copies is required for readers to observe EOF reliably.
        stdout.fileHandleForWriting.closeFile()
        stderr.fileHandleForWriting.closeFile()

        if completed.wait(timeout: .now() + max(0, timeout)) == .timedOut {
            if process.isRunning {
                process.terminate()
            }
            if completed.wait(
                timeout: .now() + max(0, terminationGracePeriod)
            ) == .timedOut, process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
            process.waitUntilExit()
            readers.wait()
            return nil
        }

        process.waitUntilExit()
        readers.wait()
        let captured = output.snapshot()
        guard !captured.exceededLimit else { return nil }
        let capturedError = errorOutput.snapshot()
        return ProbeResult(
            exitCode: process.terminationStatus, stdout: captured.data,
            stderr: capturedError.exceededLimit ? Data() : capturedError.data)
    }

    private static func drain(
        _ handle: FileHandle,
        consume: (Data) -> Void = { _ in }
    ) {
        while let chunk = try? handle.read(upToCount: 4_096),
            !chunk.isEmpty
        {
            consume(chunk)
        }
    }

    /// Locations to search when `PATH` does not name them.
    ///
    /// An app launched from Finder or as a login item inherits the
    /// LaunchServices environment, whose `PATH` is `/usr/bin:/bin:/usr/sbin:/sbin`
    /// — and no provider CLI installs there. Measured on the reference machine:
    /// claude in `~/.local/bin`, codex in `~/.npm-global/bin`, grok in
    /// `~/.grok/bin`, kimi in `~/.kimi-code/bin`; none of them in the GUI PATH.
    /// Relying on `PATH` alone therefore means detecting nothing in exactly the
    /// way users actually start the app.
    ///
    /// Detection is a convenience (version display, "a provider appeared"), not
    /// the installation gate: reconcile keys off the provider's config
    /// directory, so a miss here delays nothing that matters.
    static let additionalSearchDirectories: [String] = [
        "/opt/homebrew/bin", "/usr/local/bin",
        ".local/bin", ".npm-global/bin", ".bun/bin", ".cargo/bin",
        ".grok/bin", ".kimi-code/bin", ".codex/bin", ".opencode/bin",
        ".mimocode/bin",
        ".volta/bin", ".yarn/bin",
    ]

    /// The vetted file a provider command resolves to, or nil. The provider's
    /// own install directory is searched first; a candidate must be a regular
    /// file (after following symlinks) owned by the user or root, writable by
    /// nobody else, in directories nobody else can write to
    /// (`ExecutableResolutionPolicy`). Empty and relative `PATH` entries are
    /// ignored.
    public static func executablePath(named name: String) -> String? {
        ExecutableResolutionPolicy.resolve(
            command: name, order: searchOrder(for: name), currentUser: getuid(),
            facts: { ExecutableResolver.candidate(atPath: $0) })
    }

    /// The environment provider CLIs run with: the GUI process environment,
    /// with a `PATH` of the vetted executable's directory, the directory of the
    /// runtime a `#!/usr/bin/env <runtime>` script needs (npm CLIs use node)
    /// and the system directories. Shared user directories are not on it, so a
    /// helper the CLI starts cannot be shadowed from there.
    private static func isBlockedChildEnvironmentKey(_ key: String) -> Bool {
        key.hasPrefix("DYLD_")
            || key == "NODE_OPTIONS"
            || key == "BASH_ENV"
            || key == "PYTHONSTARTUP"
            || key == "RUBYOPT"
            || key == "PERL5OPT"
    }

    public static func executionEnvironment(
        executablePath: String,
        command: String? = nil
    ) -> [String: String] {
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !isBlockedChildEnvironmentKey(key)
        }
        let executableDirectory = URL(fileURLWithPath: executablePath)
            .deletingLastPathComponent().path
        var runtimeDirectories: [String] = []
        if let line = ExecutableResolver.shebangLine(atPath: executablePath),
            let runtime = ExecutableResolutionPolicy.envRuntime(fromShebang: line),
            let found = Self.executablePath(named: runtime)
        {
            runtimeDirectories.append(URL(fileURLWithPath: found).deletingLastPathComponent().path)
        }
        environment["PATH"] = ExecutableResolutionPolicy.childPath(
            executableDirectory: executableDirectory, runtimeDirectories: runtimeDirectories)
        if let command {
            for (key, value) in providerEnvironmentOverlay(command: command) {
                environment[key] = value
            }
        }
        return environment
    }

    static func searchOrder(for command: String) -> [String] {
        ExecutableResolutionPolicy.searchOrder(
            command: command,
            home: FileManager.default.homeDirectoryForCurrentUser.path,
            pathEntries: (ProcessInfo.processInfo.environment["PATH"] ?? "")
                .split(separator: ":", omittingEmptySubsequences: false).map(String.init),
            extraDirectories: additionalSearchDirectories)
    }
}
