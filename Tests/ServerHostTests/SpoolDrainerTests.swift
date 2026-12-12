import XCTest
import DomainCore
import HookContract
import Persistence
import RelayKit
import SessionStoreKit
@testable import ServerHost

final class SpoolDrainerTests: XCTestCase {

    final class MemoryStore: StatePersisting, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: MonitorState?
        private let willSave: @Sendable () -> Void

        init(willSave: @escaping @Sendable () -> Void = {}) {
            self.willSave = willSave
        }

        func loadForWriter() -> MonitorState? { lock.lock(); defer { lock.unlock() }; return stored }
        func save(_ state: MonitorState) throws {
            willSave()
            lock.lock()
            stored = state
            lock.unlock()
        }
    }

    var directory: URL!
    var config: EventSpool.Config!
    let base = Date(timeIntervalSince1970: 2_000_000)

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-drain-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        config = EventSpool.Config(url: directory.appendingPathComponent("spool.ndjson"))
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: directory)
    }

    private func wireLine(
        _ hookEventName: String, session: String = "s1", offset: TimeInterval = 0,
        eventID: String = UUID().uuidString
    ) throws -> Data {
        let wire = WireEvent(
            schemaVersion: HookEventMapper.wireSchemaVersion,
            eventID: eventID, provider: "claude-code", providerSessionID: session,
            hookEventName: hookEventName, notificationType: nil,
            cwd: "/tmp/proj", workspaceRoot: nil, tty: nil,
            parentPID: nil, processTree: [],
            observedAtMicros: Int64((base.addingTimeInterval(offset).timeIntervalSince1970 * 1_000_000).rounded()),
            parentStartTimeMicros: nil)
        return try JSONEncoder().encode(wire)
    }

    private func spool(_ lines: [Data]) {
        for line in lines {
            XCTAssertTrue(
                EventSpool.append(
                    line, config: config,
                    deadline: MonotonicDeadline(budget: 1)))
        }
    }

    private func activity(_ state: MonitorState) -> ActivityState? {
        state.sessions["claude-code#s1"]
            .map { SessionProjector.project($0, now: self.base).activity }
    }

    func testDrainReturnsEmptyResultWhenNothingSpooled() async {
        let result = await SpoolDrainer.drain(config: config, apply: { _ in }, now: { self.base })
        XCTAssertEqual(result, SpoolDrainer.Result())
    }

    /// The point of the slice: an event fired while nobody listened still
    /// reaches the store once the app comes back.
    func testDrainAppliesSpooledEventsInFileOrder() async throws {
        spool([try wireLine("SessionStart", offset: 0), try wireLine("UserPromptSubmit", offset: 1)])
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })

        let result = await SpoolDrainer.drain(
            config: config, apply: { await store.apply($0) }, now: { self.base })

        XCTAssertEqual(result.applied, 2)
        XCTAssertEqual(result.skippedInvalid, 0)
        let snapshot = await store.snapshot()
        XCTAssertEqual(activity(snapshot), .working)
        XCTAssertFalse(FileManager.default.fileExists(atPath: config.url.path))
    }

    /// observedAt travels on the wire, so a stale spooled event cannot undo
    /// newer live evidence.
    func testDrainedEventOlderThanLiveEvidenceDoesNotOverrideIt() async throws {
        spool([try wireLine("Stop", offset: -600)])
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })
        let live = try HookEventMapper.sessionEvent(
            from: try JSONDecoder().decode(WireEvent.self, from: try wireLine("UserPromptSubmit")),
            receivedAt: base)
        await store.apply(live)

        await SpoolDrainer.drain(
            config: config, apply: { await store.apply($0) },
            now: { self.base })
        let snapshot = await store.snapshot()
        XCTAssertEqual(activity(snapshot), .working)
    }

    func testDrainIsIdempotentAcrossRepeatedRuns() async throws {
        let stableID = "evt-stable"
        spool([try wireLine("UserPromptSubmit", eventID: stableID)])
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })

        await SpoolDrainer.drain(
            config: config, apply: { await store.apply($0) },
            now: { self.base })
        let sequenceAfterFirst = await store.snapshot().appliedSequence

        // Re-spool the identical line: recentEventIDs must suppress it.
        spool([try wireLine("UserPromptSubmit", eventID: stableID)])
        await SpoolDrainer.drain(
            config: config, apply: { await store.apply($0) },
            now: { self.base })
        let sequenceAfterSecond = await store.snapshot().appliedSequence
        XCTAssertEqual(sequenceAfterSecond, sequenceAfterFirst)
    }

    func testDrainSkipsInvalidLinesAndKeepsGoing() async throws {
        spool([Data("not json".utf8), try wireLine("UserPromptSubmit"), Data("{}".utf8)])
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })

        let result = await SpoolDrainer.drain(
            config: config, apply: { await store.apply($0) }, now: { self.base })

        XCTAssertEqual(result.applied, 1)
        XCTAssertEqual(result.skippedInvalid, 2)
    }

    func testDrainKeepsNewestBytesOnOverflow() async throws {
        let capped = EventSpool.Config(url: config.url, maxBytes: 100_000)
        var lines: [Data] = []
        for index in 0..<3 {
            lines.append(
                try wireLine(
                    "UserPromptSubmit", session: "s\(index)",
                    offset: TimeInterval(index)))
        }
        spool(lines)
        let tiny = EventSpool.Config(url: config.url, maxBytes: 200)
        _ = capped

        let result = await SpoolDrainer.drain(config: tiny, apply: { _ in }, now: { self.base })
        XCTAssertTrue(result.truncated)
        XCTAssertLessThan(result.applied, 3)
    }

    func testShutdownAcknowledgesOnlyTheClaimAfterFlushing() async throws {
        let config = try XCTUnwrap(self.config)
        let drainingURL = URL(fileURLWithPath: config.url.path + ".draining")
        let arriving = try wireLine("UserPromptSubmit", session: "arriving")
        spool([try wireLine("UserPromptSubmit")])
        let store = SessionStore(
            persistence: MemoryStore {
                XCTAssertTrue(FileManager.default.fileExists(atPath: drainingURL.path))
                XCTAssertTrue(
                    EventSpool.append(
                        arriving, config: config, deadline: MonotonicDeadline(budget: 1)))
            },
            flushInterval: 600, now: { self.base })

        let flush = await SpoolDrainer.drainForShutdown(config: config, store: store)
        XCTAssertEqual(flush, .written(revision: 1))
        XCTAssertFalse(FileManager.default.fileExists(atPath: drainingURL.path))
        XCTAssertEqual(try Data(contentsOf: config.url), arriving + Data([0x0A]))

        let later = await SpoolDrainer.drain(config: config, apply: { await store.apply($0) })
        XCTAssertEqual(later.applied, 1)
        let snapshot = await store.snapshot()
        XCTAssertEqual(snapshot.appliedSequence, 2)
        XCTAssertNotNil(snapshot.sessions["claude-code#arriving"])
    }

    func testDrainRecoversAnOrphanedDrainingFile() async throws {
        try Data(try wireLine("UserPromptSubmit") + Data([0x0A]))
            .write(to: URL(fileURLWithPath: config.url.path + ".draining"))
        let store = SessionStore(persistence: MemoryStore(), now: { self.base })

        let result = await SpoolDrainer.drain(
            config: config, apply: { await store.apply($0) }, now: { self.base })
        XCTAssertEqual(result.applied, 1)
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: URL(fileURLWithPath: config.url.path + ".draining").path))
    }
}
