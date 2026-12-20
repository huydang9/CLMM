import AppKit
import Foundation
import Testing
@testable import DonDep

/// A photo library in memory: never PhotoKit, so no test asks for access to Photos or touches the real library.
private final class FakePhotoLibrary: PhotoLibrary, @unchecked Sendable {
    private struct State {
        var access: PhotoAccess
        var assets: [String: PhotoAsset] = [:]
        var order: [String] = []
        /// Original resources by asset: (resource kind, bytes).
        var originals: [String: [(Int, Data)]] = [:]
        var iCloudOnly: Set<String> = []
        var accessRequests = 0
        var assetListings = 0
        var reads: [String] = []
        var deleteRequests: [[String]] = []
        var refusesDeletion = false
    }

    private let lock = NSLock()
    private var state: State

    init(access: PhotoAccess = .authorized) { state = State(access: access) }

    private func with<T>(_ body: (inout State) throws -> T) rethrows -> T { try lock.withLock { try body(&state) } }

    /// Adds an asset whose originals are `photo` (and `pairedVideo`, for a Live Photo).
    func add(_ id: String, photo: Data, pairedVideo: Data? = nil, created: Double? = 0, favorite: Bool = false, album: Bool = false,
             edited: Bool = false, canDelete: Bool = true, sizeKnown: Bool = true, iCloudOnly: Bool = false) {
        var originals = [(1, photo)]
        if let pairedVideo { originals.append((9, pairedVideo)) }
        let size = Int64(originals.reduce(0) { $0 + $1.1.count })
        let asset = PhotoAsset(id: id, media: .image, name: "\(id).HEIC", created: created.map { Date(timeIntervalSince1970: $0 * 86_400) },
                               modified: Date(timeIntervalSince1970: 1_000), isFavorite: favorite, isEdited: edited, isInAlbum: album,
                               canDelete: canDelete, size: sizeKnown ? size : nil)
        with { state in
            state.assets[id] = asset
            state.order.append(id)
            state.originals[id] = originals
            if iCloudOnly { state.iCloudOnly.insert(id) }
        }
    }

    /// Edits, favourites or album changes change an asset's modification date.
    func touch(_ id: String) {
        with { state in
            guard let asset = state.assets[id] else { return }
            state.assets[id] = PhotoAsset(id: id, media: asset.media, name: asset.name, created: asset.created, modified: .now,
                                          isFavorite: true, canDelete: asset.canDelete, size: asset.size)
        }
    }

    func setRefusesDeletion() { with { $0.refusesDeletion = true } }

    var accessRequests: Int { with { $0.accessRequests } }
    var assetListings: Int { with { $0.assetListings } }
    var reads: [String] { with { $0.reads } }
    var deleteRequests: [[String]] { with { $0.deleteRequests } }
    var remaining: Set<String> { with { Set($0.assets.keys) } }

    var access: PhotoAccess { with { $0.access } }

    func requestAccess() async -> PhotoAccess {
        with { state in
            state.accessRequests += 1
            if state.access == .notDetermined { state.access = .authorized }
            return state.access
        }
    }

    func assets() -> [PhotoAsset] {
        with { state in
            state.assetListings += 1
            return state.order.compactMap { state.assets[$0] }
        }
    }

    func readOriginals(of id: String, isCancelled: @escaping @Sendable () -> Bool,
                       consume: @escaping @Sendable (Int, Data) -> Void) -> PhotoRead {
        let (originals, local) = with { state in
            state.reads.append(id)
            return (state.originals[id], !state.iCloudOnly.contains(id))
        }
        guard let originals else { return .failed }
        guard local else { return .notLocal }
        for (resource, data) in originals {
            // In pieces, as PhotoKit hands them over.
            var offset = 0
            while offset < data.count {
                if isCancelled() { return .cancelled }
                let end = min(data.count, offset + 1_000)
                consume(resource, data.subdata(in: offset ..< end))
                offset = end
            }
        }
        return .done
    }

    func current(_ ids: [String]) -> [PhotoAsset] { with { state in ids.compactMap { state.assets[$0] } } }

    func delete(_ ids: [String]) async throws {
        try with { state in
            state.deleteRequests.append(ids)
            // As when you choose Don't Allow in Photos' own prompt.
            if state.refusesDeletion { throw CocoaError(.userCancelled) }
            for id in ids { state.assets[id] = nil }
        }
    }

    @MainActor func thumbnail(of id: String, side: CGFloat) async -> NSImage? { nil }
}

private func data(_ seed: UInt8, count: Int = 5_000) -> Data {
    Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 7) ^ seed })
}

struct PhotoDuplicateFinderTests {
    @Test func groupsByOriginalDataWithoutDownloading() throws {
        let library = FakePhotoLibrary()
        library.add("a", photo: data(1), created: 3)
        library.add("b", photo: data(1), created: 1)
        // Same size, other content.
        library.add("c", photo: data(2))
        // Same content, but only in iCloud: skipped and counted, never read.
        library.add("d", photo: data(1), iCloudOnly: true)
        // A size no other asset has: never read.
        library.add("e", photo: data(1, count: 7_000))
        // Live Photos with the same photo and another video are not the same.
        library.add("f", photo: data(3), pairedVideo: data(4))
        library.add("g", photo: data(3), pairedVideo: data(5))
        // Without a size from Photos, an asset is still compared, by reading it.
        library.add("h", photo: data(6, count: 9_000), sizeKnown: false)
        library.add("i", photo: data(6, count: 9_000), sizeKnown: false)

        let last = LastPhotoProgress()
        let result = PhotoDuplicateFinder(library: library).scan { last.value = $0 }
        #expect(result.assetCount == 9)
        #expect(Set(result.groups.map { Set($0.assets.map(\.id)) }) == [["a", "b"], ["h", "i"]])
        #expect(result.notLocal == 1 && result.unreadable == 0)
        #expect(!library.reads.contains("e"))
        let group = try #require(result.groups.first { $0.assets.contains { $0.id == "a" } })
        // The oldest is kept, and the size is what was read.
        #expect(group.keep == "b" && group.size == 5_000 && group.id.count == 64)
        #expect(group.removable.map(\.id) == ["a"])
        #expect(last.value?.stage == .comparing && last.value?.fraction == 1)
    }

    @Test func stopsWhenCancelled() {
        let library = FakePhotoLibrary()
        library.add("a", photo: data(1))
        library.add("b", photo: data(1))
        let cancellation = DuplicateFinder.Cancellation()
        cancellation.cancel()
        #expect(PhotoDuplicateFinder(library: library).scan(cancellation: cancellation).groups.isEmpty)
    }
}

private final class LastPhotoProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: PhotoDuplicateFinder.Progress?
    var value: PhotoDuplicateFinder.Progress? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

struct PhotoKeepChoiceTests {
    private func asset(_ id: String, created: Double?, favorite: Bool = false, album: Bool = false, edited: Bool = false,
                       canDelete: Bool = true) -> PhotoAsset {
        PhotoAsset(id: id, media: .image, name: id, created: created.map { Date(timeIntervalSince1970: $0 * 86_400) }, modified: nil,
                   isFavorite: favorite, isEdited: edited, isInAlbum: album, canDelete: canDelete)
    }

    @Test func keepsFavouriteThenAlbumThenEditedThenOldest() {
        func kept(_ assets: [PhotoAsset]) -> String? { PhotoKeepChoice.ordered(assets).first?.id }
        #expect(kept([asset("old", created: 1), asset("fav", created: 9, favorite: true)]) == "fav")
        #expect(kept([asset("old", created: 1), asset("album", created: 9, album: true)]) == "album")
        #expect(kept([asset("old", created: 1), asset("edited", created: 9, edited: true)]) == "edited")
        #expect(kept([asset("album", created: 1, album: true), asset("fav", created: 9, favorite: true)]) == "fav")
        #expect(kept([asset("new", created: 9), asset("old", created: 1)]) == "old")
        // An unknown date never wins; one Photos won't delete stays anyway, so it is the one kept.
        #expect(kept([asset("unknown", created: nil), asset("dated", created: 9)]) == "dated")
        #expect(kept([asset("fav", created: 1, favorite: true), asset("synced", created: 9, canDelete: false)]) == "synced")

        let assets = [asset("a", created: 5), asset("b", created: 9), asset("c", created: 2), asset("d", created: nil)]
        #expect(PhotoKeepChoice.pick(.newest, in: assets) == "b")
        #expect(PhotoKeepChoice.pick(.oldest, in: assets) == "c")
        #expect(PhotoKeepChoice.pick(.automatic, in: assets) == "c")
    }

    @Test func editedAndAlbumCopiesAreHeldBack() throws {
        let group = try #require(PhotoKeepChoice.makeGroup([asset("fav", created: 1, favorite: true), asset("album", created: 2, album: true),
                                                            asset("edited", created: 3, edited: true), asset("plain", created: 4),
                                                            asset("synced", created: 5, canDelete: false)], id: "g", size: 10))
        // "synced" can't be deleted, so it is kept.
        #expect(group.keep == "synced")
        #expect(Set(group.removable.map(\.id)) == ["fav", "album", "edited", "plain"])
        #expect(Set(group.recommended.map(\.id)) == ["fav", "plain"])
        #expect(group.allowed(Set(group.assets.map(\.id))).count == 4)
    }
}

@MainActor
struct PhotoDuplicatesModelTests {
    private func library() -> FakePhotoLibrary {
        let library = FakePhotoLibrary(access: .notDetermined)
        library.add("a1", photo: data(1), created: 1, favorite: true)
        library.add("a2", photo: data(1), created: 2)
        library.add("a3", photo: data(1), created: 3, album: true)
        library.add("b1", photo: data(2, count: 6_000), created: 1)
        library.add("b2", photo: data(2, count: 6_000), created: 2)
        return library
    }

    @Test func asksForAccessOnlyWhenScanning() async {
        let library = FakePhotoLibrary(access: .notDetermined)
        let model = PhotoDuplicatesModel(library: library)
        model.refreshAccess()
        #expect(library.accessRequests == 0 && model.access == .notDetermined && model.screen == .intro)
        await model.scan()
        #expect(library.accessRequests == 1 && model.access == .authorized && model.screen == .none)

        // Refused: nothing is listed or read, and the screen says how to allow it.
        let denied = FakePhotoLibrary(access: .denied)
        let refused = PhotoDuplicatesModel(library: denied)
        await refused.scan()
        #expect(denied.assetListings == 0 && refused.screen == .noAccess)
    }

    @Test func oneAssetAlwaysStays() async throws {
        let model = PhotoDuplicatesModel(library: library())
        await model.scan()
        let a = try #require(model.groups.first { $0.assets.count == 3 })
        // The favourite is kept; the copy in an album starts unselected.
        #expect(a.keep == "a1")
        #expect(Set(model.selectedAssets.map(\.id)) == ["a2", "b2"])

        // The kept asset can't be selected, alone or with its group, and Select All never takes it.
        let kept = try #require(a.kept)
        model.toggle(kept, in: a)
        #expect(!model.isSelected(kept))
        model.selectAll()
        #expect(Set(model.selectedAssets.map(\.id)) == ["a2", "a3", "b2"])
        for group in model.groups {
            #expect(group.allowed(model.selection).count < group.assets.count)
        }

        // Keep rules pick the asset and select the rest, still holding back the one in an album.
        model.deselectAll()
        model.applyKeep(.newest)
        #expect(model.groups.first { $0.id == a.id }?.keep == "a3")
        #expect(Set(model.selectedAssets.map(\.id)) == ["a1", "a2", "b1"])
        model.applyKeep(.automatic, to: [a.id])
        #expect(model.groups.first { $0.id == a.id }?.keep == "a1")
    }

    @Test func removesOnlyReviewedAssetsThatDidNotChange() async throws {
        let library = library()
        let model = PhotoDuplicatesModel(library: library)
        await model.scan()
        model.selectAll()
        // One selected asset changed since the scan; the kept asset of the other group changed too.
        library.touch("a3")
        library.touch("b1")
        await model.deleteSelected()
        // Only a2 went; a1 (kept) stays, a3 changed, b2's kept asset changed so its group was left alone.
        #expect(library.deleteRequests == [["a2"]])
        #expect(library.remaining == ["a1", "a3", "b1", "b2"])
        #expect(model.lastRemovedCount == 1 && model.lastFreed == 5_000)
        #expect(model.lastMessage?.contains("2") == true)
        #expect(model.screen == .done)
        model.finishReview()
        #expect(Set(model.groups.flatMap { $0.assets.map(\.id) }) == ["a1", "a3", "b1", "b2"])
    }

    @Test func nothingGoesWhenPhotosRefuses() async {
        let library = library()
        library.setRefusesDeletion()
        let model = PhotoDuplicatesModel(library: library)
        await model.scan()
        await model.deleteSelected()
        #expect(library.deleteRequests.count == 1 && library.remaining.count == 5)
        #expect(model.lastFreed == nil && model.screen == .results)
        #expect(model.lastMessage == PhotoDuplicatesModel.summary(deleted: 0, skipped: 0, failed: true))
    }

    @Test func anOldReviewRemovesNothing() async {
        let library = library()
        let model = PhotoDuplicatesModel(library: library)
        await model.scan()
        #expect(model.reviewIsCurrent())
        #expect(!model.reviewIsCurrent(at: .now.addingTimeInterval(CleanupPlan.lifetime + 1)))
        #expect(!model.reviewIsCurrent(at: .now.addingTimeInterval(-60)))
        #expect(model.isReviewExpired)
    }
}
