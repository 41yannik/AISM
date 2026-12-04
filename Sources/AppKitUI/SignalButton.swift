import AppKit
import QuartzCore
import SwiftUI
import UIModel

extension SignalColor {
    var swiftUI: Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }
}

/// The one state symbol in the product: a round, glowing signal dot.
///
/// It is deliberately a single filled circle with a glow, not a stack of core,
/// ring and halo. The layered version read as a camera lens or a power button
/// and drew attention to its own construction; a status light should just be a
/// lit dot in the state's colour.
///
/// A ring only appears under Differentiate Without Color, where hue cannot
/// carry the distinction and a shape signature has to. Everywhere else the
/// remaining channels are colour, pulse rhythm and the always-present text.
///
/// The pulse is a glow breath: the halo brightens and dims in the state's
/// rhythm while the dot itself holds its size. A dot that grows and shrinks
/// made the rail restless without saying anything the rhythm did not.
///
/// The current release claim is macOS 26 pending older-system matrix runs.
/// Lowering it later requires availability review for this view as well as a
/// real-system pass; visual effects are not adopted without both.
///
/// Under the opt-in symbol presentation a caller that passes `symbol` gets the
/// animated state symbol in the same footprint instead of the dot. Callers
/// that pass none, such as the onboarding legend explaining the dot colours,
/// keep the dot.
struct SignalButton: View {
    let style: BeaconStyle
    let diameter: CGFloat
    let label: String
    var hint: String?
    var action: (() -> Void)?
    var symbol: SignalSymbolSpec?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.signalPresentation) private var presentation
    var body: some View {
        if let action {
            Button(action: action) { dot }
                .buttonStyle(.plain)
                .contentShape(Circle())
                .accessibilityLabel(label)
                .accessibilityHint(hint ?? "")
        } else {
            // Decorative: the row's own label already says everything, so a
            // second announcement would only add noise for VoiceOver.
            dot.accessibilityHidden(true)
        }
    }

    @ViewBuilder private var dot: some View {
        if presentation == .symbol, let symbol {
            SignalSymbolView(spec: symbol, diameter: diameter)
        } else {
            SignalLayerView(
                style: style,
                diameter: diameter,
                animates: style.pulse != nil && !reduceMotion
            )
            .frame(width: diameter * 2, height: diameter * 2)
        }
    }
}

private struct SignalPresentationKey: EnvironmentKey {
    static let defaultValue: SignalPresentation = .dot
}

extension EnvironmentValues {
    /// Set once at the panel root from the user's setting; every signal below
    /// it follows.
    var signalPresentation: SignalPresentation {
        get { self[SignalPresentationKey.self] }
        set { self[SignalPresentationKey.self] = newValue }
    }
}

/// The symbol presentation: an SF Symbol in the state's own colour, with a
/// soft same-hue glow so it sits in the rail like the dot does. Motion comes
/// from the spec only; the spec is already `.none` under Reduce Motion and
/// while the panel is hidden, so nothing animates that nobody can see.
struct SignalSymbolView: View {
    let spec: SignalSymbolSpec
    let diameter: CGFloat

    var body: some View {
        Image(systemName: spec.systemName)
            .font(.system(size: diameter * 1.3, weight: .semibold))
            .foregroundStyle(spec.color.swiftUI)
            .shadow(color: spec.color.withOpacity(0.55).swiftUI, radius: diameter * 0.4)
            .modifier(SignalSymbolMotionModifier(motion: spec.motion))
            .frame(width: diameter * 2, height: diameter * 2)
    }
}

/// The deployment target is macOS 14, where rotate, wiggle and indefinite
/// bounce do not exist yet. Spin is a plain rotation everywhere, so its period
/// holds on every system; bounce and wiggle fall back to the macOS 14 pulse.
private struct SignalSymbolMotionModifier: ViewModifier {
    let motion: SignalSymbolMotion
    @State private var spinning = false
    @State private var arrivals = 0

    func body(content: Content) -> some View {
        switch motion {
        case .none:
            content
        case .spin(let period):
            content
                .rotationEffect(.degrees(spinning ? 360 : 0))
                .animation(
                    .linear(duration: period).repeatForever(autoreverses: false),
                    value: spinning
                )
                .onAppear { spinning = true }
                // Leaving the spin (panel hidden, another state, Reduce
                // Motion) must reset it; otherwise the next appearance sets
                // the value it already has and no rotation starts.
                .onDisappear { spinning = false }
        case .bounce(let pause):
            if #available(macOS 15, *) {
                content.symbolEffect(
                    .bounce, options: .repeat(.periodic(delay: pause)),
                    isActive: true)
            } else {
                content.symbolEffect(.pulse, options: .repeating, isActive: true)
            }
        case .wiggle(let pause):
            if #available(macOS 15, *) {
                content.symbolEffect(
                    .wiggle, options: .repeat(.periodic(delay: pause)),
                    isActive: true)
            } else {
                content.symbolEffect(.pulse, options: .repeating, isActive: true)
            }
        case .settle:
            content
                .symbolEffect(.bounce, value: arrivals)
                .onAppear { arrivals += 1 }
        }
    }
}

/// AppKit/Core Animation surface for one signal. The SwiftUI body is evaluated
/// only when style/accessibility state changes; breathing stays entirely on
/// the render server.
private struct SignalLayerView: NSViewRepresentable {
    var style: BeaconStyle
    var diameter: CGFloat
    var animates: Bool

    func makeNSView(context: Context) -> SignalLayerNSView {
        SignalLayerNSView()
    }

    func updateNSView(_ view: SignalLayerNSView, context: Context) {
        view.update(style: style, diameter: diameter, animates: animates)
    }
}

/// The halo is a composited radial gradient, not a shadow. The earlier shadow
/// halo had to be rasterized to stay off the CPU (an animated shadow radius
/// re-rasterizes every frame; docs/experiments/load-and-scalability.md), and
/// scale-animating that bitmap magnified its rectangular edge into a visible
/// square around every pulsing dot. A gradient keeps its full falloff inside
/// its own layer, needs no rasterization, and its opacity animates on the
/// compositor alone.
private final class SignalLayerNSView: NSView {
    private let halo = CAGradientLayer()
    private let core = CAShapeLayer()
    private let ring = CAShapeLayer()
    private var configuration: Configuration?

    /// How far the glow reaches: the halo layer's side relative to the dot
    /// diameter. 2.2 makes a rail dot's glow exactly fill its 22-point slot.
    private static let haloExtent: CGFloat = 2.2
    /// Same-hue stops fading to alpha zero (never through black); the inner
    /// plateau sits under the opaque core, the tail approximates a gaussian.
    private static let haloStops: [(location: NSNumber, alpha: Double)] = [
        (0.0, 1.0), (0.45, 1.0), (0.62, 0.45), (0.82, 0.15), (1.0, 0.0),
    ]

    private struct Configuration: Equatable {
        var style: BeaconStyle
        var diameter: CGFloat
        var animates: Bool
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.masksToBounds = false
        layer?.addSublayer(halo)
        layer?.addSublayer(core)
        layer?.addSublayer(ring)
    }

    required init?(coder: NSCoder) {
        nil
    }

    func update(style: BeaconStyle, diameter: CGFloat, animates: Bool) {
        let next = Configuration(
            style: style, diameter: diameter, animates: animates)
        guard next != configuration else { return }
        configuration = next

        let size = diameter * 2
        let center = CGPoint(x: size / 2, y: size / 2)
        let coreRect = CGRect(
            x: center.x - diameter / 2,
            y: center.y - diameter / 2,
            width: diameter,
            height: diameter)
        let ringDiameter = diameter * 1.8
        let ringRect = CGRect(
            x: center.x - ringDiameter / 2,
            y: center.y - ringDiameter / 2,
            width: ringDiameter,
            height: ringDiameter)
        let color = style.core.nsColor.cgColor

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for signalLayer in [core, ring] {
            signalLayer.frame = CGRect(x: 0, y: 0, width: size, height: size)
            signalLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            signalLayer.position = center
        }
        // The halo owns a larger frame so its whole falloff lives inside the
        // layer; the view never clips it (masksToBounds is off).
        let haloSide = diameter * Self.haloExtent
        halo.frame = CGRect(
            x: center.x - haloSide / 2,
            y: center.y - haloSide / 2,
            width: haloSide,
            height: haloSide)
        halo.type = .radial
        halo.startPoint = CGPoint(x: 0.5, y: 0.5)
        halo.endPoint = CGPoint(x: 1, y: 1)
        halo.colors = Self.haloStops.map {
            style.core.withOpacity(style.haloOpacity * $0.alpha).nsColor.cgColor
        }
        halo.locations = Self.haloStops.map(\.location)

        core.path = CGPath(ellipseIn: coreRect, transform: nil)
        core.fillColor = color
        core.shadowColor = color
        core.shadowOpacity = 0.9
        core.shadowRadius = style.glowRadius * 0.72
        core.shadowOffset = .zero

        ring.path = CGPath(ellipseIn: ringRect, transform: nil)
        ring.fillColor = nil
        ring.strokeColor = color
        ring.lineWidth = max(1, ringDiameter * style.ringWidth)
        ring.lineCap = style.ringDash.isEmpty ? .round : .butt
        ring.lineDashPattern = style.ringDash.map {
            NSNumber(value: Double($0 * ringDiameter))
        }
        ring.isHidden = style.ringWidth <= 0
        CATransaction.commit()

        restartAnimation(style: style, animates: animates)
    }

    /// The pulse is a glow breath and nothing else: the halo's opacity travels
    /// in the state's rhythm, the dot never changes size. The earlier scale
    /// animations magnified the rasterized halo bitmap into a visible square
    /// and made the rail restless.
    private func restartAnimation(style: BeaconStyle, animates: Bool) {
        for signalLayer in [halo, core] as [CALayer] {
            signalLayer.removeAnimation(forKey: "aism.breathe")
            signalLayer.removeAnimation(forKey: "aism.opacity")
        }
        halo.removeAnimation(forKey: "aism.glow")
        halo.opacity = 1
        guard animates, let pulse = style.pulse else { return }

        let glow = CABasicAnimation(keyPath: "opacity")
        glow.fromValue = pulse.minGlowOpacity
        glow.toValue = pulse.maxGlowOpacity
        configure(glow, period: pulse.period)
        halo.add(glow, forKey: "aism.glow")
    }

    private func configure(
        _ animation: CABasicAnimation,
        period: TimeInterval
    ) {
        animation.duration = period
        animation.autoreverses = true
        animation.repeatCount = .infinity
        animation.timingFunction = CAMediaTimingFunction(
            name: .easeInEaseOut)
        animation.isRemovedOnCompletion = false
    }
}

private extension SignalColor {
    var nsColor: NSColor {
        NSColor(
            calibratedRed: CGFloat(red),
            green: CGFloat(green),
            blue: CGFloat(blue),
            alpha: CGFloat(opacity))
    }
}
