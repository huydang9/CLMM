import Foundation

/// Emptying the Trash from the menu bar, the way Cleanup's Trash category does it: each item directly in `~/.Trash` is
/// listed with its fingerprint as the review, and only those items are then deleted for good, through the same
/// `CleanupPlan` and `RemovalPolicy` checks, and logged in Activity. Anything put in the Trash after the review stays.
enum EmptyTrash {
    /// What the confirmation names: the items found and their allocated size.
    struct Review: Sendable {
        let items: [JunkItem]
        let plan: CleanupPlan

        var size: Int64 { items.reduce(0) { $0 + $1.size } }
    }

    /// Finder's own bookkeeping files, which the Trash keeps for itself.
    static let ownFiles: Set<String> = [".DS_Store", ".localized"]

    /// Lists the user's Trash on the startup disk, or nil when macOS refuses to (Full Disk Access), since a refused
    /// listing would look like an empty Trash. Items on the ignore list are left out, as a scan leaves them out.
    static func review(home: URL = FileFacts.userHome, exclusions: Exclusions = .saved, now: Date = .now) -> Review? {
        let trash = home.appending(path: ".Trash", directoryHint: .isDirectory)
        guard FullDiskAccess.probe([trash.path(percentEncoded: false)]) != .notGranted else { return nil }
        let items = FileSize.children(of: trash)
            .filter { !ownFiles.contains($0.lastPathComponent) && !exclusions.excludes($0) }
            .map { JunkItem(url: $0, size: FileSize.measure($0).allocated, selectedByDefault: false, fingerprint: Fingerprint(url: $0)) }
            .sorted { $0.size > $1.size }
        let plan = CleanupPlan(requests: items.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .junk,
                               createdAt: now)
        return Review(items: items, plan: plan)
    }

    /// Deletes the reviewed items for good. Each one is checked again first (unchanged since the review, still in the
    /// Trash, not locked…), and the whole review is refused once it is older than `CleanupPlan.lifetime`.
    static func empty(_ review: Review, policy: RemovalPolicy = RemovalPolicy(), session: ActivitySession? = nil,
                      now: Date = .now, onProgress: (@Sendable (URL) -> Void)? = nil) -> Cleaner.Outcome {
        let sizes = Dictionary(review.items.map { ($0.url, $0.size) }, uniquingKeysWith: { first, _ in first })
        return Cleaner.remove(review.items.map(\.url), reviewedIn: review.plan, permanently: true, now: now, sizes: sizes,
                              policy: policy, session: session, onProgress: onProgress)
    }
}
