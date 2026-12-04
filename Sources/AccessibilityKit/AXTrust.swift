import ApplicationServices
import AppKit
import Foundation

/// Trust glue (review 10.6): check silently, prompt only on explicit user
/// action, deep-link to the settings pane.
public enum AXTrust {
    public static func isTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    /// Triggers the system prompt; call ONLY from a user-initiated action.
    public static func requestWithPrompt() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    public static func openSystemSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
        NSWorkspace.shared.open(url)
    }
}
