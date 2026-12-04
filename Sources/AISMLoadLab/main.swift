import Foundation
import LoadHarness

/// Load lab: replays synthetic lifecycle traffic through the real store,
/// reducer, aggregation and projection, and reports where the time went.
///
/// Hermetic by construction. It opens no window, needs no permission, touches
/// no user state, and writes only into the directory it was given.
///
///     swift run -c release aism-load-lab --output .build/aism-load-lab
///
/// `--disk` adds the file-persistence sweep, which is slower but is what the
/// running app actually pays per event.

var outputPath = ".build/aism-load-lab"
var includeDisk = false
var includeCap = false
var label = "baseline"

var arguments = Array(CommandLine.arguments.dropFirst())
while let argument = arguments.first {
    arguments.removeFirst()
    switch argument {
    case "--output":
        guard let value = arguments.first else {
            FileHandle.standardError.write(Data("--output needs a path\n".utf8))
            exit(2)
        }
        outputPath = value
        arguments.removeFirst()
    case "--label":
        guard let value = arguments.first else {
            FileHandle.standardError.write(Data("--label needs a value\n".utf8))
            exit(2)
        }
        label = value
        arguments.removeFirst()
    case "--disk":
        includeDisk = true
    case "--cap":
        includeCap = true
    case "--correlation":
        print(CorrelationExperiment.report())
        exit(0)
    case "--cache-ab":
        print("## Aggregations-Cache: 60 Leerlauf-Ticks auf unveränderter State")
        print("")
        print("| Sessions | ohne Cache µs | mit Cache µs | Faktor | Trefferquote |")
        print("|---:|---:|---:|---:|---:|")
        for sessions in [10, 50, 200, 500] {
            let result = LoadRunner.idleTickExperiment(sessions: sessions)
            let factor =
                result.cachedMicros > 0
                ? Double(result.uncachedMicros) / Double(result.cachedMicros) : 0
            print(
                "| \(sessions) | \(result.uncachedMicros) | \(result.cachedMicros) "
                    + "| \(String(format: "%.0f", factor))× "
                    + "| \(String(format: "%.0f", result.hitRate * 100)) % |")
        }
        exit(0)
    case "--encode-ab":
        for sessions in [10, 100, 500] {
            print(EncodingExperiment.report(on: EncodingExperiment.makeState(sessions: sessions)))
        }
        exit(0)
    case "--help", "-h":
        print(
            """
            usage: aism-load-lab [--output DIR] [--label NAME] [--disk] [--cap]

              --output DIR   where report.md, results.json and matrix.csv go
              --label NAME   name for this run, shown in the report
              --disk         also run the file-persistence sweep
              --cap          also run the session-cap sweep (1000 and 2048 sessions)
              --encode-ab    compare state-encoder variants and exit
              --cache-ab     compare the read path with and without the cache
              --correlation  time the sessions x windows correlation pass
            """)
        exit(0)
    default:
        FileHandle.standardError.write(Data("unknown argument: \(argument)\n".utf8))
        exit(2)
    }
}

let scenarios =
    LoadScenario.sweep
    + (includeCap ? LoadScenario.capSweep : [])
    + (includeDisk ? LoadScenario.diskSweep : [])
let runner = LoadRunner()

let report: LoadReport
do {
    report = try await runner.runSweep(scenarios, label: label) { scenario in
        let line =
            "… \(scenario.id): \(scenario.sessions) Sessions, "
            + "\(scenario.eventCount) Events\n"
        FileHandle.standardError.write(Data(line.utf8))
    }
} catch {
    FileHandle.standardError.write(Data("load lab failed: \(error)\n".utf8))
    exit(1)
}

let outputURL = URL(fileURLWithPath: outputPath)
do {
    try FileManager.default.createDirectory(
        at: outputURL, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(report).write(to: outputURL.appendingPathComponent("results.json"))
    try Data(LoadReportWriter.markdown(report).utf8)
        .write(to: outputURL.appendingPathComponent("report.md"))
    try Data(LoadReportWriter.csv(report).utf8)
        .write(to: outputURL.appendingPathComponent("matrix.csv"))
} catch {
    FileHandle.standardError.write(Data("could not write report: \(error)\n".utf8))
    exit(1)
}

print(LoadReportWriter.markdown(report))
