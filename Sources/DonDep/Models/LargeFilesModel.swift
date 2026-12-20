import Foundation
import Observation

@MainActor @Observable
final class LargeFilesModel {
    enum Age: Int, CaseIterable, Identifiable {
        case any = 0, month = 30, quarter = 90, halfYear = 180, year = 365

        var id: Self { self }

        var title: String {
            switch self {
            case .any: String(localized: "Any")
            case .month: String(localized: "1 mo")
            case .quarter: String(localized: "3 mo")
            case .halfYear: String(localized: "6 mo")
            case .year: String(localized: "1 yr")
            }
        }

        /// Spelled out, for sentences: "3 months".
        var span: String {
            switch self {
            case .any: String(localized: "Any")
            case .month: String(localized: "1 month")
            case .quarter: String(localized: "3 months")
            case .halfYear: String(localized: "6 months")
            case .year: String(localized: "1 year")
            }
        }
    }

    enum Sort: String, CaseIterable, Identifiable {
        case size = "Size", modified = "Date", name = "Name"
        var id: Self { self }

        var title: String {
            switch self {
            case .size: String(localized: "Size")
            case .modified: String(localized: "Date")
            case .name: String(localized: "Name")
            }
        }
    }

    /// The views of the module, picked at the top.
    enum Section: String, CaseIterable, Identifiable {
        case largeAndOld, downloads, installers, backups, models, cloud
        var id: Self { self }

        var title: String {
            switch self {
            case .largeAndOld: String(localized: "Large & Old")
            case .downloads: String(localized: "Old Downloads")
            case .installers: String(localized: "Installers")
            case .backups: String(localized: "iOS Backups")
            case .models: String(localized: "AI Models")
            case .cloud: String(localized: "Cloud")
            }
        }
    }

    /// Size thresholds in megabytes. Scans use the smallest, so filtering never rescans.
    static let sizeOptions: [Int64] = [1, 10, 100, 1_000]

    var section: Section = .largeAndOld
    let downloads = OldDownloadsModel()
    let installers = InstallersModel()
    let backups = DeviceBackupsModel()
    let models = LocalModelsModel()
    let cloud = CloudFilesModel()
    var minimumSizeMB: Int64 = 100
    var age: Age = .quarter
    /// Not opened (nor added to its folder) for this long; `.any` turns the filter off.
    var lastOpened: Age = .any
    /// Only files of this kind; nil for every kind.
    var kind: FileKind? = nil
    var sort: Sort = .size
    var selection: Set<URL> = []
    private(set) var files: [LargeFile] = []
    private(set) var isScanning = false
    private(set) var hasScanned = false
    private(set) var scannedCount = 0
    private(set) var currentFolder: String?
    var lastMessage: String?
    /// What the last removal skipped, for the Details list under `lastMessage`.
    private(set) var lastFailures: [Cleaner.Failure] = []
    /// Set when removal was asked for after the review expired; the footer then offers to scan again.
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    /// The folder scanned; tests use a temporary one.
    @ObservationIgnored var root = FileFacts.userHome
    /// Activity session of the last removal, for Undo.
    private(set) var lastSession: UUID?
    /// Space the last removal moved to the Trash, while its outcome is on screen; nil once dismissed. Display only.
    private(set) var lastRemoved: Int64?
    /// How many items the last removal moved to the Trash, for its done screen.
    private(set) var lastRemovedCount = 0

    /// Leaves the outcome of the last removal for the list again.
    func dismissCompletion() { lastRemoved = nil }

    var visibleFiles: [LargeFile] {
        let now = Date.now
        let filtered = files.filter { matches($0, now: now) }
        return switch sort {
        case .size: filtered.sorted { $0.size > $1.size }
        case .modified: filtered.sorted { $0.modified < $1.modified }
        case .name: filtered.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// Whether a file passes every filter: size, unchanged for `age`, not opened for `lastOpened` and `kind`.
    func matches(_ file: LargeFile, now: Date = .now) -> Bool {
        let cutoff = now.addingTimeInterval(-Double(age.rawValue) * 86_400)
        return file.size >= minimumSizeMB * 1_000_000 && (age == .any || file.modified <= cutoff)
            && (lastOpened == .any || file.dates.isUnused(forDays: lastOpened.rawValue, now: now)) && (kind == nil || file.kind == kind)
    }

    /// The filters in use, as Smart Scan describes its result: "over 100 MB · unchanged for 3 months".
    var filterSummary: String {
        [String(localized: "over \(ByteFormat.threshold(minimumSizeMB * 1_000_000))"),
         age == .any ? nil : String(localized: "unchanged for \(age.span)"),
         lastOpened == .any ? nil : String(localized: "not opened for \(lastOpened.span)"),
         kind?.title].compactMap { $0 }.joined(separator: " · ")
    }

    var selectedVisibleFiles: [LargeFile] { visibleFiles.filter { selection.contains($0.url) } }
    var selectedVisibleSize: Int64 { selectedVisibleFiles.reduce(0) { $0 + $1.size } }

    func toggle(_ url: URL) {
        if selection.contains(url) { selection.remove(url) } else { selection.insert(url) }
    }

    /// False, showing the expired notice, once the review is too old to remove from.
    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    /// Drops files now on the ignore list.
    func applyExclusions(_ exclusions: Exclusions) {
        files.removeAll { exclusions.excludes($0.url) }
        selection = selection.filter { !exclusions.excludes($0) }
        downloads.applyExclusions(exclusions)
        installers.applyExclusions(exclusions)
        backups.applyExclusions(exclusions)
        models.applyExclusions(exclusions)
        cloud.applyExclusions(exclusions)
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        scannedCount = 0
        lastRemoved = nil
        currentFolder = nil
        lastMessage = nil
        lastFailures = []
        isReviewExpired = false
        lastSession = nil
        let scanner = LargeFileScanner(root: root, minimumSize: (Self.sizeOptions.first ?? 1) * 1_000_000)
        files = await Task.detached { [weak self] in
            scanner.scan { count, folder in
                Task { @MainActor in
                    self?.scannedCount = count
                    self?.currentFolder = folder
                }
            }
        }.value
        // User content always starts unselected.
        selection = []
        plan = CleanupPlan(requests: files.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .userFile)
        isScanning = false
        hasScanned = true
    }

    func trashSelected() async {
        let targets = selectedVisibleFiles
        guard !targets.isEmpty, let plan, reviewIsCurrent() else { return }
        let urls = targets.map(\.url)
        let sizes = Dictionary(targets.map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
        let session = ActivitySession(module: .largeFiles)
        let outcome = await Task.detached {
            Cleaner.remove(urls, reviewedIn: plan, permanently: false, sizes: sizes, session: session)
        }.value

        let removed = Set(outcome.removed)
        let freed = targets.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
        files.removeAll { removed.contains($0.url) }
        selection.subtract(removed)
        lastMessage = Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Moved to Trash:"))
        if !removed.isEmpty { lastRemoved = freed }
        lastRemovedCount = removed.count
        lastFailures = outcome.failures
        lastSession = session.id
    }

    #if DEBUG
    /// `variant` picks the section: "downloads", "installers", "backups", "noaccess" (backups without Full Disk Access),
    /// "models" or "cloud".
    func applyPreview(_ state: PreviewLaunch.State, variant: String? = nil) {
        switch variant {
        case "downloads": section = .downloads
        case "installers": section = .installers
        case "backups", "noaccess": section = .backups
        case "models": section = .models
        case "cloud": section = .cloud
        default: section = .largeAndOld
        }
        downloads.applyPreview(state)
        installers.applyPreview(state)
        backups.applyPreview(state, noAccess: variant == "noaccess")
        models.applyPreview(state)
        cloud.applyPreview(state)
        files = PreviewFixtures.largeFiles
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        scannedCount = 48_000
        currentFolder = "~/Movies/Final Cut Projects"
        if let first = files.first { selection = [first.url] }
        if state == .done {
            lastRemoved = 8_900_000_000
            lastRemovedCount = 1
            lastMessage = String(localized: "Moved to Trash:") + " " + String(localized: "\(1) items") + " (\(ByteFormat.string(8_900_000_000)))."
        }
    }
    #endif
}
