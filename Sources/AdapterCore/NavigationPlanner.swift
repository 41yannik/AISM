import Foundation
import DomainCore

public enum RefuseReason: Equatable {
    case ambiguous
    case unbound
    case stale
    case notFresh
    case noResolution
    case unavailable(AvailabilityReason)
}

public enum NavigationPlan: Equatable {
    case navigate(target: WindowFingerprint)
    case refuse(RefuseReason)
}

/// Transactional navigation, step 1: only a unique AND fresh resolution may
/// navigate; everything else refuses with a reason the UI can show.
/// Auto-navigation does not exist; plans are made on explicit clicks only.
public enum NavigationPlanner {
    public static func plan(
        _ resolution: WindowResolution?, now: Date, freshness: TimeInterval = 10
    ) -> NavigationPlan {
        guard let resolution else { return .refuse(.noResolution) }
        switch resolution {
        case .unique(let candidate, _, _):
            let age = now.timeIntervalSince(candidate.capturedAt)
            guard age >= 0, age <= freshness else {
                return .refuse(.notFresh)
            }
            return .navigate(target: candidate)
        case .ambiguous:
            return .refuse(.ambiguous)
        case .unbound:
            return .refuse(.unbound)
        case .stale:
            return .refuse(.stale)
        case .unavailable(let reason):
            return .refuse(.unavailable(reason))
        }
    }
}
