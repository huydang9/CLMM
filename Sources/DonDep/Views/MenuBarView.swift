import SwiftUI

struct MenuBarView: View {
    @Environment(SystemMonitor.self) private var monitor
    @Environment(JunkModel.self) private var junk
    @Environment(EmptyTrashModel.self) private var emptyTrash
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let stats = monitor.snapshot
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(nsImage: NSApplication.shared.applicationIconImage).resizable().frame(width: 30, height: 30)
                    .accessibilityHidden(true)
                Text(verbatim: DonDepApp.displayName).font(.app(15, .semibold))
                Spacer()
            }

            MeterRow(title: String(localized: "CPU"), symbol: "cpu", fraction: stats.cpuUsage,
                     detail: "\(Int((stats.cpuUsage * 100).rounded()))%", theme: .performance)
            MeterRow(title: String(localized: "Memory"), symbol: "memorychip", fraction: stats.memoryUsedFraction,
                     detail: ByteFormat.string(Int64(stats.memoryUsed)), theme: .smartScan)
            MeterRow(title: String(localized: "Disk"), symbol: "internaldrive", fraction: stats.diskUsedFraction,
                     detail: String(localized: "\(ByteFormat.string(stats.diskAvailable)) free"), theme: .spaceMap)

            UpdateAvailableRow()

            SpaceAlertRows()

            QuickCleanCard()

            LanguagePicker(isCompact: true)

            HStack {
                Button("Open CLMM") {
                    NSApp.setActivationPolicy(.regular)
                    openWindow(id: "main")
                    NSApp.activate()
                }
                .buttonStyle(PillButtonStyle(tint: ModuleTheme.smartScan.accent))
                Spacer()
                Button("Quit") { MenuBarMode.quit() }.buttonStyle(PillButtonStyle())
                    .help(String(localized: "Quit CLMM completely, menu bar icon and alerts too"))
            }
        }
        .padding(16)
        // Wide enough for the language picker's three choices on one line.
        .frame(width: 324)
        .background(AuroraBackground(theme: .smartScan, drifts: false))
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
        .onAppear { ModuleRouter.shared.openMainWindow = { openWindow(id: "main") } }
        // Live readings only while this window is open.
        .task { await monitor.watch() }
        // A confirmation left open isn't waiting for next time; emptying already under way carries on.
        .onDisappear { emptyTrash.cancel() }
    }
}

/// A new version found by the daily check (`AppUpdater`); the row opens Sparkle's window to install it.
private struct UpdateAvailableRow: View {
    @Environment(AppUpdater.self) private var updater

    var body: some View {
        if let version = updater.availableVersion {
            Button { updater.checkForUpdates() } label: {
                HStack(spacing: 10) {
                    TablerIcon("arrow.down.circle.fill").font(.app(13)).foregroundStyle(ModuleTheme.smartScan.accent)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(String(localized: "CLMM \(version) is available")).font(.app(12, .medium))
                        Text("Click to see what’s new and install it").font(.app(11)).foregroundStyle(.inkSecondary)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 4)
                    TablerIcon("chevron.right").font(.app(10, .semibold)).foregroundStyle(.inkGlyph)
                        .accessibilityHidden(true)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel()
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleStyle())
            .transition(.opacity)
        }
    }
}

/// Scan and clean junk from the menu bar, sharing Cleanup's results: the same scan, the same pre-selected items, and
/// the same Trash-first removal. Cleaning always asks first, and Review opens Cleanup to change the selection.
private struct QuickCleanCard: View {
    @Environment(JunkModel.self) private var junk
    @State private var isConfirming = false
    private let theme = ModuleTheme.cleanup

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                GlossyIcon(symbol: "bubbles.and.sparkles.fill", theme: theme, size: 24)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.app(13, .semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    if let subtitle {
                        Text(subtitle).font(.app(11)).foregroundStyle(.inkSecondary).monospacedDigit()
                            .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            if junk.isScanning || junk.isCleaning {
                ProgressView(value: min(max(junk.progress, 0), 1)).tint(theme.accent)
            } else {
                actions.disabled(junk.busyReport != nil)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white.opacity(0.62)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.08), radius: 10, y: 4)
        .animation(.easeOut(duration: 0.2), value: junk.isScanning)
        .animation(.easeOut(duration: 0.2), value: junk.isCleaning)
        .animation(.easeOut(duration: 0.2), value: isConfirming)
        .onChange(of: junk.isScanning) { isConfirming = false }
    }

    private var title: String {
        if junk.isScanning { return String(localized: "Looking for junk…") }
        if junk.isCleaning { return String(localized: "Cleaning…") }
        if junk.lastCleanedSize != nil { return junk.lastMessage ?? String(localized: "Done") }
        if isConfirming { return confirmation }
        if junk.hasScanned { return String(localized: "\(ByteFormat.string(junk.totalSize)) of junk found") }
        return String(localized: "Clean up junk")
    }

    private var subtitle: String? {
        if junk.isScanning || junk.isCleaning { return junk.currentItem }
        if junk.lastCleanedSize != nil { return nil }
        if isConfirming { return String(localized: "Each item is checked again before it goes.") }
        if junk.isReviewExpired { return CleanupPlan.expiredMessage }
        if !junk.lastFailures.isEmpty { return junk.lastMessage }
        if junk.hasScanned {
            return junk.selectedSize > 0 ? String(localized: "\(ByteFormat.string(junk.selectedSize)) selected, safe to remove")
                : String(localized: "Nothing is selected. Review it in Cleanup.")
        }
        return String(localized: "Caches, logs and other leftovers. You see everything before it goes.")
    }

    /// "Move 214 items (6.48 GB) to the Trash?", plus the Trash items deleted for good when any are selected; only the
    /// latter when nothing else is.
    private var confirmation: String {
        let items = junk.selectedItems
        let deleted = items.filter(\.kind.deletesPermanently).reduce(0) { $0 + $1.item.itemCount }
        let trashed = items.filter { !$0.kind.deletesPermanently }
        let deletedText = String(localized: "\(deleted) items already in the Trash will be deleted permanently.")
        if trashed.isEmpty { return deletedText }
        let size = trashed.reduce(0) { $0 + $1.item.size }
        let count = trashed.reduce(0) { $0 + $1.item.itemCount }
        var text = String(localized: "Move \(String(localized: "\(count) items")) (\(ByteFormat.string(size))) to the Trash?")
        if deleted > 0 { text += " " + deletedText }
        return text
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            if junk.lastCleanedSize != nil {
                Button("Done") { junk.finishReview() }.buttonStyle(PillButtonStyle())
            } else if isConfirming {
                Button("Clean") {
                    isConfirming = false
                    Task { await junk.clean() }
                }
                .buttonStyle(PillButtonStyle(tint: theme.accent))
                Button("Cancel") { isConfirming = false }.buttonStyle(PillButtonStyle())
            } else if junk.hasScanned && !junk.isReviewExpired && junk.selectedSize > 0 {
                Button(String(localized: "Clean \(ByteFormat.string(junk.selectedSize))")) {
                    if junk.reviewIsCurrent() { isConfirming = true }
                }
                .buttonStyle(PillButtonStyle(tint: theme.accent))
                Button("Review") { ModuleRouter.shared.open(.cleanup) }.buttonStyle(PillButtonStyle())
            } else {
                Button(junk.hasScanned ? String(localized: "Scan Again") : String(localized: "Scan")) {
                    Task { await junk.scan() }
                }
                .buttonStyle(PillButtonStyle(tint: theme.accent))
                if junk.hasScanned {
                    Button("Review") { ModuleRouter.shared.open(.cleanup) }.buttonStyle(PillButtonStyle())
                }
            }
            Spacer(minLength: 0)
        }
    }
}

/// A quiet row for each alert that is over its threshold right now, notified or not, leading to the module that helps.
/// Nothing shows while the Trash can't be read. The restart reminder only informs: nothing in CLMM restarts the Mac.
private struct SpaceAlertRows: View {
    @Environment(SpaceAlertsModel.self) private var alerts
    @Environment(EmptyTrashModel.self) private var emptyTrash

    var body: some View {
        let active = SpaceAlert.allCases.filter { alerts.activeReading($0) != nil }
        // The Trash row stays while it shows the outcome of emptying it, though the Trash is now under its threshold.
        let showsTrash = active.contains(.trash) || emptyTrash.phase != .idle
        // No rows, no view: an empty stack would still add spacing to the menu.
        if !active.isEmpty || showsTrash {
            VStack(alignment: .leading, spacing: 6) {
                if showsTrash { TrashAlertRow(size: alerts.activeReading(.trash)) }
                ForEach(active.filter { $0 != .trash }, id: \.self) { alert in
                    if let reading = alerts.activeReading(alert) { row(alert, reading: reading) }
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder private func row(_ alert: SpaceAlert, reading: Int64) -> some View {
        let days = SpaceAlertRules.days(reading)
        switch alert {
        case .trash: EmptyView()
        case .lowDisk:
            AlertRow(title: String(localized: "Only \(ByteFormat.string(reading)) free"), subtitle: String(localized: "Find space with Smart Scan"),
                     symbol: "externaldrive.badge.exclamationmark", module: alert.module)
        case .memoryPressure:
            AlertRow(title: alerts.memoryPressure == .critical ? String(localized: "Memory pressure is critical")
                         : String(localized: "Memory pressure is high"),
                     subtitle: String(localized: "See which apps use the most in Performance"), symbol: "memorychip", module: alert.module)
        case .restart:
            AlertRow(title: String(localized: "On for \(days) days without a restart"),
                     subtitle: String(localized: "A restart frees memory and finishes updates"), symbol: "arrow.clockwise.circle")
        case .scanReminder:
            AlertRow(title: String(localized: "Not scanned for \(days) days"), subtitle: String(localized: "Look for junk with Smart Scan"),
                     symbol: "sparkles", module: alert.module)
        }
    }
}

/// One alert row: a warning glyph, what is going on and what helps. With a module, the row opens it.
private struct AlertRow<Accessory: View>: View {
    let title: String
    let subtitle: String
    let symbol: String
    var module: Module? = nil
    @ViewBuilder var accessory: Accessory

    static var warning: Color { Color(hex: 0xFFD66B) }

    var body: some View {
        if let module {
            Button { ModuleRouter.shared.open(module) } label: { content(opens: true) }
                .buttonStyle(PressScaleStyle())
        } else {
            content(opens: false)
        }
    }

    private func content(opens: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                TablerIcon(symbol).font(.app(13)).foregroundStyle(Self.warning).frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.app(12, .medium))
                        .fixedSize(horizontal: false, vertical: true)
                    Text(subtitle).font(.app(11)).foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: 4)
                if opens {
                    TablerIcon("chevron.right").font(.app(10, .semibold)).foregroundStyle(.inkGlyph)
                        .accessibilityHidden(true)
                }
            }
            accessory
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Self.warning.opacity(0.1)))
        .contentShape(.rect)
    }
}

extension AlertRow where Accessory == EmptyView {
    init(title: String, subtitle: String, symbol: String, module: Module? = nil) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, module: module) { EmptyView() }
    }
}

/// The Trash alert, with Empty Trash: it lists the Trash, asks right here with the count and size, and deletes for good
/// exactly what it listed, as Cleanup's Trash category does. The reading is taken again afterwards.
private struct TrashAlertRow: View {
    /// The Trash's size while it is over its threshold.
    let size: Int64?
    @Environment(SpaceAlertsModel.self) private var alerts
    @Environment(EmptyTrashModel.self) private var emptyTrash

    var body: some View {
        // Not a button itself, unlike the other rows: buttons inside a button don't get their own clicks.
        AlertRow(title: title, subtitle: subtitle, symbol: "trash.fill") {
            actions
        }
        .animation(.easeOut(duration: 0.2), value: emptyTrash.phase)
    }

    private var title: String {
        switch emptyTrash.phase {
        case .idle, .reviewing: return String(localized: "The Trash is using \(ByteFormat.string(size ?? 0))")
        case .confirming:
            let summary = emptyTrash.summary ?? (0, 0)
            return String(localized: "Delete \(String(localized: "\(summary.count) items")) (\(ByteFormat.string(summary.size))) for good?")
        case .emptying: return String(localized: "Emptying the Trash…")
        case .done: return emptyTrash.message ?? String(localized: "Done")
        }
    }

    private var subtitle: String {
        switch emptyTrash.phase {
        case .idle: String(localized: "Review it in Cleanup")
        case .reviewing: String(localized: "Looking in the Trash…")
        case .confirming: String(localized: "They can't be put back. Each item is checked again first; anything put in the Trash since stays.")
        case .emptying: String(localized: "Each item is checked again before it goes.")
        case .done: emptyTrash.deletedCount > 0 ? String(localized: "Activity lists what was deleted.") : String(localized: "Review it in Cleanup")
        }
    }

    @ViewBuilder private var actions: some View {
        HStack(spacing: 8) {
            switch emptyTrash.phase {
            case .idle:
                Button(String(localized: "Empty Trash (\(ByteFormat.string(size ?? 0)))")) { Task { await emptyTrash.prepare() } }
                    .buttonStyle(PillButtonStyle(tint: Color.warning))
                Button("Review") { ModuleRouter.shared.open(.cleanup) }.buttonStyle(PillButtonStyle())
            case .reviewing, .emptying:
                ProgressView().controlSize(.small)
            case .confirming:
                Button("Empty Trash") {
                    Task {
                        await emptyTrash.empty()
                        await alerts.refreshTrash()
                    }
                }
                .buttonStyle(PillButtonStyle(tint: Color.warning))
                Button("Cancel") { emptyTrash.cancel() }.buttonStyle(PillButtonStyle())
            case .done:
                Button("Done") { emptyTrash.cancel() }.buttonStyle(PillButtonStyle())
                if emptyTrash.deletedCount > 0 {
                    Button(Module.activity.title) {
                        emptyTrash.cancel()
                        ModuleRouter.shared.open(.activity)
                    }
                    .buttonStyle(PillButtonStyle())
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.leading, 28)
    }
}

private struct MeterRow: View {
    let title: String
    let symbol: String
    let fraction: Double
    let detail: String
    let theme: ModuleTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(title, tabler: symbol).font(.app(12, .medium))
                Spacer()
                Text(detail).font(.app(12)).monospacedDigit().foregroundStyle(.inkSecondary)
            }
            GeometryReader { proxy in
                Capsule().fill(Color.brand.opacity(0.12)).overlay(alignment: .leading) {
                    Capsule()
                        .fill(LinearGradient(colors: [theme.highlight, theme.accent], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(4, proxy.size.width * min(max(fraction, 0), 1)))
                        .animation(.easeOut(duration: 0.6), value: fraction)
                }
            }
            .frame(height: 6)
        }
    }
}
