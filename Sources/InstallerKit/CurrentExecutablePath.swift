import Darwin
import Foundation

/// Resolves the executable vnode's current filesystem path rather than
/// freezing argv[0]. macOS keeps a running executable alive when its containing
/// bundle is renamed or moved; `proc_pidpath` follows that vnode to its current
/// location while argv[0] continues to name the launch location.
public enum CurrentExecutablePath {
    public static func resolve(processPath: String?, argument0: String) -> String {
        let candidate = processPath.flatMap { $0.isEmpty ? nil : $0 } ?? argument0
        return URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path
    }

    public static func live(argument0: String = CommandLine.arguments[0]) -> String {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let length = proc_pidpath(getpid(), &buffer, UInt32(buffer.count))
        let processPath = length > 0 ? String(cString: buffer) : nil
        return resolve(processPath: processPath, argument0: argument0)
    }
}
