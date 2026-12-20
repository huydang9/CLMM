import Foundation
import Observation

@MainActor @Observable
final class DuplicatesModel {
    /// The views of the module, picked at the top.
    enum Section: String, CaseIterable, Identifiable {
        case files, photos
        var id: Self { self }

        var title: String {
            switch self {
            case .files: String(localized: "Files")
            case .photos: String(localized: "Photos Library")
            }
        }
    }

    /// Size thresholds in megabytes. Scans use the smallest, so filtering never rescans.
    static let sizeOptions: [Int64] = [1, 10, 100, 1_000]
    private static let rootsKey = "DuplicatesFolders"

    var section: Section = .files
    /// Duplicates in the Photos library, scanned only when asked.
    let photos: PhotoDuplicatesModel
    /// Folders to look in; saved between launches.
    private(set) var roots: [URL]
    var minimumSizeMB: Int64 = 1
    /// Only groups of this kind are shown; nil shows every kind.
    var kind: DuplicateKind?
    private(set) var groups: [DuplicateGroup] = []
    /// Copies chosen for removal. Never holds a group's kept copy or a copy that can't be removed.
    private(set) var selection: Set<URL> = []
    var focusedGroupID: DuplicateGroup.ID?
    private(set) var isScanning = false
    private(set) var isRemoving = false
    private(set) var hasScanned = false
    private(set) var progress = DuplicateFinder.Progress()
    /// 0...1 while removing.
    private(set) var removalProgress = 0.0
    private(set) var lastFreed: Int64?
    /// How many copies the last removal moved to the Trash, for its done screen.
    private(set) var lastRemovedCount = 0
    /// What the last removal skipped, for its done screen and Details list. Display only.
    private(set) var lastFailures: [Cleaner.Failure] = []
    /// Activity session of the last removal, for Undo.
    private(set) var lastSession: UUID?
    var lastMessage: String?
    /// Set when removal was asked for after the review expired; the footer then offers to scan again.
    private(set) var isReviewExpired = false

    @ObservationIgnored private var plan: CleanupPlan?
    @ObservationIgnored private var cancellation: DuplicateFinder.Cancellation?
    @ObservationIgnored private var scanTask: Task<[DuplicateGroup], Never>?
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let home: URL
    /// Digests read by earlier scans in this session, so scanning again reads only files that changed.
    @ObservationIgnored let hashCache: DuplicateHashCache?
    /// IDs of `groups`, so a group handed on twice is listed once.
    @ObservationIgnored private var groupIDs: Set<DuplicateGroup.ID> = []

    /// `defaults` nil keeps the folders in memory only (previews, tests). Tests pass a fake `photoLibrary`.
    init(defaults: UserDefaults? = .standard, home: URL = FileFacts.userHome, roots: [URL]? = nil,
         photoLibrary: any PhotoLibrary = SystemPhotoLibrary(), hashCache: DuplicateHashCache? = DuplicateHashCache()) {
        self.defaults = defaults
        self.home = home
        self.hashCache = hashCache
        photos = PhotoDuplicatesModel(library: photoLibrary)
        let saved = defaults?.stringArray(forKey: Self.rootsKey)?.map { URL(filePath: $0, directoryHint: .isDirectory) }
        self.roots = roots ?? saved ?? DuplicateFinder.defaultRoots
    }

    // MARK: Folders

    var isUsingDefaultRoots: Bool { roots.map(\.standardizedFileURL) == DuplicateFinder.defaultRoots.map(\.standardizedFileURL) }

    /// Adds folders that can be scanned, or explains why not.
    func addRoots(_ urls: [URL]) {
        let chosen = urls.map { url in
            let path = url.path(percentEncoded: false)
            return URL(filePath: FileFacts.realPath(path) ?? path, directoryHint: .isDirectory)
        }
        let usable = chosen.filter { !DuplicateFinder.usableRoots([$0], home: home).isEmpty }
        lastMessage = usable.count < chosen.count ? String(localized: "Choose folders inside your home folder, outside Library.") : nil
        guard !usable.isEmpty else { return }
        setRoots(DuplicateFinder.usableRoots(roots + usable, home: home))
    }

    func removeRoot(_ url: URL) { setRoots(roots.filter { $0 != url }) }

    func resetRoots() { setRoots(DuplicateFinder.defaultRoots) }

    private func setRoots(_ next: [URL]) {
        roots = next
        defaults?.set(next.map { $0.path(percentEncoded: false) }, forKey: Self.rootsKey)
    }

    // MARK: Review

    /// Groups that pass the size and kind filters, the only ones removal takes.
    var visibleGroups: [DuplicateGroup] {
        let minimum = minimumSizeMB * 1_000_000
        return groups.filter { $0.size >= minimum && (kind == nil || $0.kind == kind) }
    }

    /// One kind of duplicates above the size filter: how many copies may go and what they free.
    struct KindSummary: Identifiable, Equatable {
        let kind: DuplicateKind
        let duplicates: Int
        let reclaimable: Int64
        var id: DuplicateKind { kind }
    }

    /// Every kind with groups above the size filter, in `DuplicateKind` order, for the Kind menu.
    var kindSummaries: [KindSummary] {
        let minimum = minimumSizeMB * 1_000_000
        let byKind = Dictionary(grouping: groups.filter { $0.size >= minimum }, by: \.kind)
        return DuplicateKind.allCases.compactMap { kind in
            guard let groups = byKind[kind] else { return nil }
            return KindSummary(kind: kind, duplicates: groups.reduce(0) { $0 + $1.files.count - 1 },
                               reclaimable: groups.reduce(0) { $0 + $1.reclaimable })
        }
    }

    var focusedGroup: DuplicateGroup? {
        let visible = visibleGroups
        return visible.first { $0.id == focusedGroupID } ?? visible.first
    }

    var reclaimableSize: Int64 { visibleGroups.reduce(0) { $0 + $1.reclaimable } }
    var duplicateCount: Int { visibleGroups.reduce(0) { $0 + $1.files.count - 1 } }

    /// Selected copies in the groups on screen, as removal would take them.
    var selectedFiles: [DuplicateFile] { visibleGroups.flatMap { $0.allowed(selection) } }
    var selectedSize: Int64 { selectedFiles.reduce(0) { $0 + $1.allocatedSize } }

    func selectedSize(in group: DuplicateGroup) -> Int64 { group.allowed(selection).reduce(0) { $0 + $1.allocatedSize } }

    func checkState(of group: DuplicateGroup) -> CheckState {
        let removable = group.removable.count
        let selected = group.allowed(selection).count
        return selected == 0 ? .off : selected == removable ? .on : .mixed
    }

    func isSelected(_ file: DuplicateFile) -> Bool { selection.contains(file.url) }

    /// Selects every copy of a group but the kept one, or none.
    func toggle(_ group: DuplicateGroup) {
        let urls = group.removable.map(\.url)
        if checkState(of: group) == .on { selection.subtract(urls) } else { selection.formUnion(urls) }
    }

    /// The kept copy and copies that can't be removed can't be selected.
    func toggle(_ file: DuplicateFile, in group: DuplicateGroup) {
        if selection.contains(file.url) {
            selection.remove(file.url)
        } else if group.removable.contains(file) {
            selection.insert(file.url)
        }
    }

    /// Keeps `file` instead of the copy kept so far, which is selected for removal in its place.
    func keep(_ file: DuplicateFile, in groupID: DuplicateGroup.ID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }), groups[index].files.contains(file),
              groups[index].keep != file.url else { return }
        let previous = groups[index].kept
        groups[index].keep = file.url
        selection.remove(file.url)
        if let previous, previous.isRemovable { selection.insert(previous.url) }
        sanitizeSelection()
    }

    /// Every copy but the kept one in each group.
    func selectRecommended() {
        selection = Set(groups.flatMap { $0.removable.map(\.url) })
    }

    func deselectAll() { selection = [] }

    /// Every copy but the kept one in the groups on screen; groups the filters hide keep their selection.
    func selectVisible() { selection.formUnion(visibleGroups.flatMap { $0.removable.map(\.url) }) }

    /// Clears the selection of the groups on screen only.
    func deselectVisible() { selection.subtract(visibleGroups.flatMap { $0.files.map(\.url) }) }

    /// Keeps the copy `rule` picks in each of `groupIDs` (every group on screen when nil) and selects all its other
    /// copies, which is what choosing which copy to keep means. A group with no copy in the chosen folder is left as it
    /// was, and `lastMessage` says how many.
    func applyKeep(_ rule: KeepRule, to groupIDs: Set<DuplicateGroup.ID>? = nil) {
        let targets = groupIDs ?? Set(visibleGroups.map(\.id))
        var unmatched = 0
        for index in groups.indices where targets.contains(groups[index].id) {
            guard let keep = KeepChoice.pick(rule, in: groups[index].files, home: home) else {
                unmatched += 1
                continue
            }
            groups[index].keep = keep
            selection.subtract(groups[index].files.map(\.url))
            selection.formUnion(groups[index].removable.map(\.url))
        }
        sanitizeSelection()
        if case .inFolder(let folder) = rule, unmatched > 0 {
            let name = FileManager.default.displayName(atPath: folder.path(percentEncoded: false))
            lastMessage = targets.count == 1 ? String(localized: "No copy of this file is in “\(name)”.")
                : String(localized: "No copy in “\(name)” for \(unmatched) groups; they keep the copy they had.")
        } else {
            lastMessage = nil
        }
    }

    /// Drops anything removal may not take: kept copies, copies that can't be removed, copies no longer listed.
    private func sanitizeSelection() {
        selection = Set(groups.flatMap { $0.allowed(selection).map(\.url) })
    }

    /// False, showing the expired notice, once the review is too old to remove from.
    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    /// Drops copies now on the ignore list, and groups left with one copy; a group whose kept copy is ignored keeps another.
    func applyExclusions(_ exclusions: Exclusions) {
        groups = groups.compactMap { group in
            let files = group.files.filter { !exclusions.excludes($0.url) }
            guard files.count < group.files.count else { return group }
            guard var updated = DuplicateFinder.makeGroup(files, id: group.id, home: home) else { return nil }
            if files.contains(where: { $0.url == group.keep }) { updated.keep = group.keep }
            return updated
        }
        sanitizeSelection()
    }

    // MARK: Scanning

    /// Lists each group as soon as the finder is sure of it, biggest first, while the scan goes on: the finder hands
    /// groups on in their final order, so new ones only ever go below those shown and nothing on screen moves. Removing
    /// waits for the end of the scan. A stopped scan keeps the groups it confirmed.
    func scan() async {
        guard !isScanning, !isRemoving else { return }
        isScanning = true
        progress = DuplicateFinder.Progress()
        lastMessage = nil
        lastFreed = nil
        lastSession = nil
        lastFailures = []
        isReviewExpired = false
        groups = []
        groupIDs = []
        selection = []
        focusedGroupID = nil
        plan = nil
        hasScanned = false
        let cancellation = DuplicateFinder.Cancellation()
        self.cancellation = cancellation
        var finder = DuplicateFinder(roots: roots, minimumSize: (Self.sizeOptions.first ?? 1) * 1_000_000, home: home)
        finder.cache = hashCache
        let (stream, continuation) = AsyncStream.makeStream(of: DuplicateGroup.self)
        let task = Task.detached { [weak self] in
            let groups = finder.scan(cancellation: cancellation, progress: { progress in
                Task { @MainActor in
                    guard let self, self.isScanning else { return }
                    self.progress = progress
                }
            }, found: { continuation.yield($0) })
            continuation.finish()
            return groups
        }
        scanTask = task
        for await group in stream { add(group) }
        _ = await task.value
        scanTask = nil
        self.cancellation = nil
        if cancellation.isCancelled {
            lastMessage = groups.isEmpty ? String(localized: "Scan stopped.")
                : String(localized: "Scan stopped. These are the duplicates found before it stopped.")
        }
        if !cancellation.isCancelled || !groups.isEmpty { review() }
        isScanning = false
    }

    /// A group the scan just confirmed, listed after the others with every copy but the kept one selected, as `show`
    /// selects them.
    func add(_ group: DuplicateGroup) {
        guard groupIDs.insert(group.id).inserted else { return }
        groups.append(group)
        selection.formUnion(group.removable.map(\.url))
        if focusedGroupID == nil { focusedGroupID = group.id }
    }

    /// Starts the review of the groups listed: removal takes only these copies, for the next 10 minutes.
    private func review() {
        plan = CleanupPlan(requests: groups.flatMap(\.files).filter(\.isRemovable).map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) },
                           scope: .userFile)
        hasScanned = true
    }

    /// Puts scan results up for review. One copy of each group always stays, so the others start selected.
    func show(_ found: [DuplicateGroup]) {
        groups = found
        groupIDs = Set(found.map(\.id))
        selectRecommended()
        focusedGroupID = found.first?.id
        review()
    }

    func cancelScan() {
        cancellation?.cancel()
        scanTask?.cancel()
    }

    // MARK: Removing

    func trashSelected() async {
        let chosen = visibleGroups.map { (kept: $0.kept, files: $0.allowed(selection)) }.filter { !$0.files.isEmpty }
        guard !chosen.isEmpty, !isRemoving, !isScanning, let plan, reviewIsCurrent() else { return }
        isRemoving = true
        removalProgress = 0
        let targets = chosen.flatMap(\.files)
        let sizes = Dictionary(targets.map { ($0.url, $0.allocatedSize) }, uniquingKeysWith: { first, _ in first })
        let session = ActivitySession(module: .duplicates)
        let total = max(1, targets.count)
        let counter = ProgressCounter()
        let report: @Sendable (URL) -> Void = { [weak self] _ in
            let done = counter.increment()
            Task { @MainActor in self?.removalProgress = Double(done) / Double(total) }
        }

        let outcome = await Task.detached {
            var outcome = Cleaner.Outcome()
            var urls: [URL] = []
            for group in chosen {
                // The copy that stays must still be there as it was reviewed; otherwise its group is left alone.
                guard let kept = group.kept, let reviewed = kept.fingerprint, let current = Fingerprint(url: kept.url),
                      reviewed.isUnchanged(comparedTo: current), !current.isDataless else {
                    outcome.failures += group.files.map { Cleaner.Failure(url: $0.url, message: Self.keptCopyChanged) }
                    continue
                }
                urls += group.files.map(\.url)
            }
            if !urls.isEmpty {
                outcome.merge(Cleaner.remove(urls, reviewedIn: plan, permanently: false, sizes: sizes, session: session, onProgress: report))
            }
            return outcome
        }.value

        let removed = Set(outcome.removed)
        let freed = targets.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.allocatedSize }
        groups = groups.compactMap { group in
            var group = group
            group.files.removeAll { removed.contains($0.url) }
            return group.files.count > 1 ? group : nil
        }
        selection.subtract(removed)
        sanitizeSelection()
        lastMessage = Cleaner.summary(of: outcome, freed: freed, verb: String(localized: "Moved to Trash:"))
        lastFreed = freed
        lastRemovedCount = removed.count
        lastFailures = outcome.failures
        lastSession = session.id
        isRemoving = false
    }

    nonisolated static var keptCopyChanged: String {
        String(localized: "The copy you keep changed or is missing, so its duplicates were left alone.")
    }

    func finishReview() {
        lastFreed = nil
        if groups.isEmpty { hasScanned = false }
    }

    #if DEBUG
    /// `photos` opens the Photos Library section, `noaccess` the same with access to Photos turned off; `found` with
    /// `working` lists the first groups while the scan goes on.
    func applyPreview(_ state: PreviewLaunch.State, variant: String? = nil) {
        if variant == "photos" || variant == "noaccess" {
            section = .photos
            photos.applyPreview(state, noAccess: variant == "noaccess")
            return
        }
        show(PreviewFixtures.duplicateGroups)
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        if state == .working {
            groups = variant == "found" ? Array(groups.prefix(3)) : []
            selectRecommended()
        }
        progress = DuplicateFinder.Progress(stage: .comparing, itemsVisited: 18_420, candidates: 2_316, filesToCompare: 412,
                                            filesCompared: 268, bytesToRead: 31_600_000_000, bytesRead: 19_900_000_000,
                                            folder: "~/Movies/Exports")
        if state == .done {
            lastFreed = 14_870_000_000
            lastRemovedCount = 23
            lastMessage = String(localized: "Moved to Trash:") + " " + String(localized: "\(23) items") + " (\(ByteFormat.string(14_870_000_000)))."
        }
    }
    #endif
}

#if DEBUG
extension PreviewFixtures {
    /// Duplicate groups under ~/DonDep Preview, which does not exist, so nothing here can be removed.
    static let duplicateGroups: [DuplicateGroup] = {
        let root = FileFacts.userHome.appending(path: "DonDep Preview")
        let day = 86_400.0
        let synced = RemovalPolicy.Refusal.cloudSynced.description
        // (size, [(folder, file name, days since created, why it can't be removed)])
        let entries: [(Int64, [(String, String, Double, String?)])] = [
            (8_900_000_000, [("Movies/Trips", "Trip to Da Lat 4K.mov", 410, nil), ("Downloads/AirDrop", "Trip to Da Lat 4K.mov", 120, nil)]),
            (7_400_000_000, [("Downloads", "Xcode_26.1.xip", 210, nil), ("Downloads", "Xcode_26.1 (1).xip", 208, nil)]),
            (3_200_000_000, [("Documents/Archive/2025", "Wedding album.zip", 520, nil), ("Desktop", "Wedding album.zip", 300, nil),
                             ("Downloads", "Wedding album copy.zip", 90, nil)]),
            (612_000_000, [("Music/Podcast/Masters", "Podcast Episode 12.wav", 160, nil), ("Downloads", "Podcast Episode 12.wav", 150, nil),
                           ("Desktop/Export", "Podcast Episode 12 2.wav", 149, nil)]),
            (248_000_000, [("Documents/Design", "Design system.fig", 95, nil), ("Desktop", "Design system copy.fig", 30, nil)]),
            (18_400_000, [("Documents/University", "Thesis final.pdf", 380, synced), ("Downloads", "Thesis final.pdf", 60, nil)]),
            (4_100_000, [("Pictures/Exports", "IMG_4821.HEIC", 200, nil), ("Desktop", "IMG_4821.HEIC", 12, nil)]),
            (1_400_000, [("Documents/Invoices", "Invoice 2026-08.pdf", 70, nil), ("Downloads", "Invoice 2026-08 (1).pdf", 69, nil),
                         ("Downloads", "Invoice 2026-08 (2).pdf", 41, nil)]),
            (2_100_000_000, [("Movies/Exports", "Render final.mov", 33, DuplicateFinder.cloneNote),
                             ("Movies/Exports/Backup", "Render final.mov", 33, DuplicateFinder.cloneNote)]),
        ]
        let groups = entries.enumerated().compactMap { index, entry in
            let files = entry.1.map { folder, name, age, blocker in
                DuplicateFile(url: root.appending(path: folder).appending(path: name), size: entry.0, allocatedSize: entry.0,
                              created: Date.now.addingTimeInterval(-age * day), modified: Date.now.addingTimeInterval(-age * day),
                              blocker: blocker)
            }
            return DuplicateFinder.makeGroup(files, id: "preview-\(index)", home: root)
        }
        return groups.sorted { ($0.reclaimable, $0.size) > ($1.reclaimable, $1.size) }
    }()
}
#endif
