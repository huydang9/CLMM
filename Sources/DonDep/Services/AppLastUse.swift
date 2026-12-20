import CoreServices
import Foundation

/// When an app was last opened, from what Spotlight and Launch Services record about its bundle. Read-only: the app is
/// never opened or touched.
enum AppLastUse: Equatable, Sendable {
    case used(Date)
    /// Spotlight has indexed the app but no opening of it; `added` is when it arrived in its folder.
    case neverOpened(added: Date?)
    /// Spotlight doesn't index it (indexing off, or another disk), so nothing can be said.
    case unknown

    /// Spotlight's list of the days an app was used; the SDK has no constant for it.
    static let usedDatesAttribute = "kMDItemUsedDates"

    /// The latest of Spotlight's `kMDItemLastUsedDate` and `kMDItemUsedDates` (one date per day it was used), else the
    /// date Launch Services keeps on the bundle itself.
    static func read(_ url: URL) -> AppLastUse {
        var lastUsed: Date?, usedDates: [Date] = [], added: Date?, isIndexed = false
        if let item = MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL) {
            added = MDItemCopyAttribute(item, kMDItemDateAdded) as? Date
            // For an item Spotlight hasn't indexed, MDItem makes attributes up from the file system, a "last used" date
            // among them (when it was last read), which says nothing about opening it. Indexed items have a date added.
            isIndexed = added != nil
            if isIndexed {
                lastUsed = MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date
                usedDates = MDItemCopyAttribute(item, usedDatesAttribute as CFString) as? [Date] ?? []
            }
        }
        if added == nil { added = (try? url.resourceValues(forKeys: [.addedToDirectoryDateKey]))?.addedToDirectoryDate }
        return classify(lastUsed: lastUsed, usedDates: usedDates, attribute: UsageDates.lastUsedAttribute(url.path(percentEncoded: false)),
                        isIndexed: isIndexed, added: added)
    }

    /// "Never opened" needs Spotlight to have indexed the app: without an index, no date says nothing.
    static func classify(lastUsed: Date?, usedDates: [Date], attribute: Date?, isIndexed: Bool, added: Date?) -> AppLastUse {
        if let latest = ([lastUsed, attribute].compactMap { $0 } + usedDates).max() { return .used(latest) }
        return isIndexed ? .neverOpened(added: added) : .unknown
    }

    /// Known to be unused for at least `days`: last opened that long ago, or never opened and added that long ago.
    /// A running app is in use, whatever its dates say (one started at login may never be "opened").
    func isUnused(forDays days: Int, isRunning: Bool = false, now: Date = .now) -> Bool {
        guard !isRunning else { return false }
        let cutoff = now.addingTimeInterval(-Double(days) * 86_400)
        switch self {
        case .used(let date): return date <= cutoff
        case .neverOpened(let added?): return added <= cutoff
        case .neverOpened(nil), .unknown: return false
        }
    }

    /// Least used first: never opened (longest installed first), then the longest unused; unknown last.
    static func leastUsedFirst(_ lhs: AppLastUse, _ rhs: AppLastUse) -> Bool {
        func rank(_ use: AppLastUse) -> (Int, Date) {
            switch use {
            case .neverOpened(let added): (0, added ?? .distantPast)
            case .used(let date): (1, date)
            case .unknown: (2, .distantFuture)
            }
        }
        let (left, right) = (rank(lhs), rank(rhs))
        return left.0 != right.0 ? left.0 < right.0 : left.1 < right.1
    }

    /// "Last used 3 days ago", "Never opened", or nil when unknown.
    var description: String? {
        switch self {
        case .used(let date): String(localized: "Last used \(ListDate.string(date))")
        case .neverOpened: String(localized: "Never opened")
        case .unknown: nil
        }
    }

    /// The same, short, for the list column: "3 days ago", "7 Sep 2025", "Never".
    var shortDescription: String? {
        switch self {
        case .used(let date): ListDate.string(date)
        case .neverOpened: String(localized: "Never opened")
        case .unknown: nil
        }
    }
}
