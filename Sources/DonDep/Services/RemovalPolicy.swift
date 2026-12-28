import Darwin
import Foundation

/// Checks every item again immediately before it is removed, failing closed: the item must still be what was
/// reviewed, inside the folders the action may touch, and something the Trash can take back.
struct RemovalPolicy: Sendable {
    enum Scope: Sendable {
        /// Items found by the junk scanner.
        case junk
        /// Single files the user picked in Large & Old Files.
        case userFile
        /// An app bundle in /Applications or ~/Applications, or a plug-in or pane directly in its folder of ~/Library
        /// (`BundleKind.pluginFolders`) with that folder's extension.
        case application
        /// An app's support files found by the leftover templates, its crash reports, and the items named after its bundle
        /// ID directly in your temporary and cache folders (`AppTraces`).
        case appLeftover
        /// A whole iPhone or iPad backup: a folder directly inside ~/Library/Application Support/MobileSync/Backup.
        /// The only way into MobileSync, which stays protected for everything else.
        case deviceBackup
        /// A downloaded AI model: exactly a reviewed Ollama manifest or blob in ~/.ollama/models, an LM Studio model
        /// folder or GGUF file in ~/.lmstudio/models, a Hugging Face `models--…` or `datasets--…` folder in
        /// ~/.cache/huggingface/hub, or a model file in Torch hub's checkpoints, ~/.cache/whisper or ~/.keras/models
        /// (`LocalModelScanner.itemKind`). Nothing else there, nor anywhere else.
        case localModel
        /// An installer, disk image or unfinished download from Large & Old Files' Installers: exactly a reviewed item of
        /// the shape `InstallerScanner.itemShape` allows (its extensions, directly in home, ~/Desktop or ~/Downloads, or
        /// one folder down in ~/Downloads). Nothing else there, nor anywhere else.
        case installer
        /// A Launch Agent's `.plist` the Launch Agents list showed: exactly that regular file, directly in
        /// ~/Library/LaunchAgents, to the Trash. Nothing else there, nor the folder.
        case launchAgent
        /// What Finder put in the Trash of an external disk: exactly a reviewed item directly inside
        /// `/Volumes/<disk>/.Trashes/<uid>` (this user's folder only), deleted permanently as from ~/.Trash. The only way
        /// onto a disk other than the startup disk, and onto FAT, exFAT and HFS+ disks that ignore owners
        /// (`checkVolumeTrash`).
        case volumeTrash
        /// Never removed: the downloads of cloud files are evicted (`CloudEviction`), and a plan of this scope only
        /// records what was reviewed. No folder is allowed, so removal refuses every item.
        case cloudDownload
        /// An app's files in /Library (`SystemLeftoverFinder`): an item directly in one of its folders, of the shape that
        /// folder holds, never Apple's. They belong to the administrator, so only Finder moves them, after macOS asks for
        /// the password (`Cleaner.removeThroughFinder`). Trash only.
        case systemLeftover
        /// A project's build output from Cleanup (`BuildOutput`): exactly a reviewed folder that is still the build output
        /// it was listed as (its name, the project file beside it and the tool's file inside, `BuildOutput.kind`), with no
        /// Git repository, signing key or file Git tracks inside. Nothing else, nor anywhere else. Trash only.
        case projectBuild
    }

    enum Refusal: Error, Equatable, CustomStringConvertible {
        case missing, notCanonical, outsideAllowedFolders, protectedLocation, gitRepository
        case changedSinceReview, unsupportedKind, notOwner, locked, placeholder, hardLinked, parentNotWritable
        case stickyFolder, deleteDenied, mountPoint, containsMount, unsupportedVolume, otherVolume, cloudSynced
        case excluded
        case liveSocket
        case diskEjected
        case notBuildOutput, signingKey, trackedByGit
        case unreadableInside

        var description: String {
            switch self {
            case .missing: String(localized: "It no longer exists.")
            case .notCanonical: String(localized: "Its path goes through a symbolic link.")
            case .outsideAllowedFolders: String(localized: "It is outside the folders this action may change.")
            case .protectedLocation: String(localized: "It is in a protected location.")
            case .gitRepository: String(localized: "It contains a Git repository.")
            case .changedSinceReview: String(localized: "It changed after the scan. Scan again to review it.")
            case .unsupportedKind: String(localized: "Only files and folders can be removed.")
            case .notOwner: String(localized: "It belongs to another user.")
            case .locked: String(localized: "It is locked.")
            case .placeholder: String(localized: "It is stored in iCloud and not downloaded.")
            case .hardLinked: String(localized: "Other copies share its data, so removing it frees no space.")
            case .parentNotWritable: String(localized: "Its folder cannot be changed.")
            case .stickyFolder: String(localized: "Its folder only lets each user remove their own items.")
            case .deleteDenied: String(localized: "Its permissions do not allow deleting it.")
            case .mountPoint: String(localized: "It is a separate disk mounted here.")
            case .containsMount: String(localized: "Another disk is mounted inside it.")
            case .unsupportedVolume: String(localized: "It is on a network, read-only or non-APFS disk.")
            case .otherVolume: String(localized: "It is on a different disk from the folder it was found in.")
            case .cloudSynced: String(localized: "It is in a folder synced with a cloud service.")
            case .excluded: String(localized: "It is on your ignore list.")
            case .liveSocket: String(localized: "It holds a socket or pipe a running program may be using.")
            case .diskEjected: String(localized: "Its disk is no longer connected.")
            case .notBuildOutput: String(localized: "It is no longer a project's build output.")
            case .signingKey: String(localized: "It holds signing keys or certificates.")
            case .trackedByGit: String(localized: "Git tracks files inside it, or Git couldn't be asked.")
            case .unreadableInside: String(localized: "Part of it can't be read, so what's inside can't be checked.")
            }
        }
    }

    let home: String
    /// The ignore list: items on it, and folders holding something on it, are never removed.
    var exclusions: Exclusions = .saved
    /// Exact paths this action may also move to the Trash although they are outside its folders, such as each
    /// `node_modules` folder or LaunchAgent the scan listed. Only the item itself, never anything else beside it, and only
    /// for the scopes whose reviews list exact items (`listsExactItems`).
    var allowedItems: Set<String> = []
    /// The Library for all users, which `.systemLeftover` reaches into; tests use a folder of their own.
    var systemLibrary = "/Library"
    /// Asks Git whether a project's build output holds files it tracks (`.projectBuild`); tests answer for it.
    var gitTracking = GitTracking()

    /// The user's own temporary folder, canonical, where junk may also be removed.
    let temporaryFolder: String?
    /// The shared temporary folder (/private/tmp), canonical, where junk may also be removed: only this user's own items,
    /// since removal refuses anything another user owns.
    let sharedTemporaryFolder: String?
    /// macOS's cache folder for the user (/private/var/folders/…/C), canonical, where junk may remove only other apps'
    /// items directly inside (`DarwinCache.isItem`), and an app's support files its items named by its bundle IDs.
    let userCacheFolder: String?

    /// Where external disks are mounted, how a mount is read and the devices of the startup disk (its system and Data
    /// volumes), for `volumeTrash`; tests point them at a temporary folder.
    var volumesFolder = VolumeTrash.volumesFolder
    var volumeFacts: @Sendable (String) -> FileFacts.Volume? = FileFacts.volume(of:)
    var startupDevices: Set<Int32> = VolumeTrash.startupDevices

    /// Without `temporaryFolder`, the user's own is used only for the real home, so a policy for another home (tests)
    /// never reaches the real temporary folder; the same goes for the other two.
    init(home: URL = FileFacts.userHome, temporaryFolder: URL? = nil, sharedTemporaryFolder: URL? = nil, userCacheFolder: URL? = nil) {
        self.home = home.path(percentEncoded: false).trimmingSuffix("/")
        let isRealHome = self.home == FileFacts.userHome.path(percentEncoded: false).trimmingSuffix("/")
        self.temporaryFolder = (temporaryFolder ?? (isRealHome ? FileFacts.userTemporaryFolder : nil))
            .map { $0.path(percentEncoded: false).trimmingSuffix("/") }
        self.sharedTemporaryFolder = (sharedTemporaryFolder ?? (isRealHome ? FileFacts.sharedTemporaryFolder : nil))
            .map { $0.path(percentEncoded: false).trimmingSuffix("/") }
        self.userCacheFolder = (userCacheFolder ?? (isRealHome ? FileFacts.userCacheFolder : nil))
            .map { $0.path(percentEncoded: false).trimmingSuffix("/") }
    }

    /// Home-relative locations nothing may touch: mail, messages, browsing data, keychains, photos and other personal data.
    private static let protectedInHome = [
        "/Library/Mail", "/Library/Messages", "/Library/Safari", "/Library/Keychains", "/Library/Containers",
        "/Library/Group Containers", "/Library/Application Support/MobileSync", "/Library/Photos",
        "/Library/Mobile Documents", "/Library/CloudStorage",
    ]

    /// Where Finder keeps iPhone and iPad backups, one folder per device.
    static let deviceBackupFolder = "/Library/Application Support/MobileSync/Backup"

    /// Folders that may hold removable items but must never be removed themselves.
    private static let standardFolders = [
        "/Applications", "/Desktop", "/Documents", "/Downloads", "/Library", "/Movies", "/Music", "/Pictures",
        "/Public", "/Sites", "/.Trash",
    ]

    /// Sync folders that older Dropbox, OneDrive, Google Drive and Box clients keep directly in home, matched on the
    /// name or the name followed by a space ("OneDrive - Company", "Dropbox (Team)").
    private static let legacySyncFolders = ["dropbox", "onedrive", "google drive", "box"]

    func allowedRoots(for scope: Scope, permanently: Bool) -> [String] {
        switch scope {
        case .junk:
            // Whole folders and folders with a "*" are reached only as exactly their items (`JunkScanner.exactItemFolder`).
            let sources = JunkScanner.sources.filter { ($0.kind == .trash) == permanently && !$0.isWholeFolder && !$0.directory.contains("*") }
            var roots = sources.map { home + "/" + $0.directory }
            if !permanently { roots += [temporaryFolder, sharedTemporaryFolder, userCacheFolder].compactMap { $0 } }
            return roots
        case .userFile:
            return [home]
        case .application:
            return ["/Applications", home + "/Applications"] + BundleKind.pluginFolders.map { home + "/" + $0.folder }
        case .appLeftover:
            return LeftoverFinder.folders.map { home + "/Library/" + $0 } + (permanently ? [] : [temporaryFolder, userCacheFolder].compactMap { $0 })
        case .deviceBackup:
            // Trash only: a backup is never deleted outright.
            return permanently ? [] : [home + Self.deviceBackupFolder]
        case .localModel:
            // Trash only, like a backup: a model can take hours to download again.
            return permanently ? [] : LocalModelScanner.folders.map { home + "/" + $0 }
        case .installer:
            // Trash only, like everything the user picks.
            return permanently ? [] : [home]
        case .launchAgent:
            // Trash only, so Put Back can return an agent that turns out to be needed.
            return permanently ? [] : [home + "/" + LaunchAgentScanner.folder]
        case .volumeTrash, .cloudDownload, .projectBuild:
            // Checked on its own (`checkVolumeTrash`), never removed at all, or (build output) reached only as the
            // exact folders reviewed (`allowedItems`).
            return []
        case .systemLeftover:
            return permanently ? [] : SystemLeftoverFinder.folders.map { systemLibrary + "/" + $0 }
        }
    }

    func check(_ url: URL, scope: Scope, reviewed: Fingerprint?, permanently: Bool = false) -> Refusal? {
        let path = url.path(percentEncoded: false).trimmingSuffix("/")
        if scope == .volumeTrash { return checkVolumeTrash(path, reviewed: reviewed, permanently: permanently) }

        // The resolved path must be the path itself, so a symbolic link on the way cannot redirect the removal.
        guard let resolved = FileFacts.realPath(path) else { return .missing }
        guard resolved == path else { return .notCanonical }
        if exclusions.excludes(path) || exclusions.hasExcludedItems(inside: path) { return .excluded }

        let isAllowedItem = !permanently && Self.listsExactItems(scope) && allowedItems.contains(path)
        // Browser profile caches are matched exactly, so nothing else in ~/Library/Application Support is reachable.
        let browserData = scope == .junk && !permanently ? Browser.dataFolder(holding: path, home: home) : nil
        // A whole-folder cache (~/.m2/repository) or an item of a folder matched by pattern, exactly that shape.
        let sourceFolder = scope == .junk && !permanently ? JunkScanner.exactItemFolder(of: path, home: home) : nil
        guard let root = allowedRoots(for: scope, permanently: permanently).first(where: { path.isStrictDescendant(of: $0) })
                ?? browserData ?? sourceFolder ?? (isAllowedItem ? (path as NSString).deletingLastPathComponent : nil) else {
            return .outsideAllowedFolders
        }
        // In macOS's cache folder only other apps' items directly inside, never macOS's own.
        if scope == .junk, root == userCacheFolder, !DarwinCache.isItem(path, in: root) { return .outsideAllowedFolders }
        // Only the exact items the review listed, each of a shape a model is stored in.
        let modelKind = scope == .localModel ? LocalModelScanner.itemKind(of: path, home: home) : nil
        if scope == .localModel, !isAllowedItem || modelKind == nil
            || !allowedRoots(for: scope, permanently: permanently).contains(root) {
            return .outsideAllowedFolders
        }
        let installerShape = scope == .installer ? InstallerScanner.itemShape(of: path, home: home) : nil
        if scope == .installer, !isAllowedItem || installerShape == nil
            || !allowedRoots(for: scope, permanently: permanently).contains(root) {
            return .outsideAllowedFolders
        }
        if scope == .launchAgent, !isAllowedItem || !allowedRoots(for: scope, permanently: permanently).contains(root)
            || (path as NSString).deletingLastPathComponent != root || !path.lowercased().hasSuffix(".plist") {
            return .outsideAllowedFolders
        }
        if scope == .projectBuild, !isAllowedItem { return .outsideAllowedFolders }
        // Still the build output it was listed as: its name, its project file beside it, the tool's file inside.
        if scope == .projectBuild, BuildOutput.kind(ofFolder: path) == nil { return .notBuildOutput }
        let crashReport = scope == .appLeftover ? isInReportsFolder(path) : false
        if scope == .appLeftover, !hasSupportFileShape(path, root: root, crashReport: crashReport) { return .outsideAllowedFolders }
        // A plug-in only directly in its own folder, with that folder's extension; never the folder or anything inside.
        if scope == .application, root.isStrictDescendant(of: home + "/Library"),
           BundleKind.pluginFolder(holding: path, home: home) != root { return .outsideAllowedFolders }
        let systemFileKind = scope == .systemLeftover ? SystemLeftoverFinder.itemKind(of: path, in: systemLibrary) : nil
        if scope == .systemLeftover, systemFileKind == nil { return .outsideAllowedFolders }
        var protected = Self.protectedInHome.map { home + $0 }
        if scope == .userFile || scope == .installer { protected.append(home + "/Library") }
        if scope == .deviceBackup {
            // Only a backup folder itself, never something inside one or anywhere else in MobileSync.
            guard (path as NSString).deletingLastPathComponent == root else { return .outsideAllowedFolders }
            protected.removeAll { $0 == home + "/Library/Application Support/MobileSync" }
        }
        // Compared case-insensitively, because the file system is: fail closed on any spelling.
        let folded = path.lowercased()
        if protected.contains(where: { folded.isDescendant(orSameAs: $0.lowercased()) }), !isAppContainer(folded, scope: scope),
           !isReviewedContainerCache(path, scope: scope, isAllowedItem: isAllowedItem) {
            return .protectedLocation
        }
        if Self.standardFolders.contains(where: { folded == (home + $0).lowercased() }) { return .protectedLocation }
        if scope == .junk, isShutToJunk(path, folded: folded, isAllowedItem: isAllowedItem, browserData: browserData) {
            return .protectedLocation
        }
        if path.split(separator: "/").contains(where: { $0.lowercased() == ".git" }) { return .gitRepository }

        guard let current = Fingerprint(path: path) else { return .missing }
        if let reviewed, !reviewed.isUnchanged(comparedTo: current) { return .changedSinceReview }
        guard current.isRegularFile || current.isDirectory else { return .unsupportedKind }
        if scope == .deviceBackup, !current.isDirectory { return .unsupportedKind }
        if crashReport, !current.isRegularFile { return .unsupportedKind }
        if scope == .application, BundleKind.pluginFolder(holding: path, home: home) != nil, !current.isDirectory { return .unsupportedKind }
        if systemFileKind == .file, !current.isRegularFile { return .unsupportedKind }
        if let modelKind, current.isDirectory != (modelKind == .folder) { return .unsupportedKind }
        if let installerShape, current.isDirectory != (installerShape == .folder) { return .unsupportedKind }
        if scope == .launchAgent, !current.isRegularFile { return .unsupportedKind }
        if scope == .projectBuild, !current.isDirectory { return .unsupportedKind }
        // A `.git` folder, or the `.git` file of a linked worktree or submodule (lstat, so a dangling link counts too).
        if current.isDirectory, JunkScanner.fileType(path + "/.git") != nil { return .gitRepository }
        if current.isLocked { return .locked }
        if current.isDataless { return .placeholder }

        // Its folder and its disk, for every scope: a password prompt makes none of these safe.
        let parentPath = (path as NSString).deletingLastPathComponent
        var parent = stat()
        guard lstat(parentPath, &parent) == 0, parent.st_mode & S_IFMT == S_IFDIR else { return .parentNotWritable }
        // Finder moves an app's files in /Library as the administrator, so a sticky folder there lets it.
        let remover = scope == .systemLeftover ? 0 : getuid()
        if !Self.stickyAllows(parentMode: parent.st_mode, parentOwner: parent.st_uid, itemOwner: current.uid, user: remover) {
            return .stickyFolder
        }
        guard let volume = FileFacts.volume(of: path) else { return .unsupportedVolume }
        if Self.isMountRoot(path, device: current.device, parentDevice: parent.st_dev, mountedOn: volume.mountedOn) { return .mountPoint }
        guard Self.isSupportedVolume(type: volume.type, flags: volume.flags) else { return .unsupportedVolume }
        // A disk mounted deeper inside the allowed folder keeps the same device between item and parent.
        var rootInfo = stat()
        guard lstat(root, &rootInfo) == 0, rootInfo.st_dev == current.device else { return .otherVolume }
        if isCloudSynced(path) { return .cloudSynced }
        // Removing a folder must never reach into a disk mounted inside it; unreadable mounts count as one.
        if current.isDirectory {
            guard let mounts = FileFacts.mountedPaths(), !Self.mountLiesInside(path, mounts: mounts) else { return .containsMount }
        }

        // Apps installed by an administrator or the App Store, and an app's files in /Library, belong to another user;
        // macOS asks for a password instead. Never someone else's own files.
        if scope == .systemLeftover, current.uid != 0, current.uid != getuid() { return .notOwner }
        guard scope != .application, scope != .systemLeftover else { return nil }
        if current.uid != getuid() { return .notOwner }
        if scope == .userFile || scope == .localModel || scope == .installer || scope == .launchAgent, current.isRegularFile, current.linkCount > 1 {
            return .hardLinked
        }
        if parent.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) != 0 { return .parentNotWritable }
        if access(parentPath, W_OK | X_OK) != 0 { return .parentNotWritable }
        // Honours an ACL entry that denies deleting, which neither the owner nor `access` reveals.
        if !FileFacts.deleteAllowed(path) { return .deleteDenied }
        // Packages in node_modules can hold their own repository (a `.git` folder, or a `.git` file for a submodule).
        if isAllowedItem, current.isDirectory, scope != .projectBuild, let refusal = Self.gitRepositoryRefusal(path) { return refusal }
        // Build output: no repository or signing key inside (one walk), and no file Git tracks.
        if scope == .projectBuild, let refusal = BuildOutput.protection(of: path, git: gitTracking) { return refusal }
        // A program may be talking through a socket or FIFO in a cache or temporary folder; moving it would cut it off.
        if scope == .junk, !permanently, current.isDirectory, JunkRules.holdsLiveSocket(path) { return .liveSocket }
        return nil
    }

    /// The scopes whose reviews list exact items (`allowedItems`): junk found outside its folders, and the models,
    /// installers, Launch Agents and build output each reached only as listed. Every other scope stays within its own folders, whatever
    /// `allowedItems` holds, so a cloud download, a backup, an app or a user's file is never reached as a listed item.
    private static func listsExactItems(_ scope: Scope) -> Bool {
        [.junk, .localModel, .installer, .launchAgent, .projectBuild].contains(scope)
    }

    /// Within ~/Library/Logs/DiagnosticReports, compared ignoring case as the file system does.
    private func isInReportsFolder(_ path: String) -> Bool {
        path.lowercased().isDescendant(orSameAs: (home + "/Library/" + AppTraces.reportsFolder).lowercased())
    }

    /// Outside the bundle-ID folders, an app's support files have two exact shapes: a report directly in
    /// DiagnosticReports, and an item named like a bundle ID (not Apple's) directly in your temporary or cache folder.
    /// Never those folders themselves, nor anything deeper or otherwise named.
    private func hasSupportFileShape(_ path: String, root: String, crashReport: Bool) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        if crashReport {
            return parent.lowercased() == (home + "/Library/" + AppTraces.reportsFolder).lowercased() && AppTraces.isReportName(name)
        }
        if root == temporaryFolder || root == userCacheFolder { return parent == root && AppTraces.isAppItemName(name) }
        return true
    }

    /// Folders inside `protectedInHome` that hold one container per app.
    private static let containerFolders = ["/Library/Containers", "/Library/Group Containers"]

    /// An app's own sandbox or group container, which only its support files may remove: a direct child of
    /// ~/Library/Containers or ~/Library/Group Containers (never the folder itself or anything deeper), and not Apple's.
    private func isAppContainer(_ folded: String, scope: Scope) -> Bool {
        guard scope == .appLeftover else { return false }
        let parent = (folded as NSString).deletingLastPathComponent, name = (folded as NSString).lastPathComponent
        return Self.containerFolders.contains { parent == (home + $0).lowercased() } && !LeftoverFinder.isAppleName(name)
    }

    /// A cache or log inside an app's container that the scan listed and the user reviewed, going to the Trash: a child
    /// of a container's Data/Library/Caches or Data/Library/Logs or a known media cache (`AppContainer`), or an item in
    /// Mail's downloads folder (`MailDownloads`) or a copy Universal Clipboard left (`SharedClipboard`), matched exactly as listed. Never the container, its Caches or Logs
    /// folder, anything else in it, or Apple's containers but for that one folder of Mail's.
    private func isReviewedContainerCache(_ path: String, scope: Scope, isAllowedItem: Bool) -> Bool {
        scope == .junk && isAllowedItem && (AppContainer.isCache(path, home: home) || AppContainer.isLog(path, home: home)
            || AppContainer.isMediaCache(path, home: home) || MailDownloads.isItem(path, home: home)
            || SharedClipboard.isItem(path, home: home))
    }

    /// Folders junk reaches only for the exact shapes its scan lists: ~/Library/Preferences only for a reviewed broken
    /// preference file (`BrokenPreferenceScanner.isItem`), and a shared vendor's folder in ~/Library/Application Support
    /// (Adobe, Google…) only for a browser profile's caches or the exact app data caches listed (`AppDataCache`, such as
    /// Adobe's media cache).
    private func isShutToJunk(_ path: String, folded: String, isAllowedItem: Bool, browserData: String?) -> Bool {
        if folded.isDescendant(orSameAs: (home + "/" + BrokenPreferenceScanner.folder).lowercased()) {
            return !(isAllowedItem && BrokenPreferenceScanner.isItem(path, home: home))
        }
        let support = (home + "/Library/Application Support").lowercased()
        guard folded.isStrictDescendant(of: support) else { return false }
        let vendor = folded.dropFirst(support.count + 1).prefix { $0 != "/" }
        guard JunkRules.sharedVendorNames.contains(String(vendor)) else { return false }
        return browserData == nil && !(isAllowedItem && AppDataCache.isListed(path, home: home))
    }

    /// An item in an external disk's Trash, held to the rules of ~/.Trash where they apply and to these instead: the path
    /// is exactly `<volumesFolder>/<disk>/.Trashes/<uid>/<item>`; the disk is still mounted there (else it was ejected),
    /// local, writable, browsable, not the startup disk and APFS, HFS+, exFAT or FAT; the item, its Trash folder and the
    /// disk's root are on that one device; and owners are compared only where the disk keeps them. Deleted for good, so
    /// only items reviewed with a fingerprint qualify.
    private func checkVolumeTrash(_ path: String, reviewed: Fingerprint?, permanently: Bool) -> Refusal? {
        guard permanently, let mountPoint = VolumeTrash.mountPoint(ofItem: path, volumesFolder: volumesFolder, uid: getuid()) else {
            return .outsideAllowedFolders
        }
        guard let volume = volumeFacts(mountPoint), volume.mountedOn == mountPoint else { return .diskEjected }
        guard VolumeTrash.isSupported(type: volume.type, flags: volume.flags) else { return .unsupportedVolume }
        guard let resolved = FileFacts.realPath(path) else { return .missing }
        guard resolved == path else { return .notCanonical }
        if exclusions.excludes(path) || exclusions.hasExcludedItems(inside: path) { return .excluded }

        guard let current = Fingerprint(path: path) else { return .missing }
        guard let reviewed, reviewed.isUnchanged(comparedTo: current) else { return .changedSinceReview }
        guard current.isRegularFile || current.isDirectory else { return .unsupportedKind }
        if current.isDirectory, JunkScanner.fileType(path + "/.git") != nil { return .gitRepository }
        if current.isLocked { return .locked }
        if current.isDataless { return .placeholder }

        let trashFolder = (path as NSString).deletingLastPathComponent
        guard let folder = Fingerprint(path: trashFolder), folder.isDirectory, let root = Fingerprint(path: mountPoint),
              root.isDirectory else { return .parentNotWritable }
        if startupDevices.contains(root.device) { return .unsupportedVolume }
        guard root.device == folder.device, folder.device == current.device else { return .otherVolume }
        if current.isDirectory {
            guard let mounts = FileFacts.mountedPaths(), !Self.mountLiesInside(path, mounts: mounts) else { return .containsMount }
        }
        // FAT, exFAT and disks mounted without owners show everything as the user's; elsewhere both must be.
        if volume.flags & UInt32(MNT_IGNORE_OWNERSHIP) == 0, current.uid != getuid() || folder.uid != getuid() { return .notOwner }
        if folder.flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) != 0 { return .parentNotWritable }
        if access(trashFolder, W_OK | X_OK) != 0 { return .parentNotWritable }
        if !FileFacts.deleteAllowed(path) { return .deleteDenied }
        return nil
    }

    /// A `.git` folder or file anywhere inside, found with the same physical walk as sizes; when part of the folder
    /// can't be read, one could hide there, so that is refused too.
    static func gitRepositoryRefusal(_ path: String) -> Refusal? {
        FileFacts.withoutMaterializing {
            var found = false
            let isComplete = FileWalk.walk(URL(filePath: path, directoryHint: .isDirectory)) { item in
                found = item.name.caseInsensitiveCompare(".git") == .orderedSame
                return !found
            }
            return found ? .gitRepository : isComplete ? nil : .unreadableInside
        }
    }

    /// iCloud Drive, File Provider domains (Dropbox, OneDrive, Google Drive, Box…) and older sync folders: removing an
    /// item there removes it from every synced device too. Anything that cannot be read counts as synced.
    func isCloudSynced(_ path: String) -> Bool {
        let folded = path.lowercased(), home = home.lowercased()
        if folded.isStrictDescendant(of: home) {
            let first = folded.dropFirst(home.count + 1).prefix { $0 != "/" }
            if Self.legacySyncFolders.contains(where: { first == $0 || first.hasPrefix($0 + " ") }) { return true }
        }
        var ancestor = path
        while ancestor.count > 1 {
            guard let names = FileFacts.attributeNames(ancestor) else { return true }
            if names.contains(where: Self.isSyncAttribute) { return true }
            ancestor = (ancestor as NSString).deletingLastPathComponent
        }
        return FileFacts.isUbiquitous(path) != false
    }

    // MARK: Decisions, separated from the system calls so tests can feed them any values

    /// In a sticky folder (like /tmp) only the item's owner or the folder's owner may remove the item.
    static func stickyAllows(parentMode: mode_t, parentOwner: uid_t, itemOwner: uid_t, user: uid_t) -> Bool {
        parentMode & S_ISVTX == 0 || parentOwner == user || itemOwner == user
    }

    /// The root of a mounted disk: on another device than its folder, or named as a mount point, because the volumes of
    /// one APFS volume group (the system and its Data volume) share a device.
    static func isMountRoot(_ path: String, device: Int32, parentDevice: Int32, mountedOn: String) -> Bool {
        device != parentDevice || mountedOn.lowercased() == path.lowercased()
    }

    /// A local, writable APFS volume that honours owners, where moving to the Trash is known to work. Network,
    /// external FAT/exFAT/HFS and disk images mounted without owners stay untouched.
    static func isSupportedVolume(type: String, flags: UInt32) -> Bool {
        type == "apfs" && flags & UInt32(MNT_LOCAL) != 0 && flags & UInt32(MNT_RDONLY | MNT_IGNORE_OWNERSHIP) == 0
    }

    /// Whether any mount point is `folder` or lies inside it. Mounts on the Data volume are listed under
    /// /System/Volumes/Data but reached without that prefix, so both spellings count.
    static func mountLiesInside(_ folder: String, mounts: [String]) -> Bool {
        let folded = folder.lowercased(), dataVolume = "/system/volumes/data"
        return mounts.contains { mount in
            var names = [mount.lowercased()]
            if names[0].isStrictDescendant(of: dataVolume) { names.append(String(names[0].dropFirst(dataVolume.count))) }
            return names.contains { $0.isDescendant(orSameAs: folded) }
        }
    }

    /// Extended attributes that File Provider and the Dropbox client put on the items they sync. Not
    /// `com.apple.fileprovider.ignore`, which says the opposite: never sync this (Cargo sets it on ~/.cargo/registry).
    /// A name may end in flags after "#" ("#P").
    static func isSyncAttribute(_ name: String) -> Bool {
        let folded = name.lowercased()
        if folded.prefix { $0 != "#" } == "com.apple.fileprovider.ignore" { return false }
        return ["com.apple.fileprovider.", "com.apple.file-provider-", "com.dropbox."].contains { folded.hasPrefix($0) }
    }
}

extension String {
    func trimmingSuffix(_ suffix: String) -> String {
        count > 1 && hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
    }

    /// Component-aware: "/a/bc" is not inside "/a/b".
    func isStrictDescendant(of root: String) -> Bool { hasPrefix(root + "/") }

    func isDescendant(orSameAs root: String) -> Bool { self == root || isStrictDescendant(of: root) }
}
