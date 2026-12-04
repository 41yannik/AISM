import AppKit
import SwiftUI
import UIModel
@testable import AppKitUI

/// WindowServer-side view of this process's windows, in AppKit coordinates.
///
/// Tests sample what is really on screen rather than trusting the frame a
/// panel reports about itself: an ordered-out predecessor or a self-resizing
/// hosting view shows up here and nowhere else.
enum OnScreenWindowSampler {
    struct Sample: Equatable {
        let windowNumber: Int
        /// AppKit coordinates (origin bottom-left, y up).
        let frame: NSRect
    }

    static func ownWindows(excluding excluded: Set<Int> = []) -> [Sample] {
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        let globalHeight =
            NSScreen.screens.first { $0.frame.origin == .zero }?
            .frame.height ?? NSScreen.main!.frame.height
        return list.compactMap { entry in
            guard entry[kCGWindowOwnerPID as String] as? Int == pid,
                let number = entry[kCGWindowNumber as String] as? Int,
                !excluded.contains(number),
                let bounds = entry[kCGWindowBounds as String] as? [String: Any],
                let x = (bounds["X"] as? NSNumber)?.doubleValue,
                let y = (bounds["Y"] as? NSNumber)?.doubleValue,
                let width = (bounds["Width"] as? NSNumber)?.doubleValue,
                let height = (bounds["Height"] as? NSNumber)?.doubleValue
            else { return nil }
            // CG y grows downward from the primary screen's top edge.
            let top = globalHeight - CGFloat(y)
            return Sample(
                windowNumber: number,
                frame: NSRect(x: x, y: top - height, width: width, height: height))
        }
    }

    /// Windows that look like a hover card: matching width, taller than a chip.
    static func cards(width: CGFloat, excluding excluded: Set<Int> = []) -> [Sample] {
        ownWindows(excluding: excluded).filter {
            abs($0.frame.width - width) <= 2 && $0.frame.height > 20
        }
    }

    /// Measures `SessionInfoView` exactly the way the production window must,
    /// on a host that is never on screen, so tests hold an independent oracle
    /// for the height the card window is supposed to get.
    @MainActor
    static func fittedCardHeight(
        title: String, detail: SessionDetail, usage: SessionUsagePresentation?,
        signalState: SessionSignalState, width: CGFloat
    ) -> CGFloat {
        let controller = NSHostingController(
            rootView: SessionInfoView(
                detail: detail, title: title, usage: usage,
                signalState: signalState, width: width))
        controller.view.setFrameSize(NSSize(width: width, height: 1))
        controller.view.invalidateIntrinsicContentSize()
        controller.view.needsLayout = true
        controller.view.layoutSubtreeIfNeeded()
        let measured = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)
        ).height
        return ceil(measured)
    }
}
