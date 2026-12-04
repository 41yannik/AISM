import XCTest
import DomainCore
import AdapterCore
import Persistence
@testable import AppCore

/// A live Terminal session is addressed per TAB. Terminal's window token names
/// only the containing window, so nothing that proves just the window may mark
/// such a session seen: not the already-here check, not an Accessibility raise.
@MainActor
final class TerminalTabPrecisionTests: XCTestCase {

    private let now = Date(timeIntervalSince1970: 600_000)
    private let windowToken = WindowToken(rawValue: "terminal:3")

    private final class Recorder: @unchecked Sendable {
        var seen: [String] = []
        var feedback: [NavigationFeedback?] = []
        var outcomes: [NavigationOutcomeRecord] = []
        var attemptedChannels: [NavigationChannelID] = []
    }

    private func fingerprint() -> WindowFingerprint {
        WindowFingerprint(
            hostBundleID: KnownHosts.terminalBundleID, windowToken: windowToken,
            workspaceToken: nil, capturedAt: now)
    }

    private func tabChannel(
        _ result: Result<NavigationEvidence, NavigationChannelFailure>,
        recorder: Recorder
    ) -> StubChannel {
        var channel = StubChannel(
            id: .appleScriptTerminal,
            precision: .tab,
            permission: .automation(bundleID: KnownHosts.terminalBundleID))
        channel.result = result
        channel.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        return channel
    }

    /// Stands in for the real AccessibilityChannel: window precision, AX
    /// permission, and a raise that the token verifier will accept.
    private func windowChannel(recorder: Recorder) -> StubChannel {
        var channel = StubChannel(
            id: .accessibility, precision: .window, permission: .accessibility)
        channel.result = .success(
            NavigationEvidence(
                commandAccepted: true, appActivated: true))
        channel.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        return channel
    }

    private func controller(
        channels: [any NavigationChannel],
        recorder: Recorder
    ) -> NavigationController {
        let token = windowToken
        return NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { true },
                resolution: { _ in
                    .unique(
                        candidate: self.fingerprint(), score: 40,
                        reasons: [.ancestorMatch, .hostBundleIDMatch])
                },
                channels: { channels },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint,
                        hostProfileID: "apple-terminal",
                        family: .appleTerminal,
                        tty: "/dev/ttys004",
                        sessionIsLive: true)
                },
                // The session's Terminal WINDOW is frontmost and focused, which is
                // all a window token can say. The selected tab may be another one.
                observeFrontmost: { (KnownHosts.terminalBundleID, token) },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                recordOutcome: { recorder.outcomes.append($0) },
                now: { self.now }))
    }

    // MARK: N-1: already here

    func testAlreadyHereOnTheTerminalWindowIsNotSeenWithoutTTYReadback() async {
        let recorder = Recorder()
        let tab = tabChannel(
            .success(
                NavigationEvidence(
                    exactlyAddressed: true, commandAccepted: true,
                    appActivated: true, windowVerified: false,
                    tabSelectedUnverified: true)),
            recorder: recorder)
        let c = controller(channels: [tab], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertEqual(
            recorder.attemptedChannels, [.appleScriptTerminal],
            "the tab channel must run instead of the window shortcut")
        XCTAssertTrue(
            recorder.seen.isEmpty,
            "the same window can show another session's tab")
        XCTAssertFalse(
            recorder.feedback.compactMap { $0 }
                .contains { $0.message == "Bereits in diesem Fenster" })
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable)
    }

    func testAlreadyHereOnTheTerminalWindowIsSeenAfterExactTTYReadback() async {
        let recorder = Recorder()
        let tab = tabChannel(
            .success(
                NavigationEvidence(
                    exactlyAddressed: true, commandAccepted: true,
                    appActivated: true, windowVerified: true)),
            recorder: recorder)
        let c = controller(channels: [tab], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertEqual(recorder.attemptedChannels, [.appleScriptTerminal])
        XCTAssertEqual(recorder.seen, ["claude-code#tab-b"])
        XCTAssertEqual(recorder.outcomes.last?.channel, "appleScriptTerminal")
    }

    // MARK: N-2: Accessibility fallback on Terminal

    func testAccessibilityRaiseOfATerminalWindowNeverEarnsSeen() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.commandFailed("osascript")), recorder: recorder)
        let c = controller(
            channels: [tab, windowChannel(recorder: recorder)], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertEqual(recorder.attemptedChannels, [.appleScriptTerminal, .accessibility])
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.channel, "accessibility")
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable)
        XCTAssertFalse(recorder.outcomes.contains { $0.outcome == .verified })
    }

    func testAccessibilityRaiseDoesNotHideTheAutomationDenial() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.permissionDenied), recorder: recorder)
        let c = controller(
            channels: [tab, windowChannel(recorder: recorder)], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertTrue(recorder.seen.isEmpty)
        let shown = recorder.feedback.last ?? nil
        XCTAssertEqual(shown?.cause, .automationDenied)
        XCTAssertEqual(
            shown?.secondary,
            .openAutomationSettings(storageKey: "claude-code#tab-b"))
    }

    // MARK: N-7: the tab channel's own answer reaches the user

    func testAVanishedTabSaysSoInsteadOfActivationRefused() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.targetNotOpen), recorder: recorder)
        let c = controller(
            channels: [tab, windowChannel(recorder: recorder)], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertTrue(recorder.seen.isEmpty)
        let shown = recorder.feedback.last ?? nil
        XCTAssertEqual(shown?.message, "Kein Fenster mit diesem Projekt offen")
        XCTAssertEqual(
            shown?.primary, .selectWindowManually(storageKey: "claude-code#tab-b"),
            "opening a new editor window is no remedy for a Terminal tab")
    }

    /// The Accessibility fallback after the tab answer lost its grant. The
    /// permission remedy cannot bring back a closed tab, so the tab's own
    /// answer stays the one the user hears.
    func testALostAccessibilityGrantDoesNotHideTheVanishedTab() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.targetNotOpen), recorder: recorder)
        var window = windowChannel(recorder: recorder)
        window.result = .failure(.permissionDenied)
        let c = controller(channels: [tab, window], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertEqual(recorder.attemptedChannels, [.appleScriptTerminal, .accessibility])
        XCTAssertTrue(recorder.seen.isEmpty)
        let shown = recorder.feedback.last ?? nil
        XCTAssertEqual(shown?.message, "Kein Fenster mit diesem Projekt offen")
        XCTAssertEqual(shown?.primary, .selectWindowManually(storageKey: "claude-code#tab-b"))
    }

    func testAnAmbiguousAccessibilityFallbackDoesNotHideTheTabAnswer() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.targetNotOpen), recorder: recorder)
        var window = windowChannel(recorder: recorder)
        window.result = .failure(.ambiguousWindow)
        let c = controller(channels: [tab, window], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertTrue(recorder.seen.isEmpty)
        let shown = recorder.feedback.last ?? nil
        XCTAssertEqual(shown?.message, "Kein Fenster mit diesem Projekt offen")
        XCTAssertEqual(shown?.primary, .selectWindowManually(storageKey: "claude-code#tab-b"))
    }

    /// A stale Accessibility binding says "rescan and retry", which cannot
    /// bring back a closed tab either. The tab's answer and remedy stay.
    func testAStaleAccessibilityBindingDoesNotHideTheTabAnswer() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.targetNotOpen), recorder: recorder)
        var window = windowChannel(recorder: recorder)
        window.result = .failure(.staleBinding)
        let c = controller(channels: [tab, window], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        XCTAssertTrue(recorder.seen.isEmpty)
        let shown = recorder.feedback.last ?? nil
        XCTAssertEqual(shown?.message, "Kein Fenster mit diesem Projekt offen")
        XCTAssertNotEqual(shown?.message, "Fensterzuordnung veraltet")
        XCTAssertEqual(shown?.primary, .selectWindowManually(storageKey: "claude-code#tab-b"))
    }

    func testATerminalThatDidNotAnswerIsATimeoutNotARefusal() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.timedOut), recorder: recorder)
        let c = controller(channels: [tab], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        let shown = recorder.feedback.last ?? nil
        XCTAssertEqual(shown?.message, "Fenster reagiert nicht")
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .verificationTimedOut)
    }

    func testACancelledTabJumpHasItsOwnWording() async {
        let recorder = Recorder()
        let tab = tabChannel(.failure(.cancelled), recorder: recorder)
        let c = controller(channels: [tab], recorder: recorder)

        await c.navigate(storageKey: "claude-code#tab-b")

        let shown = recorder.feedback.last ?? nil
        XCTAssertEqual(shown?.message, "Sprung abgebrochen")
        XCTAssertNotEqual(shown?.message, "Aktivierung abgelehnt")
        XCTAssertTrue(recorder.seen.isEmpty)
    }

    /// Only a live Terminal TTY carries tab identity. Other targets keep their
    /// existing window-precision behaviour.
    func testRequiresTabReadbackOnlyForALiveTerminalTTY() {
        func target(family: HostFamily, tty: String?, live: Bool) -> NavigationTarget {
            NavigationTarget(
                fingerprint: fingerprint(), hostProfileID: "x", family: family,
                tty: tty, sessionIsLive: live)
        }
        XCTAssertTrue(
            NavigationController.requiresTabReadback(
                target(family: .appleTerminal, tty: "/dev/ttys004", live: true)))
        XCTAssertFalse(
            NavigationController.requiresTabReadback(
                target(family: .appleTerminal, tty: nil, live: true)))
        XCTAssertFalse(
            NavigationController.requiresTabReadback(
                target(family: .appleTerminal, tty: "/dev/ttys004", live: false)))
        XCTAssertFalse(
            NavigationController.requiresTabReadback(
                target(family: .vsCodeFamily, tty: "/dev/ttys004", live: true)))
        // C3: tabbed terminal emulators (iTerm2, Ghostty, Warp) always require
        // tab-level readback and must never mark seen from window focus alone.
        XCTAssertTrue(
            NavigationController.requiresTabReadback(
                target(family: .terminalEmulator, tty: "/dev/ttys004", live: true)))
        XCTAssertTrue(
            NavigationController.requiresTabReadback(
                target(family: .terminalEmulator, tty: nil, live: true)))
    }

    /// C3: iTerm2, Ghostty, and Warp have no tab-level verification channel.
    /// Raising the window reports "Sprung nicht bestätigt" instead of marking seen.
    func testTabbedTerminalEmulatorReportsUnverifiedInsteadOfMarkingSeen() async {
        for profile in [HostCatalog.iterm2, HostCatalog.ghostty, HostCatalog.warp] {
            let bundleID = profile.bundleIDs[0]
            let recorder = Recorder()
            let windowToken = WindowToken(rawValue: "\(profile.id):1")
            let fp = WindowFingerprint(
                hostBundleID: bundleID,
                hostPID: 99,
                windowToken: windowToken,
                workspaceToken: nil,
                capturedAt: now)
            let target = NavigationTarget(
                fingerprint: fp,
                hostProfileID: profile.id,
                family: .terminalEmulator,
                tty: "/dev/ttys009",
                sessionIsLive: true)
            var ax = StubChannel(id: .accessibility, precision: .window, permission: .accessibility)
            ax.result = .success(NavigationEvidence(commandAccepted: true, appActivated: true))
            let c = NavigationController(
                hooks: NavigationController.Hooks(
                    isTrusted: { true },
                    resolution: { _ in .unique(candidate: fp, score: 90, reasons: []) },
                    channels: { [ax] },
                    channelTarget: { _, _ in target },
                    bindTarget: { _ in true },
                    observeFrontmost: { (bundleID, windowToken) },
                    markSeen: { recorder.seen.append($0) },
                    feedback: { recorder.feedback.append($0) },
                    offerAcknowledge: { _ in },
                    canAcknowledge: { _ in true },
                    recordOutcome: { recorder.outcomes.append($0) },
                    now: { self.now }))

            await c.navigate(storageKey: "claude-code#\(profile.id)")

            XCTAssertTrue(recorder.seen.isEmpty, "\(profile.id) must not mark seen without tab check")
            let shown = recorder.feedback.last ?? nil
            XCTAssertEqual(
                shown?.message,
                "Sprung nicht bestätigt – App ist im Vordergrund",
                profile.id)
            XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable, profile.id)
        }
    }
}
