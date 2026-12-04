import Foundation
import DomainCore

/// What a persisted boolean key actually contains. `bool(forKey:)` folds an
/// absent or malformed value into `false`; that is unsafe for a value whose
/// `false` permits unattended writes into provider configuration files.
public enum StoredFlag: Equatable, Sendable {
    case unrecorded
    case recorded(Bool)
    case unreadable
}

/// Minimal key-value backing so preference logic stays testable in memory.
/// Method names avoid clashing with UserDefaults' own overload set.
public protocol KeyValueStore: AnyObject {
    func string(forKey key: String) -> String?
    func setString(_ value: String?, forKey key: String)
    func bool(forKey key: String) -> Bool
    func setBool(_ value: Bool, forKey key: String)
    func storedFlag(forKey key: String) -> StoredFlag
}

extension KeyValueStore {
    public func storedFlag(forKey key: String) -> StoredFlag {
        .recorded(bool(forKey: key))
    }
}

/// Production backing over UserDefaults (standard domain of the app bundle).
public final class UserDefaultsKeyValueStore: KeyValueStore {
    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public func string(forKey key: String) -> String? { defaults.string(forKey: key) }
    public func setString(_ value: String?, forKey key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
    public func bool(forKey key: String) -> Bool { defaults.bool(forKey: key) }
    public func setBool(_ value: Bool, forKey key: String) { defaults.set(value, forKey: key) }

    public func storedFlag(forKey key: String) -> StoredFlag {
        StoredFlag.parse(defaults.object(forKey: key))
    }
}

extension StoredFlag {
    /// The one reading of a stored property-list value as a flag, shared by
    /// every backing so a file store and `UserDefaults` agree byte for byte.
    /// Absent is `.unrecorded`; anything that is neither a number nor one of
    /// the boolean spellings `defaults` accepts is `.unreadable`.
    public static func parse(_ object: Any?) -> StoredFlag {
        guard let object else { return .unrecorded }
        if let number = object as? NSNumber { return .recorded(number.boolValue) }
        if let text = object as? String {
            switch text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "1", "y", "yes", "t", "true": return .recorded(true)
            case "0", "n", "no", "f", "false": return .recorded(false)
            default: break
            }
        }
        return .unreadable
    }
}

/// A named preference suite that could not be opened. It deliberately does
/// not fall back to `.standard`: doing so would turn missing evidence into
/// permission and could also write a decision into the wrong domain.
public final class UnavailableKeyValueStore: KeyValueStore {
    public init() {}
    public func string(forKey key: String) -> String? { nil }
    public func setString(_ value: String?, forKey key: String) {}
    public func bool(forKey key: String) -> Bool { false }
    public func setBool(_ value: Bool, forKey key: String) {}
    public func storedFlag(forKey key: String) -> StoredFlag { .unreadable }
}

public enum PreferenceDomains {
    public static let appBundle = "de.yannik.AISessionMonitor"
    public static let commandLineToolLegacy = "aism"
}

/// Which UserDefaults instance actually addresses a preference domain.
///
/// `UserDefaults(suiteName:)` returns nil for the CALLING process' own bundle
/// identifier. The packaged app and the CLI it ships as
/// (`Contents/MacOS/AISessionMonitor` is the `aism` binary) both run with
/// `PreferenceDomains.appBundle` as their bundle identifier, so naming that
/// suite from inside the bundle yielded nil and every preference read became
/// `.unreadable` — provider setup then fail-closed on a machine whose user had
/// never opted out of anything. Only development binaries without a bundle
/// identifier ever saw the working path, which is why the bare-CLI tests
/// stayed green.
///
/// Both routes address the same CFPreferences domain: `.standard` in a process
/// whose bundle identifier is X, and `UserDefaults(suiteName: X)` from any
/// other process. Choosing between them by identity therefore keeps the app
/// domain shared across the bundled app, the bundled CLI, and a development
/// build, instead of splitting it.
public enum PreferenceDomainPolicy {
    public enum Resolution: Equatable, Sendable {
        /// The process already owns the target domain; `.standard` addresses it.
        case standardDomain
        /// A named suite. Fail-closed at the factory when it cannot be opened.
        case suite(String)
    }

    /// - Parameters:
    ///   - requested: An explicitly named suite (`--preferences-suite`), or nil
    ///     for the product's own domain.
    ///   - ownBundleIdentifier: `Bundle.main.bundleIdentifier` of the caller.
    ///   - productDomain: The domain of the running environment
    ///     (`EnvironmentPaths.preferencesDomain`). Defaults to the production
    ///     domain, so every existing caller keeps its byte-identical behaviour.
    ///
    /// An explicitly named suite is ALWAYS resolved as a suite, never folded
    /// into `.standard`. An isolated acceptance run that names an unusable
    /// domain (`NSGlobalDomain`, say) must keep failing closed rather than
    /// silently writing its decision into the machine's real domain.
    public static func resolve(
        requested: String?, ownBundleIdentifier: String?,
        productDomain: String = PreferenceDomains.appBundle
    ) -> Resolution {
        if let requested { return .suite(requested) }
        return ownBundleIdentifier == productDomain
            ? .standardDomain
            : .suite(productDomain)
    }
}

public enum ProviderSetupOptOutPersistenceError: LocalizedError, Equatable, Sendable {
    case recordingDomainRejectedWrite
    case unreadableRecordingDomain
    case unreadableLegacyDomain(index: Int)

    public var errorDescription: String? {
        switch self {
        case .recordingDomainRejectedWrite:
            return "The provider-setup decision could not be persisted in the app preference domain."
        case .unreadableRecordingDomain:
            return "The provider-setup decision in the app preference domain is unreadable."
        case .unreadableLegacyDomain(let index):
            return "The provider-setup decision in legacy preference domain \(index + 1) is unreadable."
        }
    }
}

/// How the hover-card usage section presents a provider's sessions.
///
/// `auto` (default): use the account mode the provider's own files declare
/// where they do. Without that evidence a subscription provider (Claude,
/// Codex) shows its reported quota or that none is available, and any other
/// provider its exact session tokens; a quota is never invented. `api` shows
/// the session's tokens; `subscription` is offered only to providers with a
/// subscription quota source (`SettingsModel.allowedUsageModes`).
public enum UsageAccountMode: String, CaseIterable, Sendable {
    case auto
    case subscription
    case api

    public var label: String {
        switch self {
        case .auto: return "Automatisch"
        case .subscription: return "Abo"
        case .api: return "API"
        }
    }
}

/// A preference store together with the facts a caller needs to report about
/// the domain it addresses. The app degrades to an unreadable store; the CLI
/// refuses the command outright. Both need to name the domain they tried.
public struct ResolvedSettingsStore {
    public let store: SettingsStore
    /// The domain that records decisions, for user-facing diagnostics.
    public let recordingDomainName: String
    /// False when the recording domain could not be opened at all. The store
    /// is then backed by `UnavailableKeyValueStore`, so every read is
    /// `.unreadable` and no decision can be written into a wrong domain.
    public let recordingDomainAvailable: Bool
    /// Names of the legacy opt-out domains, index-aligned with the store's
    /// legacy domains, so a caller can name every domain a revocation wrote.
    public let legacyDomainNames: [String]

    public init(
        store: SettingsStore, recordingDomainName: String,
        recordingDomainAvailable: Bool, legacyDomainNames: [String] = []
    ) {
        self.store = store
        self.recordingDomainName = recordingDomainName
        self.recordingDomainAvailable = recordingDomainAvailable
        self.legacyDomainNames = legacyDomainNames
    }
}

/// The app's persisted preferences. Login-start is intentionally absent:
/// SMAppService.mainApp.status is its single source of truth.
public struct SettingsStore {
    static let hotkeySpecKey = "de.yannik.AISessionMonitor.hotkeySpec"
    static let hotkeyDisabledKey = "de.yannik.AISessionMonitor.hotkeyDisabled"
    static let hidesUsageButtonKey = "de.yannik.AISessionMonitor.hidesUsageButton"
    static let onboardingCompletedKey = "de.yannik.AISessionMonitor.onboardingCompleted"
    static let onboardingStepKey = "de.yannik.AISessionMonitor.onboardingStep"
    static let providerSetupOptedOutKey = "de.yannik.AISessionMonitor.providerSetupOptedOut"
    static let providerSetupReofferDeclinedKey =
        "de.yannik.AISessionMonitor.providerSetupReofferDeclined"
    static let signalPresentationKey = "de.yannik.AISessionMonitor.signalPresentation"

    private let backing: KeyValueStore
    private let legacyOptOutDomains: [KeyValueStore?]

    public init(backing: KeyValueStore, legacyOptOutDomains: [KeyValueStore?] = []) {
        self.backing = backing
        self.legacyOptOutDomains = legacyOptOutDomains
    }

    /// nil means "use the default toggle" (⌥⌘M).
    public var hotkeySpec: String? {
        get { backing.string(forKey: Self.hotkeySpecKey) }
        nonmutating set { backing.setString(newValue, forKey: Self.hotkeySpecKey) }
    }

    public var hotkeyDisabled: Bool {
        get { backing.bool(forKey: Self.hotkeyDisabledKey) }
        nonmutating set { backing.setBool(newValue, forKey: Self.hotkeyDisabledKey) }
    }

    /// Hides the usage gauge (usage limits) in the panel header. Stored as the
    /// negative so a missing key keeps the button, the shipped default.
    public var hidesUsageButton: Bool {
        get { backing.bool(forKey: Self.hidesUsageButtonKey) }
        nonmutating set { backing.setBool(newValue, forKey: Self.hidesUsageButtonKey) }
    }

    /// Set only after the user explicitly finishes the first-run checklist.
    public var onboardingCompleted: Bool {
        get { backing.bool(forKey: Self.onboardingCompletedKey) }
        nonmutating set { backing.setBool(newValue, forKey: Self.onboardingCompletedKey) }
    }

    /// The last visible page of the three-page setup. The stored key is the
    /// one the old wizard used (`onboardingStep`): its values are migrated on
    /// read (`OnboardingStep.restoring`) and the format does not change. The
    /// old wizard's two skip flags are no longer read; the stored booleans stay
    /// in the user's defaults and are harmless.
    public var onboardingSetupStep: OnboardingStep {
        get { OnboardingStep.restoring(storedRaw: backing.string(forKey: Self.onboardingStepKey)) }
        nonmutating set { backing.setString(newValue.rawValue, forKey: Self.onboardingStepKey) }
    }

    /// True until first-run setup has asked for the integration consent: setup
    /// is not completed and has not passed the tools page. While it is true no
    /// unattended path may write to a provider (`ProviderSetupOptOutPolicy`).
    /// Completed installations are never pending, so nothing changes for them.
    public var integrationConsentPending: Bool {
        !onboardingCompleted && onboardingSetupStep != .features
    }

    /// Dots unless the user chose symbols. An unknown stored value falls back
    /// to dots, so a newer build's choice never breaks an older one.
    public var signalPresentation: SignalPresentation {
        get {
            backing.string(forKey: Self.signalPresentationKey)
                .flatMap(SignalPresentation.init(rawValue:)) ?? .dot
        }
        nonmutating set {
            backing.setString(newValue.rawValue, forKey: Self.signalPresentationKey)
        }
    }

    public var providerSetupOptOutEvidencePerDomain: [StoredFlag] {
        [backing.storedFlag(forKey: Self.providerSetupOptedOutKey)]
            + legacyOptOutDomains.map {
                $0?.storedFlag(forKey: Self.providerSetupOptedOutKey) ?? .unreadable
            }
    }

    public var providerSetupOptOutEvidence: StoredFlag {
        Self.unionOfOptOutEvidence(providerSetupOptOutEvidencePerDomain)
    }

    static func unionOfOptOutEvidence(_ evidence: [StoredFlag]) -> StoredFlag {
        var sawCleared = false
        var sawOptOut = false
        for entry in evidence {
            switch entry {
            case .unreadable: return .unreadable
            case .recorded(true): sawOptOut = true
            case .recorded(false): sawCleared = true
            case .unrecorded: continue
            }
        }
        if sawOptOut { return .recorded(true) }
        return sawCleared ? .recorded(false) : .unrecorded
    }

    /// Unattended writers use the fail-closed union of the app domain and all
    /// readable legacy domains. Any unreadable domain blocks the write.
    public var providerSetupOptedOut: Bool {
        switch providerSetupOptOutEvidence {
        case .unrecorded, .recorded(false): return false
        case .recorded(true), .unreadable: return true
        }
    }

    /// Records a new opt-out only in the canonical app domain, then verifies
    /// that it really persisted. Legacy domains are compatibility reads only.
    public func recordProviderSetupOptOut() throws {
        backing.setBool(true, forKey: Self.providerSetupOptedOutKey)
        guard backing.storedFlag(forKey: Self.providerSetupOptedOutKey) == .recorded(true)
        else { throw ProviderSetupOptOutPersistenceError.recordingDomainRejectedWrite }
    }

    /// Preflights the attended revocation. An explicit install may clear only
    /// values it can interpret; it never overwrites an unreadable legacy value.
    public func validateProviderSetupOptOutRevocation() throws {
        if backing.storedFlag(forKey: Self.providerSetupOptedOutKey) == .unreadable {
            throw ProviderSetupOptOutPersistenceError.unreadableRecordingDomain
        }
        for (index, domain) in legacyOptOutDomains.enumerated() {
            guard let domain,
                domain.storedFlag(forKey: Self.providerSetupOptedOutKey) != .unreadable
            else {
                throw ProviderSetupOptOutPersistenceError.unreadableLegacyDomain(index: index)
            }
        }
    }

    /// Dedicated throwing withdrawal used only by attended install actions.
    /// Existing readable `true` values are rewritten as `false`; absent legacy
    /// keys stay absent, so this is not a migration. Returns the indices of
    /// the legacy domains it rewrote.
    @discardableResult
    public func revokeProviderSetupOptOut() throws -> [Int] {
        try validateProviderSetupOptOutRevocation()
        backing.setBool(false, forKey: Self.providerSetupOptedOutKey)
        var rewritten: [Int] = []
        for (index, domain) in legacyOptOutDomains.enumerated() {
            guard let domain,
                domain.storedFlag(forKey: Self.providerSetupOptedOutKey) == .recorded(true)
            else { continue }
            domain.setBool(false, forKey: Self.providerSetupOptedOutKey)
            rewritten.append(index)
        }
        return rewritten
    }

    /// The user was offered the integration again and said no. Separate from
    /// the opt-out itself so the app can tell "not asked yet" from "asked and
    /// declined", and never ask twice.
    public var providerSetupReofferDeclined: Bool {
        get { backing.bool(forKey: Self.providerSetupReofferDeclinedKey) }
        nonmutating set {
            backing.setBool(newValue, forKey: Self.providerSetupReofferDeclinedKey)
        }
    }

    /// The hotkey the app should register right now: nil when disabled,
    /// the parsed stored spec when valid, else the default. A corrupt stored
    /// spec never breaks the app; it degrades to the default binding.
    ///
    /// - Parameter defaultEnabled: `EnvironmentPaths.hotkeyEnabledByDefault`.
    ///   False (development, test) registers no chord until the user records
    ///   one in that environment's own domain, so a development instance
    ///   never competes with the installed app for the default binding.
    public func effectiveHotkey(defaultEnabled: Bool = true) -> HotkeyConfig? {
        if hotkeyDisabled { return nil }
        guard let spec = hotkeySpec else { return defaultEnabled ? .defaultToggle : nil }
        return (try? HotkeyConfig.parse(spec)) ?? (defaultEnabled ? .defaultToggle : nil)
    }

    /// Per-provider account mode for the hover-card usage section. One key per provider
    /// catalog id; absent keys read as `.auto`. UserDefaults-backed, so a new
    /// provider or a fresh install needs no migration.
    static func usageAccountModeKey(_ providerID: String) -> String {
        "de.yannik.AISessionMonitor.usageAccountMode." + providerID
    }

    public func usageAccountMode(for providerID: String) -> UsageAccountMode {
        guard let raw = backing.string(forKey: Self.usageAccountModeKey(providerID)),
            let mode = UsageAccountMode(rawValue: raw)
        else { return .auto }
        return mode
    }

    public func setUsageAccountMode(_ mode: UsageAccountMode, for providerID: String) {
        backing.setString(mode.rawValue, forKey: Self.usageAccountModeKey(providerID))
    }

    /// The mode of one account instance (plan P8). The key comes from the
    /// descriptor (`UsageAccountDescriptor.usageModeProviderKey(for:)`), so
    /// instance 1 of the Claude account reads the existing
    /// `usageAccountMode.claude-code` key and instance n reads
    /// `usageAccountMode.claude-code@<n>`. An account without a client has
    /// no mode and reads `.auto`.
    public func usageAccountMode(
        for descriptor: UsageAccountDescriptor, instance: AccountInstanceID
    ) -> UsageAccountMode {
        guard let key = descriptor.usageModeProviderKey(for: instance) else { return .auto }
        return usageAccountMode(for: key)
    }

    /// Returns false, and writes nothing, for an account without a client
    /// or an instance of another account.
    @discardableResult
    public func setUsageAccountMode(
        _ mode: UsageAccountMode, for descriptor: UsageAccountDescriptor,
        instance: AccountInstanceID
    ) -> Bool {
        guard let key = descriptor.usageModeProviderKey(for: instance) else { return false }
        setUsageAccountMode(mode, for: key)
        return true
    }

    // MARK: Account instances

    /// The registry of further account instances (ADR-021 A2, plan P8), a
    /// versioned JSON document in one preference key. No key means only
    /// instance 1 of every provider, exactly the state before P8.
    static let accountInstancesKey = "de.yannik.AISessionMonitor.accountInstances"

    /// Fails closed: a corrupt document or a version this build does not
    /// know reads as "no further instances", and the stored bytes stay
    /// untouched so a newer build can still read them.
    public var accountInstances: AccountInstanceRegistry {
        accountInstances(home: NSHomeDirectory())
    }

    /// Reads the instance registry using `home` to detect collisions with
    /// instance 1's default roots (`<home>/.claude`, `<home>/.codex`, etc.).
    public func accountInstances(home: String) -> AccountInstanceRegistry {
        guard let raw = backing.string(forKey: Self.accountInstancesKey) else {
            return .empty
        }
        return AccountInstanceRegistry.decode(raw, home: home) ?? .empty
    }

    /// Writes the registry (review P8a r2 finding 3, r3 findings A and B).
    /// Returns false and writes nothing when
    /// - the stored value is JSON this build cannot read: a newer version,
    ///   or a version-compatible document that fails the structural checks
    ///   (wrong shape, unknown enum value, instance 1 inside, duplicate
    ///   instance, no version). Such bytes may still mean something to
    ///   another build, so they stay;
    /// - the merged document would itself be unreadable (instance 1 inside
    ///   or a duplicate instance): the writer never stores what its reader
    ///   rejects;
    /// - (review P8a r4, finding 1) any record of the caller's registry
    ///   would not survive the reader's record checks on the merged
    ///   document: a catalog-inconsistent record, or a root that collides
    ///   with another record, including one the caller cannot see because
    ///   the reader already dropped it. Writing it would store an account
    ///   the caller never gets back.
    /// Records the reader dropped (catalog or root checks) whose instance is
    /// not in the new registry are written back unchanged, so a
    /// read-modify-write never erases what the reader could not see. Only
    /// an absent key or a value that is not JSON at all is overwritten.
    @discardableResult
    public func setAccountInstances(
        _ registry: AccountInstanceRegistry, home: String = NSHomeDirectory()
    ) -> Bool {
        setAccountInstances(registry, encoder: AccountInstanceRegistry.makeEncoder(), home: home)
    }

    /// The seam for the encoder (review P8a r5, finding 3): an encoder that
    /// fails refuses the write instead of storing an empty document.
    func setAccountInstances(
        _ registry: AccountInstanceRegistry, encoder: JSONEncoder,
        home: String = NSHomeDirectory()
    ) -> Bool {
        var merged = registry
        if let raw = backing.string(forKey: Self.accountInstancesKey),
            AccountInstanceRegistry.isJSON(raw)
        {
            guard let structural = AccountInstanceRegistry.decodeStructure(raw) else {
                return false
            }
            let kept = Set(AccountInstanceRegistry.validRecords(of: structural, home: home).map(\.instance))
            let incoming = Set(registry.instances.map(\.instance))
            let invisible = structural.instances.filter {
                !kept.contains($0.instance) && !incoming.contains($0.instance)
            }
            merged.instances += invisible
        }
        guard let encoded = merged.encoded(using: encoder),
            let structural = AccountInstanceRegistry.decodeStructure(encoded)
        else { return false }
        let surviving = Set(AccountInstanceRegistry.validRecords(of: structural, home: home).map(\.instance))
        guard registry.instances.allSatisfy({ surviving.contains($0.instance) }) else { return false }
        backing.setString(encoded, forKey: Self.accountInstancesKey)
        return true
    }
}

/// One further account instance the user created or adopted (plan P8).
/// Instance 1 is never recorded here. The root path is the one setting
/// that may name a user directory; it stays in preferences and never
/// enters logs, diagnostics or the wire.
public struct AccountInstanceRecord: Equatable, Sendable, Codable {
    public enum Origin: String, Sendable, Codable {
        /// AISM created the root inside its own container.
        case createdByAISM
        /// The user pointed AISM at a directory that already existed.
        case adopted
    }

    /// Maximum character length of a user-entered account label.
    public static let maxLabelLength = 48
    /// Container directory name under Application Support for AISM-managed roots.
    public static let managedRootsDirectoryName = "account-roots"

    public let instance: AccountInstanceID
    public var label: String
    public var rootPath: String?
    public let origin: Origin

    public init(instance: AccountInstanceID, label: String, rootPath: String?, origin: Origin) {
        self.instance = instance
        self.label = label
        self.rootPath = rootPath
        self.origin = origin
    }

    /// Trims whitespace, rejects empty labels, labels longer than
    /// `maxLabelLength`, and any Unicode control characters.
    public static func sanitizedLabel(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLabelLength,
            trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return trimmed
    }

    /// The AISM-managed root directory for one added sign-in instance:
    /// `<appSupport>/account-roots/<instance.rawValue>`.
    public static func managedRootURL(
        for instance: AccountInstanceID,
        applicationSupport: URL
    ) -> URL {
        applicationSupport
            .appendingPathComponent(managedRootsDirectoryName, isDirectory: true)
            .appendingPathComponent(instance.rawValue, isDirectory: true)
    }

    /// Instance 1's default config directory under `home` for sign-in-root providers.
    public static func defaultRootPath(
        for provider: String, home: String = NSHomeDirectory()
    ) -> String? {
        let homeURL = URL(fileURLWithPath: home, isDirectory: true)
        switch provider {
        case "claude": return homeURL.appendingPathComponent(".claude").path
        case "codex": return homeURL.appendingPathComponent(".codex").path
        case "grok": return homeURL.appendingPathComponent(".grok").path
        case "mimo": return homeURL.appendingPathComponent(".config/mimocode").path
        default: return nil
        }
    }

    /// Whether the record agrees with the catalog (review P8a r1, finding
    /// 2; P8b label sanitization): the provider is a catalog account that
    /// allows further instances, the label is bounded and free of control
    /// characters, a sign-in-root provider has an absolute root without
    /// `..` components, and a key-only provider has none.
    public var isConsistentWithCatalog: Bool {
        guard Self.sanitizedLabel(label) != nil,
            let descriptor = UsageAccountCatalog.descriptor(id: instance.provider)
        else { return false }
        switch descriptor.instanceSupport {
        case .unsupported:
            return false
        case .keyOnly:
            return rootPath == nil
        case .signInRoot:
            guard let rootPath else { return false }
            return Self.isAcceptableRoot(rootPath)
        }
    }

    /// True only for an AISM-created root stored directly inside the
    /// `account-roots/<instance.rawValue>` container. Adopted roots and
    /// arbitrary paths outside that container are never removable by AISM.
    public var isRootRemovable: Bool {
        guard origin == .createdByAISM, let rootPath, Self.isAcceptableRoot(rootPath) else {
            return false
        }
        let standardized = URL(fileURLWithPath: rootPath).standardizedFileURL
        let parent = standardized.deletingLastPathComponent()
        return standardized.lastPathComponent == instance.rawValue
            && parent.lastPathComponent == Self.managedRootsDirectoryName
    }

    /// True only when `isRootRemovable` holds, `rootPath` is not a symlink or
    /// non-directory on disk, and its canonical parent matches
    /// `<applicationSupport>/account-roots`.
    public func isRootRemovable(in applicationSupport: URL?) -> Bool {
        guard isRootRemovable, let rootPath else { return false }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: rootPath),
            attributes[.type] as? FileAttributeType != .typeDirectory
        {
            return false
        }
        guard let applicationSupport else { return false }
        let expectedParent =
            applicationSupport
            .appendingPathComponent(Self.managedRootsDirectoryName, isDirectory: true)
            .path
        let actualParent =
            URL(fileURLWithPath: rootPath)
            .deletingLastPathComponent()
            .path
        return Self.normalizedRootForCollision(actualParent)
            == Self.normalizedRootForCollision(expectedParent)
    }

    /// Standardizes the path, resolves symlinks, trims trailing slashes, and
    /// case-folds for APFS case-insensitivity.
    static func normalizedRootForCollision(_ path: String) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
        var normalized = Substring(resolved)
        while normalized.count > 1, normalized.hasSuffix("/") { normalized.removeLast() }
        return String(normalized).lowercased()
    }

    /// Provider plus canonicalized root (symlinks resolved, standardized,
    /// APFS case-folded), nil without a root.
    var rootCollisionKey: String? {
        guard let rootPath else { return nil }
        return instance.provider + "\u{0}" + Self.normalizedRootForCollision(rootPath)
    }

    /// True when this record's root resolves to instance 1's default root
    /// (`~/.claude`, `~/.codex`, `~/.grok`, `~/.config/mimocode`).
    public func collidesWithDefaultRoot(home: String = NSHomeDirectory()) -> Bool {
        guard let rootPath,
            let defaultRoot = Self.defaultRootPath(for: instance.provider, home: home)
        else { return false }
        return Self.normalizedRootForCollision(rootPath)
            == Self.normalizedRootForCollision(defaultRoot)
    }

    static func isAcceptableRoot(_ path: String) -> Bool {
        path.hasPrefix("/") && path.count > 1
            && !path.split(separator: "/", omittingEmptySubsequences: false).contains("..")
    }
}

/// The stored shape of the instance registry. `version` is the only field
/// a future build may bump; a higher version than `current` is unreadable
/// by design.
public struct AccountInstanceRegistry: Equatable, Sendable, Codable {
    public static let currentVersion = 1
    public static let empty = AccountInstanceRegistry(instances: [])

    public let version: Int
    public var instances: [AccountInstanceRecord]

    public init(instances: [AccountInstanceRecord]) {
        self.version = Self.currentVersion
        self.instances = instances
    }

    /// Nil for anything but a well-formed document of a known version with
    /// further instances only (number >= 2) and no duplicate instance.
    /// Inside such a document every record is then checked against the
    /// catalog (review P8a r1, finding 2) and an invalid record is dropped
    /// on read, alone, so one bad entry never hides the others. The stored
    /// bytes are not rewritten.
    static func decode(
        _ raw: String, home: String = NSHomeDirectory()
    ) -> AccountInstanceRegistry? {
        guard var decoded = decodeStructure(raw) else { return nil }
        decoded.instances = validRecords(of: decoded, home: home)
        return decoded
    }

    /// The structural checks alone: JSON of this shape, a known version,
    /// no instance 1, no duplicate instance. Nil means nothing can read it.
    /// An unknown `origin` value makes the whole document unreadable on
    /// purpose (fail-closed, bytes kept, review P8a r4 finding 4); whether
    /// such a record should instead be dropped on its own is a P8b decision.
    static func decodeStructure(_ raw: String) -> AccountInstanceRegistry? {
        guard let data = raw.data(using: .utf8),
            let decoded = try? JSONDecoder().decode(AccountInstanceRegistry.self, from: data),
            decoded.version <= currentVersion, decoded.version >= 1,
            decoded.instances.allSatisfy({ !$0.instance.isFirst }),
            Set(decoded.instances.map(\.instance)).count == decoded.instances.count
        else { return nil }
        return decoded
    }

    /// Whether the stored value is JSON at all. Anything that is may belong
    /// to another build and is never overwritten by a write that cannot
    /// read it (review P8a r3, finding B).
    static func isJSON(_ raw: String) -> Bool {
        guard let data = raw.data(using: .utf8) else { return false }
        return (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) != nil
    }

    /// The records the reader keeps: each consistent with the catalog, not
    /// colliding with instance 1's default root, and no two records of one
    /// provider sharing a canonicalized root. Both sides of a record-vs-record
    /// collision are dropped, since neither can be trusted.
    public static func validRecords(
        of registry: AccountInstanceRegistry,
        home: String = NSHomeDirectory()
    ) -> [AccountInstanceRecord] {
        let consistent = registry.instances.filter {
            $0.isConsistentWithCatalog && !$0.collidesWithDefaultRoot(home: home)
        }
        var owners: [String: Int] = [:]
        for record in consistent {
            guard let key = record.rootCollisionKey else { continue }
            owners[key, default: 0] += 1
        }
        return consistent.filter { record in
            if let rootPath = record.rootPath,
                let attributes = try? FileManager.default.attributesOfItem(atPath: rootPath),
                attributes[.type] as? FileAttributeType != .typeDirectory
            {
                return false
            }
            guard let key = record.rootCollisionKey else { return true }
            return owners[key] == 1
        }
    }

    static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Nil when encoding fails (review P8a r5, finding 3): the writer then
    /// refuses instead of storing an empty document over records the
    /// reader could not see. A struct of strings and ints does not fail
    /// with Foundation's encoder; the seam exists for the test.
    func encoded(using encoder: JSONEncoder = makeEncoder()) -> String? {
        guard let data = try? encoder.encode(self) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// The instances of one provider, in instance order.
    public func instances(of provider: String) -> [AccountInstanceRecord] {
        instances.filter { $0.instance.provider == provider }
            .sorted { $0.instance.number < $1.instance.number }
    }
}

extension SettingsStore {
    /// Opens a named CFPreferences suite. Production default for `persisted`.
    public static func userDefaultsSuite(_ name: String) -> KeyValueStore? {
        UserDefaults(suiteName: name).map(UserDefaultsKeyValueStore.init(defaults:))
    }

    /// The single place that turns "which domain" into "which store".
    ///
    /// The app and the CLI ship in one binary and must agree byte for byte on
    /// the domain a decision lands in; building this twice is what let the
    /// bundled build address a domain Foundation refuses. `defaults` and
    /// `standardDefaults` are injectable so the resolution rules stay testable
    /// without writing into the machine's real preferences.
    ///
    /// - Parameters:
    ///   - requestedSuite: `--preferences-suite`, or nil for the product domain.
    ///     A name `PreferenceSandbox.isAllowedSuiteName` refuses yields an
    ///     unavailable store without opening anything.
    ///   - legacySuite: An explicit stand-in for the legacy CLI domain. When
    ///     nil and a suite was requested, NO legacy domain is consulted: an
    ///     isolated run must not read the machine's real opt-out. It must be a
    ///     sandbox name and needs `requestedSuite`; otherwise the store is
    ///     unavailable, because the run would record into the real domain.
    ///   - requestedFile: `--preferences-file`. A plist file outside
    ///     CFPreferences; cfprefsd ignores `HOME`, so a suite always lands in
    ///     `~/Library/Preferences`, and a file does not. A file never falls
    ///     back to any domain, and naming it together with a suite, or naming
    ///     a file `PreferenceSandbox.isAllowedPreferencesFile` refuses, fails
    ///     closed.
    ///   - legacyFile: `--legacy-preferences-file`, the file stand-in for the
    ///     legacy CLI domain. Without it a file run consults no legacy domain.
    ///   - ownBundleIdentifier: `Bundle.main.bundleIdentifier` of the caller.
    ///   - productDomain: The domain of the running environment
    ///     (`EnvironmentPaths.preferencesDomain`); the production domain by
    ///     default. Chosen by the environment, not by the caller's flags, so
    ///     it stays exempt from the sandbox-name check like the default was.
    ///   - legacyDomain: The legacy CLI domain unioned for the opt-out when no
    ///     suite is requested (`EnvironmentPaths.legacyPreferencesDomain`).
    ///     Nil consults no legacy domain; only production has one.
    ///   - unbundledPreferencesFile: `EnvironmentPaths.unbundledPreferencesFile`.
    ///     When no preference flag is given and the caller does not own
    ///     `productDomain` (no bundle identifier, or a foreign one), the store
    ///     records into this plist file and opens no cfprefsd domain at all:
    ///     cfprefsd ignores `HOME`, so a suite would land in the real
    ///     `~/Library/Preferences`. Nil (production) keeps the suite path.
    public static func persisted(
        requestedSuite: String?,
        legacySuite: String?,
        requestedFile: URL? = nil,
        legacyFile: URL? = nil,
        ownBundleIdentifier: String?,
        productDomain: String = PreferenceDomains.appBundle,
        legacyDomain: String? = PreferenceDomains.commandLineToolLegacy,
        unbundledPreferencesFile: URL? = nil,
        defaults: (String) -> KeyValueStore? = SettingsStore.userDefaultsSuite,
        standardDefaults: () -> KeyValueStore = { UserDefaultsKeyValueStore() }
    ) -> ResolvedSettingsStore {
        if requestedFile != nil || legacyFile != nil {
            return persistedInFiles(
                requestedFile: requestedFile, legacyFile: legacyFile,
                conflictsWithSuite: requestedSuite != nil || legacySuite != nil)
        }
        if requestedSuite == nil, legacySuite == nil, let unbundledPreferencesFile,
            PreferenceDomainPolicy.resolve(
                requested: nil, ownBundleIdentifier: ownBundleIdentifier,
                productDomain: productDomain) != .standardDomain
        {
            return persistedInFiles(
                requestedFile: unbundledPreferencesFile, legacyFile: nil, conflictsWithSuite: false)
        }
        // An explicitly named suite must be a sandbox suite, checked before
        // anything opens it; a legacy suite needs a recording suite, or the
        // run would record into the real domain. The domains chosen below
        // without a name from the caller stay exempt.
        if let requestedSuite, !PreferenceSandbox.isAllowedSuiteName(requestedSuite) {
            return unavailable(recordingDomainName: requestedSuite)
        }
        if let legacySuite {
            guard requestedSuite != nil, PreferenceSandbox.isAllowedSuiteName(legacySuite) else {
                return unavailable(recordingDomainName: requestedSuite ?? "(no preferences suite)")
            }
        }
        let resolution = PreferenceDomainPolicy.resolve(
            requested: requestedSuite, ownBundleIdentifier: ownBundleIdentifier,
            productDomain: productDomain)
        let recordingDomainName: String
        let recording: KeyValueStore?
        switch resolution {
        case .standardDomain:
            recordingDomainName = productDomain
            recording = standardDefaults()
        case .suite(let name):
            recordingDomainName = name
            recording = defaults(name)
        }

        let legacyDomainNames: [String]
        if let legacySuite {
            legacyDomainNames = [legacySuite]
        } else if requestedSuite != nil {
            legacyDomainNames = []
        } else {
            legacyDomainNames = legacyDomain.map { [$0] } ?? []
        }
        let legacyDomains = legacyDomainNames.map(defaults)

        let store = SettingsStore(
            backing: recording ?? UnavailableKeyValueStore(),
            legacyOptOutDomains: legacyDomains)
        return ResolvedSettingsStore(
            store: store,
            recordingDomainName: recordingDomainName,
            recordingDomainAvailable: recording != nil,
            legacyDomainNames: legacyDomainNames)
    }

    /// File-backed resolution. A legacy file without a recording file, any mix
    /// with a suite, or a file `PreferenceSandbox` refuses (one cfprefsd owns)
    /// is not a configuration anyone can mean: the store is unavailable, so
    /// every read is `.unreadable` and nothing is written.
    private static func persistedInFiles(
        requestedFile: URL?, legacyFile: URL?, conflictsWithSuite: Bool
    ) -> ResolvedSettingsStore {
        guard let requestedFile, !conflictsWithSuite,
            PreferenceSandbox.isAllowedPreferencesFile(requestedFile),
            legacyFile.map({ PreferenceSandbox.isAllowedPreferencesFile($0) }) ?? true
        else {
            return unavailable(recordingDomainName: requestedFile?.path ?? "(no preferences file)")
        }
        let legacyFiles = legacyFile.map { [$0] } ?? []
        let store = SettingsStore(
            backing: PlistFileKeyValueStore(url: requestedFile),
            legacyOptOutDomains: legacyFiles.map { PlistFileKeyValueStore(url: $0) as KeyValueStore? })
        return ResolvedSettingsStore(
            store: store,
            recordingDomainName: requestedFile.path,
            recordingDomainAvailable: true,
            legacyDomainNames: legacyFiles.map(\.path))
    }

    /// A store that reads `.unreadable` everywhere and writes nothing.
    private static func unavailable(recordingDomainName: String) -> ResolvedSettingsStore {
        ResolvedSettingsStore(
            store: SettingsStore(backing: UnavailableKeyValueStore()),
            recordingDomainName: recordingDomainName,
            recordingDomainAvailable: false,
            legacyDomainNames: [])
    }
}
