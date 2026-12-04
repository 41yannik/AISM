import Foundation
import XCTest

/// The settings look up their German texts through `L10n.text(key, default:)`.
/// Every key a settings page uses must exist in both tables with exactly the
/// text the code falls back to, so a build without the resource bundle reads
/// the same as one with it. Mirrors the onboarding key test.
final class SettingsLocalizationTests: XCTestCase {
    private let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/AppKitUI")

    /// Files whose `settings.*` lookups belong to the settings. The welcome
    /// page reuses one settings key for the same sentence.
    private let usingFiles = ["SettingsPages.swift", "OnboardingView.swift"]

    /// key -> fallback text, from every `L10n.text("settings.…", default: "…")`.
    private func lookups() throws -> [String: String] {
        let call = try NSRegularExpression(
            pattern: #"L10n\.text\(\s*"(settings\.[A-Za-z.]+)"\s*,\s*default:\s*"((?:[^"\\]|\\.)*)""#)
        var found: [String: String] = [:]
        for file in usingFiles {
            let code = try String(contentsOf: sources.appendingPathComponent(file), encoding: .utf8)
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
            for match in call.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                guard let key = Range(match.range(at: 1), in: code),
                    let text = Range(match.range(at: 2), in: code)
                else { continue }
                let value = String(code[text])
                if let earlier = found[String(code[key])] {
                    XCTAssertEqual(earlier, value, "\(code[key]) has two different fallbacks")
                }
                found[String(code[key])] = value
            }
        }
        return found
    }

    private func table(_ lang: String) throws -> [String: String] {
        let strings = try String(
            contentsOf: sources.appendingPathComponent("Resources/\(lang).lproj/Localizable.strings"),
            encoding: .utf8)
        let entry = try NSRegularExpression(
            pattern: #"^"(settings\.[A-Za-z.]+)"\s*=\s*"((?:[^"\\]|\\.)*)";"#,
            options: .anchorsMatchLines)
        var entries: [String: String] = [:]
        for match in entry.matches(in: strings, range: NSRange(strings.startIndex..., in: strings)) {
            guard let key = Range(match.range(at: 1), in: strings),
                let value = Range(match.range(at: 2), in: strings)
            else { continue }
            entries[String(strings[key])] = String(strings[value])
        }
        return entries
    }

    func testSettingsKeysExistInBothTablesWithTheFallbackText() throws {
        let used = try lookups()
        XCTAssertGreaterThanOrEqual(used.count, 12, "the scan found the settings lookups")
        for lang in ["de", "Base"] {
            let defined = try table(lang)
            for (key, fallback) in used.sorted(by: { $0.key < $1.key }) {
                XCTAssertEqual(defined[key], fallback, "\(lang): \(key) missing or differs from its fallback")
            }
        }
    }

    /// Dead keys of the retired "Info & Datenschutz" tab are gone: every
    /// defined settings key is looked up, and nothing else.
    func testLocalizableStringsHoldExactlyTheSettingsKeysTheCodeUses() throws {
        let used = Set(try lookups().keys)
        for lang in ["de", "Base"] {
            let defined = Set(try table(lang).keys)
            XCTAssertEqual(used.subtracting(defined), [], "\(lang): keys used but not defined")
            XCTAssertEqual(defined.subtracting(used), [], "\(lang): dead settings keys")
        }
    }
}
