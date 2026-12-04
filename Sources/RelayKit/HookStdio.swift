import Darwin
import Foundation

/// Best-effort stdout for a hook answer.
///
/// A hook client can close its read end of stdout, or exit, before the handler
/// writes. A plain `FileHandle.write` then does one of two bad things: without
/// `F_SETNOSIGPIPE` the process dies of SIGPIPE, and with it the write raises an
/// Objective-C exception that aborts the process. Either way every event the
/// relay had queued is lost. A hook answer is advisory, so a lost answer must
/// never take the relay down.
///
/// Used by the Antigravity answer and by the Codex `{}` acknowledgement.
public enum HookStdio {
    public static func write(_ text: String, to handle: FileHandle = .standardOutput) {
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        try? handle.write(contentsOf: Data(text.utf8))
    }
}
