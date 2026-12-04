import XCTest
import AdapterCore
import DomainCore
@testable import AccessibilityKit

final class AppleScriptTerminalChannelTests: XCTestCase {

    private func target(
        family: HostFamily = .appleTerminal,
        tty: String? = "/dev/ttys004",
        sessionIsLive: Bool = true
    ) -> NavigationTarget {
        NavigationTarget(
            fingerprint: WindowFingerprint(
                hostBundleID: KnownHosts.terminalBundleID,
                windowToken: WindowToken(rawValue: "w1"),
                workspaceToken: nil,
                capturedAt: Date(timeIntervalSince1970: 0)),
            hostProfileID: "apple-terminal",
            family: family,
            workspaceRoot: "/repo/alpha",
            tty: tty,
            sessionIsLive: sessionIsLive)
    }

    private final class Executor: AppleScriptExecuting, @unchecked Sendable {
        var outputs: [String?]
        private(set) var cancelled = false
        init(outputs: [String?]) { self.outputs = outputs }
        func run(_ script: String, deadline: DispatchTime) -> String? {
            outputs.isEmpty ? nil : outputs.removeFirst()
        }
        func cancel() { cancelled = true }
    }

    private final class BlockingExecutor: AppleScriptExecuting, @unchecked Sendable {
        let started = DispatchSemaphore(value: 0)
        let released = DispatchSemaphore(value: 0)
        private(set) var cancelled = false
        func run(_ script: String, deadline: DispatchTime) -> String? {
            started.signal()
            _ = released.wait(timeout: .now() + .seconds(1))
            return nil
        }
        func cancel() {
            cancelled = true
            released.signal()
        }
    }

    private func channel(
        trust: AutomationTrust.Status = .granted,
        outputs: [String?] = ["ok", "unverified"]
    ) -> AppleScriptTerminalChannel {
        AppleScriptTerminalChannel(
            trust: { _ in trust },
            executorFactory: { Executor(outputs: outputs) },
            isRunning: { _ in true })
    }

    private func result(
        _ channel: AppleScriptTerminalChannel
    ) async -> Result<NavigationEvidence, NavigationChannelFailure> {
        switch await channel.start(target()) {
        case .failure(let failure): return .failure(failure)
        case .success(let actuation): return await actuation.completion()
        }
    }

    // MARK: Why this channel exists

    func testItIsTheOnlyTabPreciseChannel() {
        XCTAssertEqual(AppleScriptTerminalChannel().precision, .tab)
        XCTAssertGreaterThan(
            AppleScriptTerminalChannel().precision, EditorCLIChannel().precision)
        XCTAssertGreaterThan(
            AppleScriptTerminalChannel().precision, AccessibilityChannel().precision)
    }

    func testItCostsAnAutomationGrant() {
        XCTAssertEqual(
            AppleScriptTerminalChannel().permission,
            .automation(bundleID: KnownHosts.terminalBundleID))
    }

    // MARK: Matching

    /// The tty is exact. Matching on a window title is what this channel exists
    /// to avoid, so it must never fall back to one.
    func testItMatchesOnTheTTYAndNothingElse() {
        let script = AppleScriptTerminalChannel.script(tty: "/dev/ttys004")

        XCTAssertTrue(script.contains("tty of t is \"/dev/ttys004\""))
        XCTAssertFalse(script.lowercased().contains("name of"))
        XCTAssertFalse(script.lowercased().contains("title"))
    }

    func testWithoutATTYItDeclines() {
        XCTAssertFalse(channel().canHandle(target(tty: nil)))
        XCTAssertFalse(channel().canHandle(target(tty: "")))
    }

    func testStaleOrUnknownLivenessNeverUsesTheTTYChannel() {
        XCTAssertFalse(channel().canHandle(target(sessionIsLive: false)))
        XCTAssertTrue(channel().canHandle(target(sessionIsLive: true)))
    }

    func testDirectStartAlsoRefusesANonLiveSession() async {
        guard case .failure(.unavailable) = await channel().start(target(sessionIsLive: false)) else {
            return XCTFail("a direct start must not bypass the liveness gate")
        }
    }

    func testItOnlyHandlesAppleTerminal() {
        XCTAssertTrue(channel().canHandle(target()))
        XCTAssertFalse(channel().canHandle(target(family: .vsCodeFamily)))
        XCTAssertFalse(channel().canHandle(target(family: .terminalEmulator)))
    }

    /// The tty is interpolated into a script, so anything that is not a device
    /// path is refused rather than escaped.
    func testAnImplausibleTTYIsRefused() {
        for value in [
            "/etc/passwd",
            "/dev/ttys004\" & (do shell script \"whoami\") & \"",
            "ttys004",
            "/dev/ttys004; rm -rf /",
            "/dev/tty\u{0}s004",
            String(repeating: "/dev/ttys0", count: 20),
        ] {
            XCTAssertFalse(AppleScriptTerminalChannel.isPlausibleTTY(value), value)
            XCTAssertFalse(channel().canHandle(target(tty: value)), value)
        }
    }

    /// Scalars of the Unicode Prepend class join the next scalar into one
    /// grapheme cluster (UAX #29 GB9b). `U+0D4E` + `"` is therefore a single
    /// Character whose first scalar is a letter, so a Character-level check
    /// let a raw quote into the script.
    private static let glueScalars: [Unicode.Scalar] = ["\u{0D4E}", "\u{111C2}"]

    private static func glued(_ payload: String, with glue: Unicode.Scalar) -> String {
        var out = ""
        for scalar in payload.unicodeScalars {
            if !(scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) {
                out.unicodeScalars.append(glue)
            }
            out.unicodeScalars.append(scalar)
        }
        return out
    }

    func testAGlueScalarCannotSmuggleAQuoteIntoTheScript() {
        for glue in Self.glueScalars {
            for value in [
                "/dev/tty" + String(Character(glue)) + "\"",
                "/dev/ttys004" + String(Character(glue)) + "\"",
                "/dev/ttys004" + Self.glued("\"&(do shell script \"id\")&\"", with: glue),
            ] {
                XCTAssertTrue(value.unicodeScalars.contains("\""), "the probe must carry a raw quote")
                XCTAssertFalse(AppleScriptTerminalChannel.isPlausibleTTY(value), value.debugDescription)
                XCTAssertFalse(channel().canHandle(target(tty: value)), value.debugDescription)
            }
        }
    }

    func testNonASCIILettersDigitsAndCombiningMarksAreRefused() {
        for value in [
            "/dev/ttys\u{00E9}04",  // é
            "/dev/ttys\u{FF10}\u{FF10}\u{FF14}",  // fullwidth 004
            "/dev/ttys\u{0660}\u{0660}\u{0664}",  // Arabic-Indic 004
            "/dev/ttys004\u{0301}",  // combining acute accent
            "/dev/ttys004\\",
            "/dev/ttys004\u{201D}",  // right double quotation mark
        ] {
            XCTAssertFalse(AppleScriptTerminalChannel.isPlausibleTTY(value), value.debugDescription)
            XCTAssertFalse(channel().canHandle(target(tty: value)), value.debugDescription)
        }
    }

    /// Terminal reports `/dev/ttysNNN`. AppleScript compares strings without
    /// case, so an uppercase variant would still match a real tab: refuse it.
    func testOnlyTheTerminalTTYShapeIsAccepted() {
        for value in ["/dev/ttys0", "/dev/ttys004", "/dev/ttys123456"] {
            XCTAssertTrue(AppleScriptTerminalChannel.isPlausibleTTY(value), value)
        }
        for value in [
            "/dev/ttyS004", "/dev/TTYS004", "/dev/tty004", "/dev/ttys",
            "/dev/ttys1234567", "/dev/ttysa04", "/dev/ttys00a", "/dev/pts/4",
            "/dev/console", "/dev/ttys004/",
        ] {
            XCTAssertFalse(AppleScriptTerminalChannel.isPlausibleTTY(value), value)
        }
    }

    /// Whatever passes the validator, the generated scripts keep exactly the
    /// quotes of their template: an accepted value can never open or close a
    /// string literal. Counted on scalars, not Characters.
    func testAnAcceptedTTYNeverChangesTheScriptsQuoteCount() {
        func quotes(_ script: String) -> Int {
            script.unicodeScalars.filter { $0 == "\"" }.count
        }
        let action = quotes(AppleScriptTerminalChannel.script(tty: "/dev/ttys004"))
        let verification = quotes(AppleScriptTerminalChannel.verificationScript(tty: "/dev/ttys004"))
        var candidates = ["/dev/ttys0", "/dev/ttys123456", "/dev/ttys004\"", "/dev/ttyS004"]
        for glue in Self.glueScalars {
            candidates.append("/dev/ttys004" + String(Character(glue)) + "\"")
            candidates.append("/dev/ttys004" + Self.glued("\"&(log 1)&\"", with: glue))
        }
        for value in candidates where AppleScriptTerminalChannel.isPlausibleTTY(value) {
            XCTAssertEqual(
                quotes(AppleScriptTerminalChannel.script(tty: value)), action,
                value.debugDescription)
            XCTAssertEqual(
                quotes(AppleScriptTerminalChannel.verificationScript(tty: value)),
                verification, value.debugDescription)
        }
    }

    private final class RecordingExecutor: AppleScriptExecuting, @unchecked Sendable {
        private let lock = NSLock()
        private var runs = 0
        var runCount: Int { lock.lock(); defer { lock.unlock() }; return runs }
        func run(_ script: String, deadline: DispatchTime) -> String? {
            lock.lock(); runs += 1; lock.unlock()
            return "ok"
        }
        func cancel() {}
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    func testDirectStartRefusesAnImplausibleTTYWithoutRunningAScript() async {
        let executor = RecordingExecutor()
        let factoryCalls = Counter()
        let channel = AppleScriptTerminalChannel(
            trust: { _ in .granted },
            executorFactory: {
                factoryCalls.increment(); return executor
            },
            isRunning: { _ in true })
        var values = ["/dev/ttyS004", "/dev/ttys004\" & (do shell script \"id\") & \""]
        for glue in Self.glueScalars {
            values.append("/dev/ttys004" + String(Character(glue)) + "\"")
        }
        for value in values {
            guard case .failure(.unavailable) = await channel.start(target(tty: value)) else {
                XCTFail("start must refuse \(value.debugDescription)")
                continue
            }
        }
        XCTAssertEqual(factoryCalls.count, 0)
        XCTAssertEqual(executor.runCount, 0)
    }

    // MARK: Permission

    func testADeniedGrantStaysInPlanForStructuredRecovery() {
        XCTAssertTrue(channel(trust: .denied).canHandle(target()))
    }

    /// Undetermined still tries: the attempt is what surfaces the system dialog
    /// at a moment the user actually asked to jump.
    func testAnUndeterminedGrantStillTries() {
        XCTAssertTrue(channel(trust: .undetermined).canHandle(target()))
    }

    func testADeniedGrantFailsWithItsOwnReasonNotAGenericOne() async {
        guard
            case .failure(let failure) =
                await result(channel(trust: .denied))
        else {
            return XCTFail("a denied grant must not read as success")
        }
        XCTAssertEqual(failure, .permissionDenied)
    }

    /// The denied channel reports its precise reason and the planner still
    /// retains the Accessibility fallback behind it.
    func testADeniedGrantNeverBlocksTheAccessibilityFallback() {
        let plan = NavigationChannelPlanner.plan(
            for: target(),
            channels: [
                channel(trust: .denied),
                AccessibilityChannel(isTrusted: { true }),
            ])

        XCTAssertEqual(plan.map(\.id), [.appleScriptTerminal, .accessibility])
    }

    func testWithBothGrantsTheTabPreciseChannelGoesFirst() {
        let plan = NavigationChannelPlanner.plan(
            for: target(),
            channels: [
                AccessibilityChannel(isTrusted: { true }),
                channel(trust: .granted),
            ])

        XCTAssertEqual(plan.map(\.id), [.appleScriptTerminal, .accessibility])
    }

    // MARK: Evidence

    /// Selection alone cannot earn `seen`; only a separate read-only selected
    /// TTY check may create verifier-grade evidence.
    func testASelectedTabIsReportedAsUnverified() async throws {
        guard case .success(let evidence) = await result(channel()) else {
            return XCTFail("the deterministic executor should complete")
        }
        XCTAssertTrue(evidence.tabSelectedUnverified)
        XCTAssertFalse(evidence.windowVerified, "selection alone may not claim this")
    }

    func testReadOnlySelectedFrontmostTTYCanVerify() async {
        guard case .success(let evidence) = await result(channel(outputs: ["ok", "verified"])) else {
            return XCTFail("the deterministic executor should complete")
        }
        XCTAssertTrue(evidence.windowVerified)
        XCTAssertFalse(evidence.tabSelectedUnverified)
    }

    func testVerificationScriptUsesOnlyFrontmostSelectedTTY() {
        let script = AppleScriptTerminalChannel.verificationScript(tty: "/dev/ttys004")
        XCTAssertTrue(script.contains("frontmost"))
        XCTAssertTrue(script.contains("selected tab"))
        XCTAssertFalse(script.lowercased().contains("title"))
        XCTAssertFalse(script.lowercased().contains("name of"))
    }

    func testCancellingAnActuationTerminatesItsExecutor() async {
        let executor = BlockingExecutor()
        let channel = AppleScriptTerminalChannel(
            trust: { _ in .granted },
            executorFactory: { executor },
            isRunning: { _ in true })
        guard case .success(let actuation) = await channel.start(target()) else {
            return XCTFail("the deterministic executor should start")
        }
        XCTAssertEqual(executor.started.wait(timeout: .now() + .milliseconds(100)), .success)
        actuation.cancel()
        _ = await actuation.completion()
        XCTAssertTrue(executor.cancelled)
    }

    /// "not found" is a real answer: the session's terminal is gone. It must
    /// not be smoothed into success.
    func testATabThatNoLongerExistsIsAFailure() async throws {
        guard
            case .failure(let failure) =
                await result(channel(outputs: ["not-found"]))
        else {
            return XCTFail("a missing tab must not read as success")
        }
        XCTAssertEqual(
            failure, .targetNotOpen,
            "a vanished tab is a missing target, not a refused activation")
    }

    /// An executor that answers nothing until the shared deadline has passed,
    /// the way osascript is terminated when Terminal does not answer in time.
    private final class DeadlineExecutor: AppleScriptExecuting, @unchecked Sendable {
        func run(_ script: String, deadline: DispatchTime) -> String? {
            while DispatchTime.now() < deadline { usleep(5_000) }
            return nil
        }
        func cancel() {}
    }

    func testAScriptThatMissesItsDeadlineIsATimeout() async {
        let channel = AppleScriptTerminalChannel(
            trust: { _ in .granted },
            executorFactory: { DeadlineExecutor() },
            isRunning: { _ in true })
        guard case .failure(let failure) = await result(channel) else {
            return XCTFail("a script without an answer must not read as success")
        }
        XCTAssertEqual(failure, .timedOut)
    }

    func testACancelledScriptIsReportedAsCancelled() async {
        let executor = BlockingExecutor()
        let channel = AppleScriptTerminalChannel(
            trust: { _ in .granted },
            executorFactory: { executor },
            isRunning: { _ in true })
        guard case .success(let actuation) = await channel.start(target()) else {
            return XCTFail("the deterministic executor should start")
        }
        XCTAssertEqual(executor.started.wait(timeout: .now() + .seconds(1)), .success)
        actuation.cancel()
        guard case .failure(let failure) = await actuation.completion() else {
            return XCTFail("a cancelled script must not read as success")
        }
        XCTAssertEqual(failure, .cancelled)
    }

    func testAnEarlyScriptErrorStaysACommandFailure() async {
        guard case .failure(let failure) = await result(channel(outputs: [nil])) else {
            return XCTFail("a failed script must not read as success")
        }
        XCTAssertEqual(failure, .commandFailed("applescript"))
    }

    func testActuationFailureClassification() {
        typealias C = AppleScriptTerminalChannel
        XCTAssertNil(C.actuationFailure(output: "ok", cancelled: false, pastDeadline: false))
        XCTAssertEqual(
            C.actuationFailure(output: "not-found", cancelled: false, pastDeadline: false),
            .targetNotOpen)
        XCTAssertEqual(
            C.actuationFailure(output: nil, cancelled: false, pastDeadline: true),
            .timedOut)
        XCTAssertEqual(
            C.actuationFailure(output: "ok", cancelled: true, pastDeadline: false),
            .cancelled)
        XCTAssertEqual(
            C.actuationFailure(output: nil, cancelled: false, pastDeadline: false),
            .commandFailed("applescript"))
    }

    // MARK: Prerequisite

    /// Without this key macOS terminates the process on the first AppleEvent
    /// rather than showing a dialog, so the channel would be dead on arrival.
    func testTheBundleDeclaresAnAppleEventsUsageDescription() throws {
        let template = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources/Info.plist")
        let text = try String(contentsOf: template, encoding: .utf8)

        XCTAssertTrue(text.contains("NSAppleEventsUsageDescription"))
    }
}
