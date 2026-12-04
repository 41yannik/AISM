import XCTest
@testable import DomainCore

/// Muse Code joins the catalog as its own client. Model ids normalize to
/// Meta, while the vendor alias `meta` stays the Llama client.
final class MuseCodeProviderTests: XCTestCase {
    func testCatalogResolvesAliasesToTheMuseClient() throws {
        for alias in ["muse", "muse-code", "musecode"] {
            XCTAssertEqual(AIProviderCatalog.canonicalID(alias), "muse-code", alias)
        }
        let descriptor = try XCTUnwrap(AIProviderCatalog.descriptor(for: "muse-code"))
        XCTAssertEqual(descriptor.displayName, "Muse Code")
        XCTAssertEqual(descriptor.vendor, "Meta")
        XCTAssertEqual(descriptor.coverage, .lifecycleHooks)
        XCTAssertEqual(descriptor.integrationLevel, .adapterAvailable)
        XCTAssertEqual(descriptor.channels.localSource, .paths)
        XCTAssertTrue(descriptor.channels.autoInstaller)
    }

    func testMetaAliasStaysLlamaAndMuseIsNotOpenCodeFamily() {
        XCTAssertEqual(AIProviderCatalog.canonicalID("meta"), "llama")
        XCTAssertEqual(AIProviderCatalog.canonicalID("google"), "gemini-cli")
        XCTAssertEqual(AIProviderCatalog.canonicalID("gemini"), "gemini-cli")
        XCTAssertFalse(AIProviderCatalog.isOpenCodeFamily("muse-code"))
    }

    func testMuseModelsNormalizeToMeta() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "muse-spark-1.3").identity,
            ModelIdentity(vendorID: "meta", modelID: "muse-spark-1.3"))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "meta", model: "muse-wonder-1.0").identity,
            ModelIdentity(vendorID: "meta", modelID: "muse-wonder-1.0"))
    }
}
