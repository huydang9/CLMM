import SwiftUI

// MARK: Duplicates: two identical glossy documents with a twin badge

/// Two copies of the same page, one behind the other, with a badge joining them. They drift apart and back together
/// when idle; while a scan runs, a light sweeps over both pages as if comparing them line by line.
struct TwinDocumentsArt: View {
    let theme: ModuleTheme
    let size: CGFloat
    let isActive: Bool
    @State private var apart = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion || !isActive)) { context in
            // 0...1 and back, about once a second while scanning.
            let sweep = isActive ? (sin(context.date.timeIntervalSinceReferenceDate * 3.2) + 1) / 2 : 0.5
            ZStack {
                page(tint: theme.highlight, sweep: sweep)
                    .rotationEffect(.degrees(apart ? -13 : -8), anchor: .bottom)
                    .offset(x: -size * (apart ? 0.13 : 0.08), y: -size * 0.04)
                    .brightness(-0.06)
                page(tint: theme.accent, sweep: sweep)
                    .rotationEffect(.degrees(apart ? 9 : 5), anchor: .bottom)
                    .offset(x: size * (apart ? 0.11 : 0.07), y: size * 0.03)
                badge
                    .offset(x: size * 0.02, y: size * 0.24)
                    .scaleEffect(apart ? 1.07 : 0.97)
            }
        }
        .animation(.easeInOut(duration: isActive ? 0.9 : 2.8).repeatForever(autoreverses: true), value: apart)
        .onAppear {
            guard !reduceMotion else { return }
            apart = true
        }
    }

    private var pageSize: CGSize { CGSize(width: size * 0.4, height: size * 0.52) }

    /// A white page with a folded corner, a picture and a few lines, the same on both copies.
    private func page(tint: Color, sweep: Double) -> some View {
        let shape = FoldedPage(fold: size * 0.09)
        return ZStack(alignment: .topLeading) {
            shape.fill(LinearGradient(colors: [.white, Color(hex: 0xE9E6FB)], startPoint: .top, endPoint: .bottom)
                .shadow(.inner(color: .white, radius: 4, x: 0, y: 3))
                .shadow(.inner(color: theme.bottom.opacity(0.18), radius: 8, x: 0, y: -6)))
            VStack(alignment: .leading, spacing: size * 0.026) {
                RoundedRectangle(cornerRadius: size * 0.018, style: .continuous)
                    .glossy([tint, theme.top], rim: 0.5)
                    .frame(width: size * 0.25, height: size * 0.15)
                    .overlay {
                        TablerIcon("mountain.2.fill")
                            .font(.app(size * 0.06, .semibold))
                            .foregroundStyle(.white.opacity(0.92))
                            .offset(y: size * 0.012)
                    }
                ForEach(0 ..< 4, id: \.self) { line in
                    Capsule()
                        .fill(theme.top.opacity(line == 0 ? 0.32 : 0.18))
                        .frame(width: size * (line == 3 ? 0.15 : line == 0 ? 0.22 : 0.28), height: size * 0.02)
                }
            }
            .padding(.top, size * 0.06)
            .padding(.leading, size * 0.055)
            // The folded corner.
            FoldTriangle()
                .fill(LinearGradient(colors: [Color(hex: 0xD4CFF6), .white], startPoint: .bottomLeading, endPoint: .topTrailing))
                .frame(width: size * 0.09, height: size * 0.09)
                .shadow(color: theme.bottom.opacity(0.25), radius: 3, x: -1, y: 2)
                .frame(maxWidth: .infinity, alignment: .trailing)
            if isActive {
                Rectangle()
                    .fill(LinearGradient(colors: [tint.opacity(0), tint.opacity(0.55), tint.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .frame(height: size * 0.08)
                    .offset(y: (pageSize.height - size * 0.08) * sweep)
                    .blendMode(.multiply)
            }
        }
        .frame(width: pageSize.width, height: pageSize.height)
        .clipShape(shape)
        .overlay(shape.stroke(.white.opacity(0.9), lineWidth: 1.2))
        .shadow(color: .black.opacity(0.3), radius: 16, y: 10)
    }

    /// An equals sign on a glossy disc: "these are the same".
    private var badge: some View {
        Circle()
            .glossy([theme.accent, theme.highlight])
            .frame(width: size * 0.21, height: size * 0.21)
            .overlay {
                TablerIcon("equal")
                    .font(.app(size * 0.09, .heavy))
                    .foregroundStyle(.white)
                    .shadow(color: theme.bottom.opacity(0.35), radius: 2, y: 1)
            }
            .overlay(alignment: .top) {
                Ellipse()
                    .fill(LinearGradient(colors: [.white.opacity(0.8), .white.opacity(0)], startPoint: .top, endPoint: .bottom))
                    .frame(width: size * 0.11, height: size * 0.05)
                    .offset(y: size * 0.018)
                    .blur(radius: 1)
            }
            .shadow(color: theme.accent.opacity(0.7), radius: isActive ? 16 : 10)
    }
}

/// A page outline whose top-right corner is folded over.
private struct FoldedPage: Shape {
    let fold: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) * 0.08
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radius, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - fold, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + fold))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - radius, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + radius, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - radius), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(to: CGPoint(x: rect.minX + radius, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

/// The underside of the folded corner.
private struct FoldTriangle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}
