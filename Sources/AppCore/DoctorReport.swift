import Darwin
import Foundation
import InstallerKit
import Persistence
import ServerKit
import UIModel

/// Closed vocabulary for every `aism doctor` verdict. The output carries only
/// these raw values, never text from a provider, a child process or the
/// filesystem, so no prompt, title, path or key can leave through a reason.
public enum DoctorReason: String, Codable, CaseIterable, Sendable {
    // Passing verdicts.
    case configured
    case providerNotDetected
    case matches
    case notApplicable
    case present
    case started
    case answered
    case missing
    case readable
    case readableWithRepair
    case ownerOnly
    case clientDetected
    case clientNotDetected
    /// The user removed the hooks and has not installed since: a decision,
    /// not a fault.
    case optedOut
    /// First-run setup has not yet asked for the integration consent, so no
    /// hook is expected yet.
    case consentPending

    // Hook configuration.
    case hooksMissing
    case degraded
    case blocked
    case statusUnavailable
    case configurationConflict
    case malformedConfiguration
    case managedPolicy
    case unreadableConfiguration
    case receiverUnavailable
    case unsafeReceiver
    case brokenRelayTarget
    case socketPathTooLong
    case automaticWriteBudgetExhausted
    case unsafePermissions
    case developmentIsolation

    // Relay path and stable copy.
    case pointsElsewhere
    case brokenTarget
    case relayNotInstalled
    case stableCopyMissing

    // Relay process self-test.
    case launchFailed
    case timedOut
    case unrecognizedOutput
    case socketCreationFailed
    case connectionFailed
    case writeFailed
    case probeTimeout
    case responseTooLarge
    case invalidResponse
    case nonceMismatch

    // State compatibility.
    case newerSchema
    case unreadable
    case corrupt

    // Socket and spool permissions.
    case socketMissing
    case notASocket
    case directoryMissing
    case notADirectory
    case foreignOwner
    case notOwnerOnly
    case spoolFileNotOwnerOnly

    // Preference domains (the SettingsStore fail-closed cases).
    case recordingDomainUnavailable
    case recordingDomainUnreadable
    case legacyDomainUnreadable

    // Provider clients.
    case clientMissing
}

public struct DoctorCheck: Codable, Equatable, Sendable {
    public var id: String
    public var ok: Bool
    public var reason: DoctorReason

    public init(id: String, ok: Bool, reason: DoctorReason) {
        self.id = id
        self.ok = ok
        self.reason = reason
    }
}

/// What `lstat` says about one path, reduced to the facts the permission
/// checks decide on. No path is kept.
public struct DoctorFileFacts: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case missing, socket, directory, regularFile, symlink, other
    }

    public var kind: Kind
    public var ownedByCurrentUser: Bool
    /// Permission bits only (`st_mode & 0o7777`).
    public var mode: UInt16

    public init(kind: Kind, ownedByCurrentUser: Bool = true, mode: UInt16 = 0) {
        self.kind = kind
        self.ownedByCurrentUser = ownedByCurrentUser
        self.mode = mode
    }

    public static let missing = DoctorFileFacts(kind: .missing)

    /// Reads the facts without following a symlink and without writing.
    public static func inspect(path: String) -> DoctorFileFacts {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .missing }
        let kind: Kind
        switch info.st_mode & S_IFMT {
        case S_IFSOCK: kind = .socket
        case S_IFDIR: kind = .directory
        case S_IFREG: kind = .regularFile
        case S_IFLNK: kind = .symlink
        default: kind = .other
        }
        return DoctorFileFacts(
            kind: kind,
            ownedByCurrentUser: info.st_uid == getuid(),
            mode: UInt16(info.st_mode & 0o7777))
    }
}

/// The read-only evidence `DoctorReport.build` turns into checks. Every
/// closure is a read; the CLI supplies live ones, the tests fixed ones.
public struct DoctorInputs {
    public var providerStatus: () -> [ProviderIntegrationResult]
    public var relayPath: () -> IntegrationStatus
    public var stableCopyUsable: () -> Bool
    public var relaySelfTest: () -> RelaySelfTestExecution
    public var stateInspection: () -> FileStateStore.InspectionResult
    public var socket: () -> DoctorFileFacts
    public var spoolDirectory: () -> DoctorFileFacts
    public var spoolFile: () -> DoctorFileFacts
    /// False when the recording preference domain could not be opened.
    public var preferencesDomainAvailable: () -> Bool
    /// `SettingsStore.providerSetupOptOutEvidencePerDomain`: the recording
    /// domain first, then every legacy domain.
    public var preferencesEvidence: () -> [StoredFlag]
    public var clientDetected: (String) -> Bool
    /// A readable recorded opt-out (`StoredFlag.recorded(true)` in the union).
    /// An unreadable domain is not a decision; `settings.preferences` fails it.
    public var providerSetupOptedOut: () -> Bool
    /// `SettingsStore.integrationConsentPending`.
    public var integrationConsentPending: () -> Bool

    public init(
        providerStatus: @escaping () -> [ProviderIntegrationResult],
        relayPath: @escaping () -> IntegrationStatus,
        stableCopyUsable: @escaping () -> Bool,
        relaySelfTest: @escaping () -> RelaySelfTestExecution,
        stateInspection: @escaping () -> FileStateStore.InspectionResult,
        socket: @escaping () -> DoctorFileFacts,
        spoolDirectory: @escaping () -> DoctorFileFacts,
        spoolFile: @escaping () -> DoctorFileFacts,
        preferencesDomainAvailable: @escaping () -> Bool,
        preferencesEvidence: @escaping () -> [StoredFlag],
        clientDetected: @escaping (String) -> Bool,
        providerSetupOptedOut: @escaping () -> Bool,
        integrationConsentPending: @escaping () -> Bool
    ) {
        self.providerStatus = providerStatus
        self.relayPath = relayPath
        self.stableCopyUsable = stableCopyUsable
        self.relaySelfTest = relaySelfTest
        self.stateInspection = stateInspection
        self.socket = socket
        self.spoolDirectory = spoolDirectory
        self.spoolFile = spoolFile
        self.preferencesDomainAvailable = preferencesDomainAvailable
        self.preferencesEvidence = preferencesEvidence
        self.clientDetected = clientDetected
        self.providerSetupOptedOut = providerSetupOptedOut
        self.integrationConsentPending = integrationConsentPending
    }
}

/// `aism doctor`: a read-only self-check of one installation. It decides only;
/// it never repairs, installs, syncs or writes, and it opens no network path.
public struct DoctorReport: Codable, Equatable, Sendable {
    public static let schemaVersion = 1

    public var schemaVersion: Int
    public var ok: Bool
    public var checks: [DoctorCheck]

    public init(checks: [DoctorCheck]) {
        self.schemaVersion = Self.schemaVersion
        self.ok = checks.allSatisfy(\.ok)
        self.checks = checks
    }

    /// Fixed provider order. Check ids are built only from this list, so a
    /// provider id from any other source can never reach the output.
    public static let providers = ProviderIntegrationManager.supportedProviders

    public static func build(inputs: DoctorInputs) -> DoctorReport {
        let statuses = inputs.providerStatus()
        var byProvider: [String: ProviderIntegrationResult] = [:]
        for status in statuses where byProvider[status.provider] == nil {
            byProvider[status.provider] = status
        }
        // A deliberate absence of hooks. The opt-out outranks the pending
        // consent: it is the later and more explicit answer.
        let decision: DoctorReason? =
            inputs.providerSetupOptedOut()
            ? .optedOut
            : (inputs.integrationConsentPending() ? .consentPending : nil)
        var checks: [DoctorCheck] = providers.map {
            hookCheck(provider: $0, status: byProvider[$0], decision: decision)
        }
        checks.append(
            relayPathCheck(
                inputs.relayPath(), claudeState: byProvider["claude-code"]?.state,
                decision: decision))
        let anyConfigured = providers.contains { isConfigured(byProvider[$0]?.state) }
        checks.append(
            stableCopyCheck(
                usable: inputs.stableCopyUsable(), anyConfigured: anyConfigured, decision: decision))
        let execution = inputs.relaySelfTest()
        checks.append(
            execution.started
                ? DoctorCheck(id: "relay.process", ok: true, reason: .started)
                : DoctorCheck(id: "relay.process", ok: false, reason: .launchFailed))
        checks.append(relaySocketCheck(execution))
        checks.append(stateCheck(inputs.stateInspection()))
        checks.append(socketCheck(inputs.socket()))
        checks.append(spoolCheck(directory: inputs.spoolDirectory(), file: inputs.spoolFile()))
        checks.append(
            preferencesCheck(
                available: inputs.preferencesDomainAvailable(),
                evidence: inputs.preferencesEvidence()))
        checks.append(
            contentsOf: providers.map { provider in
                clientCheck(
                    provider: provider,
                    detected: inputs.clientDetected(provider),
                    hooksConfigured: isConfigured(byProvider[provider]?.state))
            })
        return DoctorReport(checks: checks)
    }

    /// Stable, sorted-key JSON. The schema is `schemaVersion`, `ok` and
    /// `checks[]` of `{id, ok, reason}`.
    public func jsonData() -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Encoding a struct of strings, bools and ints cannot fail.
        return (try? encoder.encode(self)) ?? Data()
    }

    /// One line per check plus a verdict line, for a terminal.
    public func textLines() -> [String] {
        let failed = checks.filter { !$0.ok }.count
        return checks.map { "\($0.ok ? "ok" : "FAIL")\t\($0.id)\t\($0.reason.rawValue)" }
            + [
                failed == 0
                    ? "doctor: all \(checks.count) checks passed"
                    : "doctor: \(failed) of \(checks.count) checks failed"
            ]
    }

    // MARK: Checks

    private static func isConfigured(_ state: ProviderConfigurationState?) -> Bool {
        state == .configured || state == .unchanged
    }

    /// - Parameter decision: `.optedOut` or `.consentPending` when the user's
    ///   own choice explains missing hooks. Only a plain `missing` state is
    ///   excused; a broken or blocked configuration stays a fault.
    static func hookCheck(
        provider: String, status: ProviderIntegrationResult?, decision: DoctorReason? = nil
    ) -> DoctorCheck {
        let id = "hooks.\(provider)"
        guard let status else { return DoctorCheck(id: id, ok: false, reason: .statusUnavailable) }
        switch status.state {
        case .configured, .unchanged:
            return DoctorCheck(id: id, ok: true, reason: .configured)
        case .notDetected:
            return DoctorCheck(id: id, ok: true, reason: .providerNotDetected)
        case .missing:
            if let failure = reason(status.reason) {
                return DoctorCheck(id: id, ok: false, reason: failure)
            }
            if let decision { return DoctorCheck(id: id, ok: true, reason: decision) }
            return DoctorCheck(id: id, ok: false, reason: .hooksMissing)
        case .degraded:
            return DoctorCheck(id: id, ok: false, reason: reason(status.reason) ?? .degraded)
        case .blocked:
            return DoctorCheck(id: id, ok: false, reason: reason(status.reason) ?? .blocked)
        }
    }

    private static func reason(_ reason: ProviderConfigurationReason) -> DoctorReason? {
        switch reason {
        case .none: return nil
        case .configurationConflict: return .configurationConflict
        case .malformedConfiguration: return .malformedConfiguration
        case .managedPolicy: return .managedPolicy
        case .unreadableConfiguration: return .unreadableConfiguration
        case .receiverUnavailable: return .receiverUnavailable
        case .unsafeReceiver: return .unsafeReceiver
        case .brokenRelayTarget: return .brokenRelayTarget
        case .socketPathTooLong: return .socketPathTooLong
        case .automaticWriteBudgetExhausted: return .automaticWriteBudgetExhausted
        case .unsafePermissions: return .unsafePermissions
        case .developmentIsolation: return .developmentIsolation
        }
    }

    /// `RelayPathCheck` reads Claude's settings only. Without a Claude
    /// installation there is no relay entry to compare, which is not a fault.
    static func relayPathCheck(
        _ status: IntegrationStatus, claudeState: ProviderConfigurationState?,
        decision: DoctorReason? = nil
    ) -> DoctorCheck {
        let id = "relay.path"
        switch status {
        case .matches:
            return DoctorCheck(id: id, ok: true, reason: .matches)
        case .pointsElsewhere:
            return DoctorCheck(id: id, ok: false, reason: .pointsElsewhere)
        case .brokenTarget:
            return DoctorCheck(id: id, ok: false, reason: .brokenTarget)
        case .notInstalled:
            if claudeState == .notDetected {
                return DoctorCheck(id: id, ok: true, reason: .notApplicable)
            }
            if let decision { return DoctorCheck(id: id, ok: true, reason: decision) }
            return DoctorCheck(id: id, ok: false, reason: .relayNotInstalled)
        }
    }

    /// Hooks name the stable copy, so it is only expected once some hook is
    /// configured or no decision explains its absence.
    static func stableCopyCheck(
        usable: Bool, anyConfigured: Bool, decision: DoctorReason?
    ) -> DoctorCheck {
        let id = "relay.stableCopy"
        if usable { return DoctorCheck(id: id, ok: true, reason: .present) }
        if !anyConfigured, let decision { return DoctorCheck(id: id, ok: true, reason: decision) }
        return DoctorCheck(id: id, ok: false, reason: .stableCopyMissing)
    }

    static func relaySocketCheck(_ execution: RelaySelfTestExecution) -> DoctorCheck {
        let id = "relay.socket"
        if OnboardingSelfTestService.socketAnswered(execution) {
            return DoctorCheck(id: id, ok: true, reason: .answered)
        }
        let reason: DoctorReason
        switch execution.failure {
        case .launchFailed: reason = .launchFailed
        case .timedOut: reason = .timedOut
        case .unrecognizedOutput, nil: reason = .unrecognizedOutput
        case .probe(let failure):
            switch failure {
            case .socketCreationFailed: reason = .socketCreationFailed
            case .socketPathTooLong: reason = .socketPathTooLong
            case .connectionFailed: reason = .connectionFailed
            case .writeFailed: reason = .writeFailed
            case .timeout: reason = .probeTimeout
            case .responseTooLarge: reason = .responseTooLarge
            case .invalidResponse: reason = .invalidResponse
            case .nonceMismatch: reason = .nonceMismatch
            }
        }
        return DoctorCheck(id: id, ok: false, reason: reason)
    }

    static func stateCheck(_ inspection: FileStateStore.InspectionResult) -> DoctorCheck {
        let id = "state.compatibility"
        switch inspection {
        case .none: return DoctorCheck(id: id, ok: true, reason: .missing)
        case .ok: return DoctorCheck(id: id, ok: true, reason: .readable)
        case .repaired: return DoctorCheck(id: id, ok: true, reason: .readableWithRepair)
        case .newerSchema: return DoctorCheck(id: id, ok: false, reason: .newerSchema)
        case .unreadable: return DoctorCheck(id: id, ok: false, reason: .unreadable)
        case .corrupt: return DoctorCheck(id: id, ok: false, reason: .corrupt)
        }
    }

    private static let groupOrOtherBits: UInt16 = 0o077

    static func socketCheck(_ facts: DoctorFileFacts) -> DoctorCheck {
        let id = "socket.permissions"
        switch facts.kind {
        case .missing: return DoctorCheck(id: id, ok: false, reason: .socketMissing)
        case .socket: break
        default: return DoctorCheck(id: id, ok: false, reason: .notASocket)
        }
        guard facts.ownedByCurrentUser else {
            return DoctorCheck(id: id, ok: false, reason: .foreignOwner)
        }
        guard facts.mode & groupOrOtherBits == 0 else {
            return DoctorCheck(id: id, ok: false, reason: .notOwnerOnly)
        }
        return DoctorCheck(id: id, ok: true, reason: .ownerOnly)
    }

    /// The spool lives beside the socket; its directory must be the user's
    /// own 0700 directory and a present spool file must be owner-only.
    static func spoolCheck(directory: DoctorFileFacts, file: DoctorFileFacts) -> DoctorCheck {
        let id = "spool.directory"
        switch directory.kind {
        case .missing: return DoctorCheck(id: id, ok: false, reason: .directoryMissing)
        case .directory: break
        default: return DoctorCheck(id: id, ok: false, reason: .notADirectory)
        }
        guard directory.ownedByCurrentUser else {
            return DoctorCheck(id: id, ok: false, reason: .foreignOwner)
        }
        guard directory.mode & groupOrOtherBits == 0 else {
            return DoctorCheck(id: id, ok: false, reason: .notOwnerOnly)
        }
        if file.kind != .missing {
            guard file.kind == .regularFile, file.ownedByCurrentUser,
                file.mode & groupOrOtherBits == 0
            else {
                return DoctorCheck(id: id, ok: false, reason: .spoolFileNotOwnerOnly)
            }
        }
        return DoctorCheck(id: id, ok: true, reason: .ownerOnly)
    }

    static func preferencesCheck(available: Bool, evidence: [StoredFlag]) -> DoctorCheck {
        let id = "settings.preferences"
        guard available else {
            return DoctorCheck(id: id, ok: false, reason: .recordingDomainUnavailable)
        }
        guard let recording = evidence.first, recording != .unreadable else {
            return DoctorCheck(id: id, ok: false, reason: .recordingDomainUnreadable)
        }
        if evidence.dropFirst().contains(.unreadable) {
            return DoctorCheck(id: id, ok: false, reason: .legacyDomainUnreadable)
        }
        return DoctorCheck(id: id, ok: true, reason: .readable)
    }

    /// A missing client is only a fault when hooks are configured for it: an
    /// installation that does not use a provider is not broken.
    static func clientCheck(provider: String, detected: Bool, hooksConfigured: Bool) -> DoctorCheck {
        let id = "client.\(provider)"
        if detected { return DoctorCheck(id: id, ok: true, reason: .clientDetected) }
        return hooksConfigured
            ? DoctorCheck(id: id, ok: false, reason: .clientMissing)
            : DoctorCheck(id: id, ok: true, reason: .clientNotDetected)
    }
}
