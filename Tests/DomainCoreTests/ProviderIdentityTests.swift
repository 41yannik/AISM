import XCTest
@testable import DomainCore

final class ProviderIdentityTests: XCTestCase {
    func testRequestedProviderAliasesResolveToCanonicalClients() {
        XCTAssertEqual(AIProviderCatalog.canonicalID("Anthropic"), "claude-code")
        XCTAssertEqual(AIProviderCatalog.canonicalID("OpenAI"), "codex")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Google"), "gemini-cli")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Grog"), "grok")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Kimi"), "kimi-code")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Gwen"), "qwen-code")
        XCTAssertEqual(AIProviderCatalog.canonicalID("DeepSeek"), "deepseek")
        XCTAssertEqual(AIProviderCatalog.canonicalID("ChatGLM"), "glm")
        XCTAssertEqual(AIProviderCatalog.canonicalID("OpenCode"), "opencode")
        XCTAssertEqual(AIProviderCatalog.canonicalID("open-code"), "opencode")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Meta"), "llama")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Mistral"), "mistral-vibe")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Cline"), "cline")
        XCTAssertEqual(AIProviderCatalog.canonicalID("claude-dev"), "cline")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Kilo"), "kilo-code")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Droid"), "droid")
        XCTAssertEqual(AIProviderCatalog.canonicalID("Factory"), "droid")
    }

    func testProviderCoverageDoesNotClaimUniversalPolling() {
        XCTAssertEqual(AIProviderCatalog.descriptor(for: "Meta")?.coverage, .externalEventsOnly)
        XCTAssertEqual(AIProviderCatalog.descriptor(for: "Mistral")?.coverage, .turnCompletionOnly)
    }

    func testIntegrationReadinessDistinguishesManagedRealAndAdapterSources() {
        XCTAssertEqual(AIProviderCatalog.descriptor(for: "claude")?.integrationLevel, .automaticallyManaged)
        XCTAssertEqual(AIProviderCatalog.descriptor(for: "codex")?.integrationLevel, .realClientTested)
        XCTAssertEqual(AIProviderCatalog.descriptor(for: "gemini")?.integrationLevel, .adapterAvailable)
    }
}
