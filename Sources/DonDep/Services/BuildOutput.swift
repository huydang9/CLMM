import Darwin
import Foundation

/// A project's rebuildable build output beside `node_modules`: each is a folder of an exact name next to the file that
/// makes its folder a project of that kind, sometimes with a file of the tool's own inside. `kind(ofFolder:)` decides it
/// from the disk alone, so the scan and the removal policy apply the same rule.
enum BuildOutput: String, CaseIterable, Sendable {
    /// Cargo's `target` next to `Cargo.toml`, holding Cargo's `CACHEDIR.TAG`.
    case rust
    /// SwiftPM's `.build` next to `Package.swift`.
    case swiftPackage
    /// Gradle's `build` and `.gradle` next to a `build.gradle(.kts)` or `settings.gradle(.kts)`.
    case gradle
    /// A CMake build folder (`build`, `build-*`, `build_*`, `cmake-build-*`) holding `CMakeCache.txt`, next to
    /// `CMakeLists.txt`.
    case cmake
    /// .NET's `bin` (holding `Debug` or `Release`) and `obj` (holding NuGet's restore files, `Debug` or `Release`) next to
    /// a `.csproj`, `.fsproj` or `.vbproj`.
    case dotnet
    /// Godot 4's `.godot` next to `project.godot`.
    case godot
    /// A virtual environment (`.venv`, `venv`, `env` or `.env` holding `pyvenv.cfg`) or tox's `.tox`, next to a Python
    /// project file.
    case pythonEnvironment
    /// `__pycache__` holding only `.pyc` files anywhere in a Python project, and `.pytest_cache`, `.mypy_cache` or
    /// `.ruff_cache` holding `CACHEDIR.TAG` next to a Python project file. Listed together, one entry per project.
    case pythonCache

    var junkKind: JunkKind {
        switch self {
        case .rust: .rustBuilds
        case .swiftPackage: .swiftBuilds
        case .gradle: .gradleBuilds
        case .cmake: .cmakeBuilds
        case .dotnet: .dotnetBuilds
        case .godot: .godotCaches
        case .pythonEnvironment, .pythonCache: .pythonBuilds
        }
    }

    // MARK: Markers

    /// Files that make their folder a project, lowercased (APFS ignores case, and so do these checks).
    static let gradleFiles: Set<String> = ["build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts"]
    static let pythonFiles: Set<String> = ["pyproject.toml", "setup.py", "setup.cfg", "requirements.txt", "pipfile", "tox.ini"]
    static let dotnetExtensions: Set<String> = ["csproj", "fsproj", "vbproj"]
    static let markerFiles: Set<String> = gradleFiles.union(pythonFiles)
        .union(["package.json", "cargo.toml", "package.swift", "cmakelists.txt", "project.godot"])

    /// Any file that makes its folder worth remembering as a project.
    static func isMarker(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return markerFiles.contains(lowered) || dotnetExtensions.contains((lowered as NSString).pathExtension)
    }

    static func hasPythonMarker(_ files: Set<String>) -> Bool { !files.isDisjoint(with: pythonFiles) }

    static let environmentNames: Set<String> = [".venv", "venv", "env", ".env"]
    static let rootCacheNames: Set<String> = [".pytest_cache", ".mypy_cache", ".ruff_cache"]
    /// Folder names of build output, lowercased, left out of a project's activity. `bin` is not among them (a project's
    /// scripts often live there); the .NET ones found are left out by path.
    static let folderNames = Set(["target", ".build", "build", ".gradle", "obj", ".godot", ".tox", "__pycache__"])
        .union(environmentNames).union(rootCacheNames)

    static func isCMakeFolderName(_ lowered: String) -> Bool {
        lowered == "build" || lowered.hasPrefix("build-") || lowered.hasPrefix("build_") || lowered.hasPrefix("cmake-build-")
    }

    // MARK: Deciding

    /// What the folder at `path` is, from its name, the files beside it and, for some kinds, a file inside; nil for a
    /// symbolic link, anything but a folder, or anything else.
    static func kind(ofFolder path: String) -> BuildOutput? {
        let path = path.trimmingSuffix("/")
        guard JunkScanner.fileType(path) == S_IFDIR else { return nil }
        let parent = (path as NSString).deletingLastPathComponent
        guard let siblings = DirectoryListing(parent) else { return nil }
        return classify(name: (path as NSString).lastPathComponent, folder: path, parentFiles: siblings.files)
    }

    /// The decision behind `kind(ofFolder:)`, for a folder already known to be one; `parentFiles` are the lowercased
    /// names of the regular files beside it. Build output never holds a project file of its own at its top: a folder
    /// that does (sources someone configured in place, a subproject named `build`) is a project, not its output.
    static func classify(name: String, folder: String, parentFiles: Set<String>) -> BuildOutput? {
        guard let kind = kindByName(name, folder: folder, parentFiles: parentFiles) else { return nil }
        guard let inside = DirectoryListing(folder), !inside.files.contains(where: isMarker) else { return nil }
        return kind
    }

    private static func kindByName(_ name: String, folder: String, parentFiles: Set<String>) -> BuildOutput? {
        let lowered = name.lowercased()
        switch lowered {
        case "target":
            return parentFiles.contains("cargo.toml") && hasCacheDirectoryTag(folder) ? .rust : nil
        case ".build":
            return parentFiles.contains("package.swift") ? .swiftPackage : nil
        case ".gradle":
            return parentFiles.isDisjoint(with: gradleFiles) ? nil : .gradle
        case ".godot":
            return parentFiles.contains("project.godot") ? .godot : nil
        case "bin", "obj":
            guard parentFiles.contains(where: { dotnetExtensions.contains(($0 as NSString).pathExtension) }),
                  let inside = DirectoryListing(folder) else { return nil }
            let configurations = inside.folders.contains { ["debug", "release"].contains($0.lowercased()) }
            let restored = inside.files.contains { $0 == "project.assets.json" || $0.hasSuffix(".nuget.dgspec.json") }
            return configurations || (lowered == "obj" && restored) ? .dotnet : nil
        case "__pycache__":
            return holdsOnlyBytecode(folder) ? .pythonCache : nil
        case ".tox":
            return hasPythonMarker(parentFiles) ? .pythonEnvironment : nil
        default:
            break
        }
        if environmentNames.contains(lowered) {
            return hasPythonMarker(parentFiles) && JunkScanner.fileType(folder + "/pyvenv.cfg") == S_IFREG ? .pythonEnvironment : nil
        }
        if rootCacheNames.contains(lowered) {
            return hasPythonMarker(parentFiles) && hasCacheDirectoryTag(folder) ? .pythonCache : nil
        }
        // Gradle's `build` comes first; a `build` CMake made beside a Gradle project is rebuildable either way.
        if lowered == "build", !parentFiles.isDisjoint(with: gradleFiles) { return .gradle }
        if isCMakeFolderName(lowered), parentFiles.contains("cmakelists.txt"),
           JunkScanner.fileType(folder + "/CMakeCache.txt") == S_IFREG {
            return .cmake
        }
        return nil
    }

    /// The Cache Directory Tagging Specification's signature, which Cargo, pytest, mypy and Ruff write into their caches.
    static let cacheDirectorySignature = Data("Signature: 8a477f597d28d172789f06886806bc55".utf8)

    /// `CACHEDIR.TAG` is a regular file starting with the signature.
    static func hasCacheDirectoryTag(_ folder: String) -> Bool {
        let path = folder + "/CACHEDIR.TAG"
        guard JunkScanner.fileType(path) == S_IFREG, let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let start = (try? handle.read(upToCount: cacheDirectorySignature.count)) ?? Data()
        return start == cacheDirectorySignature
    }

    /// A `__pycache__` Python wrote: regular `.pyc` files and nothing else (no folders, no links).
    static func holdsOnlyBytecode(_ folder: String) -> Bool {
        guard let inside = DirectoryListing(folder), inside.folders.isEmpty, inside.others.isEmpty else { return false }
        return inside.files.allSatisfy { $0.hasSuffix(".pyc") }
    }

    // MARK: Protected contents

    /// Extensions of signing keys, keystores, certificates with keys and provisioning profiles, lowercased. A `.pem` is
    /// only one when it holds a private key (`pemHoldsPrivateKey`): certificate bundles such as certifi's are everywhere.
    static let signingKeyExtensions: Set<String> = ["p12", "pfx", "keystore", "jks", "key", "p8", "mobileprovision",
                                                    "provisionprofile"]
    /// A `.pem` larger than this is not read and counts as a key.
    static let largestReadPem = 4 * 1_048_576

    /// `isRegularFile` false (a FIFO, a socket, a device) means a `.pem` is never opened, which could wait forever, and
    /// counts as a key.
    static func isSigningKey(name: String, path: String, size: Int64, isRegularFile: Bool = true) -> Bool {
        let ext = (name.lowercased() as NSString).pathExtension
        if signingKeyExtensions.contains(ext) { return true }
        guard ext == "pem" else { return false }
        return !isRegularFile || size > largestReadPem || pemHoldsPrivateKey(path) != false
    }

    /// Whether the file holds "PRIVATE KEY" (`-----BEGIN PRIVATE KEY-----`, `-----BEGIN RSA PRIVATE KEY-----`…); nil when
    /// it can't be read.
    static func pemHoldsPrivateKey(_ path: String) -> Bool? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: largestReadPem + 1) else { return nil }
        return data.range(of: Data("PRIVATE KEY".utf8)) != nil
    }

    struct Measurement: Sendable, Equatable {
        /// Allocated bytes, with hard links and APFS clones inside counted once.
        var allocated: Int64 = 0
        var containsGitRepository = false
        var containsSigningKey = false
        /// Part of the folder couldn't be read, so either could be hiding there.
        var isIncomplete = false

        var isProtected: Bool { containsGitRepository || containsSigningKey || isIncomplete }
    }

    /// Space moving the folder to the Trash frees, and whether a Git repository (a `.git` folder or file) or a signing
    /// key is inside, or part of it can't be read; the walk stops at the first repository or key.
    static func measure(_ folder: URL) -> Measurement {
        FileFacts.withoutMaterializing {
            var result = Measurement()
            guard let root = Fingerprint(url: folder), root.isDirectory, !root.isDataless else { return result }
            let shared = SharedFiles(includesClones: true)
            let isComplete = FileWalk.walk(folder) { item in
                if item.name.caseInsensitiveCompare(".git") == .orderedSame {
                    result.containsGitRepository = true
                    return false
                }
                guard item.kind == .file else { return true }
                if isSigningKey(name: item.name, path: item.path, size: Int64(item.info.st_size),
                                isRegularFile: item.info.st_mode & S_IFMT == S_IFREG) {
                    result.containsSigningKey = true
                    return false
                }
                if !CloudOnly.isPlaceholder(item.info) { result.allocated += shared.countedSize(of: item) }
                return true
            }
            result.isIncomplete = !isComplete && !result.containsGitRepository && !result.containsSigningKey
            return result
        }
    }

    /// Why removal must leave the folder: a Git repository or signing key inside, part of it unreadable, or files Git
    /// tracks (or Git can't say).
    static func protection(of path: String, git: GitTracking) -> RemovalPolicy.Refusal? {
        let found = measure(URL(filePath: path, directoryHint: .isDirectory))
        if found.containsGitRepository { return .gitRepository }
        if found.containsSigningKey { return .signingKey }
        if found.isIncomplete { return .unreadableInside }
        return git.trackedOrUnknown([path]).isEmpty ? nil : .trackedByGit
    }
}

/// The names in one folder by type, read with `readdir` (the type comes with each name, so no `lstat` per entry).
/// Files are lowercased, for comparing with markers; folders keep their spelling.
struct DirectoryListing {
    var files: Set<String> = []
    var folders: [String] = []
    /// Links, sockets and anything else.
    var others: [String] = []

    init?(_ path: String) {
        guard let directory = opendir(path) else { return nil }
        defer { closedir(directory) }
        while let entry = readdir(directory) {
            let name = withUnsafeBytes(of: entry.pointee.d_name) { raw in
                String(decoding: raw.prefix(Int(entry.pointee.d_namlen)), as: UTF8.self)
            }
            guard name != ".", name != ".." else { continue }
            var type = Int32(entry.pointee.d_type)
            if type == DT_UNKNOWN, let mode = JunkScanner.fileType(path + "/" + name) {
                type = mode == S_IFDIR ? DT_DIR : mode == S_IFREG ? DT_REG : DT_LNK
            }
            switch type {
            case DT_DIR: folders.append(name)
            case DT_REG: files.insert(name.lowercased())
            default: others.append(name)
            }
        }
    }
}

/// Whether Git tracks files inside folders of a work tree, from `git ls-files` (absolute path, argument array, no shell,
/// a timeout). Git runs only when the selected developer tools hold it, so asking never brings up the "install command
/// line developer tools" prompt; without them, every folder in a work tree counts as tracked.
struct GitTracking: Sendable {
    static let git = "/usr/bin/git"
    static let xcodeSelect = "/usr/bin/xcode-select"
    /// Folders asked about in one call.
    static let batchSize = 64

    var runner: CommandRunner.Runner = CommandRunner.live
    var isExecutable: @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }

    /// The top of the work tree holding `path`: the nearest folder above it with a `.git` folder or file (lstat, so a
    /// link counts too). Nil outside any work tree.
    static func workTree(holding path: String) -> String? {
        var folder = (path.trimmingSuffix("/") as NSString).deletingLastPathComponent
        while folder.count > 1 {
            if JunkScanner.fileType(folder + "/.git") != nil { return folder }
            folder = (folder as NSString).deletingLastPathComponent
        }
        return JunkScanner.fileType("/.git") != nil ? "/" : nil
    }

    /// `xcode-select -p` names a folder with `usr/bin/git`, which `/usr/bin/git` then runs.
    func hasGit() -> Bool {
        guard let selected = runner(Self.xcodeSelect, ["-p"], 5), selected.status == 0 else { return false }
        let path = selected.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") && !path.contains("\n") && !path.split(separator: "/").contains("..")
            && isExecutable(path + "/usr/bin/git")
    }

    /// The folders, of `folders`, that hold a file Git tracks or that Git couldn't answer for (it isn't installed, it
    /// failed, it ran too long). Folders outside any work tree are never in it.
    func trackedOrUnknown(_ folders: [String]) -> Set<String> {
        var byTree: [String: [String]] = [:]
        for folder in folders.map({ $0.trimmingSuffix("/") }) {
            if let tree = Self.workTree(holding: folder) { byTree[tree, default: []].append(folder) }
        }
        guard !byTree.isEmpty else { return [] }
        guard hasGit() else { return Set(byTree.values.joined()) }
        var flagged = Set<String>()
        for (tree, inTree) in byTree {
            let prefix = tree == "/" ? "/" : tree + "/"
            for start in stride(from: 0, to: inTree.count, by: Self.batchSize) {
                let batch = Array(inTree[start ..< min(start + Self.batchSize, inTree.count)])
                let relative = batch.map { String($0.dropFirst(prefix.count)) }
                // Literal paths, no optional lock on the index, no file system monitor a repository could configure.
                let arguments = ["--no-optional-locks", "--literal-pathspecs", "-c", "core.fsmonitor=false", "-C", tree,
                                 "ls-files", "-z", "--cached", "--"] + relative
                guard let result = runner(Self.git, arguments, 15), result.status == 0 else {
                    flagged.formUnion(batch)
                    continue
                }
                let tracked = result.output.split(separator: "\0").map(String.init)
                for (folder, name) in zip(batch, relative)
                where tracked.contains(where: { $0 == name || $0.hasPrefix(name + "/") || $0.hasPrefix("/") }) {
                    flagged.insert(folder)
                }
            }
        }
        return flagged
    }
}

/// The project folders the last full walk of the home folder found, kept in a small JSON file so later scans look only
/// there. Every folder is checked again on use; the list is used for `lifetime`, then the home folder is walked again so
/// new projects show up. A walk that finds more than `maximumRoots` is not saved at all, so no project is ever left out
/// for being old or far down a list.
struct ProjectRootStore: Sendable {
    static let version = 1
    static let lifetime: TimeInterval = 86_400
    static let maximumRoots = 10_000

    let file: URL

    static let standard = ProjectRootStore(
        file: FileFacts.userHome.appending(path: "Library/Application Support/com.huydang.DonDep/Project Folders.json"))

    struct Saved: Codable, Equatable {
        var version = ProjectRootStore.version
        let home: String
        let walkedAt: Date
        let roots: [String]
    }

    /// The saved folders for `home`, or nil when there are none, they are for another home or version, older than
    /// `lifetime` (or dated in the future), too many, or not paths inside `home`.
    func load(home: String, now: Date = .now) -> [String]? {
        guard let data = try? Data(contentsOf: file), data.count <= 16 * 1_048_576,
              let saved = try? JSONDecoder().decode(Saved.self, from: data),
              saved.version == Self.version, saved.home == home, saved.roots.count <= Self.maximumRoots else { return nil }
        let age = now.timeIntervalSince(saved.walkedAt)
        guard age >= 0, age < Self.lifetime,
              saved.roots.allSatisfy({ $0.isStrictDescendant(of: home) && !$0.split(separator: "/").contains("..") }) else { return nil }
        return saved.roots
    }

    /// Saves the folders a full walk found; over `maximumRoots`, removes the file instead.
    func save(_ roots: [String], home: String, now: Date = .now) {
        guard roots.count <= Self.maximumRoots else {
            try? FileManager.default.removeItem(at: file)
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(Saved(home: home, walkedAt: now, roots: roots.sorted())) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }
}
