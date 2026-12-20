import Darwin
import Foundation

/// One iPhone or iPad backup made by Finder (or iTunes): a folder named after the device in MobileSync/Backup.
struct DeviceBackup: Identifiable, Hashable, Sendable {
    /// What the backup's own property lists say about it, read with `PropertyListSerialization` and never written.
    struct Details: Equatable, Sendable {
        var deviceName: String?
        /// Marketing name such as "iPhone 15 Pro", when the backup records one.
        var productName: String?
        /// Model identifier such as "iPhone16,1".
        var productType: String?
        var osVersion: String?
        /// The later of Info.plist's "Last Backup Date" and Status.plist's "Date".
        var lastBackup: Date?
        /// From Manifest.plist; nil when it can't be read.
        var isEncrypted: Bool?
        /// Info.plist's "Unique Identifier" (or "Target Identifier"): the same for every backup of one device.
        var deviceIdentifier: String?
        /// Status.plist's "SnapshotState": "finished" once a backup is complete.
        var snapshotState: String?

        static func parse(info: Data?, status: Data? = nil, manifest: Data? = nil) -> Details {
            var details = Details()
            if let info = dictionary(info) {
                details.deviceIdentifier = text(info["Unique Identifier"]) ?? text(info["Target Identifier"])
                details.deviceName = text(info["Device Name"]) ?? text(info["Display Name"])
                details.productName = text(info["Product Name"])
                details.productType = text(info["Product Type"])
                details.osVersion = text(info["Product Version"])
                details.lastBackup = info["Last Backup Date"] as? Date
            }
            if let status = dictionary(status) {
                if let date = status["Date"] as? Date, date > (details.lastBackup ?? .distantPast) { details.lastBackup = date }
                details.snapshotState = text(status["SnapshotState"])
            }
            if let manifest = dictionary(manifest) { details.isEncrypted = manifest["IsEncrypted"] as? Bool ?? false }
            return details
        }

        static func dictionary(_ data: Data?) -> [String: Any]? {
            data.flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] }
        }

        private static func text(_ value: Any?) -> String? {
            guard let string = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !string.isEmpty else { return nil }
            return string
        }
    }

    /// Why Finder may not be able to restore a backup.
    enum Problem: Equatable, Sendable {
        case missing(String)
        case unreadable(String)
        /// Status.plist says the backup didn't finish.
        case unfinished

        var description: String {
            switch self {
            case .missing(let file): String(localized: "\(file) is missing")
            case .unreadable(let file): String(localized: "\(file) can’t be read")
            case .unfinished: String(localized: "Status.plist says the backup didn’t finish")
            }
        }
    }

    /// How a backup stands among the backups of its device, for its label.
    enum Standing: Equatable, Sendable {
        /// The newest of several.
        case latest
        /// The device has no other backup on this Mac.
        case only
    }

    let url: URL
    let details: Details
    /// Allocated size of the whole backup.
    let size: Int64
    var fingerprint: Fingerprint? = nil
    /// What is wrong with it, from `DeviceBackupScanner.problems`; empty for a backup that looks whole.
    var problems: [Problem] = []
    /// The latest change of the folder or its Info.plist, Status.plist and Manifest.db (`DeviceBackupScanner.lastChange`).
    var lastChange: Date? = nil

    var isDamaged: Bool { !problems.isEmpty }

    /// The same for every backup of one device: Info.plist's identifier, else the folder name without the date Finder
    /// adds to an archived copy ("<identifier>-20240101-120000").
    var deviceKey: String {
        if let id = details.deviceIdentifier { return id.lowercased() }
        return identifier.replacing(/-\d{8}-\d{6}$/, with: "").lowercased()
    }

    /// The label of each backup that looks whole: the newest of a device's backups is `.latest`, or `.only` when the
    /// device has no other backup here at all, damaged ones included. Undated backups count as oldest.
    static func standings(_ backups: [DeviceBackup]) -> [URL: Standing] {
        var standings: [URL: Standing] = [:]
        for (_, group) in Dictionary(grouping: backups, by: \.deviceKey) {
            guard let newest = group.filter({ !$0.isDamaged })
                .max(by: { ($0.details.lastBackup ?? .distantPast) < ($1.details.lastBackup ?? .distantPast) }) else { continue }
            standings[newest.url] = group.count == 1 ? .only : .latest
        }
        return standings
    }

    /// A backup changed this recently may still be being written by Finder, so it can't be selected.
    static let busyInterval: TimeInterval = 60 * 60

    func isBusy(now: Date = .now) -> Bool {
        guard let lastChange else { return false }
        return lastChange > now.addingTimeInterval(-Self.busyInterval)
    }

    var id: URL { url }
    /// The device identifier the folder is named after.
    var identifier: String { url.lastPathComponent }
    var name: String { details.deviceName ?? String(localized: "Unknown device") }
    var model: String? { details.productName ?? details.productType }

    var isTablet: Bool { details.productType?.hasPrefix("iPad") == true }

    /// "iOS 18.1", or "iPadOS 18.1" for an iPad on 13 or later.
    var system: String? {
        guard let version = details.osVersion else { return nil }
        let major = Int(version.prefix { $0 != "." }) ?? 0
        return "\(isTablet && major >= 13 ? "iPadOS" : "iOS") \(version)"
    }

    var symbol: String {
        if isTablet { return "ipad" }
        if details.productType?.hasPrefix("iPod") == true { return "ipodtouch" }
        return "iphone"
    }

    static func == (lhs: DeviceBackup, rhs: DeviceBackup) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Lists device backups read-only. Reading MobileSync needs Full Disk Access; without it the folder can't be listed.
enum DeviceBackupScanner {
    enum Result: Sendable {
        case found([DeviceBackup])
        /// The folder exists but macOS doesn't let DonDep read it.
        case noAccess
    }

    static var defaultRoot: URL {
        URL(filePath: FileFacts.userHome.path(percentEncoded: false).trimmingSuffix("/") + RemovalPolicy.deviceBackupFolder,
            directoryHint: .isDirectory)
    }

    /// Property lists larger than this are not read (Info.plist can embed some iTunes data, but never this much).
    static let plistLimit: Int64 = 64 * 1_024 * 1_024

    static func scan(root: URL = defaultRoot, exclusions: Exclusions = .saved,
                     progress: (@Sendable (String) -> Void)? = nil) -> Result {
        FileFacts.withoutMaterializing {
            let rootPath = root.path(percentEncoded: false).trimmingSuffix("/")
            var info = stat()
            guard lstat(rootPath, &info) == 0 else { return errno == ENOENT ? .found([]) : .noAccess }
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return .noAccess }

            let shared = SharedFiles()
            var backups: [DeviceBackup] = []
            for url in children {
                if Task.isCancelled { break }
                guard !exclusions.excludes(url), let facts = Fingerprint(url: url), facts.isDirectory, !facts.isDataless else { continue }
                progress?(url.lastPathComponent)
                let info = file(url, "Info.plist"), status = file(url, "Status.plist")
                let details = DeviceBackup.Details.parse(info: info.data, status: status.data, manifest: file(url, "Manifest.plist").data)
                backups.append(DeviceBackup(url: url, details: details, size: FileSize.measure(url, sharing: shared).allocated,
                                            fingerprint: facts, problems: problems(url, info: info, status: status, details: details),
                                            lastChange: lastChange(of: url)))
            }
            return .found(backups.sorted { ($0.details.lastBackup ?? .distantPast) > ($1.details.lastBackup ?? .distantPast) })
        }
    }

    /// A file directly in the backup (never through a link): its data, or what keeps it from being read. A property
    /// list over `plistLimit` is not read, and not held against the backup either.
    struct File {
        var data: Data?
        var problem: DeviceBackup.Problem?
    }

    static func file(_ folder: URL, _ name: String) -> File {
        let path = folder.appending(path: name).path(percentEncoded: false)
        var info = stat()
        guard lstat(path, &info) == 0 else { return File(problem: errno == ENOENT ? .missing(name) : .unreadable(name)) }
        guard let facts = Fingerprint(path: path), facts.isRegularFile, !facts.isDataless else { return File(problem: .unreadable(name)) }
        guard facts.size <= plistLimit else { return File() }
        guard let data = try? Data(contentsOf: URL(filePath: path), options: .mappedIfSafe) else { return File(problem: .unreadable(name)) }
        return File(data: data)
    }

    /// What Finder needs to restore a backup and finds missing or unreadable: Info.plist and Status.plist as property
    /// lists, Manifest.db (Manifest.mbdb before iOS 10) as a non-empty file that opens (encrypted, so only opened, never
    /// read), and a Status.plist "SnapshotState" other than "finished".
    static func problems(_ folder: URL, info: File, status: File, details: DeviceBackup.Details) -> [DeviceBackup.Problem] {
        var problems: [DeviceBackup.Problem] = []
        for (name, file) in [("Info.plist", info), ("Status.plist", status)] {
            if let problem = file.problem {
                problems.append(problem)
            } else if let data = file.data, DeviceBackup.Details.dictionary(data) == nil {
                problems.append(.unreadable(name))
            }
        }
        if let problem = databaseProblem(folder) { problems.append(problem) }
        if let state = details.snapshotState, state.lowercased() != "finished" { problems.append(.unfinished) }
        return problems
    }

    private static func databaseProblem(_ folder: URL) -> DeviceBackup.Problem? {
        for name in ["Manifest.db", "Manifest.mbdb"] {
            let path = folder.appending(path: name).path(percentEncoded: false)
            guard let facts = Fingerprint(path: path) else { continue }
            guard facts.isRegularFile, !facts.isDataless, facts.size > 0 else { return .unreadable(name) }
            let descriptor = open(path, O_RDONLY | O_NOFOLLOW)
            guard descriptor >= 0 else { return .unreadable(name) }
            close(descriptor)
            return nil
        }
        return .missing("Manifest.db")
    }

    /// The latest modification of the backup folder or the files Finder rewrites on every backup; nil when none can be read.
    static func lastChange(of folder: URL) -> Date? {
        ([folder] + ["Info.plist", "Status.plist", "Manifest.db"].map { folder.appending(path: $0) })
            .compactMap { Fingerprint(url: $0)?.modificationDate }.max()
    }
}
