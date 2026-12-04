/// The ChatGPT plan Codex reports in `rate_limits.plan_type` of its session
/// logs, mapped onto a fixed allowlist. Any other value maps to nil, so raw
/// provider text never reaches the UI.
public enum CodexPlan: String, CaseIterable, Equatable, Sendable {
    case free, plus, pro, team, business, enterprise, edu

    public init?(planType raw: String?) {
        guard let raw else { return nil }
        self.init(rawValue: raw.trimmingCharacters(in: .whitespaces).lowercased())
    }

    /// Fixed display label, e.g. "Pro".
    public var label: String {
        switch self {
        case .free: return "Free"
        case .plus: return "Plus"
        case .pro: return "Pro"
        case .team: return "Team"
        case .business: return "Business"
        case .enterprise: return "Enterprise"
        case .edu: return "Edu"
        }
    }
}
