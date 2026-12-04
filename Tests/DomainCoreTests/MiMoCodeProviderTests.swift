import XCTest
@testable import DomainCore

/// MiMo Code is Xiaomi's OpenCode fork. It joins the catalog as its own
/// client, shares the OpenCode family's producer contract, and its models
/// normalize to the Xiaomi vendor without widening any other vendor rule.
final class MiMoCodeProviderTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    func testCatalogResolvesAliasesToTheMiMoClient() throws {
        for alias in ["mimo-code", "MiMo", "mimocode", "Xiaomi"] {
            XCTAssertEqual(AIProviderCatalog.canonicalID(alias), "mimo-code", alias)
        }
        let descriptor = try XCTUnwrap(AIProviderCatalog.descriptor(for: "mimo-code"))
        XCTAssertEqual(descriptor.displayName, "MiMo Code")
        XCTAssertEqual(descriptor.vendor, "Xiaomi")
        XCTAssertEqual(descriptor.coverage, .lifecycleHooks)
        XCTAssertEqual(
            descriptor.integrationLevel, .adapterAvailable,
            "no live acceptance yet, so no stronger integration claim")
        XCTAssertTrue(descriptor.channels.autoInstaller)
        XCTAssertEqual(descriptor.channels.localSource, .paths)
    }

    func testOpenCodeFamilyListsBothClientsAndTheirDatabases() {
        XCTAssertEqual(AIProviderCatalog.openCodeFamily.map(\.providerID), ["opencode", "mimo-code"])
        XCTAssertEqual(
            AIProviderCatalog.openCodeFamilyMember("mimo-code")?.databasePath,
            ".local/share/mimocode/mimocode.db")
        XCTAssertEqual(
            AIProviderCatalog.openCodeFamilyMember("opencode")?.databasePath,
            ".local/share/opencode/opencode.db")
        XCTAssertFalse(AIProviderCatalog.isOpenCodeFamily("qwen-code"))
        XCTAssertNil(
            AIProviderCatalog.openCodeFamilyMember("mimo"),
            "the family is keyed by canonical IDs only")
    }

    func testMiMoModelsNormalizeToXiaomi() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "MiMo-V2.5-Pro").identity,
            ModelIdentity(vendorID: "xiaomi", modelID: "mimo-v2.5-pro"))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "xiaomi", model: "mimo-v2.5").identity,
            ModelIdentity(vendorID: "xiaomi", modelID: "mimo-v2.5"))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "xiaomi", model: "claude-sonnet-4"),
            .rejected(.vendorConflict),
            "a MiMo client running a Claude model must not be labelled Xiaomi")
    }

    func testStatusUnknownAppliesToMiMoLikeOpenCode() throws {
        let key = SessionKey(provider: "mimo-code", providerSessionID: "s")
        func event(_ kind: EventKind, offset: TimeInterval) -> SessionEvent {
            SessionEvent(
                eventID: "mimo-\(offset)", schemaVersion: 2, source: .hook,
                observedAt: base.addingTimeInterval(offset),
                receivedAt: base.addingTimeInterval(offset),
                observation: SessionObservation(key: key), kind: kind)
        }
        let working = Reducer.reduce(.empty, event(.userPromptSubmit, offset: 0))
        let state = Reducer.reduce(working, event(.providerStatusUnknown, offset: 1))
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(
            SessionProjector.project(record, now: base.addingTimeInterval(1)).activity,
            .unknown)
    }
}
