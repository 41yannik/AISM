import XCTest
import Security
@testable import AccountKit

/// Audit lead 2: `setSecret` must never write into an item it did not create.
/// An update keeps the existing item and its access list, so an item another
/// process planted under AISM's service and name would receive AISM's key and
/// hand it to that process. The store replaces the item instead: delete, then
/// add a fresh one. These tests drive the store with scripted Security calls
/// and never touch a keychain.
final class KeychainSecretReplaceTests: XCTestCase {

    /// Scripted Security calls (the store has no update call to script):
    /// records each call by name with the interaction switch as the call saw
    /// it, answers reads from
    /// `existing` and adds from `addStatuses` (success once they run out).
    private final class Script: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        private var interactionLog: [Bool] = []
        private var addedData: [Data] = []
        var existing: Data?
        var deleteStatus: OSStatus?
        var addStatuses: [OSStatus] = []

        var calls: [String] { lock.withLock { log } }
        /// `ScriptedInteraction.allowed` at the moment of each call in `calls`.
        var interactionAtCall: [Bool] { lock.withLock { interactionLog } }
        var added: [Data] { lock.withLock { addedData } }

        func record(_ call: String) {
            let allowed = ScriptedInteraction.allowed
            lock.withLock {
                log.append(call)
                interactionLog.append(allowed)
            }
        }

        var operations: KeychainOperations {
            KeychainOperations(
                copyMatching: { _, result in
                    self.record("copy")
                    guard let data = self.existing else { return errSecItemNotFound }
                    result?.pointee = data as CFData
                    return errSecSuccess
                },
                add: { attributes in
                    self.record("add")
                    let dictionary = attributes as NSDictionary
                    let data = dictionary[kSecValueData as String] as? Data ?? Data()
                    return self.lock.withLock {
                        self.addedData.append(data)
                        return self.addStatuses.isEmpty ? errSecSuccess : self.addStatuses.removeFirst()
                    }
                },
                delete: { _ in
                    self.record("delete")
                    if let status = self.deleteStatus { return status }
                    return self.existing == nil ? errSecItemNotFound : errSecSuccess
                })
        }
    }

    private let item = "replace-test#openrouter"

    override func setUp() {
        ScriptedInteraction.reset()
    }

    private func store(_ script: Script) -> KeychainSecretStore {
        KeychainSecretStore(
            keychainPath: nil, interaction: ScriptedInteraction.self,
            service: KeychainSecretStore.service,
            operations: script.operations)
    }

    func testAnExistingItemIsDeletedAndAddedAfreshNeverUpdated() throws {
        let script = Script()
        script.existing = Data("sk-old-0001".utf8)
        try store(script).setSecret("sk-new-0001", for: item)
        XCTAssertEqual(script.calls, ["copy", "delete", "add"])
        XCTAssertEqual(script.added, [Data("sk-new-0001".utf8)])
        // Only the read of the previous value is forced noninteractive; the
        // write itself may ask, as an own item never needs to.
        XCTAssertEqual(script.interactionAtCall, [false, true, true])
    }

    func testAMissingItemIsAddedWithoutAnUpdate() throws {
        let script = Script()
        try store(script).setSecret("sk-new-0001", for: item)
        XCTAssertEqual(script.calls, ["copy", "delete", "add"])
        XCTAssertEqual(script.added, [Data("sk-new-0001".utf8)])
    }

    /// A delete the Keychain refuses leaves the item as it was: nothing is
    /// written, and the caller sees the error.
    func testARefusedDeleteThrowsAndWritesNothing() {
        let script = Script()
        script.existing = Data("sk-old-0001".utf8)
        script.deleteStatus = errSecAuthFailed
        XCTAssertThrowsError(try store(script).setSecret("sk-new-0001", for: item)) {
            XCTAssertEqual($0 as? AccountSecretStoreError, .keychain(errSecAuthFailed))
        }
        XCTAssertEqual(script.calls, ["copy", "delete"])
        XCTAssertEqual(script.added, [])
    }

    /// An add that fails after the delete puts the previous key back, so a
    /// failed save never loses the key the user had, and still throws.
    func testAFailedAddRestoresThePreviousKeyAndThrows() {
        let script = Script()
        script.existing = Data("sk-old-0001".utf8)
        script.addStatuses = [errSecIO]
        XCTAssertThrowsError(try store(script).setSecret("sk-new-0001", for: item)) {
            XCTAssertEqual($0 as? AccountSecretStoreError, .keychain(errSecIO))
        }
        XCTAssertEqual(script.calls, ["copy", "delete", "add", "add"])
        XCTAssertEqual(script.added, [Data("sk-new-0001".utf8), Data("sk-old-0001".utf8)])
    }

    /// Security Lead 19: production stores pin the user's real login keychain
    /// (`login.keychain-db`, falling back to `login.keychain`) when present,
    /// and return nil cleanly when absent (e.g. ephemeral CI home).
    func testDefaultLoginKeychainPathPrefersLoginKeychainDB() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-keychain-home-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        XCTAssertNil(KeychainSecretStore.defaultLoginKeychainPath(home: home))

        let keychainsDir = home.appendingPathComponent("Library/Keychains", isDirectory: true)
        try FileManager.default.createDirectory(at: keychainsDir, withIntermediateDirectories: true)
        let legacy = keychainsDir.appendingPathComponent("login.keychain")
        try Data().write(to: legacy)
        XCTAssertEqual(KeychainSecretStore.defaultLoginKeychainPath(home: home), legacy.path)

        let modern = keychainsDir.appendingPathComponent("login.keychain-db")
        try Data().write(to: modern)
        XCTAssertEqual(KeychainSecretStore.defaultLoginKeychainPath(home: home), modern.path)
    }

    /// The test path turns interaction off for the whole write and restores
    /// it: every Security call, not only the read, runs with it off.
    func testTheNoninteractiveWriteRestoresTheSwitch() throws {
        let script = Script()
        script.existing = Data("sk-old-0001".utf8)
        try store(script).setSecret("sk-new-0001", for: item, allowInteraction: false)
        XCTAssertEqual(script.calls, ["copy", "delete", "add"])
        XCTAssertEqual(script.interactionAtCall, [false, false, false])
        XCTAssertTrue(ScriptedInteraction.allowed)
        XCTAssertEqual(ScriptedInteraction.changes.first, false)
        XCTAssertEqual(ScriptedInteraction.changes.last, true)
    }
}
