import CryptoKit
import Foundation
import os

/// Photos and videos in the Photos library whose original data is byte for byte the same. One asset is always kept.
struct PhotoDuplicateGroup: Identifiable, Sendable {
    /// Hex SHA-256 of the originals.
    let id: String
    /// The kept asset first, then the others in `PhotoKeepChoice` order.
    var assets: [PhotoAsset]
    var keep: PhotoAsset.ID
    /// Bytes of the originals of one asset, as read.
    let size: Int64

    var kept: PhotoAsset? { assets.first { $0.id == keep } }
    var name: String { kept?.name ?? assets.first?.name ?? "" }
    /// Assets that may go: every one but the kept one, except those Photos won't delete.
    var removable: [PhotoAsset] { assets.filter { $0.canDelete && $0.id != keep } }
    /// Removable assets that start selected: not edited (the edits would go with it) and in no album (it would leave it).
    var recommended: [PhotoAsset] { removable.filter { PhotoKeepChoice.holdReason($0) == nil } }
    var reclaimable: Int64 { Int64(removable.count) * size }

    /// The part of `selection` that may be removed: never the kept asset, never one Photos won't delete, never every one.
    func allowed(_ selection: Set<PhotoAsset.ID>) -> [PhotoAsset] {
        let chosen = removable.filter { selection.contains($0.id) }
        return chosen.count < assets.count ? chosen : []
    }
}

/// Which asset of a group to keep, in this order: one Photos won't delete (it stays regardless), a favourite, one in
/// an album, an edited one, the oldest creation date (an unknown date never wins), then the identifier, so the choice
/// never depends on the order Photos lists them in.
enum PhotoKeepChoice {
    static func ordered(_ assets: [PhotoAsset]) -> [PhotoAsset] {
        assets.sorted { a, b in
            if a.canDelete != b.canDelete { return !a.canDelete }
            if a.isFavorite != b.isFavorite { return a.isFavorite }
            if a.isInAlbum != b.isInAlbum { return a.isInAlbum }
            if a.isEdited != b.isEdited { return a.isEdited }
            let x = a.created ?? .distantFuture, y = b.created ?? .distantFuture
            if x != y { return x < y }
            return a.id < b.id
        }
    }

    /// The asset `rule` keeps; ties go to the automatic order. Folders don't apply to Photos, so `.inFolder` keeps
    /// the automatic choice.
    static func pick(_ rule: KeepRule, in assets: [PhotoAsset]) -> PhotoAsset.ID? {
        let ordered = ordered(assets)
        switch rule {
        case .automatic, .inFolder: return ordered.first?.id
        case .newest, .oldest:
            let dated = ordered.filter { $0.created != nil }
            guard let first = dated.first else { return ordered.first?.id }
            return dated.reduce(first) { best, asset in
                let date = asset.created!, bestDate = best.created!
                return (rule == .newest ? date > bestDate : date < bestDate) ? asset : best
            }.id
        }
    }

    /// Why a removable asset starts unselected, shown next to it; nil when it starts selected.
    static func holdReason(_ asset: PhotoAsset) -> String? {
        if asset.isEdited { return String(localized: "Edited in Photos: its edits go with it.") }
        if asset.isInAlbum { return String(localized: "In an album: removing it takes it out of the album.") }
        return nil
    }

    static var cannotDeleteNote: String { String(localized: "Photos can’t delete this one, for example a photo synced from a computer.") }

    static func makeGroup(_ assets: [PhotoAsset], id: String, size: Int64) -> PhotoDuplicateGroup? {
        guard assets.count > 1 else { return nil }
        let ordered = ordered(assets)
        return PhotoDuplicateGroup(id: id, assets: ordered, keep: ordered[0].id, size: size)
    }
}

/// Finds exact duplicates in the Photos library: assets are grouped by the size of their originals, and only assets
/// sharing a size are read, in full, for a SHA-256 of their original resources. Nothing is downloaded from iCloud: an
/// asset whose original is only in iCloud is skipped and counted.
struct PhotoDuplicateFinder: Sendable {
    let library: any PhotoLibrary
    /// Assets read at the same time.
    var parallelReads = 2

    struct Progress: Sendable, Equatable {
        enum Stage: Sendable { case listing, comparing }

        var stage: Stage = .listing
        /// Images and videos in the library.
        var assets = 0
        /// Assets that share their size with another, the only ones read.
        var toCompare = 0
        var compared = 0
        var bytesToRead: Int64 = 0
        var bytesRead: Int64 = 0
        /// Assets left out because their original is only in iCloud.
        var notLocal = 0

        var fraction: Double {
            switch stage {
            case .listing: 0
            // By bytes when Photos gives the sizes, else by assets.
            case .comparing where bytesToRead > 0: min(1, Double(bytesRead) / Double(bytesToRead))
            case .comparing: toCompare > 0 ? min(1, Double(compared) / Double(toCompare)) : 1
            }
        }
    }

    struct Result: Sendable {
        var groups: [PhotoDuplicateGroup] = []
        var assetCount = 0
        /// Assets that share a size with another but whose originals are only in iCloud, so they weren't compared.
        var notLocal = 0
        /// Assets Photos couldn't read.
        var unreadable = 0
    }

    func scan(cancellation: DuplicateFinder.Cancellation = DuplicateFinder.Cancellation(),
              progress: (@Sendable (Progress) -> Void)? = nil) -> Result {
        // Progress goes out at most 20 times a second, and always at the start of a stage.
        let state = OSAllocatedUnfairLock(initialState: (progress: Progress(), lastSent: ContinuousClock.now - .seconds(1)))
        let report: @Sendable (Bool, @Sendable (inout Progress) -> Void) -> Void = { force, change in
            let snapshot = state.withLock { value -> Progress? in
                change(&value.progress)
                let now = ContinuousClock.now
                guard force || now - value.lastSent >= .milliseconds(50) else { return nil }
                value.lastSent = now
                return value.progress
            }
            if let snapshot { progress?(snapshot) }
        }

        let assets = library.assets()
        guard !cancellation.isCancelled else { return Result() }
        report(true) { $0.assets = assets.count }

        // Identical originals have the same size and the same kind; without a size, an asset is compared with every
        // other of its kind.
        let buckets = Dictionary(grouping: assets) { BucketKey(media: $0.media, size: $0.size) }.values.filter { $0.count > 1 }
        let toRead = buckets.flatMap { $0 }
        let upperBound = toRead.reduce(0) { $0 + ($1.size ?? 0) }
        report(true) { progress in
            progress.stage = .comparing
            progress.toCompare = toRead.count
            progress.bytesToRead = upperBound
        }

        let reads = parallel(toRead, cancellation: cancellation) { asset -> Read in
            let hasher = OSAllocatedUnfairLock(initialState: ResourceHasher())
            let outcome = library.readOriginals(of: asset.id, isCancelled: { cancellation.isCancelled }) { resource, data in
                hasher.withLock { $0.add(data, resource: resource) }
                report(false) { $0.bytesRead += Int64(data.count) }
            }
            report(false) { progress in
                progress.compared += 1
                if outcome == .notLocal { progress.notLocal += 1 }
            }
            guard outcome == .done else { return Read(outcome: outcome, digest: nil, length: 0) }
            let (digest, length) = hasher.withLock { $0.finish() }
            return Read(outcome: .done, digest: digest, length: length)
        }
        guard !cancellation.isCancelled else { return Result() }
        report(true) { $0.compared = $0.toCompare }

        var result = Result(assetCount: assets.count)
        var byDigest: [Data: (assets: [PhotoAsset], length: Int64)] = [:]
        for (asset, read) in zip(toRead, reads) {
            guard let read else { continue }
            switch read.outcome {
            case .done:
                guard let digest = read.digest else { continue }
                byDigest[digest, default: ([], read.length)].assets.append(asset)
            case .notLocal: result.notLocal += 1
            case .failed: result.unreadable += 1
            case .cancelled: break
            }
        }
        result.groups = byDigest.compactMap { digest, entry in
            PhotoKeepChoice.makeGroup(entry.assets, id: digest.map { String(format: "%02x", $0) }.joined(), size: entry.length)
        }
        .sorted { ($0.reclaimable, $0.size, $0.id) > ($1.reclaimable, $1.size, $1.id) }
        return result
    }

    private struct BucketKey: Hashable {
        let media: PhotoAsset.Media
        let size: Int64?
    }

    private struct Read: Sendable {
        let outcome: PhotoRead
        let digest: Data?
        let length: Int64
    }

    /// One SHA-256 over every original resource: each resource's own digest, tagged with its kind and length, so two
    /// assets match only when every original matches.
    private struct ResourceHasher {
        private var total = SHA256()
        private var current: (tag: Int, hasher: SHA256, length: Int64)?
        private var length: Int64 = 0

        mutating func add(_ data: Data, resource tag: Int) {
            if current?.tag != tag {
                close()
                current = (tag, SHA256(), 0)
            }
            current?.hasher.update(data: data)
            current?.length += Int64(data.count)
            length += Int64(data.count)
        }

        private mutating func close() {
            guard let current else { return }
            withUnsafeBytes(of: Int64(current.tag).bigEndian) { total.update(bufferPointer: $0) }
            withUnsafeBytes(of: current.length.bigEndian) { total.update(bufferPointer: $0) }
            total.update(data: Data(current.hasher.finalize()))
            self.current = nil
        }

        mutating func finish() -> (Data, Int64) {
            close()
            return (Data(total.finalize()), length)
        }
    }

    /// Runs `work` for every asset on up to `parallelReads` threads, keeping the order.
    private func parallel<T: Sendable>(_ items: [PhotoAsset], cancellation: DuplicateFinder.Cancellation,
                                       work: @escaping @Sendable (PhotoAsset) -> T) -> [T?] {
        guard !items.isEmpty else { return [] }
        let next = OSAllocatedUnfairLock(initialState: 0)
        let results = OSAllocatedUnfairLock(initialState: [T?](repeating: nil, count: items.count))
        DispatchQueue.concurrentPerform(iterations: max(1, min(parallelReads, items.count))) { _ in
            while !cancellation.isCancelled {
                let index = next.withLock { value -> Int in
                    defer { value += 1 }
                    return value
                }
                guard index < items.count else { return }
                let value = work(items[index])
                results.withLock { $0[index] = value }
            }
        }
        return results.withLock { $0 }
    }
}
