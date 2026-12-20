import Darwin
import Foundation

/// An installer, disk image or unfinished download, listed in the Installers view of Large & Old Files.
struct InstallerItem: Identifiable, Hashable, Sendable {
    enum Kind: Sendable, Equatable {
        /// `.dmg` or `.iso`, which macOS can mount.
        case diskImage
        /// `.pkg` or `.mpkg`, opened by Installer.
        case package
        /// `.xip`, the signed archive Apple ships Xcode in.
        case archive
        /// What a browser leaves while it downloads (`PartialDownloads`).
        case partialDownload

        var title: String {
            switch self {
            case .diskImage: String(localized: "Disk image")
            case .package: String(localized: "Installer package")
            case .archive: String(localized: "Archive")
            case .partialDownload: String(localized: "Unfinished download")
            }
        }
    }

    let url: URL
    let kind: Kind
    /// Allocated size; Safari's `.download` folder is measured whole.
    let size: Int64
    let isFolder: Bool
    let dates: UsageDates
    /// Last change of its content (for Safari's folder, of anything directly in it); `.distantPast` when unknown.
    let modified: Date
    /// The installed app it seems to be for, by name (`InstallerNames`), or for a mounted image the installed app with
    /// the bundle ID of the app inside it. Display only: it says an app of that name is there, not that it is the same one.
    var installedApp: String? = nil
    var fingerprint: Fingerprint? = nil

    var id: URL { url }
    var name: String { url.lastPathComponent }
    /// When it was last added or opened, else its last change, for sorting by date.
    var lastUse: Date { dates.lastUse ?? modified }

    static func == (lhs: InstallerItem, rhs: InstallerItem) -> Bool { lhs.url == rhs.url }
    func hash(into hasher: inout Hasher) { hasher.combine(url) }
}

/// Finds installers, disk images and unfinished downloads directly in ~/Downloads (and the folders in it), ~/Desktop
/// and the home folder. Hidden items, symbolic links, packages, Git working trees, iCloud placeholders, other disks,
/// ignored items and hard-linked files are left out, and an unfinished download until it has been left alone for a week.
struct InstallerScanner: Sendable {
    /// What removal allows at a path (`itemShape`): Safari's unfinished downloads are folders, everything else a file.
    enum Shape: Sendable { case file, folder }

    struct Result: Sendable {
        var items: [InstallerItem] = []
        /// Folders that exist but couldn't be listed (macOS asks for access to Desktop and Downloads).
        var unreadable: [URL] = []
    }

    var home: URL = FileFacts.userHome
    var exclusions: Exclusions = .saved
    var readDates: @Sendable (URL) -> UsageDates = { UsageDates.read($0) }
    /// The installed apps names are matched against; tests pass their own.
    var installedApps: @Sendable () -> [InstalledAppName] = { InstalledAppName.read() }

    /// Installers and disk images by extension. Sparse images and bundles are left out: people make those to keep their
    /// own files in, often encrypted, so they are not leftovers of an install.
    static let installerExtensions: [String: InstallerItem.Kind] = [
        "dmg": .diskImage, "iso": .diskImage, "pkg": .package, "mpkg": .package, "xip": .archive,
    ]

    /// An unfinished download is listed only once nothing in it changed for this long, since a paused one can be resumed.
    static let partialMinimumAge: TimeInterval = 7 * 86_400

    /// Folders looked in, relative to home, and whether the folders directly inside them are looked in too.
    static let folders: [(path: String, intoSubfolders: Bool)] = [("Downloads", true), ("Desktop", false), ("", false)]

    /// `attached` lets a mounted image name the app inside it. `progress` receives (items looked at, current name).
    func scan(attached: [AttachedDiskImage] = [], now: Date = .now,
              progress: (@Sendable (Int, String) -> Void)? = nil) -> Result {
        FileFacts.withoutMaterializing { list(attached: attached, now: now, progress: progress) }
    }

    private func list(attached: [AttachedDiskImage], now: Date, progress: (@Sendable (Int, String) -> Void)?) -> Result {
        let homePath = home.path(percentEncoded: false).trimmingSuffix("/")
        guard FileFacts.realPath(homePath) == homePath, let homeFacts = Fingerprint(path: homePath) else { return Result() }
        let apps = installedApps()
        let mounted = Dictionary(attached.map { (DiskImages.key($0.path), $0) }, uniquingKeysWith: { first, _ in first })
        let shared = SharedFiles()
        var result = Result()
        var looked = 0

        func consider(_ url: URL) -> Bool {
            if Task.isCancelled { return false }
            looked += 1
            progress?(looked, url.lastPathComponent)
            guard !exclusions.excludes(url), let facts = Fingerprint(url: url), !facts.isSymlink, !facts.isDataless,
                  facts.device == homeFacts.device else { return false }
            let path = url.path(percentEncoded: false).trimmingSuffix("/")
            guard let shape = Self.itemShape(of: path, home: homePath), facts.isDirectory == (shape == .folder),
                  !(facts.isRegularFile && facts.linkCount > 1) else { return facts.isDirectory }
            let ext = url.pathExtension.lowercased()
            let kind = Self.installerExtensions[ext] ?? .partialDownload
            let modified = kind == .partialDownload && facts.isDirectory ? Self.newestChange(inside: url, facts: facts) : facts.modificationDate
            if kind == .partialDownload, modified > now.addingTimeInterval(-Self.partialMinimumAge) { return false }
            var item = InstallerItem(url: url, kind: kind, size: FileSize.measure(url, sharing: shared).allocated,
                                     isFolder: facts.isDirectory, dates: readDates(url), modified: modified, fingerprint: facts)
            if kind != .partialDownload {
                item.installedApp = mounted[DiskImages.key(path)].flatMap { InstallerNames.installedApp(inside: $0, apps: apps) }
                    ?? InstallerNames.installedApp(forFileName: url.deletingPathExtension().lastPathComponent, apps: apps)
            }
            result.items.append(item)
            return false
        }

        for folder in Self.folders {
            let url = folder.path.isEmpty ? home : home.appending(path: folder.path, directoryHint: .isDirectory)
            let path = url.path(percentEncoded: false).trimmingSuffix("/")
            // Reached without a symbolic link, as removal requires.
            guard FileFacts.realPath(path) == path, Fingerprint(path: path)?.isDirectory == true else { continue }
            guard let children = Self.children(of: url) else { result.unreadable.append(url); continue }
            for child in children {
                // A folder that isn't an item itself is looked into once, if this folder allows it.
                guard consider(child), folder.intoSubfolders, isPlainFolder(child) else { continue }
                for grandchild in Self.children(of: child) ?? [] { _ = consider(grandchild) }
            }
        }
        return result
    }

    /// A folder to look into: not a package, not ignored, not holding a Git repository.
    private func isPlainFolder(_ url: URL) -> Bool {
        guard (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage != true, !exclusions.excludes(url) else { return false }
        return JunkScanner.fileType(url.path(percentEncoded: false).trimmingSuffix("/") + "/.git") == nil
    }

    private static func children(of folder: URL) -> [URL]? {
        (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]))?
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The latest change of a folder or anything directly in it: a download writes into the file inside.
    static func newestChange(inside folder: URL, facts: Fingerprint) -> Date {
        let inside = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        let changes = inside.compactMap { Fingerprint(url: folder.appending(path: $0))?.modificationDate }
        return (changes + [facts.modificationDate]).max() ?? facts.modificationDate
    }

    /// The shape removal allows at `path` (`RemovalPolicy.Scope.installer`), or nil: a visible item named with an
    /// installer or unfinished-download extension, directly in home, ~/Desktop or ~/Downloads, or in a visible folder
    /// directly inside ~/Downloads. Safari's `.download` is a folder; everything else a file.
    static func itemShape(of path: String, home: String) -> Shape? {
        let name = (path as NSString).lastPathComponent, parent = (path as NSString).deletingLastPathComponent
        let downloads = home + "/Downloads"
        let isNested = (parent as NSString).deletingLastPathComponent == downloads && !(parent as NSString).lastPathComponent.hasPrefix(".")
        guard !name.hasPrefix("."), [home, home + "/Desktop", downloads].contains(parent) || isNested else { return nil }
        let ext = (name as NSString).pathExtension.lowercased()
        if installerExtensions[ext] != nil { return .file }
        guard OldDownloadsScanner.partialExtensions.contains(ext) else { return nil }
        return ext == "download" ? .folder : .file
    }
}

/// Which programs leave an unfinished download, by its extension, so it is held back while one of them runs.
enum PartialDownloads {
    struct Maker: Sendable {
        let name: String
        /// Lowercased, as `ProcessStats.runningBundleIDs` reports them.
        let bundleIDs: [String]
    }

    static let safari = Maker(name: "Safari", bundleIDs: ["com.apple.safari", "com.apple.safaritechnologypreview"])
    static let firefox = Maker(name: "Firefox", bundleIDs: ["org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly"])
    static let opera = Maker(name: "Opera", bundleIDs: ["com.operasoftware.opera", "com.operasoftware.operagx"])
    /// Browsers built on Chromium, which all write `.crdownload`.
    static let chromium: [Maker] = [
        Maker(name: "Chrome", bundleIDs: ["com.google.chrome", "com.google.chrome.beta", "com.google.chrome.dev", "com.google.chrome.canary"]),
        Maker(name: "Chromium", bundleIDs: ["org.chromium.chromium"]),
        Maker(name: "Microsoft Edge", bundleIDs: ["com.microsoft.edgemac", "com.microsoft.edgemac.beta", "com.microsoft.edgemac.dev",
                                                  "com.microsoft.edgemac.canary"]),
        Maker(name: "Brave", bundleIDs: ["com.brave.browser", "com.brave.browser.beta", "com.brave.browser.nightly"]),
        Maker(name: "Arc", bundleIDs: ["company.thebrowser.browser"]),
        Maker(name: "Vivaldi", bundleIDs: ["com.vivaldi.vivaldi"]),
        opera,
    ]
    /// Transmission names its unfinished files `.part` too.
    static let transmission = Maker(name: "Transmission", bundleIDs: ["org.m0k.transmission"])

    static var all: [Maker] { [safari, firefox, transmission] + chromium }

    /// `.partial` could be from any of them, so every one holds it.
    static func makers(ofExtension ext: String) -> [Maker] {
        switch ext.lowercased() {
        case "download": [safari]
        case "crdownload": chromium
        case "part": [firefox, transmission]
        case "opdownload": [opera]
        default: all
        }
    }

    /// The name of a running program that may still be writing it, or nil.
    static func runningMaker(of url: URL, runningBundleIDs: Set<String>) -> String? {
        makers(ofExtension: url.pathExtension).first { $0.bundleIDs.contains(where: runningBundleIDs.contains) }?.name
    }
}

/// Why an installer can't be selected or removed now. Checked when listing and again right before removal.
enum InstallerHold: Equatable, Sendable {
    /// The image is attached, usually with its volume mounted.
    case mounted
    /// `hdiutil` couldn't say which images are attached, so no disk image is removed.
    case mountUnknown
    /// The program that writes it is running and may still be downloading.
    case running(String)

    /// For the row's badge.
    var note: String {
        switch self {
        case .mounted: String(localized: "Mounted")
        case .mountUnknown: String(localized: "Can’t tell if mounted")
        case .running(let name): String(localized: "\(name) is running")
        }
    }

    /// For the list of skipped items.
    var message: String {
        switch self {
        case .mounted: String(localized: "It is mounted. Eject it in Finder, then scan again.")
        case .mountUnknown: String(localized: "CLMM couldn’t check whether it is mounted.")
        case .running(let name): String(localized: "\(name) is running and may still be downloading it.")
        }
    }

    /// `attached` holds `DiskImages.key` of every attached image, nil when unknown.
    static func reason(for item: InstallerItem, attached: Set<String>?, runningBundleIDs: Set<String>) -> InstallerHold? {
        switch item.kind {
        case .diskImage:
            guard let attached else { return .mountUnknown }
            return attached.contains(DiskImages.key(item.url.path(percentEncoded: false))) ? .mounted : nil
        case .partialDownload:
            return PartialDownloads.runningMaker(of: item.url, runningBundleIDs: runningBundleIDs).map(InstallerHold.running)
        case .package, .archive:
            return nil
        }
    }
}

/// A disk image macOS has attached, as `hdiutil info` reports it.
struct AttachedDiskImage: Equatable, Sendable {
    /// The image file.
    let path: String
    /// Where its volumes are mounted; empty when it is attached without one.
    let mountPoints: [String]
}

enum DiskImages {
    static let hdiutil = "/usr/bin/hdiutil"

    /// `hdiutil info -plist`, which only reads; nil when it fails, takes over 10 seconds or prints anything unexpected.
    static func attached(run: (String, [String]) -> String? = { CommandRunner.run($0, $1, timeout: 10) }) -> [AttachedDiskImage]? {
        run(hdiutil, ["info", "-plist"]).flatMap(parse)
    }

    /// The `images` of hdiutil's property list, each with an absolute `image-path` and the absolute `mount-point`s of its
    /// `system-entities`. Fails closed: nil unless it is hdiutil's dictionary and every image names its file.
    static func parse(_ output: String) -> [AttachedDiskImage]? {
        guard let plist = try? PropertyListSerialization.propertyList(from: Data(output.utf8), format: nil) as? [String: Any],
              plist["framework"] != nil || plist["images"] != nil else { return nil }
        guard let images = plist["images"] else { return [] }
        guard let list = images as? [[String: Any]] else { return nil }
        var attached: [AttachedDiskImage] = []
        for image in list {
            guard let path = image["image-path"] as? String, path.hasPrefix("/") else { return nil }
            let entities = image["system-entities"] as? [[String: Any]] ?? []
            let mounts = entities.compactMap { $0["mount-point"] as? String }.filter { $0.hasPrefix("/") }
            attached.append(AttachedDiskImage(path: path, mountPoints: mounts))
        }
        return attached
    }

    /// How an image is looked up: resolved when it still exists, and without case, as the file system compares names.
    static func key(_ path: String) -> String {
        (FileFacts.realPath(path) ?? path).lowercased()
    }
}

/// An app in /Applications or ~/Applications (or one folder down), Apple's included, with the names it goes by.
struct InstalledAppName: Sendable, Equatable {
    /// As shown to people: `CFBundleDisplayName`, `CFBundleName` or the file name.
    let name: String
    /// `InstallerNames.key` of the file name, display name and bundle name.
    let keys: Set<String>
    let bundleID: String?

    static func read(in directories: [URL] = AppCatalog.defaultDirectories) -> [InstalledAppName] {
        var apps: [InstalledAppName] = []
        for directory in directories {
            for url in FileSize.children(of: directory) {
                if url.pathExtension == "app" {
                    apps += [app(at: url)].compactMap { $0 }
                } else if FileSize.isDirectory(url), Fingerprint(url: url)?.isSymlink == false {
                    apps += FileSize.children(of: url).filter { $0.pathExtension == "app" }.compactMap(app(at:))
                }
            }
        }
        return apps
    }

    /// Its Info.plist, read as a file (no `Bundle`, which would stay cached).
    static func app(at url: URL) -> InstalledAppName? {
        guard Fingerprint(url: url)?.isDirectory == true else { return nil }
        let info = NSDictionary(contentsOf: url.appending(path: "Contents/Info.plist")) as? [String: Any] ?? [:]
        let fileName = url.deletingPathExtension().lastPathComponent
        let display = info["CFBundleDisplayName"] as? String, bundleName = info["CFBundleName"] as? String
        let keys = Set([fileName, display, bundleName].compactMap { $0 }.map(InstallerNames.key).filter { !$0.isEmpty })
        return InstalledAppName(name: display ?? bundleName ?? fileName, keys: keys, bundleID: info["CFBundleIdentifier"] as? String)
    }
}

/// Matches an installer to an installed app by name, the only thing cheaply known about most of them.
enum InstallerNames {
    /// Words that say how a file was built or packed, never what it installs.
    static let noise: Set<String> = [
        "mac", "macos", "osx", "darwin", "universal", "arm", "arm64", "aarch64", "x64", "x86", "amd64", "intel", "silicon",
        "install", "installer", "setup", "download", "latest", "stable", "release", "signed", "offline", "online", "full",
        "dmg", "pkg", "mpkg", "xip", "iso",
    ]

    /// Lowercased letters and digits only: "Google Chrome" and "googlechrome" give the same key.
    static func key(_ name: String) -> String {
        String(name.lowercased().unicodeScalars.filter(CharacterSet.alphanumerics.contains).map(Character.init))
    }

    /// The words of a file name that may name a product: split at spaces, dashes, underscores, dots, plus signs and
    /// brackets, leaving out version numbers ("26.1", "v2", "4b2") and `noise`.
    static func words(of fileName: String) -> [String] {
        fileName.split(whereSeparator: { " -_.+()[]".contains($0) }).map(String.init).filter { word in
            let folded = word.lowercased()
            return !noise.contains(folded) && folded.wholeMatch(of: /v?\d+[a-z]{0,2}\d*/) == nil
        }
    }

    /// The installed app whose name the leading words of `fileName` spell, the longest first ("Google Chrome 131.dmg"
    /// gives Google Chrome, "Figma-agent.dmg" Figma when no app is named Figma Agent). At least three letters.
    static func installedApp(forFileName fileName: String, apps: [InstalledAppName]) -> String? {
        let words = words(of: fileName)
        for count in stride(from: words.count, through: 1, by: -1) {
            let key = key(words.prefix(count).joined())
            guard key.count >= 3 else { continue }
            if let app = apps.first(where: { $0.keys.contains(key) }) { return app.name }
        }
        return nil
    }

    /// For a mounted image: the installed app with the bundle ID of an app at the top of its volume, else the one its
    /// volume's name spells. Only reads the volume's listing and the apps' Info.plist.
    static func installedApp(inside image: AttachedDiskImage, apps: [InstalledAppName]) -> String? {
        for mount in image.mountPoints {
            let bundles = FileSize.children(of: URL(filePath: mount, directoryHint: .isDirectory)).filter { $0.pathExtension == "app" }
            for bundle in bundles {
                guard let id = InstalledAppName.app(at: bundle)?.bundleID?.lowercased() else { continue }
                if let app = apps.first(where: { $0.bundleID?.lowercased() == id }) { return app.name }
            }
        }
        return image.mountPoints.lazy.compactMap { installedApp(forFileName: ($0 as NSString).lastPathComponent, apps: apps) }.first
    }
}
