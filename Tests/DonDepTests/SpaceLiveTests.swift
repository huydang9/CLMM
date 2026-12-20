import CoreServices
import Darwin
import Foundation
import Testing
@testable import DonDep

/// Space Map's cloud marks, free space and live updates, on temporary folders.
struct SpaceLiveTests {
    private static func size(of index: SpaceIndex, _ url: URL) -> Int64? {
        index.levels[SpaceIndex.key(url)]?.reduce(0) { $0 + $1.size }
    }

    /// Names and sizes of a level, to compare a refreshed index with a fresh walk.
    private static func listing(_ index: SpaceIndex, _ url: URL) -> [String: Int64] {
        Dictionary((index.nodes(for: url) ?? []).filter { $0.kind != .other }.map { ($0.name, $0.size) }, uniquingKeysWith: { first, _ in first })
    }

    @Test func freeSpaceCountsPurgeableLikeFinder() {
        let disk = DiskSpace(total: 1_000, important: 300, free: 220)
        #expect(disk.available == 300 && disk.purgeable == 80)
        #expect(DiskSpace(total: 1_000, important: nil, free: 220).purgeable == 0)
        #expect(DiskSpace(total: 1_000, important: nil, free: 220).available == 220)
        // A reading taken a moment apart can put free above important; nothing is purgeable then.
        #expect(DiskSpace(total: 1_000, important: 200, free: 220).purgeable == 0)
        let real = DiskSpace.read()
        #expect(real.total > 0 && real.available > 0 && real.available <= real.total)
    }

    @Test func marksCloudItemsAndCountsPlaceholdersApart() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 100_000, to: "Cloud/Docs/report.pdf")
        try root.write(bytes: 50_000, to: "Local/notes.txt")
        let index = SpaceIndex.build(root: root.url, minimumStoredSize: 0, exclusions: .none,
                                     cloudRoots: [CleanupPlan.canonicalPath(root.path("Cloud"))])
        let top = try #require(index.nodes(for: root.url))
        #expect(top.first { $0.name == "Cloud" }?.cloudMark == .downloaded)
        #expect(top.first { $0.name == "Local" }?.cloudMark == nil)
        #expect(index.nodes(for: root.path("Cloud/Docs"))?.first?.isInCloud == true)

        var info = stat()
        info.st_mode = S_IFREG
        info.st_size = 4_000_000
        info.st_flags = UInt32(SF_DATALESS)
        #expect(CloudOnly.isPlaceholder(info) && CloudOnly.placeholder(info) == CloudOnly(items: 1, bytes: 4_000_000))
        info.st_mode = S_IFDIR
        #expect(CloudOnly.placeholder(info) == CloudOnly(items: 1, bytes: 0))
        info.st_flags = 0
        #expect(!CloudOnly.isPlaceholder(info))
        var node = SpaceNode(id: 0, url: nil, name: "Docs", size: 1, kind: .folder, isInCloud: true)
        #expect(node.cloudMark == .downloaded)
        node.cloudOnly = CloudOnly(items: 3, bytes: 9)
        #expect(node.cloudMark == .partlyInCloud)
    }

    @Test func refreshMatchesAFreshWalk() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 300_000, to: "Projects/App/build/out.o")
        try root.write(bytes: 100_000, to: "Projects/App/main.swift")
        try root.write(bytes: 200_000, to: "Projects/notes.txt")
        try root.write(bytes: 60_000, to: "Projects/Small/a.txt")
        try root.write(bytes: 40_000, to: "Projects/Small/Deeper/b.txt")
        try root.write(bytes: 150_000, to: "Tool.app/Contents/MacOS/Tool")
        try root.write(bytes: 50_000, to: "readme.md")
        // Folders under 250 kB are not kept, so a change inside one goes to the folder holding it.
        let stored: Int64 = 250_000
        var index = SpaceIndex.build(root: root.url, minimumStoredSize: stored, exclusions: .none, cloudRoots: [])
        #expect(index.levels[SpaceIndex.key(root.path("Projects/Small"))] == nil)

        // A file added to a kept folder, one deep in a small folder, a new folder, a removed one and a grown package.
        try root.write(bytes: 500_000, to: "Projects/App/assets.bin")
        try root.write(bytes: 70_000, to: "Projects/Small/Deeper/c.txt")
        try root.write(bytes: 80_000, to: "Projects/Fresh/new.txt")
        try FileManager.default.removeItem(at: root.path("Projects/App/build"))
        try root.write(bytes: 90_000, to: "Tool.app/Contents/Resources/extra.dat")
        let changes = ["Projects/App", "Projects/App/build", "Projects/Small/Deeper", "Projects", "Projects/Fresh", "Tool.app/Contents/Resources"]
            .map { SpaceChange(path: CleanupPlan.canonicalPath(root.path($0)) + "/") }
        let refresh = index.refresh(changes, exclusions: .none, minimumStoredSize: stored)
        #expect(!refresh.needsFullScan)
        #expect(refresh.folders.first == CleanupPlan.canonicalPath(root.path("Projects/App")))

        let fresh = SpaceIndex.build(root: root.url, minimumStoredSize: stored, exclusions: .none, cloudRoots: [])
        #expect(index.size == fresh.size)
        for folder in [root.url, root.path("Projects"), root.path("Projects/App")] {
            #expect(Self.listing(index, folder) == Self.listing(fresh, folder), "\(folder.lastPathComponent)")
            #expect(Self.size(of: index, folder) == Self.size(of: fresh, folder))
        }
        #expect(index.levels[SpaceIndex.key(root.path("Projects/App/build"))] == nil)
        #expect(index.nodes(for: root.url)?.first { $0.name == "Tool.app" }?.kind == .package)
    }

    @Test func refreshAsksForAFullScanWhenTheRootMustBeWalkedAgain() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 100_000, to: "Folder/a.bin")
        var index = SpaceIndex.build(root: root.url, minimumStoredSize: 0, exclusions: .none, cloudRoots: [])
        let rootPath = CleanupPlan.canonicalPath(root.url)
        #expect(index.refresh([SpaceChange(path: rootPath, isDeep: true)], exclusions: .none).needsFullScan)
        // A deep change below the root walks only that folder again.
        try root.write(bytes: 200_000, to: "Folder/Inner/b.bin")
        let refresh = index.refresh([SpaceChange(path: rootPath + "/Folder", isDeep: true)], exclusions: .none, minimumStoredSize: 0)
        #expect(!refresh.needsFullScan)
        #expect(index.nodes(for: root.path("Folder/Inner"))?.map(\.name) == ["b.bin"])
        // Changes elsewhere are ignored; the Data volume's spelling of a path is the same folder.
        #expect(SpaceIndex.changes(in: [SpaceChange(path: "/Elsewhere/x")], root: rootPath).isEmpty)
        #expect(SpaceIndex.changes(in: [SpaceChange(path: "/System/Volumes/Data" + rootPath + "/Folder/")], root: rootPath)
                .map(\.path) == [rootPath + "/Folder"])
    }

    @Test func eventsBecomeChangedFoldersOnTheRootsDisk() {
        let flags: [Int] = [kFSEventStreamEventFlagNone, kFSEventStreamEventFlagMustScanSubDirs, kFSEventStreamEventFlagMount,
                            kFSEventStreamEventFlagHistoryDone, kFSEventStreamEventFlagNone]
        let batch = FolderWatcher.batch(paths: ["/r/a/", "/r/b", "/r/disk", "/r", "/r/other-disk/x"],
                                        flags: flags.map { FSEventStreamEventFlags($0) }, root: "/r") { path in
            path.hasPrefix("/r/other-disk") ? 2 : 1
        }
        #expect(batch.changes == [SpaceChange(path: "/r/a"), SpaceChange(path: "/r/b", isDeep: true)])
        #expect(!batch.isIncomplete && !batch.rootChanged)

        let dropped = FolderWatcher.batch(paths: ["/r"], flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagUserDropped)], root: "/r") { _ in 1 }
        #expect(dropped.isIncomplete)
        let moved = FolderWatcher.batch(paths: ["/r"], flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagRootChanged)], root: "/r") { _ in 1 }
        #expect(moved.rootChanged)
    }

    @Test func watcherReportsAChangedFolder() async throws {
        let root = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: root.path("Inside"), withIntermediateDirectories: true)
        let rootPath = CleanupPlan.canonicalPath(root.url)
        let seen = Seen()
        let watcher = FolderWatcher(root: rootPath, latency: 0.1) { batch in seen.add(batch.changes.map(\.path)) }
        #expect(watcher.start())
        try await Task.sleep(for: .milliseconds(300))
        try root.write(bytes: 1_000, to: "Inside/new.txt")
        let deadline = ContinuousClock.now + .seconds(10)
        while !seen.paths.contains(rootPath + "/Inside"), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(100)) }
        let resume = watcher.stop()
        #expect(seen.paths.contains(rootPath + "/Inside"))
        #expect(resume > 0)
    }

    @MainActor @Test func spaceMapFollowsChangesWhileOpen() async throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 100_000, to: "Folder/a.bin")
        let model = SpaceModel()
        await model.scan(root: root.url)
        model.viewAppeared()
        defer { model.viewDisappeared() }
        #expect(model.nodes.map(\.name) == ["Folder"])
        try root.write(bytes: 300_000, to: "Arrived.bin")
        let deadline = ContinuousClock.now + .seconds(15)
        while !model.nodes.contains(where: { $0.name == "Arrived.bin" }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(200))
        }
        #expect(model.nodes.map(\.name) == ["Arrived.bin", "Folder"])
        #expect(model.current == root.url)
    }

    final class Seen: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        var paths: [String] { lock.withLock { all } }
        func add(_ paths: [String]) { lock.withLock { all += paths } }
    }
}
