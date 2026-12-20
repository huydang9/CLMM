import AppKit
import Observation
import UserNotifications

/// Shows an alert to the user. The app uses `SystemNotifications`; tests record what would have been shown.
@MainActor protocol AlertNotifying: AnyObject {
    /// Asks macOS for permission to notify, if it hasn't been asked yet. Called when an alert is turned on.
    func requestPermission()
    func post(_ alert: SpaceAlert, title: String, body: String)
}

/// Opens the main window at a module, for a clicked notification or the menu bar's alert rows.
@MainActor @Observable
final class ModuleRouter {
    static let shared = ModuleRouter()

    /// The module to show, until the main window has switched to it.
    private(set) var pending: Module?
    /// Opens the main window, or brings it forward. SwiftUI hands out `openWindow` only to views, so they register it.
    @ObservationIgnored var openMainWindow: (() -> Void)?

    func open(_ module: Module) {
        pending = module
        // CLMM may be in the menu bar only, out of the Dock (`MenuBarMode`).
        NSApp.setActivationPolicy(.regular)
        openMainWindow?()
        NSApp.activate()
    }

    /// The pending module, once.
    func take() -> Module? {
        guard let module = pending else { return nil }
        pending = nil
        return module
    }
}

/// Alerts as macOS notifications. Permission is asked for when an alert is turned on in Settings, or else the first
/// time an alert has something to say, never at launch. A click opens CLMM at the alert's module.
@MainActor @Observable
final class SystemNotifications: NSObject, AlertNotifying, UNUserNotificationCenterDelegate {
    static let shared = SystemNotifications()

    /// Notifications for CLMM are turned off in System Settings. Settings says so; the menu bar still shows alerts.
    private(set) var isDenied = false

    /// CLMM's page in System Settings › Notifications.
    static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=com.huydang.DonDep")!
    private nonisolated static let moduleKey = "module"

    /// UserNotifications needs a real app bundle: `swift run` and the test runner have none, and it would crash there.
    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil ? .current() : nil
    }

    /// Called as CLMM starts, so a click on a notification that launches CLMM still reaches the delegate.
    func activate() {
        center?.delegate = self
        refresh()
    }

    /// Reads whether notifications were turned off, without asking.
    func refresh() {
        guard let center else { return }
        Task {
            let status = await center.notificationSettings().authorizationStatus
            isDenied = status == .denied
        }
    }

    func requestPermission() {
        guard let center else { return }
        Task { _ = await authorize(center) }
    }

    func post(_ alert: SpaceAlert, title: String, body: String) {
        guard let center else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = [Self.moduleKey: alert.module.rawValue]
        // One per kind: a newer alert replaces the older one in Notification Center. No sound; alerts are gentle.
        let request = UNNotificationRequest(identifier: "DonDep.alert.\(alert.rawValue)", content: content, trigger: nil)
        Task {
            guard await authorize(center) else { return }
            try? await center.add(request)
        }
    }

    func openSystemSettings() {
        NSWorkspace.shared.open(Self.settingsURL)
    }

    private func authorize(_ center: UNUserNotificationCenter) async -> Bool {
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional:
            isDenied = false
            return true
        case .notDetermined:
            let granted = (try? await center.requestAuthorization(options: [.alert])) ?? false
            isDenied = !granted
            return granted
        default:
            isDenied = true
            return false
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let module = (response.notification.request.content.userInfo[Self.moduleKey] as? String).flatMap(Module.init(rawValue:))
        completionHandler()
        guard let module else { return }
        Task { @MainActor in ModuleRouter.shared.open(module) }
    }

    /// Shown even while CLMM is in front, since the window may be on another module.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
}
