import Foundation
import DomainCore
import HookContract

/// Short-lived relay mode. Spec contract: strips prompt and answer content,
/// enriches process info, sends over the local socket, and exits 0 within one
/// second even when the app is not running. It must never block Claude Code.
public enum Relay {

    public static func run(
        input: Data,
        socketPath: String,
        provider: String = HookEventMapper.provider,
        eventID: String = UUID().uuidString,
        observedAt: Date = Date(),
        enrichment: ProcessEnrichment = ProcessInspector.current(),
        locator: HostLocator = HostLocatorResolver.resolve(),
        deadline: TimeInterval = 1.0,
        spool: EventSpool.Config? = nil,
        declaredHookEvent: String? = nil,
        providerExplicitlySpecified: Bool = false,
        antigravityOutput: FileHandle = .standardOutput
    ) -> Int32 {
        run(
            input: input, socketPath: socketPath, provider: provider, eventID: eventID,
            observedAt: observedAt, enrichment: enrichment, locator: locator,
            budget: MonotonicDeadline(budget: deadline),
            spool: spool ?? EventSpool.Config.besideSocket(socketPath),
            declaredHookEvent: declaredHookEvent,
            providerExplicitlySpecified: providerExplicitlySpecified,
            antigravityOutput: antigravityOutput)
    }

    /// Deadline-carrying form: one budget spans send AND spool, so the worst
    /// case is the promised total rather than the sum of two timeouts.
    public static func run(
        input: Data,
        socketPath: String,
        provider: String,
        eventID: String,
        observedAt: Date,
        enrichment: ProcessEnrichment,
        locator: HostLocator = HostLocatorResolver.resolve(),
        budget: MonotonicDeadline,
        spool: EventSpool.Config,
        declaredHookEvent: String? = nil,
        providerExplicitlySpecified: Bool = false,
        antigravityOutput: FileHandle = .standardOutput
    ) -> Int32 {
        if !providerExplicitlySpecified,
            AIProviderCatalog.canonicalID(provider) == HookEventMapper.provider,
            isForeignClaudeHookAncestor(enrichment.ancestorNames)
        {
            return 0
        }
        // The answer follows only `--hook-event`, even if payload mapping
        // fails: omitting `"allow"` on `PreToolUse`/`Stop` can be read as a
        // denial and block real `ask_question`/`ask_permission` prompts.
        AntigravityHookResponse.emit(
            provider: provider,
            declaredHookEvent: declaredHookEvent,
            to: antigravityOutput)

        guard
            let wire = try? HookEventMapper.wireEvent(
                hookJSON: input,
                provider: provider,
                eventID: eventID,
                observedAt: observedAt,
                workspaceRoot: WorkspaceRootResolver.resolve(
                    fromHookJSON: input, provider: provider),
                tty: enrichment.tty,
                parentPID: enrichment.parentPID,
                processTree: enrichment.processTree,
                parentStartTimeMicros: enrichment.parentStartTimeMicros,
                // Record the window identity now. The hook process inherits the
                // host's environment; nothing downstream can reconstruct it.
                hostProgram: locator.program,
                hostWindowToken: locator.windowToken,
                declaredHookEvent: declaredHookEvent
            )
        else { return 0 }

        let encoder = JSONEncoder()
        guard var payload = try? encoder.encode(wire) else { return 0 }
        payload.append(0x0A)
        // Reserve a slice of the budget for spooling, so an unreachable socket
        // cannot consume everything and leave the fallback no time at all.
        let sendBudget = max(0, budget.remaining - spool.appendBudget)
        if SocketClient.send(payload, to: socketPath, deadline: sendBudget) {
            TimingLog.shared.record("relay-sent", id: wire.eventID)
        } else {
            _ = EventSpool.append(payload, config: spool, deadline: budget)
        }
        return 0
    }

    /// Detects Cursor or Grok executing `~/.claude/settings.json` hooks, so a
    /// foreign client sharing that file never creates a duplicate ghost row.
    /// Only the immediate hook parent decides: a real `claude` run inside
    /// Cursor's integrated terminal descends from `Cursor` too, and its own
    /// process (`node`, or a versioned binary under `claude/versions/`) sits
    /// first in the chain, so it is never taken for Cursor itself. Payload
    /// markers in `HookEventMapper` cover the remaining foreign cases.
    static func isForeignClaudeHookAncestor(_ ancestorNames: [String]) -> Bool {
        guard let first = ancestorNames.first?.lowercased() else { return false }
        return first == "cursor" || first.hasPrefix("cursor ") || first.hasPrefix("cursor-")
            || first == "grok" || first.hasPrefix("grok-")
    }
}
