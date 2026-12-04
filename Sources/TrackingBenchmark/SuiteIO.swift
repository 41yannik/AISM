import Foundation

public enum SuiteIO {
    public static func load(from url: URL) throws -> ExperimentSuite {
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(ExperimentSuite.self, from: data).validated()
    }

    public static func write(
        report: ExperimentReport,
        to directory: URL,
        fileManager: FileManager = .default
    ) throws {
        try fileManager.createDirectory(
            at: directory, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(report).write(
            to: directory.appendingPathComponent("results.json"),
            options: .atomic)

        try markdown(report).write(
            to: directory.appendingPathComponent("report.md"),
            atomically: true,
            encoding: .utf8)
        try csv(report).write(
            to: directory.appendingPathComponent("ranking.csv"),
            atomically: true,
            encoding: .utf8)
    }

    public static func markdown(_ report: ExperimentReport) -> String {
        var lines: [String] = [
            "# AI Session Tracking – A/B-Evaluationsbericht",
            "",
            "- Suite: \(report.suiteName)",
            "- Wiederholungen für Laufzeitmessung: \(report.iterations)",
            "- Quality Gate: \(formatPercent(report.qualityGate)) Genauigkeit und Transition-Recall, maximal 5 % false-confident",
            "- Gesamtsieger unter passiv einsetzbaren Produktionskandidaten: \(report.winnerVariantID ?? "keiner")",
            "- Höchste Signalqualität: \(report.highestQualityVariantID ?? "keiner")",
            "- Pareto-Front: \(report.paretoFrontier.joined(separator: ", "))",
            "",
            "## Produktions-Release-Gate",
            "",
            "- Ausgewertete Variante: \(report.releaseGate.variantID ?? "keine")",
            "- Metrik-Gates: \(report.releaseGate.metricGatesPassed ? "bestanden" : "nicht bestanden")",
            "- Produktionsbereit: \(report.releaseGate.productionReady ? "ja" : "nein")",
            "- Reale Referenzläufe: \(report.releaseGate.realReferenceRunsObserved)/\(report.releaseGate.realReferenceRunsRequired)",
            "- Konfliktfreie Shadow-Tage: \(report.releaseGate.conflictFreeShadowDaysObserved)/\(report.releaseGate.conflictFreeShadowDaysRequired)",
            "- Offene Gates: \(report.releaseGate.failures.joined(separator: ", "))",
            "",
            "## Ranking",
            "",
            "| Rang | Variante | Engine | Gate | Gesamt | Qualität | Effizienz | Genauigkeit | Macro-F1 | Transition-Recall | p50-Latenz | p95-Latenz | Resource Units |",
            "|---:|---|---|:---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
        ]
        for (index, result) in report.ranking.enumerated() {
            lines.append(
                "| \(index + 1) | \(result.displayName) (`\(result.variantID)`, \(result.role.rawValue)) | "
                    + "`\(result.engine.rawValue)` | "
                    + "\(result.qualityGatePassed ? "✓" : "–") | "
                    + "\(format(result.overallScore)) | \(format(result.qualityScore)) | "
                    + "\(format(result.efficiencyScore)) | "
                    + "\(formatPercent(result.aggregate.sampleAccuracy)) | "
                    + "\(formatPercent(result.aggregate.macroF1)) | "
                    + "\(formatPercent(result.aggregate.transitionRecall)) | "
                    + "\(formatSeconds(result.aggregate.latencyP50)) | "
                    + "\(formatSeconds(result.aggregate.latencyP95)) | "
                    + "\(format(result.resourceUnits)) |")
        }

        lines += [
            "",
            "## Varianten im Detail",
            "",
        ]
        for result in report.ranking {
            lines += [
                "### \(result.displayName)",
                "",
                result.description,
                "",
                "- Engine: \(result.engine.rawValue)",
                "- Sensoren: \(result.sources.map(\.rawValue).joined(separator: ", "))",
                "- Setup / Wartungsrisiko / Datenschutzrisiko: \(format(result.setupCost)) / \(format(result.maintenanceRisk)) / \(format(result.privacyRisk))",
                "- Verarbeitung: \(format(result.processingNanosecondsPerObservation)) ns je ausgewählter Beobachtung",
                "- False-confident roh: \(formatPercent(result.aggregate.falseConfidentRate)) (enthält das unvermeidbare Zustellfenster); gegatet: \(formatPercent(result.aggregate.persistentFalseConfidentRate))",
                "- False-active: \(formatPercent(result.aggregate.falseActiveRate)); Flaps: \(result.aggregate.falseFlaps)",
                "",
                "| Szenario | Provider | Genauigkeit | Coverage | Actionable Recall | Transition-Recall | p50 | p95 | Missed | Events | KiB |",
                "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|",
            ]
            for scenario in result.scenarios {
                lines.append(
                    "| \(scenario.scenarioTitle) | \(scenario.provider) | "
                        + "\(formatPercent(scenario.metrics.sampleAccuracy)) | "
                        + "\(formatPercent(scenario.metrics.knownCoverage)) | "
                        + "\(formatPercent(scenario.metrics.actionableRecall)) | "
                        + "\(formatPercent(scenario.metrics.transitionRecall)) | "
                        + "\(formatSeconds(scenario.metrics.latencyP50)) | "
                        + "\(formatSeconds(scenario.metrics.latencyP95)) | "
                        + "\(scenario.metrics.missedTransitions) | "
                        + "\(scenario.selectedObservations) | "
                        + "\(format(Double(scenario.selectedPayloadBytes) / 1024)) |")
            }
            lines += stateTable(result.aggregate)
            lines += providerTable(result)
            lines.append("")
        }

        lines += [
            "## Interpretation",
            "",
            "Der Gesamtsieger ist die bestplatzierte passiv einsetzbare Produktionsvariante, die das Quality Gate besteht. `researchOnly`-Varianten bleiben messbar, werden aber nicht zum Produktentscheidungs-Sieger erklärt. Der Gesamtscore gewichtet Signalqualität mit 80 % und Effizienz mit 20 %. Die Pareto-Front enthält Produktionsvarianten, die bei Qualität und modelliertem Ressourcenaufwand von keiner anderen Produktionsvariante gleichzeitig übertroffen werden.",
            "",
            "Die Fixture-Suite ist ein deterministischer Contract-/Chaos-Benchmark. Sie ersetzt keine reale Provider-Abnahme: reale Hook-Versionen, Dateischemata, OTLP-Batches und Runtime-APIs müssen mit aufgezeichneten, vollständig redigierten Timing-Traces kalibriert werden.",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    public static func csv(_ report: ExperimentReport) -> String {
        var lines = [
            "rank,variant_id,engine,quality_gate,overall_score,quality_score,efficiency_score,accuracy,macro_f1,transition_recall,actionable_recall,false_confident_raw,false_confident_gated,latency_p50_seconds,latency_p95_seconds,resource_units"
        ]
        for (index, result) in report.ranking.enumerated() {
            lines.append(
                [
                    String(index + 1),
                    result.variantID,
                    result.engine.rawValue,
                    result.qualityGatePassed ? "true" : "false",
                    format(result.overallScore),
                    format(result.qualityScore),
                    format(result.efficiencyScore),
                    format(result.aggregate.sampleAccuracy),
                    format(result.aggregate.macroF1),
                    format(result.aggregate.transitionRecall),
                    format(result.aggregate.actionableRecall),
                    format(result.aggregate.falseConfidentRate),
                    format(result.aggregate.persistentFalseConfidentRate),
                    result.aggregate.latencyP50.map(format) ?? "",
                    result.aggregate.latencyP95.map(format) ?? "",
                    format(result.resourceUnits),
                ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Which state carries the residual error. An aggregate accuracy number
    /// says a gate is red; only this table says which label to fix.
    private static func stateTable(_ metrics: ScenarioMetrics) -> [String] {
        let states = TrackingState.allCases.filter { metrics.perState[$0.rawValue] != nil }
        guard !states.isEmpty else { return [] }
        var lines = [
            "",
            "| Zustand | Support | Vorhergesagt | Recall | Precision | F1 | häufigste Verwechslung |",
            "|---|---:|---:|---:|---:|---:|---|",
        ]
        for state in states {
            guard let counts = metrics.perState[state.rawValue] else { continue }
            let confused = (metrics.confusion[state.rawValue] ?? [:])
                .filter { $0.key != state.rawValue }
                .max { $0.value < $1.value }
            let confusion = confused.map { "\($0.key) (\($0.value))" } ?? "–"
            lines.append(
                "| \(state.rawValue) | \(counts.support) | \(counts.predicted) | "
                    + "\(formatPercent(counts.recall)) | \(formatPercent(counts.precision)) | "
                    + "\(formatPercent(counts.f1)) | \(confusion) |")
        }
        return lines
    }

    /// Splits the gate metrics by provider so a structurally incomplete hook
    /// contract is not reported as a suite-wide defect.
    private static func providerTable(_ result: VariantResult) -> [String] {
        let byProvider = ExperimentRunner.byProvider(result.scenarios)
        guard byProvider.count > 1 else { return [] }
        var lines = [
            "",
            "| Provider | Genauigkeit | Macro-F1 | Actionable Recall | false-confident (gegatet) | p95 |",
            "|---|---:|---:|---:|---:|---:|",
        ]
        for provider in byProvider.keys.sorted() {
            guard let metrics = byProvider[provider] else { continue }
            lines.append(
                "| \(provider) | \(formatPercent(metrics.sampleAccuracy)) | "
                    + "\(formatPercent(metrics.macroF1)) | "
                    + "\(formatPercent(metrics.actionableRecall)) | "
                    + "\(formatPercent(metrics.persistentFalseConfidentRate)) | "
                    + "\(formatSeconds(metrics.latencyP95)) |")
        }
        return lines
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.3f", value)
    }

    private static func formatPercent(_ value: Double) -> String {
        String(format: "%.1f %%", value * 100)
    }

    private static func formatSeconds(_ value: TimeInterval?) -> String {
        value.map { String(format: "%.2f s", $0) } ?? "–"
    }
}
