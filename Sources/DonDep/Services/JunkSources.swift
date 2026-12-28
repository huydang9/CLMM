import Darwin
import Foundation

/// Browsers whose caches are offered on their own, mapped to bundle IDs so a cache is held back while its browser runs.
/// Several live inside shared vendor folders (~/Library/Caches/Google, BraveSoftware…), which are split for them.
/// Safari is not here: its caches belong to macOS (`com.apple.*`) and stay held back.
struct Browser: Sendable {
    let bundleID: String
    /// Folders in ~/Library/Caches, relative to it, each one item; a "*" component matches any one folder name.
    let caches: [String]
    /// The Chromium user data folder in ~/Library/Application Support, whose profiles hold more caches.
    var dataFolder: String? = nil
    /// The data folder is itself a profile (Opera) as well as holding Default and Profile N.
    var dataFolderIsProfile = false

    static let all: [Browser] = [
        Browser(bundleID: "com.google.Chrome", caches: ["Google/Chrome"], dataFolder: "Google/Chrome"),
        Browser(bundleID: "com.google.Chrome.beta", caches: ["Google/Chrome Beta"], dataFolder: "Google/Chrome Beta"),
        Browser(bundleID: "com.google.Chrome.dev", caches: ["Google/Chrome Dev"], dataFolder: "Google/Chrome Dev"),
        Browser(bundleID: "com.google.Chrome.canary", caches: ["Google/Chrome Canary"], dataFolder: "Google/Chrome Canary"),
        Browser(bundleID: "org.chromium.Chromium", caches: ["Chromium"], dataFolder: "Chromium"),
        Browser(bundleID: "com.brave.Browser", caches: ["BraveSoftware/Brave-Browser"], dataFolder: "BraveSoftware/Brave-Browser"),
        Browser(bundleID: "com.brave.Browser.beta", caches: ["BraveSoftware/Brave-Browser-Beta"], dataFolder: "BraveSoftware/Brave-Browser-Beta"),
        Browser(bundleID: "com.brave.Browser.nightly", caches: ["BraveSoftware/Brave-Browser-Nightly"],
                dataFolder: "BraveSoftware/Brave-Browser-Nightly"),
        Browser(bundleID: "com.microsoft.edgemac", caches: ["Microsoft Edge"], dataFolder: "Microsoft Edge"),
        Browser(bundleID: "com.microsoft.edgemac.Beta", caches: ["Microsoft Edge Beta"], dataFolder: "Microsoft Edge Beta"),
        Browser(bundleID: "com.microsoft.edgemac.Dev", caches: ["Microsoft Edge Dev"], dataFolder: "Microsoft Edge Dev"),
        Browser(bundleID: "com.microsoft.edgemac.Canary", caches: ["Microsoft Edge Canary"], dataFolder: "Microsoft Edge Canary"),
        Browser(bundleID: "com.vivaldi.Vivaldi", caches: ["Vivaldi", "com.vivaldi.Vivaldi"], dataFolder: "Vivaldi"),
        Browser(bundleID: "company.thebrowser.Browser", caches: ["company.thebrowser.Browser"], dataFolder: "Arc/User Data"),
        Browser(bundleID: "com.operasoftware.Opera", caches: ["com.operasoftware.Opera"], dataFolder: "com.operasoftware.Opera",
                dataFolderIsProfile: true),
        Browser(bundleID: "com.operasoftware.OperaGX", caches: ["com.operasoftware.OperaGX"], dataFolder: "com.operasoftware.OperaGX",
                dataFolderIsProfile: true),
        Browser(bundleID: "org.mozilla.firefox", caches: ["Firefox/Profiles/*/cache2"]),
    ]

    /// Cache folders inside a Chromium profile, relative to it. They are rebuilt on demand and can grow to gigabytes.
    static let profileCaches: [[String]] = [["Code Cache"], ["GPUCache"], ["Service Worker", "CacheStorage"]]

    /// "Default" or "Profile 3", the names Chromium gives the profiles it creates.
    static func isProfileName(_ name: String) -> Bool {
        if name == "Default" { return true }
        guard name.hasPrefix("Profile "), name.count > 8 else { return false }
        return name.dropFirst(8).allSatisfy(\.isASCII) && name.dropFirst(8).allSatisfy(\.isNumber)
    }

    /// The browser data folder whose profile cache `path` is or lies in, matched exactly as the scanner lists them, or nil.
    /// This is the only way the removal policy lets cleaning reach into ~/Library/Application Support.
    static func dataFolder(holding path: String, home: String) -> String? {
        for browser in all {
            guard let folder = browser.dataFolder.map({ home + "/Library/Application Support/" + $0 }),
                  path.isStrictDescendant(of: folder) else { continue }
            let rest = path.dropFirst(folder.count + 1).split(separator: "/").map(String.init)
            var tails: [ArraySlice<String>] = []
            if let profile = rest.first, isProfileName(profile) { tails.append(rest.dropFirst()) }
            if browser.dataFolderIsProfile { tails.append(rest[...]) }
            if tails.contains(where: { tail in profileCaches.contains { tail.starts(with: $0) } }) { return folder }
        }
        return nil
    }
}

/// Apps built on Electron keep Chromium's caches in their own folder in ~/Library/Application Support, named after the
/// app, the way browsers keep them in their profiles.
enum ElectronApp {
    /// Cache folders inside the app's data folder, relative to it, each one item.
    static let caches: [[String]] = [["Cache"], ["Code Cache"], ["GPUCache"], ["DawnCache"], ["DawnWebGPUCache"],
                                     ["DawnGraphiteCache"], ["GraphiteDawnCache"], ["Service Worker", "CacheStorage"]]

    /// An installed Electron app: its bundle ID and the names its data folder may have, lowercased.
    struct Installed: Sendable {
        let bundleID: String
        let names: Set<String>
    }

    /// Electron apps directly in `folders` or one folder down (/Applications/Utilities). Apple's and the browsers' are
    /// left out, and so is an app without a bundle ID, which nothing could hold back while it runs.
    static func installed(in folders: [String]) -> [Installed] {
        let browsers = Set(Browser.all.map { $0.bundleID.lowercased() })
        var apps: [String] = []
        for folder in folders where JunkScanner.isRealFolder(folder) {
            for url in FileSize.children(of: URL(filePath: folder)) {
                let path = CleanupPlan.canonicalPath(url)
                if url.pathExtension == "app" {
                    apps.append(path)
                } else if JunkScanner.isRealFolder(path) {
                    apps += FileSize.children(of: url).filter { $0.pathExtension == "app" }.map(CleanupPlan.canonicalPath)
                }
            }
        }
        return apps.compactMap { app in
            guard JunkScanner.fileType(app + "/Contents/Frameworks/Electron Framework.framework") == S_IFDIR,
                  let info = NSDictionary(contentsOfFile: app + "/Contents/Info.plist"),
                  let bundleID = info["CFBundleIdentifier"] as? String, !bundleID.isEmpty,
                  !bundleID.lowercased().hasPrefix(JunkRules.applePrefix), !browsers.contains(bundleID.lowercased()) else { return nil }
            let names = [info["CFBundleName"], info["CFBundleDisplayName"], ((app as NSString).lastPathComponent as NSString).deletingPathExtension]
                .compactMap { $0 as? String }.filter { !$0.isEmpty && !$0.contains("/") }.map { $0.lowercased() }
            return Installed(bundleID: bundleID, names: Set(names))
        }
    }
}

/// Caches and logs sandboxed apps (App Store apps and many others) keep inside their own container, which ~/Library/Caches
/// and ~/Library/Logs never show, and the media caches of chat apps. Containers stay protected: removal reaches only these
/// exact shapes, never a container, its Caches or Logs folder or anything else in it, and never Apple's.
enum AppContainer {
    /// Relative to the home folder, one container per app, extension or helper, named after its bundle ID.
    static let containersFolder = "/Library/Containers"
    /// Inside a container. The folder itself stays, since apps expect it; each child is one item.
    static let cachesFolder = "Data/Library/Caches"
    /// Inside a container, like the Caches folder: each child is one item, under the log rules.
    static let logsFolder = "Data/Library/Logs"

    /// Media an app downloads again when it is shown: listed, never preselected.
    struct MediaCache: Sendable {
        /// The app's name, shown with each item.
        let owner: String
        let appIDs: [String]
        /// Relative to the home folder; a component ending in "*" matches the names that start with what comes before it.
        let locations: [String]
    }

    static let mediaCaches: [MediaCache] = [
        // Each account has a folder of its own, directly in the group container or in one per edition ("appstore", "stable").
        MediaCache(owner: "Telegram", appIDs: ["ru.keepcoder.Telegram"],
                   locations: ["account-*/postbox/media", "*/account-*/postbox/media"]
                       .map { "Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/" + $0 }),
        MediaCache(owner: "Telegram Desktop", appIDs: ["org.telegram.desktop"],
                   locations: telegramDesktop("Library/Containers/org.telegram.desktop/Data/Library/Application Support/Telegram Desktop")),
        MediaCache(owner: "Telegram Desktop", appIDs: ["com.tdesktop.Telegram"],
                   locations: telegramDesktop("Library/Application Support/Telegram Desktop")),
    ]

    static var redownloadNote: String { String(localized: "Photos and videos download again when opened") }

    /// Telegram Desktop's caches of its first account (user_data) and of the others (user_data#2…).
    private static func telegramDesktop(_ folder: String) -> [String] {
        ["cache", "media_cache"].map { "\(folder)/tdata/user_data*/\($0)" }
    }

    /// The installed app a container belongs to: the app with the container's bundle ID or, for the container of an
    /// extension or helper, the app whose bundle ID it starts with. A Team ID prefix ("ABCDE12345.com.vendor.App") is
    /// ignored. Nil when no installed app claims it.
    static func owner(of containerID: String, among apps: [InstalledApp]) -> InstalledApp? {
        let id = withoutTeamID(containerID).lowercased()
        return apps.filter { app in
            guard let bundleID = app.bundleID?.lowercased(), !bundleID.isEmpty else { return false }
            return id == bundleID || id.hasPrefix(bundleID + ".")
        }.max { ($0.bundleID?.count ?? 0) < ($1.bundleID?.count ?? 0) }
    }

    /// Bundle IDs whose running holds a container's caches back: its own, without a Team ID prefix, and the app it
    /// belongs to (an extension's cache is in use while its app runs).
    static func appIDs(of containerID: String, owner: InstalledApp?) -> [String] {
        Array(Set([containerID, withoutTeamID(containerID)] + [owner?.bundleID].compactMap { $0 })).sorted()
    }

    /// "ABCDE12345.com.vendor.App" without its Team ID (10 capital letters or digits); other names unchanged.
    static func withoutTeamID(_ id: String) -> String {
        let parts = id.split(separator: ".", maxSplits: 1)
        guard parts.count == 2, parts[0].count == 10,
              parts[0].allSatisfy({ $0.isASCII && ($0.isUppercase || $0.isNumber) }) else { return id }
        return String(parts[1])
    }

    // MARK: Shapes removal allows, compared exactly as the scanner lists them

    /// A child of a container's Data/Library/Caches: never the container, the Caches folder or anything deeper, and
    /// never in one of Apple's containers.
    static func isCache(_ path: String, home: String) -> Bool { isChild(path, of: cachesFolder, home: home) }

    /// A child of a container's Data/Library/Logs, with the same limits as `isCache`.
    static func isLog(_ path: String, home: String) -> Bool { isChild(path, of: logsFolder, home: home) }

    private static func isChild(_ path: String, of folder: String, home: String) -> Bool {
        let containers = home + containersFolder
        guard path.isStrictDescendant(of: containers) else { return false }
        let rest = path.dropFirst(containers.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        let inside = folder.split(separator: "/")
        guard rest.count == inside.count + 2, let id = rest.first, let name = rest.last,
              Array(rest.dropFirst().dropLast()) == inside else { return false }
        return isName(id) && isName(name) && !LeftoverFinder.isAppleName(String(id))
    }

    /// One of the media caches, matched component by component against its locations.
    static func isMediaCache(_ path: String, home: String) -> Bool {
        guard path.isStrictDescendant(of: home) else { return false }
        let rest = path.dropFirst(home.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        guard rest.allSatisfy(isName) else { return false }
        return mediaCaches.flatMap(\.locations).contains { location in
            let pattern = location.split(separator: "/")
            return pattern.count == rest.count && zip(pattern, rest).allSatisfy { part, name in
                part.hasSuffix("*") ? name.hasPrefix(part.dropLast()) : name == part
            }
        }
    }

    private static func isName(_ name: Substring) -> Bool { !name.isEmpty && name != "." && name != ".." }
}

/// AI coding tools' own logs, caches and temporary files, and Claude Code's old versions: only what the tools rebuild
/// or no longer use. Each location is one item, held back while its tool runs.
struct AITool: Sendable {
    /// Installed versions, one file or folder each, beside the symbolic link to the one in use (or to a file in it).
    struct Versions: Sendable {
        /// Relative to the home folder.
        let folder: String
        let activeLink: String
        /// Old versions are held back while the tool or its app runs too, not only while a process runs one.
        var heldWhileToolRuns = false
    }

    let name: String
    /// Command names whose running holds the items back, the tool's own first.
    var tools: [String] = []
    var appIDs: [String] = []
    /// Relative to the home folder; a "*" component matches any one name. Files or folders.
    var locations: [String] = []
    var versions: Versions? = nil
    /// Relative to the home folder: where an app keeps versions of the tool it bundles, one folder per version.
    var bundledVersions: String? = nil
    /// Relative to the home folder: caches and logs the tool writes or fetches again whenever it needs them, so they go
    /// even while it runs. Not held back, unlike `locations`.
    var rebuilt: [String] = []
    /// Relative to the home folder: a folder of files each session of the tool makes when it starts and reads until it
    /// ends. Each file is its own item, held back while the tool runs only if made since its oldest running process
    /// started; the others are left from sessions that have ended.
    var sessionFiles: String? = nil

    static let all: [AITool] = [
        // stats-cache.json holds the totals /stats worked out from the chats, and statsig older versions' feature flags.
        // Each session sources its shell snapshot before every command, so a running session's snapshot stays.
        AITool(name: "Claude Code", tools: ["claude"],
               versions: Versions(folder: ".local/share/claude/versions", activeLink: ".local/bin/claude"),
               bundledVersions: "Library/Application Support/Claude/claude-code",
               rebuilt: [".claude/debug", ".claude/cache", ".claude/telemetry", ".claude/stats-cache.json", ".claude/statsig"],
               sessionFiles: ".claude/shell-snapshots"),
        // The ChatGPT app runs Codex too. Its app caches are lists it fetches again; its temporary files are in use.
        // Codex installs each update of its CLI and of its app's server as a folder in packages/<name>/releases and
        // points `current` at the one in use; the one before stays behind (about 400 MB each).
        AITool(name: "Codex", tools: ["codex"], appIDs: ["com.openai.codex", "com.openai.chat"],
               locations: [".codex/tmp", ".codex/.tmp"],
               versions: Versions(folder: ".codex/packages/standalone/releases", activeLink: ".codex/packages/standalone/current",
                                  heldWhileToolRuns: true),
               rebuilt: [".codex/cache/codex_apps_tools", ".codex/cache/codex_apps_server_info"]),
        AITool(name: "Codex app server", tools: ["codex"], appIDs: ["com.openai.codex", "com.openai.chat"],
               versions: Versions(folder: ".codex/packages/app-server-daemon/releases",
                                  activeLink: ".codex/packages/app-server-daemon/current", heldWhileToolRuns: true)),
        AITool(name: "Gemini", tools: ["gemini", "antigravity"], appIDs: ["com.google.antigravity"],
               locations: chromiumCaches(".gemini/antigravity-browser-profile") + [".gemini/tmp"]),
        AITool(name: "OpenCode", tools: ["opencode"], locations: [".local/share/opencode/log", ".cache/opencode"]),
        // Cursor's CLI installs each update as a folder in versions/ and links ~/.local/bin/cursor-agent to the script in
        // the newest; nothing else there is offered. Its login and settings live elsewhere (~/.cursor, the keychain).
        AITool(name: "Cursor", tools: ["cursor-agent"], appIDs: ["com.todesktop.230313mzl4w4u92"],
               versions: Versions(folder: ".local/share/cursor-agent/versions", activeLink: ".local/bin/cursor-agent",
                                  heldWhileToolRuns: true)),
        // VS Code's agent host downloads the Claude Agent SDK, one folder per version.
        AITool(name: "VS Code agent host", tools: ["code"], appIDs: ["com.microsoft.VSCode"],
               bundledVersions: "Library/Application Support/Code/agent-host/sdk-cache/claude"),
        AITool(name: "Chrome DevTools MCP", tools: ["chrome-devtools-mcp"],
               locations: chromiumCaches(".cache/chrome-devtools-mcp/chrome-profile")),
    ]

    /// The caches of a Chromium profile folder that a tool drives: in its Default profile and beside it.
    private static func chromiumCaches(_ profile: String) -> [String] {
        ["Cache", "Code Cache", "GPUCache", "DawnCache", "DawnGraphiteCache", "DawnWebGPUCache", "GrShaderCache",
         "GraphiteDawnCache", "Service Worker/CacheStorage"].map { "\(profile)/Default/\($0)" }
            + ["GraphiteDawnCache", "component_crx_cache", "extensions_crx_cache"].map { "\(profile)/\($0)" }
    }

    /// The version the active link leads to, canonical: the item directly inside the versions folder that the link's
    /// target is or lies in. Nil when the link leads anywhere else, and then no version is offered at all.
    static func activeVersion(_ versions: Versions, home: String) -> String? {
        let folder = home + "/" + versions.folder
        guard let target = FileFacts.realPath(home + "/" + versions.activeLink), target.isStrictDescendant(of: folder),
              let name = target.dropFirst(folder.count + 1).split(separator: "/").first else { return nil }
        return folder + "/" + name
    }
}

/// Big caches apps keep beside their data in ~/Library/Application Support, offered as exactly these folders. Each is
/// listed, never preselected, and held back while its app runs. Adobe stays a shared vendor everywhere else: only its
/// two media cache folders are listed, never the rest of Adobe's folders.
struct AppDataCache: Sendable {
    /// The app's name, shown with the item.
    let owner: String
    /// Bundle IDs whose running holds the cache back; each also covers the IDs that start with it and a dot, so
    /// "com.adobe" holds it while any Adobe app runs.
    let appIDs: [String]
    /// Relative to the home folder.
    let location: String
    /// Why it never starts selected.
    let note: String

    static var all: [AppDataCache] {
        let adobe = "Library/Application Support/Adobe/Common/"
        let rebuilt = String(localized: "Adobe apps rebuild it, slowly at first")
        return [
            // Premiere Pro, After Effects, Media Encoder and Audition share it: conformed audio and peak files in the first,
            // the database that indexes them in the second.
            AppDataCache(owner: "Adobe", appIDs: ["com.adobe"], location: adobe + "Media Cache Files", note: rebuilt),
            AppDataCache(owner: "Adobe", appIDs: ["com.adobe"], location: adobe + "Media Cache", note: rebuilt),
            // Spotify keeps the songs and podcasts downloaded for offline listening in here too.
            AppDataCache(owner: "Spotify", appIDs: ["com.spotify.client"], location: "Library/Application Support/Spotify/PersistentCache",
                         note: String(localized: "Downloaded songs download again")),
        ]
    }

    /// One of the caches, compared exactly; this is the only way into Adobe's or Spotify's data folders.
    static func isListed(_ path: String, home: String) -> Bool {
        all.contains { home + "/" + $0.location == path }
    }
}

/// macOS's per-user cache folder (`confstr(_CS_DARWIN_USER_CACHE_DIR)`, /private/var/folders/…/C), where apps and
/// macOS keep caches by bundle ID. Only other apps' folders are offered: named like a bundle ID and not Apple's, which
/// leaves out the daemons' plain names (`heard`, `lldb`) and Xcode's own `clang` folder. The temporary folder's checks
/// apply (owned by you, not a running app's or a helper's, nothing open, no socket or FIFO), and only what went
/// `minimumIdleDays` without a change is listed.
enum DarwinCache {
    static let minimumIdleDays = 7
    /// LLVM's module caches, shared by every build, held back while a compiler or Xcode runs.
    static let compilerPrefixes = ["org.llvm.clang"]
    static let compilerTools = ["clang", "clang++", "clangd", "swift-frontend", "swiftc", "swift-build", "xcodebuild", "sourcekit-lsp"]
    static let xcodeID = "com.apple.dt.Xcode"

    static func isCompilerCache(_ name: String) -> Bool {
        let folded = name.lowercased()
        return compilerPrefixes.contains { folded == $0 || folded.hasPrefix($0 + ".") }
    }

    /// Bundle IDs whose running holds `name` back: its own and the shorter IDs it starts with (`JunkRules.ownerIDs`),
    /// the app it belongs to, and Xcode for a module cache.
    static func appIDs(of name: String, owner: InstalledApp?) -> [String] {
        let compiler = isCompilerCache(name) ? [xcodeID] : []
        return Array(Set(JunkRules.ownerIDs(of: name) + compiler + [owner?.bundleID].compactMap { $0 })).sorted()
    }

    /// An item directly inside the folder, named like another app's bundle ID (`JunkRules.isThirdPartyID`). The only
    /// way removal reaches into the folder.
    static func isItem(_ path: String, in folder: String) -> Bool {
        (path as NSString).deletingLastPathComponent == folder && JunkRules.isThirdPartyID((path as NSString).lastPathComponent)
    }
}

/// Mail saves a copy of an attachment when it is opened or previewed, in a folder of its own per attachment inside its
/// container. The message keeps the original, but a file edited after it was opened from Mail may be the only copy,
/// so nothing starts selected, only items unchanged for `minimumIdleDays` are listed, and none while Mail runs. Mail's
/// container stays protected: removal reaches only the direct children of this folder, to the Trash.
enum MailDownloads {
    /// Relative to the home folder. Only Full Disk Access lets another app list it.
    static let folder = "Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
    static let appID = "com.apple.mail"
    static let minimumIdleDays = 30

    static var note: String { String(localized: "Mail opens it again from its message") }

    static func isItem(_ path: String, home: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return (path as NSString).deletingLastPathComponent == home + "/" + folder && !name.isEmpty && name != "." && name != ".."
    }

    /// A row saying Full Disk Access is needed, when Mail's container is there but the folder can't be listed.
    static func accessReport(home: URL) -> JunkReport? {
        let container = home.appending(path: "Library/Containers/com.apple.mail").path(percentEncoded: false)
        guard JunkScanner.fileType(container) == S_IFDIR,
              FullDiskAccess.canList(home.appending(path: folder).path(percentEncoded: false)) == false else { return nil }
        return JunkReport(kind: .mailDownloads, size: nil, detail: String(localized: "Needs Full Disk Access"),
                          help: String(localized: "Mail keeps a copy of each attachment you open, in a folder macOS shows CLMM only with Full Disk Access. Allow it in System Settings › Privacy & Security › Full Disk Access, then scan again."))
    }
}

/// Universal Clipboard (Handoff) packs a copy of the files you copy with ⌘C into its own container, so another Mac,
/// iPhone or iPad on your Apple ID can paste them. macOS doesn't always remove that copy once something else is copied:
/// one folder of photos copied to an external disk can leave tens of gigabytes behind. Each archive no program has open
/// and unchanged for `minimumIdleMinutes` is offered (another device can paste only for about two minutes anyway).
/// The container stays protected: removal reaches only the plain files directly in this folder, to the Trash.
enum SharedClipboard {
    /// Relative to the home folder.
    static let folder = "Library/Group Containers/group.com.apple.coreservices.useractivityd/shared-pasteboard/archives"
    static let minimumIdleMinutes = 10

    static var recentNote: String { String(localized: "Copied in the last 10 minutes") }

    static func isItem(_ path: String, home: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return (path as NSString).deletingLastPathComponent == home + "/" + folder && !name.isEmpty && !name.hasPrefix(".")
            && JunkScanner.fileType(path) == S_IFREG
    }
}

/// Homebrew's download cache, found with `brew --cache` but never cleaned with brew: its downloaded bottles and casks are
/// offered as files that go to the Trash (`brew cleanup` would also delete old installed versions, irreversibly).
enum Homebrew {
    /// Where the two official installers put brew. Run directly, never through a shell or `$PATH`.
    static let executables = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
    /// Folders inside the cache whose files are downloads.
    static let downloadFolders = ["downloads", "Cask"]
    static let tool = "brew"

    /// The cache folder, or nil when brew is missing, fails, takes over 10 seconds, or names anything but
    /// ~/Library/Caches/Homebrew (or a folder in it) reached without symbolic links.
    static func cacheFolder(home: String) -> String? {
        guard let brew = executables.first(where: { access($0, X_OK) == 0 }),
              let output = run(brew, ["--cache"], timeout: 10),
              let path = validatedCache(output, home: home),
              FileFacts.realPath(path) == path else { return nil }
        return path
    }

    /// The path `brew --cache` printed, if it is one absolute line equal to or inside ~/Library/Caches/Homebrew.
    static func validatedCache(_ output: String, home: String) -> String? {
        let lines = output.split(whereSeparator: \.isNewline)
        guard lines.count == 1 else { return nil }
        let path = String(lines[0]).trimmingSuffix("/")
        let components = path.split(separator: "/", omittingEmptySubsequences: false).dropFirst()
        guard path.isDescendant(orSameAs: home + "/Library/Caches/Homebrew"),
              !components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return path
    }

    /// Runs a program with arguments (no shell) and returns its standard output, or nil when it cannot start, fails, or
    /// is still running after `timeout` seconds (it is then terminated). Output beyond the pipe's buffer is not needed.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        var environment = ProcessInfo.processInfo.environment
        for key in ["HOMEBREW_NO_AUTO_UPDATE", "HOMEBREW_NO_ANALYTICS", "HOMEBREW_NO_ENV_HINTS"] { environment[key] = "1" }
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do { try process.run() } catch { return nil }
        guard finished.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { return nil }
        // Non-blocking, so a child process still holding the pipe open cannot make this wait.
        let descriptor = output.fileHandleForReading.fileDescriptor
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
        var data = [UInt8]()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while data.count < 65_536 {
            let count = read(descriptor, &chunk, chunk.count)
            guard count > 0 else { break }
            data += chunk.prefix(count)
        }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Gradle wrapper distributions (~/.gradle/wrapper/dists/gradle-8.10.2-bin): every project pins one, and only the newest
/// is likely still in use, so the newest version is held back and older ones offered.
enum GradleDistribution {
    /// Release numbers, then 1 for a release or 0 for a pre-release (rc, milestone), from "gradle-8.10.2-bin"; nil otherwise.
    static func version(_ name: String) -> [Int]? {
        guard name.hasPrefix("gradle-") else { return nil }
        var rest = name.dropFirst(7)
        for suffix in ["-bin", "-all"] where rest.hasSuffix(suffix) { rest = rest.dropLast(suffix.count) }
        let parts = rest.split(separator: "-", maxSplits: 1)
        guard let release = parts.first else { return nil }
        let numbers = release.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !numbers.isEmpty, numbers.allSatisfy({ $0 != nil }) else { return nil }
        return numbers.compactMap { $0 } + [parts.count == 1 ? 1 : 0]
    }

    /// Whether `a` is an older version than `b`, with missing numbers as 0 (8.10 = 8.10.0).
    static func isOlder(_ a: [Int], than b: [Int]) -> Bool {
        let length = max(a.count, b.count)
        // The release flag stays last, so pad the numbers before it.
        func padded(_ v: [Int]) -> [Int] { Array(v.dropLast()) + Array(repeating: 0, count: length - v.count) + [v.last ?? 0] }
        return padded(a).lexicographicallyPrecedes(padded(b))
    }
}

extension JunkRules {
    /// Live connection guard: `path` is a socket or FIFO, or a folder
    /// that holds one within `depth` levels, so some program may be talking through it. A folder that cannot be listed counts
    /// as holding one (fails closed). Symbolic links are never followed.
    static func holdsLiveSocket(_ path: String, depth: Int = 2) -> Bool {
        var info = stat()
        guard lstat(path, &info) == 0 else { return false }
        switch info.st_mode & S_IFMT {
        case S_IFSOCK, S_IFIFO: return true
        case S_IFDIR:
            guard depth > 0 else { return false }
            guard let folder = opendir(path) else { return true }
            defer { closedir(folder) }
            while let entry = readdir(folder) {
                let name = withUnsafeBytes(of: entry.pointee.d_name) { String(decoding: $0.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self) }
                if name == "." || name == ".." { continue }
                let type = Int32(entry.pointee.d_type)
                if type == DT_SOCK || type == DT_FIFO { return true }
                if type == DT_DIR || type == DT_UNKNOWN, holdsLiveSocket(path + "/" + name, depth: depth - 1) { return true }
            }
            return false
        default: return false
        }
    }
}
