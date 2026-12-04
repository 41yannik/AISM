import Foundation

/// The three pages of first-run setup. Everything the user has to decide is
/// settled on `.tools` (integration consent) and `.features` (permissions and
/// preferences); `.welcome` decides nothing.
public enum OnboardingStep: String, CaseIterable, Codable, Sendable {
    case welcome
    case tools
    case features

    public var number: Int { (Self.allCases.firstIndex(of: self) ?? 0) + 1 }
    public static var count: Int { allCases.count }

    public var next: OnboardingStep? {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self), index + 1 < all.count else { return nil }
        return all[index + 1]
    }

    public var previous: OnboardingStep? {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self), index > 0 else { return nil }
        return all[index - 1]
    }

    /// Reads a stored step, including the values the three-step wizard of
    /// earlier builds wrote ("statusSource", "accessibility", "systemCheck").
    ///
    /// A legacy value never lands on `.features`: the integration consent is
    /// new, so anyone who stopped part-way through the old wizard is asked it
    /// before finishing. Missing and unknown values start at the beginning.
    public static func restoring(storedRaw raw: String?) -> OnboardingStep {
        guard let raw else { return .welcome }
        if let step = OnboardingStep(rawValue: raw) { return step }
        switch raw {
        case "accessibility", "systemCheck": return .tools
        default: return .welcome
        }
    }
}

/// Pure progression rules shared by the AppCore coordinator and its tests.
public struct OnboardingState: Equatable, Sendable {
    public var step: OnboardingStep
    /// The answer to "AISM bindet sich in erkannte Tools ein". On by default;
    /// it only takes effect when the user leaves the tools page.
    public var integrationConsent: Bool

    public init(step: OnboardingStep = .welcome, integrationConsent: Bool = true) {
        self.step = step
        self.integrationConsent = integrationConsent
    }

    public var canAdvance: Bool { step.next != nil }
    public var canFinish: Bool { step == .features }

    /// The consent value that has to be applied now, or nil when applying
    /// would change nothing. `lastApplied` is nil until a consent was applied
    /// in this setup run; for a user who already completed setup the caller
    /// passes their current state, so re-running the introduction never
    /// reinstalls or removes anything unless the answer actually changed.
    public func consentToApply(lastApplied: Bool?) -> Bool? {
        lastApplied == integrationConsent ? nil : integrationConsent
    }
}
