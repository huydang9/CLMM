import Darwin
import Foundation
import Testing
@testable import DonDep

private extension TemporaryDirectory {
    @discardableResult
    func folder(_ relative: String) throws -> URL {
        let url = path(relative)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    /// Sets Finder's flags in the item's `com.apple.FinderInfo` (0x2000 bundle, 0x4000 invisible).
    func setFinderFlags(_ relative: String, _ flags: UInt16) throws {
        var info = [UInt8](repeating: 0, count: 32)
        info[8] = UInt8(flags >> 8)
        info[9] = UInt8(flags & 0xFF)
        try #require(setxattr(path(relative).path, "com.apple.FinderInfo", info, info.count, 0, XATTR_NOFOLLOW) == 0)
    }
}

private func names(_ files: [LargeFile]) -> Set<String> { Set(files.map(\.name)) }

/// The walk `LargeFileScanner` used before it moved to `FileWalk`, kept to compare results and speed with.
private func enumeratorScan(root: URL, minimumSize: Int64) -> [LargeFile] {
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .contentModificationDateKey,
                                     .addedToDirectoryDateKey, .contentAccessDateKey]
    return FileFacts.withoutMaterializing {
        guard let rootFacts = Fingerprint(url: root),
              let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                              options: [.skipsHiddenFiles, .skipsPackageDescendants],
                                                              errorHandler: { _, _ in true }) else { return [] }
        var files: [LargeFile] = []
        let shared = SharedFiles()
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true {
                if enumerator.level == 1 && url.lastPathComponent == "Library" { enumerator.skipDescendants(); continue }
                if let facts = Fingerprint(url: url), facts.device != rootFacts.device || facts.isDataless { enumerator.skipDescendants() }
                continue
            }
            guard values.isRegularFile == true, let size = values.fileSize, Int64(size) >= minimumSize,
                  let facts = Fingerprint(url: url), !facts.isDataless,
                  facts.linkCount < 2 || shared.isFirstLink(device: facts.device, inode: facts.inode) else { continue }
            let dates = UsageDates.readFromFileSystem(url, added: values.addedToDirectoryDate, accessed: values.contentAccessDate)
            files.append(LargeFile(url: url, size: Int64(size), modified: values.contentModificationDate ?? .distantPast,
                                   dates: dates, fingerprint: facts))
        }
        return files
    }
}

struct LargeFileWalkTests {
    @Test func packageContentsAreSkippedAsTheEnumeratorDid() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 2_000_000, to: "Apps/Tool.app/Contents/Resources/big.bin")
        try root.write(bytes: 2_000_000, to: "Apps/Upper.APP/Contents/big.bin")
        try root.write(bytes: 2_000_000, to: "Pictures/Photos Library.photoslibrary/originals/IMG_1.heic")
        try root.write(bytes: 2_000_000, to: "Documents/Notes.pages/Data/image.png")
        try root.write(bytes: 2_000_000, to: "Documents/Old.rtfd/movie.mov")
        try root.write(bytes: 2_000_000, to: "Old/Legacy/inside.bin")
        try root.setFinderFlags("Old/Legacy", 0x2000)
        // Folders whose extension is no package type are ordinary folders.
        try root.write(bytes: 2_000_000, to: "Work/Client.zzqq/render.mov")
        try root.write(bytes: 2_000_000, to: "Work/Notes.txt/inside.mov")
        try root.write(bytes: 2_000_000, to: "Work/Some.framework/inside.mov")

        let files = LargeFileScanner(root: root.url, minimumSize: 1_000_000, exclusions: .none).scan()

        #expect(names(files) == ["render.mov", "inside.mov"])
        #expect(files.count == 3)
        #expect(names(files) == names(enumeratorScan(root: root.url, minimumSize: 1_000_000)))
        #expect(files.count == enumeratorScan(root: root.url, minimumSize: 1_000_000).count)
    }

    @Test func packageAndHiddenRulesMatchResourceValues() throws {
        let root = try TemporaryDirectory()
        let folders = ["Plain", "Tool.app", "Up.APP", "Lib.photoslibrary", "Proj.xcodeproj", "Thing.bundle", "Doc.rtfd", "Pkg.pkg",
                       "Some.kext", "Slides.key", "Notes.pages", "Disk.sparsebundle", "Weird.zzqq", "Folder.txt", "Some.framework",
                       "Bundle Bit", "Bundle Bit.txt", "Invisible", ".dotted", "Flagged", "a.b.app", "trailing."]
        for name in folders { try root.folder(name) }
        try root.setFinderFlags("Bundle Bit", 0x2000)
        try root.setFinderFlags("Bundle Bit.txt", 0x2000)
        try root.setFinderFlags("Invisible", 0x4000)
        #expect(chflags(root.path("Flagged").path, UInt32(UF_HIDDEN)) == 0)
        for name in [".profile", "plain.txt", "flagged.txt"] { try root.write(bytes: 10, to: name) }
        #expect(chflags(root.path("flagged.txt").path, UInt32(UF_HIDDEN)) == 0)

        var check = FinderRules.PackageCheck()
        for name in folders {
            let url = root.path(name)
            let values = try URL(filePath: url.path).resourceValues(forKeys: [.isPackageKey, .isHiddenKey])
            let isPackage = url.path.withCString { check.isPackage(name: name, path: $0) }
            #expect(isPackage == values.isPackage, "\(name)")
            #expect(FinderRules.isHidden(name: name, flags: try #require(Fingerprint(url: url)).flags) == values.isHidden, "\(name)")
        }
        for name in [".profile", "plain.txt", "flagged.txt"] {
            let url = root.path(name)
            let values = try URL(filePath: url.path).resourceValues(forKeys: [.isHiddenKey])
            #expect(FinderRules.isHidden(name: name, flags: try #require(Fingerprint(url: url)).flags) == values.isHidden, "\(name)")
        }
    }

    @Test func hiddenFilesAndFoldersAreLeftOut() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 2_000_000, to: "Movies/visible.mov")
        try root.write(bytes: 2_000_000, to: "Movies/.hidden.mov")
        try root.write(bytes: 2_000_000, to: ".cache/inside.bin")
        try root.write(bytes: 2_000_000, to: "Movies/flagged.mov")
        try root.write(bytes: 2_000_000, to: "Flagged Folder/inside.mov")
        try root.write(bytes: 2_000_000, to: "Invisible Folder/inside.mov")
        #expect(chflags(root.path("Movies/flagged.mov").path, UInt32(UF_HIDDEN)) == 0)
        #expect(chflags(root.path("Flagged Folder").path, UInt32(UF_HIDDEN)) == 0)
        try root.setFinderFlags("Invisible Folder", 0x4000)

        let files = LargeFileScanner(root: root.url, minimumSize: 1_000_000, exclusions: .none).scan()

        #expect(names(files) == ["visible.mov"])
        #expect(names(enumeratorScan(root: root.url, minimumSize: 1_000_000)) == ["visible.mov"])
    }

    @Test func symbolicLinksAreNeitherListedNorFollowed() throws {
        let root = try TemporaryDirectory()
        let outside = try TemporaryDirectory()
        try outside.write(bytes: 2_000_000, to: "Elsewhere/target.mov")
        let inside = try root.write(bytes: 2_000_000, to: "Movies/real.mov")
        try FileManager.default.createSymbolicLink(at: root.path("Movies/link.mov"), withDestinationURL: inside)
        try FileManager.default.createSymbolicLink(at: root.path("Linked Folder"), withDestinationURL: outside.path("Elsewhere"))
        try FileManager.default.createSymbolicLink(at: root.path("dangling.mov"), withDestinationURL: outside.path("missing.mov"))

        let files = LargeFileScanner(root: root.url, minimumSize: 1_000_000, exclusions: .none).scan()

        #expect(files.map { $0.url.path(percentEncoded: false) } == [root.path("Movies/real.mov").path(percentEncoded: false)])
    }

    @Test func sizesAreAllocatedAndFieldsAreFilled() throws {
        let root = try TemporaryDirectory()
        let movie = try root.write(bytes: 2_000_000, to: "Movies/clip.mov", modified: Date(timeIntervalSince1970: 1_600_000_000))
        // 8 MB long but nothing written: no blocks on disk, so not large.
        let sparse = root.path("Movies/sparse.dmg")
        #expect(FileManager.default.createFile(atPath: sparse.path, contents: nil))
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: 8_000_000)
        try handle.close()
        var opened = timespec(tv_sec: 1_700_000_000, tv_nsec: 0)
        #expect(setxattr(movie.path, UsageDates.lastUsedAttributeName, &opened, MemoryLayout<timespec>.size, 0, XATTR_NOFOLLOW) == 0)

        let files = LargeFileScanner(root: root.url, minimumSize: 1_000_000, exclusions: .none).scan()

        let file = try #require(files.first)
        #expect(files.count == 1 && file.name == "clip.mov")
        let allocated = try #require(movie.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize)
        #expect(file.size == Int64(allocated) && file.size >= 2_000_000)
        #expect(file.kind == .videos)
        #expect(file.modified == Date(timeIntervalSince1970: 1_600_000_000))
        #expect(file.dates.lastOpened == Date(timeIntervalSince1970: 1_700_000_000))
        #expect(file.dates.added != nil)
        #expect(file.dates.accessed == (try movie.resourceValues(forKeys: [.contentAccessDateKey]).contentAccessDate))
        #expect(file.fingerprint == Fingerprint(url: movie))
        // The old walk compared the length, so it listed the sparse file.
        #expect(names(enumeratorScan(root: root.url, minimumSize: 1_000_000)) == ["clip.mov", "sparse.dmg"])
    }

    @Test func reportsProgressWithTheCurrentFolder() throws {
        let root = try TemporaryDirectory()
        for index in 0 ..< 2_100 { try root.write(bytes: 1, to: "Many/f\(index)") }
        let calls = OSAllocatedUnfairLockBox()
        _ = LargeFileScanner(root: root.url, minimumSize: 1_000_000, exclusions: .none).scan { count, folder in calls.append(count, folder) }
        let seen = calls.values
        #expect(seen.count == 1)
        #expect(seen.first?.0 == 2_000 && seen.first?.1.hasSuffix("/Many") == true)
    }
}

private final class OSAllocatedUnfairLockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(Int, String)] = []
    func append(_ count: Int, _ folder: String) { lock.withLock { stored.append((count, folder)) } }
    var values: [(Int, String)] { lock.withLock { stored } }
}

struct LargeFileBenchmarkTests {
    private static let enabled = ProcessInfo.processInfo.environment["DONDEP_BENCHMARK"] != nil

    private static func seconds(_ body: () -> Void) -> Double {
        let start = ContinuousClock.now
        body()
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    private static func median(runs: Int, _ body: () -> Void) -> Double {
        (0 ..< runs).map { _ in seconds(body) }.sorted()[runs / 2]
    }

    /// `DONDEP_BENCHMARK=1 swift test --filter LargeFileBenchmarkTests` compares the enumerator walk with the `FileWalk` one.
    @Test(.enabled(if: enabled))
    func temporaryTreeSpeed() throws {
        let root = try TemporaryDirectory()
        // 20 x 25 folders of 40 small files, one 2 MB file in each, and an app bundle of 200 files per top folder:
        // 20,000 + 4,000 files and about 1,100 folders.
        let small = Data(repeating: 7, count: 2_048)
        let big = Data(repeating: 7, count: 2_000_000)
        for top in 0 ..< 20 {
            for middle in 0 ..< 25 {
                let folder = try root.folder("d\(top)/m\(middle)")
                for file in 0 ..< 40 { try (file == 0 ? big : small).write(to: folder.appending(path: "f\(file).bin")) }
            }
            for part in 0 ..< 10 {
                let folder = try root.folder("d\(top)/Tool.app/Contents/Resources/r\(part)")
                for file in 0 ..< 20 { try small.write(to: folder.appending(path: "f\(file).bin")) }
            }
        }
        let scanner = LargeFileScanner(root: root.url, minimumSize: 1_000_000, exclusions: .none)
        // Also warms the file system caches.
        #expect(scanner.scan().count == 500)
        #expect(enumeratorScan(root: root.url, minimumSize: 1_000_000).count == 500)

        let old = Self.median(runs: 7) { _ = enumeratorScan(root: root.url, minimumSize: 1_000_000) }
        let new = Self.median(runs: 7) { _ = scanner.scan() }
        print("Large files, temporary tree of 24,000 files: enumerator \(Int(old * 1_000)) ms, FileWalk \(Int(new * 1_000)) ms, "
            + String(format: "%.1fx", old / new))
    }

    /// `DONDEP_BENCHMARK=1 DONDEP_BENCHMARK_HOME=1 swift test --filter LargeFileBenchmarkTests` times both walks over the
    /// real home folder (outside ~/Library). Read-only: nothing is opened for writing or changed.
    @Test(.enabled(if: enabled && ProcessInfo.processInfo.environment["DONDEP_BENCHMARK_HOME"] != nil))
    func homeFolderSpeed() {
        let home = FileFacts.userHome
        let scanner = LargeFileScanner(root: home, minimumSize: 1_000_000, exclusions: .none)
        var newFiles: [LargeFile] = [], oldFiles: [LargeFile] = []
        let progress = OSAllocatedUnfairLockBox()
        // Warm once each, then alternate.
        _ = scanner.scan { count, folder in progress.append(count, folder) }
        _ = enumeratorScan(root: home, minimumSize: 1_000_000)
        var oldTimes: [Double] = [], newTimes: [Double] = []
        for _ in 0 ..< 3 {
            oldTimes.append(Self.seconds { oldFiles = enumeratorScan(root: home, minimumSize: 1_000_000) })
            newTimes.append(Self.seconds { newFiles = scanner.scan() })
        }
        let visited = progress.values.last?.0 ?? 0
        let old = oldTimes.sorted()[1], new = newTimes.sorted()[1]
        let oldPaths = Set(oldFiles.map { $0.url.path(percentEncoded: false) }), newPaths = Set(newFiles.map { $0.url.path(percentEncoded: false) })
        print("Large files, home folder (about \(visited) items walked): enumerator \(Int(old * 1_000)) ms, "
            + "FileWalk \(Int(new * 1_000)) ms, " + String(format: "%.1fx", old / new)
            + "; \(oldFiles.count) vs \(newFiles.count) files of 1 MB or more, \(oldPaths.subtracting(newPaths).count) only in the old list, "
            + "\(newPaths.subtracting(oldPaths).count) only in the new")
        for path in oldPaths.symmetricDifference(newPaths).sorted().prefix(20) {
            print("  differs: \(oldPaths.contains(path) ? "old" : "new") \(path.replacingOccurrences(of: home.path(percentEncoded: false), with: "~/"))")
        }
    }
}
