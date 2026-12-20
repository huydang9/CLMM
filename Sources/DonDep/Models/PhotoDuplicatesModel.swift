import AppKit
import Foundation
import Observation

/// Duplicates in the Photos library. Opt-in: Photos is asked for access only when you scan it, never at launch.
/// Removal goes through Photos, which asks you to confirm and moves the assets to its Recently Deleted album.
@MainActor @Observable
final class PhotoDuplicatesModel {
    /// Nil until read; reading never asks.
    private(set) var access: PhotoAccess?
    private(set) var groups: [PhotoDuplicateGroup] = []
    /// Assets chosen for removal. Never holds a group's kept asset or one Photos won't delete.
    private(set) var selection: Set<PhotoAsset.ID> = []
    var focusedGroupID: PhotoDuplicateGroup.ID?
    private(set) var isScanning = false
    private(set) var isRemoving = false
    private(set) var hasScanned = false
    private(set) var progress = PhotoDuplicateFinder.Progress()
    /// Images and videos in the library at the last scan.
    private(set) var assetCount = 0
    /// Assets of the last scan left out because their originals are only in iCloud.
    private(set) var notLocal = 0
    /// Assets of the last scan Photos couldn't read.
    private(set) var unreadable = 0
    /// What the last removal moved to Recently Deleted, while its outcome is on screen; nil once dismissed.
    private(set) var lastFreed: Int64?
    private(set) var lastRemovedCount = 0
    /// Selected assets the last removal left out because they, or their kept asset, changed since the scan.
    private(set) var lastSkipped = 0
    var lastMessage: String?
    /// Set when removal was asked for after the review expired; the footer then offers to scan again.
    private(set) var isReviewExpired = false

    @ObservationIgnored private(set) var library: any PhotoLibrary
    @ObservationIgnored private var reviewedAt: Date?
    @ObservationIgnored private var cancellation: DuplicateFinder.Cancellation?

    init(library: any PhotoLibrary) {
        self.library = library
    }

    /// Reads whether CLMM may see the library, without asking.
    func refreshAccess() { access = library.access }

    // MARK: Review

    var focusedGroup: PhotoDuplicateGroup? { groups.first { $0.id == focusedGroupID } ?? groups.first }
    var reclaimableSize: Int64 { groups.reduce(0) { $0 + $1.reclaimable } }
    var duplicateCount: Int { groups.reduce(0) { $0 + $1.assets.count - 1 } }

    /// Selected assets, as removal would take them.
    var selectedAssets: [PhotoAsset] { groups.flatMap { $0.allowed(selection) } }
    var selectedSize: Int64 { groups.reduce(0) { $0 + Int64($1.allowed(selection).count) * $1.size } }

    func selectedSize(in group: PhotoDuplicateGroup) -> Int64 { Int64(group.allowed(selection).count) * group.size }

    func checkState(of group: PhotoDuplicateGroup) -> CheckState {
        let selected = group.allowed(selection).count
        return selected == 0 ? .off : selected == group.removable.count ? .on : .mixed
    }

    func isSelected(_ asset: PhotoAsset) -> Bool { selection.contains(asset.id) }

    /// Selects every asset of a group but the kept one, or none.
    func toggle(_ group: PhotoDuplicateGroup) {
        let ids = group.removable.map(\.id)
        if checkState(of: group) == .on { selection.subtract(ids) } else { selection.formUnion(ids) }
    }

    /// The kept asset and those Photos won't delete can't be selected.
    func toggle(_ asset: PhotoAsset, in group: PhotoDuplicateGroup) {
        if selection.contains(asset.id) {
            selection.remove(asset.id)
        } else if group.removable.contains(asset) {
            selection.insert(asset.id)
        }
    }

    /// Keeps `asset` instead of the one kept so far, which is selected in its place when it starts selected anyway.
    func keep(_ asset: PhotoAsset, in groupID: PhotoDuplicateGroup.ID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }), groups[index].assets.contains(asset),
              groups[index].keep != asset.id else { return }
        let previous = groups[index].kept
        groups[index].keep = asset.id
        selection.remove(asset.id)
        if let previous, previous.canDelete, PhotoKeepChoice.holdReason(previous) == nil { selection.insert(previous.id) }
        sanitizeSelection()
    }

    /// Keeps the asset `rule` picks in each of `groupIDs` (every group when nil), with its other assets selected,
    /// except those that start unselected (edited, in an album).
    func applyKeep(_ rule: KeepRule, to groupIDs: Set<PhotoDuplicateGroup.ID>? = nil) {
        for index in groups.indices where groupIDs?.contains(groups[index].id) ?? true {
            guard let keep = PhotoKeepChoice.pick(rule, in: groups[index].assets) else { continue }
            groups[index].keep = keep
            selection.subtract(groups[index].assets.map(\.id))
            selection.formUnion(groups[index].recommended.map(\.id))
        }
        sanitizeSelection()
    }

    /// Every asset that may go, edited ones and those in albums too.
    func selectAll() { selection = Set(groups.flatMap { $0.removable.map(\.id) }) }

    func deselectAll() { selection = [] }

    private func sanitizeSelection() {
        selection = Set(groups.flatMap { $0.allowed(selection).map(\.id) })
    }

    /// False, showing the expired notice, once the review is too old to remove from. A clock set back fails closed.
    func reviewIsCurrent(at now: Date = .now) -> Bool {
        let age = reviewedAt.map { now.timeIntervalSince($0) } ?? 0
        isReviewExpired = age > CleanupPlan.lifetime || age < 0
        return !isReviewExpired
    }

    // MARK: Scanning

    /// Asks for access the first time, then compares the library's originals.
    func scan() async {
        guard !isScanning, !isRemoving else { return }
        lastMessage = nil
        lastFreed = nil
        isReviewExpired = false
        var access = library.access
        if access == .notDetermined {
            access = await library.requestAccess()
        }
        self.access = access
        guard access.canRead else { return }

        isScanning = true
        progress = PhotoDuplicateFinder.Progress()
        let cancellation = DuplicateFinder.Cancellation()
        self.cancellation = cancellation
        let finder = PhotoDuplicateFinder(library: library)
        let result = await Task.detached { [weak self] in
            finder.scan(cancellation: cancellation) { progress in
                Task { @MainActor in
                    guard let self, self.isScanning else { return }
                    self.progress = progress
                }
            }
        }.value
        self.cancellation = nil
        isScanning = false
        if cancellation.isCancelled {
            lastMessage = String(localized: "Scan stopped.")
            return
        }
        show(result)
    }

    /// Puts scan results up for review. One asset of each group always stays, so the others start selected, except
    /// edited ones and those in an album.
    func show(_ result: PhotoDuplicateFinder.Result) {
        groups = result.groups
        selection = Set(result.groups.flatMap { $0.recommended.map(\.id) })
        focusedGroupID = result.groups.first?.id
        assetCount = result.assetCount
        notLocal = result.notLocal
        unreadable = result.unreadable
        reviewedAt = .now
        hasScanned = true
    }

    func cancelScan() { cancellation?.cancel() }

    // MARK: Removing

    /// Hands the selected assets to Photos for deletion, after checking each again: the kept asset of its group must
    /// still be there unchanged, or the group is left alone, and each asset must still be there as it was reviewed.
    func deleteSelected() async {
        let chosen = groups.map { (kept: $0.kept, assets: $0.allowed(selection)) }.filter { !$0.assets.isEmpty }
        guard !chosen.isEmpty, !isRemoving, reviewIsCurrent() else { return }
        isRemoving = true
        let library = library
        let ids = chosen.flatMap { group in group.assets.map(\.id) + (group.kept.map { [$0.id] } ?? []) }
        let now = await Task.detached { Dictionary(library.current(ids).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }) }.value

        var targets: [PhotoAsset] = []
        var skipped = 0
        for group in chosen {
            guard let kept = group.kept, let current = now[kept.id], Self.isUnchanged(current, since: kept) else {
                skipped += group.assets.count
                continue
            }
            for asset in group.assets {
                guard let current = now[asset.id], Self.isUnchanged(current, since: asset), current.canDelete else {
                    skipped += 1
                    continue
                }
                targets.append(asset)
            }
        }

        var failed = false
        if !targets.isEmpty {
            do {
                try await library.delete(targets.map(\.id))
            } catch {
                failed = true
            }
        }
        // What is gone now, whatever Photos answered.
        let targetIDs = targets.map(\.id)
        let remaining = await Task.detached { Set(library.current(targetIDs).map(\.id)) }.value
        let deleted = targets.filter { !remaining.contains($0.id) }
        let deletedIDs = Set(deleted.map(\.id))
        let sizes = Dictionary(groups.flatMap { group in group.assets.map { ($0.id, group.size) } }, uniquingKeysWith: { first, _ in first })
        let freed = deleted.reduce(0) { $0 + (sizes[$1.id] ?? 0) }

        groups = groups.compactMap { group in
            var group = group
            group.assets.removeAll { deletedIDs.contains($0.id) }
            return group.assets.count > 1 ? group : nil
        }
        selection.subtract(deletedIDs)
        sanitizeSelection()
        lastSkipped = skipped
        lastRemovedCount = deleted.count
        lastMessage = Self.summary(deleted: deleted.count, skipped: skipped, failed: failed && deleted.isEmpty)
        if !deleted.isEmpty { lastFreed = freed }
        isRemoving = false
    }

    nonisolated static func isUnchanged(_ current: PhotoAsset, since reviewed: PhotoAsset) -> Bool {
        current.id == reviewed.id && current.modified == reviewed.modified
    }

    static func summary(deleted: Int, skipped: Int, failed: Bool) -> String {
        var parts: [String] = []
        if failed {
            parts.append(String(localized: "Photos didn’t delete anything."))
        } else if deleted > 0 {
            parts.append(String(localized: "Photos moved \(deleted) items to Recently Deleted."))
        }
        if skipped > 0 { parts.append(String(localized: "Skipped \(skipped) items that changed since the scan, or whose kept copy did.")) }
        return parts.joined(separator: " ")
    }

    /// Leaves the outcome of the last removal for the list again.
    func finishReview() {
        lastFreed = nil
        if groups.isEmpty { hasScanned = false }
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State, noAccess: Bool) {
        library = PreviewPhotoLibrary(access: noAccess ? .denied : .authorized)
        access = library.access
        show(PhotoDuplicateFinder.Result(groups: PreviewFixtures.photoGroups, assetCount: 18_204, notLocal: 312, unreadable: 0))
        hasScanned = state != .intro && state != .working && !noAccess
        isScanning = state == .working
        progress = PhotoDuplicateFinder.Progress(stage: .comparing, assets: 18_204, toCompare: 964, compared: 611,
                                                 bytesToRead: 6_400_000_000, bytesRead: 3_900_000_000, notLocal: 188)
        if state == .done {
            lastFreed = 1_240_000_000
            lastRemovedCount = 41
            lastMessage = Self.summary(deleted: 41, skipped: 0, failed: false)
        }
    }
    #endif
}

#if DEBUG
/// A library that is never PhotoKit: assets come from `PreviewFixtures.photoGroups`, thumbnails are drawn, and
/// nothing can be read or deleted.
struct PreviewPhotoLibrary: PhotoLibrary {
    let access: PhotoAccess

    func requestAccess() async -> PhotoAccess { access }
    func assets() -> [PhotoAsset] { PreviewFixtures.photoGroups.flatMap(\.assets) }
    func readOriginals(of id: String, isCancelled: @escaping @Sendable () -> Bool,
                       consume: @escaping @Sendable (Int, Data) -> Void) -> PhotoRead { .failed }
    func current(_ ids: [String]) -> [PhotoAsset] { [] }
    func delete(_ ids: [String]) async throws { throw CocoaError(.userCancelled) }

    @MainActor
    func thumbnail(of id: String, side: CGFloat) async -> NSImage? {
        // A colour wash per photo, the same for every copy of it.
        let base = id.split(separator: "/").first.map(String.init) ?? id
        let hue = Double(base.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) % 360 } * 137 % 360) / 360
        let colors = [NSColor(hue: hue, saturation: 0.55, brightness: 0.95, alpha: 1),
                      NSColor(hue: (hue + 0.12).truncatingRemainder(dividingBy: 1), saturation: 0.7, brightness: 0.55, alpha: 1)]
        return NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            NSGradient(colors: colors)?.draw(in: rect, angle: -60)
            return true
        }
    }
}

extension PreviewFixtures {
    /// Photos duplicates whose identifiers are not in any library, so nothing here can be removed.
    static let photoGroups: [PhotoDuplicateGroup] = {
        let day = 86_400.0
        // (base name, size, video, [(days since created, favourite, in an album, edited, can delete)])
        let entries: [(String, Int64, Bool, [(Double, Bool, Bool, Bool, Bool)])] = [
            ("IMG_2041.MOV", 412_000_000, true, [(300, false, true, false, true), (120, false, false, false, true)]),
            ("IMG_1188.HEIC", 3_400_000, false, [(410, true, false, false, true), (410, false, false, false, true),
                                                (95, false, true, false, true)]),
            ("Wedding-0231.JPG", 8_900_000, false, [(820, false, true, true, true), (600, false, false, false, true)]),
            ("Screen Recording 2026-04-02.mov", 96_000_000, true, [(200, false, false, false, true), (199, false, false, false, true)]),
            ("DSC_7712.NEF", 31_000_000, false, [(1_100, false, false, false, false), (700, false, false, false, true)]),
            ("IMG_3307.PNG", 2_100_000, false, [(40, false, false, false, true), (12, false, false, true, true)]),
        ]
        let groups = entries.enumerated().compactMap { index, entry in
            let assets = entry.3.enumerated().map { copy, facts in
                PhotoAsset(id: "preview-\(index)/\(copy)", media: entry.2 ? .video : .image, name: entry.0,
                           created: .now.addingTimeInterval(-facts.0 * day), modified: .now.addingTimeInterval(-facts.0 * day),
                           isFavorite: facts.1, isEdited: facts.3, isInAlbum: facts.2, canDelete: facts.4, size: entry.1)
            }
            return PhotoKeepChoice.makeGroup(assets, id: "preview-photos-\(index)", size: entry.1)
        }
        return groups.sorted { ($0.reclaimable, $0.size) > ($1.reclaimable, $1.size) }
    }()
}
#endif
