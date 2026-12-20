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
