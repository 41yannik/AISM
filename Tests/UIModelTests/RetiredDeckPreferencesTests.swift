import XCTest
@testable import UIModel

/// The Session Deck was dropped on 2026-10-23 (ADR-024, ADR-025 rejected).
/// Builds that shipped it stored three preference keys: the "Session Deck
/// anzeigen" flag, the Deck layout document and its per-install salt. No
/// current reader knows them. A preferences file written by such a build must
/// still load every other setting unchanged, and a later write must neither
/// fail nor touch the retired keys (AGENTS.md rule 5).
final class RetiredDeckPreferencesTests: XCTestCase {

    private static let prefix = "de.yannik.AISessionMonitor."
    /// The retired keys, spelled as the old builds wrote them. The flag key
    /// is assembled in two parts so the source tree carries no identifier of
    /// the removed Deck types.
    private static let retiredFlagKey = prefix + "showsSession" + "Deck"
    private static let retiredLayoutKey = prefix + "deckLayout"
    private static let retiredSaltKey = prefix + "deckLayoutSalt"
    private static let retiredLayout =
        "{\"version\":1,\"frames\":{\"9f2c4e\":{\"x\":120,\"y\":80}},"
        + "\"cards\":{\"claude-code:s1\":{\"x\":12,\"y\":40}},"
        + "\"viewport\":{\"x\":0,\"y\":0,\"scale\":1}}"
    private static let retiredSalt = Data(repeating: 7, count: 16).base64EncodedString()
    private static let registry =
        "{\"version\":1,\"instances\":[{\"instance\":{\"provider\":\"codex\",\"number\":2},"
        + "\"rootPath\":\"/tmp/codex-2\",\"label\":\"x\",\"origin\":\"adopted\"}]}"

    private func oldFormatFile() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-retired-deck-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("prefs.plist")
        let values: [String: Any] = [
            Self.retiredFlagKey: true,
            Self.retiredLayoutKey: Self.retiredLayout,
            Self.retiredSaltKey: Self.retiredSalt,
            Self.prefix + "hotkeySpec": "cmd+shift+k",
            Self.prefix + "hidesUsageButton": true,
            Self.prefix + "onboardingCompleted": true,
            Self.prefix + "onboardingStep": "features",
            Self.prefix + "signalPresentation": "symbol",
            Self.prefix + "usageAccountMode.codex": "api",
            Self.prefix + "accountInstances": Self.registry,
        ]
        let data = try PropertyListSerialization.data(
            fromPropertyList: values, format: .binary, options: 0)
        try data.write(to: url)
        return url
    }

    private func rawValues(_ url: URL) throws -> [String: Any] {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        return try XCTUnwrap(plist as? [String: Any])
    }

    func testAPreferencesFileWithDeckKeysLoadsEveryOtherSetting() throws {
        let store = SettingsStore(backing: PlistFileKeyValueStore(url: try oldFormatFile()))

        XCTAssertEqual(store.hotkeySpec, "cmd+shift+k")
        XCTAssertFalse(store.hotkeyDisabled)
        XCTAssertTrue(store.hidesUsageButton)
        XCTAssertTrue(store.onboardingCompleted)
        XCTAssertEqual(store.onboardingSetupStep, .features)
        XCTAssertEqual(store.signalPresentation, .symbol)
        XCTAssertEqual(store.usageAccountMode(for: "codex"), .api)
        XCTAssertEqual(store.accountInstances.instances.map(\.instance.rawValue), ["codex@2"])
    }

    func testAWriteKeepsTheRetiredKeysAndEveryOtherValue() throws {
        let url = try oldFormatFile()
        let store = SettingsStore(backing: PlistFileKeyValueStore(url: url))

        store.hotkeyDisabled = true
        store.signalPresentation = .dot

        let raw = try rawValues(url)
        XCTAssertEqual(raw[Self.retiredFlagKey] as? Bool, true)
        XCTAssertEqual(raw[Self.retiredLayoutKey] as? String, Self.retiredLayout)
        XCTAssertEqual(raw[Self.retiredSaltKey] as? String, Self.retiredSalt)
        XCTAssertEqual(raw[Self.prefix + "accountInstances"] as? String, Self.registry)
        XCTAssertEqual(raw[Self.prefix + "usageAccountMode.codex"] as? String, "api")
        XCTAssertTrue(store.hotkeyDisabled)
        XCTAssertEqual(store.signalPresentation, .dot)
        XCTAssertEqual(store.hotkeySpec, "cmd+shift+k")
        XCTAssertEqual(store.accountInstances.instances.map(\.instance.rawValue), ["codex@2"])
    }
}
