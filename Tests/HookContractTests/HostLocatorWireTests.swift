import XCTest
import DomainCore
@testable import HookContract

final class HostLocatorWireTests: XCTestCase {

    private func wire(
        hostProgram: String? = nil,
        hostWindowToken: String? = nil
    ) -> WireEvent {
        WireEvent(
            schemaVersion: HookEventMapper.wireSchemaVersion,
            eventID: "e1",
            provider: "claude-code",
            providerSessionID: "s1",
            hookEventName: "SessionStart",
            notificationType: nil,
            cwd: "/repo",
            tty: nil,
            parentPID: nil,
            processTree: [],
            observedAtMicros: Int64(Date().timeIntervalSince1970 * 1_000_000),
            eventSource: .hook,
            hostProgram: hostProgram,
            hostWindowToken: hostWindowToken)
    }

    // MARK: Accepted

    func testAValidLocatorReachesTheObservation() throws {
        let event = try HookEventMapper.sessionEvent(
            from: wire(
                hostProgram: "vsCodeFamily",
                hostWindowToken: "vsCodeFamily:0123456789abcdef"),
            receivedAt: Date())

        XCTAssertEqual(event.observation.hostProgram, "vsCodeFamily")
        XCTAssertEqual(event.observation.hostWindowToken, "vsCodeFamily:0123456789abcdef")
    }

    func testAPaneTokenIsAccepted() throws {
        let event = try HookEventMapper.sessionEvent(
            from: wire(hostProgram: "tmux", hostWindowToken: "tmux:12"),
            receivedAt: Date())

        XCTAssertEqual(event.observation.hostWindowToken, "tmux:12")
    }

    /// An old relay sends neither field. Optional means schema 2 still decodes.
    func testAnOldRelayWithoutTheLocatorStillDecodes() throws {
        let event = try HookEventMapper.sessionEvent(from: wire(), receivedAt: Date())

        XCTAssertNil(event.observation.hostProgram)
        XCTAssertNil(event.observation.hostWindowToken)
        XCTAssertEqual(event.schemaVersion, 2, "no schema bump for an optional field")
    }

    // MARK: Refused

    func testAnUnknownProgramIsRefused() {
        XCTAssertThrowsError(
            try HookEventMapper.sessionEvent(
                from: wire(hostProgram: "definitelyNotAHost"), receivedAt: Date()))
    }

    /// The shape check is what guarantees no path or socket got through, even
    /// if a relay were compromised or replaced.
    func testAPathShapedTokenIsRefused() {
        for token in [
            "vsCodeFamily:/var/folders/T/vscode-ipc.sock",
            "/tmp/handle",
            "vsCodeFamily:0123456789abcdefEXTRA",
            "unknownClass:0123456789abcdef",
            "vsCodeFamily:",
            ":0123456789abcdef",
            "vsCodeFamily:zzzzzzzzzzzzzzzz",
        ] {
            XCTAssertThrowsError(
                try HookEventMapper.sessionEvent(
                    from: wire(hostWindowToken: token), receivedAt: Date()),
                "accepted: \(token)")
        }
    }

    func testAControlCharacterIsRefused() {
        XCTAssertThrowsError(
            try HookEventMapper.sessionEvent(
                from: wire(hostWindowToken: "vsCodeFamily:0123456789ab\u{0}def"),
                receivedAt: Date()))
    }

    func testAnOversizedTokenIsRefused() {
        let long = "vsCodeFamily:" + String(repeating: "a", count: 300)

        XCTAssertThrowsError(
            try HookEventMapper.sessionEvent(
                from: wire(hostWindowToken: long), receivedAt: Date()))
    }

    /// The wire event is encoded to disk in the spool; it must never carry a
    /// handle even when the producer is buggy.
    func testTheEncodedWireEventNeverContainsAPathSeparatorFromTheLocator() throws {
        let encoded = try JSONEncoder().encode(
            wire(
                hostProgram: "vsCodeFamily",
                hostWindowToken: "vsCodeFamily:0123456789abcdef"))
        let text = String(decoding: encoded, as: UTF8.self)

        XCTAssertTrue(text.contains("vsCodeFamily:0123456789abcdef"))
        XCTAssertFalse(text.contains(".sock"))
    }

    // MARK: Contract vocabulary

    func testTheVocabularyIsClosed() {
        XCTAssertTrue(HostLocatorContract.isKnownProgram("vsCodeFamily"))
        XCTAssertFalse(HostLocatorContract.isKnownProgram("vscodefamily"))
        XCTAssertFalse(HostLocatorContract.isKnownProgram(""))
    }

    func testPaneIdentifierRuleRejectsAnythingButDigits() {
        XCTAssertTrue(HostLocatorContract.isPaneIdentifier("12"))
        XCTAssertFalse(HostLocatorContract.isPaneIdentifier(""))
        XCTAssertFalse(HostLocatorContract.isPaneIdentifier("12345678901"))
        XCTAssertFalse(HostLocatorContract.isPaneIdentifier("1a"))
        XCTAssertFalse(HostLocatorContract.isPaneIdentifier("/1"))
    }
}
