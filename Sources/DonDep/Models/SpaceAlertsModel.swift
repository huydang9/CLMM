import Foundation
import Observation

/// Checks the Trash, the free space, memory pressure, the time since the Mac started and the time since the last scan
/// now and then while CLMM runs (it stays in the menu bar), and alerts when one goes over its threshold, as far as
/// `AlertLimiter` allows. Free space is the startup disk's "available for important usage", which counts purgeable
/// space as free, as Finder does, so space macOS can clear by itself raises no alert. Alerts only open CLMM; nothing is
/// ever removed from here.
@MainActor @Observable
final class SpaceAlertsModel {
    /// Free space, memory and uptime are cheap to read; the Trash is walked at most every `trashInterval`.
    static let checkInterval: Duration = .seconds(60)
    static let trashInterval: TimeInterval = 600
    /// The first check waits for the launch to settle.
    static let firstCheckDelay: Duration = .seconds(20)
    private static let limitersKey = "SpaceAlertLimiters"
    /// When Smart Scan, Cleanup or the menu bar last finished a scan.
    static let lastScanKey = "LastScanDate"
    /// When CLMM first looked for a scan and found none, so a new install is reminded only after a whole period.
    static let scanBaselineKey = "ScanReminderStart"

    var settings: SpaceAlertSettings {
        didSet {
            guard settings != oldValue else { return }
            settings.save(to: defaults, changedFrom: oldValue)
            if settings.isTrashEnabled && !oldValue.isTrashEnabled { lastTrashCheck = nil }
            if SpaceAlert.allCases.contains(where: { settings.isEnabled($0) && !oldValue.isEnabled($0) }) {
                notifier?.requestPermission()
            }
        }
    }
    /// Nil until the Trash has been read.
    private(set) var trash: TrashReading?
    /// Nil until read, or while the startup disk can't be read.
    private(set) var diskAvailable: Int64?
    /// Nil until read, or while the kernel doesn't say.
    private(set) var memoryPressure: MemoryPressure?
    /// Seconds memory pressure has been high without a break; 0 while it is normal, nil while it can't be read.
    private(set) var memoryHighFor: Int64?
    /// Seconds since the Mac started; nil until read.
    private(set) var uptime: Int64?
    /// When the last scan finished, if CLMM has seen one.
    private(set) var lastScan: Date?
    /// Seconds since the last scan, or, before the first one, since CLMM first looked; nil until checked.
    private(set) var sinceScan: Int64?

    @ObservationIgnored private var limiters: [SpaceAlert: AlertLimiter] = [:]
    @ObservationIgnored private let defaults: UserDefaults?
    @ObservationIgnored private let notifier: AlertNotifying?
    @ObservationIgnored private var lastTrashCheck: Date?
    @ObservationIgnored private var isReadingTrash = false
    @ObservationIgnored private var memoryHighSince: Date?
    @ObservationIgnored private let scanBaseline: Date

    /// `defaults` nil keeps settings and limits in memory only (previews, tests); `notifier` nil never notifies.
    /// `monitors` starts the periodic check. `now` is when a Mac that was never scanned starts counting.
    init(defaults: UserDefaults? = .standard, notifier: AlertNotifying? = nil, volumeTotal: Int64 = SystemStats.disk().total,
         monitors: Bool = false, now: Date = .now) {
        self.defaults = defaults
        self.notifier = notifier
        settings = .load(from: defaults, volumeTotal: volumeTotal)
        limiters = Self.loadLimiters(from: defaults)
        lastScan = defaults?.object(forKey: Self.lastScanKey) as? Date
        if let saved = defaults?.object(forKey: Self.scanBaselineKey) as? Date {
            scanBaseline = saved
        } else {
            scanBaseline = now
            defaults?.set(now, forKey: Self.scanBaselineKey)
        }
        if monitors { startMonitoring() }
    }

    /// The reading behind an alert: the Trash's size or the free space in bytes; how long memory pressure has been
    /// high, the uptime or the time since the last scan in seconds.
    func reading(_ alert: SpaceAlert) -> Int64? {
        switch alert {
        case .trash: trash?.size
        case .lowDisk: diskAvailable
        case .memoryPressure: memoryHighFor
        case .restart: uptime
        case .scanReminder: sinceScan
        }
    }

    /// The reading while that alert is on and over its threshold, whether or not a notification was shown; the menu bar
    /// shows it for as long as it lasts.
    func activeReading(_ alert: SpaceAlert) -> Int64? {
        guard settings.isEnabled(alert), let reading = reading(alert),
              SpaceAlertRules.isOver(alert, reading: reading, threshold: settings.threshold(alert)) else { return nil }
        return reading
    }

    func record(trash reading: TrashReading, now: Date = .now) {
        if trash != reading { trash = reading }
        evaluate(.trash, now: now)
    }

    func record(diskAvailable available: Int64?, now: Date = .now) {
        if diskAvailable != available { diskAvailable = available }
        evaluate(.lowDisk, now: now)
    }

    /// High pressure counts from its first reading until a normal one; an unreadable level forgets it.
    func record(memoryPressure level: MemoryPressure?, now: Date = .now) {
        if memoryPressure != level { memoryPressure = level }
        if level?.isHigh == true {
            if memoryHighSince == nil { memoryHighSince = now }
        } else {
            memoryHighSince = nil
        }
        // A clock set back counts as just now.
        let highFor = level.map { _ in memoryHighSince.map { max(0, Int64(now.timeIntervalSince($0))) } ?? 0 }
        if memoryHighFor != highFor { memoryHighFor = highFor }
        evaluate(.memoryPressure, now: now)
    }

    func record(bootTime: Date?, now: Date = .now) {
        let seconds = bootTime.map { max(0, Int64(now.timeIntervalSince($0))) }
        if uptime != seconds { uptime = seconds }
        evaluate(.restart, now: now)
    }

    /// Called when a scan finishes, from Smart Scan, Cleanup or the menu bar. Saved, so a relaunch remembers it.
    func recordScan(at date: Date = .now) {
        lastScan = date
        defaults?.set(date, forKey: Self.lastScanKey)
        checkScanReminder(now: date)
    }

    func checkScanReminder(now: Date = .now) {
        let seconds = max(0, Int64(now.timeIntervalSince(lastScan ?? scanBaseline)))
        if sinceScan != seconds { sinceScan = seconds }
        evaluate(.scanReminder, now: now)
    }

    /// Reads the free space, memory pressure and uptime, and the Trash when it is due, off the main thread.
    func check(now: Date = .now) async {
        let disk = SystemStats.disk()
        record(diskAvailable: disk.total > 0 ? disk.available : nil, now: now)
        record(memoryPressure: MemoryPressure.read(), now: now)
        record(bootTime: BootTime.read(), now: now)
        checkScanReminder(now: now)

        let isDue = lastTrashCheck.map { now.timeIntervalSince($0) >= Self.trashInterval } ?? true
        guard settings.isTrashEnabled, isDue else { return }
        await readTrash(now: now)
    }

    /// Reads the Trash right away, whatever the interval: after the menu bar emptied it.
    func refreshTrash() async {
        await readTrash(now: .now)
    }

    private func readTrash(now: Date) async {
        guard !isReadingTrash else { return }
        isReadingTrash = true
        lastTrashCheck = now
        let reading = await Task.detached(priority: .utility) { TrashReading.read() }.value
        isReadingTrash = false
        record(trash: reading)
    }

    private func startMonitoring() {
        Task { [weak self] in
            try? await Task.sleep(for: Self.firstCheckDelay)
            while !Task.isCancelled {
                await self?.check()
                try? await Task.sleep(for: Self.checkInterval)
            }
        }
    }

    /// An unreadable reading stays silent and leaves the limiter as it was; so does a turned-off alert.
    private func evaluate(_ alert: SpaceAlert, now: Date) {
        guard settings.isEnabled(alert), let reading = reading(alert) else { return }
        var limiter = limiters[alert] ?? AlertLimiter()
        let threshold = settings.threshold(alert)
        let isOver = alert == .scanReminder
            ? SpaceAlertRules.scanReminderIsDue(sinceScan: reading, lastShown: limiter.lastShown, now: now, period: threshold)
            : SpaceAlertRules.isOver(alert, reading: reading, threshold: threshold)
        let shows = limiter.shouldAlert(isOver: isOver, now: now)
        if limiter != limiters[alert] {
            limiters[alert] = limiter
            saveLimiters()
        }
        guard shows else { return }
        let message = SpaceAlertRules.message(alert, reading: reading)
        notifier?.post(alert, title: message.title, body: message.body)
    }

    private static func loadLimiters(from defaults: UserDefaults?) -> [SpaceAlert: AlertLimiter] {
        guard let data = defaults?.data(forKey: limitersKey),
              let saved = try? JSONDecoder().decode([String: AlertLimiter].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: saved.compactMap { key, value in SpaceAlert(rawValue: key).map { ($0, value) } })
    }

    private func saveLimiters() {
        guard let defaults else { return }
        let byName = Dictionary(uniqueKeysWithValues: limiters.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(byName) { defaults.set(data, forKey: Self.limitersKey) }
    }

    #if DEBUG
    /// Preview launches only (`--alerts trash`, `disk`, `both`, `noaccess`, `memory`, `restart`, `scan` or `all`): sample
    /// readings. `memory` and `all` also turn the memory alert on, for this launch only. Preview launches have no
    /// notifier and save nothing, so no notification is shown.
    func applyPreview(_ variant: String) {
        let gigabyte = SpaceAlertThresholds.gigabyte, day = SpaceAlertThresholds.day
        (trash, diskAvailable) = (.size(640_000_000), 182 * gigabyte)
        (memoryPressure, memoryHighFor, uptime, sinceScan) = (.normal, 0, 2 * day, 3 * day)
        switch variant {
        case "trash": trash = .size(7_400_000_000)
        case "disk": diskAvailable = 6_200_000_000
        case "both": (trash, diskAvailable) = (.size(7_400_000_000), 6_200_000_000)
        case "noaccess": trash = .noAccess
        case "memory": (memoryPressure, memoryHighFor) = (.warning, 14 * 60)
        case "restart": uptime = 16 * day + 5 * 3_600
        case "scan": (lastScan, sinceScan) = (.now.addingTimeInterval(-19 * Double(day)), 19 * day)
        case "all":
            (trash, diskAvailable) = (.size(7_400_000_000), 6_200_000_000)
            (memoryPressure, memoryHighFor, uptime) = (.critical, 14 * 60, 16 * day + 5 * 3_600)
            (lastScan, sinceScan) = (.now.addingTimeInterval(-19 * Double(day)), 19 * day)
        default: break
        }
        if variant == "memory" || variant == "all" { settings.isMemoryEnabled = true }
    }
    #endif
}
