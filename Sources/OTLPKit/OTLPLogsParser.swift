import CryptoKit
import Foundation
import DomainCore

public enum OTLPLogsParserError: Error, Equatable {
    case malformedProtobuf
    case oversizedPayload
}

public struct OTLPStructuralDiagnostics: Equatable, Sendable {
    public var resourceLogs: Int
    public var logRecords: Int
    public var mappedEvents: Int
    public var ignoredRecords: Int

    public init(
        resourceLogs: Int = 0,
        logRecords: Int = 0,
        mappedEvents: Int = 0,
        ignoredRecords: Int = 0
    ) {
        self.resourceLogs = resourceLogs
        self.logRecords = logRecords
        self.mappedEvents = mappedEvents
        self.ignoredRecords = ignoredRecords
    }
}

public struct OTLPParseResult: Sendable {
    public var events: [SessionEvent]
    public var diagnostics: OTLPStructuralDiagnostics

    public init(events: [SessionEvent], diagnostics: OTLPStructuralDiagnostics) {
        self.events = events
        self.diagnostics = diagnostics
    }
}

/// Minimal OTLP Logs protobuf decoder. It intentionally has no representation
/// for LogRecord.body, arbitrary attributes, trace IDs or span IDs. Only
/// fixed structural keys needed for lifecycle tracking can cross this boundary.
public enum OTLPLogsParser {
    public static let maximumPayloadBytes = 1_048_576
    public static let maximumIdentifierBytes = 512
    /// Beyond this delivery lag an OTLP record is recovery evidence, not a
    /// statement about the current turn. Normal exporter batch windows are a
    /// few seconds, so this only catches genuinely late or backfilled data.
    public static let maximumExactDeliveryLag: TimeInterval = 30
    /// Future skew tolerance matching `HookEventMapper.maxFutureSkew`. Any
    /// future stamp is still clamped to `receivedAt`, and skew beyond this
    /// window downgrades confidence to `.heuristic`.
    public static let maximumFutureSkew: TimeInterval = 300

    private static let allowedAttributeKeys: Set<String> = [
        "service.name", "service.version", "provider",
        "session.id", "session_id", "conversation.id", "conversation_id",
        "thread.id", "thread_id", "gen_ai.conversation.id", "codex.thread.id",
        "parent.session.id", "parent_session_id",
        "event.name", "event_name", "status",
        "cwd", "workspace.root", "workspace_root",
    ]

    public static func parse(
        _ data: Data,
        receivedAt: Date = Date()
    ) throws -> OTLPParseResult {
        guard data.count <= maximumPayloadBytes else {
            throw OTLPLogsParserError.oversizedPayload
        }
        let root = try ProtoMessage(data)
        var diagnostics = OTLPStructuralDiagnostics()
        var events: [SessionEvent] = []
        var recordIndex = 0

        for resourceLogData in root.bytesFields(1) {
            diagnostics.resourceLogs += 1
            let resourceLogs = try ProtoMessage(resourceLogData)
            var resourceAttributes: [String: String] = [:]
            if let resource = resourceLogs.bytesFields(1).first {
                resourceAttributes = try attributes(from: ProtoMessage(resource), field: 1)
            }
            for scopeLogData in resourceLogs.bytesFields(2) {
                let scopeLogs = try ProtoMessage(scopeLogData)
                for logData in scopeLogs.bytesFields(2) {
                    diagnostics.logRecords += 1
                    let event = try map(
                        logData,
                        resourceAttributes: resourceAttributes,
                        recordIndex: recordIndex,
                        receivedAt: receivedAt)
                    recordIndex += 1
                    if let event {
                        events.append(event)
                        diagnostics.mappedEvents += 1
                    } else {
                        diagnostics.ignoredRecords += 1
                    }
                }
            }
        }
        return OTLPParseResult(events: events, diagnostics: diagnostics)
    }

    private static func map(
        _ data: Data,
        resourceAttributes: [String: String],
        recordIndex: Int,
        receivedAt: Date
    ) throws -> SessionEvent? {
        let log = try ProtoMessage(data)
        var values = resourceAttributes
        for (key, value) in try attributes(from: log, field: 6) {
            values[key] = value
        }
        if let eventName = log.stringFields(12).first, !eventName.isEmpty {
            values["event.name"] = eventName
        }
        guard let provider = canonicalProvider(values),
            let sessionID = firstValue(
                values,
                keys: [
                    "session.id", "session_id", "conversation.id", "conversation_id",
                    "thread.id", "thread_id", "gen_ai.conversation.id", "codex.thread.id",
                ]),
            isValidOpaqueIdentifier(sessionID),
            let rawEvent = firstValue(
                values, keys: ["event.name", "event_name"]),
            let kind = eventKind(name: rawEvent, status: values["status"])
        else {
            return nil
        }
        let observedAt: Date
        if let nanos = timestampNanos(in: log, field: 1) {
            observedAt = Date(timeIntervalSince1970: Double(nanos) / 1_000_000_000)
        } else if let nanos = timestampNanos(in: log, field: 11) {
            observedAt = Date(timeIntervalSince1970: Double(nanos) / 1_000_000_000)
        } else {
            observedAt = receivedAt
        }
        let futureSkew = observedAt.timeIntervalSince(receivedAt)
        let safeObservedAt = min(observedAt, receivedAt)
        // Hash the raw observed time, not the clamped one: an exporter retry
        // of a future-stamped record must keep its event ID so the store
        // still deduplicates it.
        let digestInput = [
            provider, sessionID, rawEvent,
            String(Int64(observedAt.timeIntervalSince1970 * 1_000_000)),
            String(recordIndex),
        ].joined(separator: "\u{1f}")
        let digest = SHA256.hash(data: Data(digestInput.utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        // A record that reaches us long after it was observed describes a past
        // moment, not the present one. Exporters batch, and a provider may
        // backfill a session AISM started in the middle of. Treating those as
        // exact is how a monitor becomes confidently wrong. Likewise, a clock
        // skewed more than 300 s ahead of arrival cannot claim exactness.
        let deliveryLag = receivedAt.timeIntervalSince(safeObservedAt)
        let confidence: EvidenceConfidence? =
            (deliveryLag > maximumExactDeliveryLag || futureSkew > maximumFutureSkew)
            ? .heuristic : nil
        let parentSessionID = firstValue(
            values, keys: ["parent.session.id", "parent_session_id"]
        )
        .flatMap {
            isValidOpaqueIdentifier($0) && $0 != sessionID ? $0 : nil
        }
        return SessionEvent(
            eventID: "otlp-\(digest)",
            schemaVersion: 2,
            source: .openTelemetry,
            sensorID: SensorID(kind: .openTelemetry, instance: "otlp-http"),
            providerVersion: values["service.version"],
            observedAt: safeObservedAt,
            receivedAt: receivedAt,
            observation: SessionObservation(
                key: SessionKey(provider: provider, providerSessionID: sessionID),
                // Any local process can post a record, and a path that is not
                // absolute could reach an editor launcher as an option.
                cwd: values["cwd"].flatMap(absolutePath),
                workspaceRoot: firstValue(
                    values, keys: ["workspace.root", "workspace_root"]
                ).flatMap(absolutePath),
                parentSessionID: parentSessionID),
            kind: kind,
            evidenceConfidence: confidence)
    }

    private static func absolutePath(_ path: String) -> String? {
        path.hasPrefix("/") ? path : nil
    }

    private static func isValidOpaqueIdentifier(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= maximumIdentifierBytes
            && !value.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) }
    }

    private static func canonicalProvider(_ values: [String: String]) -> String? {
        if let explicit = values["provider"],
            let canonical = AIProviderCatalog.canonicalID(explicit)
        {
            return canonical
        }
        let service = (values["service.name"] ?? "").lowercased()
        if service.contains("codex") { return "codex" }
        if service.contains("gemini") { return "gemini-cli" }
        if service.contains("claude") { return "claude-code" }
        if service.contains("kimi") { return "kimi-code" }
        return nil
    }

    private static func eventKind(name: String, status: String?) -> EventKind? {
        let value = name.lowercased()
            .replacingOccurrences(of: "_", with: ".")
            .replacingOccurrences(of: "-", with: ".")
        if value.contains("permission.request") || value.contains("approval.request") {
            return .notification(.permissionPrompt)
        }
        if value.contains("permission.result") || value.contains("approval.resolved") {
            return .permissionResolved
        }
        if value.contains("interrupt") || value.contains("cancelled") {
            return .turnInterrupted
        }
        if value.contains("stop.failure") || value.contains("turn.failed")
            || value.hasSuffix(".error")
        {
            return .stopFailure
        }
        if value.contains("session.end") || value.contains("conversation.end")
            || value.contains("thread.closed")
        {
            return .sessionEnd
        }
        if value.contains("session.start") || value.contains("conversation.start")
            || value.contains("thread.started")
        {
            return .sessionStart
        }
        if value.contains("beforeagent") || value.contains("before.agent")
            || value.contains("turn.started") || value.contains("user.prompt")
        {
            return .userPromptSubmit
        }
        if value.contains("afteragent") || value.contains("after.agent")
            || value.contains("turn.completed") || value.contains("turn.complete")
            || value.hasSuffix(".stop")
        {
            return .stop(windowFocused: false)
        }
        if status?.lowercased() == "error" { return .stopFailure }
        return nil
    }

    private static func attributes(
        from message: ProtoMessage,
        field: Int
    ) throws -> [String: String] {
        var result: [String: String] = [:]
        for keyValueData in message.bytesFields(field) {
            let keyValue = try ProtoMessage(keyValueData)
            guard let key = keyValue.stringFields(1).first,
                allowedAttributeKeys.contains(key),
                let anyValueData = keyValue.bytesFields(2).first,
                let value = try scalarString(from: ProtoMessage(anyValueData))
            else {
                continue
            }
            result[key] = String(value.prefix(4_096))
        }
        return result
    }

    private static func scalarString(from anyValue: ProtoMessage) throws -> String? {
        if let value = anyValue.stringFields(1).first { return value }
        if let value = anyValue.varintFields(2).first { return value == 0 ? "false" : "true" }
        if let value = anyValue.varintFields(3).first { return String(value) }
        return nil
    }

    private static func firstValue(
        _ values: [String: String],
        keys: [String]
    ) -> String? {
        keys.lazy.compactMap { values[$0] }.first
    }

    private static func timestampNanos(in log: ProtoMessage, field: Int) -> UInt64? {
        if let nanos = log.fixed64Fields(field).first(where: { $0 > 0 }) {
            return nanos
        }
        if let nanos = log.varintFields(field).first(where: { $0 > 0 }) {
            return nanos
        }
        return nil
    }
}

private struct ProtoMessage {
    struct Field {
        var number: Int
        var wireType: UInt64
        var varint: UInt64?
        var fixed64: UInt64?
        var bytes: Data?
    }

    var fields: [Field]

    init(_ data: Data) throws {
        var cursor = ProtoCursor(data)
        var fields: [Field] = []
        while !cursor.isAtEnd {
            let tag = try cursor.readVarint()
            let number = Int(tag >> 3)
            let wireType = tag & 0x7
            guard number > 0 else { throw OTLPLogsParserError.malformedProtobuf }
            switch wireType {
            case 0:
                fields.append(
                    Field(
                        number: number, wireType: wireType,
                        varint: try cursor.readVarint(), fixed64: nil, bytes: nil))
            case 1:
                fields.append(
                    Field(
                        number: number, wireType: wireType,
                        varint: nil, fixed64: try cursor.readFixed64(), bytes: nil))
            case 2:
                let length = try cursor.readVarint()
                guard length <= UInt64(Int.max) else {
                    throw OTLPLogsParserError.malformedProtobuf
                }
                fields.append(
                    Field(
                        number: number, wireType: wireType,
                        varint: nil, fixed64: nil, bytes: try cursor.read(Int(length))))
            case 5:
                try cursor.skip(4)
                fields.append(Field(number: number, wireType: wireType))
            default:
                throw OTLPLogsParserError.malformedProtobuf
            }
        }
        self.fields = fields
    }

    func bytesFields(_ number: Int) -> [Data] {
        fields.compactMap { $0.number == number ? $0.bytes : nil }
    }

    func varintFields(_ number: Int) -> [UInt64] {
        fields.compactMap { $0.number == number ? $0.varint : nil }
    }

    func fixed64Fields(_ number: Int) -> [UInt64] {
        fields.compactMap { $0.number == number ? $0.fixed64 : nil }
    }

    func stringFields(_ number: Int) -> [String] {
        bytesFields(number).compactMap { String(data: $0, encoding: .utf8) }
    }
}

private struct ProtoCursor {
    let data: Data
    var offset = 0
    var isAtEnd: Bool { offset == data.count }

    init(_ data: Data) {
        self.data = data
    }

    mutating func readVarint() throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while shift < 64 {
            guard offset < data.count else {
                throw OTLPLogsParserError.malformedProtobuf
            }
            let byte = data[offset]
            offset += 1
            result |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
        }
        throw OTLPLogsParserError.malformedProtobuf
    }

    mutating func readFixed64() throws -> UInt64 {
        let raw = try read(8)
        var value: UInt64 = 0
        for (index, byte) in raw.enumerated() {
            value |= UInt64(byte) << (UInt64(index) * 8)
        }
        return value
    }

    mutating func read(_ count: Int) throws -> Data {
        guard count >= 0, offset <= data.count - count else {
            throw OTLPLogsParserError.malformedProtobuf
        }
        defer { offset += count }
        return data.subdata(in: offset..<(offset + count))
    }

    mutating func skip(_ count: Int) throws {
        _ = try read(count)
    }
}
