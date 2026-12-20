import Foundation

enum FileSize {
    struct Measurement: Sendable {
        var allocated: Int64 = 0
        /// Newest modification time of any file inside, used by the "untouched for 7 days" rule.
        var newestModification: Date?
        var containsGitRepository = false
        /// Placeholders inside (or the item itself, when it is one), whose data is only in the cloud.
        var cloudOnly = CloudOnly()
    }

    /// Measures a file or directory tree with a physical walk: symbolic links are never followed, and the walk
    /// does not cross into other volumes or iCloud placeholders (which are also never downloaded). Data reached through
    /// several hard links (or clones, if `shared` includes them) is counted once per `shared`, at the first path seen.
    /// With `privateOnly`, only files whose data nothing else can share count: one link, and not marked as possibly
    /// sharing blocks with an APFS clone (what removing a store that package managers link or clone from really frees).
    /// A Git repository is found by any entry named `.git`: a folder, or the file a linked worktree or submodule has.
    static func measure(_ url: URL, sharing shared: SharedFiles = SharedFiles(), privateOnly: Bool = false) -> Measurement {
        FileFacts.withoutMaterializing {
            var result = Measurement()
            guard let root = Fingerprint(url: url), !root.isSymlink else { return result }
            guard !root.isDataless else {
                var info = stat()
                if lstat(url.path(percentEncoded: false), &info) == 0 { result.cloudOnly = .placeholder(info) }
                return result
            }
            result.containsGitRepository = isGitFolder(url.lastPathComponent)
            guard root.isDirectory else {
                let path = url.path(percentEncoded: false)
                var info = stat()
                guard lstat(path, &info) == 0 else { return result }
                result.allocated = shared.countedSize(info.allocatedSize, info: info, path: path)
                result.newestModification = info.modified
                return result
            }

            FileWalk.walk(url) { item in
                if isGitFolder(item.name) { result.containsGitRepository = true }
                switch item.kind {
                case .symlink: break
                case .directory:
                    if !item.isEntered, CloudOnly.isPlaceholder(item.info) { result.cloudOnly += .placeholder(item.info) }
                case .file:
                    if CloudOnly.isPlaceholder(item.info) {
                        result.cloudOnly += .placeholder(item.info)
                        break
                    }
                    if !privateOnly || (item.info.st_nlink == 1 && item.cloneID == nil) {
                        result.allocated += shared.countedSize(of: item)
                    }
                    let modified = item.modified
                    if modified > (result.newestModification ?? .distantPast) { result.newestModification = modified }
                }
                return true
            }
            return result
        }
    }

    static func allocatedSize(of url: URL, sharing shared: SharedFiles = SharedFiles()) -> Int64 {
        measure(url, sharing: shared).allocated
    }

    /// Direct children of a directory, including hidden ones. Empty when it is missing or unreadable.
    static func children(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private static func isGitFolder(_ name: String) -> Bool {
        name.caseInsensitiveCompare(".git") == .orderedSame
    }
}

/// Sizes as people read them: three significant digits ("9,20 GB", "28,9 GB", "512 MB"), decimal units like Finder,
/// and a no-break space between number and unit so the two never wrap apart.
enum ByteFormat {
    static func string(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        var value = Double(bytes)
        guard abs(value) >= 1000 else {
            return formatter.string(fromByteCount: bytes).replacingOccurrences(of: " ", with: "\u{00A0}")
        }
        let units: [ByteCountFormatter.Units] = [.useKB, .useMB, .useGB, .useTB, .usePB]
        var unit = 0
        value /= 1000
        // 999.5 MB rounds to "1.00 GB", not "1000 MB".
        while abs(value) >= 999.5, unit < units.count - 1 {
            value /= 1000
            unit += 1
        }
        formatter.allowedUnits = units[unit]
        formatter.includesCount = false
        let name = formatter.string(fromByteCount: bytes)
        let number = value.formatted(.number.precision(.significantDigits(3)).grouping(.never))
        return number + "\u{00A0}" + name
    }

    /// A round threshold as a person would say it ("1 MB", "50 GB"), for filters and alert settings.
    static func threshold(_ bytes: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: bytes).replacingOccurrences(of: " ", with: "\u{00A0}")
    }
}

/// Dates as every list shows them: relative for the last week ("3 days ago"), else the short date ("7 Sep 2025").
enum ListDate {
    static func string(_ date: Date, now: Date = .now) -> String {
        if abs(now.timeIntervalSince(date)) < 7 * 86_400 {
            return date.formatted(.relative(presentation: .named))
        }
        return absolute(date)
    }

    /// The short date ("7 Sep 2025"), e.g. for a day heading after Today and Yesterday.
    static func absolute(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    /// A date with its time, for a confirmation that must name one backup exactly ("19 Oct 2026, 01:01").
    static func exact(_ date: Date) -> String {
        "\(absolute(date)), \(time(date))"
    }

    /// The time of day with two-digit hours ("00:27").
    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .abbreviated)).minute(.twoDigits))
    }
}

extension URL {
    /// Path with the home folder shortened to `~`, for display.
    var abbreviatedPath: String {
        (path(percentEncoded: false) as NSString).abbreviatingWithTildeInPath
    }
}
