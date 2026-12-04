import XCTest
import DomainCore
@testable import Persistence

final class MigrationTests: XCTestCase {

    private func v2State() -> MonitorState {
        let at = Date(timeIntervalSince1970: 1_000_000)
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        let record = SessionRecordV2(
            identity: SessionIdentity(key: key, process: nil),
            evidence: SessionEvidence(
                providerStatus: ProviderStatusEvidence(
                    activity: .working, source: .hook, confidence: .exact,
                    observedAt: at, activitySince: at, ingestSequence: 1, terminal: false
                ),
                liveness: LivenessEvidence(assessment: .live, source: .hook, observedAt: at),
                attention: nil,
                windowBinding: nil,
                metadata: MetadataEvidence(
                    cwd: "/tmp/proj", tty: nil, parentPID: nil,
                    processTree: [], lastObservedAt: at, closedAt: nil
                )
            ),
            history: BoundedEventHistory(entries: [])
        )
        return MonitorState(
            schemaVersion: 2,
            sessions: [key.storageKey: record],
            recentEventIDs: [],
            appliedSequence: 1
        )
    }

    private func encode(_ state: MonitorState) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(state)
    }

    /// Verbatim v1 fixture (shape of the pre-Phase-C Session/MonitorState).
    func v1JSON(
        lifecycle: String = "live", confidence: String = "exact",
        attention: String = "unseen", closedAt: String? = nil
    ) -> Data {
        let closedAtLine = closedAt.map { "\"closedAt\": \"\($0)\"," } ?? ""
        return Data(
            """
            {
              "schemaVersion": 1,
              "recentEventIDs": ["e1"],
              "sessions": {
                "claude-code#s1": {
                  "key": {"provider": "claude-code", "providerSessionID": "s1"},
                  "cwd": "/tmp/proj",
                  "processTree": [42],
                  "parentPID": 42,
                  "activity": {"working": {}},
                  "attention": "\(attention)",
                  "confidence": "\(confidence)",
                  "lifecycle": "\(lifecycle)",
                  \(closedAtLine)
                  "activityChangedAt": "2026-07-20T10:00:00Z",
                  "lastObservedAt": "2026-07-20T10:00:05Z"
                }
              }
            }
            """.utf8)
    }

    func testMigratesLiveExactSessionToHookEvidence() throws {
        guard case .ok(let state) = StateMigrator.migrate(data: v1JSON()) else {
            return XCTFail("expected ok")
        }
        XCTAssertEqual(state.schemaVersion, MonitorState.currentSchemaVersion)
        let record = try XCTUnwrap(state.sessions["claude-code#s1"])
        XCTAssertEqual(record.identity.key.storageKey, "claude-code#s1")
        XCTAssertNil(record.identity.process, "process identity is not reconstructable")
        XCTAssertNil(record.evidence.windowBinding)
        XCTAssertTrue(record.history.entries.isEmpty)
        let status = try XCTUnwrap(record.evidence.providerStatus)
        XCTAssertEqual(status.activity, .working)
        XCTAssertEqual(status.source, .hook)  // v1 exact came from hooks
        XCTAssertEqual(status.confidence, .exact)
        XCTAssertEqual(record.evidence.attention?.state, .unseen)
        XCTAssertEqual(record.evidence.liveness.assessment, .live)
        XCTAssertEqual(state.recentEventIDs, ["e1"])
    }

    func testMigratesNonExactConfidenceConservatively() throws {
        guard case .ok(let state) = StateMigrator.migrate(data: v1JSON(confidence: "heuristic")) else {
            return XCTFail("expected ok")
        }
        let status = try XCTUnwrap(state.sessions["claude-code#s1"]?.evidence.providerStatus)
        XCTAssertEqual(status.source, .system)
        XCTAssertEqual(status.confidence, .heuristic)
    }

    func testMigratesStaleToRecoverySuspectAndClosedToEnded() throws {
        guard case .ok(let stale) = StateMigrator.migrate(data: v1JSON(lifecycle: "stale")) else {
            return XCTFail("expected ok")
        }
        guard
            case .staleSuspected(let reason, _) =
                stale.sessions["claude-code#s1"]!.evidence.liveness.assessment
        else {
            return XCTFail("expected staleSuspected")
        }
        XCTAssertEqual(reason, .recovery)

        guard
            case .ok(let closed) = StateMigrator.migrate(
                data: v1JSON(lifecycle: "closed", closedAt: "2026-07-20T11:00:00Z"))
        else {
            return XCTFail("expected ok")
        }
        guard
            case .ended(let endReason, _) =
                closed.sessions["claude-code#s1"]!.evidence.liveness.assessment
        else {
            return XCTFail("expected ended")
        }
        XCTAssertEqual(endReason, .sessionEnd)
    }

    /// `backgroundActivityAt` (2026-08-15) is additive: a v4 file written
    /// before it existed must load with the field absent, and a file written
    /// with it must round-trip the value.
    func testV4FileFromBeforeBackgroundActivityExistedStillLoads() throws {
        var state = v2State()
        state.schemaVersion = 4
        var object = try XCTUnwrap(
            try JSONSerialization.jsonObject(
                with: encode(state)) as? [String: Any])
        var sessions = try XCTUnwrap(object["sessions"] as? [String: Any])
        var record = try XCTUnwrap(sessions["claude-code#s1"] as? [String: Any])
        var evidence = try XCTUnwrap(record["evidence"] as? [String: Any])
        var metadata = try XCTUnwrap(evidence["metadata"] as? [String: Any])
        XCTAssertNil(metadata["backgroundActivityAt"], "absent field is never written")
        metadata.removeValue(forKey: "backgroundActivityAt")
        evidence["metadata"] = metadata
        record["evidence"] = evidence
        sessions["claude-code#s1"] = record
        object["sessions"] = sessions
        let data = try JSONSerialization.data(withJSONObject: object)

        guard case .ok(let loaded) = StateMigrator.migrate(data: data) else {
            return XCTFail("expected ok")
        }
        XCTAssertNil(
            loaded.sessions["claude-code#s1"]?
                .evidence.metadata.backgroundActivityAt)
    }

    func testBackgroundActivityRoundTripsThroughTheStateFile() throws {
        var state = v2State()
        state.schemaVersion = MonitorState.currentSchemaVersion
        let stamp = Date(timeIntervalSince1970: 1_000_500)
        state.sessions["claude-code#s1"]?.evidence.metadata.backgroundActivityAt = stamp

        guard case .ok(let loaded) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("expected ok")
        }
        XCTAssertEqual(
            loaded.sessions["claude-code#s1"]?.evidence.metadata.backgroundActivityAt
                .map { $0.timeIntervalSince1970.rounded() },
            stamp.timeIntervalSince1970.rounded())
    }

    /// The unverified background completion fact is additive and optional:
    /// a v6 file written before it existed loads with it absent, no schema
    /// bump and no migration step.
    func testV6FileFromBeforeUnverifiedBackgroundCompletionStillLoads() throws {
        var state = v2State()
        state.schemaVersion = 6
        XCTAssertEqual(MonitorState.currentSchemaVersion, 6, "the fact needs no schema bump")
        var object = try XCTUnwrap(
            try JSONSerialization.jsonObject(
                with: encode(state)) as? [String: Any])
        var sessions = try XCTUnwrap(object["sessions"] as? [String: Any])
        var record = try XCTUnwrap(sessions["claude-code#s1"] as? [String: Any])
        var evidence = try XCTUnwrap(record["evidence"] as? [String: Any])
        var metadata = try XCTUnwrap(evidence["metadata"] as? [String: Any])
        XCTAssertNil(
            metadata["backgroundCompletionUnverifiedAt"],
            "an absent fact is never written")
        metadata.removeValue(forKey: "backgroundCompletionUnverifiedAt")
        evidence["metadata"] = metadata
        record["evidence"] = evidence
        sessions["claude-code#s1"] = record
        object["sessions"] = sessions
        let data = try JSONSerialization.data(withJSONObject: object)

        guard case .ok(let loaded) = StateMigrator.migrate(data: data) else {
            return XCTFail("expected ok")
        }
        XCTAssertNil(
            loaded.sessions["claude-code#s1"]?
                .evidence.metadata.backgroundCompletionUnverifiedAt)
    }

    /// P0 row "restart": the fact survives a relaunch, so the reloaded
    /// session still qualifies its finish instead of reading as a plain one.
    func testUnverifiedBackgroundCompletionSurvivesARestart() throws {
        let key = SessionKey(provider: "claude-code", providerSessionID: "s1")
        let at = Date(timeIntervalSince1970: 1_000_000)
        func event(_ kind: EventKind, _ source: EventSource, _ offset: TimeInterval) -> SessionEvent {
            SessionEvent(
                eventID: UUID().uuidString, schemaVersion: 1, source: source,
                observedAt: at.addingTimeInterval(offset),
                receivedAt: at.addingTimeInterval(offset),
                observation: SessionObservation(key: key, cwd: "/tmp/proj"), kind: kind)
        }
        let state = [
            event(.sessionStart, .hook, 0),
            event(.stop(windowFocused: false), .hook, 10),
            event(.localBackgroundActive, .localStore, 20),
        ]
        .reduce(MonitorState.empty) { Reducer.reduce($0, $1) }
        let fact = try XCTUnwrap(
            state.sessions[key.storageKey]?
                .evidence.metadata.backgroundCompletionUnverifiedAt)

        guard case .ok(let loaded) = StateMigrator.migrate(data: try encode(state)),
            let record = loaded.sessions[key.storageKey]
        else {
            return XCTFail("expected ok")
        }
        XCTAssertEqual(
            record.evidence.metadata.backgroundCompletionUnverifiedAt
                .map { $0.timeIntervalSince1970.rounded() },
            fact.timeIntervalSince1970.rounded())
        let now = at.addingTimeInterval(300)
        let session = SessionProjector.project(record, now: now)
        XCTAssertEqual(session.activity, .turnFinished)
        XCTAssertTrue(SessionSort.isBackgroundCompletionUnverified(session, now: now))
    }

    func testRejectsGarbageAndNewerSchema() {
        XCTAssertEqual(StateMigrator.migrate(data: Data("junk".utf8)), .corrupt)
        let newer = Data(#"{"schemaVersion": 99, "sessions": {}, "recentEventIDs": []}"#.utf8)
        XCTAssertEqual(StateMigrator.migrate(data: newer), .newerSchema(99))
    }

    /// The regression this whole suite exists to pin: a v2 file written before
    /// `pendingToolNames` existed (2026-08-06) must still migrate. Before the
    /// fix, this was not a validation rejection — the top-level `Decodable`
    /// pass failed outright, so `validateAndNormalize` never even ran, and the
    /// quarantine-the-whole-file path fired for every session in the file, not
    /// just the one shape mismatch. Confirmed against four of the five real
    /// `state.corrupt-*.json` files this project has produced since July.
    func testV2FileFromBeforePendingToolNamesExistedStillMigrates() throws {
        let json = Data(
            """
            {
              "schemaVersion": 2,
              "appliedSequence": 3,
              "recentEventIDs": [],
              "sessions": {
                "claude-code#s1": {
                  "identity": {
                    "key": {"provider": "claude-code", "providerSessionID": "s1"},
                    "process": null
                  },
                  "evidence": {
                    "providerStatus": {
                      "activity": {"working": {}},
                      "source": "hook",
                      "confidence": "exact",
                      "observedAt": "2026-08-01T10:00:00Z",
                      "activitySince": "2026-08-01T10:00:00Z",
                      "ingestSequence": 3,
                      "terminal": false
                    },
                    "liveness": {
                      "assessment": {"live": {}},
                      "source": "hook",
                      "observedAt": "2026-08-01T10:00:00Z"
                    },
                    "attention": null,
                    "windowBinding": null,
                    "metadata": {
                      "cwd": "/tmp/proj",
                      "tty": null,
                      "parentPID": null,
                      "processTree": [],
                      "lastObservedAt": "2026-08-01T10:00:00Z",
                      "closedAt": null,
                      "parentLinkConflicted": false
                    }
                  },
                  "history": {"entries": []}
                }
              }
            }
            """.utf8)

        guard case .ok(let state) = StateMigrator.migrate(data: json) else {
            return XCTFail("a pre-pendingToolNames v2 session must not quarantine the file")
        }
        XCTAssertEqual(state.schemaVersion, MonitorState.currentSchemaVersion)
        let status = try XCTUnwrap(state.sessions["claude-code#s1"]?.evidence.providerStatus)
        XCTAssertEqual(status.activity, .working)
        XCTAssertEqual(status.pendingToolNames, [])
    }

    /// A state file written by a newer build that knows an additional evidence
    /// source must still load. Failing here would quarantine the file and make
    /// the user lose every session on a downgrade.
    func testStateFileWithUnknownEventSourceStillLoads() throws {
        var data = String(decoding: try encode(v2State()), as: UTF8.self)
        data = data.replacingOccurrences(of: "\"source\":\"hook\"", with: "\"source\":\"quantum\"")
        data = data.replacingOccurrences(of: "\"source\" : \"hook\"", with: "\"source\" : \"quantum\"")
        XCTAssertTrue(data.contains("quantum"), "fixture did not contain a source field")

        guard case .ok(let state) = StateMigrator.migrate(data: Data(data.utf8)) else {
            return XCTFail("unknown source must not corrupt the state file")
        }
        XCTAssertEqual(state.sessions["claude-code#s1"]?.evidence.liveness.source, .system)
    }

    func testCurrentStateNormalizesBoundedFIFOsAndSequence() throws {
        var state = v2State()
        state.recentEventIDs = RecentEventIndex((0..<600).map { "event-\($0)" })
        let at = Date(timeIntervalSince1970: 1_000_000)
        state.sessions["claude-code#s1"]?.history.entries = (0..<40).map {
            HistoryEntry(at: at, kind: "kind-\($0)", source: .hook)
        }
        state.sessions["claude-code#s1"]?.evidence.providerStatus?.ingestSequence = 7

        guard case .ok(let normalized) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("expected normalized v2")
        }
        XCTAssertEqual(normalized.recentEventIDs.count, MonitorState.maxRecentEventIDs)
        XCTAssertEqual(normalized.recentEventIDs.first, "event-88")
        XCTAssertEqual(normalized.sessions["claude-code#s1"]?.history.entries.count, 32)
        XCTAssertEqual(normalized.sessions["claude-code#s1"]?.history.entries.first?.kind, "kind-8")
        XCTAssertEqual(normalized.appliedSequence, 7)
    }

    func testMigratesV3ParentIDAsHeuristicUntilFreshExactEvidenceArrives() throws {
        var legacy = v2State()
        legacy.schemaVersion = 3
        legacy.sessions["claude-code#s1"]?.evidence.metadata.parentSessionID = "root"
        var object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encode(legacy)) as? [String: Any])
        var sessions = try XCTUnwrap(object["sessions"] as? [String: Any])
        var record = try XCTUnwrap(sessions["claude-code#s1"] as? [String: Any])
        var evidence = try XCTUnwrap(record["evidence"] as? [String: Any])
        var metadata = try XCTUnwrap(evidence["metadata"] as? [String: Any])
        metadata.removeValue(forKey: "parentLink")
        metadata.removeValue(forKey: "parentLinkConflicted")
        metadata["parentSessionID"] = "root"
        evidence["metadata"] = metadata
        record["evidence"] = evidence
        sessions["claude-code#s1"] = record
        object["sessions"] = sessions
        object["schemaVersion"] = 3
        let data = try JSONSerialization.data(withJSONObject: object)

        guard case .ok(let migrated) = StateMigrator.migrate(data: data) else {
            return XCTFail("expected V3 migration")
        }
        let migratedMetadata = try XCTUnwrap(
            migrated.sessions["claude-code#s1"]?.evidence.metadata)
        XCTAssertEqual(migrated.schemaVersion, MonitorState.currentSchemaVersion)
        XCTAssertNil(
            migratedMetadata.parentSessionID,
            "unqualified V3 topology must not aggregate as exact")
        XCTAssertEqual(migratedMetadata.parentLink?.parentSessionID, "root")
        XCTAssertEqual(migratedMetadata.parentLink?.confidence, .heuristic)
    }

    func testV4ParentLinkMigratesIntoV5WithoutInventingModelIdentity() throws {
        var state = v2State()
        state.schemaVersion = 4
        state.sessions["claude-code#s1"]?.evidence.metadata.parentLink = ParentLinkEvidence(
            parentSessionID: "root",
            sensor: SensorID(kind: .nativeHook),
            confidence: .exact,
            observedAt: Date(timeIntervalSince1970: 1_000_001),
            ingestSequence: 2)

        guard case .ok(let decoded) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("expected V4 to V5 migration")
        }
        XCTAssertEqual(decoded.schemaVersion, MonitorState.currentSchemaVersion)
        XCTAssertEqual(
            decoded.sessions["claude-code#s1"]?.evidence.metadata.parentSessionID,
            "root")
        XCTAssertNil(decoded.sessions["claude-code#s1"]?.evidence.metadata.modelIdentity)
        XCTAssertFalse(
            decoded.sessions["claude-code#s1"]?.evidence.metadata.modelIdentityConflicted
                ?? true)
        XCTAssertEqual(decoded.appliedSequence, 2)
    }

    func testCurrentV5ModelIdentityEvidenceRoundTrips() throws {
        var state = v2State()
        state.schemaVersion = MonitorState.currentSchemaVersion
        let at = Date(timeIntervalSince1970: 1_000_001)
        state.sessions["claude-code#s1"]?.evidence.metadata.modelIdentityEvidence =
            ModelIdentityEvidence(
                identity: ModelIdentity(vendorID: "anthropic", modelID: "claude-opus-4"),
                sensor: SensorID(kind: .nativeHook),
                confidence: .exact,
                observedAt: at,
                ingestSequence: 2)

        guard case .ok(let decoded) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("expected V5 round trip")
        }
        XCTAssertEqual(
            decoded.sessions["claude-code#s1"]?.evidence.metadata.modelIdentity,
            ModelIdentity(vendorID: "anthropic", modelID: "claude-opus-4"))
        XCTAssertEqual(decoded.appliedSequence, 2)
    }

    // MARK: V5 model identity, negative cases

    private func modelEvidence(
        vendor: String = "anthropic",
        model: String = "claude-opus-4",
        sensor: SensorID = SensorID(kind: .nativeHook),
        confidence: EvidenceConfidence = .exact,
        observedAt: Date = Date(timeIntervalSince1970: 1_000_001),
        ingestSequence: UInt64 = 2
    ) -> ModelIdentityEvidence {
        ModelIdentityEvidence(
            identity: ModelIdentity(vendorID: vendor, modelID: model),
            sensor: sensor,
            confidence: confidence,
            observedAt: observedAt,
            ingestSequence: ingestSequence)
    }

    private func stateWithModelEvidence(
        _ evidence: ModelIdentityEvidence?,
        conflict: ModelIdentityConflictEvidence? = nil
    ) -> MonitorState {
        var state = v2State()
        state.schemaVersion = MonitorState.currentSchemaVersion
        state.sessions["claude-code#s1"]?.evidence.metadata.modelIdentityEvidence = evidence
        state.sessions["claude-code#s1"]?.evidence.metadata.modelIdentityConflict = conflict
        return state
    }

    /// The rule this file pins: the model a session talked to is metadata. An
    /// unusable label costs the label, never the session — the same trade
    /// `HookEventMapper` makes at the relay boundary. Dropping the session
    /// would throw away correct liveness, attention and history over a field
    /// nothing else depends on.
    private func assertSanitized(
        _ state: MonitorState,
        because reason: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("expected a sanitizing repair: \(reason)", file: file, line: line)
        }
        XCTAssertTrue(dropped.isEmpty, reason, file: file, line: line)
        XCTAssertEqual(sanitized, ["claude-code#s1"], reason, file: file, line: line)
        let session = repaired.sessions["claude-code#s1"]
        XCTAssertNotNil(session, reason, file: file, line: line)
        XCTAssertNil(session?.evidence.metadata.modelIdentity, reason, file: file, line: line)
        XCTAssertFalse(
            session?.evidence.metadata.modelIdentityConflicted ?? true,
            reason, file: file, line: line)
        // The discarded claim must not move the file's applied sequence: that
        // would let a rejected value still order future events.
        XCTAssertEqual(repaired.appliedSequence, 1, reason, file: file, line: line)
        // Everything the session actually is survives untouched.
        XCTAssertEqual(session?.evidence.metadata.cwd, "/tmp/proj", reason, file: file, line: line)
        XCTAssertEqual(
            session?.evidence.providerStatus?.activity, .working, reason, file: file, line: line)
    }

    func testHeuristicModelEvidenceIsSanitizedNotDropped() throws {
        try assertSanitized(
            stateWithModelEvidence(modelEvidence(confidence: .heuristic)),
            because: "only an exact claim may name a model")
    }

    func testModelEvidenceWithAnEmptySensorInstanceIsSanitized() throws {
        try assertSanitized(
            stateWithModelEvidence(
                modelEvidence(
                    sensor: SensorID(kind: .openTelemetry, instance: ""))),
            because: "an unattributable claim proves nothing")
    }

    func testModelEvidenceWithAnOversizedSensorInstanceIsSanitized() throws {
        try assertSanitized(
            stateWithModelEvidence(
                modelEvidence(
                    sensor: SensorID(
                        kind: .openTelemetry,
                        instance: String(repeating: "x", count: StateMigrator.maxIdentityBytes + 1)))),
            because: "sensor instances are bounded")
    }

    func testModelEvidenceWithAnOverflowedSequenceIsSanitized() throws {
        try assertSanitized(
            stateWithModelEvidence(modelEvidence(ingestSequence: UInt64.max)),
            because: "an overflowed sequence cannot order anything after it")
    }

    func testAnOversizedModelFieldIsSanitized() throws {
        try assertSanitized(
            stateWithModelEvidence(
                modelEvidence(
                    model: String(
                        repeating: "m",
                        count: ModelIdentityNormalizer.maxFieldLength + 1))),
            because: "a model id that long is a payload, not an identifier")
    }

    /// A stored identity that does not survive renormalization is not repaired
    /// into the value it "should" have been: that identity was never observed
    /// on this machine, and inventing it is exactly what rule 1 forbids.
    func testANonNormalizedStoredIdentityIsSanitizedNotRenormalized() throws {
        try assertSanitized(
            stateWithModelEvidence(modelEvidence(vendor: "Anthropic", model: "Claude-Opus-4")),
            because: "a stored identity must equal what the normalizer produces")
    }

    func testAnUnknownVendorIsSanitized() throws {
        try assertSanitized(
            stateWithModelEvidence(modelEvidence(vendor: "acme", model: "acme-1")),
            because: "an unattributable vendor is refused, not guessed")
    }

    /// Two equal claims are not a conflict. Keeping a "conflict" that never
    /// happened would permanently suppress a model identity the session could
    /// legitimately learn later.
    func testAConflictBetweenEqualIdentitiesIsSanitized() throws {
        let claim = modelEvidence()
        try assertSanitized(
            stateWithModelEvidence(
                claim,
                conflict: ModelIdentityConflictEvidence(first: claim, second: claim)),
            because: "equal claims do not conflict")
    }

    func testAConflictBuiltFromAnInvalidClaimIsSanitized() throws {
        try assertSanitized(
            stateWithModelEvidence(
                nil,
                conflict: ModelIdentityConflictEvidence(
                    first: modelEvidence(),
                    second: modelEvidence(
                        vendor: "openai", model: "gpt-5", confidence: .heuristic))),
            because: "a conflict is only as good as the two claims that formed it")
    }

    /// A real conflict is kept exactly as it was: no winner is picked, the
    /// session carries no model identity, and the file is not reported as
    /// repaired at all.
    func testAValidConflictSurvivesUntouched() throws {
        let first = modelEvidence(ingestSequence: 3)
        let second = modelEvidence(vendor: "openai", model: "gpt-5", ingestSequence: 4)
        let state = stateWithModelEvidence(
            first, conflict: ModelIdentityConflictEvidence(first: first, second: second))

        guard case .ok(let decoded) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("a genuine conflict is not a repair")
        }
        let metadata = decoded.sessions["claude-code#s1"]?.evidence.metadata
        XCTAssertNil(metadata?.modelIdentity, "a conflict never resolves into a winner")
        XCTAssertTrue(metadata?.modelIdentityConflicted ?? false)
        XCTAssertNil(metadata?.modelIdentityEvidence)
        XCTAssertEqual(decoded.appliedSequence, 4)
    }

    /// A sanitized session does not take its neighbours' model identities with
    /// it, and a file that only needed sanitizing still reports as repaired so
    /// the pre-repair backup is written.
    func testSanitizingOneSessionLeavesValidNeighboursIntact() throws {
        var state = stateWithModelEvidence(modelEvidence(confidence: .heuristic))
        var healthy = try XCTUnwrap(state.sessions["claude-code#s1"])
        healthy.identity = SessionIdentity(
            key: SessionKey(provider: "claude-code", providerSessionID: "s2"), process: nil)
        healthy.evidence.metadata.modelIdentityEvidence = modelEvidence(ingestSequence: 5)
        state.sessions["claude-code#s2"] = healthy

        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("expected a sanitizing repair")
        }
        XCTAssertTrue(dropped.isEmpty)
        XCTAssertEqual(sanitized, ["claude-code#s1"])
        XCTAssertNil(repaired.sessions["claude-code#s1"]?.evidence.metadata.modelIdentity)
        XCTAssertEqual(
            repaired.sessions["claude-code#s2"]?.evidence.metadata.modelIdentity,
            ModelIdentity(vendorID: "anthropic", modelID: "claude-opus-4"))
        XCTAssertEqual(repaired.appliedSequence, 5, "the surviving claim still orders events")
    }

    /// Both kinds of repair in one file, reported separately: an untrustworthy
    /// identity is still dropped, an unusable model label is still only
    /// sanitized.
    func testDroppedAndSanitizedSessionsAreReportedSeparately() throws {
        var state = stateWithModelEvidence(modelEvidence(confidence: .heuristic))
        var broken = try XCTUnwrap(state.sessions["claude-code#s1"])
        broken.identity.key = SessionKey(provider: "claude-code", providerSessionID: " ")
        broken.evidence.metadata.modelIdentityEvidence = nil
        state.sessions["claude-code#broken"] = broken

        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("expected a repair")
        }
        XCTAssertEqual(dropped, ["claude-code#broken"])
        XCTAssertEqual(sanitized, ["claude-code#s1"])
        XCTAssertEqual(repaired.sessions.count, 1)
        XCTAssertNotNil(repaired.sessions["claude-code#s1"])
    }

    /// The same rule after a real migration: an old file carrying an unusable
    /// model label must not lose its session on the way to V5.
    func testAV4FileWithAnUnusableModelLabelKeepsItsSession() throws {
        var state = stateWithModelEvidence(modelEvidence(confidence: .heuristic))
        state.schemaVersion = 4

        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("expected a sanitizing repair")
        }
        XCTAssertTrue(dropped.isEmpty)
        XCTAssertEqual(sanitized, ["claude-code#s1"])
        XCTAssertEqual(repaired.schemaVersion, MonitorState.currentSchemaVersion)
        XCTAssertNil(repaired.sessions["claude-code#s1"]?.evidence.metadata.modelIdentity)
    }

    /// One session with too many sensors must not destroy every other session.
    /// Quarantining the whole file for a bounds violation is data loss, not
    /// safety.
    func testOversizedLedgerIsTruncatedNotQuarantined() throws {
        var state = v2State()
        let at = Date(timeIntervalSince1970: 1_000_000)
        var ledger: [String: SensorEvidence] = [:]
        for index in 0..<(StateMigrator.maxSensorsPerSession + 6) {
            let sensor = SensorID(kind: .openTelemetry, instance: "otlp-\(index)")
            ledger[sensor.storageKey] = SensorEvidence(
                sensor: sensor, activity: .working, confidence: .exact,
                observedAt: at.addingTimeInterval(TimeInterval(index)),
                activitySince: at, ingestSequence: UInt64(index), terminal: false)
        }
        state.sessions["claude-code#s1"]?.evidence.statusLedger = ledger

        guard case .ok(let normalized) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("an oversized ledger must not quarantine the state")
        }
        let kept = try XCTUnwrap(normalized.sessions["claude-code#s1"]?.evidence.statusLedger)
        XCTAssertEqual(kept.count, StateMigrator.maxSensorsPerSession)
        // The newest observations survive; the oldest are the ones dropped.
        XCTAssertNotNil(kept["openTelemetry:otlp-21"])
        XCTAssertNil(kept["openTelemetry:otlp-0"])
    }

    func testLedgerTruncationIsDeterministic() throws {
        var state = v2State()
        let at = Date(timeIntervalSince1970: 1_000_000)
        var ledger: [String: SensorEvidence] = [:]
        // All identical timestamps and sequences: only the key can order them.
        for index in 0..<(StateMigrator.maxSensorsPerSession + 4) {
            let sensor = SensorID(kind: .openTelemetry, instance: String(format: "s%02d", index))
            ledger[sensor.storageKey] = SensorEvidence(
                sensor: sensor, activity: .working, confidence: .exact,
                observedAt: at, activitySince: at, ingestSequence: 1, terminal: false)
        }
        state.sessions["claude-code#s1"]?.evidence.statusLedger = ledger
        let encoded = try encode(state)

        var results: [[String]] = []
        for _ in 0..<5 {
            guard case .ok(let normalized) = StateMigrator.migrate(data: encoded) else {
                return XCTFail("expected normalized state")
            }
            results.append(
                normalized.sessions["claude-code#s1"]?.evidence.statusLedger.keys.sorted() ?? [])
        }
        XCTAssertEqual(Set(results).count, 1, "truncation must not depend on hash order")
        XCTAssertEqual(results[0].count, StateMigrator.maxSensorsPerSession)
    }

    /// A mismatched dictionary key is a per-session identity guard, so only
    /// that session is dropped now — it used to quarantine the whole file.
    /// With exactly one session in the fixture, the file still comes back
    /// `.repaired` (not `.ok`): the drop must be visible even when it empties
    /// the file, not silently absorbed.
    func testCurrentStateDropsOnlyTheSessionWithAMismatchedDictionaryKey() throws {
        var state = v2State()
        let record = state.sessions.removeValue(forKey: "claude-code#s1")!
        state.sessions["claude-code#other"] = record
        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("a per-session guard must repair, not quarantine")
        }
        XCTAssertEqual(dropped, ["claude-code#other"])
        XCTAssertTrue(sanitized.isEmpty, "an untrustworthy identity is dropped, not sanitized")
        XCTAssertTrue(repaired.sessions.isEmpty)
    }

    func testCurrentStateRejectsMaxSequenceAtTheFileLevel() throws {
        // appliedSequence is a whole-file counter, not per-session: nothing
        // about it can be attributed to one session, so this stays a
        // quarantine like every other file-level guard.
        var maxSequence = v2State()
        maxSequence.appliedSequence = UInt64.max
        XCTAssertEqual(StateMigrator.migrate(data: try encode(maxSequence)), .corrupt)
    }

    /// An invalid identity (blank providerSessionID) is a per-session guard:
    /// that session is dropped, the file is not.
    func testCurrentStateDropsOnlyTheSessionWithAnInvalidIdentity() throws {
        var emptyIdentity = v2State()
        let original = emptyIdentity.sessions.removeValue(forKey: "claude-code#s1")!
        var invalid = original
        invalid.identity = SessionIdentity(
            key: SessionKey(provider: "claude-code", providerSessionID: " "),
            process: nil
        )
        emptyIdentity.sessions[invalid.identity.key.storageKey] = invalid
        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: try encode(emptyIdentity))
        else {
            return XCTFail("a per-session guard must repair, not quarantine")
        }
        XCTAssertEqual(dropped, [invalid.identity.key.storageKey])
        XCTAssertTrue(sanitized.isEmpty, "an untrustworthy identity is dropped, not sanitized")
        XCTAssertTrue(repaired.sessions.isEmpty)
    }

    /// The case the whole fix exists for: a state with one invalid session
    /// alongside valid ones keeps the valid ones. `v2State()` starts from a
    /// single valid session; this adds a second, structurally broken one.
    func testAnInvalidSessionIsDroppedWhileValidSessionsAreKept() throws {
        var state = v2State()
        let validKey = SessionKey(provider: "claude-code", providerSessionID: "s1")
        var brokenRecord = state.sessions[validKey.storageKey]!
        brokenRecord.identity.key = SessionKey(provider: "claude-code", providerSessionID: " ")
        state.sessions["claude-code#broken"] = brokenRecord

        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("one broken session among valid ones must repair, not quarantine")
        }
        XCTAssertEqual(dropped, ["claude-code#broken"])
        XCTAssertTrue(sanitized.isEmpty)
        XCTAssertEqual(repaired.sessions.count, 1)
        XCTAssertNotNil(repaired.sessions[validKey.storageKey])
    }

    /// The lossy envelope decodes `recentEventIDs` by hand as the
    /// `RecentEventIndex` it is actually stored as (not as a bare `[String]`)
    /// specifically so this keeps working: every existing fixture in this
    /// file leaves it empty, which would not have caught a wrong CodingKey or
    /// a wrong assumed shape there.
    func testRecentEventIDsSurviveMigrationThroughTheLossyEnvelope() throws {
        var state = v2State()
        state.recentEventIDs = RecentEventIndex(["evt-1", "evt-2", "evt-3"])
        guard case .ok(let migrated) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("a clean file must migrate cleanly")
        }
        XCTAssertTrue(migrated.recentEventIDs.contains("evt-1"))
        XCTAssertTrue(migrated.recentEventIDs.contains("evt-2"))
        XCTAssertTrue(migrated.recentEventIDs.contains("evt-3"))
        XCTAssertFalse(migrated.recentEventIDs.contains("evt-4"))
    }

    /// The regression this file's decoder bug actually was: a field added to
    /// `SessionEvidence`/`MetadataEvidence` without a lenient `init(from:)`
    /// makes an OLDER session — recorded before that field existed — fail to
    /// decode at all, not merely fail a validation guard. `pendingToolNames`
    /// did exactly this once and it is fixed now; this test does not depend
    /// on that field, it simulates the next one that could make the same
    /// mistake by deleting a required key (`cwd`) from one session's raw JSON
    /// while leaving a second, valid session untouched.
    func testASessionMissingARequiredFieldIsDroppedNotTheWholeFile() throws {
        var state = v2State()
        let validKey = SessionKey(provider: "claude-code", providerSessionID: "s1")
        state.sessions["claude-code#s2"] = state.sessions[validKey.storageKey]!
        var json = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: try encode(state)) as? [String: Any])
        var sessions = try XCTUnwrap(json["sessions"] as? [String: Any])
        var broken = try XCTUnwrap(sessions["claude-code#s2"] as? [String: Any])
        var evidence = try XCTUnwrap(broken["evidence"] as? [String: Any])
        var metadata = try XCTUnwrap(evidence["metadata"] as? [String: Any])
        metadata.removeValue(forKey: "cwd")
        evidence["metadata"] = metadata
        broken["evidence"] = evidence
        sessions["claude-code#s2"] = broken
        json["sessions"] = sessions
        let data = try JSONSerialization.data(withJSONObject: json)

        guard
            case .repaired(let repaired, let dropped, let sanitized, _) =
                StateMigrator.migrate(data: data)
        else {
            return XCTFail("a session missing a required field must repair, not quarantine")
        }
        XCTAssertEqual(dropped, ["claude-code#s2"])
        XCTAssertTrue(sanitized.isEmpty)
        XCTAssertEqual(repaired.sessions.count, 1)
        XCTAssertNotNil(repaired.sessions[validKey.storageKey], "the untouched session must survive")
    }

    func testInspectMigratesInMemoryWithoutTouchingFile() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let original = v1JSON()
        try original.write(to: url)

        let store = FileStateStore(fileURL: url)
        guard case .ok(let state) = store.inspect() else { return XCTFail("expected ok") }
        XCTAssertEqual(state.schemaVersion, MonitorState.currentSchemaVersion)
        XCTAssertEqual(try Data(contentsOf: url), original, "inspect must be byte-side-effect-free")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 1)
    }

    func testLoadForWriterMigratesAndBacksUpV1File() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        try v1JSON().write(to: url)

        let store = FileStateStore(fileURL: url)
        let state = try XCTUnwrap(store.loadForWriter())
        XCTAssertEqual(state.schemaVersion, MonitorState.currentSchemaVersion)
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(
            files.contains { $0.hasPrefix("state.v1-backup-") },
            "writer must back up the v1 file before migrating")
    }

    func testLegacyBackupFailureStopsWriterLoadAndPreservesOriginal() throws {
        struct CopyFailure: Error {}
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-mig-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("state.json")
        let original = v1JSON()
        try original.write(to: url)
        let store = FileStateStore(
            fileURL: url,
            copyItem: { _, _ in throw CopyFailure() },
            moveItem: { try FileManager.default.moveItem(at: $0, to: $1) }
        )

        XCTAssertEqual(store.loadForWriterChecked(), .failed(.migrationFailed))
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["state.json"])
    }

    // MARK: Session cap on load

    /// A current-schema file with `count` sessions. Even indices are live,
    /// odd ones ended, evidence times ascend with the index.
    private func cappedFixture(count: Int) -> MonitorState {
        let base = Date(timeIntervalSince1970: 1_000_000)
        var state = MonitorState.empty
        for index in 0..<count {
            let at = base.addingTimeInterval(Double(index))
            let key = SessionKey(provider: "codex", providerSessionID: String(format: "c%04d", index))
            let assessment: LivenessAssessment =
                index.isMultiple(of: 2)
                ? .live : .ended(reason: .sessionEnd, at: at)
            state.sessions[key.storageKey] = SessionRecordV3(
                identity: SessionIdentity(key: key, process: nil),
                evidence: SessionEvidence(
                    providerStatus: nil,
                    liveness: LivenessEvidence(assessment: assessment, source: .hook, observedAt: at),
                    attention: nil, windowBinding: nil,
                    metadata: MetadataEvidence(
                        cwd: "/tmp/proj", tty: nil, parentPID: nil,
                        processTree: [], lastObservedAt: at, closedAt: nil)),
                history: BoundedEventHistory(entries: []))
        }
        return state
    }

    /// Synthetic 2049-session file: it used to come back `.corrupt`. Now the
    /// oldest ENDED session is evicted (tier 1), every live one survives, and
    /// the eviction is reported as a dropped key so the backup gets written.
    func testAFileAboveTheSessionCapIsRepairedNotQuarantined() throws {
        let state = cappedFixture(count: StateMigrator.maxSessions + 1)

        guard
            case .repaired(let repaired, let dropped, let sanitized, let capped) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("one session above the cap must repair, not quarantine the whole file")
        }
        XCTAssertEqual(repaired.sessions.count, StateMigrator.maxSessions)
        XCTAssertEqual(capped, ["codex#c0001"], "the oldest ended session, not the oldest live one")
        XCTAssertTrue(dropped.isEmpty, "capped is its own report, not a dropped-as-invalid")
        XCTAssertTrue(sanitized.isEmpty)
        XCTAssertNotNil(repaired.sessions["codex#c0000"], "a live session is never evicted while an ended one exists")
    }

    func testAFileExactlyAtTheSessionCapLoadsWithoutARepair() throws {
        let state = cappedFixture(count: StateMigrator.maxSessions)
        guard case .ok(let loaded) = StateMigrator.migrate(data: try encode(state)) else {
            return XCTFail("the cap is inclusive")
        }
        XCTAssertEqual(loaded.sessions.count, StateMigrator.maxSessions)
    }

    /// An invalid session is dropped for being invalid, and only then is the
    /// count compared to the cap: 2048 valid sessions plus one broken one is
    /// not a cap overflow.
    func testAnInvalidSessionDoesNotCountAgainstTheCap() throws {
        var state = cappedFixture(count: StateMigrator.maxSessions)
        var broken = state.sessions["codex#c0000"]!
        broken.identity.key = SessionKey(provider: "codex", providerSessionID: " ")
        state.sessions["codex#broken"] = broken

        guard
            case .repaired(let repaired, let dropped, _, let capped) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("expected a repair")
        }
        XCTAssertEqual(dropped, ["codex#broken"])
        XCTAssertTrue(capped.isEmpty)
        XCTAssertEqual(repaired.sessions.count, StateMigrator.maxSessions)
    }

    /// Both kinds of loss in one file are reported side by side: one invalid
    /// session dropped AND one valid session evicted for the cap.
    func testInvalidAndCappedSessionsAreReportedSeparately() throws {
        var state = cappedFixture(count: StateMigrator.maxSessions + 1)
        var broken = state.sessions["codex#c0000"]!
        broken.identity.key = SessionKey(provider: "codex", providerSessionID: " ")
        state.sessions["codex#broken"] = broken

        guard
            case .repaired(let repaired, let dropped, _, let capped) =
                StateMigrator.migrate(data: try encode(state))
        else {
            return XCTFail("expected a repair")
        }
        XCTAssertEqual(dropped, ["codex#broken"])
        XCTAssertEqual(capped, ["codex#c0001"])
        XCTAssertEqual(repaired.sessions.count, StateMigrator.maxSessions)
    }
}
