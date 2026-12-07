import SwiftUI

// MARK: - Background

/// Deep-space backdrop: vertical gradient, faint blueprint grid, two slow nebula glows.
struct SpaceBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.void, Color(hex: 0x070B14), Theme.void],
                           startPoint: .top, endPoint: .bottom)
            Canvas { ctx, size in
                let step: CGFloat = 28
                var minor = Path()
                var x: CGFloat = 0
                while x < size.width { minor.move(to: .init(x: x, y: 0)); minor.addLine(to: .init(x: x, y: size.height)); x += step }
                var y: CGFloat = 0
                while y < size.height { minor.move(to: .init(x: 0, y: y)); minor.addLine(to: .init(x: size.width, y: y)); y += step }
                ctx.stroke(minor, with: .color(Color.white.opacity(0.025)), lineWidth: 0.5)
                var major = Path()
                x = 0
                while x < size.width { major.move(to: .init(x: x, y: 0)); major.addLine(to: .init(x: x, y: size.height)); x += step * 4 }
                y = 0
                while y < size.height { major.move(to: .init(x: 0, y: y)); major.addLine(to: .init(x: size.width, y: y)); y += step * 4 }
                ctx.stroke(major, with: .color(Theme.accent.opacity(0.04)), lineWidth: 0.6)
            }
            NebulaGlow()
        }
        .ignoresSafeArea()
    }
}

private struct NebulaGlow: View {
    @State private var drift = false
    var body: some View {
        GeometryReader { geo in
            ZStack {
                Circle()
                    .fill(RadialGradient(colors: [Theme.accent.opacity(0.13), .clear],
                                         center: .center, startRadius: 0, endRadius: 420))
                    .frame(width: 840, height: 840)
                    .position(x: geo.size.width * (drift ? 0.82 : 0.74), y: geo.size.height * 0.05)
                Circle()
                    .fill(RadialGradient(colors: [Theme.accent2.opacity(0.12), .clear],
                                         center: .center, startRadius: 0, endRadius: 380))
                    .frame(width: 760, height: 760)
                    .position(x: geo.size.width * (drift ? 0.08 : 0.16), y: geo.size.height * 0.98)
            }
            .blur(radius: 30)
        }
        .allowsHitTesting(false)
        .onAppear { withAnimation(.easeInOut(duration: 14).repeatForever(autoreverses: true)) { drift = true } }
    }
}

// MARK: - Card

struct GlassCard<Content: View, Accessory: View>: View {
    var title: String
    var subtitle: String? = nil
    var symbol: String? = nil
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    init(_ title: String, subtitle: String? = nil, symbol: String? = nil,
         @ViewBuilder accessory: @escaping () -> Accessory = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.accessory = accessory
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .shadow(color: Theme.accent.opacity(0.7), radius: 4)
                }
                Text(title.uppercased())
                    .font(Theme.label(10.5))
                    .tracking(1.6)
                    .foregroundStyle(Theme.inkDim)
                if let subtitle {
                    Text(subtitle)
                        .font(Theme.mono(10))
                        .foregroundStyle(Theme.inkFaint)
                }
                Spacer(minLength: 8)
                accessory()
            }
            content()
        }
        .padding(16)
        .background(CardSurface())
    }
}

struct CardSurface: View {
    var corner: CGFloat = 14
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(Theme.panel.opacity(0.78))
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.035), .clear],
                                     startPoint: .top, endPoint: .center))
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .strokeBorder(LinearGradient(colors: [Color.white.opacity(0.16), Theme.accent.opacity(0.06), Color.white.opacity(0.03)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing),
                              lineWidth: 1)
            CornerTicks(corner: corner)
        }
        .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
    }
}

/// Small HUD brackets in the card corners.
private struct CornerTicks: View {
    var corner: CGFloat
    var body: some View {
        GeometryReader { g in
            Path { p in
                let l: CGFloat = 9, i: CGFloat = 5
                p.move(to: .init(x: i, y: i + l)); p.addLine(to: .init(x: i, y: i)); p.addLine(to: .init(x: i + l, y: i))
                let w = g.size.width, h = g.size.height
                p.move(to: .init(x: w - i - l, y: h - i)); p.addLine(to: .init(x: w - i, y: h - i)); p.addLine(to: .init(x: w - i, y: h - i - l))
            }
            .stroke(Theme.accent.opacity(0.35), lineWidth: 1)
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Text bits

struct MetricLabel: View {
    var text: String
    var body: some View {
        Text(text.uppercased())
            .font(Theme.label(9.5))
            .tracking(1.2)
            .foregroundStyle(Theme.inkFaint)
    }
}

/// Big number with a small unit, digits roll when they change.
struct BigNumber: View {
    var value: String
    var unit: String = ""
    var size: CGFloat = 30
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(value)
                .font(.system(size: size, weight: .light, design: .monospaced))
                .foregroundStyle(Theme.ink)
                .contentTransition(.numericText())
            if !unit.isEmpty {
                Text(unit)
                    .font(Theme.mono(size * 0.38, .regular))
                    .foregroundStyle(Theme.inkDim)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }
}

struct KeyValueRow: View {
    var key: String
    var value: String
    var swatch: Color? = nil
    var body: some View {
        HStack(spacing: 8) {
            if let swatch {
                RoundedRectangle(cornerRadius: 2).fill(swatch).frame(width: 8, height: 8)
            }
            Text(key).font(.system(size: 12)).foregroundStyle(Theme.inkDim)
            Spacer(minLength: 12)
            Text(value).font(Theme.mono(12)).foregroundStyle(Theme.ink).lineLimit(1)
        }
    }
}

struct StatTile: View {
    var label: String
    var value: String
    var unit: String = ""
    var caption: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            MetricLabel(text: label)
            BigNumber(value: value, unit: unit, size: 22)
            // Always reserve the caption line so tiles in a row share one height.
            Text(caption ?? " ").font(Theme.mono(10)).foregroundStyle(Theme.inkFaint).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.white.opacity(0.025))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.hairline))
        )
    }
}

enum StatusLevel {
    case good, warning, critical
    var color: Color { switch self { case .good: Theme.good; case .warning: Theme.warning; case .critical: Theme.critical } }
    var symbol: String {
        switch self {
        case .good: "checkmark.circle.fill"
        case .warning: "exclamationmark.triangle.fill"
        case .critical: "xmark.octagon.fill"
        }
    }
}

struct StatusBadge: View {
    var level: StatusLevel
    var text: String
    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: level.symbol).font(.system(size: 10, weight: .bold))
            Text(text).font(Theme.label(10.5))
        }
        .foregroundStyle(level.color)
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Capsule().fill(level.color.opacity(0.12)))
        .overlay(Capsule().strokeBorder(level.color.opacity(0.35)))
    }
}

struct Tag: View {
    var text: String
    var color: Color = Theme.inkDim
    var body: some View {
        Text(text)
            .font(Theme.mono(9.5, .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(color.opacity(0.3), lineWidth: 0.5))
    }
}

/// Neon pill button used for primary actions.
struct NeonButtonStyle: ButtonStyle {
    var color: Color = Theme.accent
    var prominent = true
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(prominent ? Theme.void : color)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(
                Capsule().fill(prominent ? AnyShapeStyle(LinearGradient(colors: [color, color.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                                         : AnyShapeStyle(color.opacity(0.1)))
            )
            .overlay(Capsule().strokeBorder(color.opacity(prominent ? 0 : 0.45)))
            .shadow(color: color.opacity(prominent ? (configuration.isPressed ? 0.2 : 0.5) : 0), radius: 10)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// Scrolling page with a big title.
struct PageScaffold<Content: View>: View {
    var title: String
    var subtitle: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.system(size: 26, weight: .thin))
                        .tracking(2)
                        .foregroundStyle(Theme.ink)
                    Text(subtitle)
                        .font(Theme.mono(11))
                        .foregroundStyle(Theme.inkFaint)
                }
                .padding(.bottom, 4)
                content()
            }
            .padding(22)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollIndicators(.never)
    }
}
