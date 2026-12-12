import CoreFoundation
import Darwin
import DomainCore
import Foundation
import HookContract

public enum RuntimeBridgeDirection: Hashable, Sendable {
    case clientToProvider
    case providerToClient
}

public struct RuntimeLifecycleSignal: Equatable, Sendable {
    public var provider: String
    public var sessionID: String
    public var hookEventName: String
    public var notificationType: String?
    public var toolName: String?

    public init(
        provider: String,
        sessionID: String,
        hookEventName: String,
        notificationType: String? = nil,
        toolName: String? = nil
    ) {
        self.provider = provider
        self.sessionID = sessionID
        self.hookEventName = hookEventName
        self.notificationType = notificationType
        self.toolName = toolName
    }
}

/// Stateful, content-free JSON-RPC observer for controlled stdio modes.
/// It reads only method, id, session/thread identity and fixed status flags.
public final class RuntimeProtocolObserver: @unchecked Sendable {
    private let provider: String
    private let lock = NSLock()
    private var buffers: [RuntimeBridgeDirection: Data] = [
        .clientToProvider: Data(),
        .providerToClient: Data(),
    ]
    private enum RPCRequestID: Hashable {
        case string(String)
        case int(Int64)
    }
    private var pendingPrompt: [RPCRequestID: String] = [:]
    private var pendingPermission: [RPCRequestID: String] = [:]
    private var pendingSessionCreation = Set<RPCRequestID>()
    private enum CodexRequestKind: Hashable {
        case approval
        case question
        case elicitation
    }
    private struct CodexRequestKey: Hashable {
        var requestID: RPCRequestID
        var sessionID: String
        var kind: CodexRequestKind
    }
    private var pendingCodexRequests = Set<CodexRequestKey>()

    public init(provider: String) {
        self.provider = AIProviderCatalog.canonicalID(provider) ?? provider
    }

    public func consume(
        _ data: Data,
        direction: RuntimeBridgeDirection
    ) -> [RuntimeLifecycleSignal] {
        lock.lock()
        defer { lock.unlock() }
        buffers[direction, default: Data()].append(data)
        var lines: [Data] = []
        while let newline = buffers[direction]?.firstIndex(of: 0x0a) {
            guard var buffer = buffers[direction] else { break }
            let line = buffer.subdata(in: buffer.startIndex..<newline)
            buffer.removeSubrange(buffer.startIndex...newline)
            buffers[direction] = buffer
            if !line.isEmpty { lines.append(line) }
        }
        return lines.flatMap { signals(in: $0, direction: direction) }
    }

    private func signals(
        in line: Data,
        direction: RuntimeBridgeDirection
    ) -> [RuntimeLifecycleSignal] {
        guard line.count <= 1_048_576,
            let object = try? JSONSerialization.jsonObject(with: line)
                as? [String: Any]
        else {
            return []
        }
        let method = object["method"] as? String
        let params = object["params"] as? [String: Any] ?? [:]
        let identifier = rpcID(object["id"])

        if provider == "codex" {
            return codexSignals(
                method: method,
                params: params,
                identifier: identifier,
                direction: direction)
        }
        if provider == "kimi-code" {
            return kimiSignals(
                object: object,
                method: method,
                params: params,
                identifier: identifier,
                direction: direction)
        }
        return []
    }

    private func codexSignals(
        method: String?,
        params: [String: Any],
        identifier: RPCRequestID?,
        direction: RuntimeBridgeDirection
    ) -> [RuntimeLifecycleSignal] {
        guard direction == .providerToClient, let method else { return [] }
        if method == "serverRequest/resolved" {
            return resolveCodexRequest(params)
        }
        guard
            let sessionID = identity(
                params,
                keys: ["threadId", "thread_id", "sessionId", "session_id"]
            )
        else { return [] }

        switch method {
        case "thread/started", "thread/created":
            return [signal(sessionID, "SessionStart")]
        case "turn/started":
            clearCodexRequests(sessionID: sessionID)
            return [signal(sessionID, "UserPromptSubmit")]
        case "turn/completed":
            clearCodexRequests(sessionID: sessionID)
            let turn = params["turn"] as? [String: Any] ?? params
            switch turn["status"] as? String {
            case "completed": return [signal(sessionID, "Stop")]
            case "interrupted": return [signal(sessionID, "Interrupt")]
            case "failed": return [signal(sessionID, "StopFailure")]
            default: return []
            }
        case "turn/failed":
            clearCodexRequests(sessionID: sessionID)
            return [signal(sessionID, "StopFailure")]
        case "turn/cancelled", "turn/interrupted":
            clearCodexRequests(sessionID: sessionID)
            return [signal(sessionID, "Interrupt")]
        case "thread/closed":
            clearCodexRequests(sessionID: sessionID)
            return [signal(sessionID, "SessionEnd")]
        case "item/commandExecution/requestApproval",
            "item/fileChange/requestApproval",
            "item/permissions/requestApproval":
            guard let identifier else { return [] }
            pendingCodexRequests.insert(
                CodexRequestKey(
                    requestID: identifier, sessionID: sessionID, kind: .approval))
            return [signal(sessionID, "PermissionRequest")]
        case "item/tool/requestUserInput":
            guard let identifier else { return [] }
            pendingCodexRequests.insert(
                CodexRequestKey(
                    requestID: identifier, sessionID: sessionID, kind: .question))
            return [
                signal(
                    sessionID,
                    "Notification",
                    notificationType: NotificationKind.agentNeedsInput.rawValue)
            ]
        case "mcpServer/elicitation/request":
            guard let identifier else { return [] }
            pendingCodexRequests.insert(
                CodexRequestKey(
                    requestID: identifier, sessionID: sessionID, kind: .elicitation))
            return [
                signal(
                    sessionID,
                    "Notification",
                    notificationType: NotificationKind.elicitationDialog.rawValue)
            ]
        case "thread/status/changed":
            let status = params["status"] as? [String: Any] ?? params
            let flags = Set(status["activeFlags"] as? [String] ?? [])
            if flags.contains("waitingOnApproval") {
                return [signal(sessionID, "PermissionRequest")]
            }
            if flags.contains("waitingOnUserInput") {
                return [
                    signal(
                        sessionID,
                        "Notification",
                        notificationType: NotificationKind.agentNeedsInput.rawValue)
                ]
            }
            switch status["type"] as? String ?? status["status"] as? String {
            case "active": return [signal(sessionID, "UserPromptSubmit")]
            case "idle": return [signal(sessionID, "Stop")]
            case "systemError": return [signal(sessionID, "StopFailure")]
            default: return []
            }
        default:
            return []
        }
    }

    private func resolveCodexRequest(
        _ params: [String: Any]
    ) -> [RuntimeLifecycleSignal] {
        guard let requestID = rpcID(params["requestId"] ?? params["request_id"]),
            let sessionID = identity(
                params,
                keys: ["threadId", "thread_id", "sessionId", "session_id"]
            )
        else {
            return []
        }
        let matches = pendingCodexRequests.filter {
            $0.requestID == requestID && $0.sessionID == sessionID
        }
        guard matches.count == 1, let resolved = matches.first else { return [] }
        pendingCodexRequests.remove(resolved)
        let remaining = pendingCodexRequests.filter {
            $0.sessionID == resolved.sessionID
        }
        if remaining.contains(where: { $0.kind == .approval }) {
            return [signal(resolved.sessionID, "PermissionRequest")]
        }
        if remaining.contains(where: { $0.kind == .question }) {
            return [
                signal(
                    resolved.sessionID,
                    "Notification",
                    notificationType: NotificationKind.agentNeedsInput.rawValue)
            ]
        }
        if remaining.contains(where: { $0.kind == .elicitation }) {
            return [
                signal(
                    resolved.sessionID,
                    "Notification",
                    notificationType: NotificationKind.elicitationDialog.rawValue)
            ]
        }
        switch resolved.kind {
        case .approval:
            return [signal(resolved.sessionID, "PermissionResult")]
        case .question, .elicitation:
            return [signal(resolved.sessionID, "InputResult")]
        }
    }

    private func clearCodexRequests(sessionID: String) {
        pendingCodexRequests = pendingCodexRequests.filter { $0.sessionID != sessionID }
    }

    private func kimiSignals(
        object: [String: Any],
        method: String?,
        params: [String: Any],
        identifier: RPCRequestID?,
        direction: RuntimeBridgeDirection
    ) -> [RuntimeLifecycleSignal] {
        if let method {
            let sessionID = identity(
                params,
                keys: ["sessionId", "session_id"])
            switch (direction, method, sessionID) {
            case (.clientToProvider, "session/new", _):
                if let identifier { pendingSessionCreation.insert(identifier) }
            case (.clientToProvider, "session/prompt", .some(let session)):
                if let identifier { pendingPrompt[identifier] = session }
                return [signal(session, "UserPromptSubmit")]
            case (.clientToProvider, "session/cancel", .some(let session)):
                return [signal(session, "Interrupt")]
            case (.providerToClient, "session/request_permission", .some(let session)):
                if let identifier { pendingPermission[identifier] = session }
                return [signal(session, "PermissionRequest")]
            default:
                break
            }
            return []
        }
        guard let identifier,
            object["result"] != nil || object["error"] != nil
        else { return [] }
        switch direction {
        case .providerToClient:
            if let session = pendingPrompt.removeValue(forKey: identifier) {
                return [signal(session, object["error"] == nil ? "Stop" : "StopFailure")]
            }
            if pendingSessionCreation.remove(identifier) != nil,
                let result = object["result"] as? [String: Any],
                let session = identity(result, keys: ["sessionId", "session_id"])
            {
                return [signal(session, "SessionStart")]
            }
        case .clientToProvider:
            if let session = pendingPermission.removeValue(forKey: identifier) {
                return [signal(session, "PermissionResult")]
            }
        }
        return []
    }

    private func signal(
        _ sessionID: String,
        _ event: String,
        notificationType: String? = nil,
        toolName: String? = nil
    ) -> RuntimeLifecycleSignal {
        RuntimeLifecycleSignal(
            provider: provider,
            sessionID: sessionID,
            hookEventName: event,
            notificationType: notificationType,
            toolName: toolName)
    }

    private func identity(
        _ object: [String: Any],
        keys: [String]
    ) -> String? {
        for key in keys {
            if let value = object[key] as? String,
                !value.isEmpty,
                value.utf8.count <= HookEventMapper.maxSessionIDBytes,
                !HookEventMapper.containsControlCharacter(value)
            {
                return value
            }
        }
        if let thread = object["thread"] as? [String: Any] {
            return identity(thread, keys: ["id", "threadId", "thread_id"])
        }
        return nil
    }

    private func rpcID(_ value: Any?) -> RPCRequestID? {
        if let value = value as? String {
            return .string(value)
        }
        if let number = value as? NSNumber {
            guard CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            if !CFNumberIsFloatType(number) {
                guard number.compare(NSNumber(value: Int64.min)) != .orderedAscending,
                    number.compare(NSNumber(value: Int64.max)) != .orderedDescending
                else { return nil }
                return .int(number.int64Value)
            }
            let doubleValue = number.doubleValue
            guard doubleValue.isFinite,
                doubleValue.rounded(.towardZero) == doubleValue,
                doubleValue >= Double(Int64.min),
                doubleValue < 9_223_372_036_854_775_808.0
            else { return nil }
            return .int(Int64(doubleValue))
        }
        return nil
    }
}

/// Inspects runtime frames only for an active listener. Forwarding is independent.
public final class RuntimeSessionCapture: @unchecked Sendable {
    private struct SocketIdentity: Equatable {
        let device: dev_t
        let inode: ino_t
        let birthSeconds: Int
        let birthNanos: Int

        init?(path: String) {
            var info = stat()
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFSOCK else {
                return nil
            }
            device = info.st_dev
            inode = info.st_ino
            birthSeconds = info.st_birthtimespec.tv_sec
            birthNanos = info.st_birthtimespec.tv_nsec
        }
    }

    private let provider: String
    private let socketPath: String
    private let lock = NSLock()
    private var socket: SocketIdentity?
    private var listener: RelaySelfTestProbe.ListenerProcess?
    private var observer: RuntimeProtocolObserver?
    private var retryAfter: TimeInterval = 0
    private var partialDirections: Set<RuntimeBridgeDirection> = []
    private var skippedDirections: Set<RuntimeBridgeDirection> = []

    public init(provider: String, socketPath: String) {
        self.provider = provider
        self.socketPath = socketPath
    }

    public func observe(_ data: Data, direction: RuntimeBridgeDirection) -> [RuntimeLifecycleSignal] {
        lock.lock()
        defer { lock.unlock() }
        guard let lastByte = data.last else { return [] }
        let previousPartial = partialDirections
        if lastByte == 0x0A {
            partialDirections.remove(direction)
        } else {
            partialDirections.insert(direction)
        }

        let socket = SocketIdentity(path: socketPath)
        if socket != self.socket || listener?.isAlive == false {
            self.socket = socket
            listener = nil
            observer = nil
            retryAfter = 0
        }
        guard let socket else { return [] }
        if observer == nil {
            let now = MonotonicDeadline.monotonicNow()
            guard now >= retryAfter else { return [] }
            retryAfter = now + 0.25
            guard let listener = RelaySelfTestProbe.listenerProcess(socketPath: socketPath),
                SocketIdentity(path: socketPath) == socket
            else { return [] }
            self.listener = listener
            observer = RuntimeProtocolObserver(provider: provider)
            skippedDirections = previousPartial
        }
        guard let observer else { return [] }
        // A frame that started in a different connection epoch cannot become evidence.
        if skippedDirections.contains(direction) {
            guard let newline = data.firstIndex(of: 0x0A) else { return [] }
            skippedDirections.remove(direction)
            return observer.consume(data.suffix(from: data.index(after: newline)), direction: direction)
        }
        return observer.consume(data, direction: direction)
    }
}

public enum RuntimeEventEmitter {
    @discardableResult
    public static func emit(
        _ signal: RuntimeLifecycleSignal,
        socketPath: String,
        observedAt: Date = Date()
    ) -> Bool {
        guard HookEventMapper.supportedHookEvents.contains(signal.hookEventName),
            let provider = AIProviderCatalog.canonicalID(signal.provider)
        else {
            return false
        }
        let eventID = "runtime-\(UUID().uuidString)"
        let wire = WireEvent(
            schemaVersion: HookEventMapper.wireSchemaVersion,
            eventID: eventID,
            provider: provider,
            providerSessionID: signal.sessionID,
            hookEventName: signal.hookEventName,
            notificationType: signal.notificationType,
            cwd: nil,
            tty: nil,
            parentPID: nil,
            processTree: [],
            observedAtMicros: Int64(
                (observedAt.timeIntervalSince1970 * 1_000_000).rounded()),
            eventSource: .runtimeAPI,
            toolName: signal.toolName)
        guard var data = try? JSONEncoder().encode(wire) else { return false }
        data.append(0x0a)
        return SocketClient.send(data, to: socketPath, deadline: 0.20)
    }
}
