import AppKit

/// A running app as `AppQuitter` sees it: `NSRunningApplication` in CLMM, stand-ins in tests, so a test never sends
/// a quit event to a real app.
@MainActor protocol QuittableApp: AnyObject {
    var bundleIdentifier: String? { get }
    var localizedName: String? { get }
    var isTerminated: Bool { get }
    @discardableResult func terminate() -> Bool
    @discardableResult func forceTerminate() -> Bool
}

extension NSRunningApplication: QuittableApp {}

/// Quits the running copies of an app that keep it from being uninstalled or reset: the ones `JunkRules.isInUse` counts,
/// its bundle ID and its helpers (`<bundle ID>.*`). First as Quit in its menu does, so it can ask to save; only after the
/// user confirms, by force. Never CLMM itself, never Apple's.
@MainActor struct AppQuitter {
    /// How long an app has to quit before Force Quit is offered: long enough to close its windows, short enough that
    /// a save dialog shows as "didn't quit".
    static let patience: Duration = .seconds(5)

    var runningApps: () -> [any QuittableApp] = { NSWorkspace.shared.runningApplications }
    var patience: Duration = Self.patience
    var pollInterval: Duration = .milliseconds(250)

    /// What may be asked to quit for `bundleID`. Apple's IDs and CLMM's own never match, nor does an invalid ID.
    func copies(of bundleID: String) -> [any QuittableApp] {
        guard LeftoverFinder.isValidBundleID(bundleID), !LeftoverFinder.isAppleName(bundleID), bundleID.contains(".") else { return [] }
        let own = Set((RemovedAppFinder.ownIDs + [Bundle.main.bundleIdentifier].compactMap { $0 }).map { $0.lowercased() })
        return runningApps().filter { app in
            guard !app.isTerminated, let id = app.bundleIdentifier?.lowercased(), !own.contains(id),
                  !LeftoverFinder.isAppleName(id) else { return false }
            return JunkRules.isInUse(bundleID, runningBundleIDs: [id])
        }
    }

    /// Asks every copy to quit and waits up to `patience`. True when none is left running.
    func quit(_ bundleID: String) async -> Bool {
        let targets = copies(of: bundleID)
        targets.forEach { $0.terminate() }
        return await waitUntilGone(bundleID, for: patience)
    }

    /// Ends every copy at once, losing what isn't saved: only after the user confirmed. True when none is left.
    func forceQuit(_ bundleID: String) async -> Bool {
        copies(of: bundleID).forEach { $0.forceTerminate() }
        return await waitUntilGone(bundleID, for: .seconds(2))
    }

    /// Asks every copy of each of `bundleIDs` to quit at once and waits up to `patience` for them all, so one slow
    /// app doesn't make the others wait their turn. Returns the IDs whose copies are still running.
    func quitAll(_ bundleIDs: [String]) async -> [String] {
        bundleIDs.flatMap(copies(of:)).forEach { $0.terminate() }
        let clock = ContinuousClock()
        let deadline = clock.now + patience
        while bundleIDs.contains(where: { !copies(of: $0).isEmpty }), clock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
        return bundleIDs.filter { !copies(of: $0).isEmpty }
    }

    private func waitUntilGone(_ bundleID: String, for limit: Duration) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while !copies(of: bundleID).isEmpty {
            guard clock.now < deadline else { return false }
            try? await Task.sleep(for: pollInterval)
        }
        return true
    }
}
