import XCTest
@testable import DomainCore

final class ProviderCapabilityTests: XCTestCase {
    func testGrokChannelCapabilitiesReflectCurrentImplementation() throws {
        let grok = try XCTUnwrap(AIProviderCatalog.descriptor(for: "grok"))
        XCTAssertEqual(grok.id, "grok")
        XCTAssertEqual(grok.coverage, .lifecycleHooks)
        XCTAssertTrue(grok.channels.autoInstaller)
        XCTAssertEqual(grok.channels.localSource, .paths)
        XCTAssertTrue(grok.channels.defaultRelayNeedsProviderFlag)
    }

    func testClaudeCodeChannelCapabilities() throws {
        let claude = try XCTUnwrap(AIProviderCatalog.descriptor(for: "claude-code"))
        XCTAssertTrue(claude.channels.autoInstaller)
        XCTAssertEqual(claude.channels.localSource, .verified)
        XCTAssertFalse(claude.channels.defaultRelayNeedsProviderFlag)
    }

    func testKimiLocalSourceIsPathsAndGeminiIsDeclared() throws {
        let kimi = try XCTUnwrap(AIProviderCatalog.descriptor(for: "kimi-code"))
        XCTAssertEqual(kimi.channels.localSource, .paths)
        XCTAssertTrue(kimi.channels.autoInstaller)
        XCTAssertTrue(kimi.channels.defaultRelayNeedsProviderFlag)

        let gemini = try XCTUnwrap(AIProviderCatalog.descriptor(for: "gemini-cli"))
        XCTAssertEqual(gemini.channels.localSource, .declared)
        XCTAssertTrue(gemini.channels.autoInstaller)
        XCTAssertTrue(gemini.channels.defaultRelayNeedsProviderFlag)
    }

    func testCodexDoesNotRequireProviderFlagForDefaultRelay() throws {
        let codex = try XCTUnwrap(AIProviderCatalog.descriptor(for: "codex"))
        XCTAssertTrue(codex.channels.autoInstaller)
        XCTAssertEqual(codex.channels.localSource, .verified)
        XCTAssertFalse(codex.channels.defaultRelayNeedsProviderFlag)
    }

    func testStubProvidersHaveNoInstallerAndDeclaredSource() throws {
        for id in ["llama", "deepseek", "glm"] {
            let provider = try XCTUnwrap(AIProviderCatalog.descriptor(for: id))
            XCTAssertFalse(provider.channels.autoInstaller, id)
            XCTAssertEqual(provider.channels.localSource, .declared, id)
            XCTAssertTrue(provider.channels.defaultRelayNeedsProviderFlag, id)
        }
    }

    func testMistralVibeInstallsTurnCompletionHookWithDeclaredSource() throws {
        let vibe = try XCTUnwrap(AIProviderCatalog.descriptor(for: "mistral-vibe"))
        XCTAssertEqual(vibe.coverage, .turnCompletionOnly)
        XCTAssertTrue(vibe.channels.autoInstaller)
        XCTAssertEqual(vibe.channels.localSource, .declared)
        XCTAssertTrue(vibe.channels.defaultRelayNeedsProviderFlag)
    }

    /// VS Code and terminal coding agents: Cline and Droid install managed
    /// lifecycle hooks while Kilo Code stays an external-events status row
    /// until an installer is verified.
    func testExtendedCodingAgentsAreDeclaredStatusRows() throws {
        let kilo = try XCTUnwrap(AIProviderCatalog.descriptor(for: "kilo-code"))
        XCTAssertEqual(kilo.coverage, .externalEventsOnly)
        XCTAssertFalse(kilo.channels.autoInstaller)
        XCTAssertEqual(kilo.channels.localSource, .declared)
        XCTAssertTrue(kilo.channels.defaultRelayNeedsProviderFlag)
    }

    func testClineAndDroidInstallLifecycleHooksWithDeclaredSource() throws {
        for id in ["cline", "droid"] {
            let provider = try XCTUnwrap(AIProviderCatalog.descriptor(for: id))
            XCTAssertEqual(provider.coverage, .lifecycleHooks, id)
            XCTAssertTrue(provider.channels.autoInstaller, id)
            XCTAssertEqual(provider.channels.localSource, .declared, id)
            XCTAssertTrue(provider.channels.defaultRelayNeedsProviderFlag, id)
        }
    }

    /// Clients removed from the catalog on 2026-09-23 because nobody used
    /// them: their names no longer resolve, so their events are rejected
    /// like any other unknown provider instead of creating session rows.
    func testRemovedCodingAgentsAreNoLongerCatalogued() {
        for name in [
            "roo-code", "Roo Code", "aider", "goose", "Block",
            "crush", "Charm", "amp", "Sourcegraph",
        ] {
            XCTAssertNil(AIProviderCatalog.canonicalID(name), name)
        }
        XCTAssertFalse(
            AIProviderCatalog.all.contains {
                ["roo-code", "aider", "goose", "crush", "amp"].contains($0.id)
            })
    }

    func testQwenLocalSourceIsPathsWithInstaller() throws {
        let qwen = try XCTUnwrap(AIProviderCatalog.descriptor(for: "qwen-code"))
        XCTAssertEqual(qwen.channels.localSource, .paths)
        XCTAssertTrue(qwen.channels.autoInstaller)
        XCTAssertTrue(qwen.channels.defaultRelayNeedsProviderFlag)
    }

    /// OpenCode ships as a lifecycle client with a managed plugin bridge
    /// (OC3): it installs, but claims no local files until a real local
    /// layout is verified. This pins the D3 contract: the catalog entry must
    /// not imply coverage the producer does not deliver.
    func testOpenCodeInstallsButClaimsNoLocalSource() throws {
        let opencode = try XCTUnwrap(AIProviderCatalog.descriptor(for: "opencode"))
        XCTAssertEqual(opencode.coverage, .lifecycleHooks)
        XCTAssertTrue(opencode.channels.autoInstaller)
        XCTAssertEqual(opencode.channels.localSource, .paths)
        XCTAssertTrue(opencode.channels.defaultRelayNeedsProviderFlag)
    }
}
