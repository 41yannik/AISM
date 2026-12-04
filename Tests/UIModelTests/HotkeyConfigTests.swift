import XCTest
@testable import UIModel

final class HotkeyConfigTests: XCTestCase {
    func testDefaultToggleIsOptCmdM() {
        let d = HotkeyConfig.defaultToggle
        XCTAssertEqual(d.keyCode, 0x2E)  // kVK_ANSI_M
        XCTAssertEqual(d.carbonModifiers, 0x0100 | 0x0800)  // cmdKey | optionKey
        XCTAssertEqual(d.display, "⌥⌘M")
    }

    func testParseEquivalentSpellings() throws {
        for spec in ["cmd+opt+m", "command+option+M", "⌘+⌥+m", "opt+cmd+m"] {
            XCTAssertEqual(try HotkeyConfig.parse(spec), HotkeyConfig.defaultToggle, spec)
        }
    }

    func testDisplayCanonicalOrder() throws {
        // Order is always ⌃⌥⇧⌘ then key, regardless of input order.
        XCTAssertEqual(try HotkeyConfig.parse("cmd+shift+ctrl+opt+a").display, "⌃⌥⇧⌘A")
    }

    func testRejectsNoModifier() {
        XCTAssertThrowsError(try HotkeyConfig.parse("m")) {
            XCTAssertEqual($0 as? HotkeyParseError, .noModifier)
        }
    }

    func testRejectsUnknownKey() {
        XCTAssertThrowsError(try HotkeyConfig.parse("cmd+opt+1")) {
            XCTAssertEqual($0 as? HotkeyParseError, .unknownKey("1"))
        }
    }

    func testRejectsEmpty() {
        XCTAssertThrowsError(try HotkeyConfig.parse("  ")) {
            XCTAssertEqual($0 as? HotkeyParseError, .empty)
        }
    }

    func testRejectsMultipleLetterKeys() {
        XCTAssertThrowsError(try HotkeyConfig.parse("cmd+a+b")) {
            XCTAssertEqual($0 as? HotkeyParseError, .multipleKeys)
        }
    }

    func testRejectsEmptySeparatorComponents() {
        for spec in ["cmd++m", "+cmd+m", "cmd+m+"] {
            XCTAssertThrowsError(try HotkeyConfig.parse(spec), spec) {
                XCTAssertEqual($0 as? HotkeyParseError, .malformedSeparator, spec)
            }
        }
    }

    // MARK: Captured chords (recorder path)

    /// Every letter the parser knows must round-trip through the recorder:
    /// capture builds a spec, parse turns it back into the same binding.
    /// ⌃⌥⌘ is outside every reserved set, so every letter must pass. The
    /// previous version used ⌘ alone and blessed ⌘C, ⌘V and ⌘Q as bindings.
    func testCapturedSpecRoundTripsEveryLetter() throws {
        let modifiers = HotkeyConfig.cmdKey | HotkeyConfig.optionKey | HotkeyConfig.controlKey
        for (letter, code) in HotkeyConfig.letterKeyCodes {
            guard
                case .success(let spec) = HotkeyConfig.capturedSpec(
                    keyCode: UInt16(code), command: true, option: true,
                    shift: false, control: true)
            else { return XCTFail("capture failed for \(letter)") }
            XCTAssertEqual(spec, "ctrl+opt+cmd+\(letter)")
            let parsed = try HotkeyConfig.parse(spec)
            XCTAssertEqual(parsed.keyCode, code, String(letter))
            XCTAssertEqual(parsed.carbonModifiers, modifiers, String(letter))
        }
    }

    // MARK: Reserved chords

    func testTextInputAndSystemChordsAreRejectedByTheParser() {
        for spec in [
            "shift+a", "opt+l", "opt+e", "opt+shift+k",
            "cmd+c", "cmd+v", "cmd+x", "cmd+z", "cmd+a", "cmd+q", "cmd+w",
            "cmd+h", "cmd+m", "cmd+n", "cmd+s", "cmd+p", "cmd+f", "cmd+t",
            "ctrl+cmd+q", "ctrl+cmd+f", "shift+cmd+z", "shift+cmd+q",
            "opt+cmd+d", "opt+cmd+h", "opt+cmd+w", "opt+shift+cmd+q",
        ] {
            XCTAssertThrowsError(try HotkeyConfig.parse(spec), spec) {
                XCTAssertEqual($0 as? HotkeyParseError, .reserved, spec)
            }
        }
    }

    func testTextInputAndSystemChordsAreRejectedByTheRecorder() {
        let cases: [(UInt16, Bool, Bool, Bool, Bool, String)] = [
            (0x00, false, false, true, false, "⇧A"),
            (0x25, false, true, false, false, "⌥L"),
            (0x08, true, false, false, false, "⌘C"),
            (0x0C, true, false, false, false, "⌘Q"),
            (0x0C, true, false, false, true, "⌃⌘Q"),
        ]
        for (code, command, option, shift, control, label) in cases {
            XCTAssertEqual(
                HotkeyConfig.capturedSpec(
                    keyCode: code, command: command, option: option,
                    shift: shift, control: control),
                .failure(.reserved), label)
        }
    }

    func testDefaultAndOrdinaryChordsStayValid() throws {
        XCTAssertEqual(try HotkeyConfig.parse("opt+cmd+m"), HotkeyConfig.defaultToggle)
        XCTAssertEqual(try HotkeyConfig.parse("ctrl+opt+k").display, "⌃⌥K")
        XCTAssertEqual(try HotkeyConfig.parse("cmd+shift+k").display, "⇧⌘K")
        XCTAssertEqual(
            HotkeyConfig.capturedSpec(
                keyCode: 0x2E, command: true, option: true, shift: false, control: false),
            .success("opt+cmd+m"))
        XCTAssertFalse(
            HotkeyConfig.isReserved(
                keyCode: HotkeyConfig.defaultToggle.keyCode,
                carbonModifiers: HotkeyConfig.defaultToggle.carbonModifiers))
    }

    func testCapturedSpecOrdersTokensCanonically() throws {
        guard
            case .success(let spec) = HotkeyConfig.capturedSpec(
                keyCode: 0x2E, command: true, option: true, shift: true, control: true)
        else { return XCTFail("capture failed") }
        XCTAssertEqual(spec, "ctrl+opt+shift+cmd+m")
        XCTAssertEqual(try HotkeyConfig.parse(spec).display, "⌃⌥⇧⌘M")
    }

    func testCapturedSpecRequiresAModifier() {
        XCTAssertEqual(
            HotkeyConfig.capturedSpec(
                keyCode: 0x2E, command: false, option: false, shift: false, control: false),
            .failure(.noModifier))
    }

    func testCapturedSpecRejectsNonLetterKeys() {
        // 0x31 is kVK_Space, which the binding vocabulary does not cover.
        XCTAssertEqual(
            HotkeyConfig.capturedSpec(
                keyCode: 0x31, command: true, option: false, shift: false, control: false),
            .failure(.unsupportedKey))
    }

    /// The reverse map must stay injective and complete, or a keycode would
    /// capture as the wrong letter without any test noticing.
    func testKeyCodeReverseMapMatchesTheLetterTable() {
        XCTAssertEqual(
            HotkeyConfig.keyCodeLetters.count,
            HotkeyConfig.letterKeyCodes.count)
        for (letter, code) in HotkeyConfig.letterKeyCodes {
            XCTAssertEqual(HotkeyConfig.keyCodeLetters[code], letter)
        }
    }
}
