/// One account of one provider, numbered (ADR-021 decision A2, plan P8).
///
/// Instance 1 is the account AISM has always had: it keeps the bare catalog
/// id everywhere (Keychain items, control ids, dictionaries). Instance `n`
/// (n >= 2) is `<id>@<n>`. `@` and `#` never occur in a catalog id, and an
/// instance name never passes through the session-id `split("#")` logic.
public struct AccountInstanceID: Hashable, Sendable, Codable {
    /// The catalog account id (`UsageAccountDescriptor.id`), not a client
    /// provider id.
    public let provider: String
    /// 1 for the existing account, 2 and up for further accounts.
    public let number: Int

    /// Nil for an empty provider, a provider containing `@` or `#`, or a
    /// number below 1.
    public init?(provider: String, number: Int) {
        guard number >= 1, Self.isValidProvider(provider) else { return nil }
        self.provider = provider
        self.number = number
    }

    /// The existing account of a provider. The argument is a catalog id
    /// (`UsageAccountDescriptor.id`): a compile-time constant that never
    /// contains `@` or `#` (`AccountInstanceIDTests`), so an invalid id here
    /// is a programming error, not runtime input, and traps instead of
    /// producing a name that could alias another instance.
    public static func first(_ provider: String) -> AccountInstanceID {
        guard let id = AccountInstanceID(provider: provider, number: 1) else {
            preconditionFailure("invalid catalog account id for an account instance")
        }
        return id
    }

    public var isFirst: Bool { number == 1 }

    /// The account name: the bare id for instance 1, `<id>@<n>` otherwise.
    /// This is the Keychain account name (before a slot suffix), the
    /// dictionary key and the control-id suffix of the instance.
    public var rawValue: String {
        isFirst ? provider : "\(provider)@\(number)"
    }

    /// Parses an account name. A bare id is instance 1; `<id>@1` is not a
    /// name this type produces and is rejected, as is anything with `#`.
    public init?(rawValue: String) {
        guard !rawValue.contains("#") else { return nil }
        let parts = rawValue.split(separator: "@", omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            self.init(provider: rawValue, number: 1)
        case 2:
            guard let number = Int(parts[1]), number >= 2,
                String(number) == parts[1]
            else { return nil }
            self.init(provider: String(parts[0]), number: number)
        default:
            return nil
        }
    }

    static func isValidProvider(_ provider: String) -> Bool {
        !provider.isEmpty && !provider.contains("@") && !provider.contains("#")
    }

    private enum CodingKeys: String, CodingKey { case provider, number }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let provider = try container.decode(String.self, forKey: .provider)
        let number = try container.decode(Int.self, forKey: .number)
        guard let id = AccountInstanceID(provider: provider, number: number) else {
            throw DecodingError.dataCorruptedError(
                forKey: .number, in: container,
                debugDescription: "invalid account instance")
        }
        self = id
    }
}

/// Whether, and how, a provider takes further accounts (ADR-021 A2).
///
/// P8b entry condition (review F3): nothing reads `rootVariable` or this
/// value to create or run an instance 2 until the per-root environment
/// overlay and the per-root credential-path resolution exist; until then
/// the catalog only records what was verified.
public enum UsageAccountInstanceSupport: Equatable, Sendable {
    /// Further sign-in instances: the client's config, status and data
    /// files relocate to the directory this variable names, as verified in
    /// an isolated home (B1 2026-10-10, docs/architecture/b1-account-root-
    /// isolation-2026-10.md). That is the whole claim: whether the sign-in
    /// token itself is stored per root is verified for no provider and
    /// stays a P8b entry condition.
    case signInRoot(variable: String, layout: UsageAccountRootLayout)
    /// Further key instances only: no root variable AISM uses.
    case keyOnly
    /// Only instance 1: no isolated run showed the root relocating (the
    /// variable is documented or inferred only), or the account has no
    /// method that could be repeated.
    case unsupported(reason: String)

    public var allowsFurtherInstances: Bool {
        if case .unsupported = self { return false }
        return true
    }

    /// The environment variable of a sign-in instance, nil otherwise.
    public var rootVariable: String? {
        if case .signInRoot(let variable, _) = self { return variable }
        return nil
    }
}

/// How a client lays out its files below the directory its root variable
/// names.
public enum UsageAccountRootLayout: Equatable, Sendable {
    /// The variable names the client directory itself (`$CODEX_HOME/auth.json`,
    /// `$CLAUDE_CONFIG_DIR/settings.json`, `$GROK_HOME/auth.json`).
    case direct
    /// The variable stands in for the home: the client creates its dot
    /// directory inside it (`$GEMINI_CLI_HOME/.gemini/...`).
    case homeShaped
}
