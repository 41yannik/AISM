import XCTest
import DomainCore
import InstallerKit
import Persistence
import ServerKit
import SessionStoreKit
@testable import AppCore

final class OnboardingSelfTestServiceTests: XCTestCase {
    func testAllHealthyInputsProduceOrderedPassingReport() async {
        let service = OnboardingSelfTestService(
            hookStatus: { .complete },
            integrationStatus: { .matches },
            persistenceHealth: { .healthy(lastSuccessfulWrite: .distantPast) },
            relayRunner: {
                RelaySelfTestExecution(
                    started: true, exitCode: 0,
                    output: #"{"nonce":"abc","ok":true}"#)
            })

        let report = await service.run()

        XCTAssertTrue(report.passed)
        XCTAssertEqual(report.checks.map(\.check), OnboardingSelfTestCheck.allCases)
        XCTAssertTrue(report.checks.allSatisfy(\.passed))
    }

    func testFailuresCarryDirectRepairGuidance() async {
        let service = OnboardingSelfTestService(
            hookStatus: { .partial(missing: ["Stop"], conflicting: []) },
            integrationStatus: { .pointsElsewhere(installed: "/old/aism relay") },
            persistenceHealth: { .degraded(lastSuccessfulWrite: nil, issue: .diskFull) },
            relayRunner: {
                RelaySelfTestExecution(
                    started: false, exitCode: nil, output: "",
                    failure: .launchFailed)
            })

        let report = await service.run()

        XCTAssertFalse(report.passed)
        XCTAssertTrue(report.checks.allSatisfy { !$0.passed })
        XCTAssertTrue(report.checks.allSatisfy { $0.repairAction != nil })
        XCTAssertTrue(report.checks.first { $0.check == .relayPath }?.detail.contains("/old/aism") == true)
    }

    func testSocketFailureDoesNotMisreportRelayStartFailure() async {
        let service = OnboardingSelfTestService(
            hookStatus: { .complete },
            integrationStatus: { .matches },
            persistenceHealth: { .healthy(lastSuccessfulWrite: .distantPast) },
            relayRunner: {
                RelaySelfTestExecution(
                    started: true, exitCode: 1,
                    output: #"{"ok":false,"reason":"timeout"}"#,
                    failure: .probe(.timeout))
            })
        let report = await service.run()
        XCTAssertEqual(report.checks.first { $0.check == .relayProcess }?.passed, true)
        XCTAssertEqual(report.checks.first { $0.check == .unixSocket }?.passed, false)
    }

    func testEveryTypedProbeFailureHasLocalizedCopy() async {
        let expected: [HealthProbeFailure: String] = [
            .socketCreationFailed: "Der lokale Socket konnte nicht geöffnet werden.",
            .socketPathTooLong: "Der Pfad zum lokalen Socket ist zu lang.",
            .connectionFailed: "Der lokale Socket nimmt keine Verbindung an.",
            .writeFailed: "Die Prüfanfrage konnte nicht gesendet werden.",
            .timeout: "Der lokale Socket hat nicht rechtzeitig geantwortet.",
            .responseTooLarge: "Die Antwort des lokalen Sockets war unerwartet groß.",
            .invalidResponse: "Der lokale Socket hat unerwartet geantwortet.",
            .nonceMismatch: "Die Antwort des lokalen Sockets gehörte nicht zu dieser Prüfung.",
        ]

        XCTAssertEqual(expected.count, 8, "all HealthProbeFailure cases are mapped")
        for (failure, detail) in expected {
            let report = await self.report(
                execution: .init(
                    started: true, exitCode: 1, output: "",
                    failure: .probe(failure)))
            XCTAssertEqual(
                report.checks.first { $0.check == .unixSocket }?.detail,
                detail,
                "\(failure)")
        }
    }

    func testRawOrUnknownChildOutputNeverReachesOnboardingCopy() async {
        let rawOutputs = [
            #"{"ok":false,"reason":"new_failure"}"#,
            "SECRET=/private/example token=do-not-render",
            "Traceback: \"boom\" { local_path: /Users/example }",
            "",
        ]

        for raw in rawOutputs {
            let report = await self.report(
                execution: .init(
                    started: true, exitCode: 1, output: raw,
                    failure: .unrecognizedOutput))
            let detail = report.checks.first { $0.check == .unixSocket }?.detail
            XCTAssertEqual(detail, "Der lokale Socket hat nicht korrekt geantwortet.")
            XCTAssertFalse(detail?.contains(raw) == true && !raw.isEmpty, raw)
        }
    }

    func testPassingCopyClaimsOnlyTheChildProbeResult() async {
        for output in [#"{"ok":true}"#, #"{"nonce":"abc","ok":true}"#] {
            let report = await self.report(
                execution: .init(started: true, exitCode: 0, output: output))
            let socket = report.checks.first { $0.check == .unixSocket }
            XCTAssertEqual(socket?.passed, true)
            XCTAssertEqual(
                socket?.detail,
                "Der lokale Socket hat auf die Prüfanfrage geantwortet.")
            XCTAssertFalse(socket?.detail.localizedCaseInsensitiveContains("nonce") == true)
        }
    }

    func testSuccessRequiresAJSONBooleanNotAStringFragment() async {
        for output in [
            #"{"message":"embedded \\"ok\\":true text"}"#,
            #"{"ok":"true"}"#,
            #"garbage {"ok":true}"#,
        ] {
            let report = await self.report(
                execution: .init(
                    started: true, exitCode: 0, output: output,
                    failure: .unrecognizedOutput))
            XCTAssertEqual(
                report.checks.first { $0.check == .unixSocket }?.passed,
                false,
                output)
        }
    }

    private func report(
        execution: RelaySelfTestExecution
    ) async -> OnboardingSelfTestReport {
        await OnboardingSelfTestService(
            hookStatus: { .complete },
            integrationStatus: { .matches },
            persistenceHealth: { .healthy(lastSuccessfulWrite: .distantPast) },
            relayRunner: { execution }
        )
        .run()
    }
}

/// Real executable + real Unix receiver. The focused command is intentionally
/// the class name, so it cannot silently select only the injected service
/// tests:
///
///     swift test --filter OnboardingSelfTestSocketEndToEndTests
final class OnboardingSelfTestSocketEndToEndTests: XCTestCase {
    private final class NullStore: StatePersisting, @unchecked Sendable {
        func loadForWriter() -> MonitorState? { nil }
        func save(_ state: MonitorState) throws {}
    }

    private var relayBinaryURL: URL {
        for bundle in Bundle.allBundles where bundle.bundlePath.hasSuffix(".xctest") {
            return bundle.bundleURL.deletingLastPathComponent()
                .appendingPathComponent("aism-relay")
        }
        return URL(fileURLWithPath: "/nonexistent/aism-relay")
    }

    private var directory: URL!

    override func setUpWithError() throws {
        directory = URL(
            fileURLWithPath: "/private/tmp/aism-onboard-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: relayBinaryURL.path))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func service(socketPath: String) -> OnboardingSelfTestService {
        OnboardingSelfTestService(
            settingsURL: directory.appendingPathComponent("settings.json"),
            relayInvocation: RelayInvocation(executable: relayBinaryURL.path, arguments: []),
            socketPath: socketPath,
            persistenceHealth: { .healthy(lastSuccessfulWrite: .distantPast) })
    }

    func testRealRelayPassesAgainstReceiverWithoutCreatingASession() async throws {
        let socketPath = directory.appendingPathComponent("receiver.sock").path
        let server = EventSocketServer(
            socketPath: socketPath,
            store: SessionStore(persistence: NullStore()))
        try server.start()
        defer { server.stop() }

        let report = await service(socketPath: socketPath).run()

        XCTAssertEqual(
            report.checks.first { $0.check == .relayProcess }?.passed,
            true)
        let socket = report.checks.first { $0.check == .unixSocket }
        XCTAssertEqual(socket?.passed, true, socket?.detail ?? "missing socket row")
        XCTAssertEqual(
            socket?.detail,
            "Der lokale Socket hat auf die Prüfanfrage geantwortet.")
        let diagnostics = server.diagnosticsSnapshot()
        XCTAssertEqual(diagnostics.linesRead, 0, "health probes are not provider events")
        XCTAssertEqual(diagnostics.enqueued, 0)
    }

    func testRealRelayFailureIsLocalizedAndBounded() async {
        let socketPath = directory.appendingPathComponent("offline.sock").path
        let startedAt = Date()

        let report = await service(socketPath: socketPath).run()

        XCTAssertLessThan(Date().timeIntervalSince(startedAt), 3)
        let socket = report.checks.first { $0.check == .unixSocket }
        XCTAssertEqual(socket?.passed, false)
        XCTAssertEqual(socket?.detail, "Der lokale Socket nimmt keine Verbindung an.")
        XCTAssertFalse(socket?.detail.contains("{") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath))
        XCTAssertFalse(
            FileManager.default.fileExists(
                atPath: directory.appendingPathComponent("settings.json").path),
            "the check never installs into the isolated provider home")
    }

    func testRealRelaySelfTestDoesNotReadStandardInput() throws {
        let socketPath = directory.appendingPathComponent("stdin.sock").path
        let server = EventSocketServer(
            socketPath: socketPath,
            store: SessionStore(persistence: NullStore()))
        try server.start()
        defer { server.stop() }

        let input = Pipe()
        let output = Pipe()
        // nosemgrep: aism-process-construction -- test runs the built relay self-test with fixed argv
        let process = Process()
        process.executableURL = relayBinaryURL
        process.arguments = ["self-test", "--socket", socketPath]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        try process.run()

        let deadline = Date().addingTimeInterval(3)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        let exitedWithoutInput = !process.isRunning
        if process.isRunning { process.terminate() }
        process.waitUntilExit()
        try? input.fileHandleForWriting.close()

        let text = String(
            decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        XCTAssertTrue(exitedWithoutInput, "self-test waited for stdin that remained open")
        XCTAssertEqual(process.terminationStatus, 0, text)
        XCTAssertEqual(server.diagnosticsSnapshot().linesRead, 0)
    }
}
