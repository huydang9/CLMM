import Foundation
import Testing
@testable import DonDep

/// A permission error as `FileManager.trashItem` reports it for an app owned by root.
private let noPermission = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError,
                                   userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])

/// Records what was asked of the fallback, which never reaches Finder.
private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var urls: [URL] = []
    func add(_ url: URL) { lock.withLock { urls.append(url) } }
    var all: [URL] { lock.withLock { urls } }
}

/// Moves items into `.Trash` inside the temporary folder, as Finder would into the real one.
private func fakeFinder(in home: TemporaryDirectory, calls: Calls) throws -> @Sendable (URL) throws -> URL? {
    let trash = home.path(".Trash")
    try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
    return { url in
        calls.add(url)
        let destination = trash.appending(path: url.lastPathComponent)
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
}

/// A minimal bundle: `Contents/Info.plist` with the bundle ID and, when given, a name.
@discardableResult
private func fakeBundle(at url: URL, bundleID: String, name: String? = nil) throws -> URL {
    var info: [String: Any] = ["CFBundleIdentifier": bundleID]
    if let name { info["CFBundleName"] = name }
    try FileManager.default.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: url.appending(path: "Contents/Info.plist"))
    return url
}

struct FinderTrashTests {
    @Test func passesThePathAsAnArgumentAndReadsTheTrashPath() throws {
        let received = Calls()
        let path = "/Applications/Smart Switch/Smart\"Switch.app"
        let trashed = try FinderTrash.trash(URL(filePath: path)) { arguments in
            received.add(URL(filePath: arguments.last ?? ""))
            // The script is passed as -e lines and never contains the path.
            #expect(arguments.dropLast().joined().contains("Smart") == false)
            #expect(Array(arguments.dropLast()) == FinderTrash.script.flatMap { ["-e", $0] })
            return FinderTrash.Result(status: 0, output: "/Users/me/.Trash/Smart\"Switch.app/\n", error: "")
        }
        #expect(received.all.map { $0.path(percentEncoded: false) } == [path])
        #expect(trashed?.path(percentEncoded: false).hasPrefix("/Users/me/.Trash/Smart\"Switch.app") == true)
    }

    /// Compiled only, never run, so Finder is not asked. Inside `tell application "Finder"` a variable named like a
    /// Finder term (`target`, `item`, `file`…) means Finder's property instead, which failed with -1728.
    @Test func scriptCompilesAndAvoidsFinderTerms() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "FinderTrash-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "trash.applescript")
        try FinderTrash.script.joined(separator: "\n").write(to: source, atomically: true, encoding: .utf8)
        let compile = Process()
        compile.executableURL = URL(filePath: "/usr/bin/osacompile")
        compile.arguments = ["-o", folder.appending(path: "trash.scpt").path(percentEncoded: false), source.path(percentEncoded: false)]
        try compile.run()
        compile.waitUntilExit()
        #expect(compile.terminationStatus == 0)

        let assigned = FinderTrash.script.compactMap { line in line.firstMatch(of: /set (\w+) to/).map { String($0.1) } }
        let finderTerms: Set<String> = ["target", "item", "file", "folder", "selection", "container", "window", "disk"]
        #expect(!assigned.isEmpty)
        #expect(assigned.allSatisfy { !finderTerms.contains($0.lowercased()) })
    }

    @Test func mapsCancelAndAutomationErrors() {
        #expect(FinderTrash.failure(from: "0:120: execution error: Finder got an error: User canceled. (-128)\n") == .cancelled)
        #expect(FinderTrash.failure(from: "execution error: Not authorized to send Apple events to Finder. (-1743)") == .notAllowed)
        #expect(FinderTrash.failure(from: "57:62: execution error: Can’t make file into type alias. (-1700)")
            == .failed("Can’t make file into type alias. (-1700)"))
        #expect(FinderTrash.Failure.cancelled.description == "Uninstall cancelled.")
        #expect(FinderTrash.Failure.notAllowed.description.contains("Automation"))
        #expect(FinderTrash.failure(from: "") == .failed("Finder could not move it to the Trash."))

        #expect(throws: FinderTrash.Failure.cancelled) {
            try FinderTrash.trash(URL(filePath: "/Applications/Editor.app")) { _ in
                FinderTrash.Result(status: 1, output: "", error: "0:1: execution error: User canceled. (-128)")
            }
        }
    }

    @Test func recognisesPermissionErrors() {
        #expect(FinderTrash.isPermissionError(noPermission))
        #expect(FinderTrash.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))))
        #expect(FinderTrash.isPermissionError(NSError(domain: NSCocoaErrorDomain, code: NSFileWriteUnknownError,
                                                       userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))])))
        #expect(!FinderTrash.isPermissionError(NSError(domain: NSCocoaErrorDomain, code: NSFileNoSuchFileError)))
        #expect(!FinderTrash.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))))
    }
}

struct UninstallFallbackTests {
    @Test func appsDonDepMayNotMoveGoThroughFinderAndCanBePutBack() throws {
        let home = try TemporaryDirectory()
        let app = try fakeBundle(at: home.path("Applications/Vendor/Tool.app"), bundleID: "com.example.Tool")
        let calls = Calls()
        let outcome = Cleaner.remove([Cleaner.Request(url: app, reviewed: Fingerprint(url: app))], scope: .application,
                                     permanently: false, policy: RemovalPolicy(home: home.url),
                                     moveToTrash: { _ in throw noPermission }, finderTrash: try fakeFinder(in: home, calls: calls))

        #expect(outcome.failures.isEmpty && outcome.removed == [app])
        #expect(calls.all == [app])
        let entry = try #require(outcome.entries.first)
        #expect(entry.trashPath == home.path(".Trash/Tool.app").path(percentEncoded: false) && entry.identity != nil)
        // The vendor folder stays.
        #expect(FileManager.default.fileExists(atPath: home.path("Applications/Vendor").path))
    }

    @Test func cancellingThePasswordPromptIsReported() throws {
        let home = try TemporaryDirectory()
        let app = try fakeBundle(at: home.path("Applications/Tool.app"), bundleID: "com.example.Tool")
        let outcome = Cleaner.remove([Cleaner.Request(url: app, reviewed: nil)], scope: .application, permanently: false,
                                     policy: RemovalPolicy(home: home.url), moveToTrash: { _ in throw noPermission },
                                     finderTrash: { _ in throw FinderTrash.Failure.cancelled })
        let failure = try #require(outcome.failures.first)
        #expect(failure.isCancelled && failure.message == "Uninstall cancelled." && outcome.removed.isEmpty)
        #expect(FileManager.default.fileExists(atPath: app.path))
    }

    @Test func onlyAppsWithPermissionErrorsFallBack() throws {
        let home = try TemporaryDirectory()
        let calls = Calls()
        let finder = try fakeFinder(in: home, calls: calls)
        let app = try fakeBundle(at: home.path("Applications/Tool.app"), bundleID: "com.example.Tool")
        let other = NSError(domain: NSCocoaErrorDomain, code: NSFileWriteVolumeReadOnlyError)
        let failed = Cleaner.remove([Cleaner.Request(url: app, reviewed: nil)], scope: .application, permanently: false,
                                    policy: RemovalPolicy(home: home.url), moveToTrash: { _ in throw other }, finderTrash: finder)
        #expect(failed.removed.isEmpty && calls.all.isEmpty)

        // Support files never go through Finder; a container macOS refuses gets a message saying how to allow it.
        let container = home.path("Library/Containers/com.example.Tool")
        try home.write(bytes: 100, to: "Library/Containers/com.example.Tool/Data/state")
        let refused = Cleaner.remove([Cleaner.Request(url: container, reviewed: nil)], scope: .appLeftover, permanently: false,
                                     policy: RemovalPolicy(home: home.url), moveToTrash: { _ in throw noPermission },
                                     finderTrash: finder)
        #expect(calls.all.isEmpty && refused.failures.first?.message.contains("Full Disk Access") == true)
    }

    @Test func listsTheBundleInsideAVendorFolderNotTheFolder() throws {
        let root = try TemporaryDirectory()
        try fakeBundle(at: root.path("Smart Switch/SmartSwitch.app"), bundleID: "com.example.SmartSwitch", name: "SmartSwitch")
        try fakeBundle(at: root.path("Editor.app"), bundleID: "com.example.Editor", name: "Editor")
        let apps = AppCatalog.installedApps(in: [root.url])
        #expect(apps.map { $0.url.lastPathComponent }.sorted() == ["Editor.app", "SmartSwitch.app"])
        #expect(apps.first { $0.bundleID == "com.example.SmartSwitch" }?.url.deletingLastPathComponent().lastPathComponent == "Smart Switch")
    }
}

struct ContainerLeftoverTests {
    static let groupOfEditor = "ABCDE12345.com.example.Editor"
    static let vendorGroup = "ABCDE12345.Suite"

    /// An app bundle in `root` with a share extension and a login item, whose groups come from `groups`.
    private func editor(in root: TemporaryDirectory) throws -> InstalledApp {
        let url = try fakeBundle(at: root.path("Apps/Editor.app"), bundleID: "com.example.Editor", name: "Editor")
        try fakeBundle(at: url.appending(path: "Contents/PlugIns/Share.appex"), bundleID: "com.example.Editor.Share")
        try fakeBundle(at: url.appending(path: "Contents/Library/LoginItems/Launcher.app"), bundleID: "com.example.Editor.Launcher")
        // Not an extension: the wrong kind of bundle for its folder.
        try fakeBundle(at: url.appending(path: "Contents/PlugIns/Other.bundle"), bundleID: "com.example.Unrelated")
        return InstalledApp(url: url, name: "Editor", bundleID: "com.example.Editor", version: "1.0")
    }

    private func finder(_ library: TemporaryDirectory, groups: [String: [String]]) -> LeftoverFinder {
        LeftoverFinder(library: library.url, exclusions: Exclusions([]), appGroups: { url in
            groups[url.lastPathComponent] ?? []
        })
    }

    @Test func findsContainersOfTheAppItsExtensionsAndGroups() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        let app = try editor(in: root)
        for path in ["Containers/com.example.Editor", "Containers/com.example.Editor.Share", "Containers/com.example.Editor.Launcher",
                     "Containers/com.example.Unrelated", "Containers/com.example.EditorPro", "Containers/com.example.Editor.Plugin",
                     "Group Containers/\(Self.groupOfEditor)", "Group Containers/group.com.apple.notes",
                     "Group Containers/ABCDE12345.Other", "Application Scripts/com.example.Editor",
                     "Application Scripts/com.example.Editor.Share", "Application Scripts/\(Self.groupOfEditor)"] {
            try library.write(bytes: 4_096, to: path + "/data")
        }
        try library.write(bytes: 4_096, to: "Cookies/com.example.Editor.binarycookies")

        let found = finder(library, groups: ["Editor.app": [Self.groupOfEditor, "group.com.apple.notes"], "Share.appex": [Self.groupOfEditor]])
            .leftovers(for: app)
        let paths = Set(found.map { $0.url.deletingLastPathComponent().lastPathComponent + "/" + $0.name })
        #expect(paths == ["Containers/com.example.Editor", "Containers/com.example.Editor.Share", "Containers/com.example.Editor.Launcher",
                          "Group Containers/\(Self.groupOfEditor)", "Application Scripts/com.example.Editor",
                          "Application Scripts/com.example.Editor.Share", "Application Scripts/\(Self.groupOfEditor)",
                          "Cookies/com.example.Editor.binarycookies"])
        #expect(found.allSatisfy { $0.selectedByDefault && $0.note == nil })
    }

    @Test func readsEmbeddedIdentifiersAndLeavesOutApple() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        let app = try editor(in: root)
        let ids = finder(library, groups: ["Editor.app": ["group.com.apple.notes", "243LU875E5.groups.com.apple.podcasts", Self.vendorGroup],
                                           "Launcher.app": [Self.vendorGroup, "bad/group"]]).identifiers(of: app)
        #expect(Set(ids.embeddedIDs) == ["com.example.Editor.Share", "com.example.Editor.Launcher"])
        #expect(ids.groups == [Self.vendorGroup])
        #expect(LeftoverFinder.isAppleName("com.apple.Safari") && LeftoverFinder.isAppleName("group.com.apple.notes"))
        #expect(LeftoverFinder.isAppleName("2BUA8C4S2C.com.apple.Foo") && !LeftoverFinder.isAppleName("com.applet.Foo"))
    }

    @Test func groupsAnotherAppClaimsStartUnselected() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        let app = try editor(in: root)
        let sheetsURL = try fakeBundle(at: root.path("Apps/Sheets.app"), bundleID: "com.example.Sheets")
        let sheets = InstalledApp(url: sheetsURL, name: "Sheets", bundleID: "com.example.Sheets", version: nil)
        try library.write(bytes: 4_096, to: "Group Containers/\(Self.vendorGroup)/data")
        try library.write(bytes: 4_096, to: "Group Containers/\(Self.groupOfEditor)/data")

        let found = finder(library, groups: ["Editor.app": [Self.vendorGroup, Self.groupOfEditor], "Sheets.app": [Self.vendorGroup]])
            .leftovers(for: app, otherApps: [sheets])
        let shared = try #require(found.first { $0.name == Self.vendorGroup })
        #expect(!shared.selectedByDefault && shared.note == "Shared with Sheets")
        #expect(found.first { $0.name == Self.groupOfEditor }?.selectedByDefault == true)
    }

    @Test func findsByHostPreferencesAndLaunchAgentsByExactID() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        let app = try editor(in: root)
        let host = "7D8B1C2E-3F4A-4B5C-9D6E-0F1A2B3C4D5E"
        try library.write(bytes: 100, to: "Preferences/ByHost/com.example.Editor.\(host).plist")
        try library.write(bytes: 100, to: "Preferences/ByHost/com.example.Editor.0a1b2c3d4e5f.plist")
        try library.write(bytes: 100, to: "Preferences/ByHost/com.example.Editor.canary.plist")
        try library.write(bytes: 100, to: "Preferences/ByHost/com.example.EditorPro.\(host).plist")

        func agent(_ file: String, label: String) throws {
            let url = library.path("LaunchAgents/\(file)")
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try PropertyListSerialization.data(fromPropertyList: ["Label": label, "Program": "/bin/true"], format: .binary, options: 0)
                .write(to: url)
        }
        try agent("com.example.Editor.helper.plist", label: "com.example.Editor.helper")
        try agent("com.example.Editor.plist", label: "com.example.Editor")
        try agent("com.example.Editor.fake.plist", label: "com.other.Thing")
        try agent("com.example.EditorPro.plist", label: "com.example.EditorPro")
        try library.write(bytes: 100, to: "LaunchAgents/com.example.Editor.broken.plist")

        let names = Set(finder(library, groups: [:]).leftovers(for: app).map(\.name))
        #expect(names == ["com.example.Editor.\(host).plist", "com.example.Editor.0a1b2c3d4e5f.plist",
                          "com.example.Editor.helper.plist", "com.example.Editor.plist"])
    }

    @Test func matchesTheAppNameOnlyWhenVerifiedAndNeverPreselects() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        var app = try editor(in: root)
        app.bundleName = "Editor Pro"
        try library.write(bytes: 4_096, to: "Application Support/Editor/state.json")
        try library.write(bytes: 4_096, to: "Caches/Editor Pro/cache.db")
        try library.write(bytes: 4_096, to: "Logs/Editor/log.txt")
        let finder = finder(library, groups: [:])
        let verified = CodeSignature(kind: .developerID, isValid: true, identifier: "com.example.Editor", matchesBundleID: true)

        let found = finder.leftovers(for: app, signature: verified)
        #expect(Set(found.map { $0.url.deletingLastPathComponent().lastPathComponent + "/" + $0.name })
            == ["Application Support/Editor", "Caches/Editor Pro"])
        #expect(found.allSatisfy { !$0.selectedByDefault && $0.note == LeftoverFinder.nameMatchNote })

        #expect(finder.leftovers(for: app, signature: CodeSignature(kind: .unsigned, isValid: false)).isEmpty)
        #expect(finder.leftovers(for: app).isEmpty)
        var spoofed = verified
        spoofed.matchesBundleID = false
        #expect(finder.leftovers(for: app, signature: spoofed).isEmpty)
        // Another installed app with the same name could own the folder.
        let twin = InstalledApp(url: root.path("Apps/Twin.app"), name: "Editor", bundleID: "com.other.Editor", version: nil)
        #expect(finder.leftovers(for: app, signature: verified, otherApps: [twin]).map(\.name) == ["Editor Pro"])
    }

    @Test func caseAndGenericNamesAreNotMatched() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        let url = try fakeBundle(at: root.path("Apps/Code.app"), bundleID: "com.example.Code")
        let verified = CodeSignature(kind: .developerID, isValid: true, identifier: "com.example.Code", matchesBundleID: true)
        try library.write(bytes: 4_096, to: "Application Support/code/state.json")
        let lowercase = InstalledApp(url: url, name: "Code", bundleID: "com.example.Code", version: nil)
        #expect(finder(library, groups: [:]).leftovers(for: lowercase, signature: verified).isEmpty)

        for name in ["Microsoft", "Data", "Go", "Google", "Shared"] {
            #expect(!LeftoverFinder.isDistinctiveName(name), "\(name)")
        }
        #expect(LeftoverFinder.isDistinctiveName("Slack") && LeftoverFinder.isDistinctiveName("GitHub Desktop"))
        #expect(!LeftoverFinder.isDistinctiveName("../Slack") && !LeftoverFinder.isDistinctiveName(".hidden"))
    }
}

struct ContainerPolicyTests {
    @Test func allowsADirectContainerOnlyForSupportFiles() throws {
        let home = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url)
        try home.write(bytes: 100, to: "Library/Containers/com.example.Editor/Data/state")
        try home.write(bytes: 100, to: "Library/Group Containers/ABCDE12345.com.example.Editor/state")
        let container = home.path("Library/Containers/com.example.Editor")
        let group = home.path("Library/Group Containers/ABCDE12345.com.example.Editor")

        #expect(policy.check(container, scope: .appLeftover, reviewed: Fingerprint(url: container)) == nil)
        #expect(policy.check(group, scope: .appLeftover, reviewed: nil) == nil)
        #expect(policy.check(container, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(container, scope: .userFile, reviewed: nil) == .protectedLocation)
        #expect(policy.check(group, scope: .userFile, reviewed: nil) == .protectedLocation)

        // Never deeper, never the folders themselves, never Apple's, and other protected places stay protected.
        #expect(policy.check(container.appending(path: "Data"), scope: .appLeftover, reviewed: nil) == .protectedLocation)
        #expect(policy.check(home.path("Library/Containers"), scope: .appLeftover, reviewed: nil) != nil)
        #expect(policy.check(home.path("Library/Group Containers"), scope: .appLeftover, reviewed: nil) != nil)
        for apple in ["Library/Containers/com.apple.Notes", "Library/Group Containers/group.com.apple.notes",
                      "Library/Group Containers/243LU875E5.groups.com.apple.podcasts"] {
            try home.write(bytes: 100, to: apple + "/data")
            #expect(policy.check(home.path(apple), scope: .appLeftover, reviewed: nil) == .protectedLocation)
        }
        let mail = try home.write(bytes: 100, to: "Library/Mail/V10/mail.db")
        #expect(policy.check(mail, scope: .appLeftover, reviewed: nil) != nil)

        for path in ["Library/Application Scripts/com.example.Editor", "Library/LaunchAgents/com.example.Editor.plist",
                     "Library/Cookies/com.example.Editor.binarycookies", "Library/Preferences/ByHost/com.example.Editor.0a1b2c3d4e5f.plist"] {
            let item = try home.write(bytes: 100, to: path)
            #expect(policy.check(item, scope: .appLeftover, reviewed: nil) == nil, "\(path)")
        }
    }
}

/// Read-only look at the real apps on this Mac: prints the support files each would offer, removes nothing.
/// `DONDEP_PROBE=1 swift test --filter LeftoverProbe`
struct LeftoverProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_PROBE"] != nil))
    func printsLeftoversOfInstalledApps() {
        let apps = AppCatalog.installedApps()
        let finder = LeftoverFinder()
        for app in apps {
            let signature = CodeSignature.check(app).signature
            let start = Date.now
            let found = finder.leftovers(for: app, signature: signature, otherApps: apps.filter { $0.id != app.id })
            let elapsed = Int(Date.now.timeIntervalSince(start) * 1_000)
            print("PROBE \(app.name) [\(app.bundleID ?? "-")] \(signature.title): \(found.count) leftovers, \(elapsed) ms")
            for item in found {
                let mark = item.selectedByDefault ? "x" : " "
                print("PROBE   [\(mark)] \(item.url.abbreviatedPath) \(ByteFormat.string(item.size))\(item.note.map { " — \($0)" } ?? "")")
            }
        }
    }
}
