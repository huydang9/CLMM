import Foundation
import Observation
import SwiftUI

/// Leftovers: the support files of apps that are no longer installed, one entry per app. Nothing starts selected;
/// removal goes to the Trash with the same checks as an uninstall's support files.
@MainActor @Observable
final class RemovedAppsModel {
    private(set) var apps: [RemovedApp] = []
    var selection: Set<URL> = []
    /// Apps (by `RemovedApp.id`) whose privacy permissions are reset when their selected files are removed; none at first.
    var privacyResets: Set<String> = []
    /// The app whose files are shown on the right.
    var focusedID: String?
    private(set) var isScanning = false
    private(set) var hasScanned = false
    private(set) var currentItem: String?
    var lastMessage: String?
    /// What the last removal skipped, for the Details list.
    private(set) var lastFailures: [Cleaner.Failure] = []
    /// Set when removal was asked for after the review expired; the footer then offers to scan again.
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    /// Activity session of the last removal, for Undo.
    private(set) var lastSession: UUID?
    /// Preview launches never run tccutil.
    @ObservationIgnored private var isPreview = false

    var focusedApp: RemovedApp? { apps.first { $0.id == focusedID } ?? apps.first }
    var totalSize: Int64 { apps.reduce(0) { $0 + $1.size } }
    var selectedItems: [JunkItem] { apps.flatMap(\.items).filter { selection.contains($0.url) } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func selectedSize(in app: RemovedApp) -> Int64 {
        app.items.filter { selection.contains($0.url) }.reduce(0) { $0 + $1.size }
    }

    func checkState(of app: RemovedApp) -> CheckState {
        let count = app.items.filter { selection.contains($0.url) }.count
        return count == 0 ? .off : count == app.items.count ? .on : .mixed
    }

    func toggle(_ app: RemovedApp) {
        let urls = app.items.map(\.url)
        if checkState(of: app) == .on { selection.subtract(urls) } else { selection.formUnion(urls) }
    }

    func toggle(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    func togglePrivacyReset(_ app: RemovedApp) {
        guard app.canResetPrivacy else { return }
        if privacyResets.contains(app.id) { privacyResets.remove(app.id) } else { privacyResets.insert(app.id) }
    }

    /// The apps with selected files whose privacy permissions will be reset too.
    var selectedPrivacyResets: [RemovedApp] {
        apps.filter { app in app.canResetPrivacy && privacyResets.contains(app.id) && app.items.contains { selection.contains($0.url) } }
    }

    /// False, showing the expired notice, once the review is too old to remove from.
    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    /// Drops files now on the ignore list, or holding something on it, and apps left without files.
    func applyExclusions(_ exclusions: Exclusions) {
        apps = apps.compactMap { app in
            let items = app.items.filter { !exclusions.excludes($0.url) && !exclusions.hasExcludedItems(inside: $0.url) }
            return items.isEmpty ? nil : app.keeping(items)
        }
        let remaining = Set(apps.flatMap(\.items).map(\.url))
        selection = selection.filter(remaining.contains)
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        currentItem = nil
        lastMessage = nil
        lastFailures = []
        isReviewExpired = false
        lastSession = nil
        let finder = RemovedAppFinder(runningBundleIDs: ProcessStats.runningBundleIDs())
        let found = await Task.detached { [weak self] in
            finder.scan { name in
                Task { @MainActor in self?.currentItem = name }
            }
        }.value
        withAnimation(.screen) {
            apps = found
            // Nothing confirms these files are unused, so each one is the user's choice.
            selection = []
            privacyResets = []
            focusedID = found.first?.id
            isScanning = false
            hasScanned = true
        }
        plan = CleanupPlan(requests: found.flatMap(\.items).map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) },
                           scope: .appLeftover)
    }

    func trashSelected() async {
        let targets = apps.map { app in (app, app.items.filter { selection.contains($0.url) }) }.filter { !$0.1.isEmpty }
        guard !targets.isEmpty, let plan, reviewIsCurrent() else { return }
        let sizes = Dictionary(targets.flatMap(\.1).map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
        let finder = RemovedAppFinder(runningBundleIDs: ProcessStats.runningBundleIDs())
        let session = ActivitySession(module: .applications)
        let privacyIDs = isPreview ? [] : Set(selectedPrivacyResets.map(\.id))
        let (outcome, privacy) = await Task.detached {
            var outcome = Cleaner.Outcome()
            var urls: [URL] = []
            var privacy: [(name: String, done: Bool)] = []
            for (app, items) in targets {
                // The app may have been installed again or started since the scan.
                if finder.isClaimedNow(app.bundleID) {
                    outcome.failures += items.map { Cleaner.Failure(url: $0.url, message: RemovedAppsModel.reinstalledMessage) }
                } else {
                    urls += items.map(\.url)
                    if privacyIDs.contains(app.id) { privacy.append((app.name, PrivacyReset.reset(app.bundleID))) }
                }
            }
            outcome.merge(Cleaner.remove(urls, reviewedIn: plan, permanently: false, sizes: sizes, session: session))
            return (outcome, privacy)
        }.value

        let removed = Set(outcome.removed)
        let freed = targets.flatMap(\.1).filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
        withAnimation(.screen) {
            apps = apps.compactMap { app in
                let items = app.items.filter { !removed.contains($0.url) }
                return items.isEmpty ? nil : app.keeping(items)
            }
            selection.subtract(removed)
            // Asked once: an app whose files stay listed starts without it again.
            privacyResets.subtract(privacyIDs)
            if focusedApp?.id != focusedID { focusedID = apps.first?.id }
        }
        lastMessage = ([Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Moved to Trash:"))]
            + Self.privacySummary(privacy)).joined(separator: " ")
        lastFailures = outcome.failures
        lastSession = session.id
    }

    nonisolated static var reinstalledMessage: String {
        String(localized: "Its app is installed or running again.")
    }

    /// "Reset the privacy permissions of A and B." and "Couldn't reset those of C.", for what was asked.
    static func privacySummary(_ results: [(name: String, done: Bool)]) -> [String] {
        func names(_ done: Bool) -> String? {
            let list = results.filter { $0.done == done }.map { DisplayName.sanitized($0.name) }
            return list.isEmpty ? nil : ListFormatter.localizedString(byJoining: list)
        }
        return [names(true).map { String(localized: "Reset the privacy permissions of \($0).") },
                names(false).map { String(localized: "Couldn't reset the privacy permissions of \($0).") }].compactMap { $0 }
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State) {
        isPreview = true
        apps = PreviewFixtures.removedApps
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        currentItem = PreviewFixtures.removedApps.first?.bundleID
        focusedID = apps.first?.id
        selection = []
        privacyResets = []
        if state == .done, let first = apps.first {
            lastMessage = Cleaner.summary(of: Cleaner.Outcome(removed: first.items.map(\.url)), freed: first.size,
                                          verb: String(localized: "Moved to Trash:"))
        }
    }
    #endif
}
