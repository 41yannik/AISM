import XCTest
import ApplicationServices
import DomainCore
import AdapterCore
import CorrelationCore
@testable import AccessibilityKit

/// Chromium hosts publish no Accessibility tree until they are activated, and
/// correlation may not activate anything, so their candidates come from the
/// window server and carry a token that is resolved later, by title.
final class DeferredWindowTokenTests: XCTestCase {

    private var registry = AXWindowRegistry()

    override func setUp() {
        super.setUp()
        registry = AXWindowRegistry()
    }

    func testSameProcessAndTitleKeepTheSameToken() {
        let first = registry.deferredToken(pid: 501, title: "main.swift — Projekt")
        let again = registry.deferredToken(pid: 501, title: "main.swift — Projekt")
        XCTAssertEqual(first, again, "a candidate must keep its identity across scans")
    }

    func testDifferentTitlesAndProcessesGetDifferentTokens() {
        let a = registry.deferredToken(pid: 501, title: "a — Projekt")
        let b = registry.deferredToken(pid: 501, title: "b — Projekt")
        let other = registry.deferredToken(pid: 777, title: "a — Projekt")
        XCTAssertNotEqual(a, b)
        XCTAssertNotEqual(a, other, "two hosts of the same bundle must not be confused")
    }

    func testWindowNumbersKeepEqualTitlesAsDifferentWindows() {
        let first = registry.deferredToken(
            pid: 501, title: "AISM", windowNumber: 41)
        let second = registry.deferredToken(
            pid: 501, title: "AISM", windowNumber: 42)
        let firstAgain = registry.deferredToken(
            pid: 501, title: "renamed", windowNumber: 41)

        XCTAssertNotEqual(first, second)
        XCTAssertEqual(first, firstAgain)
        XCTAssertEqual(registry.token(pid: 501, windowNumber: 41), first)
    }

    func testFocusedAXElementReusesUniqueWindowServerToken() {
        let expected = registry.deferredToken(
            pid: getpid(), title: "AISM", windowNumber: 41)
        let focused = AXUIElementCreateApplication(getpid())

        XCTAssertEqual(
            registry.token(for: focused, pid: getpid(), title: "AISM"),
            expected)
    }

    func testFocusedBareProjectTitleReusesFullElectronWindowToken() {
        let expected = registry.deferredToken(
            pid: getpid(),
            title: "Willkommen — AISM",
            windowNumber: 41)

        XCTAssertEqual(
            registry.token(
                for: AXUIElementCreateApplication(getpid()),
                pid: getpid(),
                title: "AISM"),
            expected)
    }

    func testFocusedAXElementDoesNotGuessBetweenEqualTitles() {
        let first = registry.deferredToken(
            pid: getpid(), title: "AISM", windowNumber: 41)
        let second = registry.deferredToken(
            pid: getpid(), title: "AISM", windowNumber: 42)
        let focused = registry.token(
            for: AXUIElementCreateApplication(getpid()),
            pid: getpid(),
            title: "AISM")

        XCTAssertNotEqual(focused, first)
        XCTAssertNotEqual(focused, second)
    }

    /// The token is opaque and process-scoped, exactly like an element token.
    func testATokenIsNotReadableForAnotherProcess() {
        let token = registry.deferredToken(pid: 501, title: "a — Projekt")
        XCTAssertEqual(registry.deferredTitle(for: token, pid: 501), "a — Projekt")
        XCTAssertNil(registry.deferredTitle(for: token, pid: 502))
    }

    func testAnElementTokenHasNoDeferredTitle() {
        let element = AXUIElementCreateApplication(getpid())
        let token = registry.token(for: element, pid: getpid())
        XCTAssertNil(registry.deferredTitle(for: token, pid: getpid()))
    }

    /// Once the real element is known the token stops being a title lookup, so a
    /// second raise does not have to search again.
    func testBindingUpgradesADeferredTokenToItsElement() {
        let token = registry.deferredToken(
            pid: getpid(), title: "a — Projekt", windowNumber: 71)
        registry.bind(token, to: AXUIElementCreateApplication(getpid()), pid: getpid())
        XCTAssertNotNil(registry.element(for: token, pid: getpid()))
        XCTAssertNil(registry.deferredTitle(for: token, pid: getpid()))
        XCTAssertEqual(
            registry.token(pid: getpid(), windowNumber: 71), token,
            "window-server verification must survive AX binding")
        XCTAssertEqual(
            registry.windowTitle(for: token, pid: getpid()), "a — Projekt",
            "the Window-menu fallback still needs the volatile title")
    }

    func testBindingFromAForeignProcessIsIgnored() {
        let token = registry.deferredToken(pid: 501, title: "a — Projekt")
        registry.bind(token, to: AXUIElementCreateApplication(getpid()), pid: 502)
        XCTAssertEqual(
            registry.deferredTitle(for: token, pid: 501), "a — Projekt",
            "a mismatched process must not rewrite a token")
    }

    func testOnlyChromiumHostsUseTheWindowServerPath() {
        XCTAssertTrue(ElectronWindowSource.isElectron(HostCatalog.cursor.family))
        XCTAssertTrue(ElectronWindowSource.isElectron(HostCatalog.vsCode.family))
        XCTAssertTrue(ElectronWindowSource.isElectron(HostCatalog.antigravity.family))
        XCTAssertFalse(
            ElectronWindowSource.isElectron(HostCatalog.appleTerminal.family),
            "Terminal exposes its windows without being asked")
    }

    func testBareElectronWorkspaceTitleIsUsableForCorrelation() {
        XCTAssertEqual(HostAdapters.electronProjectName(from: "AISM"), "AISM")
    }

    func testElectronBrandSuffixDoesNotReplaceTheWorkspaceName() {
        XCTAssertEqual(
            HostAdapters.electronProjectName(
                from: "main.swift — AISM — Visual Studio Code"),
            "AISM")
        XCTAssertEqual(
            HostAdapters.electronProjectName(from: "main.swift - AISM - Cursor"),
            "AISM")
    }

    func testElectronAbsolutePathStaysAtTheWorkspaceBoundary() {
        XCTAssertNil(
            HostAdapters.electronProjectName(from: "main.swift — /private/repo/AISM"),
            "paths are handled by the hashed workspace path, not as project labels")
    }

    func testWindowServerSupplementsAPartialAccessibilityWindowList() {
        func fact(_ title: String, token: String) -> RawWindowFacts {
            RawWindowFacts(
                pid: 501, processStartTimeMicros: 7,
                windowToken: WindowToken(rawValue: token),
                title: title, workspacePath: nil, isFocused: false)
        }
        let merged = ElectronWindowSource.supplement(
            axFacts: [fact("AISM", token: "ax-a"), fact("Other", token: "ax-b")],
            with: [
                fact("AISM", token: "cg-a"),
                fact("Other", token: "cg-b"),
                fact("Third", token: "cg-c"),
            ])
        XCTAssertEqual(merged.map(\.windowToken.rawValue), ["cg-a", "cg-b", "cg-c"])
    }

    func testWindowSupplementPreservesDuplicateTitlesAsSeparateWindows() {
        func fact(_ token: String) -> RawWindowFacts {
            RawWindowFacts(
                pid: 501, processStartTimeMicros: 7,
                windowToken: WindowToken(rawValue: token),
                title: "AISM", workspacePath: nil, isFocused: false)
        }
        let merged = ElectronWindowSource.supplement(
            axFacts: [fact("ax-1")],
            with: [fact("cg-1"), fact("cg-2")])
        XCTAssertEqual(
            merged.map(\.windowToken.rawValue), ["cg-1", "cg-2", "ax-1"],
            "an unpaired AX identity cannot be assigned to either numbered sibling")
    }

    // MARK: AX/WindowServer twins

    private func twinFact(
        _ title: String, token: String, pid: Int32 = 501,
        projectName: String? = nil, focused: Bool = false
    ) -> RawWindowFacts {
        RawWindowFacts(
            pid: pid, processStartTimeMicros: 7,
            windowToken: WindowToken(rawValue: token),
            title: title, workspacePath: nil, projectName: projectName,
            isFocused: focused)
    }

    /// The registry already gave the AX element the WindowServer token. A
    /// different AX title (dirty marker) must not turn it into a second fact.
    func testAXTwinWithTheSameTokenCollapsesDespiteADifferentTitle() {
        let merged = ElectronWindowSource.supplement(
            axFacts: [twinFact("● main.swift — AISM", token: "cg-a", focused: true)],
            with: [
                twinFact(
                    "main.swift — AISM — Visual Studio Code", token: "cg-a",
                    projectName: "AISM"),
                twinFact(
                    "Other — Visual Studio Code", token: "cg-b",
                    projectName: "Other"),
            ])
        XCTAssertEqual(merged.map(\.windowToken.rawValue), ["cg-a", "cg-b"])
        XCTAssertEqual(
            merged.first?.projectName, "AISM",
            "the stripped AX copy must not erase the folder name")
        XCTAssertEqual(merged.first?.isFocused, true)
    }

    /// A different AX token and title, but one window of this process carries
    /// that folder name on each side: the same window.
    func testAXTwinCollapsesByAUniqueProjectNameInTheSameProcess() {
        let merged = ElectronWindowSource.supplement(
            axFacts: [twinFact("● main.swift — AISM", token: "ax-1")],
            with: [
                twinFact(
                    "main.swift — AISM — Visual Studio Code", token: "cg-a",
                    projectName: "AISM"),
                twinFact(
                    "Other — Visual Studio Code", token: "cg-b",
                    projectName: "Other"),
            ])
        XCTAssertEqual(merged.map(\.windowToken.rawValue), ["cg-a", "cg-b"])
    }

    /// Two windows sharing a folder name cannot be told apart by it, so the
    /// AX fact stays separate and the match stays ambiguous.
    func testAXTwinDoesNotCollapseWhenTheProjectNameIsShared() {
        let merged = ElectronWindowSource.supplement(
            axFacts: [twinFact("● main.swift — AISM", token: "ax-1")],
            with: [
                twinFact("a.swift — AISM", token: "cg-a", projectName: "AISM"),
                twinFact("b.swift — AISM", token: "cg-b", projectName: "AISM"),
            ])
        XCTAssertEqual(merged.map(\.windowToken.rawValue), ["cg-a", "cg-b", "ax-1"])
    }

    func testAXTwinDoesNotCollapseAcrossProcesses() {
        let merged = ElectronWindowSource.supplement(
            axFacts: [twinFact("● main.swift — AISM", token: "ax-1", pid: 777)],
            with: [twinFact("main.swift — AISM", token: "cg-a", projectName: "AISM")])
        XCTAssertEqual(merged.map(\.windowToken.rawValue), ["cg-a", "ax-1"])
    }

    /// A token match on one of two "Shared" windows must not make the other
    /// look unique: a leftover AX fact named "Shared" (perhaps a window in
    /// the middle of a title change) stays separate instead of donating its
    /// evidence to the wrong window.
    func testTokenMatchedDuplicateDoesNotMakeItsTwinLookUnique() {
        var leftover = twinFact("● notes.md — Shared", token: "ax-9")
        leftover.workspacePath = "/elsewhere/Shared"
        let merged = ElectronWindowSource.supplement(
            axFacts: [twinFact("a.swift — Shared", token: "cg-a"), leftover],
            with: [
                twinFact("a.swift — Shared", token: "cg-a", projectName: "Shared"),
                twinFact("b.swift — Shared", token: "cg-b", projectName: "Shared"),
            ])
        XCTAssertEqual(merged.map(\.windowToken.rawValue), ["cg-a", "cg-b", "ax-9"])
        XCTAssertNil(
            merged[1].workspacePath,
            "the second Shared window must not inherit the leftover's path")
    }

    /// The registry gave a newly opened sibling B the token of A while B had
    /// no WindowServer entry yet. Once both are listed, the shared token must
    /// not pair B's AX fact with A: B's title pairs it with B, and A keeps
    /// nothing of B's path or focus.
    func testSiblingCarryingAnotherWindowsTokenPairsByTitleNotToken() {
        var b = twinFact("y — Shared", token: "cg-a", focused: true)
        b.workspacePath = "/repo/b/Shared"
        let merged = ElectronWindowSource.supplement(
            axFacts: [b],
            with: [
                twinFact("x — Shared", token: "cg-a", projectName: "Shared"),
                twinFact("y — Shared", token: "cg-b", projectName: "Shared"),
            ])
        XCTAssertEqual(merged.map(\.windowToken.rawValue), ["cg-a", "cg-b"])
        XCTAssertNil(merged[0].workspacePath, "A must not inherit B's path")
        XCTAssertFalse(merged[0].isFocused, "A must not inherit B's focus")
        XCTAssertEqual(merged[1].workspacePath, "/repo/b/Shared")
        XCTAssertTrue(merged[1].isFocused)

        // A session in B never resolves to A: B's own evidence stays on B.
        let host = HostDescriptor(
            profile: HostCatalog.vsCode, bundleID: KnownHosts.vsCodeBundleID,
            detectedVersion: "1.140.0")
        let now = Date(timeIntervalSince1970: 1_000)
        let session = ProcessIdentity(pid: 4_000, startTimeMicros: 1)
        let candidates = WindowCandidateBuilder.enrich(
            merged.map { WindowCandidateBuilder.build($0, host: host, now: now) },
            sessionProcess: session, sessionProcessTree: [4_000, 501])
        var input = CorrelationInput(
            session: SessionIdentity(
                key: SessionKey(provider: "claude-code", providerSessionID: "s1"),
                process: session),
            cwd: "/repo/b/Shared", tty: nil, candidates: candidates, now: now)
        input.workspaceRoot = "/repo/b/Shared"
        input.expectedHostBundleIDs = [KnownHosts.vsCodeBundleID]
        if case .unique(let bound, _, _) = CorrelationScorer.resolve(input) {
            XCTAssertNotEqual(
                bound.windowToken.rawValue, "cg-a",
                "A must not become falsely unique")
        }
    }

    // MARK: Binding by title

    func testASingleWindowWithTheWantedTitleIsSelected() {
        XCTAssertEqual(
            DeferredWindowSelection.select(wanted: "A", titles: ["B", nil, "A"]),
            .match(2))
    }

    func testTwoWindowsWithTheWantedTitleAreAmbiguousAndBindNothing() {
        XCTAssertEqual(
            DeferredWindowSelection.select(wanted: "A", titles: ["A", "B", "A"]),
            .ambiguous)
    }

    func testNoWindowWithTheWantedTitleSelectsNothing() {
        XCTAssertEqual(
            DeferredWindowSelection.select(wanted: "A", titles: ["B", nil]), .none)
        XCTAssertEqual(DeferredWindowSelection.select(wanted: "A", titles: []), .none)
    }

    func testOnlyKnownTokensOfTheSameProcessAreBound() {
        let token = registry.deferredToken(pid: 501, title: "A")
        XCTAssertTrue(registry.isBound(token, pid: 501))
        XCTAssertFalse(registry.isBound(token, pid: 777), "another process")
        XCTAssertFalse(registry.isBound(WindowToken(rawValue: "gone"), pid: 501))
        registry.remove(token)
        XCTAssertFalse(registry.isBound(token, pid: 501), "stale after removal")
    }

    func testOnlyAnAmbiguousSelectionReportsAmbiguityToTheRaise() {
        XCTAssertNil(DeferredWindowSelection.match(0).raiseFailure)
        XCTAssertEqual(DeferredWindowSelection.ambiguous.raiseFailure, .ambiguousWindow)
        XCTAssertEqual(
            DeferredWindowSelection.none.raiseFailure, .noValue,
            "a window that is not there is not an ambiguity")
    }

    // MARK: WindowNavigator.isRaisable

    private func target(_ token: WindowToken) -> WindowFingerprint {
        WindowFingerprint(
            hostBundleID: KnownHosts.terminalBundleID, hostPID: 501,
            windowToken: token, workspaceToken: nil, capturedAt: Date())
    }

    func testATokenTheRegistryKnowsIsRaisable() {
        let token = registry.deferredToken(pid: 501, title: "A")
        XCTAssertTrue(
            WindowNavigator.isRaisable(
                target: target(token), hostPID: 501, registry: registry))
        let element = registry.token(
            for: AXUIElementCreateApplication(getpid()), pid: getpid())
        XCTAssertTrue(
            WindowNavigator.isRaisable(
                target: target(element), hostPID: getpid(), registry: registry),
            "an element token is as raisable as a deferred one")
    }

    func testAStaleTokenIsNotRaisable() {
        let token = registry.deferredToken(pid: 501, title: "A")
        XCTAssertFalse(
            WindowNavigator.isRaisable(
                target: target(WindowToken(rawValue: "unknown")),
                hostPID: 501, registry: registry))
        XCTAssertFalse(
            WindowNavigator.isRaisable(
                target: target(token), hostPID: 777, registry: registry),
            "a token from another process of the same host")
        registry.remove(token)
        XCTAssertFalse(
            WindowNavigator.isRaisable(
                target: target(token), hostPID: 501, registry: registry))
    }

    /// No running host: the guard stays out of the way so activation reports
    /// "app is gone" instead of a misleading stale token.
    func testAMissingHostLeavesTheAnswerToActivation() {
        XCTAssertTrue(
            WindowNavigator.isRaisable(
                target: target(WindowToken(rawValue: "unknown")),
                hostPID: nil, registry: registry))
    }
}
