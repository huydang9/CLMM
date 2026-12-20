import Darwin
import Foundation

/// A folder whose files iCloud Drive or a File Provider app (Dropbox, OneDrive, Google Drive, Box…) keeps in sync with
/// the cloud. Shared by the Cloud view of Large & Old Files and by Space Map's cloud marks.
struct CloudRoot: Equatable, Sendable {
    let path: String
    /// "iCloud Drive", or the File Provider's name ("Google Drive", "OneDrive"…).
    let provider: String

    static let mobileDocuments = "Library/Mobile Documents"
    static let cloudStorage = "Library/CloudStorage"
    static let iCloudDrive = "iCloud Drive"
    /// iCloud Drive's own folder inside Mobile Documents; the others there belong to apps ("iCloud~com~apple~Pages").
    static let iCloudDriveContainer = "com~apple~CloudDocs"

    /// iCloud Drive's folder; each File Provider domain in ~/Library/CloudStorage; and Desktop and Documents when iCloud
    /// syncs them, since iCloud Drive holds only symbolic links to them. Real folders only, reached without links.
    static func all(home: String = CleanupPlan.canonicalPath(FileFacts.userHome),
                    isUbiquitous: (String) -> Bool? = FileFacts.isUbiquitous) -> [CloudRoot] {
        var roots: [CloudRoot] = []
        let mobile = home + "/" + mobileDocuments
        if JunkScanner.isRealFolder(mobile) { roots.append(CloudRoot(path: mobile, provider: iCloudDrive)) }
        let storage = home + "/" + cloudStorage
        if JunkScanner.isRealFolder(storage) {
            roots += FileSize.children(of: URL(filePath: storage, directoryHint: .isDirectory)).map(CleanupPlan.canonicalPath)
                .filter { JunkScanner.isRealFolder($0) && !($0 as NSString).lastPathComponent.hasPrefix(".") }
                .sorted()
                .map { CloudRoot(path: $0, provider: providerName(folder: ($0 as NSString).lastPathComponent)) }
        }
        for folder in ["Desktop", "Documents"] {
            let path = home + "/" + folder
            if JunkScanner.isRealFolder(path), isUbiquitous(path) == true { roots.append(CloudRoot(path: path, provider: iCloudDrive)) }
        }
        return roots
    }

    /// The root holding `path`, if any.
    static func root(of path: String, among roots: [CloudRoot]) -> CloudRoot? {
        let folded = path.lowercased()
        return roots.first { folded.isDescendant(orSameAs: $0.path.lowercased()) }
    }

    /// File Provider folders are named "<Provider>-<account>" ("GoogleDrive-me@example.com", "OneDrive-Personal") or just
    /// "<Provider>" ("Dropbox"); a few providers write their name without spaces.
    static func providerName(folder: String) -> String {
        let prefix = String(folder.prefix { $0 != "-" })
        let known = ["googledrive": "Google Drive", "onedrive": "OneDrive", "dropbox": "Dropbox", "box": "Box", "pcloud": "pCloud",
                     "pclouddrive": "pCloud Drive", "synologydrive": "Synology Drive", "nextcloud": "Nextcloud"]
        return known[prefix.lowercased()] ?? (prefix.isEmpty ? folder : prefix)
    }

    /// Where a file sits, for a list: "iCloud Drive › Projects", "Pages › Drafts" for an app's iCloud folder, "Dropbox".
    func location(of url: URL) -> String {
        var parts = CleanupPlan.canonicalPath(url.deletingLastPathComponent()).dropFirst(path.count)
            .split(separator: "/").map(String.init)
        var head = provider
        if (path as NSString).lastPathComponent == "Mobile Documents", let container = parts.first {
            parts.removeFirst()
            // An app's container keeps its files in Documents: "iCloud~com~apple~Pages/Documents/…".
            if container != Self.iCloudDriveContainer {
                head = container.split(separator: "~").last.map(String.init) ?? container
                if parts.first == "Documents" { parts.removeFirst() }
            }
        } else if provider == Self.iCloudDrive {
            head = (path as NSString).lastPathComponent
        }
        return ([head] + parts).joined(separator: " › ")
    }
}

/// What iCloud or a File Provider says about one item, read without downloading or opening it.
struct CloudStatus: Equatable, Sendable {
    var isUbiquitous = false
    /// Its latest version is on this Mac (`ubiquitousItemDownloadingStatus == .current`).
    var isDownloaded = false
    var isDownloading = false
    var isUploaded = false
    var isUploading = false
    var hasConflicts = false
    /// Set to "Keep Downloaded": evicting it would only bring it straight back.
    var isPinned = false

    static let pinnedAttribute = "com.apple.fileprovider.pinned"

    static func read(_ url: URL) -> CloudStatus? {
        let keys: Set<URLResourceKey> = [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey, .ubiquitousItemIsDownloadingKey,
                                         .ubiquitousItemIsUploadedKey, .ubiquitousItemIsUploadingKey,
                                         .ubiquitousItemHasUnresolvedConflictsKey]
        // Fresh values every time: a cached URL would answer from the scan.
        let url = URL(filePath: url.path(percentEncoded: false))
        guard let values = try? url.resourceValues(forKeys: keys),
              let names = FileFacts.attributeNames(url.path(percentEncoded: false)) else { return nil }
        return CloudStatus(isUbiquitous: values.isUbiquitousItem ?? false,
                           isDownloaded: values.ubiquitousItemDownloadingStatus == .current,
                           isDownloading: values.ubiquitousItemIsDownloading ?? false,
                           isUploaded: values.ubiquitousItemIsUploaded ?? false,
                           isUploading: values.ubiquitousItemIsUploading ?? false,
                           hasConflicts: values.ubiquitousItemHasUnresolvedConflicts ?? false,
                           isPinned: names.contains { $0.hasPrefix(pinnedAttribute) })
    }

    /// Why its download must stay on this Mac, or nil when only the local copy would go and the cloud keeps the file.
    var holdReason: String? {
        if !isUbiquitous { return String(localized: "Not synced with the cloud") }
        if !isUploaded || isUploading { return String(localized: "Not uploaded yet") }
        if hasConflicts { return String(localized: "Has versions to resolve") }
        if !isDownloaded || isDownloading { return String(localized: "Still downloading") }
        if isPinned { return String(localized: "Set to keep downloaded") }
        return nil
    }
}

struct CloudFile: Identifiable, Hashable, Sendable {
    let url: URL
    /// Allocated size: what removing the download frees on this Mac.
    let size: Int64
    /// "iCloud Drive", "Dropbox"…
    let provider: String
    /// "iCloud Drive › Projects".
    let location: String
    let dates: UsageDates
    var fingerprint: Fingerprint? = nil
    /// Why its download can't be removed (not uploaded yet, open in an app…); such files can't be selected.
    var held: String? = nil

    var id: URL { url }
    var name: String { url.lastPathComponent }
    /// When it was last opened, else last read; nil when neither is known.
    var lastOpened: Date? { dates.lastOpened ?? dates.accessed }

    static func == (lhs: CloudFile, rhs: CloudFile) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Finds files of iCloud Drive and File Provider folders whose data is on this Mac and big enough to matter. Hidden
/// items, package contents, symbolic links, other volumes, placeholders, hard-linked and ignored files are skipped,
/// and nothing is ever downloaded or opened.
struct CloudFileScanner: Sendable {
    var roots: [CloudRoot] = CloudRoot.all()
    var minimumSize: Int64
    var exclusions: Exclusions = .saved
    var readStatus: @Sendable (URL) -> CloudStatus? = CloudStatus.read
    var readDates: @Sendable (URL) -> UsageDates = UsageDates.read
    /// Paths open in this user's processes under a folder (`RunningTools.openPaths`).
    var openPaths: @Sendable (String) -> [String] = RunningTools.openPaths

    static var openNote: String { String(localized: "Open in an app") }

    /// `progress` receives (items looked at, current folder) every few thousand items.
    func scan(progress: (@Sendable (Int, String) -> Void)? = nil) -> [CloudFile] {
        FileFacts.withoutMaterializing {
            var files: [CloudFile] = []
            var visited = 0
            for root in roots {
                if Task.isCancelled { break }
                let open = PathsInUse(openPaths(root.path))
                FileWalk.walk(URL(filePath: root.path, directoryHint: .isDirectory)) { item in
                    if Task.isCancelled { return false }
                    visited += 1
                    if visited.isMultiple(of: 2_000) { progress?(visited, root.location(of: item.url)) }
                    let info = item.info
                    switch item.kind {
                    case .symlink: break
                    case .directory:
                        if item.name.hasPrefix(".") || exclusions.excludes(item.path)
                            || (item.isEntered && (try? item.url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true) {
                            item.skipDescendants()
                        }
                    case .file:
                        guard info.st_mode & S_IFMT == S_IFREG, !item.name.hasPrefix("."), info.st_flags & UInt32(SF_DATALESS) == 0,
                              item.allocatedSize >= minimumSize, !exclusions.excludes(item.path),
                              // Evicting one link of a hard-linked file would take the data from the others too.
                              info.st_nlink < 2,
                              let status = readStatus(item.url), status.isUbiquitous else { break }
                        let url = item.url
                        let held = open.contains(item.path) ? Self.openNote : status.holdReason
                        files.append(CloudFile(url: url, size: item.allocatedSize, provider: root.provider, location: root.location(of: url),
                                               dates: readDates(url), fingerprint: Fingerprint(path: item.path), held: held))
                    }
                    return true
                }
            }
            return files
        }
    }
}

/// Removes the local copy of reviewed cloud files with `FileManager.evictUbiquitousItem(at:)`, which works for iCloud
/// Drive and for File Provider domains (Dropbox, OneDrive, Google Drive…) without any entitlement: the file stays in
/// the cloud, shows as a placeholder and downloads again when opened. (`NSFileProviderManager.evictItem` is only for
/// the provider's own app, so it isn't used.) Each file is checked again right before, and confirmed after.
enum CloudEviction {
    typealias Evict = @Sendable (URL) throws -> Void

    @Sendable static func system(_ url: URL) throws { try FileManager.default.evictUbiquitousItem(at: url) }

    enum Refusal: Error, Equatable, CustomStringConvertible {
        case policy(RemovalPolicy.Refusal)
        case notInCloudFolder, held(String)

        var description: String {
            switch self {
            case .policy(let refusal): refusal.description
            case .notInCloudFolder: String(localized: "It isn’t in iCloud Drive or a cloud storage folder.")
            case .held(let reason): reason
            }
        }
    }

    /// Everything that must hold right before evicting: the reviewed file, unchanged, reached without symbolic links,
    /// inside a cloud folder, on that folder's disk, not ignored, hard-linked or already a placeholder; fully uploaded,
    /// downloaded, without conflicts, not set to stay downloaded, and not open in a running app.
    static func check(_ url: URL, reviewed: Fingerprint?, roots: [CloudRoot], exclusions: Exclusions, status: CloudStatus?,
                      isOpen: Bool) -> Refusal? {
        let path = CleanupPlan.canonicalPath(url)
        guard let resolved = FileFacts.realPath(path) else { return .policy(.missing) }
        guard resolved == path else { return .policy(.notCanonical) }
        guard let root = CloudRoot.root(of: path, among: roots), path != root.path else { return .notInCloudFolder }
        if exclusions.excludes(path) { return .policy(.excluded) }
        guard let current = Fingerprint(path: path) else { return .policy(.missing) }
        guard let reviewed, reviewed.isUnchanged(comparedTo: current) else { return .policy(.changedSinceReview) }
        guard current.isRegularFile else { return .policy(.unsupportedKind) }
        if current.isDataless { return .held(String(localized: "Its download was already removed.")) }
        if current.linkCount > 1 { return .policy(.hardLinked) }
        guard let rootFacts = Fingerprint(path: root.path), rootFacts.device == current.device else { return .policy(.otherVolume) }
        guard let status else { return .held(String(localized: "Its cloud status can’t be read.")) }
        if let reason = status.holdReason { return .held(reason) }
        if isOpen { return .held(CloudFileScanner.openNote) }
        return nil
    }

    /// Evicts `selection` as reviewed in `plan` (scope `.cloudDownload`), refusing all of it if the plan expired or
    /// holds less. Each eviction is logged in `session` as one that keeps the file in the cloud, with nothing to put back.
    /// `isEvicted` confirms the data left this Mac; it is asked a few times over `confirmWait`, as a File Provider may
    /// take a moment.
    static func evict(_ selection: [URL], reviewedIn plan: CleanupPlan, sizes: [URL: Int64] = [:], roots: [CloudRoot],
                      exclusions: Exclusions = .saved, session: ActivitySession? = nil,
                      readStatus: @Sendable (URL) -> CloudStatus? = CloudStatus.read,
                      openPaths: @Sendable (String) -> [String] = RunningTools.openPaths,
                      evict: Evict = system, isEvicted: @Sendable (String) -> Bool = isPlaceholder,
                      confirmWait: Duration = .seconds(3), onProgress: (@Sendable (URL) -> Void)? = nil) -> Cleaner.Outcome {
        if let refusal = plan.scope == .cloudDownload ? plan.refusal(for: selection) : .notReviewed {
            return Cleaner.Outcome(failures: selection.map { Cleaner.Failure(url: $0, message: refusal.description) })
        }
        let requests = plan.requests(for: selection)
        // A file an app opened since the scan stays; read once for the whole batch.
        let open = PathsInUse(roots.filter { root in requests.contains { CloudRoot.root(of: CleanupPlan.canonicalPath($0.url), among: [root]) != nil } }
            .flatMap { openPaths($0.path) })
        var outcome = Cleaner.Outcome()
        for request in requests {
            defer { onProgress?(request.url) }
            let path = CleanupPlan.canonicalPath(request.url)
            let status = FileFacts.withoutMaterializing { readStatus(request.url) }
            if let refusal = check(request.url, reviewed: request.reviewed, roots: roots, exclusions: exclusions, status: status,
                                   isOpen: open.contains(path)) {
                outcome.failures.append(Cleaner.Failure(url: request.url, message: refusal.description))
                continue
            }
            do {
                try evict(request.url)
            } catch {
                outcome.failures.append(Cleaner.Failure(url: request.url, message: error.localizedDescription))
                continue
            }
            guard confirm(path, isEvicted: isEvicted, wait: confirmWait) else {
                outcome.failures.append(Cleaner.Failure(url: request.url, message: String(localized: "macOS accepted the request, but the download is still on this Mac.")))
                continue
            }
            outcome.removed.append(request.url)
            outcome.entries.append(ActivityLog.Entry(session: session?.id ?? UUID(), module: session?.module ?? "",
                                                     scope: String(describing: plan.scope), originalPath: path, trashPath: nil,
                                                     deletedPermanently: false, size: sizes[request.url] ?? request.size,
                                                     date: .now, identity: nil, evicted: true))
        }
        session?.log.append(outcome.entries)
        return outcome
    }

    /// The file's data is no longer on this Mac: a dataless placeholder, or iCloud says it isn't downloaded.
    @Sendable static func isPlaceholder(_ path: String) -> Bool {
        if Fingerprint(path: path)?.isDataless == true { return true }
        let url = URL(filePath: path)
        return (try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))?.ubiquitousItemDownloadingStatus == .notDownloaded
    }

    private static func confirm(_ path: String, isEvicted: (String) -> Bool, wait: Duration) -> Bool {
        let deadline = ContinuousClock.now + wait
        while true {
            if isEvicted(path) { return true }
            guard ContinuousClock.now < deadline else { return false }
            usleep(100_000)
        }
    }
}
