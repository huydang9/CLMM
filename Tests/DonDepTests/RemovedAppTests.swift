import Foundation
import Testing
@testable import DonDep

private let longAgo = Date.now.addingTimeInterval(-90 * 86_400)
private let host = "7D8B1C2E-3F4A-4B5C-9D6E-0F1A2B3C4D5E"

private extension TemporaryDirectory {
    /// A minimal bundle: `Contents/Info.plist` with the bundle ID and, when given, a name.
    @discardableResult
    func bundle(_ path: String, id: String, name: String? = nil) throws -> URL {
        var info: [String: Any] = ["CFBundleIdentifier": id]
        if let name { info["CFBundleName"] = name }
        let url = self.path(path)
        try FileManager.default.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appending(path: "Contents/Info.plist"))
        return url
    }

    func plist(_ path: String, _ contents: [String: Any]) throws {
        let url = self.path(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0).write(to: url)
    }

    /// Container metadata as containermanagerd writes it.
    func containerMetadata(_ container: String, creator: String, appBundle: String? = nil) throws {
        var metadata: [String: Any] = ["MCMMetadataCreator": creator, "MCMMetadataIdentifier": (container as NSString).lastPathComponent]
        if let appBundle {
            metadata["MCMMetadataInfo"] = ["SandboxProfileDataValidationInfo": ["Parameters": ["application_bundle": appBundle]]]
        }
        try plist("Library/\(container)/\(RemovedAppFinder.containerMetadata)", metadata)
    }

    /// Everything under ~/Library last changed long ago, folders included, as leftovers of a removed app would be.
    func ageLibrary() throws {
        let library = path("Library").path(percentEncoded: false)
        let paths = (FileManager.default.subpaths(atPath: library) ?? []).map { library + "/" + $0 }
        for path in paths.sorted(by: >) {
            try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: path)
        }
    }
}

/// Finds removed apps in `home`, with fixed app groups and LaunchServices answers instead of the real ones.
private func finder(_ home: TemporaryDirectory, running: Set<String> = [], groups: [String: [String]] = [:],
                    copies: [String: [URL]] = [:]) -> RemovedAppFinder {
    var finder = RemovedAppFinder(home: home.url, runningBundleIDs: running)
    finder.exclusions = .none
    finder.appGroups = { groups[$0.lastPathComponent] ?? [] }
    finder.registeredCopies = { copies[$0] ?? [] }
    return finder
}

private func paths(_ app: RemovedApp?) -> Set<String> {
    Set((app?.items ?? []).map { $0.url.deletingLastPathComponent().lastPathComponent + "/" + $0.name })
}

struct RemovedAppFinderTests {
    @Test func gathersTheFilesOfAnAppThatIsGoneUnderItsID() throws {
        let home = try TemporaryDirectory()
        for path in ["Caches/com.example.Gone/cache.db", "Caches/com.example.Gone.ShipIt/state", "Logs/com.example.Gone/log.txt",
                     "Application Support/com.example.Gone/data.sqlite", "Preferences/com.example.Gone.plist",
                     "Preferences/ByHost/com.example.Gone.\(host).plist", "Saved Application State/com.example.Gone.savedState/windows.plist",
                     "HTTPStorages/com.example.Gone.binarycookies", "WebKit/com.example.Gone/data", "Cookies/com.example.Gone.binarycookies",
                     "Containers/com.example.Gone/Data/state", "Containers/com.example.Gone.Share/Data/state",
                     "Group Containers/ABCDE12345.com.example.Gone/state", "Application Scripts/com.example.Gone/script",
                     // Not shaped like bundle IDs, or the wrong kind of item for their folder.
                     "Caches/Gone/cache.db", "Caches/com.example/cache.db", "Containers/0A1B2C3D-4E5F-6A7B-8C9D-0E1F2A3B4C5D/data",
                     "Containers/ABCDE12345.com.example.Gone/data", "Preferences/com.example.Gone.plist.lockfile", "Caches/com.example.File"] {
            try home.write(bytes: 4_096, to: "Library/" + path)
        }
        try home.plist("Library/LaunchAgents/com.example.Gone.helper.plist",
                       ["Label": "com.example.Gone.helper", "Program": home.path("Applications/Gone.app/Contents/MacOS/helper").path])
        try home.ageLibrary()

        let apps = finder(home).scan()
        #expect(apps.map(\.bundleID) == ["com.example.Gone"])
        let app = try #require(apps.first)
        #expect(app.name == "com.example.Gone")
        #expect(paths(app) == [
            "Caches/com.example.Gone", "Caches/com.example.Gone.ShipIt", "Logs/com.example.Gone", "Application Support/com.example.Gone",
            "Preferences/com.example.Gone.plist", "ByHost/com.example.Gone.\(host).plist", "Saved Application State/com.example.Gone.savedState",
            "HTTPStorages/com.example.Gone.binarycookies", "WebKit/com.example.Gone", "Cookies/com.example.Gone.binarycookies",
            "Containers/com.example.Gone", "Containers/com.example.Gone.Share", "Group Containers/ABCDE12345.com.example.Gone",
            "Application Scripts/com.example.Gone", "LaunchAgents/com.example.Gone.helper.plist",
        ])
        // Nothing confirms the files are unused, so nothing starts selected; folders that may hold data say so.
        #expect(app.items.allSatisfy { !$0.selectedByDefault && $0.fingerprint != nil && $0.appIDs == ["com.example.Gone"] })
        let noted = Set(app.items.filter { $0.note == RemovedAppFinder.dataNote }.map(\.name))
        #expect(noted == ["com.example.Gone", "com.example.Gone.Share", "ABCDE12345.com.example.Gone"])
        #expect(app.lastChange.map { abs($0.timeIntervalSince(longAgo)) < 1 } == true)
    }

    @Test func installedAppsTheirHelpersGroupsAndDevelopersClaimTheirFiles() throws {
        let home = try TemporaryDirectory()
        try home.bundle("Applications/Editor.app", id: "com.example.Editor")
        try home.bundle("Applications/Editor.app/Contents/PlugIns/Share.appex", id: "net.partner.EditorShare")
        try home.bundle("Applications/Vendor/Tool.app", id: "io.tool.Tool")
        let elsewhere = try home.bundle("Elsewhere/Linked.app", id: "org.linked.Linked")
        try FileManager.default.createSymbolicLink(at: home.path("Applications/Linked.app"), withDestinationURL: elsewhere)
        try home.bundle("Library/PreferencePanes/Pane.prefPane", id: "com.pane.Pane")
        for name in ["com.example.Editor", "com.example.EditorHelper", "net.partner.EditorShare", "io.tool.Tool", "org.linked.Linked",
                     "com.pane.Pane", "com.gone.App"] {
            try home.write(bytes: 4_096, to: "Library/Caches/\(name)/cache.db")
        }
        for group in ["XYZ1234567.org.shared.group", "XYZ1234567.net.another.thing", "group.com.gone.App"] {
            try home.write(bytes: 4_096, to: "Library/Group Containers/\(group)/state")
        }
        try home.ageLibrary()

        let found = finder(home, groups: ["Share.appex": ["XYZ1234567.org.shared.group"]]).scan()
        // The sibling of an installed app (same developer) and the group of an installed team stay out.
        #expect(found.map(\.bundleID) == ["com.gone.App"])
        #expect(paths(found.first) == ["Caches/com.gone.App", "Group Containers/group.com.gone.App"])
    }

    @Test func appleSharedVendorsLibrariesAndCLMMAreNeverOffered() throws {
        let home = try TemporaryDirectory()
        for name in ["com.apple.Foo", "com.google.Chrome", "com.microsoft.Word", "org.mozilla.firefox", "com.example.npm.cache",
                     "org.sparkle-project.Sparkle", "com.crashlytics.data", "io.sentry.cache", "com.huydang.DonDep"] {
            try home.write(bytes: 4_096, to: "Library/Caches/\(name)/cache.db")
        }
        for group in ["group.com.apple.notes", "group.is.workflow.shortcuts", "243LU875E5.groups.com.apple.podcasts"] {
            try home.write(bytes: 4_096, to: "Library/Group Containers/\(group)/state")
        }
        try home.ageLibrary()

        #expect(finder(home).scan().isEmpty)
        #expect(RemovedAppFinder.isShared("group.is.workflow.my.app") && RemovedAppFinder.isShared("COM.GOOGLE.Keystone"))
        #expect(!RemovedAppFinder.isShared("com.googlemaps.App") && !RemovedAppFinder.isShared("com.example.Editor"))
    }

    @Test func runningAppsAndCopiesLaunchServicesKnowClaimTheirFiles() throws {
        let home = try TemporaryDirectory()
        for name in ["com.running.App", "com.ls.App", "com.parent.App.ShipIt", "com.offline.App", "com.stale.App", "com.trash.App"] {
            try home.write(bytes: 4_096, to: "Library/Caches/\(name)/cache.db")
        }
        try home.ageLibrary()
        let somewhere = try home.bundle("Downloads/App.app", id: "com.ls.App")
        let parent = try home.bundle("Developer/Build/Parent.app", id: "com.parent.App")
        let trashed = try home.bundle(".Trash/Trashy.app", id: "com.trash.App", name: "Trashy")
        let copies: [String: [URL]] = [
            "com.ls.App": [somewhere], "com.parent.App": [parent],
            // On a disk that isn't connected right now: still installed.
            "com.offline.App": [URL(filePath: "/Volumes/Backup Disk/Offline.app")],
            // LaunchServices hasn't caught up: the app is gone.
            "com.stale.App": [home.path("Applications/Stale.app")],
            "com.trash.App": [trashed],
        ]

        let finder = finder(home, running: ["com.running.App.helper"], copies: copies)
        let found = finder.scan()
        #expect(Set(found.map(\.bundleID)) == ["com.stale.App", "com.trash.App"])
        // A copy in the Trash gives the app its name.
        #expect(found.first { $0.bundleID == "com.trash.App" }?.name == "Trashy")

        #expect(finder.isClaimedNow("com.running.App") && finder.isClaimedNow("com.ls.App") && finder.isClaimedNow("com.parent.App.ShipIt"))
        #expect(!finder.isClaimedNow("com.stale.App") && !finder.isClaimedNow("com.trash.App"))
    }

    @Test func recentChangesKeepTheWholeAppOut() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 4_096, to: "Library/Caches/com.busy.App/cache.db")
        try home.write(bytes: 4_096, to: "Library/Caches/com.idle.App/cache.db")
        try home.ageLibrary()
        // A preference written last week means the app, or something sharing its ID, still runs somewhere.
        try home.write(bytes: 4_096, to: "Library/Preferences/com.busy.App.plist", modified: .now.addingTimeInterval(-7 * 86_400))
        // A new file deep inside an old folder counts too.
        try home.write(bytes: 4_096, to: "Library/Application Support/com.deep.App/old.db", modified: longAgo)
        try home.write(bytes: 4_096, to: "Library/Application Support/com.deep.App/Sub/new.db")
        try FileManager.default.setAttributes([.modificationDate: longAgo],
                                              ofItemAtPath: home.path("Library/Application Support/com.deep.App").path)

        #expect(finder(home).scan().map(\.bundleID) == ["com.idle.App"])
    }

    @Test func launchJobsWhoseProgramIsThereCountAsInstalled() throws {
        let home = try TemporaryDirectory()
        let program = try home.write(bytes: 10, to: "Tools/agent")
        try home.plist("Library/LaunchAgents/com.present.Agent.plist", ["Label": "com.present.Agent", "Program": program.path])
        try home.plist("Library/LaunchAgents/com.gone.Agent.plist", ["Label": "com.gone.Agent", "Program": home.path("Tools/missing").path])
        // The label isn't the file name: kept, and both names count as installed.
        try home.plist("Library/LaunchAgents/com.odd.Agent.plist", ["Label": "com.other.Agent", "Program": home.path("Tools/missing").path])
        try home.plist("System/LaunchDaemons/com.daemon.Tool.plist",
                       ["Label": "com.daemon.Tool", "AssociatedBundleIdentifiers": ["com.associated.App"]])
        for name in ["com.present.Agent", "com.gone.Agent", "com.odd.Agent", "com.other.Agent", "com.daemon.Tool", "com.associated.App"] {
            try home.write(bytes: 4_096, to: "Library/Caches/\(name)/cache.db")
        }
        try home.ageLibrary()
        var finder = finder(home)
        finder.launchFolders = [home.path("System/LaunchDaemons")]

        let found = finder.scan()
        #expect(found.map(\.bundleID) == ["com.gone.Agent"])
        #expect(paths(found.first) == ["Caches/com.gone.Agent", "LaunchAgents/com.gone.Agent.plist"])
    }

    @Test func containerMetadataNamesTheAppAndRevealsOwners() throws {
        let home = try TemporaryDirectory()
        let present = try home.bundle("Elsewhere/Present.app", id: "com.meta.Present")
        try home.containerMetadata("Containers/com.meta.Present", creator: "com.apple.appstoreagent", appBundle: present.path)
        try home.containerMetadata("Containers/com.meta.Gone", creator: "com.apple.appstoreagent",
                                   appBundle: home.path("Applications/Gone Meta.app").path)
        try home.containerMetadata("Containers/com.meta.Gone.Widget", creator: "com.apple.pluginkit.pkd",
                                   appBundle: home.path("Applications/Gone Meta.app/Contents/PlugIns/Widget.appex").path)
        // Made by one of Apple's apps although not named like Apple's, and made by File Provider for a removed app.
        try home.containerMetadata("Group Containers/group.org.applemade.thing", creator: "com.apple.siriactionsd")
        try home.containerMetadata("Group Containers/ABCDE12345.org.provider.Drive", creator: "com.apple.fileproviderd")
        try home.ageLibrary()

        let found = finder(home).scan()
        #expect(Set(found.map(\.bundleID)) == ["com.meta.Gone", "org.provider.Drive"])
        let gone = try #require(found.first { $0.bundleID == "com.meta.Gone" })
        #expect(gone.name == "Gone Meta" && paths(gone) == ["Containers/com.meta.Gone", "Containers/com.meta.Gone.Widget"])
    }

    @Test func ignoredItemsAreLeftOut() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 4_096, to: "Library/Caches/com.example.Gone/cache.db")
        try home.write(bytes: 4_096, to: "Library/Application Support/com.example.Gone/keep/notes.txt")
        try home.write(bytes: 4_096, to: "Library/Logs/com.example.Gone/repo/.git/HEAD")
        try home.ageLibrary()
        var finder = finder(home)
        finder.exclusions = Exclusions([home.path("Library/Application Support/com.example.Gone/keep").path(percentEncoded: false)])

        #expect(paths(finder.scan().first) == ["Caches/com.example.Gone"])
    }

    @Test func namesAreParsedConservatively() {
        #expect(RemovedAppFinder.isBundleIDShaped("com.example.App") && RemovedAppFinder.isBundleIDShaped("io.example.notes-desktop"))
        for name in ["com.example", "Example", "ABCDE12345.com.example.App", "com..example.App", ".com.example.App", "com.example.App.",
                     "1password.com.App", "com.example.App/..", "com.exämple.App", "c.example.App"] {
            #expect(!RemovedAppFinder.isBundleIDShaped(name), "\(name)")
        }
        let teamGroup = RemovedAppFinder.parseGroup("ABCDE12345.com.example.App")
        #expect(teamGroup?.team == "ABCDE12345" && teamGroup?.bundleID == "com.example.App")
        let plainGroup = RemovedAppFinder.parseGroup("group.com.example.App")
        #expect(plainGroup != nil && plainGroup?.team == nil && plainGroup?.bundleID == "com.example.App")
        #expect(RemovedAppFinder.parseGroup("com.example.App") == nil && RemovedAppFinder.parseGroup("abcde12345.com.example.App") == nil)
        #expect(RemovedAppFinder.byHostBundleID("com.example.App.\(host).plist") == "com.example.App")
        #expect(RemovedAppFinder.byHostBundleID("com.example.App.0a1b2c3d4e5f.plist") == "com.example.App")
        #expect(RemovedAppFinder.byHostBundleID("com.example.App.canary.plist") == nil)
        #expect(RemovedAppFinder.vendor(of: "com.example.App.Helper") == "com.example")
    }
}

struct RemovedAppRemovalTests {
    /// Moves items into `.Trash` inside the temporary home, never the real Trash.
    private func fakeTrash(in home: TemporaryDirectory) throws -> @Sendable (URL) throws -> URL? {
        let trash = home.path(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return { url in
            let destination = trash.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
    }

    @Test func removalAllowsExactlyTheReviewedFilesAndTheAppsOwnContainers() throws {
        let home = try TemporaryDirectory()
        for path in ["Caches/com.example.Gone/cache.db", "Containers/com.example.Gone/Data/state",
                     "Group Containers/ABCDE12345.com.example.Gone/state", "Preferences/com.example.Gone.plist"] {
            try home.write(bytes: 4_096, to: "Library/" + path)
        }
        try home.plist("Library/LaunchAgents/com.example.Gone.plist", ["Label": "com.example.Gone", "Program": home.path("Gone/agent").path])
        try home.ageLibrary()
        let app = try #require(finder(home).scan().first)
        #expect(app.items.count == 5)

        let policy = RemovalPolicy(home: home.url)
        for item in app.items {
            #expect(policy.check(item.url, scope: .appLeftover, reviewed: item.fingerprint) == nil, "\(item.url.path)")
        }
        // Inside a container, or the containers folder itself, stays protected.
        let inside = home.path("Library/Containers/com.example.Gone/Data")
        #expect(policy.check(inside, scope: .appLeftover, reviewed: nil) == .protectedLocation)
        #expect(policy.check(home.path("Library/Containers"), scope: .appLeftover, reviewed: nil) != nil)

        // Only what was reviewed can be removed, and only to the Trash.
        let plan = CleanupPlan(requests: app.items.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .appLeftover)
        #expect(plan.refusal(for: [inside]) == .notReviewed)
        #expect(plan.refusal(for: app.items.map(\.url)) == nil)
        let outcome = Cleaner.remove(plan.requests(for: app.items.map(\.url)), scope: .appLeftover, permanently: false,
                                     policy: policy, moveToTrash: try fakeTrash(in: home))
        #expect(outcome.failures.isEmpty && outcome.removed.count == 5)
        #expect(FileManager.default.fileExists(atPath: home.path("Library/Containers").path))
    }

    @Test func aChangeAfterTheScanIsRefused() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 4_096, to: "Library/Preferences/com.example.Gone.plist")
        try home.ageLibrary()
        let item = try #require(finder(home).scan().first?.items.first)
        try home.write(bytes: 8_192, to: "Library/Preferences/com.example.Gone.plist")
        #expect(RemovalPolicy(home: home.url).check(item.url, scope: .appLeftover, reviewed: item.fingerprint) == .changedSinceReview)
    }
}
