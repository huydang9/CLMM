import Darwin
import Foundation
import Testing
@testable import DonDep

private let day = 86_400.0
private func daysAgo(_ days: Double) -> Date { .now.addingTimeInterval(-days * day) }

private extension TemporaryDirectory {
    /// A folder whose own date is set after anything written inside it.
    @discardableResult
    func folder(_ path: String, modified: Date) throws -> URL {
        let url = self.path(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }
}

private let chrome = InstalledAppName(name: "Google Chrome", keys: ["googlechrome"], bundleID: "com.google.Chrome")
private let xcode = InstalledAppName(name: "Xcode", keys: ["xcode"], bundleID: "com.apple.dt.Xcode")

private func scanner(_ home: TemporaryDirectory, apps: [InstalledAppName] = [], exclusions: Exclusions = .none) -> InstallerScanner {
    InstallerScanner(home: home.url, exclusions: exclusions, readDates: { _ in UsageDates(added: daysAgo(30)) }, installedApps: { apps })
}

struct InstallerScannerTests {
    @Test func listsInstallersWhereTheyLandAndNowhereElse() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 40_000, to: "Downloads/googlechrome.dmg")
        try home.write(bytes: 20_000, to: "Downloads/Drivers/Printer Driver.pkg")      // one folder down in Downloads
        try home.write(bytes: 20_000, to: "Downloads/Drivers/Old/Deeper.dmg")          // two folders down
        try home.write(bytes: 20_000, to: "Desktop/Xcode_26.1.xip")
        try home.write(bytes: 20_000, to: "Desktop/Apps/Nested.dmg")                   // Desktop is not looked into
        try home.write(bytes: 20_000, to: "ubuntu.iso")
        try home.write(bytes: 20_000, to: "Documents/Report.dmg")
        try home.write(bytes: 20_000, to: "Downloads/Vault.sparseimage")
        try home.write(bytes: 20_000, to: "Downloads/.hidden.dmg")
        try home.write(bytes: 20_000, to: "Downloads/Ignored.pkg")
        try home.write(bytes: 20_000, to: "Downloads/Tool.app/Contents/Resources/Inside.dmg")
        try home.write(bytes: 20_000, to: "Downloads/project/Build.dmg")
        try FileManager.default.createDirectory(at: home.path("Downloads/project/.git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.path("Downloads/Folder.dmg"), withIntermediateDirectories: true)
        let linked = try home.write(bytes: 20_000, to: "Downloads/Linked.dmg")
        try FileManager.default.linkItem(at: linked, to: home.path("Elsewhere.bin"))
        try FileManager.default.createSymbolicLink(at: home.path("Downloads/Shortcut.dmg"), withDestinationURL: home.path("ubuntu.iso"))

        let result = scanner(home, apps: [chrome, xcode], exclusions: Exclusions([home.path("Downloads/Ignored.pkg").path]))
            .scan(attached: [])
        #expect(Set(result.items.map(\.name)) == ["googlechrome.dmg", "Printer Driver.pkg", "Xcode_26.1.xip", "ubuntu.iso"])
        #expect(result.unreadable.isEmpty)
        let byName = Dictionary(uniqueKeysWithValues: result.items.map { ($0.name, $0) })
        #expect(byName["googlechrome.dmg"]?.kind == .diskImage)
        #expect(byName["googlechrome.dmg"]?.installedApp == "Google Chrome")
        #expect(byName["Xcode_26.1.xip"]?.kind == .archive)
        #expect(byName["Xcode_26.1.xip"]?.installedApp == "Xcode")
        #expect(byName["Printer Driver.pkg"]?.kind == .package)
        #expect(byName["Printer Driver.pkg"]?.installedApp == nil)
        #expect(result.items.allSatisfy { $0.fingerprint != nil && $0.size > 0 })
    }

    @Test func listsUnfinishedDownloadsOnlyOnceLeftAloneForAWeek() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 30_000, to: "Downloads/movie.mp4.crdownload", modified: daysAgo(10))
        try home.write(bytes: 30_000, to: "Downloads/data.tar.part", modified: daysAgo(2))
        try home.write(bytes: 30_000, to: "Downloads/Old.zip.download/Old.zip", modified: daysAgo(30))
        try home.folder("Downloads/Old.zip.download", modified: daysAgo(30))
        // Safari writes into the file inside: a recent file keeps the whole download.
        try home.write(bytes: 30_000, to: "Downloads/Busy.zip.download/Busy.zip", modified: daysAgo(1))
        try home.folder("Downloads/Busy.zip.download", modified: daysAgo(30))
        try home.write(bytes: 30_000, to: "Downloads/Plain.download", modified: daysAgo(30))   // a file, not Safari's folder
        try home.write(bytes: 30_000, to: "Desktop/Clip.mov.partial", modified: daysAgo(9))

        let items = scanner(home).scan().items
        #expect(Set(items.map(\.name)) == ["movie.mp4.crdownload", "Old.zip.download", "Clip.mov.partial"])
        #expect(items.allSatisfy { $0.kind == .partialDownload && $0.installedApp == nil })
        let safari = try #require(items.first { $0.name == "Old.zip.download" })
        #expect(safari.isFolder)
        #expect(safari.size >= 30_000)
        #expect(safari.modified < daysAgo(29))
    }

    @Test func aMountedImageNamesTheAppInsideIt() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 30_000, to: "Downloads/Setup-4.2.dmg")
        let volume = home.path("Volumes/Setup")
        let app = volume.appending(path: "Chrome Installer.app/Contents")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.google.Chrome"], format: .xml, options: 0)
            .write(to: app.appending(path: "Info.plist"))
        let image = AttachedDiskImage(path: home.path("Downloads/Setup-4.2.dmg").path, mountPoints: [volume.path])

        #expect(scanner(home, apps: [chrome]).scan(attached: []).items.first?.installedApp == nil)
        #expect(scanner(home, apps: [chrome]).scan(attached: [image]).items.first?.installedApp == "Google Chrome")
    }

    @Test func aFolderThatCantBeListedIsReported() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 30_000, to: "Downloads/a.dmg")
        try home.write(bytes: 30_000, to: "Desktop/b.dmg")
        #expect(chmod(home.path("Downloads").path, 0) == 0)
        defer { chmod(home.path("Downloads").path, 0o755) }
        let result = scanner(home).scan()
        #expect(result.items.map(\.name) == ["b.dmg"])
        #expect(result.unreadable.map(\.lastPathComponent) == ["Downloads"])
    }
}

struct InstallerNameTests {
    @Test func matchesTheLeadingWordsOfTheFileName() {
        let apps = [chrome, xcode, InstalledAppName(name: "Figma", keys: ["figma"], bundleID: nil),
                    InstalledAppName(name: "1Password", keys: ["1password"], bundleID: nil),
                    InstalledAppName(name: "zoom.us", keys: ["zoomus"], bundleID: nil),
                    InstalledAppName(name: "Firefox", keys: ["firefox"], bundleID: nil)]
        let cases: [(String, String?)] = [
            ("Google Chrome 131.0.6778.86", "Google Chrome"), ("googlechrome", "Google Chrome"), ("Xcode_26.1", "Xcode"),
            ("Figma-agent", "Figma"), ("Install Spotify", nil), ("1Password-8.10.44-aarch64", "1Password"),
            ("Firefox 131.0", "Firefox"), ("Zoom installer", nil), ("zoom.us-6.2", "zoom.us"), ("v2", nil), ("Fi", nil),
        ]
        for (name, app) in cases {
            #expect(InstallerNames.installedApp(forFileName: name, apps: apps) == app, "\(name)")
        }
        #expect(InstallerNames.words(of: "Docker-4.35.1-arm64 (1)") == ["Docker"])
        #expect(InstallerNames.key("Google Chrome") == "googlechrome")
    }

    @Test func readsInstalledAppNamesFromTheirInfoPlist() throws {
        let home = try TemporaryDirectory()
        let contents = home.path("Applications/Utilities/Tool.app/Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Tool Pro", "CFBundleIdentifier": "com.example.tool"],
                                           format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        try FileManager.default.createDirectory(at: home.path("Applications/Bare.app"), withIntermediateDirectories: true)
        let apps = InstalledAppName.read(in: [home.path("Applications")])
        #expect(Set(apps.map(\.name)) == ["Tool Pro", "Bare"])
        #expect(apps.first { $0.name == "Tool Pro" }?.keys == ["tool", "toolpro"])
        #expect(apps.first { $0.name == "Tool Pro" }?.bundleID == "com.example.tool")
    }
}

struct DiskImageTests {
    static func plist(_ value: [String: Any]) throws -> String {
        String(decoding: try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0), as: UTF8.self)
    }

    @Test func parsesAttachedImagesAndFailsClosed() throws {
        let output = try Self.plist(["framework": "704", "images": [
            ["image-path": "/Users/me/Downloads/App.dmg", "system-entities": [
                ["dev-entry": "/dev/disk4"], ["dev-entry": "/dev/disk4s1", "mount-point": "/Volumes/App"],
            ]],
            ["image-path": "/Users/me/Downloads/Raw.dmg"],
        ]])
        #expect(DiskImages.parse(output) == [AttachedDiskImage(path: "/Users/me/Downloads/App.dmg", mountPoints: ["/Volumes/App"]),
                                             AttachedDiskImage(path: "/Users/me/Downloads/Raw.dmg", mountPoints: [])])
        #expect(DiskImages.parse(try Self.plist(["framework": "704", "images": [Any]()])) == [])
        #expect(DiskImages.parse(try Self.plist(["framework": "704"])) == [])

        // Anything unexpected means it can't tell which images are attached.
        #expect(DiskImages.parse("not a plist") == nil)
        #expect(DiskImages.parse(try Self.plist(["something": "else"])) == nil)
        #expect(DiskImages.parse(try Self.plist(["framework": "704", "images": [["image-path": "App.dmg"]]])) == nil)
        #expect(DiskImages.parse(try Self.plist(["framework": "704", "images": [["system-entities": [Any]()]]])) == nil)
        #expect(DiskImages.parse(try Self.plist(["framework": "704", "images": "none"])) == nil)
    }

    @Test func runsHdiutilByAbsolutePathAndNothingElse() {
        var asked: [(String, [String])] = []
        #expect(DiskImages.attached { asked.append(($0, $1)); return nil } == nil)
        #expect(asked.map(\.0) == ["/usr/bin/hdiutil"])
        #expect(asked.map(\.1) == [["info", "-plist"]])
    }

    @Test func imagesAreLookedUpResolvedAndWithoutCase() throws {
        let home = try TemporaryDirectory()
        let image = try home.write(bytes: 100, to: "Downloads/App.dmg")
        let path = image.path(percentEncoded: false)
        // The temporary folder is under /private/var, which /var leads to.
        let spelled = path.hasPrefix("/private/") ? String(path.dropFirst("/private".count)) : path
        #expect(DiskImages.key(spelled) == path.lowercased())
        #expect(DiskImages.key("/Missing/App.DMG") == "/missing/app.dmg")
    }
}

struct InstallerHoldTests {
    static func item(_ name: String, _ kind: InstallerItem.Kind) -> InstallerItem {
        InstallerItem(url: URL(filePath: "/Users/me/Downloads/\(name)"), kind: kind, size: 1, isFolder: false, dates: UsageDates(),
                      modified: .distantPast)
    }

    @Test func heldWhileMountedUnknownOrItsBrowserRuns() {
        let image = Self.item("App.dmg", .diskImage), package = Self.item("App.pkg", .package)
        #expect(InstallerHold.reason(for: image, attached: [], runningBundleIDs: []) == nil)
        #expect(InstallerHold.reason(for: image, attached: [DiskImages.key("/Users/me/Downloads/App.dmg")], runningBundleIDs: []) == .mounted)
        #expect(InstallerHold.reason(for: image, attached: nil, runningBundleIDs: []) == .mountUnknown)
        // Packages and archives can't be mounted.
        #expect(InstallerHold.reason(for: package, attached: nil, runningBundleIDs: []) == nil)

        let chromeDownload = Self.item("a.crdownload", .partialDownload)
        #expect(InstallerHold.reason(for: chromeDownload, attached: nil, runningBundleIDs: ["com.apple.safari"]) == nil)
        #expect(InstallerHold.reason(for: chromeDownload, attached: nil, runningBundleIDs: ["company.thebrowser.browser"]) == .running("Arc"))
        #expect(InstallerHold.reason(for: Self.item("a.part", .partialDownload), attached: nil,
                                     runningBundleIDs: ["org.mozilla.firefox"]) == .running("Firefox"))
        #expect(InstallerHold.reason(for: Self.item("a.download", .partialDownload), attached: nil,
                                     runningBundleIDs: ["com.apple.safari"]) == .running("Safari"))
        // Nobody knows who writes `.partial`, so any browser holds it.
        #expect(InstallerHold.reason(for: Self.item("a.partial", .partialDownload), attached: nil,
                                     runningBundleIDs: ["com.vivaldi.vivaldi"]) == .running("Vivaldi"))
    }
}

struct InstallerPolicyTests {
    @Test func onlyReviewedInstallersOfTheRightShapeMayGo() throws {
        let home = try TemporaryDirectory()
        let image = try home.write(bytes: 1_000, to: "Downloads/App.dmg")
        let nested = try home.write(bytes: 1_000, to: "Downloads/Drivers/Driver.pkg")
        let deeper = try home.write(bytes: 1_000, to: "Downloads/Drivers/Old/Driver.pkg")
        let desktop = try home.write(bytes: 1_000, to: "Desktop/Tool.xip")
        let inHome = try home.write(bytes: 1_000, to: "ubuntu.iso")
        let document = try home.write(bytes: 1_000, to: "Documents/App.dmg")
        let notes = try home.write(bytes: 1_000, to: "Downloads/notes.txt")
        let library = try home.write(bytes: 1_000, to: "Library/Caches/App.dmg")
        let safari = try home.write(bytes: 1_000, to: "Downloads/Big.zip.download/Big.zip").deletingLastPathComponent()
        let fakeSafari = try home.write(bytes: 1_000, to: "Downloads/Fake.download")
        try FileManager.default.createDirectory(at: home.path("Downloads/Folder.dmg"), withIntermediateDirectories: true)
        let linked = try home.write(bytes: 1_000, to: "Downloads/Linked.dmg")
        try FileManager.default.linkItem(at: linked, to: home.path("Copy.bin"))
        let all = [image, nested, deeper, desktop, inHome, document, notes, library, safari, fakeSafari, home.path("Downloads/Folder.dmg"), linked]

        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(all.map { $0.path(percentEncoded: false).trimmingSuffix("/") })
        for url in [image, nested, desktop, inHome, safari] {
            #expect(policy.check(url, scope: .installer, reviewed: Fingerprint(url: url)) == nil, "\(url.lastPathComponent)")
        }
        for url in [deeper, document, notes, library] {
            #expect(policy.check(url, scope: .installer, reviewed: nil) == .outsideAllowedFolders, "\(url.path)")
        }
        #expect(policy.check(fakeSafari, scope: .installer, reviewed: nil) == .unsupportedKind)
        #expect(policy.check(home.path("Downloads/Folder.dmg"), scope: .installer, reviewed: nil) == .unsupportedKind)
        #expect(policy.check(linked, scope: .installer, reviewed: nil) == .hardLinked)
        // Trash only, and only the items the review listed.
        #expect(policy.check(image, scope: .installer, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        #expect(RemovalPolicy(home: home.url).check(image, scope: .installer, reviewed: nil) == .outsideAllowedFolders)
        // Replaced after the review.
        let reviewed = try #require(Fingerprint(url: image))
        try FileManager.default.removeItem(at: image)
        try home.write(bytes: 1_000, to: "Downloads/App.dmg")
        #expect(policy.check(image, scope: .installer, reviewed: reviewed) == .changedSinceReview)
    }

    @Test func shapes() {
        let home = "/Users/me"
        #expect(InstallerScanner.itemShape(of: "/Users/me/Downloads/A.DMG", home: home) == .file)
        #expect(InstallerScanner.itemShape(of: "/Users/me/Downloads/A.zip.download", home: home) == .folder)
        #expect(InstallerScanner.itemShape(of: "/Users/me/Downloads/Sub/A.crdownload", home: home) == .file)
        #expect(InstallerScanner.itemShape(of: "/Users/me/Downloads/.Sub/A.pkg", home: home) == nil)
        #expect(InstallerScanner.itemShape(of: "/Users/me/Downloads/.A.pkg", home: home) == nil)
        #expect(InstallerScanner.itemShape(of: "/Users/me/Desktop/Sub/A.pkg", home: home) == nil)
        #expect(InstallerScanner.itemShape(of: "/Users/me/A.sparseimage", home: home) == nil)
        #expect(InstallerScanner.itemShape(of: "/Users/me/Downloads", home: home) == nil)
        #expect(InstallerScanner.itemShape(of: "/Users/other/Downloads/A.dmg", home: home) == nil)
    }
}

@MainActor
struct InstallersModelTests {
    final class Images: @unchecked Sendable {
        var attached: [AttachedDiskImage]? = []
    }

    @Test func nothingStartsSelectedAndHeldItemsCantBe() async throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 20_000, to: "Downloads/App.dmg")
        try home.write(bytes: 20_000, to: "Downloads/App.pkg")
        try home.write(bytes: 20_000, to: "Downloads/movie.crdownload", modified: daysAgo(20))
        let images = Images()
        let model = InstallersModel()
        model.scanner = scanner(home)
        model.readAttached = { images.attached }
        model.running = { ["com.google.chrome"] }
        await model.scan()

        #expect(model.selection.isEmpty)
        #expect(Set(model.installers.map(\.name)) == ["App.dmg", "App.pkg"])
        let partial = try #require(model.partialDownloads.first)
        #expect(model.hold(for: partial) == .running("Chrome"))
        model.toggle(partial)
        #expect(model.selection.isEmpty)

        // hdiutil can't answer: no disk image can be picked, a package still can.
        images.attached = nil
        await model.scan()
        let dmg = try #require(model.installers.first { $0.kind == .diskImage })
        let pkg = try #require(model.installers.first { $0.kind == .package })
        model.toggle(dmg)
        model.toggle(pkg)
        #expect(model.selection == [pkg.url])
        model.deselectAll()
        model.selectAll()
        #expect(model.selection == [pkg.url])
    }

    @Test func anImageMountedAfterTheScanIsLeftInPlace() async throws {
        let home = try TemporaryDirectory()
        let image = try home.write(bytes: 20_000, to: "Downloads/App.dmg")
        let images = Images()
        let model = InstallersModel()
        model.scanner = scanner(home)
        model.readAttached = { images.attached }
        model.running = { [] }
        await model.scan()
        let item = try #require(model.items.first)
        model.toggle(item)
        #expect(model.selectedItems.map(\.url) == [image])

        images.attached = [AttachedDiskImage(path: image.path(percentEncoded: false), mountPoints: ["/Volumes/App"])]
        await model.trashSelected()
        #expect(FileManager.default.fileExists(atPath: image.path(percentEncoded: false)))
        #expect(model.lastRemoved == nil)
        #expect(model.lastFailures.map(\.message) == [InstallerHold.mounted.message])
        #expect(model.items.map(\.url) == [image])
        #expect(model.selection.isEmpty)
        #expect(model.hold(for: item) == .mounted)
    }
}
