import Foundation
import Observation

/// Cloud: big files of iCloud Drive and cloud storage folders that are downloaded on this Mac. Removing a download keeps
/// the file in the cloud; nothing starts selected, and files that aren't safely in the cloud can't be selected.
@MainActor @Observable
final class CloudFilesModel {
    var minimumSizeMB: Int64 = 100
    /// Not opened for at least this long.
    var age: LargeFilesModel.Age = .any
    var sort: LargeFilesModel.Sort = .size
    var selection: Set<URL> = []
    private(set) var files: [CloudFile] = []
    /// The folders looked through, by provider, for the empty state.
    private(set) var roots: [CloudRoot] = []
    private(set) var isScanning = false
    private(set) var isEvicting = false
    private(set) var hasScanned = false
    private(set) var scannedCount = 0
    private(set) var currentFolder: String?
    var lastMessage: String?
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    /// Finds the files; tests replace it, and the folders it reads, to stay off the real cloud folders.
    @ObservationIgnored var scanner: (_ minimumSize: Int64) -> CloudFileScanner = { CloudFileScanner(minimumSize: $0) }
    /// Evicts each file; tests replace it so nothing real is evicted.
    @ObservationIgnored var evict: CloudEviction.Evict = CloudEviction.system
    @ObservationIgnored var isEvicted: @Sendable (String) -> Bool = CloudEviction.isPlaceholder
    @ObservationIgnored var readStatus: @Sendable (URL) -> CloudStatus? = CloudStatus.read
    @ObservationIgnored var openPaths: @Sendable (String) -> [String] = RunningTools.openPaths
    @ObservationIgnored var log: ActivityLog = .shared
    private(set) var lastSession: UUID?
    /// Space the last eviction freed on this Mac, while its outcome is on screen; nil once dismissed. Display only.
    private(set) var lastRemoved: Int64?
    private(set) var lastRemovedCount = 0
    private(set) var lastFailures: [Cleaner.Failure] = []

    func dismissCompletion() { lastRemoved = nil }

    var visibleFiles: [CloudFile] {
        let minimum = minimumSizeMB * 1_000_000
        let cutoff = Date.now.addingTimeInterval(-Double(age.rawValue) * 86_400)
        // A file never opened (or whose last use is unknown) counts as old.
        let filtered = files.filter { $0.size >= minimum && (age == .any || ($0.lastOpened ?? .distantPast) <= cutoff) }
        return switch sort {
        case .size: filtered.sorted { $0.size > $1.size }
        case .modified: filtered.sorted { ($0.lastOpened ?? .distantPast) < ($1.lastOpened ?? .distantPast) }
        case .name: filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    var selectedVisibleFiles: [CloudFile] { visibleFiles.filter { selection.contains($0.url) } }
    var selectedVisibleSize: Int64 { selectedVisibleFiles.reduce(0) { $0 + $1.size } }
    var totalVisibleSize: Int64 { visibleFiles.reduce(0) { $0 + $1.size } }

    func toggle(_ url: URL) {
        guard files.contains(where: { $0.url == url && $0.held == nil }) else { return }
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    func selectAllVisible() { selection.formUnion(visibleFiles.filter { $0.held == nil }.map(\.url)) }

    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    func applyExclusions(_ exclusions: Exclusions) {
        files.removeAll { exclusions.excludes($0.url) }
        selection = selection.filter { !exclusions.excludes($0) }
    }

    func scan() async {
        guard !isScanning, !isEvicting else { return }
        isScanning = true
        scannedCount = 0
        lastRemoved = nil
        lastFailures = []
        currentFolder = nil
        lastMessage = nil
        isReviewExpired = false
        lastSession = nil
        var scanner = scanner((LargeFilesModel.sizeOptions.first ?? 1) * 1_000_000)
        scanner.exclusions = .saved
        roots = scanner.roots
        files = await Task.detached { [weak self] in
            scanner.scan { count, folder in
                Task { @MainActor in
                    self?.scannedCount = count
                    self?.currentFolder = folder
                }
            }
        }.value
        // The user's own files: never pre-selected.
        selection = []
        plan = CleanupPlan(requests: files.filter { $0.held == nil }.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint, size: $0.size) },
                           scope: .cloudDownload)
        isScanning = false
        hasScanned = true
    }

    /// Removes the downloads of the selected files; each is checked again right before.
    func evictSelected() async {
        let targets = selectedVisibleFiles
        guard !targets.isEmpty, !isEvicting, let plan, reviewIsCurrent() else { return }
        isEvicting = true
        let urls = targets.map(\.url)
        let sizes = Dictionary(targets.map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
        let session = ActivitySession(module: .largeFiles, log: log)
        let (roots, evict, isEvicted, readStatus, openPaths) = (roots, evict, isEvicted, readStatus, openPaths)
        let outcome = await Task.detached {
            CloudEviction.evict(urls, reviewedIn: plan, sizes: sizes, roots: roots, session: session, readStatus: readStatus,
                                openPaths: openPaths, evict: evict, isEvicted: isEvicted)
        }.value

        let removed = Set(outcome.removed)
        let freed = targets.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
        files.removeAll { removed.contains($0.url) }
        selection.subtract(removed)
        lastMessage = Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Downloads removed:"))
        if !removed.isEmpty { lastRemoved = freed }
        lastRemovedCount = removed.count
        lastFailures = outcome.failures
        lastSession = session.id
        isEvicting = false
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State) {
        files = PreviewFixtures.cloudFiles
        roots = PreviewFixtures.cloudRoots
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        scannedCount = 18_400
        currentFolder = "iCloud Drive › Videos"
        selection = Set(files.filter { $0.held == nil }.prefix(2).map(\.url))
        if state == .done { lastRemoved = 11_300_000_000; lastRemovedCount = 2 }
    }
    #endif
}

extension CloudFilesModel {
    var phase: SectionPhase { isScanning ? .scanning : lastRemoved != nil ? .done : hasScanned ? .results : .intro }
}
