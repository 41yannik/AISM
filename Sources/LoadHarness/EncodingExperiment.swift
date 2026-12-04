import Foundation
import DomainCore

/// A/B for the state encoder.
///
/// The load sweep showed that ~99 % of an applied event is persistence, and
/// persistence is dominated by encoding the whole state. Before changing WHEN
/// the app writes, this measures whether HOW it writes is leaving anything on
/// the table. Each variant is measured on the identical state, best-of-N, so
/// the numbers compare a decision and not a scheduler.
public enum EncodingExperiment {

    public struct Variant: Sendable, Codable {
        public var name: String
        public var bestMicros: Int64
        public var bytes: Int
        /// Whether the produced bytes are byte-for-byte reproducible across
        /// runs. A variant that is faster but non-deterministic changes what
        /// the file looks like, which matters for diffing and for tests.
        public var deterministic: Bool
    }

    public static func run(on state: MonitorState, repetitions: Int = 20) -> [Variant] {
        [
            variant(
                "sortedKeys+iso8601 (Ist)", deterministic: true,
                state: state, repetitions: repetitions
            ) {
                $0.dateEncodingStrategy = .iso8601
                $0.outputFormatting = [.sortedKeys]
            },
            variant(
                "iso8601 ohne sortedKeys", deterministic: false,
                state: state, repetitions: repetitions
            ) {
                $0.dateEncodingStrategy = .iso8601
            },
            variant(
                "sortedKeys+epoch", deterministic: true,
                state: state, repetitions: repetitions
            ) {
                $0.dateEncodingStrategy = .secondsSince1970
                $0.outputFormatting = [.sortedKeys]
            },
            variant(
                "epoch ohne sortedKeys", deterministic: false,
                state: state, repetitions: repetitions
            ) {
                $0.dateEncodingStrategy = .secondsSince1970
            },
        ]
    }

    private static func variant(
        _ name: String, deterministic: Bool, state: MonitorState, repetitions: Int,
        configure: (JSONEncoder) -> Void
    ) -> Variant {
        // The encoder is built once per variant, not once per repetition: the
        // question is what encoding costs, not what allocating an encoder costs.
        let encoder = JSONEncoder()
        configure(encoder)
        var best = Int64.max
        var bytes = 0
        for _ in 0..<max(1, repetitions) {
            let started = DispatchTime.now()
            bytes = (try? encoder.encode(state).count) ?? 0
            best = min(best, LoadRunner.micros(since: started))
        }
        return Variant(
            name: name, bestMicros: best, bytes: bytes,
            deterministic: deterministic)
    }

    public static func report(on state: MonitorState, repetitions: Int = 20) -> String {
        let variants = run(on: state, repetitions: repetitions)
        var lines = [
            "## Encoder-A/B (\(state.sessions.count) Sessions)", "",
            "| Variante | best µs | KB | deterministisch |",
            "|---|---:|---:|---|",
        ]
        for variant in variants {
            lines.append(
                "| \(variant.name) | \(variant.bestMicros) "
                    + "| \(variant.bytes / 1024) "
                    + "| \(variant.deterministic ? "ja" : "nein") |")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Builds a state of the requested size through the real reducer, so the
    /// experiment encodes the same record shape the app persists.
    public static func makeState(sessions: Int, turns: Int = 3) -> MonitorState {
        let events = LoadEventFactory.events(
            for: LoadScenario(id: "encode", sessions: sessions, turnsPerSession: turns),
            startingAt: Date(timeIntervalSince1970: 1_700_000_000))
        var state = MonitorState.empty
        for event in events { state = Reducer.reduce(state, event) }
        return state
    }
}
