import Foundation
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
    let shouldCapture = { RelaySelfTestProbe.isListening(socketPath: socketPath) }
    if AntigravityStatusLineBridge.handlesProvider(flagValue("--provider", in: arguments)) {
        exit(AntigravityStatusLineBridge.run(arguments: arguments, home: home, shouldCapture: shouldCapture))
    }
    exit(ClaudeStatusLineBridge.run(arguments: arguments, home: home, shouldCapture: shouldCapture))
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

let status = Relay.runHook(
    socketPath: socketPath,
    explicitProvider: flagValue("--provider", in: arguments),
    declaredHookEvent: flagValue("--hook-event", in: arguments))
if arguments.contains("--codex-hook-response") {
    HookStdio.write("{}\n")
}
exit(status)
