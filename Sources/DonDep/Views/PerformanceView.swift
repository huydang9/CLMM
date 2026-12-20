import SwiftUI

struct PerformanceView: View {
    @Environment(SystemMonitor.self) private var monitor
    @Environment(PerformanceModel.self) private var model
    @State private var appToQuit: AppUsage?
    private let theme = ModuleTheme.performance

    var body: some View {
        let stats = monitor.snapshot
        VStack(alignment: .leading, spacing: 22) {
            ScreenTitleBar { EmptyView() }.padding(.bottom, -22)
            Text("Live view of what your Mac is doing right now.").font(.app(14)).foregroundStyle(.inkSecondary)
                .frame(height: 40, alignment: .leading)
                .padding(.bottom, -8)

            HStack(spacing: 18) {
                UsageRing(fraction: stats.cpuUsage, title: String(localized: "CPU"),
                          detail: String(localized: "\(ProcessInfo.processInfo.activeProcessorCount) cores"), theme: theme)
                UsageRing(fraction: stats.memoryUsedFraction, title: String(localized: "Memory"),
                          detail: String(localized: "\(ByteFormat.string(Int64(stats.memoryUsed))) used"), theme: theme)
                UsageRing(fraction: stats.diskUsedFraction, title: String(localized: "Disk"),
                          detail: stats.diskSpace.availableText, theme: theme,
                          help: stats.diskPurgeable > 0 ? DiskSpace.purgeableHelp : nil)
            }

            HStack(alignment: .top, spacing: 18) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("CPU load").font(.app(15, .semibold))
                        Spacer()
                        Text("last 2 minutes").font(.app(12)).foregroundStyle(.inkSecondary)
                    }
                    Sparkline(values: monitor.cpuHistory, capacity: SystemMonitor.historyLength, theme: theme)
                }
                .padding(18)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassPanel()

                VStack(alignment: .leading, spacing: 0) {
                    Text("Apps using the most memory").font(.app(15, .semibold)).padding(18)
                    Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            let largest = Double(model.apps.first?.memory ?? 1)
                            ForEach(model.apps) { app in
                                AppUsageRow(app: app, fraction: Double(app.memory) / largest, theme: theme) { appToQuit = app }
                            }
                        }
                        .padding(.vertical, 6)
                        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.apps.map(\.id))
                    }
                    .scrollIndicators(.never)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassPanel()
            }
        }
        // The same title bar and margins as the other modules, so the title sits where theirs do.
        .padding(.horizontal, 32)
        .padding(.bottom, 20)
        .task { await model.monitor() }
        .confirmationDialog("Quit \(appToQuit?.name ?? String(localized: "App"))?", isPresented: Binding {
            appToQuit != nil
        } set: { if !$0 { appToQuit = nil } }) {
            Button("Quit") { if let app = appToQuit { model.quit(app) } }
        } message: {
            Text("The app is asked to quit normally, so it can offer to save your work.")
        }
    }
}

private struct UsageRing: View {
    let fraction: Double
    let title: String
    let detail: String
    let theme: ModuleTheme
    /// Explains the detail, e.g. what purgeable space is.
    var help: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 18) {
            ZStack {
                Circle().stroke(Color.brand.opacity(0.12), lineWidth: 10)
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0.001), 1))
                    .stroke(AngularGradient(colors: [Color.brandLight, Color.brand], center: .center),
                            style: StrokeStyle(lineWidth: 10, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: Color.brand.opacity(0.25), radius: 4, y: 2)
                FigureText(value: (fraction * 100).rounded(), style: .count(suffix: "%")).font(.app(22, .bold))
            }
            .frame(width: 96, height: 96)
            // Readings arrive every few seconds; the ring follows them, it never sweeps up from zero.
            .animation(reduceMotion ? nil : .easeOut(duration: 0.6), value: fraction)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.app(17, .semibold))
                Text(detail).font(.app(12)).foregroundStyle(.inkSecondary).monospacedDigit()
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity)
        .glassPanel(cornerRadius: 22)
        .help(help ?? "")
        .accessibilityElement(children: .combine)
        .accessibilityHint(help ?? "")
    }
}

/// Area chart of recent readings, drawn from the left edge as samples arrive, with 0 / 50 / 100 % marks. Until two
/// readings are in, it shows only a note, with no grid through it.
private struct Sparkline: View {
    let values: [Double]
    let capacity: Int
    let theme: ModuleTheme

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // The axis: 100 % at the top, 50 % midway, 0 % at the bottom.
            VStack(alignment: .trailing) {
                Text(verbatim: 1.0.formatted(.percent))
                Spacer()
                Text(verbatim: 0.5.formatted(.percent))
                Spacer()
                Text(verbatim: 0.0.formatted(.percent))
            }
            .font(.app(10))
            .monospacedDigit()
            .foregroundStyle(.inkTertiary)
            .padding(.vertical, -6)
            .opacity(values.count < 2 ? 0 : 1)
            .accessibilityHidden(true)

            GeometryReader { proxy in
                let width = proxy.size.width
                let height = proxy.size.height
                let step = width / CGFloat(max(capacity - 1, 1))
                let points = values.enumerated().map { index, value in
                    CGPoint(x: CGFloat(index) * step, y: height - CGFloat(min(max(value, 0), 1)) * height)
                }
                ZStack {
                    if points.count < 2 {
                        Text("Collecting readings…").font(.app(12)).foregroundStyle(.inkSecondary)
                            .position(x: width / 2, y: height / 2)
                            .transition(.opacity)
                    } else {
                        ForEach(0 ..< 3, id: \.self) { line in
                            Rectangle().fill(Color.ink.opacity(line == 2 ? 0.12 : 0.06)).frame(height: 1)
                                .position(x: width / 2, y: height * CGFloat(line) / 2)
                        }
                        Path { path in
                            path.move(to: CGPoint(x: points[0].x, y: height))
                            points.forEach { path.addLine(to: $0) }
                            path.addLine(to: CGPoint(x: points[points.count - 1].x, y: height))
                        }
                        .fill(LinearGradient(colors: [Color.brand.opacity(0.45), Color.brand.opacity(0)], startPoint: .top, endPoint: .bottom))
                        Path { path in path.addLines(points) }
                            .stroke(LinearGradient(colors: [Color.brandLight, Color.brand], startPoint: .leading, endPoint: .trailing),
                                    style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                            .shadow(color: Color.brand.opacity(0.6), radius: 6)
                        if let last = points.last {
                            Circle().fill(.white).frame(width: 8, height: 8).shadow(color: Color.brand, radius: 6).position(last)
                        }
                    }
                }
                .animation(.easeOut(duration: 0.5), value: values)
            }
        }
        .frame(minHeight: 120)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("CPU load")
        .accessibilityValue(values.last.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? String(localized: "Collecting readings…"))
    }
}

private struct AppUsageRow: View {
    let app: AppUsage
    let fraction: Double
    let theme: ModuleTheme
    let quit: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            if let url = app.bundleURL { AppIcon(url: url, size: 28).accessibilityHidden(true) }
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(app.name).font(.app(13, .medium)).lineLimit(1).layoutPriority(1)
                    // The memory above counts the helpers too; saying how many explains why Chrome weighs what it does.
                    if app.processCount > 1 {
                        Text("\(app.processCount) processes").font(.app(11)).foregroundStyle(.inkSecondary)
                            .monospacedDigit().lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    // Quit takes the size's place under the pointer, so the bar always runs to the panel's inset.
                    ZStack(alignment: .trailing) {
                        Text(ByteFormat.string(Int64(app.memory))).font(.app(12)).monospacedDigit().foregroundStyle(Color.ink)
                            .opacity(isHovering ? 0 : 1)
                        Button(action: quit) {
                            Text("Quit").font(.app(11, .semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 2)
                                .foregroundStyle(.white)
                                .background(Capsule().fill(Color.navy))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(PressScaleStyle())
                        .opacity(isHovering ? 1 : 0)
                            .accessibilityHidden(!isHovering)
                            .help("Quit \(app.name)…")
                    }
                    .frame(height: 18)
                }
                GeometryReader { proxy in
                    Capsule().fill(Color.brand.opacity(0.12)).overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [Color.brandLight, Color.brand], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(4, proxy.size.width * fraction))
                    }
                }
                .frame(height: 4)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10).fill(.white.opacity(isHovering ? 0.55 : 0)).padding(.horizontal, 6))
        .contentShape(.rect)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .help(app.name)
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: Text("Quit"), quit)
    }
}
