import Foundation

/// How the local self-test reads on the last setup page. Never a success
/// unless every check passed: a skipped or failed test shows as a warning.
public enum OnboardingSelfTestSummary: Equatable, Sendable {
    public struct Failure: Equatable, Sendable {
        public let title: String
        public let detail: String
        public let repair: String?
    }

    case notRun
    case running
    case passed(duration: TimeInterval)
    case failed([Failure])
    /// The user declined the integration, so there is nothing to test and no
    /// status will arrive. Shown as a warning, not as "bereit".
    case integrationDeclined

    public var isWarning: Bool {
        switch self {
        case .failed, .integrationDeclined: return true
        case .notRun, .running, .passed: return false
        }
    }

    public var isPassed: Bool {
        if case .passed = self { return true }
        return false
    }

    public static func from(_ report: OnboardingSelfTestReport) -> OnboardingSelfTestSummary {
        guard !report.passed else { return .passed(duration: report.duration) }
        return .failed(
            report.checks.filter { !$0.passed }.map {
                Failure(title: $0.check.failureTitle, detail: $0.detail, repair: $0.repairAction)
            })
    }
}

extension OnboardingSelfTestCheck {
    /// What a failing check is called. Never the success title: "Testsignal
    /// kommt an" in a failure line would read as the opposite of what happened.
    public var failureTitle: String {
        switch self {
        case .hookConfiguration: return "Statusquelle nicht verbunden"
        case .relayPath: return "App-Verbindung stimmt nicht"
        case .relayProcess: return "Lokaler Empfänger startet nicht"
        case .unixSocket: return "Testsignal kam nicht an"
        case .statePersistence: return "Statusspeicher nicht bereit"
        }
    }

    public var title: String {
        switch self {
        case .hookConfiguration: return "Statusquelle verbunden"
        case .relayPath: return "App-Verbindung stimmt"
        case .relayProcess: return "Lokaler Empfänger startet"
        case .unixSocket: return "Testsignal kommt an"
        case .statePersistence: return "Statusspeicher ist bereit"
        }
    }
}
