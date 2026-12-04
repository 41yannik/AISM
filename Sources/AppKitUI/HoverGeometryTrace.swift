import AppKit

/// Debug-only, privacy-safe record of hover-card placement decisions.
///
/// Every record carries geometry and a trigger name only: never a title, a
/// detail value, a prompt or an answer. Debug builds enable it with
/// `AISM_HOVER_TRACE=1` (records are echoed to stderr) or programmatically
/// from tests. Release builds compile `record` to a no-op.
@MainActor
final class HoverGeometryTrace {
    struct Record: Equatable, Sendable {
        let trigger: String
        let railFrame: CGRect?
        let visibleFrame: CGRect
        let naturalSize: CGSize
        let cardFrame: CGRect
        /// Own-process on-screen windows with the card's width; more than one
        /// means a predecessor panel is still observable.
        let visibleCardCount: Int
    }

    static let shared = HoverGeometryTrace()
    private static let capacity = 256

    private(set) var records: [Record] = []
    var isEnabled: Bool
    var echoesToStandardError: Bool

    init() {
        #if DEBUG
        let flag = ProcessInfo.processInfo.environment["AISM_HOVER_TRACE"] == "1"
        isEnabled = flag
        echoesToStandardError = flag
        #else
        isEnabled = false
        echoesToStandardError = false
        #endif
    }

    func record(_ record: Record) {
        #if DEBUG
        guard isEnabled else { return }
        records.append(record)
        if records.count > Self.capacity {
            records.removeFirst(records.count - Self.capacity)
        }
        if echoesToStandardError {
            let line =
                "hover-trace \(record.trigger)"
                + " rail=\(Self.describe(record.railFrame))"
                + " visible=\(Self.describe(record.visibleFrame))"
                + " natural=\(Int(record.naturalSize.width))x\(Int(record.naturalSize.height))"
                + " card=\(Self.describe(record.cardFrame))"
                + " windows=\(record.visibleCardCount)\n"
            FileHandle.standardError.write(Data(line.utf8))
        }
        #endif
    }

    func reset() {
        records.removeAll()
    }

    /// Own-process on-screen windows whose width matches `width` (±1 pt) and
    /// that are taller than a rail chip. Used only while tracing.
    static func onScreenWindowCount(width: CGFloat) -> Int {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return 0 }
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        return list.filter { entry in
            guard entry[kCGWindowOwnerPID as String] as? Int == pid,
                let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                let entryWidth = (bounds["Width"] as? NSNumber)?.doubleValue,
                let entryHeight = (bounds["Height"] as? NSNumber)?.doubleValue
            else { return false }
            return abs(CGFloat(entryWidth) - width) <= 1 && entryHeight > 20
        }.count
    }

    private static func describe(_ rect: CGRect?) -> String {
        guard let rect else { return "nil" }
        return "(\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height)))"
    }
}
