import Darwin
import Foundation
import Testing
@testable import DonDep

private let day = 86_400.0
private func daysAgo(_ days: Double) -> Date { .now.addingTimeInterval(-days * day) }

struct UsageDatesTests {
    @Test func lastUseIsTheLaterOfAddedAndOpenedNeverModified() {
        let opened = UsageDates(added: daysAgo(300), lastOpened: daysAgo(20), accessed: daysAgo(1))
        #expect(opened.lastUse == opened.lastOpened)
        #expect(!opened.isUnused(forDays: 30))
        #expect(opened.isUnused(forDays: 14))

        // A file copied in recently keeps an older last-opened date; it arrived recently, so it's in use.
        let copiedIn = UsageDates(added: daysAgo(5), lastOpened: daysAgo(400))
        #expect(copiedIn.lastUse == copiedIn.added)
        #expect(!copiedIn.isUnused(forDays: 30))

        // The access date only counts when nothing better is known.
        let neverOpened = UsageDates(added: daysAgo(200), accessed: daysAgo(1))
        #expect(neverOpened.isUnused(forDays: 90))
        #expect(UsageDates(accessed: daysAgo(100)).isUnused(forDays: 90))
        #expect(!UsageDates(accessed: daysAgo(10)).isUnused(forDays: 90))

        // Unknown is never old.
        #expect(UsageDates().lastUse == nil)
        #expect(!UsageDates().isUnused(forDays: 1))
    }

    @Test func readsTheLastUsedAttributeAndIgnoresAnOldModificationDate() throws {
        let folder = try TemporaryDirectory()
        let file = try folder.write(bytes: 2_000, to: "Downloads/report.pdf", modified: daysAgo(3 * 365))
        let path = file.path(percentEncoded: false)

        // Freshly created: whatever is known about it (date added, last access) is recent, whatever its mtime says.
        let fresh = UsageDates.read(file)
        let lastUse = try #require(fresh.lastUse)
        #expect(lastUse > daysAgo(1))

        // The attribute Launch Services writes when a file is opened: a timespec.
        var opened = timespec(tv_sec: Int(daysAgo(40).timeIntervalSince1970), tv_nsec: 0)
        let size = MemoryLayout<timespec>.size
        let written = withUnsafeBytes(of: &opened) { setxattr(path, UsageDates.lastUsedAttributeName, $0.baseAddress, size, 0, 0) }
        #expect(written == 0)
        let read = try #require(UsageDates.lastUsedAttribute(path))
        #expect(abs(read.timeIntervalSince1970 - Double(opened.tv_sec)) < 1)
        #expect(UsageDates.lastUsedAttribute(folder.path("Downloads/missing").path(percentEncoded: false)) == nil)
    }
}

struct OldDownloadsScannerTests {
    /// Dates by file name, standing in for Spotlight, which doesn't index temporary folders.
    static func dates(_ table: [String: UsageDates]) -> @Sendable (URL) -> UsageDates {
        { table[$0.lastPathComponent] ?? UsageDates() }
    }

    @Test func listsTopLevelItemsAndSkipsPartialDownloadsLinksAndIgnored() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 50_000, to: "Downloads/installer.dmg")                 // old by date added, new mtime
        try home.write(bytes: 50_000, to: "Downloads/fresh.zip", modified: daysAgo(900)) // old mtime, added yesterday
        try home.write(bytes: 30_000, to: "Downloads/Project/a.bin")
        try home.write(bytes: 30_000, to: "Downloads/Project/nested/b.bin")
        try home.write(bytes: 10_000, to: "Downloads/movie.mp4.crdownload")
        try home.write(bytes: 10_000, to: "Downloads/archive.tar.part")
        try home.write(bytes: 10_000, to: "Downloads/Page.download/data")            // Safari's package
        try home.write(bytes: 10_000, to: "Downloads/.DS_Store")
        try home.write(bytes: 10_000, to: "Downloads/ignored.iso")
        try home.write(bytes: 10_000, to: "Downloads/no-dates.txt")
        let linked = try home.write(bytes: 10_000, to: "Downloads/linked.bin")
        try FileManager.default.linkItem(at: linked, to: home.path("Elsewhere.bin"))
        try FileManager.default.createSymbolicLink(at: home.path("Downloads/shortcut"), withDestinationURL: home.path("Downloads/Project"))

        let old = UsageDates(added: daysAgo(200))
        let table: [String: UsageDates] = [
            "installer.dmg": old, "fresh.zip": UsageDates(added: daysAgo(1)), "Project": UsageDates(added: daysAgo(400), lastOpened: daysAgo(120)),
            "movie.mp4.crdownload": old, "archive.tar.part": old, "Page.download": old, "ignored.iso": old, "linked.bin": old,
            "shortcut": old, ".DS_Store": old,
        ]
        let scanner = OldDownloadsScanner(root: home.path("Downloads"), exclusions: Exclusions([home.path("Downloads/ignored.iso").path]),
                                          readDates: Self.dates(table))
        let items = try #require(scanner.scan())

        #expect(Set(items.map(\.name)) == ["installer.dmg", "fresh.zip", "Project"])
        let project = try #require(items.first { $0.name == "Project" })
        #expect(project.isFolder)
        #expect(project.size >= 60_000)
        #expect(items.allSatisfy { $0.fingerprint != nil })

        // The age rule follows the dates, not the modification time.
        let unused = items.filter { $0.dates.isUnused(forDays: 90) }.map(\.name)
        #expect(Set(unused) == ["installer.dmg", "Project"])
    }

    @Test func recognisesDownloadsInProgress() {
        for name in ["a.crdownload", "b.PART", "c.download", "d.opdownload", "e.partial"] {
            #expect(OldDownloadsScanner.isPartialDownload(URL(filePath: "/tmp/\(name)")), "\(name)")
        }
        for name in ["a.dmg", "partial.zip", "download.pdf"] {
            #expect(!OldDownloadsScanner.isPartialDownload(URL(filePath: "/tmp/\(name)")), "\(name)")
        }
    }

    @Test func unreadableOrSymlinkedFolderListsNothing() throws {
        let home = try TemporaryDirectory()
        #expect(OldDownloadsScanner(root: home.path("Downloads"), exclusions: .none).scan() == nil)
        try FileManager.default.createDirectory(at: home.path("Real"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.path("Downloads"), withDestinationURL: home.path("Real"))
        #expect(OldDownloadsScanner(root: home.path("Downloads"), exclusions: .none).scan() == nil)
    }

    @MainActor @Test func modelFiltersByAgeAndNeverPreselects() async throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 20_000, to: "Downloads/old.pkg")
        try home.write(bytes: 20_000, to: "Downloads/recent.pkg", modified: daysAgo(800))
        let model = OldDownloadsModel()
        model.scanner = OldDownloadsScanner(root: home.path("Downloads"), readDates: Self.dates([
            "old.pkg": UsageDates(added: daysAgo(100)), "recent.pkg": UsageDates(added: daysAgo(40)),
        ]))
        await model.scan()

        #expect(model.selection.isEmpty)
        #expect(model.visibleItems.map(\.name) == ["old.pkg"])
        model.age = .month
        #expect(Set(model.visibleItems.map(\.name)) == ["old.pkg", "recent.pkg"])
        model.age = .halfYear
        #expect(model.visibleItems.isEmpty)
    }
}

struct DeviceBackupTests {
    static func plist(_ value: [String: Any]) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .binary, options: 0)
    }

    @Test func parsesInfoStatusAndManifest() throws {
        let backedUp = Date(timeIntervalSince1970: 1_790_000_000), later = backedUp.addingTimeInterval(3_600)
        let info = try Self.plist(["Device Name": "Huy’s iPhone", "Product Name": "iPhone 16 Pro", "Product Type": "iPhone17,1",
                                   "Product Version": "26.0.1", "Last Backup Date": backedUp, "Unique Identifier": "ABC"])
        let details = DeviceBackup.Details.parse(info: info, status: try Self.plist(["Date": later, "SnapshotState": "finished"]),
                                                 manifest: try Self.plist(["IsEncrypted": true]))
        #expect(details == DeviceBackup.Details(deviceName: "Huy’s iPhone", productName: "iPhone 16 Pro", productType: "iPhone17,1",
                                                osVersion: "26.0.1", lastBackup: later, isEncrypted: true, deviceIdentifier: "ABC",
                                                snapshotState: "finished"))

        // An older Status.plist date doesn't replace Info.plist's; a missing manifest leaves encryption unknown.
        let older = DeviceBackup.Details.parse(info: info, status: try Self.plist(["Date": backedUp.addingTimeInterval(-60)]))
        #expect(older.lastBackup == backedUp)
        #expect(older.isEncrypted == nil)
        #expect(DeviceBackup.Details.parse(info: info, manifest: try Self.plist(["Version": "10.0"])).isEncrypted == false)

        // XML property lists, a blank name and garbage are all handled.
        let xml = try PropertyListSerialization.data(fromPropertyList: ["Device Name": "  ", "Display Name": "iPad", "Product Type": "iPad8,9",
                                                                       "Product Version": "17.7"], format: .xml, options: 0)
        let tablet = DeviceBackup(url: URL(filePath: "/tmp/X"), details: .parse(info: xml), size: 0)
        #expect(tablet.name == "iPad")
        #expect(tablet.model == "iPad8,9")
        #expect(tablet.system == "iPadOS 17.7")
        #expect(tablet.symbol == "ipad")
        #expect(DeviceBackup.Details.parse(info: Data("not a plist".utf8)) == DeviceBackup.Details())
        let unknown = DeviceBackup(url: URL(filePath: "/tmp/Y"), details: .parse(info: nil), size: 0)
        #expect(unknown.name == "Unknown device")
        #expect(unknown.system == nil)
        let oldPad = DeviceBackup(url: URL(filePath: "/tmp/Z"), details: .init(productType: "iPad4,1", osVersion: "12.5.7"), size: 0)
        #expect(oldPad.system == "iOS 12.5.7")
    }

    @Test func scansBackupFoldersReadOnly() throws {
        let home = try TemporaryDirectory()
        let root = home.path("Backup")
        let newer = Date.now.addingTimeInterval(-day), older = Date.now.addingTimeInterval(-90 * day)
        try FileManager.default.createDirectory(at: root.appending(path: "AAAA"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appending(path: "BBBB"), withIntermediateDirectories: true)
        try Self.plist(["Device Name": "Old iPad", "Product Type": "iPad8,9", "Last Backup Date": older])
            .write(to: root.appending(path: "AAAA/Info.plist"))
        try Self.plist(["Device Name": "iPhone", "Product Type": "iPhone17,1", "Last Backup Date": older])
            .write(to: root.appending(path: "BBBB/Info.plist"))
        try Self.plist(["Date": newer]).write(to: root.appending(path: "BBBB/Status.plist"))
        try home.write(bytes: 100_000, to: "Backup/BBBB/ab/abcdef0123")
        try home.write(bytes: 10, to: "Backup/stray.txt")
        try home.write(bytes: 10, to: "Backup/.DS_Store")
        let infoBefore = try Data(contentsOf: root.appending(path: "AAAA/Info.plist"))

        guard case .found(let backups) = DeviceBackupScanner.scan(root: root, exclusions: .none) else {
            Issue.record("expected backups"); return
        }
        #expect(backups.map(\.identifier) == ["BBBB", "AAAA"])
        #expect(backups[0].details.lastBackup == newer)
        #expect(backups[0].size >= 100_000)
        #expect(backups.allSatisfy { $0.fingerprint?.isDirectory == true })
        #expect(try Data(contentsOf: root.appending(path: "AAAA/Info.plist")) == infoBefore)

        guard case .found(let ignored) = DeviceBackupScanner.scan(root: root, exclusions: Exclusions([root.appending(path: "AAAA").path])) else {
            Issue.record("expected backups"); return
        }
        #expect(ignored.map(\.identifier) == ["BBBB"])
    }

    @Test func missingFolderIsEmptyAndUnreadableNeedsAccess() throws {
        let home = try TemporaryDirectory()
        guard case .found(let none) = DeviceBackupScanner.scan(root: home.path("Backup"), exclusions: .none) else {
            Issue.record("a missing folder has no backups"); return
        }
        #expect(none.isEmpty)

        let locked = home.path("Locked")
        try FileManager.default.createDirectory(at: locked.appending(path: "AAAA"), withIntermediateDirectories: true)
        #expect(chmod(locked.path, 0) == 0)
        defer { chmod(locked.path, 0o755) }
        guard case .noAccess = DeviceBackupScanner.scan(root: locked, exclusions: .none) else {
            Issue.record("an unreadable folder needs access"); return
        }
    }
}

struct DeviceBackupPolicyTests {
    @Test func onlyDirectChildrenOfTheBackupFolderMayGo() throws {
        let home = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url)
        let mobileSync = "Library/Application Support/MobileSync"
        let backup = try home.write(bytes: 1_000, to: "\(mobileSync)/Backup/00008130-001A2B3C4D5E801E/Manifest.db").deletingLastPathComponent()
        let reviewed = try #require(Fingerprint(url: backup))

        #expect(policy.check(backup, scope: .deviceBackup, reviewed: reviewed) == nil)
        // Nothing inside a backup, not the Backup folder, nothing else in MobileSync.
        #expect(policy.check(backup.appending(path: "Manifest.db"), scope: .deviceBackup, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(home.path("\(mobileSync)/Backup"), scope: .deviceBackup, reviewed: nil) == .outsideAllowedFolders)
        let other = try home.write(bytes: 100, to: "\(mobileSync)/Other/data").deletingLastPathComponent()
        #expect(policy.check(other, scope: .deviceBackup, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(home.path(mobileSync), scope: .deviceBackup, reviewed: nil) == .outsideAllowedFolders)
        let document = try home.write(bytes: 100, to: "Documents/Old Backup").deletingLastPathComponent()
        #expect(policy.check(document, scope: .deviceBackup, reviewed: nil) == .outsideAllowedFolders)

        // Every other scope still treats MobileSync as protected or out of bounds.
        #expect(policy.check(backup, scope: .userFile, reviewed: nil) == .protectedLocation)
        #expect(policy.check(backup, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(backup, scope: .appLeftover, reviewed: nil) == .protectedLocation)

        // A backup is a folder; a stray file or a link in its place is refused, as is a replaced backup.
        let stray = try home.write(bytes: 100, to: "\(mobileSync)/Backup/stray.txt")
        #expect(policy.check(stray, scope: .deviceBackup, reviewed: nil) == .unsupportedKind)
        let link = home.path("\(mobileSync)/Backup/link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: home.path("Documents"))
        #expect(policy.check(link, scope: .deviceBackup, reviewed: nil) == .notCanonical)
        try FileManager.default.removeItem(at: backup)
        try FileManager.default.createDirectory(at: backup, withIntermediateDirectories: true)
        #expect(policy.check(backup, scope: .deviceBackup, reviewed: reviewed) == .changedSinceReview)
        #expect(policy.check(backup, scope: .deviceBackup, reviewed: nil) == nil)
        #expect(policy.check(backup, scope: .deviceBackup, reviewed: nil, permanently: true) == .outsideAllowedFolders)
    }

    @Test func planDigestNamesTheBackupScope() {
        let url = URL(filePath: "/tmp/Backup/A")
        let backups = CleanupPlan(requests: [Cleaner.Request(url: url, reviewed: nil)], scope: .deviceBackup)
        let files = CleanupPlan(requests: [Cleaner.Request(url: url, reviewed: nil)], scope: .userFile)
        #expect(backups.digest != files.digest)
    }
}

struct BackupHealthTests {
    /// A backup folder with the files a finished backup has, all dated `daysAgo` so it isn't busy. `manifest` names the
    /// database file (nil for none), `status` Status.plist's SnapshotState (nil for no Status.plist).
    @discardableResult
    static func backup(_ root: URL, _ folder: String, identifier: String, daysAgo: Double, status: String? = "finished",
                       manifest: String? = "Manifest.db", info: Data? = nil) throws -> URL {
        let url = root.appending(path: folder)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let date = Date.now.addingTimeInterval(-daysAgo * day)
        try (info ?? DeviceBackupTests.plist(["Device Name": "Device \(identifier)", "Unique Identifier": identifier, "Last Backup Date": date]))
            .write(to: url.appending(path: "Info.plist"))
        if let status { try DeviceBackupTests.plist(["SnapshotState": status, "Date": date]).write(to: url.appending(path: "Status.plist")) }
        if let manifest { try Data(repeating: 1, count: 4_096).write(to: url.appending(path: manifest)) }
        for name in ["Info.plist", "Status.plist", "Manifest.db", "Manifest.mbdb", "."] {
            let path = url.appending(path: name).path
            if FileManager.default.fileExists(atPath: path) { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: path) }
        }
        return url
    }

    @Test func damagedBackupsAreToldApartAndTheNewestWholeOneIsLabelled() throws {
        let home = try TemporaryDirectory()
        let root = home.path("Backup")
        try Self.backup(root, "PHONE", identifier: "PHONE", daysAgo: 2)
        try Self.backup(root, "PHONE-20250101-101500", identifier: "PHONE", daysAgo: 200)
        try Self.backup(root, "PAD", identifier: "PAD", daysAgo: 30)
        // Before iOS 10 the database was Manifest.mbdb.
        try Self.backup(root, "POD", identifier: "POD", daysAgo: 3_000, manifest: "Manifest.mbdb")
        // This phone's newest backup was cut off, so the one before it is the one to keep.
        try Self.backup(root, "TWO", identifier: "TWO", daysAgo: 1, status: "uploading")
        try Self.backup(root, "TWO-20240101-000000", identifier: "TWO", daysAgo: 90)
        try Self.backup(root, "NODB", identifier: "NODB", daysAgo: 10, manifest: nil)
        try Self.backup(root, "GARBAGE", identifier: "GARBAGE", daysAgo: 10, status: nil, info: Data("not a plist".utf8))
        let empty = try Self.backup(root, "EMPTYDB", identifier: "EMPTYDB", daysAgo: 10)
        try Data().write(to: empty.appending(path: "Manifest.db"))
        try FileManager.default.setAttributes([.modificationDate: daysAgo(10)], ofItemAtPath: empty.appending(path: "Manifest.db").path)

        guard case .found(let backups) = DeviceBackupScanner.scan(root: root, exclusions: .none) else {
            Issue.record("expected backups"); return
        }
        let problems = Dictionary(uniqueKeysWithValues: backups.map { ($0.identifier, $0.problems) })
        #expect(problems["PHONE"] == [])
        #expect(problems["PHONE-20250101-101500"] == [])
        #expect(problems["POD"] == [])
        #expect(problems["TWO"] == [.unfinished])
        #expect(problems["NODB"] == [.missing("Manifest.db")])
        #expect(problems["GARBAGE"] == [.unreadable("Info.plist"), .missing("Status.plist")])
        #expect(problems["EMPTYDB"] == [.unreadable("Manifest.db")])
        #expect(backups.allSatisfy { !$0.isBusy() })

        let standings = DeviceBackup.standings(backups)
        let labelled = Dictionary(uniqueKeysWithValues: standings.map { ($0.key.lastPathComponent, $0.value) })
        #expect(labelled == ["PHONE": .latest, "PAD": .only, "POD": .only, "TWO-20240101-000000": .latest])
    }

    @Test func devicesAreKnownByIdentifierElseByFolder() {
        func backup(_ folder: String, id: String? = nil) -> DeviceBackup {
            DeviceBackup(url: URL(filePath: "/tmp/Backup/\(folder)"), details: .init(deviceIdentifier: id), size: 0)
        }
        #expect(backup("00008130-001A2B3C4D5E801E-20260412-101500").deviceKey == "00008130-001a2b3c4d5e801e")
        #expect(backup("00008130-001A2B3C4D5E801E").deviceKey == "00008130-001a2b3c4d5e801e")
        #expect(backup("Anything", id: "ABC").deviceKey == "abc")
        // An undated backup counts as the oldest.
        let dated = DeviceBackup(url: URL(filePath: "/tmp/Backup/A"), details: .init(lastBackup: .now, deviceIdentifier: "X"), size: 0)
        #expect(DeviceBackup.standings([backup("B", id: "X"), dated]) == [dated.url: .latest])
    }

    @MainActor @Test func aBackupChangedInTheLastHourCantBeSelected() async throws {
        let home = try TemporaryDirectory()
        let root = home.path("Backup")
        try Self.backup(root, "OLD", identifier: "OLD", daysAgo: 20)
        let busy = try Self.backup(root, "BUSY", identifier: "BUSY", daysAgo: 20)
        try DeviceBackupTests.plist(["SnapshotState": "uploading"]).write(to: busy.appending(path: "Status.plist"))
        let model = DeviceBackupsModel()
        model.root = root
        await model.scan()

        let held = try #require(model.backups.first { $0.identifier == "BUSY" })
        #expect(model.heldReason(held) == "Changed in the last hour")
        #expect(model.damagedBackups.map(\.identifier) == ["BUSY"])
        model.toggle(held.url)
        #expect(model.selection == nil)
        let old = try #require(model.backups.first { $0.identifier == "OLD" })
        model.toggle(old.url)
        #expect(model.selection == old.url)
    }
}

struct LargeFileFilterTests {
    @Test func kindsFollowTheTypeOfTheExtension() {
        let cases: [(String, FileKind)] = [
            ("a.mov", .videos), ("a.mp4", .videos), ("a.mkv", .videos), ("a.heic", .pictures), ("a.cr2", .pictures), ("a.psd", .pictures),
            ("a.mp3", .audio), ("a.aiff", .audio), ("a.pdf", .documents), ("a.docx", .documents), ("a.key", .documents),
            ("a.txt", .documents), ("a.dmg", .diskImages), ("a.iso", .diskImages), ("a.vmdk", .diskImages), ("a.zip", .archives),
            ("a.pkg", .archives), ("a.xip", .archives), ("a.tar.gz", .archives), ("a.rar", .archives), ("a.unknownext", .other),
            ("noextension", .other),
        ]
        for (name, kind) in cases {
            #expect(FileKind(of: URL(filePath: "/tmp/\(name)")) == kind, "\(name)")
        }
    }

    @MainActor @Test func filtersByLastOpenedAndKind() async throws {
        let root = try TemporaryDirectory()
        let movie = try root.write(bytes: 2_000_000, to: "Movies/trip.mov", modified: daysAgo(400))
        let opened = try root.write(bytes: 2_000_000, to: "Documents/thesis.pdf", modified: daysAgo(400))
        try root.write(bytes: 2_000_000, to: "Downloads/disk.dmg", modified: daysAgo(400))
        // Opened 10 days ago: Launch Services' attribute.
        var spec = timespec(tv_sec: Int(daysAgo(10).timeIntervalSince1970), tv_nsec: 0)
        let size = MemoryLayout<timespec>.size
        #expect(withUnsafeBytes(of: &spec) { setxattr(opened.path, UsageDates.lastUsedAttributeName, $0.baseAddress, size, 0, 0) } == 0)

        let model = LargeFilesModel()
        model.root = root.url
        await model.scan()
        model.minimumSizeMB = 1
        model.age = .year
        #expect(Set(model.visibleFiles.map(\.name)) == ["trip.mov", "thesis.pdf", "disk.dmg"])
        let thesis = try #require(model.files.first { $0.url == opened })
        #expect(abs((thesis.dates.lastOpened ?? .distantPast).timeIntervalSince(daysAgo(10))) < 2)
        #expect(LargeFilesView.modified(thesis).hasSuffix(ListDate.string(thesis.dates.lastOpened!)))

        #expect(model.files.allSatisfy { $0.dates.added != nil })
        model.kind = .videos
        #expect(model.visibleFiles.map(\.url) == [movie])
        model.kind = .diskImages
        #expect(model.visibleFiles.map(\.name) == ["disk.dmg"])
        model.kind = nil
        // Each was just added to its folder, which counts as using it.
        model.lastOpened = .month
        #expect(model.visibleFiles.isEmpty)
    }

    @MainActor @Test func lastOpenedIsJudgedLikeOldDownloads() {
        let model = LargeFilesModel()
        model.minimumSizeMB = 1
        model.age = .any
        func file(_ name: String, modified: Double, added: Double?, opened: Double?) -> LargeFile {
            LargeFile(url: URL(filePath: "/tmp/\(name)"), size: 5_000_000, modified: daysAgo(modified),
                      dates: UsageDates(added: added.map(daysAgo), lastOpened: opened.map(daysAgo)))
        }
        let watched = file("watched.mov", modified: 900, added: 900, opened: 20)
        let forgotten = file("forgotten.mov", modified: 30, added: 400, opened: 300)
        let copiedIn = file("copied.mov", modified: 900, added: 5, opened: nil)
        let unknown = file("unknown.mov", modified: 900, added: nil, opened: nil)

        model.lastOpened = .quarter
        #expect([watched, forgotten, copiedIn, unknown].filter { model.matches($0) }.map(\.name) == ["forgotten.mov"])
        // Both dates together: changed long ago and not opened lately.
        model.age = .year
        #expect([watched, forgotten, copiedIn, unknown].filter { model.matches($0) }.isEmpty)
        model.lastOpened = .any
        #expect([watched, forgotten, copiedIn, unknown].filter { model.matches($0) }.map(\.name) == ["watched.mov", "copied.mov", "unknown.mov"])
        model.kind = .pictures
        #expect(!model.matches(watched))
    }
}
