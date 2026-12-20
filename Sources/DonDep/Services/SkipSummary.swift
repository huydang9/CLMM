import Foundation

extension Cleaner {
    /// Items skipped for the same reason, for the summary line ("3 changed since the scan") and the Details list.
    struct SkipGroup: Sendable {
        /// The full reason, as each failure gives it.
        let reason: String
        let failures: [Failure]

        var count: Int { failures.count }

        /// A short phrase with the count, e.g. "3 changed since the scan"; nil when the reason has none.
        var label: String? { SkipGroup.label(for: reason, count: count) }
    }

    /// Failures grouped by reason, the most common first (ties keep the order they happened in).
    static func skipGroups(_ failures: [Failure]) -> [SkipGroup] {
        var order: [String] = []
        var byReason: [String: [Failure]] = [:]
        for failure in failures {
            if byReason[failure.message] == nil { order.append(failure.message) }
            byReason[failure.message, default: []].append(failure)
        }
        let groups = order.map { SkipGroup(reason: $0, failures: byReason[$0] ?? []) }
        return groups.enumerated().sorted { ($0.element.count, -$0.offset) > ($1.element.count, -$1.offset) }.map(\.element)
    }

    /// "Skipped 5: 3 changed since the scan, 2 in use by a running app." Three reasons at most; the rest are "other".
    static func skipSummary(_ failures: [Failure]) -> String? {
        let groups = skipGroups(failures)
        guard !groups.isEmpty else { return nil }
        let reasons: String
        if groups.count == 1, groups[0].label == nil {
            // One reason without a short phrase: the reason itself says more than "5 other".
            reasons = groups[0].reason.trimmingSuffix(".")
        } else {
            let labelled = groups.filter { $0.label != nil }.prefix(3)
            var parts = labelled.compactMap(\.label)
            let rest = failures.count - labelled.reduce(0) { $0 + $1.count }
            if rest > 0 { parts.append(String(localized: "\(rest) other")) }
            reasons = parts.joined(separator: ", ")
        }
        return String(localized: "Skipped \(failures.count): \(reasons)") + "."
    }
}

extension Cleaner.SkipGroup {
    /// Short phrases by refusal. A dictionary rather than a switch, so a new refusal falls back to "other" instead of
    /// breaking the build.
    private static let refusalLabels: [RemovalPolicy.Refusal: @Sendable (Int) -> String] = [
        .missing: { String(localized: "\($0) already gone") },
        .notCanonical: { String(localized: "\($0) behind a symbolic link") },
        .outsideAllowedFolders: { String(localized: "\($0) outside the allowed folders") },
        .protectedLocation: { String(localized: "\($0) in a protected location") },
        .gitRepository: { String(localized: "\($0) with a Git repository") },
        .changedSinceReview: { String(localized: "\($0) changed since the scan") },
        .unsupportedKind: { String(localized: "\($0) not a file or folder") },
        .notOwner: { String(localized: "\($0) owned by another user") },
        .locked: { String(localized: "\($0) locked") },
        .placeholder: { String(localized: "\($0) only in iCloud") },
        .hardLinked: { String(localized: "\($0) hard-linked") },
        .parentNotWritable: { String(localized: "\($0) in a folder that can’t be changed") },
        .stickyFolder: { String(localized: "\($0) in a shared folder") },
        .deleteDenied: { String(localized: "\($0) not allowed by permissions") },
        .mountPoint: { String(localized: "\($0) where a disk is mounted") },
        .containsMount: { String(localized: "\($0) with a disk mounted inside") },
        .unsupportedVolume: { String(localized: "\($0) on an unsupported disk") },
        .otherVolume: { String(localized: "\($0) on another disk") },
        .cloudSynced: { String(localized: "\($0) synced with a cloud service") },
        .excluded: { String(localized: "\($0) on your ignore list") },
        .diskEjected: { String(localized: "\($0) on a disk no longer connected") },
        .notBuildOutput: { String(localized: "\($0) no longer build output") },
        .signingKey: { String(localized: "\($0) with signing keys") },
        .trackedByGit: { String(localized: "\($0) with files Git tracks") },
        .unreadableInside: { String(localized: "\($0) partly unreadable") },
    ]

    static func label(for reason: String, count: Int) -> String? {
        if let refusal = refusalLabels.keys.first(where: { $0.description == reason }) {
            return refusalLabels[refusal]?(count)
        }
        // Reasons given outside RemovalPolicy, by JunkModel and Cleaner.
        if reason == String(localized: "App is running") { return String(localized: "\(count) in use by a running app") }
        if reason == String(localized: "It is still in its folder.") { return String(localized: "\(count) still in place") }
        if reason == CleanupPlan.expiredMessage { return String(localized: "\(count) from an expired review") }
        return nil
    }
}
