import SwiftUI

@main
struct DonDepApp: App {
    /// The name people see; the same in every language. Bundle ID, executable and data folders stay "DonDep".
    static let displayName = "CLMM"

    /// Keeps CLMM in the menu bar when it is quit from its window (`MenuBarMode`).
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Declared first, so it runs before the models below are made and before any text is looked up.
    private let language: Void = AppLanguage.applyDefaultIfUnchosen()
    @State private var monitor = SystemMonitor()
    @State private var junk: JunkModel
    @State private var smartScan = SmartScanModel(defaults: Self.isPreview ? nil : .standard)
    @State private var largeFiles = LargeFilesModel()
    @State private var duplicates = DuplicatesModel(defaults: Self.isPreview ? nil : .standard)
    @State private var uninstaller = UninstallerModel()
    @State private var space = SpaceModel()
    @State private var performance = PerformanceModel()
    @State private var exclusions = ExclusionList()
    @State private var activity = ActivityModel()
    /// Preview launches never check, notify or save alert settings.
    @State private var alerts: SpaceAlertsModel
    /// Preview launches never list or empty the real Trash.
    @State private var emptyTrash: EmptyTrashModel

    init() {
        // Scroll bars float over the glass and show only while scrolling: the always-shown style, which macOS picks with
        // a mouse attached, draws an opaque track down the side of every frosted list. Only a default: someone who
        // chose "Always" in System Settings keeps it, as that setting comes before this one.
        UserDefaults.standard.register(defaults: ["AppleShowScrollBars": "WhenScrolling"])
        // Made here, after `language` above, so every finished junk scan counts for the "not scanned for a while" reminder.
        let junk = JunkModel()
        let alerts = SpaceAlertsModel(defaults: Self.isPreview ? nil : .standard,
                                      notifier: Self.isPreview ? nil : SystemNotifications.shared, monitors: !Self.isPreview)
        junk.onScanFinished = { [weak alerts] in alerts?.recordScan() }
        let emptyTrash = EmptyTrashModel()
        #if DEBUG
        if Self.isPreview { emptyTrash.applyPreview() }
        #endif
        _junk = State(initialValue: junk)
        _alerts = State(initialValue: alerts)
        _emptyTrash = State(initialValue: emptyTrash)
        // Before launch finishes, so a click on a notification that starts CLMM still opens the right module.
        if !Self.isPreview { SystemNotifications.shared.activate() }
        // Checks for a new version once a day; preview launches never do.
        if !Self.isPreview { AppUpdater.shared.start() }
    }

    var body: some Scene {
        Window(Self.displayName, id: "main") {
            RootView(initialModule: initialModule)
                .environment(monitor)
                .environment(junk)
                .environment(smartScan)
                .environment(largeFiles)
                .environment(duplicates)
                .environment(uninstaller)
                .environment(space)
                .environment(performance)
                .environment(exclusions)
                .environment(activity)
                .frame(minWidth: 1080, minHeight: 720)
                .onAppear(perform: applyPreview)
                // Live readings only while this window is open (or the menu bar window is).
                .task { await monitor.watch() }
                // Ignoring an item, here or in Settings, takes it out of every result already on screen.
                .onChange(of: exclusions.paths) { applyExclusions() }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1200, height: 790)
        .commands {
            AppCommands()
            UpdateCommands()
        }

        MenuBarExtra(Self.displayName, systemImage: "sparkles") {
            MenuBarView()
                .environment(monitor)
                .environment(junk)
                .environment(alerts)
                .environment(emptyTrash)
                .environment(AppUpdater.shared)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environment(exclusions)
                .environment(alerts)
                .environment(AppUpdater.shared)
        }
    }

    private func applyExclusions() {
        let snapshot = exclusions.snapshot
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            junk.applyExclusions(snapshot)
            largeFiles.applyExclusions(snapshot)
            duplicates.applyExclusions(snapshot)
            uninstaller.applyExclusions(snapshot)
            space.applyExclusions(snapshot)
        }
    }

    /// Preview launches never read or change the saved duplicate folders.
    private static var isPreview: Bool {
        #if DEBUG
        PreviewLaunch.current != nil
        #else
        false
        #endif
    }

    private var initialModule: Module {
        #if DEBUG
        PreviewLaunch.current?.module ?? .smartScan
        #else
        .smartScan
        #endif
    }

    private func applyPreview() {
        #if DEBUG
        PreviewLaunch.current?.apply(junk: junk, largeFiles: largeFiles, uninstaller: uninstaller, space: space)
        PreviewLaunch.current?.apply(smartScan: smartScan, uninstaller: uninstaller, duplicates: duplicates)
        PreviewLaunch.current?.apply(duplicates: duplicates)
        PreviewLaunch.current?.apply(activity: activity)
        PreviewLaunch.current?.apply(alerts: alerts)
        if PreviewLaunch.current != nil { monitor.seedPreviewHistory() }
        #endif
    }
}
