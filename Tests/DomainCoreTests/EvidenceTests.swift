import XCTest
@testable import DomainCore

final class EvidenceTests: XCTestCase {

    let base = Date(timeIntervalSince1970: 1000)

    func record() -> SessionRecordV2 {
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        return SessionRecordV2(
            identity: SessionIdentity(key: key, process: ProcessIdentity(pid: 42, startTimeMicros: 999)),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working, source: .hook, confidence: .exact,
                    observedAt: base, activitySince: base, ingestSequence: 7, terminal: false),
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: base),
                attention: AttentionEvidence(state: .seen, source: .ui, observedAt: base),
                windowBinding: WindowBindingEvidence(
                    resolution: .unbound, source: .ax, evaluatedAt: base, expiresAt: base.addingTimeInterval(30)),
                metadata: MetadataEvidence(
                    cwd: "/tmp/p", tty: nil, parentPID: 42, processTree: [42],
                    lastObservedAt: base, closedAt: nil)),
            history: BoundedEventHistory(entries: []))
    }

    func testCodableRoundTripDropsProcessLocalWindowBinding() throws {
        let original = record()
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let data = try encoder.encode(original)
        let decoded = try decoder.decode(SessionRecordV2.self, from: data)
        var expected = original
        expected.evidence.windowBinding = nil
        XCTAssertEqual(decoded, expected)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("windowBinding"))
    }

    /// `pendingToolNames` was added to `ProviderStatusEvidence` on 2026-08-06
    /// (`4d9669f`) as a non-optional stored property with no custom decoder.
    /// Every session persisted before that date, in every schema version,
    /// lacks the key — and with the synthesized `Decodable` conformance that
    /// shipped, decoding ANY session missing it fails the *entire* top-level
    /// `MonitorState` decode, which is how "one old session in the file"
    /// became "the whole file is corrupt" for real users (five real
    /// quarantines between 2026-07-26 and 2026-08-10, four of them this exact
    /// cause, confirmed against the actual quarantined files). This fixture is
    /// the real shape: every other field present, `pendingToolNames` absent.
    func testProviderStatusDecodesWithoutPendingToolNames() throws {
        let json = Data(
            """
            {
              "activity": {"working": {}},
              "source": "hook",
              "confidence": "exact",
              "observedAt": "2026-08-01T10:00:00Z",
              "activitySince": "2026-08-01T10:00:00Z",
              "ingestSequence": 7,
              "terminal": false
            }
            """.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(ProviderStatusEvidence.self, from: json)
        XCTAssertEqual(decoded.activity, .working)
        XCTAssertEqual(decoded.ingestSequence, 7)
        XCTAssertEqual(
            decoded.pendingToolNames, [],
            "an absent key must default to empty, not fail the decode")
    }

    /// The round trip still carries real tool names when they are present, so
    /// the lenient decode did not turn into "always empty".
    func testProviderStatusRoundTripsPendingToolNamesWhenPresent() throws {
        let original = ProviderStatusEvidence(
            activity: .needsInput(.permission), source: .hook, confidence: .exact,
            observedAt: base, activitySince: base, ingestSequence: 3, terminal: false,
            pendingToolNames: ["Bash", "Read"])
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(
            ProviderStatusEvidence.self, from: try encoder.encode(original))
        XCTAssertEqual(decoded, original)
    }

    func testLivenessAssessmentCodableAllCases() throws {
        let cases: [LivenessAssessment] = [
            .live,
            .staleSuspected(reason: .wake, since: base),
            .staleSuspected(reason: .processMissing, since: base),
            .staleSuspected(reason: .recovery, since: base),
            .ended(reason: .sessionEnd, at: base),
            .ended(reason: .reconciliation, at: base),
        ]
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        for value in cases {
            let decoded = try decoder.decode(LivenessAssessment.self, from: encoder.encode(value))
            XCTAssertEqual(decoded, value)
        }
    }

    func testLivenessEvidenceWithoutTheProbeFieldStillDecodes() throws {
        let json = """
            {"assessment":{"live":{}},"source":"hook","observedAt":"2026-09-26T00:00:00Z"}
            """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LivenessEvidence.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.assessment, .live)
        XCTAssertNil(decoded.processUnconfirmedSince)
    }

    func testHistoryAppendCapsAt32() {
        var history = BoundedEventHistory(entries: [])
        for index in 0..<40 {
            history.append(
                HistoryEntry(
                    at: base.addingTimeInterval(TimeInterval(index)), kind: "stop", source: .hook))
        }
        XCTAssertEqual(history.entries.count, 32)
        // Oldest entries fall out first.
        XCTAssertEqual(history.entries.first?.at, base.addingTimeInterval(8))
        XCTAssertEqual(history.entries.last?.at, base.addingTimeInterval(39))
    }

    func testWindowResolutionCodableAllCases() throws {
        let fingerprint = WindowFingerprint(
            hostBundleID: "com.todesktop.230313mzl4w4u92",
            windowToken: WindowToken(rawValue: "test:12"),
            workspaceToken: "repo:abc123", capturedAt: base)
        let cases: [WindowResolution] = [
            .unbound,
            .unique(candidate: fingerprint, score: 85, reasons: [.processIdentityMatch, .cwdWorktreeMatch]),
            .ambiguous(candidates: [
                RankedCandidate(
                    fingerprint: fingerprint, score: 40,
                    reasons: [.projectNameMatch])
            ]),
            .unavailable(reason: .axDenied),
            .stale(lastKnown: fingerprint),
        ]
        let encoder = JSONEncoder(); encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        for value in cases {
            let decoded = try decoder.decode(WindowResolution.self, from: encoder.encode(value))
            XCTAssertEqual(decoded, value)
        }
    }

    func testLegacyWindowNumberDecodesToNonResolvableToken() throws {
        let json = Data(
            #"{"hostBundleID":"com.cursor.Cursor","windowNumber":12,"workspaceToken":null,"capturedAt":"1970-01-02T00:00:00Z"}"#.utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        let fingerprint = try decoder.decode(WindowFingerprint.self, from: json)

        XCTAssertEqual(fingerprint.windowToken, WindowToken(rawValue: "legacy:12"))
        let encoded = try JSONEncoder().encode(fingerprint)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["windowNumber"])
        XCTAssertNotNil(object["windowToken"])
    }

    func testEffectiveSessionCarriesProjectName() {
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        let effective = EffectiveSession(
            key: key, cwd: "/tmp/my-project", tty: nil, parentPID: nil, processTree: [],
            activity: .idle, attention: .seen, confidence: .unknown, lifecycle: .live,
            activityChangedAt: base, lastObservedAt: base, closedAt: nil)
        XCTAssertEqual(effective.projectName, "my-project")
    }
}
