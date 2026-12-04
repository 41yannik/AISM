// Fixture for .semgrep/aism-swift.yml (semgrep --test). The required sast job
// also scans this file with the registry packs (p/secrets, p/owasp-top-ten,
// p/typescript, p/python, p/swift at ERROR): 0 findings with semgrep 1.171.0
// on 2026-10-10, so no .semgrepignore entry. Add one only if a registry rule
// starts to match here.
import Foundation

func shells(foreign: String, script: String) {
    // ruleid: aism-process-construction
    let process = Process()
    // ruleid: aism-process-runs-shell-or-interpreter
    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
    process.arguments = ["-lc", foreign]
    // ruleid: aism-process-construction
    let other = Process()
    // ruleid: aism-process-runs-shell-or-interpreter
    other.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    other.arguments = ["-e", script]
    // ruleid: aism-process-construction
    let direct = Process()
    // ok: aism-process-runs-shell-or-interpreter
    direct.executableURL = URL(fileURLWithPath: "/usr/bin/open")
}

func construction() {
    // ruleid: aism-process-construction
    let process = Process()
    // ok: aism-process-construction
    let pid = ProcessInfo.processInfo.processIdentifier
    _ = (process, pid)
}

func network(url: URL) async throws {
    // ruleid: aism-network-outside-quota-fetcher
    let session = URLSession(configuration: .ephemeral)
    // ruleid: aism-network-outside-quota-fetcher
    let request = URLRequest(url: url)
    _ = try await session.data(for: request)
    // ruleid: aism-network-outside-quota-fetcher
    _ = URLSession.shared
    // ok: aism-network-outside-quota-fetcher
    _ = try Data(contentsOf: URL(fileURLWithPath: "/dev/null"))
}

struct Event { let prompt: String; let title: String; let windowTitle: String }

func logging(event: Event, logger: Log, prompt: String, count: Int) {
    // ruleid: aism-sensitive-field-to-log
    print("prompt: \(event.prompt)")
    // ruleid: aism-sensitive-field-to-log
    print(prompt)
    // ruleid: aism-sensitive-field-to-log
    FileHandle.standardError.write(Data("aism: \(event.windowTitle)\n".utf8))
    // ruleid: aism-sensitive-field-to-log
    logger.info("got \(event.prompt)")
    // ok: aism-sensitive-field-to-log
    print("count: \(count)")
    // ok: aism-sensitive-field-to-log
    print("menu \(event.title)")
    // ok: aism-sensitive-field-to-log
    Log.info("dropping empty prompt for session")
    // ok: aism-sensitive-field-to-log
    logger.debug("title length \(event.windowTitle.count)")
    // ok: aism-sensitive-field-to-log
    print(prompt.isEmpty)
    // ok: aism-sensitive-field-to-log
    print("bytes \(prompt.utf8.count)")
    // ok: aism-sensitive-field-to-log
    print("hash \(prompt.hashValue)")
    // ruleid: aism-sensitive-field-to-log
    print("raw \(prompt.utf8)")
    // ruleid: aism-sensitive-field-to-log
    print("x" + prompt)
    // ruleid: aism-sensitive-field-to-log
    print(String(describing: prompt))
    // ruleid: aism-sensitive-field-to-log
    print("\(prompt.count) \(prompt)")
}

func unwraps(data: Data, raw: String) throws {
    // ruleid: aism-force-try-external-input
    let decoded = try! JSONDecoder().decode(Event.self, from: data)
    // ruleid: aism-force-try-external-input
    let object = try! JSONSerialization.jsonObject(with: data)
    // ruleid: aism-force-unwrap-external-input
    let home = ProcessInfo.processInfo.environment["HOME"]!
    // ruleid: aism-force-unwrap-external-input
    let parsed = URL(string: raw)!
    // ok: aism-force-unwrap-external-input
    let fixed = URL(string: "https://console.x.ai")!
    // ok: aism-force-try-external-input
    let safe = try? JSONDecoder().decode(Event.self, from: data)
    // ruleid: aism-force-try-external-input
    let cast = try JSONSerialization.jsonObject(with: data) as! [String: Any]
    // ok: aism-force-try-external-input
    let soft = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    // ok: aism-force-try-external-input
    let encoded = try! JSONSerialization.data(withJSONObject: [:])
    // ruleid: aism-force-unwrap-external-input
    let loop = URL(string: "http://127.0.0.1:\(raw.count)/v1/logs")!
    // ok: aism-force-unwrap-external-input
    let plain = URL(string: "http://127.0.0.1:4318/v1/logs")!
    // ok: aism-force-unwrap-external-input
    let maybe = ProcessInfo.processInfo.environment["HOME"]
    // ruleid: aism-force-unwrap-external-input
    let bytes = raw.data(using: .utf8)!
    // ruleid: aism-force-unwrap-external-input
    let mixed = "id=\(raw)".data(using: .utf8)!
    // ok: aism-force-unwrap-external-input
    let constant = "{}".data(using: .utf8)!
    // ruleid: aism-force-unwrap-external-input
    let text = String(data: data, encoding: .utf8)!
    // ok: aism-force-unwrap-external-input
    let maybeText = String(data: data, encoding: .utf8)
    // ruleid: aism-force-unwrap-external-input
    let stdin = FileHandle.standardInput.readDataToEndOfFile()!
    // ruleid: aism-force-unwrap-external-input
    let first = CommandLine.arguments.first!
    // ok: aism-force-unwrap-external-input
    let firstMaybe = CommandLine.arguments.first
    // ruleid: aism-force-unwrap-external-input
    let host = URL(fileURLWithPath: raw).host!
    // ok: aism-force-unwrap-external-input
    let name = URL(fileURLWithPath: raw).lastPathComponent
    _ = (decoded, object, home, parsed, fixed, loop, plain, safe, cast, soft, encoded, maybe)
    _ = (bytes, mixed, constant, text, maybeText, stdin, first, firstMaybe, host, name)
}
