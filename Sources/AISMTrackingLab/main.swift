import Foundation
import TrackingBenchmark

private struct Options {
    var suite = URL(fileURLWithPath: "Experiments/SessionTracking/suite.json")
    var output = URL(fileURLWithPath: ".build/aism-tracking-lab")
    var iterations = 100
}

private func usage() {
    print(
        """
        Usage: aism-tracking-lab [options]

          --suite PATH        fixture suite (default: Experiments/SessionTracking/suite.json)
          --output PATH       report directory (default: .build/aism-tracking-lab)
          --iterations N      replay repetitions for runtime measurement (default: 100)
          --help              show this help

        The lab is offline-only. It does not read provider homes, credentials,
        production state, sockets, or network services.
        """)
}

private func parseOptions(_ arguments: [String]) throws -> Options {
    enum ParseError: Error, CustomStringConvertible {
        case missingValue(String)
        case invalidValue(String)
        case unknownOption(String)

        var description: String {
            switch self {
            case .missingValue(let flag): return "missing value for \(flag)"
            case .invalidValue(let flag): return "invalid value for \(flag)"
            case .unknownOption(let flag): return "unknown option \(flag)"
            }
        }
    }

    var options = Options()
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        if argument == "--help" || argument == "-h" {
            usage()
            exit(0)
        }
        guard index + 1 < arguments.count else {
            throw ParseError.missingValue(argument)
        }
        let value = arguments[index + 1]
        switch argument {
        case "--suite":
            options.suite = URL(fileURLWithPath: value)
        case "--output":
            options.output = URL(fileURLWithPath: value)
        case "--iterations":
            guard let iterations = Int(value), iterations > 0 else {
                throw ParseError.invalidValue(argument)
            }
            options.iterations = iterations
        default:
            throw ParseError.unknownOption(argument)
        }
        index += 2
    }
    return options
}

do {
    let options = try parseOptions(Array(CommandLine.arguments.dropFirst()))
    let suite = try SuiteIO.load(from: options.suite)
    let report = try ExperimentRunner.run(suite: suite, iterations: options.iterations)
    try SuiteIO.write(report: report, to: options.output)

    print("suite: \(report.suiteName)")
    print("winner: \(report.winnerVariantID ?? "none")")
    print("highest quality: \(report.highestQualityVariantID ?? "none")")
    print("pareto frontier: \(report.paretoFrontier.joined(separator: ", "))")
    print("report: \(options.output.appendingPathComponent("report.md").path)")
} catch {
    fputs("aism-tracking-lab: \(error)\n", stderr)
    usage()
    exit(2)
}
