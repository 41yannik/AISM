import XCTest
import DomainCore
@testable import SessionSourceKit

final class LocalSourceDriverTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 5_000_000)
    let key = SessionKey(provider: "claude-code", providerSessionID: "s1")

    /// Source double whose result the test can change between polls.
    final class StubSource: LocalSessionSource, @unchecked Sendable {
        let providerID = "claude-code"
        let verification = SourceVerification.verifiedOnReferenceMachine
        private let lock = NSLock()
        private var next: ScanResult
        private(set) var scanCount = 0

        init(_ initial: ScanResult) { next = initial }
        func set(_ result: ScanResult) { lock.lock(); next = result; lock.unlock() }
        func scan(now: Date, previous: KnownFileFacts) -> ScanResult {
            lock.lock(); defer { lock.unlock() }
            scanCount += 1
            return next
        }
    }

    final class Recorder: @unchecked Sendable {
        private let lock = NSLock()
        private var events: [SessionEvent] = []
        func record(_ event: SessionEvent) { lock.lock(); events.append(event); lock.unlock() }
        var all: [SessionEvent] { lock.lock(); defer { lock.unlock() }; return events }
    }

    private func observed(_ phase: TurnPhase, at offset: TimeInterval = 0) -> ObservedSession {
        ObservedSession(
            key: key, pid: 1, processStartTimeMicros: 2, cwd: "/repo", workspaceRoot: nil,
            startedAt: base, phase: phase, phaseAt: base.addingTimeInterval(offset),
            transcriptAdvancedAt: base.addingTimeInterval(offset), transcriptSize: 10,
            basis: .structural)
    }

    private func makeDriver(_ source: StubSource, _ recorder: Recorder) -> LocalSourceDriver {
        LocalSourceDriver(
            sources: [source],
            snapshot: { LocalSourceDriver.Snapshot(known: [], ended: []) },
            apply: { recorder.record($0) },
            now: { self.base })
    }

    func testPollAppliesTheDiffOnce() async {
        let source = StubSource(
            ScanResult(
                sessions: [observed(.toolRunning)],
                rosterReadable: true))
        let recorder = Recorder()
        let driver = makeDriver(source, recorder)

        await driver.poll()
        XCTAssertEqual(recorder.all.map(\.kind), [.localSessionObserved, .localTurnActive])
        XCTAssertTrue(recorder.all.allSatisfy { $0.source == .localStore })
    }

    /// The ledger lives in the driver, so an unchanged world costs nothing.
    func testSecondPollWithoutChangeEmitsNothing() async {
        let source = StubSource(
            ScanResult(
                sessions: [observed(.toolRunning)],
                rosterReadable: true))
        let recorder = Recorder()
        let driver = makeDriver(source, recorder)

        await driver.poll()
        let afterFirst = recorder.all.count
        await driver.poll()
        XCTAssertEqual(recorder.all.count, afterFirst)
        XCTAssertEqual(source.scanCount, 2, "it still scanned; it just had nothing to say")
    }

    func testPhaseChangeBetweenPollsIsEmitted() async {
        let source = StubSource(
            ScanResult(
                sessions: [observed(.toolRunning)],
                rosterReadable: true))
        let recorder = Recorder()
        let driver = makeDriver(source, recorder)

        await driver.poll()
        source.set(ScanResult(sessions: [observed(.turnFinished, at: 5)], rosterReadable: true))
        await driver.poll()
        XCTAssertEqual(recorder.all.last?.kind, .localTurnIdle)
    }

    func testDiagnosticsReflectTheLastScan() async {
        let source = StubSource(
            ScanResult(
                sessions: [observed(.toolRunning)],
                rosterReadable: true))
        let driver = makeDriver(source, Recorder())
        await driver.poll()
        XCTAssertEqual(driver.diagnostics().observedSessions, 1)
        XCTAssertEqual(driver.diagnostics().unreadableSources, 0)
    }

    func testWatchedDirectoriesCoverOnlyTheRegisteredReadingSources() {
        let home = URL(fileURLWithPath: "/fake/home")
        let driver = LocalSourceDriver(
            sources: [StubSource(ScanResult())],
            snapshot: { LocalSourceDriver.Snapshot(known: [], ended: []) },
            apply: { _ in })
        let paths = driver.watchedDirectories(home: home).map(\.lastPathComponent)
        XCTAssertEqual(paths, ["sessions", "projects"])
    }

    /// Qwen transcripts live under `~/.qwen/projects/<slug>/chats/`; without
    /// its root in the watch set a new Qwen session raised no event at all.
    func testWatchedDirectoriesIncludeTheQwenProjectsRoot() {
        let home = URL(fileURLWithPath: "/fake/home")
        let driver = LocalSourceDriver(
            sources: [QwenCodeLocalSource(home: home)],
            snapshot: { LocalSourceDriver.Snapshot(known: [], ended: []) },
            apply: { _ in })
        XCTAssertEqual(
            driver.watchedDirectories(home: home).map(\.path),
            ["/fake/home/.qwen/projects"])
    }

    /// A readable roster with no sessions in it is still a place where a
    /// session can appear, so the pump keeps a slow tick for it.
    func testReadableRosterIsReportedEvenWithoutSessions() async {
        let source = StubSource(ScanResult(sessions: [], rosterReadable: true))
        let driver = makeDriver(source, Recorder())
        XCTAssertFalse(driver.hasReadableRoster, "nothing has been scanned yet")
        await driver.poll()
        XCTAssertFalse(driver.hasObservedSessions)
        XCTAssertTrue(driver.hasReadableRoster)

        source.set(ScanResult(sessions: [], rosterReadable: false))
        await driver.poll()
        XCTAssertFalse(driver.hasReadableRoster)
    }

    /// Declared-unverified sources must not cause a watcher on an invented path.
    func testDeclaredSourcesContributeNoWatchedDirectories() {
        let driver = LocalSourceDriver(
            sources: LocalSourceRegistry.declaredProviderIDs.map(DeclaredUnverifiedSource.init),
            snapshot: { LocalSourceDriver.Snapshot(known: [], ended: []) },
            apply: { _ in })
        XCTAssertTrue(driver.watchedDirectories(home: URL(fileURLWithPath: "/fake")).isEmpty)
    }
}

final class DirectoryWatcherTests: XCTestCase {

    var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testWatcherFiresWhenTheDirectoryChanges() throws {
        let fired = expectation(description: "vnode event")
        fired.assertForOverFulfill = false
        let watcher = DirectoryWatcher(queue: DispatchQueue(label: "test.watch")) {
            fired.fulfill()
        }
        watcher.watch([directory])
        XCTAssertEqual(watcher.watchedCount, 1)

        try Data("x".utf8).write(to: directory.appendingPathComponent("new.json"))
        wait(for: [fired], timeout: 3)
        watcher.stop()
    }

    /// A missing path must be skipped, not crash: the periodic tick still
    /// covers it, so a missing watcher delays detection, never loses it.
    func testMissingPathIsSkippedSilently() {
        let watcher = DirectoryWatcher(queue: .global()) {}
        watcher.watch([directory.appendingPathComponent("nope")])
        XCTAssertEqual(watcher.watchedCount, 0)
    }

    func testStopReleasesEveryDescriptor() {
        let watcher = DirectoryWatcher(queue: .global()) {}
        watcher.watch([directory])
        XCTAssertEqual(watcher.watchedCount, 1)
        watcher.stop()
        XCTAssertEqual(watcher.watchedCount, 0)
        watcher.stop()
    }
}
