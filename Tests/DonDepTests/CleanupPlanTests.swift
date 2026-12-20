import Foundation
import Testing
@testable import DonDep

struct CleanupPlanTests {
    private let reviewedAt = Date(timeIntervalSince1970: 1_790_000_000)

    private func requests(_ urls: [URL]) -> [Cleaner.Request] {
        urls.map { Cleaner.Request(url: $0, reviewed: Fingerprint(url: $0)) }
    }

    /// Refusal tests remove with a policy rooted in another scratch folder, so even a broken plan check could not move
    /// anything: every item would also be outside the allowed folders.
    private func refusingPolicy(_ elsewhere: TemporaryDirectory) -> RemovalPolicy { RemovalPolicy(home: elsewhere.url) }

    @Test func digestIsStableAndChangesWithFingerprints() throws {
        let home = try TemporaryDirectory()
        let a = try home.write(bytes: 4_096, to: "Movies/a.mov")
        let b = try home.write(bytes: 4_096, to: "Movies/b.mov")

        let first = CleanupPlan(requests: requests([a, b]), scope: .userFile, createdAt: reviewedAt)
        let reordered = CleanupPlan(requests: requests([b, a, b]), scope: .userFile, createdAt: reviewedAt.addingTimeInterval(90))
        #expect(first.digest.count == 64)
        #expect(first.digest == reordered.digest)
        #expect(reordered.requests.count == 2)
        #expect(first.digest != CleanupPlan(requests: requests([a, b]), scope: .junk, createdAt: reviewedAt).digest)
        #expect(first.digest != CleanupPlan(requests: requests([a]), scope: .userFile, createdAt: reviewedAt).digest)
        let unprinted = [Cleaner.Request(url: a, reviewed: nil)] + requests([b])
        #expect(first.digest != CleanupPlan(requests: unprinted, scope: .userFile, createdAt: reviewedAt).digest)

        // Same path, new contents: a new fingerprint, so a new digest.
        try Data(repeating: 1, count: 10).write(to: a)
        #expect(first.digest != CleanupPlan(requests: requests([a, b]), scope: .userFile, createdAt: reviewedAt).digest)
    }

    @Test func expiresAfterTenMinutes() {
        let plan = CleanupPlan(requests: [], scope: .junk, createdAt: reviewedAt)
        #expect(!plan.isExpired(at: reviewedAt))
        #expect(!plan.isExpired(at: reviewedAt.addingTimeInterval(599)))
        #expect(!plan.isExpired(at: reviewedAt.addingTimeInterval(600)))
        #expect(plan.isExpired(at: reviewedAt.addingTimeInterval(601)))
        #expect(plan.isExpired(at: reviewedAt.addingTimeInterval(-1)))
    }

    @Test func expiredPlanRefusesEverything() throws {
        let home = try TemporaryDirectory()
        let elsewhere = try TemporaryDirectory()
        let a = try home.write(bytes: 4_096, to: "Movies/a.mov")
        let b = try home.write(bytes: 4_096, to: "Movies/b.mov")
        let plan = CleanupPlan(requests: requests([a, b]), scope: .userFile, createdAt: reviewedAt)

        #expect(plan.refusal(for: [a, b], at: reviewedAt.addingTimeInterval(60)) == nil)
        #expect(plan.refusal(for: [a, b], at: reviewedAt.addingTimeInterval(11 * 60)) == .expired)

        let outcome = Cleaner.remove([a, b], reviewedIn: plan, permanently: false, now: reviewedAt.addingTimeInterval(11 * 60),
                                     policy: refusingPolicy(elsewhere))
        #expect(outcome.removed.isEmpty)
        #expect(outcome.failures.map(\.url) == [a, b])
        #expect(outcome.failures.allSatisfy { $0.message == CleanupPlan.expiredMessage })
        #expect(FileManager.default.fileExists(atPath: a.path) && FileManager.default.fileExists(atPath: b.path))
    }

    @Test func selectionOutsideThePlanIsRefused() throws {
        let home = try TemporaryDirectory()
        let elsewhere = try TemporaryDirectory()
        let reviewed = try home.write(bytes: 4_096, to: "Movies/reviewed.mov")
        let unseen = try home.write(bytes: 4_096, to: "Movies/unseen.mov")
        let plan = CleanupPlan(requests: requests([reviewed]), scope: .userFile, createdAt: reviewedAt)
        let now = reviewedAt.addingTimeInterval(30)

        #expect(plan.refusal(for: [reviewed], at: now) == nil)
        #expect(plan.refusal(for: [reviewed, unseen], at: now) == .notReviewed)
        // Spelled differently but the same path still counts as reviewed.
        #expect(plan.refusal(for: [URL(filePath: reviewed.path + "/")], at: now) == nil)

        let outcome = Cleaner.remove([reviewed, unseen], reviewedIn: plan, permanently: false, now: now,
                                     policy: refusingPolicy(elsewhere))
        #expect(outcome.removed.isEmpty)
        #expect(outcome.failures.count == 2)
        #expect(outcome.failures.allSatisfy { $0.message == CleanupPlan.Refusal.notReviewed.description })
        #expect(FileManager.default.fileExists(atPath: reviewed.path) && FileManager.default.fileExists(atPath: unseen.path))
    }

    @Test func requestsOnlyTheOutermostFolder() {
        let paths = ["/x/a/b/file.txt", "/x/a/bc", "/x/a/b c", "/x/a/b", "/x/a/b/c/d", "/x/a/b", "/x/other/b"]
        let requests = paths.map { Cleaner.Request(url: URL(filePath: $0), reviewed: nil) }

        let kept = CleanupPlan.outermost(requests).map { CleanupPlan.canonicalPath($0.url) }
        // "/x/a/bc" and "/x/a/b c" share a prefix with "/x/a/b" but are not inside it.
        #expect(kept == ["/x/a/bc", "/x/a/b c", "/x/a/b", "/x/other/b"])

        let plan = CleanupPlan(requests: requests, scope: .userFile, createdAt: reviewedAt)
        let selected = plan.requests(for: [URL(filePath: "/x/a/b/c/d"), URL(filePath: "/x/a/b"), URL(filePath: "/x/a/bc")])
        #expect(selected.map { CleanupPlan.canonicalPath($0.url) } == ["/x/a/bc", "/x/a/b"])
        #expect(plan.requests(for: [URL(filePath: "/x/a/b/c/d")]).map { CleanupPlan.canonicalPath($0.url) } == ["/x/a/b/c/d"])
    }
}
