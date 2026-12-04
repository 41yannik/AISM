import Foundation
import DomainCore
import Security

/// Where API keys the user enters are kept. Only the Keychain implementation
/// ships; keys never enter preferences, logs or diagnostics (ADR-021).
///
/// Reads carry a policy (plan P2): every refresh reads `.noninteractive`, so
/// macOS never shows an authorization prompt on its own; only the explicit
/// „Zugriff erlauben …“ action reads `.interactive`. The policy lives here,
/// not at the call sites, so a new slot cannot forget it.
public protocol AccountSecretStore: Sendable {
    func read(_ itemName: String, policy: AccountSecretReadPolicy) -> AccountSecretRead
    func setSecret(_ value: String, for accountID: String) throws
    func removeSecret(for accountID: String) throws
}

public enum AccountSecretReadPolicy: Equatable, Sendable {
    /// Never shows a Keychain prompt. An item the Keychain will not hand
    /// over without asking reads `.inaccessible`.
    case noninteractive
    /// May show the system's authorization prompt. Only for the user's
    /// explicit authorization action.
    case interactive
}

/// One read, with missing and unreadable kept apart: a read that failed
/// never means the key is gone.
public enum AccountSecretRead: Equatable, Sendable {
    case value(String)
    /// `errSecItemNotFound`: no such item.
    case missing
    /// The item could not be read without asking the user, or the user
    /// declined (`errSecAuthFailed`, `errSecInteractionNotAllowed`,
    /// `errSecUserCanceled`), or the prompt could not be suppressed.
    case inaccessible
    /// Any other Keychain error, or data that is not a UTF-8 string.
    case failed(OSStatus)

    /// Statuses that mean "exists, but not handed over without the user".
    public static let inaccessibleStatuses: Set<OSStatus> = [
        errSecAuthFailed, errSecInteractionNotAllowed, errSecUserCanceled,
    ]

    public static func classify(_ status: OSStatus) -> AccountSecretRead? {
        if status == errSecItemNotFound { return .missing }
        if inaccessibleStatuses.contains(status) { return .inaccessible }
        return status == errSecSuccess ? nil : .failed(status)
    }
}

public extension AccountSecretStore {
    /// A noninteractive read as a value: nil when missing, a thrown error
    /// when the item is there but unreadable. For tests and simple callers.
    func secret(for accountID: String) throws -> String? {
        switch read(accountID, policy: .noninteractive) {
        case .value(let value): return value
        case .missing: return nil
        case .inaccessible: throw AccountSecretStoreError.inaccessible
        case .failed(let status): throw AccountSecretStoreError.keychain(status)
        }
    }
}

public enum AccountSecretStoreError: Error, Equatable {
    case keychain(OSStatus)
    case invalidValue
    case inaccessible
}

/// Generic-password items in the login keychain, one per account.
public struct KeychainSecretStore: AccountSecretStore {
    public static let service = "de.yannik.AISessionMonitor.accounts"

    /// One lock for every Keychain call of the process. The interaction
    /// switch a noninteractive read flips is process-wide across threads
    /// (P0 isolation run), so no other Keychain call of this process may
    /// run while it is off, and two reads must not interleave their
    /// save-and-restore of it.
    static let lock = NSLock()

    /// A disposable keychain file for the integration test; nil is the
    /// user's default search list, as in the shipped app.
    private let keychainPath: String?
    private let interaction: any KeychainInteraction.Type
    private let operations: KeychainOperations
    /// The `kSecAttrService` of every item this store touches. Production
    /// uses `Self.service`; a development or test instance names its own
    /// (`EnvironmentPaths.keychainService`), so it never reads or overwrites
    /// the installed app's keys.
    public let service: String

    /// Resolves the user's login keychain file (`~/Library/Keychains/login.keychain-db`,
    /// falling back to `login.keychain`) so Keychain queries stay scoped to the
    /// real login keychain even if another same-UID process redirects the default
    /// keychain (Security Lead 19). Returns nil when neither file exists (e.g.
    /// ephemeral CI home), falling back to the default search list.
    static func defaultLoginKeychainPath(
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        let keychainsDir = home.appendingPathComponent("Library/Keychains", isDirectory: true)
        for name in ["login.keychain-db", "login.keychain"] {
            let candidate = keychainsDir.appendingPathComponent(name).path
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: candidate, isDirectory: &isDirectory),
                !isDirectory.boolValue
            {
                return candidate
            }
        }
        return nil
    }

    /// - Parameter service: Explicit Keychain service (`KeychainSecretStore.service`
    ///   for production, `EnvironmentPaths.keychainService` for development or tests).
    public init(service: String) {
        keychainPath = Self.defaultLoginKeychainPath()
        interaction = LegacyKeychainInteraction.self
        operations = .system
        self.service = service
    }

    /// Reads and writes only the keychain file at `path`, and lets a test
    /// replace the interaction switch and the Security calls. Tests only.
    init(
        keychainPath: String?,
        interaction: any KeychainInteraction.Type = LegacyKeychainInteraction.self,
        service: String,
        operations: KeychainOperations = .system
    ) {
        self.keychainPath = keychainPath
        self.interaction = interaction
        self.operations = operations
        self.service = service
    }

    /// The attributes that identify one item: service plus the slot's
    /// item name (`AccountSecretSlot.itemName(for:)`). Exposed so a test can
    /// pin the names without touching a real keychain.
    static func itemAttributes(
        for itemName: String, service: String
    ) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: itemName,
        ]
    }

    /// `itemAttributes(for:service:)` with this store's service.
    func itemAttributes(for itemName: String) -> [String: Any] {
        Self.itemAttributes(for: itemName, service: service)
    }

    /// The item's attributes, scoped to the test keychain when one is set.
    /// Nil when that keychain cannot be opened. The caller holds `lock`.
    private func query(_ itemName: String) -> [String: Any]? {
        var query = itemAttributes(for: itemName)
        if let keychainPath {
            guard let keychain = interaction.open(keychainPath) else { return nil }
            query[kSecMatchSearchList as String] = [keychain]
            query[kSecUseKeychain as String] = keychain
        }
        return query
    }

    public func read(_ itemName: String, policy: AccountSecretReadPolicy) -> AccountSecretRead {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard var request = query(itemName) else { return .failed(errSecNoSuchKeychain) }
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status: OSStatus
        switch policy {
        case .interactive:
            status = SecItemCopyMatching(request as CFDictionary, &result)
        case .noninteractive:
            // Fail closed: without the switch the read could prompt.
            guard
                let read = withoutInteraction(
                    interaction,
                    {
                        SecItemCopyMatching(request as CFDictionary, &result)
                    })
            else { return .inaccessible }
            status = read
        }
        if let outcome = AccountSecretRead.classify(status) { return outcome }
        guard let data = result as? Data, let value = String(data: data, encoding: .utf8)
        else { return .failed(errSecDecode) }
        return .value(value)
    }

    public func setSecret(_ value: String, for accountID: String) throws {
        try setSecret(value, for: accountID, allowInteraction: true)
    }

    /// Replaces the item instead of updating it. An update keeps the existing
    /// item and its access list, so an item another process planted under this
    /// service and name would receive the key and hand it to that process.
    /// The store deletes whatever matches and adds a fresh item of its own.
    /// A refused delete writes nothing. An add that fails after the delete
    /// puts the previous key back when a noninteractive read returned it, and
    /// throws either way; a key that read was not allowed to hand over (a
    /// foreign item, or an own one whose access list no longer names this
    /// build) cannot be restored.
    ///
    /// `allowInteraction: false` runs the write with the interaction switch
    /// off, under the same lock, so a test against a real keychain can never
    /// show a prompt. The app always passes true.
    func setSecret(_ value: String, for accountID: String, allowInteraction: Bool) throws {
        guard let data = AccountKeyValidation.normalized(value)?.data(using: .utf8) else {
            throw AccountSecretStoreError.invalidValue
        }
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard let query = query(accountID) else {
            throw AccountSecretStoreError.keychain(errSecNoSuchKeychain)
        }
        var match = query
        match[kSecUseKeychain as String] = nil
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let read = withoutInteraction(interaction) {
            operations.copyMatching(request as CFDictionary, &result)
        }
        let previous = read == errSecSuccess ? result as? Data : nil
        var item = query
        item[kSecMatchSearchList as String] = nil
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let write = { () -> OSStatus in
            let delete = operations.delete(match as CFDictionary)
            guard delete == errSecSuccess || delete == errSecItemNotFound else { return delete }
            var fresh = item
            fresh[kSecValueData as String] = data
            let add = operations.add(fresh as CFDictionary)
            if add != errSecSuccess, delete == errSecSuccess, let previous {
                var restore = item
                restore[kSecValueData as String] = previous
                _ = operations.add(restore as CFDictionary)
            }
            return add
        }
        let status: OSStatus
        if allowInteraction {
            status = write()
        } else {
            guard let written = withoutInteraction(interaction, write) else {
                throw AccountSecretStoreError.inaccessible
            }
            status = written
        }
        guard status == errSecSuccess else { throw AccountSecretStoreError.keychain(status) }
    }

    public func removeSecret(for accountID: String) throws {
        Self.lock.lock()
        defer { Self.lock.unlock() }
        guard var query = query(accountID) else {
            throw AccountSecretStoreError.keychain(errSecNoSuchKeychain)
        }
        query[kSecUseKeychain as String] = nil
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AccountSecretStoreError.keychain(status)
        }
    }
}

/// The Security calls the store makes. A unit test replaces them to see which
/// calls run without touching a keychain; the app uses `.system`.
struct KeychainOperations: Sendable {
    var copyMatching: @Sendable (CFDictionary, UnsafeMutablePointer<CFTypeRef?>?) -> OSStatus
    var add: @Sendable (CFDictionary) -> OSStatus
    var delete: @Sendable (CFDictionary) -> OSStatus

    static let system = KeychainOperations(
        copyMatching: { SecItemCopyMatching($0, $1) },
        add: { SecItemAdd($0, nil) },
        delete: { SecItemDelete($0) })
}

/// The legacy file keychain's per-process interaction switch
/// (`SecKeychainSetUserInteractionAllowed`). On macOS 26 it is the only
/// setting that suppresses the legacy ACL prompt; `LAContext`,
/// `kSecUseAuthenticationUIFail` and `…UISkip` do not (P0). The SDK marks
/// the SecKeychain functions deprecated; they are called only from
/// deprecated witnesses of this protocol, which Swift does not flag, so the
/// build stays free of warnings without silencing anything else.
protocol KeychainInteraction: Sendable {
    static func isInteractionAllowed() -> Bool?
    static func setInteractionAllowed(_ allowed: Bool) -> Bool
    static func open(_ path: String) -> SecKeychain?
}

/// Runs `body` with interaction off and restores the previous value
/// afterwards, also when it was already off. Nil, without running `body`,
/// when the switch cannot be read or set. The caller holds
/// `KeychainSecretStore.lock`.
func withoutInteraction<T>(_ interaction: any KeychainInteraction.Type, _ body: () -> T) -> T? {
    guard let previous = interaction.isInteractionAllowed(),
        interaction.setInteractionAllowed(false)
    else { return nil }
    defer { _ = interaction.setInteractionAllowed(previous) }
    return body()
}

enum LegacyKeychainInteraction: KeychainInteraction {
    @available(macOS, deprecated: 10.10)
    static func isInteractionAllowed() -> Bool? {
        var state: DarwinBoolean = true
        return SecKeychainGetUserInteractionAllowed(&state) == errSecSuccess ? state.boolValue : nil
    }

    @available(macOS, deprecated: 10.10)
    static func setInteractionAllowed(_ allowed: Bool) -> Bool {
        SecKeychainSetUserInteractionAllowed(allowed) == errSecSuccess
    }

    /// `SecKeychainOpen` is lazy: it succeeds for a file that does not
    /// exist, and a search in that reference then reads `errSecItemNotFound`.
    /// `SecKeychainGetStatus` touches the file, so a keychain that cannot be
    /// opened is nil here and reads `.failed(errSecNoSuchKeychain)`, never
    /// `.missing`.
    @available(macOS, deprecated: 10.10)
    static func open(_ path: String) -> SecKeychain? {
        var keychain: SecKeychain?
        guard SecKeychainOpen(path, &keychain) == errSecSuccess, let keychain else { return nil }
        var status: SecKeychainStatus = 0
        return SecKeychainGetStatus(keychain, &status) == errSecSuccess ? keychain : nil
    }
}

/// For tests and previews. Items named in `inaccessible` behave like a
/// legacy keychain item whose ACL does not list this app: a noninteractive
/// read reads `.inaccessible`, an interactive one hands the value over.
public final class InMemorySecretStore: AccountSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String]
    private var inaccessible: Set<String>

    public init(_ values: [String: String] = [:], inaccessible: Set<String> = []) {
        self.values = values
        self.inaccessible = inaccessible
    }

    public func read(_ itemName: String, policy: AccountSecretReadPolicy) -> AccountSecretRead {
        lock.lock(); defer { lock.unlock() }
        guard let value = values[itemName] else { return .missing }
        if policy == .noninteractive && inaccessible.contains(itemName) { return .inaccessible }
        return .value(value)
    }

    public func setSecret(_ value: String, for accountID: String) throws {
        guard let normalized = AccountKeyValidation.normalized(value) else {
            throw AccountSecretStoreError.invalidValue
        }
        lock.lock(); defer { lock.unlock() }
        values[accountID] = normalized
        inaccessible.remove(accountID)
    }

    public func removeSecret(for accountID: String) throws {
        lock.lock(); defer { lock.unlock() }
        values[accountID] = nil
        inaccessible.remove(accountID)
    }
}

/// Which Keychain item of an account a secret lives in (ADR-021 §3 after
/// the P4 amendment: one item per account and slot). The default slot is
/// the bare account id, so items written before the amendment keep
/// working without a migration. `#` never occurs in a catalog id.
public enum AccountSecretSlot: Equatable, Sendable, CaseIterable {
    /// The inference key the account was built on.
    case `default`
    /// The organization's admin or management key.
    case organizationKey
    /// The team id xAI's balance path needs, stored beside the key.
    case organizationTeamID
    /// The API key of an account whose sign-in AISM can check (ADR-021
    /// amendment 2026-10-09, §3): its own item next to the client's sign-in,
    /// so the bare item never doubles as both. Accounts without a checkable
    /// sign-in keep their key in `default`.
    case apiKey

    public func itemName(for accountID: String) -> String {
        switch self {
        case .default: return accountID
        case .organizationKey: return accountID + "#admin"
        case .organizationTeamID: return accountID + "#admin.team"
        case .apiKey: return accountID + "#key"
        }
    }

    /// The item of one account instance (ADR-021 amended decision 3):
    /// instance 1 keeps the bare names above, instance `n` gets
    /// `<id>@<n>` plus the same slot suffix (`claude@2#admin`).
    public func itemName(for instance: AccountInstanceID) -> String {
        itemName(for: instance.rawValue)
    }
}

/// The xAI team id goes into a URL path segment. Only a bounded charset
/// that needs no escaping is accepted; the path builder still
/// percent-encodes it.
public enum AccountTeamIDValidation {
    public static let maxLength = 64

    public static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength,
            trimmed.unicodeScalars.allSatisfy({ scalar in
                ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar)
                    || ("0"..."9").contains(scalar) || scalar == "_" || scalar == "-"
            })
        else { return nil }
        return trimmed
    }
}

public enum AccountKeyValidation {
    /// Keys are single-line printable ASCII. Anything else is a paste
    /// accident and would end up in an HTTP header.
    public static let maxLength = 512

    public static func normalized(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= maxLength,
            trimmed.unicodeScalars.allSatisfy({ $0.value >= 0x21 && $0.value <= 0x7E })
        else { return nil }
        return trimmed
    }
}
