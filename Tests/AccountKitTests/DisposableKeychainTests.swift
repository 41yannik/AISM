import XCTest
import Security
@testable import AccountKit

/// Plan P2 integration check against the real Keychain API, confined to a
/// keychain file this test creates in its own temp directory. The file is
/// never added to the user's search list and is deleted in `tearDown`; the
/// login keychain and its items are never read or written.
final class DisposableKeychainTests: XCTestCase {
    private var directory: URL!
    private var keychainPath: String!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-keychain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        keychainPath = directory.appendingPathComponent("p2.keychain-db").path
    }

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    /// The user's keychain search list, read only to prove it is untouched.
    private func searchList() -> String? {
        run(["list-keychains", "-d", "user"]).output
    }

    @discardableResult
    private func run(_ arguments: [String]) -> (status: Int32, output: String?) {
        // nosemgrep: aism-process-construction -- test drives /usr/bin/security: create/unlock/add/delete on a disposable keychain file, plus one read-only `list-keychains -d user` to read the search list
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/security")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do { try process.run() } catch { return (-1, nil) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(data: data, encoding: .utf8))
    }

    func testANoninteractiveReadOfAnOwnItemSucceedsAndRestoresTheSwitch() throws {
        let before = searchList()
        let password = UUID().uuidString
        let created = run(["create-keychain", "-p", password, keychainPath])
        guard created.status == 0, FileManager.default.fileExists(atPath: keychainPath) else {
            throw XCTSkip("a disposable keychain cannot be created here (status \(created.status))")
        }
        XCTAssertEqual(searchList(), before, "the disposable keychain is not in the search list")

        // Through the protocol, as the store calls it.
        let interaction: any KeychainInteraction.Type = LegacyKeychainInteraction.self
        guard let allowedBefore = interaction.isInteractionAllowed() else {
            throw XCTSkip("the interaction switch cannot be read here")
        }

        let store = KeychainSecretStore(
            keychainPath: keychainPath, service: KeychainSecretStore.service)
        let item = "p2-test#\(UUID().uuidString)"
        do {
            try store.setSecret("sk-p2-disposable-0001", for: item)
        } catch {
            throw XCTSkip("the disposable keychain does not accept an item: \(error)")
        }
        defer { try? store.removeSecret(for: item) }

        XCTAssertEqual(store.read(item, policy: .noninteractive), .value("sk-p2-disposable-0001"))
        XCTAssertEqual(
            interaction.isInteractionAllowed(), allowedBefore,
            "the switch is back to what it was")
        XCTAssertEqual(
            store.read(item + ".absent", policy: .noninteractive), .missing,
            "only a missing item reads missing")

        try store.removeSecret(for: item)
        XCTAssertEqual(store.read(item, policy: .noninteractive), .missing)
        XCTAssertEqual(interaction.isInteractionAllowed(), allowedBefore)
        XCTAssertEqual(searchList(), before, "the search list is still untouched")
    }

    /// `SecKeychainOpen` is lazy: it hands back a reference even for a file
    /// that does not exist, and a search in it then reports
    /// `errSecItemNotFound`. A keychain that cannot be opened must never
    /// read as "no key".
    func testAnUnopenableKeychainIsAFailureNotAMissingKey() {
        let absent = directory.appendingPathComponent("absent.keychain-db").path
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent))
        let store = KeychainSecretStore(keychainPath: absent, service: KeychainSecretStore.service)
        let read = store.read("p2-test#absent", policy: .noninteractive)
        XCTAssertNotEqual(read, .missing, "an unopenable keychain is not a missing key")
        XCTAssertEqual(read, .failed(errSecNoSuchKeychain))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: absent),
            "reading does not create the keychain")
    }

    /// Plan P2 acceptance "automatic reads never prompt", against the real
    /// Keychain: an item whose access list trusts no application (`-T ""`)
    /// would need the system prompt to hand its data to this process. The
    /// noninteractive read must come back `.inaccessible` at once. Without
    /// the interaction switch this read would block on the prompt, so the
    /// interactive variant is never run here. Only calls that cannot show a
    /// prompt touch the item: the noninteractive read, an attributes-only
    /// lookup with interaction off, and deleting the keychain file.
    func testANoninteractiveReadOfAnItemThatNeedsThePromptIsInaccessible() throws {
        let before = searchList()
        let password = UUID().uuidString
        guard run(["create-keychain", "-p", password, keychainPath]).status == 0,
            FileManager.default.fileExists(atPath: keychainPath)
        else {
            throw XCTSkip("a disposable keychain cannot be created here")
        }
        // Unlocked, and no auto-lock: adding to a locked keychain would ask
        // for its password.
        guard run(["unlock-keychain", "-p", password, keychainPath]).status == 0,
            run(["set-keychain-settings", keychainPath]).status == 0
        else {
            throw XCTSkip("the disposable keychain cannot be kept unlocked here")
        }
        let item = "p2-test#\(UUID().uuidString)"
        let added = run([
            "add-generic-password", "-s", KeychainSecretStore.service, "-a", item,
            "-w", "sk-p2-restricted-0001", "-T", "", keychainPath,
        ])
        guard added.status == 0 else {
            throw XCTSkip("the disposable keychain does not accept a restricted item (\(added.status))")
        }
        XCTAssertEqual(searchList(), before, "the disposable keychain is not in the search list")

        let interaction: any KeychainInteraction.Type = LegacyKeychainInteraction.self
        guard let allowedBefore = interaction.isInteractionAllowed() else {
            throw XCTSkip("the interaction switch cannot be read here")
        }
        // The item is there: its attributes need no authorization.
        XCTAssertEqual(
            attributesStatus(item, interaction: interaction), errSecSuccess,
            "the restricted item exists")

        let store = KeychainSecretStore(
            keychainPath: keychainPath, service: KeychainSecretStore.service)
        XCTAssertEqual(
            store.read(item, policy: .noninteractive), .inaccessible,
            "a read that would need the prompt fails closed, never missing")
        XCTAssertEqual(
            interaction.isInteractionAllowed(), allowedBefore,
            "the switch is back to what it was")
        XCTAssertEqual(searchList(), before, "the search list is still untouched")
    }

    /// Audit lead 2 against the real Keychain: an item another process
    /// planted under AISM's service and name, trusting no application
    /// (`-T ""`). An update would write AISM's key into that item and leave its
    /// access list in place; a probe on 2026-11-09 showed `SecItemUpdate`
    /// succeeding there with interaction off. After `setSecret` the item must
    /// be AISM's own: a noninteractive read returns the new key. Interaction
    /// stays off for every call, so no prompt can appear.
    func testSettingAKeyNeverWritesIntoAForeignItem() throws {
        let password = UUID().uuidString
        guard run(["create-keychain", "-p", password, keychainPath]).status == 0,
            run(["unlock-keychain", "-p", password, keychainPath]).status == 0,
            run(["set-keychain-settings", keychainPath]).status == 0
        else {
            throw XCTSkip("a disposable unlocked keychain cannot be created here")
        }
        let item = "p2-test#\(UUID().uuidString)"
        guard
            run([
                "add-generic-password", "-s", KeychainSecretStore.service, "-a", item,
                "-w", "sk-planted-0001", "-T", "", keychainPath,
            ]).status == 0
        else {
            throw XCTSkip("the disposable keychain does not accept a restricted item")
        }
        let store = KeychainSecretStore(
            keychainPath: keychainPath, service: KeychainSecretStore.service)
        XCTAssertEqual(store.read(item, policy: .noninteractive), .inaccessible)

        try store.setSecret("sk-p2-adopt-0001", for: item, allowInteraction: false)
        XCTAssertEqual(
            store.read(item, policy: .noninteractive), .value("sk-p2-adopt-0001"),
            "the key lives in an item AISM created, not in the planted one")
    }

    /// Pin: setting an own key twice keeps the second value.
    func testSettingAnOwnKeyTwiceKeepsTheSecondValue() throws {
        let password = UUID().uuidString
        guard run(["create-keychain", "-p", password, keychainPath]).status == 0,
            run(["unlock-keychain", "-p", password, keychainPath]).status == 0,
            run(["set-keychain-settings", keychainPath]).status == 0
        else {
            throw XCTSkip("a disposable unlocked keychain cannot be created here")
        }
        let store = KeychainSecretStore(
            keychainPath: keychainPath, service: KeychainSecretStore.service)
        let item = "p2-test#\(UUID().uuidString)"
        try store.setSecret("sk-p2-first-0001", for: item, allowInteraction: false)
        try store.setSecret("sk-p2-second-0001", for: item, allowInteraction: false)
        XCTAssertEqual(store.read(item, policy: .noninteractive), .value("sk-p2-second-0001"))
    }

    /// An attributes-only lookup in the disposable keychain with interaction
    /// off: no data is requested, so no authorization is needed or asked.
    private func attributesStatus(
        _ item: String, interaction: any KeychainInteraction.Type
    ) -> OSStatus? {
        KeychainSecretStore.lock.lock()
        defer { KeychainSecretStore.lock.unlock() }
        guard let keychain = interaction.open(keychainPath) else { return nil }
        var query = KeychainSecretStore.itemAttributes(
            for: item, service: KeychainSecretStore.service)
        query[kSecMatchSearchList as String] = [keychain]
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        return withoutInteraction(interaction) {
            SecItemCopyMatching(query as CFDictionary, &result)
        }
    }
}
