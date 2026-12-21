import Darwin
import Foundation
import Testing
@testable import DonDep

/// A running app that quits when asked, or doesn't; no real app is ever asked to quit.
@MainActor private final class FakeApp: QuittableApp {
    let bundleIdentifier: String?
    let localizedName: String?
    let quitsWhenAsked: Bool
    var isTerminated = false
    private(set) var askedToQuit = 0
    private(set) var forced = 0

    init(_ bundleID: String?, quitsWhenAsked: Bool = true) {
        bundleIdentifier = bundleID
        localizedName = bundleID
        self.quitsWhenAsked = quitsWhenAsked
    }

    func terminate() -> Bool {
        askedToQuit += 1
        if quitsWhenAsked { isTerminated = true }
        return true
    }

    func forceTerminate() -> Bool {
        forced += 1
        isTerminated = true
        return true
    }
}

@MainActor struct AppQuitterTests {
    private func quitter(_ apps: [FakeApp]) -> AppQuitter {
        AppQuitter(runningApps: { apps.filter { !$0.isTerminated } }, patience: .milliseconds(200), pollInterval: .milliseconds(10))
    }

    @Test func asksTheAppAndItsHelpersToQuitAndNothingElse() async {
        let app = FakeApp("com.example.Editor"), helper = FakeApp("com.example.Editor.helper")
        let sibling = FakeApp("com.example.EditorPro"), other = FakeApp("com.other.App"), unnamed = FakeApp(nil)
        let gone = await quitter([app, helper, sibling, other, unnamed]).quit("com.example.Editor")

        #expect(gone)
        #expect(app.askedToQuit == 1 && helper.askedToQuit == 1)
        #expect(sibling.askedToQuit == 0 && other.askedToQuit == 0 && unnamed.askedToQuit == 0)
        // Asking politely never forces anything.
        #expect(app.forced == 0 && helper.forced == 0)
    }

    @Test func anAppThatDoesNotQuitIsForcedOnlyWhenAsked() async {
        let stubborn = FakeApp("com.example.Editor", quitsWhenAsked: false)
        let quitter = quitter([stubborn])
        #expect(await quitter.quit("com.example.Editor") == false)
        #expect(stubborn.askedToQuit == 1 && stubborn.forced == 0 && !stubborn.isTerminated)

        #expect(await quitter.forceQuit("com.example.Editor"))
        #expect(stubborn.forced == 1 && stubborn.isTerminated)
    }

    @Test func neverQuitsAppleOrCLMM() async {
        let safari = FakeApp("com.apple.Safari"), clmm = FakeApp("com.huydang.DonDep"), shortcuts = FakeApp("com.apple.shortcuts.helper")
        let quitter = quitter([safari, clmm, shortcuts])
        #expect(quitter.copies(of: "com.apple.Safari").isEmpty)
        // An app whose ID CLMM's starts with still never reaches CLMM.
        #expect(quitter.copies(of: "com.huydang").isEmpty)
        for invalid in ["", "com", "com.example/../Editor", "-com.example.Editor"] {
            #expect(quitter.copies(of: invalid).isEmpty, "\(invalid)")
        }
        _ = await quitter.quit("com.huydang")
        #expect(safari.askedToQuit == 0 && clmm.askedToQuit == 0 && shortcuts.askedToQuit == 0)
    }

    @Test func quitsSeveralAppsAtOnceAndReportsTheOnesStillRunning() async {
        let app = FakeApp("com.vendor.App"), helper = FakeApp("com.vendor.App.helper")
        let stubborn = FakeApp("com.other.Editor", quitsWhenAsked: false), bystander = FakeApp("com.third.Tool")
        let left = await quitter([app, helper, stubborn, bystander]).quitAll(["com.vendor.App", "com.other.Editor"])
        #expect(left == ["com.other.Editor"])
        #expect(app.askedToQuit == 1 && helper.askedToQuit == 1 && stubborn.askedToQuit == 1)
        #expect(bystander.askedToQuit == 0 && stubborn.forced == 0)
    }

    /// Quit Apps and Clean names each running app holding selected items once, by its main app, and never one
    /// holding only items that are deleted for good or none at all.
    @Test func findsTheAppsHoldingSelectedItems() throws {
        let home = try TemporaryDirectory()
        let cache = JunkItem(url: home.path("Library/Caches/com.vendor.App"), size: 100, selectedByDefault: true)
        let logs = JunkItem(url: home.path("Library/Logs/com.vendor.App"), size: 10, selectedByDefault: true)
        var shared = JunkItem(url: home.path("Library/Caches/Editor Data"), size: 50, selectedByDefault: true)
        shared.appIDs = ["com.other.Editor"]
        let idle = JunkItem(url: home.path("Library/Caches/com.gone.App"), size: 20, selectedByDefault: true)
        let model = JunkModel()
        model.appQuitter = quitter([FakeApp("com.vendor.App.helper"), FakeApp("com.vendor.App"), FakeApp("com.other.Editor")])
        model.beginReview([JunkCategory(kind: .userCaches, items: [cache, shared, idle]), JunkCategory(kind: .userLogs, items: [logs])],
                          reports: [])

        let holding = model.appsHolding(model.selectedItems)
        #expect(holding.map(\.id) == ["com.other.editor", "com.vendor.app"])
        #expect(holding.map(\.itemCount) == [1, 2])
        #expect(holding.first { $0.id == "com.vendor.app" }?.bundleIDs == ["com.vendor.App"])
        #expect(JunkModel.holdingNote(JunkModel.Holders(apps: holding))?.contains("com.vendor.App") == true)
        #expect(JunkModel.holdingNote(JunkModel.Holders()) == nil)
        #expect(model.appsHolding(model.selectedItems.filter { $0.item.url == idle.url }).isEmpty)
    }
}

struct AppLastUseTests {
    private let day = 86_400.0

    @Test func takesTheLatestDateAndSaysNeverOnlyWhenIndexed() {
        let old = Date.now.addingTimeInterval(-90 * day), recent = Date.now.addingTimeInterval(-2 * day)
        #expect(AppLastUse.classify(lastUsed: old, usedDates: [recent], attribute: nil, isIndexed: true, added: nil) == .used(recent))
        #expect(AppLastUse.classify(lastUsed: nil, usedDates: [], attribute: old, isIndexed: false, added: nil) == .used(old))
        #expect(AppLastUse.classify(lastUsed: nil, usedDates: [], attribute: nil, isIndexed: true, added: old) == .neverOpened(added: old))
        // Without Spotlight's index, no date says nothing.
        #expect(AppLastUse.classify(lastUsed: nil, usedDates: [], attribute: nil, isIndexed: false, added: old) == .unknown)
    }

    @Test func unusedNeedsAKnownDateAndAnAppThatIsNotRunning() {
        let now = Date.now
        let longAgo = AppLastUse.used(now.addingTimeInterval(-200 * day))
        #expect(longAgo.isUnused(forDays: 180, now: now) && !longAgo.isUnused(forDays: 365, now: now))
        #expect(!longAgo.isUnused(forDays: 180, isRunning: true, now: now))
        #expect(AppLastUse.neverOpened(added: now.addingTimeInterval(-400 * day)).isUnused(forDays: 365, now: now))
        // Never opened, but installed yesterday or at an unknown time: not "unused for months".
        #expect(!AppLastUse.neverOpened(added: now.addingTimeInterval(-day)).isUnused(forDays: 90, now: now))
        #expect(!AppLastUse.neverOpened(added: nil).isUnused(forDays: 90, now: now))
        #expect(!AppLastUse.unknown.isUnused(forDays: 90, now: now))
    }

    @Test func sortsTheLeastUsedFirst() {
        let now = Date.now
        let ago = { (days: Double) in now.addingTimeInterval(-days * 86_400) }
        let uses: [AppLastUse] = [.unknown, .used(ago(10)), .neverOpened(added: ago(5)), .used(ago(300)), .neverOpened(added: ago(100))]
        #expect(uses.sorted(by: AppLastUse.leastUsedFirst)
            == [.neverOpened(added: ago(100)), .neverOpened(added: ago(5)), .used(ago(300)), .used(ago(10)), .unknown])
    }

    /// The temporary folder isn't indexed by Spotlight, so only the date Launch Services keeps on the bundle counts.
    @Test func readsTheDateLaunchServicesKeepsOnTheBundle() throws {
        let root = try TemporaryDirectory()
        let bundle = root.path("Tool.app")
        try FileManager.default.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)
        #expect(AppLastUse.read(bundle) == .unknown)

        var stamp = timespec(tv_sec: 1_760_000_000, tv_nsec: 0)
        let written = withUnsafeBytes(of: &stamp) {
            setxattr(bundle.path(percentEncoded: false), UsageDates.lastUsedAttributeName, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
        }
        #expect(written == 0)
        #expect(AppLastUse.read(bundle) == .used(Date(timeIntervalSince1970: 1_760_000_000)))
    }
}

/// Quit Apps and Clean also stops programs running from a selected folder, such as a dev server in node_modules.
struct ProgramsInFoldersTests {
    @Test func namesTheScriptAnInterpreterRuns() {
        #expect(RunningTools.programName(["/opt/homebrew/bin/node", "/p/node_modules/.bin/vite"]) == "vite")
        #expect(RunningTools.programName(["/usr/bin/python3", "-m", "/p/.venv/bin/uvicorn"]) == "uvicorn")
        #expect(RunningTools.programName(["/p/node_modules/@esbuild/darwin-arm64/bin/esbuild", "--service=0.25"]) == "esbuild")
    }

    /// A real child process working in a temporary folder: found there, not elsewhere, and gone after stop.
    @Test func findsAndStopsAProgramWorkingInAFolder() async throws {
        let folder = try TemporaryDirectory()
        let other = try TemporaryDirectory()
        let child = Process()
        child.executableURL = URL(filePath: "/bin/sleep")
        child.arguments = ["30"]
        child.currentDirectoryURL = folder.url
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        try await Task.sleep(for: .milliseconds(200))

        let root = CleanupPlan.canonicalPath(folder.url)
        let found = RunningTools.programs(using: [root]).filter { $0.pid == child.processIdentifier }
        #expect(found.map(\.name) == ["sleep"])
        #expect(RunningTools.programs(using: [CleanupPlan.canonicalPath(other.url)]).allSatisfy { $0.pid != child.processIdentifier })

        let left = await RunningTools.stop(found, patience: .seconds(3), pollInterval: .milliseconds(50))
        #expect(left.isEmpty)
        child.waitUntilExit()
        #expect(child.terminationReason == .uncaughtSignal)
    }
}
