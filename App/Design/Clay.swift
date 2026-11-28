import SwiftUI

/// "Clay 3D" button: a solid colored face sitting on a darker lip. Pressing pushes the face down onto the lip.
struct ClayButtonStyle: ButtonStyle {
    var fill: Color = Palette.primary
    var lip: Color = Palette.primaryLip
    var foreground: Color = .white
    var expand = false
    var gloss = true

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .nFont(.headline)
            .foregroundStyle(foreground)
            .padding(.horizontal, Metrics.xl)
            .padding(.vertical, Metrics.m)
            .frame(maxWidth: expand ? .infinity : nil)
            .background {
                RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                    .fill(LinearGradient(colors: [fill.opacity(0.92), fill], startPoint: .top, endPoint: .bottom))
                    .overlay(alignment: .top) {
                        if gloss { RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                            .fill(.white.opacity(0.22))
                            .frame(height: 6)
                            .padding(.horizontal, 10)
                            .padding(.top, 4)
                        }
                    }
            }
            .offset(y: pressed ? Metrics.lip - 1 : 0)
            .background {
                RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                    .fill(lip)
                    .offset(y: Metrics.lip)
            }
            .padding(.bottom, Metrics.lip)
            .opacity(isEnabled ? 1 : 0.45)
            .saturation(isEnabled ? 1 : 0.3)
            .animation(Motion.press, value: pressed)
            .contentShape(Rectangle())
    }
}

/// Secondary button: white face, soft lip.
struct ClaySecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ClayButtonStyle(fill: Palette.surface, lip: Palette.surfaceLip, foreground: Palette.primary, gloss: false)
            .makeBody(configuration: configuration)
            .overlay {
                RoundedRectangle(cornerRadius: Metrics.buttonRadius, style: .continuous)
                    .strokeBorder(Palette.stroke, lineWidth: 1.5)
                    .padding(.bottom, Metrics.lip)
                    .offset(y: configuration.isPressed ? Metrics.lip - 1 : 0)
            }
    }
}

/// A raised clay card. Use for dashboard tiles and grouped content.
struct ClayCard: ViewModifier {
    var tint: Color? = nil
    var padding: CGFloat = Metrics.xl
    func body(content: Content) -> some View {
        content
            .padding(padding)
            .background {
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(Palette.surface)
                    .overlay {
                        if let tint {
                            RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                                .fill(LinearGradient(colors: [tint.opacity(0.10), .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                        }
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                            .strokeBorder(Palette.stroke, lineWidth: 1.5)
                    }
            }
            .background {
                RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                    .fill(Palette.surfaceLip)
                    .offset(y: Metrics.lip)
            }
            .shadow(color: Palette.indigo.opacity(0.08), radius: 16, y: 10)
            .padding(.bottom, Metrics.lip)
    }
}

extension View {
    func clayCard(tint: Color? = nil, padding: CGFloat = Metrics.xl) -> some View {
        modifier(ClayCard(tint: tint, padding: padding))
    }
}

/// A round "gem" icon badge: colored disc with lip, white SF Symbol inside.
struct IconBadge: View {
    var systemName: String
    var fill: Color = Palette.primary
    var lip: Color = Palette.primaryLip
    var size: CGFloat = 44

    var body: some View {
        ZStack {
            Circle().fill(lip).offset(y: size * 0.07)
            Circle().fill(LinearGradient(colors: [fill.opacity(0.85), fill], startPoint: .top, endPoint: .bottom))
            Circle().fill(.white.opacity(0.25)).frame(width: size * 0.5, height: size * 0.18).offset(y: -size * 0.28)
            Image(systemName: systemName)
                .font(.system(size: size * 0.42, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .padding(.bottom, size * 0.07)
        .accessibilityHidden(true)
    }
}

/// Status pill (e.g. "Ready", "Needs login").
struct StatusPill: View {
    enum Kind { case good, warning, bad, neutral }
    var text: String
    var kind: Kind

    private var color: Color {
        switch kind {
        case .good: Palette.teal; case .warning: Palette.sun; case .bad: Palette.coral; case .neutral: Palette.textSecondary
        }
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(text).nFont(.callout).foregroundStyle(Palette.textPrimary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(color.opacity(0.15)))
    }
}
