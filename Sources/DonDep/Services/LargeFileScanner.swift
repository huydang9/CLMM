import Darwin
import Foundation
import UniformTypeIdentifiers

struct LargeFile: Identifiable, Hashable, Sendable {
    let url: URL
    /// Allocated size, the space the file takes on disk (as Finder's "on disk"), which is what removing it frees.
    let size: Int64
    /// Last content modification; `.distantPast` when unknown.
    let modified: Date
    /// When it was added to its folder and last opened (`UsageDates.readFromFileSystem`).
    let dates: UsageDates
    let kind: FileKind
    var fingerprint: Fingerprint? = nil

    init(url: URL, size: Int64, modified: Date, dates: UsageDates = UsageDates(), fingerprint: Fingerprint? = nil) {
        self.url = url
        self.size = size
        self.modified = modified
        self.dates = dates
        kind = FileKind(of: url)
        self.fingerprint = fingerprint
    }

    var id: URL { url }
    var name: String { url.lastPathComponent }

    static func == (lhs: LargeFile, rhs: LargeFile) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Finds big regular files under a folder: hidden files, package contents
/// (apps, photo libraries), other volumes, iCloud placeholders and the top-level `Library` folder are skipped.
///
/// Walks with `FileWalk`, so size, modification date, flags and identity come with the walk; only files of
/// `minimumSize` or more cost anything more. Hidden items and packages are told apart as `FileManager`'s
/// `.skipsHiddenFiles` and `.skipsPackageDescendants` would (`FinderRules`).
struct LargeFileScanner: Sendable {
    var root: URL = FileFacts.userHome
    /// Compared with the allocated size, the space a file takes on disk.
    var minimumSize: Int64
    var excludedTopLevelFolders: Set<String> = ["Library"]
    /// Folders on the ignore list are not entered, and files on it are not listed.
    var exclusions: Exclusions = .saved

    /// `progress` receives (entries looked at, current folder) every few thousand entries.
    func scan(progress: (@Sendable (Int, String) -> Void)? = nil) -> [LargeFile] {
        FileFacts.withoutMaterializing { walk(progress: progress) }
    }

    private func walk(progress: (@Sendable (Int, String) -> Void)?) -> [LargeFile] {
        var files: [LargeFile] = []
        var visited = 0
        var packages = FinderRules.PackageCheck()
        // A file with several hard links is listed once, at the first path seen.
        let shared = SharedFiles()
        FileWalk.walk(root) { item in
            if Task.isCancelled { return false }
            visited += 1
            if visited.isMultiple(of: 2_000) { progress?(visited, item.url.deletingLastPathComponent().abbreviatedPath) }
            switch item.kind {
            case .symlink: break
            case .directory:
                // The walk itself doesn't enter folders on other volumes or iCloud placeholder folders.
                guard item.isEntered else { break }
                let name = item.name
                if FinderRules.isHidden(name: name, flags: item.info.st_flags)
                    || (item.level == 1 && excludedTopLevelFolders.contains(name))
                    || exclusions.excludes(item.path)
                    || packages.isPackage(name: name, path: item.cPath, mayHaveFinderInfo: item.mayHaveExtendedAttributes) {
                    item.skipDescendants()
                }
            case .file:
                let info = item.info
                let size = item.allocatedSize
                guard info.st_mode & S_IFMT == S_IFREG, size >= minimumSize, info.st_flags & UInt32(SF_DATALESS) == 0,
                      !FinderRules.isHidden(name: item.name, flags: info.st_flags), !exclusions.excludes(item.path),
                      info.st_nlink < 2 || shared.isFirstLink(device: info.st_dev, inode: info.st_ino) else { break }
                // Only the few files big enough to list cost more than the walk: their dates, and the fingerprint removal
                // compares with, taken with `lstat` itself so it matches that check field for field.
                let url = item.url
                guard let facts = Fingerprint(path: item.path), facts.isRegularFile else { break }
                let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentAccessDateKey])
                let dates = UsageDates.readFromFileSystem(url, added: values?.addedToDirectoryDate, accessed: values?.contentAccessDate)
                files.append(LargeFile(url: url, size: size, modified: item.modified, dates: dates, fingerprint: facts))
            }
            return true
        }
        return files
    }
}

/// What `FileManager.DirectoryEnumerator`'s `.skipsHiddenFiles` and `.skipsPackageDescendants` leave out, decided from
/// what a `FileWalk` already read. Asking `URLResourceValues` instead costs about 70 µs a folder, more than the walk.
enum FinderRules {
    /// `URLResourceKey.isHiddenKey`: the name starts with a dot, or the hidden flag is set (`chflags hidden`; Finder's
    /// invisible bit sets the same flag on APFS).
    static func isHidden(name: String, flags: UInt32) -> Bool {
        name.hasPrefix(".") || flags & UInt32(UF_HIDDEN) != 0
    }

    /// `URLResourceKey.isPackageKey` for folders: the extension's type, as Launch Services registers it, conforms to
    /// `com.apple.package` (apps, bundles, photo libraries, Pages documents, installer packages…), or Finder's bundle bit
    /// is set. Types are looked up once per extension; the bundle bit takes one `getattrlist` (about 3 µs), skipped when
    /// the walk saw the folder has no extended attributes (`FileWalk.Item.mayHaveExtendedAttributes`), as Finder info is
    /// one.
    struct PackageCheck {
        private var byExtension: [String: Bool] = [:]

        mutating func isPackage(name: String, path: UnsafePointer<CChar>, mayHaveFinderInfo: Bool = true) -> Bool {
            let ext = (name as NSString).pathExtension.lowercased()
            if !ext.isEmpty {
                let isPackage = byExtension[ext] ?? {
                    let found = UTType(filenameExtension: ext, conformingTo: .directory)?.conforms(to: .package) ?? false
                    byExtension[ext] = found
                    return found
                }()
                if isPackage { return true }
            }
            return mayHaveFinderInfo && FinderRules.hasBundleBit(path)
        }
    }

    /// Finder's `kHasBundle` flag, read from the item itself (never a link's target).
    static func hasBundleBit(_ path: UnsafePointer<CChar>) -> Bool {
        var request = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: attrgroup_t(ATTR_CMN_FNDRINFO),
                               volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0)
        return withUnsafeTemporaryAllocation(byteCount: 64, alignment: 8) { buffer in
            guard getattrlist(path, &request, buffer.baseAddress, buffer.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { return false }
            // u_int32_t length, then the 32 bytes of Finder info; the flags are big-endian at offset 8, for files and folders.
            let flags = UInt16(buffer[4 + 8]) << 8 | UInt16(buffer[4 + 9])
            return flags & 0x2000 != 0 // kHasBundle
        }
    }
}

/// What a file holds, by its extension's type (`UTType` conformance), for the Kind filter of Large & Old Files.
enum FileKind: String, CaseIterable, Identifiable, Sendable {
    case videos, pictures, audio, documents, diskImages, archives, other

    var id: Self { self }

    var title: String {
        switch self {
        case .videos: String(localized: "Videos")
        case .pictures: String(localized: "Pictures")
        case .audio: String(localized: "Audio")
        case .documents: String(localized: "Documents")
        case .diskImages: String(localized: "Disk Images")
        case .archives: String(localized: "Archives")
        case .other: String(localized: "Other")
        }
    }

    /// Common extensions macOS declares no type for, so they would otherwise count as Other.
    static let undeclared: [String: FileKind] = [
        "mkv": .videos, "webm": .videos, "flv": .videos, "rar": .archives, "zst": .archives, "lz4": .archives,
        "vmdk": .diskImages, "vdi": .diskImages, "vhd": .diskImages, "vhdx": .diskImages, "qcow2": .diskImages,
    ]

    /// In this order, since types conform to several: a disk image is also an archive, a Word file a document only.
    init(of url: URL) {
        let ext = url.pathExtension.lowercased()
        guard !ext.isEmpty else { self = .other; return }
        if let kind = Self.undeclared[ext] { self = kind; return }
        guard let type = UTType(filenameExtension: ext), !type.isDynamic else { self = .other; return }
        let order: [(FileKind, [UTType])] = [
            (.videos, [.movie]), (.audio, [.audio]), (.pictures, [.image]), (.diskImages, [.diskImage]),
            (.documents, [.compositeContent, .pdf, .text, .presentation, .spreadsheet]), (.archives, [.archive]),
        ]
        self = order.first { $0.1.contains { type.conforms(to: $0) } }?.0 ?? .other
    }
}
