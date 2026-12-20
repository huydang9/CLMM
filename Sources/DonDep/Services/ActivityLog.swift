import Darwin
import Foundation

/// Persistent history of everything DonDep removed, so items moved to the Trash can be put back later. Kept as one JSON
/// file in Application Support, written atomically and capped; a file that can't be read is set aside and history starts over.
final class ActivityLog: @unchecked Sendable {
    /// What `lstat` reported for an item, stored with its entry. Moving to the Trash keeps the object, so the Trash copy
    /// must still match this before it is put back.
    struct Identity: Codable, Equatable, Sendable {
        let device: Int32
        let inode: UInt64
        let isDirectory: Bool
        let isRegularFile: Bool
        let size: Int64
        let modifiedNanos: Int64

        /// Same object, and for files the same size and modification time, as `Fingerprint.isUnchanged` compares.
        func matches(_ current: Fingerprint) -> Bool {
            guard device == current.device, inode == current.inode, isDirectory == current.isDirectory,
                  isRegularFile == current.isRegularFile, !current.isSymlink else { return false }
            return !isRegularFile || (size == current.size && modifiedNanos == current.modifiedNanos)
        }
    }

    struct Entry: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        /// Items removed by one Clean, Uninstall or Remove share a session.
        let session: UUID
        /// `Module` raw value of the screen that removed it.
        let module: String
        /// `RemovalPolicy.Scope` it was checked against.
        let scope: String
        let originalPath: String
        /// Where it landed in the Trash; nil when it was deleted permanently (or macOS didn't say).
        let trashPath: String?
        let deletedPermanently: Bool
        let size: Int64
        let date: Date
        /// The Trash copy as found right after the move; nil if it could not be checked.
        let identity: Identity?
        var restoredAt: Date? = nil
        /// Only its download was removed (`CloudEviction`): the file stays in the cloud, so there is nothing to put back.
        /// Optional so older history reads as before.
        var evicted: Bool? = nil

        var name: String { (originalPath as NSString).lastPathComponent }
        var isRestored: Bool { restoredAt != nil }
        var isEvicted: Bool { evicted == true }
        /// Worth offering Put Back for; the move itself checks everything again.
        var canPutBack: Bool { trashPath != nil && identity != nil && restoredAt == nil }
    }

    /// Posted (with the log as object) after the history changes.
    static let didChange = Notification.Name("DonDep.ActivityLog.didChange")

    static let defaultDirectory = FileFacts.userHome.appending(path: "Library/Application Support/DonDep", directoryHint: .isDirectory)
    static let shared = ActivityLog()

    let fileURL: URL
    let limit: Int
    private let lock = NSLock()
    private var cache: [Entry]?

    init(directory: URL = ActivityLog.defaultDirectory, limit: Int = 500) {
        fileURL = directory.appending(path: "Activity.json")
        self.limit = limit
    }

    private struct File: Codable {
        var version = 1
        var entries: [Entry]
    }

    /// Newest first.
    func entries() -> [Entry] {
        lock.withLock { loaded().reversed() }
    }

    func append(_ new: [Entry]) {
        guard !new.isEmpty else { return }
        update { entries in
            entries += new
            if entries.count > limit { entries.removeFirst(entries.count - limit) }
        }
    }

    func markRestored(_ ids: Set<UUID>, at date: Date = .now) {
        guard !ids.isEmpty else { return }
        update { entries in
            for index in entries.indices where ids.contains(entries[index].id) { entries[index].restoredAt = date }
        }
    }

    private func update(_ change: (inout [Entry]) -> Void) {
        lock.withLock {
            var entries = loaded()
            change(&entries)
            cache = entries
            save(entries)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// Oldest first, as stored. Call with the lock held.
    private func loaded() -> [Entry] {
        if let cache { return cache }
        var entries: [Entry] = []
        if let data = try? Data(contentsOf: fileURL) {
            if let file = try? JSONDecoder().decode(File.self, from: data) {
                entries = file.entries
            } else {
                // Unreadable: keep a copy for inspection and start a fresh history rather than failing every clean.
                let aside = fileURL.deletingPathExtension().appendingPathExtension("corrupt.json")
                try? FileManager.default.removeItem(at: aside)
                try? FileManager.default.moveItem(at: fileURL, to: aside)
            }
        }
        cache = entries
        return entries
    }

    private func save(_ entries: [Entry]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(File(entries: entries)) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

extension ActivityLog.Identity {
    init(_ fingerprint: Fingerprint) {
        self.init(device: fingerprint.device, inode: fingerprint.inode, isDirectory: fingerprint.isDirectory,
                  isRegularFile: fingerprint.isRegularFile, size: fingerprint.size, modifiedNanos: fingerprint.modifiedNanos)
    }
}

/// Groups the removals of one Clean, Uninstall or Remove in the log.
struct ActivitySession: Sendable {
    let id = UUID()
    let module: String
    let log: ActivityLog

    init(module: Module, log: ActivityLog = .shared) {
        self.module = module.rawValue
        self.log = log
    }
}

/// Moves an item from the Trash back to where it was, only when that is clearly safe.
enum PutBack {
    enum Refusal: Error, Equatable, CustomStringConvertible {
        case evicted, deletedPermanently, alreadyRestored, notChecked, trashCopyMissing, trashCopyChanged, notCanonical
        case originalOccupied, parentMissing, parentNotWritable, otherVolume, notPermitted, failed(String)

        var description: String {
            switch self {
            case .evicted: PutBack.evictedNote
            case .deletedPermanently: String(localized: "It was deleted permanently.")
            case .alreadyRestored: String(localized: "It was already put back.")
            case .notChecked: String(localized: "Its Trash copy couldn’t be checked when it was removed. Use Put Back in Finder.")
            case .trashCopyMissing: String(localized: "It is no longer in the Trash.")
            case .trashCopyChanged: String(localized: "Its copy in the Trash changed.")
            case .notCanonical: String(localized: "Its path goes through a symbolic link.")
            case .originalOccupied: String(localized: "Something else is now at its original location.")
            case .parentMissing: String(localized: "Its original folder no longer exists.")
            case .parentNotWritable: String(localized: "Its original folder cannot be changed.")
            case .otherVolume: String(localized: "Its original folder is on another disk.")
            case .notPermitted: String(localized: "macOS didn’t allow it. Use Put Back in Finder.")
            case .failed(let message): message
            }
        }
    }

    struct Result: Sendable {
        var restored: [UUID] = []
        var failures: [(id: UUID, refusal: Refusal)] = []
    }

    /// Everything that must hold right before the move: the Trash copy is the item that was moved there, nothing has
    /// taken its original place, and the original folder still exists, is writable and is reached without symbolic links.
    /// Why an evicted file has no Put Back.
    static var evictedNote: String {
        String(localized: "Only its download was removed. It stays in the cloud and downloads again when you open it, so there is nothing to put back.")
    }

    static func check(_ entry: ActivityLog.Entry) -> Refusal? {
        guard !entry.isEvicted else { return .evicted }
        guard !entry.deletedPermanently else { return .deletedPermanently }
        guard entry.restoredAt == nil else { return .alreadyRestored }
        guard let trashPath = entry.trashPath, let identity = entry.identity else { return .notChecked }

        guard let resolvedTrash = FileFacts.realPath(trashPath), let current = Fingerprint(path: trashPath) else { return .trashCopyMissing }
        guard resolvedTrash == trashPath else { return .notCanonical }
        guard identity.matches(current) else { return .trashCopyChanged }

        var existing = stat()
        if lstat(entry.originalPath, &existing) == 0 { return .originalOccupied }
        guard errno == ENOENT else { return errno == EACCES || errno == EPERM ? .parentNotWritable : .originalOccupied }

        let parent = (entry.originalPath as NSString).deletingLastPathComponent
        guard let resolvedParent = FileFacts.realPath(parent) else { return .parentMissing }
        guard resolvedParent == parent else { return .notCanonical }
        guard let folder = Fingerprint(path: parent), folder.isDirectory else { return .parentMissing }
        guard access(parent, W_OK | X_OK) == 0 else { return .parentNotWritable }
        return nil
    }

    /// Puts back each entry (newest removal first), confirms it arrived, and marks the ones that did in `log`.
    static func restore(_ entries: [ActivityLog.Entry], log: ActivityLog) -> Result {
        var result = Result()
        for entry in entries.sorted(by: { $0.date > $1.date }) {
            if let refusal = restore(entry) {
                result.failures.append((entry.id, refusal))
            } else {
                result.restored.append(entry.id)
            }
        }
        log.markRestored(Set(result.restored))
        return result
    }

    static func restore(_ entry: ActivityLog.Entry) -> Refusal? {
        if let refusal = check(entry) { return refusal }
        guard let trashPath = entry.trashPath, let identity = entry.identity else { return .notChecked }
        // RENAME_EXCL: fails instead of replacing anything that appeared at the original path since the check.
        guard renamex_np(trashPath, entry.originalPath, UInt32(RENAME_EXCL)) == 0 else {
            switch errno {
            case EEXIST: return .originalOccupied
            case EXDEV: return .otherVolume
            case ENOENT: return .trashCopyMissing
            case EACCES, EPERM: return .notPermitted
            default: return .failed(String(cString: strerror(errno)))
            }
        }
        // The item must now be at its original path and gone from the Trash.
        var left = stat()
        guard let arrived = Fingerprint(path: entry.originalPath), identity.matches(arrived), lstat(trashPath, &left) != 0 else {
            return .failed(String(localized: "It couldn’t be confirmed at its original location."))
        }
        return nil
    }

    static func summary(of result: Result) -> String {
        var message = String(localized: "Put back \(result.restored.count) items.")
        if let first = result.failures.first {
            message += " " + String(localized: "\(result.failures.count) not put back: \(first.refusal.description)")
        }
        return message
    }
}
