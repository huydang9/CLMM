import Foundation

/// The files an app installed for every user in /Library, found by exact names only:
/// - launchd jobs in LaunchDaemons and LaunchAgents whose file name and `Label` are its bundle ID, start with it and a dot,
///   or are a label the app names itself (its `SMPrivilegedExecutables`, the plists in its Contents/Library/LaunchDaemons
///   and LaunchAgents);
/// - the helper tools in PrivilegedHelperTools named by its `SMPrivilegedExecutables` or by those jobs' programs;
/// - `Preferences/<bundle ID>.plist`, and `<bundle ID>` in Application Support and Logs, or for a verified app its exact,
///   distinctive name.
/// Never Apple's, and never anything another installed app also claims (its ID or a helper's, its labels, its name, a job
/// that names it or runs from it). Nothing starts selected: these belong to the administrator, and only Finder moves them,
/// once macOS has asked for the password (`Cleaner.removeThroughFinder`).
struct SystemLeftoverFinder: Sendable {
    static let folders = ["LaunchDaemons", "LaunchAgents", "PrivilegedHelperTools", "Application Support", "Preferences", "Logs"]
    static let launchFolders = ["LaunchDaemons", "LaunchAgents"]
    static let helperFolder = "PrivilegedHelperTools"
    /// Where an app keeps its own launchd plists, for `SMAppService` or to copy into /Library.
    static let bundledLaunchFolders = ["Contents/Library/LaunchDaemons", "Contents/Library/LaunchAgents"]

    static var passwordNote: String { String(localized: "Needs your administrator password") }

    var library = URL(filePath: "/Library")
    var exclusions: Exclusions = .saved

    /// What an item directly in one of `folders` may be.
    enum ItemKind: Sendable { case file, fileOrFolder }

    /// A `.plist` file in LaunchDaemons, LaunchAgents and Preferences, a file in PrivilegedHelperTools, a file or folder in
    /// Application Support and Logs; nil for anything deeper, anything else, or Apple's. Removal allows only these.
    static func itemKind(of path: String, in library: String) -> ItemKind? {
        let parent = (path as NSString).deletingLastPathComponent, name = (path as NSString).lastPathComponent
        guard let folder = folders.first(where: { parent == library + "/" + $0 }), !name.hasPrefix("."), !isApple(name) else { return nil }
        switch folder {
        case "LaunchDaemons", "LaunchAgents", "Preferences": return name.hasSuffix(".plist") && name.count > 6 ? .file : nil
        case helperFolder: return .file
        default: return .fileOrFolder
        }
    }

    /// Apple's IDs, and the names Apple gives its own folders there.
    static func isApple(_ name: String) -> Bool {
        LeftoverFinder.isAppleName(name) || name.lowercased().hasPrefix("com.apple") || name.lowercased().hasPrefix("apple")
    }

    func leftovers(for app: InstalledApp, signature: CodeSignature? = nil, otherApps: [InstalledApp] = []) -> [JunkItem] {
        guard let bundleID = app.bundleID, LeftoverFinder.isValidBundleID(bundleID), bundleID.contains("."), !app.hasDuplicateBundleID,
              !Self.isApple(bundleID), !RemovedAppFinder.ownIDs.contains(bundleID) else { return [] }
        let own = Self.labels(of: app.url)
        // Its own labels, unless they are a shared vendor's or library's (a Google updater serves every Google app).
        let named = (own.privileged.union(own.bundled)).filter { label in
            LeftoverFinder.isValidBundleID(label) && !Self.isApple(label) && (Self.belongs(label, to: bundleID) || !RemovedAppFinder.isShared(label))
        }
        func isApps(_ label: String) -> Bool { Self.belongs(label, to: bundleID) || named.contains(label) }

        return FileFacts.withoutMaterializing {
            var others: Claims?
            func claims() -> Claims {
                if let others { return others }
                let made = Self.claims(of: otherApps.filter { $0.id != app.id })
                others = made
                return made
            }

            var found: [(url: URL, kind: ItemKind)] = []
            var programs = Set<String>()
            for folder in Self.launchFolders {
                for url in children(folder) where url.pathExtension == "plist" {
                    let label = url.deletingPathExtension().lastPathComponent
                    guard isApps(label), let job = Self.job(at: url), job.label == label, !claims().claims(label: label),
                          !job.owners.contains(where: { claims().ids.contains($0.lowercased()) }),
                          !(job.program.map { claims().runs($0) } ?? false) else { continue }
                    if let program = job.program, (program as NSString).deletingLastPathComponent == library.appending(path: Self.helperFolder).path(percentEncoded: false) {
                        programs.insert((program as NSString).lastPathComponent)
                    }
                    found.append((url, .file))
                }
            }
            for url in children(Self.helperFolder) {
                let name = url.lastPathComponent
                guard (own.privileged.contains(name) && named.contains(name)) || programs.contains(name),
                      !claims().claims(label: name) else { continue }
                found.append((url, .file))
            }
            if let url = children("Preferences").first(where: { $0.lastPathComponent == bundleID + ".plist" }) { found.append((url, .file)) }

            // Named after the app only for a verified signature, and only a name no other installed app has.
            let byName = signature?.trust == .verified
                ? LeftoverFinder.unique([app.name, app.bundleName].compactMap { $0 }).filter { LeftoverFinder.isDistinctiveName($0) && !Self.isApple($0) }
                : []
            for folder in ["Application Support", "Logs"] {
                found += children(folder).filter { url in
                    let name = url.lastPathComponent
                    return name == bundleID || (byName.contains(name) && !claims().names.contains(name))
                }.map { ($0, .fileOrFolder) }
            }

            var seen = Set<String>()
            return found.compactMap { url, kind -> JunkItem? in
                let path = CleanupPlan.canonicalPath(url)
                guard seen.insert(path.lowercased()).inserted, Self.itemKind(of: path, in: CleanupPlan.canonicalPath(library)) != nil,
                      let facts = Fingerprint(path: path), !facts.isSymlink, !facts.isDataless,
                      kind == .file ? facts.isRegularFile : facts.isRegularFile || facts.isDirectory,
                      !exclusions.excludes(url), !exclusions.hasExcludedItems(inside: url) else { return nil }
                return JunkItem(url: url, size: FileSize.allocatedSize(of: url), selectedByDefault: false, note: Self.passwordNote,
                                fingerprint: facts)
            }
            .sorted { $0.size > $1.size }
        }
    }

    /// The items of one of `folders`, as listed, so each name has its exact spelling.
    private func children(_ folder: String) -> [URL] {
        FileSize.children(of: library.appending(path: folder))
    }

    /// `<bundle ID>` itself or `<bundle ID>.<more>`.
    static func belongs(_ label: String, to bundleID: String) -> Bool {
        label == bundleID || label.hasPrefix(bundleID + ".")
    }

    /// The labels an app names in its own bundle: `SMPrivilegedExecutables` (helper tools installed with
    /// `SMJobBless`), and the `Label`s of its bundled launchd plists.
    static func labels(of app: URL) -> (privileged: Set<String>, bundled: Set<String>) {
        let privileged = (LeftoverFinder.info(of: app)?["SMPrivilegedExecutables"] as? [String: Any]).map { Set($0.keys) } ?? []
        let bundled = bundledLaunchFolders.flatMap { FileSize.children(of: app.appending(path: $0)) }
            .filter { $0.pathExtension == "plist" }.compactMap { job(at: $0)?.label }
        return (privileged, Set(bundled))
    }

    struct Job: Sendable {
        var label: String?
        /// `Program`, else the first of `ProgramArguments`, when absolute.
        var program: String?
        /// `AssociatedBundleIdentifiers`.
        var owners: [String]
    }

    static func job(at url: URL) -> Job? {
        guard let facts = Fingerprint(url: url), facts.isRegularFile, facts.size <= LaunchAgentScanner.largestPlist,
              let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [Any])?.first as? String
        let associated = plist["AssociatedBundleIdentifiers"]
        return Job(label: plist["Label"] as? String, program: program.flatMap { $0.hasPrefix("/") ? $0 : nil },
                   owners: (associated as? [String]) ?? [associated as? String].compactMap { $0 })
    }

    /// What the other installed apps claim: their IDs and their helpers', the labels they name, their names, and where
    /// their bundles are.
    struct Claims: Sendable {
        var ids: Set<String> = []
        var labels: Set<String> = []
        var names: Set<String> = []
        var bundles: [String] = []

        /// A label one of them names, is, or belongs under (`<their ID>.helper`), compared as launchd does, exactly,
        /// and as the file system does, ignoring case.
        func claims(label: String) -> Bool {
            let folded = label.lowercased()
            return labels.contains(label) || ids.contains(folded) || ids.contains { folded.hasPrefix($0 + ".") }
        }

        /// A program inside one of their bundles.
        func runs(_ program: String) -> Bool {
            let folded = program.lowercased()
            return bundles.contains { folded.isStrictDescendant(of: $0) }
        }
    }

    static func claims(of apps: [InstalledApp]) -> Claims {
        var claims = Claims()
        for app in apps {
            let embedded = LeftoverFinder.embeddedBundles(in: app.url).compactMap(LeftoverFinder.bundleID(of:))
            ([app.bundleID].compactMap { $0 } + embedded).forEach { claims.ids.insert($0.lowercased()) }
            let labels = labels(of: app.url)
            claims.labels.formUnion(labels.privileged.union(labels.bundled))
            [app.name, app.bundleName, app.executable].compactMap { $0 }.forEach { claims.names.insert($0) }
            claims.bundles.append(CleanupPlan.canonicalPath(app.url).lowercased())
        }
        return claims
    }
}
