import AppKit
import Darwin
import Foundation

/// The support files an app left in ~/Library after it was deleted (usually dragged to the Trash), gathered under the
/// bundle ID they are named after.
struct RemovedApp: Identifiable, Sendable {
    let bundleID: String
    /// The name of a copy still in the Trash or the one its container recorded, otherwise the bundle ID.
    let name: String
    let items: [JunkItem]
    /// The newest change to any of its files.
    let lastChange: Date?
    /// macOS still knows a copy of it (in a Trash), so `tccutil` can find it to reset its privacy permissions.
    var canResetPrivacy = false

    var id: String { bundleID.lowercased() }
    var size: Int64 { items.reduce(0) { $0 + $1.size } }

    /// The same app with only `items` left.
    func keeping(_ items: [JunkItem]) -> RemovedApp {
        RemovedApp(bundleID: bundleID, name: name, items: items, lastChange: lastChange, canResetPrivacy: canResetPrivacy)
    }
}

/// Finds the support files of apps that are no longer installed, by reading `LeftoverFinder`'s bundle-ID templates in reverse. A name in those folders
/// shaped like a bundle ID (reverse DNS, at least 3 parts) is offered only when nothing on this Mac claims it or its
/// developer: no app in the app folders (with its helpers, extensions and app groups), no other installed bundle or
/// launchd job, no running app, no copy LaunchServices knows outside a Trash, and nothing of Apple's, a shared vendor's or
/// CLMM's own. Everything starts unselected, and an app with any file changed in the last 30 days is not offered at all.
struct RemovedAppFinder: Sendable {
    /// Files changed more recently than this mean the app (or a tool sharing its ID) is still in use somewhere.
    static let minimumIdleDays = 30
    static let minimumComponents = 3

    /// Libraries built into many apps, whose folders carry the library's ID rather than an app's.
    static let sharedFrameworkPrefixes = ["org.sparkle-project", "com.crashlytics", "io.fabric", "com.plausiblelabs", "io.sentry",
                                          "com.github.squirrel"]
    /// Apple apps that kept the ID they had before Apple bought them (Shortcuts was Workflow).
    static let appleLegacyPrefixes = ["is.workflow"]
    /// IDs CLMM itself uses, whatever the running build is called.
    static let ownIDs = ["com.huydang.DonDep"]
    /// Bundles that are installed though they aren't apps, relative to the home folder and to /. Their IDs count as installed.
    static let bundleFolders = [
        "Library/PreferencePanes", "Library/Input Methods", "Library/Screen Savers", "Library/QuickLook", "Library/Spotlight",
        "Library/Services", "Library/Internet Plug-Ins", "Library/Audio/Plug-Ins/Components", "Library/Audio/Plug-Ins/HAL",
        "Library/Audio/Plug-Ins/VST", "Library/Audio/Plug-Ins/VST3", "Library/Mail/Bundles", "Library/Java/JavaVirtualMachines",
    ]
    /// System-wide launchd jobs, whose labels count as installed.
    static let systemLaunchFolders = ["/Library/LaunchAgents", "/Library/LaunchDaemons"]
    static let groupFolder = "Group Containers"
    /// The folder a container keeps its owner's details in, which names the app bundle it was made for.
    static let containerMetadata = ".com.apple.containermanagerd.metadata.plist"

    static var dataNote: String { String(localized: "May hold the app's data") }

    /// One file or folder in ~/Library named after a bundle ID, or a crash report or item in your temporary or cache folder
    /// that belongs with one.
    struct Candidate: Sendable {
        let url: URL
        /// Relative to ~/Library; for an item in your temporary or cache folder, that folder's name (`T`, `C`).
        let folder: String
        /// The bundle ID it is named after, as spelled.
        let bundleID: String
        /// A group container or its scripts: the whole group name, such as `ABCDE12345.com.example.Editor`.
        var group: String? = nil
        let facts: Fingerprint
    }

    /// What this Mac has installed, lowercased as the file system compares.
    struct Installed: Sendable {
        var ids: Set<String> = []
        /// The first two parts of every installed ID (`com.example`): a developer's other IDs are left alone, since
        /// their helpers and shared folders often don't start with the app's own ID.
        var vendors: Set<String> = []
        var groups: Set<String> = []
        /// Team IDs that start an installed app's group names.
        var teams: Set<String> = []
        /// The process and display names of installed apps, exactly as spelled: crash reports under them are theirs.
        var names: Set<String> = []

        mutating func insert(id: String) {
            let folded = id.lowercased()
            ids.insert(folded)
            vendors.insert(RemovedAppFinder.vendor(of: folded))
        }

        mutating func insert(group: String) {
            groups.insert(group.lowercased())
            guard let parsed = RemovedAppFinder.parseGroup(group) else { return }
            if let team = parsed.team { teams.insert(team.lowercased()) }
            insert(id: parsed.bundleID)
        }

        /// The ID or its developer is installed, which also covers IDs it belongs under or that belong under it.
        func claims(_ id: String) -> Bool {
            let folded = id.lowercased()
            return ids.contains(folded) || vendors.contains(RemovedAppFinder.vendor(of: folded))
        }
    }

    let home: URL
    var library: URL { home.appending(path: "Library") }
    /// Lowercased bundle IDs of running apps.
    var runningBundleIDs: Set<String>
    var exclusions: Exclusions = .saved
    /// Searched with one level of subfolders, symbolic links included: an app linked there is installed too.
    var applicationFolders: [URL]
    var bundleFolders: [URL]
    var launchFolders: [URL]
    var now: Date = .now
    /// Reads the app groups a bundle's signature names; tests give fixed lists instead.
    var appGroups: @Sendable (URL) -> [String] = Entitlements.applicationGroups(of:)
    /// Your temporary and cache folders (`AppTraces`), whose items named after a removed app's ID join its files; only
    /// for the real home.
    var darwinFolders: [URL]
    /// Every copy of an app LaunchServices knows; only consulted for the real home.
    var registeredCopies: @Sendable (String) -> [URL]
    var programState: @Sendable (String) -> LaunchAgentScanner.ProgramState = LaunchAgentScanner.state

    /// A scan of another home (tests) never reads /Applications, /Library or LaunchServices.
    init(home: URL = FileFacts.userHome, runningBundleIDs: Set<String> = []) {
        self.home = home
        self.runningBundleIDs = Set(runningBundleIDs.map { $0.lowercased() })
        let isRealHome = CleanupPlan.canonicalPath(home) == CleanupPlan.canonicalPath(FileFacts.userHome)
        applicationFolders = (isRealHome ? [URL(filePath: "/Applications")] : []) + [home.appending(path: "Applications")]
        bundleFolders = Self.bundleFolders.flatMap { folder in
            (isRealHome ? [URL(filePath: "/" + folder)] : []) + [home.appending(path: folder)]
        }
        launchFolders = isRealHome ? Self.systemLaunchFolders.map { URL(filePath: $0) } : []
        darwinFolders = isRealHome ? AppTraces.darwinFolders : []
        if isRealHome {
            registeredCopies = Self.launchServicesCopies
        } else {
            registeredCopies = { _ in [] }
        }
    }

    // MARK: Scanning

    /// The removed apps, biggest first. `progress` receives the bundle ID of each app as it is measured.
    func scan(progress: (@Sendable (String) -> Void)? = nil) -> [RemovedApp] {
        FileFacts.withoutMaterializing {
            var installed = installedIdentifiers()
            let candidates = findCandidates(installed: &installed).filter { isUnclaimed($0.bundleID, installed: installed) }
            let claimed = claimedIDs(among: candidates, installed: installed)
            // One claimed file (a group in use, a copy elsewhere) keeps the whole app out.
            let reports = FileSize.children(of: library.appending(path: AppTraces.reportsFolder))
            return Self.grouped(candidates)
                .filter { _, members in !members.contains { claimed.contains($0.bundleID.lowercased()) } }
                .compactMap { bundleID, members -> RemovedApp? in
                    progress?(bundleID)
                    return removedApp(bundleID, members + crashReports(of: bundleID, among: reports, installed: installed))
                }
                .sorted { $0.size > $1.size }
        }
    }

    /// Whether the app has come back since the scan: running, or registered with LaunchServices outside a Trash.
    /// Checked again right before its files are removed.
    func isClaimedNow(_ bundleID: String) -> Bool {
        var running = Installed()
        runningBundleIDs.forEach { running.insert(id: $0) }
        return running.claims(bundleID) || installedCopy(of: bundleID) != nil
    }

    /// Measures an orphan's files and names it; nil when any of them changed recently or none is left to offer.
    private func removedApp(_ bundleID: String, _ members: [Candidate]) -> RemovedApp? {
        let idleSince = now.addingTimeInterval(-Double(Self.minimumIdleDays) * 86_400)
        var items: [JunkItem] = []
        var newest: Date?
        for member in members {
            let measurement = FileSize.measure(member.url)
            var info = stat()
            let own = lstat(member.url.path(percentEncoded: false), &info) == 0 ? info.modified : .distantFuture
            let changed = max(own, measurement.newestModification ?? .distantPast)
            // A recent change anywhere means something still uses these files: leave the whole app out.
            if changed > idleSince { return nil }
            newest = max(newest ?? changed, changed)
            if measurement.containsGitRepository || exclusions.excludes(member.url) || exclusions.hasExcludedItems(inside: member.url) {
                continue
            }
            let holdsData = ["Containers", Self.groupFolder, "Application Support"].contains(member.folder)
            items.append(JunkItem(url: member.url, size: measurement.allocated, selectedByDefault: false,
                                  note: holdsData ? Self.dataNote : nil, fingerprint: member.facts, appIDs: [bundleID]))
        }
        guard !items.isEmpty else { return nil }
        let known = !copiesInTrash(of: bundleID).isEmpty
        return RemovedApp(bundleID: bundleID, name: name(of: bundleID, members: members), items: items.sorted { $0.size > $1.size },
                          lastChange: newest, canResetPrivacy: known && PrivacyReset.canReset(bundleID))
    }

    /// The copies of the app LaunchServices knows that are still there; after the claim checks, only Trash copies remain.
    private func copiesInTrash(of bundleID: String) -> [URL] {
        registeredCopies(bundleID).filter { !isInstalledCopy($0) && programState($0.path(percentEncoded: false)) == .present }
    }

    /// Crash reports filed under the process of a copy still in the Trash, its exact `CFBundleExecutable` or name, unless an
    /// installed app goes by that name too. Without a copy the process name isn't known, and none are offered.
    func crashReports(of bundleID: String, among reports: [URL], installed: Installed) -> [Candidate] {
        let processes = LeftoverFinder.unique(copiesInTrash(of: bundleID).compactMap(LeftoverFinder.info(of:)).flatMap { info in
            ["CFBundleExecutable", "CFBundleName"].compactMap { info[$0] as? String }
        }).filter { LeftoverFinder.isDistinctiveName($0) && !installed.names.contains($0) }
        guard !processes.isEmpty else { return [] }
        return reports.compactMap { url in
            let name = url.lastPathComponent
            guard processes.contains(where: { AppTraces.isReport(name, of: $0) }), let facts = Fingerprint(url: url),
                  facts.isRegularFile, !facts.isDataless else { return nil }
            return Candidate(url: url, folder: AppTraces.reportsFolder, bundleID: bundleID, facts: facts)
        }
    }

    // MARK: What is installed

    /// Apps with their helpers, extensions and groups, other installed bundles, launchd jobs, running apps and CLMM.
    func installedIdentifiers() -> Installed {
        var installed = Installed()
        let finder = LeftoverFinder(library: library, exclusions: .none, appGroups: appGroups)
        for bundle in applicationBundles() {
            guard let info = LeftoverFinder.info(of: bundle), let bundleID = info["CFBundleIdentifier"] as? String else { continue }
            installed.insert(id: bundleID)
            ["CFBundleExecutable", "CFBundleName", "CFBundleDisplayName"].compactMap { info[$0] as? String }.forEach { installed.names.insert($0) }
            let ids = finder.identifiers(of: InstalledApp(url: bundle, name: bundle.lastPathComponent, bundleID: bundleID, version: nil))
            ids.embeddedIDs.forEach { installed.insert(id: $0) }
            ids.groups.forEach { installed.insert(group: $0) }
        }
        for folder in bundleFolders {
            FileSize.children(of: folder).compactMap(LeftoverFinder.bundleID(of:)).forEach { installed.insert(id: $0) }
        }
        for folder in launchFolders {
            for url in FileSize.children(of: folder) where url.pathExtension == "plist" {
                Self.launchJobIDs(at: url).forEach { installed.insert(id: $0) }
            }
        }
        runningBundleIDs.forEach { installed.insert(id: $0) }
        (Self.ownIDs + [Bundle.main.bundleIdentifier].compactMap { $0 }).forEach { installed.insert(id: $0) }
        return installed
    }

    /// `.app` bundles in the application folders and one level of subfolders, including symbolic links to apps.
    func applicationBundles() -> [URL] {
        applicationFolders.flatMap { folder in
            FileSize.children(of: folder).flatMap { url -> [URL] in
                if url.pathExtension == "app" { return [url] }
                return FileSize.children(of: url).filter { $0.pathExtension == "app" }
            }
        }
    }

    /// The label of a launchd job, its file name and the apps it says it belongs to (`AssociatedBundleIdentifiers`).
    static func launchJobIDs(at url: URL) -> [String] {
        guard let facts = Fingerprint(url: url), facts.isRegularFile, facts.size <= LaunchAgentScanner.largestPlist,
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [] }
        let associated = plist["AssociatedBundleIdentifiers"]
        let owners = (associated as? [String]) ?? [associated as? String].compactMap { $0 }
        return [plist["Label"] as? String, url.deletingPathExtension().lastPathComponent].compactMap { $0 } + owners
    }

    // MARK: Candidates

    /// Every item in the template folders named after a bundle ID. A LaunchAgent whose program is still there is not a
    /// candidate: its label is added to `installed` instead, since whatever it runs is installed.
    func findCandidates(installed: inout Installed) -> [Candidate] {
        var found: [Candidate] = []
        func add(_ url: URL, folder: String, name: String, expectsDirectory: Bool) {
            guard let facts = Fingerprint(url: url), !facts.isSymlink, !facts.isDataless,
                  facts.isDirectory == expectsDirectory, facts.isDirectory || facts.isRegularFile else { return }
            let isGroupFolder = folder == Self.groupFolder || folder == "Application Scripts"
            if isGroupFolder, let parsed = Self.parseGroup(name) {
                found.append(Candidate(url: url, folder: folder, bundleID: parsed.bundleID, group: name, facts: facts))
            } else if folder != Self.groupFolder {
                found.append(Candidate(url: url, folder: folder, bundleID: name, facts: facts))
            }
        }

        for template in LeftoverFinder.templates {
            let folder = library.appending(path: template.folder)
            for url in FileSize.children(of: folder) {
                let name = url.lastPathComponent
                guard template.suffix.isEmpty || name.hasSuffix(template.suffix) else { continue }
                add(url, folder: template.folder, name: String(name.dropLast(template.suffix.count)), expectsDirectory: template.expectsDirectory)
            }
        }
        for url in FileSize.children(of: library.appending(path: Self.groupFolder)) {
            add(url, folder: Self.groupFolder, name: url.lastPathComponent, expectsDirectory: true)
        }
        for url in FileSize.children(of: library.appending(path: LeftoverFinder.byHostFolder)) {
            guard let bundleID = Self.byHostBundleID(url.lastPathComponent) else { continue }
            add(url, folder: LeftoverFinder.byHostFolder, name: bundleID, expectsDirectory: false)
        }
        for url in FileSize.children(of: library.appending(path: LeftoverFinder.launchAgentsFolder)) where url.pathExtension == "plist" {
            guard let facts = Fingerprint(url: url), facts.isRegularFile, facts.size <= LaunchAgentScanner.largestPlist,
                  let data = try? Data(contentsOf: url), let agent = LaunchAgentScanner.parse(data) else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            if agent.label == name, LaunchAgentScanner.isOrphaned(agent, fileName: url.lastPathComponent, state: programState) {
                add(url, folder: LeftoverFinder.launchAgentsFolder, name: name, expectsDirectory: false)
            } else {
                Self.launchJobIDs(at: url).forEach { installed.insert(id: $0) }
            }
        }
        return found + darwinCandidates(joining: found)
    }

    /// Items in your temporary and cache folders named exactly like one of `found`'s bundle IDs. They join an app's
    /// files but never make one on their own, and a longer name (`<bundle ID>.a1B2c3`, a temporary folder of the app's)
    /// joins nothing: tools put all kinds of reverse-DNS names there.
    func darwinCandidates(joining found: [Candidate]) -> [Candidate] {
        let known = Set(found.map { $0.bundleID.lowercased() })
        return darwinFolders.flatMap { base in
            // Names only: the temporary folder can hold tens of thousands of items.
            ((try? FileManager.default.contentsOfDirectory(atPath: base.path(percentEncoded: false))) ?? []).compactMap { name -> Candidate? in
                guard known.contains(name.lowercased()), AppTraces.isAppItemName(name) else { return nil }
                let url = base.appending(path: name)
                guard let facts = Fingerprint(url: url), !facts.isSymlink, !facts.isDataless, facts.isDirectory || facts.isRegularFile else { return nil }
                return Candidate(url: url, folder: base.lastPathComponent, bundleID: name, facts: facts)
            }
        }
    }

    /// Shaped like a bundle ID, neither Apple's, a shared vendor's nor a library's, and neither it nor its developer is
    /// installed or running.
    func isUnclaimed(_ bundleID: String, installed: Installed) -> Bool {
        Self.isBundleIDShaped(bundleID) && !Self.isShared(bundleID) && !installed.claims(bundleID)
    }

    /// IDs (lowercased) that something still claims, found per file: a group another installed app's signature names or
    /// its team made, a container whose app is still where the container says, or a copy LaunchServices knows outside
    /// a Trash (asked once per ID).
    func claimedIDs(among candidates: [Candidate], installed: Installed) -> Set<String> {
        var claimed = Set<String>()
        for candidate in candidates {
            if let group = candidate.group {
                let team = Self.parseGroup(group)?.team?.lowercased()
                if LeftoverFinder.isAppleName(group) || installed.groups.contains(group.lowercased())
                    || team.map(installed.teams.contains) == true {
                    claimed.insert(candidate.bundleID.lowercased())
                }
            }
            if let owner = containerOwner(of: candidate), isClaimed(owner, installed: installed) {
                claimed.insert(candidate.bundleID.lowercased())
            }
        }
        var asked = Set<String>()
        for candidate in candidates where asked.insert(candidate.bundleID.lowercased()).inserted {
            if installedCopy(of: candidate.bundleID) != nil { claimed.insert(candidate.bundleID.lowercased()) }
        }
        return claimed
    }

    /// Reverse DNS with at least 3 parts, the first made of letters (`com`, `io`, `de`…), so UUIDs, team-prefixed and
    /// hand-named folders are left out.
    static func isBundleIDShaped(_ name: String) -> Bool {
        guard LeftoverFinder.isValidBundleID(name) else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= minimumComponents, parts.allSatisfy({ !$0.isEmpty }), let first = parts.first else { return false }
        return first.count >= 2 && first.unicodeScalars.allSatisfy { $0.isASCII && CharacterSet.letters.contains($0) }
    }

    /// Apple's, a shared vendor's (`JunkRules.sharedVendorNames`, as any part) or a library's that many apps carry.
    static func isShared(_ bundleID: String) -> Bool {
        let folded = bundleID.lowercased()
        if LeftoverFinder.isAppleName(folded) { return true }
        if folded.split(separator: ".").contains(where: { JunkRules.sharedVendorNames.contains(String($0)) }) { return true }
        // Also inside a group name, such as `group.is.workflow.shortcuts`.
        return (appleLegacyPrefixes + sharedFrameworkPrefixes).contains { prefix in
            folded == prefix || folded.hasPrefix(prefix + ".") || folded.contains("." + prefix + ".")
        }
    }

    /// The first two parts of an ID, which name its developer.
    static func vendor(of id: String) -> String {
        id.split(separator: ".", maxSplits: 2, omittingEmptySubsequences: false).prefix(2).joined(separator: ".")
    }

    /// `group.<bundle ID>` or `<team ID>.<bundle ID>`, as macOS names app groups; nil for any other name.
    static func parseGroup(_ name: String) -> (team: String?, bundleID: String)? {
        if name.lowercased().hasPrefix("group.") { return (nil, String(name.dropFirst("group.".count))) }
        guard let dot = name.firstIndex(of: "."), name.distance(from: name.startIndex, to: dot) == 10 else { return nil }
        let team = name[..<dot]
        guard team.unicodeScalars.allSatisfy({ ("A"..."Z").contains($0) || ("0"..."9").contains($0) }) else { return nil }
        return (String(team), String(name[name.index(after: dot)...]))
    }

    /// The bundle ID of a ByHost preference, `<bundle ID>.<host UUID or 12 hex digits>.plist`.
    static func byHostBundleID(_ name: String) -> String? {
        guard name.hasSuffix(".plist") else { return nil }
        let stem = name.dropLast(".plist".count)
        guard let dot = stem.lastIndex(of: ".") else { return nil }
        let bundleID = String(stem[..<dot])
        return LeftoverFinder.isByHostPreference(name, of: bundleID) ? bundleID : nil
    }

    /// Candidates under the shortest orphaned ID they belong under (`com.example.Editor.ShipIt` goes with
    /// `com.example.Editor`), compared ignoring case. Keyed by the first spelling seen.
    static func grouped(_ candidates: [Candidate]) -> [(String, [Candidate])] {
        let ids = Set(candidates.map { $0.bundleID.lowercased() })
        func root(_ id: String) -> String {
            let parts = id.split(separator: ".")
            for count in minimumComponents ..< max(parts.count, minimumComponents) {
                let prefix = parts.prefix(count).joined(separator: ".")
                if ids.contains(prefix) { return prefix }
            }
            return id
        }
        var order: [String] = []
        var spelling: [String: String] = [:]
        var members: [String: [Candidate]] = [:]
        for candidate in candidates {
            let key = root(candidate.bundleID.lowercased())
            if members[key] == nil { order.append(key) }
            if candidate.bundleID.lowercased() == key, spelling[key] == nil { spelling[key] = candidate.bundleID }
            members[key, default: []].append(candidate)
        }
        return order.map { (spelling[$0] ?? $0, members[$0] ?? []) }
    }

    // MARK: Copies elsewhere and names

    @Sendable static func launchServicesCopies(_ bundleID: String) -> [URL] {
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: bundleID)
    }

    /// A copy LaunchServices knows of the app or of an app it belongs under (`com.example.Editor` for
    /// `com.example.Editor.ShipIt`) that isn't in a Trash.
    func installedCopy(of bundleID: String) -> URL? {
        let parts = bundleID.split(separator: ".")
        let ids = (Self.minimumComponents ... max(parts.count, Self.minimumComponents)).map { parts.prefix($0).joined(separator: ".") }
        return ids.lazy.flatMap(registeredCopies).first(where: isInstalledCopy)
    }

    /// Anything outside a Trash counts, unless it is gone; a copy on another disk counts even while that disk is away.
    func isInstalledCopy(_ url: URL) -> Bool {
        let path = url.path(percentEncoded: false)
        if path.split(separator: "/").contains(where: { [".trash", ".trashes"].contains($0.lowercased()) }) { return false }
        return path.lowercased().hasPrefix("/volumes/") || programState(path) != .missing
    }

    /// What macOS recorded when it made a container or group container.
    struct ContainerOwner: Equatable, Sendable {
        /// The bundle ID of the app or extension that made it (`MCMMetadataCreator`).
        var creator: String?
        /// The app bundle an app's own container was made for (`application_bundle`).
        var appBundle: URL?
    }

    /// Read from the container's metadata file; nil outside Containers and Group Containers or when it can't be read.
    func containerOwner(of candidate: Candidate) -> ContainerOwner? {
        guard ["Containers", Self.groupFolder].contains(candidate.folder) else { return nil }
        let metadata = candidate.url.appending(path: Self.containerMetadata)
        guard let facts = Fingerprint(url: metadata), facts.isRegularFile, facts.size <= 4_000_000,
              let data = try? Data(contentsOf: metadata),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let info = plist["MCMMetadataInfo"] as? [String: Any]
        let validation = info?["SandboxProfileDataValidationInfo"] as? [String: Any]
        let path = (validation?["Parameters"] as? [String: Any])?["application_bundle"] as? String
        return ContainerOwner(creator: plist["MCMMetadataCreator"] as? String,
                              appBundle: path.flatMap { $0.hasPrefix("/") ? URL(filePath: $0) : nil })
    }

    /// macOS services that make containers on behalf of the app they belong to (App Store installs, extensions, widgets,
    /// File Provider), so their name as creator says nothing about the owner. Any other Apple creator means the
    /// container is Apple's, whatever it is called (Shortcuts made `group.is.workflow.shortcuts`).
    static let containerServices: Set<String> = [
        "com.apple.appstoreagent", "com.apple.pluginkit.pkd", "com.apple.chronod", "com.apple.fileproviderd",
        "com.apple.containermanagerd",
    ]

    /// The container was made by Apple, by something installed or running, or for an app that is still where it was.
    func isClaimed(_ owner: ContainerOwner, installed: Installed) -> Bool {
        if let bundle = owner.appBundle, isInstalledCopy(bundle) { return true }
        guard let creator = owner.creator, !creator.isEmpty else { return false }
        if Self.containerServices.contains(creator.lowercased()) { return false }
        return Self.isShared(creator) || installed.claims(creator) || installedCopy(of: creator) != nil
    }

    /// The display name of a copy still in a Trash, else the name of the app its containers were made for (an
    /// extension's container names the extension inside the app), else the ID.
    func name(of bundleID: String, members: [Candidate]) -> String {
        for url in registeredCopies(bundleID) {
            guard let info = Bundle(url: url)?.infoDictionary else { continue }
            if let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String), !name.isEmpty { return name }
        }
        let bundles = members.compactMap { containerOwner(of: $0)?.appBundle?.path(percentEncoded: false) }
        if let app = bundles.lazy.compactMap({ $0.split(separator: "/").first { $0.hasSuffix(".app") && $0.count > 4 } }).first {
            return String(app.dropLast(".app".count))
        }
        return bundleID
    }
}
