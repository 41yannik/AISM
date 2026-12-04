import Foundation

/// The settings pages, in sidebar order. The window always opens on
/// `.general` (operator decision 2026-10-01) unless another surface asks for
/// a page, e.g. the usage overview's "In den Einstellungen anmelden".
/// There is no diagnose page: AISM repairs itself, and repair tools in front
/// of a user were a dead end (same decision).
public enum SettingsPane: String, CaseIterable, Equatable, Sendable {
    case general, providers, permissions, privacy, about

    public var title: String {
        switch self {
        case .general: return "Allgemein"
        case .providers: return "Anbieter"
        case .permissions: return "Berechtigungen"
        case .privacy: return "Datenschutz"
        case .about: return "Über AISM"
        }
    }

    /// SF Symbol drawn white on a coloured tile, as in System Settings.
    public var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .providers: return "sparkles"
        case .permissions: return "hand.raised.fill"
        case .privacy: return "lock.fill"
        case .about: return "info.circle.fill"
        }
    }
}
