import Foundation
import CoreGraphics

/// Pure geometry for the hover detail card. AppKit only supplies screen frames.
public enum SessionInfoPlacement {
    public static let clearance: CGFloat = 8
    /// Space kept between the card and the edge of the visible frame.
    public static let screenInset: CGFloat = 8

    /// The card's width: fixed, and never wider than the visible frame minus
    /// the inset on both sides.
    public static func cardWidth(visibleWidth: CGFloat) -> CGFloat {
        max(1, min(HorizontalPanelLayout.hoverCardWidth, visibleWidth - 2 * screenInset))
    }

    /// Select the display that owns most of the rail. A panel can straddle two
    /// screens; choosing the first intersecting screen makes placement depend
    /// on AppKit's screen ordering and can clamp the card onto the wrong one.
    public static func preferredScreenIndex(
        panelFrame: CGRect?,
        near point: CGPoint,
        screenFrames: [CGRect]
    ) -> Int? {
        if let panelFrame {
            let overlaps = screenFrames.enumerated().map { index, frame in
                let intersection = frame.intersection(panelFrame)
                let area =
                    intersection.isNull || intersection.isEmpty
                    ? 0 : intersection.width * intersection.height
                return (index: index, area: area)
            }
            if let best = overlaps.max(by: { lhs, rhs in lhs.area < rhs.area }),
                best.area > 0
            {
                return best.index
            }
        }
        return screenFrames.firstIndex { $0.contains(point) }
    }

    /// Bounds the window independently of its document's natural height.
    /// Keep the established below/above full-fit policy. When neither fits,
    /// retain the below-rail anchor and scroll overflow inside that viewport.
    /// If the rail is outside the display, visibility takes precedence.
    public static func frame(
        naturalSize: CGSize, near point: CGPoint,
        visibleFrame: CGRect, panelFrame: CGRect?,
        anchorX: CGFloat? = nil
    ) -> CGRect {
        guard visibleFrame.width > 0, visibleFrame.height > 0 else { return .zero }
        let width = min(max(1, naturalSize.width), visibleFrame.width)
        let height = min(max(1, naturalSize.height), visibleFrame.height)
        let anchor = topLeft(
            size: CGSize(width: width, height: naturalSize.height),
            near: point, visibleFrame: visibleFrame, panelFrame: panelFrame,
            anchorX: anchorX)
        let x = min(max(anchor.x, visibleFrame.minX), visibleFrame.maxX - width)
        guard anchor.y > visibleFrame.minY else {
            return CGRect(x: x, y: visibleFrame.minY, width: width, height: height)
        }
        let top = min(anchor.y, visibleFrame.maxY)
        let viewportHeight = min(height, top - visibleFrame.minY)
        return CGRect(x: x, y: top - viewportHeight, width: width, height: viewportHeight)
    }

    /// Unbounded anchor geometry retained for callers that only need an edge.
    /// Window presentation must use `frame` with a scrollable natural document.
    /// Coordinates are AppKit-style (bottom-left origin, y up). A panel-owned
    /// anchor ignores pointer position, preferring below, then a complete fit
    /// above, then below with a bounded viewport supplied by `frame`.
    public static func topLeft(
        size: CGSize,
        near point: CGPoint,
        visibleFrame: CGRect,
        panelFrame: CGRect?,
        anchorX: CGFloat? = nil
    ) -> CGPoint {
        if let panelFrame {
            // A hovered dot centres the card on itself, kept `screenInset`
            // inside the visible frame; without a dot the card starts at the
            // rail's left edge as before.
            let x =
                anchorX.map {
                    clampedX(
                        $0 - size.width / 2, cardWidth: size.width,
                        visibleFrame: visibleFrame, inset: screenInset)
                }
                ?? clampedX(
                    panelFrame.minX,
                    cardWidth: size.width,
                    visibleFrame: visibleFrame,
                    inset: 0)
            let belowTop = panelFrame.minY - clearance
            if belowTop - size.height >= visibleFrame.minY {
                return CGPoint(x: x, y: belowTop)
            }

            let aboveTop = panelFrame.maxY + clearance + size.height
            if aboveTop <= visibleFrame.maxY {
                return CGPoint(x: x, y: aboveTop)
            }

            // The card fits on neither side. Adjacency wins over full
            // visibility: hang the card from the rail's bottom edge and clamp
            // the top edge into the visible frame. The window must use `frame` and a scrollable document to
            // keep this anchor without clipping inaccessible content.
            return CGPoint(
                x: x,
                y: min(
                    panelFrame.minY - clearance,
                    // Display-unplug defense: keep the top edge on screen when the
                    // rail itself sits above the visible frame.
                    visibleFrame.maxY - clearance))
        }

        var x = point.x - 12
        var y = point.y - 16
        x = clampedX(x, cardWidth: size.width, visibleFrame: visibleFrame, inset: 8)
        // setFrameTopLeftPoint: y is top edge; card extends downward.
        if y - size.height < visibleFrame.minY {
            y = point.y + size.height + 16
            // If flipping still fails, clamp into visible frame.
            if y - size.height < visibleFrame.minY {
                y = visibleFrame.minY + size.height + 8
            }
            if y > visibleFrame.maxY {
                y = visibleFrame.maxY - 8
            }
        }
        return CGPoint(x: x, y: y)
    }

    private static func clampedX(
        _ proposedX: CGFloat,
        cardWidth: CGFloat,
        visibleFrame: CGRect,
        inset: CGFloat
    ) -> CGFloat {
        let minimumX = visibleFrame.minX + inset
        let maximumX = max(minimumX, visibleFrame.maxX - cardWidth - inset)
        return min(max(proposedX, minimumX), maximumX)
    }
}
