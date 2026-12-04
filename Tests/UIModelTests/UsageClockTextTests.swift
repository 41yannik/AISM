import XCTest
@testable import UIModel

/// `UsageClockText` replaced a de_DE `DateFormatter` per call. It must print
/// exactly what that formatter printed with the same fixed formats.
final class UsageClockTextTests: XCTestCase {
    private func formatter(_ format: String, _ timeZone: TimeZone) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "de_DE")
        formatter.timeZone = timeZone
        formatter.dateFormat = format
        return formatter
    }

    func testMatchesTheGermanDateFormatterAcrossZonesAndDays() throws {
        let zones = try [
            "UTC", "Europe/Berlin", "America/Los_Angeles", "Asia/Kolkata",
            "Pacific/Chatham",
        ].map { try XCTUnwrap(TimeZone(identifier: $0)) }
        let now = Date(timeIntervalSince1970: 1_790_952_000)
        // Every 37 minutes across 60 days before and after `now`, so midnight,
        // single-digit days and months and DST changes are all crossed.
        let dates = stride(from: -86_400.0 * 60, through: 86_400 * 60, by: 37 * 60)
            .map { now.addingTimeInterval($0) }
        for zone in zones {
            let short = formatter("HH:mm", zone)
            let long = formatter("dd.MM. 'um' HH:mm 'Uhr'", zone)
            let reset = formatter("dd.MM. 'um\u{00A0}'HH:mm'\u{00A0}Uhr'", zone)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            for date in dates {
                let today = calendar.isDate(date, inSameDayAs: now)
                let stamp = UsageClockText.sameDayOrDate(date, now: now, timeZone: zone)
                XCTAssertEqual(stamp.isToday, today)
                XCTAssertEqual(
                    stamp.text, (today ? short : long).string(from: date),
                    "\(zone.identifier) \(date)")
                XCTAssertEqual(
                    UsageClockText.dayAndTime(date, timeZone: zone, space: "\u{00A0}"),
                    reset.string(from: date), "\(zone.identifier) \(date)")
            }
        }
    }
}
