import Darwin
import Foundation
import Testing
@testable import DonDep

/// What a walk reported for one item, comparable between walks.
private struct Seen: Equatable {
    let kind: FileWalk.Kind
    let isEntered: Bool
    let level: Int
    let info: Facts
}

/// The `stat` fields, compared one by one (a folder's access time changes when it is read, so it is left out for folders).
private struct Facts: Equatable {
    let device: dev_t, inode: UInt64, mode: mode_t, links: nlink_t, owner: uid_t, group: gid_t, rdev: dev_t
    let size: off_t, blocks: blkcnt_t, blockSize: blksize_t, flags: UInt32
    let modified: [Int], changed: [Int], created: [Int], accessed: [Int]

    init(_ info: stat) {
        device = info.st_dev; inode = info.st_ino; mode = info.st_mode; links = info.st_nlink; owner = info.st_uid
        group = info.st_gid; rdev = info.st_rdev; size = info.st_size; blocks = info.st_blocks; blockSize = info.st_blksize
        flags = info.st_flags
        modified = [info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec]
        changed = [info.st_ctimespec.tv_sec, info.st_ctimespec.tv_nsec]
        created = [info.st_birthtimespec.tv_sec, info.st_birthtimespec.tv_nsec]
        accessed = info.st_mode & S_IFMT == S_IFDIR ? [] : [info.st_atimespec.tv_sec, info.st_atimespec.tv_nsec]
    }
}

/// The walk `FileWalk` made before it read folders itself (`fts` with the same rules), kept as the reference.
private func ftsWalk(_ root: URL) -> [String: Seen] {
    var trimmed = Substring(root.path(percentEncoded: false))
    while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
    let rootPath = strdup(String(trimmed))
    defer { free(rootPath) }
    var arguments = [rootPath, nil]
    guard let fts = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return [:] }
    defer { fts_close(fts) }
    var seen: [String: Seen] = [:]
    var rootDevice: dev_t?
    while let entry = fts_read(fts) {
        let info = Int32(entry.pointee.fts_info)
        if entry.pointee.fts_level == FTS_ROOTLEVEL {
            if info == FTS_D { rootDevice = entry.pointee.fts_statp.pointee.st_dev }
            continue
        }
        let facts = entry.pointee.fts_statp.pointee
        let kind: FileWalk.Kind
        var isEntered = false
        switch info {
        case FTS_D:
            isEntered = facts.st_dev == rootDevice && facts.st_flags & UInt32(SF_DATALESS) == 0
            kind = .directory
        case FTS_F, FTS_DEFAULT: kind = .file
        case FTS_SL, FTS_SLNONE: kind = .symlink
        default: continue
        }
        seen[String(cString: entry.pointee.fts_path)] = Seen(kind: kind, isEntered: isEntered, level: Int(entry.pointee.fts_level),
                                                             info: Facts(facts))
    }
    return seen
}

private func walk(_ root: URL, reader: FileWalk.FolderReader = FileWalk.FolderReader()) -> (items: [String: Seen], order: [String], clones: [String: UInt64?]) {
    var items: [String: Seen] = [:], order: [String] = [], clones: [String: UInt64?] = [:]
    FileFacts.withoutMaterializing {
        FileWalk.walk(root, reader: reader) { item in
            items[item.path] = Seen(kind: item.kind, isEntered: item.isEntered, level: item.level, info: Facts(item.info))
            order.append(item.path)
            if item.kind == .file { clones[item.path] = item.cloneID }
            #expect(item.name == (item.path as NSString).lastPathComponent)
            return true
        }
    }
    return (items, order, clones)
}

private let oddNames = [
    "with space", "new\nline", "tab\there", "colon:name", "per%20cent", "back\\slash", "-leading-dash", "emoji 🧹📦",
    "Tiếng Việt", "e\u{301} decomposed", "日本語のファイル", "\u{1}control", ".hidden", String(repeating: "ệ", count: 85),
]

/// Folders, files, links, clones and odd names, plus a folder nobody can read.
private func variedTree() throws -> TemporaryDirectory {
    let root = try TemporaryDirectory()
    try root.write(bytes: 70_000, to: "A/big.bin")
    try root.write(bytes: 10, to: "A/B/C/deep.txt")
    try root.write(bytes: 0, to: "A/empty")
    try FileManager.default.createDirectory(at: root.path("Empty folder"), withIntermediateDirectories: true)
    try FileManager.default.linkItem(at: root.path("A/big.bin"), to: root.path("A/B/hard link.bin"))
    #expect(clonefile(root.path("A/big.bin").path, root.path("clone.bin").path, 0) == 0)
    try FileManager.default.createSymbolicLink(at: root.path("link to A"), withDestinationURL: root.path("A"))
    try FileManager.default.createSymbolicLink(atPath: root.path("dangling").path, withDestinationPath: "/nowhere/at/all")
    #expect(mkfifo(root.path("pipe").path, 0o600) == 0)
    for name in oddNames { try root.write(bytes: 3, to: "Odd/" + name) }
    try FileManager.default.createDirectory(at: root.path("Odd/folder ✓"), withIntermediateDirectories: true)
    try root.write(bytes: 5, to: "Locked/secret.txt")
    try root.write(bytes: 5, to: "Zed/after.txt")
    #expect(chmod(root.path("Locked").path, 0) == 0)
    return root
}

private func unlock(_ root: TemporaryDirectory) { chmod(root.path("Locked").path, 0o755) }

struct FileWalkTests {
    @Test func reportsWhatFtsReported() throws {
        let root = try variedTree()
        defer { unlock(root) }
        let reference = ftsWalk(root.url)
        let bulk = walk(root.url)
        #expect(reference.count == 17 + oddNames.count)
        #expect(Set(bulk.items.keys) == Set(reference.keys))
        for (path, seen) in reference { #expect(bulk.items[path] == seen, "\(path)") }
        // The folder nobody can read is reported (entered, as fts did) without contents; the walk goes on after it.
        #expect(bulk.items[root.path("Locked").path(percentEncoded: false).trimmingSuffix("/")]?.isEntered == true)
        #expect(!bulk.order.contains { $0.hasSuffix("secret.txt") })
        #expect(bulk.order.contains { $0.hasSuffix("Zed/after.txt") })
        #expect(oddNames.allSatisfy { name in bulk.order.contains { $0.hasSuffix("/Odd/" + name) } })
        // Each folder's items follow it, before the next folder's.
        let deep = try #require(bulk.order.firstIndex { $0.hasSuffix("A/B/C/deep.txt") })
        let folderC = try #require(bulk.order.firstIndex { $0.hasSuffix("A/B/C") })
        #expect(folderC < deep)
    }

    @Test func fallbackReadsTheSameItems() throws {
        let root = try variedTree()
        defer { unlock(root) }
        let reader = FileWalk.FolderReader()
        reader.usesBulk = false
        let fallback = walk(root.url, reader: reader)
        let bulk = walk(root.url)
        #expect(fallback.items == bulk.items)
        // Clone IDs: from the listing, or asked per file; the same either way.
        #expect(fallback.clones == bulk.clones)
        let clone = try #require(bulk.clones[root.path("clone.bin").path(percentEncoded: false)] ?? nil)
        #expect(bulk.clones[root.path("A/big.bin").path(percentEncoded: false)] == clone)
        #expect(clone == SharedFiles.cloneID(root.path("clone.bin").path))
        // Small files that share nothing have no clone ID.
        #expect(bulk.clones[root.path("A/B/C/deep.txt").path(percentEncoded: false)] == .some(nil))
    }

    @Test func hardLinksShowTheirLinkCountAndInode() throws {
        let root = try variedTree()
        defer { unlock(root) }
        var links: [UInt64] = []
        FileWalk.walk(root.url) { item in
            if item.name == "big.bin" || item.name == "hard link.bin" {
                #expect(item.info.st_nlink == 2)
                links.append(item.info.st_ino)
            }
            return true
        }
        #expect(links.count == 2 && links[0] == links[1])
    }

    @Test func stopsWhenVisitSaysSo() throws {
        let root = try variedTree()
        defer { unlock(root) }
        var count = 0
        FileWalk.walk(root.url) { _ in
            count += 1
            return count < 3
        }
        #expect(count == 3)
    }

    @Test func skippedFoldersAreNotRead() throws {
        let root = try variedTree()
        defer { unlock(root) }
        var paths: [String] = []
        FileWalk.walk(root.url) { item in
            paths.append(item.path)
            if item.name == "A" { item.skipDescendants() }
            return true
        }
        #expect(paths.contains { $0.hasSuffix("/A") } && !paths.contains { $0.contains("/A/") })
    }

    /// The volumes of the startup volume group share a device number, so only the mount point says not to go in.
    @Test func doesNotEnterMountPointsOnTheSameDevice() throws {
        let volumes = URL(filePath: "/System/Volumes", directoryHint: .isDirectory)
        try #require(FileManager.default.fileExists(atPath: "/System/Volumes/Data"))
        var seen: [String: (Bool, stat)] = [:]
        FileWalk.walk(volumes) { item in
            seen[item.name] = (item.isEntered, item.info)
            item.skipDescendants()
            return true
        }
        let data = try #require(seen["Data"])
        #expect(!data.0)
        var info = stat()
        #expect(lstat("/System/Volumes/Data", &info) == 0)
        // The mount point is described as `lstat` sees it: the mounted volume's root.
        #expect(Facts(data.1) == Facts(info))
    }

    /// Under "/", paths have one slash, and firmlinks (/Users, /Applications…) are described as `lstat` sees them.
    @Test func walksTheTopOfTheStartupDisk() {
        var count = 0
        FileWalk.walk(URL(filePath: "/")) { item in
            count += 1
            #expect(item.path == "/" + item.name)
            var info = stat()
            if lstat(item.cPath, &info) == 0, item.kind != .directory || info.st_mode & S_IFMT == S_IFDIR {
                #expect(Facts(item.info) == Facts(info), "\(item.path)")
            }
            item.skipDescendants()
            return true
        }
        #expect(count > 5)
    }
}

/// `getattrlistbulk` records built by hand, for what a real folder rarely returns.
struct BulkRecordTests {
    /// One record: its length, the returned attributes, an error when given, the name's reference, `fields`, the name.
    private func record(common: attrgroup_t, file: attrgroup_t = 0, extended: attrgroup_t = 0, error: UInt32? = nil,
                        name: [UInt8], fields: [UInt8] = [], nameOffsetShift: Int32 = 0) -> [UInt8] {
        var body: [UInt8] = []
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { body.append(contentsOf: $0) } }
        append(attribute_set_t(commonattr: common | (error == nil ? 0 : attrgroup_t(ATTR_CMN_ERROR)), volattr: 0, dirattr: 0,
                               fileattr: file, forkattr: extended))
        if let error { append(error) }
        append(attrreference_t(attr_dataoffset: Int32(8 + fields.count) + nameOffsetShift, attr_length: UInt32(name.count + 1)))
        body += fields
        body += name + [0]
        while (body.count + 4) % 8 != 0 { body.append(0) }
        var length = UInt32(body.count + 4)
        return withUnsafeBytes(of: &length) { Array($0) } + body
    }

    private func parse(_ records: [[UInt8]], fd: Int32 = -1) -> (Bool, FileWalk.Listing) {
        var listing = FileWalk.Listing()
        let bytes = records.flatMap { $0 }
        let ok = bytes.withUnsafeBytes { FileWalk.FolderReader.parse($0, records: records.count, fd: fd, into: &listing) }
        return (ok, listing)
    }

    private let name = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME)

    @Test func readsEveryFieldOfACompleteRecord() {
        var fields: [UInt8] = []
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { fields.append(contentsOf: $0) } }
        append(dev_t(42)); append(fsobj_type_t(VREG.rawValue))
        append(timespec(tv_sec: 1, tv_nsec: 2)); append(timespec(tv_sec: 3, tv_nsec: 4))
        append(timespec(tv_sec: 5, tv_nsec: 6)); append(timespec(tv_sec: 7, tv_nsec: 8))
        append(uid_t(501)); append(gid_t(20)); append(UInt32(0o100644)); append(UInt32(UF_HIDDEN)); append(UInt64(777))
        append(UInt32(3)); append(Int64(8_192)); append(UInt32(4_096)); append(UInt32(0)); append(Int64(5_000))
        append(UInt64(99)); append(UInt64(EF_MAY_SHARE_BLOCKS | EF_NO_XATTRS))
        let common = name | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_CRTIME)
            | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_CHGTIME) | attrgroup_t(ATTR_CMN_ACCTIME) | attrgroup_t(ATTR_CMN_OWNERID)
            | attrgroup_t(ATTR_CMN_GRPID) | attrgroup_t(ATTR_CMN_ACCESSMASK) | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)
        let file = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE) | attrgroup_t(ATTR_FILE_IOBLOCKSIZE)
            | attrgroup_t(ATTR_FILE_DEVTYPE) | attrgroup_t(ATTR_FILE_DATALENGTH)
        // Any bytes in a name are kept as they are, even ones that are not UTF-8.
        let raw: [UInt8] = [0x66, 0xFF, 0xFE, 0x20, 0x41]
        let (ok, listing) = parse([record(common: common, file: file, extended: attrgroup_t(ATTR_CMNEXT_CLONEID) | attrgroup_t(ATTR_CMNEXT_EXT_FLAGS),
                                          name: raw, fields: fields)])
        #expect(ok)
        let entry = listing.entries.first
        #expect(entry?.info.st_dev == 42 && entry?.info.st_ino == 777 && entry?.info.st_nlink == 3)
        #expect(entry?.info.st_mode == S_IFREG | 0o644 && entry?.kind == .file)
        #expect(entry?.info.st_birthtimespec.tv_sec == 1 && entry?.info.st_mtimespec.tv_nsec == 4)
        #expect(entry?.info.st_ctimespec.tv_sec == 5 && entry?.info.st_atimespec.tv_sec == 7)
        #expect(entry?.info.st_uid == 501 && entry?.info.st_gid == 20 && entry?.info.st_flags == UInt32(UF_HIDDEN))
        #expect(entry?.info.st_blocks == 16 && entry?.info.st_size == 5_000 && entry?.info.st_blksize == 4_096)
        #expect(entry?.clone == .id(99) && entry?.mayHaveExtendedAttributes == false)
        #expect(listing.names.map { UInt8(bitPattern: $0) } == raw + [0])
    }

    @Test func asksTheFileItselfWhenTheListingFallsShort() throws {
        let folder = try TemporaryDirectory()
        try folder.write(bytes: 1_234, to: "real.txt")
        let fd = open(folder.url.path, O_RDONLY | O_DIRECTORY)
        defer { close(fd) }
        var expected = stat()
        #expect(lstat(folder.path("real.txt").path, &expected) == 0)
        // An entry with an error, one with attributes missing, and one with an error that no longer exists.
        let (ok, listing) = parse([
            record(common: name, error: UInt32(EIO), name: Array("real.txt".utf8)),
            record(common: name | attrgroup_t(ATTR_CMN_OBJTYPE), name: Array("real.txt".utf8), fields: withUnsafeBytes(of: fsobj_type_t(VREG.rawValue)) { Array($0) }),
            record(common: name, error: UInt32(EIO), name: Array("gone.txt".utf8)),
        ], fd: fd)
        #expect(ok)
        #expect(listing.entries.count == 2)
        #expect(listing.entries.allSatisfy { Facts($0.info) == Facts(expected) && $0.clone == .unknown })
        #expect(listing.names.count == 2 * ("real.txt".utf8.count + 1))
    }

    @Test func refusesRecordsThatDoNotFit() {
        // Says it is longer than the batch.
        var tooLong = record(common: name, name: Array("x".utf8))
        tooLong[0] = 0xFF
        #expect(!parse([tooLong]).0)
        // Its name lies past its end.
        #expect(!parse([record(common: name, name: Array("x".utf8), nameOffsetShift: 64)]).0)
        // The batch holds fewer records than the count says.
        var listing = FileWalk.Listing()
        let one = record(common: name, error: UInt32(ENOENT), name: Array("x".utf8))
        #expect(!one.withUnsafeBytes { FileWalk.FolderReader.parse($0, records: 2, fd: -1, into: &listing) })
        // "." and ".." are left out.
        let dots = parse([record(common: name, name: Array(".".utf8)), record(common: name, name: Array("..".utf8))])
        #expect(dots.0 && dots.1.entries.isEmpty)
    }
}

struct HomeScanBenchmarkTests {
    /// `DONDEP_HOME_BENCHMARK=1 swift test --filter HomeScanBenchmarkTests` times a Space Map index of the real home
    /// folder. It only reads: nothing is changed, and it prints numbers rather than checking them.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_HOME_BENCHMARK"] != nil))
    func homeSpaceIndex() {
        let home = FileFacts.userHome
        for round in 1 ... 2 {
            let start = ContinuousClock.now
            let index = SpaceIndex.build(root: home)
            let elapsed = ContinuousClock.now - start
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            print("Home index, round \(round): \(String(format: "%.2f", seconds)) s, \(index.size) bytes, \(index.levels.count) stored folders")
        }
    }
}
