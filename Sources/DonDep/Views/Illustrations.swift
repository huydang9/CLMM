import SwiftUI

/// The mark of a module on its idle and working screens: its gradient tile on a frosted disc. While the module works,
/// a blue arc turns around the disc (still under Reduce Motion). The frame stays `size`, so the text beside it lines up.
struct Illustration: View {
    let module: Module
    var size: CGFloat = 280
    var isActive = false

    var body: some View {
        let diameter = size * 0.6
        ZStack {
            FrostedDisc()
            if isActive {
                ActiveArc().padding(-8)
            }
            GlossyIcon(symbol: module.symbol, theme: module.theme, size: diameter * 0.42)
        }
        .frame(width: diameter, height: diameter)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A round frosted-glass disc with a bright rim and a soft blue shadow.
struct FrostedDisc: View {
    var body: some View {
        Circle().fill(.white.opacity(0.6))
            .overlay(Circle().strokeBorder(LinearGradient(colors: [.white, .white.opacity(0.4)], startPoint: .top, endPoint: .bottom), lineWidth: 1.5))
            .shadow(color: Color(hex: 0x3A55A8).opacity(0.14), radius: 28, y: 14)
    }
}

/// An arc turning around a disc, for a module at work.
private struct ActiveArc: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            let angle = reduceMotion ? -90 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360
            ZStack {
                Circle().stroke(Color.brand.opacity(0.14), lineWidth: 5)
                Circle()
                    .trim(from: 0, to: 0.28)
                    .stroke(LinearGradient.brand, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .rotationEffect(.degrees(angle))
            }
        }
    }
}

/// A soft light behind the artwork while work is in progress: it brightens and dims like slow breathing and drifts
/// a little, spilling over the scene. Driven by time rather than a repeating animation, so it never catches other
/// changes on screen; with Reduce Motion it stays still at its middle brightness.
private struct BreathingLight: View {
    let color: Color
    let size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let time = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate
            // One breath about every 3.2 s; the drift takes three times as long, so the two never line up.
            let breath = (sin(time * 2 * .pi / 3.2) + 1) / 2
            let drift = time * 2 * .pi / 9.6
            ZStack {
                Circle()
                    .fill(color.opacity(0.25 + 0.55 * breath))
                    .frame(width: size * 1.5, height: size * 1.5)
                    .blur(radius: 90)
                    .scaleEffect(0.85 + 0.25 * breath)
                    .offset(x: cos(drift) * size * 0.08, y: sin(drift) * size * 0.06)
                Circle()
                    .fill(color.opacity(0.25 + 0.35 * (1 - breath)))
                    .frame(width: size * 0.8, height: size * 0.8)
                    .blur(radius: 60)
                    .offset(x: -cos(drift) * size * 0.12, y: -sin(drift) * size * 0.08)
            }
        }
        .allowsHitTesting(false)
    }
}

/// A specular highlight for round glossy objects.
private struct Shine: View {
    let width: CGFloat
    let height: CGFloat

    var body: some View {
        Ellipse()
            .fill(LinearGradient(colors: [.white.opacity(0.85), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
            .frame(width: width, height: height)
            .blur(radius: 1.5)
    }
}

// MARK: Smart Scan: a glowing orb with orbiting sparks

private struct OrbArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @State private var twinkle = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            let degreesPerSecond = isActive ? 140.0 : 26.0
            let spin = (context.date.timeIntervalSinceReferenceDate * degreesPerSecond).truncatingRemainder(dividingBy: 360)
            ZStack {
                orbit(behind: true, spin: spin)
                Circle()
                    .glossy([theme.highlight, theme.accent, theme.top])
                    .frame(width: size * 0.6, height: size * 0.6)
                    .shadow(color: theme.accent.opacity(0.6), radius: 30, y: 16)
                Shine(width: size * 0.34, height: size * 0.18).offset(x: -size * 0.07, y: -size * 0.17)
                TablerIcon("sparkles")
                    .font(.app(size * 0.22, .medium))
                    .foregroundStyle(LinearGradient(colors: [.white, .white.opacity(0.75)], startPoint: .top, endPoint: .bottom))
                    .shadow(color: theme.accent, radius: 12)
                    .scaleEffect(twinkle ? 1.06 : 0.96)
                orbit(behind: false, spin: spin)
            }
        }
        .animation(.easeInOut(duration: isActive ? 0.6 : 1.8).repeatForever(autoreverses: true), value: twinkle)
        .onAppear {
            twinkle = true
        }
    }

    /// An inclined ring with sparks; the back half is drawn behind the orb, the front half over it.
    private func orbit(behind: Bool, spin: Double) -> some View {
        ZStack {
            Circle()
                .trim(from: behind ? 0.5 : 0, to: behind ? 1 : 0.5)
                .stroke(LinearGradient(colors: [.white.opacity(0.7), theme.highlight.opacity(0.2)], startPoint: .leading, endPoint: .trailing),
                        lineWidth: 2.5)
                .frame(width: size * 0.92, height: size * 0.92)
            ForEach(0 ..< 3, id: \.self) { index in
                let angle = spin + Double(index) * 120
                // Below the centre line (positive sine) is the near side once the ring is squashed.
                let isFront = sin(angle * .pi / 180) >= 0
                Circle()
                    .fill(.white)
                    .frame(width: CGFloat(10 - index * 2), height: CGFloat(10 - index * 2))
                    .shadow(color: .white, radius: 6)
                    .offset(x: size * 0.46)
                    .rotationEffect(.degrees(angle))
                    .opacity(isFront == !behind ? 1 : 0)
            }
        }
        .scaleEffect(x: 1, y: 0.3)
        .rotationEffect(.degrees(-16))
    }
}

// MARK: Cleanup: glossy bubbles

private struct BubblesArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @State private var bob = false

    var body: some View {
        ZStack {
            bubble(size * 0.25).offset(x: size * 0.28, y: -size * (bob ? 0.27 : 0.21))
            bubble(size * 0.14).offset(x: -size * 0.31, y: -size * (bob ? 0.2 : 0.27))
            bubble(size * 0.1).offset(x: size * 0.33, y: size * (bob ? 0.14 : 0.2))
            bubble(size * 0.58)
                .overlay {
                    TablerIcon("sparkles")
                        .font(.app(size * 0.18, .medium))
                        .foregroundStyle(.white)
                        .shadow(color: theme.accent, radius: 10)
                }
                .offset(x: -size * 0.03, y: size * 0.03)
        }
        .animation(.easeInOut(duration: isActive ? 0.9 : 2.6).repeatForever(autoreverses: true), value: bob)
        .onAppear {
            bob = true
        }
    }

    private func bubble(_ diameter: CGFloat) -> some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [theme.accent.opacity(0.12), theme.accent.opacity(0.6), theme.top.opacity(0.9)],
                                         center: .init(x: 0.45, y: 0.4), startRadius: 0, endRadius: diameter * 0.6))
            Circle().stroke(AngularGradient(colors: [.white.opacity(0.9), theme.highlight, theme.accent, .white.opacity(0.9)], center: .center),
                            lineWidth: max(1.5, diameter * 0.02))
            Shine(width: diameter * 0.5, height: diameter * 0.26).offset(x: -diameter * 0.1, y: -diameter * 0.26)
            Circle().fill(.white.opacity(0.8)).frame(width: diameter * 0.07).offset(x: diameter * 0.26, y: diameter * 0.22)
        }
        .frame(width: diameter, height: diameter)
        .shadow(color: theme.accent.opacity(0.5), radius: diameter * 0.12, y: diameter * 0.06)
    }
}

// MARK: Applications: an isometric stack of app tiles

private struct AppStackArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @State private var spread = false

    var body: some View {
        let colors: [[Color]] = [[theme.top, theme.bottom], [theme.highlight, theme.top], [theme.accent, theme.highlight]]
        let gap = size * (spread ? 0.15 : 0.1)
        ZStack {
            ForEach(0 ..< 3, id: \.self) { index in
                RoundedRectangle(cornerRadius: size * 0.1, style: .continuous)
                    .glossy(colors[index])
                    .frame(width: size * 0.5, height: size * 0.5)
                    .overlay {
                        if index == 2 {
                            TablerIcon("square.grid.2x2.fill")
                                .font(.app(size * 0.2, .semibold))
                                .foregroundStyle(.white.opacity(0.95))
                                .rotationEffect(.degrees(-45))
                        }
                    }
                    .rotationEffect(.degrees(45))
                    .scaleEffect(x: 1, y: 0.58)
                    .shadow(color: .black.opacity(0.3), radius: 14, y: 12)
                    .offset(y: size * 0.12 - CGFloat(index) * gap)
            }
        }
        .animation(.easeInOut(duration: isActive ? 0.8 : 2.8).repeatForever(autoreverses: true), value: spread)
        .onAppear {
            spread = true
        }
    }
}

// MARK: Large & Old Files: a fan of documents with a size badge

private struct DocumentsArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @State private var fan = false

    var body: some View {
        ZStack {
            card(colors: [theme.highlight, theme.top])
                .rotationEffect(.degrees(fan ? -20 : -12), anchor: .bottom)
                .offset(x: -size * (fan ? 0.1 : 0.06))
            card(colors: [theme.accent, theme.highlight])
                .rotationEffect(.degrees(fan ? 18 : 10), anchor: .bottom)
                .offset(x: size * (fan ? 0.1 : 0.06))
            frontCard
            Circle()
                .glossy([theme.accent, theme.highlight])
                .frame(width: size * 0.2, height: size * 0.2)
                .overlay { Text("GB").font(.app(size * 0.06, .bold)) }
                .shadow(color: theme.accent.opacity(0.6), radius: 10)
                .offset(x: size * 0.17, y: size * 0.18)
                .scaleEffect(fan ? 1.06 : 1)
        }
        .animation(.easeInOut(duration: isActive ? 0.8 : 2.8).repeatForever(autoreverses: true), value: fan)
        .onAppear {
            fan = true
        }
    }

    private func card(colors: [Color]) -> some View {
        RoundedRectangle(cornerRadius: size * 0.05, style: .continuous)
            .glossy(colors)
            .frame(width: size * 0.4, height: size * 0.52)
            .shadow(color: .black.opacity(0.25), radius: 12, y: 8)
    }

    private var frontCard: some View {
        RoundedRectangle(cornerRadius: size * 0.05, style: .continuous)
            .fill(LinearGradient(colors: [.white, Color(hex: 0xF1E6F3)], startPoint: .top, endPoint: .bottom))
            .frame(width: size * 0.42, height: size * 0.54)
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: size * 0.03) {
                    RoundedRectangle(cornerRadius: 3).fill(theme.accent.gradient).frame(width: size * 0.16, height: size * 0.04)
                    ForEach(0 ..< 5, id: \.self) { line in
                        Capsule().fill(theme.top.opacity(0.22)).frame(width: size * (line == 4 ? 0.18 : 0.3), height: size * 0.022)
                    }
                }
                .padding(size * 0.05)
            }
            .shadow(color: .black.opacity(0.3), radius: 16, y: 10)
    }
}

// MARK: Space Map: a glossy planet ringed by the disk's usage

/// A glossy planet whose ring is the disk's usage, with a moon on a wider orbit.
private struct PlanetArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let shares: [Double] = [0.3, 0.22, 0.16, 0.12, 0.1]
    private static let gap = 0.02
    private static let tilt: Double = -16

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            let spin = (time * (isActive ? 70 : 9)).truncatingRemainder(dividingBy: 360)
            let moon = time * (isActive ? 2.2 : 0.5)
            ZStack {
                moonView(angle: moon, front: false)
                ring(spin: spin).mask(half(top: true)).modifier(Tipped())
                Circle()
                    .glossy([Color(hex: 0xA9B6FF), theme.highlight, Color(hex: 0x3A2C9C)])
                    .frame(width: size * 0.48, height: size * 0.48)
                    .shadow(color: theme.accent.opacity(0.6), radius: 26, y: 14)
                Shine(width: size * 0.26, height: size * 0.13).offset(x: -size * 0.06, y: -size * 0.14)
                ring(spin: spin).mask(half(top: false)).modifier(Tipped())
                moonView(angle: moon, front: true)
            }
            .frame(width: size, height: size)
        }
    }

    private func ring(spin: Double) -> some View {
        let colors = SpacePalette.colors
        var start = 0.0
        let arcs = Self.shares.map { share -> (Double, Double) in
            defer { start += share + Self.gap }
            return (start, share)
        }
        return ZStack {
            ForEach(arcs.indices, id: \.self) { index in
                Circle()
                    .trim(from: arcs[index].0, to: arcs[index].0 + arcs[index].1)
                    .stroke(colors[index % colors.count].gradient, style: StrokeStyle(lineWidth: size * 0.06, lineCap: .round))
            }
            Circle().stroke(.white.opacity(0.25), lineWidth: 1.5).padding(-size * 0.06)
        }
        .frame(width: size * 0.86, height: size * 0.86)
        .rotationEffect(.degrees(spin))
        .shadow(color: theme.accent.opacity(0.5), radius: 8)
    }

    /// The far half of the ring goes behind the planet, the near half in front.
    private func half(top: Bool) -> some View {
        Rectangle().frame(width: size * 1.2, height: size * 0.6).offset(y: top ? -size * 0.3 : size * 0.3)
    }

    private func moonView(angle: Double, front: Bool) -> some View {
        let isFront = sin(angle) >= 0
        let radius = size * 0.5
        let x = cos(angle) * radius, y = sin(angle) * radius * 0.3
        let tilt = Self.tilt * .pi / 180
        return Circle()
            .glossy([.white, theme.highlight])
            .frame(width: size * 0.09, height: size * 0.09)
            .shadow(color: theme.highlight.opacity(0.7), radius: 8)
            .offset(x: x * cos(tilt) - y * sin(tilt), y: x * sin(tilt) + y * cos(tilt))
            .opacity(isFront == front ? 1 : 0)
    }

    private struct Tipped: ViewModifier {
        func body(content: Content) -> some View {
            content.scaleEffect(x: 1, y: 0.3).rotationEffect(.degrees(PlanetArt.tilt))
        }
    }
}

// MARK: Performance: a speedometer

private struct GaugeArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @State private var sweep = false

    var body: some View {
        ZStack {
            Circle()
                .glossy([theme.top, theme.bottom])
                .frame(width: size * 0.66, height: size * 0.66)
                .shadow(color: theme.accent.opacity(0.45), radius: 24, y: 14)
            Circle()
                .trim(from: 0, to: 0.75)
                .stroke(AngularGradient(colors: [theme.highlight, theme.accent, .white], center: .center, startAngle: .degrees(0), endAngle: .degrees(270)),
                        style: StrokeStyle(lineWidth: size * 0.045, lineCap: .round))
                .rotationEffect(.degrees(135))
                .frame(width: size * 0.5, height: size * 0.5)
            ForEach(0 ..< 9, id: \.self) { tick in
                Capsule()
                    .fill(.white.opacity(0.6))
                    .frame(width: 2, height: size * 0.03)
                    .offset(y: -size * 0.19)
                    .rotationEffect(.degrees(-135 + Double(tick) * 33.75))
            }
            Capsule()
                .fill(LinearGradient(colors: [.white, theme.accent], startPoint: .top, endPoint: .bottom))
                .frame(width: size * 0.018, height: size * 0.2)
                .offset(y: -size * 0.09)
                .rotationEffect(.degrees(sweep ? 70 : -60))
                .shadow(color: theme.accent, radius: 6)
            Circle().glossy([.white, theme.accent]).frame(width: size * 0.08, height: size * 0.08)
            Shine(width: size * 0.36, height: size * 0.14).offset(y: -size * 0.24).opacity(0.5)
        }
        .animation(.easeInOut(duration: isActive ? 0.7 : 2.6).repeatForever(autoreverses: true), value: sweep)
        .onAppear {
            sweep = true
        }
    }
}

// MARK: Activity: a clock whose hands turn back, ringed by a return arrow

private struct HistoryArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            // Counter-clockwise: time going back, faster while items are being put back.
            let degreesPerSecond = isActive ? -180.0 : -14.0
            let turn = (context.date.timeIntervalSinceReferenceDate * degreesPerSecond).truncatingRemainder(dividingBy: 360)
            ZStack {
                Circle()
                    .trim(from: 0.06, to: 0.86)
                    .stroke(LinearGradient(colors: [theme.highlight, theme.accent], startPoint: .top, endPoint: .bottom),
                            style: StrokeStyle(lineWidth: size * 0.05, lineCap: .round))
                    .frame(width: size * 0.78, height: size * 0.78)
                    .overlay(alignment: .top) {
                        TablerIcon("arrowtriangle.left.fill")
                            .font(.app(size * 0.1))
                            .foregroundStyle(theme.highlight)
                            .offset(x: size * 0.1, y: -size * 0.045)
                    }
                    .rotationEffect(.degrees(turn * 0.25))
                    .shadow(color: theme.accent.opacity(0.5), radius: 12)
                Circle()
                    .glossy([theme.highlight, theme.accent, theme.top])
                    .frame(width: size * 0.56, height: size * 0.56)
                    .shadow(color: theme.accent.opacity(0.6), radius: 26, y: 14)
                ForEach(0 ..< 12, id: \.self) { hour in
                    Capsule()
                        .fill(.white.opacity(hour.isMultiple(of: 3) ? 0.9 : 0.45))
                        .frame(width: size * 0.012, height: size * (hour.isMultiple(of: 3) ? 0.04 : 0.025))
                        .offset(y: -size * 0.22)
                        .rotationEffect(.degrees(Double(hour) * 30))
                }
                hand(length: 0.13, width: 0.028).rotationEffect(.degrees(turn / 12))
                hand(length: 0.19, width: 0.018).rotationEffect(.degrees(turn))
                Circle().fill(.white).frame(width: size * 0.045, height: size * 0.045)
                Shine(width: size * 0.28, height: size * 0.13).offset(x: -size * 0.06, y: -size * 0.17)
            }
        }
    }

    private func hand(length: CGFloat, width: CGFloat) -> some View {
        Capsule()
            .fill(.white)
            .frame(width: size * width, height: size * length)
            .offset(y: -size * length / 2)
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
    }
}

// MARK: - Completion

/// A blue disc on frosted glass whose white check draws itself once.
struct CompletionBadge: View {
    let theme: ModuleTheme
    var size: CGFloat = 260
    @State private var drawn: Bool
    private let animates: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// `animates` false shows the badge as it ends, check drawn.
    init(theme: ModuleTheme, size: CGFloat = 260, animates: Bool = true) {
        self.theme = theme
        self.size = size
        self.animates = animates
        _drawn = State(initialValue: !animates)
    }

    var body: some View {
        let diameter = size * 0.6
        ZStack {
            FrostedDisc()
            Circle().fill(LinearGradient.brand)
                .padding(diameter * 0.16)
                .shadow(color: Color.brand.opacity(0.35), radius: 12, y: 6)
            CheckShape()
                .trim(from: 0, to: drawn ? 1 : 0)
                .stroke(.white, style: StrokeStyle(lineWidth: diameter * 0.05, lineCap: .round, lineJoin: .round))
                .frame(width: diameter * 0.26, height: diameter * 0.2)
        }
        .frame(width: diameter, height: diameter)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .onAppear {
            guard animates else { return }
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.45).delay(0.1)) { drawn = true }
        }
    }
}

private struct CheckShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY + rect.height * 0.55))
        path.addLine(to: CGPoint(x: rect.minX + rect.width * 0.38, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}
