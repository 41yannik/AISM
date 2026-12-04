import XCTest
@testable import HookContract

/// MiMo Code runs AISM's OpenCode plugin bridge, so the relay boundary accepts
/// its `StatusUnknown` contract and structured model field on lifecycle events.
final class MiMoCodeWireTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func wire(_ name: String, model: String? = nil) throws -> WireEvent {
        var object: [String: Any] = [
            "hook_event_name": name, "session_id": "ses_1", "prompt": "PRIVATE_CANARY",
        ]
        if let model { object["model"] = model }
        return try HookEventMapper.wireEvent(
            hookJSON: JSONSerialization.data(withJSONObject: object), provider: "mimo",
            eventID: name, observedAt: base, tty: nil, parentPID: nil, processTree: [])
    }

    func testRelayCanonicalizesTheProviderAndAcceptsStatusUnknown() throws {
        let unknown = try wire("StatusUnknown")
        XCTAssertEqual(unknown.provider, "mimo-code")
        XCTAssertFalse(
            String(decoding: try JSONEncoder().encode(unknown), as: UTF8.self)
                .contains("PRIVATE_CANARY"))
        XCTAssertEqual(
            try HookEventMapper.sessionEvent(from: unknown, receivedAt: base).kind,
            .providerStatusUnknown)
    }

    func testModelFieldNormalizesOnLifecycleEventsAndStaysClosedElsewhere() throws {
        for name in ["SessionStart", "UserPromptSubmit", "Stop"] {
            let mapped = try wire(name, model: "mimo-v2.5-pro")
            XCTAssertEqual(mapped.modelVendor, "xiaomi", name)
            XCTAssertEqual(mapped.modelID, "mimo-v2.5-pro", name)
        }
        XCTAssertNil(try wire("PermissionRequest", model: "mimo-v2.5-pro").modelID)
    }
}
