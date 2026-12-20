import AppKit
import CoreServices
import Observation
import SwiftUI

@MainActor @Observable
final class SpaceModel {
    /// Folders from the scanned root to the one on screen.
    private(set) var trail: [URL] = []
    private(set) var nodes: [SpaceNode] = []
    /// Placeholders inside the folder on screen: only in the cloud, so not in its size.
    private(set) var cloudOnly = CloudOnly()
    /// Free space on the scanned folder's disk, as Finder words it.
    private(set) var disk: DiskSpace?
    private(set) var isScanning = false
    /// A folder too small to be kept by the index is being measured on its own.
    private(set) var isMeasuring = false
    /// Folders that changed while Space Map was open are being measured again.
    private(set) var isUpdating = false
    private(set) var scanned: (items: Int, bytes: Int64, folder: String?) = (0, 0, nil)
    /// Items on screen that pass the removal checks; others show why not.
    private(set) var removable: Set<URL> = []
    private(set) var isRemoving = false
    /// True while moving into a folder, false while moving out; drives the zoom direction.
    private(set) var isGoingDeeper = true
    var selection: Set<URL> = []
    var lastMessage: String?
    /// What the last removal skipped, for the Details list under `lastMessage`.
    private(set) var lastFailures: [Cleaner.Failure] = []
    /// Set when removal was asked for more than 10 minutes after this level was checked; the footer then offers to
    /// check it again.
    private(set) var isReviewExpired = false
    /// Activity session of the last removal, for Undo.
    private(set) var lastSession: UUID?
    /// Space the last removal moved to the Trash, while its outcome is on screen; nil once dismissed. Display only.
    private(set) var lastRemoved: Int64?
    /// How many items the last removal moved to the Trash, for its done screen.
    private(set) var lastRemovedCount = 0

    /// Leaves the outcome of the last removal for the list again.
    func dismissCompletion() { lastRemoved = nil }

    /// Why each item on screen may not be removed, for the lock's tooltip and for taps on it.
    private(set) var refusals: [URL: RemovalPolicy.Refusal] = [:]
    /// The level's items are still being checked; taps on them wait for the result instead of being lost.
    private(set) var isChecking = false
    @ObservationIgnored private var pendingToggles: [URL] = []
    @ObservationIgnored private var index: SpaceIndex?
    /// Counts every change to `index`, so a live update measured from an older copy is set aside, not applied.
    @ObservationIgnored private var indexGeneration = 0
    @ObservationIgnored private var cloudRoots: [String] = []
    @ObservationIgnored private var reviewed: [URL: Fingerprint] = [:]
    @ObservationIgnored private var plan: CleanupPlan?
    @ObservationIgnored private var loadID = 0

    var current: URL? { trail.last }
    var hasScanned: Bool { !trail.isEmpty }
    var totalSize: Int64 { nodes.reduce(0) { $0 + $1.size } }
    var selectedNodes: [SpaceNode] { nodes.filter { $0.url.map(selection.contains) ?? false } }
    var selectedSize: Int64 { selectedNodes.reduce(0) { $0 + $1.size } }
    /// Something on screen is in iCloud Drive or a cloud storage folder, so the map shows what its marks mean.
    var showsCloudLegend: Bool { !cloudOnly.isEmpty || nodes.contains { $0.cloudMark != nil } }

    func scan(root: URL = FileFacts.userHome) async {
        guard !isScanning else { return }
        isScanning = true
        scanned = (0, 0, nil)
        lastRemoved = nil
        lastMessage = nil
        lastFailures = []
        lastSession = nil
        stopWatching()
        // Changes made while the walk runs are replayed once watching starts, from this moment on.
        let startedAt = FolderWatcher.now
        let roots = CloudRoot.all().map(\.path)
        let built = await Task.detached { [weak self] in
            SpaceIndex.build(root: root, cloudRoots: roots) { items, bytes, folder in
                Task { @MainActor in self?.scanned = (items, bytes, folder) }
            }
        }.value
        index = built
        indexGeneration += 1
        cloudRoots = roots
        live = LiveState(resumeFrom: startedAt)
        trail = [root]
        isGoingDeeper = true
        await show(root)
        withAnimation(.screen) { isScanning = false }
        await refreshDisk()
        if isVisible { startWatching() }
    }

    func open(_ node: SpaceNode) async {
        guard node.canOpen, let url = node.url, !isMeasuring, !isScanning else { return }
        isGoingDeeper = true
        withAnimation(.screen) { trail.append(url) }
        await show(url)
    }

    func goBack(to position: Int) async {
        guard trail.indices.contains(position), position < trail.count - 1, !isMeasuring else { return }
        isGoingDeeper = false
        withAnimation(.screen) { trail = Array(trail.prefix(position + 1)) }
        await show(trail[position])
    }

    func chooseFolder() async {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = FileFacts.userHome
        panel.prompt = String(localized: "Scan")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let resolved = FileFacts.realPath(url.path(percentEncoded: false)).map { URL(filePath: $0, directoryHint: .isDirectory) }
        await scan(root: resolved ?? url)
    }

    func toggle(_ node: SpaceNode) {
        guard let url = node.url else {
            lastMessage = String(localized: "These are the smallest items here, grouped together. They’re listed by size on the left.")
            return
        }
        if isChecking {
            pendingToggles.append(url)
            return
        }
        guard removable.contains(url) else {
            let reason = refusals[url]?.description ?? String(localized: "It can’t be removed.")
            lastMessage = String(localized: "\(node.name) can’t be removed: \(reason)")
            return
        }
        lastMessage = nil
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    /// False, showing the expired notice, once the check of this level is too old to remove from.
    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    /// Checks the level on screen again after its review expired. The selection survives only if nothing on the level
    /// changed (same digest); otherwise the user picks again from what is there now.
    func recheck() async {
        guard let current, !isMeasuring, !isScanning, !isRemoving else { return }
        let kept = selection
        let before = plan?.digest
        await show(current)
        guard current == self.current else { return }
        if plan?.digest == before {
            selection = kept.intersection(removable)
        } else {
            lastMessage = String(localized: "Some items here changed since you looked. Select what to remove again.")
        }
    }

    func removeSelected() async {
        let targets = selectedNodes
        guard !targets.isEmpty, !isRemoving, let plan, reviewIsCurrent() else { return }
        isRemoving = true
        let urls = targets.compactMap(\.url)
        let sizes = Dictionary(targets.compactMap { node in node.url.map { ($0, node.size) } }, uniquingKeysWith: { first, _ in first })
        let session = ActivitySession(module: .spaceMap)
        let outcome = await Task.detached {
            Cleaner.remove(urls, reviewedIn: plan, permanently: false, sizes: sizes, session: session)
        }.value

        let removed = Set(outcome.removed)
        let freed = targets.filter { $0.url.map(removed.contains) ?? false }.reduce(0) { $0 + $1.size }
        index?.remove(removed, freed: freed, trail: trail)
        indexGeneration += 1
        // The index already knows: the events of these moves (their folders, and the Trash they went to) are not news.
        let until = Date.now.addingTimeInterval(Self.ownChangeWindow)
        for entry in outcome.entries {
            live.ownChanges[(entry.originalPath as NSString).deletingLastPathComponent] = until
            if let trash = entry.trashPath { live.ownChanges[(trash as NSString).deletingLastPathComponent] = until }
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
            nodes.removeAll { $0.url.map(removed.contains) ?? false }
            selection.subtract(removed)
        }
        lastMessage = Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Moved to Trash:"))
        if !removed.isEmpty { lastRemoved = freed }
        lastRemovedCount = removed.count
        lastFailures = outcome.failures
        lastSession = session.id
        isRemoving = false
        await refreshDisk()
    }

    /// Marks items now on the ignore list in place, so the sizes still add up, and checks again what may be removed.
    func applyExclusions(_ exclusions: Exclusions) {
        index?.applyExclusions(exclusions)
        indexGeneration += 1
        for position in nodes.indices {
            nodes[position].isIgnored = nodes[position].url.map(exclusions.excludes) ?? false
        }
        let blocked = { (url: URL) in exclusions.excludes(url) || exclusions.hasExcludedItems(inside: url) }
        selection = selection.filter { !blocked($0) }
        removable = removable.filter { !blocked($0) }
        Task { await checkRemovable() }
    }

    private func show(_ directory: URL) async {
        loadID += 1
        let id = loadID
        selection = []
        isReviewExpired = false
        plan = nil
        if let cached = index?.nodes(for: directory) {
            withAnimation(.screen) {
                nodes = cached
                cloudOnly = index?.cloudOnly[SpaceIndex.key(directory)] ?? CloudOnly()
            }
        } else {
            isMeasuring = true
            withAnimation(.screen) { nodes = [] }
            let measured = await SpaceScanner.level(of: directory, cloudRoots: cloudRoots) { _, _ in }
            guard loadID == id else { return }
            withAnimation(.screen) {
                nodes = measured.nodes
                cloudOnly = measured.cloudOnly
                isMeasuring = false
            }
        }
        await checkRemovable()
    }

    /// Checks what may be removed once per level, and remembers each item as reviewed now.
    private func checkRemovable() async {
        let id = loadID
        let candidates = nodes.compactMap(\.url)
        removable = []
        refusals = [:]
        pendingToggles = []
        isChecking = true
        let results = await Task.detached {
            let policy = RemovalPolicy()
            return candidates.map { url -> (URL, Fingerprint?, RemovalPolicy.Refusal?) in
                guard let facts = Fingerprint(url: url) else { return (url, nil, .missing) }
                return (url, facts, policy.check(url, scope: .userFile, reviewed: facts))
            }
        }.value
        guard loadID == id else { return }
        let checked = results.compactMap { url, facts, refusal in refusal == nil ? facts.map { (url, $0) } : nil }
        reviewed = Dictionary(checked, uniquingKeysWith: { first, _ in first })
        removable = Set(reviewed.keys)
        refusals = Dictionary(results.compactMap { url, _, refusal in refusal.map { (url, $0) } }, uniquingKeysWith: { first, _ in first })
        plan = CleanupPlan(requests: checked.map { Cleaner.Request(url: $0.0, reviewed: $0.1) }, scope: .userFile)
        isChecking = false
        // Taps made while checking are applied now, in order.
        let pending = pendingToggles
        pendingToggles = []
        for url in pending {
            if let node = nodes.first(where: { $0.url == url }) { toggle(node) }
        }
    }

    private func refreshDisk() async {
        let volume = trail.first ?? FileFacts.userHome
        disk = await Task.detached { DiskSpace.read(volume) }.value
    }

    // MARK: Live updates

    /// What the FSEvents stream has reported and not yet applied.
    private struct LiveState {
        /// Where a new stream picks up, so nothing that changed while Space Map was away is missed.
        var resumeFrom: FSEventStreamEventId?
        var pending: [SpaceChange] = []
        var firstPending: Date?
        /// Folders this model's own removal just changed, until when their events are dropped.
        var ownChanges: [String: Date] = [:]
        /// Events were lost or the scanned folder itself moved: only a new scan can tell what is there.
        var isOutdated = false
    }

    /// Changes are applied once events stop for this long, or at the latest `longestWait` after the first.
    static let quietPeriod: Duration = .milliseconds(1_500)
    static let longestWait: TimeInterval = 6
    /// At most this many changed folders are measured in one pass; the rest follow in the next.
    static let foldersPerPass = 32
    /// How long the events of Space Map's own removals are dropped.
    static let ownChangeWindow: TimeInterval = 10

    @ObservationIgnored private var live = LiveState()
    @ObservationIgnored private var watcher: FolderWatcher?
    @ObservationIgnored private var debounce: Task<Void, Never>?
    @ObservationIgnored private var isVisible = false

    /// The view came on screen: watch the scanned folder from where watching last stopped.
    func viewAppeared() {
        isVisible = true
        startWatching()
    }

    /// The view went away: stop watching; what changes meanwhile is replayed when it comes back.
    func viewDisappeared() {
        isVisible = false
        stopWatching()
    }

    private func startWatching() {
        guard watcher == nil, index != nil, !live.isOutdated, let root = trail.first else { return }
        let watcher = FolderWatcher(root: SpaceIndex.key(root)) { [weak self] batch in
            Task { @MainActor in self?.receive(batch) }
        }
        guard watcher.start(since: live.resumeFrom) else { return }
        self.watcher = watcher
        if !live.pending.isEmpty { scheduleUpdate() }
    }

    private func stopWatching() {
        debounce?.cancel()
        debounce = nil
        if let watcher { live.resumeFrom = watcher.stop() }
        watcher = nil
    }

    private func receive(_ batch: FolderWatcher.Batch) {
        guard watcher != nil, !live.isOutdated else { return }
        if batch.isIncomplete || batch.rootChanged {
            markOutdated()
            return
        }
        live.pending += batch.changes
        if live.firstPending == nil { live.firstPending = .now }
        scheduleUpdate()
    }

    private func markOutdated() {
        live.isOutdated = true
        live.pending = []
        stopWatching()
        lastMessage = String(localized: "Many things changed here at once. Scan again to see them.")
    }

    private func scheduleUpdate() {
        debounce?.cancel()
        let waited = live.firstPending.map { Date.now.timeIntervalSince($0) } ?? 0
        let delay: Duration = waited >= Self.longestWait ? .zero : Self.quietPeriod
        debounce = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.applyPending()
        }
    }

    /// Measures the changed folders again off the main thread and shows the result in place: the same folder, zoom and
    /// style, and the selection minus anything that changed.
    private func applyPending() async {
        guard watcher != nil, !live.pending.isEmpty, let base = index, let root = trail.first else { return }
        // Not while the index is being changed some other way; this pass comes back afterwards.
        guard !isScanning, !isRemoving, !isMeasuring, !isUpdating, !isChecking else {
            scheduleUpdate()
            return
        }
        let now = Date.now
        live.ownChanges = live.ownChanges.filter { $0.value > now }
        let own = live.ownChanges
        var changes = SpaceIndex.changes(in: live.pending, root: SpaceIndex.key(root)).filter { own[$0.path] == nil }
        live.pending = Array(changes.dropFirst(Self.foldersPerPass))
        live.firstPending = live.pending.isEmpty ? nil : now
        changes = Array(changes.prefix(Self.foldersPerPass))
        guard !changes.isEmpty else { return }

        isUpdating = true
        let generation = indexGeneration
        let (updated, refresh) = await Task.detached {
            var copy = base
            let refresh = copy.refresh(changes)
            return (copy, refresh)
        }.value
        isUpdating = false
        guard generation == indexGeneration else {
            // Scanned again, removed or ignored meanwhile: measure these again against the new index.
            live.pending += changes
            scheduleUpdate()
            return
        }
        if refresh.needsFullScan {
            markOutdated()
            return
        }
        index = updated
        indexGeneration += 1
        if let current {
            let key = SpaceIndex.key(current)
            if refresh.folders.contains(where: { key.isDescendant(orSameAs: $0) || $0.isStrictDescendant(of: key) }) { await reload() }
        }
        await refreshDisk()
        if !live.pending.isEmpty { scheduleUpdate() }
    }

    /// Shows the folder on screen again from the updated index, without moving: back up to the deepest folder of the
    /// trail that still exists. An item stays selected only if it is still exactly what was checked.
    private func reload() async {
        var kept = trail
        while kept.count > 1, let last = kept.last, !JunkScanner.isRealFolder(SpaceIndex.key(last)) { kept.removeLast() }
        if kept.count < trail.count, let last = kept.last {
            isGoingDeeper = false
            withAnimation(.screen) { trail = kept }
            await show(last)
            return
        }
        guard let current else { return }
        loadID += 1
        let id = loadID
        let selected = selection, before = reviewed
        let level: SpaceLevel
        if let cached = index?.nodes(for: current) {
            level = SpaceLevel(nodes: cached, cloudOnly: index?.cloudOnly[SpaceIndex.key(current)] ?? CloudOnly())
        } else {
            level = await SpaceScanner.level(of: current, cloudRoots: cloudRoots) { _, _ in }
            guard loadID == id else { return }
        }
        withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) {
            nodes = level.nodes
            cloudOnly = level.cloudOnly
        }
        await checkRemovable()
        guard loadID == id else { return }
        let still = selected.filter { removable.contains($0) && before[$0] == reviewed[$0] }
        if still.count < selected.count {
            lastMessage = String(localized: "Some items here changed since you looked. Select what to remove again.")
        }
        selection = still
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State) {
        guard state != .intro else { return }
        // The sample folder, not the real home: its name is the account's.
        trail = [FileFacts.userHome.appending(path: "DonDep Preview")]
        nodes = PreviewFixtures.spaceNodes
        cloudOnly = PreviewFixtures.spaceCloudOnly
        disk = PreviewFixtures.disk
        isScanning = state == .working
        scanned = (412_000, 96_400_000_000, "~/Library/Developer/Xcode/DerivedData")
        let standard: Set<String> = ["Library", "Movies", "Downloads", "Documents", "Pictures", "Music", "Desktop"]
        removable = Set(nodes.filter { !standard.contains($0.name) }.compactMap(\.url))
        selection = Set(nodes.filter { $0.name == "Old Projects" || $0.name.hasSuffix(".mov") }.compactMap(\.url))
        if state == .done { lastRemoved = 7_700_000_000; lastRemovedCount = 2 }
    }
    #endif
}
