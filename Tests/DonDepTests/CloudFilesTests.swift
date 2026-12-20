import Darwin
import Foundation
import Testing
@testable import DonDep

/// Cloud downloads, on temporary folders with injected cloud status and eviction: nothing real is ever evicted.
struct CloudFilesTests {
    private static let synced = CloudStatus(isUbiquitous: true, isDownloaded: true, isUploaded: true)

    /// Status by file name; anything unnamed isn't synced.
    private static func statuses(_ table: [String: CloudStatus]) -> @Sendable (URL) -> CloudStatus? {
        { table[$0.lastPathComponent] ?? CloudStatus() }
    }

    /// Records evictions instead of making them, and says which files are now placeholders.
    final class Evictions: @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        var failing: Set<String> = []
        var unconfirmed: Set<String> = []

        var evicted: [String] { lock.withLock { paths } }

        func evict(_ url: URL) throws {
            let name = url.lastPathComponent
            if failing.contains(name) { throw CocoaError(.fileWriteUnknown) }
            lock.withLock { paths.append(CleanupPlan.canonicalPath(url)) }
        }

        func isEvicted(_ path: String) -> Bool {
            lock.withLock { paths.contains(path) } && !unconfirmed.contains((path as NSString).lastPathComponent)
        }
    }

    private static func roots(_ home: TemporaryDirectory) -> [CloudRoot] {
        [CloudRoot(path: CleanupPlan.canonicalPath(home.path("Library/Mobile Documents")), provider: CloudRoot.iCloudDrive),
         CloudRoot(path: CleanupPlan.canonicalPath(home.path("Library/CloudStorage/Dropbox")), provider: "Dropbox")]
    }

    @Test func findsICloudDriveFileProvidersAndSyncedDesktop() throws {
        let home = try TemporaryDirectory()
        for folder in ["Library/Mobile Documents/com~apple~CloudDocs", "Library/CloudStorage/Dropbox", "Library/CloudStorage/GoogleDrive-me@example.com",
                       "Library/CloudStorage/.Hidden", "Elsewhere", "Desktop", "Documents"] {
            try FileManager.default.createDirectory(at: home.path(folder), withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: home.path("Library/CloudStorage/OneDrive-Personal"), withDestinationURL: home.path("Elsewhere"))
        let homePath = CleanupPlan.canonicalPath(home.url)
        let roots = CloudRoot.all(home: homePath) { ($0 as NSString).lastPathComponent == "Desktop" }
        #expect(roots.map(\.provider) == ["iCloud Drive", "Dropbox", "Google Drive", "iCloud Drive"])
        #expect(roots.map { ($0.path as NSString).lastPathComponent } == ["Mobile Documents", "Dropbox", "GoogleDrive-me@example.com", "Desktop"])
        #expect(CloudRoot.root(of: homePath + "/Library/CloudStorage/Dropbox/a/b.mov", among: roots)?.provider == "Dropbox")
        #expect(CloudRoot.root(of: homePath + "/Library/CloudStorage/DropboxOther/b.mov", among: roots) == nil)
    }

    @Test func namesProvidersAndLocations() {
        #expect(CloudRoot.providerName(folder: "GoogleDrive-me@example.com") == "Google Drive")
        #expect(CloudRoot.providerName(folder: "OneDrive-Personal") == "OneDrive")
        #expect(CloudRoot.providerName(folder: "Dropbox") == "Dropbox")
        #expect(CloudRoot.providerName(folder: "Box-Box") == "Box")
        #expect(CloudRoot.providerName(folder: "MacDroid-Phone") == "MacDroid")

        let iCloud = CloudRoot(path: "/Users/me/Library/Mobile Documents", provider: CloudRoot.iCloudDrive)
        #expect(iCloud.location(of: URL(filePath: "/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Videos/a.mov")) == "iCloud Drive › Videos")
        #expect(iCloud.location(of: URL(filePath: "/Users/me/Library/Mobile Documents/iCloud~com~apple~Pages/Documents/Drafts/a.pages"))
                == "Pages › Drafts")
        let dropbox = CloudRoot(path: "/Users/me/Library/CloudStorage/Dropbox", provider: "Dropbox")
        #expect(dropbox.location(of: URL(filePath: "/Users/me/Library/CloudStorage/Dropbox/a.mov")) == "Dropbox")
        let desktop = CloudRoot(path: "/Users/me/Desktop", provider: CloudRoot.iCloudDrive)
        #expect(desktop.location(of: URL(filePath: "/Users/me/Desktop/Shots/a.png")) == "Desktop › Shots")
    }

    @Test func keepsDownloadsThatAreNotSafelyInTheCloud() {
        #expect(Self.synced.holdReason == nil)
        var status = Self.synced
        status.isUploaded = false
        #expect(status.holdReason == "Not uploaded yet")
        status = Self.synced
        status.isUploading = true
        #expect(status.holdReason == "Not uploaded yet")
        status = Self.synced
        status.hasConflicts = true
        #expect(status.holdReason == "Has versions to resolve")
        status = Self.synced
        status.isDownloaded = false
        #expect(status.holdReason == "Still downloading")
        status = Self.synced
        status.isPinned = true
        #expect(status.holdReason == "Set to keep downloaded")
        #expect(CloudStatus().holdReason == "Not synced with the cloud")
    }

    @Test func listsBigDownloadedFilesAndHoldsTheUnsafeOnes() throws {
        let home = try TemporaryDirectory()
        let drive = "Library/Mobile Documents/com~apple~CloudDocs"
        try home.write(bytes: 3_000_000, to: "\(drive)/Videos/trip.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/uploading.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/open.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/local-only.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/ignored.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/.hidden.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/.Hidden Folder/inside.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/Tool.app/Contents/big.bin")
        try home.write(bytes: 200_000, to: "\(drive)/small.mov")
        let linked = try home.write(bytes: 3_000_000, to: "Library/CloudStorage/Dropbox/linked.mov")
        try FileManager.default.linkItem(at: linked, to: home.path("Library/CloudStorage/Dropbox/linked again.mov"))
        try FileManager.default.createSymbolicLink(at: home.path("\(drive)/shortcut.mov"), withDestinationURL: linked)
        let open = CleanupPlan.canonicalPath(home.path("\(drive)/open.mov"))
        var uploading = Self.synced
        uploading.isUploading = true

        let scanner = CloudFileScanner(
            roots: Self.roots(home), minimumSize: 1_000_000, exclusions: Exclusions([home.path("\(drive)/ignored.mov").path]),
            readStatus: Self.statuses(["trip.mov": Self.synced, "uploading.mov": uploading, "open.mov": Self.synced,
                                       "ignored.mov": Self.synced, ".hidden.mov": Self.synced, "inside.mov": Self.synced, "big.bin": Self.synced,
                                       "small.mov": Self.synced, "linked.mov": Self.synced, "linked again.mov": Self.synced,
                                       "shortcut.mov": Self.synced]),
            readDates: { _ in UsageDates(lastOpened: .now.addingTimeInterval(-200 * 86_400)) },
            openPaths: { root in open.hasPrefix(root) ? [open] : [] })
        let files = scanner.scan()

        // Nothing that isn't synced, hidden, packaged, small, ignored, hard-linked or a link.
        #expect(Set(files.map(\.name)) == ["trip.mov", "uploading.mov", "open.mov"])
        let byName = Dictionary(files.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        #expect(byName["trip.mov"]?.held == nil)
        #expect(byName["trip.mov"]?.location == "iCloud Drive › Videos")
        #expect(byName["trip.mov"]?.provider == "iCloud Drive")
        #expect(byName["uploading.mov"]?.held == "Not uploaded yet")
        #expect(byName["open.mov"]?.held == CloudFileScanner.openNote)
        #expect(files.allSatisfy { $0.fingerprint != nil && $0.size >= 1_000_000 && $0.lastOpened != nil })
    }

    @Test func evictsOnlyReviewedFilesThatAreStillSafeAndLogsThem() throws {
        let home = try TemporaryDirectory()
        let drive = "Library/Mobile Documents/com~apple~CloudDocs"
        let names = ["a.mov", "changed.mov", "now-uploading.mov", "now-open.mov", "fails.mov", "stays.mov", "not-reviewed.mov"]
        let urls = try names.map { try home.write(bytes: 2_000_000, to: "\(drive)/\($0)") }
        let reviewed = urls.prefix(6).map { Cleaner.Request(url: $0, reviewed: Fingerprint(url: $0), size: 2_000_000) }
        let plan = CleanupPlan(requests: reviewed, scope: .cloudDownload)
        try home.write(bytes: 2_100_000, to: "\(drive)/changed.mov")
        var uploading = Self.synced
        uploading.isUploading = true
        let status = Self.statuses(["a.mov": Self.synced, "changed.mov": Self.synced, "now-uploading.mov": uploading, "now-open.mov": Self.synced,
                                    "fails.mov": Self.synced, "stays.mov": Self.synced, "not-reviewed.mov": Self.synced])
        let open = CleanupPlan.canonicalPath(urls[3])
        let evictions = Evictions()
        evictions.failing = ["fails.mov"]
        evictions.unconfirmed = ["stays.mov"]
        let log = ActivityLog(directory: home.path("Log"))
        let session = ActivitySession(module: .largeFiles, log: log)

        // Anything outside the review refuses the whole selection.
        let refused = CloudEviction.evict(Array(urls), reviewedIn: plan, roots: Self.roots(home), exclusions: .none, readStatus: status,
                                          openPaths: { _ in [] }, evict: evictions.evict, isEvicted: evictions.isEvicted, confirmWait: .zero)
        #expect(refused.removed.isEmpty && refused.failures.count == urls.count)
        #expect(evictions.evicted.isEmpty)

        let outcome = CloudEviction.evict(Array(urls.prefix(6)), reviewedIn: plan, roots: Self.roots(home), exclusions: .none, session: session,
                                          readStatus: status, openPaths: { _ in [open] }, evict: evictions.evict,
                                          isEvicted: evictions.isEvicted, confirmWait: .milliseconds(200))
        #expect(outcome.removed.map(\.lastPathComponent) == ["a.mov"])
        #expect(evictions.evicted.map { ($0 as NSString).lastPathComponent } == ["a.mov", "stays.mov"])
        let reasons = Dictionary(outcome.failures.map { ($0.url.lastPathComponent, $0.message) }, uniquingKeysWith: { first, _ in first })
        #expect(reasons["changed.mov"] == RemovalPolicy.Refusal.changedSinceReview.description)
        #expect(reasons["now-uploading.mov"] == "Not uploaded yet")
        #expect(reasons["now-open.mov"] == CloudFileScanner.openNote)
        #expect(reasons["fails.mov"] != nil)
        #expect(reasons["stays.mov"] == "macOS accepted the request, but the download is still on this Mac.")

        // Logged as a removed download, with nothing to put back.
        let entry = try #require(log.entries().first)
        #expect(log.entries().count == 1)
        #expect(entry.isEvicted && entry.trashPath == nil && !entry.deletedPermanently && !entry.canPutBack)
        #expect(entry.size == 2_000_000)
        #expect(PutBack.check(entry) == .evicted)

        // Another scope's plan, or an expired one, evicts nothing.
        let junkPlan = CleanupPlan(requests: reviewed, scope: .junk)
        #expect(CloudEviction.evict([urls[0]], reviewedIn: junkPlan, roots: Self.roots(home), evict: evictions.evict).removed.isEmpty)
        let old = CleanupPlan(requests: reviewed, scope: .cloudDownload, createdAt: .now.addingTimeInterval(-3_600))
        #expect(CloudEviction.evict([urls[0]], reviewedIn: old, roots: Self.roots(home), evict: evictions.evict).removed.isEmpty)
        #expect(evictions.evicted.count == 2)
    }

    @Test func refusesFilesOutsideCloudFoldersAndPlaceholders() throws {
        let home = try TemporaryDirectory()
        let outside = try home.write(bytes: 2_000_000, to: "Documents/a.mov")
        let inside = try home.write(bytes: 2_000_000, to: "Library/CloudStorage/Dropbox/a.mov")
        let roots = Self.roots(home)
        #expect(CloudEviction.check(outside, reviewed: Fingerprint(url: outside), roots: roots, exclusions: .none, status: Self.synced,
                                    isOpen: false) == .notInCloudFolder)
        #expect(CloudEviction.check(inside, reviewed: Fingerprint(url: inside), roots: roots, exclusions: .none, status: Self.synced,
                                    isOpen: false) == nil)
        #expect(CloudEviction.check(inside, reviewed: nil, roots: roots, exclusions: .none, status: Self.synced, isOpen: false)
                == .policy(.changedSinceReview))
        #expect(CloudEviction.check(inside, reviewed: Fingerprint(url: inside), roots: roots, exclusions: .none, status: nil, isOpen: false)
                != nil)
        // A cloud folder itself is never a file to evict.
        let folder = home.path("Library/CloudStorage/Dropbox")
        #expect(CloudEviction.check(folder, reviewed: Fingerprint(url: folder), roots: roots, exclusions: .none, status: Self.synced,
                                    isOpen: false) == .notInCloudFolder)
        // The removal policy never accepts a plan of downloads.
        #expect(RemovalPolicy(home: home.url).check(inside, scope: .cloudDownload, reviewed: Fingerprint(url: inside)) == .outsideAllowedFolders)
    }

    @Test func olderHistoryWithoutTheEvictedFieldStillReads() throws {
        let entry = ActivityLog.Entry(session: UUID(), module: "largeFiles", scope: "userFile", originalPath: "/a", trashPath: "/t/a",
                                      deletedPermanently: false, size: 1, date: .now, identity: nil)
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
        #expect(json["evicted"] == nil)
        json["evicted"] = nil
        let decoded = try JSONDecoder().decode(ActivityLog.Entry.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(!decoded.isEvicted)
    }

    @MainActor @Test func modelNeverPreselectsAndSkipsHeldFiles() async throws {
        let home = try TemporaryDirectory()
        let drive = "Library/Mobile Documents/com~apple~CloudDocs"
        try home.write(bytes: 3_000_000, to: "\(drive)/big.mov")
        try home.write(bytes: 3_000_000, to: "\(drive)/busy.mov")
        var busy = Self.synced
        busy.isUploading = true
        let status = Self.statuses(["big.mov": Self.synced, "busy.mov": busy])
        let roots = Self.roots(home)
        let evictions = Evictions()
        let model = CloudFilesModel()
        model.scanner = { CloudFileScanner(roots: roots, minimumSize: $0, readStatus: status, readDates: { _ in UsageDates() }, openPaths: { _ in [] }) }
        model.readStatus = status
        model.openPaths = { _ in [] }
        model.evict = evictions.evict
        model.isEvicted = evictions.isEvicted
        model.log = ActivityLog(directory: home.path("Log"))
        model.minimumSizeMB = 1

        await model.scan()
        #expect(model.files.count == 2)
        #expect(model.selection.isEmpty)
        let busyFile = try #require(model.files.first { $0.name == "busy.mov" })
        model.toggle(busyFile.url)
        #expect(model.selection.isEmpty)
        model.selectAllVisible()
        #expect(model.selection.map(\.lastPathComponent) == ["big.mov"])

        await model.evictSelected()
        #expect(model.files.map(\.name) == ["busy.mov"])
        #expect(model.lastRemovedCount == 1)
        #expect((model.lastRemoved ?? 0) >= 3_000_000)
        #expect(model.lastMessage?.hasPrefix("Downloads removed:") == true)
        #expect(evictions.evicted.count == 1)
    }
}
