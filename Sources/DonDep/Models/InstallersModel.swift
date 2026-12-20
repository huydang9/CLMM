import Foundation
import Observation

/// Installers, disk images and unfinished downloads in Downloads, Desktop and home. Nothing starts selected, a mounted
/// image or a download its browser may still be writing can't be selected, and removal goes to the Trash.
@MainActor @Observable
final class InstallersModel {
    var sort: LargeFilesModel.Sort = .size
    private(set) var selection: Set<URL> = []
    private(set) var items: [InstallerItem] = []
    /// `DiskImages.key` of every attached image, as of the last scan or removal; nil when hdiutil couldn't say.
    private(set) var attached: Set<String>? = []
    /// Running apps' bundle IDs, lowercased, as of the last scan or removal.
    private(set) var runningBundleIDs: Set<String> = []
    /// Folders that exist but couldn't be listed.
    private(set) var unreadable: [URL] = []
    private(set) var isScanning = false
    private(set) var hasScanned = false
    private(set) var scannedCount = 0
    private(set) var currentItem: String?
    var lastMessage: String?
    private(set) var lastFailures: [Cleaner.Failure] = []
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    @ObservationIgnored var scanner = InstallerScanner()
    /// Reads the attached disk images; tests replace it so hdiutil never runs.
    @ObservationIgnored var readAttached: @Sendable () -> [AttachedDiskImage]? = { DiskImages.attached() }
    /// Running apps' bundle IDs; tests replace it.
    @ObservationIgnored var running: @MainActor () -> Set<String> = { ProcessStats.runningBundleIDs() }
    private(set) var lastSession: UUID?
    /// Space the last removal moved to the Trash, while its outcome is on screen; nil once dismissed. Display only.
    private(set) var lastRemoved: Int64?
    /// How many items the last removal moved to the Trash, for its done screen.
    private(set) var lastRemovedCount = 0

    /// Leaves the outcome of the last removal for the list again.
    func dismissCompletion() { lastRemoved = nil }

    /// Installers and disk images, in the chosen order.
    var installers: [InstallerItem] { sorted(items.filter { $0.kind != .partialDownload }) }
    /// Unfinished downloads, in the chosen order.
    var partialDownloads: [InstallerItem] { sorted(items.filter { $0.kind == .partialDownload }) }
    var visibleItems: [InstallerItem] { installers + partialDownloads }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }

    /// Selected items that can still be removed.
    var selectedItems: [InstallerItem] { visibleItems.filter { selection.contains($0.url) && hold(for: $0) == nil } }
    var selectedSize: Int64 { selectedItems.reduce(0) { $0 + $1.size } }

    func hold(for item: InstallerItem) -> InstallerHold? {
        InstallerHold.reason(for: item, attached: attached, runningBundleIDs: runningBundleIDs)
    }

    /// A held item can't be selected.
    func toggle(_ item: InstallerItem) {
        if selection.contains(item.url) { selection.remove(item.url) } else if hold(for: item) == nil { selection.insert(item.url) }
    }

    func selectAll() { selection.formUnion(visibleItems.filter { hold(for: $0) == nil }.map(\.url)) }
    func deselectAll() { selection.subtract(visibleItems.map(\.url)) }

    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    func applyExclusions(_ exclusions: Exclusions) {
        items.removeAll { exclusions.excludes($0.url) || exclusions.hasExcludedItems(inside: $0.url) }
        selection = selection.filter { !exclusions.excludes($0) && !exclusions.hasExcludedItems(inside: $0) }
    }

    private func sorted(_ items: [InstallerItem]) -> [InstallerItem] {
        switch sort {
        case .size: items.sorted { $0.size > $1.size }
        case .modified: items.sorted { $0.lastUse < $1.lastUse }
        case .name: items.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        scannedCount = 0
        currentItem = nil
        lastRemoved = nil
        lastMessage = nil
        lastFailures = []
        isReviewExpired = false
        lastSession = nil
        runningBundleIDs = running()
        var scanner = scanner
        scanner.exclusions = .saved
        let readAttached = readAttached
        let (found, images) = await Task.detached { [weak self] in
            let images = readAttached()
            let found = scanner.scan(attached: images ?? []) { count, name in
                Task { @MainActor in
                    self?.scannedCount = count
                    self?.currentItem = name
                }
            }
            return (found, images)
        }.value
        attached = images.map { Set($0.map { DiskImages.key($0.path) }) }
        items = found.items
        unreadable = found.unreadable
        // Installers are the user's own downloads: never pre-selected.
        selection = []
        plan = CleanupPlan(requests: items.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .installer,
                           allowedItems: items.map(\.url))
        isScanning = false
        hasScanned = true
    }

    func trashSelected() async {
        let targets = selectedItems
        guard !targets.isEmpty, let plan, reviewIsCurrent() else { return }
        // An image may have been mounted, or a browser opened, since the scan: check both again right before removal.
        runningBundleIDs = running()
        let running = runningBundleIDs, readAttached = readAttached, home = scanner.home
        let session = ActivitySession(module: .largeFiles)
        let (outcome, attachedNow) = await Task.detached {
            let attached = readAttached().map { Set($0.map { DiskImages.key($0.path) }) }
            var urls: [URL] = [], refused: [Cleaner.Failure] = []
            for item in targets {
                if let hold = InstallerHold.reason(for: item, attached: attached, runningBundleIDs: running) {
                    refused.append(Cleaner.Failure(url: item.url, message: hold.message))
                } else {
                    urls.append(item.url)
                }
            }
            let sizes = Dictionary(targets.map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
            var outcome = urls.isEmpty ? Cleaner.Outcome()
                : Cleaner.remove(urls, reviewedIn: plan, permanently: false, sizes: sizes, policy: RemovalPolicy(home: home),
                                 session: session)
            outcome.failures = refused + outcome.failures
            return (outcome, attached)
        }.value

        attached = attachedNow
        let removed = Set(outcome.removed)
        let freed = targets.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
        items.removeAll { removed.contains($0.url) }
        selection.subtract(removed)
        // Whatever is held now stays listed, but no longer selected.
        selection = selection.filter { url in items.first { $0.url == url }.map { hold(for: $0) == nil } ?? false }
        lastMessage = Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Moved to Trash:"))
        if !removed.isEmpty { lastRemoved = freed }
        lastRemovedCount = removed.count
        lastFailures = outcome.failures
        lastSession = session.id
    }

    #if DEBUG
    /// The preview mounts one image and runs Safari, to show how held items look.
    func applyPreview(_ state: PreviewLaunch.State) {
        items = PreviewFixtures.installers
        attached = Set(PreviewFixtures.installers.filter { $0.name.hasPrefix("Figma") }.map { DiskImages.key($0.url.path(percentEncoded: false)) })
        runningBundleIDs = ["com.apple.safari"]
        unreadable = []
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        scannedCount = 64
        currentItem = "Docker.dmg"
        selection = []
        if state == .done { lastRemoved = 7_400_000_000; lastRemovedCount = 1 }
    }
    #endif
}
