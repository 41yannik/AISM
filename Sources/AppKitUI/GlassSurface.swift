import AppKit
import SwiftUI
import UIModel

/// The tint every glass surface uses. `AISM_GLASS_TINT` overrides it for a
/// design check at launch; the value is clamped, so it cannot go below the
/// floor that keeps the signals readable.
enum GlassSurfaceConfig {
    static let tint = tint(environment: ProcessInfo.processInfo.environment)

    static func tint(environment: [String: String]) -> Double {
        GlassTint.resolved(requested: environment["AISM_GLASS_TINT"].flatMap(Double.init))
    }
}

/// The blurred desktop behind a surface. Always active and always dark: a
/// non-activating panel never becomes the active window, and an inactive
/// material turns flat grey.
struct GlassBackdrop: NSViewRepresentable {
    /// Nil for a titled window, whose own shape already masks its content.
    let cornerRadius: CGFloat?

    func makeNSView(context: Context) -> NSVisualEffectView {
        Self.makeEffectView(cornerRadius: cornerRadius)
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.maskImage = cornerRadius.map(Self.mask(cornerRadius:))
    }

    @MainActor
    static func makeEffectView(cornerRadius: CGFloat?) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .hudWindow
        view.blendingMode = .behindWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        view.maskImage = cornerRadius.map(mask(cornerRadius:))
        return view
    }

    /// A SwiftUI clip shape does not reach a behind-window material; the
    /// effect view needs its own mask.
    static func mask(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius, left: cornerRadius,
            bottom: cornerRadius, right: cornerRadius)
        image.resizingMode = .stretch
        return image
    }
}

/// The black share of the glass plus a faint sheen from the top edge. Without
/// the system material, so the render harness can show it over a fixed
/// backdrop.
struct GlassTintLayer: View {
    let tint: Double

    var body: some View {
        ZStack {
            GlassTint.base.swiftUI.opacity(tint)
            LinearGradient(
                stops: [
                    .init(color: .white.opacity(0.07), location: 0),
                    .init(color: .clear, location: 0.45),
                ],
                startPoint: .top, endPoint: .bottom)
        }
    }
}

/// Material, tint and sheen. Opaque when the user reduces transparency.
struct GlassBackground: View {
    let cornerRadius: CGFloat?
    var tint: Double = GlassSurfaceConfig.tint

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        if reduceTransparency {
            GlassTint.base.swiftUI
        } else {
            ZStack {
                GlassBackdrop(cornerRadius: cornerRadius)
                GlassTintLayer(tint: tint)
            }
        }
    }
}

private struct GlassSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(GlassBackground(cornerRadius: cornerRadius))
            .clipShape(shape)
            .overlay { shape.strokeBorder(edge, lineWidth: 1) }
            .environment(\.colorScheme, .dark)
    }

    /// Lit from above: bright at the top, nearly gone at the bottom. Increased
    /// Contrast gets one even, strong line instead.
    private var edge: LinearGradient {
        let top = contrast == .increased ? GlassEdge.increasedContrast : GlassEdge.top
        let bottom = contrast == .increased ? GlassEdge.increasedContrast : GlassEdge.bottom
        return LinearGradient(
            colors: [.white.opacity(top), .white.opacity(bottom)],
            startPoint: .top, endPoint: .bottom)
    }
}

extension View {
    /// The one floating surface of the app: dark glass, lit edge, dark content.
    func glassSurface(cornerRadius: CGFloat = GlassRadius.surface) -> some View {
        modifier(GlassSurfaceModifier(cornerRadius: cornerRadius))
    }
}
