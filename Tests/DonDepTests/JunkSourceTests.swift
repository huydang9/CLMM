import Darwin
import Foundation
import Testing
@testable import DonDep

private let monthAgo = Date.now.addingTimeInterval(-30 * 86_400)

/// Sets the modification date of folders, which creating files inside them has just moved to now.
private func age(_ urls: URL...) throws {
    for url in urls { try FileManager.default.setAttributes([.modificationDate: monthAgo], ofItemAtPath: url.path) }
}

/// Binds a Unix socket named `name` in `folder` and returns it, to be closed by the caller. `sun_path` holds only 104
/// bytes, less than a test folder's path, so it binds through a short symbolic link to the folder in /private/tmp,
/// removed right after (the socket itself stays in `folder`).
private func bindSocket(in folder: URL, named name: String) throws -> Int32 {
    let link = "/private/tmp/dondep-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: folder.path)
    defer { unlink(link) }
    let socketFD = socket(AF_UNIX, SOCK_STREAM, 0)
    #expect(socketFD >= 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    let path = Array("\(link)/\(name)".utf8)
    #expect(path.count < MemoryLayout.size(ofValue: address.sun_path))
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
        for (index, byte) in path.enumerated() { buffer[index] = byte }
    }
    let result = withUnsafePointer(to: &address) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
    #expect(result == 0, "bind: \(errno)")
    return socketFD
}

private func allItems(_ categories: [JunkCategory]) -> [JunkItem] { categories.flatMap(\.items) }

/// No path is listed twice, and no item lies inside another, so nothing is counted or removed twice.
private func expectNoOverlap(_ categories: [JunkCategory]) {
    let paths = allItems(categories).map { CleanupPlan.canonicalPath($0.url) }
    #expect(Set(paths).count == paths.count)
    for path in paths {
        #expect(!paths.contains { path.isStrictDescendant(of: $0) }, "\(path) is inside another item")
    }
}

struct BrowserCacheTests {
    @Test func splitsSharedVendorFoldersAndFindsProfileCaches() async throws {
        let home = try TemporaryDirectory()
        let caches = "Library/Caches", support = "Library/Application Support"
        for path in ["\(caches)/Google/Chrome/Default/Cache/data_1", "\(caches)/Google/Chrome-headless/bin",
                     "\(caches)/Firefox/Profiles/abc.default/cache2/entries/E1", "\(caches)/Firefox/Profiles/abc.default/startupCache/s",
                     "\(caches)/Microsoft Edge/Default/Cache/d", "\(caches)/com.vendor.Old/c", "\(caches)/com.apple.Safari/x",
                     "\(support)/Google/Chrome/Default/Code Cache/js/f", "\(support)/Google/Chrome/Profile 2/GPUCache/data_0",
                     "\(support)/Google/Chrome/Default/Service Worker/CacheStorage/h/f", "\(support)/Google/Chrome/Default/Cookies",
                     "\(support)/Google/Chrome/Guest Profile/Code Cache/f", "\(support)/Google/Chrome/Default/Service Worker/ScriptCache/s"] {
            try home.write(bytes: 10_000, to: path, modified: monthAgo)
        }

        let categories = await JunkScanner(home: home.url, runningBundleIDs: ["com.google.Chrome.helper"]).scan()

        expectNoOverlap(categories)
        let browsers = try #require(categories.first { $0.kind == .browserCaches })
        #expect(Set(browsers.items.map(\.name)) == ["Chrome", "cache2", "Microsoft Edge", "Code Cache", "GPUCache", "CacheStorage"])
        for name in ["Chrome", "Code Cache", "GPUCache", "CacheStorage"] {
            #expect(browsers.items.first { $0.name == name }?.note == "App is running", "\(name)")
        }
        #expect(browsers.items.first { $0.name == "cache2" }?.selectedByDefault == true)
        #expect(browsers.items.first { $0.name == "cache2" }?.appIDs == ["org.mozilla.firefox"])
        #expect(browsers.items.first { $0.name == "Microsoft Edge" }?.selectedByDefault == true)

        // Next to the split-off caches: held as shared in a vendor folder, and checked against the browser otherwise.
        let caches2 = try #require(categories.first { $0.kind == .userCaches })
        #expect(Set(caches2.items.map(\.name)) == ["Chrome-headless", "startupCache", "com.vendor.Old", "com.apple.Safari"])
        #expect(caches2.items.first { $0.name == "Chrome-headless" }?.note == "Shared by several apps")
        #expect(caches2.items.first { $0.name == "startupCache" }?.appIDs == ["org.mozilla.firefox"])
        #expect(caches2.items.first { $0.name == "com.apple.Safari" }?.note == "Used by macOS")

        let quiet = await JunkScanner(home: home.url, runningBundleIDs: ["org.mozilla.firefox"]).scan()
        #expect(allItems(quiet).first { $0.name == "startupCache" }?.note == "App is running")
        #expect(allItems(quiet).first { $0.name == "Code Cache" }?.selectedByDefault == true)
    }

    @Test func removalReachesOnlyProfileCacheFolders() throws {
        let home = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url)
        let chrome = "Library/Application Support/Google/Chrome"
        for path in ["Default/Code Cache/js/f", "Profile 12/GPUCache/d", "Default/Service Worker/CacheStorage/h/f", "Default/Cookies",
                     "Guest Profile/Code Cache/f", "Default/Service Worker/ScriptCache/s"] {
            try home.write(bytes: 100, to: "\(chrome)/\(path)", modified: monthAgo)
        }
        try home.write(bytes: 100, to: "Library/Application Support/com.operasoftware.Opera/Code Cache/f")
        try home.write(bytes: 100, to: "Library/Application Support/Other/Default/Code Cache/f")

        for allowed in ["Default/Code Cache", "Profile 12/GPUCache", "Default/Service Worker/CacheStorage"] {
            #expect(policy.check(home.path("\(chrome)/\(allowed)"), scope: .junk, reviewed: nil) == nil, "\(allowed)")
        }
        #expect(policy.check(home.path("Library/Application Support/com.operasoftware.Opera/Code Cache"), scope: .junk, reviewed: nil) == nil)
        for refused in ["\(chrome)/Default/Cookies", "\(chrome)/Default", "\(chrome)/Guest Profile/Code Cache",
                        "\(chrome)/Default/Service Worker/ScriptCache", "Library/Application Support/Other/Default/Code Cache"] {
            #expect(policy.check(home.path(refused), scope: .junk, reviewed: nil) == .outsideAllowedFolders, "\(refused)")
        }
        // Only the Trash may be deleted permanently.
        #expect(policy.check(home.path("\(chrome)/Default/Code Cache"), scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
    }

    @Test func recognisesChromiumProfileNames() {
        #expect(Browser.isProfileName("Default"))
        #expect(Browser.isProfileName("Profile 1"))
        #expect(Browser.isProfileName("Profile 23"))
        #expect(!Browser.isProfileName("Profile "))
        #expect(!Browser.isProfileName("Profile X"))
        #expect(!Browser.isProfileName("Guest Profile"))
        #expect(!Browser.isProfileName("System Profile"))
    }
}

struct ElectronAndAIToolTests {
    /// A minimal Electron app bundle in `folder` of `home`.
    private func installElectronApp(_ name: String, bundleID: String, bundleName: String? = nil, in home: TemporaryDirectory,
                                    folder: String = "Applications") throws {
        let app = "\(folder)/\(name).app/Contents"
        try home.write(bytes: 10, to: "\(app)/Frameworks/Electron Framework.framework/Versions/A/Electron Framework")
        let info: NSDictionary = ["CFBundleIdentifier": bundleID, "CFBundleName": bundleName ?? name]
        try info.write(to: home.path("\(app)/Info.plist"))
    }

    @Test func findsElectronCachesByTheAppsNamesAndHoldsThemWhileItRuns() async throws {
        let home = try TemporaryDirectory()
        let support = "Library/Application Support"
        try installElectronApp("Slack", bundleID: "com.tinyspeck.slackmacgap", in: home)
        // Discord names its folder in lowercase; Visual Studio Code uses its bundle name, Code.
        try installElectronApp("Discord", bundleID: "com.hnc.Discord", in: home)
        try installElectronApp("Visual Studio Code", bundleID: "com.microsoft.VSCode", bundleName: "Code", in: home, folder: "Applications/Dev")
        for path in ["Slack/Cache/Cache_Data/f", "Slack/Code Cache/js/f", "Slack/Service Worker/CacheStorage/h/f",
                     "Slack/Service Worker/ScriptCache/s", "Slack/Local Storage/leveldb/l", "discord/GPUCache/d",
                     "Code/Cache/f", "Code/User/settings.json", "NotElectron/Cache/f"] {
            try home.write(bytes: 10_000, to: "\(support)/\(path)", modified: monthAgo)
        }

        let categories = await JunkScanner(home: home.url, runningBundleIDs: ["com.hnc.discord.helper"]).scan()

        expectNoOverlap(categories)
        let caches = try #require(categories.first { $0.kind == .browserCaches })
        #expect(Set(caches.items.map { $0.url.path(percentEncoded: false).replacingOccurrences(of: home.path(support).path(percentEncoded: false), with: "") })
                == ["/Slack/Cache", "/Slack/Code Cache", "/Slack/Service Worker/CacheStorage", "/discord/GPUCache", "/Code/Cache"])
        #expect(caches.items.first { $0.url.path.hasSuffix("discord/GPUCache") }?.note == "App is running")
        #expect(caches.items.first { $0.url.path.hasSuffix("Slack/Cache") }?.selectedByDefault == true)
        #expect(caches.items.first { $0.url.path.hasSuffix("Code/Cache") }?.appIDs == ["com.microsoft.VSCode"])

        // Each is allowed exactly, nothing else in the app's folder.
        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(caches.items.map { CleanupPlan.canonicalPath($0.url) })
        #expect(policy.check(home.path("\(support)/Slack/Code Cache"), scope: .junk, reviewed: nil) == nil)
        #expect(policy.check(home.path("\(support)/Slack/Local Storage"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(home.path("\(support)/Code/User"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
    }

    @Test func offersOldClaudeVersionsButNeverTheActiveOne() async throws {
        let home = try TemporaryDirectory()
        let versions = ".local/share/claude/versions"
        for version in ["2.1.300", "2.1.305", "2.1.306"] { try home.write(bytes: 50_000, to: "\(versions)/\(version)", modified: monthAgo) }
        try FileManager.default.createDirectory(at: home.path(".local/bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.path(".local/bin/claude").path,
                                                   withDestinationPath: home.path("\(versions)/2.1.306").path)
        for path in [".claude/shell-snapshots/s.sh", ".claude/cache/c", ".claude/projects/p/session.jsonl", ".codex/tmp/t",
                     ".codex/sessions/s.jsonl", ".gemini/antigravity-browser-profile/Default/Code Cache/f", ".cache/opencode/c"] {
            try home.write(bytes: 10_000, to: path, modified: monthAgo)
        }

        // An older version a process still runs is held back, like the files of a running tool.
        let categories = await JunkScanner(home: home.url, runningTools: ["2.1.305", "codex"]).scan()

        expectNoOverlap(categories)
        let ai = try #require(categories.first { $0.kind == .aiTools })
        #expect(Set(ai.items.map(\.name)) == ["2.1.300", "2.1.305", "s.sh", "cache", "tmp", "Code Cache", "opencode"])
        #expect(ai.items.first { $0.name == "2.1.300" }?.selectedByDefault == true)
        #expect(ai.items.first { $0.name == "2.1.305" }?.note == "2.1.305 is running")
        #expect(ai.items.first { $0.name == "tmp" }?.note == "codex is running")
        // Claude Code's cache is fetched again when needed, so it isn't held while claude runs; a shell snapshot a
        // running session may have made isn't junk at all, one left from an ended session is.
        #expect(ai.items.first { $0.name == "cache" }?.tools == [])
        #expect(ai.items.first { $0.name == "s.sh" }?.tools == [])
        var whileRunning = JunkScanner(home: home.url, runningTools: ["claude"])
        // The files above are dated a month back (which dates their creation back too): a session running since
        // before then may have made the snapshot.
        whileRunning.oldestStart = { $0 == "claude" ? Date.now.addingTimeInterval(-90 * 86_400) : nil }
        let held = try #require(await whileRunning.scan().first { $0.kind == .aiTools })
        #expect(!held.items.contains { $0.name == "s.sh" })
        #expect(held.items.first { $0.name == "cache" }?.note == nil)
        whileRunning.oldestStart = { $0 == "claude" ? Date.now.addingTimeInterval(3600) : nil }
        let ended = try #require(await whileRunning.scan().first { $0.kind == .aiTools })
        #expect(ended.items.first { $0.name == "s.sh" }?.tools == [])

        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(ai.items.map { CleanupPlan.canonicalPath($0.url) })
        #expect(policy.check(home.path("\(versions)/2.1.300"), scope: .junk, reviewed: nil) == nil)
        #expect(policy.check(home.path("\(versions)/2.1.306"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(home.path(".claude/projects"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)

        // Without a link to the version in use, no version is offered.
        try FileManager.default.removeItem(at: home.path(".local/bin/claude"))
        let unlinked = await JunkScanner(home: home.url).scan()
        #expect(!allItems(unlinked).contains { $0.name.hasPrefix("2.1.") })
    }

    @Test func xcodeModuleCachesAreListedButHeld() async throws {
        let home = try TemporaryDirectory()
        let xcode = "Library/Developer/Xcode"
        for path in ["DerivedData/App-abc/Build/b", "DerivedData/ModuleCache.noindex/m", "watchOS DeviceSupport/11.0/s",
                     "DocumentationCache/v1/d"] {
            try home.write(bytes: 10_000, to: "\(xcode)/\(path)", modified: monthAgo)
        }
        let items = allItems(await JunkScanner(home: home.url).scan())
        #expect(items.first { $0.name == "App-abc" }?.selectedByDefault == true)
        #expect(items.first { $0.name == "ModuleCache.noindex" }?.note == "Shared by all projects")
        #expect(items.first { $0.name == "11.0" }?.selectedByDefault == true)
        #expect(items.first { $0.name == "v1" }?.selectedByDefault == true)
    }
}

struct TemporaryFolderTests {
    @Test func offersOnlyIdleItemsNothingIsUsing() async throws {
        let home = try TemporaryDirectory()
        let temporary = try TemporaryDirectory()
        try temporary.write(bytes: 10_000, to: "old.log", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "fresh.dat")
        try temporary.write(bytes: 10_000, to: "Old Folder/a/b.bin", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "Touched Folder/b.bin", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "com.apple.thing/x", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "com.vendor.Running/x", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "com.vendor.Running.k3Xq9/x", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "com.vendor.RunningOther/x", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "Holder/sub/x", modified: monthAgo)
        try temporary.write(bytes: 10_000, to: "Open Folder/held.bin", modified: monthAgo)
        let holder = try bindSocket(in: temporary.path("Holder/sub"), named: "s.sock")
        defer { close(holder) }
        #expect(mkfifo(temporary.path("pipe").path, 0o600) == 0)
        let held = try FileHandle(forReadingFrom: temporary.path("Open Folder/held.bin"))
        defer { try? held.close() }
        try age(temporary.path("Old Folder"), temporary.path("Old Folder/a"), temporary.path("com.apple.thing"),
                temporary.path("com.vendor.Running"), temporary.path("com.vendor.Running.k3Xq9"), temporary.path("com.vendor.RunningOther"),
                temporary.path("Holder"), temporary.path("Holder/sub"), temporary.path("Holder/sub/s.sock"), temporary.path("Open Folder"))

        var scanner = JunkScanner(home: home.url, runningBundleIDs: ["com.vendor.running"])
        #expect(scanner.temporaryFolder == nil)
        scanner.temporaryFolder = temporary.url
        let categories = await scanner.scan()

        let items = try #require(categories.first { $0.kind == .temporaryFiles }).items
        #expect(Set(items.map(\.name)) == ["old.log", "Old Folder", "com.vendor.RunningOther"])
        #expect(items.allSatisfy { $0.selectedByDefault && $0.fingerprint != nil })
    }

    @Test func listsOwnItemsInTheSharedFolderAndClaudeCodesProjectsOneByOne() async throws {
        let home = try TemporaryDirectory()
        let shared = try TemporaryDirectory()
        let claude = JunkScanner.claudeCodeTemporaryFolder
        try shared.write(bytes: 10_000, to: "old.bin", modified: monthAgo)
        try shared.write(bytes: 10_000, to: "fresh.bin")
        try shared.write(bytes: 10_000, to: "\(claude)/-Users-me-old-project/session/tasks/a.output", modified: monthAgo)
        try shared.write(bytes: 10_000, to: "\(claude)/-Users-me-current/session/scratchpad/b.png")
        try age(shared.path("\(claude)/-Users-me-old-project"), shared.path("\(claude)/-Users-me-old-project/session"),
                shared.path("\(claude)/-Users-me-old-project/session/tasks"))

        var scanner = JunkScanner(home: home.url)
        #expect(scanner.sharedTemporaryFolder == nil)
        scanner.sharedTemporaryFolder = shared.url
        let items = try #require(await scanner.scan().first { $0.kind == .temporaryFiles }).items
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["old.bin", "fresh.bin", "-Users-me-old-project", "-Users-me-current"])
        // Recent items in the shared folder are listed, held back.
        #expect(byName["old.bin"]?.selectedByDefault == true)
        #expect(byName["fresh.bin"]?.note == "Used in the last 7 days")
        #expect(byName["-Users-me-old-project"]?.selectedByDefault == true)
        #expect(byName["-Users-me-old-project"]?.owner == "Claude Code")
        #expect(byName["-Users-me-current"]?.selectedByDefault == false)

        let policy = RemovalPolicy(home: home.url, sharedTemporaryFolder: shared.url)
        let old = shared.path("old.bin")
        #expect(policy.check(old, scope: .junk, reviewed: Fingerprint(url: old)) == nil)
        #expect(policy.check(old, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        #expect(RemovalPolicy(home: home.url).check(old, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
    }

    @Test func splitsClaudeCodesProjectsIntoSessions() async throws {
        let home = try TemporaryDirectory()
        let shared = try TemporaryDirectory()
        let claude = JunkScanner.claudeCodeTemporaryFolder
        let old = UUID().uuidString, active = UUID().uuidString
        try shared.write(bytes: 10_000, to: "\(claude)/-Users-me-app/\(old)/scratchpad/logo.png", modified: monthAgo)
        try shared.write(bytes: 10_000, to: "\(claude)/-Users-me-app/\(active)/tasks/a.output")
        try age(shared.path("\(claude)/-Users-me-app/\(old)"), shared.path("\(claude)/-Users-me-app/\(old)/scratchpad"))
        try home.write(bytes: 300, to: ".claude/projects/-Users-me-app/\(old).jsonl", modified: monthAgo,
                       text: #"{"type":"user","message":{"content":"<command-name>/clear</command-name>"}}"# + "\n"
                           + #"{"type":"user","message":{"content":[{"type":"text","text":"Make the logo bigger\nplease"}]}}"#)

        var scanner = JunkScanner(home: home.url)
        scanner.sharedTemporaryFolder = shared.url
        let items = try #require(await scanner.scan().first { $0.kind == .temporaryFiles }).items
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        #expect(Set(byName.keys) == [old, active])
        // The old session goes; the active one is held back without holding back the other.
        #expect(byName[old]?.selectedByDefault == true)
        #expect(byName[active]?.selectedByDefault == false)
        #expect(byName[old]?.displayName == "Make the logo bigger")
        #expect(byName[old]?.owner?.hasPrefix("Claude Code") == true)
    }

    @Test func socketGuardLooksTwoLevelsDown() throws {
        let folder = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: folder.path("one/two/three"), withIntermediateDirectories: true)
        try folder.write(bytes: 10, to: "plain/file")
        let top = try bindSocket(in: folder.path("one"), named: "top.sock")
        defer { close(top) }
        #expect(JunkRules.holdsLiveSocket(folder.path("one/top.sock").path))
        #expect(JunkRules.holdsLiveSocket(folder.path("one").path))
        #expect(JunkRules.holdsLiveSocket(folder.url.path))
        #expect(!JunkRules.holdsLiveSocket(folder.path("plain").path))
        #expect(!JunkRules.holdsLiveSocket(folder.path("plain/file").path))

        let level3 = try bindSocket(in: folder.path("one/two/three"), named: "deep.sock")
        defer { close(level3) }
        #expect(!JunkRules.holdsLiveSocket(folder.path("one/two").path, depth: 1))
        #expect(JunkRules.holdsLiveSocket(folder.path("one/two").path))

        #expect(mkfifo(folder.path("plain/fifo").path, 0o600) == 0)
        #expect(JunkRules.holdsLiveSocket(folder.path("plain").path))

        // A folder that cannot be listed fails closed.
        try FileManager.default.createDirectory(at: folder.path("locked/inner"), withIntermediateDirectories: true)
        #expect(chmod(folder.path("locked/inner").path, 0) == 0)
        defer { chmod(folder.path("locked/inner").path, 0o700) }
        #expect(JunkRules.holdsLiveSocket(folder.path("locked").path))
    }

    /// Removal refuses a cache folder holding a socket (`RemovalPolicy.Refusal.liveSocket`), so the scan never selects
    /// one: otherwise every clean skips it and it stays in the list.
    @Test func cacheHoldingSocketStartsUnselected() async throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 10_000, to: "Library/Caches/dev.tool.server/logs/server.log", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Plain/c", modified: monthAgo)
        let socket = try bindSocket(in: home.path("Library/Caches/dev.tool.server"), named: "server.sock")
        defer { close(socket) }
        // Old, so only the socket holds it back, not recent use.
        for path in ["Library/Caches/dev.tool.server/server.sock", "Library/Caches/dev.tool.server"] {
            try FileManager.default.setAttributes([.modificationDate: monthAgo], ofItemAtPath: home.path(path).path)
        }

        let categories = await JunkScanner(home: home.url).scan()
        let caches = try #require(categories.first { $0.kind == .userCaches })
        let server = try #require(caches.items.first { $0.name == "dev.tool.server" })
        #expect(!server.selectedByDefault)
        #expect(server.note == RemovalPolicy.Refusal.liveSocket.description)
        #expect(caches.items.first { $0.name == "com.vendor.Plain" }?.selectedByDefault == true)
    }

    @Test func removalAllowsOnlyTheGivenTemporaryFolder() throws {
        let home = try TemporaryDirectory()
        let temporary = try TemporaryDirectory()
        let file = try temporary.write(bytes: 4_096, to: "old.log", modified: monthAgo)
        try temporary.write(bytes: 10, to: "Holder/x")
        let socketFD = try bindSocket(in: temporary.path("Holder"), named: "s.sock")
        defer { close(socketFD) }

        let policy = RemovalPolicy(home: home.url, temporaryFolder: temporary.url)
        #expect(policy.temporaryFolder == temporary.url.path(percentEncoded: false).trimmingSuffix("/"))
        #expect(policy.check(file, scope: .junk, reviewed: Fingerprint(url: file)) == nil)
        #expect(policy.check(temporary.path("Holder"), scope: .junk, reviewed: nil) == .liveSocket)
        #expect(policy.check(temporary.path("Holder/s.sock"), scope: .junk, reviewed: nil) == .unsupportedKind)
        #expect(policy.check(temporary.url, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(file, scope: .userFile, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(file, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        // A policy for another home never reaches a temporary folder it was not given.
        #expect(RemovalPolicy(home: home.url).check(file, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
    }

    @Test func userTemporaryFolderIsTheCanonicalPerUserFolder() throws {
        // Read-only: only looks the folder up.
        let folder = try #require(FileFacts.userTemporaryFolder)
        let path = folder.path(percentEncoded: false).trimmingSuffix("/")
        #expect(path.hasPrefix("/private/var/folders/"))
        #expect(path.hasSuffix("/T"))
        #expect(FileFacts.realPath(path) == path)
    }
}

struct DeveloperCacheTests {
    @Test func listsEachNpxPackageAndHoldsTheOneRunning() async throws {
        let home = try TemporaryDirectory()
        for hash in ["0a1b2c", "3d4e5f"] {
            try home.write(bytes: 200, to: ".npm/_npx/\(hash)/package.json", modified: monthAgo)
            try home.write(bytes: 50_000, to: ".npm/_npx/\(hash)/node_modules/tool/index.js", modified: monthAgo)
        }
        // An MCP server npx started runs from its folder.
        let server = CleanupPlan.canonicalPath(home.path(".npm/_npx/3d4e5f/node_modules/.bin/figma-console-mcp"))
        let categories = await JunkScanner(home: home.url, pathsInUse: PathsInUse([server])).scan()

        expectNoOverlap(categories)
        #expect(categories.map(\.kind) == [.developerCaches])
        let items = Dictionary(uniqueKeysWithValues: try #require(categories.first).items.map { ($0.name, $0) })
        #expect(items["0a1b2c"]?.selectedByDefault == true)
        #expect(items["3d4e5f"]?.selectedByDefault == false)
        #expect(items["3d4e5f"]?.note == "Used by a running program")
    }

    @Test func listsEachCacheOnceWithToolAndVersionHolds() async throws {
        let home = try TemporaryDirectory()
        for path in [".cache/pip/http/a", "Library/Caches/pip/http-v2/b", "Library/Caches/Yarn/v6/c", "Library/Caches/CocoaPods/Pods/d",
                     "Library/Caches/go-build/00/e", "Library/Caches/go-build/README", "go/pkg/mod/cache/download/github.com/x/@v/v1.zip",
                     ".cargo/registry/cache/index.crates.io-1/foo-1.0.crate", ".cargo/registry/src/index.crates.io-1/foo-1.0/lib.rs",
                     ".gradle/wrapper/dists/gradle-8.5-bin/x", ".gradle/wrapper/dists/gradle-8.10.2-all/x",
                     ".gradle/wrapper/dists/gradle-8.10.2-bin/x", ".gradle/wrapper/dists/gradle-8.10-rc-1-bin/x"] {
            try home.write(bytes: 10_000, to: path, modified: monthAgo)
        }
        try home.write(bytes: 10_000, to: "Library/Caches/pip/selfcheck/state.json")
        // pnpm links store files into projects; only the file nothing else links to is freed.
        let linked = try home.write(bytes: 200_000, to: "Library/pnpm/store/v10/files/00/linked", modified: monthAgo)
        try FileManager.default.createDirectory(at: home.path("Projects/app/node_modules"), withIntermediateDirectories: true)
        try FileManager.default.linkItem(at: linked, to: home.path("Projects/app/node_modules/linked"))
        let own = try home.write(bytes: 40_000, to: "Library/pnpm/store/v10/files/01/own", modified: monthAgo)

        let categories = await JunkScanner(home: home.url, runningTools: ["cargo"]).scan()

        expectNoOverlap(categories)
        // pip, Yarn, CocoaPods and go-build are developer caches, not user caches as well.
        #expect(categories.map(\.kind) == [.developerCaches])
        let items = try #require(categories.first).items
        #expect(Set(items.map(\.name)) == ["http", "http-v2", "selfcheck", "v6", "Pods", "go-build", "github.com", "index.crates.io-1",
                                           "gradle-8.5-bin", "gradle-8.10.2-all", "gradle-8.10.2-bin", "gradle-8.10-rc-1-bin", "v10"])
        let byPath = Dictionary(uniqueKeysWithValues: items.map { (CleanupPlan.canonicalPath($0.url).dropFirst(home.url.path.count), $0) })
        #expect(byPath["/.cargo/registry/cache/index.crates.io-1"]?.note == "cargo is running")
        #expect(byPath["/.cargo/registry/src/index.crates.io-1"]?.note == "cargo is running")
        #expect(byPath["/Library/Caches/pip/selfcheck"]?.note == "Used in the last 24 hours")
        #expect(byPath["/.gradle/wrapper/dists/gradle-8.10.2-all"]?.note == "Newest version")
        #expect(byPath["/.gradle/wrapper/dists/gradle-8.10.2-bin"]?.note == "Newest version")
        #expect(byPath["/.gradle/wrapper/dists/gradle-8.5-bin"]?.selectedByDefault == true)
        #expect(byPath["/.gradle/wrapper/dists/gradle-8.10-rc-1-bin"]?.selectedByDefault == true)
        #expect(byPath["/Library/Caches/go-build"]?.selectedByDefault == true)

        var info = stat()
        #expect(lstat(own.path, &info) == 0)
        #expect(byPath["/Library/pnpm/store/v10"]?.size == info.allocatedSize)

        // Every item may be removed by the junk policy.
        let policy = RemovalPolicy(home: home.url)
        for item in items { #expect(policy.check(item.url, scope: .junk, reviewed: item.fingerprint) == nil, "\(item.url.path)") }
    }

    @Test func comparesGradleVersions() {
        #expect(GradleDistribution.version("gradle-8.10.2-bin") == [8, 10, 2, 1])
        #expect(GradleDistribution.version("gradle-8.10-rc-1-all") == [8, 10, 0])
        #expect(GradleDistribution.version("gradle-8") == [8, 1])
        #expect(GradleDistribution.version("gradle-x-bin") == nil)
        #expect(GradleDistribution.version("other-8.1") == nil)
        #expect(GradleDistribution.isOlder([8, 9, 1], than: [8, 10, 1]))
        #expect(GradleDistribution.isOlder([8, 10, 0], than: [8, 10, 1]))
        #expect(!GradleDistribution.isOlder([8, 10, 1], than: [8, 10, 0, 1]))
        #expect(!GradleDistribution.isOlder([8, 10, 0, 1], than: [8, 10, 1]))
    }
}

struct HomebrewTests {
    @Test func downloadsAreFilesHeldWhileBrewRuns() async throws {
        let home = try TemporaryDirectory()
        let cache = home.path("Library/Caches/Homebrew")
        let bottle = try home.write(bytes: 10_000, to: "Library/Caches/Homebrew/downloads/abc--wget--1.0.bottle.tar.gz", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/Homebrew/downloads/def--recent.tar.gz")
        try home.write(bytes: 10_000, to: "Library/Caches/Homebrew/Cask/tool--2.0.dmg", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/Homebrew/api/formula.jws.json", modified: monthAgo)
        try FileManager.default.createSymbolicLink(at: home.path("Library/Caches/Homebrew/Cask/link--1.0.dmg"), withDestinationURL: bottle)
        try FileManager.default.createSymbolicLink(at: home.path("Library/Caches/Homebrew/wget--1.0.bottle.tar.gz"), withDestinationURL: bottle)

        var scanner = JunkScanner(home: home.url)
        let cachePath = cache.path(percentEncoded: false).trimmingSuffix("/")
        scanner.homebrewCache = { cachePath }
        let categories = await scanner.scan()

        expectNoOverlap(categories)
        let downloads = try #require(categories.first { $0.kind == .developerCaches }).items
        #expect(Set(downloads.map(\.name)) == ["abc--wget--1.0.bottle.tar.gz", "def--recent.tar.gz", "tool--2.0.dmg"])
        #expect(downloads.first { $0.name == "abc--wget--1.0.bottle.tar.gz" }?.selectedByDefault == true)
        #expect(downloads.first { $0.name == "def--recent.tar.gz" }?.note == "Used in the last 24 hours")
        let rest = try #require(categories.first { $0.kind == .userCaches }).items
        #expect(rest.map(\.name) == ["api"])
        #expect(rest.first?.note == "Shared by several apps")
        #expect(RemovalPolicy(home: home.url).check(bottle, scope: .junk, reviewed: Fingerprint(url: bottle)) == nil)

        var busy = JunkScanner(home: home.url, runningTools: ["brew"])
        busy.homebrewCache = { cachePath }
        let held = await busy.scan()
        #expect(allItems(held).first { $0.name == "abc--wget--1.0.bottle.tar.gz" }?.note == "brew is running")
    }

    @Test func acceptsOnlyTheHomebrewCacheInHome() {
        let home = "/Users/me"
        #expect(Homebrew.validatedCache("/Users/me/Library/Caches/Homebrew\n", home: home) == "/Users/me/Library/Caches/Homebrew")
        #expect(Homebrew.validatedCache("/Users/me/Library/Caches/Homebrew/sub/", home: home) == "/Users/me/Library/Caches/Homebrew/sub")
        for output in ["/Users/me/Library/Caches/HomebrewX", "/opt/homebrew/Caches", "Users/me/Library/Caches/Homebrew",
                       "/Users/me/Library/Caches/Homebrew/../../../Documents", "/Users/me/Library/Caches/Homebrew//x",
                       "/Users/me/Library/Caches/Homebrew\n/Users/me", "", " /Users/me/Library/Caches/Homebrew",
                       "/Users/other/Library/Caches/Homebrew"] {
            #expect(Homebrew.validatedCache(output, home: home) == nil, "\(output)")
        }
    }

    @Test func runsProgramsWithoutAShellAndStopsSlowOnes() {
        #expect(Homebrew.run("/bin/echo", ["$HOME", "a b"], timeout: 5) == "$HOME a b\n")
        let start = Date.now
        #expect(Homebrew.run("/bin/sleep", ["5"], timeout: 0.3) == nil)
        #expect(Date.now.timeIntervalSince(start) < 3)
        #expect(Homebrew.run("/usr/bin/false", [], timeout: 5) == nil)
        #expect(Homebrew.run("/nonexistent/brew", [], timeout: 5) == nil)
    }
}

struct RunningToolTests {
    @Test func readsCommandLinesAndNames() {
        var buffer: [UInt8] = [3, 0, 0, 0]
        for text in ["/bin/bash", "", "", "bash", "-p", "/opt/homebrew/Library/Homebrew/brew.sh", "HOME=/Users/me"] {
            buffer += Array(text.utf8) + [0]
        }
        #expect(RunningTools.commandLine(buffer[...]) == ["/bin/bash", "bash", "-p", "/opt/homebrew/Library/Homebrew/brew.sh"])
        #expect(RunningTools.commandLine([1, 0][...]) == [])

        #expect(RunningTools.nameTokens("/opt/homebrew/Library/Homebrew/brew.rb").contains("brew"))
        #expect(RunningTools.nameTokens("/usr/local/lib/node_modules/pnpm/bin/pnpm.cjs").contains("pnpm"))
        #expect(RunningTools.nameTokens("org.gradle.launcher.daemon.bootstrap.GradleDaemon").contains("gradledaemon"))
        #expect(RunningTools.nameTokens("/Users/me/.cargo/bin/cargo") == ["cargo"])
        #expect(!RunningTools.nameTokens("main.go").contains("go"))
        #expect(RunningTools.nameTokens("-p").isEmpty)
    }

    @Test func seesThisProcess() throws {
        // Read-only: lists the names of this user's running processes.
        let own = try #require(ProcessInfo.processInfo.arguments.first?.split(separator: "/").last).lowercased()
        #expect(RunningTools.commandNames().contains(own))
    }

    @Test func holdsItemsWhileTheirToolRuns() {
        #expect(JunkRules.inUseReason(name: "v6", tools: ["yarn"], runningBundleIDs: [], runningTools: ["yarn"]) == "yarn is running")
        #expect(JunkRules.inUseReason(name: "dists", tools: ["gradle", "GradleDaemon"], runningBundleIDs: [],
                                      runningTools: ["gradledaemon"]) == "gradle is running")
        #expect(JunkRules.inUseReason(name: "Chrome", appIDs: ["com.google.Chrome"], runningBundleIDs: ["com.google.chrome"]) == "App is running")
        #expect(JunkRules.inUseReason(name: "v6", tools: ["yarn"], runningBundleIDs: [], runningTools: ["node"]) == nil)
    }
}

struct GitFileTests {
    @Test func aGitFileMarksARepositoryLikeAGitFolder() async throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 10_000, to: "Library/Caches/Tool/worktree/.git", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/Tool/worktree/main.swift", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/Linked/.git", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Old/c", modified: monthAgo)

        #expect(FileSize.measure(home.path("Library/Caches/Tool")).containsGitRepository)
        #expect(FileSize.measure(home.path("Library/Caches/Linked/.git")).containsGitRepository)
        let categories = await JunkScanner(home: home.url).scan()
        #expect(allItems(categories).map(\.name) == ["com.vendor.Old"])

        let policy = RemovalPolicy(home: home.url)
        #expect(policy.check(home.path("Library/Caches/Linked"), scope: .junk, reviewed: nil) == .gitRepository)
        #expect(policy.check(home.path("Library/Caches/com.vendor.Old"), scope: .junk, reviewed: nil) == nil)
    }
}

struct ContainerCacheTests {
    private let containers = "Library/Containers"
    private let telegram = "Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram"
    private let desktop = "Library/Application Support/Telegram Desktop/tdata"

    /// A minimal app bundle in ~/Applications of `home`.
    private func installApp(_ name: String, bundleID: String, in home: TemporaryDirectory) throws {
        try FileManager.default.createDirectory(at: home.path("Applications/\(name).app/Contents/MacOS"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": bundleID, "CFBundleName": name, "CFBundlePackageType": "APPL"]
        try info.write(to: home.path("Applications/\(name).app/Contents/Info.plist"))
    }

    private func caches(_ container: String) -> String { "\(containers)/\(container)/Data/Library/Caches" }

    /// The path of `url` inside `home`, starting with "/".
    private func relative(_ url: URL, _ home: TemporaryDirectory) -> String {
        String(CleanupPlan.canonicalPath(url).dropFirst(CleanupPlan.canonicalPath(home.url).count))
    }

    /// Container caches of every shape, Telegram's media caches, and what must never be listed: Apple's containers, the
    /// rest of a container, and anything reached through the links a container's Data holds into the home folder.
    private func makeHome() throws -> TemporaryDirectory {
        let home = try TemporaryDirectory()
        try installApp("Reader", bundleID: "com.vendor.Reader", in: home)
        for path in ["\(caches("com.vendor.Reader"))/com.vendor.Reader/Cache.db", "\(caches("com.vendor.Reader"))/Google/g",
                     "\(caches("com.vendor.Reader.ShareExtension"))/ext/e", "\(caches("ABCDE12345.com.vendor.Helper"))/h/x",
                     "\(caches("com.gone.App"))/c/x", "\(caches("com.apple.Safari"))/s/x",
                     "\(caches("ABCDE12345.com.apple.notes"))/n/x",
                     "\(containers)/com.vendor.Reader/Data/Library/Application Support/db/x", "\(containers)/com.vendor.Reader/Data/Documents/doc",
                     "\(telegram)/appstore/account-123/postbox/media/f", "\(telegram)/account-456/postbox/media/f",
                     "\(telegram)/appstore/account-123/postbox/db/db.sqlite", "\(telegram)/accounts-metadata/media/m",
                     "\(desktop)/user_data/cache/c", "\(desktop)/user_data#2/media_cache/m", "\(desktop)/key_datas",
                     "\(containers)/org.telegram.desktop/Data/Library/Application Support/Telegram Desktop/tdata/user_data/media_cache/m",
                     "Desktop/notes.txt", "Downloads/setup.dmg", "Pictures/Library/Caches/p/x", "Documents/report.pdf"] {
            try home.write(bytes: 10_000, to: path, modified: monthAgo)
        }
        try home.write(bytes: 10_000, to: "\(caches("com.vendor.Reader"))/Fresh/x")
        try home.write(bytes: 10_000, to: "\(telegram)/appstore/account-123/postbox/media/new")
        // Containers link to the real home folders; a link may also stand in for Data, its Caches or a cache in it.
        let fileManager = FileManager.default
        try fileManager.createSymbolicLink(at: home.path("\(containers)/com.vendor.Reader/Data/Desktop"), withDestinationURL: home.path("Desktop"))
        try fileManager.createSymbolicLink(at: home.path("\(caches("com.vendor.Reader"))/Downloads"), withDestinationURL: home.path("Downloads"))
        try fileManager.createDirectory(at: home.path("\(containers)/com.vendor.LinkedData"), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: home.path("\(containers)/com.vendor.LinkedData/Data"), withDestinationURL: home.path("Pictures"))
        try fileManager.createDirectory(at: home.path("\(containers)/com.vendor.LinkedCaches/Data/Library"), withIntermediateDirectories: true)
        try fileManager.createSymbolicLink(at: home.path(caches("com.vendor.LinkedCaches")), withDestinationURL: home.path("Documents"))
        return home
    }

    @Test func listsEachContainerCacheWithItsApp() async throws {
        let home = try makeHome()
        let categories = await JunkScanner(home: home.url, runningBundleIDs: ["com.vendor.helper"]).scan()

        expectNoOverlap(categories)
        let items = try #require(categories.first { $0.kind == .containerCaches }).items
        let byPath = Dictionary(uniqueKeysWithValues: items.map { (relative($0.url, home), $0) })
        let reader = "/" + caches("com.vendor.Reader")
        #expect(Set(byPath.keys) == [
            "\(reader)/com.vendor.Reader", "\(reader)/Google", "\(reader)/Fresh", "/\(caches("com.vendor.Reader.ShareExtension"))/ext",
            "/\(caches("ABCDE12345.com.vendor.Helper"))/h", "/\(caches("com.gone.App"))/c",
            "/\(telegram)/appstore/account-123/postbox/media", "/\(telegram)/account-456/postbox/media",
            "/\(desktop)/user_data/cache", "/\(desktop)/user_data#2/media_cache",
            "/\(containers)/org.telegram.desktop/Data/Library/Application Support/Telegram Desktop/tdata/user_data/media_cache",
        ])
        // Nothing else is found anywhere: no other category picks up a container or a linked home folder.
        #expect(categories.map(\.kind) == [.containerCaches])

        #expect(byPath["\(reader)/com.vendor.Reader"]?.selectedByDefault == true)
        #expect(byPath["\(reader)/com.vendor.Reader"]?.owner == "Reader")
        #expect(byPath["\(reader)/com.vendor.Reader"]?.appIDs == ["com.vendor.Reader"])
        #expect(byPath["\(reader)/Google"]?.note == "Shared by several apps")
        #expect(byPath["\(reader)/Fresh"]?.note == "Used in the last 24 hours")
        // An extension's cache belongs to its app; a Team ID prefix is ignored, and an uninstalled app shows its bundle ID.
        let ext = byPath["/\(caches("com.vendor.Reader.ShareExtension"))/ext"]
        #expect(ext?.owner == "Reader")
        #expect(ext?.appIDs == ["com.vendor.Reader", "com.vendor.Reader.ShareExtension"])
        let helper = byPath["/\(caches("ABCDE12345.com.vendor.Helper"))/h"]
        #expect(helper?.note == "App is running")
        #expect(helper?.owner == "ABCDE12345.com.vendor.Helper")
        #expect(byPath["/\(caches("com.gone.App"))/c"]?.selectedByDefault == true)
        #expect(byPath["/\(caches("com.gone.App"))/c"]?.owner == "com.gone.App")

        // Media caches are never preselected, however long unused.
        for (path, item) in byPath where path.lowercased().contains("telegram") {
            #expect(item.selectedByDefault == false, "\(path)")
            #expect(item.note == AppContainer.redownloadNote, "\(path)")
        }
        #expect(byPath["/\(telegram)/account-456/postbox/media"]?.owner == "Telegram")
        #expect(byPath["/\(desktop)/user_data/cache"]?.appIDs == ["com.tdesktop.Telegram"])

        // While the app (or a helper) runs, its caches are held, and an extension's with it.
        let busy = allItems(await JunkScanner(home: home.url, runningBundleIDs: ["ru.keepcoder.telegram", "com.vendor.reader.helper"]).scan())
        #expect(busy.first { relative($0.url, home) == "/\(telegram)/account-456/postbox/media" }?.note == "App is running")
        #expect(busy.first { relative($0.url, home) == "\(reader)/com.vendor.Reader" }?.note == "App is running")
        #expect(busy.first { $0.name == "ext" }?.note == "App is running")
    }

    @Test func removalReachesOnlyTheReviewedCaches() async throws {
        let home = try makeHome()
        let items = allItems(await JunkScanner(home: home.url).scan())
        #expect(JunkKind.containerCaches.isAllowedExactly)
        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(items.map { CleanupPlan.canonicalPath($0.url) })
        for item in items {
            #expect(policy.check(item.url, scope: .junk, reviewed: item.fingerprint) == nil, "\(item.url.path)")
            // Only to the Trash, and only for junk.
            #expect(policy.check(item.url, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
            #expect(policy.check(item.url, scope: .userFile, reviewed: nil) != nil)
        }

        // Even if they were in the reviewed list: never the containers, their Caches folder, anything else or deeper in
        // them, Apple's containers, or the rest of Telegram's group container.
        let refused = [containers, "\(containers)/com.vendor.Reader", "\(containers)/com.vendor.Reader/Data", caches("com.vendor.Reader"),
                       "\(caches("com.vendor.Reader"))/com.vendor.Reader/Cache.db",
                       "\(containers)/com.vendor.Reader/Data/Library/Application Support/db", "\(containers)/com.vendor.Reader/Data/Documents",
                       "\(caches("com.apple.Safari"))/s", "\(caches("ABCDE12345.com.apple.notes"))/n",
                       "Library/Group Containers", telegram, "\(telegram)/appstore/account-123", "\(telegram)/appstore/account-123/postbox",
                       "\(telegram)/appstore/account-123/postbox/db", "\(telegram)/appstore/account-123/postbox/media/f",
                       "\(telegram)/accounts-metadata/media"]
        var everything = policy
        everything.allowedItems.formUnion(refused.map { CleanupPlan.canonicalPath(home.path($0)) })
        for path in refused {
            #expect(everything.check(home.path(path), scope: .junk, reviewed: nil) == .protectedLocation, "\(path)")
        }
        // A cache not in the reviewed list is outside the folders junk may change.
        try home.write(bytes: 10_000, to: "\(caches("com.vendor.Reader"))/Later/x", modified: monthAgo)
        #expect(policy.check(home.path("\(caches("com.vendor.Reader"))/Later"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        // An app's support files still may not reach into its container.
        #expect(policy.check(home.path("\(caches("com.vendor.Reader"))/com.vendor.Reader"), scope: .appLeftover, reviewed: nil) == .protectedLocation)

        // Nothing reached through a link counts, even when listed.
        let linked = ["\(containers)/com.vendor.Reader/Data/Desktop/notes.txt", "\(caches("com.vendor.Reader"))/Downloads",
                      "\(containers)/com.vendor.LinkedData/Data/Library/Caches/p", "\(caches("com.vendor.LinkedCaches"))/report.pdf"]
        everything.allowedItems.formUnion(linked.map { CleanupPlan.canonicalPath(home.path($0)) })
        for path in linked {
            #expect(everything.check(home.path(path), scope: .junk, reviewed: nil) == .notCanonical, "\(path)")
        }
    }

    @Test func matchesOnlyTheExactShapes() {
        let home = "/Users/me"
        let containers = "/Users/me/Library/Containers"
        #expect(AppContainer.isCache("\(containers)/com.x.App/Data/Library/Caches/c", home: home))
        #expect(AppContainer.isCache("\(containers)/ABCDE12345.com.x.App/Data/Library/Caches/Cache.db", home: home))
        for path in ["\(containers)/com.x.App/Data/Library/Caches", "\(containers)/com.x.App", containers,
                     "\(containers)/com.x.App/Data/Library/Caches/c/d", "\(containers)/com.x.App/Data/Library/Preferences/p",
                     "\(containers)/com.apple.Safari/Data/Library/Caches/c", "\(containers)/ABCDE12345.com.apple.notes/Data/Library/Caches/c",
                     "\(containers)/com.x.App/Data/Library/Caches/..", "\(containers)/../Data/Library/Caches/c",
                     "\(containers)//Data/Library/Caches/c", "/Users/other/Library/Containers/com.x.App/Data/Library/Caches/c",
                     "/Users/me/Library/Group Containers/com.x.App/Data/Library/Caches/c"] {
            #expect(!AppContainer.isCache(path, home: home), "\(path)")
        }

        let telegram = "/Users/me/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram"
        let desktop = "/Users/me/Library/Containers/org.telegram.desktop/Data/Library/Application Support/Telegram Desktop/tdata"
        for path in ["\(telegram)/account-1/postbox/media", "\(telegram)/stable/account-1/postbox/media", "\(desktop)/user_data/cache",
                     "\(desktop)/user_data#3/media_cache", "/Users/me/Library/Application Support/Telegram Desktop/tdata/user_data/media_cache"] {
            #expect(AppContainer.isMediaCache(path, home: home), "\(path)")
        }
        for path in ["\(telegram)/account-1/postbox", "\(telegram)/account-1/postbox/media/f", "\(telegram)/a/b/account-1/postbox/media",
                     "\(telegram)/accounts-metadata/media", "\(telegram)/../x/account-1/postbox/media", telegram,
                     "\(desktop)/user_data", "\(desktop)/user_data/cache/c", "\(desktop)/key_datas",
                     "/Users/other/Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/account-1/postbox/media"] {
            #expect(!AppContainer.isMediaCache(path, home: home), "\(path)")
        }
    }

    @Test func findsTheAppAContainerBelongsTo() {
        let apps = [InstalledApp(url: URL(filePath: "/Applications/Reader.app"), name: "Reader", bundleID: "com.vendor.Reader", version: nil),
                    InstalledApp(url: URL(filePath: "/Applications/Reader Pro.app"), name: "Reader Pro", bundleID: "com.vendor.Reader.Pro", version: nil),
                    InstalledApp(url: URL(filePath: "/Applications/Old.app"), name: "Old", bundleID: nil, version: nil)]
        #expect(AppContainer.owner(of: "com.vendor.reader", among: apps)?.name == "Reader")
        #expect(AppContainer.owner(of: "com.vendor.Reader.Pro.Widget", among: apps)?.name == "Reader Pro")
        #expect(AppContainer.owner(of: "ABCDE12345.com.vendor.Reader.Share", among: apps)?.name == "Reader")
        #expect(AppContainer.owner(of: "com.vendor.ReaderX", among: apps) == nil)
        #expect(AppContainer.withoutTeamID("ABCDE12345.com.vendor.App") == "com.vendor.App")
        #expect(AppContainer.withoutTeamID("com.vendor.App") == "com.vendor.App")
        #expect(AppContainer.withoutTeamID("abcde12345.com.vendor.App") == "abcde12345.com.vendor.App")
        #expect(AppContainer.appIDs(of: "ABCDE12345.com.vendor.Helper", owner: nil) == ["ABCDE12345.com.vendor.Helper", "com.vendor.Helper"])
    }
}

struct ChatHistoryTests {
    private let day = 86_400.0

    @Test func listsOldAgentChatsAndOldChatsButNeverMemory() throws {
        let home = try TemporaryDirectory()
        let longAgo = Date.now.addingTimeInterval(-40 * day), weekAgo = Date.now.addingTimeInterval(-10 * day)
        let old = UUID().uuidString, recent = UUID().uuidString, fresh = UUID().uuidString
        let project = ".claude/projects/-Users-\(NSUserName())-Desktop-app"
        try home.write(bytes: 10, to: ".claude/settings.json")
        try home.write(bytes: 50_000, to: "\(project)/\(old).jsonl", modified: longAgo,
                       text: #"{"type":"user","isMeta":true,"message":{"content":"caveat"}}"# + "\n"
                           + #"{"type":"user","message":{"content":"Fix the build"}}"#)
        try home.write(bytes: 80_000, to: "\(project)/\(old)/subagents/agent-1.jsonl", modified: longAgo)
        try home.write(bytes: 20_000, to: "\(project)/\(recent).jsonl", modified: weekAgo)
        try home.write(bytes: 30_000, to: "\(project)/\(recent)/tool-results/x.txt", modified: weekAgo)
        try home.write(bytes: 20_000, to: "\(project)/\(fresh).jsonl")
        try home.write(bytes: 30_000, to: "\(project)/\(fresh)/subagents/agent-2.jsonl")
        try home.write(bytes: 5_000, to: "\(project)/memory/MEMORY.md", modified: longAgo)
        try home.write(bytes: 5_000, to: "\(project)/notes.txt", modified: longAgo)
        // A second profile counts; a folder that only looks like one doesn't.
        try home.write(bytes: 10, to: ".claude-work/history.jsonl")
        try home.write(bytes: 40_000, to: ".claude-work/projects/-Users-me-x/\(old)/subagents/a.jsonl", modified: longAgo)
        try home.write(bytes: 40_000, to: ".claude-backup/projects/-Users-me-x/\(old)/subagents/a.jsonl", modified: longAgo)

        let items = ChatHistoryScanner(home: home.url, exclusions: .none).scan()
        let paths = Set(items.map { CleanupPlan.canonicalPath($0.url) })
        // Ten days unused: its agents' folder and, past a week, the conversation too; today's session stays.
        #expect(paths == Set(["\(project)/\(old).jsonl", "\(project)/\(old)", "\(project)/\(recent)", "\(project)/\(recent).jsonl",
                              ".claude-work/projects/-Users-me-x/\(old)"].map { CleanupPlan.canonicalPath(home.path($0)) }))
        #expect(items.allSatisfy { !$0.selectedByDefault && $0.fingerprint != nil })
        let chat = try #require(items.first { $0.name == "\(old).jsonl" })
        #expect(chat.displayName == "Fix the build")
        #expect(chat.note?.hasSuffix("It can't be resumed once removed.") == true)
        #expect(chat.owner == "Claude Code · Desktop-app")
        let session = try #require(items.first { $0.name == old && $0.url.path.contains(".claude/") })
        #expect(session.displayName == "Fix the build")
        #expect(session.note?.hasPrefix("Agent chats and tool output, 40 days unused") == true)
        #expect(items.contains { $0.owner == "Claude Code (.claude-work) · -Users-me-x" })
        // A title Claude Code gave the session comes first.
        try home.write(bytes: 10, to: "\(project)/\(recent)/custom-title.json", modified: weekAgo,
                       text: #"{"customTitle":"Branched session (Branch 2)","by":"auto"}"#)
        #expect(ChatHistoryScanner(home: home.url, exclusions: .none).scan().first { $0.name == recent }?.displayName
                == "Branched session (Branch 2)")

        // A session a running program works in is left out.
        let inUse = PathsInUse([CleanupPlan.canonicalPath(home.path("\(project)/\(recent)/tool-results"))])
        #expect(!ChatHistoryScanner(home: home.url, exclusions: .none, pathsInUse: inUse).scan()
            .contains { $0.name == recent })
    }

    @Test func removalAllowsOnlyTheListedChats() throws {
        let home = try TemporaryDirectory()
        let old = UUID().uuidString
        try home.write(bytes: 10, to: ".claude/settings.json")
        let chat = try home.write(bytes: 50_000, to: ".claude/projects/p/\(old).jsonl", modified: Date.now.addingTimeInterval(-40 * day))
        let memory = try home.write(bytes: 50, to: ".claude/projects/p/memory/MEMORY.md")
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        #expect(policy.check(chat, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        policy.allowedItems = [CleanupPlan.canonicalPath(chat)]
        #expect(policy.check(chat, scope: .junk, reviewed: Fingerprint(url: chat)) == nil)
        #expect(policy.check(memory, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
    }
}

struct AppLogAndDataCacheTests {
    private let containers = "Library/Containers"

    private func logs(_ container: String) -> String { "\(containers)/\(container)/Data/Library/Logs" }

    private func relative(_ url: URL, _ home: TemporaryDirectory) -> String {
        String(CleanupPlan.canonicalPath(url).dropFirst(CleanupPlan.canonicalPath(home.url).count))
    }

    @Test func listsSandboxedAppLogsUnderTheLogRules() async throws {
        let home = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: home.path("Applications/Reader.app/Contents"), withIntermediateDirectories: true)
        let info: NSDictionary = ["CFBundleIdentifier": "com.vendor.Reader", "CFBundleName": "Reader", "CFBundlePackageType": "APPL"]
        try info.write(to: home.path("Applications/Reader.app/Contents/Info.plist"))
        for path in ["\(logs("com.vendor.Reader"))/old.log", "\(logs("com.vendor.Reader"))/Old Folder/a.log",
                     "\(logs("com.vendor.Reader.Widget"))/w.log", "\(logs("com.apple.mail"))/m.log",
                     "\(containers)/com.vendor.Reader/Data/Library/Application Support/db"] {
            try home.write(bytes: 10_000, to: path, modified: monthAgo)
        }
        try age(home.path("\(logs("com.vendor.Reader"))/Old Folder"))
        try home.write(bytes: 10_000, to: "\(logs("com.vendor.Reader"))/fresh.log", modified: Date.now.addingTimeInterval(-2 * 86_400))
        try FileManager.default.createSymbolicLink(at: home.path("\(logs("com.vendor.Reader"))/Documents"),
                                                   withDestinationURL: home.path("Applications"))

        let categories = await JunkScanner(home: home.url).scan()
        expectNoOverlap(categories)
        let items = try #require(categories.first { $0.kind == .userLogs }).items
        let byPath = Dictionary(uniqueKeysWithValues: items.map { (relative($0.url, home), $0) })
        let reader = "/" + logs("com.vendor.Reader")
        #expect(Set(byPath.keys) == ["\(reader)/old.log", "\(reader)/Old Folder", "\(reader)/fresh.log",
                                     "/\(logs("com.vendor.Reader.Widget"))/w.log"])
        #expect(byPath["\(reader)/old.log"]?.selectedByDefault == true)
        #expect(byPath["\(reader)/old.log"]?.owner == "Reader")
        // Logs wait a week, not a day like caches.
        #expect(byPath["\(reader)/fresh.log"]?.note == "Used in the last 7 days")
        #expect(byPath["/\(logs("com.vendor.Reader.Widget"))/w.log"]?.appIDs == ["com.vendor.Reader", "com.vendor.Reader.Widget"])

        let busy = allItems(await JunkScanner(home: home.url, runningBundleIDs: ["com.vendor.reader"]).scan())
        #expect(busy.first { $0.name == "w.log" }?.note == "App is running")

        // Removal reaches only the listed children of a container's Logs folder, to the Trash.
        #expect(JunkKind.userLogs.isAllowedExactly)
        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(items.map { CleanupPlan.canonicalPath($0.url) })
        for item in items {
            #expect(policy.check(item.url, scope: .junk, reviewed: item.fingerprint) == nil, "\(item.url.path)")
            #expect(policy.check(item.url, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        }
        let refused = [logs("com.vendor.Reader"), "\(reader.dropFirst())/Old Folder/a.log", "\(logs("com.apple.mail"))/m.log",
                       "\(containers)/com.vendor.Reader/Data/Library/Application Support/db"]
        policy.allowedItems.formUnion(refused.map { CleanupPlan.canonicalPath(home.path($0)) })
        for path in refused {
            #expect(policy.check(home.path(path), scope: .junk, reviewed: nil) == .protectedLocation, "\(path)")
        }
        #expect(AppContainer.isLog("/Users/me/Library/Containers/com.x.App/Data/Library/Logs/a.log", home: "/Users/me"))
        #expect(!AppContainer.isLog("/Users/me/Library/Containers/com.x.App/Data/Library/Caches/a", home: "/Users/me"))
        #expect(!AppContainer.isLog("/Users/me/Library/Containers/com.apple.Notes/Data/Library/Logs/a", home: "/Users/me"))
    }

    @Test func xcodeDeviceLogsFollowTheLogRuleAndXcode() async throws {
        let home = try TemporaryDirectory()
        let xcode = "Library/Developer/Xcode"
        try home.write(bytes: 10_000, to: "\(xcode)/DeviceLogs/My iPhone-00008150/Other Logs/a.ips", modified: monthAgo)
        try home.write(bytes: 10_000, to: "\(xcode)/iOS Device Logs/iOS Device Logs 17.5.db", modified: monthAgo)
        try home.write(bytes: 10_000, to: "\(xcode)/DeviceLogs/New iPad-00008120/b.ips")
        try age(home.path("\(xcode)/DeviceLogs/My iPhone-00008150"), home.path("\(xcode)/DeviceLogs/My iPhone-00008150/Other Logs"))

        let items = try #require(await JunkScanner(home: home.url).scan().first { $0.kind == .xcode }).items
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["My iPhone-00008150", "iOS Device Logs 17.5.db", "New iPad-00008120"])
        #expect(byName["My iPhone-00008150"]?.selectedByDefault == true)
        #expect(byName["New iPad-00008120"]?.note == "Used in the last 7 days")
        let busy = allItems(await JunkScanner(home: home.url, runningBundleIDs: ["com.apple.dt.xcode"]).scan())
        #expect(busy.first { $0.name == "My iPhone-00008150" }?.note == "App is running")
        let policy = RemovalPolicy(home: home.url)
        #expect(policy.check(home.path("\(xcode)/DeviceLogs/My iPhone-00008150"), scope: .junk, reviewed: nil) == nil)
    }

    @Test func adobeAndSpotifyCachesAreListedNeverSelectedAndHeldWhileTheyRun() async throws {
        let home = try TemporaryDirectory()
        let support = "Library/Application Support"
        for path in ["Adobe/Common/Media Cache Files/clip.cfa", "Adobe/Common/Media Cache/db.mcdb", "Adobe/Common/Team Projects/p",
                     "Adobe/Premiere Pro/25.0/Profile/prefs", "Spotify/PersistentCache/Storage/s", "Spotify/Users/me/settings"] {
            try home.write(bytes: 10_000, to: "\(support)/\(path)", modified: monthAgo)
        }
        let categories = await JunkScanner(home: home.url).scan()
        expectNoOverlap(categories)
        let items = try #require(categories.first { $0.kind == .browserCaches }).items
        #expect(Set(items.map(\.name)) == ["Media Cache Files", "Media Cache", "PersistentCache"])
        #expect(items.allSatisfy { !$0.selectedByDefault })
        #expect(items.first { $0.name == "Media Cache" }?.note == "Adobe apps rebuild it, slowly at first")
        #expect(items.first { $0.name == "PersistentCache" }?.note == "Downloaded songs download again")
        #expect(items.first { $0.name == "PersistentCache" }?.owner == "Spotify")
        #expect(categories.map(\.kind) == [.browserCaches])

        // Any Adobe app holds both Adobe caches back; Spotify only its own.
        let busy = allItems(await JunkScanner(home: home.url, runningBundleIDs: ["com.adobe.premierepro.25"]).scan())
        #expect(busy.filter { $0.owner == "Adobe" }.allSatisfy { $0.note == "App is running" })
        #expect(busy.first { $0.name == "PersistentCache" }?.note == "Downloaded songs download again")

        // Removal reaches exactly the listed folders; the rest of Adobe's folders stay shut even if listed.
        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(items.map { CleanupPlan.canonicalPath($0.url) })
        for item in items { #expect(policy.check(item.url, scope: .junk, reviewed: item.fingerprint) == nil, "\(item.name)") }
        let shut = ["Adobe/Common/Team Projects", "Adobe/Common", "Adobe/Premiere Pro/25.0", "Adobe/Common/Media Cache Files/clip.cfa"]
        policy.allowedItems.formUnion(shut.map { CleanupPlan.canonicalPath(home.path("\(support)/\($0)")) })
        for path in shut {
            #expect(policy.check(home.path("\(support)/\(path)"), scope: .junk, reviewed: nil) == .protectedLocation, "\(path)")
        }
        #expect(policy.check(home.path("\(support)/Spotify/Users"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
    }
}

struct UserCacheFolderTests {
    @Test func offersOnlyOtherAppsIdleFoldersNothingIsUsing() async throws {
        let home = try TemporaryDirectory()
        let cache = try TemporaryDirectory()
        for name in ["com.vendor.Old", "com.vendor.Fresh", "com.apple.Safari", "heard", "clang", "com.vendor.Running",
                     "com.vendor.Running.helper", "org.llvm.clang", "is.workflow.my.shortcuts", "notion.id",
                     "com.vendor.Open", "com.vendor.Socket"] {
            try cache.write(bytes: 10_000, to: "\(name)/sub/file", modified: monthAgo)
            if name != "com.vendor.Fresh" { try age(cache.path(name), cache.path("\(name)/sub")) }
        }
        try cache.write(bytes: 10_000, to: "com.vendor.Loose.cache", modified: monthAgo)
        let socketFD = try bindSocket(in: cache.path("com.vendor.Socket/sub"), named: "s.sock")
        defer { close(socketFD) }
        try age(cache.path("com.vendor.Socket/sub"))
        let held = try FileHandle(forReadingFrom: cache.path("com.vendor.Open/sub/file"))
        defer { try? held.close() }

        var scanner = JunkScanner(home: home.url, runningBundleIDs: ["com.vendor.running"], runningTools: ["swift-frontend"])
        #expect(scanner.userCacheFolder == nil)
        scanner.userCacheFolder = cache.url
        let categories = await scanner.scan()
        expectNoOverlap(categories)
        let items = try #require(categories.first { $0.kind == .userCaches }).items
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0) })
        #expect(Set(byName.keys) == ["com.vendor.Old", "org.llvm.clang", "com.vendor.Loose.cache"])
        #expect(byName["com.vendor.Old"]?.selectedByDefault == true)
        // LLVM's module cache is held while a compiler runs.
        #expect(byName["org.llvm.clang"]?.note == "clang is running")
        #expect(byName["org.llvm.clang"]?.appIDs.contains("com.apple.dt.Xcode") == true)
        #expect(byName["com.vendor.Loose.cache"]?.appIDs == ["com.vendor.Loose", "com.vendor.Loose.cache"])

        // Removal reaches only other apps' items directly inside, to the Trash.
        let policy = RemovalPolicy(home: home.url, userCacheFolder: cache.url)
        #expect(policy.check(cache.path("com.vendor.Old"), scope: .junk, reviewed: byName["com.vendor.Old"]?.fingerprint) == nil)
        #expect(policy.check(cache.path("com.vendor.Old"), scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        for path in ["com.apple.Safari", "heard", "clang", "com.vendor.Old/sub", "is.workflow.my.shortcuts"] {
            #expect(policy.check(cache.path(path), scope: .junk, reviewed: nil) == .outsideAllowedFolders, "\(path)")
        }
        #expect(policy.check(cache.url, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(cache.path("com.vendor.Socket"), scope: .junk, reviewed: nil) == .liveSocket)
        #expect(RemovalPolicy(home: home.url).check(cache.path("com.vendor.Old"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
    }

    @Test func userCacheFolderIsTheCanonicalPerUserFolder() throws {
        // Read-only: only looks the folder up.
        let folder = try #require(FileFacts.userCacheFolder)
        let path = folder.path(percentEncoded: false).trimmingSuffix("/")
        #expect(path.hasPrefix("/private/var/folders/"))
        #expect(path.hasSuffix("/C"))
        #expect(FileFacts.realPath(path) == path)
    }

    @Test func recognisesOtherAppsIDs() {
        for id in ["com.vendor.App", "io.tailscale.ipn.macsys", "org.llvm.clang"] { #expect(JunkRules.isThirdPartyID(id), "\(id)") }
        for id in ["com.apple.Safari", "ABCDE12345.com.apple.notes", "is.workflow.shortcuts", "com.huydang.DonDep", "heard",
                   "notion.id", "1password.agent.x", "S8EX82NJP6.com.vendor.App", "com..App"] {
            #expect(!JunkRules.isThirdPartyID(id), "\(id)")
        }
        #expect(JunkRules.ownerIDs(of: "com.vendor.App.helper.GPU") == ["com.vendor.App.helper.GPU", "com.vendor.App", "com.vendor.App.helper"])
        #expect(JunkRules.ownerIDs(of: "com.vendor.App") == ["com.vendor.App"])
    }
}

struct CursorAndClaudeCacheTests {
    @Test func offersOldCursorVersionsButNeverTheActiveOne() async throws {
        let home = try TemporaryDirectory()
        let versions = ".local/share/cursor-agent/versions"
        for version in ["2025.08.25-896bbe1", "2025.09.18-7ae6800"] {
            try home.write(bytes: 50_000, to: "\(versions)/\(version)/cursor-agent", modified: monthAgo)
            try home.write(bytes: 50_000, to: "\(versions)/\(version)/index.js", modified: monthAgo)
        }
        try home.write(bytes: 100, to: ".cursor/cli-config.json", modified: monthAgo)
        try home.write(bytes: 10_000, to: ".claude/stats-cache.json", modified: monthAgo)
        try home.write(bytes: 10_000, to: ".claude/settings.json", modified: monthAgo)
        try home.write(bytes: 10_000, to: ".claude/paste-cache/a.txt", modified: monthAgo)
        try FileManager.default.createDirectory(at: home.path(".local/bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.path(".local/bin/cursor-agent").path,
                                                   withDestinationPath: home.path("\(versions)/2025.09.18-7ae6800/cursor-agent").path)

        let ai = try #require(await JunkScanner(home: home.url).scan().first { $0.kind == .aiTools }).items
        #expect(Set(ai.map(\.name)) == ["2025.08.25-896bbe1", "stats-cache.json"])
        #expect(ai.allSatisfy { $0.selectedByDefault })

        // Held while Cursor's CLI or app runs, unlike Claude Code's old versions.
        let byTool = allItems(await JunkScanner(home: home.url, runningTools: ["cursor-agent"]).scan())
        #expect(byTool.first { $0.name == "2025.08.25-896bbe1" }?.note == "cursor-agent is running")
        let byApp = allItems(await JunkScanner(home: home.url, runningBundleIDs: ["com.todesktop.230313mzl4w4u92"]).scan())
        #expect(byApp.first { $0.name == "2025.08.25-896bbe1" }?.note == "App is running")
        #expect(byApp.first { $0.name == "stats-cache.json" }?.selectedByDefault == true)

        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(ai.map { CleanupPlan.canonicalPath($0.url) })
        #expect(policy.check(home.path("\(versions)/2025.08.25-896bbe1"), scope: .junk, reviewed: nil) == nil)
        #expect(policy.check(home.path("\(versions)/2025.09.18-7ae6800"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(home.path(".cursor/cli-config.json"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
    }

    @Test func offersCodexsPreviousPackagesButNeverTheCurrentOnes() async throws {
        let home = try TemporaryDirectory()
        for package in ["standalone", "app-server-daemon"] {
            let releases = ".codex/packages/\(package)/releases"
            for version in ["0.178.0-aarch64-apple-darwin", "0.179.0-aarch64-apple-darwin"] {
                try home.write(bytes: 60_000, to: "\(releases)/\(version)/codex", modified: monthAgo)
            }
            try FileManager.default.createSymbolicLink(atPath: home.path(".codex/packages/\(package)/current").path,
                                                       withDestinationPath: home.path("\(releases)/0.179.0-aarch64-apple-darwin").path)
        }
        let ai = try #require(await JunkScanner(home: home.url).scan().first { $0.kind == .aiTools }).items
        #expect(Set(ai.map { CleanupPlan.canonicalPath($0.url) }) == Set(["standalone", "app-server-daemon"].map {
            CleanupPlan.canonicalPath(home.path(".codex/packages/\($0)/releases/0.178.0-aarch64-apple-darwin"))
        }))
        // Held while Codex or its app runs: an older process may still use the version it started with.
        let running = allItems(await JunkScanner(home: home.url, runningBundleIDs: ["com.openai.codex"]).scan())
        #expect(running.filter { $0.name.hasPrefix("0.178") }.allSatisfy { $0.note == "App is running" })
    }

    @Test func listsCodexChatsUnusedForAWeek() throws {
        let home = try TemporaryDirectory()
        let old = ".codex/sessions/2026/11/28/rollout-2026-11-28T18-44-57-01a221f9-0453-7d21-bff9-d86b840e284a.jsonl"
        let lines = [
            #"{"type":"session_meta","payload":{"id":"x","cwd":"/Users/me/work/okdisplay"}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>\n</environment_context>"}]}}"#,
            #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Fix the login page\nplease"}]}}"#,
        ]
        try home.write(bytes: 40_000, to: old, modified: Date.now.addingTimeInterval(-10 * 86_400), text: lines.joined(separator: "\n"))
        try home.write(bytes: 40_000, to: ".codex/sessions/2026/12/21/rollout-2026-12-21T10-00-00-aaaa.jsonl")
        try home.write(bytes: 40_000, to: ".codex/archived_sessions/rollout-2026-08-22T15-08-08-bbbb.jsonl", modified: Date.now.addingTimeInterval(-60 * 86_400))
        try home.write(bytes: 40_000, to: ".codex/sessions/2026/11/28/notes.jsonl", modified: Date.now.addingTimeInterval(-60 * 86_400))

        let items = ChatHistoryScanner(home: home.url, exclusions: .none).scan()
        #expect(Set(items.map(\.name)) == ["rollout-2026-11-28T18-44-57-01a221f9-0453-7d21-bff9-d86b840e284a.jsonl",
                                           "rollout-2026-08-22T15-08-08-bbbb.jsonl"])
        let chat = try #require(items.first { $0.url.path.contains("/sessions/") })
        #expect(chat.displayName == "Fix the login page")
        #expect(chat.owner == "Codex · okdisplay")
        #expect(!chat.selectedByDefault && chat.note?.hasSuffix("It can't be resumed once removed.") == true)
    }

    @Test func activeVersionIsTheVersionTheLinkLeadsInto() throws {
        let home = try TemporaryDirectory()
        let base = CleanupPlan.canonicalPath(home.url)
        let versions = AITool.Versions(folder: "v", activeLink: "bin/tool")
        try home.write(bytes: 10, to: "v/1.0/tool")
        try home.write(bytes: 10, to: "elsewhere/tool")
        try FileManager.default.createDirectory(at: home.path("bin"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: home.path("bin/tool").path, withDestinationPath: home.path("v/1.0/tool").path)
        #expect(AITool.activeVersion(versions, home: base) == base + "/v/1.0")
        try FileManager.default.removeItem(at: home.path("bin/tool"))
        try FileManager.default.createSymbolicLink(atPath: home.path("bin/tool").path, withDestinationPath: home.path("elsewhere/tool").path)
        #expect(AITool.activeVersion(versions, home: base) == nil)
    }
}

struct MailDownloadTests {
    private let folder = MailDownloads.folder

    @Test func listsOnlyOldAttachmentsNeverSelectedAndNotWhileMailRuns() async throws {
        let home = try TemporaryDirectory()
        let old = UUID().uuidString, fresh = UUID().uuidString, two = UUID().uuidString
        try home.write(bytes: 20_000, to: "\(folder)/\(old)/Invoice.pdf", modified: Date.now.addingTimeInterval(-40 * 86_400))
        try home.write(bytes: 20_000, to: "\(folder)/\(fresh)/Photo.jpg", modified: Date.now.addingTimeInterval(-10 * 86_400))
        try home.write(bytes: 20_000, to: "\(folder)/\(two)/a.txt", modified: monthAgo.addingTimeInterval(-86_400 * 5))
        try home.write(bytes: 20_000, to: "\(folder)/\(two)/b.txt", modified: monthAgo.addingTimeInterval(-86_400 * 5))
        try home.write(bytes: 20_000, to: "Library/Containers/com.apple.mail/Data/Library/Mail/V10/x.emlx", modified: monthAgo)
        let fortyDays = Date.now.addingTimeInterval(-40 * 86_400)
        for path in ["\(folder)/\(old)", "\(folder)/\(fresh)", "\(folder)/\(two)"] {
            try FileManager.default.setAttributes([.modificationDate: fortyDays], ofItemAtPath: home.path(path).path)
        }

        let categories = await JunkScanner(home: home.url).scan()
        expectNoOverlap(categories)
        let items = try #require(categories.first { $0.kind == .mailDownloads }).items
        #expect(Set(items.map(\.name)) == [old, two])
        #expect(items.allSatisfy { !$0.selectedByDefault && $0.note == MailDownloads.note && $0.owner == "Mail" })
        #expect(items.first { $0.name == old }?.displayName == "Invoice.pdf")
        #expect(items.first { $0.name == two }?.displayName == two)
        let busy = allItems(await JunkScanner(home: home.url, runningBundleIDs: ["com.apple.mail"]).scan())
        #expect(busy.filter { $0.name == old || $0.name == two }.allSatisfy { $0.note == "App is running" })

        // Removal reaches only the listed items directly in Mail Downloads, to the Trash.
        #expect(JunkKind.mailDownloads.isAllowedExactly)
        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(items.map { CleanupPlan.canonicalPath($0.url) })
        for item in items {
            #expect(policy.check(item.url, scope: .junk, reviewed: item.fingerprint) == nil)
            #expect(policy.check(item.url, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        }
        let refused = [folder, "\(folder)/\(old)/Invoice.pdf", "Library/Containers/com.apple.mail/Data/Library/Mail/V10",
                       "Library/Containers/com.apple.mail"]
        policy.allowedItems.formUnion(refused.map { CleanupPlan.canonicalPath(home.path($0)) })
        for path in refused {
            #expect(policy.check(home.path(path), scope: .junk, reviewed: nil) == .protectedLocation, "\(path)")
        }
    }

    @Test func saysWhenTheFolderCantBeRead() throws {
        let home = try TemporaryDirectory()
        #expect(MailDownloads.accessReport(home: home.url) == nil)
        try FileManager.default.createDirectory(at: home.path(folder), withIntermediateDirectories: true)
        #expect(MailDownloads.accessReport(home: home.url) == nil)
        #expect(chmod(home.path(folder).path, 0) == 0)
        defer { chmod(home.path(folder).path, 0o700) }
        let report = try #require(MailDownloads.accessReport(home: home.url))
        #expect(report.kind == .mailDownloads)
        #expect(report.detail == "Needs Full Disk Access")
        #expect(report.title == JunkKind.mailDownloads.title)
    }
}

struct SharedClipboardTests {
    private let folder = SharedClipboard.folder
    private let container = "Library/Group Containers/group.com.apple.coreservices.useractivityd"

    @Test func offersTheCopiesUniversalClipboardLeftBehind() async throws {
        let home = try TemporaryDirectory()
        let old = UUID().uuidString, fresh = UUID().uuidString
        try home.write(bytes: 200_000, to: "\(folder)/\(old)", modified: Date.now.addingTimeInterval(-20 * 60))
        try home.write(bytes: 200_000, to: "\(folder)/\(fresh)", modified: Date.now.addingTimeInterval(-2 * 60))
        try home.write(bytes: 20_000, to: "\(folder)/.DS_Store", modified: monthAgo)
        try home.write(bytes: 20_000, to: "\(folder)/inner/\(UUID().uuidString)", modified: monthAgo)
        try home.write(bytes: 3_000, to: "\(container)/shared-pasteboard/\(UUID().uuidString)", modified: monthAgo)

        let categories = await JunkScanner(home: home.url).scan()
        expectNoOverlap(categories)
        let items = try #require(categories.first { $0.kind == .clipboardCopies }).items
        // Only the files directly in the archives folder; the newest one, copied minutes ago, isn't selected.
        #expect(Set(items.map(\.name)) == [old, fresh])
        #expect(items.first { $0.name == old }?.selectedByDefault == true)
        #expect(items.first { $0.name == fresh }?.selectedByDefault == false)
        #expect(items.first { $0.name == fresh }?.note == SharedClipboard.recentNote)
        #expect(items.allSatisfy { $0.owner == "Universal Clipboard" })

        // Removal reaches only the listed files, to the Trash; the container and the rest of it stay protected.
        #expect(JunkKind.clipboardCopies.isAllowedExactly)
        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set(items.map { CleanupPlan.canonicalPath($0.url) })
        for item in items {
            #expect(policy.check(item.url, scope: .junk, reviewed: item.fingerprint) == nil)
            #expect(policy.check(item.url, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        }
        let refused = [folder, "\(folder)/inner", "\(container)/shared-pasteboard", container]
        policy.allowedItems.formUnion(refused.map { CleanupPlan.canonicalPath(home.path($0)) })
        for path in refused {
            #expect(policy.check(home.path(path), scope: .junk, reviewed: nil) == .protectedLocation, "\(path)")
        }
    }
}

struct BrokenPreferenceTests {
    private let folder = BrokenPreferenceScanner.folder
    /// Scans as if two days had passed, since a test can't age a file's status change time.
    private let later = Date.now.addingTimeInterval(2 * 86_400)
    private let broken = #"<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>Window"#

    private func makeHome() throws -> TemporaryDirectory {
        let home = try TemporaryDirectory()
        try FileManager.default.createDirectory(at: home.path(folder), withIntermediateDirectories: true)
        let valid: NSDictionary = ["Key": "Value"]
        try valid.write(to: home.path("\(folder)/com.vendor.Good.plist"))
        for name in ["com.vendor.Broken", "com.apple.finder", "com.vendor.Running", "com.vendor.Running.helper", "Global",
                     "com.vendor.Recent"] {
            try home.write(bytes: 200, to: "\(folder)/\(name).plist", modified: monthAgo, text: broken)
        }
        try home.write(bytes: 200, to: "\(folder)/ByHost/com.vendor.Host.0123456789AB.plist", modified: monthAgo, text: broken)
        try Data().write(to: home.path("\(folder)/com.vendor.Empty.plist"))
        try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(1.5 * 86_400)],
                                              ofItemAtPath: home.path("\(folder)/com.vendor.Recent.plist").path)
        try FileManager.default.createSymbolicLink(at: home.path("\(folder)/com.vendor.Link.plist"),
                                                   withDestinationURL: home.path("\(folder)/com.vendor.Broken.plist"))
        return home
    }

    @Test func listsOnlyOtherAppsUnreadablePreferences() throws {
        let home = try makeHome()
        #expect(!BrokenPreferenceScanner.parses(Data(broken.utf8)))
        let good = try Data(contentsOf: home.path("\(folder)/com.vendor.Good.plist"))
        #expect(BrokenPreferenceScanner.parses(good))

        let items = BrokenPreferenceScanner(home: home.url, runningBundleIDs: ["com.vendor.running"], exclusions: .none).scan(now: later)
        #expect(items.map(\.name) == ["com.vendor.Broken.plist"])
        let item = try #require(items.first)
        #expect(!item.selectedByDefault)
        #expect(item.note == BrokenPreferenceScanner.note)
        #expect(item.appIDs == ["com.vendor.Broken"])
        // A file changed in the last day is not judged yet.
        #expect(BrokenPreferenceScanner(home: home.url, exclusions: .none).scan().isEmpty)
    }

    @Test func removalReachesOnlyTheListedFiles() throws {
        let home = try makeHome()
        let items = BrokenPreferenceScanner(home: home.url, exclusions: .none).scan(now: later)
        #expect(JunkKind.brokenPreferences.isAllowedExactly)
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        let file = home.path("\(folder)/com.vendor.Broken.plist")
        #expect(policy.check(file, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        policy.allowedItems = Set(items.map { CleanupPlan.canonicalPath($0.url) })
        #expect(policy.check(file, scope: .junk, reviewed: items.first?.fingerprint) == nil)
        #expect(policy.check(file, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
        let refused = [folder, "\(folder)/Global.plist", "\(folder)/com.apple.finder.plist", "\(folder)/ByHost",
                       "\(folder)/ByHost/com.vendor.Host.0123456789AB.plist"]
        policy.allowedItems.formUnion(refused.map { CleanupPlan.canonicalPath(home.path($0)) })
        for path in refused {
            #expect(policy.check(home.path(path), scope: .junk, reviewed: nil) == .protectedLocation, "\(path)")
        }
        // An uninstall still removes an app's preferences as before.
        #expect(policy.check(home.path("\(folder)/com.vendor.Good.plist"), scope: .appLeftover, reviewed: nil) == nil)
    }
}
