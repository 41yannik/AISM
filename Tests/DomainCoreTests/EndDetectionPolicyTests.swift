import XCTest
@testable import DomainCore

final class EndDetectionPolicyTests: XCTestCase {

    func testEndDetectionPolicyDefaults() {
        let p = ProjectionPolicy()
        XCTAssertEqual(p.processMissingToStale, 60)
        XCTAssertEqual(p.staleToEndedByReconciliation, 5 * 60)
        XCTAssertEqual(p.processMissingHideAfter, 90)
        XCTAssertEqual(p.unverifiableStaleToEnded, 4 * 60 * 60)
        XCTAssertEqual(p.unverifiableStaleHideAfter, 30 * 60)
        XCTAssertEqual(p.finishedRestAfter, 10 * 60)
        XCTAssertEqual(p.finishedInactiveAfter, 15 * 60)
        XCTAssertEqual(p.finishedHideAfter, 60 * 60)
    }

    func testProjectSurfacesProcessMissingStaleReasonAndSince() {
        let since = Date(timeIntervalSince1970: 1_000_000)
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        let record = SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(
                    assessment: .staleSuspected(reason: .processMissing, since: since),
                    source: .system,
                    observedAt: since),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/p", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: since, closedAt: nil)),
            history: BoundedEventHistory(entries: []))

        let effective = SessionProjector.project(
            record, now: since.addingTimeInterval(10))
        XCTAssertEqual(effective.lifecycle, .stale)
        XCTAssertEqual(effective.staleReason, .processMissing)
        XCTAssertEqual(effective.staleSince, since)

        let legacy = SessionProjector.projectLegacy(
            record, now: since.addingTimeInterval(10))
        XCTAssertEqual(legacy.lifecycle, .stale)
        XCTAssertEqual(legacy.staleReason, .processMissing)
        XCTAssertEqual(legacy.staleSince, since)
    }

    func testProjectClearsStaleFieldsWhenLive() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        let record = SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: nil,
                liveness: LivenessEvidence(
                    assessment: .live, source: .hook, observedAt: now),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/p", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: now, closedAt: nil)),
            history: BoundedEventHistory(entries: []))

        let effective = SessionProjector.project(record, now: now)
        XCTAssertNil(effective.staleReason)
        XCTAssertNil(effective.staleSince)
    }
}
