import Foundation
import Observation

/// iPhone and iPad backups on this Mac. One backup is removed at a time, after a confirmation naming it, to the Trash.
@MainActor @Observable
final class DeviceBackupsModel {
    private(set) var backups: [DeviceBackup] = []
    /// At most one backup; nothing starts selected.
    private(set) var selection: URL?
    private(set) var isScanning = false
    private(set) var hasScanned = false
    /// MobileSync can't be read without Full Disk Access.
    private(set) var needsFullDiskAccess = false
    private(set) var currentItem: String?
    var lastMessage: String?
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    @ObservationIgnored var root = DeviceBackupScanner.defaultRoot
    private(set) var lastSession: UUID?
    /// Space the last removal moved to the Trash, while its outcome is on screen; nil once dismissed. Display only.
    private(set) var lastRemoved: Int64?
    /// What the last removal skipped, for its done screen and Details list. Display only.
    private(set) var lastFailures: [Cleaner.Failure] = []

    /// Leaves the outcome of the last removal for the list again.
    func dismissCompletion() { lastRemoved = nil }

    static let fullDiskAccessSettings = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    var selectedBackup: DeviceBackup? { backups.first { $0.url == selection } }
    var totalSize: Int64 { backups.reduce(0) { $0 + $1.size } }
    /// Backups that look whole, newest first.
    var completeBackups: [DeviceBackup] { backups.filter { !$0.isDamaged } }
    /// Backups missing a file Finder needs, or that didn't finish, in a group of their own.
    var damagedBackups: [DeviceBackup] { backups.filter(\.isDamaged) }
    /// "Latest for this device" or "Only backup of this device", by backup.
    var standings: [URL: DeviceBackup.Standing] { DeviceBackup.standings(backups) }

    /// Why a backup can't be selected now, or nil.
    func heldReason(_ backup: DeviceBackup) -> String? {
        backup.isBusy() ? String(localized: "Changed in the last hour") : nil
    }

    /// A backup Finder may still be writing can't be selected.
    func toggle(_ url: URL) {
        if selection == url { selection = nil; return }
        guard let backup = backups.first(where: { $0.url == url }), heldReason(backup) == nil else { return }
        selection = url
    }

    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    func applyExclusions(_ exclusions: Exclusions) {
        backups.removeAll { exclusions.excludes($0.url) || exclusions.hasExcludedItems(inside: $0.url) }
        if let selection, !backups.contains(where: { $0.url == selection }) { self.selection = nil }
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        currentItem = nil
        lastRemoved = nil
        lastFailures = []
        lastMessage = nil
        isReviewExpired = false
        lastSession = nil
        let root = root
        let result = await Task.detached { [weak self] in
            DeviceBackupScanner.scan(root: root) { name in
                Task { @MainActor in self?.currentItem = name }
            }
        }.value
        switch result {
        case .found(let found):
            backups = found
            needsFullDiskAccess = false
        case .noAccess:
            backups = []
            needsFullDiskAccess = true
        }
        selection = nil
        plan = CleanupPlan(requests: backups.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint) }, scope: .deviceBackup)
        isScanning = false
        hasScanned = true
    }

    func trashSelected() async {
        guard let target = selectedBackup, let plan, reviewIsCurrent() else { return }
        let session = ActivitySession(module: .largeFiles)
        let outcome = await Task.detached {
            // Finder may have started a backup since the scan.
            if let changed = DeviceBackupScanner.lastChange(of: target.url), changed > Date.now.addingTimeInterval(-DeviceBackup.busyInterval) {
                return Cleaner.Outcome(failures: [Cleaner.Failure(url: target.url, message: String(localized: "It changed in the last hour, so Finder may be backing up. Try again later."))])
            }
            return Cleaner.remove([target.url], reviewedIn: plan, permanently: false, sizes: [target.url: target.size], session: session)
        }.value

        let removed = Set(outcome.removed)
        backups.removeAll { removed.contains($0.url) }
        if removed.contains(target.url) { selection = nil }
        lastMessage = Cleaner.summary(of: outcome, freed: removed.isEmpty ? 0 : target.size, verb: String(localized: "Moved to Trash:"))
        if !removed.isEmpty { lastRemoved = target.size }
        lastFailures = outcome.failures
        lastSession = session.id
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State, noAccess: Bool = false) {
        backups = noAccess ? [] : PreviewFixtures.deviceBackups
        needsFullDiskAccess = noAccess
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        currentItem = PreviewFixtures.deviceBackups.first?.identifier
        selection = nil
        if state == .done, !noAccess { lastRemoved = PreviewFixtures.deviceBackups.first?.size }
    }
    #endif
}
