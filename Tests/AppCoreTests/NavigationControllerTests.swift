import XCTest
import DomainCore
import AdapterCore
import Persistence
@testable import AppCore
#if canImport(Darwin)
import Darwin
#endif

/// A channel the tests fully control: it records what it was asked to do and
/// returns exactly what the test wants.
struct StubChannel: NavigationChannel {
    var id: NavigationChannelID
    var precision: NavigationPrecision = .window
    var permission: NavigationPermission = .none
    var handles = true
    var addressesWindowExactly = false
    var result: Result<NavigationEvidence, NavigationChannelFailure> =
        .success(NavigationEvidence(commandAccepted: true))
    /// What the actuation's completion reports after a successful `start`.
    /// Nil completes with the start evidence; a failure models a raise that
    /// was accepted and then failed (trust lost, ambiguous title).
    var completion: Result<NavigationEvidence, NavigationChannelFailure>?
    /// Optional delay so cancel-on-newer-click tests can race without a wall clock guess.
    var startDelayNanos: UInt64 = 0
    var onPerform: (@Sendable (NavigationChannelID, WindowFingerprint) -> Void)?

    func canHandle(_ target: NavigationTarget) -> Bool { handles }

    func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        onPerform?(id, target.fingerprint)
        if startDelayNanos > 0 {
            try? await Task.sleep(nanoseconds: startDelayNanos)
        }
        switch result {
        case .success(let evidence):
            guard let completion else {
                return .success(NavigationActuation(completed: evidence))
            }
            return .success(
                NavigationActuation(
                    initialEvidence: evidence, completion: Task { completion }))
        case .failure(let failure):
            return .failure(failure)
        }
    }
}

/// A channel whose `start` holds its own thread until the test lets go.
///
/// It blocks the way the synchronous host APIs real channels wrap do. The
/// earlier version slept a fixed 200 ms and the test asserted that navigation
/// was still unfinished after eight 5 ms hops. That put a clock on both sides of
/// the assertion: the hops are wall-clock sleeps, so on a loaded runner they
/// overran the 200 ms and the assertion flipped. It failed exactly that way in
/// CI run 30707883718 while passing locally.
///
/// The handshake takes the clock out of the assertion. `start` cannot return
/// before `releaseStart()`, so "still in flight" is a fact, not a race.
final class BlockingStartChannel: NavigationChannel, @unchecked Sendable {
    let id = NavigationChannelID.editorCLI
    let precision = NavigationPrecision.window
    let permission = NavigationPermission.none
    let addressesWindowExactly = false

    private let entered = DispatchSemaphore(value: 0)
    private let release = DispatchSemaphore(value: 0)

    func canHandle(_ target: NavigationTarget) -> Bool { true }

    func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        entered.signal()
        blockUntilReleased()
        return .success(
            NavigationActuation(
                completed: NavigationEvidence(
                    commandAccepted: true, appActivated: true)))
    }

    /// Awaits the moment `start` begins WITHOUT blocking the caller's actor:
    /// polling and yielding is the whole point, since a caller that could not
    /// run here is precisely the failure this proves absent. The bound only
    /// stops a never-called channel from hanging the suite; it is not part of
    /// any assertion.
    func waitUntilStarted() async -> Bool {
        for _ in 0..<400 {
            if hasStarted() { return true }
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        return false
    }

    func releaseStart() { release.signal() }

    /// Deliberately synchronous: holding the thread is the behaviour under
    /// test, and a semaphore wait inside an `async` body is a compiler warning
    /// precisely because it is normally a mistake.
    private func blockUntilReleased() { release.wait() }

    private func hasStarted() -> Bool { entered.wait(timeout: .now()) == .success }
}

/// A Terminal channel whose actuation finishes only when it is cancelled.
///
/// It models the real one: `AppleScriptProcessExecutor` keeps running until it
/// is terminated, and only then does `completion()` resolve. The controller
/// used to await that completion BEFORE cancelling, so an obsolete script kept
/// running and pulled the user to a tab they had already clicked away from.
/// Resolving only on cancellation turns "was it cancelled promptly" into a
/// fact the test can await instead of a wall-clock guess.
final class SupersedableTerminalChannel: NavigationChannel, @unchecked Sendable {
    let id = NavigationChannelID.appleScriptTerminal
    let precision = NavigationPrecision.tab
    let permission = NavigationPermission.automation(bundleID: "com.apple.Terminal")
    let addressesWindowExactly = true

    /// What the actuation reports once it may finish. A verified jump by
    /// default, so a test proves that a superseded attempt marks nothing seen
    /// even when its own evidence would have been good enough.
    private let evidence: NavigationEvidence
    private let state = State()

    final class State: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Void, Never>?
        private var released = false
        private var startCount = 0
        private var cancelCount = 0

        var starts: Int { lock.lock(); defer { lock.unlock() }; return startCount }
        var cancellations: Int { lock.lock(); defer { lock.unlock() }; return cancelCount }

        func noteStart() { lock.lock(); startCount += 1; lock.unlock() }

        func cancel() {
            lock.lock()
            cancelCount += 1
            lock.unlock()
            release()
        }

        func release() {
            lock.lock()
            guard !released else { return lock.unlock() }
            released = true
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume()
        }

        func waitUntilReleased() async {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                lock.lock()
                if released {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    init(
        evidence: NavigationEvidence = NavigationEvidence(
            exactlyAddressed: true, commandAccepted: true,
            appActivated: true, windowVerified: true)
    ) {
        self.evidence = evidence
    }

    var cancellations: Int { state.cancellations }

    /// Awaits the moment `start` was entered without blocking the main actor,
    /// the same shape `BlockingStartChannel.waitUntilStarted` uses. The bound
    /// only stops a never-started channel from hanging the suite.
    func waitUntilStarted() async -> Bool {
        for _ in 0..<400 {
            if state.starts > 0 { return true }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        return false
    }

    /// Lets an uncontested actuation finish normally.
    func finish() { state.release() }

    func canHandle(_ target: NavigationTarget) -> Bool { true }

    func start(
        _ target: NavigationTarget
    ) async -> Result<NavigationActuation, NavigationChannelFailure> {
        state.noteStart()
        let state = self.state
        let evidence = self.evidence
        let task: Task<Result<NavigationEvidence, NavigationChannelFailure>, Never> =
            Task.detached {
                await state.waitUntilReleased()
                return .success(evidence)
            }
        return .success(
            NavigationActuation(
                completion: task, cancellation: { state.cancel() }))
    }
}

@MainActor
final class NavigationControllerTests: XCTestCase {

    let now = Date(timeIntervalSince1970: 600_000)
    let targetToken = WindowToken(rawValue: "test:7")

    func fingerprint() -> WindowFingerprint {
        WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID, windowToken: targetToken,
            workspaceToken: nil, capturedAt: now)
    }

    final class Recorder: @unchecked Sendable {
        var activated: [WindowFingerprint] = []
        var raised: [WindowFingerprint] = []
        var seen: [String] = []
        var feedback: [NavigationFeedback?] = []
        var trustRequests = 0
        var screenRecordingRequests = 0
        var refreshes = 0
        var outcomes: [NavigationOutcomeRecord] = []
        var attemptedChannels: [NavigationChannelID] = []
        var returnsOffered: [NavigationOrigin] = []
    }

    func controller(
        trusted: Bool = true,
        resolution: WindowResolution?,
        resolutionAfterRefresh: WindowResolution? = nil,
        activateSucceeds: Bool = true,
        raiseResult: Result<Void, AXFailure> = .success(()),
        channels: [any NavigationChannel]? = nil,
        recoveryTarget: NavigationTarget? = nil,
        // Default is same host, wrong window token so channels still run and
        // can verify only after a successful raise. Matching tokens are for
        // the already-here pulse tests.
        observed: (String?, WindowToken?) =
            ("com.todesktop.230313mzl4w4u92", WindowToken(rawValue: "other:0")),
        origin: NavigationOrigin? = NavigationOrigin(
            bundleID: "com.apple.Safari", label: "Safari"),
        recorder: Recorder
    ) -> NavigationController {
        NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { trusted },
                resolution: { _ in
                    recorder.refreshes > 0 ? (resolutionAfterRefresh ?? resolution) : resolution
                },
                channels: {
                    if let channels { return channels }
                    // Default: one channel that mirrors the old activate+raise pair,
                    // so every existing expectation keeps its meaning.
                    var stub = StubChannel(id: .accessibility)
                    stub.result = {
                        if !activateSucceeds { return .failure(.appGone) }
                        if case .failure(let error) = raiseResult {
                            if case .apiError(let code) = error {
                                return .failure(.apiError(code))
                            }
                            return .failure(.commandFailed("raise"))
                        }
                        // windowVerified lets tests complete a jump without the
                        // frontmost token already matching (already-here path).
                        return .success(
                            NavigationEvidence(
                                commandAccepted: true,
                                appActivated: true,
                                windowVerified: true))
                    }()
                    stub.onPerform = { id, fingerprint in
                        recorder.attemptedChannels.append(id)
                        recorder.activated.append(fingerprint)
                        if activateSucceeds { recorder.raised.append(fingerprint) }
                    }
                    return [stub]
                },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint,
                        hostProfileID: "cursor",
                        family: .vsCodeFamily,
                        workspaceRoot: "/repo/alpha",
                        sessionIsLive: true)
                },
                recoveryTarget: { _, _ in recoveryTarget },
                observeFrontmost: { observed },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                requestTrust: { _ in recorder.trustRequests += 1 },
                refreshResolutions: { recorder.refreshes += 1 },
                recordOutcome: { recorder.outcomes.append($0) },
                captureOrigin: { origin },
                offerReturn: { recorder.returnsOffered.append($0) },
                now: { self.now }))
    }

    // MARK: The way back

    /// A jump takes the screen away from wherever the user was. Offering the
    /// way back is what makes ONE click safe, without taxing every correct
    /// jump with a second click.
    func testAVerifiedJumpOffersTheWayBack() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            recorder: recorder)

        await c.navigate(storageKey: "s1")

        XCTAssertEqual(recorder.seen, ["s1"])
        XCTAssertEqual(recorder.returnsOffered.map(\.label), ["Safari"])
    }

    /// Undoing something that did not happen would be a lie, and pressing it
    /// would move the user for no reason.
    func testAFailedJumpOffersNoWayBack() async {
        let recorder = Recorder()
        // Wrong host front + no windowVerified → verify fails; no way-back.
        var stub = StubChannel(id: .accessibility)
        stub.result = .success(
            NavigationEvidence(
                commandAccepted: true, appActivated: true))
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub],
            observed: ("com.apple.Terminal", nil),
            recorder: recorder)

        await c.navigate(storageKey: "s1")

        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertTrue(recorder.returnsOffered.isEmpty)
    }

    func testARefusalOffersNoWayBack() async {
        let recorder = Recorder()
        let c = controller(resolution: nil, recorder: recorder)

        await c.navigate(storageKey: "s1")

        XCTAssertTrue(recorder.returnsOffered.isEmpty)
    }

    /// Going "back" to the app just jumped into is not a way back.
    func testNoWayBackWhenTheUserWasAlreadyInTheTargetApp() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            origin: NavigationOrigin(bundleID: KnownHosts.cursorBundleID, label: "Cursor"),
            recorder: recorder)

        await c.navigate(storageKey: "s1")

        XCTAssertEqual(recorder.seen, ["s1"], "the jump itself still counts")
        XCTAssertTrue(recorder.returnsOffered.isEmpty)
    }

    func testWithoutAKnownOriginNothingIsOffered() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            origin: nil, recorder: recorder)

        await c.navigate(storageKey: "s1")

        XCTAssertEqual(recorder.seen, ["s1"])
        XCTAssertTrue(recorder.returnsOffered.isEmpty)
    }

    func testVerifiedNavigationMarksExactlyOneSeen() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.activated, [fingerprint()])
        XCTAssertEqual(recorder.raised.count, 1)
        XCTAssertEqual(recorder.seen, ["claude-code#s1"])
        XCTAssertEqual(
            recorder.outcomes.last?.verificationMillis, 0,
            "a real token match must not wait for a retry timer")
    }

    func testAcceptedExactWorkspaceAddressDoesNotVerifyOnlyTheFrontmostHost() async {
        let recorder = Recorder()
        var cli = StubChannel(id: .editorCLI)
        cli.addressesWindowExactly = true
        cli.result = .success(
            NavigationEvidence(
                exactlyAddressed: true, commandAccepted: true))
        let c = controller(
            resolution: .unique(
                candidate: fingerprint(), score: 90,
                reasons: [.projectNameMatch, .ancestorMatch]),
            channels: [cli],
            observed: (KnownHosts.cursorBundleID, nil),
            recorder: recorder)

        await c.navigate(storageKey: "claude-code#s1")

        XCTAssertTrue(recorder.seen.isEmpty)
        // The host is in front but its focused window cannot be read.
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable)
    }

    func testLatestClickWinsAndCancelledAttemptPublishesNothing() async {
        let recorder = Recorder()
        let first = WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID,
            windowToken: WindowToken(rawValue: "first"),
            workspaceToken: nil,
            capturedAt: now)
        let second = WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID,
            windowToken: WindowToken(rawValue: "second"),
            workspaceToken: nil,
            capturedAt: now)
        var channel = StubChannel(id: .editorCLI)
        channel.startDelayNanos = 80_000_000
        channel.result = .success(
            NavigationEvidence(
                commandAccepted: true, windowVerified: true))
        let controller = NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { false },
                resolution: { key in
                    .unique(
                        candidate: key == "first" ? first : second,
                        score: 90,
                        reasons: [.windowLocatorMatch])
                },
                channels: { [channel] },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint,
                        hostProfileID: "cursor",
                        family: .vsCodeFamily,
                        workspaceRoot: "/repo/alpha",
                        exactExistingWindow: true,
                        sessionIsLive: true)
                },
                // Never equal to first/second tokens → no already-here short-circuit.
                observeFrontmost: {
                    (KnownHosts.cursorBundleID, WindowToken(rawValue: "other:0"))
                },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                recordOutcome: { recorder.outcomes.append($0) },
                captureOrigin: {
                    NavigationOrigin(
                        bundleID: "com.apple.Safari",
                        processIdentifier: 42,
                        label: "Safari")
                },
                offerReturn: { recorder.returnsOffered.append($0) },
                now: { self.now }))

        let old = Task { await controller.navigate(storageKey: "first") }
        try? await Task.sleep(nanoseconds: 15_000_000)
        await controller.navigate(storageKey: "second")
        await old.value

        XCTAssertEqual(recorder.seen, ["second"])
        XCTAssertEqual(recorder.outcomes.count, 1)
        XCTAssertEqual(recorder.returnsOffered.map(\.processIdentifier), [42])
        XCTAssertFalse(
            recorder.feedback.compactMap { $0 }
                .contains { $0.message.contains("Falsches") })
    }

    func testSlowChannelStartDoesNotBlockMainActor() async {
        let recorder = Recorder()
        let channel = BlockingStartChannel()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [channel],
            recorder: recorder)
        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var finished = false
            func mark() { lock.lock(); finished = true; lock.unlock() }
            var isFinished: Bool {
                lock.lock(); defer { lock.unlock() }; return finished
            }
        }
        let flag = Flag()
        let navigation = Task {
            await c.navigate(storageKey: "claude-code#s1")
            flag.mark()
        }

        // Reaching this line at all is the proof: the channel is inside `start`
        // holding a thread, and this MainActor-isolated body still runs.
        let started = await channel.waitUntilStarted()
        XCTAssertTrue(started, "the channel never started, so nothing was proven")
        for _ in 0..<3 { await Task.yield() }
        XCTAssertFalse(
            flag.isFinished,
            "navigation cannot finish while the channel still holds start")

        channel.releaseStart()
        await navigation.value
        XCTAssertTrue(flag.isFinished)
    }

    func testAmbiguousRefusesWithoutSeenOrRaise() async {
        let recorder = Recorder()
        let ranked = RankedCandidate(fingerprint: fingerprint(), score: 30, reasons: [])
        let c = controller(resolution: .ambiguous(candidates: [ranked]), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.raised.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.message,
            "Mehrere Fenster passen – Projektzuordnung nicht eindeutig")
    }

    func testWrongWindowAfterRaiseFailsWithoutSeen() async {
        let recorder = Recorder()
        var stub = StubChannel(id: .accessibility)
        // No windowVerified: success must come from frontmost token equality.
        stub.result = .success(
            NavigationEvidence(
                commandAccepted: true, appActivated: true))
        stub.onPerform = { _, fingerprint in
            recorder.raised.append(fingerprint)
        }
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub],
            observed: (KnownHosts.cursorBundleID, WindowToken(rawValue: "test:9")),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.seen.isEmpty)
        // Names the actual cause. This used to read "Fenster reagiert nicht",
        // which is what a timeout says too, so the user could not tell whether
        // to retry or whether the wrong window had been raised.
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.message,
            "Falsches Fenster im Vordergrund")
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .wrongWindowInFront)
    }

    // MARK: Outcome precision (P3)

    private func unverifiedController(
        observed: (String?, WindowToken?),
        result: Result<NavigationEvidence, NavigationChannelFailure> =
            .success(NavigationEvidence(commandAccepted: true, appActivated: true)),
        recorder: Recorder
    ) -> NavigationController {
        var stub = StubChannel(id: .accessibility)
        stub.result = result
        return controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub], observed: observed, recorder: recorder)
    }

    func testWrongAppInFrontIsItsOwnOutcomeWithoutSeen() async {
        let recorder = Recorder()
        let c = unverifiedController(
            observed: ("com.apple.Terminal", nil), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertTrue(recorder.returnsOffered.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .wrongAppInFront)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.message,
            "Die falsche App kam nach vorn")
    }

    func testChannelTimeoutIsItsOwnOutcomeWithoutSeen() async {
        let recorder = Recorder()
        let c = unverifiedController(
            observed: (KnownHosts.cursorBundleID, WindowToken(rawValue: "other:0")),
            result: .failure(.timedOut), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .verificationTimedOut)
        XCTAssertEqual((recorder.feedback.last ?? nil)?.message, "Fenster reagiert nicht")
    }

    /// The right app is in front but its focused window cannot be read. That
    /// is "cannot tell", never a timeout and never a wrong-window claim.
    func testAnUnobservableFocusedWindowIsUnverifiableNotATimeout() async {
        let recorder = Recorder()
        let c = unverifiedController(
            observed: (KnownHosts.cursorBundleID, nil), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertTrue(recorder.returnsOffered.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.message,
            "Sprung nicht bestätigt – App ist im Vordergrund")
    }

    /// Nothing could be read in front at all. The message must not claim the
    /// app is in front; the persisted class stays `unverifiable`.
    func testAnUnreadableFrontmostAppDoesNotClaimTheAppIsInFront() async {
        let recorder = Recorder()
        let c = unverifiedController(observed: (nil, nil), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertTrue(recorder.returnsOffered.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        let feedback = recorder.feedback.last ?? nil
        XCTAssertEqual(
            feedback?.message,
            "Sprung nicht bestätigt – Vordergrund nicht lesbar")
        XCTAssertNotEqual(
            feedback?.message,
            "Sprung nicht bestätigt – App ist im Vordergrund")
        XCTAssertEqual(feedback?.primary, .retry(storageKey: "claude-code#s1"))
    }

    func testOnlyAnExactTokenMatchMarksSeen() async {
        let recorder = Recorder()
        let c = unverifiedController(
            observed: (KnownHosts.cursorBundleID, targetToken), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.seen, ["claude-code#s1"])
        XCTAssertEqual(recorder.outcomes.last?.outcome, .verified)
    }

    /// Two windows with the same folder label on two hosts: refused, nothing
    /// activated, nothing marked seen.
    func testTwoHostsWithIdenticalFolderLabelsRefuseWithoutActivation() async {
        let recorder = Recorder()
        let other = WindowFingerprint(
            hostBundleID: KnownHosts.vsCodeBundleID, windowToken: WindowToken(rawValue: "vs:1"),
            workspaceToken: nil, capturedAt: now)
        let c = controller(
            resolution: .ambiguous(candidates: [
                RankedCandidate(fingerprint: fingerprint(), score: 60, reasons: []),
                RankedCandidate(fingerprint: other, score: 60, reasons: []),
            ]),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.activated.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .refused)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .ambiguous)
    }

    /// A child-derived row has no window of its own. Picking the root's window
    /// for it is refused when that window is not a candidate for the child key.
    func testAPickedWindowOutsideTheCandidatesNeverAcknowledges() async {
        let recorder = Recorder()
        let c = controller(resolution: .unbound, recorder: recorder)
        await c.navigate(storageKey: "claude-code#child", pickedWindow: targetToken)
        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
    }

    /// The inventory changed between the cached resolution and the click: the
    /// fresh verdict (now ambiguous) wins and nothing is activated.
    func testAnInventoryThatTurnedAmbiguousBeforeActuationRefuses() async {
        let recorder = Recorder()
        let twin = WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID, windowToken: WindowToken(rawValue: "test:8"),
            workspaceToken: nil, capturedAt: now)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            resolutionAfterRefresh: .ambiguous(candidates: [
                RankedCandidate(fingerprint: fingerprint(), score: 60, reasons: []),
                RankedCandidate(fingerprint: twin, score: 60, reasons: []),
            ]),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.refreshes, 1)
        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .ambiguous)
    }

    func testAnInventoryThatLostTheWindowBeforeActuationRefuses() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            resolutionAfterRefresh: .unbound, recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unbound)
    }

    /// Accessibility trust lost between click and raise names the permission.
    func testAccessibilityLostMidAttemptOffersThePermissionRemedy() async {
        let recorder = Recorder()
        let c = unverifiedController(
            observed: (KnownHosts.cursorBundleID, WindowToken(rawValue: "other:0")),
            result: .failure(.permissionDenied), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        let feedback = recorder.feedback.last ?? nil
        XCTAssertEqual(feedback?.message, "Bedienungshilfen nicht erteilt")
        XCTAssertEqual(feedback?.cause, .accessibilityDenied)
        XCTAssertEqual(feedback?.primary, .requestAccessibility(storageKey: "claude-code#s1"))
        XCTAssertTrue(recorder.seen.isEmpty)
    }

    /// `start` succeeded, then the raise found trust gone
    /// (`AXFailure.notTrusted` -> `.permissionDenied` in the completion). The
    /// user gets the same permission remedy as on the start path, not
    /// "Aktivierung abgelehnt" with a retry.
    func testAccessibilityLostDuringTheRaiseOffersThePermissionRemedy() async {
        let recorder = Recorder()
        var stub = StubChannel(id: .accessibility)
        stub.result = .success(NavigationEvidence(commandAccepted: true))
        stub.completion = .failure(.permissionDenied)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub], recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        let feedback = recorder.feedback.last ?? nil
        XCTAssertEqual(feedback?.message, "Bedienungshilfen nicht erteilt")
        XCTAssertEqual(feedback?.cause, .accessibilityDenied)
        XCTAssertEqual(feedback?.primary, .requestAccessibility(storageKey: "claude-code#s1"))
        XCTAssertEqual(
            feedback?.secondary, .openAccessibilitySettings(storageKey: "claude-code#s1"))
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .accessibilityDenied)
        XCTAssertEqual(recorder.outcomes.last?.channel, "accessibility")
    }

    // MARK: Ambiguous window title (P3 rework)

    private func assertAmbiguousWindowFeedback(
        _ recorder: Recorder, storageKey: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        let feedback = recorder.feedback.last ?? nil
        XCTAssertEqual(
            feedback?.message, "Mehrere Fenster passen – gleicher Fenstertitel",
            file: file, line: line)
        XCTAssertEqual(feedback?.cause, .ambiguous, file: file, line: line)
        XCTAssertEqual(
            feedback?.primary, .acknowledge(storageKey: storageKey),
            file: file, line: line)
        XCTAssertNil(feedback?.secondary, file: file, line: line)
        for remedy in [feedback?.primary, feedback?.secondary].compactMap({ $0 }) {
            XCTAssertNotEqual(
                remedy, .retry(storageKey: storageKey),
                "a retry hits the same two titles", file: file, line: line)
            XCTAssertNotEqual(
                remedy, .selectWindowManually(storageKey: storageKey),
                "a pick resolves through the same title", file: file, line: line)
        }
        XCTAssertTrue(recorder.seen.isEmpty, file: file, line: line)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed, file: file, line: line)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .ambiguous, file: file, line: line)
        XCTAssertEqual(recorder.outcomes.last?.apiErrorCode, 0, file: file, line: line)
        XCTAssertEqual(recorder.outcomes.last?.channel, "accessibility", file: file, line: line)
    }

    /// The raise refused because two windows carry the stored title. The user
    /// hears that, and is not offered a retry that refuses again.
    func testAnAmbiguousTitleDuringTheRaiseNamesTheDuplicateWithoutRetry() async {
        let recorder = Recorder()
        var stub = StubChannel(id: .accessibility)
        stub.result = .success(NavigationEvidence(commandAccepted: true))
        stub.completion = .failure(.ambiguousWindow)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub], recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        assertAmbiguousWindowFeedback(recorder, storageKey: "claude-code#s1")
    }

    func testAnAmbiguousTitleReportedFromStartIsTheSameOutcome() async {
        let recorder = Recorder()
        var stub = StubChannel(id: .accessibility)
        stub.result = .failure(.ambiguousWindow)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub], recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        assertAmbiguousWindowFeedback(recorder, storageKey: "claude-code#s1")
    }

    /// A manual pick of one of the twins runs through the same Accessibility
    /// channel and the same title, so it ends the same way: no loop back into
    /// the chooser.
    func testAPickedTwinThatIsStillAmbiguousDoesNotOfferThePickAgain() async {
        let recorder = Recorder()
        let twin = WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID, windowToken: WindowToken(rawValue: "test:8"),
            workspaceToken: nil, capturedAt: now)
        var stub = StubChannel(id: .accessibility)
        stub.result = .success(NavigationEvidence(commandAccepted: true))
        stub.completion = .failure(.ambiguousWindow)
        let c = controller(
            resolution: .ambiguous(candidates: [
                RankedCandidate(fingerprint: fingerprint(), score: 60, reasons: []),
                RankedCandidate(fingerprint: twin, score: 60, reasons: []),
            ]),
            channels: [stub], recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1", pickedWindow: targetToken)
        assertAmbiguousWindowFeedback(recorder, storageKey: "claude-code#s1")
    }

    /// The Accessibility channel no longer knows the window token. Nothing was
    /// refused by the host: the user hears the stale binding and keeps the
    /// retry, which rescans the windows.
    func testAStaleTokenReportsTheStaleBindingWithRetry() async {
        let recorder = Recorder()
        var stub = StubChannel(id: .accessibility)
        stub.result = .failure(.staleBinding)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub], recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        let feedback = recorder.feedback.last ?? nil
        XCTAssertEqual(feedback?.message, "Fensterzuordnung veraltet")
        XCTAssertEqual(feedback?.cause, .staleBinding)
        XCTAssertEqual(feedback?.primary, .retry(storageKey: "claude-code#s1"))
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .staleBinding)
        XCTAssertEqual(recorder.outcomes.last?.channel, "accessibility")
    }

    /// The Window-menu route finds no remembered title inside the channel's
    /// actuation, so the stale binding arrives as the completion failure, not
    /// from `start`. Same outcome as the start path.
    func testAStaleBindingDuringTheRaiseReportsTheStaleBindingWithRetry() async {
        let recorder = Recorder()
        var stub = StubChannel(id: .accessibility)
        stub.result = .success(NavigationEvidence(commandAccepted: true))
        stub.completion = .failure(.staleBinding)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub], recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        let feedback = recorder.feedback.last ?? nil
        XCTAssertEqual(feedback?.message, "Fensterzuordnung veraltet")
        XCTAssertEqual(feedback?.cause, .staleBinding)
        XCTAssertEqual(feedback?.primary, .retry(storageKey: "claude-code#s1"))
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .staleBinding)
        XCTAssertEqual(recorder.outcomes.last?.channel, "accessibility")
    }

    /// The Window-menu walk could not read the whole menu and pressed
    /// nothing. The user hears that the menu was unreadable, gets a retry,
    /// and the outcome is logged under the existing `unverifiable` class.
    func testAnUnreadableWindowMenuReportsItWithRetry() async {
        let recorder = Recorder()
        var stub = StubChannel(id: .accessibility)
        stub.result = .success(NavigationEvidence(commandAccepted: true))
        stub.completion = .failure(.menuUnreadable)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [stub], recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        let feedback = recorder.feedback.last ?? nil
        XCTAssertEqual(feedback?.message, "Fenstermenü nicht vollständig lesbar")
        XCTAssertEqual(feedback?.cause, .unverifiable)
        XCTAssertEqual(feedback?.primary, .retry(storageKey: "claude-code#s1"))
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .failed)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable)
        XCTAssertEqual(recorder.outcomes.last?.channel, "accessibility")
    }

    func testAnUnreadableMenuMapsToTheExistingUnverifiableClass() {
        XCTAssertEqual(
            NavigationController.navigationFailure(for: .menuUnreadable), .menuUnreadable)
        XCTAssertEqual(
            NavigationController.failureClass(for: NavigationChannelFailure.menuUnreadable),
            .unverifiable)
        XCTAssertEqual(
            NavigationController.failureClass(for: NavigationFailure.menuUnreadable),
            .unverifiable)
        XCTAssertEqual(NavigationController.apiErrorCode(for: .menuUnreadable), 0)
    }

    func testAStaleChannelFailureMapsToTheExistingStaleBindingClass() {
        XCTAssertEqual(
            NavigationController.failureClass(for: NavigationChannelFailure.staleBinding),
            .staleBinding)
        XCTAssertEqual(
            NavigationController.failureClass(for: .staleBinding, channel: .accessibility),
            .staleBinding)
        XCTAssertEqual(NavigationController.apiErrorCode(for: .staleBinding), 0)
    }

    /// The re-bind before actuation found the same session in a window with a
    /// new token. The fresh unique verdict navigates to that window, once,
    /// and the verified jump marks the session seen.
    func testARefreshThatReplacesTheTokenNavigatesOnceAndMarksSeen() async {
        let recorder = Recorder()
        let replaced = WindowFingerprint(
            hostBundleID: KnownHosts.cursorBundleID, windowToken: WindowToken(rawValue: "test:9"),
            workspaceToken: nil, capturedAt: now)
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            resolutionAfterRefresh: .unique(candidate: replaced, score: 90, reasons: []),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.refreshes, 1)
        XCTAssertEqual(recorder.raised.map(\.windowToken), [WindowToken(rawValue: "test:9")])
        XCTAssertEqual(recorder.seen, ["claude-code#s1"])
        XCTAssertEqual(recorder.outcomes.last?.outcome, .verified)
    }

    func testAnAmbiguousChannelFailureMapsToTheExistingAmbiguousClass() {
        XCTAssertEqual(
            NavigationController.failureClass(for: NavigationChannelFailure.ambiguousWindow),
            .ambiguous)
        XCTAssertEqual(
            NavigationController.failureClass(for: .ambiguousWindow, channel: .accessibility),
            .ambiguous)
        XCTAssertEqual(NavigationController.apiErrorCode(for: .ambiguousWindow), 0)
    }

    func testAppGoneFailsWithoutSeen() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            activateSucceeds: false, recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.raised.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.message,
            "Die Ziel-App läuft nicht mehr")
    }

    func testMissingResolutionDoesNotInventAnAccessibilityCause() async {
        let recorder = Recorder()
        let c = controller(trusted: false, resolution: nil, recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertTrue(recorder.activated.isEmpty)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.message,
            "Kein passendes Fenster gefunden")
    }
}

/// A session whose window cannot be reached must not be stuck as unseen just
/// because navigation is the only affordance on its row (FUNC-004).
@MainActor
final class NavigationFallbackTests: XCTestCase {

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var offered: [String] = []
        private(set) var seen: [String] = []
        func offer(_ key: String) { lock.lock(); offered.append(key); lock.unlock() }
        func markSeen(_ key: String) { lock.lock(); seen.append(key); lock.unlock() }
    }

    private func controller(
        trusted: Bool = true,
        resolution: WindowResolution? = nil,
        recorder: Recorder
    ) -> NavigationController {
        NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { trusted },
                resolution: { _ in resolution },
                channels: {
                    var stub = StubChannel(id: .accessibility)
                    stub.result = .failure(.appGone)
                    return [stub]
                },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint, hostProfileID: "cursor", family: .vsCodeFamily,
                        sessionIsLive: true)
                },
                observeFrontmost: { (nil, nil) },
                markSeen: { recorder.markSeen($0) },
                feedback: { _ in },
                offerAcknowledge: { recorder.offer($0) },
                now: { Date(timeIntervalSince1970: 7_000_000) }))
    }

    func testUnresolvableSessionOffersAcknowledgementInstead() async {
        let recorder = Recorder()
        await controller(resolution: nil, recorder: recorder).navigate(storageKey: "k")
        XCTAssertEqual(recorder.offered, ["k"])
        XCTAssertTrue(recorder.seen.isEmpty, "a refused navigation never acknowledges by itself")
    }

    func testDeniedAccessibilityAlsoOffersAcknowledgement() async {
        let recorder = Recorder()
        await controller(trusted: false, recorder: recorder).navigate(storageKey: "k")
        XCTAssertEqual(recorder.offered, ["k"])
        XCTAssertTrue(recorder.seen.isEmpty)
    }
}

extension NavigationControllerTests {

    /// Permission-free channels must run before Accessibility is requested.
    func testAClickWithoutPermissionUsesAFreeChannelFirst() async {
        let recorder = Recorder()
        var free = StubChannel(id: .editorCLI)
        free.result = .success(
            NavigationEvidence(
                commandAccepted: true, windowVerified: true))
        free.onPerform = { id, fingerprint in
            recorder.attemptedChannels.append(id)
            recorder.activated.append(fingerprint)
        }
        let c = controller(
            trusted: false,
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [free],
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.trustRequests, 0)
        XCTAssertEqual(recorder.attemptedChannels, [.editorCLI])
        XCTAssertEqual(recorder.seen, ["claude-code#s1"])
    }

    func testRefusedEditorRequestsScreenRecordingAndOffersSettingsOnDenial() async {
        let recorder = Recorder()
        let c = NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { true },
                isScreenRecordingTrusted: { false },
                needsScreenRecording: { $0 == "codex#s1" },
                resolution: { _ in .unbound },
                channels: { [] },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint,
                        hostProfileID: "vscode",
                        family: .vsCodeFamily,
                        sessionIsLive: true)
                },
                observeFrontmost: { (nil, nil) },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                requestScreenRecording: { _ in
                    recorder.screenRecordingRequests += 1
                },
                recordOutcome: { recorder.outcomes.append($0) },
                now: { self.now }))

        await c.navigate(storageKey: "codex#s1")

        XCTAssertEqual(recorder.screenRecordingRequests, 1)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.cause,
            .screenRecordingDenied)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.primary,
            .openScreenRecordingSettings(storageKey: "codex#s1"))
        XCTAssertEqual(
            recorder.outcomes.last?.failureClass,
            .screenRecordingDenied)
    }

    func testGrantedScreenRecordingGetsExactlyOneAutomaticRetry() async {
        let recorder = Recorder()
        var granted = false
        var channel = StubChannel(id: .editorCLI)
        channel.result = .success(
            NavigationEvidence(
                exactlyAddressed: true,
                commandAccepted: true,
                windowVerified: true))
        channel.onPerform = { id, _ in
            recorder.attemptedChannels.append(id)
        }
        let c = NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { true },
                isScreenRecordingTrusted: { granted },
                needsScreenRecording: { _ in true },
                resolution: { _ in
                    granted
                        ? .unique(
                            candidate: self.fingerprint(),
                            score: 90,
                            reasons: [.projectNameMatch, .ancestorMatch])
                        : .unbound
                },
                channels: { [channel] },
                channelTarget: { _, fingerprint in
                    NavigationTarget(
                        fingerprint: fingerprint,
                        hostProfileID: "vscode",
                        family: .vsCodeFamily,
                        workspaceRoot: "/repo/alpha",
                        exactExistingWindow: true,
                        sessionIsLive: true)
                },
                // Wrong token so already-here does not skip the CLI after grant.
                observeFrontmost: {
                    (KnownHosts.cursorBundleID, WindowToken(rawValue: "other:0"))
                },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                requestScreenRecording: { _ in
                    recorder.screenRecordingRequests += 1
                    granted = true
                },
                refreshResolutions: { recorder.refreshes += 1 },
                now: { self.now }))

        await c.navigate(storageKey: "codex#s1")

        XCTAssertEqual(recorder.screenRecordingRequests, 1)
        XCTAssertEqual(recorder.attemptedChannels, [.editorCLI])
        XCTAssertEqual(recorder.seen, ["codex#s1"])
    }

    func testAutomationDenialOffersSettingsWithoutActivatingTheApp() async {
        let recorder = Recorder()
        var automation = StubChannel(
            id: .appleScriptTerminal,
            precision: .tab,
            permission: .automation(bundleID: "com.apple.Terminal"))
        automation.result = .failure(.permissionDenied)
        var activation = StubChannel(
            id: .applicationActivation,
            precision: .application,
            permission: .none)
        activation.result = .success(
            NavigationEvidence(
                commandAccepted: true, appActivated: true))
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [activation, automation],
            observed: (KnownHosts.cursorBundleID, nil),
            recorder: recorder)

        await c.navigate(storageKey: "claude-code#s1")

        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual((recorder.feedback.last ?? nil)?.cause, .automationDenied)
        XCTAssertEqual(
            (recorder.feedback.last ?? nil)?.secondary,
            .openAutomationSettings(storageKey: "claude-code#s1"))
    }

    /// The prompt is for the missing permission only. With permission granted
    /// and no window found, asking again would be noise.
    func testAFailedNavigationWithPermissionDoesNotAskForIt() async {
        let recorder = Recorder()
        let c = controller(resolution: .unbound, recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.trustRequests, 0)
    }
}

extension NavigationControllerTests {

    /// Resolutions are a cache on a 5 s timer. A click right after the user
    /// granted Accessibility found a verdict from before the grant and told
    /// them the permission was missing, sending them to a settings pane that
    /// was already correct.
    func testAStaleDeniedResolutionIsRefreshedAndThenNavigates() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unavailable(reason: .axDenied),
            resolutionAfterRefresh: .unique(
                candidate: fingerprint(),
                score: 90, reasons: []),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.refreshes, 1)
        XCTAssertEqual(recorder.seen, ["claude-code#s1"])
        XCTAssertFalse(
            recorder.feedback.compactMap { $0 }
                .contains { $0.message.contains("Bedienungshilfen") })
    }

    /// When the fresh pass agrees, the message was true all along.
    func testAConfirmedDenialStillReportsIt() async {
        let recorder = Recorder()
        let c = controller(resolution: .unavailable(reason: .axDenied), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.refreshes, 1, "exactly one retry, never a loop")
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(
            recorder.feedback.compactMap { $0 }.last?.message,
            "Bedienungshilfen nicht erteilt")
    }

    func testUnboundResolutionGetsOneFreshWindowScan() async {
        let recorder = Recorder()
        let c = controller(resolution: .unbound, recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.refreshes, 1)
    }

    func testAmbiguityCanResolveWhenTheFreshScanHasWorkspaceEvidence() async {
        let recorder = Recorder()
        let ranked = RankedCandidate(fingerprint: fingerprint(), score: 40, reasons: [])
        let c = controller(
            resolution: .ambiguous(candidates: [ranked]),
            resolutionAfterRefresh: .unique(
                candidate: fingerprint(), score: 70,
                reasons: [.ancestorMatch, .projectNameMatch]),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.refreshes, 1)
        XCTAssertEqual(recorder.seen, ["claude-code#s1"])
    }

    func testDeniedResolutionGetsExactlyOneFreshRepairBeforePrompting() async {
        let recorder = Recorder()
        let c = controller(
            trusted: false, resolution: .unavailable(reason: .axDenied),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.refreshes, 1, "one cache repair, never a loop")
        XCTAssertEqual(recorder.trustRequests, 1)
    }

    // MARK: Outcome recording

    /// A jump that fails leaves no trace anywhere else: the toast is gone after
    /// four seconds. Exactly one record per click is what makes it diagnosable.
    func testEveryNavigationOutcomeIsRecordedExactlyOnce() async {
        for resolution in [
            WindowResolution.unique(candidate: fingerprint(), score: 90, reasons: []),
            .ambiguous(candidates: [
                RankedCandidate(fingerprint: fingerprint(), score: 40, reasons: [])
            ]),
            .unbound,
        ] {
            let recorder = Recorder()
            let c = controller(resolution: resolution, recorder: recorder)
            await c.navigate(storageKey: "claude-code#s1")
            XCTAssertEqual(recorder.outcomes.count, 1, "\(resolution)")
        }
    }

    func testVerifiedNavigationIsRecordedAsVerified() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        let record = recorder.outcomes.last
        XCTAssertEqual(record?.outcome, .verified)
        XCTAssertEqual(record?.failureClass, NavigationFailureClass.noFailure)
        XCTAssertEqual(record?.host, KnownHosts.cursorBundleID)
        XCTAssertGreaterThan(record?.attempts ?? 0, 0)
    }

    func testRefusalsAreRecordedWithTheirReason() async {
        let cases: [(WindowResolution, NavigationFailureClass)] = [
            (
                .ambiguous(candidates: [
                    RankedCandidate(fingerprint: fingerprint(), score: 40, reasons: [])
                ]), .ambiguous
            ),
            (.unbound, .unbound),
            (.unavailable(reason: .adapterMissing), .adapterMissing),
            (.unavailable(reason: .timedOut), .lookupTooSlow),
        ]
        for (resolution, expected) in cases {
            let recorder = Recorder()
            let c = controller(
                resolution: resolution,
                resolutionAfterRefresh: resolution, recorder: recorder)
            await c.navigate(storageKey: "claude-code#s1")
            XCTAssertEqual(recorder.outcomes.last?.outcome, .refused, "\(resolution)")
            XCTAssertEqual(recorder.outcomes.last?.failureClass, expected, "\(resolution)")
        }
    }

    /// The raw AXError used to be discarded, so a systematic API failure was
    /// indistinguishable from a window that simply would not come forward.
    func testRaiseAPIErrorKeepsItsCode() async {
        let recorder = Recorder()
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            raiseResult: .failure(.apiError(-25204)), recorder: recorder)
        await c.navigate(storageKey: "claude-code#s1")
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .raiseFailed)
        XCTAssertEqual(recorder.outcomes.last?.apiErrorCode, -25204)
    }

    // MARK: Ambiguity that a workspace address resolves

    /// Same-host ambiguity is still ambiguity: a basename-only CLI inference
    /// can select a different worktree and is therefore refused.
    func testAmbiguityWithinOneHostNeverRunsReuseWindow() async {
        let recorder = Recorder()
        let ranked = [
            RankedCandidate(fingerprint: fingerprint(), score: 40, reasons: []),
            RankedCandidate(fingerprint: fingerprint(), score: 20, reasons: []),
        ]
        var stub = StubChannel(id: .editorCLI)
        stub.result = .success(
            NavigationEvidence(
                exactlyAddressed: true, commandAccepted: true))
        stub.onPerform = { id, _ in
            recorder.attemptedChannels.append(id)
        }
        let c = NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { true },
                resolution: { _ in .ambiguous(candidates: ranked) },
                channels: { [stub] },
                channelTarget: { _, f in
                    NavigationTarget(
                        fingerprint: f, hostProfileID: "vscode",
                        family: .vsCodeFamily, workspaceRoot: "/repo/alpha",
                        sessionIsLive: true)
                },
                observeFrontmost: { (KnownHosts.cursorBundleID, self.targetToken) },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                recordOutcome: { recorder.outcomes.append($0) },
                now: { self.now }))

        await c.navigate(storageKey: "claude-code#s1")

        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .ambiguous)
    }

    func testAmbiguityNeverRunsAnyNonTerminalRecoveryChannel() async {
        let recorder = Recorder()
        let ranked = [
            RankedCandidate(
                fingerprint: fingerprint(), score: 70,
                reasons: [.ancestorMatch, .projectNameMatch]),
            RankedCandidate(
                fingerprint: fingerprint(), score: 70,
                reasons: [.ancestorMatch, .projectNameMatch]),
        ]
        var cli = StubChannel(id: .editorCLI)
        cli.addressesWindowExactly = true
        cli.result = .success(
            NavigationEvidence(
                exactlyAddressed: true, commandAccepted: true, windowVerified: true))
        cli.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        var activation = StubChannel(
            id: .applicationActivation,
            precision: .application,
            permission: .none)
        activation.result = .success(
            NavigationEvidence(
                commandAccepted: true, appActivated: true))
        activation.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        let exactRecovery = NavigationTarget(
            fingerprint: fingerprint(),
            hostProfileID: "cursor",
            family: .vsCodeFamily,
            workspaceRoot: "/repo/alpha",
            exactExistingWindow: true,
            sessionIsLive: true)
        let c = controller(
            resolution: .ambiguous(candidates: ranked),
            channels: [cli, activation],
            recoveryTarget: exactRecovery,
            observed: (KnownHosts.cursorBundleID, WindowToken(rawValue: "other:0")),
            recorder: recorder)

        await c.navigate(storageKey: "claude-code#s1")

        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .ambiguous)
    }

    func testAmbiguityWithoutExactProofNeverActivatesTheApplication() async {
        let recorder = Recorder()
        let ranked = [
            RankedCandidate(
                fingerprint: fingerprint(), score: 40,
                reasons: [.projectNameMatch])
        ]
        var cli = StubChannel(id: .editorCLI)
        cli.addressesWindowExactly = true
        cli.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        var activation = StubChannel(
            id: .applicationActivation,
            precision: .application,
            permission: .none)
        activation.result = .success(
            NavigationEvidence(
                commandAccepted: true, appActivated: true))
        activation.onPerform = {
            id, _ in recorder.attemptedChannels.append(id)
        }
        let appRecovery = NavigationTarget(
            fingerprint: fingerprint(),
            hostProfileID: "cursor",
            family: .vsCodeFamily,
            workspaceRoot: "/repo/alpha",
            exactExistingWindow: false,
            sessionIsLive: true)
        let c = controller(
            resolution: .ambiguous(candidates: ranked),
            channels: [cli, activation],
            recoveryTarget: appRecovery,
            observed: (KnownHosts.cursorBundleID, nil),
            recorder: recorder)

        await c.navigate(storageKey: "codex#s1")

        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        let refusal = recorder.feedback.last ?? nil
        XCTAssertEqual(refusal?.cause, .ambiguous)
        XCTAssertFalse(refusal?.isInformational == true)
    }

    func testAmbiguousLiveTerminalMayRecoverOnlyAfterExactTTYReadback() async {
        let recorder = Recorder()
        let ranked = [
            RankedCandidate(
                fingerprint: fingerprint(), score: 40, reasons: [])
        ]
        var terminal = StubChannel(
            id: .appleScriptTerminal,
            precision: .tab,
            permission: .automation(bundleID: "com.apple.Terminal"))
        terminal.result = .success(
            NavigationEvidence(
                exactlyAddressed: true,
                commandAccepted: true,
                appActivated: true,
                windowVerified: true))
        terminal.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        let recovery = NavigationTarget(
            fingerprint: fingerprint(),
            hostProfileID: "terminal",
            family: .appleTerminal,
            tty: "/dev/ttys007",
            sessionIsLive: true)
        let c = controller(
            resolution: .ambiguous(candidates: ranked),
            channels: [terminal],
            recoveryTarget: recovery,
            recorder: recorder)

        await c.navigate(storageKey: "claude-code#terminal")

        XCTAssertEqual(recorder.attemptedChannels, [.appleScriptTerminal])
        XCTAssertEqual(recorder.seen, ["claude-code#terminal"])
        XCTAssertEqual(recorder.outcomes.last?.outcome, .verified)
    }

    func testAmbiguousNonLiveTerminalNeverRunsTTYRecovery() async {
        let recorder = Recorder()
        let ranked = [
            RankedCandidate(
                fingerprint: fingerprint(), score: 40, reasons: [])
        ]
        var terminal = StubChannel(id: .appleScriptTerminal, precision: .tab)
        terminal.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        let recovery = NavigationTarget(
            fingerprint: fingerprint(),
            hostProfileID: "terminal",
            family: .appleTerminal,
            tty: "/dev/ttys007",
            sessionIsLive: false)
        let c = controller(
            resolution: .ambiguous(candidates: ranked),
            channels: [terminal],
            recoveryTarget: recovery,
            recorder: recorder)

        await c.navigate(storageKey: "claude-code#terminal")

        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .ambiguous)
    }

    func testApplicationOnlyChannelIsNeverStartedForAUniqueWindow() async {
        let recorder = Recorder()
        var activation = StubChannel(
            id: .applicationActivation,
            precision: .application,
            permission: .none)
        activation.result = .success(
            NavigationEvidence(
                commandAccepted: true, appActivated: true))
        activation.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [activation],
            observed: (KnownHosts.cursorBundleID, WindowToken(rawValue: "other:0")),
            recorder: recorder)

        await c.navigate(storageKey: "codex#s1")

        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .adapterMissing)
    }

    /// Clicking a session whose window is already frontmost must not re-run
    /// channels; it marks seen and shows a short "already here" pulse.
    func testAlreadyAtTargetGivesBriefSignalAndMarksSeen() async {
        let recorder = Recorder()
        var cli = StubChannel(id: .editorCLI)
        cli.onPerform = { id, _ in recorder.attemptedChannels.append(id) }
        let c = controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [cli],
            observed: (KnownHosts.cursorBundleID, targetToken),
            recorder: recorder)

        await c.navigate(storageKey: "claude-code#s1")

        XCTAssertTrue(recorder.attemptedChannels.isEmpty)
        XCTAssertEqual(recorder.seen, ["claude-code#s1"])
        let pulse = recorder.feedback.last ?? nil
        XCTAssertEqual(pulse?.message, "Bereits in diesem Fenster")
        XCTAssertTrue(pulse?.isInformational == true)
        XCTAssertEqual(recorder.outcomes.last?.outcome, .verified)
    }

    /// Two DIFFERENT editors is a real decision, not a resolvable ambiguity.
    func testAmbiguityAcrossHostsStaysRefused() async {
        let recorder = Recorder()
        let ranked = [RankedCandidate(fingerprint: fingerprint(), score: 40, reasons: [])]
        let c = NavigationController(
            hooks: NavigationController.Hooks(
                isTrusted: { true },
                resolution: { _ in .ambiguous(candidates: ranked) },
                channels: { [StubChannel(id: .editorCLI)] },
                channelTarget: { _, f in
                    NavigationTarget(
                        fingerprint: f, hostProfileID: "vscode", family: .vsCodeFamily,
                        sessionIsLive: true)
                },
                observeFrontmost: { (nil, nil) },
                markSeen: { recorder.seen.append($0) },
                feedback: { recorder.feedback.append($0) },
                recordOutcome: { recorder.outcomes.append($0) },
                now: { self.now }))

        await c.navigate(storageKey: "claude-code#s1")

        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .ambiguous)
    }

    // MARK: Latest click wins on the Terminal channel

    /// The controller and a live Terminal recovery target, wired so the
    /// AppleScript channel is the only path a click can take.
    private func terminalController(
        channel: SupersedableTerminalChannel, recorder: Recorder
    ) -> NavigationController {
        controller(
            resolution: .unique(candidate: fingerprint(), score: 90, reasons: []),
            channels: [channel],
            recorder: recorder)
    }

    /// The bug: the obsolete AppleScript kept running to completion, so its
    /// `activate` still arrived and moved the user to the tab they had just
    /// clicked away from. Cancellation must reach the executor while it runs.
    func testANewerClickCancelsTheRunningTerminalActuation() async {
        let recorder = Recorder()
        let channel = SupersedableTerminalChannel()
        let c = terminalController(channel: channel, recorder: recorder)

        let first = Task { await c.navigate(storageKey: "claude-code#first") }
        let started = await channel.waitUntilStarted()
        XCTAssertTrue(started, "the terminal channel never started")

        await c.navigate(storageKey: "claude-code#second")
        await first.value

        XCTAssertGreaterThanOrEqual(
            channel.cancellations, 1,
            "the superseded actuation was never cancelled")
    }

    /// The superseded attempt reports a fully verified jump afterwards. It
    /// must still never mark its session seen: the user is somewhere else by
    /// then, and attention is what `seen` claims to describe.
    func testASupersededTerminalAttemptNeverMarksSeen() async {
        let recorder = Recorder()
        let channel = SupersedableTerminalChannel()
        let c = terminalController(channel: channel, recorder: recorder)

        let first = Task { await c.navigate(storageKey: "claude-code#first") }
        let started = await channel.waitUntilStarted()
        XCTAssertTrue(started, "the terminal channel never started")
        await c.navigate(storageKey: "claude-code#second")
        await first.value

        XCTAssertFalse(
            recorder.seen.contains("claude-code#first"),
            "a cancelled jump must not earn Seen")
        XCTAssertEqual(recorder.seen.last, "claude-code#second")
        XCTAssertTrue(recorder.returnsOffered.count <= 1)
    }

    /// A superseded attempt is not a failure to report either: its feedback
    /// and its outcome record would describe a jump the user replaced.
    func testASupersededTerminalAttemptRecordsNothing() async {
        let recorder = Recorder()
        let channel = SupersedableTerminalChannel()
        let c = terminalController(channel: channel, recorder: recorder)

        let first = Task { await c.navigate(storageKey: "claude-code#first") }
        let started = await channel.waitUntilStarted()
        XCTAssertTrue(started, "the terminal channel never started")
        await c.navigate(storageKey: "claude-code#second")
        await first.value

        XCTAssertEqual(
            recorder.outcomes.filter { $0.outcome == .verified }.count, 1,
            "only the surviving click may report a verified jump")
        XCTAssertTrue(
            recorder.feedback.compactMap { $0 }.isEmpty,
            "a superseded attempt must not raise a remedy toast")
    }

    /// The fix must not weaken the uncontested path: an exact TTY readback
    /// still verifies, and only then is the session seen.
    func testAnUncontestedTerminalJumpStillVerifiesThroughTTYReadback() async {
        let recorder = Recorder()
        let channel = SupersedableTerminalChannel()
        let c = terminalController(channel: channel, recorder: recorder)

        let jump = Task { await c.navigate(storageKey: "claude-code#only") }
        let started = await channel.waitUntilStarted()
        XCTAssertTrue(started, "the terminal channel never started")
        channel.finish()
        await jump.value

        XCTAssertEqual(recorder.seen, ["claude-code#only"])
        XCTAssertEqual(recorder.outcomes.last?.outcome, .verified)
        XCTAssertEqual(recorder.outcomes.last?.channel, "appleScriptTerminal")
        XCTAssertEqual(channel.cancellations, 0)
    }

    /// Without the exact readback there is no Seen, cancelled or not. This is
    /// the invariant the prompt cancellation must leave untouched.
    func testAnUnverifiedTerminalJumpStillEarnsNoSeen() async {
        let recorder = Recorder()
        let channel = SupersedableTerminalChannel(
            evidence: NavigationEvidence(
                exactlyAddressed: true, commandAccepted: true,
                appActivated: true, windowVerified: false,
                tabSelectedUnverified: true))
        let c = terminalController(channel: channel, recorder: recorder)

        let jump = Task { await c.navigate(storageKey: "claude-code#only") }
        let started = await channel.waitUntilStarted()
        XCTAssertTrue(started, "the terminal channel never started")
        channel.finish()
        await jump.value

        XCTAssertTrue(recorder.seen.isEmpty)
        XCTAssertEqual(recorder.outcomes.last?.failureClass, .unverifiable)
    }

    func testAMissingWindowOpensANewEditorWindowOnlyForEditors() {
        let editor = NavigationController.feedback(
            for: .unbound, storageKey: "k", family: .vsCodeFamily)
        XCTAssertEqual(editor.primary, .openInNewWindow(storageKey: "k"))
        let terminal = NavigationController.feedback(
            for: .unbound, storageKey: "k", family: .appleTerminal)
        XCTAssertEqual(terminal.primary, .selectWindowManually(storageKey: "k"))
        let unknown = NavigationController.feedback(
            for: .noResolution, storageKey: "k", family: nil)
        XCTAssertEqual(unknown.primary, .selectWindowManually(storageKey: "k"))
    }

    /// Four causes, four messages. They used to be one string.
    func testFailureClassesNoLongerCollapse() {
        let messages = [
            NavigationFailure.raiseFailed,
            .wrongAppInFront,
            .wrongWindowInFront,
            .timedOut,
        ].map { NavigationController.message(for: $0) }

        XCTAssertEqual(Set(messages).count, 4, "each cause needs its own wording")
        XCTAssertNotEqual(
            NavigationController.message(for: .unbound),
            NavigationController.message(for: .unavailable(.adapterMissing)),
            "no matching window is a different problem than no jump path at all")
    }

    /// C7/C4: when manual window selection has no candidates (unsupported hosts
    /// like cmux, JetBrains, kitty, WezTerm, Alacritty, Claude Desktop, Codex),
    /// AISM shows an explanation instead of hiding the panel silently.
    func testManualSelectionUnavailableFeedbackExplainsWithoutHiding() {
        let withHost = NavigationController.manualSelectionUnavailableFeedback(
            storageKey: "claude-code#s1", hostDisplayName: "cmux", canAcknowledge: true)
        XCTAssertEqual(withHost.message, "Kein Sprungziel in cmux – bitte direkt wechseln")
        XCTAssertEqual(withHost.primary, .acknowledge(storageKey: "claude-code#s1"))
        XCTAssertNil(withHost.secondary)

        let withoutHost = NavigationController.manualSelectionUnavailableFeedback(
            storageKey: "claude-code#s1", hostDisplayName: nil, canAcknowledge: false)
        XCTAssertEqual(withoutHost.message, "Kein Fenster zum Auswählen – bitte direkt wechseln")
        XCTAssertNil(withoutHost.primary)
        XCTAssertNil(withoutHost.secondary)

        let adapterMissing = NavigationController.feedback(
            for: .unavailable(.adapterMissing), storageKey: "claude-code#s1")
        XCTAssertEqual(adapterMissing.message, "Für diese App gibt es keinen Sprungweg")
        XCTAssertEqual(adapterMissing.primary, .acknowledge(storageKey: "claude-code#s1"))
        XCTAssertNil(adapterMissing.secondary)
    }
}
