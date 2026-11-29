import AppKit
import SwiftUI

/// CORTANA's avatar: an original "neuron orb" character with three dendrite antennae
/// ending in glowing synapse nodes. Drawn entirely in code; scales to any size.
///
/// The idle "bob" runs as a Core Animation layer animation, not a SwiftUI animation: a repeat-forever SwiftUI
/// animation re-runs the view graph and the window's layout (including the toolbar bridge) on every frame,
/// which burned CPU and crashed the window (`_postWindowNeedsUpdateConstraints`). Layer animations run in
/// the render server and never touch SwiftUI or layout.
struct MascotView: View {
    enum Mood: Sendable, Hashable { case idle, happy, thinking, sleepy }

    var mood: Mood = .idle
    var animated: Bool = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if animated && !reduceMotion {
                BobbingHost(content: art)
            } else {
                art
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }

    private var art: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                antennae(s)
                body(s)
                face(s)
            }
            .frame(width: s, height: s)
            .position(x: geo.size.width / 2, y: geo.size.height / 2)
        }
    }

    // MARK: Parts

    private func antennae(_ s: CGFloat) -> some View {
        let tips: [(CGPoint, Color)] = [
            (CGPoint(x: 0.24, y: 0.10), Palette.teal),
            (CGPoint(x: 0.50, y: 0.03), Palette.sun),
            (CGPoint(x: 0.76, y: 0.10), Palette.coral),
        ]
        return ZStack {
            ForEach(0..<3, id: \.self) { i in
                let (tip, color) = tips[i]
                Path { p in
                    let base = CGPoint(x: s * (0.38 + 0.12 * CGFloat(i)), y: s * 0.30)
                    let end = CGPoint(x: s * tip.x, y: s * tip.y + s * 0.05)
                    p.move(to: base)
                    p.addQuadCurve(to: end, control: CGPoint(x: (base.x + end.x) / 2, y: s * 0.12))
                }
                .stroke(Palette.primaryLip, style: StrokeStyle(lineWidth: s * 0.035, lineCap: .round))

                let glow = i == 1 || mood == .thinking
                Circle()
                    .fill(RadialGradient(colors: [.white, color], center: .topLeading, startRadius: 0, endRadius: s * 0.07))
                    .frame(width: s * 0.11, height: s * 0.11)
                    .shadow(color: color.opacity(glow ? 0.9 : 0.5), radius: glow ? s * 0.05 : s * 0.025)
                    .position(x: s * tip.x, y: s * tip.y + s * 0.05)
                    .opacity(mood == .sleepy ? 0.45 : 1)
            }
        }
    }

    private func body(_ s: CGFloat) -> some View {
        ZStack {
            // Clay lip (the darker underside that gives the 3D feel)
            Circle()
                .fill(Palette.primaryLip)
                .frame(width: s * 0.66, height: s * 0.66)
                .offset(y: s * 0.035)
            Circle()
                .fill(RadialGradient(colors: [Color(light: 0x9CC4FF, dark: 0x9CC4FF), Palette.primary],
                                     center: UnitPoint(x: 0.35, y: 0.3), startRadius: s * 0.02, endRadius: s * 0.42))
                .frame(width: s * 0.66, height: s * 0.66)
            // Specular highlight
            Ellipse()
                .fill(.white.opacity(0.45))
                .frame(width: s * 0.18, height: s * 0.10)
                .rotationEffect(.degrees(-30))
                .offset(x: -s * 0.15, y: -s * 0.18)
        }
        .offset(y: s * 0.12)
    }

    private func face(_ s: CGFloat) -> some View {
        ZStack {
            HStack(spacing: s * 0.10) {
                eye(s, mirrored: false)
                eye(s, mirrored: true)
            }
            .offset(y: s * 0.07)

            HStack(spacing: s * 0.30) {
                Circle().fill(Palette.coral.opacity(0.55)).frame(width: s * 0.07, height: s * 0.05)
                Circle().fill(Palette.coral.opacity(0.55)).frame(width: s * 0.07, height: s * 0.05)
            }
            .offset(y: s * 0.17)

            mouth(s).offset(y: s * 0.22)
        }
    }

    @ViewBuilder
    private func eye(_ s: CGFloat, mirrored: Bool) -> some View {
        switch mood {
        case .happy:
            Arc(up: true)
                .stroke(Palette.indigo, style: StrokeStyle(lineWidth: s * 0.03, lineCap: .round))
                .frame(width: s * 0.10, height: s * 0.06)
        case .sleepy:
            Capsule().fill(Palette.indigo).frame(width: s * 0.10, height: s * 0.022)
        case .idle, .thinking:
            ZStack {
                Ellipse().fill(.white).frame(width: s * 0.13, height: s * 0.15)
                Circle().fill(Palette.indigo)
                    .frame(width: s * 0.075)
                    .offset(x: mood == .thinking ? s * 0.02 : 0, y: mood == .thinking ? -s * 0.025 : s * 0.01)
                Circle().fill(.white).frame(width: s * 0.025)
                    .offset(x: -s * 0.015, y: -s * 0.02)
            }
        }
    }

    @ViewBuilder
    private func mouth(_ s: CGFloat) -> some View {
        switch mood {
        case .sleepy:
            Circle().stroke(Palette.indigo, lineWidth: s * 0.02).frame(width: s * 0.035)
        case .thinking:
            Capsule().fill(Palette.indigo).frame(width: s * 0.06, height: s * 0.018)
        case .idle, .happy:
            Arc(up: false)
                .stroke(Palette.indigo, style: StrokeStyle(lineWidth: s * 0.025, lineCap: .round))
                .frame(width: s * 0.10, height: s * 0.045)
        }
    }
}

/// A simple arc: `up` draws ∩ (happy eyes), otherwise ∪ (smile).
private struct Arc: Shape {
    var up: Bool
    func path(in r: CGRect) -> Path {
        var p = Path()
        if up {
            p.move(to: CGPoint(x: r.minX, y: r.maxY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.maxY), control: CGPoint(x: r.midX, y: r.minY - r.height * 0.6))
        } else {
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addQuadCurve(to: CGPoint(x: r.maxX, y: r.minY), control: CGPoint(x: r.midX, y: r.maxY + r.height * 0.6))
        }
        return p
    }
}

/// The NEUROVA app mark: the mascot on a deep-violet squircle.
struct LogoMark: View {
    var mood: MascotView.Mood = .happy
    var animated = false
    var body: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: s * 0.225, style: .continuous)
                    .fill(LinearGradient(colors: [Color(light: 0x1C3F9E, dark: 0x1C3F9E), Color(light: 0x050C24, dark: 0x050C24)],
                                         startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: s * 0.225, style: .continuous)
                    .strokeBorder(.white.opacity(0.18), lineWidth: s * 0.012)
                // Soft synapse glow behind the character
                Circle()
                    .fill(RadialGradient(colors: [Palette.teal.opacity(0.55), .clear], center: .center,
                                         startRadius: 0, endRadius: s * 0.45))
                    .frame(width: s * 0.9)
                    .offset(y: s * 0.05)
                MascotView(mood: mood, animated: animated)
                    .frame(width: s * 0.82)
                    .offset(y: -s * 0.02)
            }
            .frame(width: s, height: s)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityLabel("NEUROVA")
    }
}

/// Hosts SwiftUI content in a layer-backed view whose layer bobs up and down forever (Core Animation only).
private struct BobbingHost<Content: View>: NSViewRepresentable {
    let content: Content

    func makeNSView(context: Context) -> BobbingView<Content> { BobbingView(rootView: content) }
    func updateNSView(_ view: BobbingView<Content>, context: Context) { view.hosting.rootView = content }
}

private final class BobbingView<Content: View>: NSView {
    let hosting: NSHostingView<Content>
    private var amplitude: CGFloat = 0

    init(rootView: Content) {
        hosting = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        wantsLayer = true
        hosting.wantsLayer = true
        hosting.autoresizingMask = [.width, .height]
        addSubview(hosting)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        hosting.frame = bounds
        let a = min(bounds.width, bounds.height) * 0.02
        if abs(a - amplitude) > 0.5 { amplitude = a; startBobbing() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { startBobbing() }   // layer animations are dropped when a view leaves its window
    }

    private func startBobbing() {
        guard let layer = hosting.layer, amplitude > 0 else { return }
        let bob = CABasicAnimation(keyPath: "transform.translation.y")
        bob.fromValue = -amplitude
        bob.toValue = amplitude
        bob.duration = 1.8
        bob.autoreverses = true
        bob.repeatCount = .infinity
        bob.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(bob, forKey: "bob")
    }
}
