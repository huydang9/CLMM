import AppKit

/// Quitting from the main window (⌘Q, the app menu or the Dock) can leave CLMM in the menu bar: its windows close and its
/// Dock icon goes, while the menu bar icon, its panel and the space alerts stay. Quit in the menu bar panel quits for
/// good, and so do logging out, restarting and shutting down.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The interface is light whatever the system's appearance, so the parts macOS draws (menus, pop-up buttons,
    /// popovers, the menu bar window's frame) are light too, instead of dark edges and white-on-white text.
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !MenuBarMode.quitsForGood, MenuBarMode.staysInMenuBar, !MenuBarMode.isSystemQuit else { return .terminateNow }
        MenuBarMode.hideToMenuBar()
        return .terminateCancel
    }

    /// Opening CLMM again (Finder, Launchpad, Spotlight) while it sits in the menu bar brings its window back.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !hasVisibleWindows, ModuleRouter.shared.openMainWindow != nil else { return true }
        MenuBarMode.showMainWindow()
        return false
    }
}

@MainActor
enum MenuBarMode {
    static let staysInMenuBarKey = "StaysInMenuBarAfterQuit"

    /// On unless turned off in Settings › Alerts.
    static var staysInMenuBar: Bool { UserDefaults.standard.object(forKey: staysInMenuBarKey) as? Bool ?? true }

    /// Set by Quit in the menu bar panel, so that quit ends CLMM.
    private(set) static var quitsForGood = false

    static func quit() {
        quitsForGood = true
        NSApp.terminate(nil)
    }

    /// Installing an update (`AppUpdater`) quits CLMM for good, so Sparkle can replace it and open it again.
    static func quitForUpdate() {
        quitsForGood = true
    }

    /// Closes CLMM's windows (the main window and Settings, never the menu bar panel or its icon) and takes CLMM out of
    /// the Dock and the app switcher.
    static func hideToMenuBar() {
        for window in NSApp.windows where window.isVisible && window.styleMask.contains(.titled) && !(window is NSPanel) {
            window.close()
        }
        NSApp.setActivationPolicy(.accessory)
    }

    /// Puts CLMM back in the Dock and opens its main window in front.
    static func showMainWindow() {
        NSApp.setActivationPolicy(.regular)
        ModuleRouter.shared.openMainWindow?()
        NSApp.activate()
    }

    /// Logging out, restarting or shutting down sends the quit event with a reason ('why?'); a plain quit has none.
    static var isSystemQuit: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication else { return false }
        let reason: AEKeyword = 0x7768_793F // 'why?'
        return event.attributeDescriptor(forKeyword: reason) != nil || event.paramDescriptor(forKeyword: reason) != nil
    }
}
