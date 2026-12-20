import Foundation
import Testing
@testable import DonDep

private extension TemporaryDirectory {
    /// A bundle with these Info.plist entries and a bundle ID.
    @discardableResult
    func bundle(_ path: String, id: String, info: [String: Any] = [:]) throws -> URL {
        let url = self.path(path)
        try FileManager.default.createDirectory(at: url.appending(path: "Contents"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: info.merging(["CFBundleIdentifier": id]) { _, new in new }, format: .xml, options: 0)
            .write(to: url.appending(path: "Contents/Info.plist"))
        return url
    }

    @discardableResult
    func plist(_ path: String, _ contents: [String: Any]) throws -> URL {
        let url = self.path(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: contents, format: .binary, options: 0).write(to: url)
        return url
    }
}

/// Records what was handed to Finder, which is never asked.
private final class FinderCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var batches: [[URL]] = []
    func add(_ urls: [URL]) { lock.withLock { batches.append(urls) } }
    var all: [[URL]] { lock.withLock { batches } }
}

struct PluginCatalogTests {
    @Test func listsThirdPartyPluginsAndPanesByTheirFolder() throws {
        let home = try TemporaryDirectory()
        try home.bundle("Library/PreferencePanes/Pane.prefPane", id: "com.pane.Pane", info: ["CFBundleName": "Pane"])
        try home.bundle("Library/Audio/Plug-Ins/VST3/Synth.vst3", id: "com.synth.Synth")
        try home.bundle("Library/Audio/Plug-Ins/Components/Synth.component", id: "com.synth.Synth.au")
        try home.bundle("Library/Audio/Plug-Ins/HAL/Loop.driver", id: "com.loop.Driver")
        try home.bundle("Library/QuickLook/Preview.qlgenerator", id: "com.ql.Preview")
        try home.bundle("Library/Screen Savers/Waves.saver", id: "com.saver.Waves")
        try home.bundle("Library/Spotlight/Notes.mdimporter", id: "com.md.Notes")
        try home.bundle("Library/Internet Plug-Ins/Old.plugin", id: "com.web.Old")
        // The wrong extension for its folder, deeper, Apple's, a link, a folder that isn't a bundle.
        try home.bundle("Library/PreferencePanes/Helper.bundle", id: "com.pane.Helper")
        try home.bundle("Library/Audio/Plug-Ins/VST3/Vendor/Deep.vst3", id: "com.synth.Deep")
        try home.bundle("Library/QuickLook/Apple.qlgenerator", id: "com.apple.qlgenerator.Thing")
        let elsewhere = try home.bundle("Elsewhere/Linked.saver", id: "com.saver.Linked")
        try FileManager.default.createSymbolicLink(at: home.path("Library/Screen Savers/Linked.saver"), withDestinationURL: elsewhere)
        try FileManager.default.createDirectory(at: home.path("Library/Spotlight/ExtensionsCache"), withIntermediateDirectories: true)

        let plugins = AppCatalog.installedPlugins(home: home.url)
        let kinds = Dictionary(uniqueKeysWithValues: plugins.map { ($0.url.lastPathComponent, $0.kind) })
        #expect(kinds == ["Pane.prefPane": .preferencePane, "Synth.vst3": .vst3, "Synth.component": .audioUnit, "Loop.driver": .audioDriver,
                          "Preview.qlgenerator": .quickLook, "Waves.saver": .screenSaver, "Notes.mdimporter": .spotlight,
                          "Old.plugin": .internetPlugin])
        #expect(plugins.first { $0.kind == .preferencePane }?.name == "Pane")
    }

    @Test func aBundleIDSharedByAnAppAndAPluginKeepsTheirSupportFiles() throws {
        let home = try TemporaryDirectory()
        try home.bundle("Applications/Synth.app", id: "com.synth.Synth")
        try home.bundle("Library/Audio/Plug-Ins/VST3/Synth.vst3", id: "com.synth.Synth")
        try home.bundle("Library/Audio/Plug-Ins/VST/Other.vst", id: "com.other.Other")
        let bundles = AppCatalog.installedBundles(in: [home.path("Applications")], home: home.url)
        #expect(bundles.count == 3)
        #expect(bundles.filter(\.hasDuplicateBundleID).map(\.url.lastPathComponent).sorted() == ["Synth.app", "Synth.vst3"])
    }

    @Test func removalAllowsAPluginOnlyDirectlyInItsFolder() throws {
        let home = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url)
        let synth = try home.bundle("Library/Audio/Plug-Ins/VST3/Synth.vst3", id: "com.synth.Synth")
        let pane = try home.bundle("Library/PreferencePanes/Pane.prefPane", id: "com.pane.Pane")
        #expect(policy.check(synth, scope: .application, reviewed: Fingerprint(url: synth)) == nil)
        #expect(policy.check(pane, scope: .application, reviewed: nil) == nil)

        let deep = try home.bundle("Library/Audio/Plug-Ins/VST3/Vendor/Deep.vst3", id: "com.synth.Deep")
        let wrongFolder = try home.bundle("Library/Audio/Plug-Ins/VST3/Synth.component", id: "com.synth.AU")
        for url in [home.path("Library/Audio/Plug-Ins/VST3"), deep, wrongFolder, synth.appending(path: "Contents"),
                    home.path("Library/PreferencePanes"), try home.write(bytes: 100, to: "Library/Preferences/com.pane.Pane.plist")] {
            #expect(policy.check(url, scope: .application, reviewed: nil) == .outsideAllowedFolders, "\(url.path)")
        }
        let file = try home.write(bytes: 100, to: "Library/QuickLook/Fake.qlgenerator")
        #expect(policy.check(file, scope: .application, reviewed: nil) == .unsupportedKind)
        // Apps keep their own rules.
        let app = try home.bundle("Applications/Vendor/Tool.app", id: "com.vendor.Tool")
        #expect(policy.check(app, scope: .application, reviewed: nil) == nil)
    }
}

struct SystemLeftoverTests {
    /// An app that names a privileged helper and bundles a launch agent, and a fake /Library with its files and others'.
    private func setUp() throws -> (root: TemporaryDirectory, library: TemporaryDirectory, app: InstalledApp) {
        let root = try TemporaryDirectory(), library = try TemporaryDirectory()
        let url = try root.bundle("Apps/Orb.app", id: "dev.example.Orb",
                                  info: ["CFBundleName": "Orb", "SMPrivilegedExecutables": ["dev.example.helperd": "anchor apple generic"]])
        try root.plist("Apps/Orb.app/Contents/Library/LaunchAgents/dev.example.agent.plist", ["Label": "dev.example.agent"])
        let helpers = library.path("PrivilegedHelperTools").path(percentEncoded: false)
        try library.plist("LaunchDaemons/dev.example.helperd.plist", ["Label": "dev.example.helperd", "Program": helpers + "/dev.example.helperd"])
        try library.plist("LaunchDaemons/dev.example.Orb.updater.plist",
                          ["Label": "dev.example.Orb.updater", "ProgramArguments": [helpers + "/dev.example.updater", "--run"]])
        try library.plist("LaunchDaemons/dev.example.Orb.wrong.plist", ["Label": "com.other.Thing"])
        try library.plist("LaunchDaemons/dev.example.OrbPro.plist", ["Label": "dev.example.OrbPro"])
        try library.plist("LaunchDaemons/com.apple.thing.plist", ["Label": "com.apple.thing"])
        try library.plist("LaunchAgents/dev.example.agent.plist", ["Label": "dev.example.agent"])
        try library.write(bytes: 4_096, to: "PrivilegedHelperTools/dev.example.helperd")
        try library.write(bytes: 4_096, to: "PrivilegedHelperTools/dev.example.updater")
        try library.write(bytes: 4_096, to: "PrivilegedHelperTools/dev.example.Orb.tool")
        try library.plist("Preferences/dev.example.Orb.plist", ["key": "value"])
        try library.plist("Preferences/dev.example.OrbPro.plist", ["key": "value"])
        for folder in ["Application Support/dev.example.Orb", "Application Support/Orb", "Application Support/Apple", "Logs/Orb"] {
            try library.write(bytes: 4_096, to: folder + "/data")
        }
        let app = InstalledApp(url: url, name: "Orb", bundleID: "dev.example.Orb", version: "1.0")
        return (root, library, app)
    }

    private func names(_ items: [JunkItem]) -> Set<String> {
        Set(items.map { $0.url.deletingLastPathComponent().lastPathComponent + "/" + $0.name })
    }

    @Test func findsAnAppsFilesInLibraryByExactNamesAndLabels() throws {
        let (root, library, app) = try setUp()
        // The app's bundle lives in `root`.
        defer { withExtendedLifetime(root) {} }
        let finder = SystemLeftoverFinder(library: library.url, exclusions: Exclusions([]))
        let verified = CodeSignature(kind: .developerID, isValid: true, identifier: "dev.example.Orb", matchesBundleID: true)

        let found = finder.leftovers(for: app, signature: verified)
        #expect(names(found) == ["LaunchDaemons/dev.example.helperd.plist", "LaunchDaemons/dev.example.Orb.updater.plist",
                                 "LaunchAgents/dev.example.agent.plist", "PrivilegedHelperTools/dev.example.helperd",
                                 "PrivilegedHelperTools/dev.example.updater", "Preferences/dev.example.Orb.plist",
                                 "Application Support/dev.example.Orb", "Application Support/Orb", "Logs/Orb"])
        // They belong to the administrator: never selected, always marked.
        #expect(found.allSatisfy { !$0.selectedByDefault && $0.note == SystemLeftoverFinder.passwordNote && $0.fingerprint != nil })

        // Without a verified signature, nothing is matched by name.
        let unsigned = names(finder.leftovers(for: app, signature: CodeSignature(kind: .unsigned, isValid: false)))
        #expect(!unsigned.contains("Application Support/Orb") && !unsigned.contains("Logs/Orb") && unsigned.contains("Application Support/dev.example.Orb"))
    }

    @Test func leavesWhatAnotherInstalledAppClaims() throws {
        let (root, library, app) = try setUp()
        let otherURL = try root.bundle("Apps/Other.app", id: "com.other.App",
                                       info: ["SMPrivilegedExecutables": ["dev.example.helperd": "anchor apple generic"]])
        let other = InstalledApp(url: otherURL, name: "Orb", bundleID: "com.other.App", version: nil)
        try library.plist("LaunchDaemons/dev.example.Orb.shared.plist",
                          ["Label": "dev.example.Orb.shared", "AssociatedBundleIdentifiers": ["com.other.App"]])
        try library.plist("LaunchDaemons/dev.example.Orb.runner.plist",
                          ["Label": "dev.example.Orb.runner", "Program": otherURL.appending(path: "Contents/MacOS/runner").path(percentEncoded: false)])
        let verified = CodeSignature(kind: .developerID, isValid: true, identifier: "dev.example.Orb", matchesBundleID: true)

        let found = names(SystemLeftoverFinder(library: library.url, exclusions: Exclusions([])).leftovers(for: app, signature: verified, otherApps: [other]))
        // The helper the other app also names, jobs that name it or run from it, and a folder with its name stay.
        for kept in ["LaunchDaemons/dev.example.helperd.plist", "PrivilegedHelperTools/dev.example.helperd", "LaunchDaemons/dev.example.Orb.shared.plist",
                     "LaunchDaemons/dev.example.Orb.runner.plist", "Application Support/Orb", "Logs/Orb"] {
            #expect(!found.contains(kept), "\(kept)")
        }
        #expect(found.contains("LaunchDaemons/dev.example.Orb.updater.plist") && found.contains("Preferences/dev.example.Orb.plist"))
    }

    @Test func neverForAppleOrAnAppWithoutAnIDOfItsOwn() throws {
        let (root, library, app) = try setUp()
        defer { withExtendedLifetime(root) {} }
        let finder = SystemLeftoverFinder(library: library.url, exclusions: Exclusions([]))
        let apple = InstalledApp(url: app.url, name: "Thing", bundleID: "com.apple.thing", version: nil)
        #expect(finder.leftovers(for: apple).isEmpty)
        var twin = app
        twin.hasDuplicateBundleID = true
        #expect(finder.leftovers(for: twin).isEmpty)
        #expect(finder.leftovers(for: InstalledApp(url: app.url, name: "Orb", bundleID: nil, version: nil)).isEmpty)
    }

    @Test func removalAllowsOnlyTheShapesEachFolderHolds() throws {
        let home = try TemporaryDirectory(), library = try TemporaryDirectory()
        var policy = RemovalPolicy(home: home.url)
        policy.systemLibrary = library.url.path(percentEncoded: false).trimmingSuffix("/")
        let allowed = [try library.plist("LaunchDaemons/dev.example.helperd.plist", ["Label": "dev.example.helperd"]),
                       try library.write(bytes: 100, to: "PrivilegedHelperTools/dev.example.helperd"),
                       try library.write(bytes: 100, to: "Application Support/Orb/data").deletingLastPathComponent(),
                       try library.write(bytes: 100, to: "Logs/Orb.log"), try library.plist("Preferences/dev.example.Orb.plist", ["a": 1])]
        for url in allowed {
            #expect(policy.check(url, scope: .systemLeftover, reviewed: Fingerprint(url: url)) == nil, "\(url.path)")
            #expect(policy.check(url, scope: .systemLeftover, reviewed: nil, permanently: true) == .outsideAllowedFolders, "\(url.path)")
            // No other scope reaches /Library.
            #expect(policy.check(url, scope: .appLeftover, reviewed: nil) == .outsideAllowedFolders, "\(url.path)")
        }
        let refused = [try library.write(bytes: 100, to: "LaunchDaemons/notes.txt"), try library.plist("LaunchDaemons/Sub/x.plist", ["a": 1]),
                       library.path("LaunchDaemons"), try library.write(bytes: 100, to: "Application Support/com.apple.TCC/TCC.db").deletingLastPathComponent(),
                       try library.write(bytes: 100, to: "Application Support/Apple/data").deletingLastPathComponent(),
                       try library.write(bytes: 100, to: "Application Support/Orb/data"), try library.write(bytes: 100, to: "Extensions/Driver.kext")]
        for url in refused {
            #expect(policy.check(url, scope: .systemLeftover, reviewed: nil) == .outsideAllowedFolders, "\(url.path)")
        }
        let folder = library.path("PrivilegedHelperTools/dev.example.folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        #expect(policy.check(folder, scope: .systemLeftover, reviewed: nil) == .unsupportedKind)
    }
}

struct FinderBatchTests {
    /// Moves items into `.Trash` inside the temporary folder, as Finder would into the real one, recording each batch.
    private func fakeFinder(in home: TemporaryDirectory, calls: FinderCalls) throws -> @Sendable ([URL]) throws -> [URL?] {
        let trash = home.path(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return { urls in
            calls.add(urls)
            return try urls.map { url in
                let destination = trash.appending(path: url.lastPathComponent)
                try FileManager.default.moveItem(at: url, to: destination)
                return destination
            }
        }
    }

    private func plan(_ urls: [URL], createdAt: Date = .now) -> CleanupPlan {
        CleanupPlan(requests: urls.map { Cleaner.Request(url: $0, reviewed: Fingerprint(url: $0)) }, scope: .systemLeftover, createdAt: createdAt)
    }

    @Test func handsEverythingCheckedToFinderInOneRequest() throws {
        let home = try TemporaryDirectory(), library = try TemporaryDirectory()
        var policy = RemovalPolicy(home: home.url)
        policy.systemLibrary = library.url.path(percentEncoded: false).trimmingSuffix("/")
        let daemon = try library.plist("LaunchDaemons/dev.example.helperd.plist", ["Label": "dev.example.helperd"])
        let helper = try library.write(bytes: 4_096, to: "PrivilegedHelperTools/dev.example.helperd")
        let preferences = try library.plist("Preferences/dev.example.Orb.plist", ["a": 1])
        let reviewed = plan([daemon, helper, preferences])
        // Changed after the review: refused, and never handed to Finder.
        try library.write(bytes: 8_192, to: "PrivilegedHelperTools/dev.example.helperd")
        let calls = FinderCalls()

        let outcome = Cleaner.removeThroughFinder([daemon, helper, preferences], reviewedIn: reviewed, policy: policy,
                                                  finderTrash: try fakeFinder(in: home, calls: calls))
        #expect(calls.all == [[daemon, preferences]])
        #expect(outcome.removed == [daemon, preferences] && outcome.failures.map(\.url) == [helper])
        #expect(outcome.entries.count == 2 && outcome.entries.allSatisfy { $0.identity != nil && $0.scope == "systemLeftover" })
    }

    @Test func aCancelledPasswordPromptLeavesEverything() throws {
        let home = try TemporaryDirectory(), library = try TemporaryDirectory()
        var policy = RemovalPolicy(home: home.url)
        policy.systemLibrary = library.url.path(percentEncoded: false).trimmingSuffix("/")
        let daemon = try library.plist("LaunchDaemons/dev.example.helperd.plist", ["Label": "dev.example.helperd"])

        let cancelled = Cleaner.removeThroughFinder([daemon], reviewedIn: plan([daemon]), policy: policy,
                                                    finderTrash: { _ in throw FinderTrash.Failure.cancelled })
        #expect(cancelled.removed.isEmpty && cancelled.failures.first?.isCancelled == true)
        #expect(cancelled.failures.first?.message == "The password prompt was cancelled.")
        #expect(FileManager.default.fileExists(atPath: daemon.path))

        // A review over 10 minutes old reaches nothing, not even Finder.
        let calls = FinderCalls()
        let expired = Cleaner.removeThroughFinder([daemon], reviewedIn: plan([daemon], createdAt: .now.addingTimeInterval(-3_600)), policy: policy,
                                                  finderTrash: try fakeFinder(in: home, calls: calls))
        #expect(calls.all.isEmpty && expired.removed.isEmpty && expired.failures.count == 1)
    }

    @Test func passesThePathsAsArgumentsAndReadsWhereEachLanded() throws {
        let received = FinderCalls()
        let paths = ["/Library/LaunchDaemons/dev.example.helperd.plist", "/Library/Application Support/Orb \"Pro\""]
        let landed = try FinderTrash.trashAll(paths.map { URL(filePath: $0) }) { arguments in
            #expect(Array(arguments.dropLast(2)) == FinderTrash.listScript.flatMap { ["-e", $0] })
            received.add(arguments.suffix(2).map { URL(filePath: $0) })
            return FinderTrash.Result(status: 0, output: "/Users/me/.Trash/dev.example.helperd.plist\n\n", error: "")
        }
        #expect(received.all.first?.map { $0.path(percentEncoded: false) } == paths)
        #expect(landed.count == 2 && landed[0]?.lastPathComponent == "dev.example.helperd.plist" && landed[1] == nil)
        #expect(throws: FinderTrash.Failure.cancelled) {
            try FinderTrash.trashAll([URL(filePath: paths[0])]) { _ in
                FinderTrash.Result(status: 1, output: "", error: "0:1: execution error: User canceled. (-128)")
            }
        }
    }

    /// Compiled only, never run, so Finder is not asked; and no variable is named like a Finder term.
    @Test func listScriptCompilesAndAvoidsFinderTerms() throws {
        let folder = try TemporaryDirectory()
        let source = folder.path("trash-all.applescript")
        try FinderTrash.listScript.joined(separator: "\n").write(to: source, atomically: true, encoding: .utf8)
        let compile = Process()
        compile.executableURL = URL(filePath: "/usr/bin/osacompile")
        compile.arguments = ["-o", folder.path("trash-all.scpt").path(percentEncoded: false), source.path(percentEncoded: false)]
        try compile.run()
        compile.waitUntilExit()
        #expect(compile.terminationStatus == 0)

        let assigned = FinderTrash.listScript.compactMap { line in line.firstMatch(of: /set (\w+) to/).map { String($0.1) } }
            + FinderTrash.listScript.compactMap { line in line.firstMatch(of: /repeat with (\w+) in/).map { String($0.1) } }
        let finderTerms: Set<String> = ["target", "item", "file", "folder", "selection", "container", "window", "disk", "path", "name"]
        #expect(!assigned.isEmpty && assigned.allSatisfy { !finderTerms.contains($0.lowercased()) })
    }
}

/// Read-only look at the real apps' and plug-ins' files in /Library; removes nothing.
/// `DONDEP_PROBE=1 swift test --filter SystemLeftoverProbe`
struct SystemLeftoverProbe {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_PROBE"] != nil))
    func printsFilesInLibraryOfInstalledApps() {
        let bundles = AppCatalog.installedBundles()
        print("PROBE \(bundles.count) bundles, \(bundles.filter(\.kind.isPlugin).count) plug-ins")
        let finder = SystemLeftoverFinder()
        for app in bundles {
            let start = Date.now
            let found = finder.leftovers(for: app, signature: CodeSignature.check(app).signature, otherApps: bundles.filter { $0.id != app.id })
            let elapsed = Int(Date.now.timeIntervalSince(start) * 1_000)
            guard !found.isEmpty || app.kind.isPlugin else { continue }
            print("PROBE \(app.name) [\(app.bundleID ?? "-")] \(app.kind.title), \(elapsed) ms")
            for item in found { print("PROBE   \(item.url.path(percentEncoded: false)) \(ByteFormat.string(item.size))") }
        }
    }
}
