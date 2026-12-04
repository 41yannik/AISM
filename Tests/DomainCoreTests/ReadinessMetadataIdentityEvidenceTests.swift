import XCTest
@testable import DomainCore

final class ReadinessMetadataIdentityEvidenceTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)
    private let key = SessionKey(provider: "grok", providerSessionID: "fixture-session")

    private func event(source: EventSource, offset: Double, start: Int64, kind: EventKind) -> SessionEvent {
        SessionEvent(
            eventID: "\(source)-\(offset)-\(start)", schemaVersion: 1, source: source,
            observedAt: base.addingTimeInterval(offset), receivedAt: base.addingTimeInterval(100),
            observation: SessionObservation(
                key: key, parentPID: 4242,
                processTree: [4242], processStartTimeMicros: start), kind: kind)
    }

    func testRF02OlderLocalMetadataCannotReplaceFreshHookProcessIdentity() throws {
        let initial = Reducer.reduce(
            .empty,
            event(source: .hook, offset: 20, start: 200, kind: .userPromptSubmit))
        let after = Reducer.reduce(
            initial,
            event(source: .localStore, offset: 10, start: 100, kind: .metadataOnly))
        let record = try XCTUnwrap(after.sessions[key.storageKey])
        XCTAssertEqual(
            record.evidence.providerStatus?.activity, .working,
            "status remains protected while identity is independently overwritten")
        XCTAssertEqual(record.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 200))
    }

    func testRF02MetadataWithoutIdentityCannotEraseTheKnownProcess() throws {
        let initial = Reducer.reduce(
            .empty,
            event(source: .hook, offset: 20, start: 200, kind: .userPromptSubmit))
        let metadata = SessionEvent(
            eventID: "no-process", schemaVersion: 1, source: .localStore,
            observedAt: base.addingTimeInterval(30), receivedAt: base.addingTimeInterval(30),
            observation: SessionObservation(key: key),
            kind: .metadataOnly)
        XCTAssertEqual(
            Reducer.reduce(initial, metadata).sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 200))
    }

    func testRF02NewerWeakMetadataCannotReplaceExactIdentityOrAncestry() throws {
        var hook = event(source: .hook, offset: 20, start: 200, kind: .userPromptSubmit)
        hook.observation.processTree = [4242, 300, 1]
        hook.observation.tty = "/dev/fixture-original"
        var weak = event(source: .localStore, offset: 30, start: 100, kind: .metadataOnly)
        weak.observation.processTree = [999, 888, 777, 1]
        weak.observation.tty = "/dev/fixture-foreign"
        weak.observation.parentPID = 999
        let state = Reducer.reduce(Reducer.reduce(.empty, hook), weak)
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(record.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 200))
        XCTAssertEqual(record.evidence.metadata.processTree, [4242, 300, 1])
        XCTAssertEqual(record.evidence.metadata.parentPID, 4242)
        XCTAssertEqual(record.evidence.metadata.tty, "/dev/fixture-original")
        XCTAssertEqual(record.identity.processEvidence?.observedAt, base.addingTimeInterval(20))
    }

    func testRF02MetadataOnlyEvidenceHasItsOwnClock() throws {
        let first = event(source: .localStore, offset: 20, start: 200, kind: .metadataOnly)
        let stale = event(source: .localStore, offset: 10, start: 100, kind: .metadataOnly)
        let record = try XCTUnwrap(
            Reducer.reduce(Reducer.reduce(.empty, first), stale)
                .sessions[key.storageKey])
        XCTAssertNil(record.evidence.providerStatus)
        XCTAssertEqual(record.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 200))
    }

    func testRF02EqualTimestampUsesAuthorityThenLaterAppliedClaim() throws {
        var state = Reducer.reduce(
            .empty,
            event(source: .localStore, offset: 20, start: 100, kind: .metadataOnly))
        state = Reducer.reduce(
            state,
            event(source: .hook, offset: 20, start: 200, kind: .metadataOnly))
        state = Reducer.reduce(
            state,
            event(source: .hook, offset: 20, start: 300, kind: .metadataOnly))
        state = Reducer.reduce(
            state,
            event(source: .localStore, offset: 20, start: 400, kind: .metadataOnly))
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(record.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 300))
        XCTAssertEqual(record.identity.processEvidence?.ingestSequence, 3)
        XCTAssertEqual(record.identity.processEvidence?.confidence, .exact)
    }

    func testRF02OlderStrongerClaimCannotRewindNewerIdentity() {
        let first = event(source: .localStore, offset: 20, start: 200, kind: .metadataOnly)
        let older = event(source: .hook, offset: 10, start: 100, kind: .metadataOnly)
        XCTAssertEqual(
            Reducer.reduce(Reducer.reduce(.empty, first), older)
                .sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 200))
    }

    func testRF02ReplacementClearsPreviousGenerationNavigationMetadata() throws {
        var first = event(source: .hook, offset: 20, start: 100, kind: .userPromptSubmit)
        first.observation.processTree = [4242, 300, 1]
        first.observation.tty = "/dev/fixture-old"
        let next = event(source: .hook, offset: 30, start: 200, kind: .userPromptSubmit)
        let record = try XCTUnwrap(
            Reducer.reduce(Reducer.reduce(.empty, first), next)
                .sessions[key.storageKey])
        XCTAssertEqual(record.identity.process, ProcessIdentity(pid: 4242, startTimeMicros: 200))
        XCTAssertEqual(record.evidence.metadata.processTree, [4242])
        XCTAssertNil(record.evidence.metadata.tty)
    }

    func testRF02EndedIdentityRequiresFreshExactSessionStart() throws {
        var state = Reducer.reduce(
            .empty,
            event(source: .hook, offset: 20, start: 100, kind: .sessionEnd))
        state = Reducer.reduce(
            state,
            event(source: .hook, offset: 30, start: 200, kind: .metadataOnly))
        state = Reducer.reduce(
            state,
            event(source: .localStore, offset: 40, start: 300, kind: .sessionStart))
        XCTAssertEqual(
            state.sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 100))
        state = Reducer.reduce(
            state,
            event(source: .hook, offset: 50, start: 400, kind: .sessionStart))
        XCTAssertEqual(
            state.sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 400))
    }

    func testRF02WeakSameIdentityCannotAdvanceExactOrderingClock() {
        var state = Reducer.reduce(
            .empty,
            event(source: .hook, offset: 20, start: 100, kind: .metadataOnly))
        state = Reducer.reduce(
            state,
            event(source: .localStore, offset: 100, start: 100, kind: .metadataOnly))
        state = Reducer.reduce(
            state,
            event(source: .hook, offset: 30, start: 200, kind: .metadataOnly))
        XCTAssertEqual(
            state.sessions[key.storageKey]?.identity.process,
            ProcessIdentity(pid: 4242, startTimeMicros: 200))
    }

    func testRF02PresenceSourcesCannotWriteOrAdvanceProcessOwnership() throws {
        for source in [EventSource.system, .ax, .ui] {
            let first = event(source: .localStore, offset: 20, start: 200, kind: .metadataOnly)
            let initial = Reducer.reduce(.empty, first)
            let presence = event(source: source, offset: 30, start: 100, kind: .metadataOnly)
            let after = Reducer.reduce(initial, presence)
            XCTAssertEqual(
                after.sessions[key.storageKey]?.identity,
                initial.sessions[key.storageKey]?.identity)
            let unbound = try XCTUnwrap(Reducer.reduce(.empty, presence).sessions[key.storageKey])
            XCTAssertNil(unbound.identity.process)
            XCTAssertNil(unbound.evidence.metadata.parentPID)
            XCTAssertTrue(unbound.evidence.metadata.processTree.isEmpty)
        }
    }

    func testRF02LegacyReopenMustBeFreshAgainstBothRetainedClocks() throws {
        for (metadataOffset, endOffset) in [(30.0, 20.0), (20.0, 30.0)] {
            var state = Reducer.reduce(
                .empty,
                event(source: .hook, offset: 10, start: 100, kind: .sessionStart))
            state.sessions[key.storageKey]?.identity.processEvidence = nil
            state.sessions[key.storageKey]?.evidence.metadata.lastObservedAt = base.addingTimeInterval(metadataOffset)
            state.sessions[key.storageKey]?.evidence.liveness = LivenessEvidence(
                assessment: .ended(reason: .sessionEnd, at: base.addingTimeInterval(endOffset)),
                source: .hook, observedAt: base.addingTimeInterval(endOffset))
            let partlyLate = event(source: .hook, offset: 25, start: 200, kind: .sessionStart)
            XCTAssertEqual(
                Reducer.reduce(state, partlyLate).sessions[key.storageKey]?.identity.process,
                ProcessIdentity(pid: 4242, startTimeMicros: 100))
            let fresh = event(source: .hook, offset: 35, start: 300, kind: .sessionStart)
            XCTAssertEqual(
                Reducer.reduce(state, fresh).sessions[key.storageKey]?.identity.process,
                ProcessIdentity(pid: 4242, startTimeMicros: 300))
        }
    }
}
