import Foundation
import Testing
@testable import DonDep

/// A scratch folder that is removed when the value goes away.
final class TemporaryDirectory {
    let url: URL

    init() throws {
        let created = FileManager.default.temporaryDirectory.appending(path: "DonDepTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
        // realpath, not resolvingSymlinksInPath(), which drops /private and so is not the canonical path.
        url = URL(filePath: FileFacts.realPath(created.path) ?? created.path, directoryHint: .isDirectory)
    }

    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    /// With `text`, the file starts with it and a line of spaces makes up the rest of `bytes`.
    func write(bytes: Int, to path: String, modified: Date? = nil, text: String? = nil) throws -> URL {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let start = text.map { Data(($0 + "\n").utf8) } ?? Data()
        try (start + Data(repeating: text == nil ? 7 : 32, count: max(0, bytes - start.count))).write(to: file)
        if let modified { try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path) }
        return file
    }

    func path(_ relative: String) -> URL { url.appending(path: relative) }
}

private let longAgo = Date.now.addingTimeInterval(-30 * 86_400)

struct JunkRuleTests {
    @Test func holdsSharedAppleRunningAndRecentItems() {
        let recent = Date.now.addingTimeInterval(-86_400)
        #expect(JunkRules.holdReason(name: "com.apple.Safari", kind: .userCaches, newestModification: longAgo, runningBundleIDs: []) == "Used by macOS")
        #expect(JunkRules.holdReason(name: "Google", kind: .userCaches, newestModification: longAgo, runningBundleIDs: []) == "Shared by several apps")
        #expect(JunkRules.holdReason(name: "com.vendor.App", kind: .userCaches, newestModification: longAgo,
                                     runningBundleIDs: ["com.vendor.app.helper"]) == "App is running")
        // Caches only wait a day; logs and temporary files a week.
        let hoursAgo = Date.now.addingTimeInterval(-2 * 3_600), daysAgo = Date.now.addingTimeInterval(-2 * 86_400)
        #expect(JunkRules.holdReason(name: "com.vendor.App", kind: .userCaches, newestModification: hoursAgo, runningBundleIDs: []) == "Used in the last 24 hours")
        #expect(JunkRules.holdReason(name: "com.vendor.App", kind: .userCaches, newestModification: daysAgo, runningBundleIDs: []) == nil)
        #expect(JunkRules.holdReason(name: "com.vendor.App", kind: .userLogs, newestModification: recent, runningBundleIDs: []) == "Used in the last 7 days")
        // An update an updater downloaded goes whenever the updater isn't running, however new.
        #expect(JunkRules.holdReason(name: "com.vendor.App.ShipIt", kind: .userCaches, newestModification: hoursAgo, runningBundleIDs: []) == nil)
        #expect(JunkRules.holdReason(name: "vendor-app-updater", kind: .userCaches, newestModification: hoursAgo, runningBundleIDs: []) == nil)
        #expect(JunkRules.holdReason(name: "com.vendor.App.ShipIt", kind: .userCaches, newestModification: hoursAgo, runningBundleIDs: [],
                                     tools: ["ShipIt"], runningTools: ["shipit"]) == "ShipIt is running")
        #expect(JunkRules.holdReason(name: "com.vendor.App", kind: .userCaches, newestModification: longAgo, runningBundleIDs: []) == nil)
        #expect(JunkRules.holdReason(name: "old.zip", kind: .trash, newestModification: longAgo, runningBundleIDs: []) == "Deleted permanently")
    }

    @Test func runningCheckDoesNotMatchSiblingPrefixes() {
        #expect(!JunkRules.isInUse("com.vendor.App", runningBundleIDs: ["com.vendor.appstore"]))
        #expect(JunkRules.isInUse("com.vendor.App", runningBundleIDs: ["com.vendor.app"]))
    }
}

struct JunkScannerTests {
    @Test func appliesRulesAndSkipsGitFolders() async throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Old/cache.db", modified: longAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/com.vendor.Fresh/cache.db")
        try home.write(bytes: 10_000, to: "Library/Caches/com.apple.Something/data", modified: longAgo)
        try home.write(bytes: 10_000, to: "Library/Caches/Project/.git/HEAD", modified: longAgo)
        try home.write(bytes: 10_000, to: "Library/Developer/Xcode/Archives/2026-10-01/App.xcarchive/Info.plist")
        try home.write(bytes: 10_000, to: "Library/Developer/Xcode/DerivedData/App-abc/Build/out.o")
        try home.write(bytes: 10_000, to: ".Trash/old.zip")
        try home.write(bytes: 10, to: ".Trash/.DS_Store")

        let categories = await JunkScanner(home: home.url).scan()

        #expect(categories.map(\.kind) == [.userCaches, .xcode, .trash])
        let caches = try #require(categories.first { $0.kind == .userCaches })
        #expect(Set(caches.items.map(\.name)) == ["com.vendor.Old", "com.vendor.Fresh", "com.apple.Something"])
        #expect(caches.items.first { $0.name == "com.vendor.Old" }?.selectedByDefault == true)
        #expect(caches.items.first { $0.name == "com.vendor.Fresh" }?.note == "Used in the last 24 hours")
        #expect(caches.items.allSatisfy { $0.fingerprint != nil })

        let xcode = try #require(categories.first { $0.kind == .xcode })
        #expect(xcode.items.first { $0.name == "App-abc" }?.selectedByDefault == true)
        #expect(xcode.items.first { $0.name == "2026-10-01" }?.selectedByDefault == false)

        let trash = try #require(categories.first { $0.kind == .trash })
        #expect(trash.items.map(\.name) == ["old.zip"])
        #expect(trash.items.first?.selectedByDefault == false)
    }
}

struct RemovalPolicyTests {
    @Test func allowsReviewedJunkAndRefusesChangedItems() throws {
        let home = try TemporaryDirectory()
        let cache = home.path("Library/Caches/com.vendor.App")
        try home.write(bytes: 4_096, to: "Library/Caches/com.vendor.App/data")
        let policy = RemovalPolicy(home: home.url)
        let reviewed = try #require(Fingerprint(url: cache))
        #expect(policy.check(cache, scope: .junk, reviewed: reviewed) == nil)

        // Replaced by a different folder after review.
        try FileManager.default.removeItem(at: cache)
        try home.write(bytes: 4_096, to: "Library/Caches/com.vendor.App/other")
        #expect(policy.check(cache, scope: .junk, reviewed: reviewed) == .changedSinceReview)

        let file = try home.write(bytes: 4_096, to: "Movies/clip.mov")
        let fileReviewed = Fingerprint(url: file)
        try Data(repeating: 1, count: 10).write(to: file)
        #expect(policy.check(file, scope: .userFile, reviewed: fileReviewed) == .changedSinceReview)
    }

    @Test func refusesOutsideRootsProtectedAndSymlinkedPaths() throws {
        let home = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url)
        let keychain = try home.write(bytes: 100, to: "Library/Keychains/login.keychain-db")
        #expect(policy.check(keychain, scope: .userFile, reviewed: nil) == .protectedLocation)

        let document = try home.write(bytes: 100, to: "Documents/report.pdf")
        #expect(policy.check(document, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(document, scope: .userFile, reviewed: nil) == nil)

        // ~/Library/Caches/link -> ~/Documents: removing through the link must be refused.
        try FileManager.default.createDirectory(at: home.path("Library/Caches"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: home.path("Library/Caches/link"), withDestinationURL: home.path("Documents"))
        #expect(policy.check(home.path("Library/Caches/link/report.pdf"), scope: .junk, reviewed: nil) == .notCanonical)

        let repo = try home.write(bytes: 100, to: "Library/Caches/Work/.git/HEAD")
        #expect(policy.check(repo.deletingLastPathComponent().deletingLastPathComponent(), scope: .junk, reviewed: nil) == .gitRepository)

        let trashed = try home.write(bytes: 100, to: ".Trash/old.zip")
        #expect(policy.check(trashed, scope: .junk, reviewed: nil, permanently: true) == nil)
        #expect(policy.check(home.path("Library/Caches/Work"), scope: .junk, reviewed: nil, permanently: true) == .outsideAllowedFolders)
    }

    @Test func neverRemovesStandardHomeFoldersThemselves() throws {
        let home = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url)
        for name in ["Documents", "Desktop", "Downloads", "Movies"] {
            try FileManager.default.createDirectory(at: home.path(name), withIntermediateDirectories: true)
            #expect(policy.check(home.path(name), scope: .userFile, reviewed: nil) == .protectedLocation)
        }
        let project = try home.write(bytes: 100, to: "Documents/Old Project/notes.txt").deletingLastPathComponent()
        #expect(policy.check(project, scope: .userFile, reviewed: nil) == nil)
    }

    /// Exact listed items reach past a scope's folders only for the scopes that list them; for any other scope the same
    /// list widens nothing, so a cloud download, a backup, an app or a user's file outside its folders stays refused.
    @Test func listedItemsWidenOnlyTheScopesThatListThem() throws {
        let home = try TemporaryDirectory()
        let cache = try home.write(bytes: 100, to: "Library/Caches/com.vendor.App/data").deletingLastPathComponent()
        let support = try home.write(bytes: 100, to: "Library/Application Support/com.vendor.App/data").deletingLastPathComponent()
        let elsewhere = try TemporaryDirectory()
        let outside = try elsewhere.write(bytes: 100, to: "notes.txt")
        var policy = RemovalPolicy(home: home.url)
        policy.allowedItems = Set([cache, support, outside].map(CleanupPlan.canonicalPath))
        #expect(policy.check(support, scope: .junk, reviewed: Fingerprint(url: support)) == nil)
        for scope in [RemovalPolicy.Scope.cloudDownload, .deviceBackup, .application, .userFile, .appLeftover, .systemLeftover] {
            #expect(policy.check(outside, scope: scope, reviewed: Fingerprint(url: outside)) == .outsideAllowedFolders, "\(scope)")
        }
        #expect(policy.check(cache, scope: .cloudDownload, reviewed: Fingerprint(url: cache)) == .outsideAllowedFolders)
        #expect(policy.check(cache, scope: .deviceBackup, reviewed: Fingerprint(url: cache)) == .outsideAllowedFolders)
        #expect(policy.check(support, scope: .userFile, reviewed: Fingerprint(url: support)) == .protectedLocation)
    }

    @Test func refusesHardLinkedUserFiles() throws {
        let home = try TemporaryDirectory()
        let file = try home.write(bytes: 4_096, to: "Movies/clip.mov")
        try FileManager.default.linkItem(at: file, to: home.path("Movies/copy.mov"))
        #expect(RemovalPolicy(home: home.url).check(file, scope: .userFile, reviewed: nil) == .hardLinked)
    }

    @Test func refusesItemsAnACLForbidsDeleting() throws {
        let home = try TemporaryDirectory()
        let file = try home.write(bytes: 4_096, to: "Movies/clip.mov")
        let policy = RemovalPolicy(home: home.url)
        try runChmod("+a", "\(NSUserName()) deny delete", file.path)
        defer { try? runChmod("-N", file.path) }
        // The folder is still writable for access(2); only the delete right sees the deny entry.
        #expect(access(file.deletingLastPathComponent().path, W_OK | X_OK) == 0)
        #expect(policy.check(file, scope: .userFile, reviewed: nil) == .deleteDenied)
        try runChmod("-N", file.path)
        #expect(policy.check(file, scope: .userFile, reviewed: nil) == nil)
    }

    @Test func stickyFoldersOnlyLetOwnersRemove() throws {
        let sticky = mode_t(S_IFDIR) | 0o1777, plain = mode_t(S_IFDIR) | 0o777
        #expect(RemovalPolicy.stickyAllows(parentMode: plain, parentOwner: 0, itemOwner: 0, user: 501))
        #expect(!RemovalPolicy.stickyAllows(parentMode: sticky, parentOwner: 0, itemOwner: 502, user: 501))
        #expect(RemovalPolicy.stickyAllows(parentMode: sticky, parentOwner: 0, itemOwner: 501, user: 501))
        #expect(RemovalPolicy.stickyAllows(parentMode: sticky, parentOwner: 501, itemOwner: 502, user: 501))

        // A sticky folder of your own still lets you remove your own items.
        let home = try TemporaryDirectory()
        let file = try home.write(bytes: 100, to: "Shared/notes.txt")
        try runChmod("+t", home.path("Shared").path)
        #expect(RemovalPolicy(home: home.url).check(file, scope: .userFile, reviewed: nil) == nil)
    }

    @Test func refusesMountPointsAndUnsupportedVolumes() throws {
        #expect(RemovalPolicy.isMountRoot("/Users/me/Disk", device: 2, parentDevice: 1, mountedOn: "/Users/me/Disk"))
        #expect(RemovalPolicy.isMountRoot("/Users/me/Disk", device: 1, parentDevice: 1, mountedOn: "/Users/me/disk"))
        #expect(!RemovalPolicy.isMountRoot("/Users/me/Movies", device: 1, parentDevice: 1, mountedOn: "/System/Volumes/Data"))

        let local = UInt32(MNT_LOCAL)
        #expect(RemovalPolicy.isSupportedVolume(type: "apfs", flags: local))
        #expect(!RemovalPolicy.isSupportedVolume(type: "hfs", flags: local))
        #expect(!RemovalPolicy.isSupportedVolume(type: "msdos", flags: local))
        #expect(!RemovalPolicy.isSupportedVolume(type: "apfs", flags: 0))
        #expect(!RemovalPolicy.isSupportedVolume(type: "nfs", flags: 0))
        #expect(!RemovalPolicy.isSupportedVolume(type: "apfs", flags: local | UInt32(MNT_RDONLY)))
        #expect(!RemovalPolicy.isSupportedVolume(type: "apfs", flags: local | UInt32(MNT_IGNORE_OWNERSHIP)))

        // The temporary folder, where every other test runs, passes; the system mount list is readable.
        let home = try TemporaryDirectory()
        let volume = try #require(FileFacts.volume(of: home.url.path))
        #expect(RemovalPolicy.isSupportedVolume(type: volume.type, flags: volume.flags))
        #expect(FileFacts.mountedPaths()?.contains("/") == true)
    }

    @Test func refusesFoldersWithAMountInside() {
        let folder = "/Users/me/Library/Caches/Tool"
        #expect(!RemovalPolicy.mountLiesInside(folder, mounts: ["/", "/System/Volumes/Data", "/Volumes/USB"]))
        #expect(RemovalPolicy.mountLiesInside(folder, mounts: ["/", "/Users/me/Library/Caches/Tool/mnt"]))
        #expect(RemovalPolicy.mountLiesInside(folder, mounts: ["/Users/me/Library/Caches/Tool"]))
        #expect(RemovalPolicy.mountLiesInside(folder, mounts: ["/users/ME/library/caches/tool/Mnt"]))
        #expect(RemovalPolicy.mountLiesInside(folder, mounts: ["/System/Volumes/Data/Users/me/Library/Caches/Tool/mnt"]))
        // Component-aware: a sibling whose name starts the same is not inside.
        #expect(!RemovalPolicy.mountLiesInside(folder, mounts: ["/Users/me/Library/Caches/Tools/mnt"]))
    }

    @Test func refusesCloudSyncedItems() throws {
        #expect(RemovalPolicy.isSyncAttribute("com.apple.fileprovider.fpfs#P"))
        #expect(RemovalPolicy.isSyncAttribute("com.apple.file-provider-domain-id"))
        #expect(RemovalPolicy.isSyncAttribute("com.dropbox.attrs"))
        // "Never sync this", as Cargo marks ~/.cargo/registry: not a sign of syncing.
        #expect(!RemovalPolicy.isSyncAttribute("com.apple.fileprovider.ignore#P"))
        #expect(!RemovalPolicy.isSyncAttribute("com.apple.fileprovider.ignore"))
        #expect(RemovalPolicy.isSyncAttribute("com.apple.fileprovider.ignored-something"))
        #expect(!RemovalPolicy.isSyncAttribute("com.apple.FinderInfo"))
        #expect(!RemovalPolicy.isSyncAttribute("com.apple.macl"))

        let home = try TemporaryDirectory()
        let policy = RemovalPolicy(home: home.url)
        let synced = try home.write(bytes: 100, to: "Projects/Shared/plan.key")
        let value = Array("{}".utf8)
        #expect(setxattr(home.path("Projects/Shared").path, "com.dropbox.attrs", value, value.count, 0, XATTR_NOFOLLOW) == 0)
        #expect(policy.check(synced, scope: .userFile, reviewed: nil) == .cloudSynced)

        for name in ["Dropbox", "Dropbox (Team)", "OneDrive - Company", "Google Drive", "Box Sync"] {
            let file = try home.write(bytes: 100, to: "\(name)/report.pdf")
            #expect(policy.check(file, scope: .userFile, reviewed: nil) == .cloudSynced, "\(name)")
        }
        let local = try home.write(bytes: 100, to: "Boxes/report.pdf")
        #expect(policy.check(local, scope: .userFile, reviewed: nil) == nil)
    }
}

/// Runs /bin/chmod, for flags and ACLs Foundation cannot set.
private func runChmod(_ arguments: String...) throws {
    let process = Process()
    process.executableURL = URL(filePath: "/bin/chmod")
    process.arguments = arguments
    try process.run()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
}

struct LeftoverFinderTests {
    let app = InstalledApp(url: URL(filePath: "/Applications/Editor.app"), name: "Editor",
                           bundleID: "com.example.Editor", version: "1.0")

    @Test func findsOnlyExactTemplatePaths() throws {
        let library = try TemporaryDirectory()
        try library.write(bytes: 4_096, to: "Application Support/com.example.Editor/state.json")
        try library.write(bytes: 4_096, to: "Preferences/com.example.Editor.plist")
        try library.write(bytes: 4_096, to: "Saved Application State/com.example.Editor.savedState/data")
        try library.write(bytes: 4_096, to: "Application Support/Editor/by-name.json")
        try library.write(bytes: 4_096, to: "Preferences/com.example.Editor.canary.plist")
        try library.write(bytes: 4_096, to: "Caches/COM.EXAMPLE.EDITOR/other-case")

        let found = LeftoverFinder(library: library.url).leftovers(for: app)

        #expect(Set(found.map(\.name)) == ["com.example.Editor", "com.example.Editor.plist", "com.example.Editor.savedState"])
        #expect(found.allSatisfy { $0.size > 0 && $0.fingerprint != nil })
    }

    @Test func keepsFilesOfDuplicateApps() throws {
        let library = try TemporaryDirectory()
        try library.write(bytes: 4_096, to: "Preferences/com.example.Editor.plist")
        var duplicate = app
        duplicate.hasDuplicateBundleID = true
        #expect(LeftoverFinder(library: library.url).leftovers(for: duplicate).isEmpty)
    }

    @Test func validatesBundleIdentifiers() {
        #expect(LeftoverFinder.isValidBundleID("com.example.Editor-2"))
        #expect(!LeftoverFinder.isValidBundleID(".."))
        #expect(!LeftoverFinder.isValidBundleID("com/example"))
        #expect(!LeftoverFinder.isValidBundleID(""))
    }

    @Test func signatureDecidesPreselection() throws {
        let library = try TemporaryDirectory()
        try library.write(bytes: 4_096, to: "Preferences/com.example.Editor.plist")
        let finder = LeftoverFinder(library: library.url)
        let verified = CodeSignature(kind: .developerID, isValid: true, identifier: "com.example.Editor", teamID: "ABCDE12345",
                                     matchesBundleID: true)
        var otherID = verified
        otherID.identifier = "com.example.Other"
        otherID.matchesBundleID = false

        #expect(finder.leftovers(for: app, signature: verified).map(\.selectedByDefault) == [true])
        let held = finder.leftovers(for: app, signature: otherID)
        #expect(held.map(\.selectedByDefault) == [false] && held.first?.note == LeftoverReview.mismatchNote)
        let unsigned = finder.leftovers(for: app, signature: CodeSignature(kind: .unsigned, isValid: false))
        #expect(unsigned.map(\.selectedByDefault) == [true] && unsigned.first?.note == "Unsigned app")

        var duplicate = app
        duplicate.hasDuplicateBundleID = true
        #expect(finder.leftovers(for: duplicate, signature: verified).isEmpty)
    }
}

/// Only reads system apps, or copies of them and fake bundles in a temporary folder.
struct CodeSignatureTests {
    @Test func systemAppIsValidAndSignedByApple() {
        let signature = CodeSignature.check(URL(filePath: "/System/Applications/Calculator.app"), bundleID: "com.apple.calculator")
        #expect(signature.isValid && signature.kind == .apple && signature.matchesBundleID)
        #expect(signature.identifier == "com.apple.calculator" && signature.developerName == "Apple")
        #expect(signature.trust == .verified)
        #expect(!CodeSignature.check(URL(filePath: "/System/Applications/Calculator.app"), bundleID: "com.example.calc").matchesBundleID)
    }

    @Test func fakeBundleIsUnsigned() throws {
        let root = try TemporaryDirectory()
        let bundle = try Self.fakeApp(in: root, bundleID: "com.example.Fake")
        let signature = CodeSignature.check(bundle, bundleID: "com.example.Fake")
        #expect(signature.kind == .unsigned && !signature.isValid && signature.trust == .unverified)
        #expect(LeftoverReview.preselection(for: signature) == (true, "Unsigned app"))
    }

    @Test func editedInfoPlistBreaksTheSignature() throws {
        let root = try TemporaryDirectory()
        let copy = root.path("Calculator.app")
        try FileManager.default.copyItem(at: URL(filePath: "/System/Applications/Calculator.app"), to: copy)
        #expect(CodeSignature.check(copy, bundleID: "com.apple.calculator").trust == .verified)

        let plist = copy.appending(path: "Contents/Info.plist")
        var info = try #require(try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any])
        info["CFBundleIdentifier"] = "com.example.Spoofed"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)

        let signature = CodeSignature.check(copy, bundleID: "com.example.Spoofed")
        #expect(!signature.isValid && signature.trust == .mismatched)
        #expect(LeftoverReview.preselection(for: signature) == (false, LeftoverReview.mismatchNote))
    }

    @Test func trustFollowsKindValidityAndIdentifier() {
        func trust(_ kind: CodeSignature.Kind, valid: Bool = true, matches: Bool = true) -> CodeSignature.Trust {
            CodeSignature(kind: kind, isValid: valid, matchesBundleID: matches).trust
        }
        #expect(trust(.developerID) == .verified && trust(.appStore) == .verified && trust(.apple) == .verified)
        #expect(trust(.developerID, matches: false) == .mismatched)
        #expect(trust(.appStore, valid: false) == .mismatched)
        #expect(trust(.otherCertificate) == .unverified)
        #expect(trust(.otherCertificate, matches: false) == .mismatched)
        // Ad-hoc identifiers are often the executable name, so only a broken ad-hoc signature is held back.
        #expect(trust(.adHoc, matches: false) == .unverified)
        #expect(trust(.adHoc, valid: false) == .mismatched)
        #expect(trust(.unsigned, valid: false, matches: false) == .unverified)

        #expect(LeftoverReview.preselection(for: nil) == (true, nil))
        #expect(LeftoverReview.preselection(for: CodeSignature(kind: .adHoc, isValid: true)) == (true, "Ad-hoc signed"))
        #expect(LeftoverReview.preselection(for: CodeSignature(kind: .developerID, isValid: true, matchesBundleID: true)) == (true, nil))
    }

    @Test func readsDeveloperNameFromCommonName() {
        #expect(CodeSignature.developerName(fromCommonName: "Developer ID Application: Example Labs, Inc. (ABCDE12345)",
                                            teamID: "ABCDE12345") == "Example Labs, Inc.")
        #expect(CodeSignature.developerName(fromCommonName: "Apple Mac OS Application Signing", teamID: "ABCDE12345") == nil)
        #expect(CodeSignature.developerName(fromCommonName: "Developer ID Application: Someone (OTHERTEAM1)", teamID: "ABCDE12345") == nil)
        #expect(CodeSignature.developerName(fromCommonName: "Developer ID Application: Someone (ABCDE12345)", teamID: nil) == nil)
    }

    @Test func cachedResultIsReusedUntilTheBundleChanges() throws {
        let root = try TemporaryDirectory()
        let bundle = try Self.fakeApp(in: root, bundleID: "com.example.Fake")
        let app = InstalledApp(url: bundle, name: "Fake", bundleID: "com.example.Fake", version: nil)
        let first = CodeSignature.check(app)
        #expect(first.signature.kind == .unsigned && first.stamp != nil)

        // A stand-in result proves the cache is used while the stamp matches.
        let stale = CodeSignature.Checked(stamp: first.stamp, signature: CodeSignature(kind: .developerID, isValid: true))
        #expect(CodeSignature.check(app, cached: stale).signature.kind == .developerID)

        try Data("changed".utf8).write(to: bundle.appending(path: "Contents/Info.plist"))
        #expect(CodeSignature.check(app, cached: stale).signature.kind == .unsigned)
    }

    @Test func checksEveryAppWithBoundedConcurrency() async throws {
        let root = try TemporaryDirectory()
        let apps = try (0 ..< 6).map { index in
            InstalledApp(url: try Self.fakeApp(in: root, bundleID: "com.example.Fake\(index)"), name: "Fake \(index)",
                         bundleID: "com.example.Fake\(index)", version: nil)
        }
        let results = Results()
        await CodeSignature.checkAll(apps, cached: [:], limit: 2) { url, checked in await results.add(url, checked.signature.kind) }
        let found = await results.kinds
        #expect(Set(found.keys) == Set(apps.map(\.url)) && found.values.allSatisfy { $0 == .unsigned })
    }

    private actor Results {
        var kinds: [URL: CodeSignature.Kind] = [:]
        func add(_ url: URL, _ kind: CodeSignature.Kind) { kinds[url] = kind }
    }

    private static func fakeApp(in root: TemporaryDirectory, bundleID: String) throws -> URL {
        let bundle = root.path("\(bundleID).app")
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleID, "CFBundleExecutable": "Fake"],
                                                      format: .xml, options: 0)
        try FileManager.default.createDirectory(at: bundle.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try info.write(to: bundle.appending(path: "Contents/Info.plist"))
        let executable = bundle.appending(path: "Contents/MacOS/Fake")
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        return bundle
    }
}

struct LargeFileScannerTests {
    @Test func skipsLibraryHiddenPackagesAndSmallFiles() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 2_000_000, to: "Movies/big.mov")
        try root.write(bytes: 1_000, to: "Movies/small.txt")
        try root.write(bytes: 2_000_000, to: "Library/huge.cache")
        try root.write(bytes: 2_000_000, to: ".hidden/big.bin")
        try root.write(bytes: 2_000_000, to: "Projects/Library/nested.bin")
        try root.write(bytes: 2_000_000, to: "Applications/Tool.app/Contents/MacOS/Tool")

        let files = LargeFileScanner(root: root.url, minimumSize: 1_000_000).scan()

        #expect(Set(files.map(\.name)) == ["big.mov", "nested.bin"])
        #expect(files.allSatisfy { $0.fingerprint != nil })
    }
}

struct SpaceTests {
    @Test func treemapTilesTheWholeRectangleLargestFirst() throws {
        let rect = CGRect(x: 0, y: 0, width: 400, height: 300)
        let layout = SpaceLayout.layout(items: [(1, 6), (2, 6), (3, 4), (4, 3), (5, 2), (6, 2), (7, 1), (8, 0), (9, -1)], in: rect)
        #expect(layout.map(\.id) == [1, 2, 3, 4, 5, 6, 7])
        let area = layout.reduce(0) { $0 + $1.rect.width * $1.rect.height }
        #expect(abs(area - 120_000) < 0.5)
        #expect(layout.allSatisfy { rect.insetBy(dx: -0.001, dy: -0.001).contains($0.rect) })
        // Each rectangle's share of the area is its share of the weight.
        for (id, weight) in [(1, 6.0), (3, 4), (7, 1)] {
            let tile = try #require(layout.first { $0.id == id }).rect
            #expect(abs(tile.width * tile.height - 120_000 * weight / 24) < 0.5)
        }
        // No two rectangles overlap.
        for (index, a) in layout.enumerated() {
            for b in layout.dropFirst(index + 1) { #expect(a.rect.intersection(b.rect).width * a.rect.intersection(b.rect).height < 0.01) }
        }
        // Equal input in another order lays out the same; nothing for an empty or broken rectangle.
        #expect(SpaceLayout.layout(items: [(2, 6), (1, 6)], in: rect).map(\.id) == [1, 2])
        #expect(SpaceLayout.layout(items: [(1, 1)], in: .zero).isEmpty)
        #expect(SpaceLayout.layout(items: [(1, 1)], in: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 1)).isEmpty)
        // Squarified: many equal items in a square come out close to square.
        let squares = SpaceLayout.layout(items: (1 ... 16).map { (Int64($0), 1.0) }, in: CGRect(x: 0, y: 0, width: 400, height: 400))
        #expect(squares.allSatisfy { max($0.rect.width / $0.rect.height, $0.rect.height / $0.rect.width) < 1.6 })
    }

    @Test func pagesFoldTheRestIntoOther() {
        let items = (0 ..< 50).map { (URL(filePath: "/tmp/item\($0)"), Int64(1_000 - $0), SpaceNode.Kind.file) }
        let nodes = SpaceScanner.page(items)
        #expect(nodes.count == SpaceScanner.pageSize + 1)
        #expect(nodes.first?.size == 1_000)
        let other = nodes.last
        #expect(other?.id == -1 && other?.kind == .other && other?.itemCount == 10)
        #expect(other?.size == (40 ..< 50).reduce(0) { $0 + Int64(1_000 - $1) })
    }

    @Test func measuresChildrenOfAFolder() async throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 200_000, to: "Big/a.bin")
        try root.write(bytes: 50_000, to: "small.bin")
        try FileManager.default.createSymbolicLink(at: root.path("link"), withDestinationURL: root.path("Big"))
        let nodes = await SpaceScanner.children(of: root.url) { _, _ in }
        #expect(nodes.map(\.name) == ["Big", "small.bin"])
        #expect(nodes.first?.canOpen == true && nodes.last?.canOpen == false)
    }

    @Test func indexAddsSizesUpInOneWalk() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 300_000, to: "Projects/App/build/out.o")
        try root.write(bytes: 100_000, to: "Projects/App/main.swift")
        try root.write(bytes: 200_000, to: "Projects/notes.txt")
        try root.write(bytes: 150_000, to: "Tool.app/Contents/MacOS/Tool")
        try root.write(bytes: 50_000, to: "readme.md")
        try FileManager.default.createSymbolicLink(at: root.path("link"), withDestinationURL: root.path("Projects"))

        let index = SpaceIndex.build(root: root.url, minimumStoredSize: 0)

        let top = try #require(index.nodes(for: root.url))
        #expect(top.map(\.name) == ["Projects", "Tool.app", "readme.md"])
        let projects = try #require(top.first)
        #expect(projects.kind == .folder && projects.size >= 600_000)
        #expect(top[1].kind == .package && !top[1].canOpen)
        // Every folder's children are known without walking again; package insides are not kept.
        let app = try #require(index.nodes(for: root.path("Projects/App")))
        #expect(app.map(\.name) == ["build", "main.swift"])
        #expect(app.reduce(0) { $0 + $1.size } + (index.nodes(for: root.path("Projects"))?.first { $0.name == "notes.txt" }?.size ?? 0) == projects.size)
        #expect(index.nodes(for: root.path("Tool.app")) == nil)
    }

    @Test func indexForgetsRemovedItemsAndShrinksParents() throws {
        let root = try TemporaryDirectory()
        try root.write(bytes: 300_000, to: "Projects/App/build/out.o")
        try root.write(bytes: 100_000, to: "Projects/App/main.swift")
        var index = SpaceIndex.build(root: root.url, minimumStoredSize: 0)
        let build = root.path("Projects/App/build")
        let freed = try #require(index.nodes(for: root.path("Projects/App"))?.first { $0.name == "build" }?.size)
        let before = try #require(index.nodes(for: root.url)?.first?.size)

        index.remove([build], freed: freed, trail: [root.url, root.path("Projects"), root.path("Projects/App")])

        #expect(index.nodes(for: root.path("Projects/App"))?.map(\.name) == ["main.swift"])
        #expect(index.nodes(for: root.url)?.first?.size == before - freed)
    }
}

struct SystemStatsTests {
    @Test func cpuUsageIsBusyShareOfElapsedTicks() {
        let usage = SystemStats.cpuUsage(from: .init(busy: 100, total: 1_000), to: .init(busy: 300, total: 2_000))
        #expect(abs(usage - 0.2) < 0.000_1)
        #expect(SystemStats.cpuUsage(from: .init(busy: 5, total: 10), to: .init(busy: 5, total: 10)) == 0)
    }

    @Test func liveReadingsAreSane() {
        let memory = SystemStats.memory()
        #expect(memory.total > 0 && memory.used > 0 && memory.used <= memory.total)
        let disk = SystemStats.disk()
        #expect(disk.total > 0 && disk.available > 0 && disk.available <= disk.total)
        #expect(ProcessStats.footprint(of: getpid()) ?? 0 > 0)
    }
}
