import Foundation

/// The gentle alerts CLMM gives while it runs in the menu bar: the Trash has grown large, the startup disk is nearly
/// full, memory has been under pressure for a while, the Mac hasn't restarted in days, or nothing was scanned in days.
/// An alert only opens CLMM at the right module; nothing is removed.
enum SpaceAlert: String, CaseIterable, Codable, Sendable {
    case trash, lowDisk, memoryPressure, restart, scanReminder

    /// Where clicking the alert leads: the Trash is reviewed in Cleanup, a full disk and an overdue scan start with
    /// Smart Scan, and memory (also what a restart clears) is looked at in Performance.
    var module: Module {
        switch self {
        case .trash: .cleanup
        case .lowDisk, .scanReminder: .smartScan
        case .memoryPressure, .restart: .performance
        }
    }
}

/// Threshold choices and defaults: round steps from small to large. Sizes are decimal gigabytes, as Finder and `ByteFormat` count them.
enum SpaceAlertThresholds {
    static let gigabyte: Int64 = 1_000_000_000
    static let day: Int64 = 86_400

    static let trashOptions: [Int64] = [1, 2, 5, 10, 20, 50].map { $0 * gigabyte }
    static let defaultTrash = 2 * gigabyte

    static let diskOptions: [Int64] = [5, 10, 20, 50, 100].map { $0 * gigabyte }
    /// When the startup disk's size can't be read.
    static let fallbackDisk = 10 * gigabyte

    /// Days without a restart, or without a scan, before CLMM mentions it.
    static let dayOptions: [Int64] = [7, 14, 30]
    static let defaultDays: Int64 = 14

    /// How long, in seconds, memory pressure must stay high: a build or an export may raise it for a minute or two.
    static let memorySustained: Int64 = 300

    /// The option nearest to a tenth of the startup disk, so a small disk isn't flagged
    /// too early and a large one not too late. On a tie, the smaller one.
    static func defaultDisk(volumeTotal: Int64) -> Int64 {
        guard volumeTotal > 0 else { return fallbackDisk }
        return nearest(volumeTotal / 10, in: diskOptions)
    }

    /// A saved value that isn't one of the options (edited by hand, or from another version) snaps to the nearest one.
    static func nearest(_ value: Int64, in options: [Int64]) -> Int64 {
        options.min { abs($0 - value) < abs($1 - value) } ?? value
    }
}

/// Whether a reading calls for an alert, and what the alert says. Readings are bytes for the Trash and free space, and
/// seconds for the rest: how long memory pressure has been high, the time since the Mac started, the time since the last scan.
enum SpaceAlertRules {
    /// The Trash is over its threshold when it uses more; the disk when less than the threshold is free; memory once it
    /// has been under pressure that long; uptime and the time since a scan once they are longer.
    static func isOver(_ alert: SpaceAlert, reading: Int64, threshold: Int64) -> Bool {
        switch alert {
        case .trash, .restart, .scanReminder: reading > threshold
        case .lowDisk: reading < threshold
        case .memoryPressure: reading >= threshold
        }
    }

    /// The scan reminder comes back at most once per period: only when neither a scan nor the last reminder was within
    /// it. A clock set back counts as too soon.
    static func scanReminderIsDue(sinceScan: Int64, lastShown: Date?, now: Date, period: Int64) -> Bool {
        guard isOver(.scanReminder, reading: sinceScan, threshold: period) else { return false }
        guard let lastShown else { return true }
        return isOver(.scanReminder, reading: Int64(now.timeIntervalSince(lastShown)), threshold: period)
    }

    /// Whole days in a reading of seconds, for the text.
    static func days(_ seconds: Int64) -> Int { Int(max(0, seconds) / SpaceAlertThresholds.day) }

    /// The notification's title and body. Both say what to look at, never that anything will be removed.
    static func message(_ alert: SpaceAlert, reading: Int64) -> (title: String, body: String) {
        let size = ByteFormat.string(reading)
        switch alert {
        case .trash:
            return (String(localized: "Your Trash is using \(size)"),
                    String(localized: "Open Cleanup to review it. CLMM never empties the Trash on its own."))
        case .lowDisk:
            return (String(localized: "Your Mac is running out of space"),
                    String(localized: "Only \(size) is free. Open Smart Scan to find what you can remove."))
        case .memoryPressure:
            return (String(localized: "Your Mac is short on memory"),
                    String(localized: "Memory pressure has been high for a while. Open Performance to see which apps use the most."))
        case .restart:
            return (String(localized: "Your Mac has been on for \(days(reading)) days"),
                    String(localized: "A restart now and then frees memory and finishes installing updates. CLMM never restarts your Mac on its own."))
        case .scanReminder:
            return (String(localized: "No scan for \(days(reading)) days"),
                    String(localized: "Open Smart Scan to see what you can clean. Nothing is removed until you review it."))
        }
    }
}

/// Keeps alerts from nagging: at most one of each kind a day, and none again until
/// the reading has gone back under the threshold and over it again. One per kind, saved between launches.
struct AlertLimiter: Codable, Equatable, Sendable {
    static let minimumInterval: TimeInterval = 86_400

    var lastShown: Date?
    /// False once an alert has been shown, until a reading is back under the threshold.
    var isArmed = true

    /// Whether this reading should be shown, updating the state as if it was. A clock set back counts as too soon.
    mutating func shouldAlert(isOver: Bool, now: Date) -> Bool {
        guard isOver else {
            isArmed = true
            return false
        }
        guard isArmed else { return false }
        if let lastShown, now.timeIntervalSince(lastShown) < Self.minimumInterval { return false }
        isArmed = false
        lastShown = now
        return true
    }
}

/// Which alerts are on and their thresholds, kept in UserDefaults. The disk threshold is saved only once chosen, so
/// until then it follows the startup disk's size. Memory is off until turned on: high pressure is common on a busy Mac,
/// and nothing CLMM removes relieves it.
struct SpaceAlertSettings: Equatable, Sendable {
    var isTrashEnabled = true
    var trashThreshold = SpaceAlertThresholds.defaultTrash
    var isDiskEnabled = true
    var diskThreshold: Int64
    var isMemoryEnabled = false
    var isRestartEnabled = true
    var restartDays = SpaceAlertThresholds.defaultDays
    var isScanReminderEnabled = true
    var scanReminderDays = SpaceAlertThresholds.defaultDays

    init(volumeTotal: Int64) {
        diskThreshold = SpaceAlertThresholds.defaultDisk(volumeTotal: volumeTotal)
    }

    private enum Key {
        static let trashEnabled = "TrashAlertEnabled", trashThreshold = "TrashAlertThreshold"
        static let diskEnabled = "LowDiskAlertEnabled", diskThreshold = "LowDiskAlertThreshold"
        static let memoryEnabled = "MemoryAlertEnabled"
        static let restartEnabled = "RestartAlertEnabled", restartDays = "RestartAlertDays"
        static let scanEnabled = "ScanReminderEnabled", scanDays = "ScanReminderDays"
    }

    static func load(from defaults: UserDefaults?, volumeTotal: Int64) -> SpaceAlertSettings {
        var settings = SpaceAlertSettings(volumeTotal: volumeTotal)
        guard let defaults else { return settings }
        func flag(_ key: String, _ value: inout Bool) {
            if defaults.object(forKey: key) != nil { value = defaults.bool(forKey: key) }
        }
        func option(_ key: String, _ options: [Int64], _ value: inout Int64) {
            if let saved = (defaults.object(forKey: key) as? NSNumber)?.int64Value {
                value = SpaceAlertThresholds.nearest(saved, in: options)
            }
        }
        flag(Key.trashEnabled, &settings.isTrashEnabled)
        flag(Key.diskEnabled, &settings.isDiskEnabled)
        flag(Key.memoryEnabled, &settings.isMemoryEnabled)
        flag(Key.restartEnabled, &settings.isRestartEnabled)
        flag(Key.scanEnabled, &settings.isScanReminderEnabled)
        option(Key.trashThreshold, SpaceAlertThresholds.trashOptions, &settings.trashThreshold)
        option(Key.diskThreshold, SpaceAlertThresholds.diskOptions, &settings.diskThreshold)
        option(Key.restartDays, SpaceAlertThresholds.dayOptions, &settings.restartDays)
        option(Key.scanDays, SpaceAlertThresholds.dayOptions, &settings.scanReminderDays)
        return settings
    }

    /// Writes only what differs from `old`, so an untouched disk threshold keeps following the disk's size.
    func save(to defaults: UserDefaults?, changedFrom old: SpaceAlertSettings) {
        guard let defaults else { return }
        if isTrashEnabled != old.isTrashEnabled { defaults.set(isTrashEnabled, forKey: Key.trashEnabled) }
        if trashThreshold != old.trashThreshold { defaults.set(trashThreshold, forKey: Key.trashThreshold) }
        if isDiskEnabled != old.isDiskEnabled { defaults.set(isDiskEnabled, forKey: Key.diskEnabled) }
        if diskThreshold != old.diskThreshold { defaults.set(diskThreshold, forKey: Key.diskThreshold) }
        if isMemoryEnabled != old.isMemoryEnabled { defaults.set(isMemoryEnabled, forKey: Key.memoryEnabled) }
        if isRestartEnabled != old.isRestartEnabled { defaults.set(isRestartEnabled, forKey: Key.restartEnabled) }
        if restartDays != old.restartDays { defaults.set(restartDays, forKey: Key.restartDays) }
        if isScanReminderEnabled != old.isScanReminderEnabled { defaults.set(isScanReminderEnabled, forKey: Key.scanEnabled) }
        if scanReminderDays != old.scanReminderDays { defaults.set(scanReminderDays, forKey: Key.scanDays) }
    }

    func isEnabled(_ alert: SpaceAlert) -> Bool {
        switch alert {
        case .trash: isTrashEnabled
        case .lowDisk: isDiskEnabled
        case .memoryPressure: isMemoryEnabled
        case .restart: isRestartEnabled
        case .scanReminder: isScanReminderEnabled
        }
    }

    /// In the reading's unit: bytes, or seconds.
    func threshold(_ alert: SpaceAlert) -> Int64 {
        switch alert {
        case .trash: trashThreshold
        case .lowDisk: diskThreshold
        case .memoryPressure: SpaceAlertThresholds.memorySustained
        case .restart: restartDays * SpaceAlertThresholds.day
        case .scanReminder: scanReminderDays * SpaceAlertThresholds.day
        }
    }
}

/// How big the Trash is, read cheaply: allocated bytes of `~/.Trash` with the scanners' own walk.
enum TrashReading: Equatable, Sendable {
    case size(Int64)
    /// macOS refused to list the Trash: on recent macOS that needs Full Disk Access. Alerts stay silent rather than guess.
    case noAccess

    /// Lists the folder first, as the Full Disk Access check does, because a refused walk would look like an empty Trash.
    /// Only the user's own Trash on the startup disk; other disks keep theirs in `/Volumes/…/.Trashes`.
    static func read(home: URL = FileFacts.userHome) -> TrashReading {
        let trash = home.appending(path: ".Trash", directoryHint: .isDirectory)
        switch FullDiskAccess.probe([trash.path(percentEncoded: false)]) {
        case .notGranted: return .noAccess
        case .unknown: return .size(0)
        case .granted: return .size(FileSize.allocatedSize(of: trash))
        }
    }

    var size: Int64? {
        if case .size(let bytes) = self { bytes } else { nil }
    }
}
