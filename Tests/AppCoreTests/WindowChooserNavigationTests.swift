import XCTest
import DomainCore
import AdapterCore
@testable import AppCore

/// The manual window chooser for an ambiguous match, the remembered pick, and
/// the acknowledge button that only appears where it can do something.
@MainActor
final class WindowChooserNavigationTests: XCTestCase {

    let now = Date(timeIntervalSince1970: 700_000)
    let left = WindowToken(rawValue: "win:left")
    let right = WindowToken(rawValue: "win:right")

    final class Recorder: @unchecked Sendable {
        var seen: [String] = []
        var feedback: [NavigationFeedback?] = []
        var started: [(NavigationChannelID, WindowToken)] = []
        var refreshes = 0
    }

    func fingerprint(_ token: WindowToken, capturedAt: Date? = nil) -> WindowFingerprint {
        WindowFingerprint(
            hostBundleID: KnownHosts.vsCodeBundleID, hostPID: 500,
            windowToken: token, workspaceToken: nil,
            capturedAt: capturedAt ?? now)
    }

    func ambiguous(_ tokens: [WindowToken], capturedAt: Date? = nil) -> WindowResolution {
        .ambiguous(
            candidates: tokens.map {
                RankedCandidate(
                    fingerprint: fingerprint($0, capturedAt: capturedAt),
                    score: 70, reasons: [.ancestorMatch, .projectNameMatch])
            })
    }

    final class Box: @unchecked Sendable {
        var resolution: WindowResolution?
        var labels: [WindowToken: WindowLabel] = [:]
        var canAcknowledge = true
        var verifies = true
        var trusted = true
        /// When set, the first channel start waits until it is cleared.
        var holdFirstStart = false
        var starts = 0
        /// Replaces `resolution` when the controller asks for a fresh scan.
        var afterRefresh: WindowResolution?
        var targets: [NavigationTarget] = []
    }

    func controller(_ box: Box, recorder: Recorder) -> NavigationController {
        NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { box.trusted },
                resolution: { _ in box.resolution },
                channels: {
                    if box.holdFirstStart || box.starts > 0 {
                        return [HoldingChannel(box: box, recorder: recorder)]
                    }
                    return [NavigationChannelID.accessibility, .editorCLI].map { id in
                        var stub = StubChannel(id: id)
                        stub.result = .success(
                            NavigationEvidence(
                                commandAccepted: true, appActivated: true,
                                windowVerified: box.verifies))
                        stub.onPerform = { id, fingerprint in
                            recorder.started.append((id, fingerprint.windowToken))
                        }
                        return stub as any NavigationChannel
                    }
                },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint, hostProfileID: "vscode",
                        family: .vsCodeFamily, workspaceRoot: "/repo/AISM",
                        sessionIsLive: true)
                },
                bindTarget: { _ in true },
                observeFrontmost: { (KnownHosts.vsCodeBundleID, WindowToken(rawValue: "other")) },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                canAcknowledge: { _ in box.canAcknowledge },
                windowLabel: { box.labels[$0] },
                refreshResolutions: {
                    recorder.refreshes += 1
                    if let next = box.afterRefresh {
                        box.resolution = next
                        box.afterRefresh = nil
                    }
                },
                now: { self.now }))
    }

    // MARK: Ambiguity offers the chooser and raises nothing

    func testAmbiguousRefusalOffersTheChooserAndStartsNoChannel() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        await c.navigate(storageKey: "s1")

        XCTAssertTrue(recorder.started.isEmpty, "ambiguity must never raise a window")
        XCTAssertTrue(recorder.seen.isEmpty)
        let shown = recorder.feedback.compactMap { $0 }.last
        XCTAssertEqual(shown?.primary, .selectWindowManually(storageKey: "s1"))
        XCTAssertEqual(shown?.secondary, .acknowledge(storageKey: "s1"))
    }

    func testChooserListsFolderLabelsAndNumbersSharedNamesFrontToBack() {
        let box = Box()
        let third = WindowToken(rawValue: "win:third")
        box.resolution = ambiguous([left, right, third])
        // `right` is in front of `left` in the window-server order.
        box.labels = [
            left: WindowLabel(name: "AISM", order: 2),
            right: WindowLabel(name: "AISM", order: 0),
            third: WindowLabel(name: nil, order: 1),
        ]
        let c = controller(box, recorder: Recorder())

        let options = c.chooserOptions(storageKey: "s1")

        XCTAssertEqual(options.map(\.token), [left, right, third])
        XCTAssertEqual(
            options.map(\.title),
            [
                "AISM (2) · VS Code",
                "AISM (1) · VS Code",
                "Fenster · VS Code",
            ])
    }

    func testChooserIsEmptyWhenTheMatchIsNotAmbiguous() {
        let box = Box()
        box.resolution = .unique(candidate: fingerprint(left), score: 90, reasons: [])
        XCTAssertTrue(
            controller(box, recorder: Recorder())
                .chooserOptions(storageKey: "s1").isEmpty)
        box.resolution = .unbound
        XCTAssertTrue(
            controller(box, recorder: Recorder())
                .chooserOptions(storageKey: "s1").isEmpty)
    }

    // MARK: The pick

    func testPickedWindowIsRaisedOnlyThroughAccessibilityWithThatToken() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        await c.navigate(storageKey: "s1", pickedWindow: right)

        XCTAssertEqual(recorder.refreshes, 1, "a pick acts on a fresh scan")
        XCTAssertEqual(
            recorder.started.map(\.0), [.accessibility],
            "the editor CLI addresses folders, not the picked window")
        XCTAssertEqual(recorder.started.map(\.1), [right])
        XCTAssertEqual(recorder.seen, ["s1"])
        XCTAssertEqual(c.rememberedPick(for: "s1"), right)
    }

    func testVanishedPickIsRefusedWithoutRaisingAnything() async {
        let box = Box()
        box.resolution = ambiguous([left])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        await c.navigate(storageKey: "s1", pickedWindow: right)

        XCTAssertTrue(recorder.started.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(
            recorder.feedback.compactMap { $0 }.last?.message,
            "Gewähltes Fenster nicht mehr vorhanden")
        XCTAssertNil(c.rememberedPick(for: "s1"))
    }

    func testStalePickIsRefused() async {
        let box = Box()
        box.resolution = ambiguous([left, right], capturedAt: now.addingTimeInterval(-30))
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        await c.navigate(storageKey: "s1", pickedWindow: right)

        XCTAssertTrue(recorder.started.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
    }

    func testUnverifiedPickIsNotRemembered() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        box.verifies = false
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        await c.navigate(storageKey: "s1", pickedWindow: right)

        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertNil(
            c.rememberedPick(for: "s1"),
            "only a verified jump may be remembered")
    }

    // MARK: The remembered pick

    func testRememberedPickIsUsedForTheNextClickOnTheSameSession() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)
        await c.navigate(storageKey: "s1", pickedWindow: right)
        recorder.started.removeAll()
        recorder.seen.removeAll()

        await c.navigate(storageKey: "s1")

        XCTAssertEqual(recorder.started.map(\.0), [.accessibility])
        XCTAssertEqual(recorder.started.map(\.1), [right])
        XCTAssertEqual(recorder.seen, ["s1"])
    }

    func testRememberedPickDoesNotApplyToAnotherSession() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)
        await c.navigate(storageKey: "s1", pickedWindow: right)
        recorder.started.removeAll()

        await c.navigate(storageKey: "s2")

        XCTAssertTrue(recorder.started.isEmpty)
    }

    func testRememberedPickIsDroppedWhenTheWindowDisappears() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)
        await c.navigate(storageKey: "s1", pickedWindow: right)
        recorder.started.removeAll()
        box.resolution = ambiguous([left, WindowToken(rawValue: "win:new")])

        await c.navigate(storageKey: "s1")

        XCTAssertTrue(recorder.started.isEmpty, "a vanished pick never falls through to a guess")
        XCTAssertNil(c.rememberedPick(for: "s1"))
        XCTAssertEqual(
            recorder.feedback.compactMap { $0 }.last?.primary,
            .selectWindowManually(storageKey: "s1"))
    }

    func testRememberedPickIsDroppedWhenAUniqueMatchNamesAnotherWindow() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)
        await c.navigate(storageKey: "s1", pickedWindow: right)
        recorder.started.removeAll()
        box.resolution = .unique(candidate: fingerprint(left), score: 100, reasons: [.sessionIDMatch])

        await c.navigate(storageKey: "s1")

        XCTAssertEqual(recorder.started.first?.1, left, "stronger evidence wins")
        XCTAssertNil(c.rememberedPick(for: "s1"))
    }

    /// Any non-ambiguous verdict in between ends the remembered pick: when
    /// ambiguity returns, an ordinary click must not activate the old pick.
    func testAnyNonAmbiguousVerdictInBetweenRequiresANewPick() async {
        let interludes: [(String, WindowResolution)] = [
            ("unbound", .unbound),
            ("unavailable", .unavailable(reason: .timedOut)),
            ("stale", .stale(lastKnown: fingerprint(right))),
            ("unique same window", .unique(candidate: fingerprint(right), score: 90, reasons: [])),
            ("unique other window", .unique(candidate: fingerprint(left), score: 90, reasons: [])),
        ]
        for (name, interlude) in interludes {
            let box = Box()
            box.resolution = ambiguous([left, right])
            let recorder = Recorder()
            let c = controller(box, recorder: recorder)
            await c.navigate(storageKey: "s1", pickedWindow: right)
            XCTAssertEqual(c.rememberedPick(for: "s1"), right, name)

            box.resolution = interlude
            await c.navigate(storageKey: "s1")
            XCTAssertNil(c.rememberedPick(for: "s1"), "\(name): the pick must end")

            box.resolution = ambiguous([left, right])
            recorder.started.removeAll()
            await c.navigate(storageKey: "s1")
            XCTAssertTrue(
                recorder.started.isEmpty,
                "\(name): returning ambiguity needs a new chooser pick")
            XCTAssertEqual(
                recorder.feedback.compactMap { $0 }.last?.primary,
                .selectWindowManually(storageKey: "s1"), name)
        }
    }

    /// The channel must be told that a pick is addressed by window identity
    /// only, so the Window-menu path cannot fall back to the folder name.
    func testPickedTargetRequiresExactWindowIdentity() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let channel = TargetRecordingChannel(box: box)
        let c = NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { true },
                resolution: { _ in box.resolution },
                channels: { [channel] },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint, hostProfileID: "vscode",
                        family: .vsCodeFamily, sessionIsLive: true)
                },
                observeFrontmost: { (KnownHosts.vsCodeBundleID, nil) },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                now: { self.now }))

        await c.navigate(storageKey: "s1", pickedWindow: left)

        XCTAssertEqual(box.targets.map(\.fingerprint.windowToken), [left])
        XCTAssertEqual(box.targets.map(\.requiresExactWindowIdentity), [true])
    }

    /// A new pick replaces the old one immediately. If the new window is gone,
    /// the older pick must not survive to be reused by an ordinary click.
    func testFailedReplacementPickLeavesNoRememberedPick() async {
        for failure in ["vanished", "unverified"] {
            let box = Box()
            box.resolution = ambiguous([left, right])
            let recorder = Recorder()
            let c = controller(box, recorder: recorder)
            await c.navigate(storageKey: "s1", pickedWindow: right)
            XCTAssertEqual(c.rememberedPick(for: "s1"), right, failure)

            if failure == "vanished" {
                box.afterRefresh = ambiguous([right, WindowToken(rawValue: "win:new")])
            } else {
                box.verifies = false
            }
            await c.navigate(storageKey: "s1", pickedWindow: left)
            XCTAssertNil(c.rememberedPick(for: "s1"), "\(failure): no pick may remain")

            box.verifies = true
            box.resolution = ambiguous([left, right])
            recorder.started.removeAll()
            await c.navigate(storageKey: "s1")
            XCTAssertTrue(
                recorder.started.isEmpty,
                "\(failure): the older pick must not be reused")
            XCTAssertEqual(
                recorder.feedback.compactMap { $0 }.last?.primary,
                .selectWindowManually(storageKey: "s1"), failure)
        }
    }

    /// The verdict the click found counts, not only the refreshed one: an
    /// unbound match that a refresh turns back into ambiguity must not revive
    /// the remembered pick.
    func testRefreshCannotHideAnInvalidatingVerdict() async {
        let initials: [(String, WindowResolution?)] = [
            ("unbound", .unbound),
            ("stale", .stale(lastKnown: fingerprint(right))),
            ("noResolution", nil),
        ]
        for (name, initial) in initials {
            let box = Box()
            box.resolution = ambiguous([left, right])
            let recorder = Recorder()
            let c = controller(box, recorder: recorder)
            await c.navigate(storageKey: "s1", pickedWindow: right)
            XCTAssertEqual(c.rememberedPick(for: "s1"), right, name)

            box.resolution = initial
            box.afterRefresh = ambiguous([left, right])
            recorder.started.removeAll()
            await c.navigate(storageKey: "s1")

            XCTAssertTrue(recorder.started.isEmpty, "\(name): no channel may start")
            XCTAssertNil(c.rememberedPick(for: "s1"), name)
            XCTAssertEqual(
                recorder.feedback.compactMap { $0 }.last?.primary,
                .selectWindowManually(storageKey: "s1"), name)
        }
    }

    // MARK: No Accessibility, no chooser

    /// Permission-free candidates can be ambiguous, but only Accessibility can
    /// raise a pick. The user is offered the permission, never a chooser whose
    /// pick ends in "no way to jump" and an endless retry.
    func testUntrustedAmbiguityOffersThePermissionInsteadOfTheChooser() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        box.trusted = false
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        XCTAssertTrue(c.chooserOptions(storageKey: "s1").isEmpty)
        await c.navigate(storageKey: "s1")
        XCTAssertEqual(
            recorder.feedback.compactMap { $0 }.last?.primary,
            .requestAccessibility(storageKey: "s1"))

        await c.navigate(storageKey: "s1", pickedWindow: right)
        let shown = recorder.feedback.compactMap { $0 }.last
        XCTAssertEqual(shown?.primary, .requestAccessibility(storageKey: "s1"))
        XCTAssertEqual(shown?.cause, .accessibilityDenied)
        XCTAssertTrue(recorder.started.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
    }

    // MARK: Overlapping attempts

    /// A superseded attempt that reused the remembered pick must not clear the
    /// pick the newer, verified attempt just stored.
    func testSupersededAttemptLeavesTheNewerPickAlone() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)
        await c.navigate(storageKey: "s1", pickedWindow: right)
        XCTAssertEqual(c.rememberedPick(for: "s1"), right)

        box.holdFirstStart = true
        let first = Task { await c.navigate(storageKey: "s1") }
        for _ in 0..<400 where box.starts == 0 {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertEqual(box.starts, 1, "the reused pick is in flight")

        await c.navigate(storageKey: "s1", pickedWindow: right)
        XCTAssertEqual(c.rememberedPick(for: "s1"), right)

        box.holdFirstStart = false
        await first.value
        XCTAssertEqual(
            c.rememberedPick(for: "s1"), right,
            "the superseded attempt must not touch the newer pick")
    }

    // MARK: Acknowledge only where it changes something

    func testNoAcknowledgeForASessionThatCannotBeAcknowledged() async {
        let box = Box()
        box.resolution = ambiguous([left, right])
        box.canAcknowledge = false
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        await c.navigate(storageKey: "s1")

        let shown = recorder.feedback.compactMap { $0 }.last
        XCTAssertEqual(shown?.primary, .selectWindowManually(storageKey: "s1"))
        XCTAssertEqual(shown?.secondary, .retry(storageKey: "s1"))
    }

    func testNoAcknowledgeAfterAFailedJumpOfAWorkingSession() async {
        let box = Box()
        box.resolution = .unique(candidate: fingerprint(left), score: 90, reasons: [])
        box.verifies = false
        box.canAcknowledge = false
        let recorder = Recorder()
        let c = controller(box, recorder: recorder)

        await c.navigate(storageKey: "s1")

        let shown = recorder.feedback.compactMap { $0 }.last
        XCTAssertNotNil(shown)
        XCTAssertNotEqual(shown?.primary, .acknowledge(storageKey: "s1"))
        XCTAssertNotEqual(shown?.secondary, .acknowledge(storageKey: "s1"))
    }

    func testAcknowledgeFilterKeepsRetryOnlyOnce() {
        let feedback = NavigationFeedback(
            message: "x", cause: .raiseFailed,
            primary: .retry(storageKey: "k"),
            secondary: .acknowledge(storageKey: "k"))
        let adjusted = NavigationController.withoutUnavailableAcknowledge(
            feedback, canAcknowledge: false, storageKey: "k")
        XCTAssertEqual(adjusted.primary, .retry(storageKey: "k"))
        XCTAssertNil(adjusted.secondary)
        XCTAssertEqual(
            NavigationController.withoutUnavailableAcknowledge(
                feedback, canAcknowledge: true, storageKey: "k"),
            feedback)
    }
}

/// Records the target every start received; verifies when told to.
private struct TargetRecordingChannel: NavigationChannel {
    let box: WindowChooserNavigationTests.Box
    let id = NavigationChannelID.accessibility
    let precision = NavigationPrecision.window
    let permission = NavigationPermission.none
    let addressesWindowExactly = false

    func canHandle(_ target: NavigationTarget) -> Bool { true }

    func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        await MainActor.run { box.targets.append(target) }
        return .success(
            NavigationActuation(
                completed: NavigationEvidence(
                    commandAccepted: true, appActivated: true, windowVerified: true)))
    }
}

/// Accessibility channel whose first start blocks while `holdFirstStart` is
/// set; later starts verify at once.
private struct HoldingChannel: NavigationChannel {
    let box: WindowChooserNavigationTests.Box
    let recorder: WindowChooserNavigationTests.Recorder
    let id = NavigationChannelID.accessibility
    let precision = NavigationPrecision.window
    let permission = NavigationPermission.none
    let addressesWindowExactly = false

    func canHandle(_ target: NavigationTarget) -> Bool { true }

    func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        let isFirst = await MainActor.run { () -> Bool in
            box.starts += 1
            recorder.started.append((id, target.fingerprint.windowToken))
            return box.starts == 1
        }
        if isFirst {
            while await MainActor.run(body: { box.holdFirstStart }) {
                try? await Task.sleep(nanoseconds: 1_000_000)
            }
        }
        return .success(
            NavigationActuation(
                completed: NavigationEvidence(
                    commandAccepted: true, appActivated: true, windowVerified: true)))
    }
}
