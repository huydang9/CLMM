import Darwin
import Foundation

/// Finds preference files in ~/Library/Preferences that `PropertyListSerialization` cannot read, so their app can't read
/// them either. Only `<bundle ID>.plist` files directly in the folder, of other apps (`JunkRules.isThirdPartyID`): never
/// Apple's, CLMM's, ByHost's (per-Mac files, mostly macOS's) or a running app's or its helper's. A file must have gone
/// `minimumIdleHours` without a change and be read the same twice, so one being written is never judged; an empty file
/// is left alone, since macOS reads it as no settings and removing it frees nothing. Nothing starts selected, and each
/// file only goes to the Trash.
struct BrokenPreferenceScanner: Sendable {
    /// Relative to the home folder.
    static let folder = "Library/Preferences"
    static let minimumIdleHours = 24
    /// Bigger files are not judged: no app keeps settings that large.
    static let largestPlist: Int64 = 16_000_000

    let home: URL
    var runningBundleIDs: Set<String> = []
    var exclusions: Exclusions = .saved

    static var note: String { String(localized: "Can't be read: its app uses default settings") }

    func scan(now: Date = .now) -> [JunkItem] {
        let running = Set(runningBundleIDs.map { $0.lowercased() })
        let idleSince = now.addingTimeInterval(-Double(Self.minimumIdleHours) * 3_600)
        return FileSize.children(of: home.appending(path: Self.folder, directoryHint: .isDirectory)).compactMap { url -> JunkItem? in
            let path = CleanupPlan.canonicalPath(url)
            guard let bundleID = Self.bundleID(ofFile: url.lastPathComponent), !exclusions.excludes(url),
                  JunkRules.inUseReason(name: bundleID, appIDs: JunkRules.ownerIDs(of: bundleID), runningBundleIDs: running) == nil,
                  let print = Fingerprint(path: path), print.isRegularFile, !print.isDataless, print.uid == getuid(),
                  print.linkCount == 1, print.size > 0, print.size <= Self.largestPlist,
                  Self.lastChange(path) < idleSince, Self.isBroken(path, print) else { return nil }
            var info = stat()
            let size = lstat(path, &info) == 0 ? info.allocatedSize : print.size
            return JunkItem(url: url, size: max(size, print.size), selectedByDefault: false, note: Self.note, fingerprint: print,
                            appIDs: JunkRules.ownerIDs(of: bundleID))
        }
        .sorted { $0.name < $1.name }
    }

    /// The bundle ID of `<bundle ID>.plist` when it is another app's, else nil.
    static func bundleID(ofFile name: String) -> String? {
        guard name.hasSuffix(".plist") else { return nil }
        let id = String(name.dropLast(".plist".count))
        return JunkRules.isThirdPartyID(id) ? id : nil
    }

    /// One of the files the scan lists: directly in ~/Library/Preferences and named after another app. The only shape
    /// removal lets cleaning reach there.
    static func isItem(_ path: String, home: String) -> Bool {
        (path as NSString).deletingLastPathComponent == home + "/" + folder && bundleID(ofFile: (path as NSString).lastPathComponent) != nil
    }

    /// The later of its content and status changes (a rename into place changes the status), or now if unknown.
    static func lastChange(_ path: String) -> Date {
        var info = stat()
        guard lstat(path, &info) == 0 else { return .distantFuture }
        let seconds = max(info.st_mtimespec.tv_sec, info.st_ctimespec.tv_sec)
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    /// Read twice, without following a symbolic link, each time as the fingerprint describes and unchanged after the
    /// read, and neither read parses. Anything that can't be read that way, or that changes, is not judged broken.
    static func isBroken(_ path: String, _ reviewed: Fingerprint) -> Bool {
        for _ in 0 ..< 2 {
            guard let data = read(path, as: reviewed), Fingerprint(path: path).map(reviewed.isUnchanged) == true,
                  !parses(data) else { return false }
        }
        return true
    }

    static func parses(_ data: Data) -> Bool {
        (try? PropertyListSerialization.propertyList(from: data, format: nil)) != nil
    }

    /// The whole file, opened with `O_NOFOLLOW`, if `fstat` still matches `reviewed` and every byte was read.
    private static func read(_ path: String, as reviewed: Fingerprint) -> Data? {
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_ino == reviewed.inode, info.st_dev == reviewed.device,
              Int64(info.st_size) == reviewed.size else { return nil }
        var data = Data(count: Int(reviewed.size))
        let count = data.withUnsafeMutableBytes { buffer in
            var total = 0
            while total < buffer.count {
                let got = Darwin.read(descriptor, buffer.baseAddress! + total, buffer.count - total)
                guard got > 0 else { break }
                total += got
            }
            return total
        }
        return count == Int(reviewed.size) ? data : nil
    }
}
