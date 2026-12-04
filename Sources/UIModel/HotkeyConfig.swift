import Foundation

public enum HotkeyParseError: Error, Equatable {
    case empty
    case malformedSeparator
    case noModifier
    case multipleKeys
    case unknownKey(String)
    /// Syntactically valid, but the chord belongs to macOS, standard app
    /// commands or text input (see `HotkeyConfig.isReserved`).
    case reserved
}

/// Why a recorded keystroke cannot become a hotkey. Separate from
/// `HotkeyParseError`: a recorder never produces empty or malformed input,
/// only chords the binding vocabulary does not cover.
public enum HotkeyCaptureError: Error, Equatable {
    case noModifier
    case unsupportedKey
    case reserved

    public var message: String {
        switch self {
        case .noModifier:
            return "Mindestens eine Modifikatortaste gedrückt halten (⌘, ⌥, ⌃ oder ⇧)"
        case .unsupportedKey:
            return "Nur Buchstabentasten (A–Z) werden unterstützt"
        case .reserved:
            return HotkeyConfig.reservedMessage
        }
    }
}

public enum HotkeyRegistrationResult: Equatable {
    case success
    case conflict
    /// The hotkey system itself is not available (no Carbon handler installed
    /// yet, or the app is running headless). Distinct from `.conflict`, which
    /// the user can actually resolve by picking another chord.
    case unavailable

    public var message: String? {
        switch self {
        case .success: return nil
        case .conflict: return "Tastenkombination ist bereits belegt"
        case .unavailable: return "Hotkey-System ist nicht verfügbar"
        }
    }
}

/// A global-hotkey binding in Carbon terms (keyCode + modifier bitmask),
/// plus a display string. Kept AppKit-free so it stays in UIModel; the Carbon
/// constants are duplicated as plain numbers.
public struct HotkeyConfig: Equatable {
    public let keyCode: UInt32
    public let carbonModifiers: UInt32
    public let display: String

    public init(keyCode: UInt32, carbonModifiers: UInt32, display: String) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
        self.display = display
    }

    static let cmdKey: UInt32 = 0x0100
    static let shiftKey: UInt32 = 0x0200
    static let optionKey: UInt32 = 0x0800
    static let controlKey: UInt32 = 0x1000

    public static let defaultToggle = HotkeyConfig(
        keyCode: 0x2E, carbonModifiers: cmdKey | optionKey, display: "⌥⌘M")

    /// ANSI letter -> Carbon virtual keycode (kVK_ANSI_*).
    static let letterKeyCodes: [Character: UInt32] = [
        "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06,
        "x": 0x07, "c": 0x08, "v": 0x09, "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E,
        "r": 0x0F, "y": 0x10, "t": 0x11, "o": 0x1F, "u": 0x20, "i": 0x22, "p": 0x23,
        "l": 0x25, "j": 0x26, "k": 0x28, "n": 0x2D, "m": 0x2E,
    ]

    public static func parse(_ spec: String) throws -> HotkeyConfig {
        guard !spec.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HotkeyParseError.empty
        }
        let tokens = spec.lowercased()
            .split(separator: "+", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard tokens.allSatisfy({ !$0.isEmpty }) else {
            throw HotkeyParseError.malformedSeparator
        }

        var modifiers: UInt32 = 0
        var key: Character?
        for token in tokens {
            switch token {
            case "cmd", "command", "⌘": modifiers |= cmdKey
            case "opt", "option", "alt", "⌥": modifiers |= optionKey
            case "shift", "⇧": modifiers |= shiftKey
            case "ctrl", "control", "⌃": modifiers |= controlKey
            default:
                guard token.count == 1, let ch = token.first, letterKeyCodes[ch] != nil else {
                    throw HotkeyParseError.unknownKey(token)
                }
                guard key == nil else { throw HotkeyParseError.multipleKeys }
                key = ch
            }
        }
        guard modifiers != 0 else { throw HotkeyParseError.noModifier }
        guard let key, let code = letterKeyCodes[key] else { throw HotkeyParseError.empty }
        guard !isReserved(keyCode: code, carbonModifiers: modifiers) else {
            throw HotkeyParseError.reserved
        }

        var display = ""
        if modifiers & controlKey != 0 { display += "⌃" }
        if modifiers & optionKey != 0 { display += "⌥" }
        if modifiers & shiftKey != 0 { display += "⇧" }
        if modifiers & cmdKey != 0 { display += "⌘" }
        display += String(key).uppercased()

        return HotkeyConfig(keyCode: code, carbonModifiers: modifiers, display: display)
    }

    /// Carbon virtual keycode -> ANSI letter; reverse of `letterKeyCodes`.
    static let keyCodeLetters: [UInt32: Character] =
        Dictionary(uniqueKeysWithValues: letterKeyCodes.map { ($0.value, $0.key) })

    /// Builds a spec string from a captured key event, in the same token
    /// vocabulary `parse` accepts. A recorded chord then goes through exactly
    /// the validation, registration and persistence path a typed one does.
    /// AppKit-free on purpose: the NSEvent handling stays in AppKitUI, this
    /// mapping stays testable.
    public static func capturedSpec(
        keyCode: UInt16, command: Bool, option: Bool, shift: Bool, control: Bool
    ) -> Result<String, HotkeyCaptureError> {
        guard command || option || shift || control else {
            return .failure(.noModifier)
        }
        guard let letter = keyCodeLetters[UInt32(keyCode)] else {
            return .failure(.unsupportedKey)
        }
        var modifiers: UInt32 = 0
        if command { modifiers |= cmdKey }
        if option { modifiers |= optionKey }
        if shift { modifiers |= shiftKey }
        if control { modifiers |= controlKey }
        guard !isReserved(keyCode: UInt32(keyCode), carbonModifiers: modifiers) else {
            return .failure(.reserved)
        }
        var tokens: [String] = []
        if control { tokens.append("ctrl") }
        if option { tokens.append("opt") }
        if shift { tokens.append("shift") }
        if command { tokens.append("cmd") }
        tokens.append(String(letter))
        return .success(tokens.joined(separator: "+"))
    }

    // MARK: Reserved chords

    public static let reservedMessage =
        "Diese Kombination ist für macOS, Standardbefehle von Apps oder die Texteingabe reserviert. Wähle eine andere."

    /// Carbon hot keys are delivered before the frontmost app sees the key,
    /// so a registered chord silently takes it away system-wide.
    ///
    /// Two groups are refused:
    /// - Chords that type text: ⇧-only, ⌥-only and ⌥⇧-only letters (on the
    ///   German layout ⌥L types "@", ⌥E types "€").
    /// - Standard macOS and app commands, listed per modifier set below.
    ///
    /// The list is a floor, not a conflict detector: other apps' shortcuts
    /// cannot be seen from here, and Carbon reports only exclusive
    /// registrations as a conflict.
    static let reservedLetters: [UInt32: Set<Character>] = [
        // Copy, paste, cut, undo, select all, quit, close, hide, minimize,
        // new, save, print, find, new tab.
        cmdKey: ["c", "v", "x", "z", "a", "q", "w", "h", "m", "n", "s", "p", "f", "t"],
        // Redo, log out.
        cmdKey | shiftKey: ["z", "q"],
        // Lock screen, full screen.
        cmdKey | controlKey: ["q", "f"],
        // Show/hide Dock, hide others, close all windows.
        cmdKey | optionKey: ["d", "h", "w"],
        // Log out without confirmation.
        cmdKey | optionKey | shiftKey: ["q"],
    ]

    static let textInputModifierSets: Set<UInt32> = [
        shiftKey, optionKey, optionKey | shiftKey,
    ]

    public static func isReserved(keyCode: UInt32, carbonModifiers: UInt32) -> Bool {
        guard let letter = keyCodeLetters[keyCode] else { return false }
        if textInputModifierSets.contains(carbonModifiers) { return true }
        return reservedLetters[carbonModifiers]?.contains(letter) == true
    }
}
