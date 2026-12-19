import DomainCore
import XCTest
@testable import SessionSourceKit

final class CodexQuietRolloutTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 3_000_000)
    private let key = SessionKey(provider: "codex", providerSessionID: "synthetic-rollout")

    @discardableResult
    private func scan(
        state: inout MonitorState, ledger: inout ObservationLedger, at date: Date,
        hasHolder: Bool, first: Bool = false
    ) -> [SessionEvent] {
        let session = ObservedSession(
            key: key, pid: hasHolder ? 4242 : nil, processStartTimeMicros: hasHolder ? 999_000 : nil,
            cwd: "/synthetic", workspaceRoot: "/synthetic", startedAt: base,
            phase: first ? .modelCallInFlight : .indeterminate, phaseAt: base,
            transcriptAdvancedAt: base, transcriptSize: 100, basis: first ? .structural : .unchanged)
        let output = LocalSourceScanner.diff(
            previous: ledger,
            results: [("codex", ScanResult(sessions: [session], rosterReadable: true))],
            knownKeys: Set(state.sessions.keys), endedKeys: [], now: date)
        ledger = output.ledger
        for event in output.events { state = Reducer.reduce(state, event) }
        return output.events
    }

    private func projections(_ state: MonitorState, at date: Date) throws -> [EffectiveSession] {
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        return [SessionProjector.project(record, now: date), SessionProjector.projectLegacy(record, now: date)]
    }

    func testVerifiedOpenQuietRolloutStaysVisibleButUnknownPastExpiryHideWindow() throws {
        var state = MonitorState.empty
        var ledger = ObservationLedger.empty
        scan(state: &state, ledger: &ledger, at: base, hasHolder: true, first: true)
        // Every scan re-verifies ownership, but not a single transcript byte changes.
        for minute in 1...31 {
            scan(state: &state, ledger: &ledger, at: base.addingTimeInterval(Double(minute) * 60), hasHolder: true)
        }
        let now = base.addingTimeInterval(31 * 60)
        XCTAssertEqual(state.sessions[key.storageKey]?.evidence.providerStatus?.observedAt, base)
        for session in try projections(state, at: now) {
            XCTAssertEqual(session.activity, .unknown)
            XCTAssertEqual(session.confidence, .unknown)
            XCTAssertTrue(SessionSort.shouldPresent(session, now: now))
        }
    }

    func testMissingHolderStopsTheExpiryExemptionEvenIfProcessProbeStillConfirms() throws {
        var state = MonitorState.empty
        var ledger = ObservationLedger.empty
        scan(state: &state, ledger: &ledger, at: base, hasHolder: true, first: true)
        let lastProof = base.addingTimeInterval(31 * 60)
        scan(state: &state, ledger: &ledger, at: lastProof, hasHolder: true)
        let now = lastProof.addingTimeInterval(91)
        scan(state: &state, ledger: &ledger, at: now, hasHolder: false)
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "process-still-alive", schemaVersion: 1, source: .system,
                observedAt: now, receivedAt: now,
                observation: SessionObservation(key: key), kind: .livenessConfirmed))
        for session in try projections(state, at: now) {
            XCTAssertEqual(session.activity, .unknown)
            XCTAssertFalse(SessionSort.shouldPresent(session, now: now))
        }
    }

    func testEstablishedProcessMissingIsNotRevivedByAnOldWorkingRollout() throws {
        var state = MonitorState.empty
        var ledger = ObservationLedger.empty
        scan(state: &state, ledger: &ledger, at: base, hasHolder: true, first: true)
        let lastProof = base.addingTimeInterval(31 * 60)
        scan(state: &state, ledger: &ledger, at: lastProof, hasHolder: true)
        let missingAt = lastProof.addingTimeInterval(1)
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "process-missing", schemaVersion: 1, source: .system,
                observedAt: missingAt, receivedAt: missingAt,
                observation: SessionObservation(key: key), kind: .processMissing))
        let hideAt = missingAt.addingTimeInterval(91)
        scan(state: &state, ledger: &ledger, at: hideAt, hasHolder: true)
        for session in try projections(state, at: hideAt) {
            XCTAssertEqual(session.staleReason, .processMissing)
            XCTAssertFalse(SessionSort.shouldPresent(session, now: hideAt))
        }
    }

    func testUnboundQuietRolloutNeverEarnsPresenceEvidence() throws {
        var state = MonitorState.empty
        var ledger = ObservationLedger.empty
        scan(state: &state, ledger: &ledger, at: base, hasHolder: false, first: true)
        let now = base.addingTimeInterval(31 * 60)
        let events = scan(state: &state, ledger: &ledger, at: now, hasHolder: false)
        XCTAssertFalse(events.contains { $0.sensorID == .verifiedOpenRollout })
        for session in try projections(state, at: now) {
            XCTAssertEqual(session.activity, .unknown)
            XCTAssertFalse(SessionSort.shouldPresent(session, now: now))
        }
    }

    func testDelayedPresenceCannotQualifyAReplacementProcessGeneration() throws {
        var state = MonitorState.empty
        var ledger = ObservationLedger.empty
        scan(state: &state, ledger: &ledger, at: base, hasHolder: true, first: true)
        let proofAt = base.addingTimeInterval(31 * 60)
        var proof = try XCTUnwrap(
            scan(state: &state, ledger: &ledger, at: proofAt, hasHolder: true)
                .first { $0.sensorID == .verifiedOpenRollout })
        let rebindAt = proofAt.addingTimeInterval(1)
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "rebind", schemaVersion: 1, source: .hook,
                observedAt: rebindAt, receivedAt: rebindAt,
                observation: SessionObservation(
                    key: key, parentPID: 4242, processTree: [4242], processStartTimeMicros: 999_001),
                kind: .metadataOnly))
        XCTAssertNil(state.sessions[key.storageKey]?.verifiedOpenRolloutAt)
        proof.eventID = "delayed-open-rollout"
        proof.observedAt = rebindAt.addingTimeInterval(1)
        proof.receivedAt = proof.observedAt
        XCTAssertEqual(Reducer.reduce(state, proof), state)
    }

    func testPresenceOnlyMarkerDoesNotAdvanceLivenessOrDefeatDelayedSessionEnd() throws {
        var state = MonitorState.empty
        var ledger = ObservationLedger.empty
        scan(state: &state, ledger: &ledger, at: base, hasHolder: true, first: true)
        let proofAt = base.addingTimeInterval(31 * 60)
        scan(state: &state, ledger: &ledger, at: proofAt, hasHolder: true)
        let record = try XCTUnwrap(state.sessions[key.storageKey])
        XCTAssertEqual(record.evidence.liveness.observedAt, base)
        XCTAssertEqual(record.identity.processEvidence?.observedAt, base)
        XCTAssertEqual(record.evidence.metadata.lastObservedAt, base)
        XCTAssertEqual(record.verifiedOpenRolloutAt, proofAt)

        let endAt = proofAt.addingTimeInterval(-1)
        state = Reducer.reduce(
            state,
            SessionEvent(
                eventID: "delayed-end", schemaVersion: 1, source: .hook,
                observedAt: endAt, receivedAt: proofAt,
                observation: SessionObservation(key: key), kind: .sessionEnd))
        for session in try projections(state, at: proofAt) {
            XCTAssertEqual(session.lifecycle, .closed)
            XCTAssertFalse(SessionSort.shouldPresent(session, now: proofAt))
        }
    }

}
