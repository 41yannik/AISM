import Foundation

/// One thing the user can switch on during setup. Copy is deliberately the
/// same sentence pair as the Berechtigungen and Allgemein pages of the
/// settings: what it is for, and what it never does.
public struct OnboardingFeature: Equatable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case windowJump, terminalTab, windowTitles, startAtLogin, signalPresentation
    }

    public let kind: Kind
    public let title: String
    public let purpose: String
    public let never: String?
    /// The macOS permission behind the feature, named as System Settings does.
    public let permission: String?
    /// The settings page where the choice can be changed later.
    public let pane: SettingsPane

    public var id: String { kind.rawValue }

    /// "Einstellungen › Berechtigungen", shown next to every choice.
    public var settingsLocation: String { OnboardingChoices.location(of: pane) }
}

/// The integration consent shown on the tools page.
public struct OnboardingConsent: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let declinedNote: String
    public let settingsLocation: String
}

public enum OnboardingChoices {
    public static func location(of pane: SettingsPane, section: String? = nil) -> String {
        var text = "Einstellungen › \(pane.title)"
        if let section { text += " › \(section)" }
        return text
    }

    /// Bound to the existing global integration control (Datenschutz,
    /// "Einbindung in KI-Tools"); there is no separate onboarding switch.
    public static let integrationConsent = OnboardingConsent(
        title: "AISM bindet sich in erkannte Tools ein (nur Statussignale)",
        detail: "Trägt lokale Hooks in die Konfiguration erkannter Tools ein. "
            + "Es werden nur Statussignale gesendet, nie Prompts oder Antworten. "
            + "Änderungen werden gesichert und lassen sich jederzeit entfernen.",
        declinedNote: "Ohne Einbindung melden Tools keinen Status; das Panel bleibt leer.",
        settingsLocation: location(of: .privacy, section: "Einbindung in KI-Tools"))

    /// One line for the foot of the features page: the settings pages where the
    /// choices can be changed later, named once under "Einstellungen" rather
    /// than as two full paths that read like one. Built from the feature list,
    /// so it cannot drift; each row also carries its own location as a tooltip.
    public static var changeLaterNote: String {
        var pages: [String] = []
        for feature in features where !pages.contains(feature.pane.title) {
            pages.append(feature.pane.title)
        }
        return "Später änderbar in den Einstellungen unter "
            + pages.joined(separator: " und ") + "."
    }

    public static let features: [OnboardingFeature] = [
        OnboardingFeature(
            kind: .windowJump, title: "Fenstersprung",
            purpose: "Springt beim Klick auf eine Session in das richtige Fenster.",
            never: "Liest keine Fensterinhalte und tippt nichts.",
            permission: "Bedienungshilfen",
            pane: .permissions),
        OnboardingFeature(
            kind: .terminalTab, title: "Terminal-Tab",
            purpose: "Wählt beim Sprung den richtigen Tab im Terminal aus.",
            never: "Sendet keine Eingaben an Terminal.",
            permission: "Automation",
            pane: .permissions),
        OnboardingFeature(
            kind: .windowTitles, title: "VS-Code-Fenster",
            purpose: "Findet das richtige Fenster bei Editoren der VS-Code-Familie.",
            never: "Erstellt und speichert keine Aufnahmen; liest nur Fenstertitel.",
            permission: "Bildschirmaufnahme",
            pane: .permissions),
        OnboardingFeature(
            kind: .startAtLogin, title: "Beim Anmelden starten",
            purpose: "Startet AISM, wenn du dich am Mac anmeldest.",
            never: "Startet sonst nichts im Hintergrund.",
            permission: nil,
            pane: .general),
        OnboardingFeature(
            kind: .signalPresentation, title: "Signaldarstellung",
            purpose: "Zeigt den Status im Panel als Punkt oder als Symbol mit eigener Form.",
            never: nil,
            permission: nil,
            pane: .general),
    ]
}
