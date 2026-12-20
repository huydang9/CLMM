import Darwin
import Foundation
import Testing
@testable import DonDep

/// External disks' Trash, on a temporary folder standing in for /Volumes: nothing real is emptied.
struct VolumeTrashTests {
    /// A policy whose volumes folder is `root/Volumes`, with one disk, Backup, mounted there as `type` with `flags`
    /// (or not at all once `mounted` is false) and no startup disk among them.
    private static func policy(_ root: TemporaryDirectory, type: String = "msdos",
                               flags: Int32 = MNT_LOCAL | MNT_IGNORE_OWNERSHIP, mounted: Bool = true) -> RemovalPolicy {
        var policy = RemovalPolicy(home: root.path("Home"))
        policy.volumesFolder = CleanupPlan.canonicalPath(root.path("Volumes"))
        let disk = policy.volumesFolder + "/Backup"
        policy.volumeFacts = { path in
            mounted && path == disk ? FileFacts.Volume(type: type, flags: UInt32(flags), mountedOn: disk) : nil
        }
        policy.startupDevices = []
        return policy
    }

    private static var uid: String { String(getuid()) }

    @Test func onlyDirectChildrenOfTheUsersOwnTrashQualify() {
        let uid = getuid()
        #expect(VolumeTrash.mountPoint(ofItem: "/Volumes/Backup/.Trashes/\(uid)/movie.mov", volumesFolder: "/Volumes", uid: uid)
                == "/Volumes/Backup")
        for path in ["/Volumes/Backup/.Trashes/\(uid)", "/Volumes/Backup/.Trashes/\(uid)/folder/inside.txt",
                     "/Volumes/Backup/.Trashes/\(uid + 1)/movie.mov", "/Volumes/Backup/.Trash/\(uid)/movie.mov",
                     "/Volumes/Backup/.Trashes/\(uid)/..", "/Volumes/Backup/.Trashes/\(uid)/.", "/Volumes//.Trashes/\(uid)/a",
                     "/Users/me/.Trash/movie.mov", "/VolumesX/Backup/.Trashes/\(uid)/movie.mov"] {
            #expect(VolumeTrash.mountPoint(ofItem: path, volumesFolder: "/Volumes", uid: uid) == nil, "\(path)")
        }
    }

    @Test func acceptsLocalWritableDisksOfKnownFileSystems() {
        let local = UInt32(MNT_LOCAL)
        for type in ["apfs", "hfs", "exfat", "msdos"] {
            #expect(VolumeTrash.isSupported(type: type, flags: local), "\(type)")
            #expect(VolumeTrash.isSupported(type: type, flags: local | UInt32(MNT_IGNORE_OWNERSHIP)), "\(type) without owners")
        }
        #expect(!VolumeTrash.isSupported(type: "ntfs", flags: local))
        #expect(!VolumeTrash.isSupported(type: "smbfs", flags: 0))
        #expect(!VolumeTrash.isSupported(type: "apfs", flags: 0))
        #expect(!VolumeTrash.isSupported(type: "apfs", flags: local | UInt32(MNT_RDONLY)))
        #expect(!VolumeTrash.isSupported(type: "apfs", flags: local | UInt32(MNT_ROOTFS)))
        // Recovery, simulator runtimes and installers are mounted hidden.
        #expect(!VolumeTrash.isSupported(type: "apfs", flags: local | UInt32(MNT_DONTBROWSE)))
    }

    @Test func listsEachMountedDiskOnceAndSkipsLinksAndPlainFolders() throws {
        let root = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: root.path("Volumes/Backup"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.path("Volumes/Not Mounted"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: root.path("Volumes/Macintosh HD"), withDestinationURL: root.path("Volumes/Backup"))
        let scanner = VolumeTrashScanner(policy: Self.policy(root))
        #expect(scanner.disks().map(\.mountPoint) == [CleanupPlan.canonicalPath(root.path("Volumes/Backup"))])

        // The startup disk never counts, however it is mounted.
        var startup = Self.policy(root)
        startup.startupDevices = [try #require(Fingerprint(url: root.path("Volumes/Backup"))).device]
        #expect(VolumeTrashScanner(policy: startup).disks().isEmpty)
    }

    @Test func deletesExactlyTheReviewedItemsAndKeepsTheTrashFolder() throws {
        let root = try TemporaryDirectory()
        let trash = "Volumes/Backup/.Trashes/\(Self.uid)"
        try root.write(bytes: 40_000, to: "\(trash)/Holiday.mov")
        try root.write(bytes: 20_000, to: "\(trash)/Old Project/notes.txt")
        try root.write(bytes: 4_000, to: "\(trash)/.DS_Store")
        try root.write(bytes: 9_000, to: "\(trash)/Repo/.git/HEAD")
        try root.write(bytes: 9_000, to: "Volumes/Backup/.Trashes/\(getuid() + 1)/Theirs.mov")
        try root.write(bytes: 9_000, to: "Volumes/Backup/Documents/Keep.pages")
        let policy = Self.policy(root)

        let items = VolumeTrashScanner(policy: policy).scan(exclusions: .none)
        let item = try #require(items.first)
        #expect(items.count == 1)
        #expect(!item.selectedByDefault)
        #expect(item.label == "Trash on “Backup”")
        let contents = try #require(item.contents)
        #expect(Set(contents.map(\.url.lastPathComponent)) == ["Holiday.mov", "Old Project"])
        #expect(item.size == contents.reduce(0) { $0 + $1.size })
        #expect(item.itemCount == 2)

        // A file put in the Trash after the scan was never reviewed, so it stays.
        try root.write(bytes: 5_000, to: "\(trash)/Later.zip")
        let plan = CleanupPlan(requests: contents, scope: .volumeTrash)
        let outcome = Cleaner.remove(contents.map(\.url), reviewedIn: plan, permanently: true, policy: policy)
        #expect(outcome.removed.count == 2)
        #expect(outcome.failures.isEmpty)
        #expect(outcome.entries.allSatisfy { $0.deletedPermanently && $0.scope == "volumeTrash" })
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path(trash).path(percentEncoded: false))
        #expect(Set(left) == [".DS_Store", "Repo", "Later.zip"])
        #expect(FileManager.default.fileExists(atPath: root.path("Volumes/Backup/.Trashes/\(getuid() + 1)/Theirs.mov").path))

        // Only the reviewed contents shrink the row; it goes once they are all gone.
        #expect(item.keepingContents { $0.url.lastPathComponent == "Holiday.mov" }?.itemCount == 1)
        #expect(item.keepingContents { _ in false } == nil)
    }

    @Test func cleanupListsEachDiskBesideTheHomeTrash() async throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 30_000, to: "Home/.Trash/Old.mov")
        try root.write(bytes: 40_000, to: "Volumes/Backup/.Trashes/\(Self.uid)/Holiday.mov")
        var scanner = JunkScanner(home: root.path("Home"))
        scanner.exclusions = .none
        // A scan of another home never looks at the real disks.
        #expect(scanner.volumeTrash == nil)
        scanner.volumeTrash = VolumeTrashScanner(policy: Self.policy(root))
        let trash = try #require(await scanner.scan().first { $0.kind == .trash })
        #expect(trash.items.map(\.itemCount) == [1, 1])
        #expect(trash.items.allSatisfy { !$0.selectedByDefault })
        #expect(trash.items.contains { $0.contents?.first?.url.lastPathComponent == "Holiday.mov" })
    }

    @Test func refusesAnythingOutsideTheRules() throws {
        let root = try TemporaryDirectory()
        let trash = "Volumes/Backup/.Trashes/\(Self.uid)"
        let movie = try root.write(bytes: 40_000, to: "\(trash)/Holiday.mov")
        let nested = try root.write(bytes: 1_000, to: "\(trash)/Folder/inside.txt")
        try FileManager.default.createSymbolicLink(at: root.path("\(trash)/Link"), withDestinationURL: movie)
        let reviewed = Fingerprint(url: movie)
        let policy = Self.policy(root)

        #expect(policy.check(movie, scope: .volumeTrash, reviewed: reviewed, permanently: true) == nil)
        // Deleted for good or not at all, and never without a review.
        #expect(policy.check(movie, scope: .volumeTrash, reviewed: reviewed, permanently: false) == .outsideAllowedFolders)
        #expect(policy.check(movie, scope: .volumeTrash, reviewed: nil, permanently: true) == .changedSinceReview)
        #expect(policy.check(nested, scope: .volumeTrash, reviewed: Fingerprint(url: nested), permanently: true) == .outsideAllowedFolders)
        #expect(policy.check(root.path("\(trash)/Link"), scope: .volumeTrash, reviewed: Fingerprint(url: root.path("\(trash)/Link")),
                             permanently: true) == .notCanonical)
        // The junk scope still reaches only ~/.Trash.
        #expect(policy.check(movie, scope: .junk, reviewed: reviewed, permanently: true) == .outsideAllowedFolders)

        // Ejected, or another disk now mounted there, between the scan and the clean.
        #expect(Self.policy(root, mounted: false).check(movie, scope: .volumeTrash, reviewed: reviewed, permanently: true) == .diskEjected)
        try root.write(bytes: 41_000, to: "\(trash)/Holiday.mov")
        #expect(policy.check(movie, scope: .volumeTrash, reviewed: reviewed, permanently: true) == .changedSinceReview)
        let current = Fingerprint(url: movie)

        #expect(Self.policy(root, type: "ntfs").check(movie, scope: .volumeTrash, reviewed: current, permanently: true) == .unsupportedVolume)
        #expect(Self.policy(root, flags: MNT_LOCAL | MNT_RDONLY).check(movie, scope: .volumeTrash, reviewed: current, permanently: true)
                == .unsupportedVolume)
        var startup = policy
        startup.startupDevices = [try #require(current).device]
        #expect(startup.check(movie, scope: .volumeTrash, reviewed: current, permanently: true) == .unsupportedVolume)
        var ignoring = policy
        ignoring.exclusions = Exclusions([movie.path(percentEncoded: false)])
        #expect(ignoring.check(movie, scope: .volumeTrash, reviewed: current, permanently: true) == .excluded)
        // On a disk that keeps owners, the user's own items still qualify.
        #expect(Self.policy(root, type: "apfs", flags: MNT_LOCAL).check(movie, scope: .volumeTrash, reviewed: current, permanently: true) == nil)
    }

    /// Ignoring something in a disk's Trash takes it out of that row, as a new scan would, so the row's count and size
    /// and the confirmation name only what cleaning can still delete. Sample rows of a preview: nothing here exists.
    @MainActor @Test func ignoringAnItemInADisksTrashLeavesTheRestOfItsRow() throws {
        let junk = JunkModel()
        junk.applyPreview(.results)
        let rows = { try #require(junk.categories.first { $0.kind == .trash }).items.filter { $0.contents != nil } }
        let backup = try #require(try rows().first { $0.label?.contains("Backup Drive") == true })
        let ignored = try #require(backup.contents?.first)
        junk.selection.insert(backup.url)
        junk.applyExclusions(Exclusions([ignored.url.path(percentEncoded: false)]))

        let after = try #require(try rows().first { $0.url == backup.url })
        #expect(after.itemCount == 13)
        #expect(after.size == (backup.contents ?? []).reduce(0) { $0 + $1.size } - ignored.size)
        #expect(after.contents?.contains { $0.url == ignored.url } == false)
        #expect(after.note == backup.note)
        // A row whose every item is ignored goes.
        junk.applyExclusions(Exclusions((backup.contents ?? []).map { $0.url.path(percentEncoded: false) }))
        #expect(try rows().contains { $0.url == backup.url } == false)
    }
}
