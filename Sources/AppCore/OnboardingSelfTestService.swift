import Foundation
import InstallerKit
import Persistence
import ServerKit

public enum OnboardingSelfTestCheck: String, CaseIterable, Sendable {
    case hookConfiguration
    case relayPath
    case relayProcess
    case unixSocket
    case statePersistence
}

public struct OnboardingSelfTestCheckResult: Equatable, Sendable {
    public var check: OnboardingSelfTestCheck
    public var passed: Bool
    public var detail: String
    public var repairAction: String?

    public init(
        check: OnboardingSelfTestCheck,
        passed: Bool,
        detail: String,
        repairAction: String? = nil
    ) {
        self.check = check
        self.passed = passed
        self.detail = detail
        self.repairAction = repairAction
    }
}

public struct OnboardingSelfTestReport: Equatable, Sendable {
    public var checks: [OnboardingSelfTestCheckResult]
    public var duration: TimeInterval
    public var passed: Bool { checks.allSatisfy(\.passed) }

    public init(checks: [OnboardingSelfTestCheckResult], duration: TimeInterval) {
        self.checks = checks
        self.duration = duration
    }
}

public struct RelaySelfTestExecution: Equatable, Sendable {
    public var started: Bool
    public var exitCode: Int32?
    public var output: String
    public var failure: RelaySelfTestFailure?

    public init(
        started: Bool,
        exitCode: Int32?,
        output: String,
        failure: RelaySelfTestFailure? = nil
    ) {
        self.started = started
        self.exitCode = exitCode
        self.output = output
        self.failure = failure
    }
}

/// Closed failure vocabulary for the child-process boundary. Raw stderr is
/// deliberately not part of this value: onboarding must never render
/// arbitrary child output or local paths as user-facing copy.
public enum RelaySelfTestFailure: Equatable, Sendable {
    case launchFailed
    case timedOut
    case probe(HealthProbeFailure)
    case unrecognizedOutput
}

public protocol OnboardingSelfTesting: Sendable {
    func run() async -> OnboardingSelfTestReport
}

/// Aggregates existing read-only health sources with a spawned invocation of
/// the exact relay executable. The child runs `aism self-test`; it never sends
/// a provider event and is force-bounded below the two-second UX budget.
public final class OnboardingSelfTestService: OnboardingSelfTesting, @unchecked Sendable {
    public typealias HookStatus = @Sendable () -> HookInstaller.HookInstallationStatus
    public typealias Integration = @Sendable () -> IntegrationStatus
    public typealias Persistence = @Sendable () async -> PersistenceHealth
    public typealias RelayRunner = @Sendable () async -> RelaySelfTestExecution

    private let hookStatus: HookStatus
    private let integrationStatus: Integration
    private let persistenceHealth: Persistence
    private let relayRunner: RelayRunner
    private let now: @Sendable () -> Date

    public init(
        hookStatus: @escaping HookStatus,
        integrationStatus: @escaping Integration,
        persistenceHealth: @escaping Persistence,
        relayRunner: @escaping RelayRunner,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.hookStatus = hookStatus
        self.integrationStatus = integrationStatus
        self.persistenceHealth = persistenceHealth
        self.relayRunner = relayRunner
        self.now = now
    }

    public convenience init(
        settingsURL: URL,
        relayInvocation: RelayInvocation,
        socketPath: String,
        persistenceHealth: @escaping Persistence
    ) {
        self.init(
            hookStatus: {
                HookInstaller.status(settingsURL: settingsURL, relayInvocation: relayInvocation)
            },
            integrationStatus: {
                RelayPathCheck.live(
                    installedRelayCommands: HookInstaller.installedRelayCommands(
                        settingsURL: settingsURL),
                    expected: relayInvocation.displayCommand)
            },
            persistenceHealth: persistenceHealth,
            relayRunner: {
                await Self.runRelayExecutable(
                    relayInvocation.executable, socketPath: socketPath, timeout: 1.7)
            })
    }

    public func run() async -> OnboardingSelfTestReport {
        let startedAt = now()
        let hooks = hookResult(hookStatus())
        let integration = integrationResult(integrationStatus())
        async let persistence = persistenceResult(persistenceHealth())
        let execution = await relayRunner()
        let relay = relayResult(execution)
        let socket = socketResult(execution)
        return await OnboardingSelfTestReport(
            checks: [hooks, integration, relay, socket, persistence],
            duration: max(0, now().timeIntervalSince(startedAt)))
    }

    private func hookResult(
        _ status: HookInstaller.HookInstallationStatus
    ) -> OnboardingSelfTestCheckResult {
        switch status {
        case .complete:
            return .init(
                check: .hookConfiguration, passed: true,
                detail: "Statusquelle ist vollständig verbunden.")
        case .missing:
            return .init(
                check: .hookConfiguration, passed: false,
                detail: "Die lokale Statusquelle fehlt.",
                repairAction: "Statusquelle in Schritt 1 verbinden.")
        case .partial(let missing, _):
            return .init(
                check: .hookConfiguration, passed: false,
                detail: "Es fehlen \(missing.count) lokale Ereignisse.",
                repairAction: "AISM richtet die Statusquelle in Schritt 1 automatisch ein.")
        case .disabledGlobally:
            return .init(
                check: .hookConfiguration, passed: false,
                detail: "Claude Code hat Hooks global deaktiviert.",
                repairAction: "Hooks in Claude Code aktivieren und erneut prüfen.")
        case .malformed:
            return .init(
                check: .hookConfiguration, passed: false,
                detail: "Die Claude-Hook-Konfiguration ist ungültig.",
                repairAction: "Hook-Struktur prüfen und Schritt 1 wiederholen.")
        case .unreadable:
            return .init(
                check: .hookConfiguration, passed: false,
                detail: "Die Claude-Einstellungen sind nicht lesbar.",
                repairAction: "Dateirechte prüfen und Schritt 1 wiederholen.")
        }
    }

    private func integrationResult(_ status: IntegrationStatus) -> OnboardingSelfTestCheckResult {
        switch status {
        case .matches:
            return .init(
                check: .relayPath, passed: true,
                detail: "Relay zeigt auf diese Installation.")
        case .pointsElsewhere(let installed):
            return .init(
                check: .relayPath, passed: false,
                detail: "Relay zeigt auf: \(installed)",
                repairAction: "AISM richtet die Statusquelle automatisch neu ein.")
        case .brokenTarget(let installed, _):
            return .init(
                check: .relayPath, passed: false,
                detail: "Das eingetragene Zielprogramm fehlt: \(installed)",
                repairAction: "AISM richtet die Statusquelle automatisch neu ein.")
        case .notInstalled:
            return .init(
                check: .relayPath, passed: false,
                detail: "Kein Relay-Pfad ist installiert.",
                repairAction: "Statusquelle in Schritt 1 verbinden.")
        }
    }

    private func relayResult(_ execution: RelaySelfTestExecution) -> OnboardingSelfTestCheckResult {
        if execution.started {
            return .init(
                check: .relayProcess, passed: true,
                detail: "Der lokale Relay-Prozess startet.")
        }
        return .init(
            check: .relayProcess, passed: false,
            detail: "Relay konnte nicht gestartet werden.",
            repairAction: "Bundle-Pfad und Ausführungsrechte prüfen.")
    }

    private func socketResult(_ execution: RelaySelfTestExecution) -> OnboardingSelfTestCheckResult {
        if Self.socketAnswered(execution) {
            return .init(
                check: .unixSocket, passed: true,
                detail: "Der lokale Socket hat auf die Prüfanfrage geantwortet.")
        }
        return .init(
            check: .unixSocket, passed: false,
            detail: Self.socketFailureDetail(execution.failure),
            repairAction: "AISessionMonitor neu starten und den Test wiederholen.")
    }

    /// The one rule for "the socket answered the relay's probe", shared with
    /// `DoctorReport` so the CLI doctor and onboarding cannot disagree.
    static func socketAnswered(_ execution: RelaySelfTestExecution) -> Bool {
        execution.started && execution.exitCode == 0
            && selfTestSucceeded(execution.output)
    }

    private static func selfTestSucceeded(_ output: String) -> Bool {
        guard let data = output.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return object["ok"] as? Bool == true
    }

    private static func socketFailureDetail(_ failure: RelaySelfTestFailure?) -> String {
        switch failure {
        case .timedOut:
            return "Der lokale Test hat das Zeitlimit überschritten."
        case .probe(.socketCreationFailed):
            return "Der lokale Socket konnte nicht geöffnet werden."
        case .probe(.socketPathTooLong):
            return "Der Pfad zum lokalen Socket ist zu lang."
        case .probe(.connectionFailed):
            return "Der lokale Socket nimmt keine Verbindung an."
        case .probe(.writeFailed):
            return "Die Prüfanfrage konnte nicht gesendet werden."
        case .probe(.timeout):
            return "Der lokale Socket hat nicht rechtzeitig geantwortet."
        case .probe(.responseTooLarge):
            return "Die Antwort des lokalen Sockets war unerwartet groß."
        case .probe(.invalidResponse):
            return "Der lokale Socket hat unerwartet geantwortet."
        case .probe(.nonceMismatch):
            return "Die Antwort des lokalen Sockets gehörte nicht zu dieser Prüfung."
        case .launchFailed, .unrecognizedOutput, nil:
            return "Der lokale Socket hat nicht korrekt geantwortet."
        }
    }

    private static func probeFailure(from output: String) -> HealthProbeFailure? {
        guard let data = output.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            object["ok"] as? Bool == false,
            let reason = object["reason"] as? String
        else { return nil }
        return HealthProbeFailure(rawValue: reason)
    }

    private func persistenceResult(
        _ health: PersistenceHealth
    ) -> OnboardingSelfTestCheckResult {
        switch health {
        case .healthy:
            return .init(
                check: .statePersistence, passed: true,
                detail: "Lokaler Statusspeicher ist gesund.")
        case .degraded(_, let issue), .unavailable(let issue):
            return .init(
                check: .statePersistence, passed: false,
                detail: "Statusspeicher meldet: \(issue.rawValue)",
                repairAction: "Speicherplatz und Zugriffsrechte prüfen.")
        }
    }

    private static func runRelayExecutable(
        _ executable: String,
        socketPath: String,
        timeout: TimeInterval
    ) async -> RelaySelfTestExecution {
        await Task.detached(priority: .userInitiated) {
            Self.runRelayExecutableBlocking(executable, socketPath: socketPath, timeout: timeout)
        }.value
    }

    /// Spawns `<executable> self-test --socket <path>` and waits at most
    /// `timeout`. Blocking, for the CLI `doctor`; onboarding reaches it through
    /// the detached task above. The child's output is kept only for the typed
    /// verdict and never leaves this value as text.
    public static func runRelayExecutableBlocking(
        _ executable: String,
        socketPath: String,
        timeout: TimeInterval
    ) -> RelaySelfTestExecution {
        // nosemgrep: aism-process-construction -- executable is a parameter; both callers (self-test runner above, aism doctor in main.swift) pass RelayInvocation.executable, the installed relay path, with fixed argv; output kept only for the typed verdict, bounded by timeout
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["self-test", "--socket", socketPath]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
        } catch {
            return RelaySelfTestExecution(
                started: false, exitCode: nil, output: "",
                failure: .launchFailed)
        }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            process.waitUntilExit()
            return RelaySelfTestExecution(
                started: true, exitCode: process.terminationStatus, output: "",
                failure: .timedOut)
        }
        let output = String(
            decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return RelaySelfTestExecution(
            started: true, exitCode: process.terminationStatus, output: output,
            failure: process.terminationStatus == 0
                ? nil
                : Self.probeFailure(from: output).map(RelaySelfTestFailure.probe)
                    ?? .unrecognizedOutput)
    }
}
