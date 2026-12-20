import Foundation
import Observation

/// Top-level ~/Downloads items not used for a while. Nothing starts selected; removal goes to the Trash.
@MainActor @Observable
final class OldDownloadsModel {
    /// The age chips, without "Any": everything in Downloads is not a useful list.
    static let ageOptions: [LargeFilesModel.Age] = [.month, .quarter, .halfYear, .year]

    var age: LargeFilesModel.Age = .quarter
    var sort: LargeFilesModel.Sort = .size
    var selection: Set<URL> = []
    private(set) var items: [OldDownload] = []
    private(set) var isScanning = false
    private(set) var hasScanned = false
    /// The Downloads folder could not be listed (macOS asks for access the first time).
    private(set) var isUnreadable = false
    private(set) var scannedCount = 0
    private(set) var currentItem: String?
    var lastMessage: String?
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    @ObservationIgnored var scanner = OldDownloadsScanner()
    private(set) var lastSession: UUID?
    /// Space the last removal moved to the Trash, while its outcome is on screen; nil once dismissed. Display only.
    private(set) var lastRemoved: Int64?
    /// How many items the last removal moved to the Trash, for its done screen.
    private(set) var lastRemovedCount = 0
    /// What the last removal skipped, for its done screen and Details list. Display only.
    private(set) var lastFailures: [Cleaner.Failure] = []

    /// Leaves the outcome of the last removal for the list again.
    func dismissCompletion() { lastRemoved = nil }

    var visibleItems: [OldDownload] {
        let cutoff = Date.now.addingTimeInterval(-Double(age.rawValue) * 86_400)
        let filtered = items.filter { $0.lastUse <= cutoff }
        return switch sort {
        case .size: filtered.sorted { $0.size > $1.size }
        case .modified: filtered.sorted { $0.lastUse < $1.lastUse }
        case .name: filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    var selectedVisibleItems: [OldDownload] { visibleItems.filter { selection.contains($0.url) } }
    var selectedVisibleSize: Int64 { selectedVisibleItems.reduce(0) { $0 + $1.size } }

    func toggle(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    func applyExclusions(_ exclusions: Exclusions) {
        items.removeAll { exclusions.excludes($0.url) || exclusions.hasExcludedItems(inside: $0.url) }
        selection = selection.filter { !exclusions.excludes($0) && !exclusions.hasExcludedItems(inside: $0) }
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        scannedCount = 0
        lastRemoved = nil
        lastFailures = []
        currentItem = nil
        lastMessage = nil
        isReviewExpired = false
        lastSession = nil
        var scanner = scanner
        scanner.exclusions = .saved
        let found = await Task.detached { [weak self] in
            scanner.scan { count, name in
                Task { @MainActor in
                    self?.scannedCount = count
                    self?.currentItem = name
                }
            }
        }.value
        isUnreadable = found == nil
        items = found ?? []
        // Downloads are the user's own files: never pre-selected.
        selection = []
        plan = CleanupPlan(requests: items.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .userFile)
        isScanning = false
        hasScanned = true
    }

    func trashSelected() async {
        let targets = selectedVisibleItems
        guard !targets.isEmpty, let plan, reviewIsCurrent() else { return }
        let urls = targets.map(\.url)
        let sizes = Dictionary(targets.map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
        let session = ActivitySession(module: .largeFiles)
        let outcome = await Task.detached {
            Cleaner.remove(urls, reviewedIn: plan, permanently: false, sizes: sizes, session: session)
        }.value

        let removed = Set(outcome.removed)
        let freed = targets.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
        items.removeAll { removed.contains($0.url) }
        selection.subtract(removed)
        lastMessage = Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Moved to Trash:"))
        if !removed.isEmpty { lastRemoved = freed }
        lastRemovedCount = removed.count
        lastFailures = outcome.failures
        lastSession = session.id
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State) {
        items = PreviewFixtures.oldDownloads
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        scannedCount = 27
        currentItem = "Xcode_26.1.xip"
        selection = []
        if state == .done { lastRemoved = 7_400_000_000; lastRemovedCount = 1 }
    }
    #endif
}
