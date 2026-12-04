import XCTest
import DomainCore
import LifecycleKit
import SessionSourceKit
import SessionStoreKit
import Persistence

final class ReadinessIdentityLifecycleEvidenceTests: XCTestCase {
    private struct Probe: ProcessProbing {
        let live: [ProcessIdentity]
        func isAlive(_ identity: ProcessIdentity) -> Bool { live.contains(identity) }
    }

    func testRF02ScannerMetadataCannotReplaceHookIdentityAndCauseFalseTermination() async throws {
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let key = SessionKey(provider: "grok", providerSessionID: "fixture-first")
        let other = SessionKey(provider: "grok", providerSessionID: "fixture-other")
        let identities = [
            ProcessIdentity(pid: 4242, startTimeMicros: 200),
            ProcessIdentity(pid: 4343, startTimeMicros: 300),
        ]
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-identity-lifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SessionStore(
            persistence: FileStateStore(
                fileURL: directory.appendingPathComponent("state.json")), flushInterval: 0, now: { at })
        for (sessionKey, identity) in zip([key, other], identities) {
            await store.apply(
                SessionEvent(
                    eventID: sessionKey.storageKey, schemaVersion: 1,
                    source: .hook, observedAt: at, receivedAt: at,
                    observation: SessionObservation(
                        key: sessionKey, parentPID: identity.pid,
                        processTree: [identity.pid], processStartTimeMicros: identity.startTimeMicros),
                    kind: .userPromptSubmit))
        }

        // This is adapter output, not proof of the adapter's ownership check.
        // Use the actual scanner to reproduce its weaker, newer metadata path.
        let wrong = ObservedSession(
            key: key, pid: 4242, processStartTimeMicros: 100,
            cwd: "/fixture/project", workspaceRoot: "/fixture/project", startedAt: at,
            phase: .modelCallInFlight, phaseAt: at,
            transcriptAdvancedAt: at, transcriptSize: 100, basis: .structural)
        let scan = LocalSourceScanner.diff(
            previous: .empty,
            results: [("grok", ScanResult(sessions: [wrong], rosterReadable: true))],
            knownKeys: Set([key.storageKey, other.storageKey]), endedKeys: [],
            now: at.addingTimeInterval(30))
        XCTAssertFalse(scan.events.isEmpty)
        XCTAssertTrue(scan.events.contains { $0.observation.processStartTimeMicros == 100 })
        for event in scan.events { await store.apply(event) }
        let driver = LifecycleDriver(
            probe: Probe(live: identities),
            snapshot: { SessionSnapshotBuilder.snapshots(from: await store.snapshot()) },
            apply: { await store.apply($0) })
        for seconds in stride(from: 30, through: 450, by: 30) {
            await driver.tick(now: at.addingTimeInterval(Double(seconds)))
            let state = await store.snapshot()
            for (sessionKey, identity) in zip([key, other], identities) {
                let record = try XCTUnwrap(state.sessions[sessionKey.storageKey])
                XCTAssertEqual(record.identity.process, identity)
                XCTAssertEqual(record.evidence.liveness.assessment, .live)
                XCTAssertEqual(record.evidence.metadata.processTree, [identity.pid])
            }
        }
    }
}
