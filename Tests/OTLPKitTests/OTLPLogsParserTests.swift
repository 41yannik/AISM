import XCTest
import DomainCore
@testable import OTLPKit

final class OTLPLogsParserTests: XCTestCase {
    func testMapsAllowlistedLifecycleAttributesAndDropsBody() throws {
        let payload = exportRequest(
            resourceAttributes: [
                "service.name": "codex",
                "service.version": "1.2.3",
            ],
            logAttributes: [
                "thread.id": "thread-1",
                "event.name": "turn.completed",
                "cwd": "/tmp/project",
                "prompt": "SECRET-PROMPT",
            ],
            body: "SECRET-RESPONSE")

        let result = try OTLPLogsParser.parse(
            payload, receivedAt: Date(timeIntervalSince1970: 100))
        let event = try XCTUnwrap(result.events.first)

        XCTAssertEqual(result.diagnostics.mappedEvents, 1)
        XCTAssertEqual(event.observation.key.provider, "codex")
        XCTAssertEqual(event.observation.key.providerSessionID, "thread-1")
        XCTAssertEqual(event.observation.cwd, "/tmp/project")
        XCTAssertEqual(event.providerVersion, "1.2.3")
        XCTAssertEqual(event.source, .openTelemetry)
        XCTAssertEqual(event.kind, .stop(windowFocused: false))
        let encoded = try JSONEncoder().encode(event)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("SECRET"))
    }

    /// Audit lead 3: any local process can post a record, and a path that is
    /// not absolute could reach an editor launcher as an option. The record
    /// still maps; only the path is dropped.
    func testANonAbsolutePathArrivesAsNil() throws {
        for path in ["relative/x", "-rf", "--foo", "~/project"] {
            let payload = exportRequest(
                resourceAttributes: ["service.name": "codex"],
                logAttributes: [
                    "thread.id": "thread-1", "event.name": "turn.started",
                    "cwd": path, "workspace.root": path,
                ])
            let event = try XCTUnwrap(OTLPLogsParser.parse(payload).events.first, path)
            XCTAssertNil(event.observation.cwd, "cwd \(path) kept")
            XCTAssertNil(event.observation.workspaceRoot, "workspace root \(path) kept")
        }
        let payload = exportRequest(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: [
                "thread.id": "thread-1", "event.name": "turn.started",
                "cwd": "/tmp/project", "workspace.root": "/tmp/project",
            ])
        let event = try XCTUnwrap(OTLPLogsParser.parse(payload).events.first)
        XCTAssertEqual(event.observation.cwd, "/tmp/project", "an absolute path stays")
        XCTAssertEqual(event.observation.workspaceRoot, "/tmp/project")
    }

    func testUnknownEventDoesNotCreateAConfidentState() throws {
        let payload = exportRequest(
            resourceAttributes: ["service.name": "gemini-cli"],
            logAttributes: [
                "session.id": "session-1",
                "event.name": "token.usage",
            ])

        let result = try OTLPLogsParser.parse(payload)

        XCTAssertTrue(result.events.isEmpty)
        XCTAssertEqual(result.diagnostics.ignoredRecords, 1)
    }

    /// A promptly delivered record is what OTel is good at: exact evidence.
    func testFreshRecordKeepsTheSourceConfidence() throws {
        let payload = exportRequest(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: ["thread.id": "t", "event.name": "turn.started"],
            observedAtNanos: 100 * 1_000_000_000)

        let result = try OTLPLogsParser.parse(
            payload, receivedAt: Date(timeIntervalSince1970: 102))
        let event = try XCTUnwrap(result.events.first)

        XCTAssertNil(event.evidenceConfidence, "source default (exact) applies")
    }

    /// A batched or backfilled record describes a past moment. Presenting it as
    /// exact is precisely how the monitor would become confidently wrong.
    func testLongBatchedRecordIsDowngradedToHeuristic() throws {
        let payload = exportRequest(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: [
                "thread.id": "t",
                "event.name": "approval.request",
            ],
            observedAtNanos: 100 * 1_000_000_000)

        let result = try OTLPLogsParser.parse(
            payload,
            receivedAt: Date(
                timeIntervalSince1970: 100 + OTLPLogsParser.maximumExactDeliveryLag + 15))
        let event = try XCTUnwrap(result.events.first)

        XCTAssertEqual(event.evidenceConfidence, .heuristic)
        XCTAssertEqual(
            event.kind, .notification(.permissionPrompt),
            "the state itself is still reported, only its grade drops")
    }

    func testParentIDIsAllowlistedWhileBodyAndPromptRemainAbsent() throws {
        let payload = exportRequest(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: [
                "thread.id": "child-1",
                "parent.session.id": "root-1",
                "event.name": "turn.started",
                "prompt": "SECRET-PROMPT",
            ],
            body: "SECRET-RESPONSE")

        let event = try XCTUnwrap(OTLPLogsParser.parse(payload).events.first)

        XCTAssertEqual(event.observation.parentSessionID, "root-1")
        let encoded = String(decoding: try JSONEncoder().encode(event), as: UTF8.self)
        XCTAssertFalse(encoded.contains("SECRET"))
    }

    func testInvalidParentIDsAreDiscardedWithoutDiscardingStatus() throws {
        for invalidParent in [
            "child-1",
            "root\u{0007}",
            String(repeating: "p", count: OTLPLogsParser.maximumIdentifierBytes + 1),
        ] {
            let payload = exportRequest(
                resourceAttributes: ["service.name": "codex"],
                logAttributes: [
                    "thread.id": "child-1",
                    "parent_session_id": invalidParent,
                    "event.name": "turn.started",
                ])

            let event = try XCTUnwrap(OTLPLogsParser.parse(payload).events.first)
            XCTAssertNil(event.observation.parentSessionID)
        }
    }

    func testRejectsMalformedAndOversizedProtobuf() {
        XCTAssertThrowsError(try OTLPLogsParser.parse(Data([0x0a, 0xff])))
        // Truncated wire-type-1 fixed64 field (< 8 payload bytes) must fail closed.
        XCTAssertThrowsError(try OTLPLogsParser.parse(Data([0x09, 0x01, 0x02, 0x03])))
        XCTAssertThrowsError(
            try OTLPLogsParser.parse(
                Data(repeating: 0, count: OTLPLogsParser.maximumPayloadBytes + 1)))
    }

    func testFixed64ObservedTimeFallbackAndVarintFallback() throws {
        let received = Date(timeIntervalSince1970: 1_000)
        let observedOnly = exportRequest(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: ["thread.id": "t-obs", "event.name": "turn.started"],
            observedTimeUnixNanos: 950 * 1_000_000_000)
        let observedEvent = try XCTUnwrap(
            OTLPLogsParser.parse(observedOnly, receivedAt: received).events.first)
        XCTAssertEqual(observedEvent.observedAt.timeIntervalSince1970, 950, accuracy: 0.001)
        XCTAssertEqual(observedEvent.evidenceConfidence, .heuristic)

        // Legacy varint encoding stays readable only when fixed64 is absent.
        let varintPayload = exportRequestWithVarintTimestamp(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: ["thread.id": "t-var", "event.name": "turn.started"],
            timeUnixNanos: 995 * 1_000_000_000)
        let varintEvent = try XCTUnwrap(
            OTLPLogsParser.parse(varintPayload, receivedAt: received).events.first)
        XCTAssertEqual(varintEvent.observedAt.timeIntervalSince1970, 995, accuracy: 0.001)
        XCTAssertNil(varintEvent.evidenceConfidence)
    }

    func testFutureOTLPRecordClampsToReceivedAtAndNeverBlocksLaterHookStop() throws {
        let received = Date(timeIntervalSince1970: 2_000)
        // +299s future skew: clamps to receivedAt so a hook Stop 1s later wins.
        let nearFuture = exportRequest(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: ["thread.id": "t-1", "event.name": "turn.started"],
            observedAtNanos: UInt64(2_299) * 1_000_000_000)
        let otlpEvent = try XCTUnwrap(
            OTLPLogsParser.parse(nearFuture, receivedAt: received).events.first)
        XCTAssertEqual(otlpEvent.observedAt, received)
        XCTAssertNil(otlpEvent.evidenceConfidence)

        var state = MonitorState.empty
        state = Reducer.reduce(state, otlpEvent)
        // Immediate +1s hook Stop is accepted by Reducer (not blocked by +299s),
        // and +3s hook Stop clears the 2s cross-sensor exactConflictWindow too.
        let immediateStop = SessionEvent(
            eventID: "hook-stop-immediate",
            schemaVersion: 2,
            source: .hook,
            observedAt: received.addingTimeInterval(1),
            receivedAt: received.addingTimeInterval(1),
            observation: SessionObservation(
                key: SessionKey(provider: "codex", providerSessionID: "t-1"),
                cwd: "/tmp/project"),
            kind: .stop(windowFocused: false))
        let afterImmediate = Reducer.reduce(state, immediateStop)
        XCTAssertEqual(
            afterImmediate.sessions["codex#t-1"]?.evidence.providerStatus?.activity,
            .turnFinished)

        let hookStop = SessionEvent(
            eventID: "hook-stop-1",
            schemaVersion: 2,
            source: .hook,
            observedAt: received.addingTimeInterval(3),
            receivedAt: received.addingTimeInterval(3),
            observation: SessionObservation(
                key: SessionKey(provider: "codex", providerSessionID: "t-1"),
                cwd: "/tmp/project"),
            kind: .stop(windowFocused: false))
        state = Reducer.reduce(state, hookStop)
        let record = try XCTUnwrap(state.sessions["codex#t-1"])
        let projected = SessionProjector.project(record, now: received.addingTimeInterval(4))
        XCTAssertEqual(projected.activity, .turnFinished)
        XCTAssertEqual(projected.confidence, .exact)

        // >300s future skew: clamps to receivedAt and degrades confidence to heuristic.
        let farFuture = exportRequest(
            resourceAttributes: ["service.name": "codex"],
            logAttributes: ["thread.id": "t-2", "event.name": "turn.started"],
            observedAtNanos: UInt64(2_600) * 1_000_000_000)
        let skewedEvent = try XCTUnwrap(
            OTLPLogsParser.parse(farFuture, receivedAt: received).events.first)
        XCTAssertEqual(skewedEvent.observedAt, received)
        XCTAssertEqual(skewedEvent.evidenceConfidence, .heuristic)
    }

    // MARK: Tiny protobuf fixture encoder

    private func exportRequest(
        resourceAttributes: [String: String],
        logAttributes: [String: String],
        body: String? = nil,
        observedAtNanos: UInt64? = nil,
        observedTimeUnixNanos: UInt64? = nil
    ) -> Data {
        let resource = message(
            resourceAttributes.sorted(by: { $0.key < $1.key }).map {
                field(1, message: keyValue($0.key, $0.value))
            })
        var logFields = logAttributes.sorted(by: { $0.key < $1.key }).map {
            field(6, message: keyValue($0.key, $0.value))
        }
        if let observedAtNanos {
            logFields.insert(fixed64Field(1, observedAtNanos), at: 0)
        }
        if let observedTimeUnixNanos {
            logFields.append(fixed64Field(11, observedTimeUnixNanos))
        }
        if let body {
            logFields.append(field(5, message: stringValue(body)))
        }
        let log = message(logFields)
        let scopeLogs = field(2, message: log)
        let resourceLogs = message([
            field(1, message: resource),
            field(2, message: scopeLogs),
        ])
        return field(1, message: resourceLogs)
    }

    private func exportRequestWithVarintTimestamp(
        resourceAttributes: [String: String],
        logAttributes: [String: String],
        timeUnixNanos: UInt64
    ) -> Data {
        let resource = message(
            resourceAttributes.sorted(by: { $0.key < $1.key }).map {
                field(1, message: keyValue($0.key, $0.value))
            })
        var logFields = logAttributes.sorted(by: { $0.key < $1.key }).map {
            field(6, message: keyValue($0.key, $0.value))
        }
        var varintTime = varint(1 << 3)
        varintTime.append(varint(timeUnixNanos))
        logFields.insert(varintTime, at: 0)
        let log = message(logFields)
        let scopeLogs = field(2, message: log)
        let resourceLogs = message([
            field(1, message: resource),
            field(2, message: scopeLogs),
        ])
        return field(1, message: resourceLogs)
    }

    private func keyValue(_ key: String, _ value: String) -> Data {
        message([
            field(1, string: key),
            field(2, message: stringValue(value)),
        ])
    }

    private func stringValue(_ value: String) -> Data {
        field(1, string: value)
    }

    /// LogRecord.time_unix_nano and observed_time_unix_nano use Protobuf wire type 1 (fixed64).
    private func fixed64Field(_ number: UInt64, _ value: UInt64) -> Data {
        var result = varint((number << 3) | 1)
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { result.append(contentsOf: $0) }
        return result
    }

    private func message(_ fields: [Data]) -> Data {
        fields.reduce(into: Data()) { $0.append($1) }
    }

    private func field(_ number: UInt64, string: String) -> Data {
        field(number, bytes: Data(string.utf8))
    }

    private func field(_ number: UInt64, message: Data) -> Data {
        field(number, bytes: message)
    }

    private func field(_ number: UInt64, bytes: Data) -> Data {
        var result = varint((number << 3) | 2)
        result.append(varint(UInt64(bytes.count)))
        result.append(bytes)
        return result
    }

    private func varint(_ input: UInt64) -> Data {
        var value = input
        var bytes: [UInt8] = []
        repeat {
            var byte = UInt8(value & 0x7f)
            value >>= 7
            if value != 0 { byte |= 0x80 }
            bytes.append(byte)
        } while value != 0
        return Data(bytes)
    }
}
