import Foundation
import Observation

@MainActor @Observable
final class JunkModel {
    private(set) var categories: [JunkCategory] = []
    /// Space DonDep only reports (Docker, simulators, Time Machine snapshots, Launch Agents); never selectable.
    private(set) var reports: [JunkReport] = []
    var selection: Set<URL> = []
    private(set) var isScanning = false
    private(set) var isCleaning = false
    /// The report whose action is running; one at a time, and never during a scan or a clean.
    private(set) var busyReport: JunkReport.Kind?
    /// The runtime or simulator a report action works on, so only its row shows progress.
    private(set) var busyRow: String?
    private(set) var hasScanned = false
    /// 0...1 while scanning or cleaning.
    private(set) var progress = 0.0
    /// Name of the item last measured or removed.
    private(set) var currentItem: String?
    private(set) var lastCleanedSize: Int64?
    /// The last clean emptied items from the Trash for good, so its outcome can't say "moved to the Trash".
    private(set) var lastCleanDeletedPermanently = false
    /// How many items the last clean removed, and how many of them were deleted for good, for its done screen.
    private(set) var lastRemovedCount = 0
    private(set) var lastDeletedCount = 0
    /// Items measured so far and in all, while scanning; items removed so far and in all, while cleaning.
    private(set) var counts: (done: Int, total: Int) = (0, 0)
    /// Activity session of the last clean, for Undo.
    private(set) var lastSession: UUID?
    var lastMessage: String?
    /// What the last removal skipped, for the Details list under `lastMessage`.
    private(set) var lastFailures: [Cleaner.Failure] = []
    /// Set when cleaning was asked for after the review expired; the footer then offers to scan again.
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    /// Called when a scan finishes (from Cleanup, Smart Scan or the menu bar), for the "not scanned for a while" reminder.
    @ObservationIgnored var onScanFinished: (() -> Void)?
    /// Quits the apps holding selected items, for Quit Apps and Clean; stand-ins in tests.
    @ObservationIgnored var appQuitter = AppQuitter()
    /// The items found in external disks' Trash, reviewed on their own: removal checks them with their own rules.
    @ObservationIgnored private var diskTrashPlan: CleanupPlan?
    /// Projects' build output, reviewed on its own: removal checks each folder is still that build output.
    @ObservationIgnored private var buildPlan: CleanupPlan?

    var totalSize: Int64 { categories.reduce(0) { $0 + $1.totalSize } }

    var selectedItems: Selection {
        categories.flatMap { category in
            category.items.filter { selection.contains($0.url) }.map { (category.kind, $0) }
        }
    }

    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.item.size } }

    func selectedSize(in category: JunkCategory) -> Int64 {
        category.items.filter { selection.contains($0.url) }.reduce(0) { $0 + $1.size }
    }

    func checkState(of category: JunkCategory) -> CheckState {
        let selected = category.items.filter { selection.contains($0.url) }.count
        return selected == 0 ? .off : selected == category.items.count ? .on : .mixed
    }

    func toggle(_ category: JunkCategory) {
        let urls = category.items.map(\.url)
        if checkState(of: category) == .on { selection.subtract(urls) } else { selection.formUnion(urls) }
    }

    func toggle(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    /// False, showing the expired notice, once the review is too old to clean from.
    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    /// `rewalkingProjects` looks for projects in the whole home folder again, as a rescan from the results does, rather
    /// than in the project folders kept from the last walk (`ProjectScanner.rewalk`).
    func scan(rewalkingProjects: Bool = false) async {
        guard canStartOperation else { return }
        isScanning = true
        progress = 0
        counts = (0, 0)
        currentItem = nil
        lastCleanedSize = nil
        lastMessage = nil
        lastFailures = []
        isReviewExpired = false
        var scanner = JunkScanner(runningBundleIDs: ProcessStats.runningBundleIDs(), runningTools: RunningTools.commandNames(),
                                  pathsInUse: RunningTools.pathsInUse())
        scanner.rewalkProjects = rewalkingProjects
        let reporting = Task.detached { JunkReport.collect() }
        let result = await Task.detached { [weak self] in
            await scanner.scan { done, total, name in
                await MainActor.run {
                    self?.progress = total > 0 ? Double(done) / Double(total) : 1
                    self?.counts = (done, total)
                    self?.currentItem = name
                }
            }
        }.value
        beginReview(result, reports: await reporting.value)
        isScanning = false
        onScanFinished?()
    }

    func beginReview(_ result: [JunkCategory], reports: [JunkReport]) {
        categories = result
        self.reports = reports
        selection = Set(result.flatMap { $0.items.filter(\.selectedByDefault).map(\.url) })
        let junk = result.filter { !$0.kind.isProjectBuild }, builds = result.filter(\.kind.isProjectBuild)
        let items = junk.flatMap(\.items)
        plan = CleanupPlan(requests: items.filter { $0.contents == nil }.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) },
                           scope: .junk, allowedItems: junk.filter(\.kind.isAllowedExactly).flatMap(\.items).map(\.url))
        diskTrashPlan = CleanupPlan(requests: items.flatMap { $0.contents ?? [] }, scope: .volumeTrash)
        // A project's Python caches are its cache folders, never the project folder the entry is named after.
        let buildRequests = builds.flatMap(\.items).flatMap { $0.contents ?? [Cleaner.Request(url: $0.url, reviewed: $0.fingerprint)] }
        buildPlan = CleanupPlan(requests: buildRequests, scope: .projectBuild, allowedItems: buildRequests.map(\.url))
        hasScanned = true
    }

    typealias Selection = [(kind: JunkKind, item: JunkItem)]

    /// A grouped row names the project for display. Only its reviewed cache folders are removal targets.
    nonisolated static func available(_ items: Selection, running: Set<String>, tools: Set<String>,
                                      paths: PathsInUse, open: PathsInUse) -> (Selection, [Cleaner.Failure]) {
        var ready: Selection = []
        var failures: [Cleaner.Failure] = []
        for (kind, item) in items {
            if kind.deletesPermanently { ready.append((kind, item)); continue }
            func availablePath(_ url: URL) -> Bool {
                let path = CleanupPlan.canonicalPath(url)
                let reason = JunkRules.inUseReason(name: url.lastPathComponent, appIDs: item.appIDs, tools: item.tools,
                                                   runningBundleIDs: running, runningTools: tools)
                    ?? (paths.contains(path) || open.contains(path) ? RunningTools.inUseNote : nil)
                guard let reason else { return true }
                failures.append(Cleaner.Failure(url: url, message: reason))
                return false
            }
            if item.contents != nil {
                if let subset = item.keepingContents({ availablePath($0.url) }, describe: contentsDescription(kind)) {
                    ready.append((kind, subset))
                }
            } else if availablePath(item.url) {
                ready.append((kind, item))
            }
        }
        return (ready, failures)
    }

    /// A running app that keeps selected items from being cleaned (their names or app IDs are its bundle ID or a
    /// helper's), with the names to ask `AppQuitter` to quit and how many items it holds.
    struct HoldingApp: Identifiable, Equatable {
        let id: String
        let name: String
        var bundleIDs: [String]
        var itemCount: Int
    }

    /// The apps running now that hold any of `items`, by name. Apple's and CLMM's own are never listed: `AppQuitter`
    /// never asks them to quit, so their items stay skipped.
    func appsHolding(_ items: Selection) -> [HoldingApp] {
        var apps: [String: HoldingApp] = [:]
        for (kind, item) in items where !kind.deletesPermanently {
            let names = [item.url.lastPathComponent] + item.appIDs + (item.contents ?? []).map(\.url.lastPathComponent)
            var counted = Set<String>()
            for name in Set(names) {
                let copies = appQuitter.copies(of: name)
                // The app itself rather than a helper: the shortest bundle ID among the copies.
                guard let main = copies.min(by: { ($0.bundleIdentifier ?? "").count < ($1.bundleIdentifier ?? "").count }),
                      let id = main.bundleIdentifier?.lowercased() else { continue }
                var app = apps[id] ?? HoldingApp(id: id, name: main.localizedName ?? id, bundleIDs: [], itemCount: 0)
                if !app.bundleIDs.contains(name) { app.bundleIDs.append(name) }
                if counted.insert(id).inserted { app.itemCount += 1 }
                apps[id] = app
            }
        }
        return apps.values.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// What keeps selected items from being cleaned right now: apps whose items they are, and programs running from
    /// or working in them (a dev server in a project's node_modules).
    struct Holders: Equatable {
        var apps: [HoldingApp] = []
        var programs: [RunningTools.Program] = []
        var isEmpty: Bool { apps.isEmpty && programs.isEmpty }
        /// The apps, then the programs, each name once.
        var names: [String] {
            var seen = Set<String>()
            return (apps.map(\.name) + programs.map(\.name)).filter { seen.insert($0).inserted }
        }
    }

    func holders(_ items: Selection) -> Holders {
        Holders(apps: appsHolding(items), programs: RunningTools.programs(using: Self.folders(of: items)))
    }

    /// The folders of `items` a program could be running from: each item, or the parts a disk's Trash or a project's
    /// caches are cleaned by. Items deleted for good aren't held back, so they aren't asked about.
    nonisolated static func folders(of items: Selection) -> [String] {
        items.filter { !$0.kind.deletesPermanently }.flatMap { _, item in
            (item.contents?.map(\.url) ?? [item.url]).map(CleanupPlan.canonicalPath)
        }
    }

    /// The line a clean's confirmation adds when apps or programs hold selected items, naming them; nil when none does.
    static func holdingNote(_ holders: Holders) -> String? {
        guard !holders.isEmpty else { return nil }
        return String(localized: "In use by \(holders.names.formatted(.list(type: .and))): Clean skips those items. Quit Apps and Clean asks these apps and programs to quit first, so those go too; an app may ask you to save.")
    }

    /// The selected items: all of them, or only those in `kinds` (a category cleaned on its own page).
    func selectedItems(in kinds: Set<JunkKind>?) -> Selection {
        guard let kinds else { return selectedItems }
        return selectedItems.filter { kinds.contains($0.kind) }
    }

    var confirmationMessage: String { confirmationMessage(for: nil) }

    /// What a clean of the selection (or of its items in `kinds`) will do, for its confirmation.
    func confirmationMessage(for kinds: Set<JunkKind>?) -> String {
        let items = selectedItems(in: kinds)
        let deleted = items.filter(\.kind.deletesPermanently).reduce(0) { $0 + $1.item.itemCount }
        let trashed = items.filter { !$0.kind.deletesPermanently }.reduce(0) { $0 + $1.item.itemCount }
        var parts: [String] = []
        if trashed > 0 { parts.append(String(localized: "\(trashed) items will be moved to the Trash.")) }
        if deleted > 0 { parts.append(String(localized: "\(deleted) items already in the Trash will be deleted permanently.")) }
        parts.append(String(localized: "Each item is checked again first and skipped if it changed since the scan."))
        return parts.joined(separator: " ")
    }

    /// Removes the selected items, or only those in `kinds`; the rest of the selection stays as it was.
    /// `quittingApps` first asks the apps holding selected items to quit (as their Quit command does, so they can ask to
    /// save), so those items can go too; an app that doesn't quit in time keeps its items, skipped as usual.
    func clean(from module: Module = .cleanup, only kinds: Set<JunkKind>? = nil, quittingApps: Bool = false) async {
        let items = selectedItems(in: kinds)
        guard !items.isEmpty, canStartOperation, let plan, let diskTrashPlan, let buildPlan, reviewIsCurrent() else { return }
        isCleaning = true
        progress = 0

        var notQuit: [String] = []
        if quittingApps {
            let holders = holders(items)
            if !holders.isEmpty {
                currentItem = String(localized: "Quitting \(holders.names.formatted(.list(type: .and)))…")
                let stillRunning = Set(await appQuitter.quitAll(holders.apps.flatMap(\.bundleIDs)))
                notQuit = holders.apps.filter { !stillRunning.isDisjoint(with: $0.bundleIDs) }.map(\.name)
                let stillGoing = await RunningTools.stop(holders.programs)
                notQuit += Array(Set(stillGoing.map(\.name))).sorted()
            }
        }

        // An app may have started since the scan; its cache is in use again, so every item is checked again.
        // So may a browser or a developer tool whose cache it is, or a program working in or running from the folder
        // (a dev server in a project's node_modules).
        let running = ProcessStats.runningBundleIDs()
        counts = (0, 0)
        currentItem = nil
        let (ready, inUse) = await Task.detached {
            let runningTools = RunningTools.commandNames()
            let pathsInUse = RunningTools.pathsInUse()
            // A program may also have opened a temporary file since the scan, a file in macOS's cache folder or a Mail download.
            let openRoots = ([FileFacts.userTemporaryFolder, FileFacts.sharedTemporaryFolder, FileFacts.userCacheFolder].compactMap { $0 }
                + [MailDownloads.folder, SharedClipboard.folder].map { FileFacts.userHome.appending(path: $0) }).map(CleanupPlan.canonicalPath)
                .filter { root in items.contains { CleanupPlan.canonicalPath($0.item.url).isStrictDescendant(of: root) } }
            let openTemporary = PathsInUse(openRoots.flatMap { RunningTools.openPaths(under: $0) })
            return Self.available(items, running: running, tools: runningTools, paths: pathsInUse, open: openTemporary)
        }.value
        // A disk's Trash is emptied item by item, exactly as found, and a project's Python caches go folder by folder;
        // the folder the entry is named after stays.
        let parts = ready.flatMap { $0.item.contents ?? [] }
        let sizes = Dictionary(ready.map { ($0.item.url, $0.item.size) } + parts.map { ($0.url, $0.size) },
                               uniquingKeysWith: { first, _ in first })
        let toTrash = ready.filter { !$0.kind.deletesPermanently && !$0.kind.isProjectBuild }.map(\.item.url)
        let toDelete = ready.filter { $0.kind.deletesPermanently && $0.item.contents == nil }.map(\.item.url)
        let fromDisks = ready.filter(\.kind.deletesPermanently).flatMap { $0.item.contents ?? [] }.map(\.url)
        let builds = ready.filter(\.kind.isProjectBuild).flatMap { $0.item.contents?.map(\.url) ?? [$0.item.url] }
        let session = ActivitySession(module: module)
        let total = max(1, toTrash.count + toDelete.count + fromDisks.count + builds.count)
        let counter = ProgressCounter()
        let report: @Sendable (URL) -> Void = { [weak self] url in
            let done = counter.increment()
            Task { @MainActor in
                guard self?.isCleaning == true else { return }
                self?.progress = Double(done) / Double(total)
                self?.counts = (done, total)
                self?.currentItem = url.lastPathComponent
            }
        }

        var outcome = await Task.detached {
            var outcome = Cleaner.remove(toTrash, reviewedIn: plan, permanently: false, sizes: sizes, session: session,
                                         onProgress: report)
            outcome.merge(Cleaner.remove(toDelete, reviewedIn: plan, permanently: true, sizes: sizes, session: session,
                                         onProgress: report))
            if !fromDisks.isEmpty {
                outcome.merge(Cleaner.remove(fromDisks, reviewedIn: diskTrashPlan, permanently: true, sizes: sizes, session: session,
                                             onProgress: report))
            }
            if !builds.isEmpty {
                outcome.merge(Cleaner.remove(builds, reviewedIn: buildPlan, permanently: false, sizes: sizes, session: session,
                                             onProgress: report))
            }
            return outcome
        }.value
        outcome.failures += inUse

        record(outcome, session: session.id, items: items, parts: parts, permanent: toDelete + fromDisks)
        if !notQuit.isEmpty {
            let note = String(localized: "\(notQuit.formatted(.list(type: .and))) didn't quit, so the items it uses were skipped.")
            lastMessage = [lastMessage, note].compactMap { $0 }.joined(separator: " ")
        }
        isCleaning = false
    }

    private func record(_ outcome: Cleaner.Outcome, session: UUID, items: Selection, parts: [Cleaner.Request],
                        permanent: [URL]) {
        let removed = Set(outcome.removed)
        let freed = items.filter { removed.contains($0.item.url) }.reduce(0) { $0 + $1.item.size }
            + parts.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
        for index in categories.indices {
            categories[index].items.removeAll { removed.contains($0.url) }
            // A disk's Trash or a project's caches keep the items that were skipped, or go once they are empty.
            let describe = Self.contentsDescription(categories[index].kind)
            categories[index].items = categories[index].items.compactMap {
                $0.contents == nil ? $0 : $0.keepingContents({ !removed.contains($0.url) }, describe: describe)
            }
        }
        categories.removeAll { $0.items.isEmpty }
        selection.subtract(removed)
        // What was skipped stays listed with why, but is no longer selected: Clean would only skip it again, and the
        // figures should count only what can go. Selecting it again (with Quit Apps and Clean) tries once more.
        let failed = Set(outcome.failures.map(\.url))
        let skipped = categories.flatMap(\.items).filter { item in
            failed.contains(item.url) || (item.contents?.contains { failed.contains($0.url) } ?? false)
        }
        selection.subtract(skipped.map(\.url))
        selection.formIntersection(categories.flatMap(\.items).map(\.url))

        // One vocabulary: "Moved to Trash" when nothing was deleted for good; "Cleaned" only when some was.
        let deleted = permanent.filter(removed.contains)
        let deletedAny = !deleted.isEmpty
        var message = Cleaner.summary(of: outcome, freed: freed,
                                      verb: deletedAny ? String(localized: "Cleaned") : String(localized: "Moved to Trash:"))
        if deletedAny && deleted.count < removed.count { message += " " + String(localized: "Moved items stay in the Trash until you empty it.") }
        lastMessage = removed.isEmpty ? Cleaner.skipSummary(outcome.failures) : message
        lastFailures = outcome.failures
        lastCleanedSize = removed.isEmpty ? nil : freed
        lastCleanDeletedPermanently = deletedAny
        lastRemovedCount = removed.count
        lastDeletedCount = deleted.count
        lastSession = removed.isEmpty ? nil : session
    }

    /// Drops items now on the ignore list and holds folders that contain one, as a new scan would. A disk's Trash keeps
    /// only the contents that aren't ignored, as its scan lists them, or goes once none are left.
    func applyExclusions(_ exclusions: Exclusions) {
        for index in categories.indices {
            categories[index].items.removeAll { exclusions.excludes($0.url) }
            let describe = Self.contentsDescription(categories[index].kind)
            categories[index].items = categories[index].items.compactMap { item in
                item.contents == nil ? item : item.keepingContents({
                    !exclusions.excludes($0.url) && !exclusions.hasExcludedItems(inside: $0.url)
                }, describe: describe)
            }
            for item in categories[index].items.indices where categories[index].items[item].contents == nil
                && exclusions.hasExcludedItems(inside: categories[index].items[item].url) {
                categories[index].items[item].note = JunkScanner.containsIgnoredNote
            }
        }
        categories.removeAll { $0.items.isEmpty }
        selection = selection.filter { !exclusions.excludes($0) && !exclusions.hasExcludedItems(inside: $0) }
    }

    /// How an entry made of several items says how many are left: a project's cache folders, or a disk's Trash items.
    nonisolated static func contentsDescription(_ kind: JunkKind) -> (Int) -> String {
        if kind == .pythonBuilds { return { ProjectScanner.cachesDescription($0) } }
        return { (count: Int) in String(localized: "\(count) items") }
    }

    func finishReview() {
        lastCleanedSize = nil
        if categories.isEmpty && reports.isEmpty { hasScanned = false }
    }

    func report(_ kind: JunkReport.Kind) -> JunkReport? { reports.first { $0.kind == kind } }

    private var canStartOperation: Bool { busyReport == nil && !isScanning && !isCleaning }

    /// Asks Docker to remove one kind of unused data (`DockerReport.prune`), then reads Docker's usage again.
    func pruneDocker(_ target: DockerReport.Prune) async {
        guard canStartOperation, let docker = report(.docker)?.tool else { return }
        busyReport = .docker
        let freed = await Task.detached { DockerReport.prune(target, docker: docker) }.value
        reports = await Task.detached { JunkReport.collect() }.value
        lastMessage = switch (target, freed) {
        case (.buildCache, let freed?): String(localized: "Docker removed \(ByteFormat.string(freed)) of build cache.")
        case (.unusedImages, let freed?): String(localized: "Docker removed \(ByteFormat.string(freed)) of unused images.")
        case (.stoppedContainers, let freed?): String(localized: "Docker removed \(ByteFormat.string(freed)) of stopped containers.")
        case (_, nil): String(localized: "Docker couldn't do it. Is Docker still running?")
        }
        busyReport = nil
    }

    /// Asks `simctl` to delete the simulators that can no longer run, then says how many went and what that freed.
    func deleteUnavailableSimulators() async {
        guard canStartOperation, let before = report(.simulators), before.tool != nil else { return }
        busyReport = .simulators
        let running = ProcessStats.runningBundleIDs()
        let outcome = await Task.detached { SimulatorReport().deleteUnavailable(runningBundleIDs: running) }.value
        reports = await Task.detached { JunkReport.collect() }.value
        let after = report(.simulators)
        switch outcome {
        case .done:
            let deleted = max(0, before.unavailableSimulators - (after?.unavailableSimulators ?? 0))
            let freed = max(0, (before.size ?? 0) - (after?.size ?? 0))
            lastMessage = String(localized: "Deleted \(deleted) unavailable simulators (\(ByteFormat.string(freed))).")
        case .refused(let reason): lastMessage = reason
        case .needsAdministrator, .failed: lastMessage = String(localized: "simctl couldn't delete the unavailable simulators.")
        }
        busyReport = nil
    }

    /// Asks `simctl` to delete one runtime, after `SimulatorReport.deleteRuntime` checked again that no simulator uses it.
    func deleteRuntime(_ runtime: SimulatorReport.Runtime) async {
        guard canStartOperation, report(.simulatorRuntimes)?.tool != nil else { return }
        busyReport = .simulatorRuntimes
        busyRow = runtime.identifier
        let running = ProcessStats.runningBundleIDs()
        let outcome = await Task.detached { SimulatorReport().deleteRuntime(runtime.identifier, runningBundleIDs: running) }.value
        reports = await Task.detached { JunkReport.collect() }.value
        switch outcome {
        case .done:
            // macOS may finish unmounting and deleting the disk image a little later.
            let stillListed = report(.simulatorRuntimes)?.runtimes.contains { $0.identifier == runtime.identifier } == true
            lastMessage = stillListed ? String(localized: "macOS is deleting the \(runtime.name) runtime. Scan again in a moment.")
                : String(localized: "Deleted the \(runtime.name) runtime (\(ByteFormat.string(runtime.size))).")
        case .refused(let reason): lastMessage = reason
        case .needsAdministrator, .failed: lastMessage = String(localized: "simctl couldn't delete the \(runtime.name) runtime.")
        }
        busyRow = nil
        busyReport = nil
    }

    /// Asks `simctl` to erase or delete one simulator, after `SimulatorReport.perform` checked it again.
    func perform(_ action: SimulatorReport.DeviceAction, on simulator: SimulatorReport.Simulator) async {
        guard canStartOperation, report(.simulatorDevices)?.tool != nil else { return }
        busyReport = .simulatorDevices
        busyRow = simulator.udid
        let running = ProcessStats.runningBundleIDs()
        let udid = simulator.udid
        let outcome = await Task.detached { SimulatorReport().perform(action, on: udid, runningBundleIDs: running) }.value
        reports = await Task.detached { JunkReport.collect() }.value
        switch (outcome, action) {
        case (.done, .erase):
            let after = report(.simulatorDevices)?.simulators.first { $0.udid == udid }?.size ?? 0
            lastMessage = String(localized: "Erased \(simulator.name) (\(ByteFormat.string(max(0, simulator.size - after))) freed).")
        case (.done, .delete):
            lastMessage = String(localized: "Deleted \(simulator.name) (\(ByteFormat.string(simulator.size))).")
        case (.refused(let reason), _): lastMessage = reason
        case (.needsAdministrator, _), (.failed, _): lastMessage = String(localized: "simctl couldn't change \(simulator.name).")
        }
        busyRow = nil
        busyReport = nil
    }

    /// Wipes an Android emulator's data or deletes it, moving the files to the Trash (logged for Put Back).
    func perform(_ action: AndroidEmulatorReport.Action, on emulator: AndroidEmulatorReport.Emulator) async {
        guard canStartOperation, report(.androidEmulators)?.tool != nil else { return }
        busyReport = .androidEmulators
        busyRow = emulator.name
        let name = emulator.name
        let session = ActivitySession(module: .cleanup)
        let outcome = await Task.detached { AndroidEmulatorReport().perform(action, on: name, session: session) }.value
        reports = await Task.detached { JunkReport.collect() }.value
        switch (outcome, action) {
        case (.done, .wipeData):
            lastMessage = String(localized: "Wiped \(emulator.displayName) (\(ByteFormat.string(emulator.dataSize))). Put it back from Activity if needed.")
        case (.done, .delete):
            lastMessage = String(localized: "Moved \(emulator.displayName) to the Trash (\(ByteFormat.string(emulator.size))). Put it back from Activity if needed.")
        case (.refused(let reason), _): lastMessage = reason
        case (.needsAdministrator, _), (.failed, _): lastMessage = String(localized: "CLMM couldn't change \(emulator.displayName).")
        }
        busyRow = nil
        busyReport = nil
    }

    /// Asks Time Machine to thin the local snapshots (`SnapshotReport.thin`), then says how many went and how many stay.
    func thinSnapshots() async {
        guard canStartOperation, let before = report(.localSnapshots), before.tool != nil, let request = before.thinRequest else { return }
        busyReport = .localSnapshots
        let outcome = await Task.detached { SnapshotReport.thin(bytes: request) }.value
        reports = await Task.detached { JunkReport.collect() }.value
        lastMessage = Self.message(for: outcome)
        busyReport = nil
    }

    nonisolated static func message(for outcome: SnapshotReport.Thinned) -> String {
        switch outcome {
        case .thinned(let removed, let remaining, let freed):
            guard removed > 0 else { return String(localized: "Time Machine didn't remove any local snapshots. It keeps the ones it still needs.") }
            let message = String(localized: "Time Machine removed \(removed) local snapshots; \(remaining) left.")
            return freed > 0 ? message + " " + String(localized: "\(ByteFormat.string(freed)) more is free now.") : message
        case .refused(let reason): return reason
        case .needsAdministrator:
            return String(localized: "macOS needs an administrator to thin local snapshots on this Mac. Time Machine still thins them by itself when space runs low.")
        case .failed: return String(localized: "Time Machine couldn't thin its local snapshots.")
        }
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State) {
        categories = PreviewFixtures.junkCategories
        reports = PreviewFixtures.junkReports
        // Without Full Disk Access Mail's downloads can't be listed, and a row says so instead.
        if FullDiskAccess.shared.status == .notGranted {
            categories.removeAll { $0.kind == .mailDownloads }
            reports.append(PreviewFixtures.mailDownloadsNoAccess)
        }
        selection = Set(categories.flatMap { $0.items.filter(\.selectedByDefault).map(\.url) })
        hasScanned = state != .intro
        isScanning = state == .working
        progress = 0.62
        currentItem = "com.figma.Desktop"
        counts = (1_284, 2_071)
        if state == .done {
            lastCleanedSize = 6_480_000_000
            lastRemovedCount = 214
            lastFailures = PreviewFixtures.skipped
            lastMessage = String(localized: "Moved to Trash:") + " " + String(localized: "\(214) items") + " (\(ByteFormat.string(6_480_000_000)))."
                + (Cleaner.skipSummary(lastFailures).map { " " + $0 } ?? "")
        }
    }
    #endif
}

/// Thread-safe counter for progress callbacks that run off the main actor.
final class ProgressCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }
}
