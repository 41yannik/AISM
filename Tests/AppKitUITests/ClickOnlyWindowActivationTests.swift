import XCTest

/// A window must come forward only because the user just clicked a signal or a
/// remedy button. Everything else — a projection tick, the reconcile timer, a
/// late Accessibility grant, an expiring toast — must leave the user's front
/// window exactly where it is.
///
/// `NavigationActivationPolicyTests` proves the policy function answers that
/// correctly. It cannot prove that every path which brings a window forward
/// actually asks it. That is what this file does: a source sweep that fails
/// when a new activation path or a new trigger appears, instead of trusting
/// that today's four call sites stay the only ones. It follows the same
/// "structure, not convention" rule the AccessibilityKit ownership boundary
/// uses.
final class ClickOnlyWindowActivationTests: XCTestCase {

    private var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func source(_ relativePath: String) throws -> String {
        try String(
            contentsOf: repositoryRoot.appendingPathComponent(relativePath),
            encoding: .utf8)
    }

    /// Every `.swift` file under `Sources/`, as (repo-relative path, contents).
    private func productionSources() throws -> [(path: String, text: String)] {
        let sources = repositoryRoot.appendingPathComponent("Sources")
        guard
            let walker = FileManager.default.enumerator(
                at: sources, includingPropertiesForKeys: nil)
        else {
            XCTFail("Sources/ is not enumerable at \(sources.path)")
            return []
        }
        var found: [(String, String)] = []
        for case let url as URL in walker where url.pathExtension == "swift" {
            let relative = url.path
                .replacingOccurrences(of: repositoryRoot.path + "/", with: "")
            found.append((relative, try String(contentsOf: url, encoding: .utf8)))
        }
        XCTAssertFalse(found.isEmpty, "the sweep found no sources to check")
        return found
    }

    /// The body of `func name`, brace-matched. Used to prove that a specific
    /// function contains no activation, which the per-file sweeps cannot show
    /// for a file that is legitimately on the allowlist for another reason.
    private func functionBody(of name: String, in text: String) -> String {
        guard let declaration = text.range(of: "func " + name),
            let open = text.range(
                of: "{", range: declaration.upperBound..<text.endIndex)
        else {
            XCTFail("function \(name) was not found")
            return ""
        }
        var depth = 1
        var index = open.upperBound
        while index < text.endIndex, depth > 0 {
            if text[index] == "{" { depth += 1 }
            if text[index] == "}" { depth -= 1 }
            index = text.index(after: index)
        }
        return String(text[open.upperBound..<index])
    }

    /// Text of each call to `name(`, from the opening parenthesis to its
    /// matching close. Declarations are skipped: only call sites are graded.
    private func callSites(of name: String, in text: String) -> [String] {
        var calls: [String] = []
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: name + "(", range: searchRange) {
            searchRange = found.upperBound..<text.endIndex
            let lineStart =
                text[..<found.lowerBound].lastIndex(of: "\n")
                .map { text.index(after: $0) } ?? text.startIndex
            let line = text[lineStart..<found.upperBound]
            if line.contains("func ") { continue }

            var depth = 1
            var index = found.upperBound
            while index < text.endIndex, depth > 0 {
                if text[index] == "(" { depth += 1 }
                if text[index] == ")" { depth -= 1 }
                index = text.index(after: index)
            }
            calls.append(String(text[found.upperBound..<index]))
        }
        return calls
    }

    // MARK: The guarded entry point

    /// The guard itself. If this disappears, every other rule here is decoration.
    func testStartNavigationAsksThePolicyBeforeAnythingElse() throws {
        let delegate = try source("Sources/AppKitUI/AppDelegate.swift")

        XCTAssertTrue(
            delegate.contains(
                "guard NavigationActivationPolicy.mayActivateWindow(from: trigger)"),
            "startNavigation must consult NavigationActivationPolicy before it runs")
    }

    /// A caller that passes a non-gesture trigger would be refused at runtime,
    /// but the refusal would be silent. Catch it at build time instead.
    func testEveryStartNavigationCallSitePassesAGestureTrigger() throws {
        let delegate = try source("Sources/AppKitUI/AppDelegate.swift")
        let gestures = ["trigger: .sessionRowClick", "trigger: .remedyClick"]

        let calls = callSites(of: "startNavigation", in: delegate)

        XCTAssertFalse(calls.isEmpty, "no startNavigation call sites were found")
        for call in calls {
            XCTAssertTrue(
                gestures.contains(where: call.contains),
                "a startNavigation call passes a non-gesture trigger: \(call)")
        }
    }

    /// The controller's public entry point. Reaching it from anywhere but the
    /// guarded helper would bypass the policy completely. The controller's own
    /// recursive retry is a different, internal signature
    /// (`navigate(storageKey:to:…)`) and is intentionally not matched here.
    func testNavigationControllerIsEnteredOnlyThroughTheGuardedHelper() throws {
        let callers = try productionSources().filter { file in
            file.text.contains(".navigate(storageKey:")
        }.map(\.path)

        XCTAssertEqual(
            Set(callers),
            ["Sources/AppKitUI/AppDelegate.swift"],
            "NavigationController.navigate gained a caller outside the guarded helper")
    }

    // MARK: Raising a foreign window

    /// `NSRunningApplication.activate(options:)` brings someone else's app
    /// forward. `NSApp.activate(ignoringOtherApps:)` only raises AISM's own
    /// windows and is deliberately not swept here.
    func testForeignApplicationActivationStaysInsideTheNavigationPath() throws {
        let activators = try productionSources().filter { file in
            file.text.contains("activate(options:")
        }.map(\.path)

        XCTAssertEqual(
            Set(activators),
            [
                // The three navigation channels, all reached only through the
                // guarded helper.
                "Sources/AccessibilityKit/WindowNavigator.swift",
                "Sources/AccessibilityKit/EditorCLIChannel.swift",
                // "Zurück zu …", offered after a jump and run only from the
                // toast button in the panel or the board.
                "Sources/AppKitUI/AppDelegate.swift",
            ],
            "a new path activates a foreign application; prove it is click-gated first")
    }

    /// No production channel is allowed to offer application-only fallback.
    /// Exact window channels may activate their host as part of an attempt,
    /// but they must subsequently verify the requested window or TTY.
    func testNoApplicationOnlyNavigationChannelExists() throws {
        let channels = try source("Sources/AccessibilityKit/AccessibilityChannel.swift")
        XCTAssertFalse(channels.contains("ApplicationActivationChannel"))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: repositoryRoot.appendingPathComponent(
                    "Sources/AccessibilityKit/ApplicationActivationChannel.swift"
                ).path))
    }

    /// Raising a specific window of another application.
    func testWindowRaisingStaysInsideTheAccessibilityClient() throws {
        let raisers = try productionSources().filter { file in
            file.text.contains("AXUIElementPerformAction(")
        }.map(\.path)

        XCTAssertEqual(
            Set(raisers),
            ["Sources/AccessibilityKit/AXClient.swift"],
            "window raising must stay in the one audited Accessibility client")
    }

    // MARK: The background paths that must only ever look

    /// The reconcile timer calls this every five seconds, and AX window events
    /// call it on every host window change. Resolving is reading: it decides
    /// which window *would* be the target. The moment it also activated one,
    /// windows would start changing on their own, which is the exact failure
    /// this whole policy exists to prevent.
    func testTheRepeatingResolvePathOnlyResolves() throws {
        let delegate = try source("Sources/AppKitUI/AppDelegate.swift")

        let body = functionBody(of: "resolveNow", in: delegate)

        XCTAssertFalse(body.isEmpty, "resolveNow body was not extracted")
        for forbidden in ["activate(", "startNavigation(", ".navigate(", "raise"] {
            XCTAssertFalse(
                body.contains(forbidden),
                "the repeating resolve path must never actuate: found \(forbidden)")
        }
    }

    /// A grant can arrive long after the click that requested it. Resuming the
    /// jump then would raise a window the user is no longer expecting.
    func testALateAccessibilityGrantOnlyClearsThePendingRetry() throws {
        let delegate = try source("Sources/AppKitUI/AppDelegate.swift")

        let body = functionBody(of: "applyAXTrustState", in: delegate)

        XCTAssertFalse(body.isEmpty, "applyAXTrustState body was not extracted")
        XCTAssertTrue(
            body.contains("pendingAccessibilityRetry = nil"),
            "a grant must consume the pending retry")
        for forbidden in ["activate(", "startNavigation(", ".navigate("] {
            XCTAssertFalse(
                body.contains(forbidden),
                "a late trust grant must not navigate: found \(forbidden)")
        }
    }

    // MARK: The non-gesture triggers

    /// Each trigger the policy refuses must stay refused. Listing them here
    /// makes adding a case to the enum a decision, not an accident: a new
    /// trigger that should never activate belongs in this list.
    func testEveryNonGestureTriggerIsRefusedByName() throws {
        let policy = try source("Sources/AppCore/NavigationActivationPolicy.swift")

        for refused in [
            "axTrustBecameGranted", "projectionTick", "reconcileTimer",
            "toastExpiry", "pendingReturn",
        ] {
            XCTAssertTrue(
                policy.contains(refused),
                "\(refused) vanished from the policy; a dropped trigger is a silent allow")
        }
        // The refusing branch returns false exactly once, for all of them.
        XCTAssertTrue(
            policy.contains("return false"),
            "the policy no longer refuses any trigger")
    }
}
