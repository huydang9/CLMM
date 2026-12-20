import Foundation
import Testing
@testable import DonDep

private let mebibyte = 1_048_576

struct SharedFileTests {
    /// 1 MiB in `A/movie.bin`, hard-linked as `B/copy.bin`.
    private func hardLinkedTree() throws -> TemporaryDirectory {
        let root = try TemporaryDirectory()
        let file = try root.write(bytes: mebibyte, to: "A/movie.bin")
        try FileManager.default.createDirectory(at: root.path("B"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: file, to: root.path("B/copy.bin"))
        #expect(Fingerprint(url: file)?.linkCount == 2)
        return root
    }

    @Test func indexCountsHardLinkedDataOnce() throws {
        let root = try hardLinkedTree()
        let index = SpaceIndex.build(root: root.url, minimumStoredSize: 0)
        let top = try #require(index.nodes(for: root.url))
        #expect(top.reduce(0) { $0 + $1.size } == Int64(mebibyte))
        // The first path walked gets the size; the other link adds nothing and is not listed.
        #expect(top.count == 1)
    }

    @Test func measureCountsHardLinkedDataOncePerWalk() async throws {
        let root = try hardLinkedTree()
        #expect(FileSize.measure(root.url).allocated == Int64(mebibyte))
        // Separate measurements each see the whole file.
        #expect(FileSize.allocatedSize(of: root.path("A")) == Int64(mebibyte))
        #expect(FileSize.allocatedSize(of: root.path("B/copy.bin")) == Int64(mebibyte))
        // Children measured together share one set, so the two folders add up to one copy.
        let children = await SpaceScanner.children(of: root.url) { _, _ in }
        #expect(children.reduce(0) { $0 + $1.size } == Int64(mebibyte))
        let shared = SharedFiles()
        #expect(FileSize.allocatedSize(of: root.path("A/movie.bin"), sharing: shared) == Int64(mebibyte))
        #expect(FileSize.allocatedSize(of: root.path("B/copy.bin"), sharing: shared) == 0)
    }

    @Test func largeFilesListsHardLinkedFileOnce() throws {
        let root = try hardLinkedTree()
        let files = LargeFileScanner(root: root.url, minimumSize: 500_000).scan()
        #expect(files.count == 1)
        #expect(["movie.bin", "copy.bin"].contains(files.first?.name ?? ""))
    }

    @Test func indexCountsWholeClonesOnceAndChangedClonesInFull() throws {
        let root = try TemporaryDirectory()
        let original = try root.write(bytes: mebibyte, to: "A/disk.img")
        try FileManager.default.createDirectory(at: root.path("B"), withIntermediateDirectories: true)
        let clone = root.path("B/disk copy.img")
        // Clones need APFS; the temporary folder is on one on any supported Mac.
        try #require(clonefile(original.path, clone.path, 0) == 0)

        let contentID = try #require(clone.resourceValues(forKeys: [.fileContentIdentifierKey]).fileContentIdentifier)
        #expect(SharedFiles.cloneID(clone.path).map(Int64.init) == contentID)
        let plain = try root.write(bytes: 4_096, to: "plain.bin")
        #expect(SharedFiles.cloneID(plain.path) == nil)
        // Clones below `smallestCheckedClone` are not looked for and count in full.
        try #require(clonefile(plain.path, root.path("plain copy.bin").path, 0) == 0)
        func total() throws -> Int64 {
            try #require(SpaceIndex.build(root: root.url, minimumStoredSize: 0).nodes(for: root.url)).reduce(0) { $0 + $1.size }
        }
        #expect(try total() == Int64(mebibyte) + 2 * 4_096)
        #expect(FileSize.measure(root.url).allocated == 2 * Int64(mebibyte) + 2 * 4_096) // measure counts hard links only

        // Writing to a clone gives it its own content identifier, so it counts in full again.
        let handle = try FileHandle(forWritingTo: clone)
        try handle.seek(toOffset: 100)
        try handle.write(contentsOf: Data([1]))
        try handle.close()
        #expect(try total() == 2 * Int64(mebibyte) + 2 * 4_096)
    }

    @Test func walkReportsButDoesNotFollowLinksOrSkippedFolders() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 4_096, to: "Folder/inner.bin")
        try FileManager.default.createSymbolicLink(at: root.path("link"), withDestinationURL: root.path("Folder"))
        var seen: [String: (FileWalk.Kind, Int)] = [:]
        FileWalk.walk(root.url) { item in
            seen[item.name] = (item.kind, item.level)
            #expect(item.path.hasPrefix(root.url.path(percentEncoded: false)) && !item.path.contains("//"))
            return true
        }
        #expect(Set(seen.keys) == ["Folder", "inner.bin", "link"])
        #expect(seen["link"]?.0 == .symlink && seen["inner.bin"]?.1 == 2 && seen["Folder"]?.0 == .directory)
    }
}

struct ScanBenchmarkTests {
    /// `DONDEP_BENCHMARK=1 swift test --filter ScanBenchmarkTests` prints items/second for `SpaceIndex.build`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_BENCHMARK"] != nil))
    func spaceIndexBuildSpeed() throws {
        let root = try TemporaryDirectory()
        // 20 x 25 folders of 40 files: 20,000 files and 520 folders, each with a hard link and a clone big enough to be checked.
        let blob = Data(repeating: 7, count: 2_048)
        let big = Data(repeating: 7, count: Int(SharedFiles.smallestCheckedClone))
        for top in 0 ..< 20 {
            for middle in 0 ..< 25 {
                let folder = root.path("d\(top)/m\(middle)")
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for file in 0 ..< 40 { try (file == 1 ? big : blob).write(to: folder.appending(path: "f\(file).bin")) }
                try FileManager.default.linkItem(at: folder.appending(path: "f0.bin"), to: folder.appending(path: "f0.link"))
                try FileManager.default.copyItem(at: folder.appending(path: "f1.bin"), to: folder.appending(path: "f1.clone"))
            }
        }
        let items = 20 * 25 * 42 + 20 * 25 + 20
        // Also warms the file system caches. The link and the clone add nothing.
        let total = SpaceIndex.build(root: root.url, minimumStoredSize: 0).nodes(for: root.url)?.reduce(0) { $0 + $1.size }
        #expect(total == 20 * 25 * (39 * 4_096 + SharedFiles.smallestCheckedClone))

        var seconds: [Double] = []
        for _ in 0 ..< 7 {
            let start = ContinuousClock.now
            _ = SpaceIndex.build(root: root.url, minimumStoredSize: 0)
            let elapsed = ContinuousClock.now - start
            seconds.append(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
        }
        let median = seconds.sorted()[seconds.count / 2]
        print("SpaceIndex.build: \(items) items, median \(Int(median * 1_000)) ms, \(Int(Double(items) / median)) items/s")
    }
}
