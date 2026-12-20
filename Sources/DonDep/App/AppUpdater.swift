import AppKit
import Observation
import Sparkle
import SwiftUI

/// In-app updates with Sparkle. The feed (`SUFeedURL` in Info.plist) is `appcast.xml` on the latest GitHub release, and
/// every update in it is signed with the EdDSA key whose public half is `SUPublicEDKey`; Sparkle refuses an update
/// that key didn't sign. CLMM checks once a day by itself (Settings › Updates turns that off), and "Check for Updates…"
/// in the app menu, the menu bar panel and Settings checks now. Debug builds never start it, so a debug app is never
/// replaced by a release. See docs/DEVELOPMENT.md "Publishing a release".
@MainActor
@Observable
final class AppUpdater: NSObject {
    static let shared = AppUpdater()

    /// False while a check is under way, and in debug builds.
    private(set) var canCheckForUpdates = false
    /// The version a check found, shown in the menu bar panel until it is installed or skipped.
    private(set) var availableVersion: String?
    private(set) var lastCheck: Date?
    /// False in debug builds and preview launches, which never start Sparkle.
    var isAvailable: Bool { controller != nil }

    var automaticallyChecks: Bool {
        get { access(keyPath: \.automaticallyChecks); return controller?.updater.automaticallyChecksForUpdates ?? false }
        set { withMutation(keyPath: \.automaticallyChecks) { controller?.updater.automaticallyChecksForUpdates = newValue } }
    }

    var automaticallyDownloads: Bool {
        get { access(keyPath: \.automaticallyDownloads); return controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { withMutation(keyPath: \.automaticallyDownloads) { controller?.updater.automaticallyDownloadsUpdates = newValue } }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
    }

    private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []

    private override init() {
        super.init()
    }

    /// Called once at launch, never for preview launches.
    func start() {
        #if !DEBUG
        guard controller == nil else { return }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: self, userDriverDelegate: self)
        self.controller = controller
        let updater = controller.updater
        canCheckForUpdates = updater.canCheckForUpdates
        lastCheck = updater.lastUpdateCheckDate
        observations = [
            updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.canCheckForUpdates = updater.canCheckForUpdates }
            },
            updater.observe(\.lastUpdateCheckDate, options: [.new]) { [weak self] updater, _ in
                MainActor.assumeIsolated { self?.lastCheck = updater.lastUpdateCheckDate }
            },
        ]
        #endif
    }

    func checkForUpdates() {
        // Sparkle's windows come up in front even while CLMM sits in the menu bar without a Dock icon.
        NSApp.activate()
        controller?.checkForUpdates(nil)
    }
}

extension AppUpdater: SPUUpdaterDelegate {
    /// `CLMM_UPDATE_FEED=<url>` in the environment points a launch at another feed, to try an update before it is
    /// published (docs/DEVELOPMENT.md). The update must still carry the right signature.
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        ProcessInfo.processInfo.environment["CLMM_UPDATE_FEED"]
    }

    nonisolated func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        let version = item.displayVersionString
        Task { @MainActor in self.availableVersion = version }
    }

    nonisolated func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        Task { @MainActor in self.availableVersion = nil }
    }

    nonisolated func userDidSkipThisVersion(_ item: SUAppcastItem) {
        Task { @MainActor in self.availableVersion = nil }
    }

    /// ⌘Q normally leaves CLMM in the menu bar (`MenuBarMode`); installing an update has to quit it for real.
    nonisolated func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        MainActor.assumeIsolated { MenuBarMode.quitForUpdate() }
    }
}

extension AppUpdater: SPUStandardUserDriverDelegate {
    /// CLMM often runs from the menu bar only, so a check it starts by itself doesn't pull a window in front of
    /// another app: the update waits in the menu bar panel and shows once CLMM is brought forward.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    nonisolated func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem,
                                                                          andInImmediateFocus immediateFocus: Bool) -> Bool {
        immediateFocus
    }
}

/// "Check for Updates…" in the app menu, under About.
struct UpdateCommands: Commands {
    var body: some Commands {
        CommandGroup(after: .appInfo) {
            UpdateMenuButton()
        }
    }
}

private struct UpdateMenuButton: View {
    private let updater = AppUpdater.shared

    var body: some View {
        Button("Check for Updates…") { updater.checkForUpdates() }
            .disabled(!updater.canCheckForUpdates)
    }
}
