import Foundation

/// How this build is signed, as a content-free value. The Accessibility grant
/// is stored by macOS against the bundle's designated requirement, so the
/// signature decides whether a granted permission survives the next build.
public enum SigningStatusValue: Equatable, Sendable {
    case adHoc
    case locallySigned
    case team(String)
    case unknown

    public var displayText: String {
        switch self {
        case .adHoc: return "ad hoc — Freigabe gilt nur für diesen Build"
        case .locallySigned: return "lokal signiert — Freigabe überlebt Neubauten"
        case .team(let identifier): return "Team \(identifier)"
        case .unknown: return "unbekannt"
        }
    }
}

/// Runtime state of the primary panel hotkey. The former boolean conflated an
/// intentional user choice with a failed registration.
public enum HotkeyDiagnosticsStatus: Equatable, Sendable {
    case registered
    case disabled
    case conflict
    case failed

    public var displayText: String {
        switch self {
        case .registered: return "registriert"
        case .disabled: return "deaktiviert"
        case .conflict: return "Konflikt"
        case .failed: return "Registrierung fehlgeschlagen"
        }
    }

    public static func resolve(
        disabled: Bool,
        isRegistered: Bool,
        lastRegistrationResult: HotkeyRegistrationResult
    ) -> Self {
        if disabled { return .disabled }
        switch lastRegistrationResult {
        case .success:
            return isRegistered ? .registered : .failed
        case .conflict:
            return .conflict
        case .unavailable:
            return .failed
        }
    }
}

/// Aggregated diagnostics for the diagnostics window. Raw values are gathered
/// by the app layer; this type owns the German display formatting.
public struct DiagnosticsModel: Equatable {
    public let accessibilityTrusted: Bool
    public let hooksInstalled: Bool
    public let socketPath: String
    public let listening: Bool
    public let acceptedEvents: Int
    public let droppedEvents: Int
    public let lastEventAt: Date?
    public let lastSocketError: String?
    public let hotkeyStatus: HotkeyDiagnosticsStatus
    public let signing: SigningStatusValue
    public let sourceRevision: String
    public let sourceState: SourceState
    /// Which instance this is (`ProductIdentity.environment`), so a developer
    /// reading the window knows whether it belongs to the installed app.
    public let environment: AppEnvironment

    public init(
        accessibilityTrusted: Bool, hooksInstalled: Bool, socketPath: String,
        listening: Bool, acceptedEvents: Int, droppedEvents: Int,
        lastEventAt: Date?, lastSocketError: String?,
        hotkeyStatus: HotkeyDiagnosticsStatus,
        signing: SigningStatusValue = .unknown,
        sourceRevision: String = "unbekannt",
        sourceState: SourceState = .unknown,
        environment: AppEnvironment = .development
    ) {
        self.accessibilityTrusted = accessibilityTrusted
        self.hooksInstalled = hooksInstalled
        self.socketPath = socketPath
        self.listening = listening
        self.acceptedEvents = acceptedEvents
        self.droppedEvents = droppedEvents
        self.lastEventAt = lastEventAt
        self.lastSocketError = lastSocketError
        self.hotkeyStatus = hotkeyStatus
        self.signing = signing
        self.sourceRevision = sourceRevision
        self.sourceState = sourceState
        self.environment = environment
    }

    public func displayLines(now: Date) -> [(label: String, value: String)] {
        let product = ProductIdentity(
            version: "", build: "", bundleIdentifier: "", releaseChannel: "",
            sourceRevision: sourceRevision, sourceState: sourceState)
        return [
            ("Instanz", environment.displayName),
            ("Server lauscht", listening ? "ja (\(socketPath))" : "nein"),
            ("Hooks installiert", hooksInstalled ? "ja" : "nein"),
            ("Accessibility", accessibilityTrusted ? "erteilt" : "nicht erteilt"),
            ("Signatur", signing.displayText),
            ("Quellstand", product.sourceDescription),
            // The chord is configurable; Settings shows the current one.
            ("Hotkey", hotkeyStatus.displayText),
            ("Events akzeptiert", "\(acceptedEvents)"),
            ("Events verworfen", "\(droppedEvents)"),
            ("Letztes Event", lastEventText(now: now)),
            ("Letzter Socketfehler", lastSocketError ?? "keiner"),
        ]
    }

    private func lastEventText(now: Date) -> String {
        guard let lastEventAt else { return "noch nie" }
        return "vor \(DurationFormatter.string(since: lastEventAt, now: now))"
    }
}

/// One label/value pair in the diagnostics window.
///
/// `indented` replaces two literal spaces once prepended to a channel row's
/// label string: that could not line up against anything (label columns are a
/// fixed width, not tab stops) and VoiceOver reads leading whitespace as
/// nothing at all, so a screen-reader user heard no relationship between a
/// channel and its provider row.
public struct DiagnosticsRow: Equatable, Sendable, Identifiable {
    public let id: String
    public let label: String
    public let value: String
    public let indented: Bool

    public init(label: String, value: String, indented: Bool = false) {
        // Distinguishes a provider row from a same-named channel row, which
        // cannot otherwise happen (channel rawValues and provider ids are
        // drawn from disjoint vocabularies) but keeps `id` honest either way.
        self.id = (indented ? "indented:" : "") + label
        self.label = label
        self.value = value
        self.indented = indented
    }
}

/// One card's worth of diagnostics: a title, its rows, or — while there is
/// nothing to show yet — a notice in their place. `AppCore` assembles the real
/// sections from live state; the render harness builds them by hand from
/// fixtures, which is what makes `DiagnosticsSectionsView` photographable.
public struct DiagnosticsSection: Equatable, Sendable, Identifiable {
    public let id: String
    public let title: String
    public let rows: [DiagnosticsRow]
    public let emptyNotice: String?

    public init(id: String, title: String, rows: [DiagnosticsRow], emptyNotice: String? = nil) {
        self.id = id
        self.title = title
        self.rows = rows
        self.emptyNotice = emptyNotice
    }
}
