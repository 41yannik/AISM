import Foundation
import NavigationBenchmark

private struct Options {
    var suite = "Experiments/WindowNavigation/suite.json"
    var output = ".build/aism-navigation-lab"
}

private enum ParseError: Error, CustomStringConvertible {
    case unknownFlag(String)
    case missingValue(String)

    var description: String {
        switch self {
        case .unknownFlag(let flag): return "unknown option: \(flag)"
        case .missingValue(let flag): return "\(flag) needs a value"
        }
    }
}

private func usage() {
    print(
        """
        usage: aism-navigation-lab [--suite PATH] [--output DIR]

          --suite PATH   scenario fixture (default: Experiments/WindowNavigation/suite.json)
          --output DIR   report directory (default: .build/aism-navigation-lab)

        Stage A of the window-jump lab. It is offline-only and touches no window:
        it replays recorded, normalised host inventories through the real
        CorrelationScorer and NavigationPlanner. It reads no provider home, no
        credential, no production state, no socket and no network service.

        Whether a jump actually lands is Stage B's question:
          AISM_NAV_LAB=1 swift test --filter NavigationLiveHarnessTests
        """)
}

private func parseOptions(_ arguments: [String]) throws -> Options {
    var options = Options()
    var index = 0
    while index < arguments.count {
        let argument = arguments[index]
        switch argument {
        case "--help", "-h":
            usage()
            exit(0)
        case "--suite", "--output":
            guard index + 1 < arguments.count else { throw ParseError.missingValue(argument) }
            if argument == "--suite" { options.suite = arguments[index + 1] } else { options.output = arguments[index + 1] }
            index += 2
        default:
            throw ParseError.unknownFlag(argument)
        }
    }
    return options
}

do {
    let options = try parseOptions(Array(CommandLine.arguments.dropFirst()))
    let suite = try NavigationSuiteIO.load(from: URL(fileURLWithPath: options.suite))
    let report = try NavigationRunner.run(suite: suite)
    let directory = URL(fileURLWithPath: options.output)
    try NavigationSuiteIO.write(report: report, to: directory)

    print("suite: \(report.suiteName)")
    print("scenarios: \(report.metrics.scenarios)")
    print(String(format: "decision accuracy: %.1f %%", report.metrics.decisionAccuracy * 100))
    print(String(format: "false activation: %.1f %%", report.metrics.falseActivationRate * 100))
    print("gate: \(report.metrics.passes ? "passed" : "FAILED")")
    if !report.metrics.failures.isEmpty {
        print("failed scenarios: \(report.metrics.failures.joined(separator: ", "))")
    }
    print("report: \(directory.appendingPathComponent("report.md").path)")
    exit(report.metrics.passes ? 0 : 1)
} catch {
    FileHandle.standardError.write(Data("aism-navigation-lab: \(error)\n".utf8))
    usage()
    exit(2)
}
