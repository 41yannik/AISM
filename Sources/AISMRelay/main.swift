import Foundation
import HookContract
import RelayKit
import SessionSourceKit

func flagValue(_ flag: String, in arguments: [String]) -> String? {
    guard let index = arguments.firstIndex(of: flag),
        index + 1 < arguments.count
    else { return nil }
    return arguments[index + 1]
}

let arguments = Array(CommandLine.arguments.dropFirst())
let home = FileManager.default.homeDirectoryForCurrentUser
let socketPath =
    flagValue("--socket", in: arguments)
    ?? home.appendingPathComponent(
        ".config/ai-session-monitor/events.sock"
    ).path

// Status-line integrations name this binary's stable copy too, so they survive
// a deleted or moved app bundle. Branches before the relay reads stdin.
if arguments.first == "statusline" {
    if AntigravityStatusLineBridge.handlesProvider(flagValue("--provider", in: arguments)) {
        exit(AntigravityStatusLineBridge.run(arguments: arguments, home: home))
    }
    exit(ClaudeStatusLineBridge.run(arguments: arguments, home: home))
}

// The onboarding check must branch before the ordinary relay reads stdin. It
// exchanges only a nonce-bearing health frame and never creates a provider
// event, session, spool entry or persisted state.
if arguments.first == "self-test" {
    let nonce = UUID().uuidString
    let result: [String: Any]
    let status: Int32
    switch RelaySelfTestProbe.run(socketPath: socketPath, nonce: nonce, budget: 1) {
    case .success(let answeredNonce):
        result = ["ok": true, "nonce": answeredNonce]
        status = 0
    case .failure(let failure):
        result = ["ok": false, "reason": failure.rawValue]
        status = 1
    }
    if let data = try? JSONSerialization.data(
        withJSONObject: result, options: [.sortedKeys])
    {
        let handle =
            status == 0
            ? FileHandle.standardOutput
            : FileHandle.standardError
        handle.write(data + Data([0x0A]))
    }
    exit(status)
}

let explicitProvider = flagValue("--provider", in: arguments)
let provider = explicitProvider ?? HookEventMapper.provider

// Clients whose hook payload carries no event name (Antigravity) state it on
// the installed hook command instead. An unknown value is ignored downstream.
let declaredHookEvent = flagValue("--hook-event", in: arguments)

// One end-to-end budget, identical to the compatibility path in `aism relay`.
let budget = MonotonicDeadline(budget: 0.9)
let input = RelayInputReader.read(
    maxBytes: 1_048_576,
    deadline: MonotonicDeadline(
        budget: budget.remaining(cappedTo: 0.25)))
let status = Relay.run(
    input: input,
    socketPath: socketPath,
    provider: provider,
    eventID: UUID().uuidString,
    observedAt: Date(),
    enrichment: ProcessInspector.current(),
    budget: budget,
    spool: EventSpool.Config.besideSocket(socketPath),
    declaredHookEvent: declaredHookEvent,
    providerExplicitlySpecified: explicitProvider != nil)
if arguments.contains("--codex-hook-response") {
    HookStdio.write("{}\n")
}
exit(status)
