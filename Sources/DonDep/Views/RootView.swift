import SwiftUI

enum Module: String, CaseIterable, Identifiable {
    case smartScan, cleanup, applications, largeFiles, duplicates, spaceMap, performance, activity

    var id: Self { self }

    var title: String {
        switch self {
        case .smartScan: String(localized: "Smart Scan")
        case .cleanup: String(localized: "Cleanup")
        case .applications: String(localized: "Applications")
        case .largeFiles: String(localized: "Large & Old Files")
        case .duplicates: String(localized: "Duplicates")
        case .spaceMap: String(localized: "Space Map")
        case .performance: String(localized: "Performance")
        case .activity: String(localized: "Activity")
        }
    }

    var symbol: String {
        switch self {
        case .smartScan: Sparkle2.name
        case .cleanup: "bubbles.and.sparkles.fill"
        case .applications: "square.stack.3d.up.fill"
        case .largeFiles: "doc.on.doc.fill"
        case .duplicates: "square.filled.on.square"
        case .spaceMap: "chart.pie.fill"
        case .performance: "gauge.with.dots.needle.67percent"
        case .activity: "clock.arrow.circlepath"
        }
    }

    var theme: ModuleTheme {
        switch self {
        case .smartScan: .smartScan
        case .cleanup: .cleanup
        case .applications: .applications
        case .largeFiles: .largeFiles
        case .duplicates: .duplicates
        case .spaceMap: .spaceMap
        case .performance: .performance
        case .activity: .activity
        }
    }
}

struct RootView: View {
    @State private var module: Module
    @Environment(\.openWindow) private var openWindow
    @Environment(JunkModel.self) private var junk
    @Environment(SmartScanModel.self) private var smartScan
    @Environment(LargeFilesModel.self) private var largeFiles
    @Environment(DuplicatesModel.self) private var duplicates
    @Environment(UninstallerModel.self) private var uninstaller
    @Environment(SpaceModel.self) private var space
    private let router = ModuleRouter.shared

    init(initialModule: Module = .smartScan) {
        _module = State(initialValue: initialModule)
    }

    var body: some View {
        ZStack {
            // One background whose accent wash shifts to the next module's.
            AuroraBackground(theme: module.theme, isFlowing: isWorking)

            HStack(spacing: 0) {
                // A floating pane of frosted glass.
                Sidebar(selection: $module)
                    .frame(width: 236)
                    .glassPanel(cornerRadius: 28)
                    .padding(.leading, 12)
                    .padding(.vertical, 12)

                ZStack {
                    switch module {
                    case .smartScan: SmartScanView { go($0) }
                    case .cleanup: CleanupView()
                    case .applications: ApplicationsView()
                    case .largeFiles: LargeFilesView()
                    case .duplicates: DuplicatesView()
                    case .spaceMap: SpaceMapView()
                    case .performance: PerformanceView()
                    case .activity: ActivityView { go($0) }
                    }
                }
                .id(module)
                .transition(.screen)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .environment(\.screenTitle, module.title)
            }
        }
        .environment(\.moduleTheme, module.theme)
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
        // A clicked alert opens its module, also when it reopened this window.
        .onChange(of: router.pending, initial: true) {
            if let next = router.take() { go(next) }
        }
        .onAppear { router.openMainWindow = { openWindow(id: "main") } }
        #if DEBUG
        .overlay(alignment: .bottomTrailing) {
            // `--no-preview-badge` leaves it out of screenshots for the README.
            if PreviewLaunch.current != nil, !CommandLine.arguments.contains("--no-preview-badge") {
                Text("Preview data")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.black.opacity(0.35), in: .capsule)
                    .padding(12)
            }
        }
        #endif
    }

    /// The module on screen is scanning or removing; the background's colours flow while it works.
    private var isWorking: Bool {
        switch module {
        case .smartScan: smartScan.isScanning || junk.isScanning || junk.isCleaning
        case .cleanup: junk.isScanning || junk.isCleaning
        case .applications: uninstaller.isLoading || uninstaller.isUninstalling || uninstaller.removedApps.isScanning
        case .largeFiles:
            largeFiles.isScanning || largeFiles.downloads.isScanning || largeFiles.installers.isScanning
                || largeFiles.backups.isScanning || largeFiles.models.isScanning || largeFiles.cloud.isScanning
        case .duplicates: duplicates.isScanning || duplicates.isRemoving
        case .spaceMap: space.isScanning || space.isRemoving
        case .performance, .activity: false
        }
    }

    private func go(_ next: Module) {
        withAnimation(.moduleSwitch) { module = next }
    }
}

private struct Sidebar: View {
    @Binding var selection: Module
    @Namespace private var highlight
    @State private var hovered: Module?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Spacer().frame(height: 40) // room for the window buttons
            ForEach(Array(Module.allCases.enumerated()), id: \.element) { index, module in
                if module == .cleanup || module == .spaceMap {
                    Text(module == .cleanup ? String(localized: "Manage") : String(localized: "System"))
                        .font(.app(10.5, .semibold)).textCase(.uppercase).tracking(0.6)
                        .foregroundStyle(.inkTertiary).padding(.leading, 10).padding(.top, 14).padding(.bottom, 4)
                }
                let isSelected = selection == module
                // Smart Scan is where to start: it stands out in the brand blue even when another module is open.
                let isFeatured = module == .smartScan
                let onColor = isSelected || isFeatured
                Button {
                    withAnimation(.moduleSwitch) { selection = module }
                } label: {
                    HStack(spacing: 10) {
                        // Lighter than the content: regular weight; the picked module stays white on navy.
                        TablerIcon(module.symbol).font(.app(18)).tablerFilled()
                            .foregroundStyle(onColor ? AnyShapeStyle(.white) : AnyShapeStyle(Color.navy))
                            .frame(width: 20, height: 20)
                        Text(module.title)
                            .font(.app(14, onColor ? .medium : .regular))
                            .foregroundStyle(onColor ? AnyShapeStyle(.white) : AnyShapeStyle(Color.ink))
                            .lineLimit(1)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background {
                        if isSelected {
                            Capsule().fill(Color.navy)
                                .shadow(color: Color.navy.opacity(0.3), radius: 8, y: 4)
                                .matchedGeometryEffect(id: "selection", in: highlight)
                        } else if isFeatured {
                            Capsule().fill(LinearGradient.brand)
                                .overlay(Capsule().fill(.white.opacity(hovered == module ? 0.12 : 0)))
                                .overlay(Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1))
                                .shadow(color: Color.brand.opacity(0.35), radius: 8, y: 4)
                        } else if hovered == module {
                            Capsule().fill(.white.opacity(0.7))
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { hovered = hovering ? module : nil } }
                .help(Text(verbatim: "\(module.title) (⌘\(index + 1))"))
                .accessibilityLabel(module.title)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            Spacer()
            Button {
                withAnimation(.moduleSwitch) { selection = .spaceMap }
            } label: {
                SidebarStorage()
            }.buttonStyle(.plain).help(Module.spaceMap.title)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 12)
    }
}

private struct SidebarStorage: View {
    @Environment(SystemMonitor.self) private var monitor

    var body: some View {
        let stats = monitor.snapshot
        if stats.diskTotal > 0 {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Label("Storage", tabler: "internaldrive").font(.app(11.5, .medium))
                    Spacer()
                    Text(ByteFormat.string(stats.diskTotal)).foregroundStyle(.inkTertiary)
                }
                GeometryReader { proxy in
                    Capsule().fill(Color.brand.opacity(0.14))
                        .overlay(alignment: .leading) {
                            Capsule().fill(LinearGradient.brand)
                                .frame(width: proxy.size.width * min(1, max(0, stats.diskUsedFraction)))
                        }
                }
                .frame(height: 6)
                Text(String(localized: "\(ByteFormat.string(stats.diskAvailable)) available"))
                    .foregroundStyle(.inkSecondary).monospacedDigit()
            }
            .font(.app(11)).padding(14)
            .background(.white.opacity(0.55), in: .rect(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(.white, lineWidth: 1))
        }
    }
}
