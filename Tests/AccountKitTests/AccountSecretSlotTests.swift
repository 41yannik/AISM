import XCTest
import Security
import DomainCore
@testable import AccountKit

/// A stand-in for the process-wide interaction switch: records every
/// change and can refuse to be read or set. Static, like the real one.
enum ScriptedInteraction: KeychainInteraction {
    private static let lock = NSLock()
    private static var state = true
    private static var readable = true
    private static var settable = true
    private static var log: [Bool] = []

    static func reset(allowed: Bool = true, readable: Bool = true, settable: Bool = true) {
        lock.withLock {
            state = allowed
            self.readable = readable
            self.settable = settable
            log = []
        }
    }

    static var changes: [Bool] { lock.withLock { log } }
    static var allowed: Bool { lock.withLock { state } }

    static func isInteractionAllowed() -> Bool? {
        lock.withLock { readable ? state : nil }
    }

    static func setInteractionAllowed(_ allowed: Bool) -> Bool {
        lock.withLock {
            guard settable else { return false }
            state = allowed
            log.append(allowed)
            return true
        }
    }

    static func open(_ path: String) -> SecKeychain? { nil }
}

/// ADR-021 §3 after the P4 amendment: one Keychain item per account and
/// slot. The default slot keeps the bare account id, so items written
/// before the amendment are read unchanged; the organization slot and the
/// xAI team id get their own names.
final class AccountSecretSlotTests: XCTestCase {
    func testTheDefaultSlotIsTheBareAccountID() {
        XCTAssertEqual(AccountSecretSlot.default.itemName(for: "openrouter"), "openrouter")
        XCTAssertEqual(AccountSecretSlot.organizationKey.itemName(for: "openrouter"), "openrouter#admin")
        XCTAssertEqual(AccountSecretSlot.organizationTeamID.itemName(for: "grok"), "grok#admin.team")
    }

    func testAnItemWrittenBeforeTheAmendmentIsReadAsTheDefaultSlot() throws {
        let store = InMemorySecretStore(["deepseek": "sk-old-item"])
        XCTAssertEqual(try store.secret(for: AccountSecretSlot.default.itemName(for: "deepseek")), "sk-old-item")
        XCTAssertNil(try store.secret(for: AccountSecretSlot.organizationKey.itemName(for: "deepseek")))
    }

    func testRemovingOneSlotLeavesTheOther() throws {
        let store = InMemorySecretStore()
        try store.setSecret("sk-or-inference", for: AccountSecretSlot.default.itemName(for: "openrouter"))
        try store.setSecret("sk-or-management", for: AccountSecretSlot.organizationKey.itemName(for: "openrouter"))
        try store.removeSecret(for: AccountSecretSlot.organizationKey.itemName(for: "openrouter"))
        XCTAssertEqual(try store.secret(for: "openrouter"), "sk-or-inference")
        XCTAssertNil(try store.secret(for: "openrouter#admin"))

        try store.setSecret("sk-or-management", for: AccountSecretSlot.organizationKey.itemName(for: "openrouter"))
        try store.removeSecret(for: AccountSecretSlot.default.itemName(for: "openrouter"))
        XCTAssertNil(try store.secret(for: "openrouter"))
        XCTAssertEqual(try store.secret(for: "openrouter#admin"), "sk-or-management")
    }

    // MARK: The key slot of a two-method account (ADR-021 §3, 2026-10-09)

    /// An account whose sign-in AISM can check keeps its key in its own
    /// item, `<id>#key`; the bare item stays untouched next to it.
    func testTheAPIKeySlotIsTheAccountIDWithKeySuffix() {
        XCTAssertEqual(AccountSecretSlot.apiKey.itemName(for: "claude"), "claude#key")
        XCTAssertEqual(AccountSecretSlot.apiKey.itemName(for: "codex"), "codex#key")
        XCTAssertEqual(AccountSecretSlot.apiKey.itemName(for: "grok"), "grok#key")
        XCTAssertEqual(AccountSecretSlot.apiKey.itemName(for: "mimo"), "mimo#key")
        XCTAssertEqual(AccountSecretSlot.apiKey.itemName(for: "kilo"), "kilo#key")
        XCTAssertNotEqual(
            AccountSecretSlot.apiKey.itemName(for: "codex"),
            AccountSecretSlot.organizationKey.itemName(for: "codex"))
    }

    /// Every bare item written before the amendment, and every `#admin`
    /// and `#admin.team` item of P4, reads exactly as before once the key
    /// slot exists next to them.
    func testExistingBareAndOrganizationItemsReadUnchangedNextToTheKeySlot() throws {
        let bare = ["qwen", "deepseek", "kimi", "gemini", "mistral", "zai", "openrouter"]
        var items = Dictionary(uniqueKeysWithValues: bare.map { ($0, "sk-\($0)-old") })
        items["claude#admin"] = "sk-ant-admin"
        items["codex#admin"] = "sk-oai-admin"
        items["openrouter#admin"] = "sk-or-admin"
        items["grok#admin"] = "xai-admin"
        items["grok#admin.team"] = "team_1"
        let store = InMemorySecretStore(items)
        for id in bare {
            XCTAssertEqual(
                try store.secret(for: AccountSecretSlot.default.itemName(for: id)),
                "sk-\(id)-old", id)
            XCTAssertNil(
                try store.secret(for: AccountSecretSlot.apiKey.itemName(for: id)),
                "no key item was ever written for \(id)")
        }
        XCTAssertEqual(try store.secret(for: AccountSecretSlot.organizationKey.itemName(for: "claude")), "sk-ant-admin")
        XCTAssertEqual(try store.secret(for: AccountSecretSlot.organizationKey.itemName(for: "codex")), "sk-oai-admin")
        XCTAssertEqual(try store.secret(for: AccountSecretSlot.organizationKey.itemName(for: "openrouter")), "sk-or-admin")
        XCTAssertEqual(try store.secret(for: AccountSecretSlot.organizationKey.itemName(for: "grok")), "xai-admin")
        XCTAssertEqual(try store.secret(for: AccountSecretSlot.organizationTeamID.itemName(for: "grok")), "team_1")
        // Writing a key for a CLI-first account touches neither its bare
        // item nor its admin items.
        try store.setSecret("sk-ant-key", for: AccountSecretSlot.apiKey.itemName(for: "claude"))
        XCTAssertEqual(try store.secret(for: "claude#key"), "sk-ant-key")
        XCTAssertNil(try store.secret(for: "claude"))
        XCTAssertEqual(try store.secret(for: "claude#admin"), "sk-ant-admin")
    }

    /// `#` separates the slot from the account id, so no catalog id may
    /// contain it and no slot name may collide with a bare id.
    func testSlotNamesCannotCollideWithCatalogIDs() {
        for slot in AccountSecretSlot.allCases where slot != .default {
            XCTAssertTrue(slot.itemName(for: "x").contains("#"), "\(slot)")
        }
        XCTAssertEqual(
            Set(AccountSecretSlot.allCases.map { $0.itemName(for: "grok") }).count,
            AccountSecretSlot.allCases.count)
    }

    /// The Keychain query of each slot names its own item; the default
    /// slot's query is byte-for-byte the one used before the amendment.
    func testTheKeychainQueryNamesTheSlotItem() {
        let plain = KeychainSecretStore.itemAttributes(
            for: "openrouter", service: KeychainSecretStore.service)
        XCTAssertEqual(plain[kSecAttrAccount as String] as? String, "openrouter")
        XCTAssertEqual(plain[kSecAttrService as String] as? String, "de.yannik.AISessionMonitor.accounts")
        let admin = KeychainSecretStore.itemAttributes(
            for: AccountSecretSlot.organizationKey.itemName(for: "openrouter"),
            service: KeychainSecretStore.service)
        XCTAssertEqual(admin[kSecAttrAccount as String] as? String, "openrouter#admin")
        XCTAssertEqual(admin[kSecAttrService as String] as? String, plain[kSecAttrService as String] as? String)
    }

    /// A development or test instance names its own service, so its query can
    /// never match the installed app's items. Attribute dictionary only, no
    /// Keychain call.
    func testAnInjectedServiceReachesEveryQuery() {
        let store = KeychainSecretStore(service: "de.yannik.AISessionMonitor.accounts.dev")
        XCTAssertEqual(store.service, "de.yannik.AISessionMonitor.accounts.dev")
        let attributes = store.itemAttributes(for: "openrouter")
        XCTAssertEqual(
            attributes[kSecAttrService as String] as? String,
            "de.yannik.AISessionMonitor.accounts.dev")
        XCTAssertEqual(attributes[kSecAttrAccount as String] as? String, "openrouter")
        XCTAssertEqual(attributes[kSecClass as String] as? String, kSecClassGenericPassword as String)

        let production = KeychainSecretStore(service: KeychainSecretStore.service)
        XCTAssertEqual(production.service, "de.yannik.AISessionMonitor.accounts")
        XCTAssertEqual(
            production.itemAttributes(for: "openrouter")[kSecAttrService as String] as? String,
            KeychainSecretStore.service)
        XCTAssertNotEqual(
            store.itemAttributes(for: "openrouter")[kSecAttrService as String] as? String,
            production.itemAttributes(for: "openrouter")[kSecAttrService as String] as? String)
    }

    /// The xAI team id is a path segment: a bounded charset that needs no
    /// escaping, trimmed, nothing else.
    func testTeamIDValidationIsBoundedAndPathSafe() {
        XCTAssertEqual(AccountTeamIDValidation.normalized("  team_ab-12  "), "team_ab-12")
        XCTAssertEqual(AccountTeamIDValidation.normalized(String(repeating: "a", count: 64))?.count, 64)
        XCTAssertNil(AccountTeamIDValidation.normalized(String(repeating: "a", count: 65)))
        XCTAssertNil(AccountTeamIDValidation.normalized(""))
        XCTAssertNil(AccountTeamIDValidation.normalized("   "))
        XCTAssertNil(AccountTeamIDValidation.normalized("team/../other"))
        XCTAssertNil(AccountTeamIDValidation.normalized("team?x=1"))
        XCTAssertNil(AccountTeamIDValidation.normalized("team id"))
        XCTAssertNil(AccountTeamIDValidation.normalized("team.id"))
        XCTAssertNil(AccountTeamIDValidation.normalized("tëam"))
        XCTAssertNil(AccountTeamIDValidation.normalized("team%2Fx"))
    }

    // MARK: Read policy (plan P2)

    /// Missing, unreadable without asking, and any other failure stay apart:
    /// only `errSecItemNotFound` means the key is gone.
    func testReadStatusesAreClassifiedApart() {
        XCTAssertNil(AccountSecretRead.classify(errSecSuccess))
        XCTAssertEqual(AccountSecretRead.classify(errSecItemNotFound), .missing)
        XCTAssertEqual(AccountSecretRead.classify(errSecAuthFailed), .inaccessible)
        XCTAssertEqual(AccountSecretRead.classify(errSecInteractionNotAllowed), .inaccessible)
        XCTAssertEqual(AccountSecretRead.classify(errSecUserCanceled), .inaccessible)
        XCTAssertEqual(AccountSecretRead.classify(errSecIO), .failed(errSecIO))
        XCTAssertEqual(AccountSecretRead.classify(errSecNoSuchKeychain), .failed(errSecNoSuchKeychain))
    }

    /// The throwing convenience never turns an unreadable item into nil.
    func testTheConvenienceReadThrowsInsteadOfReportingAnUnreadableKeyMissing() {
        let store = InMemorySecretStore(["openrouter": "sk-or"], inaccessible: ["openrouter"])
        XCTAssertThrowsError(try store.secret(for: "openrouter")) {
            XCTAssertEqual($0 as? AccountSecretStoreError, .inaccessible)
        }
        XCTAssertEqual(store.read("openrouter", policy: .noninteractive), .inaccessible)
        XCTAssertEqual(store.read("openrouter", policy: .interactive), .value("sk-or"))
        XCTAssertEqual(store.read("deepseek", policy: .noninteractive), .missing)
    }

    /// The switch is turned off for the read and back to what it was, also
    /// when it was already off.
    func testANoninteractiveReadRestoresThePreviousInteractionSetting() {
        for previous in [true, false] {
            ScriptedInteraction.reset(allowed: previous)
            var during: Bool?
            let result = withoutInteraction(ScriptedInteraction.self) { () -> Int in
                during = ScriptedInteraction.allowed
                return 7
            }
            XCTAssertEqual(result, 7)
            XCTAssertEqual(during, false, "interaction is off during the read")
            XCTAssertEqual(ScriptedInteraction.allowed, previous, "restored to \(previous)")
            XCTAssertEqual(ScriptedInteraction.changes, [false, previous])
        }
    }

    /// Without the switch a read could prompt, so it does not run at all and
    /// the store answers `.inaccessible` (the plan's stop rule: fail closed).
    func testWithoutTheSwitchTheReadFailsClosedAndNeverRuns() {
        for (readable, settable) in [(false, true), (true, false)] {
            ScriptedInteraction.reset(readable: readable, settable: settable)
            var ran = false
            XCTAssertNil(withoutInteraction(ScriptedInteraction.self) { ran = true })
            XCTAssertFalse(ran)
            XCTAssertEqual(ScriptedInteraction.allowed, true, "nothing changed")
            // The store's read stops before any Keychain call.
            let store = KeychainSecretStore(
                keychainPath: nil, interaction: ScriptedInteraction.self,
                service: KeychainSecretStore.service)
            XCTAssertEqual(store.read("openrouter", policy: .noninteractive), .inaccessible)
        }
        ScriptedInteraction.reset()
    }

    // MARK: Account instances (ADR-021 amended decision 3, plan P8a)

    func testInstanceOneKeepsTheBareItemNames() {
        let first = AccountInstanceID.first("claude")
        XCTAssertEqual(AccountSecretSlot.default.itemName(for: first), "claude")
        XCTAssertEqual(AccountSecretSlot.apiKey.itemName(for: first), "claude#key")
        XCTAssertEqual(AccountSecretSlot.organizationKey.itemName(for: first), "claude#admin")
        XCTAssertEqual(AccountSecretSlot.organizationTeamID.itemName(for: first), "claude#admin.team")
        for slot in AccountSecretSlot.allCases {
            XCTAssertEqual(slot.itemName(for: first), slot.itemName(for: "claude"))
        }
    }

    func testFurtherInstancesCarryTheNumberBeforeTheSlot() throws {
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        let grok2 = try XCTUnwrap(AccountInstanceID(provider: "grok", number: 2))
        let deepseek3 = try XCTUnwrap(AccountInstanceID(provider: "deepseek", number: 3))
        XCTAssertEqual(AccountSecretSlot.apiKey.itemName(for: claude2), "claude@2#key")
        XCTAssertEqual(AccountSecretSlot.organizationKey.itemName(for: claude2), "claude@2#admin")
        XCTAssertEqual(AccountSecretSlot.organizationTeamID.itemName(for: grok2), "grok@2#admin.team")
        XCTAssertEqual(AccountSecretSlot.default.itemName(for: deepseek3), "deepseek@3")
    }

    func testInstanceItemsLiveBesideInstanceOneInTheStore() throws {
        let store = InMemorySecretStore()
        let claude2 = try XCTUnwrap(AccountInstanceID(provider: "claude", number: 2))
        try store.setSecret("sk-one-1234567890", for: AccountSecretSlot.apiKey.itemName(for: .first("claude")))
        try store.setSecret("sk-two-1234567890", for: AccountSecretSlot.apiKey.itemName(for: claude2))
        XCTAssertEqual(store.read("claude#key", policy: .noninteractive), .value("sk-one-1234567890"))
        XCTAssertEqual(store.read("claude@2#key", policy: .noninteractive), .value("sk-two-1234567890"))
        try store.removeSecret(for: "claude@2#key")
        XCTAssertEqual(store.read("claude#key", policy: .noninteractive), .value("sk-one-1234567890"))
        XCTAssertEqual(store.read("claude@2#key", policy: .noninteractive), .missing)
    }
}
