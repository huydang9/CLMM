import AppKit
import Observation
import SwiftUI

@MainActor @Observable
final class UninstallerModel {
    /// The views of the module, picked at the top.
    enum Section: String, CaseIterable, Identifiable {
        case installed, leftovers
        var id: Self { self }

        var title: String {
            switch self {
            case .installed: String(localized: "Uninstaller")
            case .leftovers: String(localized: "Leftovers")
            }
        }
    }

    /// How the app list is ordered.
    enum Sort: String, CaseIterable, Identifiable {
        case name, size, lastUsed
        var id: Self { self }

        var title: String {
            switch self {
            case .name: String(localized: "Name")
            case .size: String(localized: "Size")
            case .lastUsed: String(localized: "Last Used")
            }
        }
    }

    /// What the main button does to the selected app.
    enum Action: String, CaseIterable, Identifiable {
        /// The app goes to the Trash with the selected support files.
        case uninstall
        /// The app stays; the selected support files go, so it starts as if it were new.
        case reset
        var id: Self { self }

        var title: String {
            switch self {
            case .uninstall: String(localized: "Uninstall")
            case .reset: String(localized: "Reset")
            }
        }
    }

    /// What the last uninstall or reset did, while its outcome is on screen.
    struct Completed: Equatable {
        let action: Action
        let name: String
        let size: Int64
        let count: Int
        /// Whether its privacy permissions were reset, when that was asked for.
        var privacyReset: Bool? = nil
    }

    /// Which bundles the list shows: everything, apps only, or the plug-ins and panes in ~/Library.
    enum KindFilter: String, CaseIterable, Identifiable {
        case all, apps, plugins
        var id: Self { self }

        var title: String {
            switch self {
            case .all: String(localized: "All")
            case .apps: String(localized: "Apps")
            case .plugins: String(localized: "Plug-ins")
            }
        }
    }

    /// The "Unused for" chips: any app, or only those known to be unused for 3 months, 6 months or a year.
    static let unusedOptions: [LargeFilesModel.Age] = [.any, .quarter, .halfYear, .year]

    var section: Section = .installed
    /// Support files of apps that are no longer installed.
    let removedApps = RemovedAppsModel()
    private(set) var apps: [InstalledApp] = []
    /// App bundle sizes, filled in the background after the list loads.
    private(set) var appSizes: [URL: Int64] = [:]
    /// Code signatures by bundle path, checked in the background after the list loads and reused while a bundle is unchanged.
    private(set) var signatures: [URL: CodeSignature.Checked] = [:]
    /// Apps whose signature is still being checked, for the progress indicator.
    private(set) var signaturesPending = 0
    /// When each app was last opened, read in the background after the list loads.
    private(set) var lastUse: [URL: AppLastUse] = [:]
    private(set) var isLoading = false
    private(set) var hasLoaded = false
    var searchText = ""
    var sort: Sort = .name
    var unusedFor: LargeFilesModel.Age = .any
    var kindFilter: KindFilter = .all
    /// Running apps by lowercased bundle ID, with their names; read again whenever an app starts or quits.
    private(set) var running: [String: String] = [:]
    /// Apps asked to quit from here that haven't quit yet, and those still running when the wait ran out, which may
    /// then be forced to quit.
    private(set) var quitting: Set<URL> = []
    private(set) var quitRefused: Set<URL> = []
    @ObservationIgnored var quitter = AppQuitter()
    var selectedAppID: URL?

    private(set) var appSize: Int64?
    private(set) var appFingerprint: Fingerprint?
    private(set) var leftovers: [JunkItem] = []
    /// The app's files in /Library (`SystemLeftoverFinder`), offered unselected for an uninstall only.
    private(set) var systemFiles: [JunkItem] = []
    private(set) var isLoadingDetails = false
    var leftoverSelection: Set<URL> = []
    /// Uninstall, or reset; back to uninstall whenever another app is picked.
    private(set) var action: Action = .uninstall
    /// Also reset the app's privacy permissions (`PrivacyReset`); never on by itself.
    var resetsPrivacy = false
    /// An uninstall or reset is under way.
    private(set) var isUninstalling = false
    private(set) var lastOutcome: Completed?
    var lastMessage: String?
    /// Support files the last uninstall skipped, for the Details list.
    private(set) var lastFailures: [Cleaner.Failure] = []
    /// Set when uninstalling was asked for after the review expired; the footer then offers to check the app again.
    private(set) var isReviewExpired = false
    /// What was reviewed for the selected app: the bundle, and its support files (a separate scope).
    @ObservationIgnored private var appPlan: CleanupPlan?
    @ObservationIgnored private var leftoverPlan: CleanupPlan?
    @ObservationIgnored private var systemPlan: CleanupPlan?
    /// The app whose details are loaded, so the action and the privacy choice start over only for another app.
    @ObservationIgnored private var detailsFor: URL?
    /// Activity session of the last uninstall, for Undo.
    private(set) var lastSession: UUID?
    #if DEBUG
    /// Preview launches show made-up running apps and never read or quit real ones.
    @ObservationIgnored private var isPreview = false
    /// Sample support files and files in /Library shown instead of the real ones by some preview launches.
    @ObservationIgnored private var previewLeftovers: (@Sendable (InstalledApp) -> [JunkItem])?
    @ObservationIgnored private var previewSystemFiles: (@Sendable (InstalledApp) -> [JunkItem])?
    #endif

    /// Plug-ins or panes are installed, so the list offers to show them apart.
    var hasPlugins: Bool { apps.contains { $0.kind.isPlugin } }

    /// The apps matching the search, the kind and the "Unused for" filter, in the chosen order (ties by name).
    var filteredApps: [InstalledApp] {
        var list = searchText.isEmpty ? apps : apps.filter { $0.name.localizedCaseInsensitiveContains(searchText) }
        switch kindFilter {
        case .all: break
        case .apps: list = list.filter { !$0.kind.isPlugin }
        case .plugins: list = list.filter(\.kind.isPlugin)
        }
        if unusedFor != .any, kindFilter != .plugins {
            list = list.filter { lastUse[$0.url]?.isUnused(forDays: unusedFor.rawValue, isRunning: isRunning($0)) == true }
        }
        switch sort {
        case .name:
            return list
        case .size:
            return list.enumerated().sorted { lhs, rhs in
                let (left, right) = (appSizes[lhs.element.url] ?? -1, appSizes[rhs.element.url] ?? -1)
                return left != right ? left > right : lhs.offset < rhs.offset
            }.map(\.element)
        case .lastUsed:
            return list.enumerated().sorted { lhs, rhs in
                let (left, right) = (lastUse[lhs.element.url] ?? .unknown, lastUse[rhs.element.url] ?? .unknown)
                if AppLastUse.leastUsedFirst(left, right) { return true }
                if AppLastUse.leastUsedFirst(right, left) { return false }
                return lhs.offset < rhs.offset
            }.map(\.element)
        }
    }

    var selectedApp: InstalledApp? { apps.first { $0.id == selectedAppID } }

    /// The support files the chosen action may move: all of them to uninstall; to reset, the app's data, not the launch
    /// agents that keep it working.
    var actionLeftovers: [JunkItem] {
        action == .reset ? leftovers.filter { !LeftoverFinder.isLaunchAgent($0.url) } : leftovers
    }

    var selectedLeftovers: [JunkItem] { actionLeftovers.filter { leftoverSelection.contains($0.url) } }

    /// The files in /Library the chosen action may move: for an uninstall only, since they keep the app working.
    var actionSystemFiles: [JunkItem] { action == .uninstall ? systemFiles : [] }

    var selectedSystemFiles: [JunkItem] { actionSystemFiles.filter { leftoverSelection.contains($0.url) } }

    /// What the main button frees: the app and the selected files, or for a reset its support files only.
    var selectedSize: Int64 {
        (action == .uninstall ? appSize ?? 0 : 0) + (selectedLeftovers + selectedSystemFiles).reduce(0) { $0 + $1.size }
    }

    /// Preview launches never run tccutil.
    private var isPreviewLaunch: Bool {
        #if DEBUG
        isPreview
        #else
        false
        #endif
    }

    /// Its privacy permissions can be reset: an app (plug-ins run inside other apps) with a bundle ID that is neither
    /// Apple's nor CLMM's.
    func canResetPrivacy(_ app: InstalledApp) -> Bool { app.kind == .app && PrivacyReset.canReset(app.bundleID) }

    /// Reset has something to do: support files selected, or the privacy permissions.
    var canReset: Bool { !selectedLeftovers.isEmpty || (resetsPrivacy && selectedApp.map(canResetPrivacy) == true) }

    var totalAppsSize: Int64 { appSizes.values.reduce(0, +) }

    func signature(of app: InstalledApp) -> CodeSignature? { signatures[app.url]?.signature }

    func isRunning(_ app: InstalledApp) -> Bool {
        guard let bundleID = app.bundleID else { return false }
        return JunkRules.isInUse(bundleID, runningBundleIDs: Set(running.keys))
    }

    /// The names of the running apps that hold `app` back: usually just the app, sometimes a helper of it.
    func runningNames(of app: InstalledApp) -> String {
        guard let bundleID = app.bundleID else { return app.name }
        let names = running.filter { JunkRules.isInUse(bundleID, runningBundleIDs: [$0.key]) }.values
        let unique = Set(names.map(DisplayName.sanitized)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        return unique.isEmpty ? DisplayName.sanitized(app.name) : ListFormatter.localizedString(byJoining: unique)
    }

    /// Reads the running apps again. Apps that quit on their own stop being offered Force Quit.
    func refreshRunning() {
        #if DEBUG
        if isPreview { return }
        #endif
        var found: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications where !app.isTerminated {
            guard let id = app.bundleIdentifier?.lowercased() else { continue }
            found[id] = found[id] ?? app.localizedName ?? app.bundleIdentifier
        }
        running = found
        quitRefused = quitRefused.filter { url in apps.first { $0.url == url }.map(isRunning) ?? false }
    }

    /// Asks the app (and its helpers) to quit, as its own Quit command would, so it can offer to save. If it's still
    /// running after `AppQuitter.patience`, Force Quit is offered instead. Once it has quit, its support files are
    /// looked at again: an app often writes its preferences as it quits.
    func quit(_ app: InstalledApp) async {
        guard let bundleID = app.bundleID, !quitting.contains(app.id) else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            quitting.insert(app.id)
            quitRefused.remove(app.id)
        }
        lastMessage = nil
        let gone = await quitter.quit(bundleID)
        finishQuitting(app, gone: gone)
        if gone, selectedAppID == app.id { await loadDetails() }
    }

    /// Ends the app at once, losing anything not saved; the view asks first.
    func forceQuit(_ app: InstalledApp) async {
        guard let bundleID = app.bundleID, !quitting.contains(app.id) else { return }
        withAnimation(.easeOut(duration: 0.2)) { _ = quitting.insert(app.id) }
        let gone = await quitter.forceQuit(bundleID)
        finishQuitting(app, gone: gone)
        if gone, selectedAppID == app.id { await loadDetails() }
    }

    private func finishQuitting(_ app: InstalledApp, gone: Bool) {
        #if DEBUG
        if isPreview, gone, let bundleID = app.bundleID {
            running = running.filter { !JunkRules.isInUse(bundleID, runningBundleIDs: [$0.key]) }
        }
        #endif
        refreshRunning()
        let stillRunning = !gone && isRunning(app)
        withAnimation(.easeOut(duration: 0.2)) {
            quitting.remove(app.id)
            if stillRunning { quitRefused.insert(app.id) } else { quitRefused.remove(app.id) }
        }
        lastMessage = stillRunning ? String(localized: "\(DisplayName.sanitized(app.name)) didn't quit. It may be asking you to save something.") : nil
    }

    func toggleLeftover(_ url: URL) {
        if leftoverSelection.contains(url) { leftoverSelection.remove(url) } else { leftoverSelection.insert(url) }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        let found = await Task.detached { AppCatalog.installedBundles() }.value
        withAnimation(.screen) {
            apps = found
            isLoading = false
            hasLoaded = true
        }
        if selectedAppID == nil { selectedAppID = apps.first?.id }
        refreshRunning()
        async let sizes: Void = measureApps(found)
        async let uses: Void = readLastUse(found)
        await checkSignatures(found)
        await sizes
        await uses
    }

    private func readLastUse(_ list: [InstalledApp]) async {
        // Plug-ins are never "opened": their dates would say nothing.
        let apps = list.filter { $0.kind == .app }
        let found = await Task.detached { Dictionary(apps.map { ($0.url, AppLastUse.read($0.url)) }, uniquingKeysWith: { first, _ in first }) }.value
        withAnimation(.easeOut(duration: 0.3)) { lastUse.merge(found) { _, new in new } }
    }

    private func checkSignatures(_ list: [InstalledApp]) async {
        let cached = signatures
        signaturesPending = list.count
        await Task.detached { [weak self] in
            await CodeSignature.checkAll(list, cached: cached) { url, result in
                await MainActor.run {
                    guard let self else { return }
                    withAnimation(.easeOut(duration: 0.3)) {
                        self.signatures[url] = result
                        self.signaturesPending -= 1
                    }
                }
            }
        }.value
        signaturesPending = 0
    }

    private func measureApps(_ list: [InstalledApp]) async {
        for app in list {
            let size = await Task.detached { FileSize.allocatedSize(of: app.url) }.value
            withAnimation(.easeOut(duration: 0.3)) { appSizes[app.url] = size }
        }
    }

    /// False, showing the expired notice, once the review is too old to uninstall or reset from.
    func reviewIsCurrent() -> Bool {
        isReviewExpired = (appPlan ?? leftoverPlan)?.isExpired() ?? false
        return !isReviewExpired
    }

    /// Picks what the main button does; the selection starts over with what that action selects by itself.
    func choose(_ action: Action) {
        guard action != self.action else { return }
        withAnimation(.easeOut(duration: 0.2)) {
            self.action = action
            leftoverSelection = Self.defaultSelection(actionLeftovers)
        }
    }

    /// The items that start selected: those whose rules say so (exact matches of a trusted app, never shared or
    /// name-matched ones).
    nonisolated static func defaultSelection(_ items: [JunkItem]) -> Set<URL> { Set(items.filter(\.selectedByDefault).map(\.url)) }

    func loadDetails() async {
        appSize = nil
        appFingerprint = nil
        leftovers = []
        systemFiles = []
        leftoverSelection = []
        isLoadingDetails = false
        isReviewExpired = false
        appPlan = nil
        leftoverPlan = nil
        systemPlan = nil
        guard let app = selectedApp else { return }
        if detailsFor != app.id {
            detailsFor = app.id
            action = .uninstall
            resetsPrivacy = false
        }

        isLoadingDetails = true
        let cached = signatures[app.url]
        // Other apps claiming the same extension or group container keep it unselected.
        let others = apps.filter { $0.id != app.id }
        var findLeftovers: @Sendable (InstalledApp, CodeSignature) -> [JunkItem] = { app, signature in
            LeftoverFinder().leftovers(for: app, signature: signature, otherApps: others)
        }
        var findSystemFiles: @Sendable (InstalledApp, CodeSignature) -> [JunkItem] = { app, signature in
            SystemLeftoverFinder().leftovers(for: app, signature: signature, otherApps: others)
        }
        #if DEBUG
        if let previewLeftovers { findLeftovers = { app, _ in previewLeftovers(app) } }
        if let previewSystemFiles { findSystemFiles = { app, _ in previewSystemFiles(app) } }
        #endif
        let (size, fingerprint, checked, found, system) = await Task.detached { [findLeftovers, findSystemFiles] in
            // Checked again here (cheap when cached) because whether support files start selected depends on it.
            let checked = CodeSignature.check(app, cached: cached)
            return (FileSize.allocatedSize(of: app.url), Fingerprint(url: app.url), checked, findLeftovers(app, checked.signature),
                    findSystemFiles(app, checked.signature))
        }.value
        signatures[app.url] = checked
        // The user may have picked another app while this one was being measured.
        guard selectedAppID == app.id else { return }
        appPlan = CleanupPlan(requests: [Cleaner.Request(url: app.url, reviewed: fingerprint)], scope: .application)
        leftoverPlan = CleanupPlan(requests: found.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .appLeftover)
        systemPlan = CleanupPlan(requests: system.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .systemLeftover)
        #if DEBUG
        // Sample files beside a real app: nothing on that screen may be removed for real.
        if previewLeftovers != nil || previewSystemFiles != nil {
            appPlan = CleanupPlan(requests: [], scope: .application)
            systemPlan = CleanupPlan(requests: [], scope: .systemLeftover)
        }
        #endif
        withAnimation(.easeOut(duration: 0.3)) {
            appSize = size
            #if DEBUG
            if previewLeftovers != nil, size == 0 { appSize = appSizes[app.url] }
            #endif
            appFingerprint = fingerprint
            leftovers = found
            systemFiles = system
            leftoverSelection = Self.defaultSelection(actionLeftovers)
            isLoadingDetails = false
        }
    }

    /// Drops support files now on the ignore list, or holding something on it.
    func applyExclusions(_ exclusions: Exclusions) {
        leftovers.removeAll { exclusions.excludes($0.url) || exclusions.hasExcludedItems(inside: $0.url) }
        systemFiles.removeAll { exclusions.excludes($0.url) || exclusions.hasExcludedItems(inside: $0.url) }
        leftoverSelection = leftoverSelection.filter { url in (leftovers + systemFiles).contains { $0.url == url } }
        removedApps.applyExclusions(exclusions)
    }

    func uninstall() async {
        guard let app = selectedApp, action == .uninstall, !isUninstalling, let appPlan, let leftoverPlan, let systemPlan,
              reviewIsCurrent() else { return }
        refreshRunning()
        if isRunning(app) {
            lastMessage = String(localized: "Quit \(app.name) before uninstalling it.")
            return
        }
        isUninstalling = true
        let selectedLeftovers = selectedLeftovers, selectedSystemFiles = selectedSystemFiles
        let leftoverURLs = selectedLeftovers.map(\.url), systemURLs = selectedSystemFiles.map(\.url)
        var sizes = Dictionary((selectedLeftovers + selectedSystemFiles).map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
        sizes[app.url] = appSize ?? 0
        let privacyID = resetsPrivacy && canResetPrivacy(app) && !isPreviewLaunch ? app.bundleID : nil
        let session = ActivitySession(module: .applications)
        lastSession = session.id
        let (outcome, privacy) = await Task.detached {
            // While the app is still where Launch Services knows it, which tccutil needs to find it.
            let privacy = privacyID.map { PrivacyReset.reset($0) }
            var outcome = Cleaner.remove([app.url], reviewedIn: appPlan, permanently: false, sizes: sizes, session: session)
            // Support files go only once the app itself is gone, so a failed uninstall leaves a working app.
            if outcome.failures.isEmpty {
                outcome.merge(Cleaner.remove(leftoverURLs, reviewedIn: leftoverPlan, permanently: false, sizes: sizes,
                                             session: session))
                // Then its files in /Library, all in one Finder request, so macOS asks for the password once.
                if !systemURLs.isEmpty {
                    outcome.merge(Cleaner.removeThroughFinder(systemURLs, reviewedIn: systemPlan, sizes: sizes, session: session))
                }
            }
            return (outcome, privacy)
        }.value
        isUninstalling = false
        lastFailures = outcome.removed.contains(app.url) ? outcome.failures : []

        if outcome.removed.contains(app.url) {
            let removed = Set(outcome.removed)
            let freed = (appSize ?? 0) + (leftovers + systemFiles).filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
            withAnimation(.screen) {
                apps.removeAll { $0.id == app.id }
                selectedAppID = apps.first?.id
                lastOutcome = Completed(action: .uninstall, name: app.name, size: freed, count: removed.count, privacyReset: privacy)
            }
            lastMessage = String(localized: "Uninstalled \(app.name).") + " " + Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Moved to Trash:"))
        } else if outcome.failures.first?.isCancelled == true {
            // Nothing changed, so the review still stands and Uninstall can be pressed again.
            lastMessage = [String(localized: "Uninstall cancelled."), privacy.map(Self.privacyMessage)].compactMap { $0 }.joined(separator: " ")
        } else {
            let reason = outcome.failures.first?.message ?? String(localized: "Unknown error.")
            lastMessage = [String(localized: "Could not move \(app.name) to the Trash: \(reason)"), privacy.map(Self.privacyMessage)]
                .compactMap { $0 }.joined(separator: " ")
            await loadDetails()
        }
    }

    /// Keeps the app and moves the selected support files to the Trash, so it opens as if it were new; with
    /// `resetsPrivacy`, macOS also forgets what it was allowed to do. Never while it (or a helper) runs.
    func reset() async {
        guard let app = selectedApp, action == .reset, !isUninstalling, let leftoverPlan, canReset, reviewIsCurrent() else { return }
        refreshRunning()
        if isRunning(app) {
            lastMessage = String(localized: "Quit \(app.name) before resetting it.")
            return
        }
        isUninstalling = true
        let targets = selectedLeftovers
        let urls = targets.map(\.url)
        let sizes = Dictionary(targets.map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
        let privacyID = resetsPrivacy && canResetPrivacy(app) && !isPreviewLaunch ? app.bundleID : nil
        let session = ActivitySession(module: .applications)
        lastSession = session.id
        let (outcome, privacy) = await Task.detached {
            let outcome = urls.isEmpty ? Cleaner.Outcome()
                : Cleaner.remove(urls, reviewedIn: leftoverPlan, permanently: false, sizes: sizes, session: session)
            return (outcome, privacyID.map { PrivacyReset.reset($0) })
        }.value
        isUninstalling = false
        lastFailures = outcome.failures
        resetsPrivacy = false
        let removed = Set(outcome.removed)
        if !removed.isEmpty || privacy == true {
            let freed = targets.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
            withAnimation(.screen) {
                lastOutcome = Completed(action: .reset, name: app.name, size: freed, count: removed.count, privacyReset: privacy)
            }
            lastMessage = nil
        } else {
            let reason = outcome.failures.first?.message ?? privacy.map(Self.privacyMessage) ?? String(localized: "Unknown error.")
            lastMessage = String(localized: "Could not reset \(app.name): \(reason)")
        }
        // What is left of the app's data, reviewed again, for when the outcome is dismissed.
        await loadDetails()
    }

    /// Said after an uninstall or reset that was asked to reset the privacy permissions too.
    nonisolated static func privacyMessage(_ done: Bool) -> String {
        done ? String(localized: "Its privacy permissions were reset.")
            : String(localized: "Its privacy permissions couldn't be reset; you can change them in System Settings › Privacy & Security.")
    }

    func dismissCompletion() {
        withAnimation(.screen) { lastOutcome = nil }
    }

    #if DEBUG
    /// `variant` "leftovers" opens the Leftovers section; "running" shows the first app as running (Quit), "forcequit"
    /// as still running after being asked (Force Quit), "unused" filters by "Unused for 6 months" sorted by last use;
    /// "files" shows sample support files of every kind, "reset" the same in Reset; "plugins" adds sample plug-ins and
    /// shows only those.
    func applyPreview(_ state: PreviewLaunch.State, variant: String? = nil) {
        isPreview = true
        // Nothing real is ever asked to quit from a preview.
        quitter.runningApps = { [] }
        section = variant == "leftovers" ? .leftovers : .installed
        removedApps.applyPreview(state)
        apps = AppCatalog.installedApps().prefix(14).map { $0 }
        let list = apps
        Task { await measureApps(list) }
        // Real, read-only signature checks of the listed apps, so the badges and their progress show.
        if state == .results { Task { await checkSignatures(list) } }
        lastUse = Dictionary(list.enumerated().map { index, app in (app.url, PreviewFixtures.lastUse(index)) },
                             uniquingKeysWith: { first, _ in first })
        hasLoaded = state != .intro
        isLoading = state == .working
        selectedAppID = apps.first?.id
        if let first = apps.first, let bundleID = first.bundleID, variant == "running" || variant == "forcequit" {
            running = [bundleID.lowercased(): first.name]
            if variant == "forcequit" { quitRefused = [first.id] }
        }
        if variant == "unused" {
            unusedFor = .halfYear
            sort = .lastUsed
            selectedAppID = filteredApps.first?.id ?? selectedAppID
        }
        if variant == "reset" || variant == "files" {
            previewLeftovers = { PreviewFixtures.supportFiles(of: $0) }
            previewSystemFiles = { PreviewFixtures.systemFiles(of: $0) }
            if variant == "reset" { action = .reset }
            detailsFor = selectedAppID
        }
        if variant == "plugins" {
            apps = AppCatalog.sortedMarkingDuplicates(apps + PreviewFixtures.plugins)
            for (plugin, size) in zip(PreviewFixtures.plugins, PreviewFixtures.pluginSizes) { appSizes[plugin.url] = size }
            kindFilter = .plugins
            selectedAppID = filteredApps.first?.id
            previewLeftovers = { PreviewFixtures.supportFiles(of: $0) }
            previewSystemFiles = { _ in [] }
            detailsFor = selectedAppID
        }
        if state == .done, let first = apps.first {
            lastOutcome = Completed(action: variant == "reset" ? .reset : .uninstall, name: first.name, size: 1_820_000_000, count: 9,
                                    privacyReset: variant == "reset" ? true : nil)
        }
    }
    #endif
}
