import AppKit
import SwiftUI

/// The Settings window (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            IgnoreListPane()
                .tabItem { Label("Ignore List", systemImage: "eye.slash") }
            AlertsPane()
                .tabItem { Label("Alerts", systemImage: "bell.badge") }
            LanguagePane()
                .tabItem { Label("Language", systemImage: "globe") }
            FullDiskAccessPane()
                .tabItem { Label("Access", systemImage: "lock.shield") }
            UpdatesPane()
                .tabItem { Label("Updates", systemImage: "arrow.down.circle") }
        }
        .frame(width: 600, height: 460)
    }
}

/// The menu bar's language picker, in Settings too.
struct LanguagePane: View {
    private let theme = ModuleTheme.smartScan

    var body: some View {
        ZStack {
            AuroraBackground(theme: theme)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    GlossyIcon(symbol: "globe", theme: theme, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Language").font(.app(18, .semibold))
                        Text("CLMM starts in Vietnamese. Choose English, or System to follow your Mac’s language.")
                            .font(.app(12))
                            .foregroundStyle(.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Lets a long subtitle wrap instead of widening the pane past the window.
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                LanguagePicker(tint: theme.accent, showsLabel: false)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .glassPanel()

                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.moduleTheme, theme)
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
    }
}

/// The version running, whether CLMM looks for a new one by itself, and Check Now (`AppUpdater`).
struct UpdatesPane: View {
    @Environment(AppUpdater.self) private var updater
    private let theme = ModuleTheme.smartScan

    var body: some View {
        @Bindable var updater = updater
        ZStack {
            AuroraBackground(theme: theme)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    GlossyIcon(symbol: "arrow.down.circle.fill", theme: theme, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Updates").font(.app(18, .semibold))
                        Text("CLMM \(AppUpdater.currentVersion). New versions come from CLMM’s GitHub releases and are checked against CLMM’s signature before they are installed.")
                            .font(.app(12))
                            .foregroundStyle(.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Last checked").font(.app(11)).foregroundStyle(.inkSecondary)
                        Text(lastCheckText).font(.app(14, .semibold))
                    }
                    Spacer()
                    Button("Check Now") { updater.checkForUpdates() }
                        .buttonStyle(PillButtonStyle(tint: theme.accent))
                        .disabled(!updater.canCheckForUpdates)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel()

                VStack(alignment: .leading, spacing: 14) {
                    UpdateToggleRow(title: String(localized: "Check for updates every day"), isOn: $updater.automaticallyChecks,
                                    tint: theme.accent)
                    UpdateToggleRow(title: String(localized: "Download updates by themselves"), isOn: $updater.automaticallyDownloads,
                                    tint: theme.accent)
                        .disabled(!updater.automaticallyChecks)
                    Text("A downloaded update is installed when CLMM quits completely. CLMM always asks before it installs one you didn’t download.")
                        .font(.app(12))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel()
                .disabled(!updater.isAvailable)

                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.moduleTheme, theme)
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
    }

    private var lastCheckText: String {
        guard updater.isAvailable else { return String(localized: "Updates are off in this build") }
        guard let lastCheck = updater.lastCheck else { return String(localized: "Not checked yet.") }
        return ListDate.string(lastCheck)
    }
}

private struct UpdateToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.app(14, .semibold))
            Spacer(minLength: 8)
            Toggle(title, isOn: $isOn)
                .toggleStyle(.switch)
                .tint(tint)
                .labelsHidden()
                .accessibilityLabel(title)
        }
    }
}

/// The alerts: each can be turned off, with its threshold, and what CLMM reads right now.
struct AlertsPane: View {
    @Environment(SpaceAlertsModel.self) private var alerts
    private let notifications = SystemNotifications.shared
    private let theme = ModuleTheme.spaceMap
    private let warning = Color(hex: 0xFFD66B)

    var body: some View {
        @Bindable var alerts = alerts
        ZStack {
            AuroraBackground(theme: theme)
            ScrollView {
                content(settings: $alerts.settings)
                    .padding(20)
            }
            .scrollIndicators(.automatic)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.moduleTheme, theme)
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
        .onAppear { notifications.refresh() }
    }

    private func content(settings: Binding<SpaceAlertSettings>) -> some View {
        let days = SpaceAlertThresholds.dayOptions
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                GlossyIcon(symbol: "bell.badge.fill", theme: theme, size: 40)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Alerts").font(.app(18, .semibold))
                    Text("While CLMM runs in the menu bar, it checks now and then and tells you at most once a day. An alert only opens CLMM; nothing is removed.")
                        .font(.app(12))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                // Lets a long subtitle wrap instead of widening the pane past the window.
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            MenuBarStayRow(tint: theme.accent)

            AlertSettingRow(title: String(localized: "When the Trash is larger than"), symbol: "trash.fill",
                            isOn: settings.isTrashEnabled, threshold: settings.trashThreshold,
                            options: SpaceAlertThresholds.trashOptions, status: trashStatus, tint: theme.accent)

            AlertSettingRow(title: String(localized: "When free space is below"), symbol: "internaldrive.fill",
                            isOn: settings.isDiskEnabled, threshold: settings.diskThreshold,
                            options: SpaceAlertThresholds.diskOptions, status: diskStatus, tint: theme.accent)

            AlertSettingRow(title: String(localized: "When memory pressure stays high"), symbol: "memorychip.fill",
                            isOn: settings.isMemoryEnabled, status: memoryStatus, tint: theme.accent)

            AlertSettingRow(title: String(localized: "When your Mac hasn't restarted for"), symbol: "arrow.clockwise.circle.fill",
                            isOn: settings.isRestartEnabled, threshold: settings.restartDays, options: days,
                            label: Self.days, status: restartStatus, tint: theme.accent)

            AlertSettingRow(title: String(localized: "When nothing was scanned for"), symbol: "sparkles",
                            isOn: settings.isScanReminderEnabled, threshold: settings.scanReminderDays, options: days,
                            label: Self.days, status: scanStatus, tint: theme.accent)

            if notifications.isDenied && SpaceAlert.allCases.contains(where: alerts.settings.isEnabled) {
                HStack(spacing: 12) {
                    TablerIcon("bell.slash.fill").foregroundStyle(warning).accessibilityHidden(true)
                    Text("Notifications for CLMM are off in System Settings, so alerts show only in the menu bar.")
                        .font(.app(12))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Open Settings") { notifications.openSystemSettings() }.buttonStyle(PillButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .glassPanel()
                .transition(.opacity)
            }
        }
    }

    static func days(_ count: Int64) -> String { String(localized: "\(Int(count)) days") }

    private var trashStatus: (text: String, isWarning: Bool) {
        switch alerts.trash {
        case nil: (String(localized: "Not checked yet."), false)
        case .noAccess?: (String(localized: "Reading the Trash needs Full Disk Access (see Access)."), true)
        case .size(let bytes)?: (String(localized: "The Trash is using \(ByteFormat.string(bytes))."),
                                 alerts.activeReading(.trash) != nil)
        }
    }

    private var diskStatus: (text: String, isWarning: Bool) {
        guard let available = alerts.diskAvailable else { return (String(localized: "Not checked yet."), false) }
        return (String(localized: "\(ByteFormat.string(available)) free on the startup disk, counting space macOS can clear."),
                alerts.activeReading(.lowDisk) != nil)
    }

    private var memoryStatus: (text: String, isWarning: Bool) {
        let rule = String(localized: "CLMM tells you when it stays high for 5 minutes.")
        switch alerts.memoryPressure {
        // Every check reads the uptime too, so with it the level was asked for and not given.
        case nil: return (alerts.uptime == nil ? String(localized: "Not checked yet.")
                          : String(localized: "macOS doesn't report memory pressure on this Mac."), false)
        case .normal?: return (String(localized: "Memory pressure is normal.") + " " + rule, false)
        case .warning?: return (String(localized: "Memory pressure is high.") + " " + rule, alerts.activeReading(.memoryPressure) != nil)
        case .critical?: return (String(localized: "Memory pressure is critical.") + " " + rule, alerts.activeReading(.memoryPressure) != nil)
        }
    }

    private var restartStatus: (text: String, isWarning: Bool) {
        guard let uptime = alerts.uptime else { return (String(localized: "Not checked yet."), false) }
        let started = Date.now.addingTimeInterval(-Double(uptime))
        return (String(localized: "Your Mac last started \(ListDate.string(started))."), alerts.activeReading(.restart) != nil)
    }

    private var scanStatus: (text: String, isWarning: Bool) {
        guard let lastScan = alerts.lastScan else {
            return (String(localized: "No scan yet. Smart Scan, Cleanup and the menu bar all count."), alerts.activeReading(.scanReminder) != nil)
        }
        return (String(localized: "Last scan \(ListDate.string(lastScan))."), alerts.activeReading(.scanReminder) != nil)
    }
}

/// Whether ⌘Q leaves CLMM in the menu bar (`MenuBarMode`), which is also what keeps the alerts running.
private struct MenuBarStayRow: View {
    let tint: Color
    @AppStorage(MenuBarMode.staysInMenuBarKey) private var staysInMenuBar = true

    var body: some View {
        let title = String(localized: "Stay in the menu bar when you quit")
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                TablerIcon("menubar.rectangle").font(.app(16)).foregroundStyle(tint).frame(width: 22)
                    .accessibilityHidden(true)
                Text(title).font(.app(14, .semibold))
                Spacer(minLength: 8)
                Toggle(title, isOn: $staysInMenuBar)
                    .toggleStyle(.switch)
                    .tint(tint)
                    .labelsHidden()
                    .accessibilityLabel(title)
            }
            Text(staysInMenuBar
                 ? String(localized: "⌘Q closes the window and the Dock icon; the menu bar icon, its panel and the alerts stay. Quit in the menu bar panel to quit completely.")
                 : String(localized: "⌘Q quits CLMM completely, and the alerts stop until you open it again."))
                .font(.app(12))
                .foregroundStyle(.inkSecondary)
                .padding(.leading, 34)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel()
    }
}

/// One alert: a switch, its threshold (if it has one to choose) and the current reading.
private struct AlertSettingRow: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool
    var threshold: Binding<Int64>? = nil
    var options: [Int64] = []
    /// How an option is shown: a size by default, or a number of days.
    var label: (Int64) -> String = ByteFormat.threshold
    let status: (text: String, isWarning: Bool)
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Threshold and switch sit at the right edge, at the same place in every row.
            HStack(spacing: 12) {
                TablerIcon(symbol).font(.app(16)).foregroundStyle(tint).frame(width: 22)
                    .accessibilityHidden(true)
                Text(title).font(.app(14, .semibold))
                Spacer(minLength: 8)
                if let threshold {
                    Picker(title, selection: threshold) {
                        ForEach(options, id: \.self) { Text(label($0)).tag($0) }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 96)
                    .disabled(!isOn)
                    .accessibilityLabel(String(localized: "\(title): threshold"))
                }
                Toggle(title, isOn: $isOn)
                    .toggleStyle(.switch)
                    .tint(tint)
                    .labelsHidden()
                    .accessibilityLabel(title)
            }
            Text(status.text)
                .font(.app(12))
                .foregroundStyle(status.isWarning ? AnyShapeStyle(Color.warning) : AnyShapeStyle(.inkSecondary))
                .padding(.leading, 34)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassPanel()
        .animation(.easeOut(duration: 0.2), value: isOn)
    }
}

/// Whether DonDep has Full Disk Access, with the way to turn it on.
struct FullDiskAccessPane: View {
    private let access = FullDiskAccess.shared
    @State private var isExplaining = false
    private let theme = ModuleTheme.applications

    var body: some View {
        let granted = access.status == .granted
        ZStack {
            AuroraBackground(theme: theme)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    GlossyIcon(symbol: "lock.shield.fill", theme: theme, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Full Disk Access").font(.app(18, .semibold))
                        Text("Without it, macOS hides some caches and app files from scans, so CLMM finds less than is there.")
                            .font(.app(12))
                            .foregroundStyle(.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Lets a long subtitle wrap instead of widening the pane past the window.
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 12) {
                    TablerIcon(granted ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(.app(18))
                        .foregroundStyle(granted ? theme.accent : Color(hex: 0xFFD66B))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Status").font(.app(11)).foregroundStyle(.inkSecondary)
                        Text(statusText).font(.app(14, .semibold))
                    }
                    Spacer()
                    if !granted {
                        Button("How?") { isExplaining = true }.buttonStyle(PillButtonStyle())
                    }
                    Button("Open Settings") {
                        access.openSystemSettings()
                        if !granted { isExplaining = true }
                    }
                    .buttonStyle(PillButtonStyle(tint: theme.accent))
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassPanel()
                .animation(.easeOut(duration: 0.25), value: granted)

                Spacer(minLength: 0)
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.moduleTheme, theme)
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
        .onAppear { access.refresh() }
        .sheet(isPresented: $isExplaining) { FullDiskAccessSheet(theme: theme) }
    }

    private var statusText: String {
        switch access.status {
        case .granted: String(localized: "Granted")
        case .notGranted: String(localized: "Not granted")
        case .unknown: String(localized: "Can’t tell on this Mac")
        }
    }
}

/// Files and folders DonDep never scans for removal or removes, with Add… and Remove.
struct IgnoreListPane: View {
    @Environment(ExclusionList.self) private var exclusions
    @State private var selection: Set<String> = []
    private let theme = ModuleTheme.cleanup

    var body: some View {
        ZStack {
            AuroraBackground(theme: theme)
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 14) {
                    GlossyIcon(symbol: "eye.slash.fill", theme: theme, size: 40)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Never touch these").font(.app(18, .semibold))
                        Text("Scans leave these items and everything inside them out, and CLMM never removes them.")
                            .font(.app(12))
                            .foregroundStyle(.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    // Lets a long subtitle wrap instead of widening the pane past the window.
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                list
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .glassPanel()

                HStack(spacing: 10) {
                    Button("Add…", action: add).buttonStyle(PillButtonStyle(tint: theme.accent))
                    Button("Remove", action: removeSelected)
                        .buttonStyle(PillButtonStyle())
                        .disabled(selection.isEmpty)
                        .opacity(selection.isEmpty ? 0.5 : 1)
                    Spacer()
                    Text(exclusions.lastError ?? countText)
                        .font(.app(12))
                        .foregroundStyle(exclusions.lastError == nil ? AnyShapeStyle(.inkSecondary) : AnyShapeStyle(Color.warning))
                        .lineLimit(2)
                }
            }
            .padding(20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .environment(\.moduleTheme, theme)
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
    }

    @ViewBuilder private var list: some View {
        if exclusions.paths.isEmpty {
            VStack(spacing: 10) {
                TablerIcon("eye.slash").font(.app(34)).foregroundStyle(.inkGlyph).accessibilityHidden(true)
                Text("Nothing on your ignore list").font(.app(14, .medium))
                Text("Add files or folders CLMM should never touch, or right-click an item in any results list and choose Ignore.")
                    .font(.app(12))
                    .foregroundStyle(.inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .transition(.opacity)
        } else {
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(exclusions.paths, id: \.self) { path in
                        IgnoredRow(url: URL(filePath: path), isSelected: selection.contains(path), tint: theme.accent) {
                            toggle(path)
                        }
                        .contextMenu {
                            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)]) }
                            Button("Remove from Ignore List") { remove([path]) }
                        }
                        .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .padding(6)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: exclusions.paths)
            }
            .scrollIndicators(.never)
            .onDeleteCommand(perform: removeSelected)
        }
    }

    private var countText: String {
        let count = exclusions.paths.count
        return count == 0 ? "" : String(localized: "\(count) items ignored")
    }

    private func toggle(_ path: String) {
        if NSEvent.modifierFlags.contains(.command) {
            if selection.contains(path) { selection.remove(path) } else { selection.insert(path) }
        } else {
            selection = selection == [path] ? [] : [path]
        }
    }

    private func add() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.directoryURL = FileFacts.userHome
        panel.prompt = String(localized: "Ignore")
        panel.message = String(localized: "Choose files or folders CLMM should never touch.")
        guard panel.runModal() == .OK else { return }
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { exclusions.add(panel.urls) }
    }

    private func removeSelected() {
        remove(selection)
    }

    private func remove(_ paths: Set<String>) {
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) {
            exclusions.remove(paths)
            selection.subtract(paths)
        }
    }
}

private struct IgnoredRow: View {
    let url: URL
    let isSelected: Bool
    let tint: Color
    let select: () -> Void

    @State private var isHovering = false

    var body: some View {
        let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
        HStack(spacing: 12) {
            AppIcon(url: url, size: 28).opacity(exists ? 1 : 0.5).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayName.of(url)).font(.app(13, .medium)).lineLimit(1).truncationMode(.middle)
                    .help(url.abbreviatedPath)
                Text(DisplayName.sanitized(url.deletingLastPathComponent().abbreviatedPath))
                    .font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if !exists {
                Text("Not found")
                    .font(.app(11, .semibold))
                    .foregroundStyle(Color(hex: 0xFFD66B))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color(hex: 0xFFD66B).opacity(0.14), in: .capsule)
            }
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous)
            .fill(isSelected ? tint.opacity(0.35) : .white.opacity(isHovering ? 0.55 : 0)))
        .contentShape(.rect)
        .onTapGesture(perform: select)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
