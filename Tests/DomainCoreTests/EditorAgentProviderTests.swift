import XCTest
import DomainCore

final class EditorAgentProviderTests: XCTestCase {
    func testCursorAndAntigravityResolveWithoutTakingGeminiOrMeta() {
        XCTAssertEqual(AIProviderCatalog.canonicalID("cursor"), "cursor")
        XCTAssertEqual(AIProviderCatalog.canonicalID("antigravity"), "antigravity")
        XCTAssertEqual(AIProviderCatalog.canonicalID("anti-gravity"), "antigravity")
        XCTAssertEqual(AIProviderCatalog.canonicalID("agy"), "antigravity")
        XCTAssertEqual(AIProviderCatalog.canonicalID("google"), "gemini-cli")
        XCTAssertEqual(AIProviderCatalog.canonicalID("gemini"), "gemini-cli")
        XCTAssertEqual(AIProviderCatalog.canonicalID("meta"), "llama")
        let cursor = try! XCTUnwrap(AIProviderCatalog.descriptor(for: "cursor"))
        XCTAssertEqual(cursor.displayName, "Cursor")
        XCTAssertEqual(cursor.coverage, .lifecycleHooks)
        XCTAssertEqual(cursor.integrationLevel, .adapterAvailable)
        XCTAssertEqual(cursor.channels.localSource, .none)
        XCTAssertTrue(cursor.channels.autoInstaller)
        XCTAssertTrue(cursor.channels.defaultRelayNeedsProviderFlag)
        let antigravity = try! XCTUnwrap(AIProviderCatalog.descriptor(for: "antigravity"))
        XCTAssertTrue(antigravity.channels.autoInstaller)
        XCTAssertTrue(antigravity.channels.defaultRelayNeedsProviderFlag)
        XCTAssertEqual(antigravity.displayName, "Antigravity")
        XCTAssertEqual(antigravity.vendor, "Google")
        XCTAssertEqual(antigravity.channels.localSource, .paths)
    }
}
