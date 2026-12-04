import XCTest
@testable import UIModel

final class PlistFileKeyValueStoreTests: XCTestCase {

    private let key = "de.yannik.AISessionMonitor.providerSetupOptedOut"

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-plist-store-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func permissions(_ url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try XCTUnwrap(attributes[.posixPermissions] as? NSNumber).intValue
    }

    func testAMissingFileIsAnEmptyStoreAndCreatesNothing() throws {
        let url = try temporaryDirectory().appendingPathComponent("prefs.plist")
        let store = PlistFileKeyValueStore(url: url)

        XCTAssertNil(store.string(forKey: "a"))
        XCTAssertFalse(store.bool(forKey: key))
        XCTAssertEqual(store.storedFlag(forKey: key), .unrecorded)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testValuesRoundTripAcrossInstances() throws {
        let url = try temporaryDirectory().appendingPathComponent("prefs.plist")
        let writer = PlistFileKeyValueStore(url: url)
        writer.setString("cmd+shift+k", forKey: "hotkey")
        writer.setBool(true, forKey: key)

        let reader = PlistFileKeyValueStore(url: url)
        XCTAssertEqual(reader.string(forKey: "hotkey"), "cmd+shift+k")
        XCTAssertTrue(reader.bool(forKey: key))
        XCTAssertEqual(reader.storedFlag(forKey: key), .recorded(true))

        writer.setString(nil, forKey: "hotkey")
        writer.setBool(false, forKey: key)
        XCTAssertNil(reader.string(forKey: "hotkey"))
        XCTAssertEqual(reader.storedFlag(forKey: key), .recorded(false))
    }

    /// Another process (a CLI under test, for instance) may write the file
    /// between two reads; every read must see the file, not a cache.
    func testAnOutsideWriteIsSeenOnTheNextRead() throws {
        let url = try temporaryDirectory().appendingPathComponent("prefs.plist")
        let store = PlistFileKeyValueStore(url: url)
        XCTAssertEqual(store.storedFlag(forKey: key), .unrecorded)

        let data = try PropertyListSerialization.data(
            fromPropertyList: [key: true], format: .xml, options: 0)
        try data.write(to: url)

        XCTAssertEqual(store.storedFlag(forKey: key), .recorded(true))
    }

    func testTheFileIsOwnerOnlyAndAMissingDirectoryIsCreatedOwnerOnly() throws {
        let directory = try temporaryDirectory().appendingPathComponent("nested")
        let url = directory.appendingPathComponent("prefs.plist")
        PlistFileKeyValueStore(url: url).setBool(true, forKey: key)

        XCTAssertEqual(try permissions(url) & 0o777, 0o600)
        XCTAssertEqual(try permissions(directory) & 0o777, 0o700)
    }

    /// Writes replace the file whole: no temporary file is left next to it.
    func testAWriteLeavesOnlyTheTargetFile() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("prefs.plist")
        let store = PlistFileKeyValueStore(url: url)
        for index in 0..<5 { store.setString("\(index)", forKey: "k\(index)") }

        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path), ["prefs.plist"])
        XCTAssertEqual(store.string(forKey: "k0"), "0")
        XCTAssertEqual(store.string(forKey: "k4"), "4")
    }

    /// Two stores on one file stand in for two processes: each has its own
    /// in-process lock, so only the directory lock keeps one writer's load,
    /// modify, replace from overwriting the other's change.
    func testConcurrentWritersOnOneFileKeepEveryChange() throws {
        let directory = try temporaryDirectory()
        let url = directory.appendingPathComponent("prefs.plist")
        let stores = [PlistFileKeyValueStore(url: url), PlistFileKeyValueStore(url: url)]
        let perStore = 40

        DispatchQueue.concurrentPerform(iterations: stores.count * perStore) { index in
            stores[index % stores.count].setString("\(index)", forKey: "k\(index)")
        }

        let reader = PlistFileKeyValueStore(url: url)
        for index in 0..<(stores.count * perStore) {
            XCTAssertEqual(reader.string(forKey: "k\(index)"), "\(index)", "lost k\(index)")
        }
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: directory.path), ["prefs.plist"])
    }

    func testAMalformedValueIsUnreadable() throws {
        let url = try temporaryDirectory().appendingPathComponent("prefs.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: [key: ["not": "a boolean"]], format: .binary, options: 0)
        try data.write(to: url)

        let store = PlistFileKeyValueStore(url: url)
        XCTAssertEqual(store.storedFlag(forKey: key), .unreadable)
        XCTAssertFalse(store.bool(forKey: key))
    }

    /// Bytes the store cannot read are never overwritten: flags read
    /// `.unreadable`, so `SettingsStore` fails closed and reports the write.
    func testAnUnreadableFileRefusesWritesAndKeepsItsBytes() throws {
        let url = try temporaryDirectory().appendingPathComponent("prefs.plist")
        let original = Data("not a property list".utf8)
        try original.write(to: url)

        let store = PlistFileKeyValueStore(url: url)
        XCTAssertEqual(store.storedFlag(forKey: key), .unreadable)
        XCTAssertNil(store.string(forKey: "hotkey"))

        store.setBool(true, forKey: key)
        store.setString("x", forKey: "hotkey")
        XCTAssertEqual(try Data(contentsOf: url), original)

        let settings = SettingsStore(backing: store)
        XCTAssertTrue(settings.providerSetupOptedOut)
        XCTAssertThrowsError(try settings.recordProviderSetupOptOut())
    }

    func testANonDictionaryPlistIsUnreadable() throws {
        let url = try temporaryDirectory().appendingPathComponent("prefs.plist")
        let data = try PropertyListSerialization.data(
            fromPropertyList: ["an", "array"], format: .binary, options: 0)
        try data.write(to: url)

        XCTAssertEqual(PlistFileKeyValueStore(url: url).storedFlag(forKey: key), .unreadable)
    }
}
