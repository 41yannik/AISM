import XCTest
import DomainCore
@testable import HookContract

final class OpenCodeUnknownStatusWireTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func wire(provider: String, name: String) throws -> WireEvent {
        let input = try JSONSerialization.data(withJSONObject: [
            "hook_event_name": name, "session_id": "s", "model": "zhipu/glm-4",
            "prompt": "PRIVATE_CANARY", "response": "PRIVATE_CANARY",
        ])
        return try HookEventMapper.wireEvent(
            hookJSON: input, provider: provider,
            eventID: name, observedAt: base, tty: nil, parentPID: nil, processTree: [])
    }

    func testOpenCodeUnknownRoundTripsExistingWireSchemaAndRedactsContentAndModel() throws {
        let input = try wire(provider: "opencode", name: "StatusUnknown")
        XCTAssertEqual(input.schemaVersion, 2)
        XCTAssertNil(input.modelID, "new lifecycle event does not widen model allowlist")
        let data = try JSONEncoder().encode(input)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("PRIVATE_CANARY"))
        let decoded = try JSONDecoder().decode(WireEvent.self, from: data)
        XCTAssertEqual(try HookEventMapper.sessionEvent(from: decoded, receivedAt: base).kind, .providerStatusUnknown)
        let old = try wire(provider: "opencode", name: "UserPromptSubmit")
        var legacyJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as? [String: Any])
        for key in ["eventSource", "modelVendor", "modelID"] { legacyJSON.removeValue(forKey: key) }
        let legacy = try JSONDecoder().decode(
            WireEvent.self,
            from: JSONSerialization.data(withJSONObject: legacyJSON))
        XCTAssertNil(legacy.eventSource, "missing optional source remains backward compatible")
        XCTAssertEqual(try HookEventMapper.sessionEvent(from: legacy, receivedAt: base).kind, .userPromptSubmit)
    }

    func testRelayAndReceiverRejectUnknownContractForOtherProvidersAndFutureEventNames() throws {
        XCTAssertThrowsError(try wire(provider: "qwen-code", name: "StatusUnknown"))
        var spoofed = try wire(provider: "opencode", name: "StatusUnknown")
        spoofed.provider = "qwen-code"
        XCTAssertThrowsError(try HookEventMapper.sessionEvent(from: spoofed, receivedAt: base))
        spoofed.provider = "opencode"
        spoofed.hookEventName = "FutureUnrecognizedOutcome"
        XCTAssertThrowsError(try HookEventMapper.sessionEvent(from: spoofed, receivedAt: base))
    }
}
