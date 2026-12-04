import AppKit
import SwiftUI
import UIModel

/// Finds a hovered chip's frame in screen coordinates from its source id, so
/// the hover card can centre on the dot under the pointer. Views are held
/// weakly and drop out when they are torn down.
@MainActor
final class HoverAnchorRegistry {
    static let shared = HoverAnchorRegistry()
    private let views = NSMapTable<NSUUID, NSView>(keyOptions: .strongMemory, valueOptions: .weakMemory)

    func register(_ view: NSView, for id: HoverSourceID) {
        views.setObject(view, forKey: id.rawValue as NSUUID)
    }

    /// nil when the view is gone or not in a window.
    func screenFrame(of id: HoverSourceID) -> NSRect? {
        guard let view = views.object(forKey: id.rawValue as NSUUID),
            let window = view.window
        else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

/// AppKit enter/exit for one rail chip. SwiftUI `.onHover` is unreliable on a
/// non-activating accessory `NSPanel` (tracking dies until the panel is
/// ordered out and back in). `NSTrackingArea` with `.activeAlways` keeps
/// working while the app is not frontmost and the panel is not key.
struct SessionChipHoverView: NSViewRepresentable {
    /// Called with the emitting view's identity so the coordinator can tell a
    /// rebuilt view's enter from its predecessor's late teardown exit.
    var onHover: (HoverSourceID, Bool) -> Void

    func makeNSView(context: Context) -> TrackingView {
        let view = TrackingView()
        view.onHover = onHover
        return view
    }

    func updateNSView(_ nsView: TrackingView, context: Context) {
        nsView.onHover = onHover
        nsView.syncHoverState()
    }

    final class TrackingView: NSView {
        /// Stable for the view's lifetime; a rebuilt view gets a new one.
        let sourceID = HoverSourceID()
        var onHover: ((HoverSourceID, Bool) -> Void)?
        /// Where the pointer is, in window base coordinates. Production reads
        /// the live event stream; the composed lifecycle harness substitutes a
        /// scripted pointer so layout passes agree with the scripted events.
        var pointerLocation: (NSWindow) -> NSPoint = { $0.mouseLocationOutsideOfEventStream }
        private var tracking: NSTrackingArea?
        private var isInside = false

        /// Extra points beyond the visual 22×22 slot so the pointer need not
        /// hit the dot dead-center. Neighbors may overlap slightly; last enter
        /// wins and the info-window hide delay absorbs chip-to-chip exits.
        private static let hitSlop: CGFloat = 3

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            MainActor.assumeIsolated { HoverAnchorRegistry.shared.register(self, for: sourceID) }
            // Clicks must reach the SwiftUI Button above/below; we only track.
            // Tracking areas fire enter/exit even though hitTest returns nil.
        }

        required init?(coder: NSCoder) { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            tracking = nil
            // Before first layout the host view is zero-sized; an expanded
            // empty rect would never match the pointer after layout until the
            // next updateTrackingAreas pass (which is easy to miss on a
            // non-key panel). Wait for a real slot size.
            guard bounds.width > 0, bounds.height > 0 else { return }
            // Explicit expanded rect (not .inVisibleRect) so hover works a few
            // points outside the laid-out slot without changing layout metrics.
            let expanded = bounds.insetBy(dx: -Self.hitSlop, dy: -Self.hitSlop)
            let options: NSTrackingArea.Options = [
                .mouseEnteredAndExited,
                .activeAlways,
                .enabledDuringMouseDrag,
            ]
            let area = NSTrackingArea(
                rect: expanded, options: options, owner: self, userInfo: nil)
            addTrackingArea(area)
            tracking = area
            syncHoverState()
        }

        override func layout() {
            super.layout()
            // SwiftUI host resizes the representable after makeNSView; force
            // tracking to match the final chip bounds immediately.
            updateTrackingAreas()
        }

        override func mouseEntered(with event: NSEvent) {
            deliverHover(true)
        }

        override func mouseExited(with event: NSEvent) {
            deliverHover(false)
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            // Window teardown must not leave hover ownership stuck on this row.
            if newWindow == nil { deliverHover(false) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            syncHoverState()
        }

        /// Re-derives hover ownership from the live pointer position.
        ///
        /// Enter/exit events alone miss two transitions on a non-activating
        /// panel: a recreated tracking view never sees `mouseEntered` while
        /// the pointer rests still, and an ordered-out window can leave the
        /// previous ownership stuck (the "hover is dead until relaunch"
        /// defect). This check is transition-guarded, so it is safe to call
        /// from any layout or update event.
        func syncHoverState() {
            guard let window, window.isVisible else {
                deliverHover(false)
                return
            }
            // Window-base coordinates straight from the event stream;
            // `convert(_:from: nil)` maps exactly that space.
            let point = convert(pointerLocation(window), from: nil)
            let expanded = bounds.insetBy(dx: -Self.hitSlop, dy: -Self.hitSlop)
            deliverHover(expanded.contains(point))
        }

        private func deliverHover(_ inside: Bool) {
            guard inside != isInside else { return }
            isInside = inside
            onHover?(sourceID, inside)
        }

        /// Do not participate in hit testing so the navigate Button keeps clicks.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func rearm() {
            updateTrackingAreas()
        }
    }
}
