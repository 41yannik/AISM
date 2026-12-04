import XCTest
import AppKit
@testable import AppKitUI

final class SessionMonitorIconRendererTests: XCTestCase {
    /// Draws `image` into a bitmap at a fixed pixel density, independent of the
    /// screen's backing scale. Bitmap rows count from the top.
    private func render(_ image: NSImage, scale: CGFloat) throws -> NSBitmapImageRep {
        let rep = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: Int((image.size.width * scale).rounded()),
                pixelsHigh: Int((image.size.height * scale).rounded()),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat {
        rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
    }

    /// Alpha at a point given in glyph points from the top left.
    private func alpha(_ rep: NSBitmapImageRep, pt x: CGFloat, _ y: CGFloat, scale: CGFloat) -> CGFloat {
        alpha(rep, Int((x * scale).rounded(.down)), Int((y * scale).rounded(.down)))
    }

    /// Ink width of the first run along a line of pixels, in pixels: the summed
    /// alpha, so anti-aliased edge pixels count by their coverage.
    private func firstRunCoverage(_ samples: [CGFloat]) -> CGFloat {
        var sum: CGFloat = 0
        for value in samples {
            if value < 0.02 && sum > 0 { break }
            sum += value
        }
        return sum
    }

    func testMenuBarUsesAStateIndependentSessionMonitorGlyph() throws {
        let image = SessionMonitorIconRenderer.image()
        XCTAssertTrue(image.isTemplate, "the glyph must follow the menu-bar appearance")
        XCTAssertEqual(image.size, SessionMonitorIconRenderer.glyphSize)
        XCTAssertEqual(SessionMonitorIconRenderer.glyphSize, NSSize(width: 20, height: 15))
        XCTAssertTrue(
            image === SessionMonitorIconRenderer.image(),
            "the glyph is built once, not on every status refresh")
    }

    /// As tall as a 13 pt SF Symbol and never taller than the menu bar.
    func testGlyphFitsTheMenuBarHeight() throws {
        let size = SessionMonitorIconRenderer.glyphSize
        XCTAssertLessThanOrEqual(size.height, 22)
        XCTAssertLessThanOrEqual(size.height, NSStatusBar.system.thickness)
        XCTAssertGreaterThanOrEqual(size.height, 14, "the glyph must not shrink below its neighbours")
    }

    /// The artwork fills the whole canvas at 2x and 3x, so no padding makes it
    /// look smaller than it is.
    func testGlyphInkFillsTheCanvas() throws {
        for scale: CGFloat in [2, 3] {
            let rep = try render(SessionMonitorIconRenderer.image(), scale: scale)
            let midX = rep.pixelsWide / 2
            let midY = rep.pixelsHigh / 2
            XCTAssertGreaterThan(alpha(rep, midX, 0), 0.8, "top edge at \(scale)x")
            XCTAssertGreaterThan(alpha(rep, midX, rep.pixelsHigh - 1), 0.8, "bottom edge at \(scale)x")
            XCTAssertGreaterThan(alpha(rep, 0, midY), 0.8, "left edge at \(scale)x")
            XCTAssertGreaterThan(alpha(rep, rep.pixelsWide - 1, midY), 0.8, "right edge at \(scale)x")
        }
    }

    /// The outline is 1.5 pt at every density: 3 px at 2x, 4.5 px at 3x. The
    /// old bitmap crop came out at about 0.7 pt.
    func testOutlineStrokeIsOneAndAHalfPointsAtTwoAndThreeTimes() throws {
        let width = SessionMonitorIconRenderer.outlineWidth
        XCTAssertEqual(width, 1.5)
        for scale: CGFloat in [2, 3] {
            let rep = try render(SessionMonitorIconRenderer.image(), scale: scale)
            let midX = rep.pixelsWide / 2
            let top = firstRunCoverage((0..<rep.pixelsHigh).map { alpha(rep, midX, $0) })
            let row = Int((7.5 * scale).rounded(.down))
            let left = firstRunCoverage((0..<rep.pixelsWide).map { alpha(rep, $0, row) })
            XCTAssertEqual(top, width * scale, accuracy: 0.3, "top stroke at \(scale)x")
            XCTAssertEqual(left, width * scale, accuracy: 0.3, "left stroke at \(scale)x")
        }
    }

    /// Three solid dots with empty gaps, centred in the screen area under the
    /// header line.
    func testGlyphDrawsTheMonitorWithHeaderLineAndThreeDots() throws {
        let size = SessionMonitorIconRenderer.glyphSize
        let dotY: CGFloat = 9.625
        for scale: CGFloat in [2, 3] {
            let rep = try render(SessionMonitorIconRenderer.image(), scale: scale)
            for share: CGFloat in [0.24, 0.50, 0.76] {
                XCTAssertGreaterThan(
                    alpha(rep, pt: size.width * share, dotY, scale: scale), 0.8,
                    "dot at \(share), \(scale)x")
            }
            XCTAssertLessThan(
                alpha(rep, pt: size.width * 0.37, dotY, scale: scale), 0.1,
                "gap left of the middle dot, \(scale)x")
            XCTAssertLessThan(
                alpha(rep, pt: size.width * 0.63, dotY, scale: scale), 0.1,
                "gap right of the middle dot, \(scale)x")
            XCTAssertGreaterThan(
                alpha(rep, pt: size.width / 2, 5.0, scale: scale), 0.8,
                "header line, \(scale)x")
            XCTAssertLessThan(
                alpha(rep, pt: size.width / 2, 3.0, scale: scale), 0.1,
                "screen between the top edge and the header line, \(scale)x")
        }
    }

    func testBlindStateKeepsTheWarningSymbol() throws {
        let image = SessionMonitorIconRenderer.image(trackingIsDead: true)
        XCTAssertFalse(image.isTemplate, "the blind state carries a warning colour")
    }

    func testGlyphCarriesTheProductDescription() throws {
        XCTAssertEqual(
            SessionMonitorIconRenderer.accessibilityDescription,
            "AI Session Monitor")
        let image = SessionMonitorIconRenderer.image()
        XCTAssertEqual(image.accessibilityDescription, "AI Session Monitor")
    }
}
