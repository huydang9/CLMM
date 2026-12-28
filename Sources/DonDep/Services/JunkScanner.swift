import Darwin
import Foundation

/// The conditions that decide what starts selected: who a cache belongs to, whether it is in use, and how recently it changed.
enum JunkRules {
    /// Top-level folders shared by several apps from one vendor or tool. Compared case-insensitively.
    static let sharedVendorNames: Set<String> = ["google", "microsoft", "adobe", "jetbrains", "mozilla", "homebrew", "pip", "npm", "yarn"]
    static let applePrefix = "com.apple."
    /// A log or temporary item must have gone this long without any file inside changing: a log of a recent problem may
    /// still be needed, and a temporary file may belong to work in progress.
    static let minimumIdleDays = 7
    /// Kinds whose items must have gone `minimumIdleDays` without a change to start selected.
    static let idleKinds: Set<JunkKind> = [.userLogs, .temporaryFiles]
    /// A cache only has to go a day without a change: apps rebuild caches, and a cache an app is using shows up as the
    /// app running (or a program using its folder), not by its age.
    static let minimumCacheIdleHours = 24
    static let cacheKinds: Set<JunkKind> = [.userCaches, .containerCaches, .browserCaches, .developerCaches]

    /// An update an app's updater downloaded and has not installed yet (Squirrel's `*.ShipIt`, electron-updater's
    /// `*-updater`): the app downloads it again, so its age doesn't matter, only whether the updater runs.
    static func isUpdateDownload(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.hasSuffix(".shipit") || lowered.hasSuffix("-updater")
    }

    /// Named like a bundle ID (`RemovedAppFinder.isBundleIDShaped`), and neither Apple's, Shortcuts' (`is.workflow.*`)
    /// nor CLMM's own: an app of someone else's, where macOS keeps things by bundle ID.
    static func isThirdPartyID(_ name: String) -> Bool {
        let folded = name.lowercased()
        guard RemovedAppFinder.isBundleIDShaped(name), !LeftoverFinder.isAppleName(name) else { return false }
        return !(RemovedAppFinder.appleLegacyPrefixes + RemovedAppFinder.ownIDs.map { $0.lowercased() }).contains {
            folded == $0 || folded.hasPrefix($0 + ".")
        }
    }

    /// `id` and the shorter bundle IDs it starts with, of at least 3 parts, so what a helper (`com.vendor.App.helper`)
    /// keeps is held back while its app runs too.
    static func ownerIDs(of id: String) -> [String] {
        let parts = id.split(separator: ".")
        let shortest = RemovedAppFinder.minimumComponents
        return [id] + (parts.count > shortest ? (shortest ..< parts.count).map { parts.prefix($0).joined(separator: ".") } : [])
    }

    /// True when a running app's bundle ID is `name` or one of its helpers (`name.helper`).
    static func isInUse(_ name: String, runningBundleIDs: Set<String>) -> Bool {
        let name = name.lowercased()
        return runningBundleIDs.contains { $0 == name || $0.hasPrefix(name + ".") }
    }

    /// Why an item is in use right now: its name or one of `appIDs` belongs to a running app, or one of `tools` (command
    /// names, the first one being the tool's own) is running. Nil when nothing it belongs to runs.
    static func inUseReason(name: String, appIDs: [String] = [], tools: [String] = [],
                            runningBundleIDs: Set<String>, runningTools: Set<String> = []) -> String? {
        if ([name] + appIDs).contains(where: { isInUse($0, runningBundleIDs: runningBundleIDs) }) {
            return String(localized: "App is running")
        }
        if let tool = tools.first, tools.contains(where: { runningTools.contains($0.lowercased()) }) {
            return String(localized: "\(tool) is running")
        }
        return nil
    }

    /// Why an item should start unselected, or nil when it is safe to pre-select.
    /// `isLog` puts an item of another kind (Xcode's device logs) under the log rule.
    static func holdReason(name: String, kind: JunkKind, newestModification: Date?, runningBundleIDs: Set<String>,
                           appIDs: [String] = [], tools: [String] = [], runningTools: Set<String> = [],
                           isLog: Bool = false, now: Date = .now) -> String? {
        if kind == .trash { return String(localized: "Deleted permanently") }
        let lowered = name.lowercased()
        if lowered.hasPrefix(applePrefix) { return String(localized: "Used by macOS") }
        if sharedVendorNames.contains(lowered) { return String(localized: "Shared by several apps") }
        if let reason = inUseReason(name: name, appIDs: appIDs, tools: tools, runningBundleIDs: runningBundleIDs,
                                    runningTools: runningTools) { return reason }
        if idleKinds.contains(kind) || isLog, let newest = newestModification, newest > idleSince(now) {
            return String(localized: "Used in the last \(minimumIdleDays) days")
        }
        if cacheKinds.contains(kind), !(kind == .userCaches && isUpdateDownload(name)), let newest = newestModification,
           newest > now.addingTimeInterval(-Double(minimumCacheIdleHours) * 3_600) {
            return String(localized: "Used in the last 24 hours")
        }
        return nil
    }

    static func idleSince(_ now: Date = .now) -> Date { now.addingTimeInterval(-Double(minimumIdleDays) * 86_400) }
}

/// Finds removable files in well-known per-user junk locations: the home folder and the user's own temporary folder.
struct JunkScanner: Sendable {
    /// A folder whose children each become one item, or with `isWholeFolder` one item itself. A folder of children is
    /// also where `RemovalPolicy` lets cleaning remove things; a whole folder, or a folder whose path has a "*", only
    /// lets it remove exactly an item of that shape (`exactItemFolder`), never anything beside it.
    struct Source: Sendable {
        let kind: JunkKind
        /// Relative to the home folder. A "*" component matches any one folder name (`.gem/ruby/*/cache`).
        let directory: String
        var holdReason: String? = nil
        var isWholeFolder = false
        /// Command names whose running holds the items back, the tool's own name first.
        var tools: [String] = []
        /// Sizes count only data no other path links to or clones, what removing really frees (the pnpm store).
        var countsPrivateData = false
        /// Gradle wrapper distributions: the newest version is held back.
        var keepsNewestGradle = false
        /// Children every project shares, listed but held back (Xcode's module and symbol caches in DerivedData).
        var sharedChildren: Set<String> = []
        /// Bundle IDs whose running holds the items back.
        var appIDs: [String] = []
        /// Logs kept by another kind's tool, held back for `JunkRules.minimumIdleDays` after a change.
        var isLog = false
        /// Why its items never start selected (a store every project downloads again), shown unless its tool runs.
        var unselectedNote: String? = nil
        /// When not empty, `unselectedNote` applies only to the children of these names.
        var unselectedChildren: Set<String> = []
        /// `unselectedNote` applies only to folders: an installed browser is a folder, while a file beside it is an
        /// archive an interrupted install left behind, a cache like any other.
        var notesFoldersOnly = false
        /// The tool it belongs to, shown with each item whose own name ("repository", "cache") says little.
        var owner: String? = nil
        /// Children whose names start with a dot are left out (Playwright's `.links`, its record of who uses each browser).
        var skipsHiddenNames = false
    }

    /// Command names of tools that run as a script or a Java class (`RunningTools.nameTokens`), the tool's own name first.
    private static let gradleTools = ["gradle", "GradleDaemon", "GradleWrapperMain"]
    private static let mavenTools = ["mvn", "mvnd", "org.codehaus.plexus.classworlds.launcher.Launcher"]
    private static let dotnetTools = ["dotnet", "nuget", "msbuild"]
    private static let sbtTools = ["sbt", "sbtn", "sbt-launch", "xsbt.boot.Boot"]
    private static let gemTools = ["gem", "bundle", "bundler"]
    /// The analysis server runs from the Dart SDK, as `dart language-server` or an AOT snapshot.
    private static let dartTools = ["dart", "flutter", "dartaotruntime", "analysis_server", "analysis_server_aot"]
    private static let jetBrainsJava = ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]

    static var sharedStoreNote: String { String(localized: "Every project downloads it again") }
    static var testBrowserNote: String { String(localized: "Tests need it installed again") }

    static let userCachesDirectory = "Library/Caches"

    static let sources: [Source] = [
        Source(kind: .userCaches, directory: userCachesDirectory),
        Source(kind: .userLogs, directory: "Library/Logs"),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/DerivedData", sharedChildren: ["ModuleCache.noindex", "SymbolCache.noindex"]),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/iOS DeviceSupport"),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/macOS DeviceSupport"),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/watchOS DeviceSupport"),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/tvOS DeviceSupport"),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/visionOS DeviceSupport"),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/DocumentationCache"),
        // Crash and diagnostic logs Xcode copied from each device, one folder per device ("iOS Device Logs" before Xcode 15).
        Source(kind: .xcode, directory: "Library/Developer/Xcode/iOS Device Logs", appIDs: [DarwinCache.xcodeID], isLog: true),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/DeviceLogs", appIDs: [DarwinCache.xcodeID], isLog: true),
        Source(kind: .xcode, directory: "Library/Developer/CoreSimulator/Caches"),
        Source(kind: .xcode, directory: "Library/Developer/Xcode/Archives", holdReason: String(localized: "Needed to resubmit builds")),
        Source(kind: .developerCaches, directory: ".npm/_cacache"),
        // Packages npx downloaded to run a command once, one folder each. An MCP server npx started runs from its folder,
        // which `pathsInUse` holds back.
        Source(kind: .developerCaches, directory: ".npm/_npx"),
        Source(kind: .developerCaches, directory: ".bun/install/cache"),
        // Package manager versions Corepack downloaded; it downloads one again when a project asks for it.
        Source(kind: .developerCaches, directory: ".cache/node/corepack", tools: ["corepack"]),
        // modules-2 holds every dependency Gradle downloaded, shared by all projects; the rest (transforms, build cache,
        // per-version caches) Gradle rebuilds from it.
        Source(kind: .developerCaches, directory: ".gradle/caches", tools: gradleTools, unselectedNote: sharedStoreNote,
               unselectedChildren: ["modules-2"], owner: "Gradle"),
        Source(kind: .developerCaches, directory: ".gradle/wrapper/dists", tools: gradleTools, keepsNewestGradle: true),
        // Each version's daemon logs and registry; Gradle itself deletes the logs after 14 days.
        Source(kind: .developerCaches, directory: ".gradle/daemon", tools: gradleTools, isLog: true, owner: "Gradle"),
        // Downloaded artifacts, and also what `mvn install` put there, which only a build brings back. Beside it in ~/.m2
        // are settings.xml and its credentials, which removal never reaches.
        Source(kind: .developerCaches, directory: ".m2/repository", isWholeFolder: true, tools: mavenTools, appIDs: jetBrainsJava,
               unselectedNote: String(localized: "Also holds what you installed with mvn install"), owner: "Maven"),
        // The global packages folder builds read packages from; restoring brings it back. NuGet.Config is elsewhere.
        Source(kind: .developerCaches, directory: ".nuget/packages", isWholeFolder: true, tools: dotnetTools,
               appIDs: ["com.jetbrains.rider"], unselectedNote: sharedStoreNote, owner: "NuGet"),
        // NuGet's HTTP cache, under its newer and older names.
        Source(kind: .developerCaches, directory: ".local/share/NuGet/http-cache", isWholeFolder: true, tools: dotnetTools,
               appIDs: ["com.jetbrains.rider"], owner: "NuGet"),
        Source(kind: .developerCaches, directory: ".local/share/NuGet/v3-cache", isWholeFolder: true, tools: dotnetTools,
               appIDs: ["com.jetbrains.rider"], owner: "NuGet"),
        // The SDK manager's downloads; ~/.android also holds the debug signing key, adb's key and the emulators, never reached.
        Source(kind: .developerCaches, directory: ".android/cache", isWholeFolder: true, tools: ["sdkmanager", "SdkManagerCli", "avdmanager"],
               appIDs: ["com.google.android.studio"], owner: "Android SDK"),
        // The Dart analysis server's cached results (.analysis-driver and the like), rebuilt on the next analysis.
        Source(kind: .developerCaches, directory: ".dartServer", tools: dartTools, owner: "Dart"),
        // The packages pub downloaded (from pub.dev and from Git), which every Dart and Flutter project reads in place
        // until `pub get` downloads them again. Packages activated with `pub global` (bin, global_packages) stay.
        Source(kind: .developerCaches, directory: ".pub-cache/hosted", isWholeFolder: true, tools: dartTools,
               unselectedNote: sharedStoreNote, owner: "Dart"),
        Source(kind: .developerCaches, directory: ".pub-cache/git", isWholeFolder: true, tools: dartTools,
               unselectedNote: sharedStoreNote, owner: "Dart"),
        // Hex's package tarballs (~/.hex/packages/hexpm); projects keep their own copy in deps/. hex.config, with the
        // API key, and Mix's archives (Hex itself) stay.
        Source(kind: .developerCaches, directory: ".hex/packages", tools: ["mix"], owner: "Hex"),
        // Ivy's resolution cache, shared by every project; ~/.ivy2/local (what `publishLocal` put there) is never reached.
        Source(kind: .developerCaches, directory: ".ivy2/cache", isWholeFolder: true, tools: sbtTools + ["ant"],
               appIDs: jetBrainsJava, unselectedNote: sharedStoreNote, owner: "Ivy"),
        // The Scala and sbt versions the launcher downloaded; ~/.sbt/1.0 holds your global settings and plugins.
        Source(kind: .developerCaches, directory: ".sbt/boot", tools: sbtTools, appIDs: jetBrainsJava, owner: "sbt"),
        // RubyGems' downloaded .gem archives beside each user install, never the installed gems Ruby runs from, and its
        // index of remote gems.
        Source(kind: .developerCaches, directory: ".gem/ruby/*/cache", isWholeFolder: true, tools: gemTools, owner: "RubyGems"),
        Source(kind: .developerCaches, directory: ".local/share/gem/ruby/*/cache", isWholeFolder: true, tools: gemTools, owner: "RubyGems"),
        Source(kind: .developerCaches, directory: ".gem/specs", isWholeFolder: true, tools: gemTools, owner: "RubyGems"),
        Source(kind: .developerCaches, directory: ".cache/gem/specs", isWholeFolder: true, tools: gemTools, owner: "RubyGems"),
        // Browsers Puppeteer and Playwright test with, one version each; a browser running from one is in `pathsInUse`.
        Source(kind: .developerCaches, directory: ".cache/puppeteer/*", tools: ["puppeteer"], unselectedNote: testBrowserNote,
               notesFoldersOnly: true, owner: "Puppeteer", skipsHiddenNames: true),
        Source(kind: .developerCaches, directory: "Library/Caches/ms-playwright", tools: ["playwright"], unselectedNote: testBrowserNote,
               notesFoldersOnly: true, owner: "Playwright", skipsHiddenNames: true),
        Source(kind: .developerCaches, directory: ".cache/pip", tools: ["pip", "pip3"]),
        Source(kind: .developerCaches, directory: "Library/Caches/pip", tools: ["pip", "pip3"]),
        Source(kind: .developerCaches, directory: "Library/Caches/Yarn", tools: ["yarn"]),
        Source(kind: .developerCaches, directory: "Library/Caches/CocoaPods", tools: ["pod"]),
        Source(kind: .developerCaches, directory: "Library/Caches/go-build", isWholeFolder: true, tools: ["go"]),
        Source(kind: .developerCaches, directory: "go/pkg/mod/cache/download", tools: ["go"]),
        // pnpm hard-links (or on APFS clones) store files into every project, so most of the store frees nothing.
        Source(kind: .developerCaches, directory: "Library/pnpm/store", tools: ["pnpm"], countsPrivateData: true),
        Source(kind: .developerCaches, directory: ".cargo/registry/cache", tools: ["cargo"]),
        Source(kind: .developerCaches, directory: ".cargo/registry/src", tools: ["cargo"]),
        Source(kind: .trash, directory: ".Trash"),
    ]

    /// One thing that may become an item, before it is measured.
    struct Candidate: Sendable {
        let kind: JunkKind
        let url: URL
        var holdReason: String? = nil
        var appIDs: [String] = []
        var tools: [String] = []
        var countsPrivateData = false
        /// Left out, rather than held back, unless nothing in it changed for this many days: the user's temporary folder,
        /// macOS's cache folder for the user, Mail's downloads.
        var requiredIdleDays: Int? = nil
        /// Under the log rule whatever its kind (`JunkRules.holdReason`).
        var isLog = false
        /// The app it belongs to, shown with it (`JunkItem.owner`).
        var owner: String? = nil
        /// Why it never starts selected (media an app downloads again), shown unless its app is running or it holds
        /// something on the ignore list.
        var unselectedNote: String? = nil
        /// Shown instead of the file name (`JunkItem.label`).
        var label: String? = nil

        var path: String { CleanupPlan.canonicalPath(url) }
    }

    let home: URL
    let runningBundleIDs: Set<String>
    /// Lowercased command names (`RunningTools.commandNames`).
    let runningTools: Set<String>
    /// Where running programs work and what they run from: an item holding one of these is held back.
    let pathsInUse: PathsInUse
    /// Items on the ignore list are left out; folders holding something on it are listed but held.
    var exclusions: Exclusions = .saved
    /// The user's own temporary folder, canonical. Only set by default when scanning the real home.
    var temporaryFolder: URL?
    /// The temporary folder all users share (/private/tmp), where only this user's items are listed. Only set by default
    /// when scanning the real home.
    var sharedTemporaryFolder: URL?
    /// macOS's cache folder for the user (/private/var/folders/…/C), where only other apps' idle folders are listed. Only
    /// set by default when scanning the real home.
    var userCacheFolder: URL?
    /// Finds Homebrew's download cache (`Homebrew.cacheFolder`); only runs brew by default when scanning the real home.
    var homebrewCache: @Sendable () -> String?
    /// When the oldest running process of a tool started (`RunningTools.oldestStart`), for its session files. Only
    /// asked of this Mac's processes when scanning the real home.
    var oldestStart: @Sendable (String) -> Date?
    /// Where installed apps are looked for, to find the caches of Electron apps: /Applications only for the real home.
    var applicationFolders: [String]
    /// Lists the Trash of each external disk; only set by default when scanning the real home.
    var volumeTrash: VolumeTrashScanner?
    /// Walk the whole home folder for projects, rather than look only in the project folders kept from the last walk
    /// while they are recent (`ProjectScanner.rewalk`).
    var rewalkProjects = false
    private let excludedNames: Set<String>

    init(home: URL = FileFacts.userHome, runningBundleIDs: Set<String> = [], runningTools: Set<String> = [],
         pathsInUse: PathsInUse = PathsInUse()) {
        self.home = home
        self.runningBundleIDs = Set(runningBundleIDs.map { $0.lowercased() })
        self.runningTools = Set(runningTools.map { $0.lowercased() })
        self.pathsInUse = pathsInUse
        // A scan of another home (tests) never reaches the real temporary folder or runs brew.
        let homePath = CleanupPlan.canonicalPath(home)
        let isRealHome = homePath == CleanupPlan.canonicalPath(FileFacts.userHome)
        temporaryFolder = isRealHome ? FileFacts.userTemporaryFolder : nil
        sharedTemporaryFolder = isRealHome ? FileFacts.sharedTemporaryFolder : nil
        userCacheFolder = isRealHome ? FileFacts.userCacheFolder : nil
        if isRealHome {
            homebrewCache = { Homebrew.cacheFolder(home: homePath) }
            oldestStart = { RunningTools.oldestStart(of: $0) }
        } else {
            homebrewCache = { nil }
            oldestStart = { _ in nil }
        }
        applicationFolders = (isRealHome ? ["/Applications"] : []) + [homePath + "/Applications"]
        volumeTrash = isRealHome ? VolumeTrashScanner() : nil
        var excluded: Set<String> = [".DS_Store", ".localized"]
        if let ownID = Bundle.main.bundleIdentifier { excluded.insert(ownID) }
        excludedNames = excluded
    }

    static var containsIgnoredNote: String { String(localized: "Contains ignored items") }

    /// `progress` receives (items measured, total items, name of the last one).
    func scan(progress: (@Sendable (Int, Int, String) async -> Void)? = nil) async -> [JunkCategory] {
        let candidates = findCandidates()
        let running = runningBundleIDs
        let tools = runningTools
        let inUse = pathsInUse
        let exclusions = exclusions
        let total = candidates.count
        async let developerClutter = ProjectScanner(home: home, exclusions: exclusions, pathsInUse: inUse, rewalk: rewalkProjects).scan()
            .map { ($0.kind, $0.item) }
            + LaunchAgentScanner(home: home, exclusions: exclusions).scan().map { (JunkKind.launchAgents, $0) }
            + ChatHistoryScanner(home: home, exclusions: exclusions, pathsInUse: inUse).scan().map { (JunkKind.aiHistory, $0) }
            + BrokenPreferenceScanner(home: home, runningBundleIDs: running, exclusions: exclusions).scan()
                .map { (JunkKind.brokenPreferences, $0) }
        var scanned = await withTaskGroup(of: (name: String, result: (JunkKind, JunkItem)?).self) { group in
            for candidate in candidates {
                group.addTask {
                    let item = Self.item(for: candidate, exclusions: exclusions, runningBundleIDs: running, runningTools: tools,
                                         pathsInUse: inUse)
                    return (candidate.url.lastPathComponent, item.map { (candidate.kind, $0) })
                }
            }
            var results: [(JunkKind, JunkItem)] = []
            var done = 0
            for await entry in group {
                done += 1
                if let result = entry.result { results.append(result) }
                await progress?(done, total, entry.name)
            }
            return results
        }
        scanned += await developerClutter
        scanned += (volumeTrash?.scan(exclusions: exclusions) ?? []).map { (JunkKind.trash, $0) }

        return JunkKind.allCases.compactMap { kind in
            let items = scanned.filter { $0.0 == kind }.map(\.1).sorted { $0.size > $1.size }
            return items.isEmpty ? nil : JunkCategory(kind: kind, items: items)
        }
    }

    /// Measures a candidate and decides whether it starts selected; nil when it is empty or not junk after all.
    private static func item(for candidate: Candidate, exclusions: Exclusions, runningBundleIDs: Set<String>,
                             runningTools: Set<String>, pathsInUse: PathsInUse) -> JunkItem? {
        let measurement = FileSize.measure(candidate.url, privateOnly: candidate.countsPrivateData)
        // A folder holding a Git repository is someone's work, never junk.
        guard measurement.allocated > 0, !measurement.containsGitRepository else { return nil }
        if let days = candidate.requiredIdleDays,
           newestChange(of: candidate, measurement) > Date.now.addingTimeInterval(-Double(days) * 86_400) { return nil }
        let ignored = exclusions.hasExcludedItems(inside: candidate.url) ? containsIgnoredNote : nil
        // A program working in it or running from it (an MCP server in npx's cache) would lose its files mid-run.
        let used = !candidate.kind.deletesPermanently && pathsInUse.contains(candidate.path) ? RunningTools.inUseNote : nil
            // Removal refuses a folder holding a socket or pipe (`RemovalPolicy.Refusal.liveSocket`), so it never
            // starts selected, and says why, rather than being skipped by every clean.
            ?? (!candidate.kind.deletesPermanently && JunkRules.holdsLiveSocket(candidate.path)
                ? RemovalPolicy.Refusal.liveSocket.description : nil)
        let name = candidate.url.lastPathComponent
        let unselected = candidate.unselectedNote.map {
            JunkRules.inUseReason(name: name, appIDs: candidate.appIDs, tools: candidate.tools, runningBundleIDs: runningBundleIDs,
                                  runningTools: runningTools) ?? $0
        }
        let reason = ignored ?? used ?? candidate.holdReason ?? unselected ?? JunkRules.holdReason(
            name: name, kind: candidate.kind, newestModification: measurement.newestModification,
            runningBundleIDs: runningBundleIDs, appIDs: candidate.appIDs, tools: candidate.tools, runningTools: runningTools,
            isLog: candidate.isLog)
        return JunkItem(url: candidate.url, size: measurement.allocated, selectedByDefault: reason == nil, note: reason,
                        fingerprint: Fingerprint(url: candidate.url), appIDs: candidate.appIDs, tools: candidate.tools,
                        owner: candidate.owner, label: candidate.label)
    }

    // MARK: Finding candidates

    /// Every candidate, each path at most once and none inside another: a folder that a source of its own lists (or that
    /// holds such folders) is not listed again as a user cache.
    func findCandidates() -> [Candidate] {
        let home = CleanupPlan.canonicalPath(self.home)
        var found: [Candidate] = []
        // Folders whose contents another source lists, so the user caches must leave them out.
        var claims: [String] = []
        for source in Self.sources where source.directory != Self.userCachesDirectory {
            let directories = source.directory.contains("*") ? Self.folders(matching: source.directory, in: home)
                : [home + "/" + source.directory]
            claims += directories
            for directory in directories where Self.isRealFolder(directory) {
                func candidate(_ url: URL) -> Candidate {
                    let noted = (source.unselectedChildren.isEmpty || source.unselectedChildren.contains(url.lastPathComponent))
                        && (!source.notesFoldersOnly || Self.fileType(CleanupPlan.canonicalPath(url)) == S_IFDIR)
                    return Candidate(kind: source.kind, url: url, holdReason: source.holdReason, appIDs: source.appIDs,
                                     tools: source.tools, countsPrivateData: source.countsPrivateData, isLog: source.isLog,
                                     owner: source.owner, unselectedNote: noted ? source.unselectedNote : nil)
                }
                if source.isWholeFolder {
                    found.append(candidate(URL(filePath: directory)))
                    continue
                }
                var items = FileSize.children(of: URL(filePath: directory))
                    .filter { !source.skipsHiddenNames || !$0.lastPathComponent.hasPrefix(".") }.map(candidate)
                if source.keepsNewestGradle { Self.holdNewestGradle(&items) }
                for index in items.indices where source.sharedChildren.contains(items[index].url.lastPathComponent) {
                    items[index].holdReason = String(localized: "Shared by all projects")
                }
                found += items
            }
        }
        found += browserCandidates(home: home)
        found += containerCandidates(home: home)
        found += mailDownloadCandidates(home: home)
        found += sharedClipboardCandidates(home: home)
        found += AppDataCache.all.map { ($0, home + "/" + $0.location) }.filter { Self.isRealFolder($0.1) }.map { cache, path in
            Candidate(kind: .browserCaches, url: URL(filePath: path), appIDs: cache.appIDs, owner: cache.owner, unselectedNote: cache.note)
        }
        found += electronCandidates(home: home, besides: found.map(\.path))
        found += aiToolCandidates(home: home)
        if let cache = homebrewCache() {
            for folder in Homebrew.downloadFolders.map({ cache + "/" + $0 }) {
                claims.append(folder)
                guard Self.isRealFolder(folder) else { continue }
                // Files only: Cask/ and the cache's top level hold symbolic links into downloads/.
                found += FileSize.children(of: URL(filePath: folder)).filter { Self.fileType(CleanupPlan.canonicalPath($0)) == S_IFREG }
                    .map { Candidate(kind: .developerCaches, url: $0, tools: [Homebrew.tool]) }
            }
        }
        if let temporaryFolder { found += temporaryCandidates(in: CleanupPlan.canonicalPath(temporaryFolder)) }
        if let sharedTemporaryFolder { found += temporaryCandidates(in: CleanupPlan.canonicalPath(sharedTemporaryFolder), isShared: true) }
        if let userCacheFolder { found += userCacheFolderCandidates(in: CleanupPlan.canonicalPath(userCacheFolder)) }
        found += userCacheCandidates(home: home, claims: claims + found.map(\.path), splitOff: found)
        return found.filter { !excludedNames.contains($0.url.lastPathComponent) && !exclusions.excludes($0.url) }
    }

    /// Browser caches in ~/Library/Caches (each matched folder one item) and the cache folders of every Chromium profile.
    private func browserCandidates(home: String) -> [Candidate] {
        var found: [Candidate] = []
        for browser in Browser.all {
            for pattern in browser.caches {
                found += Self.folders(matching: pattern, in: home + "/" + Self.userCachesDirectory)
                    .map { Candidate(kind: .browserCaches, url: URL(filePath: $0), appIDs: [browser.bundleID]) }
            }
            guard let data = browser.dataFolder.map({ home + "/Library/Application Support/" + $0 }), Self.isRealFolder(data) else { continue }
            var profiles = FileSize.children(of: URL(filePath: data)).map(CleanupPlan.canonicalPath)
                .filter { Browser.isProfileName(($0 as NSString).lastPathComponent) }
            if browser.dataFolderIsProfile { profiles.append(data) }
            for profile in profiles {
                for cache in Browser.profileCaches {
                    let path = ([profile] + cache).joined(separator: "/")
                    if Self.isRealFolder(path) { found.append(Candidate(kind: .browserCaches, url: URL(filePath: path), appIDs: [browser.bundleID])) }
                }
            }
        }
        return found
    }

    /// The Chromium caches of installed Electron apps, in the data folder named after the app (matched case-insensitively,
    /// listed with the folder's own spelling), each held back while its app runs. A path a browser already lists is skipped.
    private func electronCandidates(home: String, besides listed: [String]) -> [Candidate] {
        let support = home + "/Library/Application Support"
        guard Self.isRealFolder(support) else { return [] }
        let folders = Dictionary(FileSize.children(of: URL(filePath: support)).map { ($0.lastPathComponent.lowercased(), CleanupPlan.canonicalPath($0)) },
                                 uniquingKeysWith: { first, _ in first })
        var found: [Candidate] = []
        for app in ElectronApp.installed(in: applicationFolders) {
            for data in Set(app.names.compactMap { folders[$0] }) where Self.isRealFolder(data) {
                for cache in ElectronApp.caches {
                    let path = ([data] + cache).joined(separator: "/")
                    guard Self.isRealFolder(path), !(listed + found.map(\.path)).contains(where: {
                        path.isDescendant(orSameAs: $0) || $0.isStrictDescendant(of: path)
                    }) else { continue }
                    found.append(Candidate(kind: .browserCaches, url: URL(filePath: path), appIDs: [app.bundleID]))
                }
            }
        }
        return found
    }

    /// Each child of a sandboxed app's Data/Library/Caches and Data/Library/Logs (under User Log Files), shown with its
    /// app and held back while the app, a helper of it or, for an extension's container, the app it belongs to runs; and
    /// the media caches apps download again. Apple's containers are not even looked into, and nothing reached through a
    /// symbolic link is listed: a container's Data holds links to Desktop, Downloads, Pictures and other folders of the home.
    private func containerCandidates(home: String) -> [Candidate] {
        var found: [Candidate] = []
        let containers = home + AppContainer.containersFolder
        if Self.isRealFolder(containers) {
            var apps: [InstalledApp]?
            for container in FileSize.children(of: URL(filePath: containers)) {
                let id = container.lastPathComponent
                guard !LeftoverFinder.isAppleName(id) else { continue }
                for (kind, inside) in [(JunkKind.containerCaches, AppContainer.cachesFolder), (.userLogs, AppContainer.logsFolder)] {
                    let folder = CleanupPlan.canonicalPath(container) + "/" + inside
                    guard Self.isRealFolder(folder) else { continue }
                    if apps == nil { apps = AppCatalog.installedApps(in: applicationFolders.map { URL(filePath: $0) }) }
                    let app = AppContainer.owner(of: id, among: apps ?? [])
                    let appIDs = AppContainer.appIDs(of: id, owner: app)
                    found += FileSize.children(of: URL(filePath: folder)).filter {
                        let path = CleanupPlan.canonicalPath($0)
                        return [S_IFDIR, S_IFREG].contains(Self.fileType(path)) && FileFacts.realPath(path) == path
                    }.map { Candidate(kind: kind, url: $0, appIDs: appIDs, owner: app?.name ?? id) }
                }
            }
        }
        for media in AppContainer.mediaCaches {
            for location in media.locations {
                found += Self.folders(matching: location, in: home).map {
                    Candidate(kind: .containerCaches, url: URL(filePath: $0), appIDs: media.appIDs, owner: media.owner,
                              unselectedNote: AppContainer.redownloadNote)
                }
            }
        }
        return found
    }

    /// Each attachment Mail saved (`MailDownloads`), a folder or file directly in its Mail Downloads folder, that no
    /// program has open and that holds no socket; listed only once unchanged for `MailDownloads.minimumIdleDays`, never
    /// selected, and named after the attachment when its folder holds just one. Without Full Disk Access the folder
    /// can't be read and nothing is listed (`MailDownloads.accessReport` says so).
    private func mailDownloadCandidates(home: String) -> [Candidate] {
        let folder = home + "/" + MailDownloads.folder
        guard Self.isRealFolder(folder) else { return [] }
        let open = RunningTools.openPaths(under: folder)
        return FileSize.children(of: URL(filePath: folder)).compactMap { url in
            let path = CleanupPlan.canonicalPath(url)
            guard [S_IFDIR, S_IFREG].contains(Self.fileType(path)), FileFacts.realPath(path) == path,
                  !open.contains(where: { $0.isDescendant(orSameAs: path) }), !JunkRules.holdsLiveSocket(path) else { return nil }
            let inside = Self.fileType(path) == S_IFDIR ? FileSize.children(of: url) : []
            return Candidate(kind: .mailDownloads, url: url, appIDs: [MailDownloads.appID], requiredIdleDays: MailDownloads.minimumIdleDays,
                             owner: "Mail", unselectedNote: MailDownloads.note,
                             label: inside.count == 1 ? inside[0].lastPathComponent : nil)
        }
    }

    /// Each copy Universal Clipboard packed (`SharedClipboard`): a file directly in its archives folder that no program
    /// has open. One changed in the last 10 minutes is listed but not selected.
    private func sharedClipboardCandidates(home: String, now: Date = .now) -> [Candidate] {
        let folder = home + "/" + SharedClipboard.folder
        guard Self.isRealFolder(folder) else { return [] }
        let open = RunningTools.openPaths(under: folder)
        let recent = now.addingTimeInterval(-Double(SharedClipboard.minimumIdleMinutes) * 60)
        return FileSize.children(of: URL(filePath: folder)).compactMap { url in
            let path = CleanupPlan.canonicalPath(url)
            guard Self.fileType(path) == S_IFREG, !url.lastPathComponent.hasPrefix("."), !open.contains(path) else { return nil }
            let changed = Fingerprint(path: path).map { Date(timeIntervalSince1970: Double($0.modifiedNanos) / 1e9) } ?? .distantFuture
            return Candidate(kind: .clipboardCopies, url: url, holdReason: changed > recent ? SharedClipboard.recentNote : nil,
                             owner: String(localized: "Universal Clipboard"))
        }
    }

    /// Versions an app keeps of a tool it bundles, one folder each named by its version: all but the newest, never
    /// selected (the app may still fall back to one), and held back while a program runs from it.
    private func olderVersions(in folder: String?, home: String) -> [Candidate] {
        guard let folder, Self.isRealFolder(home + "/" + folder) else { return [] }
        let versions = FileSize.children(of: URL(filePath: home + "/" + folder))
            .filter { Self.isRealFolder(CleanupPlan.canonicalPath($0)) && $0.lastPathComponent.first?.isNumber == true }
            .sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedAscending }
        return versions.dropLast().map {
            Candidate(kind: .aiTools, url: $0, unselectedNote: String(localized: "Older version the app keeps"))
        }
    }

    /// The logs, caches and temporary files of AI coding tools, held back while their tool runs, and the old versions of
    /// Claude Code and Cursor's CLI: never the one its link leads to, and each held back while a process runs it.
    private func aiToolCandidates(home: String) -> [Candidate] {
        var found: [Candidate] = []
        for tool in AITool.all {
            for location in tool.locations {
                found += Self.items(matching: location, in: home).map {
                    Candidate(kind: .aiTools, url: URL(filePath: $0), appIDs: tool.appIDs, tools: tool.tools)
                }
            }
            for location in tool.rebuilt {
                found += Self.items(matching: location, in: home).map { Candidate(kind: .aiTools, url: URL(filePath: $0)) }
            }
            if let folder = tool.sessionFiles, let name = tool.tools.first {
                found += sessionFiles(in: folder, home: home, tool: name)
            }
            found += olderVersions(in: tool.bundledVersions, home: home)
            guard let versions = tool.versions, let active = AITool.activeVersion(versions, home: home) else { continue }
            found += FileSize.children(of: URL(filePath: home + "/" + versions.folder)).compactMap { url in
                let path = CleanupPlan.canonicalPath(url)
                guard FileFacts.realPath(path) == path, path != active else { return nil }
                // A process started before an update may still run this version, under its own name.
                return versions.heldWhileToolRuns
                    ? Candidate(kind: .aiTools, url: url, appIDs: tool.appIDs, tools: tool.tools + [url.lastPathComponent])
                    : Candidate(kind: .aiTools, url: url, tools: [url.lastPathComponent])
            }
        }
        return found
    }

    /// Files a tool's sessions each make when they start, one item each, only those left from sessions that have ended:
    /// one made since the tool's oldest running process started (a few seconds' margin) may be a running session's, so
    /// it isn't junk and isn't listed. At clean time any still listed is held back if the tool runs again.
    private func sessionFiles(in folder: String, home: String, tool: String) -> [Candidate] {
        guard let base = Self.items(matching: folder, in: home).first, Self.isRealFolder(base) else { return [] }
        let files = FileSize.children(of: URL(filePath: base)).map(CleanupPlan.canonicalPath)
            .filter { Self.fileType($0) == S_IFREG && FileFacts.realPath($0) == $0 }
        guard !files.isEmpty else { return [] }
        let since = oldestStart(tool)?.addingTimeInterval(-5)
        return files.compactMap { path in
            let made = (try? FileManager.default.attributesOfItem(atPath: path)[.creationDate] as? Date) ?? .distantFuture
            if let since, made >= since { return nil }
            return Candidate(kind: .aiTools, url: URL(filePath: path))
        }
    }

    /// Claude Code's folder in the shared temporary folder: one folder per project, each holding one folder per session
    /// with its work files. Always in use while any session runs, so each session is listed on its own, and the active
    /// one held back without holding back the rest.
    static var claudeCodeTemporaryFolder: String { "claude-\(getuid())" }

    /// This user's items in a temporary folder that no program has open, holds a socket in, or is named after. In the
    /// user's own folder (thousands of files running apps come and go with) only items unused for
    /// `JunkRules.minimumIdleDays` are listed; in the shared one recent items are listed too, held back.
    private func temporaryCandidates(in folder: String, isShared: Bool = false) -> [Candidate] {
        guard Self.isRealFolder(folder) else { return [] }
        let open = RunningTools.openPaths(under: folder)
        var children = FileSize.children(of: URL(filePath: folder))
        var owners: [URL: String] = [:]
        var labels: [URL: String] = [:]
        let claude = folder + "/" + Self.claudeCodeTemporaryFolder
        if isShared, Self.isRealFolder(claude), let index = children.firstIndex(where: { CleanupPlan.canonicalPath($0) == claude }) {
            children.remove(at: index)
            for url in FileSize.children(of: URL(filePath: claude)) {
                let project = CleanupPlan.canonicalPath(url)
                let sessions = Self.isRealFolder(project) ? FileSize.children(of: url) : []
                // A project's folder holds sessions; anything else (a loose file, a tool's folder) is one item.
                if !sessions.isEmpty, sessions.allSatisfy({ UUID(uuidString: $0.lastPathComponent) != nil }) {
                    let owner = ChatHistoryScanner.owner(project: url.lastPathComponent, profile: nil)
                    let conversations = home.appending(path: ".claude/projects/" + url.lastPathComponent)
                    for session in sessions {
                        children.append(session)
                        owners[session] = owner
                        labels[session] = ChatHistoryScanner.firstQuestion(
                            in: conversations.appending(path: session.lastPathComponent + ".jsonl"))
                    }
                } else {
                    children.append(url)
                    owners[url] = "Claude Code"
                }
            }
        }
        return children.compactMap { url in
            guard isUnused(CleanupPlan.canonicalPath(url), name: url.lastPathComponent, open: open) else { return nil }
            return Candidate(kind: .temporaryFiles, url: url, requiredIdleDays: isShared ? nil : JunkRules.minimumIdleDays,
                             owner: owners[url], label: labels[url])
        }
    }

    /// Other apps' folders and files in macOS's cache folder for the user (`DarwinCache`), with the temporary folder's
    /// checks, listed only once nothing in them changed for `DarwinCache.minimumIdleDays`, shown with their app.
    private func userCacheFolderCandidates(in folder: String) -> [Candidate] {
        guard Self.isRealFolder(folder) else { return [] }
        let open = RunningTools.openPaths(under: folder)
        var apps: [InstalledApp]?
        return FileSize.children(of: URL(filePath: folder)).compactMap { url in
            let path = CleanupPlan.canonicalPath(url), name = url.lastPathComponent
            guard DarwinCache.isItem(path, in: folder), [S_IFDIR, S_IFREG].contains(Self.fileType(path)),
                  isUnused(path, name: name, open: open) else { return nil }
            if apps == nil { apps = AppCatalog.installedApps(in: applicationFolders.map { URL(filePath: $0) }) }
            let app = AppContainer.owner(of: name, among: apps ?? [])
            return Candidate(kind: .userCaches, url: url, appIDs: DarwinCache.appIDs(of: name, owner: app),
                             tools: DarwinCache.isCompilerCache(name) ? DarwinCache.compilerTools : [],
                             requiredIdleDays: DarwinCache.minimumIdleDays, owner: app?.name)
        }
    }

    /// Nothing is using it: owned by the user, not macOS's or a running app's (nor named after one with a suffix), not
    /// open in any of the user's processes (`open`), and neither a socket or FIFO nor a folder holding one within 2 levels.
    private func isUnused(_ path: String, name: String, open: [String]) -> Bool {
        let lowered = name.lowercased()
        var info = stat()
        return lstat(path, &info) == 0 && info.st_uid == getuid()
            && !lowered.hasPrefix(JunkRules.applePrefix)
            && !JunkRules.isInUse(name, runningBundleIDs: runningBundleIDs)
            // Apps also name temporary folders after themselves with a suffix ("com.google.Chrome.sHhiaB").
            && !runningBundleIDs.contains(where: { lowered.hasPrefix($0 + ".") })
            && !open.contains(where: { $0.isDescendant(orSameAs: path) })
            && !JunkRules.holdsLiveSocket(path)
    }

    /// The children of ~/Library/Caches that no other source lists. A folder holding claimed paths (Google holding
    /// Chrome, Homebrew holding its downloads) is split: what lies next to the claimed paths is listed instead, held back
    /// as shared when the folder is a vendor's, and while an app or tool whose cache was split off runs.
    private func userCacheCandidates(home: String, claims allClaims: [String], splitOff found: [Candidate]) -> [Candidate] {
        let caches = home + "/" + Self.userCachesDirectory
        let claims = allClaims.filter { $0.isStrictDescendant(of: caches) }
        return FileSize.children(of: URL(filePath: caches)).flatMap { url -> [Candidate] in
            let path = CleanupPlan.canonicalPath(url)
            if claims.contains(path) { return [] }
            let inside = claims.filter { $0.isStrictDescendant(of: path) }
            guard !inside.isEmpty else { return [Candidate(kind: .userCaches, url: url)] }
            let split = found.filter { $0.path.isStrictDescendant(of: path) }
            let shared = JunkRules.sharedVendorNames.contains(url.lastPathComponent.lowercased())
            return Self.unclaimed(in: path, claims: inside).map {
                Candidate(kind: .userCaches, url: $0, holdReason: shared ? String(localized: "Shared by several apps") : nil,
                          appIDs: Array(Set(split.flatMap(\.appIDs))).sorted(), tools: Array(Set(split.flatMap(\.tools))).sorted())
            }
        }
    }

    /// What lies next to the claimed paths inside `folder`, at every level down to them, so each byte is listed once.
    static func unclaimed(in folder: String, claims: [String]) -> [URL] {
        guard isRealFolder(folder) else { return [] }
        return FileSize.children(of: URL(filePath: folder)).flatMap { url -> [URL] in
            let path = CleanupPlan.canonicalPath(url)
            if claims.contains(path) { return [] }
            if claims.contains(where: { $0.isStrictDescendant(of: path) }) { return unclaimed(in: path, claims: claims) }
            return [url]
        }
    }

    /// The folder an item lies directly in, when `path` is exactly an item of a whole-folder source or of a source whose
    /// folder has a "*" (`.m2/repository`, `.cache/puppeteer/chrome/<version>`), matched component by component; nil
    /// otherwise. This is how removal reaches those items without reaching what lies beside them (~/.m2/settings.xml).
    static func exactItemFolder(of path: String, home: String) -> String? {
        let parent = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        for source in sources where source.kind != .trash && (source.isWholeFolder || source.directory.contains("*")) {
            if source.skipsHiddenNames, name.hasPrefix(".") { continue }
            if matches(source.isWholeFolder ? path : parent, pattern: source.directory, home: home) { return parent }
        }
        return nil
    }

    /// `path` is `pattern` under `home`, where a "*" component matches any one name ("." and ".." never).
    private static func matches(_ path: String, pattern: String, home: String) -> Bool {
        guard path.isStrictDescendant(of: home) else { return false }
        let names = path.dropFirst(home.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        let parts = pattern.split(separator: "/")
        return names.count == parts.count && zip(parts, names).allSatisfy { part, name in
            !name.isEmpty && name != "." && name != ".." && (part.hasSuffix("*") ? name.hasPrefix(part.dropLast()) : name == part)
        }
    }

    /// Real folders (no symbolic link on the way) matching `pattern` under `base`, where a "*" component matches any name
    /// and one ending in "*" the names starting with what comes before it ("account-*").
    static func folders(matching pattern: String, in base: String) -> [String] {
        var paths = [base]
        for component in pattern.split(separator: "/").map(String.init) {
            paths = paths.flatMap { path -> [String] in
                guard component.hasSuffix("*") else { return [path + "/" + component] }
                guard isRealFolder(path) else { return [] }
                return FileSize.children(of: URL(filePath: path)).filter { $0.lastPathComponent.hasPrefix(component.dropLast()) }
                    .map(CleanupPlan.canonicalPath)
            }
        }
        return paths.filter(isRealFolder)
    }

    private static func holdNewestGradle(_ items: inout [Candidate]) {
        let versions = items.map { GradleDistribution.version($0.url.lastPathComponent) }
        guard let newest = versions.compactMap({ $0 }).max(by: GradleDistribution.isOlder) else { return }
        for index in items.indices where versions[index].map({ !GradleDistribution.isOlder($0, than: newest) }) == true {
            items[index].holdReason = String(localized: "Newest version")
        }
    }

    /// The newest change to a temporary item: any file inside it, or the item itself (a folder changes when entries come or go).
    private static func newestChange(of candidate: Candidate, _ measurement: FileSize.Measurement) -> Date {
        var info = stat()
        let own = lstat(candidate.path, &info) == 0 ? info.modified : .distantFuture
        return max(own, measurement.newestModification ?? .distantPast)
    }

    /// Files or real folders matching `pattern` under `base`, reached without symbolic links.
    static func items(matching pattern: String, in base: String) -> [String] {
        let parent = (pattern as NSString).deletingLastPathComponent, name = (pattern as NSString).lastPathComponent
        return (parent.isEmpty ? (isRealFolder(base) ? [base] : []) : folders(matching: parent, in: base)).map { $0 + "/" + name }
            .filter { [S_IFDIR, S_IFREG].contains(fileType($0)) && FileFacts.realPath($0) == $0 }
    }

    /// A folder whose real path is its path, so no symbolic link leads there.
    static func isRealFolder(_ path: String) -> Bool { fileType(path) == S_IFDIR && FileFacts.realPath(path) == path }

    static func fileType(_ path: String) -> mode_t? {
        var info = stat()
        return lstat(path, &info) == 0 ? info.st_mode & S_IFMT : nil
    }
}
