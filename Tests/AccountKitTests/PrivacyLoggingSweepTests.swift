import XCTest

/// AGENTS.md rule 2 and CRY-006: prompt text, answer text, raw notification
/// text, window titles and keys never reach a log, stdout or stderr. This
/// sweep enumerates every logging or console-output call site in `Sources/`
/// (`print(`, `NSLog(`, `os_log(`, `Logger(`, `debugPrint(`, `dump(`,
/// `fputs(`, `fprintf(`, `puts(`, each also with a `Swift.` or `os.` prefix,
/// `FileHandle.standardError.write(`, `FileHandle.standardOutput.write(`,
/// `HookStdio.write(` and
/// `logger.<level>(`), pins a per-file budget with a reason,
/// and reads each call's argument expression: an argument that mentions
/// prompt, message, transcript, tool_input, body, title, apiKey, token or
/// bearer fails unless the file is explicitly allowed to mention that word,
/// with a count and a reason.
///
/// `HookStdio.write` is the shared stdout sink for hook answers. Its own body
/// holds the single `fcntl`/`try? handle.write(contentsOf:)` pair and forwards
/// exactly the text it is handed, so what matters is its argument at each call
/// site; those are counted like any other console write.
///
/// The word match is deliberately prefix-only and case-insensitive
/// (`messages`, `titleText`, `bodyBytes` all count): a privacy tripwire
/// should over-report and be answered with a reasoned allowance, not
/// under-report. Full-line comments are ignored: a comment cannot log.
///
/// `Logger` has budget 0 everywhere: no Sources file creates an os `Logger` or
/// calls `logger.<level>(`. Those forms are scanned anyway, so the first one
/// to appear is counted and its argument is read like every other site.
///
/// Accepted residual (lexical analysis, by design): a sensitive value bound to
/// an innocent name before the call (`let s = prompt; print(s)`) is not traced.
final class PrivacyLoggingSweepTests: XCTestCase {

    typealias SourceFile = (relative: String, text: String)

    // MARK: Allowances (each with a reason; a stale entry fails its own test)

    /// Logging call sites per file. Every file without an entry has budget 0.
    private static let budget: [String: (count: Int, reason: String)] = [
        "AISMCLI/main.swift": (
            59,
            "CLI: tables, JSON responses, `doctor` lines (typed reasons only) and error lines on stdout/stderr; one stderr line in `serve` names a listener lost after ready with the Network framework's error text (no request content); four stderr lines name only the refused sandbox flags, the refused preference argument (`PreferenceSuiteNamePolicy` reason: the suite name or file path the caller passed), the written preference domain or the refused test root (`EnvironmentPathsError`: the variable name and the AISM_TEST_ROOT value the caller set); four stdout writes are the fixed `{}` Codex hook reply (`HookStdio.write`), the `--json` report, and the two `aism launch` pass-throughs that hand the wrapped provider's own stdout back to its terminal unchanged (AISM is the pipe, not a log)"
        ),
        "AISMLoadLab/main.swift": (15, "load lab executable: synthetic benchmark report on stdout"),
        "AISMNavigationLab/main.swift": (9, "navigation lab executable: scenario metrics on stdout"),
        "AISMTrackingLab/main.swift": (7, "tracking lab executable: variant metrics on stdout and one fputs error line on stderr"),
        "AppKitUI/AppDelegate.swift": (
            5,
            "stderr diagnostics: already running, server start failure, OTLP disabled, OTLP receiver start error, unclean-shutdown line with revision and issue code"
        ),
        "AISMRelay/main.swift": (
            1,
            "the hook-to-app relay process writes exactly one thing to stdout: the fixed `{}` JSON reply a Codex hook expects (--codex-hook-response, through `HookStdio.write`); event content never reaches stdout or stderr"
        ),
        "AppKitUI/HoverGeometryTrace.swift": (1, "opt-in hover geometry trace line on stderr (coordinates only)"),
        "SessionSourceKit/ClaudeStatusLineBridge.swift": (
            1, "status-line bridge prints the model name and context percentage, nothing else (`minimalLine`)"
        ),
        "RelayKit/AntigravityHookResponse.swift": (
            1,
            "the Antigravity hook answer through `HookStdio.write`: the fixed `allow` decision object or an empty object, never event content"
        ),
    ]

    /// Sensitive words a file's logging arguments may mention, with the exact
    /// number of call sites that mention each word and why that is harmless.
    private static let allowedMentions: [String: [(word: String, count: Int, reason: String)]] = [
        "AISMCLI/main.swift": [
            ("message", 1, "`fail(_ message:)` prints the CLI's own error string, never provider content")
        ]
    ]

    /// Logging and console-output APIs, matched as call sites: free functions
    /// not preceded by a letter or dot (a `Swift.` or `os.` prefix is allowed),
    /// both standard FileHandles, and `logger.<level>(` calls.
    static let loggingCall = regex(
        #"(?<![A-Za-z_.])(?:Swift\.|os\.)?(print|NSLog|os_log|Logger|debugPrint|dump|fputs|fprintf|puts)\s*\(|FileHandle\.standard(?:Error|Output)\.write\s*\(|\blogger\.(?:info|debug|error|notice|warning|fault|trace|critical)\s*\(|HookStdio\.write\s*\("#
    )

    /// Prefix match on purpose: `messages`, `titleText` and `bodyBytes` count.
    static let sensitiveWord = regex(
        #"(?i)(?<![a-z])(prompt|message|transcript|tool_input|body|title|apikey|token|bearer)"#)

    // MARK: Parsing helpers

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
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

    /// Every logging call in `text` with its argument expression (balanced
    /// parentheses from the opening paren; string parens are not special).
    static func callSites(in text: String) -> [(offset: Int, argument: String)] {
        let ns = text as NSString
        var sites: [(Int, String)] = []
        for match in loggingCall.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let open = match.range.location + match.range.length
            var depth = 1
            var index = open
            while index < ns.length, depth > 0 {
                switch ns.character(at: index) {
                case 0x28: depth += 1  // (
                case 0x29: depth -= 1  // )
                default: break
                }
                index += 1
            }
            let end = depth == 0 ? index - 1 : ns.length
            sites.append((match.range.location, ns.substring(with: NSRange(location: open, length: end - open))))
        }
        return sites
    }

    static func sensitiveWords(in argument: String) -> [String] {
        let ns = argument as NSString
        return sensitiveWord.matches(in: argument, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)).lowercased() }
    }

    // MARK: Sweep

    /// One violation per offending call, naming file, line and cause.
    static func violations(in files: [SourceFile]) -> [String] {
        var found: [String] = []
        for file in files {
            let text = code(file.text)
            let sites = callSites(in: text)
            let allowed = budget[file.relative]?.count ?? 0
            if sites.count > allowed {
                found.append(
                    "\(file.relative):\(line(sites[allowed].offset, in: text)): logging call \(sites.count)x, budget \(allowed): a new log site needs review"
                )
            }
            var mentions: [String: Int] = [:]
            for site in sites {
                for word in Set(sensitiveWords(in: site.argument)) {
                    mentions[word, default: 0] += 1
                    let permitted = allowedMentions[file.relative]?.first { $0.word == word }?.count ?? 0
                    if mentions[word]! > permitted {
                        found.append(
                            "\(file.relative):\(line(site.offset, in: text)): logging argument mentions `\(word)` (\(mentions[word]!)x, allowed \(permitted))"
                        )
                    }
                }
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

    func testNoLoggingOutsideTheBudgetAndNoSensitiveArguments() throws {
        let files = try swiftFiles()
        XCTAssertGreaterThan(files.count, 100, "the sweep must actually see the sources")
        XCTAssertEqual(Self.violations(in: files), [])
    }

    /// A budget that no longer equals the real count is stale either way: too
    /// high silently admits new log sites, too low fails the sweep.
    func testEveryAllowanceStillMatchesItsFile() throws {
        let files = Dictionary(uniqueKeysWithValues: try swiftFiles().map { ($0.relative, Self.code($0.text)) })
        for (path, allowance) in Self.budget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertEqual(
                Self.callSites(in: text).count, allowance.count,
                "\(path): the logging budget no longer equals the real count")
            XCTAssertFalse(allowance.reason.isEmpty)
        }
        for (path, mentions) in Self.allowedMentions {
            let text = try XCTUnwrap(files[path], "\(path) has allowed mentions but is missing")
            let sites = Self.callSites(in: text)
            for mention in mentions {
                let real = sites.filter { Self.sensitiveWords(in: $0.argument).contains(mention.word) }.count
                XCTAssertEqual(real, mention.count, "\(path): `\(mention.word)` is mentioned \(real)x, allowance says \(mention.count)")
                XCTAssertFalse(mention.reason.isEmpty)
            }
        }
        XCTAssertEqual(
            Set(Self.allowedMentions.keys).subtracting(Self.budget.keys), [],
            "an allowed mention needs a logging budget in the same file")
    }

    /// `Logger` and `logger.<level>(` have budget 0 in every file (see the class
    /// comment): the real tree must not contain them at all.
    func testLoggerHasNoBudgetAnywhere() throws {
        for file in try swiftFiles() {
            let text = Self.code(file.text)
            XCTAssertEqual(
                Self.regex(#"(?<![A-Za-z_.])(?:os\.)?Logger\s*\("#)
                    .numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)), 0, file.relative)
            XCTAssertEqual(
                Self.regex(#"\blogger\.(?:info|debug|error|notice|warning|fault|trace|critical)\s*\("#)
                    .numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)), 0, file.relative)
        }
        for (path, allowance) in Self.budget {
            XCTAssertFalse(allowance.reason.lowercased().contains("logger"), "\(path): no budget admits a Logger")
        }
    }

    /// The status-line bridge is the one product path that prints provider
    /// JSON back out; it may only emit the model name and the context share.
    func testTheStatusLineBridgePrintsOnlyTheMinimalLine() throws {
        let text = Self.code(
            try String(
                contentsOf: sources.appendingPathComponent("SessionSourceKit/ClaudeStatusLineBridge.swift"),
                encoding: .utf8))
        let sites = Self.callSites(in: text)
        XCTAssertEqual(sites.map(\.argument), ["minimalLine(object)"])
        let keys = Self.loggingKeys(in: text, function: "minimalLine")
        XCTAssertEqual(keys, ["model", "display_name", "context_window", "used_percentage"])
    }

    /// The string-literal keys `minimalLine` reads, in order.
    static func loggingKeys(in text: String, function: String) -> [String] {
        guard let start = text.range(of: "func \(function)(") else { return ["no `func \(function)(`"] }
        let body =
            String(text[start.upperBound...].prefix(700))
            .components(separatedBy: "\n    }").first ?? ""
        let ns = body as NSString
        return regex(#"\["([a-z_]+)"\]"#).matches(in: body, range: NSRange(location: 0, length: ns.length))
            .map { ns.substring(with: $0.range(at: 1)) }
    }

    // MARK: Mutated copies of the real files (the sweep fires where it matters)

    /// Append one hostile line to the genuine source text and the sweep must
    /// object, while the unmodified text stays clean.
    func testSweepFiresOnMutatedCopiesOfTheRealAllowedFiles() throws {
        let real = Dictionary(uniqueKeysWithValues: try swiftFiles().map { ($0.relative, $0.text) })
        let mutations: [(file: String, line: String, needle: String)] = [
            ("SessionSourceKit/ClaudeStatusLineBridge.swift", "print(object?[\"prompt\"] ?? \"\")", "budget 1"),
            ("SessionSourceKit/ClaudeStatusLineBridge.swift", "print(object?[\"prompt\"] ?? \"\")", "mentions `prompt`"),
            ("AppKitUI/AppDelegate.swift", "FileHandle.standardError.write(Data(window.title.utf8))", "mentions `title`"),
            ("AppKitUI/AppDelegate.swift", "NSLog(\"%@\", transcriptPath)", "mentions `transcript`"),
            ("AISMCLI/main.swift", "print(\"token \\(bearerToken)\")", "mentions `token`"),
            ("AISMCLI/main.swift", "fail(\"x\"); FileHandle.standardError.write(Data(message.utf8))", "mentions `message` (2x, allowed 1)"),
            ("AISMLoadLab/main.swift", "dump(event.tool_input)", "mentions `tool_input`"),
            // nosemgrep: aism-sensitive-field-to-log -- string literal fed to the project's own privacy sweep as a must-detect mutation, not a logging call
            ("AppKitUI/HoverGeometryTrace.swift", "debugPrint(response.body)", "mentions `body`"),
            ("AccountKit/AccountBalanceClient.swift", "print(\"status \\(status)\")", "logging call 1x, budget 0"),
            ("AccountKit/AccountBalanceClient.swift", "os_log(\"%{public}s\", apiKey)", "mentions `apikey`"),
            ("AccountKit/AccountBalanceClient.swift", "let log = Logger(subsystem: \"aism\", category: \"net\")", "budget 0"),
            ("AppKitUI/AppDelegate.swift", "FileHandle.standardError.write(Data(\"started\\n\".utf8))", "logging call 6x, budget 5"),
            // One mutation per call form added after review.
            ("AISMTrackingLab/main.swift", "fputs(\"\\(record.prompt)\\n\", stderr)", "logging call 8x, budget 7"),
            ("AISMTrackingLab/main.swift", "fputs(\"\\(record.prompt)\\n\", stderr)", "mentions `prompt`"),
            ("AISMRelay/main.swift", "FileHandle.standardOutput.write(Data(event.transcript_path.utf8))", "logging call 2x, budget 1"),
            ("AISMRelay/main.swift", "FileHandle.standardOutput.write(Data(event.transcript_path.utf8))", "mentions `transcript`"),
            ("RelayKit/AntigravityHookResponse.swift", "HookStdio.write(event.transcript_path)", "logging call 2x, budget 1"),
            ("RelayKit/AntigravityHookResponse.swift", "HookStdio.write(event.transcript_path)", "mentions `transcript`"),
            ("AccountKit/AccountBalanceClient.swift", "fprintf(stderr, \"%s\", bearer)", "mentions `bearer`"),
            ("AccountKit/AccountBalanceClient.swift", "puts(apiKey)", "mentions `apikey`"),
            ("AccountKit/AccountBalanceClient.swift", "Swift.print(request.body)", "mentions `body`"),
            (
                "AccountKit/AccountBalanceClient.swift", "let log = os.Logger(subsystem: \"aism\", category: \"net\")",
                "logging call 1x, budget 0"
            ),
            ("AccountKit/AccountBalanceClient.swift", "logger.info(\"token \\(token)\")", "mentions `token`"),
            ("AccountKit/AccountBalanceClient.swift", "logger.error(\"\\(message)\")", "logging call 1x, budget 0"),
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

    func testTheDetectorFlagsEveryLoggingApiAndEverySensitiveWord() {
        for call in [
            "print(x)", "NSLog(\"%@\", x)", "os_log(\"x\")", "Logger().info(\"x\")",
            "debugPrint(x)", "dump(x)", "FileHandle.standardError.write(Data(x.utf8))",
            "fputs(\"x\", stderr)", "fprintf(stderr, \"x\")", "puts(\"x\")",
            "FileHandle.standardOutput.write(Data(x.utf8))", "Swift.print(x)", "os.Logger().info(\"x\")",
            "HookStdio.write(x)",
            "let l = os.Logger(subsystem: \"a\", category: \"b\")", "logger.info(\"x\")", "logger.debug(\"x\")",
            "logger.error(\"x\")", "logger.notice(\"x\")", "logger.warning(\"x\")", "logger.fault(\"x\")",
            "logger.trace(\"x\")", "logger.critical(\"x\")",
        ] {
            XCTAssertTrue(violations("Foo/Bar.swift", ["    \(call)"]).contains { $0.contains("budget 0") }, call)
        }
        for word in ["prompt", "message", "transcript", "tool_input", "body", "title", "apiKey", "token", "bearer"] {
            let found = violations("AppKitUI/HoverGeometryTrace.swift", ["FileHandle.standardError.write(Data(\(word).utf8))"])
            XCTAssertTrue(found.contains { $0.contains("mentions `\(word.lowercased())`") }, "\(word): \(found)")
        }
        // Prefix forms and interpolations count too.
        XCTAssertTrue(
            violations("AppKitUI/HoverGeometryTrace.swift", ["print(\"\\(event.messages.count)\")"])
                .contains { $0.contains("mentions `message`") })
        XCTAssertTrue(
            violations("AppKitUI/HoverGeometryTrace.swift", ["print(session.titleText)"])
                .contains { $0.contains("mentions `title`") })
        // Multi-line arguments are read to the closing parenthesis.
        XCTAssertTrue(
            violations(
                "AppKitUI/HoverGeometryTrace.swift",
                [
                    // nosemgrep: aism-sensitive-field-to-log -- string literal fed to the project's own privacy sweep as a must-detect case, not a logging call
                    "FileHandle.standardError.write(Data(", "    \"\\(record.prompt)\\n\".utf8))",
                ]
            ).contains { $0.contains("mentions `prompt`") })
    }

    func testTheDetectorStaysQuietOnCommentsIdentifiersAndInnocentArguments() {
        // nosemgrep: aism-sensitive-field-to-log -- string literal of a commented-out call fed to the privacy sweep as a must-stay-quiet case
        XCTAssertEqual(violations("Foo/Bar.swift", ["// print(prompt)", "    // NSLog(\"%@\", title)"]), [])
        XCTAssertEqual(
            violations(
                "Foo/Bar.swift",
                [
                    "let blueprint = 1", "sprint(x)", "x.print()", "let out = printer.print(page)",
                    "outputs(x)", "handle.write(data)", "pipe.fileHandleForWriting.write(data)",
                    "let n = logger.level", "myLogger.info(x)",
                ]), [],
            "member calls, other FileHandles and words that merely end in `print` or `puts` are not logging sites")
        XCTAssertEqual(
            Self.callSites(in: "Swift.print(a)\nos.Logger(subsystem: s, category: c)").count, 2,
            "a prefixed call is one site, not two")
        XCTAssertEqual(violations("AppKitUI/HoverGeometryTrace.swift", ["FileHandle.standardError.write(Data(line.utf8))"]), [])
        XCTAssertEqual(violations("AppKitUI/HoverGeometryTrace.swift", ["print(\"hover \\(frame.minX) \\(frame.width)\")"]), [])
        XCTAssertEqual(
            violations("AppKitUI/HoverGeometryTrace.swift", ["print(\"subtitle\")"]), [],
            "`subtitle` does not start the word `title`")
        XCTAssertEqual(
            violations("AISMCLI/main.swift", ["FileHandle.standardError.write(Data(\"aism: \\(message)\\n\".utf8))"]), [],
            "the one allowed `message` mention")
    }

    func testCallSiteExtractionReadsBalancedArguments() {
        let sites = Self.callSites(in: "print(a(b), \"(\\(c))\")\nNSLog(\"x\")")
        XCTAssertEqual(sites.map(\.argument), ["a(b), \"(\\(c))\"", "\"x\""])
        XCTAssertEqual(Self.sensitiveWords(in: "Data(\"aism: \\(message) \\(body)\\n\".utf8)"), ["message", "body"])
    }
}
