import XCTest
import DomainCore
import InstallerKit
import Persistence
import ServerKit
import UIModel
@testable import AppCore

final class DoctorReportTests: XCTestCase {

    // MARK: Fixtures

    private static let answered = RelaySelfTestExecution(
        started: true, exitCode: 0, output: #"{"nonce":"n","ok":true}"#)

    /// Every input healthy; each test breaks exactly one of them.
    private func healthy() -> DoctorInputs {
        DoctorInputs(
            providerStatus: {
                ProviderIntegrationManager.supportedProviders.map {
                    ProviderIntegrationResult(
                        provider: $0, state: $0 == "claude-code" ? .configured : .notDetected)
                }
            },
            relayPath: { .matches },
            stableCopyUsable: { true },
            relaySelfTest: { Self.answered },
            stateInspection: { .none },
            socket: { DoctorFileFacts(kind: .socket, mode: 0o600) },
            spoolDirectory: { DoctorFileFacts(kind: .directory, mode: 0o700) },
            spoolFile: { .missing },
            preferencesDomainAvailable: { true },
            preferencesEvidence: { [.unrecorded] },
            clientDetected: { $0 == "claude-code" },
            providerSetupOptedOut: { false },
            integrationConsentPending: { false })
    }

    private func check(_ id: String, _ inputs: DoctorInputs) throws -> DoctorCheck {
        try XCTUnwrap(DoctorReport.build(inputs: inputs).checks.first { $0.id == id }, id)
    }

    private func assertFails(
        _ id: String, _ reason: DoctorReason, _ mutate: (inout DoctorInputs) -> Void,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        var inputs = healthy()
        mutate(&inputs)
        let report = DoctorReport.build(inputs: inputs)
        let found = try XCTUnwrap(report.checks.first { $0.id == id }, id, file: file, line: line)
        XCTAssertFalse(found.ok, id, file: file, line: line)
        XCTAssertEqual(found.reason, reason, id, file: file, line: line)
        XCTAssertFalse(report.ok, "one failing check must fail the report", file: file, line: line)
        XCTAssertEqual(
            report.checks.filter { !$0.ok }.map(\.id), [id],
            "only the broken input may fail", file: file, line: line)
    }

    // MARK: Pass

    func testHealthyInputsPassEveryCheckInAFixedOrder() {
        let report = DoctorReport.build(inputs: healthy())
        XCTAssertTrue(report.ok)
        XCTAssertTrue(report.checks.allSatisfy(\.ok), "\(report.checks.filter { !$0.ok })")
        let providers = ProviderIntegrationManager.supportedProviders
        XCTAssertEqual(
            report.checks.map(\.id),
            providers.map { "hooks.\($0)" }
                + [
                    "relay.path", "relay.stableCopy", "relay.process", "relay.socket",
                    "state.compatibility", "socket.permissions", "spool.directory",
                    "settings.preferences",
                ]
                + providers.map { "client.\($0)" })
        XCTAssertEqual(report.checks.first { $0.id == "hooks.claude-code" }?.reason, .configured)
        XCTAssertEqual(report.checks.first { $0.id == "hooks.codex" }?.reason, .providerNotDetected)
        XCTAssertEqual(report.checks.first { $0.id == "client.claude-code" }?.reason, .clientDetected)
        XCTAssertEqual(report.checks.first { $0.id == "client.codex" }?.reason, .clientNotDetected)
    }

    func testPassingVariantsKeepTheirOwnReason() throws {
        var inputs = healthy()
        inputs.providerStatus = {
            ProviderIntegrationManager.supportedProviders.map {
                ProviderIntegrationResult(provider: $0, state: .unchanged)
            }
        }
        inputs.stateInspection = { .ok(.empty) }
        inputs.spoolFile = { DoctorFileFacts(kind: .regularFile, mode: 0o600) }
        inputs.preferencesEvidence = { [.recorded(false), .recorded(true)] }
        inputs.clientDetected = { _ in true }
        XCTAssertTrue(DoctorReport.build(inputs: inputs).ok)
        XCTAssertEqual(try check("hooks.codex", inputs).reason, .configured)
        XCTAssertEqual(try check("state.compatibility", inputs).reason, .readable)

        inputs.stateInspection = {
            .repaired(.empty, droppedSessionKeys: ["x"], sanitizedSessionKeys: [], cappedSessionKeys: [])
        }
        XCTAssertEqual(
            try check("state.compatibility", inputs),
            DoctorCheck(id: "state.compatibility", ok: true, reason: .readableWithRepair))

        inputs.relayPath = { .notInstalled }
        inputs.providerStatus = {
            ProviderIntegrationManager.supportedProviders.map {
                ProviderIntegrationResult(provider: $0, state: .notDetected)
            }
        }
        XCTAssertEqual(
            try check("relay.path", inputs),
            DoctorCheck(id: "relay.path", ok: true, reason: .notApplicable))
    }

    // MARK: Fail, one per check

    func testHookConfigurationFailures() throws {
        func status(
            _ state: ProviderConfigurationState,
            _ reason: ProviderConfigurationReason = .none
        ) -> (inout DoctorInputs) -> Void {
            { inputs in
                let original = inputs.providerStatus
                inputs.providerStatus = {
                    original().map {
                        $0.provider == "codex"
                            ? ProviderIntegrationResult(provider: "codex", state: state, reason: reason)
                            : $0
                    }
                }
            }
        }
        try assertFails("hooks.codex", .hooksMissing, status(.missing))
        try assertFails("hooks.codex", .degraded, status(.degraded))
        try assertFails("hooks.codex", .blocked, status(.blocked))
        try assertFails("hooks.codex", .brokenRelayTarget, status(.degraded, .brokenRelayTarget))
        try assertFails("hooks.codex", .malformedConfiguration, status(.blocked, .malformedConfiguration))
        try assertFails("hooks.codex", .socketPathTooLong, status(.blocked, .socketPathTooLong))
        try assertFails("hooks.codex", .statusUnavailable) { inputs in
            let original = inputs.providerStatus
            inputs.providerStatus = { original().filter { $0.provider != "codex" } }
        }
    }

    func testEveryProviderConfigurationReasonMapsToItsOwnDoctorReason() {
        let reasons: [ProviderConfigurationReason] = [
            .configurationConflict, .malformedConfiguration, .managedPolicy,
            .unreadableConfiguration, .receiverUnavailable, .unsafeReceiver,
            .brokenRelayTarget, .socketPathTooLong, .automaticWriteBudgetExhausted,
            .unsafePermissions, .developmentIsolation,
        ]
        for reason in reasons {
            let check = DoctorReport.hookCheck(
                provider: "codex",
                status: ProviderIntegrationResult(provider: "codex", state: .blocked, reason: reason))
            XCTAssertFalse(check.ok)
            XCTAssertEqual(check.reason.rawValue, reason.rawValue)
        }
    }

    func testRelayPathFailures() throws {
        try assertFails("relay.path", .pointsElsewhere) { $0.relayPath = { .pointsElsewhere(installed: "/old/aism-relay") } }
        try assertFails("relay.path", .brokenTarget) {
            $0.relayPath = { .brokenTarget(installed: "/gone/aism-relay", reason: .missing) }
        }
        try assertFails("relay.path", .relayNotInstalled) { $0.relayPath = { .notInstalled } }
    }

    func testStableCopyFailure() throws {
        try assertFails("relay.stableCopy", .stableCopyMissing) { $0.stableCopyUsable = { false } }
    }

    func testRelayProcessFailureAlsoFailsTheSocket() {
        var inputs = healthy()
        inputs.relaySelfTest = {
            RelaySelfTestExecution(started: false, exitCode: nil, output: "", failure: .launchFailed)
        }
        let report = DoctorReport.build(inputs: inputs)
        XCTAssertEqual(
            report.checks.filter { !$0.ok },
            [
                DoctorCheck(id: "relay.process", ok: false, reason: .launchFailed),
                DoctorCheck(id: "relay.socket", ok: false, reason: .launchFailed),
            ])
    }

    func testRelaySocketFailuresAreTyped() throws {
        let cases: [(RelaySelfTestFailure?, DoctorReason)] = [
            (.timedOut, .timedOut),
            (.unrecognizedOutput, .unrecognizedOutput),
            (nil, .unrecognizedOutput),
            (.probe(.socketCreationFailed), .socketCreationFailed),
            (.probe(.socketPathTooLong), .socketPathTooLong),
            (.probe(.connectionFailed), .connectionFailed),
            (.probe(.writeFailed), .writeFailed),
            (.probe(.timeout), .probeTimeout),
            (.probe(.responseTooLarge), .responseTooLarge),
            (.probe(.invalidResponse), .invalidResponse),
            (.probe(.nonceMismatch), .nonceMismatch),
        ]
        for (failure, reason) in cases {
            try assertFails("relay.socket", reason) {
                $0.relaySelfTest = {
                    RelaySelfTestExecution(started: true, exitCode: 1, output: "", failure: failure)
                }
            }
        }
        // Exit 0 with output that is not the success JSON is still no answer.
        try assertFails("relay.socket", .unrecognizedOutput) {
            $0.relaySelfTest = { RelaySelfTestExecution(started: true, exitCode: 0, output: "{}") }
        }
    }

    func testStateCompatibilityFailures() throws {
        try assertFails("state.compatibility", .newerSchema) { $0.stateInspection = { .newerSchema(99) } }
        try assertFails("state.compatibility", .unreadable) { $0.stateInspection = { .unreadable } }
        try assertFails("state.compatibility", .corrupt) { $0.stateInspection = { .corrupt } }
    }

    func testSocketPermissionFailures() throws {
        try assertFails("socket.permissions", .socketMissing) { $0.socket = { .missing } }
        try assertFails("socket.permissions", .notASocket) {
            $0.socket = { DoctorFileFacts(kind: .regularFile, mode: 0o600) }
        }
        try assertFails("socket.permissions", .notASocket) {
            $0.socket = { DoctorFileFacts(kind: .symlink, mode: 0o777) }
        }
        try assertFails("socket.permissions", .foreignOwner) {
            $0.socket = { DoctorFileFacts(kind: .socket, ownedByCurrentUser: false, mode: 0o600) }
        }
        try assertFails("socket.permissions", .notOwnerOnly) {
            $0.socket = { DoctorFileFacts(kind: .socket, mode: 0o660) }
        }
        try assertFails("socket.permissions", .notOwnerOnly) {
            $0.socket = { DoctorFileFacts(kind: .socket, mode: 0o604) }
        }
    }

    func testSpoolDirectoryFailures() throws {
        try assertFails("spool.directory", .directoryMissing) { $0.spoolDirectory = { .missing } }
        try assertFails("spool.directory", .notADirectory) {
            $0.spoolDirectory = { DoctorFileFacts(kind: .symlink, mode: 0o755) }
        }
        try assertFails("spool.directory", .foreignOwner) {
            $0.spoolDirectory = { DoctorFileFacts(kind: .directory, ownedByCurrentUser: false, mode: 0o700) }
        }
        try assertFails("spool.directory", .notOwnerOnly) {
            $0.spoolDirectory = { DoctorFileFacts(kind: .directory, mode: 0o755) }
        }
        try assertFails("spool.directory", .spoolFileNotOwnerOnly) {
            $0.spoolFile = { DoctorFileFacts(kind: .regularFile, mode: 0o644) }
        }
        try assertFails("spool.directory", .spoolFileNotOwnerOnly) {
            $0.spoolFile = { DoctorFileFacts(kind: .symlink, mode: 0o600) }
        }
        try assertFails("spool.directory", .spoolFileNotOwnerOnly) {
            $0.spoolFile = { DoctorFileFacts(kind: .regularFile, ownedByCurrentUser: false, mode: 0o600) }
        }
    }

    func testPreferenceDomainFailClosedCases() throws {
        try assertFails("settings.preferences", .recordingDomainUnavailable) {
            $0.preferencesDomainAvailable = { false }
        }
        try assertFails("settings.preferences", .recordingDomainUnreadable) {
            $0.preferencesEvidence = { [.unreadable] }
        }
        try assertFails("settings.preferences", .recordingDomainUnreadable) {
            $0.preferencesEvidence = { [] }
        }
        try assertFails("settings.preferences", .legacyDomainUnreadable) {
            $0.preferencesEvidence = { [.recorded(false), .unreadable] }
        }
    }

    func testAMissingClientFailsOnlyWhenItsHooksAreConfigured() throws {
        try assertFails("client.claude-code", .clientMissing) { $0.clientDetected = { _ in false } }
    }

    // MARK: Deliberate absence (rule 1: a choice is not a defect)

    /// No hooks anywhere, no relay entry, no stable copy: what a deliberate
    /// opt-out or a not-yet-given consent leaves behind.
    private func undecidedInstall(optedOut: Bool, consentPending: Bool) -> DoctorInputs {
        var inputs = healthy()
        inputs.providerStatus = {
            ProviderIntegrationManager.supportedProviders.map {
                ProviderIntegrationResult(
                    provider: $0, state: ["claude-code", "codex"].contains($0) ? .missing : .notDetected)
            }
        }
        inputs.relayPath = { .notInstalled }
        inputs.stableCopyUsable = { false }
        inputs.providerSetupOptedOut = { optedOut }
        inputs.integrationConsentPending = { consentPending }
        return inputs
    }

    func testAnOptOutReportsMissingHooksAsADecision() throws {
        let inputs = undecidedInstall(optedOut: true, consentPending: false)
        let report = DoctorReport.build(inputs: inputs)
        XCTAssertTrue(report.ok, "\(report.checks.filter { !$0.ok })")
        for id in ["hooks.claude-code", "hooks.codex", "relay.path", "relay.stableCopy"] {
            XCTAssertEqual(try check(id, inputs), DoctorCheck(id: id, ok: true, reason: .optedOut))
        }
        XCTAssertEqual(try check("hooks.gemini-cli", inputs).reason, .providerNotDetected)
    }

    func testPendingConsentReportsMissingHooksAsADecision() throws {
        let inputs = undecidedInstall(optedOut: false, consentPending: true)
        let report = DoctorReport.build(inputs: inputs)
        XCTAssertTrue(report.ok, "\(report.checks.filter { !$0.ok })")
        for id in ["hooks.claude-code", "hooks.codex", "relay.path", "relay.stableCopy"] {
            XCTAssertEqual(try check(id, inputs), DoctorCheck(id: id, ok: true, reason: .consentPending))
        }
    }

    func testTheOptOutOutranksPendingConsent() throws {
        let inputs = undecidedInstall(optedOut: true, consentPending: true)
        XCTAssertEqual(try check("hooks.codex", inputs).reason, .optedOut)
    }

    func testWithoutADecisionMissingHooksStayAFault() throws {
        let inputs = undecidedInstall(optedOut: false, consentPending: false)
        let report = DoctorReport.build(inputs: inputs)
        XCTAssertEqual(
            report.checks.filter { !$0.ok },
            [
                DoctorCheck(id: "hooks.claude-code", ok: false, reason: .hooksMissing),
                DoctorCheck(id: "hooks.codex", ok: false, reason: .hooksMissing),
                DoctorCheck(id: "relay.path", ok: false, reason: .relayNotInstalled),
                DoctorCheck(id: "relay.stableCopy", ok: false, reason: .stableCopyMissing),
            ])
    }

    /// A decision excuses absent hooks only. A broken configuration, a
    /// misdirected relay or a configured hook without its stable copy is
    /// still a fault, opt-out or not.
    func testADecisionNeverExcusesABrokenConfiguration() throws {
        for decision in [(true, false), (false, true)] {
            try assertFails("hooks.codex", .malformedConfiguration) {
                $0.providerSetupOptedOut = { decision.0 }
                $0.integrationConsentPending = { decision.1 }
                let original = $0.providerStatus
                $0.providerStatus = {
                    original().map {
                        $0.provider == "codex"
                            ? ProviderIntegrationResult(
                                provider: "codex", state: .missing, reason: .malformedConfiguration)
                            : $0
                    }
                }
            }
            try assertFails("hooks.codex", .degraded) {
                $0.providerSetupOptedOut = { decision.0 }
                $0.integrationConsentPending = { decision.1 }
                let original = $0.providerStatus
                $0.providerStatus = {
                    original().map {
                        $0.provider == "codex" ? ProviderIntegrationResult(provider: "codex", state: .degraded) : $0
                    }
                }
            }
            try assertFails("relay.path", .pointsElsewhere) {
                $0.providerSetupOptedOut = { decision.0 }
                $0.integrationConsentPending = { decision.1 }
                $0.relayPath = { .pointsElsewhere(installed: "/old/aism-relay") }
            }
            // claude-code stays configured in `healthy()`, so the copy is due.
            try assertFails("relay.stableCopy", .stableCopyMissing) {
                $0.providerSetupOptedOut = { decision.0 }
                $0.integrationConsentPending = { decision.1 }
                $0.stableCopyUsable = { false }
            }
        }
    }

    // MARK: Live facts

    func testFileFactsReadAModeWithoutWriting() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("aism-doctor-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("f")
        XCTAssertTrue(
            FileManager.default.createFile(
                atPath: file.path, contents: Data(), attributes: [.posixPermissions: 0o640]))

        XCTAssertEqual(
            DoctorFileFacts.inspect(path: directory.path),
            DoctorFileFacts(kind: .directory, ownedByCurrentUser: true, mode: 0o700))
        XCTAssertEqual(
            DoctorFileFacts.inspect(path: file.path),
            DoctorFileFacts(kind: .regularFile, ownedByCurrentUser: true, mode: 0o640))
        XCTAssertEqual(
            DoctorFileFacts.inspect(path: directory.appendingPathComponent("absent").path),
            .missing)
    }

    // MARK: Output contract

    func testJSONSchemaIsStableAndSorted() throws {
        var inputs = healthy()
        inputs.stableCopyUsable = { false }
        let data = DoctorReport.build(inputs: inputs).jsonData()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(
            text.hasPrefix(#"{"checks":[{"id":"hooks.claude-code","ok":true,"reason":"configured"}"#),
            text)
        XCTAssertTrue(text.hasSuffix(#"],"ok":false,"schemaVersion":1}"#), text)
        XCTAssertTrue(text.contains(#"{"id":"relay.stableCopy","ok":false,"reason":"stableCopyMissing"}"#))

        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["checks", "ok", "schemaVersion"])
        let checks = try XCTUnwrap(object["checks"] as? [[String: Any]])
        for check in checks {
            XCTAssertEqual(Set(check.keys), ["id", "ok", "reason"])
            let reason = try XCTUnwrap(check["reason"] as? String)
            XCTAssertNotNil(DoctorReason(rawValue: reason), "untyped reason \(reason)")
        }
        XCTAssertEqual(
            try JSONDecoder().decode(DoctorReport.self, from: data),
            DoctorReport.build(inputs: inputs))
    }

    func testTextOutputNamesEveryCheckAndTheVerdict() {
        let passing = DoctorReport.build(inputs: healthy()).textLines()
        XCTAssertEqual(passing.last, "doctor: all \(passing.count - 1) checks passed")
        XCTAssertTrue(passing.contains("ok\trelay.socket\tanswered"))

        var inputs = healthy()
        inputs.socket = { .missing }
        let failing = DoctorReport.build(inputs: inputs).textLines()
        XCTAssertTrue(failing.contains("FAIL\tsocket.permissions\tsocketMissing"))
        XCTAssertEqual(failing.last, "doctor: 1 of \(failing.count - 1) checks failed")
    }

    // MARK: Privacy

    /// Sensitive text placed in every input that can carry text must not reach
    /// either output form: not a prompt, a window title, a key, child output,
    /// a foreign provider id or a home path.
    func testSensitiveInputTextNeverReachesTheOutput() {
        let secrets = [
            "SECRET-PROMPT", "Window Title – private.swift", "sk-or-v1-0123456789abcdef",
            "/Users/someone", "STDERR-LEAK",
        ]
        let joined = secrets.joined(separator: " ")
        var inputs = healthy()
        inputs.providerStatus = {
            [
                ProviderIntegrationResult(
                    provider: "SECRET-PROMPT", state: .configured,
                    detectedVersion: joined, capabilities: secrets)
            ]
                + ProviderIntegrationManager.supportedProviders.map {
                    ProviderIntegrationResult(
                        provider: $0, state: .degraded,
                        detectedVersion: joined, capabilities: secrets)
                }
        }
        inputs.relayPath = { .pointsElsewhere(installed: "/Users/someone/SECRET-PROMPT/aism-relay") }
        inputs.relaySelfTest = {
            RelaySelfTestExecution(
                started: true, exitCode: 1,
                output: #"{"ok":false,"reason":"SECRET-PROMPT sk-or-v1-0123456789abcdef"} STDERR-LEAK"#,
                failure: .unrecognizedOutput)
        }
        inputs.stateInspection = {
            .repaired(
                .empty, droppedSessionKeys: ["SECRET-PROMPT"],
                sanitizedSessionKeys: ["Window Title – private.swift"],
                cappedSessionKeys: [])
        }

        let report = DoctorReport.build(inputs: inputs)
        let outputs = [
            String(decoding: report.jsonData(), as: UTF8.self),
            report.textLines().joined(separator: "\n"),
        ]
        for output in outputs {
            for secret in secrets + ["sk-or", "/Users/", "Title"] {
                XCTAssertFalse(output.contains(secret), "\(secret) leaked into \(output)")
            }
        }
        XCTAssertFalse(
            report.checks.contains { $0.id.contains("SECRET") },
            "only catalog provider ids may form a check id")
    }
}
