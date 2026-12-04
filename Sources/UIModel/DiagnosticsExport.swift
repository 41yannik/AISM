import Foundation

/// Build and host facts the export header carries. Gathered by the app layer
/// and handed in, so the projection itself stays a pure function of values.
public struct DiagnosticsExportContext: Equatable, Sendable {
    public let product: ProductIdentity
    public let operatingSystem: String
    public let architecture: String
    /// The current user's home directory. Every occurrence is written as `~`.
    public let homeDirectory: String
    public let generatedAt: Date

    public init(
        product: ProductIdentity, operatingSystem: String, architecture: String,
        homeDirectory: String, generatedAt: Date
    ) {
        self.product = product
        self.operatingSystem = operatingSystem
        self.architecture = architecture
        self.homeDirectory = homeDirectory
        self.generatedAt = generatedAt
    }
}

/// The support report a user can copy or save from the diagnostics window.
///
/// It is built from an explicit allowlist, never from "everything the window
/// shows": a section or row that is not listed here is left out, so a field
/// added to the window later stays out of the export until someone decides it
/// belongs there. Every value that does go out passes `redact`, which writes
/// the home directory as `~` and blanks other users' home paths, e-mail
/// addresses, bearer tokens and long credential-shaped runs. Prompt text,
/// response text, window titles and session working directories are not an
/// input at all.
public enum DiagnosticsExport {
    /// How a row label qualifies for export.
    enum LabelRule: Equatable {
        case exact(String)
        /// A top-level row whose label starts with this prefix, e.g. `Sensor claude-code`.
        case prefix(String)
        /// An indented channel row whose label is one of these channel names.
        case channel(Set<String>)
    }

    /// Channel row labels (`ProviderIntegrationChannel` raw values). A channel
    /// not listed here is excluded; an AppCore test keeps the list complete.
    public static let exportedChannelLabels: Set<String> = [
        "hooks", "otel", "controlledRuntime", "localRecovery", "processLiveness",
    ]

    /// Section id → which of its rows may be exported. Sections not listed
    /// are dropped entirely.
    static let allowlist: [(sectionID: String, rules: [LabelRule])] = [
        (
            "server",
            [
                .exact("Instanz"), .exact("Server lauscht"), .exact("Hooks installiert"), .exact("Accessibility"),
                .exact("Signatur"), .exact("Quellstand"), .exact("Hotkey"),
                .exact("Events akzeptiert"), .exact("Events verworfen"), .exact("Letztes Event"),
                .exact("Letzter Socketfehler"),
            ]
        ),
        (
            "fusion",
            [
                .exact("Fusionskonflikte"), .exact("Statussensoren"), .exact("Fenstersprung"),
                .exact("Fusionsmodus"), .exact("Shadow-Vergleich"), .exact("Status-Frische"),
                .exact("OTLP-Empfänger"),
            ]
        ),
        ("sensors", [.prefix("Sensor "), .channel(exportedChannelLabels)]),
        (
            "health",
            [
                .exact("Persistenz"), .exact("Hooks"), .exact("Integration"),
                .exact("Start bei Anmeldung"), .exact("Automatische Reparatur"),
                .exact("Wiederherstellung"),
            ]
        ),
        ("windows", [.prefix("Host ")]),
    ]

    public static let redactedMarker = "<entfernt>"

    public static func text(
        context: DiagnosticsExportContext,
        sections: [DiagnosticsSection]
    ) -> String {
        let home = context.homeDirectory
        let product = context.product
        var lines = [
            "AISessionMonitor Diagnosebericht",
            "Erstellt: \(timestamp(context.generatedAt))",
            "Version: \(redact(product.version, homeDirectory: home))",
            "Build: \(redact(product.build, homeDirectory: home))",
            "Quellstand: \(redact(product.sourceDescription, homeDirectory: home))",
            "Betriebssystem: \(redact(context.operatingSystem, homeDirectory: home))",
            "Architektur: \(redact(context.architecture, homeDirectory: home))",
        ]
        let byID = Dictionary(sections.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (sectionID, rules) in allowlist {
            guard let section = byID[sectionID] else { continue }
            lines.append("")
            lines.append("[\(section.title)]")
            let rows = section.rows.filter { row in rules.contains { matches($0, row) } }
            if rows.isEmpty {
                lines.append("(keine Einträge)")
            }
            for row in rows {
                let indent = row.indented ? "  " : ""
                lines.append(
                    "\(indent)\(redact(row.label, homeDirectory: home)): "
                        + redact(row.value, homeDirectory: home))
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    static func matches(_ rule: LabelRule, _ row: DiagnosticsRow) -> Bool {
        switch rule {
        case .exact(let label): return !row.indented && row.label == label
        case .prefix(let prefix): return !row.indented && row.label.hasPrefix(prefix)
        case .channel(let labels): return row.indented && labels.contains(row.label)
        }
    }

    /// Scrubs one exported value. Order matters: the user's own home becomes
    /// `~` before the generic `/Users/<name>` rule could blank it.
    public static func redact(_ value: String, homeDirectory: String) -> String {
        var result = value
        let home = homeDirectory.hasSuffix("/") ? String(homeDirectory.dropLast()) : homeDirectory
        if home.count > 1 {
            result = replace(
                NSRegularExpression.escapedPattern(for: home) + "(?![A-Za-z0-9._-])",
                in: result, with: "~")
        }
        result = replace(#"/Users/[^/\s)"',;]+"#, in: result, with: "/Users/\(redactedMarker)")
        result = replace(
            #"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}"#, in: result,
            with: redactedMarker)
        result = replace(#"(?i)bearer\s+\S+"#, in: result, with: "Bearer \(redactedMarker)")
        // API keys and tokens: long unbroken runs. A full commit hash would
        // match too; the export only carries its 12-character prefix.
        result = replace(#"[A-Za-z0-9_\-]{32,}"#, in: result, with: redactedMarker)
        return result
    }

    private static func replace(_ pattern: String, in text: String, with template: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return redactedMarker }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(
            in: text, range: range,
            withTemplate: NSRegularExpression.escapedTemplate(for: template))
    }

    private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }
}
