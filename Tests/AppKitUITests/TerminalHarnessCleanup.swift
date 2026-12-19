import AppKit
import Foundation

/// Closes only idle tabs belonging to one opted-in Terminal harness run.
/// Busy tabs may be used by a person, so cleanup never sends them commands.
enum TerminalHarnessCleanup {
    enum Failure: Error {
        case invalidMarker
        case ambiguousInstance
        case automationFailed
        case automationTimedOut
        case unresolvedTabs(Int)
    }

    static func close(marker: String) throws {
        let prefix = "aism-nav-"
        guard marker.hasPrefix(prefix),
            let uuid = UUID(uuidString: String(marker.dropFirst(prefix.count))),
            marker == prefix + uuid.uuidString.lowercased()
        else { throw Failure.invalidMarker }

        // Shell startup can take several seconds. Never send commands to a busy tab.
        try retryIdleTabs(attempts: 20) { closeIdle in
            try matchingTabs(marker: marker, closeIdle: closeIdle)
        } pause: {
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    static func retryIdleTabs(
        attempts: Int, inventory: (Bool) throws -> Int, pause: () -> Void
    ) throws {
        var retriedInventory = false
        for _ in 0..<max(0, attempts) {
            do {
                if try inventory(true) == 0 { return }
            } catch Failure.automationFailed where !retriedInventory {
                // A tab can disappear during enumeration. Re-read once.
                retriedInventory = true
            }
            pause()
        }
        let remaining = try inventory(false)
        guard remaining == 0 else { throw Failure.unresolvedTabs(remaining) }
    }

    private static func matchingTabs(marker: String, closeIdle: Bool) throws -> Int {
        let apps = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Terminal")
        guard !apps.isEmpty else { return 0 }
        guard apps.count == 1 else { throw Failure.ambiguousInstance }
        let action =
            closeIdle
            ? """
            if (count of tabs of ownedWindow) is 1 and not (busy of ownedTab) then
                close ownedWindow
            end if
            """ : ""
        let script = """
            if application id "com.apple.Terminal" is not running then return "0"
            set matchingCount to 0
            with timeout of 3 seconds
                tell application id "com.apple.Terminal"
                    repeat with windowIndex from (count of windows) to 1 by -1
                        set ownedWindow to window windowIndex
                        repeat with tabIndex from (count of tabs of ownedWindow) to 1 by -1
                            set ownedTab to tab tabIndex of ownedWindow
                            if (custom title of ownedTab) is "\(marker)" then
                                set matchingCount to matchingCount + 1
                                \(action)
                            end if
                        end repeat
                    end repeat
                end tell
            end timeout
            return matchingCount as text
            """
        // nosemgrep: aism-process-construction -- opt-in test closes only UUID-marked idle Terminal tabs
        let process = Process()
        // nosemgrep: aism-process-runs-shell-or-interpreter -- marker validated as a canonical UUID; action is fixed script text
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let output = Pipe()
        process.standardOutput = output
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        guard finished.wait(timeout: .now() + 5) == .success else {
            // Stop only this test's stuck automation runner, never Terminal.
            process.terminate()
            throw Failure.automationTimedOut
        }
        guard process.terminationStatus == 0,
            let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8),
            let count = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)), count >= 0
        else { throw Failure.automationFailed }
        return count
    }
}
