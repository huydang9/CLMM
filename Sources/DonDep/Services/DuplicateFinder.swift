import CryptoKit
import Darwin
import Foundation
import IOKit
import os

/// One copy of a file whose content also exists elsewhere.
struct DuplicateFile: Identifiable, Hashable, Sendable {
    let url: URL
    /// Logical length, the same for every copy in a group.
    let size: Int64
    /// Bytes on disk: what removing this copy frees once the Trash is emptied.
    let allocatedSize: Int64
    /// Creation (birth) date; `.distantFuture` when unknown, so an unknown date never looks like the original.
    let created: Date
    let modified: Date
    var fingerprint: Fingerprint? = nil
    /// Why this copy can't be removed, shown next to it; nil when it can.
    var blocker: String? = nil

    var id: URL { url }
    var name: String { url.lastPathComponent }
    var isRemovable: Bool { blocker == nil }

    static func == (lhs: DuplicateFile, rhs: DuplicateFile) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Files with identical content (same size and SHA-256). One copy is always kept.
struct DuplicateGroup: Identifiable, Sendable {
    /// Hex SHA-256 of the content.
    let id: String
    /// The kept copy first, then the others in `KeepChoice` order.
    var files: [DuplicateFile]
    var keep: URL
    /// What the copies are, for the Kind filter.
    var kind: DuplicateKind = .other

    var size: Int64 { files.first?.size ?? 0 }
    var kept: DuplicateFile? { files.first { $0.url == keep } }
    var name: String { kept?.name ?? files.first?.name ?? "" }
    /// Copies that may go: every copy but the kept one, except those that can't be removed.
    var removable: [DuplicateFile] { files.filter { $0.isRemovable && $0.url != keep } }
    var reclaimable: Int64 { removable.reduce(0) { $0 + $1.allocatedSize } }

    /// The part of `selection` that may be removed from this group: never the kept copy, never a copy that can't be
    /// removed, and never every copy, whatever the selection holds.
    func allowed(_ selection: Set<URL>) -> [DuplicateFile] {
        let chosen = removable.filter { selection.contains($0.url) }
        return chosen.count < files.count ? chosen : []
    }
}

/// A choice of which copy to keep, made for one group or for every group on screen at once.
enum KeepRule: Hashable, Sendable {
    /// CLMM's own choice (`KeepChoice.ordered`).
    case automatic
    /// The copy created last, or first.
    case newest, oldest
    /// The copy inside this folder, at any depth; a group with no copy there keeps its choice.
    case inFolder(URL)
}

/// Which copy of a group to keep when nothing else says so, in this order:
/// 1. a copy DonDep can't remove anyway (an APFS clone, a hard link, synced, locked…), since it stays regardless;
/// 2. a copy outside Downloads and Desktop, the folders where files land before they are put away;
/// 3. a copy whose name is not a copy name of another one's ("Report (1).pdf", "Report copy.pdf", "Report 2.pdf");
/// 4. the oldest creation date: the copies are byte for byte the same, so modification dates say nothing, while the
///    first one created is usually the original and the rest were copied or downloaded again;
/// 5. the shortest, then alphabetically first path, so the choice never depends on scan order.
enum KeepChoice {
    static func ordered(_ files: [DuplicateFile], home: URL = FileFacts.userHome) -> [DuplicateFile] {
        let homePath = home.path(percentEncoded: false).trimmingSuffix("/").lowercased()
        let stems = Set(files.map(stem))
        let keys = files.map { file in
            (blocked: file.isRemovable ? 1 : 0, place: placeRank(file.url, home: homePath),
             copy: isCopyName(stem(file), among: stems) ? 1 : 0, created: file.created, path: file.url.path(percentEncoded: false))
        }
        return files.indices.sorted { a, b in
            let x = keys[a], y = keys[b]
            if x.blocked != y.blocked { return x.blocked < y.blocked }
            if x.place != y.place { return x.place < y.place }
            if x.copy != y.copy { return x.copy < y.copy }
            if x.created != y.created { return x.created < y.created }
            if x.path.count != y.path.count { return x.path.count < y.path.count }
            return x.path < y.path
        }.map { files[$0] }
    }

    static func preferred(_ files: [DuplicateFile], home: URL = FileFacts.userHome) -> URL? { ordered(files, home: home).first?.url }

    /// The copy `rule` keeps, or nil when no copy fits it (no copy in that folder). Ties go to the automatic order, and
    /// an unknown creation date never counts as newest or oldest.
    static func pick(_ rule: KeepRule, in files: [DuplicateFile], home: URL = FileFacts.userHome) -> URL? {
        let ordered = ordered(files, home: home)
        switch rule {
        case .automatic:
            return ordered.first?.url
        case .newest, .oldest:
            let dated = ordered.filter { $0.created != .distantFuture }
            guard let first = dated.first else { return ordered.first?.url }
            // Strictly newer or older only, so equal dates keep the automatic order.
            let pick = dated.reduce(first) { best, file in
                (rule == .newest ? file.created > best.created : file.created < best.created) ? file : best
            }
            return pick.url
        case .inFolder(let folder):
            let raw = folder.path(percentEncoded: false)
            let path = (FileFacts.realPath(raw) ?? raw).trimmingSuffix("/").lowercased()
            return ordered.first { $0.url.path(percentEncoded: false).lowercased().isStrictDescendant(of: path) }?.url
        }
    }

    /// 2 for Downloads, 1 for Desktop, 0 anywhere else.
    static func placeRank(_ url: URL, home: String) -> Int {
        let path = url.path(percentEncoded: false).lowercased()
        if path.isStrictDescendant(of: home + "/downloads") { return 2 }
        if path.isStrictDescendant(of: home + "/desktop") { return 1 }
        return 0
    }

    static func stem(_ file: DuplicateFile) -> String { file.url.deletingPathExtension().lastPathComponent.lowercased() }

    /// The name with a copy suffix taken off, when it has one: "report copy 2" → "report", "report (1)" → "report",
    /// "report-2" → "report", "report 3" → "report", "report bản sao" → "report".
    static func copyBase(_ stem: String) -> String? {
        let patterns = [/^(.+?) (?:copy|bản sao)(?: \d+)?$/, /^(.+?) ?\(\d+\)$/, /^(.+?)-\d{1,2}$/, /^(.+?) \d{1,2}$/]
        for pattern in patterns {
            if let match = stem.wholeMatch(of: pattern) { return String(match.1) }
        }
        return nil
    }

    /// Only a copy of another name in the group counts, so "IMG 2" alone is not taken for a copy.
    static func isCopyName(_ stem: String, among stems: Set<String>) -> Bool {
        guard let base = copyBase(stem) else { return false }
        return stems.contains(base)
    }
}

/// Finds files with the same content in a few user folders, without ever downloading iCloud files.
///
/// Files are grouped by size, then by a SHA-256 of three 16 KiB samples (start, middle, end) and the size, then by a
/// SHA-256 of the whole file read in 1 MiB chunks, so most files are never read in full. The sets that could free the
/// most are compared first, and each group is handed on (`found`) once no set still being compared could free more, so
/// groups arrive in their final order. Hidden items, `~/Library`, package contents (apps, photo libraries), Git working
/// trees and dependency folders, developer and system files (`DeveloperFiles`), other volumes, symbolic links, iCloud
/// placeholders and the ignore list are skipped. Several hard links to one file count as that one file. Every copy is
/// then checked as removal would check it, and copies that are APFS clones of each other are marked: they already share
/// their data, so removing one frees nothing.
struct DuplicateFinder: Sendable {
    static let defaultFolderNames = ["Downloads", "Desktop", "Documents", "Pictures", "Movies", "Music"]
    static let defaultMinimumSize: Int64 = 1_000_000
    /// Bytes read at each of the three sample places. Four APFS blocks: on an SSD a read this small costs about what one
    /// block does, and on a hard disk the three seeks cost far more than the bytes, so larger pieces would only read
    /// more (the old two 64 KiB ends read 128 KiB a file, these 48 KiB) without telling more files apart: files that
    /// differ almost always differ in their first blocks, and those alike there (camera clips, disk images with one
    /// layout) are told apart by the middle.
    static let pieceLength = 16_384
    /// Files no longer than this are read whole once, by the sample comparison.
    static let sampleLength = 3 * pieceLength
    static let chunkLength = 1 << 20

    /// A SHA-256, kept in 32 bytes without an allocation.
    typealias Digest = SIMD4<UInt64>

    static var defaultRoots: [URL] {
        defaultFolderNames.map { FileFacts.userHome.appending(path: $0, directoryHint: .isDirectory) }
            .filter { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }
    }

    var roots: [URL]
    var minimumSize: Int64 = defaultMinimumSize
    var home: URL = FileFacts.userHome
    /// Folders on the ignore list are not entered, and files on it are not compared.
    var exclusions: Exclusions = .saved
    /// Each copy is checked as removal would check it, to show which ones must stay; nil leaves the check out.
    var policy: RemovalPolicy? = RemovalPolicy()
    /// Files read at the same time; nil picks it from the disk the folders are on (`VolumeFacts.readers`).
    var parallelReads: Int? = nil
    /// Digests from earlier scans in this session; nil reads everything.
    var cache: DuplicateHashCache? = nil

    struct Progress: Sendable, Equatable {
        enum Stage: Sendable { case collecting, comparing, checking }

        var stage: Stage = .collecting
        var itemsVisited = 0
        /// Files at least `minimumSize` long.
        var candidates = 0
        /// Files that share their size with another, the only ones read.
        var filesToCompare = 0
        var filesCompared = 0
        /// What is left to read, at most: the samples of every file, and all of every file still alike.
        var bytesToRead: Int64 = 0
        var bytesRead: Int64 = 0
        var folder: String?

        var fraction: Double {
            switch stage {
            case .collecting: 0
            case .comparing: bytesToRead > 0 ? min(1, Double(bytesRead) / Double(bytesToRead)) : 1
            case .checking: 1
            }
        }
    }

    /// Stops a scan from any thread, including the parallel readers that `Task.isCancelled` does not reach.
    final class Cancellation: Sendable {
        private let flag = OSAllocatedUnfairLock(initialState: false)
        init() {}
        func cancel() { flag.withLock { $0 = true } }
        var isCancelled: Bool { flag.withLock { $0 } || Task.isCancelled }
    }

    /// What the walk keeps about a file that is big enough.
    struct Candidate: Sendable {
        let path: String
        let device: dev_t
        let inode: UInt64
        let size: Int64
        let allocatedSize: Int64
        let modifiedNanos: Int64
        /// Status change time, which nothing can set back: only the hash cache uses it.
        let changedNanos: Int64
        let created: Date
        let linkCount: UInt16

        init(path: String, info: stat) {
            self.path = path
            device = info.st_dev
            inode = info.st_ino
            size = Int64(info.st_size)
            allocatedSize = info.allocatedSize
            modifiedNanos = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
            changedNanos = Int64(info.st_ctimespec.tv_sec) * 1_000_000_000 + Int64(info.st_ctimespec.tv_nsec)
            let birth = info.st_birthtimespec
            created = birth.tv_sec > 0 ? Date(timeIntervalSince1970: Double(birth.tv_sec) + Double(birth.tv_nsec) / 1e9) : .distantFuture
            linkCount = info.st_nlink
        }

        var modified: Date { Date(timeIntervalSince1970: Double(modifiedNanos) / 1e9) }

        /// Still the object the walk saw, unchanged.
        func matches(_ info: stat) -> Bool {
            info.st_mode & S_IFMT == S_IFREG && info.st_dev == device && info.st_ino == inode && Int64(info.st_size) == size
                && Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec) == modifiedNanos
        }
    }

    enum Skip: Equatable, Sendable { case hidden, dataless, tooSmall }

    /// Why a file found by the walk is not compared, or nil when it is. An iCloud placeholder (`SF_DATALESS`) is never
    /// opened: reading it would download it.
    static func skipReason(name: String, size: Int64, flags: UInt32, minimumSize: Int64) -> Skip? {
        if name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0 { return .hidden }
        if flags & UInt32(SF_DATALESS) != 0 { return .dataless }
        if size < max(1, minimumSize) { return .tooSmall }
        return nil
    }

    /// Dependency folders package managers fill, the same in every project that uses one package.
    static let dependencyFolderNames: Set<String> = ["node_modules", "bower_components", "pods"]

    /// Someone's project, never searched: a Git working tree, with a `.git`
    /// folder or the `.git` file of a worktree or submodule, or a dependency folder. A copy there is part of the project,
    /// and removing it would change or break the project.
    static func isProjectFolder(_ path: String, name: String) -> Bool {
        dependencyFolderNames.contains(name.lowercased()) || JunkScanner.fileType(path + "/.git") != nil
    }

    /// Roots that may be scanned: real folders (not symbolic links) inside the home folder, outside `~/Library`, on
    /// the home folder's disk, without one inside another.
    static func usableRoots(_ roots: [URL], home: URL) -> [URL] {
        let homePath = home.path(percentEncoded: false).trimmingSuffix("/")
        guard let homeFacts = Fingerprint(path: homePath) else { return [] }
        var paths: [String] = []
        for root in roots {
            let path = root.path(percentEncoded: false).trimmingSuffix("/")
            guard FileFacts.realPath(path) == path, let facts = Fingerprint(path: path), facts.isDirectory,
                  facts.device == homeFacts.device, path.isDescendant(orSameAs: homePath),
                  !path.lowercased().isDescendant(orSameAs: (homePath + "/Library").lowercased()) else { continue }
            paths.append(path)
        }
        let unique = Set(paths)
        return unique.filter { path in !unique.contains { path.isStrictDescendant(of: $0) } }
            .sorted().map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    /// Files read at the same time for `roots`: the fewest any of their disks allows.
    static func readers(for roots: [URL], facts: (URL) -> VolumeFacts = VolumeFacts.of) -> Int {
        roots.map { facts($0).readers }.min() ?? 1
    }

    /// The groups of identical files, those that free the most first. `found` gets each group as soon as it is sure
    /// of its place, in this same order; a stopped scan returns nothing (what `found` got stays valid).
    func scan(cancellation: Cancellation = Cancellation(), progress: (@Sendable (Progress) -> Void)? = nil,
              found: (@Sendable (DuplicateGroup) -> Void)? = nil) -> [DuplicateGroup] {
        FileFacts.withoutMaterializing {
            let reporter = Reporter(progress)
            let roots = Self.usableRoots(roots, home: home).filter { !exclusions.excludes($0) }
            // Watching starts before the walk, so whatever changes after a file's facts are read is reported.
            let token = cache?.begin(roots: roots.map { $0.path(percentEncoded: false).trimmingSuffix("/") })
            let bySize = collect(roots, cancellation: cancellation, reporter: reporter)
            var groups: [DuplicateGroup] = []
            if !cancellation.isCancelled {
                let comparison = Comparison(finder: self, sets: bySize.values.filter { $0.count > 1 }, token: token,
                                            cancellation: cancellation, reporter: reporter, found: found)
                groups = comparison.run(readers: parallelReads ?? Self.readers(for: roots))
            }
            let completed = !cancellation.isCancelled
            if let token { cache?.end(token, completed: completed) }
            guard completed else { return [] }
            reporter.update(force: true) { progress in
                progress.stage = .checking
                progress.filesCompared = progress.filesToCompare
                progress.bytesToRead = progress.bytesRead
            }
            return groups
        }
    }

    // MARK: Walking

    private func collect(_ roots: [URL], cancellation: Cancellation, reporter: Reporter) -> [Int64: [Candidate]] {
        var bySize: [Int64: [Candidate]] = [:]
        // Hard links: the first path reached stands for the file.
        var seen = Set<FileKey>()
        let library = (home.path(percentEncoded: false).trimmingSuffix("/") + "/Library").lowercased()
        var visited = 0, found = 0
        for root in roots {
            FileWalk.walk(root) { item in
                if cancellation.isCancelled { return false }
                visited += 1
                if visited.isMultiple(of: 500) {
                    let folder = item.url.deletingLastPathComponent().abbreviatedPath
                    reporter.update { [visited, found] in
                        $0.itemsVisited = visited
                        $0.candidates = found
                        $0.folder = folder
                    }
                }
                let info = item.info
                switch item.kind {
                case .symlink: break
                case .directory:
                    guard item.isEntered else { break }
                    let name = item.name
                    if name.hasPrefix(".") || info.st_flags & UInt32(UF_HIDDEN) != 0 || item.path.lowercased() == library
                        || exclusions.excludes(item.path) || Self.isProjectFolder(item.path, name: name)
                        || DeveloperFiles.skipsFolder(named: name)
                        || (try? item.url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true {
                        item.skipDescendants()
                    }
                case .file:
                    guard info.st_mode & S_IFMT == S_IFREG,
                          Self.skipReason(name: item.name, size: Int64(info.st_size), flags: info.st_flags, minimumSize: minimumSize) == nil,
                          !DeveloperFiles.skipsFile(named: item.name),
                          !exclusions.excludes(item.path),
                          seen.insert(FileKey(device: info.st_dev, inode: info.st_ino)).inserted else { break }
                    found += 1
                    bySize[Int64(info.st_size), default: []].append(Candidate(path: item.path, info: info))
                }
                return true
            }
        }
        reporter.update(force: true) { [visited, found] in
            $0.itemsVisited = visited
            $0.candidates = found
        }
        return bySize
    }

    private struct FileKey: Hashable {
        let device: dev_t
        let inode: UInt64
    }

    // MARK: Reading

    /// Where a file of `size` bytes is sampled: its start, its middle (on a 4 KiB block boundary) and its end, or all
    /// of it when it is no longer than the three pieces.
    static func sampleRanges(size: Int64) -> [Range<Int64>] {
        let piece = Int64(pieceLength)
        guard size > 3 * piece else { return [0 ..< size] }
        let middle = (size - piece) / 2 & ~4_095
        return [0 ..< piece, middle ..< middle + piece, size - piece ..< size]
    }

    /// SHA-256 of a file's size and its samples with their places, or of all of it (exactly `contentDigest`) when the
    /// samples would cover it.
    static func sampleDigest(of file: Candidate, onRead: (Int) -> Void = { _ in }) -> Digest? {
        guard let descriptor = open(file) else { return nil }
        defer { close(descriptor) }
        let ranges = sampleRanges(size: file.size)
        let isWhole = ranges.count == 1
        var hasher = SHA256()
        if !isWhole { withUnsafeBytes(of: UInt64(file.size).littleEndian) { hasher.update(bufferPointer: $0) } }
        var buffer = [UInt8](repeating: 0, count: max(1, isWhole ? Int(file.size) : pieceLength))
        for range in ranges {
            if !isWhole { withUnsafeBytes(of: UInt64(range.lowerBound).littleEndian) { hasher.update(bufferPointer: $0) } }
            let count = Int(range.count)
            let read = buffer.withUnsafeMutableBytes { readFully(descriptor, into: $0.baseAddress!, count: count, at: off_t(range.lowerBound)) }
            guard read == count else { return nil }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(read))) }
            onRead(read)
        }
        if isWhole {
            // This digest stands for the whole content, so the file must not have changed while it was read.
            var after = stat()
            guard fstat(descriptor, &after) == 0, file.matches(after) else { return nil }
        }
        return digest(hasher)
    }

    /// SHA-256 of a whole file, read in `chunkLength` pieces without filling the disk cache.
    static func contentDigest(of file: Candidate, cancellation: Cancellation? = nil, onRead: (Int) -> Void = { _ in }) -> Digest? {
        guard let descriptor = open(file) else { return nil }
        defer { close(descriptor) }
        _ = fcntl(descriptor, F_NOCACHE, 1)
        var hasher = SHA256()
        var buffer = [UInt8](repeating: 0, count: chunkLength)
        var offset: Int64 = 0
        while offset < file.size {
            if cancellation?.isCancelled == true { return nil }
            let wanted = Int(min(Int64(chunkLength), file.size - offset))
            let read = buffer.withUnsafeMutableBytes { readFully(descriptor, into: $0.baseAddress!, count: wanted, at: off_t(offset)) }
            guard read == wanted else { return nil }
            buffer.withUnsafeBytes { hasher.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(read))) }
            onRead(read)
            offset += Int64(read)
        }
        // A file that grew while it was read is not what the walk saw.
        var after = stat()
        guard fstat(descriptor, &after) == 0, file.matches(after) else { return nil }
        return digest(hasher)
    }

    private static func digest(_ hasher: SHA256) -> Digest {
        hasher.finalize().withUnsafeBytes { $0.loadUnaligned(as: Digest.self) }
    }

    /// The digest as 64 hex digits, byte by byte.
    static func hex(_ digest: Digest) -> String {
        withUnsafeBytes(of: digest) { $0.map { String(format: "%02x", $0) }.joined() }
    }

    /// Opens the file the walk saw, only if it is still that file, unchanged, and its data is on this Mac.
    private static func open(_ file: Candidate) -> Int32? {
        let descriptor = Darwin.open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard descriptor >= 0 else { return nil }
        var info = stat()
        guard fstat(descriptor, &info) == 0, file.matches(info), info.st_flags & UInt32(SF_DATALESS) == 0 else {
            close(descriptor)
            return nil
        }
        return descriptor
    }

    private static func readFully(_ descriptor: Int32, into buffer: UnsafeMutableRawPointer, count: Int, at offset: off_t) -> Int {
        var done = 0
        while done < count {
            let read = pread(descriptor, buffer + done, count - done, offset + off_t(done))
            if read < 0, errno == EINTR { continue }
            guard read > 0 else { break }
            done += read
        }
        return done
    }

    // MARK: Checking

    /// A group from files with the same content: each copy checked again and marked when it can't be removed, and the
    /// copy to keep chosen. Nil when fewer than two copies are left.
    fileprivate func group(_ candidates: [Candidate], digest: Digest) -> DuplicateGroup? {
        var files: [DuplicateFile] = []
        var clones: [FileKey: [Int]] = [:]
        for candidate in candidates {
            var info = stat()
            // Changed after it was read: left out rather than shown with stale facts.
            guard lstat(candidate.path, &info) == 0, candidate.matches(info), let fingerprint = Fingerprint(path: candidate.path) else { continue }
            let url = URL(filePath: candidate.path)
            var blocker: String?
            if candidate.linkCount > 1 { blocker = RemovalPolicy.Refusal.hardLinked.description }
            if blocker == nil, let refusal = policy?.check(url, scope: .userFile, reviewed: fingerprint) { blocker = refusal.description }
            if candidate.size >= SharedFiles.smallestCheckedClone, let clone = candidate.path.withCString(SharedFiles.cloneID) {
                clones[FileKey(device: candidate.device, inode: clone), default: []].append(files.count)
            }
            files.append(DuplicateFile(url: url, size: candidate.size, allocatedSize: candidate.allocatedSize, created: candidate.created,
                                       modified: candidate.modified, fingerprint: fingerprint, blocker: blocker))
        }
        for members in clones.values where members.count > 1 {
            for index in members { files[index].blocker = Self.cloneNote }
        }
        return Self.makeGroup(files, id: Self.hex(digest), home: home)
    }

    static var cloneNote: String { String(localized: "Shares its data with a clone here, so removing it frees no space.") }

    /// Orders the copies and picks the one to keep; nil for fewer than two copies.
    static func makeGroup(_ files: [DuplicateFile], id: String, home: URL) -> DuplicateGroup? {
        guard files.count > 1 else { return nil }
        let ordered = KeepChoice.ordered(files, home: home)
        return DuplicateGroup(id: id, files: ordered, keep: ordered[0].url, kind: DuplicateKind.of(ordered))
    }
}

// MARK: - Disks

/// What decides how many files a scan reads at once on a volume.
struct VolumeFacts: Equatable, Sendable {
    enum Medium: Equatable, Sendable { case solidState, rotational, unknown }

    var isLocal: Bool?
    var isInternal: Bool?
    var isRemovable: Bool?
    var medium: Medium = .unknown

    /// 4 on a built-in solid-state disk, where parallel reads overlap; 1 on a hard disk (4 readers would make its head
    /// jump between files), a removable or external disk, a network volume, or anything not known for sure.
    var readers: Int {
        isLocal == true && isInternal == true && isRemovable == false && medium == .solidState ? 4 : 1
    }

    /// Read from the volume's resource values and, for the medium, from IOKit (about a millisecond).
    static func of(_ url: URL) -> VolumeFacts {
        let values = try? url.resourceValues(forKeys: [.volumeIsLocalKey, .volumeIsInternalKey, .volumeIsRemovableKey])
        return VolumeFacts(isLocal: values?.volumeIsLocal, isInternal: values?.volumeIsInternal, isRemovable: values?.volumeIsRemovable,
                           medium: medium(of: url.path(percentEncoded: false)))
    }

    /// The medium under the volume holding `path`: the "Medium Type" every storage device above its BSD disk reports in
    /// IOKit (an APFS volume reaches its physical store through its container).
    static func medium(of path: String) -> Medium {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return .unknown }
        let source = withUnsafePointer(to: &info.f_mntfromname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
        guard source.hasPrefix("/dev/") else { return .unknown }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, String(source.dropFirst(5))))
        guard service != 0 else { return .unknown }
        defer { IOObjectRelease(service) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(service, kIOServicePlane, IOOptionBits(kIORegistryIterateParents | kIORegistryIterateRecursively),
                                            &iterator) == KERN_SUCCESS else { return .unknown }
        defer { IOObjectRelease(iterator) }
        var types: [String] = []
        var entry = IOIteratorNext(iterator)
        while entry != 0 {
            if let characteristics = IORegistryEntryCreateCFProperty(entry, "Device Characteristics" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? [String: Any], let type = characteristics["Medium Type"] as? String {
                types.append(type)
            }
            IOObjectRelease(entry)
            entry = IOIteratorNext(iterator)
        }
        return medium(types: types)
    }

    /// Solid state only when every device found says so; any hard disk (a Fusion Drive has one) makes it rotational.
    static func medium(types: [String]) -> Medium {
        if types.contains("Rotational") { return .rotational }
        return !types.isEmpty && types.allSatisfy { $0 == "Solid State" } ? .solidState : .unknown
    }
}

// MARK: - Comparing

/// Compares sets of files that share a size on up to `readers` threads. Every read is queued by the most its set could
/// free (`bound`), so the samples of the biggest sets are read first, and files whose samples match are read whole
/// before the samples of any set that could free less.
///
/// Groups are listed by what they free, then by file size, then in the order their sets were made (sets of one size
/// are split in the order the walk met their files, so this order doesn't depend on timing). A group is handed on once
/// no set still open could make a group that goes before it, so `found` sees the groups in their final order and a list
/// showing them only ever grows at the end.
private final class Comparison: @unchecked Sendable {
    typealias Candidate = DuplicateFinder.Candidate
    typealias Digest = DuplicateFinder.Digest

    enum Stage { case sample, content }

    /// Files that may still hold duplicates, waiting for their digests.
    private struct Unit {
        let files: [Candidate]
        let stage: Stage
        let bound: Int64
        var digests: [Digest?]
        var remaining: Int
    }

    private struct Job {
        let bound: Int64
        let unit: Int
        let member: Int
    }

    /// A unit still open, as the best group it could make: `bound`, its size, its place.
    private struct OpenUnit {
        let bound: Int64
        let size: Int64
        let unit: Int
    }

    /// A group waiting for the units that could go before it, with the place of the unit it came from.
    private struct Ready {
        let group: DuplicateGroup
        let unit: Int
    }

    /// The order of the list: most to free, biggest files, earliest unit, then digest (groups of one unit).
    private static func ranksBefore(_ a: Ready, _ b: Ready) -> Bool {
        (a.group.reclaimable, a.group.size, b.unit, b.group.id) > (b.group.reclaimable, b.group.size, a.unit, a.group.id)
    }

    /// What one finished unit led to.
    private struct Outcome {
        var units: [[Candidate]] = []
        /// In digest order.
        var groups: [DuplicateGroup] = []
        var settled = 0
        /// Bytes of whole files no longer to be read.
        var unread: Int64 = 0
    }

    private let finder: DuplicateFinder
    private let token: DuplicateHashCache.Token?
    private let cancellation: DuplicateFinder.Cancellation
    private let reporter: Reporter
    private let found: (@Sendable (DuplicateGroup) -> Void)?

    // Guarded by `condition`.
    private let condition = NSCondition()
    private var units: [Int: Unit] = [:]
    private var nextUnit = 0
    private var jobs = PriorityQueue<Job> { ($0.bound, $1.unit, $1.member) > ($1.bound, $0.unit, $0.member) }
    private var open = PriorityQueue<OpenUnit> { ($0.bound, $0.size, $1.unit) > ($1.bound, $1.size, $0.unit) }
    private var ready = PriorityQueue<Ready>(isBefore: Comparison.ranksBefore)
    private var running = 0
    private var emitted: [DuplicateGroup] = []

    init(finder: DuplicateFinder, sets: [[Candidate]], token: DuplicateHashCache.Token?, cancellation: DuplicateFinder.Cancellation,
         reporter: Reporter, found: (@Sendable (DuplicateGroup) -> Void)?) {
        self.finder = finder
        self.token = token
        self.cancellation = cancellation
        self.reporter = reporter
        self.found = found
        let ordered = sets.map { (bound: Self.bound($0), files: $0) }.sorted { ($0.bound, $0.files[0].size) > ($1.bound, $1.files[0].size) }
        for set in ordered { add(set.files, stage: .sample) }
        let files = sets.reduce(0) { $0 + $1.count }
        let bytes = sets.joined().reduce(Int64(0)) { total, file in
            total + (file.size <= Int64(DuplicateFinder.sampleLength) ? file.size : Int64(DuplicateFinder.sampleLength) + file.size)
        }
        reporter.update(force: true) { progress in
            progress.stage = .comparing
            progress.filesToCompare = files
            progress.bytesToRead = bytes
        }
    }

    /// The most a group from these files could free: all their space but the smallest copy's.
    static func bound(_ files: [Candidate]) -> Int64 {
        files.reduce(0) { $0 + $1.allocatedSize } - (files.map(\.allocatedSize).min() ?? 0)
    }

    func run(readers: Int) -> [DuplicateGroup] {
        DispatchQueue.concurrentPerform(iterations: max(1, readers)) { _ in
            FileFacts.withoutMaterializing { work() }
        }
        return condition.withLock { emitted }
    }

    private func work() {
        condition.lock()
        defer {
            condition.broadcast()
            condition.unlock()
        }
        while !cancellation.isCancelled {
            guard let job = jobs.pop() else {
                // Another reader may still add work; none running means everything is done.
                guard running > 0 else { return }
                condition.wait()
                continue
            }
            running += 1
            // Read through the dictionary, so no copy of the unit outlives this line and makes storing the digest copy it.
            let file = units[job.unit]!.files[job.member], stage = units[job.unit]!.stage
            condition.unlock()
            let digest = digest(of: file, stage: stage)
            condition.lock()
            units[job.unit]!.digests[job.member] = digest
            units[job.unit]!.remaining -= 1
            if units[job.unit]!.remaining == 0 {
                let finished = units[job.unit]!
                condition.unlock()
                let outcome = settle(finished)
                condition.lock()
                units[job.unit] = nil
                for files in outcome.units { add(files, stage: .content) }
                for group in outcome.groups { ready.push(Ready(group: group, unit: job.unit)) }
                let settled = outcome.settled, unread = outcome.unread
                reporter.update { progress in
                    progress.filesCompared += settled
                    progress.bytesToRead -= unread
                }
                emit()
            }
            running -= 1
            condition.broadcast()
        }
    }

    /// Queues the reads of a new unit. Called with the lock held.
    private func add(_ files: [Candidate], stage: Stage) {
        let id = nextUnit
        nextUnit += 1
        let bound = Self.bound(files)
        units[id] = Unit(files: files, stage: stage, bound: bound, digests: Array(repeating: nil, count: files.count), remaining: files.count)
        open.push(OpenUnit(bound: bound, size: files[0].size, unit: id))
        for member in files.indices { jobs.push(Job(bound: bound, unit: id, member: member)) }
    }

    /// Hands on, best first, the groups no open unit could go before. Called with the lock held.
    private func emit() {
        while let best = ready.first {
            while let top = open.first, units[top.unit] == nil { _ = open.pop() }
            // A group from `top` frees at most its bound, has its size and comes from it or a later unit.
            if let top = open.first, (best.group.reclaimable, best.group.size, top.unit) <= (top.bound, top.size, best.unit) { return }
            _ = ready.pop()
            emitted.append(best.group)
            found?(best.group)
        }
    }

    private func digest(of file: Candidate, stage: Stage) -> Digest? {
        let cache = token == nil ? nil : finder.cache
        let onRead: (Int) -> Void = { [reporter] read in reporter.update { $0.bytesRead += Int64(read) } }
        let isWhole = file.size <= Int64(DuplicateFinder.sampleLength)
        switch stage {
        case .sample:
            if let token, let cached = isWhole ? cache?.content(of: file, token: token) : cache?.sample(of: file, token: token) {
                let skipped = isWhole ? file.size : Int64(DuplicateFinder.sampleLength)
                reporter.update { $0.bytesToRead -= skipped }
                return cached
            }
            let digest = DuplicateFinder.sampleDigest(of: file, onRead: onRead)
            if let token, let digest {
                if isWhole { cache?.store(content: digest, of: file, token: token) } else { cache?.store(sample: digest, of: file, token: token) }
            }
            return digest
        case .content:
            if let token, let cached = cache?.content(of: file, token: token) {
                reporter.update { $0.bytesToRead -= file.size }
                return cached
            }
            let digest = DuplicateFinder.contentDigest(of: file, cancellation: cancellation, onRead: onRead)
            if let token, let digest { cache?.store(content: digest, of: file, token: token) }
            return digest
        }
    }

    /// Splits a finished unit by digest: matching samples go on to a full read (unless they covered the whole file), and
    /// matching contents become groups, checked as removal would check them.
    private func settle(_ unit: Unit) -> Outcome {
        var buckets: [Digest: [Candidate]] = [:]
        var order: [Digest] = []
        for (file, digest) in zip(unit.files, unit.digests) {
            guard let digest else { continue }
            if buckets[digest] == nil { order.append(digest) }
            buckets[digest, default: []].append(file)
        }
        var outcome = Outcome()
        let needsContent = unit.stage == .sample && unit.files[0].size > Int64(DuplicateFinder.sampleLength)
        var moved = 0
        for digest in order {
            guard let files = buckets[digest], files.count > 1 else { continue }
            if needsContent {
                outcome.units.append(files)
                moved += files.count
            } else if let group = finder.group(files, digest: digest) {
                outcome.groups.append(group)
            }
        }
        outcome.settled = unit.files.count - moved
        if needsContent { outcome.unread = Int64(unit.files.count - moved) * unit.files[0].size }
        return outcome
    }
}

/// A binary heap: `first` is the element no other comes before.
struct PriorityQueue<Element> {
    private var items: [Element] = []
    private let isBefore: (Element, Element) -> Bool

    init(isBefore: @escaping (Element, Element) -> Bool) { self.isBefore = isBefore }

    var first: Element? { items.first }
    var count: Int { items.count }
    var isEmpty: Bool { items.isEmpty }

    mutating func push(_ element: Element) {
        items.append(element)
        var child = items.count - 1
        while child > 0 {
            let parent = (child - 1) / 2
            guard isBefore(items[child], items[parent]) else { break }
            items.swapAt(child, parent)
            child = parent
        }
    }

    mutating func pop() -> Element? {
        guard !items.isEmpty else { return nil }
        items.swapAt(0, items.count - 1)
        let top = items.removeLast()
        var parent = 0
        while true {
            let left = 2 * parent + 1, right = left + 1
            var best = parent
            if left < items.count, isBefore(items[left], items[best]) { best = left }
            if right < items.count, isBefore(items[right], items[best]) { best = right }
            guard best != parent else { break }
            items.swapAt(parent, best)
            parent = best
        }
        return top
    }
}

/// Collects progress from the walk and the parallel readers and hands it on at most 20 times a second.
private final class Reporter: Sendable {
    private struct State {
        var progress = DuplicateFinder.Progress()
        var lastSent = ContinuousClock.now - .seconds(1)
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let send: (@Sendable (DuplicateFinder.Progress) -> Void)?

    init(_ send: (@Sendable (DuplicateFinder.Progress) -> Void)?) { self.send = send }

    func update(force: Bool = false, _ change: @Sendable (inout DuplicateFinder.Progress) -> Void) {
        let snapshot: DuplicateFinder.Progress? = state.withLock { state in
            change(&state.progress)
            let now = ContinuousClock.now
            guard force || now - state.lastSent >= .milliseconds(50) else { return nil }
            state.lastSent = now
            return state.progress
        }
        if let snapshot { send?(snapshot) }
    }
}
