import Foundation
import Testing
@testable import DonDep

private let longAgo = Date.now.addingTimeInterval(-90 * 86_400)

private extension TemporaryDirectory {
    /// A minimal bundle whose Info.plist has the bundle ID and, when given, the executable's name.
    @discardableResult
    func bundle(_ path: String, id: String, executable: String? = nil) throws -> URL {
        var info: [String: Any] = ["CFBundleIdentifier": id]
        if let executable { info["CFBundleExecutable"] = executable }
        let url = self.path(path)
        try FileManager.default.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: url.appending(path: "Contents/Info.plist"))
        return url
    }

    /// Everything inside `path`, folders included, last changed long ago.
    func age(_ path: String = "") throws {
        let top = self.path(path).path(percentEncoded: false)
        let inside = (FileManager.default.subpaths(atPath: top) ?? []).map { top + "/" + $0 }
        for item in (inside + [top]).sorted(by: >) {
            try FileManager.default.setAttributes([.modificationDate: longAgo], ofItemAtPath: item)
        }
    }
}

/// Records each command a runner was asked to run; nothing is ever run.
private final class Commands: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    func add(_ executable: String, _ arguments: [String]) { lock.withLock { calls.append([executable] + arguments) } }
    var all: [[String]] { lock.withLock { calls } }
}

struct CrashReportNameTests {
    @Test func matchesReportsOfExactlyThatProcess() {
        for name in ["Editor-2026-10-01-123456.ips", "Editor_2026-10-01-123456_Mac.crash", "Editor_2026-10-01-123456_Mac.cpu_resource.diag",
                     "Editor_2026-10-01-123456_Mac.spin", "Editor_2026-10-01-123456_Mac.hang"] {
            #expect(AppTraces.isReport(name, of: "Editor"), "\(name)")
        }
        // Another process, another case, no date, or not a report.
        for name in ["EditorPro-2026-10-01-123456.ips", "Editor Helper-2026-10-01-123456.ips", "editor-2026-10-01-123456.ips",
                     "Editor-notes.ips", "Editor-2026-10-01-123456.txt", "Editor.ips", "Editor-2026-10-01.ips", "Editor-2026-10-01-123456"] {
            #expect(!AppTraces.isReport(name, of: "Editor"), "\(name)")
        }
        #expect(AppTraces.isReport("Editor Helper-2026-10-01-123456.ips", of: "Editor Helper"))
        #expect(!AppTraces.isReport("Editor-2026-10-01-123456.ips", of: ""))
        #expect(AppTraces.isReportName("Any Process_2026-10-01-123456_Mac.diag") && !AppTraces.isReportName("notes.txt"))
        #expect(!AppTraces.isReportName("-2026-10-01-123456.ips") && !AppTraces.isReportName("Editor-2026-10-01-123456.ips/x"))
    }

    @Test func temporaryItemNamesMustLookLikeAnAppsBundleID() {
        #expect(AppTraces.isAppItemName("com.example.Editor") && AppTraces.isAppItemName("io.example.notes-desktop.helper"))
        for name in ["clang", "com.example", "com.apple.metal", "Electron", "com.example.Editor/..", ".com.example.Editor"] {
            #expect(!AppTraces.isAppItemName(name), "\(name)")
        }
    }
}

struct AppTraceLeftoverTests {
    private func editor(in root: TemporaryDirectory) throws -> InstalledApp {
        let url = try root.bundle("Apps/Editor.app", id: "com.example.Editor", executable: "EditorBin")
        try root.bundle("Apps/Editor.app/Contents/PlugIns/Share.appex", id: "com.example.Editor.Share")
        return InstalledApp(url: url, name: "Editor", bundleID: "com.example.Editor", version: "1.0", executable: "EditorBin")
    }

    @Test func findsCrashReportsAndTemporaryAndCacheItemsByExactNames() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory(), darwin = try TemporaryDirectory()
        let app = try editor(in: root)
        let reports = "Logs/DiagnosticReports/"
        for name in ["EditorBin-2026-10-01-123456.ips", "Editor_2026-09-01-101010_Mac.crash", "EditorBinPro-2026-10-01-123456.ips",
                     "Other-2026-10-01-123456.ips", "EditorBin-notes.txt"] {
            try library.write(bytes: 2_000, to: reports + name)
        }
        try FileManager.default.createDirectory(at: library.path(reports + "EditorBin-2026-10-02-123456.ips"), withIntermediateDirectories: true)
        for path in ["T/com.example.Editor/upload.tmp", "T/com.example.Editor.Share/cache", "T/com.example.EditorPro/cache",
                     "C/com.example.Editor/com.apple.metal/shaders", "C/com.apple.metal/shaders"] {
            try darwin.write(bytes: 4_096, to: path)
        }
        try darwin.write(bytes: 100, to: "C/com.example.Editor.Share")

        var finder = LeftoverFinder(library: library.url, exclusions: Exclusions([]), appGroups: { _ in [] })
        finder.darwinFolders = [darwin.path("T"), darwin.path("C")]
        let found = finder.leftovers(for: app)
        let names = Set(found.map { $0.url.deletingLastPathComponent().lastPathComponent + "/" + $0.name })
        #expect(names == ["DiagnosticReports/EditorBin-2026-10-01-123456.ips", "DiagnosticReports/Editor_2026-09-01-101010_Mac.crash",
                          "T/com.example.Editor", "T/com.example.Editor.Share", "C/com.example.Editor", "C/com.example.Editor.Share"])
        #expect(found.allSatisfy { $0.selectedByDefault && $0.fingerprint != nil })

        // Another installed app's process goes by the same name: its reports could be either app's.
        let twin = InstalledApp(url: root.path("Apps/Twin.app"), name: "Twin", bundleID: "com.other.Twin", version: nil, executable: "EditorBin")
        let shared = Set(finder.leftovers(for: app, otherApps: [twin]).map(\.name))
        #expect(!shared.contains("EditorBin-2026-10-01-123456.ips") && shared.contains("Editor_2026-09-01-101010_Mac.crash"))
        // A broken signature keeps them unselected like the rest.
        let mismatched = CodeSignature(kind: .developerID, isValid: false)
        #expect(finder.leftovers(for: app, signature: mismatched).allSatisfy { !$0.selectedByDefault })
    }

    @Test func aLibraryOtherThanYoursNeverReachesYourTemporaryFolder() throws {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        let app = try editor(in: root)
        let finder = LeftoverFinder(library: library.url, exclusions: Exclusions([]), appGroups: { _ in [] })
        #expect(finder.leftovers(for: app).isEmpty)
    }

    @Test func removalAllowsOnlyTheExactShapesOutsideTheLibraryFolders() throws {
        let home = try TemporaryDirectory(), darwin = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url, temporaryFolder: darwin.path("T"), userCacheFolder: darwin.path("C"))
        let allowed = [try darwin.write(bytes: 100, to: "T/com.example.Editor/upload.tmp").deletingLastPathComponent(),
                       try darwin.write(bytes: 100, to: "C/com.example.Editor"),
                       try home.write(bytes: 100, to: "Library/Logs/DiagnosticReports/Editor-2026-10-01-123456.ips")]
        for url in allowed {
            #expect(policy.check(url, scope: .appLeftover, reviewed: Fingerprint(url: url)) == nil, "\(url.path)")
        }
        // Your temporary and cache folders: Trash only.
        for url in allowed.prefix(2) {
            #expect(policy.check(url, scope: .appLeftover, reviewed: nil, permanently: true) == .outsideAllowedFolders, "\(url.path)")
        }

        let refused = [darwin.path("T"), darwin.path("T/com.example.Editor/upload.tmp"),
                       try darwin.write(bytes: 100, to: "T/notabundle"), try darwin.write(bytes: 100, to: "T/com.apple.metal"),
                       try darwin.write(bytes: 100, to: "C/com.example"), home.path("Library/Logs/DiagnosticReports"),
                       try home.write(bytes: 100, to: "Library/Logs/DiagnosticReports/notes.txt"),
                       try home.write(bytes: 100, to: "Library/Logs/DiagnosticReports/Retired/Editor-2026-10-01-123456.ips")]
        for url in refused {
            #expect(policy.check(url, scope: .appLeftover, reviewed: nil) == .outsideAllowedFolders, "\(url.path)")
        }
        let folder = home.path("Library/Logs/DiagnosticReports/Editor-2026-10-03-123456.ips")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(policy.check(folder, scope: .appLeftover, reviewed: nil) == .unsupportedKind)
        // Junk keeps its own rules there.
        #expect(policy.check(allowed[0], scope: .junk, reviewed: nil) == nil)
    }

    @Test func aResetLeavesTheLaunchAgentsThatKeepTheAppWorking() {
        let library = URL(filePath: "/Users/me/Library")
        #expect(LeftoverFinder.isLaunchAgent(library.appending(path: "LaunchAgents/com.example.Editor.plist"), in: library))
        #expect(!LeftoverFinder.isLaunchAgent(library.appending(path: "Preferences/com.example.Editor.plist"), in: library))
        #expect(!LeftoverFinder.isLaunchAgent(library.appending(path: "LaunchAgents/Sub/com.example.Editor.plist"), in: library))
        let items = [JunkItem(url: library.appending(path: "Caches/a"), size: 1, selectedByDefault: true),
                     JunkItem(url: library.appending(path: "Caches/b"), size: 1, selectedByDefault: false)]
        #expect(UninstallerModel.defaultSelection(items) == [library.appending(path: "Caches/a")])
    }
}

struct RemovedAppTraceTests {
    private func finder(_ home: TemporaryDirectory, darwin: TemporaryDirectory? = nil, copies: [String: [URL]] = [:]) -> RemovedAppFinder {
        var finder = RemovedAppFinder(home: home.url)
        finder.exclusions = .none
        finder.appGroups = { _ in [] }
        finder.registeredCopies = { copies[$0] ?? [] }
        if let darwin { finder.darwinFolders = [darwin.path("T"), darwin.path("C")] }
        return finder
    }

    @Test func temporaryAndCacheItemsJoinAnAppButNeverMakeOne() throws {
        let home = try TemporaryDirectory(), darwin = try TemporaryDirectory()
        try home.write(bytes: 4_096, to: "Library/Caches/com.example.Gone/cache.db")
        try home.write(bytes: 4_096, to: "Library/Containers/com.example.Gone.Share/Data/state")
        // Named exactly after one of its IDs, or not at all: a helper no other file names, an app's own temporary folder
        // (`<ID>.<random>`), an ID of no removed app, a sibling, Apple's.
        for path in ["T/com.example.Gone/upload", "C/com.example.Gone.Share/cache", "C/com.example.Gone.helper/cache",
                     "T/com.example.Gone.a1B2c3/upload", "C/org.llvm.clang.Thing/cache", "T/com.example.GoneToo/upload",
                     "C/com.apple.metal/cache"] {
            try darwin.write(bytes: 4_096, to: path)
        }
        try home.age()
        try darwin.age()

        let apps = finder(home, darwin: darwin).scan()
        #expect(apps.map(\.bundleID) == ["com.example.Gone"])
        let paths = Set((apps.first?.items ?? []).map { $0.url.deletingLastPathComponent().lastPathComponent + "/" + $0.name })
        #expect(paths == ["Caches/com.example.Gone", "Containers/com.example.Gone.Share", "T/com.example.Gone", "C/com.example.Gone.Share"])
    }

    @Test func crashReportsNeedTheProcessNameOfACopyInTheTrash() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 4_096, to: "Library/Caches/com.example.Gone/cache.db")
        for name in ["Gone Tool-2026-01-02-030405.ips", "Gone Tool_2026-01-02-030405_Mac.crash", "Gone Toolbox-2026-01-02-030405.ips",
                     "Other-2026-01-02-030405.ips"] {
            try home.write(bytes: 2_000, to: "Library/Logs/DiagnosticReports/" + name)
        }
        let trashed = try home.bundle(".Trash/Gone.app", id: "com.example.Gone", executable: "Gone Tool")
        try home.age("Library")
        let copies = ["com.example.Gone": [trashed]]

        let app = try #require(finder(home, copies: copies).scan().first)
        #expect(Set(app.items.map(\.name)) == ["com.example.Gone", "Gone Tool-2026-01-02-030405.ips", "Gone Tool_2026-01-02-030405_Mac.crash"])
        #expect(app.canResetPrivacy)

        // Without a copy the process name isn't known, and macOS can't find the app to reset its permissions.
        let unknown = try #require(finder(home).scan().first)
        #expect(unknown.items.map(\.name) == ["com.example.Gone"] && !unknown.canResetPrivacy)

        // An installed app goes by that name too.
        try home.bundle("Applications/Other.app", id: "org.other.Tool", executable: "Gone Tool")
        #expect(try #require(finder(home, copies: copies).scan().first).items.map(\.name) == ["com.example.Gone"])
    }

    @Test func aRecentCrashReportKeepsTheAppOut() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 4_096, to: "Library/Caches/com.example.Gone/cache.db")
        let trashed = try home.bundle(".Trash/Gone.app", id: "com.example.Gone", executable: "Gone")
        try home.age("Library")
        try home.write(bytes: 2_000, to: "Library/Logs/DiagnosticReports/Gone-2026-10-20-030405.ips")
        #expect(finder(home, copies: ["com.example.Gone": [trashed]]).scan().isEmpty)
    }
}

struct PrivacyResetTests {
    @Test func acceptsOnlyAPlainBundleIDThatIsNeitherApplesNorCLMMs() {
        for id in ["com.example.Editor", "io.example.notes-desktop", "com.Example2.App", "org.videolan"] {
            #expect(PrivacyReset.canReset(id), "\(id)")
        }
        let long = String(repeating: "a.", count: 130) + "a"
        for id in [nil, "", "Editor", "-com.example.Editor", "com.-example.Editor", "com..example", "com.example.", ".com.example",
                   "com.exämple.App", "com example.App", "com.example/App", "com.example.App\n", "com.apple.Safari", "COM.APPLE.Safari",
                   "is.workflow.my.workflow", "com.huydang.DonDep", long] {
            #expect(!PrivacyReset.canReset(id), "\(id ?? "nil")")
        }
    }

    @Test func runsTccutilDirectlyAndChecksWhatItSays() {
        let commands = Commands()
        let done = PrivacyReset.reset("com.example.Editor") { executable, arguments in
            commands.add(executable, arguments)
            return "Successfully reset All approval status for com.example.Editor\n"
        }
        #expect(done && commands.all == [["/usr/bin/tccutil", "reset", "All", "com.example.Editor"]])

        // It failed, or said something else.
        #expect(!PrivacyReset.reset("com.example.Editor") { _, _ in nil })
        #expect(!PrivacyReset.reset("com.example.Editor") { _, _ in "Successfully reset All approval status for com.example.Other" })
        #expect(!PrivacyReset.reset("com.example.Editor") { _, _ in "tccutil: No such bundle identifier" })
        // Quiet, or the older spelling.
        #expect(PrivacyReset.reset("com.example.Editor") { _, _ in "" })
        #expect(PrivacyReset.reset("com.example.Editor") { _, _ in "Succesfully reset All approval status for com.example.Editor" })

        // Never run for an ID it may not reset.
        let refused = Commands()
        #expect(!PrivacyReset.reset("com.apple.Safari") { refused.add($0, $1); return "" })
        #expect(!PrivacyReset.reset("-h") { refused.add($0, $1); return "" })
        #expect(refused.all.isEmpty)
    }
}

/// Read-only look at the leftovers of removed apps on this Mac, crash reports and temporary items included; removes nothing.
/// `DONDEP_PROBE=1 swift test --filter RemovedAppProbe`
struct RemovedAppProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_PROBE"] != nil))
    @MainActor func printsLeftoversOfRemovedApps() {
        let start = Date.now
        let apps = RemovedAppFinder(runningBundleIDs: ProcessStats.runningBundleIDs()).scan()
        print("PROBE \(apps.count) removed apps, \(Int(Date.now.timeIntervalSince(start) * 1_000)) ms")
        for app in apps {
            print("PROBE \(app.name) [\(app.bundleID)]\(app.canResetPrivacy ? " (privacy can be reset)" : "")")
            for item in app.items { print("PROBE   \(item.url.abbreviatedPath) \(ByteFormat.string(item.size))") }
        }
    }
}
