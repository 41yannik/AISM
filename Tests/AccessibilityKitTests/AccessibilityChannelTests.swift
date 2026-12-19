import XCTest
import DomainCore
import AdapterCore
@testable import AccessibilityKit

final class AccessibilityChannelTests: XCTestCase {
    private let fingerprint = WindowFingerprint(
        hostBundleID: KnownHosts.vsCodeBundleID,
        windowToken: WindowToken(rawValue: "test:1"),
        workspaceToken: nil,
        capturedAt: Date())

    func testMeasuredVSCodeProfileUsesTheWindowMenuFallback() {
        let target = NavigationTarget(
            fingerprint: fingerprint,
            hostProfileID: HostCatalog.vsCode.id,
            family: .vsCodeFamily,
            sessionIsLive: true)

        XCTAssertTrue(
            AccessibilityChannel(isTrusted: { true }).canHandle(target))
        XCTAssertEqual(
            AccessibilityChannel.route(for: target), .selectWindowMenuItem)
    }

    func testCursorUsesTheWindowMenuFallback() {
        let target = NavigationTarget(
            fingerprint: fingerprint,
            hostProfileID: HostCatalog.cursor.id,
            family: .vsCodeFamily,
            sessionIsLive: true)

        XCTAssertTrue(
            AccessibilityChannel(isTrusted: { true }).canHandle(target))
        XCTAssertEqual(
            AccessibilityChannel.route(for: target), .selectWindowMenuItem)
    }

    func testTerminalUsesRawAXRaise() {
        let target = NavigationTarget(
            fingerprint: WindowFingerprint(
                hostBundleID: KnownHosts.terminalBundleID,
                windowToken: WindowToken(rawValue: "test:terminal"),
                workspaceToken: nil,
                capturedAt: Date()),
            hostProfileID: HostCatalog.appleTerminal.id,
            family: .appleTerminal,
            sessionIsLive: true)

        XCTAssertEqual(AccessibilityChannel.route(for: target), .raiseWindow)
    }

    /// Review finding 2026-10-01: a failed raise restores focus only while
    /// the attempt is current and its target app is still frontmost.
    func testFocusIsRestoredOnlyForTheCurrentAttempt() {
        func restore(
            failed: Bool = true, cancelled: Bool = false,
            previous: String = "com.apple.Terminal",
            frontmost: String? = "com.microsoft.VSCode"
        ) -> Bool {
            AccessibilityChannel.shouldRestoreFocus(
                failed: failed, cancelled: cancelled, previousBundle: previous,
                targetBundle: "com.microsoft.VSCode", currentFrontmostBundle: frontmost)
        }
        XCTAssertTrue(restore())
        XCTAssertFalse(restore(failed: false), "a successful raise keeps the target")
        XCTAssertFalse(restore(cancelled: true), "a newer navigation superseded this one")
        XCTAssertFalse(restore(frontmost: "com.apple.Safari"), "someone else took focus")
        XCTAssertFalse(restore(frontmost: nil))
        XCTAssertFalse(restore(previous: "com.microsoft.VSCode"), "same app, nothing to restore")
    }

    // MARK: Stale-token guard

    private var terminalTarget: NavigationTarget {
        NavigationTarget(
            fingerprint: WindowFingerprint(
                hostBundleID: KnownHosts.terminalBundleID,
                windowToken: WindowToken(rawValue: "test:stale"),
                workspaceToken: nil,
                capturedAt: Date()),
            hostProfileID: HostCatalog.appleTerminal.id,
            family: .appleTerminal,
            sessionIsLive: true)
    }

    func testAStaleTokenOnTheRaiseRouteIsRefused() {
        XCTAssertEqual(
            AccessibilityChannel.staleTokenFailure(
                for: terminalTarget, isRaisable: { _ in false }),
            .staleBinding)
        XCTAssertNil(
            AccessibilityChannel.staleTokenFailure(
                for: terminalTarget, isRaisable: { _ in true }),
            "a known token goes on to the raise")
    }

    /// The Window-menu route still reads its target title from the registry.
    /// A forgotten token must be refused before the editor is activated.
    func testAStaleTokenOnTheWindowMenuRouteIsRefused() {
        let target = NavigationTarget(
            fingerprint: fingerprint, hostProfileID: HostCatalog.vsCode.id,
            family: .vsCodeFamily, sessionIsLive: true)
        XCTAssertEqual(
            AccessibilityChannel.staleTokenFailure(for: target, isRaisable: { _ in false }),
            .staleBinding)
        XCTAssertNil(
            AccessibilityChannel.staleTokenFailure(for: target, isRaisable: { _ in true }))
    }

    /// Driven through `start`: the stale token is refused before an actuation
    /// exists, so nothing was activated and there is no focus to restore.
    func testStartRefusesAStaleTokenBeforeAnyActuation() async {
        let checked = Box()
        let channel = AccessibilityChannel(
            isTrusted: { true },
            isRaisable: { fingerprint in
                checked.record(fingerprint.windowToken)
                return false
            })
        let result = await channel.start(terminalTarget)
        guard case .failure(let failure) = result else {
            return XCTFail("a stale token must not start an actuation")
        }
        XCTAssertEqual(failure, .staleBinding)
        XCTAssertEqual(checked.tokens, [WindowToken(rawValue: "test:stale")])
    }

    func testStartRefusesStaleWindowMenuTokenBeforeAnyActuation() async {
        let checked = Box()
        let target = NavigationTarget(
            fingerprint: fingerprint, hostProfileID: HostCatalog.vsCode.id,
            family: .vsCodeFamily, sessionIsLive: true)
        let channel = AccessibilityChannel(
            isTrusted: { true },
            isRaisable: { fingerprint in
                checked.record(fingerprint.windowToken)
                return false
            })
        let result = await channel.start(target)
        guard case .failure(let failure) = result else {
            return XCTFail("a stale menu token must not start an actuation")
        }
        XCTAssertEqual(failure, .staleBinding)
        XCTAssertEqual(checked.tokens, [fingerprint.windowToken])
    }

    func testStartReportsMissingTrustBeforeLookingAtTheToken() async {
        let checked = Box()
        let channel = AccessibilityChannel(
            isTrusted: { false },
            isRaisable: {
                checked.record($0.windowToken); return false
            })
        let result = await channel.start(terminalTarget)
        guard case .failure(let failure) = result else {
            return XCTFail("an untrusted channel must not start")
        }
        XCTAssertEqual(failure, .permissionDenied)
        XCTAssertTrue(checked.tokens.isEmpty)
    }

    // MARK: AX failure mapping

    /// Duplicate titles reach the controller as their own failure, never as
    /// a generic refused command.
    func testAnAmbiguousWindowStaysAmbiguousThroughTheChannel() {
        XCTAssertEqual(
            AccessibilityChannel.channelFailure(for: .ambiguousWindow), .ambiguousWindow)
        XCTAssertEqual(
            AccessibilityChannel.channelFailure(for: .staleBinding), .staleBinding)
        XCTAssertEqual(
            AccessibilityChannel.channelFailure(for: .menuUnreadable), .menuUnreadable)
        XCTAssertEqual(
            AccessibilityChannel.channelFailure(for: .noValue), .commandFailed("noValue"))
        XCTAssertEqual(
            AccessibilityChannel.channelFailure(for: .notTrusted), .permissionDenied)
        XCTAssertEqual(AccessibilityChannel.channelFailure(for: .appGone), .appGone)
        XCTAssertEqual(AccessibilityChannel.channelFailure(for: .timedOut), .timedOut)
        XCTAssertEqual(
            AccessibilityChannel.channelFailure(for: .apiError(-25204)), .apiError(-25204))
    }

    /// The whole chain from the title search to the channel's answer.
    func testDuplicateTitlesBecomeAnAmbiguousChannelFailure() {
        let selection = DeferredWindowSelection.select(
            wanted: "AISM", titles: ["AISM", "Other", "AISM"])
        XCTAssertEqual(selection, .ambiguous)
        XCTAssertEqual(selection.raiseFailure, .ambiguousWindow)
        XCTAssertEqual(
            selection.raiseFailure.map(AccessibilityChannel.channelFailure(for:)),
            .ambiguousWindow)
    }

    private final class Box: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [WindowToken] = []
        var tokens: [WindowToken] { lock.lock(); defer { lock.unlock() }; return stored }
        func record(_ token: WindowToken) { lock.lock(); stored.append(token); lock.unlock() }
    }
}
