import Foundation
import Testing
@testable import DonDep

private let day = 86_400.0
private let longAgo = Date.now.addingTimeInterval(-200 * day)

private extension TemporaryDirectory {
    /// A project with package.json, an optional lockfile and an installed package, all last changed `modified`.
    func project(_ folder: String, lockfile: String? = "package-lock.json", modified: Date = longAgo) throws {
        try write(bytes: 200, to: "\(folder)/package.json", modified: modified)
        if let lockfile { try write(bytes: 200, to: "\(folder)/\(lockfile)", modified: modified) }
        try write(bytes: 50_000, to: "\(folder)/src/index.js", modified: modified)
        try write(bytes: 100_000, to: "\(folder)/node_modules/left-pad/index.js", modified: modified)
    }

    func scanner() -> ProjectScanner { ProjectScanner(home: url, exclusions: .none) }
}

struct ProjectScannerTests {
    @Test func activityLeavesOutInstalledPackagesGitAndBuildOutput() throws {
        let home = try TemporaryDirectory()
        try home.project("Developer/shop")
        // All of these change constantly without anyone working on the project.
        for generated in ["node_modules/.cache/x", ".git/index", "dist/app.js", "build/out.o", ".next/cache", ".turbo/log",
                          "packages/ui/node_modules/react/index.js", ".DS_Store"] {
            try home.write(bytes: 10, to: "Developer/shop/\(generated)")
        }
        let activity = try #require(ProjectScanner.lastActivity(of: home.path("Developer/shop")))
        #expect(abs(activity.timeIntervalSince(longAgo)) < 1)
        #expect(home.scanner().items().map(\.url) == [home.path("Developer/shop/node_modules")])

        #expect(home.scanner().items().first?.note == "Unused for 200 days")

        // Editing a source file is activity, even though the folder's own modification time does not change. The
        // project is still listed, with when it changed.
        try home.write(bytes: 10, to: "Developer/shop/src/index.js")
        #expect(try #require(ProjectScanner.lastActivity(of: home.path("Developer/shop"))) > .now.addingTimeInterval(-60))
        let recent = try #require(home.scanner().items().first)
        #expect(recent.note?.hasPrefix("Changed ") == true)
        #expect(!recent.selectedByDefault)
    }

    @Test func needsPackageJsonAndALockfile() throws {
        let home = try TemporaryDirectory()
        try home.project("Projects/npm")
        try home.project("Projects/yarn", lockfile: "yarn.lock")
        try home.project("Projects/pnpm", lockfile: "pnpm-lock.yaml")
        try home.project("Projects/bun", lockfile: "bun.lock")
        try home.project("Projects/bun-old", lockfile: "bun.lockb")
        try home.project("Projects/no-lockfile", lockfile: nil)
        try home.write(bytes: 100_000, to: "Projects/no-package/node_modules/a/index.js", modified: longAgo)
        try home.write(bytes: 100, to: "Projects/no-package/yarn.lock", modified: longAgo)

        let found = Set(home.scanner().projects().map(\.folder.lastPathComponent))
        #expect(found == ["npm", "yarn", "pnpm", "bun", "bun-old"])
    }

    @Test func searchesTheWholeHomeFolderButNotToolsAppsOrBuildOutput() throws {
        let home = try TemporaryDirectory()
        // Anywhere in the home folder, including hidden folders inside a project.
        for found in ["Documents/Work/client/site", "Downloads/kit/apps/web", "Desktop/app", "side-project",
                      "Documents/app/.claude/worktrees/agent/web", "Code/.archive/old",
                      "a/b/c/d/e/f/g/deep"] { // depth 8
            try home.project(found)
        }
        try home.project("Code/fresh", modified: .now.addingTimeInterval(-10 * day))
        // Tools' own installs (hidden at the top), apps' data, media folders, bundles, build output and anything deeper.
        for skipped in [".npm/_npx/0a1b2c", ".vscode/extensions/tool", "Library/Application Support/Tool", "Music/elsewhere",
                        "go/pkg/mod/tool", "Downloads/Tool.app/Contents/Resources/app", "Documents/site/.next/standalone",
                        "Documents/rust/target/web", "a/b/c/d/e/f/g/h/too-deep", "Code/inside/node_modules/pkg"] {
            try home.project(skipped)
        }
        // Packages installed straight into the home folder belong to no project.
        try home.project("")

        let items = home.scanner().items()
        #expect(Set(items.map { CleanupPlan.canonicalPath($0.url) }) == Set(
            ["Documents/Work/client/site", "Downloads/kit/apps/web", "Desktop/app", "side-project",
             "Documents/app/.claude/worktrees/agent/web", "Code/.archive/old", "a/b/c/d/e/f/g/deep", "Code/fresh"]
                .map { CleanupPlan.canonicalPath(home.path("\($0)/node_modules")) }))
        #expect(items.allSatisfy { !$0.selectedByDefault && $0.fingerprint != nil && $0.size >= 100_000 })
        let byProject = Dictionary(items.map { ($0.url.deletingLastPathComponent().lastPathComponent, $0) }, uniquingKeysWith: { $1 })
        #expect(byProject["deep"]?.note == "Unused for 200 days")
        #expect(byProject["fresh"]?.note == "Changed \(ListDate.string(.now.addingTimeInterval(-10 * day)))")
    }

    @Test func notesNodeModulesARunningProgramUses() throws {
        let home = try TemporaryDirectory()
        try home.project("Code/served")
        try home.project("Code/idle")
        // A dev server started from the project, its script given relative to the project folder.
        let paths = RunningTools.usedPaths(commandLine: ["/usr/local/bin/node", "node_modules/.bin/vite", "--port", "5173", "dev"],
                                           workingFolder: CleanupPlan.canonicalPath(home.path("Code/served")))
        var scanner = home.scanner()
        scanner.pathsInUse = PathsInUse(paths)
        let notes = Dictionary(uniqueKeysWithValues: scanner.items().map { ($0.url.deletingLastPathComponent().lastPathComponent, $0.note) })
        #expect(notes["served"] == "Used by a running program")
        #expect(notes["idle"] == "Unused for 200 days")
    }

    @Test func refusesNodeModulesHoldingARepository() throws {
        let home = try TemporaryDirectory()
        try home.project("dev/clean")
        try home.project("dev/nested")
        try home.write(bytes: 10, to: "dev/nested/node_modules/forked/.git/HEAD", modified: longAgo)
        try home.project("dev/submodule")
        // A submodule or linked worktree has a .git file instead of a folder.
        try home.write(bytes: 10, to: "dev/submodule/node_modules/linked/.git", modified: longAgo)

        #expect(home.scanner().items().map(\.url) == [home.path("dev/clean/node_modules")])

        // Removal refuses them too, even when listed as allowed.
        let clean = home.path("dev/clean/node_modules"), nested = home.path("dev/nested/node_modules")
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        #expect(policy.check(clean, scope: .junk, reviewed: Fingerprint(url: clean)) == .outsideAllowedFolders)
        policy.allowedItems = Set([clean, nested, home.path("dev/submodule/node_modules")].map { $0.path(percentEncoded: false).trimmingSuffix("/") })
        #expect(policy.check(clean, scope: .junk, reviewed: Fingerprint(url: clean)) == nil)
        #expect(policy.check(nested, scope: .junk, reviewed: Fingerprint(url: nested)) == .gitRepository)
        #expect(policy.check(home.path("dev/submodule/node_modules"), scope: .junk, reviewed: nil) == .gitRepository)
        // Only the item itself: its project folder and files next to it stay outside.
        #expect(policy.check(home.path("dev/clean/package.json"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(home.path("dev/clean/node_modules/left-pad"), scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(clean, scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
    }

    @Test func planAllowsOnlyReviewedItems() throws {
        let home = try TemporaryDirectory()
        let modules = home.path("Developer/shop/node_modules")
        let plan = CleanupPlan(requests: [Cleaner.Request(url: modules, reviewed: nil)], scope: .junk,
                               allowedItems: [modules, home.path("Documents")])
        #expect(plan.allowedItems == [modules.path(percentEncoded: false).trimmingSuffix("/")])
    }
}

struct LaunchAgentTests {
    private let agent: [String: Any] = ["Label": "com.vendor.updater", "ProgramArguments": ["/Applications/Vendor.app/Contents/MacOS/updater", "--daemon"]]

    @Test func parsesBinaryAndXMLPlists() throws {
        for format in [PropertyListSerialization.PropertyListFormat.binary, .xml] {
            let data = try PropertyListSerialization.data(fromPropertyList: agent, format: format, options: 0)
            #expect(LaunchAgentScanner.parse(data) == .init(label: "com.vendor.updater", program: "/Applications/Vendor.app/Contents/MacOS/updater"))
        }
        // Program wins over ProgramArguments; XML entities are decoded.
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Label</key><string>com.a&amp;b.tool</string>
        <key>Program</key><string>/opt/a&amp;b/tool</string>
        <key>ProgramArguments</key><array><string>/other</string></array></dict></plist>
        """
        #expect(LaunchAgentScanner.parse(Data(xml.utf8)) == .init(label: "com.a&b.tool", program: "/opt/a&b/tool"))
        #expect(LaunchAgentScanner.parse(Data("not a plist".utf8)) == nil)
        #expect(LaunchAgentScanner.parse(try PropertyListSerialization.data(fromPropertyList: ["a"], format: .xml, options: 0)) == nil)
    }

    @Test func orphanedOnlyWhenAnAbsoluteProgramIsMissing() {
        let missing: (String) -> LaunchAgentScanner.ProgramState = { _ in .missing }
        func orphaned(_ program: String?, label: String? = "com.vendor.tool", file: String = "com.vendor.tool.plist",
                      state: (String) -> LaunchAgentScanner.ProgramState = missing) -> Bool {
            LaunchAgentScanner.isOrphaned(.init(label: label, program: program), fileName: file, state: state)
        }
        #expect(orphaned("/Applications/Gone.app/Contents/MacOS/gone"))
        #expect(!orphaned("/Applications/Here.app/Contents/MacOS/here", state: { _ in .present }))
        #expect(!orphaned("/Users/me/Documents/tool", state: { _ in .unknown }))
        #expect(!orphaned("tool"))
        #expect(!orphaned(nil))
        // Possibly just an unmounted disk.
        #expect(!orphaned("/Volumes/External/tool"))
        #expect(!orphaned("/volumes/External/tool"))
        for system in ["/System/Library/x", "/usr/libexec/x", "/usr/local/bin/x", "/bin/sh", "/sbin/x", "/Library/Apple/x",
                       "/Applications/../System/x"] {
            #expect(!orphaned(system), "\(system)")
        }
        #expect(!orphaned("/Applications/Gone.app/x", label: "com.apple.something"))
        #expect(!orphaned("/Applications/Gone.app/x", label: "COM.APPLE.Something"))
        #expect(!orphaned("/Applications/Gone.app/x", label: nil, file: "com.apple.x.plist"))
    }

    @Test func listsOrphansFromTheFolder() throws {
        let home = try TemporaryDirectory()
        let folder = home.path("Library/LaunchAgents")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let gone = home.path("Applications/Gone.app/Contents/MacOS/gone").path(percentEncoded: false)
        let present = try home.write(bytes: 10, to: "Applications/Here.app/Contents/MacOS/here").path(percentEncoded: false)
        let plists: [(String, [String: Any], PropertyListSerialization.PropertyListFormat)] = [
            ("com.vendor.gone.plist", ["Label": "com.vendor.gone", "Program": gone], .binary),
            ("com.vendor.here.plist", ["Label": "com.vendor.here", "ProgramArguments": [present]], .xml),
            ("com.apple.gone.plist", ["Label": "com.apple.gone", "Program": gone], .xml),
            ("notes.txt", ["Label": "x", "Program": gone], .xml),
        ]
        for (name, plist, format) in plists {
            try PropertyListSerialization.data(fromPropertyList: plist, format: format, options: 0).write(to: folder.appending(path: name))
        }
        let items = LaunchAgentScanner(home: home.url, exclusions: .none).scan()
        #expect(items.map(\.name) == ["com.vendor.gone.plist"])
        #expect(items.first?.note == "gone is missing")
        #expect(items.first?.selectedByDefault == false)

        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        let plist = folder.appending(path: "com.vendor.gone.plist")
        #expect(policy.check(plist, scope: .junk, reviewed: items.first?.fingerprint) == .outsideAllowedFolders)
        policy.allowedItems = [plist.path(percentEncoded: false)]
        #expect(policy.check(plist, scope: .junk, reviewed: items.first?.fingerprint) == nil)
    }
}

struct SystemReportTests {
    @Test func parsesDockerSizesInDecimalUnits() {
        #expect(DockerReport.parseSize("1.2GB") == 1_200_000_000)
        #expect(DockerReport.parseSize("512MB") == 512_000_000)
        #expect(DockerReport.parseSize("3.4kB") == 3_400)
        #expect(DockerReport.parseSize("0B") == 0)
        #expect(DockerReport.parseSize("2TB") == 2_000_000_000_000)
        #expect(DockerReport.parseSize("12 B") == 12)
        #expect(DockerReport.parseSize("lots") == nil)
        #expect(DockerReport.parseSize("-1GB") == nil)
    }

    @Test func readsWhatDockerSaysThePruneFreed() {
        #expect(DockerReport.reclaimed("ID\tRECLAIMABLE\tSIZE\nabc\ttrue\t1.2GB\nTotal:\t3.64GB\n") == 3_640_000_000)
        #expect(DockerReport.reclaimed("Deleted build cache objects:\nabc\n\nTotal reclaimed space: 512MB") == 512_000_000)
        #expect(DockerReport.reclaimed("Total:\t0B") == 0)
        #expect(DockerReport.reclaimed("") == nil)
    }

    @Test func prunesOnlyWhatItIsAskedAndNeverVolumes() {
        let docker = "/opt/homebrew/bin/docker"
        let expected: [(DockerReport.Prune, [String])] = [
            (.buildCache, ["builder", "prune", "--all", "--force"]),
            (.unusedImages, ["image", "prune", "--all", "--force"]),
            (.stoppedContainers, ["container", "prune", "--force"]),
        ]
        for (target, arguments) in expected {
            let tools = FakeTools()
            tools.answer(arguments, output: "Deleted Images:\nabc\n\nTotal reclaimed space: 5.9GB\n")
            #expect(DockerReport.prune(target, docker: docker, runner: tools.runner) == 5_900_000_000)
            #expect(tools.calls == [[docker] + arguments])
            #expect(!arguments.contains("volume") && !arguments.contains("system"))
        }
        let failing = FakeTools()
        failing.answer(["image", "prune", "--all", "--force"], status: 1, error: "Cannot connect to the Docker daemon")
        #expect(DockerReport.prune(.unusedImages, docker: docker, runner: failing.runner) == nil)
    }

    @Test func parsesDockerSystemDf() {
        let output = "Images\t4.585GB\t358.6MB (7%)\nContainers\t405.5kB\t0B (0%)\nLocal Volumes\t941.7MB\t732.2MB (77%)\n"
            + "Build Cache\t6.583GB\t3.321GB\nWARNING: something\tlots\tmore\n"
        #expect(DockerReport.parse(output) == [
            .init(type: "Images", size: 4_585_000_000, reclaimable: 358_600_000),
            .init(type: "Containers", size: 405_500, reclaimable: 0),
            .init(type: "Local Volumes", size: 941_700_000, reclaimable: 732_200_000),
            .init(type: "Build Cache", size: 6_583_000_000, reclaimable: 3_321_000_000),
        ])
    }

    @Test func parsesSnapshotDates() {
        let output = "Snapshot dates for disk /:\n2026-10-20-211200\n2026-10-21-091500\n2026-10-21\nrm -rf /\n"
        #expect(SnapshotReport.parse(output) == ["2026-10-20-211200", "2026-10-21-091500"])
        #expect(SnapshotReport.parse("Snapshot dates for disk /:\n").isEmpty)
    }

    @Test func runsToolsWithoutAShellAndWithATimeout() {
        #expect(CommandRunner.run("/bin/echo", ["a; echo b"]) == "a; echo b\n")
        #expect(CommandRunner.run("/usr/bin/false", []) == nil)
        #expect(CommandRunner.run("echo", ["relative"]) == nil)
        let start = Date.now
        #expect(CommandRunner.run("/bin/sleep", ["5"], timeout: 0.3) == nil)
        #expect(Date.now.timeIntervalSince(start) < 3)
    }
}

struct PathsInUseTests {
    @Test func takesTheWorkingFolderExecutableAndPathArguments() {
        let paths = RunningTools.usedPaths(commandLine: ["/usr/local/bin/node", "/Users/me/.npm/_npx/0a1b/node_modules/.bin/mcp",
                                                         "--config=/etc/x", "-p", "serve", "./out/../dist/app.js"],
                                           workingFolder: "/Users/me/site")
        #expect(paths == ["/Users/me/site", "/usr/local/bin/node", "/Users/me/.npm/_npx/0a1b/node_modules/.bin/mcp",
                          "/Users/me/site/dist/app.js"])
        #expect(RunningTools.usedPaths(commandLine: ["node", "lib/index.js"], workingFolder: nil).isEmpty)
    }

    @Test func holdsTheFoldersAboveAPathOnly() {
        let inUse = PathsInUse(["/Users/me/.npm/_npx/0a1b/node_modules/.bin/mcp", "/Users/me/Site"])
        #expect(inUse.contains("/Users/me/.npm/_npx/0a1b"))
        #expect(inUse.contains("/Users/me/.npm/_npx/0a1b/node_modules/"))
        #expect(inUse.contains("/users/me/site"))
        #expect(!inUse.contains("/Users/me/.npm/_npx/0a1"))
        #expect(!inUse.contains("/Users/me/.npm/_npx/9f8e"))
        #expect(!inUse.contains("/Users/me/Site/node_modules"))
        #expect(!PathsInUse().contains("/Users/me"))
    }
}
