import Foundation
import Observation

/// Empty Trash in the menu bar's Trash alert row: lists the Trash, asks inline with the count and size, then deletes
/// exactly what it listed for good (`EmptyTrash`). Nothing happens without the confirmation.
@MainActor @Observable
final class EmptyTrashModel {
    enum Phase: Equatable { case idle, reviewing, confirming, emptying, done }

    private(set) var phase = Phase.idle
    /// The count and size the confirmation names, while confirming.
    private(set) var summary: (count: Int, size: Int64)?
    /// The outcome of the last attempt, or why it could not start.
    private(set) var message: String?
    /// What the last emptying skipped. Display only.
    private(set) var failures: [Cleaner.Failure] = []
    /// How many items the last emptying deleted, for its outcome.
    private(set) var deletedCount = 0

    @ObservationIgnored private var review: EmptyTrash.Review?
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let log: ActivityLog
    @ObservationIgnored private let policy: @Sendable () -> RemovalPolicy
    @ObservationIgnored private let exclusions: @Sendable () -> Exclusions
    @ObservationIgnored private var isPreview = false

    /// Tests pass a scratch home, its policy and a log of their own.
    init(home: URL = FileFacts.userHome, log: ActivityLog = .shared,
         policy: @escaping @Sendable () -> RemovalPolicy = { RemovalPolicy() },
         exclusions: @escaping @Sendable () -> Exclusions = { .saved }) {
        self.home = home
        self.log = log
        self.policy = policy
        self.exclusions = exclusions
    }

    /// Lists the Trash for the confirmation. An empty or unreadable Trash says so instead.
    func prepare() async {
        guard phase == .idle || phase == .done else { return }
        phase = .reviewing
        (review, summary, message, failures, deletedCount) = (nil, nil, nil, [], 0)
        if isPreview {
            summary = Self.previewSummary
            phase = .confirming
            return
        }
        let (home, exclusions) = (home, exclusions())
        let found = await Task.detached(priority: .userInitiated) { EmptyTrash.review(home: home, exclusions: exclusions) }.value
        guard let found else {
            finish(String(localized: "Reading the Trash needs Full Disk Access (see Access)."))
            return
        }
        guard !found.items.isEmpty else {
            finish(String(localized: "The Trash is already empty."))
            return
        }
        review = found
        summary = (found.items.count, found.size)
        phase = .confirming
    }

    /// Back to the plain row, forgetting the review and the last outcome.
    func cancel() {
        guard phase == .confirming || phase == .done else { return }
        (review, summary, message, failures, deletedCount) = (nil, nil, nil, [], 0)
        phase = .idle
    }

    /// Deletes what the confirmation named. A review older than `CleanupPlan.lifetime` removes nothing and asks to look again.
    func empty() async {
        guard phase == .confirming else { return }
        if isPreview {
            let preview = Self.previewSummary
            finish(Self.outcomeMessage(count: preview.count, freed: preview.size, failures: []))
            deletedCount = preview.count
            return
        }
        guard let review else { return }
        guard !review.plan.isExpired() else {
            finish(CleanupPlan.expiredMessage)
            return
        }
        phase = .emptying
        let (policy, session) = (policy(), ActivitySession(module: .cleanup, log: log))
        let outcome = await Task.detached(priority: .userInitiated) { EmptyTrash.empty(review, policy: policy, session: session) }.value
        let removed = Set(outcome.removed)
        let freed = review.items.filter { removed.contains($0.url) }.reduce(0) { $0 + $1.size }
        finish(Self.outcomeMessage(count: outcome.removed.count, freed: freed, failures: outcome.failures))
        failures = outcome.failures
        deletedCount = outcome.removed.count
    }

    private func finish(_ text: String) {
        (review, summary, message) = (nil, nil, text)
        phase = .done
    }

    /// "Deleted 38 items (7.4 GB) for good.", then what was skipped by reason.
    static func outcomeMessage(count: Int, freed: Int64, failures: [Cleaner.Failure]) -> String {
        let items = String(localized: "\(count) items")
        var text = String(localized: "Deleted \(items) (\(ByteFormat.string(freed))) for good.")
        if let skipped = Cleaner.skipSummary(failures) { text += " " + skipped }
        return text
    }

    /// Preview launches never list or empty the real Trash: the confirmation names these figures, and Empty Trash only
    /// shows the outcome it would have.
    private static let previewSummary = (count: 38, size: Int64(7_400_000_000))

    #if DEBUG
    func applyPreview() { isPreview = true }
    #endif
}
