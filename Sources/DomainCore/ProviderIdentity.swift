import Foundation

/// Verification depth of the local session-source path for a provider.
/// DomainCore-only mirror of source intent; SessionSourceKit owns the runtime readers.
public enum LocalSourceChannel: String, Equatable, Sendable {
    /// No local session files are claimed or read.
    case none
    /// Paths are declared but no reader is active / unverified.
    case declared
    /// Paths measured; turn semantics not yet verified.
    case paths
    /// Layout and turn semantics verified on a reference machine.
    case verified
}

/// Honest per-provider capability flags for installer, local source, and relay.
public struct ProviderChannels: Equatable, Sendable {
    /// Whether InstallerKit can auto-install/reconcile hooks for this provider.
    public var autoInstaller: Bool
    /// Declared depth of the local session-source channel.
    public var localSource: LocalSourceChannel
    /// Whether default hook/relay wiring must pass `--provider <id>`
    /// (false for claude-code default and OTel-path providers that do not require it).
    public var defaultRelayNeedsProviderFlag: Bool

    public init(
        autoInstaller: Bool,
        localSource: LocalSourceChannel,
        defaultRelayNeedsProviderFlag: Bool
    ) {
        self.autoInstaller = autoInstaller
        self.localSource = localSource
        self.defaultRelayNeedsProviderFlag = defaultRelayNeedsProviderFlag
    }
}

/// Canonical identity of the local agent client that owns a session. The
/// model vendor is descriptive; session state always comes from the client
/// lifecycle, never from polling a provider account or model API.
public struct ProviderDescriptor: Equatable, Sendable {
    public enum Coverage: String, Equatable, Sendable {
        case lifecycleHooks
        case turnCompletionOnly
        case externalEventsOnly
    }

    public enum IntegrationLevel: String, Equatable, Sendable {
        case automaticallyManaged
        case realClientTested
        case adapterAvailable
    }

    public let id: String
    public let displayName: String
    public let vendor: String
    public let coverage: Coverage
    public let integrationLevel: IntegrationLevel
    public let channels: ProviderChannels

    public init(
        id: String,
        displayName: String,
        vendor: String,
        coverage: Coverage,
        integrationLevel: IntegrationLevel = .adapterAvailable,
        channels: ProviderChannels = ProviderChannels(
            autoInstaller: false,
            localSource: .none,
            defaultRelayNeedsProviderFlag: true
        )
    ) {
        self.id = id
        self.displayName = displayName
        self.vendor = vendor
        self.coverage = coverage
        self.integrationLevel = integrationLevel
        self.channels = channels
    }
}

/// One client of the OpenCode family. Its data lives in
/// `~/.local/share/<directoryName>/<directoryName>.db`.
public struct OpenCodeFamilyMember: Equatable, Sendable {
    public let providerID: String
    public let directoryName: String

    public init(providerID: String, directoryName: String) {
        self.providerID = providerID
        self.directoryName = directoryName
    }

    public var databasePath: String { ".local/share/\(directoryName)/\(directoryName).db" }
}

public enum AIProviderCatalog {
    public static let all: [ProviderDescriptor] = [
        ProviderDescriptor(
            id: "claude-code",
            displayName: "Claude Code",
            vendor: "Anthropic",
            coverage: .lifecycleHooks,
            integrationLevel: .automaticallyManaged,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .verified,
                defaultRelayNeedsProviderFlag: false
            )
        ),
        ProviderDescriptor(
            id: "codex",
            displayName: "Codex",
            vendor: "OpenAI",
            coverage: .lifecycleHooks,
            integrationLevel: .realClientTested,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .verified,
                defaultRelayNeedsProviderFlag: false
            )
        ),
        ProviderDescriptor(
            id: "gemini-cli",
            displayName: "Gemini CLI",
            vendor: "Google",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "grok",
            displayName: "Grok",
            vendor: "xAI",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .paths,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "kimi-code",
            displayName: "Kimi Code",
            vendor: "Moonshot AI",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .paths,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "qwen-code",
            displayName: "Qwen Code",
            vendor: "Alibaba",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .paths,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "opencode",
            displayName: "OpenCode",
            vendor: "SST",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .paths,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "mimo-code",
            displayName: "MiMo Code",
            vendor: "Xiaomi",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .paths,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "muse-code",
            displayName: "Muse Code",
            vendor: "Meta",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .paths,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "cline",
            displayName: "Cline",
            vendor: "Cline Bot Inc.",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "kilo-code",
            displayName: "Kilo Code",
            vendor: "Kilo Code",
            coverage: .externalEventsOnly,
            channels: ProviderChannels(
                autoInstaller: false,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "droid",
            displayName: "Droid",
            vendor: "Factory",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "deepseek",
            displayName: "DeepSeek",
            vendor: "DeepSeek",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: false,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "glm",
            displayName: "GLM",
            vendor: "Zhipu AI",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: false,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "llama",
            displayName: "Llama",
            vendor: "Meta",
            coverage: .externalEventsOnly,
            channels: ProviderChannels(
                autoInstaller: false,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "mistral-vibe",
            displayName: "Mistral Vibe",
            vendor: "Mistral AI",
            coverage: .turnCompletionOnly,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .declared,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "cursor",
            displayName: "Cursor",
            vendor: "Anysphere",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .none,
                defaultRelayNeedsProviderFlag: true
            )
        ),
        ProviderDescriptor(
            id: "antigravity",
            displayName: "Antigravity",
            vendor: "Google",
            coverage: .lifecycleHooks,
            channels: ProviderChannels(
                autoInstaller: true,
                localSource: .paths,
                defaultRelayNeedsProviderFlag: true
            )
        ),
    ]

    private static let aliases: [String: String] = [
        "anthropic": "claude-code", "claude": "claude-code", "claude-code": "claude-code",
        "openai": "codex", "chatgpt": "codex", "codex": "codex",
        "google": "gemini-cli", "gemini": "gemini-cli", "gemini-cli": "gemini-cli",
        "xai": "grok", "grok": "grok", "grog": "grok",
        "moonshot": "kimi-code", "kimi": "kimi-code", "kimi-code": "kimi-code",
        "alibaba": "qwen-code", "qwen": "qwen-code", "gwen": "qwen-code", "qwen-code": "qwen-code",
        "deepseek": "deepseek", "deepseek-code": "deepseek", "deepseek-cli": "deepseek",
        "opencode": "opencode", "open-code": "opencode",
        "xiaomi": "mimo-code", "mimo": "mimo-code", "mimo-code": "mimo-code",
        "mimocode": "mimo-code",
        "muse": "muse-code", "muse-code": "muse-code", "musecode": "muse-code",
        "cline": "cline", "claude-dev": "cline",
        "kilo": "kilo-code", "kilo-code": "kilo-code", "kilocode": "kilo-code", "kilo code": "kilo-code",
        "droid": "droid", "factory": "droid",
        "zhipu": "glm", "zhipu-ai": "glm", "chatglm": "glm", "glm": "glm", "glm-code": "glm",
        "meta": "llama", "llama": "llama",
        "mistral": "mistral-vibe", "vibe": "mistral-vibe", "mistral-vibe": "mistral-vibe",
        "cursor": "cursor",
        "antigravity": "antigravity", "anti-gravity": "antigravity", "agy": "antigravity",
    ]

    /// Clients that share OpenCode's plugin event bus, and therefore AISM's
    /// OpenCode plugin bridge and its `StatusUnknown` producer contract.
    public static let openCodeFamily: [OpenCodeFamilyMember] = [
        OpenCodeFamilyMember(providerID: "opencode", directoryName: "opencode"),
        // Xiaomi's fork of OpenCode; plugin hooks and the session table were
        // checked against MiMo Code 0.1.15 on 2026-10-01.
        OpenCodeFamilyMember(providerID: "mimo-code", directoryName: "mimocode"),
    ]

    public static func openCodeFamilyMember(_ providerID: String) -> OpenCodeFamilyMember? {
        openCodeFamily.first { $0.providerID == providerID }
    }

    public static func isOpenCodeFamily(_ providerID: String) -> Bool {
        openCodeFamilyMember(providerID) != nil
    }

    public static func canonicalID(_ value: String) -> String? {
        aliases[value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
    }

    public static func descriptor(for value: String) -> ProviderDescriptor? {
        guard let id = canonicalID(value) else { return nil }
        return all.first { $0.id == id }
    }

    public static func displayName(for value: String) -> String {
        descriptor(for: value)?.displayName ?? value
    }
}
