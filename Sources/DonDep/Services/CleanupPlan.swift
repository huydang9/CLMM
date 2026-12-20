import CryptoKit
import Foundation

/// Exactly what the user reviewed: each item with the fingerprint taken when it was listed, the scope of the action,
/// when the review began and a SHA-256 digest of it. Removal acts only on a selection drawn from the plan, and not at
/// all once the plan is older than `lifetime`, so an old review can't approve a removal.
struct CleanupPlan: Sendable {
    static let lifetime: TimeInterval = 10 * 60
    static var expiredMessage: String {
        String(localized: "This review is more than 10 minutes old. Scan again to make sure nothing changed.")
    }

    enum Refusal: Error, Equatable, CustomStringConvertible {
        case expired, notReviewed

        var description: String {
            switch self {
            case .expired: CleanupPlan.expiredMessage
            case .notReviewed: String(localized: "The selection included items you did not review, so nothing was removed.")
            }
        }
    }

    let requests: [Cleaner.Request]
    let scope: RemovalPolicy.Scope
    /// Reviewed paths that removal allows exactly, outside the scope's folders (`RemovalPolicy.allowedItems`).
    let allowedItems: Set<String>
    let createdAt: Date
    /// Hex SHA-256 of the scope and every reviewed path with its fingerprint; independent of order and creation time.
    let digest: String

    init(requests: [Cleaner.Request], scope: RemovalPolicy.Scope, allowedItems: [URL] = [], createdAt: Date = .now) {
        // One entry per path; the first one listed wins.
        var seen = Set<String>()
        self.requests = requests.filter { seen.insert(Self.canonicalPath($0.url)).inserted }
        self.scope = scope
        self.allowedItems = Set(allowedItems.map(Self.canonicalPath)).intersection(seen)
        self.createdAt = createdAt
        digest = Self.digest(of: self.requests, scope: scope)
    }

    /// A clock set back before the review fails closed too.
    func isExpired(at now: Date = .now) -> Bool {
        let age = now.timeIntervalSince(createdAt)
        return age > Self.lifetime || age < 0
    }

    /// Why nothing in `selection` may be removed, or nil when the plan is current and covers all of it.
    func refusal(for selection: [URL], at now: Date = .now) -> Refusal? {
        if isExpired(at: now) { return .expired }
        let reviewed = Set(requests.map { Self.canonicalPath($0.url) })
        return selection.allSatisfy { reviewed.contains(Self.canonicalPath($0)) } ? nil : .notReviewed
    }

    /// The reviewed requests for `selection`, leaving out anything inside a selected folder (the folder covers it).
    func requests(for selection: [URL]) -> [Cleaner.Request] {
        let wanted = Set(selection.map(Self.canonicalPath))
        return Self.outermost(requests.filter { wanted.contains(Self.canonicalPath($0.url)) })
    }

    // MARK: Helpers

    static func canonicalPath(_ url: URL) -> String { url.path(percentEncoded: false).trimmingSuffix("/") }

    /// Drops requests inside another request's folder, and repeats. Compared component by component, so "/a/bc" is not
    /// inside "/a/b". In component order a folder comes right before everything inside it, so only the last kept
    /// path can contain the next one.
    static func outermost(_ requests: [Cleaner.Request]) -> [Cleaner.Request] {
        let paths = requests.map { canonicalPath($0.url) }
        let components = paths.map { $0.split(separator: "/") }
        let order = paths.indices.sorted { components[$0].lexicographicallyPrecedes(components[$1]) }
        var kept = Set<Int>()
        var last: String?
        for index in order {
            if let last, paths[index] == last || paths[index].isStrictDescendant(of: last) { continue }
            kept.insert(index)
            last = paths[index]
        }
        return requests.indices.filter(kept.contains).map { requests[$0] }
    }

    /// NUL-separated, since paths cannot contain NUL: the scope, then per item, sorted by path, the path and every
    /// fingerprint field ("-" for each when the item has none).
    static func digest(of requests: [Cleaner.Request], scope: RemovalPolicy.Scope) -> String {
        var fields = [String(describing: scope)]
        for request in requests.sorted(by: { canonicalPath($0.url) < canonicalPath($1.url) }) {
            fields.append(canonicalPath(request.url))
            if let print = request.reviewed {
                fields += [print.device, print.inode, print.isDirectory, print.isSymlink, print.isRegularFile, print.size,
                           print.modifiedNanos, print.uid, print.flags, print.linkCount].map { String(describing: $0) }
            } else {
                fields += Array(repeating: "-", count: 10)
            }
        }
        let hash = SHA256.hash(data: Data(fields.joined(separator: "\0").utf8))
        return hash.map { String(format: "%02x", $0) }.joined()
    }
}

extension Cleaner {
    /// Removes `selection` as reviewed in `plan`, refusing all of it if the plan has expired or the selection holds
    /// anything the plan does not. Items inside a selected folder go with the folder and are not reported on their own.
    /// Each item is still re-checked with `policy`. `sizes` gives the size shown for each item, for the activity log.
    static func remove(_ selection: [URL], reviewedIn plan: CleanupPlan, permanently: Bool, now: Date = .now,
                       sizes: [URL: Int64] = [:], policy: RemovalPolicy = RemovalPolicy(), session: ActivitySession? = nil,
                       onProgress: (@Sendable (URL) -> Void)? = nil) -> Outcome {
        if let refusal = plan.refusal(for: selection, at: now) {
            return Outcome(failures: selection.map { Failure(url: $0, message: refusal.description) })
        }
        let requests = plan.requests(for: selection).map { request in
            var sized = request
            if let size = sizes[request.url] { sized.size = size }
            return sized
        }
        var policy = policy
        policy.allowedItems.formUnion(plan.allowedItems)
        return remove(requests, scope: plan.scope, permanently: permanently, policy: policy, session: session,
                      onProgress: onProgress)
    }
}
