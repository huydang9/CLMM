import Foundation

enum JunkKind: String, CaseIterable, Identifiable, Sendable {
    case userCaches, containerCaches, browserCaches, userLogs, temporaryFiles, xcode, developerCaches, aiTools, trash
    case nodeModules, rustBuilds, swiftBuilds, gradleBuilds, cmakeBuilds, dotnetBuilds, godotCaches, pythonBuilds
    case aiHistory, launchAgents
    case mailDownloads, clipboardCopies, brokenPreferences

    var id: Self { self }

    var title: String {
        switch self {
        case .userCaches: String(localized: "User Cache Files")
        case .containerCaches: String(localized: "Sandboxed App Caches")
        case .browserCaches: String(localized: "Browser & App Caches")
        case .userLogs: String(localized: "User Log Files")
        case .temporaryFiles: String(localized: "Temporary Files")
        case .xcode: String(localized: "Xcode Junk")
        case .developerCaches: String(localized: "Developer Caches")
        case .aiTools: String(localized: "AI Tool Leftovers")
        case .trash: String(localized: "Trash")
        case .nodeModules: String(localized: "Project node_modules")
        case .rustBuilds: String(localized: "Rust Build Output")
        case .swiftBuilds: String(localized: "Swift Package Builds")
        case .gradleBuilds: String(localized: "Gradle Build Output")
        case .cmakeBuilds: String(localized: "CMake Build Folders")
        case .dotnetBuilds: String(localized: ".NET Build Output")
        case .godotCaches: String(localized: "Godot Import Caches")
        case .pythonBuilds: String(localized: "Python Environments & Caches")
        case .aiHistory: String(localized: "AI Chat History")
        case .launchAgents: String(localized: "Orphaned Launch Agents")
        case .mailDownloads: String(localized: "Mail Downloads")
        case .clipboardCopies: String(localized: "Universal Clipboard Copies")
        case .brokenPreferences: String(localized: "Broken Preferences")
        }
    }

    var detail: String {
        switch self {
        case .userCaches: String(localized: "Temporary files apps keep in ~/Library/Caches, and other apps' folders unused for 7 days in your cache folder in /private/var/folders. Apps rebuild them when needed.")
        case .containerCaches: String(localized: "Caches that App Store apps and other sandboxed apps keep in their own container, shown with their app. Telegram's media cache is listed but not selected: photos and videos download again when you open them.")
        case .browserCaches: String(localized: "Page, code and GPU caches of Chrome, Edge, Brave, Firefox, Arc and other browsers, and of apps built on Chromium (Slack, Discord, VS Code…). Safari's is left alone. Adobe's media cache and Spotify's cache, which holds its offline downloads, are listed but not selected.")
        case .userLogs: String(localized: "App and diagnostic logs in ~/Library/Logs and in sandboxed apps' containers, shown with their app.")
        case .temporaryFiles: String(localized: "Your temporary files, in your own temporary folder and in the shared /tmp, where Claude Code keeps its work files. Items unused for 7 days start selected; nothing a program has open is listed.")
        case .xcode: String(localized: "DerivedData, device support files, device logs, documentation and simulator caches. Archives and the module caches all projects share are listed but not selected.")
        case .developerCaches: String(localized: "Package manager caches (npm and npx, Bun, pnpm, Yarn, pip, Cargo, Go, CocoaPods, Gradle, Maven, NuGet, Hex, Ivy, sbt, RubyGems), the Dart analyzer's and Android SDK's caches, Puppeteer's and Playwright's browsers, and Homebrew downloads. The pnpm store counts only files no project links to. Stores every project downloads again (Maven, NuGet, Ivy, Gradle's dependencies) and test browsers are listed but not selected.")
        case .aiTools: String(localized: "Old Claude Code and Cursor CLI versions, never the one in use, and the logs, caches and temporary files of Claude Code, Codex, Gemini and OpenCode, held back while the tool runs.")
        case .trash: String(localized: "Items already in your Trash, and in the Trash of each external disk, one row per disk. Cleaning deletes them permanently; nothing here starts selected.")
        case .nodeModules: String(localized: "Installed packages of the JavaScript projects in your home folder, with when each project last changed. None starts selected: pick the projects you're done with, and run npm install to get them back. Packages with a Git repository inside, and those of apps and tools, are never listed.")
        case .rustBuilds: String(localized: "The target folders Cargo builds Rust projects into. None starts selected: cargo build makes them again, which can take a while.")
        case .swiftBuilds: String(localized: "The .build folders of Swift packages, with their downloaded dependencies. None starts selected: swift build makes them again.")
        case .gradleBuilds: String(localized: "The build and .gradle folders of Gradle projects (Android, Java, Kotlin). None starts selected: the next Gradle build makes them again.")
        case .cmakeBuilds: String(localized: "Build folders CMake configured next to a CMakeLists.txt. None starts selected: configure and build again to get them back.")
        case .dotnetBuilds: String(localized: "The bin and obj folders of .NET projects. None starts selected: dotnet build makes them again.")
        case .godotCaches: String(localized: "The .godot folders where Godot 4 keeps imported assets and editor state. None starts selected: Godot imports the project again when you open it.")
        case .pythonBuilds: String(localized: "Virtual environments and tox environments of Python projects, and each project's bytecode and tool caches together. None starts selected: install an environment's packages again to get it back.")
        case .aiHistory: String(localized: "Saved conversations of Claude Code and Codex: the agents' chats and tool output of Claude Code sessions unused for 3 days, and chats unused for a week. None is selected: once removed, a session can't be resumed or read again. Claude's memory and sessions in use are never listed.")
        case .launchAgents: String(localized: "Agents in ~/Library/LaunchAgents whose program no longer exists. Only the .plist goes to the Trash; the agent stops at your next login.")
        case .mailDownloads: String(localized: "Copies of attachments Mail saved when you opened them, unchanged for 30 days. The messages keep the originals, but a file you edited after opening it from Mail may be the only copy, so none is selected. Needs Full Disk Access, and is held back while Mail runs.")
        case .clipboardCopies: String(localized: "Copies of the files you copied with ⌘C that Universal Clipboard packed so another Mac, iPhone or iPad could paste them, and that macOS left behind. The files you copied stay where they are. Copies in use, or made in the last 10 minutes, are left alone.")
        case .brokenPreferences: String(localized: "Settings files in ~/Library/Preferences that can't be read, so their app can't use them either. Apple's, those of running apps and any changed in the last day are left out. None is selected: without the file, its app starts again with its default settings.")
        }
    }

    var symbol: String {
        switch self {
        case .userCaches: "archivebox.fill"
        case .containerCaches: "cube.box.fill"
        case .browserCaches: "globe"
        case .userLogs: "doc.plaintext.fill"
        case .temporaryFiles: "hourglass"
        case .xcode: "hammer.fill"
        case .developerCaches: "shippingbox.fill"
        case .aiTools: "brain.head.profile"
        case .trash: "trash.fill"
        case .nodeModules: "square.stack.3d.up.fill"
        case .rustBuilds: "gearshape.fill"
        case .swiftBuilds: "swift"
        case .gradleBuilds: "cup.and.saucer.fill"
        case .cmakeBuilds: "wrench.and.screwdriver.fill"
        case .dotnetBuilds: "number.square.fill"
        case .godotCaches: "gamecontroller.fill"
        case .pythonBuilds: "chevron.left.forwardslash.chevron.right"
        case .aiHistory: "bubble.left.and.bubble.right.fill"
        case .launchAgents: "gearshape.2.fill"
        case .mailDownloads: "paperclip"
        case .clipboardCopies: "doc.on.clipboard.fill"
        case .brokenPreferences: "doc.badge.gearshape.fill"
        }
    }

    /// Everything else is moved to the Trash, so it can still be recovered.
    var deletesPermanently: Bool { self == .trash }

    /// Build output of projects (`BuildOutput`): reviewed and removed on their own, each checked again as the build
    /// output it was listed as (`RemovalPolicy.Scope.projectBuild`). `node_modules` stays with the rest of the junk.
    var isProjectBuild: Bool {
        [.rustBuilds, .swiftBuilds, .gradleBuilds, .cmakeBuilds, .dotnetBuilds, .godotCaches, .pythonBuilds].contains(self)
    }

    /// Found outside the scanner's source folders, so removal allows exactly these items rather than a whole folder.
    /// Browser & App Caches holds Electron apps' caches, found in ~/Library/Application Support beside their data, and
    /// Sandboxed App Caches, sandboxed apps' logs (in User Log Files) and Mail Downloads lie inside app containers,
    /// which stay protected for everything else, as do Universal Clipboard's copies in its group container; Broken
    /// Preferences are files in ~/Library/Preferences.
    var isAllowedExactly: Bool {
        [.nodeModules, .aiHistory, .launchAgents, .aiTools, .browserCaches, .containerCaches, .userLogs, .mailDownloads,
         .clipboardCopies, .brokenPreferences].contains(self)
    }
}

struct JunkItem: Identifiable, Hashable, Sendable {
    let url: URL
    let size: Int64
    let selectedByDefault: Bool
    /// Why the item starts unselected, shown next to it.
    var note: String? = nil
    var fingerprint: Fingerprint? = nil
    /// Bundle IDs and command names whose running holds the item back; checked again right before cleaning.
    var appIDs: [String] = []
    var tools: [String] = []
    /// The app the item belongs to, shown with it when its own name doesn't say (a cache inside an app's container).
    var owner: String? = nil
    /// What to call it on screen when its file name says little (a chat's first question instead of its ID).
    var label: String? = nil
    /// An external disk's Trash (`VolumeTrashScanner`), or a project's Python caches: cleaning removes exactly these
    /// items found in it, each as reviewed, never the folder itself, which `url` names.
    var contents: [Cleaner.Request]? = nil

    var id: URL { url }
    /// How many things cleaning it removes: the items of a disk's Trash, else the item itself.
    var itemCount: Int { contents?.count ?? 1 }
    var name: String { url.lastPathComponent }
    var displayName: String { label.map(DisplayName.sanitized) ?? name }

    /// A disk's Trash or a project's Python caches with only the contents that pass `isIncluded`, sized again and
    /// described by `describe` (given how many are left); nil once none are left.
    func keepingContents(_ isIncluded: (Cleaner.Request) -> Bool,
                         describe: (Int) -> String = { String(localized: "\($0) items") }) -> JunkItem? {
        guard let kept = contents?.filter(isIncluded), !kept.isEmpty else { return nil }
        return JunkItem(url: url, size: kept.reduce(0) { $0 + $1.size }, selectedByDefault: selectedByDefault, note: note,
                        fingerprint: fingerprint, appIDs: appIDs, tools: tools,
                        owner: owner.map { _ in describe(kept.count) }, label: label, contents: kept)
    }

    static func == (lhs: JunkItem, rhs: JunkItem) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

struct JunkCategory: Identifiable, Sendable {
    let kind: JunkKind
    var items: [JunkItem]

    var id: JunkKind { kind }
    var totalSize: Int64 { items.reduce(0) { $0 + $1.size } }
}
