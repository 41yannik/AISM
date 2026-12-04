import Foundation

/// The lab's only file access: read the given suite, write the given output
/// directory. It opens no provider home, no credential, no socket, no network.
public enum NavigationSuiteIO {
    public static func load(from url: URL) throws -> NavigationSuite {
        let decoder = JSONDecoder()
        return try decoder.decode(NavigationSuite.self, from: try Data(contentsOf: url))
            .validated()
    }

    public static func write(report: NavigationReport, to directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(report).write(
            to: directory.appendingPathComponent("results.json"), options: .atomic)

        try Data(markdown(report).utf8).write(
            to: directory.appendingPathComponent("report.md"), options: .atomic)
        try Data(csv(report).utf8).write(
            to: directory.appendingPathComponent("matrix.csv"), options: .atomic)
    }

    public static func markdown(_ report: NavigationReport) -> String {
        let metrics = report.metrics
        var lines = [
            "# Fenstersprung – Korrelationsmatrix (Stufe A, hermetisch)",
            "",
            "- Suite: \(report.suiteName)",
            "- Szenarien im Gate: \(metrics.scenarios)",
            "- Zukunftssignale, nicht im Gate: \(report.futureMetrics.scenarios)",
            "- Gate: \(metrics.passes ? "bestanden" : "nicht bestanden")",
            "",
            "## Kennzahlen",
            "",
            "| Kennzahl | Wert | Sollwert |",
            "|---|---:|---:|",
            "| Entscheidungsgenauigkeit | \(percent(metrics.decisionAccuracy)) | 100.0 % |",
            "| Richtiges Fenster | \(percent(metrics.correctWindowRate)) | 100.0 % |",
            "| Fehlaktivierung | \(percent(metrics.falseActivationRate)) | 0.0 % |",
            "| Verweigerung bei Mehrdeutigkeit | \(percent(metrics.ambiguityRefusalRate)) | 100.0 % |",
            "| Planner-Verweigerungen | \(metrics.plannerRefusals) | – |",
            "",
            "## Szenarien",
            "",
            "| Szenario | Erwartet | Entschieden | Korrekt | Fehlaktivierung | Score | Gründe |",
            "|---|---|---|:---:|:---:|---:|---|",
        ]
        for outcome in report.outcomes {
            lines.append(
                [
                    "| \(outcome.title) (`\(outcome.scenarioID)`)",
                    outcome.expected.rawValue,
                    outcome.decided.rawValue,
                    outcome.decisionCorrect ? "✓" : "✗",
                    outcome.falseActivation ? "✗" : "–",
                    String(outcome.score),
                    outcome.reasons.isEmpty ? "–" : outcome.reasons.joined(separator: ", "),
                ].joined(separator: " | ") + " |")
        }
        if !metrics.failures.isEmpty {
            lines += ["", "Nicht bestanden: \(metrics.failures.joined(separator: ", "))"]
        }
        if report.futureMetrics.scenarios > 0 {
            lines += [
                "",
                "TTY- und Fenster-Locator-Szenarien bleiben in der Suite und",
                "ausserhalb des Gates. `WindowCandidateBuilder` füllt diese",
                "Felder nicht.",
            ]
        }
        lines += [
            "",
            "Diese Stufe fasst kein Fenster an. Sie spielt aufgezeichnete,",
            "normalisierte Inventare durch den echten `CorrelationScorer` und den",
            "echten `NavigationPlanner`. Ob ein Sprung real ankommt, beantwortet",
            "ausschließlich Stufe B.",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    public static func csv(_ report: NavigationReport) -> String {
        var lines = ["scenario_id,expected,decided,correct,false_activation,score,reasons"]
        for outcome in report.outcomes {
            lines.append(
                [
                    outcome.scenarioID,
                    outcome.expected.rawValue,
                    outcome.decided.rawValue,
                    outcome.decisionCorrect ? "true" : "false",
                    outcome.falseActivation ? "true" : "false",
                    String(outcome.score),
                    outcome.reasons.joined(separator: " "),
                ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func percent(_ value: Double) -> String {
        String(format: "%.1f %%", value * 100)
    }
}
