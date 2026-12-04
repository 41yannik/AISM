import AppKit

/// A quiet, fixed menu-bar identity for the app: the monitor with three
/// session dots from the app icon, drawn in code as a vector template.
///
/// Session state belongs to the panel. The glyph follows the system menu-bar
/// appearance and encodes no session state. It is drawn per backing scale, so
/// it stays as sharp as the SF Symbols next to it at 2x and 3x; a bitmap crop
/// of the app icon thinned its strokes to under a point.
enum SessionMonitorIconRenderer {
    /// About the height of a 13 pt SF Symbol in the menu bar, which is 22 pt
    /// (24 pt on notched displays) thick.
    static let glyphSize = NSSize(width: 20, height: 15)
    /// Monitor outline, drawn inside the canvas.
    static let outlineWidth: CGFloat = 1.5
    static let cornerRadius: CGFloat = 3
    static let dotDiameter: CGFloat = 2.5
    /// Dot centres as shares of the width.
    static let dotShares: [CGFloat] = [0.24, 0.50, 0.76]
    static let dividerWidth: CGFloat = 1.25
    /// Divider centre line, from the top of the canvas: its top edge sits on
    /// the 2x pixel grid at 4.5 pt.
    static let dividerY: CGFloat = 5.125
    /// Used only when the tracker itself is blind. This is not a session
    /// signal, which the icon still never carries: it says the app cannot
    /// observe anything, and that has to be visible without opening the panel.
    static let blindSymbolName = "rectangle.stack.badge.person.crop"
    static let accessibilityDescription = "AI Session Monitor"

    static func image(trackingIsDead: Bool = false) -> NSImage {
        if trackingIsDead,
            let blind = NSImage(
                systemSymbolName: blindSymbolName,
                accessibilityDescription: accessibilityDescription)
        {
            let configured =
                blind.withSymbolConfiguration(
                    NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)) ?? blind
            // A template image is tinted by the system and cannot carry a
            // warning colour, so the blind state opts out of templating.
            configured.isTemplate = false
            return configured
        }
        return glyph
    }

    /// The monitor glyph: outline, header line and three dots. Built once:
    /// the drawing handler renders per backing scale on demand, and the image
    /// is never mutated after this, so every status refresh can share it.
    private static let glyph: NSImage = {
        let image = NSImage(size: glyphSize, flipped: true) { rect in
            NSColor.black.setStroke()
            NSColor.black.setFill()
            let inset = outlineWidth / 2
            let outline = NSBezierPath(
                roundedRect: rect.insetBy(dx: inset, dy: inset),
                xRadius: cornerRadius, yRadius: cornerRadius)
            outline.lineWidth = outlineWidth
            outline.stroke()

            let innerBottom = rect.maxY - outlineWidth
            let line = NSBezierPath()
            line.lineWidth = dividerWidth
            line.move(to: NSPoint(x: rect.minX + inset, y: dividerY))
            line.line(to: NSPoint(x: rect.maxX - inset, y: dividerY))
            line.stroke()
            let dotsTop = dividerY + dividerWidth / 2
            let centreY = (dotsTop + innerBottom) / 2
            for share in dotShares {
                NSBezierPath(
                    ovalIn: NSRect(
                        x: rect.width * share - dotDiameter / 2,
                        y: centreY - dotDiameter / 2,
                        width: dotDiameter, height: dotDiameter)
                ).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }()
}
