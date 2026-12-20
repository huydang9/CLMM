import Foundation
import Testing
@testable import DonDep

struct EmptyTrashTests {
    private func policy(_ home: TemporaryDirectory) -> RemovalPolicy {
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        return policy
    }

    @Test func deletesExactlyWhatWasReviewedAndLogsIt() throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        try home.write(bytes: 100_000, to: ".Trash/old.zip")
        try home.write(bytes: 20_000, to: ".Trash/Project/notes.txt")
        try home.write(bytes: 10, to: ".Trash/.DS_Store")
        let kept = try home.write(bytes: 4_096, to: "Documents/keep.txt")

        let review = try #require(EmptyTrash.review(home: home.url, exclusions: .none))
        #expect(review.items.map(\.name) == ["old.zip", "Project"])
        #expect(review.size >= 120_000)

        // Put in the Trash after the review: not part of it, so it stays.
        let later = try home.write(bytes: 4_096, to: ".Trash/later.pdf")
        let outcome = EmptyTrash.empty(review, policy: policy(home), session: ActivitySession(module: .cleanup, log: log))
        #expect(outcome.removed.count == 2 && outcome.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.path(".Trash/old.zip").path))
        #expect(!FileManager.default.fileExists(atPath: home.path(".Trash/Project").path))
        #expect(FileManager.default.fileExists(atPath: later.path) && FileManager.default.fileExists(atPath: kept.path))
        #expect(FileManager.default.fileExists(atPath: home.path(".Trash/.DS_Store").path))

        let entries = log.entries()
        #expect(entries.count == 2 && entries.allSatisfy { $0.deletedPermanently && $0.module == "cleanup" && !$0.canPutBack })
    }

    @Test func refusesItemsChangedSinceTheReviewAndOldReviews() throws {
        let home = try TemporaryDirectory()
        let changed = try home.write(bytes: 1_000, to: ".Trash/draft.txt")
        try home.write(bytes: 1_000, to: ".Trash/other.txt")
        let review = try #require(EmptyTrash.review(home: home.url, exclusions: .none))

        let expired = EmptyTrash.empty(review, policy: policy(home), now: .now.addingTimeInterval(CleanupPlan.lifetime + 60))
        #expect(expired.removed.isEmpty && expired.failures.count == 2)

        try Data(repeating: 1, count: 5_000).write(to: changed)
        let outcome = EmptyTrash.empty(review, policy: policy(home))
        #expect(outcome.removed.map(\.lastPathComponent) == ["other.txt"])
        #expect(outcome.failures.map(\.message) == [RemovalPolicy.Refusal.changedSinceReview.description])
        #expect(FileManager.default.fileExists(atPath: changed.path))
    }

    @Test func leavesIgnoredItemsOut() throws {
        let home = try TemporaryDirectory()
        let ignored = try home.write(bytes: 1_000, to: ".Trash/keep me.txt")
        try home.write(bytes: 1_000, to: ".Trash/old.txt")
        let review = try #require(EmptyTrash.review(home: home.url, exclusions: Exclusions([ignored.path])))
        #expect(review.items.map(\.name) == ["old.txt"])
    }

    @Test @MainActor func theMenuBarAsksFirstThenSaysWhatWasDeleted() async throws {
        let home = try TemporaryDirectory()
        let log = ActivityLog(directory: home.path("Support"))
        let policy = policy(home)
        let model = EmptyTrashModel(home: home.url, log: log, policy: { policy }, exclusions: { .none })

        await model.prepare()
        #expect(model.phase == .done && model.message == String(localized: "The Trash is already empty."))
        model.cancel()

        try home.write(bytes: 50_000, to: ".Trash/old.zip")
        await model.prepare()
        #expect(model.phase == .confirming && model.summary?.count == 1)
        #expect(FileManager.default.fileExists(atPath: home.path(".Trash/old.zip").path))

        await model.empty()
        #expect(model.phase == .done && model.deletedCount == 1 && model.failures.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: home.path(".Trash/old.zip").path))
        #expect(log.entries().count == 1)
        model.cancel()
        #expect(model.phase == .idle && model.message == nil)
    }

    @Test @MainActor func cancellingRemovesNothing() async throws {
        let home = try TemporaryDirectory()
        let policy = policy(home)
        let model = EmptyTrashModel(home: home.url, log: ActivityLog(directory: home.path("Support")), policy: { policy },
                                    exclusions: { .none })
        let file = try home.write(bytes: 50_000, to: ".Trash/old.zip")
        await model.prepare()
        model.cancel()
        await model.empty()
        #expect(model.phase == .idle && FileManager.default.fileExists(atPath: file.path))
    }
}
