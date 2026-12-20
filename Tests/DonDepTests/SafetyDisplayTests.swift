import Darwin
import Foundation
import Testing
@testable import DonDep

struct DisplayNameTests {
    private let mark = String(DisplayName.placeholder)

    @Test func leavesOrdinaryNamesAlone() {
        for name in ["invoice.pdf", "Trip to Da Lat 4K.mov", "Ảnh kỷ niệm.jpg", "日本語.txt", "עברית.txt", "café", "👨‍👩‍👧 family.png",
                     "❤️‍🔥.txt", "🏃🏽‍♀️ run", "1️⃣ first"] {
            #expect(DisplayName.sanitized(name) == name, "\(name)")
        }
    }

    @Test func revealsBidiOverrides() {
        // Shown as "invoiceexe.pdf" by a right-to-left override.
        let disguised = "invoice\u{202E}fdp.exe"
        #expect(DisplayName.sanitized(disguised) == "invoice\(mark)fdp.exe")
        for scalar in [0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200E, 0x200F, 0x061C] {
            let name = "a" + String(Unicode.Scalar(scalar)!) + "b"
            #expect(DisplayName.sanitized(name) == "a\(mark)b", "U+\(String(scalar, radix: 16))")
        }
    }

    @Test func revealsZeroWidthAndControlCharacters() {
        for scalar in [0x200B, 0x200C, 0x200D, 0xFEFF, 0x2060, 0x00, 0x07, 0x0A, 0x0D, 0x1B, 0x7F, 0x85, 0x9F] {
            let name = "a" + String(Unicode.Scalar(scalar)!) + "b"
            #expect(DisplayName.sanitized(name) == "a\(mark)b", "U+\(String(scalar, radix: 16))")
        }
        // One placeholder per hidden character, so nothing can be stacked out of sight.
        #expect(DisplayName.sanitized("\u{200B}\u{200B}x\u{202E}") == "\(mark)\(mark)x\(mark)")
        // A joiner only counts as part of an emoji when emoji are on both sides.
        #expect(DisplayName.sanitized("a\u{200D}👍") == "a\(mark)👍")
        #expect(DisplayName.sanitized("👍\u{200D}") == "👍\(mark)")
        #expect(DisplayName.sanitized("1\u{200D}2") == "1\(mark)2")
    }

    @Test func showsOnlyTheNameNeverChangesTheURL() {
        let url = URL(filePath: "/tmp/DonDep Display/invoice\u{202E}fdp.exe")
        #expect(DisplayName.of(url) == "invoice\(mark)fdp.exe")
        #expect(url.lastPathComponent == "invoice\u{202E}fdp.exe")
    }
}

struct SkipSummaryTests {
    private func failures(_ reasons: [(String, Int)]) -> [Cleaner.Failure] {
        reasons.flatMap { reason, count in
            (0..<count).map { Cleaner.Failure(url: URL(filePath: "/tmp/DonDep Skip/\(reason)-\($0)"), message: reason) }
        }
    }

    @Test func groupsByReasonMostCommonFirst() {
        let changed = RemovalPolicy.Refusal.changedSinceReview.description
        let list = failures([("App is running", 2), (changed, 3), (RemovalPolicy.Refusal.locked.description, 2)])
        let groups = Cleaner.skipGroups(list)
        #expect(groups.map(\.reason) == [changed, "App is running", RemovalPolicy.Refusal.locked.description])
        #expect(groups.map(\.count) == [3, 2, 2])
        #expect(groups[0].label == "3 changed since the scan")
        #expect(groups[1].label == "2 in use by a running app")
    }

    @Test func summaryCountsEachReason() {
        let list = failures([(RemovalPolicy.Refusal.changedSinceReview.description, 3), ("App is running", 2)])
        let outcome = Cleaner.Outcome(removed: (0..<12).map { URL(filePath: "/tmp/DonDep Skip/removed-\($0)") }, failures: list)
        let message = Cleaner.summary(of: outcome, freed: 0, verb: "Moved to Trash:")
        #expect(message.hasPrefix("Moved to Trash: 12 items"))
        #expect(message.hasSuffix(" Skipped 5: 3 changed since the scan, 2 in use by a running app."))
        #expect(Cleaner.summary(of: Cleaner.Outcome(removed: outcome.removed), freed: 0, verb: "Cleaned").hasSuffix(").") )
    }

    @Test func foldsUnlabelledAndExtraReasonsIntoOther() {
        let list = failures([("The disk is full.", 1), (RemovalPolicy.Refusal.locked.description, 4),
                             (RemovalPolicy.Refusal.notOwner.description, 3), (RemovalPolicy.Refusal.missing.description, 2),
                             (RemovalPolicy.Refusal.excluded.description, 1)])
        #expect(Cleaner.skipSummary(list) == "Skipped 11: 4 locked, 3 owned by another user, 2 already gone, 2 other.")
    }

    @Test func singleUnknownReasonIsShownAsItIs() {
        let list = failures([("The operation couldn’t be completed.", 2)])
        #expect(Cleaner.skipSummary(list) == "Skipped 2: The operation couldn’t be completed.")
        #expect(Cleaner.skipSummary([]) == nil)
    }

    @Test func everyRefusalHasAShortLabel() {
        let refusals: [RemovalPolicy.Refusal] = [
            .missing, .notCanonical, .outsideAllowedFolders, .protectedLocation, .gitRepository, .changedSinceReview,
            .unsupportedKind, .notOwner, .locked, .placeholder, .hardLinked, .parentNotWritable, .stickyFolder, .deleteDenied,
            .mountPoint, .containsMount, .unsupportedVolume, .otherVolume, .cloudSynced, .excluded, .diskEjected,
            .notBuildOutput, .signingKey, .trackedByGit, .unreadableInside,
        ]
        for refusal in refusals {
            let label = Cleaner.SkipGroup.label(for: refusal.description, count: 2)
            #expect(label?.hasPrefix("2 ") == true, "\(refusal)")
        }
        #expect(Cleaner.SkipGroup.label(for: CleanupPlan.expiredMessage, count: 1) == "1 from an expired review")
    }
}

struct FullDiskAccessTests {
    @Test func listableFolderMeansGranted() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 1, to: "Library/Safari/History.db")
        #expect(FullDiskAccess.probe(FullDiskAccess.probeFolders(home: home.url)) == .granted)
    }

    @Test func refusedFolderMeansNotGranted() throws {
        guard getuid() != 0 else { return } // root lists anything
        let home = try TemporaryDirectory()
        let safari = home.path("Library/Safari")
        try FileManager.default.createDirectory(at: safari, withIntermediateDirectories: true)
        // A folder nobody may list stands in for one that privacy protection refuses (EACCES, like EPERM).
        #expect(chmod(safari.path(percentEncoded: false), 0) == 0)
        defer { chmod(safari.path(percentEncoded: false), 0o755) }
        #expect(FullDiskAccess.probe(FullDiskAccess.probeFolders(home: home.url)) == .notGranted)
    }

    @Test func missingFoldersFallBackThenGiveUp() throws {
        let home = try TemporaryDirectory()
        let folders = FullDiskAccess.probeFolders(home: home.url)
        #expect(folders.map { ($0 as NSString).lastPathComponent } == ["Safari", "Mail", "com.apple.TCC"])
        #expect(FullDiskAccess.probe(folders) == .unknown)
        // No Safari folder: Mail decides.
        try FileManager.default.createDirectory(at: home.path("Library/Mail"), withIntermediateDirectories: true)
        #expect(FullDiskAccess.probe(folders) == .granted)
        // A file where a folder should be is skipped too.
        let other = try TemporaryDirectory()
        try other.write(bytes: 1, to: "Library/Safari")
        #expect(FullDiskAccess.probe(FullDiskAccess.probeFolders(home: other.url)) == .unknown)
    }

    @MainActor @Test func bannerShowsOnlyWhenMissingAndNotDismissed() throws {
        let home = try TemporaryDirectory()
        let access = FullDiskAccess(home: home.url, observesActivation: false)
        #expect(access.status == .unknown)
        #expect(!access.showsBanner)
        try FileManager.default.createDirectory(at: home.path("Library/Safari"), withIntermediateDirectories: true)
        access.refresh()
        #expect(access.status == .granted)
        #expect(!access.showsBanner)
    }
}
