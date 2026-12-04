import XCTest
@testable import DomainCore

/// The host client and the model are two different facts. These tests pin the
/// table that keeps them apart and the fail-closed rules around it.
final class ModelIdentityTests: XCTestCase {

    // MARK: Host client vs model vendor

    /// The legacy `deepseek`/`glm` catalog descriptors predate model identity.
    /// They stay for state and CLI compatibility, but they must remain inert:
    /// no installer and no local layout, so neither can surface as an observed
    /// standalone client. This is asserted against the catalog the product
    /// actually reads, not against a second table beside it — a rule kept in
    /// its own alias map was a rule nothing in production consulted.
    func testTheLegacyDeepSeekAndGLMDescriptorsRemainInert() throws {
        for id in ["deepseek", "glm"] {
            let descriptor = try XCTUnwrap(AIProviderCatalog.descriptor(for: id))
            XCTAssertFalse(descriptor.channels.autoInstaller, id)
            XCTAssertEqual(descriptor.channels.localSource, .declared, id)
            XCTAssertEqual(descriptor.integrationLevel, .adapterAvailable, id)
        }
    }

    /// DeepSeek and GLM tokens name MODEL vendors. The normalizer is the only
    /// production path that turns such a token into a stored fact, and it puts
    /// it in `ModelIdentity.vendorID` — never in a `SessionKey.provider`.
    func testDeepSeekAndGLMTokensResolveAsModelVendors() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "DeepSeek", model: "deepseek-v3").identity,
            ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3"))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "GLM", model: "glm-4.6").identity,
            ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6"))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "chatglm", model: "glm-4.6").identity,
            ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6"))
    }

    /// A vendor token on its own never becomes anything: not a model identity,
    /// and certainly not a client. "DeepSeek, model unknown" is a label nobody
    /// can verify against the session.
    func testAModelVendorTokenAloneIsRefused() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "deepseek", model: nil),
            .rejected(.unknownModelShape))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "glm", model: "  "),
            .rejected(.unknownModelShape))
    }

    // MARK: Normalization

    func testStructuredVendorAndModelFieldsYieldIdentity() {
        let decision = ModelIdentityNormalizer.normalize(
            vendor: "deepseek", model: "DeepSeek-V3.2")
        XCTAssertEqual(
            decision,
            .identity(
                ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2")))
    }

    func testGLMModelDerivesTheVendorWithoutADeclaredOne() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "glm-4.6"),
            .identity(ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6")))
    }

    func testQwenSessionStartModelNormalizes() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "qwen3-coder-plus"),
            .identity(ModelIdentity(vendorID: "alibaba", modelID: "qwen3-coder-plus")))
    }

    func testAbsentFieldsAreAbsentNotAnError() {
        XCTAssertEqual(ModelIdentityNormalizer.normalize(vendor: nil, model: nil), .absent)
        XCTAssertEqual(ModelIdentityNormalizer.normalize(vendor: "   ", model: nil), .absent)
    }

    func testConflictingVendorAndModelIsRejected() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "openai", model: "glm-4.6"),
            .rejected(.vendorConflict))
    }

    func testOversizedControlAndUnsupportedShapesAreRejected() {
        let long = String(repeating: "a", count: ModelIdentityNormalizer.maxFieldLength + 1)
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: long), .rejected(.oversized))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "glm-4.6\u{0000}"),
            .rejected(.controlCharacters))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "glm 4.6 (fast)"),
            .rejected(.unsupportedCharacters))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "acme-labs", model: "acme-1"),
            .rejected(.unknownVendor))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "mystery-model-1"),
            .rejected(.unknownModelShape))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: "deepseek", model: nil),
            .rejected(.unknownModelShape))
    }

    // MARK: Ledger

    func testFirstIdentityIsAdoptedAndReconfirmationChangesNothing() {
        let at = Date(timeIntervalSince1970: 1_000)
        let identity = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2")
        let first = evidence(identity, at: at, sequence: 1)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: nil, conflict: nil, candidate: first),
            .adopt(first))
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(
                current: first, conflict: nil, candidate: first),
            .keep)
    }

    func testOlderOrWeakerDisagreementCannotOverrideOrConflict() {
        let at = Date(timeIntervalSince1970: 1_000)
        let a = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2")
        let b = ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6")
        let current = evidence(a, at: at, sequence: 2)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(
                current: current,
                conflict: nil,
                candidate: evidence(b, at: at.addingTimeInterval(-1), sequence: 3)),
            .keep)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(
                current: current,
                conflict: nil,
                candidate: evidence(
                    b, at: at.addingTimeInterval(1), sequence: 3, confidence: .heuristic)),
            .keep)
    }

    func testFreshExactDisagreementConflictsAndStaysSticky() {
        let at = Date(timeIntervalSince1970: 1_000)
        let a = evidence(
            ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2"),
            at: at,
            sequence: 1)
        let b = evidence(
            ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6"),
            at: at.addingTimeInterval(1),
            sequence: 2,
            sensor: SensorID(kind: .localArtifact))
        let conflict = ModelIdentityConflictEvidence(first: a, second: b)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: a, conflict: nil, candidate: b),
            .conflict(conflict))
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: nil, conflict: conflict, candidate: a),
            .keep)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: a, conflict: nil, candidate: nil),
            .keep)
    }

    /// B3, written first as a characterization of the old behaviour (a
    /// same-sensor switch returned `.conflict` and erased the model). A
    /// `/model` switch reported by the same sensor in the same session is a
    /// change of the fact, not a contradiction.
    func testSameSensorNewerExactIdentityIsASwitchNotAConflict() {
        let at = Date(timeIntervalSince1970: 1_000)
        let qwen = evidence(
            ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max"),
            at: at, sequence: 1, sensor: SensorID(kind: .localArtifact))
        let deepSeek = evidence(
            ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro"),
            at: at.addingTimeInterval(30), sequence: 2, sensor: SensorID(kind: .localArtifact))
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: qwen, conflict: nil, candidate: deepSeek),
            .adopt(deepSeek))
        // And back again: every newer same-sensor report is the current model.
        let back = evidence(
            ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max"),
            at: at.addingTimeInterval(60), sequence: 3, sensor: SensorID(kind: .localArtifact))
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: deepSeek, conflict: nil, candidate: back),
            .adopt(back))
    }

    func testSameSensorOlderOrSimultaneousDisagreementIsNoSwitch() {
        let at = Date(timeIntervalSince1970: 1_000)
        let sensor = SensorID(kind: .localArtifact)
        let current = evidence(
            ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro"),
            at: at, sequence: 2, sensor: sensor)
        let older = evidence(
            ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max"),
            at: at.addingTimeInterval(-1), sequence: 3, sensor: sensor)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: current, conflict: nil, candidate: older),
            .keep)
        // Two different models at the same instant from one sensor cannot be
        // ordered, so they stay a conflict instead of a guessed switch.
        let simultaneous = evidence(
            ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max"),
            at: at, sequence: 3, sensor: sensor)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: current, conflict: nil, candidate: simultaneous),
            .conflict(ModelIdentityConflictEvidence(first: current, second: simultaneous)))
    }

    func testDifferentSensorsDisagreeingStayAStickyConflict() {
        let at = Date(timeIntervalSince1970: 1_000)
        let hook = evidence(
            ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max"),
            at: at, sequence: 1, sensor: SensorID(kind: .nativeHook))
        let local = evidence(
            ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro"),
            at: at.addingTimeInterval(30), sequence: 2, sensor: SensorID(kind: .localArtifact))
        let conflict = ModelIdentityConflictEvidence(first: hook, second: local)
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: hook, conflict: nil, candidate: local),
            .conflict(conflict))
        // Sticky: a later same-sensor report does not resolve it.
        let later = evidence(
            ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro"),
            at: at.addingTimeInterval(60), sequence: 3, sensor: SensorID(kind: .localArtifact))
        XCTAssertEqual(
            ModelIdentityLedger.reconcile(current: nil, conflict: conflict, candidate: later),
            .keep)
    }

    private func evidence(
        _ identity: ModelIdentity,
        at: Date,
        sequence: UInt64,
        confidence: EvidenceConfidence = .exact,
        sensor: SensorID = SensorID(kind: .nativeHook)
    ) -> ModelIdentityEvidence {
        ModelIdentityEvidence(
            identity: identity,
            sensor: sensor,
            confidence: confidence,
            observedAt: at,
            ingestSequence: sequence)
    }

    // MARK: Reducer + persistence

    private func event(
        _ id: String, provider: String, session: String,
        model: ModelIdentity?, at: Date, kind: EventKind = .sessionStart,
        source: EventSource = .hook,
        receivedAt: Date? = nil,
        evidenceConfidence: EvidenceConfidence? = nil
    ) -> SessionEvent {
        SessionEvent(
            eventID: id,
            schemaVersion: 1,
            source: source,
            sensorID: source.defaultSensorID,
            providerVersion: nil,
            observedAt: at,
            receivedAt: receivedAt ?? at,
            observation: SessionObservation(
                key: SessionKey(provider: provider, providerSessionID: session),
                cwd: "/repo",
                modelIdentity: model),
            kind: kind,
            evidenceConfidence: evidenceConfidence)
    }

    func testHostClientStaysQwenWhileTheModelIsDeepSeek() {
        let at = Date(timeIntervalSince1970: 1_000)
        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            event(
                "e1", provider: "qwen-code", session: "s1",
                model: ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2"), at: at))
        let record = try! XCTUnwrap(state.sessions["qwen-code#s1"])
        XCTAssertEqual(record.identity.key.provider, "qwen-code")
        XCTAssertEqual(record.evidence.metadata.modelIdentity?.vendorID, "deepseek")
        XCTAssertEqual(record.evidence.metadata.modelIdentity?.modelID, "deepseek-v3.2")
    }

    func testHostClientStaysQwenWhileTheModelIsGLM() {
        let at = Date(timeIntervalSince1970: 1_000)
        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            event(
                "e1", provider: "qwen-code", session: "s1",
                model: ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6"), at: at))
        let session = state.effectiveSessions(now: at.addingTimeInterval(1)).first
        XCTAssertEqual(session?.key.provider, "qwen-code")
        XCTAssertEqual(session?.modelIdentity?.modelID, "glm-4.6")
    }

    func testMissingIdentityStaysNilAndConflictingIdentityFallsBackToNil() {
        let at = Date(timeIntervalSince1970: 1_000)
        var state = MonitorState.empty
        state = Reducer.reduce(state, event("e1", provider: "qwen-code", session: "s1", model: nil, at: at))
        XCTAssertNil(state.sessions["qwen-code#s1"]?.evidence.metadata.modelIdentity)

        state = Reducer.reduce(
            state,
            event(
                "e2", provider: "qwen-code", session: "s1",
                model: ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2"),
                at: at.addingTimeInterval(1)))
        // A second sensor contradicting the hook is a conflict (a same-sensor
        // change would be a switch).
        state = Reducer.reduce(
            state,
            event(
                "e3", provider: "qwen-code", session: "s1",
                model: ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6"),
                at: at.addingTimeInterval(2), kind: .localTurnIdle, source: .localStore))
        let metadata = try! XCTUnwrap(state.sessions["qwen-code#s1"]?.evidence.metadata)
        XCTAssertNil(metadata.modelIdentity, "a contradiction must not pick a winner")
        XCTAssertTrue(metadata.modelIdentityConflicted)

        // Sticky: a later repetition of one side does not resurrect a claim.
        state = Reducer.reduce(
            state,
            event(
                "e4", provider: "qwen-code", session: "s1",
                model: ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2"),
                at: at.addingTimeInterval(3)))
        XCTAssertNil(state.sessions["qwen-code#s1"]?.evidence.metadata.modelIdentity)
    }

    func testOlderAndWeakerModelEventsCannotEraseFreshExactIdentity() {
        let at = Date(timeIntervalSince1970: 1_000)
        let deepSeek = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2")
        let glm = ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6")
        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            event(
                "fresh", provider: "qwen-code", session: "s1",
                model: deepSeek, at: at.addingTimeInterval(2)))
        state = Reducer.reduce(
            state,
            event(
                "older", provider: "qwen-code", session: "s1",
                model: glm, at: at))
        state = Reducer.reduce(
            state,
            event(
                "weaker", provider: "qwen-code", session: "s1",
                model: glm, at: at.addingTimeInterval(3),
                source: .localStore,
                evidenceConfidence: .heuristic))

        let metadata = try! XCTUnwrap(state.sessions["qwen-code#s1"]?.evidence.metadata)
        XCTAssertEqual(metadata.modelIdentity, deepSeek)
        XCTAssertFalse(metadata.modelIdentityConflicted)
    }

    func testLateDeliveredExactModelEventIsNotPersisted() {
        let at = Date(timeIntervalSince1970: 1_000)
        let model = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v3.2")
        let event = event(
            "late", provider: "qwen-code", session: "s1", model: model, at: at,
            receivedAt: at.addingTimeInterval(ProjectionPolicy().authoritativeFreshness + 1))
        let state = Reducer.reduce(MonitorState.empty, event)
        XCTAssertNil(state.sessions["qwen-code#s1"]?.evidence.metadata.modelIdentity)
    }

    func testQwenTranscriptModelIdsNormalizeWithoutANewPrefix() {
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "deepseek-v4-pro"),
            .identity(ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro")))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "deepseek-v4-flash"),
            .identity(ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-flash")))
        XCTAssertEqual(
            ModelIdentityNormalizer.normalize(vendor: nil, model: "qwen3.8-max"),
            .identity(ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max")))
    }

    /// The Qwen transcript's per-turn `model` reaches the reducer on a local
    /// event. Its status is heuristic, its model field is a structured fact.
    func testLocalTranscriptModelIsAdoptedAndASwitchReplacesIt() {
        let at = Date(timeIntervalSince1970: 1_000)
        let qwen = ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max")
        let deepSeek = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro")
        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            event(
                "l1", provider: "qwen-code", session: "s1", model: qwen, at: at,
                kind: .localTurnIdle, source: .localStore))
        XCTAssertEqual(state.sessions["qwen-code#s1"]?.evidence.metadata.modelIdentity, qwen)

        state = Reducer.reduce(
            state,
            event(
                "l2", provider: "qwen-code", session: "s1", model: deepSeek,
                at: at.addingTimeInterval(30), kind: .localTurnIdle, source: .localStore))
        let metadata = try! XCTUnwrap(state.sessions["qwen-code#s1"]?.evidence.metadata)
        XCTAssertEqual(metadata.modelIdentity, deepSeek)
        XCTAssertFalse(metadata.modelIdentityConflicted)
    }

    /// Hook SessionStart names the model, the first local answer confirms it,
    /// and from then on the local sensor owns the fact, so a later `/model`
    /// switch replaces it instead of conflicting with the hook.
    func testHookIdentityConfirmedLocallyThenSwitchedLocally() {
        let at = Date(timeIntervalSince1970: 1_000)
        let qwen = ModelIdentity(vendorID: "alibaba", modelID: "qwen3.8-max")
        let deepSeek = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro")
        var state = MonitorState.empty
        state = Reducer.reduce(
            state,
            event(
                "h1", provider: "qwen-code", session: "s1", model: qwen, at: at))
        state = Reducer.reduce(
            state,
            event(
                "l1", provider: "qwen-code", session: "s1", model: qwen,
                at: at.addingTimeInterval(10), kind: .localTurnIdle, source: .localStore))
        state = Reducer.reduce(
            state,
            event(
                "l2", provider: "qwen-code", session: "s1", model: deepSeek,
                at: at.addingTimeInterval(40), kind: .localTurnIdle, source: .localStore))
        let metadata = try! XCTUnwrap(state.sessions["qwen-code#s1"]?.evidence.metadata)
        XCTAssertEqual(metadata.modelIdentity, deepSeek)
        XCTAssertFalse(metadata.modelIdentityConflicted)
    }

    /// Window probes never carry a model fact, even when a field leaks in.
    func testModelIdentityOnAWindowEventIsIgnored() {
        let at = Date(timeIntervalSince1970: 1_000)
        let model = ModelIdentity(vendorID: "deepseek", modelID: "deepseek-v4-pro")
        var state = Reducer.reduce(
            MonitorState.empty,
            event(
                "h1", provider: "qwen-code", session: "s1", model: nil, at: at))
        state = Reducer.reduce(
            state,
            event(
                "ax", provider: "qwen-code", session: "s1", model: model,
                at: at.addingTimeInterval(1), kind: .metadataOnly, source: .ax))
        XCTAssertNil(state.sessions["qwen-code#s1"]?.evidence.metadata.modelIdentity)
    }

    func testMetadataEvidenceRoundTripsWithOrderedModelIdentity() throws {
        let at = Date(timeIntervalSince1970: 1_000)
        var metadata = MetadataEvidence(
            cwd: "/repo", tty: nil, parentPID: nil, processTree: [],
            lastObservedAt: at, closedAt: nil)
        XCTAssertNil(metadata.modelIdentity)
        XCTAssertFalse(metadata.modelIdentityConflicted)

        metadata.modelIdentityEvidence = evidence(
            ModelIdentity(vendorID: "zhipu", modelID: "glm-4.6"),
            at: at,
            sequence: 1)
        let data = try JSONEncoder().encode(metadata)
        let decoded = try JSONDecoder().decode(MetadataEvidence.self, from: data)
        XCTAssertEqual(decoded.modelIdentity, metadata.modelIdentity)
        XCTAssertEqual(decoded.modelIdentityEvidence, metadata.modelIdentityEvidence)
    }
}
