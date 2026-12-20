import Darwin
import Foundation
import os

/// Finds what the projects in the home folder can make again, each with when its project last changed: the
/// `node_modules` of JavaScript projects, and the build output of Rust, Swift packages, Gradle, CMake, .NET, Godot and
/// Python (`BuildOutput`). A project is a folder holding a project file (`package.json` plus a lockfile for
/// `node_modules`, `Cargo.toml` for `target`…), so the packages and environments that apps and tools install for
/// themselves (in hidden folders like ~/.nvm) are not offered. Its activity is the newest change to its own files,
/// leaving out installed packages, Git internals and build output, because a folder's own modification time only changes
/// when entries are added or removed. Nothing found here starts selected: only the developer knows which projects are
/// finished.
///
/// The project folders a full walk of the home folder finds are kept (`ProjectRootStore`), and for a day later scans
/// look only there, each folder read again; a rescan the user asks for walks again (`rewalk`).
struct ProjectScanner: Sendable {
    /// Top-level folders of the home folder never searched: apps' data and apps, the media folders (photo and music
    /// libraries, each asking for permission of its own), and Go and Conda installs, which hold tools' packages by the
    /// thousand. Hidden top-level folders (~/.nvm, ~/.npm, ~/.vscode, ~/.claude…) are tools' own installs, so they are
    /// skipped too. Lowercased.
    static let skippedTopLevel: Set<String> = ["library", "applications", "pictures", "music", "movies", "go", "anaconda3",
                                               "miniconda3", "miniforge3"]
    /// Folders never entered at any depth: version control, the Trash, caches, virtual
    /// environments, dependencies and build output hold no projects but can hold millions of files. Lowercased.
    static let prunedFolders: Set<String> = [".git", ".svn", ".hg", ".trash", ".cache", ".venv", "venv", "__pycache__", ".gradle",
                                             "pods", "deriveddata", "target", "build", "dist", ".next", ".nuxt", ".turbo",
                                             ".svelte-kit", ".idea", ".vscode", ".build", ".godot", ".tox", ".nox", ".mypy_cache",
                                             ".ruff_cache", ".pytest_cache", "site-packages", "obj"]
    /// Folders macOS shows as one file: the packages inside an app or a library are part of it. Lowercased.
    static let bundleExtensions: Set<String> = ["app", "framework", "bundle", "plugin", "appex", "xpc", "photoslibrary", "musiclibrary",
                                                "tvlibrary", "imovielibrary", "fcpbundle", "logicx", "xcarchive"]
    static let lockfiles: Set<String> = ["package-lock.json", "yarn.lock", "pnpm-lock.yaml", "bun.lockb", "bun.lock"]
    /// Folders whose changes are not the developer's own work: installed packages, Git internals and build output.
    static let generatedFolders: Set<String> = ["node_modules", ".git", "dist", "build", ".next", ".turbo", "target", ".build",
                                                ".gradle", "obj", ".godot", ".tox", "__pycache__", ".venv", "venv", ".pytest_cache",
                                                ".mypy_cache", ".ruff_cache"]
    /// Files changed by browsing rather than by work.
    static let ignoredFiles: Set<String> = [".DS_Store"]
    /// How deep below the home folder a project may be (~/Documents/Work/app/.claude/worktrees/agent/web is 6), and how
    /// deep below a Python project its `__pycache__` folders are looked for.
    static let maximumDepth = 8
    /// A project with no change for this long is called unused, rather than given the date of its last change.
    static let minimumIdleDays = 60
    /// A project's Python caches are listed from this size; smaller ones are noise.
    static let smallestPythonCaches: Int64 = 1_000_000

    let home: URL
    /// Items on the ignore list are left out; folders holding something on it are listed with a note.
    var exclusions: Exclusions
    /// A folder a running program uses (a dev server, a Python running from its environment) is listed with a note;
    /// cleaning re-checks it.
    var pathsInUse: PathsInUse
    var now: Date = .now
    /// Where the project folders of the last full walk are kept; nil walks every time (always, for a home other than
    /// the real one).
    var rootStore: ProjectRootStore?
    /// Walk the whole home folder even when the kept project folders are recent.
    var rewalk: Bool
    /// Build output holding files Git tracks is never offered.
    var gitTracking = GitTracking()

    init(home: URL, exclusions: Exclusions = .saved, pathsInUse: PathsInUse = PathsInUse(), rewalk: Bool = false) {
        self.home = home
        self.exclusions = exclusions
        self.pathsInUse = pathsInUse
        self.rewalk = rewalk
        let isRealHome = CleanupPlan.canonicalPath(home) == CleanupPlan.canonicalPath(FileFacts.userHome)
        rootStore = isRealHome ? .standard : nil
    }

    struct Project: Hashable, Sendable {
        let folder: URL
        var modules: URL { folder.appending(path: "node_modules") }
    }

    /// A folder to offer: `node_modules` when `output` is nil, else build output. For Python caches `folder` is the
    /// project, and `parts` are the cache folders in it.
    struct Candidate: Hashable, Sendable {
        let project: String
        let folder: String
        let output: BuildOutput?
        var parts: [String] = []

        var junkKind: JunkKind { output?.junkKind ?? .nodeModules }
    }

    func scan() -> [(kind: JunkKind, item: JunkItem)] {
        let found = candidates()
        // Build output holding a file Git tracks is someone's work; so is anything Git can't answer for.
        let asked = found.filter { $0.output != nil }.flatMap { $0.parts.isEmpty ? [$0.folder] : $0.parts }
        let tracked = gitTracking.trackedOrUnknown(asked)
        let candidates = found.compactMap { candidate -> Candidate? in
            guard candidate.output != nil else { return candidate }
            guard candidate.output == .pythonCache else { return tracked.contains(candidate.folder) ? nil : candidate }
            var kept = candidate
            kept.parts.removeAll(where: tracked.contains)
            return kept.parts.isEmpty ? nil : kept
        }

        // Activity once per project, leaving out every folder found in it.
        var inProjects: [String: Set<String>] = [:]
        for candidate in candidates { inProjects[candidate.project, default: []].formUnion([candidate.folder] + candidate.parts) }
        let skipped = inProjects, projects = Array(inProjects.keys)

        // Measuring is most of the work (a project's packages are tens of thousands of small files), so folders are
        // measured side by side, and side by side with reading each project's activity.
        let activities = OSAllocatedUnfairLock(initialState: [String: Date]())
        let measured = OSAllocatedUnfairLock(initialState: [JunkItem?](repeating: nil, count: candidates.count))
        DispatchQueue.concurrentPerform(iterations: projects.count + candidates.count) { index in
            guard index >= projects.count else {
                let project = projects[index]
                let folders = (skipped[project] ?? []).subtracting([project])
                if let activity = Self.lastActivity(of: URL(filePath: project, directoryHint: .isDirectory), skipping: folders) {
                    activities.withLock { $0[project] = activity }
                }
                return
            }
            let item = self.measuredItem(for: candidates[index - projects.count])
            measured.withLock { $0[index - projects.count] = item }
        }
        let activity = activities.withLock { $0 }
        return zip(candidates, measured.withLock { $0 }).compactMap { candidate, item in
            guard var item else { return nil }
            let targets = item.contents?.map(\.url) ?? [item.url]
            let busy = targets.contains { pathsInUse.contains(CleanupPlan.canonicalPath($0)) }
            item.note = targets.contains(where: { exclusions.hasExcludedItems(inside: $0) }) ? JunkScanner.containsIgnoredNote
                : busy ? RunningTools.inUseNote
                : activity[candidate.project].map { activityNote($0) }
            return (candidate.junkKind, item)
        }
    }

    /// The entry for a candidate, measured, without its note; nil when it frees nothing or holds what is never offered.
    private func measuredItem(for candidate: Candidate) -> JunkItem? {
        // Spelled as other scanners spell the items they list, without a trailing slash.
        let url = URL(filePath: candidate.folder)
        let note: String? = nil
        switch candidate.output {
        case nil:
            let measurement = Self.measure(url)
            // A package holding its own repository is someone's work: never offered, and removal refuses it too.
            guard measurement.allocated > 0, !measurement.containsGitRepository else { return nil }
            return JunkItem(url: url, size: measurement.allocated, selectedByDefault: false, note: note, fingerprint: Fingerprint(url: url))
        case .pythonCache:
            let parts = candidate.parts.compactMap { part -> Cleaner.Request? in
                let partURL = URL(filePath: part)
                let measurement = BuildOutput.measure(partURL)
                guard measurement.allocated > 0, !measurement.isProtected else { return nil }
                return Cleaner.Request(url: partURL, reviewed: Fingerprint(url: partURL), size: measurement.allocated)
            }
            let size = parts.reduce(0) { $0 + $1.size }
            guard size >= Self.smallestPythonCaches else { return nil }
            return JunkItem(url: url, size: size, selectedByDefault: false, note: note,
                            owner: Self.cachesDescription(parts.count), label: url.lastPathComponent, contents: parts)
        case let output?:
            let measurement = BuildOutput.measure(url)
            // A repository or a signing key inside is someone's work: never offered, and removal refuses it too.
            guard measurement.allocated > 0, !measurement.isProtected else { return nil }
            let owner: String? = output != .pythonEnvironment ? nil
                : url.lastPathComponent.lowercased() == ".tox" ? String(localized: "tox environments")
                : String(localized: "Virtual environment")
            return JunkItem(url: url, size: measurement.allocated, selectedByDefault: false, note: note,
                            fingerprint: Fingerprint(url: url), owner: owner)
        }
    }

    /// "14 cache folders": what a project's Python caches entry holds.
    static func cachesDescription(_ count: Int) -> String { String(localized: "\(count) cache folders") }

    /// "Unused for 142 days" once a project has gone `minimumIdleDays` without a change, else "Changed 3 days ago".
    func activityNote(_ activity: Date) -> String {
        let days = Int(now.timeIntervalSince(activity) / 86_400)
        return days >= Self.minimumIdleDays ? String(localized: "Unused for \(days) days")
            : String(localized: "Changed \(ListDate.string(activity, now: now))")
    }

    /// Projects with a `node_modules` folder to offer.
    func projects() -> [Project] {
        candidates().filter { $0.output == nil }.map { Project(folder: URL(filePath: $0.project, directoryHint: .isDirectory)) }
    }

    // MARK: Finding

    /// Everything to measure, from every project folder: not on the ignore list, on the project's disk, downloaded and
    /// not in a synced folder (removing it there would remove it from every device; removal refuses those as well).
    func candidates() -> [Candidate] {
        let homePath = CleanupPlan.canonicalPath(home)
        guard !exclusions.excludes(homePath) else { return [] }
        let policy = RemovalPolicy(home: home)
        let exclusions = exclusions
        let usable: (String, Int32) -> Bool = { path, device in
            guard !exclusions.excludes(path), let facts = Fingerprint(path: path), facts.isDirectory, !facts.isDataless,
                  facts.device == device else { return false }
            return !policy.isCloudSynced(path)
        }

        // Each kept folder is read again: it must still be a folder holding a project file. Packages installed straight
        // into the home folder are not one project's, and its activity is everything.
        var listings: [(root: String, device: Int32, files: Set<String>, folders: [String])] = []
        for root in projectRoots() where root != homePath && !exclusions.excludes(root) {
            guard let facts = Fingerprint(path: root), facts.isDirectory, let listing = DirectoryListing(root),
                  listing.files.contains(where: BuildOutput.isMarker) else { continue }
            listings.append((root, facts.device, listing.files, listing.folders))
        }
        let pythonRoots = Set(listings.filter { BuildOutput.hasPythonMarker($0.files) }.map(\.root))

        var found: [Candidate] = []
        for (root, device, files, folders) in listings {
            for name in folders.sorted() {
                let folder = root + "/" + name
                if name == "node_modules" {
                    if files.contains("package.json"), !files.isDisjoint(with: Self.lockfiles), usable(folder, device) {
                        found.append(Candidate(project: root, folder: folder, output: nil))
                    }
                    continue
                }
                guard let output = BuildOutput.classify(name: name, folder: folder, parentFiles: files), output != .pythonCache,
                      usable(folder, device) else { continue }
                found.append(Candidate(project: root, folder: folder, output: output))
            }
            if pythonRoots.contains(root) {
                let parts = pythonCacheFolders(in: root, files: files, otherProjects: pythonRoots)
                    .filter { usable($0, device) && !exclusions.hasExcludedItems(inside: $0) }
                if !parts.isEmpty { found.append(Candidate(project: root, folder: root, output: .pythonCache, parts: parts)) }
            }
        }
        return found
    }

    /// A Python project's caches: `.pytest_cache`, `.mypy_cache` and `.ruff_cache` in its folder, and `__pycache__`
    /// folders anywhere in it up to `maximumDepth` deep, except in hidden folders, environments, installed packages,
    /// build output, bundles and other Python projects (which list their own).
    func pythonCacheFolders(in root: String, files: Set<String>, otherProjects: Set<String>) -> [String] {
        var found: [String] = []
        FileFacts.withoutMaterializing {
            PrunedWalk.walk(URL(filePath: root, directoryHint: .isDirectory)) { entry in
                guard entry.kind == .directory else { return .proceed }
                guard entry.isEntered else { return .skip }
                let lowered = entry.name.lowercased()
                if lowered == "__pycache__" {
                    if BuildOutput.holdsOnlyBytecode(entry.path) { found.append(entry.path) }
                    return .skip
                }
                if entry.level == 1, BuildOutput.rootCacheNames.contains(lowered) {
                    if BuildOutput.classify(name: entry.name, folder: entry.path, parentFiles: files) == .pythonCache {
                        found.append(entry.path)
                    }
                    return .skip
                }
                if entry.level >= Self.maximumDepth || lowered.hasPrefix(".") || lowered == "node_modules"
                    || Self.prunedFolders.contains(lowered) || BuildOutput.environmentNames.contains(lowered)
                    || Self.bundleExtensions.contains((lowered as NSString).pathExtension)
                    || otherProjects.contains(entry.path) || exclusions.excludes(entry.path) {
                    return .skip
                }
                return .proceed
            }
        }
        return found
    }

    /// The project folders to look in: the kept ones while recent (and not `rewalk`), else those a new walk finds,
    /// which are then kept.
    func projectRoots() -> [String] {
        let homePath = CleanupPlan.canonicalPath(home)
        if !rewalk, let saved = rootStore?.load(home: homePath, now: now) { return saved }
        let walked = walkForProjects()
        rootStore?.save(walked, home: homePath, now: now)
        return walked
    }

    /// Folders holding a project file (`BuildOutput.isMarker`) anywhere in the home folder, up to `maximumDepth` deep,
    /// except under `skippedTopLevel`, hidden top-level folders, `prunedFolders`, CMake build folders, virtual
    /// environments and bundles. The inside of `node_modules`, symbolic links, other volumes and iCloud placeholders are
    /// skipped. Sorted, and never the home folder itself.
    func walkForProjects() -> [String] {
        var roots = Set<String>()
        guard !exclusions.excludes(home) else { return [] }
        FileFacts.withoutMaterializing {
            PrunedWalk.walk(home) { entry in
                switch entry.kind {
                case .directory:
                    let name = entry.name
                    guard name != "node_modules", entry.isEntered, entry.level <= Self.maximumDepth else { return .skip }
                    let lowered = name.lowercased()
                    if entry.level == 1, lowered.hasPrefix(".") || Self.skippedTopLevel.contains(lowered) { return .skip }
                    if Self.prunedFolders.contains(lowered) || Self.bundleExtensions.contains((lowered as NSString).pathExtension)
                        || lowered.hasPrefix("cmake-build-") {
                        return .skip
                    }
                    if BuildOutput.environmentNames.contains(lowered), JunkScanner.fileType(entry.path + "/pyvenv.cfg") != nil {
                        return .skip
                    }
                    return exclusions.excludes(entry.path) ? .skip : .proceed
                case .file:
                    if BuildOutput.isMarker(entry.name) { roots.insert(entry.parentPath) }
                    return .proceed
                case .symlink:
                    return .proceed
                }
            }
        }
        roots.remove(CleanupPlan.canonicalPath(home))
        return roots.sorted()
    }

    /// Newest modification time of the project's own files, leaving out `generatedFolders` at any depth and the folders
    /// in `skipping` (exact paths). Stops early once a file newer than `cutoff` shows up, since the project is then
    /// active anyway.
    static func lastActivity(of project: URL, skipping: Set<String> = [], stoppingAfter cutoff: Date? = nil) -> Date? {
        FileFacts.withoutMaterializing {
            var newest: Date?
            PrunedWalk.walk(project) { entry in
                switch entry.kind {
                case .directory:
                    return generatedFolders.contains(entry.name.lowercased()) || !entry.isEntered || skipping.contains(entry.path)
                        ? .skip : .proceed
                case .file:
                    guard !ignoredFiles.contains(entry.name) else { return .proceed }
                    let modified = entry.info.modified
                    if modified > (newest ?? .distantPast) { newest = modified }
                    if let cutoff, modified > cutoff { return .stop }
                    return .proceed
                case .symlink:
                    return .proceed
                }
            }
            return newest
        }
    }

    /// Space that moving `node_modules` to the Trash frees, and whether a Git repository (a `.git` folder or file) is
    /// inside. Files with several hard links, such as pnpm's links into its store, free nothing and count as 0.
    static func measure(_ modules: URL) -> FileSize.Measurement {
        FileFacts.withoutMaterializing {
            var result = FileSize.Measurement()
            guard let root = Fingerprint(url: modules), root.isDirectory, !root.isDataless else { return result }
            PrunedWalk.walk(modules) { entry in
                if entry.name.caseInsensitiveCompare(".git") == .orderedSame {
                    result.containsGitRepository = true
                    return .stop
                }
                if entry.kind == .file, entry.info.st_nlink <= 1 { result.allocated += entry.info.allocatedSize }
                return entry.kind == .directory && !entry.isEntered ? .skip : .proceed
            }
            return result
        }
    }
}

/// A physical `fts` walk (as `FileWalk` was), where the visitor can also skip a folder's contents. Symbolic links are
/// never followed; folders on another volume or that are iCloud placeholders are reported with `isEntered` false. Run
/// it inside `FileFacts.withoutMaterializing`.
enum PrunedWalk {
    enum Step { case proceed, skip, stop }

    struct Entry {
        fileprivate let entry: UnsafeMutablePointer<FTSENT>
        let kind: FileWalk.Kind
        /// False for folders on another volume or not downloaded; skip them.
        let isEntered: Bool

        /// 1 for the root's children.
        var level: Int { Int(entry.pointee.fts_level) }
        var info: stat { entry.pointee.fts_statp.pointee }
        var path: String { String(cString: entry.pointee.fts_path) }
        var parentPath: String { (path as NSString).deletingLastPathComponent }
        var name: String {
            let offset = MemoryLayout<FTSENT>.offset(of: \FTSENT.fts_name)!
            return String(cString: (UnsafeRawPointer(entry) + offset).assumingMemoryBound(to: CChar.self))
        }
    }

    /// Calls `visit` for every item under the folder `root`, not `root` itself. A root that is a symbolic link or not a
    /// folder is not walked.
    static func walk(_ root: URL, visit: (Entry) -> Step) {
        var trimmed = Substring(root.path(percentEncoded: false))
        while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
        let rootPath = strdup(String(trimmed))
        defer { free(rootPath) }
        var arguments = [rootPath, nil]
        guard let fts = fts_open(&arguments, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil) else { return }
        defer { fts_close(fts) }

        var rootDevice: dev_t?
        while let entry = fts_read(fts) {
            let info = Int32(entry.pointee.fts_info)
            if entry.pointee.fts_level == FTS_ROOTLEVEL {
                if info == FTS_D { rootDevice = entry.pointee.fts_statp.pointee.st_dev } else if info != FTS_DP { return }
                continue
            }
            let kind: FileWalk.Kind
            var isEntered = false
            switch info {
            case FTS_D:
                let facts = entry.pointee.fts_statp.pointee
                isEntered = facts.st_dev == rootDevice && facts.st_flags & UInt32(SF_DATALESS) == 0
                kind = .directory
            case FTS_F, FTS_DEFAULT: kind = .file
            case FTS_SL, FTS_SLNONE: kind = .symlink
            default: continue
            }
            switch visit(Entry(entry: entry, kind: kind, isEntered: isEntered)) {
            case .stop: return
            case .skip: if kind == .directory { fts_set(fts, entry, FTS_SKIP) }
            case .proceed: if kind == .directory && !isEntered { fts_set(fts, entry, FTS_SKIP) }
            }
        }
    }
}
