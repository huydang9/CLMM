import Foundation
import Testing
@testable import DonDep

private let monthAgo = Date.now.addingTimeInterval(-30 * 86_400)

private extension TemporaryDirectory {
    func plainPath(_ relative: String) -> String { path(relative).path(percentEncoded: false) }
}

struct ExclusionTests {
    @Test func matchesComponentsIgnoringCaseAndCoversDescendants() {
        let exclusions = Exclusions(["/Users/me/Projects/Keep", "/Users/me/notes.txt"])
        #expect(exclusions.excludes("/Users/me/Projects/Keep"))
        #expect(exclusions.excludes("/Users/me/Projects/Keep/"))
        #expect(exclusions.excludes("/Users/me/Projects/Keep/src/main.swift"))
        #expect(exclusions.excludes("/users/ME/projects/keep/Build"))
        #expect(exclusions.excludes(URL(filePath: "/Users/me/Projects/Keep/", directoryHint: .isDirectory)))
        #expect(!exclusions.excludes("/Users/me/Projects/Keeper"))
        #expect(!exclusions.excludes("/Users/me/Projects"))
        #expect(!exclusions.excludes("/Users/me/notes.txt.bak"))
        #expect(exclusions.excludes("/Users/me/Notes.TXT"))
        // Composed and decomposed spellings of the same name are the same file on APFS.
        #expect(Exclusions(["/Users/me/Caf\u{E9}"]).excludes("/Users/me/Cafe\u{301}/menu.pdf"))

        #expect(exclusions.hasExcludedItems(inside: "/Users/me/projects"))
        #expect(exclusions.hasExcludedItems(inside: "/"))
        #expect(!exclusions.hasExcludedItems(inside: "/Users/me/Projects/Keep"))
        #expect(!exclusions.hasExcludedItems(inside: "/Users/me/Proj"))
        #expect(Exclusions(["/"]).excludes("/anything/at/all"))
        #expect(!Exclusions.none.excludes("/Users/me"))
    }

    @MainActor @Test func savesCanonicalPathsAndLoadsThemAgain() throws {
        let folder = try TemporaryDirectory()
        let store = ExclusionStore(file: folder.path("Settings/Ignore List.json"))
        try FileManager.default.createDirectory(at: folder.path("Projects/Keep"), withIntermediateDirectories: true)
        let file = try folder.write(bytes: 10, to: "notes.txt")
        try FileManager.default.createSymbolicLink(at: folder.path("link"), withDestinationURL: folder.path("Projects"))

        let list = ExclusionList(store: store)
        #expect(list.paths.isEmpty)
        list.add([folder.path("link/Keep"), file, folder.path("PROJECTS/keep")])
        // The link is resolved, and a second spelling of the same folder is not added again.
        #expect(list.paths == [folder.plainPath("notes.txt"), folder.plainPath("Projects/Keep")])
        #expect(list.contains(folder.path("Projects/Keep/a.txt")))
        #expect(list.lastError == nil)

        let reloaded = ExclusionList(store: store)
        #expect(reloaded.paths == list.paths)
        reloaded.remove([folder.plainPath("Projects/Keep")])
        #expect(ExclusionList(store: store).paths == [folder.plainPath("notes.txt")])
        #expect(ExclusionStore(file: folder.path("missing.json")).load().isEmpty)
    }

    @Test func policyRefusesIgnoredItemsAndFoldersHoldingThem() throws {
        let home = try TemporaryDirectory()
        let keep = try home.write(bytes: 4_096, to: "Library/Caches/com.vendor.App/keep.db")
        let other = try home.write(bytes: 4_096, to: "Library/Caches/com.vendor.Other/data")
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = Exclusions([keep.path(percentEncoded: false).uppercased()])
        #expect(policy.check(keep, scope: .junk, reviewed: nil) == .excluded)
        #expect(policy.check(keep.deletingLastPathComponent(), scope: .junk, reviewed: nil) == .excluded)
        #expect(policy.check(other.deletingLastPathComponent(), scope: .junk, reviewed: nil) == nil)
        #expect(RemovalPolicy.Refusal.excluded.description == "It is on your ignore list.")
    }

    @Test func largeFileScanSkipsIgnoredFoldersAndFiles() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 2_000_000, to: "Movies/big.mov")
        try root.write(bytes: 2_000_000, to: "Movies/keep.mov")
        try root.write(bytes: 2_000_000, to: "Projects/Keep/render.bin")
        try root.write(bytes: 2_000_000, to: "Projects/Keeper/render.bin")
        var scanner = LargeFileScanner(root: root.url, minimumSize: 1_000_000)
        scanner.exclusions = Exclusions([root.plainPath("projects/keep"), root.plainPath("Movies/keep.mov")])

        let files = scanner.scan()

        #expect(Set(files.map { $0.url.path(percentEncoded: false) }) == [
            root.plainPath("Movies/big.mov"), root.plainPath("Projects/Keeper/render.bin"),
        ])
    }

    @Test func junkScanSkipsIgnoredItemsAndHoldsFoldersContainingThem() async throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Ignored/cache.db", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Mixed/keep/state.db", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Mixed/cache.db", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Old/cache.db", modified: monthAgo)
        try home.write(bytes: 10_000, to: "Library/Logs/App/old.log", modified: monthAgo)
        var scanner = JunkScanner(home: home.url)
        scanner.exclusions = Exclusions([
            home.plainPath("Library/Caches/com.vendor.Ignored"),
            home.plainPath("Library/Caches/com.vendor.Mixed/keep"),
            home.plainPath("Library/Logs"),
        ])

        let categories = await scanner.scan()

        #expect(categories.map(\.kind) == [.userCaches])
        let caches = try #require(categories.first)
        #expect(Set(caches.items.map(\.name)) == ["com.vendor.Mixed", "com.vendor.Old"])
        let mixed = try #require(caches.items.first { $0.name == "com.vendor.Mixed" })
        #expect(!mixed.selectedByDefault && mixed.note == JunkScanner.containsIgnoredNote)
        #expect(caches.items.first { $0.name == "com.vendor.Old" }?.selectedByDefault == true)
    }

    @Test func leftoversOnTheIgnoreListAreNotOffered() throws {
        let library = try TemporaryDirectory()
        try library.write(bytes: 4_096, to: "Application Support/com.example.Editor/keep/state.json")
        try library.write(bytes: 4_096, to: "Preferences/com.example.Editor.plist")
        try library.write(bytes: 4_096, to: "Caches/com.example.Editor/cache.db")
        var finder = LeftoverFinder(library: library.url)
        finder.exclusions = Exclusions([
            library.plainPath("Application Support/com.example.Editor/keep"),
            library.plainPath("Preferences/com.example.Editor.plist"),
        ])
        let app = InstalledApp(url: URL(filePath: "/Applications/Editor.app"), name: "Editor", bundleID: "com.example.Editor", version: nil)

        let found = finder.leftovers(for: app)

        #expect(found.map(\.name) == ["com.example.Editor"])
        #expect(found.first?.url.deletingLastPathComponent().lastPathComponent == "Caches")
    }

    @Test func spaceIndexCountsIgnoredItemsButMarksThem() async throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 300_000, to: "Projects/Keep/build/out.o")
        try root.write(bytes: 100_000, to: "Projects/main.swift")
        try root.write(bytes: 50_000, to: "readme.md")
        let exclusions = Exclusions([root.plainPath("Projects/Keep")])

        var index = SpaceIndex.build(root: root.url, minimumStoredSize: 0, exclusions: exclusions)

        let projects = try #require(index.nodes(for: root.path("Projects")))
        let keep = try #require(projects.first { $0.name == "Keep" })
        #expect(keep.isIgnored && keep.size >= 300_000)
        #expect(projects.first { $0.name == "main.swift" }?.isIgnored == false)
        #expect(index.nodes(for: root.url)?.first { $0.name == "Projects" }?.isIgnored == false)
        #expect(index.nodes(for: root.path("Projects/Keep"))?.allSatisfy(\.isIgnored) == true)
        #expect((index.nodes(for: root.url)?.reduce(0) { $0 + $1.size } ?? 0) >= 450_000)

        index.applyExclusions(.none)
        #expect(index.nodes(for: root.path("Projects"))?.contains(where: \.isIgnored) == false)

        let measured = await SpaceScanner.children(of: root.path("Projects"), exclusions: exclusions) { _, _ in }
        #expect(measured.first { $0.name == "Keep" }?.isIgnored == true)
    }
}
