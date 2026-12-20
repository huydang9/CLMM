import Darwin
import Foundation
import os
import Testing
@testable import DonDep

/// Every stored level, its entries in order, the placeholders and the total, as lines to compare two indexes.
private func canonical(_ index: SpaceIndex) -> [String] {
    var lines = ["size \(index.size)"]
    for key in index.levels.keys.sorted() {
        lines.append("level \(key)")
        for entry in index.levels[key] ?? [] {
            lines.append("  \(entry.name) \(entry.size) \(entry.kind) \(entry.itemCount) \(entry.isIgnored) \(entry.isInCloud) "
                + "\(entry.cloudOnly.items) \(entry.url?.path(percentEncoded: false) ?? "-")")
        }
    }
    for key in index.cloudOnly.keys.sorted() where !(index.cloudOnly[key]?.isEmpty ?? true) { lines.append("cloud \(key)") }
    return lines
}

/// Many folders and files, hard links and clones between folders in both directions, a package, links, an ignored
/// folder, a cloud folder and a folder with more children than a level shows.
private func busyTree() throws -> TemporaryDirectory {
    let root = try TemporaryDirectory()
    for top in 0 ..< 6 {
        for middle in 0 ..< 5 {
            for file in 0 ..< 6 { try root.write(bytes: 1_000 * (top + 1) * (file + 1) + middle, to: "T\(top)/M\(middle)/f\(file).bin") }
        }
    }
    let fileManager = FileManager.default
    try root.write(bytes: 300_000, to: "Z later/shared.bin")
    try fileManager.createDirectory(at: root.path("A early"), withIntermediateDirectories: true)
    try fileManager.linkItem(at: root.path("Z later/shared.bin"), to: root.path("A early/link.bin"))
    try fileManager.linkItem(at: root.path("Z later/shared.bin"), to: root.path("T3/M2/third link.bin"))
    try root.write(bytes: 200_000, to: "T5/original.img")
    #expect(clonefile(root.path("T5/original.img").path, root.path("T0/M0/clone.img").path, 0) == 0)
    #expect(clonefile(root.path("T5/original.img").path, root.path("T4/M4/clone 2.img").path, 0) == 0)
    try root.write(bytes: 4_000, to: "T1/small.bin")
    #expect(clonefile(root.path("T1/small.bin").path, root.path("T2/small clone.bin").path, 0) == 0)
    try root.write(bytes: 500_000, to: "Tool.app/Contents/MacOS/tool")
    try root.write(bytes: 1_000, to: "Tool.app/Contents/Info.plist")
    try fileManager.linkItem(at: root.path("Tool.app/Contents/MacOS/tool"), to: root.path("T2/tool link"))
    try fileManager.createSymbolicLink(at: root.path("T0/link to T1"), withDestinationURL: root.path("T1"))
    try root.write(bytes: 80_000, to: "Ignored/inner/data.bin")
    try root.write(bytes: 70_000, to: "Cloud/Docs/report.pdf")
    for file in 0 ..< 60 { try root.write(bytes: 100 + file, to: "Crowded/item \(file).txt") }
    return root
}

private func build(_ root: TemporaryDirectory, threads: Int, minimumStoredSize: Int64 = 0) -> SpaceIndex {
    SpaceIndex.build(root: root.url, minimumStoredSize: minimumStoredSize,
                     exclusions: Exclusions([root.path("Ignored").path(percentEncoded: false)]),
                     cloudRoots: [CleanupPlan.canonicalPath(root.path("Cloud"))], options: .init(threads: threads))
}

struct SpaceWalkTests {
    @Test(arguments: [0, 150_000] as [Int64])
    func manyThreadsGiveWhatOneGives(minimumStoredSize: Int64) throws {
        let root = try busyTree()
        let one = canonical(build(root, threads: 1, minimumStoredSize: minimumStoredSize))
        for _ in 0 ..< 5 { #expect(canonical(build(root, threads: 8, minimumStoredSize: minimumStoredSize)) == one) }
        #expect(canonical(build(root, threads: 3, minimumStoredSize: minimumStoredSize)) == one)
        // The automatic choice too.
        let automatic = SpaceIndex.build(root: root.url, minimumStoredSize: minimumStoredSize,
                                         exclusions: Exclusions([root.path("Ignored").path(percentEncoded: false)]),
                                         cloudRoots: [CleanupPlan.canonicalPath(root.path("Cloud"))])
        #expect(canonical(automatic) == one)
    }

    /// Checking for stalled folders all the time while threads read must not give up any folder that is being read.
    @Test func busyThreadsAreNotTakenForStalled() throws {
        let root = try busyTree()
        let one = canonical(build(root, threads: 1))
        let options = SpaceIndex.BuildOptions(threads: 8, stallTimeout: .seconds(30), checkInterval: .microseconds(50))
        for _ in 0 ..< 10 {
            let index = SpaceIndex.build(root: root.url, minimumStoredSize: 0,
                                         exclusions: Exclusions([root.path("Ignored").path(percentEncoded: false)]),
                                         cloudRoots: [CleanupPlan.canonicalPath(root.path("Cloud"))], options: options)
            #expect(canonical(index) == one)
        }
        #expect(!SpaceIndex.BuildOptions.hasStalled(lastHeard: 1_000_500, now: 1_000_000, limit: 100))
        #expect(!SpaceIndex.BuildOptions.hasStalled(lastHeard: 1_000_000, now: 1_000_050, limit: 100))
        #expect(SpaceIndex.BuildOptions.hasStalled(lastHeard: 1_000_000, now: 1_000_101, limit: 100))
    }

    @Test func sharedDataGoesToThePathFirstByName() throws {
        let root = try busyTree()
        let index = build(root, threads: 8)
        // Three links to one file: "A early" sorts first, whatever order the folders were read in.
        let top = try #require(index.nodes(for: root.url))
        #expect(top.first { $0.name == "A early" }?.size == 303_104)
        #expect(top.first { $0.name == "Z later" } == nil)
        #expect(index.nodes(for: root.path("A early"))?.map(\.name) == ["link.bin"])
        #expect(index.nodes(for: root.path("T3/M2"))?.contains { $0.name == "third link.bin" } == false)
        // Two clones and their original: T0/M0 comes first. A clone below the checked size counts in full.
        #expect(index.nodes(for: root.path("T0/M0"))?.contains { $0.name == "clone.img" } == true)
        #expect(index.nodes(for: root.path("T5"))?.contains { $0.name == "original.img" } == false)
        #expect(index.nodes(for: root.path("T2"))?.contains { $0.name == "small clone.bin" } == true)
        // A link into a package: the package path ("T2/…" < "Tool.app/…") loses it, and nothing inside a package is listed.
        #expect(index.nodes(for: root.path("T2"))?.contains { $0.name == "tool link" } == true)
        #expect(top.first { $0.name == "Tool.app" }.map { ($0.kind, $0.size) } ?? (.other, 0) == (.package, 4_096))
        #expect(index.levels[SpaceIndex.key(root.path("Tool.app/Contents"))] == nil)
        // Each piece of data once in all.
        let unique = FileSize.measure(root.url, sharing: SharedFiles(includesClones: true)).allocated
        #expect(index.size == unique)
    }

    @Test func foldersHoldingSharedFilesAreKeptOnlyWhenBigEnough() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 2_000_000, to: "Big/movie.bin")
        try root.write(bytes: 10, to: "Big/readme.txt")
        try FileManager.default.createDirectory(at: root.path("Other"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: root.path("Big/movie.bin"), to: root.path("Other/movie link.bin"))
        try root.write(bytes: 10, to: "Other/note.txt")
        let index = SpaceIndex.build(root: root.url, minimumStoredSize: 1_000_000, exclusions: .none, cloudRoots: [],
                                     options: .init(threads: 4))
        #expect(index.nodes(for: root.path("Big"))?.map(\.name) == ["movie.bin", "readme.txt"])
        // Could have held the file but did not get it: too small to keep.
        #expect(index.levels[SpaceIndex.key(root.path("Other"))] == nil)
        #expect(index.nodes(for: root.url)?.map(\.name) == ["Big", "Other"])
        #expect(index.size == FileSize.measure(root.url).allocated)
    }

    @Test func aStuckFolderIsGivenUpAndTheRestCounted() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 100_000, to: "Stuck/inside.bin")
        try root.write(bytes: 50_000, to: "Fine/a.bin")
        try root.write(bytes: 50_000, to: "Fine/deeper/b.bin")
        let release = DispatchSemaphore(value: 0)
        let stuck = root.path("Stuck").path(percentEncoded: false).trimmingSuffix("/")
        let options = SpaceIndex.BuildOptions(threads: 2, stallTimeout: .milliseconds(300)) { path in
            if path == stuck { release.wait() }
        }
        let start = ContinuousClock.now
        let index = SpaceIndex.build(root: root.url, minimumStoredSize: 0, exclusions: .none, cloudRoots: [], options: options)
        #expect(ContinuousClock.now - start < .seconds(10))
        release.signal()
        let top = try #require(index.nodes(for: root.url))
        #expect(top.map(\.name) == ["Fine"])
        #expect(index.size == 2 * 53_248)
    }

    @Test func cancellingStopsTheWalk() async throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 10_000, to: "First/a.bin")
        try root.write(bytes: 10_000, to: "Never/b.bin")
        let release = DispatchSemaphore(value: 0)
        let reached = OSAllocatedUnfairLock(initialState: false)
        let never = root.path("Never").path(percentEncoded: false).trimmingSuffix("/")
        let options = SpaceIndex.BuildOptions(threads: 1, stallTimeout: .seconds(600)) { path in
            if path == never {
                reached.withLock { $0 = true }
                release.wait()
            }
        }
        let url = root.url
        let task = Task.detached {
            SpaceIndex.build(root: url, minimumStoredSize: 0, exclusions: .none, cloudRoots: [], options: options)
        }
        while !reached.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        let index = await task.value
        release.signal()
        #expect(index.nodes(for: root.url)?.contains { $0.name == "Never" } == false)
    }

    @Test func reportsProgressAndTheFinalCount() throws {
        let root = try busyTree()
        let calls = OSAllocatedUnfairLock(initialState: [(Int, Int64, String)]())
        let index = SpaceIndex.build(root: root.url, minimumStoredSize: 0, exclusions: .none, cloudRoots: [],
                                     options: .init(threads: 4)) { items, bytes, folder in
            calls.withLock { $0.append((items, bytes, folder)) }
        }
        let last = try #require(calls.withLock { $0.last })
        #expect(last.1 == index.size && last.2 == root.url.abbreviatedPath)
        var count = 0
        FileWalk.walk(root.url) { _ in
            count += 1
            return true
        }
        #expect(last.0 == count)
    }

    @Test func picksThreadsByDisk() {
        let threads = ScanThreads.count(for: FileManager.default.temporaryDirectory.path)
        #expect(threads >= 1 && threads <= ScanThreads.most)
        #expect(ScanThreads.count(for: "/no/such/folder") == 1)
        let builtIn = VolumeFacts(isLocal: true, isInternal: true, isRemovable: false, medium: .solidState)
        #expect(ScanThreads.count(for: builtIn, cores: 10) == 8 && ScanThreads.count(for: builtIn, cores: 4) == 4)
        var other = builtIn
        other.medium = .rotational
        #expect(ScanThreads.count(for: other, cores: 10) == 1)
        other = builtIn
        other.isInternal = false
        #expect(ScanThreads.count(for: other, cores: 10) == 1)
        other = builtIn
        other.isLocal = false
        #expect(ScanThreads.count(for: other, cores: 10) == 1)
        other = builtIn
        other.medium = .unknown
        #expect(ScanThreads.count(for: other, cores: 10) == 1)
    }
}
