import CryptoKit
import Darwin
import Foundation
import Testing
@testable import DonDep

/// Every test works in its own scratch folder, used as the home folder too, so nothing outside it is read or changed.
struct DuplicateFinderTests {
    /// Bigger than the three samples together, so the whole-file comparison runs.
    private static let length = 300_000

    private func bytes(_ seed: UInt8, count: Int = length) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31) ^ seed })
    }

    @discardableResult
    private func write(_ data: Data, to path: String, in root: TemporaryDirectory) throws -> URL {
        let url = root.path(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func finder(_ root: TemporaryDirectory, exclusions: Exclusions = .none) -> DuplicateFinder {
        var policy = RemovalPolicy(home: root.url)
        policy.exclusions = exclusions
        return DuplicateFinder(roots: [root.url], minimumSize: 100_000, home: root.url, exclusions: exclusions, policy: policy)
    }

    private func names(_ groups: [DuplicateGroup]) -> [Set<String>] {
        groups.map { Set($0.files.map(\.name)) }
    }

    @Test func groupsIdenticalFilesOnly() throws {
        let root = try TemporaryDirectory()
        try write(bytes(1), to: "Documents/report.pdf", in: root)
        try write(bytes(1), to: "Downloads/report (1).pdf", in: root)
        try write(bytes(1), to: "Desktop/renamed.pdf", in: root)
        // Same size, other content.
        try write(bytes(2), to: "Documents/other.pdf", in: root)
        // Same size and the same samples, different between them: only the full hash tells them apart.
        var almost = bytes(1)
        almost[100_000] ^= 0xFF
        try write(almost, to: "Documents/almost.pdf", in: root)
        // Too small to be looked at.
        try write(bytes(1, count: 5_000), to: "Documents/small.txt", in: root)
        try write(bytes(1, count: 5_000), to: "Downloads/small.txt", in: root)

        let groups = finder(root).scan()
        #expect(names(groups) == [["report.pdf", "report (1).pdf", "renamed.pdf"]])
        let group = try #require(groups.first)
        #expect(group.size == Int64(Self.length))
        #expect(group.id.count == 64) // hex SHA-256
        // Kept: outside Downloads and Desktop.
        #expect(group.kept?.url == root.path("Documents/report.pdf"))
        #expect(group.removable.count == 2)
        #expect(group.files.allSatisfy { $0.isRemovable && $0.fingerprint != nil })
        #expect(group.reclaimable == group.removable.reduce(0) { $0 + $1.allocatedSize })
    }

    @Test func samplesAreTheStartMiddleAndEnd() {
        let piece = Int64(DuplicateFinder.pieceLength)
        // Covered by the pieces: read whole, once.
        #expect(DuplicateFinder.sampleRanges(size: 3 * piece) == [0 ..< 3 * piece])
        #expect(DuplicateFinder.sampleRanges(size: 1) == [0 ..< 1])
        for size: Int64 in [3 * piece + 1, 300_000, 1_000_000, 4_194_304, 7_777_777_777] {
            let ranges = DuplicateFinder.sampleRanges(size: size)
            #expect(ranges.count == 3 && ranges.allSatisfy { $0.count == piece })
            #expect(ranges[0].lowerBound == 0 && ranges[2].upperBound == size)
            // The middle is on a block boundary, apart from the other two, and near the middle.
            #expect(ranges[1].lowerBound % 4_096 == 0 && ranges[1].lowerBound >= ranges[0].upperBound && ranges[1].upperBound <= ranges[2].lowerBound)
            #expect(abs(ranges[1].lowerBound + piece / 2 - size / 2) <= 4_096)
        }
    }

    @Test func filesDifferingInTheMiddleAreToldApartBySamples() throws {
        let root = try TemporaryDirectory()
        // Alike at both ends, different in the middle (camera clips, disk images): the samples settle it.
        var middle = bytes(3)
        middle[Self.length / 2] ^= 0xFF
        try write(bytes(3), to: "a/one.mov", in: root)
        try write(middle, to: "b/two.mov", in: root)
        let last = LastProgress()
        #expect(finder(root).scan { last.value = $0 }.isEmpty)
        #expect(last.value?.bytesRead == Int64(2 * DuplicateFinder.sampleLength))
    }

    @Test func smallFilesAreReadWholeOnce() throws {
        let root = try TemporaryDirectory()
        let small = 40_000
        try write(bytes(3, count: small), to: "a/one.bin", in: root)
        try write(bytes(3, count: small), to: "b/two.bin", in: root)
        try write(bytes(4, count: small), to: "b/three.bin", in: root)
        let last = LastProgress()
        let found = DuplicateFinder(roots: [root.url], minimumSize: 10_000, home: root.url, exclusions: .none, policy: RemovalPolicy(home: root.url))
            .scan { last.value = $0 }
        #expect(names(found) == [["one.bin", "two.bin"]])
        // Each file read once, and the group named by the SHA-256 of the content.
        #expect(last.value?.bytesRead == Int64(3 * small))
        #expect(found.first?.id == SHA256.hash(data: bytes(3, count: small)).map { String(format: "%02x", $0) }.joined())
    }

    @Test func samplesCountTheSizeAndPlaces() throws {
        let root = try TemporaryDirectory()
        // The same bytes at every sample, but different sizes, so different places for the middle and end.
        let a = try write(Data(count: 200_000), to: "a.bin", in: root)
        let b = try write(Data(count: 204_096), to: "b.bin", in: root)
        var info = stat()
        try #require(lstat(a.path, &info) == 0)
        let first = DuplicateFinder.sampleDigest(of: DuplicateFinder.Candidate(path: a.path, info: info))
        try #require(lstat(b.path, &info) == 0)
        let second = DuplicateFinder.sampleDigest(of: DuplicateFinder.Candidate(path: b.path, info: info))
        #expect(first != nil && second != nil && first != second)
    }

    @Test func hardLinksAreOneFile() throws {
        let root = try TemporaryDirectory()
        let original = try write(bytes(5), to: "Movies/clip.mov", in: root)
        try FileManager.default.createDirectory(at: root.path("Desktop"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: original, to: root.path("Desktop/clip link.mov"))
        // Two links to one file are not duplicates.
        #expect(finder(root).scan().isEmpty)

        // A real copy is, and the hard-linked file is listed once and can't be removed (that would free nothing).
        try write(bytes(5), to: "Downloads/clip copy.mov", in: root)
        let groups = finder(root).scan()
        let group = try #require(groups.first)
        #expect(groups.count == 1 && group.files.count == 2)
        let linked = try #require(group.files.first { $0.name != "clip copy.mov" })
        #expect(linked.blocker == RemovalPolicy.Refusal.hardLinked.description)
        // A copy that stays anyway is the one kept.
        #expect(group.keep == linked.url)
        #expect(group.removable.map(\.name) == ["clip copy.mov"])
    }

    @Test func clonesAlreadyShareTheirSpace() throws {
        let root = try TemporaryDirectory()
        let original = try write(bytes(6), to: "Movies/render.mov", in: root)
        let clone = root.path("Movies/Backup/render.mov")
        try FileManager.default.createDirectory(at: clone.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #require(clonefile(original.path, clone.path, 0) == 0)
        try write(bytes(6), to: "Downloads/render.mov", in: root)

        let group = try #require(finder(root).scan().first)
        #expect(group.files.count == 3)
        let clones = group.files.filter { $0.blocker == DuplicateFinder.cloneNote }
        #expect(Set(clones.map(\.url)) == [original, clone])
        #expect(clones.contains { $0.url == group.keep })
        #expect(group.removable.map(\.url) == [root.path("Downloads/render.mov")])

        // Clones alone free nothing: shown, but nothing can be selected.
        try FileManager.default.removeItem(at: root.path("Downloads/render.mov"))
        let shared = try #require(finder(root).scan().first)
        #expect(shared.removable.isEmpty && shared.reclaimable == 0)
    }

    @Test func skipsHiddenLibraryPackagesAndIgnoredItems() throws {
        let root = try TemporaryDirectory()
        try write(bytes(7), to: "Documents/keep.bin", in: root)
        try write(bytes(7), to: "Library/Caches/cache.bin", in: root)
        try write(bytes(7), to: ".hidden/secret.bin", in: root)
        try write(bytes(7), to: "Documents/.dotfile.bin", in: root)
        try write(bytes(7), to: "Applications/Tool.app/Contents/Resources/blob.bin", in: root)
        try write(bytes(7), to: "Pictures/Library.photoslibrary/originals/blob.bin", in: root)
        try write(bytes(7), to: "Ignored/copy.bin", in: root)
        try write(bytes(7), to: "Downloads/ignored file.bin", in: root)
        try FileManager.default.createDirectory(at: root.path("Desktop"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.path("Desktop/link.bin"), withDestinationURL: root.path("Documents/keep.bin"))
        let exclusions = Exclusions([root.path("Ignored").path, root.path("Downloads/ignored file.bin").path])
        #expect(finder(root, exclusions: exclusions).scan().isEmpty)

        // Without the ignore list, the ignored copies are found.
        #expect(names(finder(root).scan()) == [["keep.bin", "copy.bin", "ignored file.bin"]])
    }

    @Test func skipsGitWorkingTreesAndDependencyFolders() throws {
        let root = try TemporaryDirectory()
        try write(bytes(9), to: "Documents/model.bin", in: root)
        try write(bytes(9), to: "Documents/app/node_modules/pkg/model.bin", in: root)
        try write(bytes(9), to: "Documents/ios/Pods/Lib/model.bin", in: root)
        try write(bytes(9), to: "Documents/repo/assets/model.bin", in: root)
        try FileManager.default.createDirectory(at: root.path("Documents/repo/.git"), withIntermediateDirectories: true)
        // A linked worktree or submodule marks itself with a `.git` file.
        try write(bytes(9), to: "Documents/worktree/model.bin", in: root)
        try write(Data("gitdir: ../repo/.git/worktrees/w".utf8), to: "Documents/worktree/.git", in: root)
        #expect(finder(root).scan().isEmpty)

        try write(bytes(9), to: "Downloads/model.bin", in: root)
        #expect(names(finder(root).scan()) == [["model.bin"]])
        #expect(finder(root).scan().first?.files.count == 2)
    }

    @Test func skipsDeveloperAndSystemFiles() throws {
        let root = try TemporaryDirectory()
        // The same bytes everywhere: only the two pictures are offered.
        try write(bytes(11), to: "Pictures/photo.png", in: root)
        try write(bytes(11), to: "Downloads/photo copy.png", in: root)
        for path in ["Documents/App/Sources/main.swift", "Desktop/App copy/Sources/main.swift", "Documents/App/config.JSON",
                     "Documents/App/Info.plist", "Documents/build/libCore.dylib", "Documents/build/libCore.a", "Downloads/report.pdf.crdownload",
                     "Documents/App/en.lproj/blob.bin", "Documents/App/Assets.xcassets/Icon.imageset/icon.bin",
                     "Documents/App.dSYM/Contents/Resources/DWARF/App", "Documents/Disk.sparsebundle/bands/0",
                     "Documents/Lib.framework/Versions/A/Lib", "Documents/tool/__pycache__/cache.bin", "Documents/DerivedData/App/x.bin"] {
            try write(bytes(11), to: path, in: root)
        }
        #expect(names(finder(root).scan()) == [["photo.png", "photo copy.png"]])
        #expect(finder(root).scan().first?.kind == .pictures)
    }

    @Test func rootsMustBeRealFoldersInHomeOutsideLibrary() throws {
        let root = try TemporaryDirectory()
        for folder in ["Documents/Work", "Library/Caches", "Movies"] {
            try FileManager.default.createDirectory(at: root.path(folder), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: root.path("Linked"), withDestinationURL: root.path("Movies"))
        let other = try TemporaryDirectory()
        let roots = DuplicateFinder.usableRoots([root.path("Documents"), root.path("Documents/Work"), root.path("Library/Caches"),
                                                 root.path("Linked"), root.path("Movies"), root.path("Missing"), other.url], home: root.url)
        #expect(roots.map(\.lastPathComponent) == ["Documents", "Movies"])
    }

    @Test func datalessFilesAreNeverRead() {
        let dataless = UInt32(SF_DATALESS)
        #expect(DuplicateFinder.skipReason(name: "movie.mov", size: 5_000_000, flags: dataless, minimumSize: 1_000_000) == .dataless)
        #expect(DuplicateFinder.skipReason(name: "movie.mov", size: 5_000_000, flags: 0, minimumSize: 1_000_000) == nil)
        #expect(DuplicateFinder.skipReason(name: ".movie.mov", size: 5_000_000, flags: 0, minimumSize: 1_000_000) == .hidden)
        #expect(DuplicateFinder.skipReason(name: "movie.mov", size: 5_000_000, flags: UInt32(UF_HIDDEN), minimumSize: 1_000_000) == .hidden)
        #expect(DuplicateFinder.skipReason(name: "movie.mov", size: 999_999, flags: 0, minimumSize: 1_000_000) == .tooSmall)
        #expect(DuplicateFinder.skipReason(name: "empty", size: 0, flags: 0, minimumSize: 0) == .tooSmall)
    }

    @Test func refusesToReadAFileThatChanged() throws {
        let root = try TemporaryDirectory()
        let url = try write(bytes(8), to: "a.bin", in: root)
        var info = stat()
        try #require(lstat(url.path, &info) == 0)
        let candidate = DuplicateFinder.Candidate(path: url.path, info: info)
        #expect(DuplicateFinder.contentDigest(of: candidate) != nil)
        #expect(DuplicateFinder.sampleDigest(of: candidate) != nil)
        try bytes(9).write(to: url)
        #expect(DuplicateFinder.contentDigest(of: candidate) == nil)
    }

    @Test func readersFollowTheDisk() {
        let ssd = VolumeFacts(isLocal: true, isInternal: true, isRemovable: false, medium: .solidState)
        #expect(ssd.readers == 4)
        var disk = ssd
        disk.medium = .rotational
        #expect(disk.readers == 1)
        disk = ssd
        disk.medium = .unknown
        #expect(disk.readers == 1)
        disk = ssd
        disk.isInternal = false
        #expect(disk.readers == 1)
        disk = ssd
        disk.isRemovable = true
        #expect(disk.readers == 1)
        disk = ssd
        disk.isLocal = false
        #expect(disk.readers == 1)
        #expect(VolumeFacts().readers == 1)
        // A Fusion Drive reports both; any hard disk makes it rotational.
        #expect(VolumeFacts.medium(types: ["Solid State"]) == .solidState)
        #expect(VolumeFacts.medium(types: ["Solid State", "Rotational"]) == .rotational)
        #expect(VolumeFacts.medium(types: []) == .unknown)
        #expect(VolumeFacts.medium(types: ["Solid State", "Something New"]) == .unknown)
        // Several folders: the fewest readers any of them allows.
        let roots = [URL(filePath: "/a"), URL(filePath: "/b")]
        #expect(DuplicateFinder.readers(for: roots) { $0.path == "/b" ? disk : ssd } == 1)
        #expect(DuplicateFinder.readers(for: roots) { _ in ssd } == 4)
        #expect(DuplicateFinder.readers(for: []) { _ in ssd } == 1)
        // The real disk of a temporary folder answers without failing.
        #expect(VolumeFacts.of(FileManager.default.temporaryDirectory).isLocal == true)
    }

    /// Groups of 1 to 5 copies of 120 to 600 KB: sizes and savings all different.
    private func ladder(_ root: TemporaryDirectory) throws {
        for step in 1 ... 5 {
            for copy in 0 ... step { try write(bytes(UInt8(20 + step), count: step * 120_000), to: "c\(copy)/file\(step).bin", in: root) }
        }
    }

    @Test func handsOnGroupsBiggestFirstInTheirFinalOrder() throws {
        let root = try TemporaryDirectory()
        try ladder(root)
        // The biggest files, but clones of each other: they free nothing, so they come last.
        let original = try write(bytes(30, count: 900_000), to: "Movies/render.mov", in: root)
        try #require(clonefile(original.path, root.path("Movies/render copy.mov").path, 0) == 0)
        // Equal savings and sizes: still one order, whatever the timing.
        try write(bytes(31, count: 250_000), to: "x/same1.bin", in: root)
        try write(bytes(31, count: 250_000), to: "y/same1.bin", in: root)
        try write(bytes(32, count: 250_000), to: "x/same2.bin", in: root)
        try write(bytes(32, count: 250_000), to: "y/same2.bin", in: root)

        for readers in [1, 4] {
            var scanner = finder(root)
            scanner.parallelReads = readers
            let handed = HandedGroups()
            let groups = scanner.scan(found: { handed.append($0) })
            #expect(handed.ids == groups.map(\.id))
            #expect(groups.count == 8)
            for (a, b) in zip(groups, groups.dropFirst()) {
                #expect((a.reclaimable, a.size) >= (b.reclaimable, b.size))
            }
            #expect(groups.last?.files.count == 2 && groups.last?.reclaimable == 0)
            #expect(groups.first?.files.count == 6)
            #expect(scanner.scan().map(\.id) == groups.map(\.id))
        }
    }

    @Test func aGroupArrivesBeforeTheScanEnds() throws {
        let root = try TemporaryDirectory()
        try ladder(root)
        var scanner = finder(root)
        scanner.parallelReads = 1
        let cancellation = DuplicateFinder.Cancellation()
        let handed = HandedGroups()
        // Stopped as soon as the first group arrives: it is the one that frees the most.
        let groups = scanner.scan(cancellation: cancellation, found: { group in
            handed.append(group)
            cancellation.cancel()
        })
        #expect(groups.isEmpty)
        #expect(handed.groups.count == 1 && handed.groups.first?.files.count == 6)
    }

    @Test func reportsProgressAndStops() throws {
        let root = try TemporaryDirectory()
        try write(bytes(10), to: "a/one.bin", in: root)
        try write(bytes(10), to: "b/two.bin", in: root)
        let last = LastProgress()
        #expect(finder(root).scan { last.value = $0 }.count == 1)
        let progress = try #require(last.value)
        #expect(progress.stage == .checking && progress.fraction == 1)
        #expect(progress.filesToCompare == 2 && progress.filesCompared == 2 && progress.candidates == 2)
        #expect(progress.bytesRead == progress.bytesToRead)

        let cancellation = DuplicateFinder.Cancellation()
        cancellation.cancel()
        #expect(finder(root).scan(cancellation: cancellation).isEmpty)
    }
}

private final class HandedGroups: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [DuplicateGroup] = []
    var groups: [DuplicateGroup] { lock.withLock { stored } }
    var ids: [String] { groups.map(\.id) }
    func append(_ group: DuplicateGroup) { lock.withLock { stored.append(group) } }
}

/// Stands in for FSEvents: starts or refuses as told, and hands batches to the cache when asked.
private final class FakeWatcher: ChangeWatcher, @unchecked Sendable {
    let root: String
    let handler: @Sendable (FolderWatcher.Batch) -> Void
    let starts: Bool
    var stopped = false

    init(root: String, starts: Bool, handler: @escaping @Sendable (FolderWatcher.Batch) -> Void) {
        self.root = root
        self.starts = starts
        self.handler = handler
    }

    func startWatching() -> Bool { starts }
    func flushEvents() {}
    func stopWatching() { stopped = true }
}

private final class FakeWatchers: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [FakeWatcher] = []
    var starts = true
    var all: [FakeWatcher] { lock.withLock { made } }

    func make(root: String, handler: @escaping @Sendable (FolderWatcher.Batch) -> Void) -> any ChangeWatcher {
        let watcher = FakeWatcher(root: root, starts: lock.withLock { starts }, handler: handler)
        lock.withLock { made.append(watcher) }
        return watcher
    }
}

struct DuplicateHashCacheTests {
    private func bytes(_ seed: UInt8, count: Int = 300_000) -> Data {
        Data((0 ..< count).map { UInt8(truncatingIfNeeded: $0 &* 31) ^ seed })
    }

    @discardableResult
    private func write(_ data: Data, to path: String, in root: TemporaryDirectory) throws -> URL {
        let url = root.path(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        return url
    }

    private func scan(_ root: TemporaryDirectory, cache: DuplicateHashCache) -> (groups: [DuplicateGroup], read: Int64) {
        var finder = DuplicateFinder(roots: [root.url], minimumSize: 100_000, home: root.url, exclusions: .none, policy: RemovalPolicy(home: root.url))
        finder.cache = cache
        let last = LastProgress()
        let groups = finder.scan { last.value = $0 }
        return (groups, last.value?.bytesRead ?? -1)
    }

    private func tree(_ root: TemporaryDirectory) throws {
        try write(bytes(1), to: "a/one.bin", in: root)
        try write(bytes(1), to: "b/one.bin", in: root)
        try write(bytes(2), to: "a/other.bin", in: root)
        try write(bytes(3, count: 200_000), to: "a/two.bin", in: root)
        try write(bytes(3, count: 200_000), to: "b/two.bin", in: root)
    }

    @Test func scanningAgainReadsNothingUnchanged() throws {
        let root = try TemporaryDirectory()
        try tree(root)
        let watchers = FakeWatchers()
        let cache = DuplicateHashCache(makeWatcher: watchers.make)
        let first = scan(root, cache: cache)
        #expect(first.groups.count == 2 && first.read > 0)
        #expect(cache.count == 5)
        let again = scan(root, cache: cache)
        #expect(again.read == 0)
        #expect(again.groups.map(\.id) == first.groups.map(\.id))
        #expect(again.groups.map { Set($0.files.map(\.url)) } == first.groups.map { Set($0.files.map(\.url)) })
        // One watcher for the one folder, kept running between scans.
        #expect(watchers.all.count == 1 && !watchers.all[0].stopped)
    }

    @Test func aFileWrittenWithItsOldDateIsReadAgain() throws {
        let root = try TemporaryDirectory()
        try tree(root)
        let cache = DuplicateHashCache(makeWatcher: FakeWatchers().make)
        _ = scan(root, cache: cache)
        // Same file, size and modification time, other content: only the status change time tells, and it can't be set back.
        let url = root.path("b/one.bin")
        var before = stat(), after = stat()
        try #require(lstat(url.path, &before) == 0)
        let handle = try FileHandle(forWritingTo: url)
        try handle.write(contentsOf: bytes(2))
        try handle.close()
        var times = [before.st_atimespec, before.st_mtimespec]
        try #require(utimensat(AT_FDCWD, url.path, &times, 0) == 0)
        try #require(lstat(url.path, &after) == 0)
        try #require(after.st_ino == before.st_ino && after.st_size == before.st_size)
        try #require(after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec && after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec)
        let again = scan(root, cache: cache)
        #expect(again.read > 0)
        #expect(Set(again.groups.flatMap { $0.files.map(\.name) }) == ["one.bin", "other.bin", "two.bin"])
        #expect(again.groups.contains { Set($0.files.map(\.url)) == [root.path("a/other.bin"), url] })
    }

    @Test func nothingIsReusedWithoutWatching() throws {
        let root = try TemporaryDirectory()
        try tree(root)
        let watchers = FakeWatchers()
        watchers.starts = false
        let cache = DuplicateHashCache(makeWatcher: watchers.make)
        let first = scan(root, cache: cache)
        #expect(cache.count == 0)
        #expect(scan(root, cache: cache).read == first.read)
    }

    @Test func changedFoldersAndLostEventsAreForgotten() throws {
        let root = try TemporaryDirectory()
        try tree(root)
        let watchers = FakeWatchers()
        let cache = DuplicateHashCache(makeWatcher: watchers.make)
        _ = scan(root, cache: cache)
        let watcher = try #require(watchers.all.first)
        // A change in b: only b's files are read again (b/one.bin and b/two.bin).
        watcher.handler(FolderWatcher.Batch(changes: [SpaceChange(path: root.path("b").path + "/")]))
        #expect(cache.count == 3)
        #expect(scan(root, cache: cache).read == Int64(2 * DuplicateFinder.sampleLength) + 300_000 + 200_000)
        // A deep change forgets everything under it.
        watcher.handler(FolderWatcher.Batch(changes: [SpaceChange(path: root.url.path, isDeep: true)]))
        #expect(cache.count == 0)
        _ = scan(root, cache: cache)
        #expect(cache.count == 5)
        // Lost events: everything is forgotten, and watching starts over at the next scan.
        watcher.handler(FolderWatcher.Batch(isIncomplete: true))
        #expect(cache.count == 0)
        let first = scan(root, cache: cache)
        #expect(first.read > 0 && watcher.stopped && watchers.all.count == 2)
        #expect(scan(root, cache: cache).read == 0)
    }

    @Test func memoryStaysBounded() throws {
        let root = try TemporaryDirectory()
        try tree(root)
        let cache = DuplicateHashCache(capacity: 3, makeWatcher: FakeWatchers().make)
        _ = scan(root, cache: cache)
        #expect(cache.count == 3)
        // Files no longer there are forgotten after the next scan.
        let big = DuplicateHashCache(makeWatcher: FakeWatchers().make)
        _ = scan(root, cache: big)
        try FileManager.default.removeItem(at: root.path("b/two.bin"))
        _ = scan(root, cache: big)
        #expect(big.count == 3)
    }

    @Test func folderWatcherReportsChanges() throws {
        let root = try TemporaryDirectory()
        try tree(root)
        let cache = DuplicateHashCache()
        _ = scan(root, cache: cache)
        #expect(cache.count == 5)
        try bytes(9).write(to: root.path("a/other.bin"))
        // FSEvents takes a moment; each scan start hands on what it has. Writing the tree just before watching began
        // may still be reported (for b too): that only forgets more. At most b's 2 files may stay, so a's 3 are gone.
        var waited = 0.0
        while cache.count > 2, waited < 15 {
            Thread.sleep(forTimeInterval: 0.2)
            waited += 0.2
            _ = cache.begin(roots: [root.url.path])
        }
        #expect(cache.count <= 2)
    }
}

private final class LastProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: DuplicateFinder.Progress?
    var value: DuplicateFinder.Progress? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

struct KeepChoiceTests {
    private let home = URL(filePath: "/Users/someone")
    private let day = 86_400.0

    private func file(_ path: String, created: Double, blocker: String? = nil) -> DuplicateFile {
        DuplicateFile(url: home.appending(path: path), size: 10, allocatedSize: 4_096,
                      created: Date(timeIntervalSince1970: created * day), modified: .now, blocker: blocker)
    }

    @Test func prefersOrganisedPlacesThenOriginalNamesThenOldest() {
        // Documents beats an older copy in Downloads.
        #expect(KeepChoice.preferred([file("Downloads/a.pdf", created: 1), file("Documents/a.pdf", created: 5)], home: home)
            == home.appending(path: "Documents/a.pdf"))
        // Desktop beats Downloads.
        #expect(KeepChoice.preferred([file("Downloads/a.pdf", created: 1), file("Desktop/a.pdf", created: 5)], home: home)
            == home.appending(path: "Desktop/a.pdf"))
        // Same folder: the name that isn't a copy name, even if it is newer.
        #expect(KeepChoice.preferred([file("Downloads/a (1).pdf", created: 1), file("Downloads/a.pdf", created: 5)], home: home)
            == home.appending(path: "Downloads/a.pdf"))
        // Otherwise the oldest; an unknown date never wins.
        #expect(KeepChoice.preferred([file("Music/b.wav", created: 9), file("Movies/b.wav", created: 3)], home: home)
            == home.appending(path: "Movies/b.wav"))
        let unknown = DuplicateFile(url: home.appending(path: "Music/c.wav"), size: 10, allocatedSize: 4_096, created: .distantFuture, modified: .now)
        #expect(KeepChoice.preferred([unknown, file("Pictures/c.wav", created: 9)], home: home) == home.appending(path: "Pictures/c.wav"))
        // A copy that can't be removed stays anyway, so it is kept.
        #expect(KeepChoice.preferred([file("Documents/d.pdf", created: 1), file("Downloads/d copy.pdf", created: 9, blocker: "locked")],
                                     home: home) == home.appending(path: "Downloads/d copy.pdf"))
    }

    @Test func keepRulesPickByCreationDateOrFolder() {
        let files = [file("Documents/a.mov", created: 5), file("Downloads/a.mov", created: 9), file("Desktop/Old/a.mov", created: 2),
                     DuplicateFile(url: home.appending(path: "Movies/a.mov"), size: 10, allocatedSize: 4_096, created: .distantFuture, modified: .now)]
        #expect(KeepChoice.pick(.automatic, in: files, home: home) == home.appending(path: "Documents/a.mov"))
        #expect(KeepChoice.pick(.newest, in: files, home: home) == home.appending(path: "Downloads/a.mov"))
        // An unknown date is never the oldest.
        #expect(KeepChoice.pick(.oldest, in: files, home: home) == home.appending(path: "Desktop/Old/a.mov"))
        #expect(KeepChoice.pick(.inFolder(home.appending(path: "Desktop")), in: files, home: home) == home.appending(path: "Desktop/Old/a.mov"))
        // Inside the folder, not merely starting with its name; and none there leaves the group alone.
        #expect(KeepChoice.pick(.inFolder(home.appending(path: "Desk")), in: files, home: home) == nil)
        #expect(KeepChoice.pick(.inFolder(home.appending(path: "Music")), in: files, home: home) == nil)
        // Equal dates keep the automatic order.
        let tied = [file("Downloads/b.pdf", created: 3), file("Documents/b.pdf", created: 3)]
        #expect(KeepChoice.pick(.newest, in: tied, home: home) == home.appending(path: "Documents/b.pdf"))
        #expect(KeepChoice.pick(.oldest, in: tied, home: home) == home.appending(path: "Documents/b.pdf"))
    }

    @Test func recognisesCopyNames() {
        #expect(KeepChoice.copyBase("report copy") == "report")
        #expect(KeepChoice.copyBase("report copy 2") == "report")
        #expect(KeepChoice.copyBase("report (1)") == "report")
        #expect(KeepChoice.copyBase("report-2") == "report")
        #expect(KeepChoice.copyBase("report 3") == "report")
        #expect(KeepChoice.copyBase("report bản sao") == "report")
        #expect(KeepChoice.copyBase("report") == nil)
        // Only a copy of another name in the group counts.
        #expect(!KeepChoice.isCopyName("img 2", among: ["img 2", "holiday"]))
        #expect(KeepChoice.isCopyName("img 2", among: ["img 2", "img"]))
    }
}

struct DuplicateKindTests {
    @Test func kindsComeFromTheFileType() {
        let expected: [(String, DuplicateKind)] = [
            ("jpg", .pictures), ("HEIC", .pictures), ("png", .pictures), ("nef", .pictures),
            ("mov", .videos), ("MP4", .videos), ("m4v", .videos),
            ("wav", .audio), ("mp3", .audio), ("m4a", .audio),
            ("pdf", .documents), ("docx", .documents), ("pages", .documents), ("txt", .documents),
            ("zip", .archives), ("7z", .archives), ("tar", .archives), ("gz", .archives),
            ("dmg", .installers), ("pkg", .installers), ("xip", .installers), ("iso", .installers), ("app", .installers),
            ("fig", .other), ("bin", .other), ("", .other), ("someunknownext", .other),
        ]
        for (ext, kind) in expected {
            #expect(DuplicateKind.of(extension: ext) == kind, "\(ext)")
        }
        // A renamed copy doesn't hide what the group holds.
        let files = ["Downloads/export", "Pictures/export.jpg"].map {
            DuplicateFile(url: URL(filePath: "/Users/someone/\($0)"), size: 1, allocatedSize: 1, created: .now, modified: .now)
        }
        #expect(DuplicateKind.of(files) == .pictures)
    }

    @Test func developerFilesAreRecognisedByExtensionAndFolder() {
        for name in ["main.swift", "Config.JSON", "Info.plist", "ci.yml", "libz.dylib", "core.a", "index.ts", "app.min.js", "Model.xcstrings",
                     "Assets.car", "movie.mov.crdownload", "Podfile.lock"] {
            #expect(DeveloperFiles.skipsFile(named: name), "\(name)")
        }
        for name in ["photo.png", "Makefile", "report.pdf", "song.mp3", "model.obj", ".swift"] {
            #expect(!DeveloperFiles.skipsFile(named: name), "\(name)")
        }
        for name in ["en.lproj", "Assets.xcassets", "App.dSYM", "Lib.framework", "Disk.sparsebundle", "App.xcodeproj", "DerivedData", "__pycache__"] {
            #expect(DeveloperFiles.skipsFolder(named: name), "\(name)")
        }
        for name in ["Photos", "Projects", "build", "Sources"] {
            #expect(!DeveloperFiles.skipsFolder(named: name), "\(name)")
        }
    }
}

struct DuplicateBenchmarkTests {
    /// `DONDEP_DUPLICATES_BENCHMARK=1 swift test --filter DuplicateBenchmarkTests` scans the real ~/Downloads twice, read only
    /// (nothing is removed, and iCloud placeholders are skipped, never downloaded), and prints counts and times.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_DUPLICATES_BENCHMARK"] != nil))
    func downloadsScan() {
        let downloads = FileFacts.userHome.appending(path: "Downloads", directoryHint: .isDirectory)
        // The second run reuses what the first read, as a scan again in the app does.
        var finder = DuplicateFinder(roots: [downloads])
        finder.cache = DuplicateHashCache()
        for pass in ["first", "second"] {
            let last = LastProgress()
            let start = ContinuousClock.now
            let groups = finder.scan { last.value = $0 }
            let elapsed = ContinuousClock.now - start
            let progress = last.value ?? DuplicateFinder.Progress()
            let copies = groups.reduce(0) { $0 + $1.files.count }
            let reclaimable = groups.reduce(0) { $0 + $1.reclaimable }
            print("Duplicates (\(pass) run): \(progress.itemsVisited) items, \(progress.candidates) files of 1 MB or more, "
                + "\(progress.filesToCompare) sharing a size, read \(ByteFormat.string(progress.bytesRead)); "
                + "\(groups.count) groups, \(copies) copies, \(ByteFormat.string(reclaimable)) reclaimable; \(elapsed)")
        }
    }
}

/// `DONDEP_BENCHMARK=1 swift test --filter DuplicateScanBenchmarkTests` builds temporary trees of same-size files and
/// prints how long a duplicate scan takes and how much it reads (warm disk cache, so mostly hashing time).
struct DuplicateScanBenchmarkTests {
    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    /// Pseudo-random bytes, different for every seed.
    private static func noise(_ seed: UInt64, count: Int) -> Data {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        var data = Data(count: count)
        data.withUnsafeMutableBytes { raw in
            let words = raw.bindMemory(to: UInt64.self)
            for index in words.indices {
                state ^= state << 13
                state ^= state >> 7
                state ^= state << 17
                words[index] = state
            }
        }
        return data
    }

    private static func run(_ name: String, root: URL, expectedGroups: Int) {
        var times: [Double] = [], firsts: [Double] = []
        var read: Int64 = 0
        for _ in 0 ..< 5 {
            let last = BenchmarkProgress()
            let first = BenchmarkProgress()
            let start = ContinuousClock.now
            let groups = DuplicateFinder(roots: [root], minimumSize: 1_000_000, home: root, exclusions: .none, policy: nil)
                .scan(progress: { last.value = $0 }, found: { _ in first.mark(Self.seconds(ContinuousClock.now - start)) })
            times.append(seconds(ContinuousClock.now - start))
            firsts.append(first.seconds ?? times.last!)
            read = last.value?.bytesRead ?? 0
            #expect(groups.count == expectedGroups, "\(name)")
        }
        let median = times.sorted()[2], first = firsts.sorted()[2]
        print("Duplicates benchmark, \(name): median \(Int(median * 1_000)) ms (first group \(Int(first * 1_000)) ms), read "
            + "\(ByteFormat.string(read)), \(DuplicateFinder.readers(for: [root])) readers")

        // Scanning again with the session's cache reads only what changed.
        let cache = DuplicateHashCache()
        var finder = DuplicateFinder(roots: [root], minimumSize: 1_000_000, home: root, exclusions: .none, policy: nil)
        finder.cache = cache
        _ = finder.scan()
        let last = BenchmarkProgress()
        let start = ContinuousClock.now
        #expect(finder.scan { last.value = $0 }.count == expectedGroups)
        print("Duplicates benchmark, \(name), scanned again: \(Int(seconds(ContinuousClock.now - start) * 1_000)) ms, read "
            + "\(ByteFormat.string(last.value?.bytesRead ?? 0))")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_BENCHMARK"] != nil))
    func sameSizeTrees() throws {
        let temporary = try TemporaryDirectory()
        // 1,500 different files of one size: only the samples are read.
        let different = temporary.path("different")
        try FileManager.default.createDirectory(at: different, withIntermediateDirectories: true)
        for index in 0 ..< 1_500 { try Self.noise(UInt64(index + 1), count: 1_200_000).write(to: different.appending(path: "f\(index).bin")) }
        // 300 files of 4 MiB alike at both ends, different in the middle (camera clips, disk images).
        let middles = temporary.path("middles")
        try FileManager.default.createDirectory(at: middles, withIntermediateDirectories: true)
        var base = Self.noise(99_999, count: 4 << 20)
        for index in 0 ..< 300 {
            base.replaceSubrange(2 << 20 ..< (2 << 20) + 8, with: withUnsafeBytes(of: UInt64(index)) { Data($0) })
            try base.write(to: middles.appending(path: "clip\(index).mov"))
        }
        // 100 groups of 3 copies of 4 MiB: everything is read in full.
        let copies = temporary.path("copies")
        for group in 0 ..< 100 {
            let data = Self.noise(UInt64(10_000 + group), count: 4 << 20)
            for copy in 0 ..< 3 {
                let folder = copies.appending(path: "c\(copy)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try data.write(to: folder.appending(path: "g\(group).bin"))
            }
        }
        Self.run("1,500 different files of 1.2 MB", root: different, expectedGroups: 0)
        Self.run("300 files of 4 MiB differing in the middle", root: middles, expectedGroups: 0)
        Self.run("100 groups of 3 copies of 4 MiB", root: copies, expectedGroups: 100)
    }
}

private final class BenchmarkProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: DuplicateFinder.Progress?
    private var firstSeconds: Double?
    var value: DuplicateFinder.Progress? {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    var seconds: Double? { lock.withLock { firstSeconds } }
    func mark(_ seconds: Double) { lock.withLock { if firstSeconds == nil { firstSeconds = seconds } } }
}

@MainActor
struct DuplicatesModelTests {
    private let home = URL(filePath: "/Users/someone")

    private func group(_ id: String, _ paths: [String], blocked: Set<String> = []) -> DuplicateGroup {
        let files = paths.enumerated().map { index, path in
            DuplicateFile(url: home.appending(path: path), size: 2_000_000, allocatedSize: 2_000_000,
                          created: Date(timeIntervalSince1970: Double(index) * 86_400), modified: .now,
                          blocker: blocked.contains(path) ? "blocked" : nil)
        }
        return DuplicateFinder.makeGroup(files, id: id, home: home)!
    }

    private func model(_ groups: [DuplicateGroup]) -> DuplicatesModel {
        let model = DuplicatesModel(defaults: nil, home: home, roots: [])
        model.show(groups)
        return model
    }

    @Test func oneCopyAlwaysStays() throws {
        let model = model([group("a", ["Documents/a.mov", "Downloads/a.mov", "Desktop/a.mov"]),
                           group("b", ["Movies/b.mov", "Movies/b copy.mov"], blocked: ["Movies/b copy.mov"]),
                           group("c", ["Movies/c.mov", "Movies/Backup/c.mov"], blocked: ["Movies/c.mov", "Movies/Backup/c.mov"])])
        let a = try #require(model.groups.first { $0.id == "a" })
        let b = try #require(model.groups.first { $0.id == "b" })
        let c = try #require(model.groups.first { $0.id == "c" })
        // Every copy but the kept one starts selected; a copy that can't be removed never is, and is the one kept.
        #expect(b.keep == home.appending(path: "Movies/b copy.mov"))
        #expect(Set(model.selectedFiles.map(\.url)) == [home.appending(path: "Downloads/a.mov"), home.appending(path: "Desktop/a.mov"),
                                                         home.appending(path: "Movies/b.mov")])
        #expect(c.removable.isEmpty && model.checkState(of: c) == .off)
        model.toggle(c)
        #expect(model.checkState(of: c) == .off)

        // The kept copy can't be selected, one by one or with its group.
        let kept = try #require(a.kept)
        model.toggle(kept, in: a)
        #expect(!model.isSelected(kept))
        model.toggle(a)
        model.toggle(a)
        #expect(model.checkState(of: a) == .on && !model.isSelected(kept))
        model.selectRecommended()
        for group in model.groups {
            #expect(group.allowed(model.selection).count < group.files.count)
            #expect(!model.isSelected(try #require(group.kept)))
        }

        // Keeping another copy selects the previous one in its place.
        let other = try #require(a.files.first { $0.url == home.appending(path: "Desktop/a.mov") })
        model.keep(other, in: "a")
        let updated = try #require(model.groups.first { $0.id == "a" })
        #expect(updated.keep == other.url && !model.isSelected(other) && model.isSelected(kept))
        #expect(updated.allowed(model.selection).count == 2)
    }

    /// A group whose copies were created the given number of days after 1970, `size` bytes each.
    private func dated(_ id: String, _ copies: [(String, Double)], size: Int64 = 2_000_000, blocked: Set<String> = []) -> DuplicateGroup {
        let files = copies.map { path, day in
            DuplicateFile(url: home.appending(path: path), size: size, allocatedSize: size, created: Date(timeIntervalSince1970: day * 86_400),
                          modified: .now, blocker: blocked.contains(path) ? "blocked" : nil)
        }
        return DuplicateFinder.makeGroup(files, id: id, home: home)!
    }

    @Test func filtersByKindWithCountsAndSizes() throws {
        let model = model([dated("photo", [("Pictures/a.jpg", 1), ("Downloads/a.jpg", 2)]),
                           dated("clip", [("Movies/b.mov", 1), ("Downloads/b.mov", 2), ("Desktop/b.mov", 3)], size: 5_000_000),
                           dated("small clip", [("Movies/c.mov", 1), ("Desktop/c.mov", 2)], size: 1_500_000),
                           dated("blob", [("Documents/d.bin", 1), ("Downloads/d.bin", 2)])])
        #expect(model.kindSummaries.map(\.kind) == [.pictures, .videos, .other])
        let videos = try #require(model.kindSummaries.first { $0.kind == .videos })
        #expect(videos.duplicates == 3 && videos.reclaimable == 2 * 5_000_000 + 1_500_000)

        model.kind = .videos
        #expect(Set(model.visibleGroups.map(\.id)) == ["clip", "small clip"])
        #expect(model.selectedFiles.count == 3 && model.duplicateCount == 3)
        // The size filter applies to the counts too.
        model.minimumSizeMB = 10
        #expect(model.kindSummaries.isEmpty && model.visibleGroups.isEmpty)
        model.minimumSizeMB = 1
        model.kind = nil
        #expect(model.visibleGroups.count == 4)
    }

    @Test func selectingAllOnlyTouchesTheGroupsShown() {
        let model = model([dated("photo", [("Pictures/a.jpg", 1), ("Downloads/a.jpg", 2)]),
                           dated("clip", [("Movies/b.mov", 1), ("Downloads/b.mov", 2)])])
        model.kind = .videos
        model.deselectVisible()
        #expect(model.selection == [home.appending(path: "Downloads/a.jpg")])
        model.kind = nil
        model.selectVisible()
        #expect(model.selection == [home.appending(path: "Downloads/a.jpg"), home.appending(path: "Downloads/b.mov")])
    }

    @Test func keepRulesChooseTheCopyAndSelectTheRest() throws {
        let model = model([dated("a", [("Documents/a.mov", 5), ("Downloads/a.mov", 9), ("Desktop/Exports/a.mov", 2)]),
                           dated("b", [("Movies/b.mov", 3), ("Movies/b copy.mov", 7)], blocked: ["Movies/b copy.mov"]),
                           dated("c", [("Music/c.wav", 4), ("Downloads/c.wav", 1)])])
        func kept(_ id: String) -> String? { model.groups.first { $0.id == id }?.keep.path(percentEncoded: false) }
        func checkInvariants() throws {
            for group in model.groups {
                let keep = try #require(group.kept)
                #expect(!model.isSelected(keep))
                #expect(group.allowed(model.selection).count < group.files.count)
                #expect(group.files.filter { !$0.isRemovable }.allSatisfy { !model.isSelected($0) })
            }
        }

        model.deselectAll()
        model.applyKeep(.newest)
        #expect(kept("a") == "/Users/someone/Downloads/a.mov")
        #expect(kept("b") == "/Users/someone/Movies/b copy.mov")
        #expect(kept("c") == "/Users/someone/Music/c.wav")
        // Choosing which copy to keep selects the others again.
        #expect(Set(model.selectedFiles.map(\.name)) == ["a.mov", "b.mov", "c.wav"] && model.selectedFiles.count == 4)
        try checkInvariants()

        model.applyKeep(.oldest)
        #expect(kept("a") == "/Users/someone/Desktop/Exports/a.mov")
        #expect(kept("b") == "/Users/someone/Movies/b.mov")
        #expect(kept("c") == "/Users/someone/Downloads/c.wav")
        // The copy that can't be removed is never selected, whichever copy is kept.
        #expect(!model.selectedFiles.contains { $0.name == "b copy.mov" })
        try checkInvariants()

        // A folder: groups with a copy there keep it, the others keep their choice and are named in the message.
        model.applyKeep(.inFolder(home.appending(path: "Documents")))
        #expect(kept("a") == "/Users/someone/Documents/a.mov")
        #expect(kept("b") == "/Users/someone/Movies/b.mov" && kept("c") == "/Users/someone/Downloads/c.wav")
        #expect(model.lastMessage?.contains("Documents") == true)
        try checkInvariants()

        // One group only, then CLMM's choice again.
        model.applyKeep(.newest, to: ["c"])
        #expect(kept("c") == "/Users/someone/Music/c.wav" && kept("a") == "/Users/someone/Documents/a.mov")
        model.applyKeep(.automatic)
        #expect(model.groups.allSatisfy { $0.keep == KeepChoice.preferred($0.files, home: home) })
        #expect(model.lastMessage == nil)
        try checkInvariants()

        // Only the groups shown are changed.
        model.kind = .audio
        model.applyKeep(.oldest)
        #expect(kept("c") == "/Users/someone/Downloads/c.wav" && kept("a") == "/Users/someone/Documents/a.mov")
    }

    @Test func groupsAreListedAsTheyArrive() throws {
        let model = DuplicatesModel(defaults: nil, home: home, roots: [], hashCache: nil)
        let a = group("a", ["Documents/a.mov", "Downloads/a.mov", "Desktop/a.mov"])
        let b = group("b", ["Movies/b.mov", "Movies/b copy.mov"], blocked: ["Movies/b copy.mov"])
        let c = group("c", ["Music/c.wav", "Downloads/c.wav"])
        model.add(a)
        #expect(model.focusedGroupID == "a")
        #expect(model.selection == Set(a.removable.map(\.url)))
        // What the person changed while the scan goes on stays as it is.
        model.toggle(a)
        #expect(model.checkState(of: a) == .off)
        model.add(b)
        model.add(c)
        model.add(b)
        #expect(model.groups.map(\.id) == ["a", "b", "c"])
        #expect(model.focusedGroupID == "a" && model.checkState(of: a) == .off)
        #expect(model.selection == Set((b.removable + c.removable).map(\.url)))
        for group in model.groups {
            #expect(!model.isSelected(try #require(group.kept)))
            #expect(group.allowed(model.selection).count < group.files.count)
        }
    }

    @Test func scanListsGroupsAndStartsTheReview() async throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 1_100_000, to: "Documents/a.bin")
        try root.write(bytes: 1_100_000, to: "Downloads/a.bin")
        try root.write(bytes: 1_300_000, to: "Documents/b.bin")
        try root.write(bytes: 1_300_000, to: "Desktop/b.bin")
        try root.write(bytes: 1_300_000, to: "Downloads/b.bin")
        let model = DuplicatesModel(defaults: nil, home: root.url, roots: [root.url])
        await model.scan()
        #expect(model.hasScanned && !model.isScanning && model.lastMessage == nil)
        #expect(model.groups.map(\.files.count) == [3, 2])
        #expect(model.focusedGroupID == model.groups.first?.id)
        #expect(model.selection == Set(model.groups.flatMap { $0.removable.map(\.url) }))
        // Scanning again lists the same groups, from what it remembered.
        let first = model.groups.map(\.id)
        await model.scan()
        #expect(model.groups.map(\.id) == first)
    }

    @Test func allowedNeverTakesEveryCopy() {
        let group = group("a", ["Documents/a.mov", "Downloads/a.mov"])
        #expect(group.allowed(Set(group.files.map(\.url))).map(\.url) == [home.appending(path: "Downloads/a.mov")])
        var broken = group
        broken.keep = home.appending(path: "Elsewhere/a.mov") // not one of its files
        #expect(broken.allowed(Set(broken.files.map(\.url))).isEmpty)
    }

    @Test func ignoringACopyUpdatesTheGroups() throws {
        let model = model([group("a", ["Documents/a.mov", "Downloads/a.mov", "Desktop/a.mov"]),
                           group("b", ["Movies/b.mov", "Downloads/b.mov"])])
        model.applyExclusions(Exclusions([home.appending(path: "Documents").path, home.appending(path: "Downloads/b.mov").path]))
        #expect(model.groups.map(\.id) == ["a"])
        let a = try #require(model.groups.first)
        // The kept copy was ignored, so another is kept and is no longer selected.
        #expect(a.keep == home.appending(path: "Desktop/a.mov"))
        #expect(model.selectedFiles.map(\.url) == [home.appending(path: "Downloads/a.mov")])
    }

    @Test func leavesAGroupAloneWhenTheKeptCopyChanged() async throws {
        let root = try TemporaryDirectory()
        // Above the smallest size filter, 1 MB.
        let keep = try root.write(bytes: 1_100_000, to: "Documents/a.bin")
        let copy = try root.write(bytes: 1_100_000, to: "Downloads/a.bin")
        let files = [keep, copy].map { url in
            DuplicateFile(url: url, size: 1_100_000, allocatedSize: 1_100_000, created: .now, modified: .now, fingerprint: Fingerprint(url: url))
        }
        let model = DuplicatesModel(defaults: nil, home: root.url, roots: [])
        model.show([try #require(DuplicateFinder.makeGroup(files, id: "a", home: root.url))])
        #expect(model.selectedFiles.map(\.url) == [copy])

        try FileManager.default.removeItem(at: keep)
        await model.trashSelected()
        #expect(FileManager.default.fileExists(atPath: copy.path))
        #expect(model.lastMessage?.contains(DuplicatesModel.keptCopyChanged) == true)
        #expect(model.lastFreed == 0)
    }
}
