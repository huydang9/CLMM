import Foundation
import Testing
@testable import DonDep

private let day = 86_400.0
private let longAgo = Date.now.addingTimeInterval(-200 * day)
private let cacheTag = "Signature: 8a477f597d28d172789f06886806bc55\n# This file is a cache directory tag."

extension ProjectScanner {
    /// What a scan lists, without the categories.
    func items() -> [JunkItem] { scan().map(\.item) }
}

/// Answers `xcode-select -p` with a developer folder holding git, and `git ls-files` with `tracked` (paths relative to
/// the work tree, NUL-separated as `-z` prints them); records every call.
private final class GitStub: @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [(String, [String])] = []
    var tracked: [String] = []
    var hasDeveloperTools = true
    var gitFails = false

    var tracking: GitTracking {
        var tracking = GitTracking(runner: { executable, arguments, _ in self.answer(executable, arguments) })
        tracking.isExecutable = { $0 == "/Library/Developer/CommandLineTools/usr/bin/git" }
        return tracking
    }

    private func answer(_ executable: String, _ arguments: [String]) -> CommandRunner.Result? {
        lock.withLock { calls.append((executable, arguments)) }
        if executable == GitTracking.xcodeSelect {
            return hasDeveloperTools ? CommandRunner.Result(status: 0, output: "/Library/Developer/CommandLineTools\n")
                : CommandRunner.Result(status: 2, output: "", error: "no developer tools")
        }
        guard executable == GitTracking.git, !gitFails else { return nil }
        let asked = Set(arguments.drop { $0 != "--" }.dropFirst())
        let listed = tracked.filter { path in asked.contains { path == $0 || path.hasPrefix($0 + "/") } }
        return CommandRunner.Result(status: 0, output: listed.map { $0 + "\0" }.joined())
    }

    var gitCalls: [[String]] { lock.withLock { calls.filter { $0.0 == GitTracking.git }.map(\.1) } }
}

private extension TemporaryDirectory {
    /// A project last changed long ago: its project file, a source file and `output` (a folder) holding `bytes`.
    func project(_ folder: String, marker: String, output: String, bytes: Int = 300_000, modified: Date = longAgo) throws {
        try write(bytes: 200, to: "\(folder)/\(marker)", modified: modified)
        try write(bytes: 4_000, to: "\(folder)/src/main.txt", modified: modified)
        try write(bytes: bytes, to: "\(folder)/\(output)/artifact.bin", modified: .now)
    }

    func rust(_ folder: String, tagged: Bool = true) throws {
        try project(folder, marker: "Cargo.toml", output: "target/debug")
        if tagged { try write(bytes: 0, to: "\(folder)/target/CACHEDIR.TAG", text: cacheTag) }
    }

    func scanner(git: GitTracking? = nil) -> ProjectScanner {
        var scanner = ProjectScanner(home: url, exclusions: .none)
        if let git { scanner.gitTracking = git }
        return scanner
    }

    /// What a scan lists, by path below the home folder ("/Code/app/target").
    func found(_ scanner: ProjectScanner? = nil) -> [String: JunkKind] {
        let base = url.path(percentEncoded: false).trimmingSuffix("/")
        return Dictionary((scanner ?? self.scanner()).scan().map {
            (String($0.item.url.path(percentEncoded: false).trimmingSuffix("/").dropFirst(base.count)), $0.kind)
        }, uniquingKeysWith: { first, _ in first })
    }
}

struct BuildOutputScanTests {
    @Test func findsEachEcosystemNextToItsProjectFile() throws {
        let home = try TemporaryDirectory()
        try home.rust("Code/rusty")
        try home.project("Code/swifty", marker: "Package.swift", output: ".build/debug")
        try home.project("Code/android", marker: "settings.gradle.kts", output: ".gradle/8.7")
        try home.project("Code/android/app", marker: "build.gradle.kts", output: "build/intermediates")
        try home.project("Code/engine", marker: "CMakeLists.txt", output: "build")
        try home.write(bytes: 3_000, to: "Code/engine/build/CMakeCache.txt")
        try home.write(bytes: 300_000, to: "Code/engine/cmake-build-debug/CMakeCache.txt")
        try home.project("Code/dotnet", marker: "App.csproj", output: "bin/Debug/net8.0")
        try home.write(bytes: 300_000, to: "Code/dotnet/obj/project.assets.json")
        try home.project("Code/game", marker: "project.godot", output: ".godot/imported")
        try home.project("Code/py", marker: "pyproject.toml", output: ".venv/lib")
        try home.write(bytes: 100, to: "Code/py/.venv/pyvenv.cfg", text: "home = /usr/bin")
        try home.write(bytes: 300_000, to: "Code/py/.tox/py312/lib/x.py")

        #expect(home.found() == [
            "/Code/rusty/target": .rustBuilds, "/Code/swifty/.build": .swiftBuilds, "/Code/android/.gradle": .gradleBuilds,
            "/Code/android/app/build": .gradleBuilds, "/Code/engine/build": .cmakeBuilds,
            "/Code/engine/cmake-build-debug": .cmakeBuilds, "/Code/dotnet/bin": .dotnetBuilds, "/Code/dotnet/obj": .dotnetBuilds,
            "/Code/game/.godot": .godotCaches, "/Code/py/.venv": .pythonBuilds, "/Code/py/.tox": .pythonBuilds,
        ])
        let items = home.scanner().items()
        #expect(items.allSatisfy { !$0.selectedByDefault && $0.fingerprint != nil && $0.size >= 300_000 })
        #expect(items.first { $0.name == ".venv" }?.owner == "Virtual environment")
        #expect(items.first { $0.name == ".tox" }?.owner == "tox environments")
    }

    @Test func needsTheProjectFileAndTheToolsOwnFile() throws {
        let home = try TemporaryDirectory()
        // Without the project file beside it.
        try home.write(bytes: 300_000, to: "Code/a/target/debug/x")
        try home.write(bytes: 0, to: "Code/a/target/CACHEDIR.TAG", text: cacheTag)
        try home.write(bytes: 10, to: "Code/a/README.md")
        // Cargo.toml but no cache tag, or a tag with another signature.
        try home.rust("Code/untagged", tagged: false)
        try home.rust("Code/other-tag", tagged: false)
        try home.write(bytes: 0, to: "Code/other-tag/target/CACHEDIR.TAG", text: "Signature: something else")
        // A build folder next to CMakeLists.txt that CMake never configured, and one named otherwise.
        try home.project("Code/cmake", marker: "CMakeLists.txt", output: "build")
        try home.write(bytes: 300_000, to: "Code/cmake/output/CMakeCache.txt")
        // .NET: a scripts folder named bin, and bin next to a solution only.
        try home.project("Code/tools", marker: "Tool.csproj", output: "bin/scripts")
        try home.project("Code/solution", marker: "All.sln", output: "bin/Debug")
        // A folder named venv without pyvenv.cfg, and an environment beside no Python project file.
        try home.project("Code/novenv", marker: "requirements.txt", output: "venv/lib")
        try home.project("Code/scripts", marker: "notes.txt", output: ".venv/lib")
        try home.write(bytes: 100, to: "Code/scripts/.venv/pyvenv.cfg")
        // Godot 3's .import, and .build without Package.swift.
        try home.project("Code/godot3", marker: "project.godot", output: ".import")
        try home.project("Code/nospm", marker: "Makefile", output: ".build")
        // Sources configured in place in a subproject named like a build folder: a project file at its top.
        try home.project("Code/parent", marker: "CMakeLists.txt", output: "build_tools")
        try home.write(bytes: 3_000, to: "Code/parent/build_tools/CMakeCache.txt")
        try home.write(bytes: 3_000, to: "Code/parent/build_tools/CMakeLists.txt")
        try home.project("Code/gradle", marker: "settings.gradle", output: "build/src")
        try home.write(bytes: 300, to: "Code/gradle/build/build.gradle")

        #expect(home.found().isEmpty)
    }

    @Test func listsAProjectsPythonCachesAsOneEntry() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 200, to: "Code/api/pyproject.toml", modified: longAgo)
        try home.write(bytes: 4_000, to: "Code/api/app/models.py", modified: longAgo)
        try home.write(bytes: 400_000, to: "Code/api/app/__pycache__/models.cpython-312.pyc")
        try home.write(bytes: 400_000, to: "Code/api/app/sub/__pycache__/x.cpython-312.pyc")
        try home.write(bytes: 400_000, to: "Code/api/.mypy_cache/3.12/app.data.json")
        try home.write(bytes: 0, to: "Code/api/.mypy_cache/CACHEDIR.TAG", text: cacheTag)
        try home.write(bytes: 400_000, to: "Code/api/.ruff_cache/0.5/x")  // no tag: left out
        // Not Python's: another file in a __pycache__, and caches inside an environment or installed packages.
        try home.write(bytes: 400_000, to: "Code/api/odd/__pycache__/notes.txt")
        try home.write(bytes: 400_000, to: "Code/api/.venv/lib/site/__pycache__/y.pyc")
        try home.write(bytes: 100, to: "Code/api/.venv/pyvenv.cfg")
        try home.write(bytes: 400_000, to: "Code/api/web/node_modules/p/__pycache__/z.pyc")
        // A Python project inside lists its own caches.
        try home.write(bytes: 200, to: "Code/api/tools/setup.py", modified: longAgo)
        try home.write(bytes: 1_200_000, to: "Code/api/tools/__pycache__/t.cpython-312.pyc")
        // Too little to be worth a line.
        try home.write(bytes: 200, to: "Code/tiny/requirements.txt")
        try home.write(bytes: 20_000, to: "Code/tiny/__pycache__/a.pyc")

        let items = home.scanner().scan().filter { $0.kind == .pythonBuilds && $0.item.contents != nil }.map(\.item)
        let api = try #require(items.first { $0.url.lastPathComponent == "api" })
        #expect(Set(api.contents?.map { $0.url.path(percentEncoded: false) } ?? []) == Set(
            ["app/__pycache__", "app/sub/__pycache__", ".mypy_cache"].map { home.path("Code/api/\($0)").path(percentEncoded: false) }))
        #expect(api.owner == "3 cache folders")
        #expect(api.displayName == "api")
        #expect(api.fingerprint == nil)
        #expect(api.note == "Unused for 200 days")
        #expect(api.contents?.allSatisfy { $0.reviewed != nil && $0.size > 0 } == true)
        #expect(api.size == api.contents?.reduce(0) { $0 + $1.size })
        let tools = try #require(items.first { $0.url.lastPathComponent == "tools" })
        #expect(tools.contents?.count == 1)
        #expect(!items.contains { $0.url.lastPathComponent == "tiny" })
    }

    @Test func refusesRepositoriesSigningKeysAndTrackedFiles() throws {
        let home = try TemporaryDirectory()
        for name in ["clean", "repo", "submodule", "keystore", "privatekey", "certificates", "tracked"] {
            try home.project("Code/\(name)", marker: "build.gradle", output: "build/out")
        }
        try home.write(bytes: 10, to: "Code/repo/build/vendored/.git/HEAD")
        try home.write(bytes: 10, to: "Code/submodule/build/linked/.git")
        try home.write(bytes: 2_000, to: "Code/keystore/build/outputs/release.keystore")
        try home.write(bytes: 2_000, to: "Code/privatekey/build/server.pem", text: "-----BEGIN RSA PRIVATE KEY-----")
        // Certificate bundles (certifi's, in every environment) hold no key.
        try home.write(bytes: 2_000, to: "Code/certificates/build/cacert.pem", text: "-----BEGIN CERTIFICATE-----")
        // A work tree whose build folder holds a file Git tracks.
        try FileManager.default.createDirectory(at: home.path("Code/tracked/.git"), withIntermediateDirectories: true)
        let git = GitStub()
        git.tracked = ["build/keep.txt", "src/main.txt"]

        #expect(Set(home.found(home.scanner(git: git.tracking)).keys) == ["/Code/clean/build", "/Code/certificates/build"])
        // One call, for the one work tree: absolute git, an argument array, literal paths relative to the work tree.
        #expect(git.gitCalls == [["--no-optional-locks", "--literal-pathspecs", "-c", "core.fsmonitor=false",
                                  "-C", home.path("Code/tracked").path(percentEncoded: false).trimmingSuffix("/"),
                                  "ls-files", "-z", "--cached", "--", "build"]])
        git.tracked = ["src/main.txt"]
        #expect(home.found(home.scanner(git: git.tracking)).keys.contains("/Code/tracked/build"))
    }

    @Test func leavesOutWorkTreesWhenGitCantAnswer() throws {
        let home = try TemporaryDirectory()
        try home.project("Code/outside", marker: "Package.swift", output: ".build")
        try home.project("Code/inside", marker: "Package.swift", output: ".build")
        try home.write(bytes: 10, to: "Code/inside/.git", text: "gitdir: ../.git/worktrees/inside")
        let git = GitStub()
        // No developer tools: /usr/bin/git would offer to install them, so it isn't run.
        git.hasDeveloperTools = false
        #expect(Set(home.found(home.scanner(git: git.tracking)).keys) == ["/Code/outside/.build"])
        #expect(git.gitCalls.isEmpty)
        // Git fails or runs too long.
        git.hasDeveloperTools = true
        git.gitFails = true
        #expect(Set(home.found(home.scanner(git: git.tracking)).keys) == ["/Code/outside/.build"])
        git.gitFails = false
        #expect(Set(home.found(home.scanner(git: git.tracking)).keys) == ["/Code/outside/.build", "/Code/inside/.build"])
    }

    @Test(.enabled(if: GitTracking().hasGit())) func asksTheRealGit() throws {
        let home = try TemporaryDirectory()
        try home.project("Code/repo", marker: "Cargo.toml", output: "target/debug")
        try home.write(bytes: 0, to: "Code/repo/target/CACHEDIR.TAG", text: cacheTag)
        try home.write(bytes: 10, to: "Code/repo/target/committed by mistake [1].txt")
        let repo = home.path("Code/repo").path(percentEncoded: false)
        #expect(CommandRunner.run(GitTracking.git, ["-C", repo, "init", "-q"]) != nil)
        #expect(GitTracking().trackedOrUnknown([repo + "/target"]).isEmpty)
        #expect(CommandRunner.run(GitTracking.git, ["-C", repo, "add", "--", "target/committed by mistake [1].txt"]) != nil)
        #expect(GitTracking().trackedOrUnknown([repo + "/target", repo + "/src"]) == [repo + "/target"])
    }

    @Test func notesActivityAndProgramsInUse() throws {
        let home = try TemporaryDirectory()
        try home.rust("Code/old")
        try home.rust("Code/served")
        try home.rust("Code/fresh")
        try home.write(bytes: 10, to: "Code/fresh/src/lib.rs", modified: .now.addingTimeInterval(-3 * day))
        var scanner = home.scanner()
        scanner.pathsInUse = PathsInUse([home.path("Code/served/target/debug/server").path(percentEncoded: false)])
        let notes = Dictionary(uniqueKeysWithValues: scanner.items().map { ($0.url.deletingLastPathComponent().lastPathComponent, $0.note) })
        // The build output itself is new; the project's own files are what count.
        #expect(notes["old"] == "Unused for 200 days")
        #expect(notes["served"] == "Used by a running program")
        #expect(notes["fresh"] == "Changed \(ListDate.string(.now.addingTimeInterval(-3 * day)))")
    }

    @Test func activityLeavesOutTheBuildFoldersFound() throws {
        let home = try TemporaryDirectory()
        try home.project("Code/app", marker: "App.fsproj", output: "bin/Release")
        try home.write(bytes: 10, to: "Code/app/obj/Release/x.dll")
        let found = Set([home.path("Code/app/bin"), home.path("Code/app/obj")].map { $0.path(percentEncoded: false).trimmingSuffix("/") })
        let activity = try #require(ProjectScanner.lastActivity(of: home.path("Code/app"), skipping: found))
        #expect(abs(activity.timeIntervalSince(longAgo)) < 1)
        let items = home.scanner().items()
        #expect(items.count == 2 && items.allSatisfy { $0.note == "Unused for 200 days" })
    }

    @Test func skipsIgnoredSyncedAndToolFolders() throws {
        let home = try TemporaryDirectory()
        try home.rust("Code/kept")
        try home.rust("Code/ignored")
        try home.rust(".cargo/registry/src/crate")
        try home.rust("Library/Application Support/Tool")
        try home.rust("Dropbox/shared")
        var scanner = home.scanner()
        scanner.exclusions = Exclusions([home.path("Code/ignored/target").path(percentEncoded: false)])
        #expect(Set(home.found(scanner).keys) == ["/Code/kept/target"])
    }
}

struct BuildOutputRemovalTests {
    private func policy(_ home: TemporaryDirectory, allowing paths: [URL], git: GitTracking = GitStub().tracking) -> RemovalPolicy {
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        policy.allowedItems = Set(paths.map { $0.path(percentEncoded: false).trimmingSuffix("/") })
        policy.gitTracking = git
        return policy
    }

    @Test func allowsOnlyTheReviewedBuildOutput() throws {
        let home = try TemporaryDirectory()
        try home.rust("Code/rusty")
        let target = home.path("Code/rusty/target")
        let reviewed = Fingerprint(url: target)
        #expect(policy(home, allowing: []).check(target, scope: .projectBuild, reviewed: reviewed) == .outsideAllowedFolders)
        let policy = policy(home, allowing: [target, home.path("Code/rusty"), home.path("Code/rusty/src")])
        #expect(policy.check(target, scope: .projectBuild, reviewed: reviewed) == nil)
        // Never deleted outright, never anything inside or beside it, never the project.
        #expect(policy.check(target, scope: .projectBuild, reviewed: reviewed, permanently: true) == .outsideAllowedFolders)
        #expect(policy.check(home.path("Code/rusty/target/debug"), scope: .projectBuild, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(home.path("Code/rusty"), scope: .projectBuild, reviewed: nil) == .notBuildOutput)
        #expect(policy.check(home.path("Code/rusty/src"), scope: .projectBuild, reviewed: nil) == .notBuildOutput)
        #expect(policy.check(home.path("Code/rusty/Cargo.toml"), scope: .projectBuild, reviewed: nil) == .outsideAllowedFolders)
    }

    @Test func checksTheProjectFileAndToolFileAgain() throws {
        let home = try TemporaryDirectory()
        try home.rust("Code/a")
        try home.rust("Code/b")
        let a = home.path("Code/a/target"), b = home.path("Code/b/target")
        let policy = policy(home, allowing: [a, b])
        try FileManager.default.removeItem(at: home.path("Code/a/Cargo.toml"))
        try FileManager.default.removeItem(at: home.path("Code/b/target/CACHEDIR.TAG"))
        #expect(policy.check(a, scope: .projectBuild, reviewed: Fingerprint(url: a)) == .notBuildOutput)
        #expect(policy.check(b, scope: .projectBuild, reviewed: Fingerprint(url: b)) == .notBuildOutput)

        // A __pycache__ that came to hold something other than bytecode.
        try home.write(bytes: 10, to: "Code/py/pkg/__pycache__/m.cpython-312.pyc")
        let cache = home.path("Code/py/pkg/__pycache__")
        let cachePolicy = self.policy(home, allowing: [cache])
        #expect(cachePolicy.check(cache, scope: .projectBuild, reviewed: Fingerprint(url: cache)) == nil)
        try home.write(bytes: 10, to: "Code/py/pkg/__pycache__/notes.md")
        #expect(cachePolicy.check(cache, scope: .projectBuild, reviewed: Fingerprint(url: cache)) == .notBuildOutput)
    }

    @Test func refusesRepositoriesKeysAndTrackedFilesFoundSinceTheScan() throws {
        let home = try TemporaryDirectory()
        for name in ["repo", "key", "tracked"] {
            try home.project("Code/\(name)", marker: "Package.swift", output: ".build/debug")
        }
        let repo = home.path("Code/repo/.build"), key = home.path("Code/key/.build"), tracked = home.path("Code/tracked/.build")
        try home.write(bytes: 10, to: "Code/repo/.build/checkouts/dep/.git", text: "gitdir: elsewhere")
        try home.write(bytes: 10, to: "Code/key/.build/debug/Distribution.p12")
        try FileManager.default.createDirectory(at: home.path("Code/tracked/.git"), withIntermediateDirectories: true)
        let git = GitStub()
        git.tracked = [".build/debug/artifact.bin"]
        let policy = policy(home, allowing: [repo, key, tracked], git: git.tracking)
        #expect(policy.check(repo, scope: .projectBuild, reviewed: Fingerprint(url: repo)) == .gitRepository)
        #expect(policy.check(key, scope: .projectBuild, reviewed: Fingerprint(url: key)) == .signingKey)
        #expect(policy.check(tracked, scope: .projectBuild, reviewed: Fingerprint(url: tracked)) == .trackedByGit)
        git.tracked = []
        #expect(policy.check(tracked, scope: .projectBuild, reviewed: Fingerprint(url: tracked)) == nil)
        git.hasDeveloperTools = false
        #expect(policy.check(tracked, scope: .projectBuild, reviewed: Fingerprint(url: tracked)) == .trackedByGit)
    }

    @Test func removesAProjectsCachesFolderByFolder() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 200, to: "Code/api/requirements.txt", modified: longAgo)
        try home.write(bytes: 4_000, to: "Code/api/app/main.py", modified: longAgo)
        try home.write(bytes: 600_000, to: "Code/api/app/__pycache__/main.cpython-312.pyc")
        try home.write(bytes: 600_000, to: "Code/api/__pycache__/conf.cpython-312.pyc")
        let item = try #require(home.scanner().items().first { $0.contents != nil })
        let parts = try #require(item.contents)
        let plan = CleanupPlan(requests: parts, scope: .projectBuild, allowedItems: parts.map(\.url))
        // The entry is named after the project, which the plan never lists.
        #expect(plan.refusal(for: [item.url]) == .notReviewed)

        let bin = try TemporaryDirectory()
        let binURL = bin.url
        let moved = Cleaner.remove(plan.requests(for: parts.map(\.url)), scope: .projectBuild, permanently: false,
                                   policy: policy(home, allowing: parts.map(\.url)), moveToTrash: { url in
            let destination = binURL.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
        #expect(moved.failures.isEmpty)
        #expect(Set(moved.removed) == Set(parts.map(\.url)))
        #expect(FileManager.default.fileExists(atPath: home.path("Code/api/app/main.py").path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: home.path("Code/api/requirements.txt").path(percentEncoded: false)))
    }
}

struct ProjectRootStoreTests {
    @Test func looksOnlyInKeptProjectsUntilAWalkIsDue() throws {
        let home = try TemporaryDirectory(), support = try TemporaryDirectory()
        let store = ProjectRootStore(file: support.path("Project Folders.json"))
        try home.rust("Code/first")
        var scanner = home.scanner()
        scanner.rootStore = store
        #expect(Set(home.found(scanner).keys) == ["/Code/first/target"])
        let homePath = home.url.path(percentEncoded: false).trimmingSuffix("/")
        #expect(store.load(home: homePath) == [homePath + "/Code/first"])

        // A new project waits for the next walk; a kept project is read again, so a new build folder in it shows up.
        try home.rust("Code/second")
        try home.write(bytes: 300_000, to: "Code/first/node_modules/x/index.js")
        try home.write(bytes: 100, to: "Code/first/package.json")
        try home.write(bytes: 100, to: "Code/first/yarn.lock")
        #expect(Set(home.found(scanner).keys) == ["/Code/first/target", "/Code/first/node_modules"])
        // A rescan the user asks for walks again, and keeps what it found.
        scanner.rewalk = true
        #expect(Set(home.found(scanner).keys) == ["/Code/first/target", "/Code/first/node_modules", "/Code/second/target"])
        scanner.rewalk = false
        #expect(store.load(home: homePath)?.count == 2)
        // So does a scan once the kept list is a day old.
        try home.rust("Code/third")
        scanner.now = .now.addingTimeInterval(ProjectRootStore.lifetime + 60)
        #expect(home.found(scanner).keys.contains("/Code/third/target"))
    }

    @Test func checksEveryKeptFolderAgain() throws {
        let home = try TemporaryDirectory(), support = try TemporaryDirectory()
        let store = ProjectRootStore(file: support.path("Project Folders.json"))
        let homePath = home.url.path(percentEncoded: false).trimmingSuffix("/")
        try home.rust("Code/gone")
        try home.rust("Code/unmarked")
        try home.rust("Code/kept")
        // A project made after the walk isn't looked at until the next one.
        try home.rust("Code/later")
        store.save([homePath + "/Code/gone", homePath + "/Code/unmarked", homePath + "/Code/kept", homePath + "/Code/missing"],
                   home: homePath)
        try FileManager.default.removeItem(at: home.path("Code/gone"))
        try FileManager.default.removeItem(at: home.path("Code/unmarked/Cargo.toml"))
        var scanner = home.scanner()
        scanner.rootStore = store
        #expect(Set(home.found(scanner).keys) == ["/Code/kept/target"])
    }

    @Test func refusesListsItCantTrust() throws {
        let support = try TemporaryDirectory()
        let store = ProjectRootStore(file: support.path("Project Folders.json"))
        let now = Date.now
        store.save(["/Users/me/Code/a"], home: "/Users/me", now: now)
        #expect(store.load(home: "/Users/me", now: now) == ["/Users/me/Code/a"])
        #expect(store.load(home: "/Users/other", now: now) == nil)
        #expect(store.load(home: "/Users/me", now: now.addingTimeInterval(-60)) == nil)  // dated in the future
        #expect(store.load(home: "/Users/me", now: now.addingTimeInterval(ProjectRootStore.lifetime + 1)) == nil)
        store.save(["/Users/me/../other/a"], home: "/Users/me", now: now)
        #expect(store.load(home: "/Users/me", now: now) == nil)
        store.save(["/elsewhere/a"], home: "/Users/me", now: now)
        #expect(store.load(home: "/Users/me", now: now) == nil)
        try Data("not json".utf8).write(to: store.file)
        #expect(store.load(home: "/Users/me", now: now) == nil)
    }

    @Test func keepsEveryProjectOrNone() throws {
        let support = try TemporaryDirectory()
        let store = ProjectRootStore(file: support.path("Project Folders.json"))
        let now = Date.now
        // No ranking: every folder is kept however old, and a walk that finds too many isn't kept at all, rather than
        // dropping some.
        let many = (0 ..< ProjectRootStore.maximumRoots).map { "/Users/me/p\($0)" }
        store.save(many, home: "/Users/me", now: now)
        #expect(store.load(home: "/Users/me", now: now)?.count == ProjectRootStore.maximumRoots)
        store.save(many + ["/Users/me/one-more"], home: "/Users/me", now: now)
        #expect(store.load(home: "/Users/me", now: now) == nil)
        #expect(!FileManager.default.fileExists(atPath: store.file.path(percentEncoded: false)))
    }

    @Test func aScannerOfAnotherHomeKeepsNothing() throws {
        let home = try TemporaryDirectory()
        #expect(ProjectScanner(home: home.url).rootStore == nil)
        #expect(ProjectScanner(home: FileFacts.userHome).rootStore?.file == ProjectRootStore.standard.file)
    }
}

struct ProjectScanBenchmarkTests {
    /// `DONDEP_BENCHMARK=1 swift test --filter ProjectScanBenchmarkTests` times finding projects in the real home folder,
    /// read only: a full walk against the kept list (kept in a temporary file, never the app's own).
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_BENCHMARK"] != nil))
    func findingProjectsInTheHomeFolder() throws {
        let support = try TemporaryDirectory()
        var scanner = ProjectScanner(home: FileFacts.userHome, exclusions: .saved)
        scanner.rootStore = ProjectRootStore(file: support.path("Project Folders.json"))
        func median(_ body: () -> Void) -> Int {
            var seconds: [Double] = []
            for _ in 0 ..< 5 {
                let start = ContinuousClock.now
                body()
                let elapsed = ContinuousClock.now - start
                seconds.append(Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18)
            }
            return Int(seconds.sorted()[2] * 1_000)
        }
        scanner.rewalk = true
        var roots = 0, candidates = 0
        let walk = median { roots = scanner.projectRoots().count }
        let walkCandidates = median { candidates = scanner.candidates().count }
        scanner.rewalk = false
        let kept = median { _ = scanner.projectRoots() }
        let keptCandidates = median { _ = scanner.candidates().count }
        let start = ContinuousClock.now
        let items = scanner.scan()
        print("Projects: \(roots) folders, \(candidates) candidates, \(items.count) listed. Walk \(walk) ms, kept list \(kept) ms; "
              + "candidates after a walk \(walkCandidates) ms, from the kept list \(keptCandidates) ms; whole scan \(ContinuousClock.now - start)")
    }
}
