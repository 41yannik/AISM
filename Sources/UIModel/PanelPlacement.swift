import Foundation
import CoreGraphics

public struct ScreenFrame: Equatable {
    public let id: String
    public let visibleFrame: CGRect
    public init(id: String, visibleFrame: CGRect) {
        self.id = id
        self.visibleFrame = visibleFrame
    }
}

public struct PanelPosition: Codable, Equatable {
    public let screenUUID: String
    public let frame: CGRect
    /// Always false since the panel stopped being user-resizable.
    ///
    /// Kept for one release, and still decoded leniently, so a saved position
    /// written by the previous version stays readable if the user goes back to
    /// it. Nothing reads the value any more.
    public var userSized: Bool

    public init(screenUUID: String, frame: CGRect, userSized: Bool = false) {
        self.screenUUID = screenUUID
        self.frame = frame
        self.userSized = userSized
    }

    private enum CodingKeys: String, CodingKey { case screenUUID, frame, userSized }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        screenUUID = try values.decode(String.self, forKey: .screenUUID)
        frame = try values.decode(CGRect.self, forKey: .frame)
        userSized = try values.decodeIfPresent(Bool.self, forKey: .userSized) ?? false
    }
}

public enum PanelPlacement {
    /// Returns a frame guaranteed to sit fully inside a current screen.
    /// If the saved screen is present, the saved frame is clamped into it;
    /// otherwise the panel is centered on the fallback screen.
    public static func resolve(
        saved: PanelPosition?,
        screens: [ScreenFrame],
        fallback: ScreenFrame,
        panelSize: CGSize
    ) -> CGRect {
        if let saved, let screen = screens.first(where: { $0.id == saved.screenUUID }) {
            return resizedFrame(
                current: saved.frame, targetSize: panelSize, visibleFrame: screen.visibleFrame)
        }
        return clamp(centered(size: panelSize, in: fallback.visibleFrame), into: fallback.visibleFrame)
    }

    /// Resizes without making a user-positioned panel jump. The nearest
    /// horizontal screen edge stays anchored; the top edge stays fixed.
    public static func resizedFrame(
        current: CGRect,
        targetSize: CGSize,
        visibleFrame: CGRect
    ) -> CGRect {
        let distanceToLeft = abs(current.minX - visibleFrame.minX)
        let distanceToRight = abs(visibleFrame.maxX - current.maxX)
        let x =
            distanceToLeft <= distanceToRight
            ? current.minX : current.maxX - targetSize.width
        let proposed = CGRect(
            x: x,
            y: current.maxY - targetSize.height,
            width: targetSize.width,
            height: targetSize.height)
        return clamp(proposed, into: visibleFrame)
    }

    /// Resizes with the trailing and top edges pinned.
    ///
    /// The header controls — collapse, settings, close — sit in the panel's top
    /// right corner. Pinning that corner is what lets the board unfold to the
    /// left and fold back to the right, leaving all three exactly under the
    /// pointer that just clicked one of them.
    ///
    /// `resizedFrame`'s nearest-edge rule is right for a rail that merely
    /// changes width as sessions come and go, because it keeps a panel parked
    /// near a screen edge parked there. Across a mode change it is wrong: a rail
    /// left of centre anchors its leading edge, so the board grows rightwards
    /// and drags the controls the better part of its own width away.
    public static func modeChangeFrame(
        current: CGRect,
        targetSize: CGSize,
        visibleFrame: CGRect
    ) -> CGRect {
        let proposed = CGRect(
            x: current.maxX - targetSize.width,
            y: current.maxY - targetSize.height,
            width: targetSize.width,
            height: targetSize.height)
        return clamp(proposed, into: visibleFrame)
    }

    private static func centered(size: CGSize, in bounds: CGRect) -> CGRect {
        let midX = bounds.origin.x + bounds.size.width / 2
        let midY = bounds.origin.y + bounds.size.height / 2
        return CGRect(
            x: midX - size.width / 2,
            y: midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private static func clamp(_ frame: CGRect, into bounds: CGRect) -> CGRect {
        let width = min(frame.size.width, bounds.size.width)
        let height = min(frame.size.height, bounds.size.height)
        let x = min(max(frame.origin.x, bounds.origin.x), bounds.origin.x + bounds.size.width - width)
        let y = min(max(frame.origin.y, bounds.origin.y), bounds.origin.y + bounds.size.height - height)
        return CGRect(x: x, y: y, width: width, height: height)
    }
}
