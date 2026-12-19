import Foundation
import DomainCore

/// One technical value in the hover card's usage section. This is derived,
/// in-memory presentation data and never part of persisted session truth.
public struct SessionUsageMetric: Equatable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let value: String
    public let detail: String?
    /// Provider-reported remaining quota, normalized to 0...1. It is nil for
    /// token and price rows because those values are not a quota.
    public let remainingFraction: Double?
    /// Old or past-reset quota: drawn dimmed, never as a live number. Same
    /// rule as the usage overview (`UsageOverviewMetric.isStale`).
    public let isStale: Bool

    public init(
        id: String,
        label: String,
        value: String,
        detail: String? = nil,
        remainingFraction: Double? = nil,
        isStale: Bool = false
    ) {
        self.id = id
        self.label = label
        self.value = value
        self.detail = detail
        if let remainingFraction, remainingFraction.isFinite,
            (0...1).contains(remainingFraction)
        {
            self.remainingFraction = remainingFraction
        } else {
            self.remainingFraction = nil
        }
        self.isStale = isStale
    }

    /// The hover card shows the overview's own metric unchanged, so both
    /// surfaces read the same labels, values, bars and reset lines.
    public init(_ metric: UsageOverviewMetric) {
        self.init(
            id: metric.id, label: metric.label, value: metric.value,
            detail: metric.detail, remainingFraction: metric.remainingFraction,
            isStale: metric.isStale)
    }
}

public enum SessionUsageKind: String, Equatable, Sendable {
    case subscription
    case tokens
    case unavailable
}

/// Usage shown only in the hovered session card. Subscription values describe
/// the provider account shared by sessions; API/tokens describe this session.
public struct SessionUsagePresentation: Equatable, Sendable {
    public let kind: SessionUsageKind
    /// Makes account-wide quota and session-local counters visibly distinct.
    public let contextText: String
    public let metrics: [SessionUsageMetric]
    /// "Stand: heute 12:31" for a quota value older than five minutes, the
    /// overview's wording.
    public let ageText: String?
    /// The overview's one hint for a stale subscription card.
    public let note: String?

    public init(
        kind: SessionUsageKind,
        contextText: String = "",
        metrics: [SessionUsageMetric],
        ageText: String? = nil,
        note: String? = nil
    ) {
        self.kind = kind
        self.contextText = contextText
        self.metrics = metrics
        self.ageText = ageText
        self.note = note
    }

    public var accessibilityLabel: String {
        ([contextText]
            + metrics.map { metric in
                [metric.label, metric.value, metric.detail]
                    .compactMap { $0 }
                    .joined(separator: ", ")
            } + [ageText, note].compactMap { $0 })
            .filter { !$0.isEmpty }.joined(separator: "; ")
    }
}

/// Compact technical notation for the session hover card.
public enum UsageValueFormatter {
    public static func compact(_ value: Int) -> String {
        if value >= 1_000_000 {
            let scaled = Double(value) / 1_000_000
            return scaled >= 100
                ? "\(Int(scaled.rounded()))M"
                : String(format: "%.1fM", scaled)
        }
        if value >= 1_000 {
            let scaled = Double(value) / 1_000
            return scaled >= 100
                ? "\(Int(scaled.rounded()))k"
                : String(format: "%.1fk", scaled)
        }
        return "\(value)"
    }

    /// Input and output only. Cache tokens are bookkeeping the card does not
    /// need; the ledger still keeps them.
    public static func tokensText(_ totalsByModel: [String: UsageTokenTotals]) -> String {
        var input = 0
        var output = 0
        for totals in totalsByModel.values {
            input = UsageTokenTotals.saturatingAdd(input, totals.inputTokens)
            output = UsageTokenTotals.saturatingAdd(output, totals.outputTokens)
        }
        return compact(input) + " in · " + compact(output) + " out"
    }

    /// Scale before taking the complement so 99.95 percent used lands on
    /// the half-tenth boundary instead of just below it.
    private static func remainingTenths(_ window: UsageWindow) -> Double {
        (1_000 - window.usedPercent * 10).rounded()
    }

    /// Value of a quota row: the remaining share, "0 % übrig" when used up
    /// (owner decision 2026-10-06; the bar is then empty).
    public static func remainingText(_ window: UsageWindow) -> String {
        let rounded = remainingTenths(window) / 10
        if rounded == rounded.rounded() {
            return "\(Int(rounded)) % übrig"
        }
        return String(format: "%.1f", rounded)
            .replacingOccurrences(of: ".", with: ",") + " % übrig"
    }

    /// A window the provider reports as fully used. Callers must have
    /// excluded windows past their reset first: after the reset the old
    /// reading is no evidence of exhaustion.
    /// Judged on the displayed rounding (0.1 %), the same rounding that
    /// makes the value read "0 % übrig".
    public static func isExhausted(_ window: UsageWindow) -> Bool {
        remainingTenths(window) <= 0
    }

    /// Line under a quota row. An exhausted window says when it comes back,
    /// or that the next provider report will tell, when no reset is known.
    public static func quotaDetailText(_ window: UsageWindow, timeZone: TimeZone = .current) -> String? {
        let reset = resetText(window.resetsAt, timeZone: timeZone)
        guard isExhausted(window) else { return reset }
        return reset ?? "Neuer Stand mit der nächsten Nachricht"
    }

    public static func windowLabel(minutes: Int) -> String {
        if minutes % 1_440 == 0 { return "\(minutes / 1_440) Tage" }
        if minutes % 60 == 0 { return "\(minutes / 60) Std." }
        return "\(minutes) Min."
    }

    public static func resetText(_ date: Date?, timeZone: TimeZone = .current) -> String? {
        guard let date else { return nil }
        // No-break spaces keep "am 23.09." and "um 00:00 Uhr" whole, so a
        // narrow card wraps between date and time, never inside either.
        return "Zurücksetzung am\u{00A0}"
            + UsageClockText.dayAndTime(date, timeZone: timeZone, space: "\u{00A0}")
    }
}

/// German clock texts for usage rows, built from Gregorian calendar
/// components: the same digits a de_DE `DateFormatter` with these fixed
/// formats prints, without allocating a formatter per row and without a
/// shared formatter that callers on different threads would have to share.
enum UsageClockText {
    /// "14:00" when `date` falls on the same day as `now` in `timeZone`,
    /// otherwise "30.09. um 14:00 Uhr", so a time is never ambiguous.
    static func sameDayOrDate(
        _ date: Date, now: Date, timeZone: TimeZone
    ) -> (isToday: Bool, text: String) {
        let calendar = gregorian(timeZone)
        if calendar.isDate(date, inSameDayAs: now) {
            return (true, time(date, calendar: calendar))
        }
        return (false, dayAndTime(date, calendar: calendar, space: " "))
    }

    /// "30.09. um 14:00 Uhr", with `space` before and after the time.
    static func dayAndTime(_ date: Date, timeZone: TimeZone, space: String) -> String {
        dayAndTime(date, calendar: gregorian(timeZone), space: space)
    }

    /// "01.10." in the given zone.
    static func dayAndMonth(_ date: Date, timeZone: TimeZone) -> String {
        let parts = gregorian(timeZone).dateComponents([.day, .month], from: date)
        return twoDigits(parts.day) + "." + twoDigits(parts.month) + "."
    }

    static func isSameDay(_ date: Date, _ other: Date, timeZone: TimeZone) -> Bool {
        gregorian(timeZone).isDate(date, inSameDayAs: other)
    }

    private static func dayAndTime(_ date: Date, calendar: Calendar, space: String) -> String {
        let parts = calendar.dateComponents([.day, .month], from: date)
        return twoDigits(parts.day) + "." + twoDigits(parts.month) + ". um" + space
            + time(date, calendar: calendar) + space + "Uhr"
    }

    private static func time(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return twoDigits(parts.hour) + ":" + twoDigits(parts.minute)
    }

    private static func gregorian(_ timeZone: TimeZone) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar
    }

    private static func twoDigits(_ value: Int?) -> String {
        let value = value ?? 0
        return value < 10 ? "0\(value)" : String(value)
    }
}

public enum UsageScopeLabels {
    public static func scopeText(_ scope: UsageCounterScope) -> String {
        switch scope {
        case .sinceObservationStart: return "seit Beobachtungsstart"
        case .providerSessionTotal: return "Session-Gesamt"
        case .providerAccountSnapshot: return "Anbieter-Kontingent"
        }
    }
}
