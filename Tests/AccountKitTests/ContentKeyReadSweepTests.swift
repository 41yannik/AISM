import XCTest

/// AGENTS.md rule 2: prompt text, answer text and raw notification text stay
/// on the provider side of the allowlisted boundary. This sweep fails when a
/// Swift file outside a minimal, reasoned allowlist reaches for a content key
/// of a provider record: `prompt`, `message`, `transcript_path`, `tool_input`,
/// `content`, `text` or `reason`, in any of the forms that actually read or
/// declare a key:
///
/// - a dictionary subscript with the key literal (`object["message"]`),
/// - a JSON or dictionary-literal key (`"reason": value`),
/// - a `forKey:` argument naming the key (`forKey: .reason`, `forKey: "text"`),
/// - a `CodingKeys` case for it, by identifier (`case text`) or raw value
///   (`case toolInput = "tool_input"`).
///
/// Plain Swift identifiers (`let text = label.text`), `case "text":` switch
/// arms comparing a type VALUE and ternaries (`flag ? "text" : other`) are out
/// of scope on purpose: a literal key counts only in a dictionary literal
/// (after `[` or `,`, outside a `case` list) or in a subscript. The sweep is
/// about keys that address provider content, not about the word. Full-line
/// comments are ignored.
///
/// Accepted residual (lexical analysis, by design): a `Codable` struct whose
/// synthesized keys happen to be `text` or `message` is not seen here; the
/// per-source decoder tests cover what those structs carry.
final class ContentKeyReadSweepTests: XCTestCase {

    typealias SourceFile = (relative: String, text: String)

    // MARK: Allowlist (each with a reason; a stale entry fails its own test)

    private struct Allowance {
        /// Exact number of key reads or declarations in the file.
        let count: Int
        /// Keys the file may address.
        let keys: Set<String>
        let reason: String
    }

    private static let allowances: [String: Allowance] = [
        "HookContract/HookEventMapper.swift": Allowance(
            count: 1, keys: ["message"],
            reason:
                "notification classifier lowercases the provider's notification message only to detect `permission` / `waiting for your input`; the text is dropped, never relayed"
        ),
        "SessionSourceKit/TranscriptTail.swift": Allowance(
            count: 4, keys: ["message", "content", "text"],
            reason:
                "transcript tail reads `message.content` only to classify the block SHAPE (text / tool_use / tool_result / image); the single `text` read is compared with Claude Code's two fixed ESC markers and dropped (owner decision 2026-11-25, ADR-026)"
        ),
        "SessionSourceKit/QwenCodeLocalSource.swift": Allowance(
            count: 2, keys: ["message", "text"],
            reason:
                "Qwen phase detection checks whether the last `message.parts` entry HAS a `text` key (presence only) to tell a finished turn from a tool call"
        ),
        "SessionSourceKit/MuseUsageQuota.swift": Allowance(
            count: 1, keys: ["reason"],
            reason:
                "Muse `muse usage --json` parser compares `reason` strictly against the literal `no_allowance` when `allowance` is null; the value is never kept or relayed"
        ),
        "AppCore/OnboardingSelfTestService.swift": Allowance(
            count: 1, keys: ["reason"],
            reason: "self-test probe reads its own `reason` failure code (HealthProbeFailure raw value) from the aism self-test JSON"),
        "AISMRelay/main.swift": Allowance(
            count: 1, keys: ["reason"],
            reason: "relay writes the health-probe failure code under `reason` in its own JSON reply"),
        "AISMCLI/main.swift": Allowance(
            count: 6, keys: ["reason"],
            reason:
                "CLI status JSON carries ProviderConfigurationReason / FusionReason raw values under `reason` and reads them back for the status table"
        ),
        "InstallerKit/ProviderIntegrationManager.swift": Allowance(
            count: 3, keys: ["reason"],
            reason: "persisted integration state: CodingKey `reason` for the ProviderConfigurationReason enum (declaration, decode, encode)"
        ),
    ]

    /// Snake-case key literals and their camel-case CodingKey identifiers.
    static let keys: [String: String] = [
        "prompt": "prompt", "message": "message", "transcript_path": "transcriptPath",
        "tool_input": "toolInput", "content": "content", "text": "text", "reason": "reason",
    ]

    private static let literalAlternatives = keys.keys.sorted().joined(separator: "|")
    private static let identifierAlternatives = keys.values.sorted().joined(separator: "|")

    // MARK: Parsing helpers

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        regex(pattern).matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    /// Source with full-line comments blanked, line numbers preserved.
    static func code(_ text: String) -> String {
        text.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : $0
        }.joined(separator: "\n")
    }

    private static func line(_ offset: Int, in text: String) -> Int {
        let ns = text as NSString
        return ns.substring(to: min(offset, ns.length)).filter { $0 == "\n" }.count + 1
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String {
        guard match.range(at: index).location != NSNotFound else { return "" }
        return (text as NSString).substring(with: match.range(at: index))
    }

    /// Every key read or declaration in `text`: offset, key (snake form), form.
    static func keySites(in text: String) -> [(offset: Int, key: String, form: String)] {
        var sites: [(Int, String, String)] = []
        let literal = literalAlternatives
        for m in matches(#"\[\s*"(\#(literal))"\s*\]"#, in: text) {
            sites.append((m.range.location, group(m, 1, in: text), "subscript"))
        }
        // A literal key lives in a dictionary literal: after `[` or `,`. A
        // `case "a", "text":` list or a ternary `? "text" :` compares values.
        for m in matches(#"[\[,]\s*"(\#(literal))"\s*:"#, in: text) {
            let ns = text as NSString
            let lineRange = ns.lineRange(for: NSRange(location: m.range(at: 1).location, length: 0))
            let lineText = ns.substring(with: lineRange).trimmingCharacters(in: .whitespaces)
            if lineText.hasPrefix("case ") { continue }
            sites.append((m.range(at: 1).location - 1, group(m, 1, in: text), "literal key"))
        }
        for m in matches(#"forKey:\s*"(\#(literal))""#, in: text) {
            sites.append((m.range.location, group(m, 1, in: text), "forKey literal"))
        }
        for m in matches(#"forKey:\s*\.(\#(identifierAlternatives))\b"#, in: text) {
            let identifier = group(m, 1, in: text)
            sites.append((m.range.location, keys.first { $0.value == identifier }!.key, "forKey identifier"))
        }
        for enumeration in matches(#"\benum\s+\w+\s*:[^{\n]*\bCodingKey\b[^{\n]*\{"#, in: text) {
            let ns = text as NSString
            var depth = 1
            var index = enumeration.range.location + enumeration.range.length
            while index < ns.length, depth > 0 {
                switch ns.character(at: index) {
                case 0x7B: depth += 1  // {
                case 0x7D: depth -= 1  // }
                default: break
                }
                index += 1
            }
            let bodyRange = NSRange(location: enumeration.range.location, length: index - enumeration.range.location)
            let body = ns.substring(with: bodyRange)
            for caseLine in matches(#"\bcase\s+([^\n]+)"#, in: body) {
                let base = bodyRange.location + caseLine.range.location
                // A one-line enum body ends the case list with `}`.
                let list = group(caseLine, 1, in: body).components(separatedBy: "}").first ?? ""
                for element in list.components(separatedBy: ",") {
                    let parts = element.components(separatedBy: "=")
                    let identifier = parts[0].trimmingCharacters(in: .whitespaces)
                    let raw =
                        parts.count > 1
                        ? parts[1].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                        : nil
                    if let raw, keys[raw] != nil {
                        sites.append((base, raw, "CodingKey raw value"))
                    } else if let key = keys.first(where: { $0.value == identifier })?.key, raw == nil {
                        sites.append((base, key, "CodingKey case"))
                    }
                }
            }
        }
        return sites.sorted { $0.0 < $1.0 }
    }

    // MARK: Sweep

    /// One violation per offending site, naming file, line, key and form.
    static func violations(in files: [SourceFile]) -> [String] {
        var found: [String] = []
        for file in files {
            let text = code(file.text)
            let sites = keySites(in: text)
            let allowance = allowances[file.relative]
            for site in sites where allowance?.keys.contains(site.key) != true {
                found.append(
                    "\(file.relative):\(line(site.offset, in: text)): reads content key `\(site.key)` (\(site.form)) outside the allowlist")
            }
            if let allowance, sites.count > allowance.count {
                found.append(
                    "\(file.relative):\(line(sites[allowance.count].offset, in: text)): content key sites \(sites.count)x, budget \(allowance.count)"
                )
            }
        }
        return found
    }

    // MARK: Real tree

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources")
    }

    private func swiftFiles() throws -> [SourceFile] {
        let root = sources.standardizedFileURL
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else {
            XCTFail("cannot enumerate Sources"); return []
        }
        var files: [SourceFile] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            files.append(
                (
                    String(url.standardizedFileURL.path.dropFirst(root.path.count + 1)),
                    try String(contentsOf: url, encoding: .utf8)
                ))
        }
        return files.sorted { $0.relative < $1.relative }
    }

    func testNoContentKeyReadOutsideTheAllowlist() throws {
        let files = try swiftFiles()
        XCTAssertGreaterThan(files.count, 100, "the sweep must actually see the sources")
        XCTAssertEqual(Self.violations(in: files), [])
    }

    /// An allowance that no longer matches its file exactly is stale either
    /// way: a higher count admits a new read, an unused key widens the door.
    func testEveryAllowanceStillMatchesItsFile() throws {
        let files = Dictionary(uniqueKeysWithValues: try swiftFiles().map { ($0.relative, Self.code($0.text)) })
        for (path, allowance) in Self.allowances {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            let sites = Self.keySites(in: text)
            XCTAssertEqual(sites.count, allowance.count, "\(path): the content-key budget no longer equals the real count")
            XCTAssertEqual(Set(sites.map(\.key)), allowance.keys, "\(path): the keys actually read differ from the allowance")
            XCTAssertFalse(allowance.reason.isEmpty)
        }
        // The two transcript-shaped readers never address prompt or tool input.
        for path in ["HookContract/HookEventMapper.swift", "SessionSourceKit/TranscriptTail.swift"] {
            let text = try XCTUnwrap(files[path])
            XCTAssertFalse(text.contains("\"prompt\""), path)
            XCTAssertFalse(text.contains("\"tool_input\""), path)
            XCTAssertFalse(text.contains("\"transcript_path\""), path)
        }
    }

    // MARK: Mutated copies of the real files (the sweep fires where it matters)

    /// Append one hostile line to the genuine source text and the sweep must
    /// object, while the unmodified text stays clean.
    func testSweepFiresOnMutatedCopiesOfTheRealAllowedFiles() throws {
        let real = Dictionary(uniqueKeysWithValues: try swiftFiles().map { ($0.relative, $0.text) })
        let mutations: [(file: String, line: String, needle: String)] = [
            ("HookContract/HookEventMapper.swift", "let p = object[\"prompt\"] as? String", "reads content key `prompt` (subscript)"),
            (
                "HookContract/HookEventMapper.swift", "let again = (object[\"message\"] as? String) ?? \"\"",
                "content key sites 2x, budget 1"
            ),
            (
                "SessionSourceKit/TranscriptTail.swift", "let t = object[\"transcript_path\"] as? String",
                "reads content key `transcript_path`"
            ),
            ("SessionSourceKit/TranscriptTail.swift", "let x = message?[\"reason\"]", "reads content key `reason`"),
            ("SessionSourceKit/QwenCodeLocalSource.swift", "let i = object[\"tool_input\"]", "reads content key `tool_input`"),
            ("AISMCLI/main.swift", "let out: [String: Any] = [\"content\": body]", "reads content key `content` (literal key)"),
            (
                "InstallerKit/ProviderIntegrationManager.swift", "let m = try values.decode(String.self, forKey: .message)",
                "reads content key `message` (forKey identifier)"
            ),
            ("OTLPKit/OTLPLogsParser.swift", "let body = attributes[\"prompt\"]", "reads content key `prompt`"),
            (
                "SessionSourceKit/CodexLocalSource.swift", "enum Keys: String, CodingKey { case id, text }",
                "reads content key `text` (CodingKey case)"
            ),
            (
                "SessionSourceKit/CodexLocalSource.swift", "enum Keys: String, CodingKey { case toolInput = \"tool_input\" }",
                "reads content key `tool_input` (CodingKey raw value)"
            ),
            (
                "AccountKit/AccountBalanceClient.swift", "let r = try c.decode(String.self, forKey: \"reason\")",
                "reads content key `reason` (forKey literal)"
            ),
        ]
        for (path, line, needle) in mutations {
            let text = try XCTUnwrap(real[path], path)
            XCTAssertEqual(Self.violations(in: [(path, text)]), [], "\(path) must be clean unmodified")
            let hostile = Self.violations(in: [(path, text + "\n" + line)])
            XCTAssertTrue(hostile.contains { $0.contains(needle) }, "\(path): expected '\(needle)' in \(hostile)")
        }
    }

    // MARK: Detector self-tests (synthetic input)

    private func violations(_ relative: String, _ lines: [String]) -> [String] {
        Self.violations(in: [(relative, lines.joined(separator: "\n"))])
    }

    func testTheDetectorFlagsEveryKeyInEveryForm() {
        for key in Self.keys.keys {
            XCTAssertFalse(violations("Foo/Bar.swift", ["let v = object[\"\(key)\"]"]).isEmpty, key)
            XCTAssertFalse(violations("Foo/Bar.swift", ["let d: [String: Any] = [\"\(key)\": 1]"]).isEmpty, key)
            XCTAssertFalse(violations("Foo/Bar.swift", ["let v = try c.decode(String.self, forKey: \"\(key)\")"]).isEmpty, key)
            XCTAssertFalse(violations("Foo/Bar.swift", ["enum CodingKeys: String, CodingKey { case id, \(Self.keys[key]!) }"]).isEmpty, key)
            XCTAssertFalse(violations("Foo/Bar.swift", ["enum CodingKeys: String, CodingKey { case k = \"\(key)\" }"]).isEmpty, key)
        }
        // Multi-line subscripts and multi-line enums are read as one.
        XCTAssertFalse(violations("Foo/Bar.swift", ["let v = object[", "    \"message\"]"]).isEmpty)
        XCTAssertEqual(
            violations(
                "Foo/Bar.swift",
                [
                    "private enum CodingKeys: String, CodingKey {",
                    "    case sessionId = \"session_id\"",
                    "    case transcriptPath = \"transcript_path\"",
                    "    case toolInput",
                    "}",
                ]
            ).count, 2)
    }

    func testTheDetectorStaysQuietOnIdentifiersSwitchValuesAndComments() {
        XCTAssertEqual(
            violations(
                "Foo/Bar.swift",
                [
                    "let text = label.text", "var message: String", "let reason: FusionReason = .none",
                    "case .text: break", "if shape.contains(.text) { }", "func body(content: Int) {}",
                ]), [], "plain identifiers are not key reads")
        XCTAssertEqual(
            violations("Foo/Bar.swift", ["switch block[\"type\"] as? String {", "case \"text\": shape.insert(.text)", "}"]), [],
            "a `case \"text\":` arm compares a value")
        XCTAssertEqual(
            violations("Foo/Bar.swift", ["case \"a\", \"text\": shape.insert(.text)", "case \"image\", \"content\": break"]), [],
            "a multi-value case list compares values (one line; a continued case list is a documented residual)")
        XCTAssertEqual(
            violations("Foo/Bar.swift", ["let kind = isText ? \"text\" : \"image\"", "let k = flag ? \"message\": other"]), [],
            "a ternary is not a dictionary literal")
        XCTAssertFalse(
            violations("Foo/Bar.swift", ["let d: [String: Any] = [", "    \"ok\": true,", "    \"reason\": code,", "]"]).isEmpty,
            "a multi-line dictionary literal still counts")
        XCTAssertFalse(violations("Foo/Bar.swift", ["return [\"message\": body]"]).isEmpty)
        XCTAssertEqual(violations("Foo/Bar.swift", ["// object[\"prompt\"]", "    // \"message\": x"]), [])
        XCTAssertEqual(
            violations("Foo/Bar.swift", ["enum Phase { case text, message }"]), [],
            "a non-CodingKey enum may name its cases freely")
        XCTAssertEqual(
            violations("Foo/Bar.swift", ["let v = object[\"message_count\"]", "let w = object[\"context\"]"]), [],
            "longer keys that merely contain a content key are not content keys")
        XCTAssertEqual(
            violations("HookContract/HookEventMapper.swift", ["let m = (object[\"message\"] as? String ?? \"\").lowercased()"]), [])
    }

    func testTheKeyTableIsComplete() {
        XCTAssertEqual(Set(Self.keys.keys), ["prompt", "message", "transcript_path", "tool_input", "content", "text", "reason"])
    }
}
