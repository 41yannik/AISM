import Foundation
import DomainCore

/// The only payload that ever crosses the relay -> receiver socket.
/// Contains status metadata exclusively; prompts, answers and transcript
/// paths are stripped before this type is constructed.
public struct WireEvent: Codable, Equatable, Sendable {
    public var schemaVersion: Int
    public var eventID: String
    public var provider: String
    public var providerSessionID: String
    public var hookEventName: String
    public var notificationType: String?
    public var cwd: String?
    public var workspaceRoot: String?
    public var tty: String?
    public var parentPID: Int32?
    public var processTree: [Int32]
    // observedAtMicros: Unix epoch microseconds; sub-second precision is required to order events observed within the same second.
    public var observedAtMicros: Int64
    // parentStartTimeMicros: start time of the hook parent / processTree.first
    // (the agent worker), Unix epoch microseconds. Liveness subject is that
    // agent process, not a deeper ancestor (editor host). Optional so old
    // relays that omit it still decode; schemaVersion stays 2.
    public var parentStartTimeMicros: Int64?
    public var parentSessionID: String?
    /// Host classification from the fixed `HostProgramClass` vocabulary, e.g.
    /// "vsCodeFamily". Never the environment variable it was derived from.
    public var hostProgram: String?
    /// `"<class>:<16 hex>"` or `"<class>:<digits>"`. Identifies the WINDOW the
    /// agent runs in, which is the one thing a window title cannot: two
    /// worktrees of one repository show an identical folder name. Optional, so
    /// `wireSchemaVersion` stays 2, same precedent as `parentStartTimeMicros`.
    public var hostWindowToken: String?
    /// Nil decodes as `.hook` for wire-v2 compatibility. Only the controlled
    /// local runtime bridge sets `.runtimeAPI`.
    public var eventSource: EventSource?
    /// Fixed tool name (`"Bash"`, `"Write"`, an MCP tool id, ...), forwarded
    /// only for `PermissionRequest`/`PostToolUse`/`PostToolUseFailure`. This is
    /// a classification label from a small vocabulary, never the tool's
    /// arguments: `tool_input` (the command text, file contents, ...) is
    /// dropped at the relay boundary like every other content field. Optional,
    /// so `wireSchemaVersion` stays 2, same precedent as `hostWindowToken`.
    public var toolName: String?
    /// Structured model vendor id implied by Qwen `SessionStart.model`.
    /// Classification only, from a small
    /// documented table — never a free-text label and never derived from
    /// prompt, answer or notification text. Optional, so `wireSchemaVersion`
    /// stays 2, same precedent as `toolName`.
    public var modelVendor: String?
    /// Structured model id from Qwen `SessionStart.model`, bounded and
    /// normalized by `ModelIdentityNormalizer`.
    public var modelID: String?

    public init(
        schemaVersion: Int,
        eventID: String,
        provider: String,
        providerSessionID: String,
        hookEventName: String,
        notificationType: String?,
        cwd: String?,
        workspaceRoot: String? = nil,
        tty: String?,
        parentPID: Int32?,
        processTree: [Int32],
        observedAtMicros: Int64,
        parentStartTimeMicros: Int64? = nil,
        parentSessionID: String? = nil
    ) {
        self.init(
            schemaVersion: schemaVersion,
            eventID: eventID,
            provider: provider,
            providerSessionID: providerSessionID,
            hookEventName: hookEventName,
            notificationType: notificationType,
            cwd: cwd,
            workspaceRoot: workspaceRoot,
            tty: tty,
            parentPID: parentPID,
            processTree: processTree,
            observedAtMicros: observedAtMicros,
            parentStartTimeMicros: parentStartTimeMicros,
            parentSessionID: parentSessionID,
            eventSource: nil,
            hostProgram: nil,
            hostWindowToken: nil)
    }

    public init(
        schemaVersion: Int,
        eventID: String,
        provider: String,
        providerSessionID: String,
        hookEventName: String,
        notificationType: String?,
        cwd: String?,
        workspaceRoot: String? = nil,
        tty: String?,
        parentPID: Int32?,
        processTree: [Int32],
        observedAtMicros: Int64,
        parentStartTimeMicros: Int64? = nil,
        parentSessionID: String? = nil,
        eventSource: EventSource?,
        hostProgram: String? = nil,
        hostWindowToken: String? = nil,
        toolName: String? = nil,
        modelVendor: String? = nil,
        modelID: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.eventID = eventID
        self.provider = provider
        self.providerSessionID = providerSessionID
        self.hookEventName = hookEventName
        self.notificationType = notificationType
        self.cwd = cwd
        self.workspaceRoot = workspaceRoot
        self.tty = tty
        self.parentPID = parentPID
        self.processTree = processTree
        self.observedAtMicros = observedAtMicros
        self.parentStartTimeMicros = parentStartTimeMicros
        self.parentSessionID = parentSessionID
        self.eventSource = eventSource
        self.hostProgram = hostProgram
        self.hostWindowToken = hostWindowToken
        self.toolName = toolName
        self.modelVendor = modelVendor
        self.modelID = modelID
    }
}
