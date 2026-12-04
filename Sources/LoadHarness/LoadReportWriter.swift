import Foundation

/// Renders a report as Markdown and CSV. Numbers are never rounded into a
/// claim: what the run measured is what the file says.
public enum LoadReportWriter {

    public static func markdown(_ report: LoadReport) -> String {
        var lines: [String] = []
        lines.append("# Load-Report: \(report.label)")
        lines.append("")
        lines.append(
            "| Szenario | Sessions | Events | Platte | ges. ms | Events/s "
                + "| reduce p50 µs | apply p50 µs | apply p95 µs | apply max µs "
                + "| Writes | query p50 µs | query p95 µs | State KB |")
        lines.append("|---|---:|---:|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|")
        for m in report.measurements {
            lines.append(
                "| \(m.scenario) | \(m.sessions) | \(m.events) "
                    + "| \(m.persistsToDisk ? "ja" : "nein") | \(m.totalMillis) "
                    + "| \(m.eventsPerSecond) | \(m.reduceP50Micros) "
                    + "| \(m.applyP50Micros) "
                    + "| \(m.applyP95Micros) | \(m.applyMaxMicros) "
                    + "| \(m.writes) "
                    + "| \(m.queryP50Micros) | \(m.queryP95Micros) "
                    + "| \(m.stateBytes / 1024) |")
        }
        lines.append("")
        lines.append("## Skalierung")
        lines.append("")
        lines.append(
            "Per-Event-Kosten dürfen nicht mit der Sessionzahl wachsen. "
                + "Gemessen als Verhältnis der p50 zwischen kleinstem und größtem Szenario:")
        lines.append("")
        for (small, large) in Self.pairs(in: report) {
            let applyFactor = report.scalingFactor(from: small, to: large) { $0.applyP50Micros }
            let queryFactor = report.scalingFactor(from: small, to: large) { $0.queryP50Micros }
            let sessionFactor = Self.sessionFactor(report, small, large)
            lines.append(
                "- **\(small) → \(large)** (Sessions ×\(Self.format(sessionFactor))): "
                    + "apply ×\(Self.format(applyFactor)), query ×\(Self.format(queryFactor))")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    public static func csv(_ report: LoadReport) -> String {
        var lines = [
            "scenario,sessions,events,disk,total_ms,events_per_s,reduce_p50_us,"
                + "apply_p50_us,apply_p95_us,apply_p99_us,apply_max_us,"
                + "query_p50_us,query_p95_us,query_max_us,state_bytes,writes"
        ]
        for m in report.measurements {
            lines.append(
                "\(m.scenario),\(m.sessions),\(m.events),\(m.persistsToDisk),"
                    + "\(m.totalMillis),\(m.eventsPerSecond),\(m.reduceP50Micros),"
                    + "\(m.applyP50Micros),\(m.applyP95Micros),\(m.applyP99Micros),"
                    + "\(m.applyMaxMicros),\(m.queryP50Micros),\(m.queryP95Micros),"
                    + "\(m.queryMaxMicros),\(m.stateBytes),\(m.writes)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Consecutive scenarios of the same persistence mode, so a disk row is
    /// never compared against an in-memory one.
    static func pairs(in report: LoadReport) -> [(String, String)] {
        var result: [(String, String)] = []
        for mode in [false, true] {
            let ids = report.measurements.filter { $0.persistsToDisk == mode }.map(\.scenario)
            guard let first = ids.first, let last = ids.last, first != last else { continue }
            result.append((first, last))
        }
        return result
    }

    static func sessionFactor(_ report: LoadReport, _ small: String, _ large: String) -> Double? {
        guard let a = report.measurements.first(where: { $0.scenario == small }),
            let b = report.measurements.first(where: { $0.scenario == large }),
            a.sessions > 0
        else { return nil }
        return Double(b.sessions) / Double(a.sessions)
    }

    static func format(_ value: Double?) -> String {
        guard let value else { return "–" }
        return String(format: "%.1f", value)
    }
}
