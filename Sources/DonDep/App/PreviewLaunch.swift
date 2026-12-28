#if DEBUG
import Foundation

/// Debug builds only: `DonDep --preview cleanup:results` opens a module in a given state with labelled sample data,
/// so every screen can be checked without scanning or touching real files. A last part picks a variant of the screen,
/// e.g. `largeFiles:downloads`, `largeFiles:installers`, `largeFiles:working:backups`, `largeFiles:noaccess`, `largeFiles:models`,
/// `applications:results:leftovers`, `applications:results:reset`, `cleanup:results:reports` (scrolled to the report rows) or
/// `cleanup:results:agents` (the Launch Agents sheet).
struct PreviewLaunch {
    enum State: String { case intro, working, results, done }

    let module: Module
    let state: State
    var variant: String? = nil

    static let current: PreviewLaunch? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--preview"), arguments.indices.contains(index + 1) else { return nil }
        let parts = arguments[index + 1].split(separator: ":").map(String.init)
        guard let module = Module(rawValue: parts[0]) else { return nil }
        let state = parts.count > 1 ? State(rawValue: parts[1]) : nil
        let variant = parts.dropFirst(state == nil ? 1 : 2).first
        return PreviewLaunch(module: module, state: state ?? .results, variant: variant)
    }()

    @MainActor
    func apply(junk: JunkModel, largeFiles: LargeFilesModel, uninstaller: UninstallerModel, space: SpaceModel) {
        switch module {
        case .smartScan:
            junk.applyPreview(state)
            largeFiles.applyPreview(state == .working ? .working : state == .intro ? .intro : .results)
        case .cleanup: junk.applyPreview(state)
        case .applications: uninstaller.applyPreview(state, variant: variant)
        case .largeFiles: largeFiles.applyPreview(state, variant: variant)
        case .spaceMap: space.applyPreview(state)
        case .duplicates, .performance, .activity: break
        }
    }

    /// Smart Scan also shows the leftovers and duplicates it found, as their own modules would.
    @MainActor
    func apply(smartScan: SmartScanModel, uninstaller: UninstallerModel, duplicates: DuplicatesModel) {
        guard module == .smartScan else { return }
        smartScan.applyPreview(state)
        guard state != .intro else { return }
        let found: State = state == .working ? .working : .results
        uninstaller.removedApps.applyPreview(found)
        duplicates.applyPreview(found)
    }

    @MainActor
    func apply(duplicates: DuplicatesModel) {
        if module == .duplicates { duplicates.applyPreview(state, variant: variant) }
    }

    @MainActor
    func apply(activity: ActivityModel) {
        if module == .activity { activity.applyPreview(state) }
    }

    /// `--alerts trash` (or `disk`, `both`, `noaccess`, `memory`, `restart`, `scan`, `all`) with `--preview`: sample
    /// Trash, free-space, memory pressure, uptime and last-scan readings, shown in the menu bar window and Settings › Alerts.
    static let alerts: String? = {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "--alerts"), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }()

    @MainActor
    func apply(alerts model: SpaceAlertsModel) {
        if let variant = Self.alerts { model.applyPreview(variant) }
    }
}

/// Sample data for preview launches. The paths do not exist, so nothing here can ever be removed.
enum PreviewFixtures {
    private static let home = FileFacts.userHome.appending(path: "DonDep Preview")

    private static func item(_ path: String, _ size: Int64, note: String? = nil, owner: String? = nil, label: String? = nil) -> JunkItem {
        JunkItem(url: home.appending(path: path), size: size, selectedByDefault: note == nil, note: note, owner: owner, label: label)
    }

    /// An external disk's Trash, one row holding `files` items.
    private static func diskTrash(_ disk: String, files: Int, size: Int64) -> JunkItem {
        let folder = home.appending(path: "Volumes/\(disk)/.Trashes/\(getuid())", directoryHint: .isDirectory)
        let contents = (1...files).map { Cleaner.Request(url: folder.appending(path: "Clip \($0).mov"), reviewed: nil, size: size / Int64(files)) }
        return JunkItem(url: folder, size: size, selectedByDefault: false, note: String(localized: "Deleted permanently"),
                        owner: String(localized: "\(files) items"), label: String(localized: "Trash on “\(disk)”"), contents: contents)
    }

    static let junkCategories: [JunkCategory] = [
        JunkCategory(kind: .userCaches, items: [
            item("Library/Caches/com.spotify.client", 2_140_000_000),
            item("Library/Caches/com.figma.Desktop", 1_320_000_000),
            item("Library/Caches/com.tinyspeck.slackmacgap", 640_000_000, note: String(localized: "App is running")),
            item("Library/Caches/Google/Chrome-headless", 450_000_000, note: String(localized: "Shared by several apps")),
            item("Library/Caches/com.apple.Safari", 410_000_000, note: String(localized: "Used by macOS")),
            item("Library/Caches/org.whispersystems.signal-desktop", 233_000_000, note: String(localized: "Used in the last 24 hours")),
            // macOS's cache folder for you: other apps' folders, shown with their app.
            item("var/folders/kp/x8f2k0000gn/C/com.lemon.lvoverseas", 184_000_000, owner: "CapCut"),
            item("var/folders/kp/x8f2k0000gn/C/org.llvm.clang", 96_000_000, note: String(localized: "\("clang") is running")),
        ]),
        JunkCategory(kind: .containerCaches, items: [
            item("Library/Group Containers/6N38VWS5BX.ru.keepcoder.Telegram/appstore/account-1234567890/postbox/media", 18_600_000_000,
                 note: AppContainer.redownloadNote, owner: "Telegram"),
            item("Library/Containers/com.lemon.lvoverseas/Data/Library/Caches/com.lemon.lvoverseas", 1_920_000_000, owner: "CapCut"),
            item("Library/Containers/com.microsoft.Excel/Data/Library/Caches/com.microsoft.Excel", 410_000_000, owner: "Microsoft Excel"),
            item("Library/Containers/net.whatsapp.WhatsApp/Data/Library/Caches/WebKit", 362_000_000,
                 note: String(localized: "App is running"), owner: "WhatsApp"),
            item("Library/Containers/com.vendor.Reader/Data/Library/Caches/Cache.db", 96_000_000,
                 note: String(localized: "Used in the last 24 hours"), owner: "com.vendor.Reader"),
            item("Library/Application Support/Telegram Desktop/tdata/user_data/media_cache", 2_450_000_000,
                 note: AppContainer.redownloadNote, owner: "Telegram Desktop"),
        ]),
        JunkCategory(kind: .browserCaches, items: [
            item("Library/Caches/Google/Chrome", 2_610_000_000),
            item("Library/Application Support/Google/Chrome/Default/Service Worker/CacheStorage", 1_180_000_000),
            item("Library/Application Support/Google/Chrome/Default/Code Cache", 540_000_000),
            item("Library/Caches/Firefox/Profiles/k3x9d2.default-release/cache2", 470_000_000, note: String(localized: "App is running")),
            item("Library/Application Support/Microsoft Edge/Profile 1/GPUCache", 96_000_000),
            item("Library/Application Support/Slack/Cache", 812_000_000),
            item("Library/Application Support/Code/Cache", 85_000_000, note: String(localized: "App is running")),
            item("Library/Application Support/Adobe/Common/Media Cache Files", 24_800_000_000,
                 note: String(localized: "Adobe apps rebuild it, slowly at first"), owner: "Adobe"),
            item("Library/Application Support/Spotify/PersistentCache", 3_270_000_000,
                 note: String(localized: "Downloaded songs download again"), owner: "Spotify"),
        ]),
        JunkCategory(kind: .userLogs, items: [
            item("Library/Logs/DiagnosticReports", 312_000_000),
            item("Library/Logs/JetBrains", 128_000_000),
            item("Library/Containers/com.microsoft.Excel/Data/Library/Logs/Diagnostics", 168_000_000, owner: "Microsoft Excel"),
            item("Library/Containers/com.tinyspeck.slackmacgap/Data/Library/Logs/Slack.log", 21_000_000,
                 note: String(localized: "Used in the last \(JunkRules.minimumIdleDays) days"), owner: "Slack"),
        ]),
        JunkCategory(kind: .temporaryFiles, items: [
            item("Temporary/node-compile-cache", 380_000_000),
            item("Temporary/screenshot-export-2026-09", 152_000_000),
            item("Temporary/com.tinyspeck.slackmacgap.updates", 64_000_000),
        ]),
        JunkCategory(kind: .xcode, items: [
            item("Library/Developer/Xcode/DerivedData/DonDep-abcdefghijkl", 3_400_000_000),
            item("Library/Developer/Xcode/iOS DeviceSupport/iPhone17,1 26.1", 2_900_000_000),
            item("Library/Developer/Xcode/DerivedData/ModuleCache.noindex", 1_800_000_000, note: String(localized: "Shared by all projects")),
            item("Library/Developer/Xcode/Archives/2026-09-30", 1_100_000_000, note: String(localized: "Needed to resubmit builds")),
            item("Library/Developer/Xcode/DeviceLogs/Huy's iPhone-00008150-001270942E42401C", 676_000_000),
        ]),
        JunkCategory(kind: .developerCaches, items: [
            item(".npm/_cacache/content-v2", 1_640_000_000),
            item("Library/Caches/go-build", 1_210_000_000),
            item(".cargo/registry/cache/index.crates.io-1949cf8c6b5b557f", 870_000_000, note: String(localized: "\("cargo") is running")),
            item("Library/Caches/Homebrew/downloads/7f2c…--ffmpeg--8.0.bottle.tar.gz", 610_000_000),
            item(".gradle/wrapper/dists/gradle-8.14.3-bin", 480_000_000, note: String(localized: "Newest version")),
            item(".gradle/wrapper/dists/gradle-8.5-bin", 470_000_000),
            item("Library/pnpm/store/v10", 320_000_000),
            item("Library/Caches/pip/http-v2", 210_000_000, note: String(localized: "Used in the last 24 hours")),
            item(".bun/install/cache/react@19.1.0", 92_000_000),
            item(".m2/repository", 2_310_000_000, note: String(localized: "Also holds what you installed with mvn install"), owner: "Maven"),
            item("Library/Caches/ms-playwright/chromium-1187", 620_000_000, note: JunkScanner.testBrowserNote, owner: "Playwright"),
            item(".dartServer/.analysis-driver", 540_000_000, owner: "Dart"),
        ]),
        JunkCategory(kind: .aiTools, items: [
            item(".local/share/claude/versions/2.1.303", 268_000_000),
            item(".local/share/claude/versions/2.1.300", 250_000_000),
            item(".local/share/claude/versions/2.1.305", 273_000_000, note: String(localized: "\("2.1.305") is running")),
            item(".claude/shell-snapshots", 2_000_000, note: String(localized: "\("claude") is running")),
            item(".codex/tmp", 41_000_000),
            item(".local/share/cursor-agent/versions/2025.09.04-fc40cd1", 132_000_000),
            item(".claude/stats-cache.json", 12_000, note: String(localized: "\("claude") is running")),
        ]),
        JunkCategory(kind: .trash, items: [
            item(".Trash/Old Screen Recording.mov", 860_000_000, note: String(localized: "Deleted permanently")),
            diskTrash("Backup Drive", files: 14, size: 3_120_000_000),
            diskTrash("SD Card", files: 3, size: 410_000_000),
        ]),
        JunkCategory(kind: .nodeModules, items: [
            item("Documents/Work/shop-web/node_modules", 1_210_000_000,
                 note: String(localized: "Changed \(ListDate.string(.now.addingTimeInterval(-3 * 86_400)))")),
            item("Desktop/hackathon-2025/node_modules", 486_000_000, note: String(localized: "Unused for \(301) days")),
            item("Downloads/landing-kit/node_modules", 212_000_000, note: RunningTools.inUseNote),
        ]),
        JunkCategory(kind: .rustBuilds, items: [
            item("Developer/ray-tracer/target", 4_820_000_000, note: String(localized: "Unused for \(97) days")),
        ]),
        JunkCategory(kind: .pythonBuilds, items: [
            item("Developer/notebooks/.venv", 1_640_000_000, note: String(localized: "Unused for \(142) days"),
                 owner: String(localized: "Virtual environment")),
            item("Developer/notebooks", 38_000_000, note: String(localized: "Unused for \(142) days"),
                 owner: ProjectScanner.cachesDescription(12), label: "notebooks"),
        ]),
        JunkCategory(kind: .aiHistory, items: [
            item(".claude/projects/-Users-me-Developer-shop-web/3f2c9a1e-5b7d-4e2a-9c1f-6d8e0a4b2c71", 512_000_000,
                 note: String(localized: "Agent chats and tool output, \(16) days unused. The chat itself stays."),
                 owner: "Claude Code · Developer-shop-web", label: "Spawn a team to redesign the checkout"),
            item(".claude/projects/-Users-me-Desktop-hackathon-2025/8a41d0c2-7e93-4b5f-a1d6-2c9e7f305b18.jsonl", 38_000_000,
                 note: String(localized: "Chat from \(ListDate.absolute(.now.addingTimeInterval(-42 * 86_400))). It can't be resumed once removed."),
                 owner: "Claude Code · Desktop-hackathon-2025", label: "Fix the flaky login test"),
        ]),
        JunkCategory(kind: .launchAgents, items: [
            item("Library/LaunchAgents/com.example.updater.plist", 4_096, note: String(localized: "\("ExampleUpdater") is missing")),
        ]),
        JunkCategory(kind: .mailDownloads, items: [
            item("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/6F1C2B9E-4D7A-4B3E-9A58-2E0C7D1F8B34", 48_000_000,
                 note: MailDownloads.note, owner: "Mail", label: "Site survey photos.zip"),
            item("Library/Containers/com.apple.mail/Data/Library/Mail Downloads/A93E0F27-5C1B-4E8D-B6F4-71D2C08E5A19", 3_400_000,
                 note: MailDownloads.note, owner: "Mail", label: "Invoice 2026-07.pdf"),
        ]),
        JunkCategory(kind: .clipboardCopies, items: [
            item(SharedClipboard.folder + "/3C8E6A9B-ABA4-42EA-87EE-1073B8537280", 31_140_000_000, owner: String(localized: "Universal Clipboard")),
            item(SharedClipboard.folder + "/19F7E806-29AC-4F93-B732-5A0F572443E9", 2_147_000_000, owner: String(localized: "Universal Clipboard")),
            item(SharedClipboard.folder + "/A688CB4F-FE55-4E8E-8CAA-F93F270C14C1", 2_147_000_000, note: SharedClipboard.recentNote,
                 owner: String(localized: "Universal Clipboard")),
        ]),
        JunkCategory(kind: .brokenPreferences, items: [
            item("Library/Preferences/com.example.Notes.plist", 8_192, note: BrokenPreferenceScanner.note),
        ]),
    ]

    /// With `--full-disk-access missing`, Mail Downloads can't be read: the category gives way to a row saying so.
    static let mailDownloadsNoAccess = JunkReport(
        kind: .mailDownloads, size: nil, detail: String(localized: "Needs Full Disk Access"),
        help: String(localized: "Mail keeps a copy of each attachment you open, in a folder macOS shows CLMM only with Full Disk Access. Allow it in System Settings › Privacy & Security › Full Disk Access, then scan again."))

    static let junkReports: [JunkReport] = [
        JunkReport(kind: .docker, size: 11_510_000_000, detail: String(localized: "\(ByteFormat.string(4_410_000_000)) reclaimable"),
                   help: DockerReport.advice, buildCache: 3_640_000_000, unusedImages: 5_900_000_000, stoppedContainers: 393_000_000),
        JunkReport(kind: .simulatorDevices, size: 19_490_000_000, detail: String(localized: "\(3) simulators hold apps and data"),
                   help: SimulatorReport.devicesAdvice, simulators: [
                       SimulatorReport.Simulator(udid: "437F4C7A-5D3E-4746-9F56-C5AD4FD76C93", name: "iPhone 17 Pro", system: "iOS 26.5",
                                                 size: 6_830_000_000, lastBooted: .now.addingTimeInterval(-40 * 86_400), isShutDown: true),
                       SimulatorReport.Simulator(udid: "9635B805-6DCA-49A4-ABA1-DEAC716E643C", name: "iPhone 17", system: "iOS 26.5",
                                                 size: 5_540_000_000, lastBooted: .now.addingTimeInterval(-3 * 86_400), isShutDown: false),
                       SimulatorReport.Simulator(udid: "0F31B136-4CBA-43EA-9124-ED49A37317C5", name: "iPad Pro 13-inch (M5)", system: "iPadOS 26.5",
                                                 size: 7_120_000_000, lastBooted: nil, isShutDown: true),
                   ]),
        JunkReport(kind: .androidEmulators, size: 2_140_000_000, detail: String(localized: "\(1) emulators"),
                   help: AndroidEmulatorReport.advice, emulators: [
                       AndroidEmulatorReport.Emulator(name: "Pixel_9_API_36", displayName: "Pixel 9 API 36", system: "Android 36",
                                                      folder: URL(filePath: "/tmp/Pixel_9_API_36.avd"), size: 2_140_000_000,
                                                      dataSize: 2_110_000_000, lastUsed: .now.addingTimeInterval(-22 * 86_400),
                                                      isRunning: false),
                   ], tool: AndroidEmulatorReport.folder),
        JunkReport(kind: .simulators, size: 6_830_000_000, detail: String(localized: "\(3) simulators can no longer run"),
                   help: ["iPhone 14 (iOS 16.4), iPad Air (iOS 17.0), Apple Watch Series 8", SimulatorReport.simulatorAdvice]
                       .joined(separator: "\n"), unavailableSimulators: 3),
        JunkReport(kind: .simulatorRuntimes, size: 24_890_000_000, detail: String(localized: "\(3) runtimes"),
                   help: ["iOS 18.6, iOS 26.5, watchOS 11.5", SimulatorReport.runtimeAdvice].joined(separator: "\n"), runtimes: [
                       SimulatorReport.Runtime(identifier: "1F2E3D4C-5B6A-4798-8A9B-0C1D2E3F4A5B", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-18-6",
                                               name: "iOS 18.6", version: "18.6", build: "22G86", size: 8_920_000_000, isDeletable: true),
                       SimulatorReport.Runtime(identifier: "5DC18CA6-ED41-41FF-82AA-74EEC1E3FDF7", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.iOS-26-5",
                                               name: "iOS 26.5", version: "26.5", build: "23F77", size: 8_490_000_000, isDeletable: true, devices: 4),
                       SimulatorReport.Runtime(identifier: "9A8B7C6D-5E4F-4A3B-9C2D-1E0F9A8B7C6D", runtimeIdentifier: "com.apple.CoreSimulator.SimRuntime.watchOS-11-5",
                                               name: "watchOS 11.5", version: "11.5", build: "22T572", size: 7_480_000_000, isDeletable: true),
                   ]),
        JunkReport(kind: .localSnapshots, size: nil, detail: String(localized: "\(2) snapshots, newest \("2026-10-21-091500")"),
                   help: [String(localized: "Snapshots: \("2026-10-20-211200, 2026-10-21-091500")"), SnapshotReport.advice].joined(separator: "\n"),
                   snapshots: 2, thinRequest: 14_200_000_000),
        JunkReport(kind: .launchAgents, size: nil,
                   detail: String(localized: "\(5) agents · \(String(localized: "\(2) loaded"))"), help: LaunchAgentManager.advice),
    ]

    /// `--preview cleanup:results:agents` opens the Launch Agents sheet with these.
    static let launchAgents: [LaunchAgentManager.Agent] = {
        func agent(_ label: String, in folder: String = "Library/LaunchAgents", place: LaunchAgentManager.Agent.Place = .user,
                   program: String, app: String?, state: LaunchAgentManager.Agent.State, disabled: Bool = false,
                   missing: Bool = false) -> LaunchAgentManager.Agent {
            let url = place == .user ? home.appending(path: "\(folder)/\(label).plist") : URL(filePath: "/Library/LaunchAgents/\(label).plist")
            return LaunchAgentManager.Agent(url: url, place: place, label: label, program: program, app: app, state: state,
                                            isDisabled: disabled, isProgramMissing: missing)
        }
        return [
            agent("com.google.GoogleUpdater.wake", program: FileFacts.userHome.path(percentEncoded: false) + "/Library/Application Support/Google/GoogleUpdater/Current/GoogleUpdater.app/Contents/MacOS/GoogleUpdater",
                  app: "Google Chrome", state: .notLoaded, disabled: true),
            agent("com.spotify.webhelper", program: "/Applications/Spotify.app/Contents/MacOS/SpotifyWebHelper", app: "Spotify",
                  state: .running(pid: 812)),
            agent("homebrew.mxcl.postgresql@16", program: "/opt/homebrew/opt/postgresql@16/bin/postgres", app: nil, state: .loaded),
            agent("com.example.updater", program: "/Applications/Example.app/Contents/MacOS/ExampleUpdater", app: "com.example.App",
                  state: .notLoaded, missing: true),
            agent("com.apple.preview.agent", program: "/System/Library/CoreServices/PreviewAgent", app: nil, state: .notLoaded),
            agent("com.vendor.sync.helper", place: .allUsers, program: "/Library/Application Support/Vendor/SyncHelper",
                  app: "Vendor Sync", state: .running(pid: 640)),
        ]
    }()

    /// Modified and last opened dates apart, so the two date filters pick different files.
    static let largeFiles: [LargeFile] = {
        let day = 86_400.0
        // (path, size, modified days ago, last opened days ago)
        let entries: [(String, Int64, Double, Double?)] = [
            ("Movies/Trip to Da Lat 4K.mov", 8_900_000_000, 400, 12), ("Downloads/Xcode_26.1.xip", 7_400_000_000, 210, nil),
            ("Documents/Backups/iPhone backup.zip", 5_200_000_000, 520, 500), ("Downloads/ubuntu-26.04-desktop-arm64.iso", 3_600_000_000, 180, 178),
            ("Movies/Screen Recording 2026-03-02.mov", 2_100_000_000, 230, 230), ("Documents/Design/Brand assets.sketch", 1_450_000_000, 140, 20),
            ("Downloads/Figma-agent.dmg", 640_000_000, 120, 2), ("Music/Live set.aiff", 510_000_000, 700, 380),
            ("Documents/Archive/2024 photos.zip", 470_000_000, 600, nil), ("Desktop/Old project.zip", 260_000_000, 95, 95),
            ("Pictures/Panorama Ha Long.tiff", 1_120_000_000, 300, 290), ("Documents/Thesis final.pdf", 180_000_000, 800, 45),
            // A right-to-left override that would show as "invoiceexe.pdf"; DisplayName reveals it.
            ("Downloads/invoice\u{202E}fdp.exe", 4_100_000_000, 100, nil),
        ]
        return entries.map { path, size, modified, opened in
            let modified = Date.now.addingTimeInterval(-modified * day)
            return LargeFile(url: home.appending(path: path), size: size, modified: modified,
                             dates: UsageDates(added: modified, lastOpened: opened.map { .now.addingTimeInterval(-$0 * day) }))
        }
    }()

    static let spaceCloudOnly = CloudOnly(items: 1_240, bytes: 18_300_000_000)
    static let disk = DiskSpace(total: 994_660_000_000, important: 182_400_000_000, free: 168_100_000_000, name: "Macintosh HD")

    static let spaceNodes: [SpaceNode] = {
        let entries: [(String, Int64, SpaceNode.Kind)] = [
            ("Library", 96_000_000_000, .folder), ("Developer", 41_000_000_000, .folder), ("Movies", 23_500_000_000, .folder),
            ("Downloads", 14_200_000_000, .folder), ("Documents", 9_800_000_000, .folder), ("Pictures", 6_100_000_000, .folder),
            ("Old Projects", 4_400_000_000, .folder), ("Trip to Da Lat 4K.mov", 3_300_000_000, .file),
            ("Music", 1_400_000_000, .folder), ("Parallels VM.pvm", 1_100_000_000, .package), (".npm", 640_000_000, .folder),
            ("Desktop", 410_000_000, .folder),
        ]
        var nodes = entries.enumerated().map { index, entry in
            SpaceNode(id: Int64(index), url: home.appending(path: entry.0), name: entry.0, size: entry.1, kind: entry.2)
        }
        // iCloud syncs Desktop and Documents; Library holds iCloud Drive, partly only in the cloud.
        for position in nodes.indices where ["Desktop", "Documents"].contains(nodes[position].name) { nodes[position].isInCloud = true }
        if let library = nodes.firstIndex(where: { $0.name == "Library" }) { nodes[library].cloudOnly = spaceCloudOnly }
        nodes.append(SpaceNode(id: -1, url: nil, name: String(localized: "\(38) other items"), size: 900_000_000, kind: .other, itemCount: 38))
        return nodes
    }()

    /// Items a clean skipped, for the Details list.
    static let skipped: [Cleaner.Failure] = {
        let changed = RemovalPolicy.Refusal.changedSinceReview.description
        return [("Library/Caches/com.spotify.client/Data", changed), ("Library/Caches/com.figma.Desktop/Cache.db", changed),
                ("Library/Logs/JetBrains/idea.log", changed), ("Library/Caches/com.tinyspeck.slackmacgap", String(localized: "App is running")),
                ("Library/Caches/us.zoom.xos", String(localized: "App is running")),
                ("Library/Logs/old\u{200B}\u{202E}gol.exe", RemovalPolicy.Refusal.locked.description)]
            .map { Cleaner.Failure(url: home.appending(path: $0.0), message: $0.1) }
    }()

    /// Removal history whose original and Trash paths are all under ~/DonDep Preview, so Put Back can only refuse.
    static let activityEntries: [ActivityLog.Entry] = {
        let hour = 3_600.0
        let sessions: [(Module, Double, [(String, Int64, Bool)])] = [
            (.cleanup, 0.6, [("Library/Caches/com.spotify.client", 2_140_000_000, true), ("Library/Caches/com.figma.Desktop", 1_320_000_000, true),
                             ("Library/Logs/DiagnosticReports", 312_000_000, true), (".npm/_cacache/content-v2", 1_640_000_000, true)]),
            (.largeFiles, 3.2, [("Downloads/Xcode_26.1.xip", 7_400_000_000, false), ("Movies/Screen Recording 2026-03-02.mov", 2_100_000_000, false)]),
            (.applications, 27, [("Applications/Figma.app", 820_000_000, true), ("Library/Application Support/com.figma.Desktop", 410_000_000, true),
                                 ("Library/Preferences/com.figma.Desktop.plist", 12_000, false)]),
            (.smartScan, 75, [("Library/Developer/Xcode/DerivedData/DonDep-abcdefghijkl", 3_400_000_000, true),
                              (".Trash/Old Screen Recording.mov", 860_000_000, false)]),
        ]
        var entries: [ActivityLog.Entry] = []
        for (module, hoursAgo, items) in sessions {
            let session = UUID()
            for (index, item) in items.enumerated() {
                let original = home.appending(path: item.0).path(percentEncoded: false)
                let permanent = item.0.hasPrefix(".Trash/")
                let identity = ActivityLog.Identity(device: 1, inode: UInt64(entries.count + 1), isDirectory: item.2, isRegularFile: !item.2,
                                                    size: item.1, modifiedNanos: 0)
                var entry = ActivityLog.Entry(session: session, module: module.rawValue, scope: "junk", originalPath: original,
                                              trashPath: permanent ? nil : home.appending(path: ".Trash/\(item.0.split(separator: "/").last ?? "")").path(percentEncoded: false),
                                              deletedPermanently: permanent, size: item.1,
                                              date: .now.addingTimeInterval(-hoursAgo * hour - Double(index) * 2), identity: permanent ? nil : identity)
                if module == .cleanup && index == 2 { entry.restoredAt = .now.addingTimeInterval(-0.3 * hour) }
                entries.append(entry)
            }
        }
        // Downloads removed in Cloud: the files are still in the cloud, with nothing to put back.
        let cloudSession = UUID()
        for (index, file) in cloudFiles.prefix(2).enumerated() {
            entries.append(ActivityLog.Entry(session: cloudSession, module: Module.largeFiles.rawValue, scope: "cloudDownload",
                                             originalPath: file.url.path(percentEncoded: false), trashPath: nil, deletedPermanently: false,
                                             size: file.size, date: .now.addingTimeInterval(-5 * hour - Double(index) * 2), identity: nil,
                                             evicted: true))
        }
        return entries.sorted { $0.date > $1.date }
    }()
}
// Old Downloads and iOS Backups
extension PreviewFixtures {
    static let oldDownloads: [OldDownload] = {
        let day = 86_400.0
        // (name, size, folder, added days ago, last opened days ago)
        let entries: [(String, Int64, Bool, Double, Double?)] = [
            ("Xcode_26.1.xip", 7_400_000_000, false, 210, nil), ("ubuntu-26.04-desktop-arm64.iso", 3_600_000_000, false, 180, 178),
            ("Wedding photos (Google Takeout)", 2_850_000_000, true, 400, 395), ("Figma-agent.dmg", 640_000_000, false, 150, 150),
            ("Zoom installer.pkg", 310_000_000, false, 95, nil), ("Lecture recordings", 1_240_000_000, true, 260, 120),
            ("Invoices 2025.zip", 48_000_000, false, 330, 330), ("Screenshot 2026-02-11 at 09.14.png", 3_200_000, false, 252, nil),
            ("Brand assets", 520_000_000, true, 40, 33), ("Contract draft.pdf", 1_900_000, false, 70, 12),
        ]
        return entries.map { name, size, folder, added, opened in
            let dates = UsageDates(added: .now.addingTimeInterval(-added * day), lastOpened: opened.map { .now.addingTimeInterval(-$0 * day) })
            return OldDownload(url: home.appending(path: "Downloads/\(name)"), size: size, isFolder: folder, dates: dates,
                               lastUse: dates.lastUse ?? .now)
        }
    }()

    /// Installers with the apps they seem to be for, one mounted image (`InstallersModel.applyPreview`), and unfinished
    /// downloads of Safari (shown as running), Chrome and Firefox.
    static let installers: [InstallerItem] = {
        let day = 86_400.0
        // (path, size, added days ago, last opened days ago, installed app)
        let entries: [(String, Int64, Double, Double?, String?)] = [
            ("Downloads/Xcode_26.1.xip", 7_400_000_000, 210, nil, "Xcode"), ("Downloads/ubuntu-26.04-desktop-arm64.iso", 3_600_000_000, 180, 178, nil),
            ("Downloads/Docker.dmg", 1_920_000_000, 60, 60, "Docker"), ("Downloads/Figma-agent.dmg", 640_000_000, 150, 2, "Figma"),
            ("Downloads/Zoom installer.pkg", 310_000_000, 95, nil, nil), ("Downloads/Drivers/Logi Options+ Installer.pkg", 190_000_000, 400, 399, nil),
            ("Desktop/LibreOffice_25.8_MacOS_aarch64.dmg", 330_000_000, 30, 29, "LibreOffice"),
        ]
        var items = entries.map { path, size, added, opened, app in
            let dates = UsageDates(added: .now.addingTimeInterval(-added * day), lastOpened: opened.map { .now.addingTimeInterval(-$0 * day) })
            let kind = InstallerScanner.installerExtensions[(path as NSString).pathExtension] ?? .diskImage
            return InstallerItem(url: home.appending(path: path), kind: kind, size: size, isFolder: false, dates: dates,
                                 modified: .now.addingTimeInterval(-added * day), installedApp: app)
        }
        // (path, size, last changed days ago, folder)
        let partial: [(String, Int64, Double, Bool)] = [
            ("Downloads/Lecture 12.mp4.download", 860_000_000, 12, true), ("Downloads/Unconfirmed 418230.crdownload", 1_240_000_000, 20, false),
            ("Downloads/dataset-2026.tar.gz.part", 2_300_000_000, 45, false),
        ]
        items += partial.map { path, size, changed, folder in
            InstallerItem(url: home.appending(path: path), kind: .partialDownload, size: size, isFolder: folder,
                          dates: UsageDates(added: .now.addingTimeInterval(-(changed + 1) * day)), modified: .now.addingTimeInterval(-changed * day))
        }
        return items
    }()

    /// Two backups of one iPhone (the newer labelled latest), devices with one backup each, and one that didn't finish.
    static let deviceBackups: [DeviceBackup] = {
        let day = 86_400.0
        // (folder, device, product name, product type, version, days ago, size, encrypted)
        let entries: [(String, String, String?, String, String, Double, Int64, Bool)] = [
            ("00008130-001A2B3C4D5E801E", "Huy’s iPhone", "iPhone 16 Pro", "iPhone17,1", "26.0.1", 3, 61_400_000_000, true),
            ("00008027-000C11D2A3B4402E", "Living Room iPad", "iPad Pro (11-inch)", "iPad8,9", "17.7", 410, 23_800_000_000, false),
            ("00008130-001A2B3C4D5E801E-20260412-101500", "Huy’s iPhone", "iPhone 16 Pro", "iPhone17,1", "18.4", 194, 48_200_000_000, true),
            ("4f1c2d3e5a6b7c8d9e0f1a2b3c4d5e6f7a8b9c0d", "Old iPhone 8", "iPhone 8", "iPhone10,4", "16.7.10", 820, 14_100_000_000, false),
            ("00008110-000E2C4A1B3D401E", "Mai’s iPhone", "iPhone 13", "iPhone14,5", "18.6", 30, 9_200_000_000, false),
        ]
        return entries.map { folder, device, product, type, version, daysAgo, size, encrypted in
            // Mai’s backup was cut off halfway.
            let unfinished = device == "Mai’s iPhone"
            let details = DeviceBackup.Details(deviceName: device, productName: product, productType: type, osVersion: version,
                                               lastBackup: .now.addingTimeInterval(-daysAgo * day), isEncrypted: encrypted,
                                               deviceIdentifier: String(folder.prefix(25)), snapshotState: unfinished ? "uploading" : "finished")
            return DeviceBackup(url: home.appending(path: "Library/Application Support/MobileSync/Backup/\(folder)"), details: details,
                                size: size, problems: unfinished ? [.unfinished, .missing("Manifest.db")] : [])
        }
    }()

    /// Two Ollama tags of one model sharing their weights, so each frees almost nothing alone, and LM Studio models of
    /// each kind: a GGUF folder, an MLX folder and a model split into shards beside another quantization; then a Hugging
    /// Face model and dataset and a Whisper model.
    static let localModels: LocalModelCatalog = {
        let day = 86_400.0
        let ollama = home.appending(path: ".ollama/models"), lmStudio = home.appending(path: ".lmstudio/models")
        func blob(_ digit: Int) -> String {
            ollama.appending(path: "blobs/sha256-" + String(repeating: String(digit), count: 64)).path(percentEncoded: false)
        }
        let blobSizes: [Int: Int64] = [1: 4_920_000_000, 2: 12_288, 3: 8_990_000_000, 4: 19_850_000_000, 5: 8_192, 6: 4_096]
        var catalog = LocalModelCatalog()
        for (digit, size) in blobSizes {
            catalog.blobs[blob(digit)] = LocalModel.Item(url: URL(filePath: blob(digit)), size: size, fingerprint: nil)
        }
        // (model, tag, details, days ago, blobs)
        let pulled: [(String, String, [String], Double, [Int])] = [
            ("llama3.1", "latest", ["8.0B", "Q4_K_M"], 210, [1, 2]), ("llama3.1", "8b", ["8.0B", "Q4_K_M"], 210, [1, 2]),
            ("qwen2.5-coder", "14b", ["14.8B", "Q4_K_M"], 95, [3, 5]), ("deepseek-r1", "32b", ["32.8B", "Q4_K_M"], 40, [4, 6]),
        ]
        for (name, tag, details, daysAgo, digits) in pulled {
            let manifest = ollama.appending(path: "manifests/registry.ollama.ai/library/\(name)/\(tag)")
            let model = LocalModel(store: .ollama, name: name, tag: tag, details: details,
                                   downloaded: .now.addingTimeInterval(-daysAgo * day),
                                   items: [LocalModel.Item(url: manifest, size: 4_096, fingerprint: nil)], blobs: digits.map(blob))
            catalog.models.append(model)
            for digit in digits { catalog.users[blob(digit), default: []].insert(model.id) }
        }
        // (folder, files or nil for the whole folder, tag, format, days ago, size)
        let downloaded: [(String, [String]?, String, String, Double, Int64)] = [
            ("lmstudio-community/Meta-Llama-3.1-8B-Instruct-GGUF", nil, "Q4_K_M", "GGUF", 300, 4_920_000_000),
            ("mlx-community/Qwen3-30B-A3B-4bit", nil, "4-bit", "MLX", 25, 17_190_000_000),
            ("bartowski/gemma-2-27b-it-GGUF", ["gemma-2-27b-it-Q8_0-00001-of-00002.gguf", "gemma-2-27b-it-Q8_0-00002-of-00002.gguf"],
             "Q8_0", "GGUF", 160, 28_940_000_000),
            ("bartowski/gemma-2-27b-it-GGUF", ["gemma-2-27b-it-Q4_K_M.gguf"], "Q4_K_M", "GGUF", 150, 16_650_000_000),
        ]
        for (folder, files, tag, format, daysAgo, size) in downloaded {
            let base = lmStudio.appending(path: folder, directoryHint: .isDirectory)
            let urls = files?.map { base.appending(path: $0) } ?? [base]
            let items = urls.map { LocalModel.Item(url: $0, size: size / Int64(urls.count), fingerprint: nil) }
            catalog.models.append(LocalModel(store: .lmStudio, name: folder, tag: tag, details: [format],
                                             downloaded: .now.addingTimeInterval(-daysAgo * day), items: items))
        }
        // (store, name, item path, details, dataset, days ago, size)
        let python: [(LocalModel.Store, String, String, [String], Bool, Double, Int64)] = [
            (.huggingFace, "black-forest-labs/FLUX.1-schnell", ".cache/huggingface/hub/models--black-forest-labs--FLUX.1-schnell", [],
             false, 120, 33_700_000_000),
            (.huggingFace, "openai/gsm8k", ".cache/huggingface/hub/datasets--openai--gsm8k", [String(localized: "Dataset")], true, 60, 5_200_000),
            (.whisper, "large-v3", ".cache/whisper/large-v3.pt", ["PT"], false, 400, 3_090_000_000),
        ]
        for (store, name, path, details, isDataset, daysAgo, size) in python {
            catalog.models.append(LocalModel(store: store, name: name, tag: nil, details: details,
                                             downloaded: .now.addingTimeInterval(-daysAgo * day),
                                             items: [LocalModel.Item(url: home.appending(path: path), size: size, fingerprint: nil)],
                                             isDataset: isDataset))
        }
        return catalog
    }()
}
// Leftovers of removed apps (Applications)
extension PreviewFixtures {
    /// Stand-ins for your temporary and cache folders, which support files are shown by name in.
    static let temporaryFolder = home.appending(path: "private/var/folders/T", directoryHint: .isDirectory)
    static let cacheFolder = home.appending(path: "private/var/folders/C", directoryHint: .isDirectory)

    /// Sample support files of every kind for the app on screen, named after its real bundle ID and process but under
    /// ~/DonDep Preview, so none of them exists.
    static func supportFiles(of app: InstalledApp) -> [JunkItem] {
        let id = app.bundleID ?? "com.example.App", process = app.executable ?? app.name
        let library = home.appending(path: "Library")
        // (folder, name, size, note)
        let entries: [(URL, String, Int64, String?)] = [
            (library.appending(path: "Containers"), id, 1_240_000_000, nil),
            (library.appending(path: "Application Support"), id, 486_000_000, nil),
            (library.appending(path: "Caches"), id, 212_000_000, nil),
            (cacheFolder, id, 96_000_000, nil),
            (library.appending(path: "Application Support"), app.name, 64_000_000, LeftoverFinder.nameMatchNote),
            (temporaryFolder, id, 18_000_000, nil),
            (library.appending(path: "HTTPStorages"), id, 3_400_000, nil),
            (library.appending(path: AppTraces.reportsFolder), "\(process)_2026-08-02-221501_Mac.hang", 412_000, nil),
            (library.appending(path: AppTraces.reportsFolder), "\(process)-2026-09-14-101112.ips", 86_000, nil),
            (library.appending(path: "Saved Application State"), id + ".savedState", 48_000, nil),
            (library.appending(path: "Preferences"), id + ".plist", 12_000, nil),
            (library.appending(path: "LaunchAgents"), id + ".helper.plist", 4_096, nil),
        ]
        return entries.map { folder, name, size, note in
            JunkItem(url: folder.appending(path: name), size: size, selectedByDefault: note == nil, note: note)
        }
    }

    /// Sample files in /Library for the app on screen: a privileged helper with its daemon, its preferences and a folder
    /// named after it. Under ~/DonDep Preview/System, so none of them exists.
    static func systemFiles(of app: InstalledApp) -> [JunkItem] {
        let id = app.bundleID ?? "com.example.App"
        let library = home.appending(path: "System/Library")
        let entries: [(String, Int64)] = [("Application Support/\(app.name)", 85_400_000), ("PrivilegedHelperTools/\(id).helper", 1_240_000),
                                          ("Preferences/\(id).plist", 8_192), ("LaunchDaemons/\(id).helper.plist", 4_096)]
        return entries.map { path, size in
            JunkItem(url: library.appending(path: path), size: size, selectedByDefault: false, note: SystemLeftoverFinder.passwordNote)
        }
    }

    /// Plug-ins and panes of each kind, with their sizes, for `applications:results:plugins`.
    static let plugins: [InstalledApp] = {
        let library = home.appending(path: "Library")
        // (folder, bundle, name, bundle ID, version, kind)
        let entries: [(String, String, String, String, String, BundleKind)] = [
            ("Audio/Plug-Ins/VST3", "Serum.vst3", "Serum", "com.xferrecords.Serum.vst3", "1.368", .vst3),
            ("Audio/Plug-Ins/Components", "Serum.component", "Serum", "com.xferrecords.Serum.au", "1.368", .audioUnit),
            ("Audio/Plug-Ins/HAL", "BlackHole2ch.driver", "BlackHole 2ch", "audio.existential.BlackHole2ch", "0.6.1", .audioDriver),
            ("PreferencePanes", "Flux.prefPane", "Flux", "org.herf.Flux.prefpane", "42.1", .preferencePane),
            ("QuickLook", "QLMarkdown.qlgenerator", "QLMarkdown", "org.sbarex.QLMarkdown.generator", "1.0.18", .quickLook),
            ("Screen Savers", "Aerial.saver", "Aerial", "com.johncoates.Aerial", "3.4.2", .screenSaver),
        ]
        return entries.map { folder, bundle, name, id, version, kind in
            InstalledApp(url: library.appending(path: folder + "/" + bundle), name: name, bundleID: id, version: version, kind: kind)
        }
    }()

    static let pluginSizes: [Int64] = [124_000_000, 118_000_000, 1_900_000, 3_400_000, 5_800_000, 41_000_000]

    /// Made-up last uses for the listed apps, in turn: recent, long unused, never opened, a month, over a year.
    static func lastUse(_ index: Int) -> AppLastUse {
        let day = 86_400.0
        let uses: [AppLastUse] = [.used(.now.addingTimeInterval(-2 * 3_600)), .used(.now.addingTimeInterval(-214 * day)),
                                  .neverOpened(added: .now.addingTimeInterval(-410 * day)), .used(.now.addingTimeInterval(-33 * day)),
                                  .used(.now.addingTimeInterval(-530 * day)), .neverOpened(added: .now.addingTimeInterval(-3 * day))]
        return uses[index % uses.count]
    }

    static let removedApps: [RemovedApp] = {
        let day = 86_400.0
        // (bundle ID, name, last change days ago, [(path in Library, size, holds data)])
        let entries: [(String, String, Double, [(String, Int64, Bool)])] = [
            ("com.example.PhotoStudio", "Photo Studio", 140, [
                ("Containers/com.example.PhotoStudio", 1_240_000_000, true),
                ("Group Containers/ABCDE12345.com.example.PhotoStudio", 310_000_000, true),
                ("Containers/com.example.PhotoStudio.ThumbnailExtension", 8_200_000, true),
                ("Application Scripts/com.example.PhotoStudio", 0, false),
            ]),
            ("io.example.notes-desktop", "Notes Desktop", 260, [
                ("Application Support/io.example.notes-desktop", 486_000_000, true),
                ("Caches/io.example.notes-desktop", 212_000_000, false),
                ("Caches/io.example.notes-desktop.ShipIt", 96_000_000, false),
                ("/C/io.example.notes-desktop", 31_000_000, false),
                ("Logs/io.example.notes-desktop", 4_100_000, false),
                ("Logs/DiagnosticReports/Notes Desktop-2026-05-30-084512.ips", 64_000, false),
                ("Preferences/io.example.notes-desktop.plist", 12_000, false),
                ("Saved Application State/io.example.notes-desktop.savedState", 48_000, false),
            ]),
            ("com.example.screen-recorder", "com.example.screen-recorder", 95, [
                ("HTTPStorages/com.example.screen-recorder", 3_400_000, false),
                ("WebKit/com.example.screen-recorder", 1_900_000, false),
                ("Preferences/com.example.screen-recorder.plist", 8_000, false),
                ("LaunchAgents/com.example.screen-recorder.updater.plist", 4_096, false),
            ]),
        ]
        return entries.map { bundleID, name, daysAgo, files in
            // A path starting with /T/ or /C/ is in your temporary or cache folder, any other in ~/Library.
            let items = files.map { path, size, holdsData in
                let url = path.hasPrefix("/C/") ? cacheFolder.appending(path: String(path.dropFirst(3)))
                    : path.hasPrefix("/T/") ? temporaryFolder.appending(path: String(path.dropFirst(3))) : home.appending(path: "Library/" + path)
                return JunkItem(url: url, size: size, selectedByDefault: false, note: holdsData ? RemovedAppFinder.dataNote : nil,
                                appIDs: [bundleID])
            }
            // Photo Studio is still in the Trash, so its privacy permissions can be reset.
            return RemovedApp(bundleID: bundleID, name: name, items: items, lastChange: .now.addingTimeInterval(-daysAgo * day),
                              canResetPrivacy: bundleID == "com.example.PhotoStudio")
        }
    }()
}
// Cloud (Large & Old Files) and Space Map's cloud marks
extension PreviewFixtures {
    static let cloudRoots: [CloudRoot] = [
        CloudRoot(path: home.appending(path: CloudRoot.mobileDocuments).path(percentEncoded: false), provider: CloudRoot.iCloudDrive),
        CloudRoot(path: home.appending(path: CloudRoot.cloudStorage + "/Dropbox").path(percentEncoded: false), provider: "Dropbox"),
        CloudRoot(path: home.appending(path: CloudRoot.cloudStorage + "/GoogleDrive-me@example.com").path(percentEncoded: false),
                  provider: "Google Drive"),
    ]

    /// Downloaded files of each provider, two of them held back: one still uploading, one open in an app.
    static let cloudFiles: [CloudFile] = {
        let day = 86_400.0
        // (root, path inside it, size, last opened days ago, held)
        let entries: [(Int, String, Int64, Double?, String?)] = [
            (0, "com~apple~CloudDocs/Videos/Wedding 4K.mov", 8_400_000_000, 410, nil),
            (0, "com~apple~CloudDocs/Archive/Photos 2019.zip", 2_900_000_000, 720, nil),
            (0, "iCloud~com~apple~Keynote/Documents/Pitch deck.key", 1_200_000_000, 95, nil),
            (1, "Clients/Footage/Interview raw.mp4", 4_600_000_000, nil, nil),
            (1, "Shared/Design system.sketch", 890_000_000, 2, String(localized: "Not uploaded yet")),
            (2, "My Drive/Course recordings/Week 3.mp4", 1_700_000_000, 160, nil),
            (2, "My Drive/Datasets/survey-2026.parquet", 640_000_000, 1, CloudFileScanner.openNote),
        ]
        return entries.map { root, path, size, opened, held in
            let url = URL(filePath: cloudRoots[root].path + "/" + path)
            return CloudFile(url: url, size: size, provider: cloudRoots[root].provider, location: cloudRoots[root].location(of: url),
                             dates: UsageDates(lastOpened: opened.map { .now.addingTimeInterval(-$0 * day) }), held: held)
        }
    }()
}
#endif
