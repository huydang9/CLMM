import CoreServices
import Darwin
import Foundation

/// When a Downloads item arrived and was last opened, read without changing anything (no file is opened or touched).
struct UsageDates: Equatable, Sendable {
    /// When it was put in its folder: Spotlight's `kMDItemDateAdded`, else the file system's date added.
    var added: Date?
    /// When it was last opened: Spotlight's `kMDItemLastUsedDate`, else the attribute Launch Services keeps it in.
    var lastOpened: Date?
    /// Last read, used only when neither date above is known.
    var accessed: Date?

    /// The later of added and last opened, or the access date when neither is known. Never the modification date: a
    /// download keeps the one it had on the server or in its archive, so a file fetched yesterday can look years old.
    var lastUse: Date? {
        [added, lastOpened].compactMap { $0 }.max() ?? accessed
    }

    /// True only when the last use is known and at least `days` old.
    func isUnused(forDays days: Int, now: Date = .now) -> Bool {
        guard let lastUse else { return false }
        return lastUse <= now.addingTimeInterval(-Double(days) * 86_400)
    }

    static func read(_ url: URL) -> UsageDates {
        var dates = UsageDates()
        if let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            dates.lastOpened = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
            dates.added = MDItemCopyAttribute(item, kMDItemDateAdded) as? Date
        }
        if dates.lastOpened == nil { dates.lastOpened = lastUsedAttribute(url.path(percentEncoded: false)) }
        let values = try? url.resourceValues(forKeys: [.addedToDirectoryDateKey, .contentAccessDateKey])
        if dates.added == nil { dates.added = values?.addedToDirectoryDate }
        dates.accessed = values?.contentAccessDate
        return dates
    }

    /// Without asking Spotlight, which takes a couple of milliseconds a file, too slow for every large file in home:
    /// the last opened date from the attribute Spotlight serves it from, and the dates the walk already read.
    static func readFromFileSystem(_ url: URL, added: Date?, accessed: Date?) -> UsageDates {
        UsageDates(added: added, lastOpened: lastUsedAttribute(url.path(percentEncoded: false)), accessed: accessed)
    }

    static let lastUsedAttributeName = "com.apple.lastuseddate#PS"

    /// The `timespec` Launch Services stores when a file is opened, read from the item itself (never a link's target).
    /// Spotlight serves it as `kMDItemLastUsedDate`, but not on volumes it doesn't index.
    static func lastUsedAttribute(_ path: String) -> Date? {
        var spec = timespec()
        let size = MemoryLayout<timespec>.size
        let read = withUnsafeMutableBytes(of: &spec) { getxattr(path, lastUsedAttributeName, $0.baseAddress, size, 0, XATTR_NOFOLLOW) }
        guard read == size, spec.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(spec.tv_sec) + Double(spec.tv_nsec) / 1_000_000_000)
    }
}

struct OldDownload: Identifiable, Hashable, Sendable {
    let url: URL
    /// Allocated size; a folder is measured as one item.
    let size: Int64
    let isFolder: Bool
    let dates: UsageDates
    /// `dates.lastUse`, which every listed item has.
    let lastUse: Date
    var fingerprint: Fingerprint? = nil

    var id: URL { url }
    var name: String { url.lastPathComponent }

    static func == (lhs: OldDownload, rhs: OldDownload) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Lists the top-level items of ~/Downloads with their last use, files and folders alike. Hidden items, symbolic links,
/// iCloud placeholders, other disks, ignored items, hard-linked files and downloads still in progress are left out, as are
/// items whose last use can't be told. The age filter is applied by the caller, so changing it never rescans.
struct OldDownloadsScanner: Sendable {
    var root: URL = FileFacts.userHome.appending(path: "Downloads", directoryHint: .isDirectory)
    var exclusions: Exclusions = .saved
    var readDates: @Sendable (URL) -> UsageDates = UsageDates.read

    /// Safari, Chrome (and Edge, Brave…), Firefox, Opera and older browsers.
    static let partialExtensions: Set<String> = ["download", "crdownload", "part", "partial", "opdownload"]

    static func isPartialDownload(_ url: URL) -> Bool {
        partialExtensions.contains(url.pathExtension.lowercased())
    }

    /// `progress` receives (items looked at, name of the current one). Nil when the folder can't be read.
    func scan(progress: (@Sendable (Int, String) -> Void)? = nil) -> [OldDownload]? {
        FileFacts.withoutMaterializing { list(progress: progress) }
    }

    private func list(progress: (@Sendable (Int, String) -> Void)?) -> [OldDownload]? {
        let rootPath = root.path(percentEncoded: false).trimmingSuffix("/")
        // Reached without a symbolic link, as removal requires.
        guard FileFacts.realPath(rootPath) == rootPath, let rootFacts = Fingerprint(path: rootPath), rootFacts.isDirectory,
              let children = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil,
                                                                            options: [.skipsHiddenFiles]) else { return nil }
        let shared = SharedFiles()
        var found: [OldDownload] = []
        for (index, url) in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }).enumerated() {
            if Task.isCancelled { break }
            progress?(index + 1, url.lastPathComponent)
            guard !exclusions.excludes(url), !Self.isPartialDownload(url), let facts = Fingerprint(url: url),
                  facts.isRegularFile || facts.isDirectory, !facts.isDataless, facts.device == rootFacts.device,
                  !(facts.isRegularFile && facts.linkCount > 1) else { continue }
            let dates = readDates(url)
            guard let lastUse = dates.lastUse else { continue }
            let size = FileSize.measure(url, sharing: shared).allocated
            found.append(OldDownload(url: url, size: size, isFolder: facts.isDirectory, dates: dates, lastUse: lastUse,
                                     fingerprint: facts))
        }
        return found
    }
}
