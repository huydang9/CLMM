import Foundation
import Testing
@testable import DonDep

private let gigabyte = SpaceAlertThresholds.gigabyte
private let day = SpaceAlertThresholds.day

struct SpaceAlertThresholdTests {
    @Test func offersRoundSteps() {
        #expect(SpaceAlertThresholds.trashOptions == [1, 2, 5, 10, 20, 50].map { $0 * gigabyte })
        #expect(SpaceAlertThresholds.diskOptions == [5, 10, 20, 50, 100].map { $0 * gigabyte })
        #expect(SpaceAlertThresholds.defaultTrash == 2 * gigabyte)
    }

    @Test func diskDefaultIsTheOptionNearestATenth() {
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 245 * gigabyte) == 20 * gigabyte)  // 24.5 GB
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 494 * gigabyte) == 50 * gigabyte)  // 49.4 GB
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 994 * gigabyte) == 100 * gigabyte)
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 4_000 * gigabyte) == 100 * gigabyte)
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 10 * gigabyte) == 5 * gigabyte)
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 70 * gigabyte) == 5 * gigabyte)  // 7 GB: 5 is nearer than 10
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 150 * gigabyte) == 10 * gigabyte)  // 15 GB: a tie takes the smaller
        #expect(SpaceAlertThresholds.defaultDisk(volumeTotal: 0) == 10 * gigabyte)
    }

    @Test func savedValuesSnapToAnOption() {
        #expect(SpaceAlertThresholds.nearest(2_400_000_000, in: SpaceAlertThresholds.trashOptions) == 2 * gigabyte)
        #expect(SpaceAlertThresholds.nearest(-1, in: SpaceAlertThresholds.trashOptions) == gigabyte)
        #expect(SpaceAlertThresholds.nearest(1_000 * gigabyte, in: SpaceAlertThresholds.diskOptions) == 100 * gigabyte)
    }

    @Test func daysAreAWeekTwoWeeksOrAMonth() {
        #expect(SpaceAlertThresholds.dayOptions == [7, 14, 30])
        #expect(SpaceAlertThresholds.defaultDays == 14)
        #expect(SpaceAlertThresholds.nearest(10, in: SpaceAlertThresholds.dayOptions) == 7)
        #expect(SpaceAlertThresholds.nearest(90, in: SpaceAlertThresholds.dayOptions) == 30)
    }
}

struct SpaceAlertRuleTests {
    @Test func trashIsOverWhenLargerAndDiskWhenFreeSpaceIsLess() {
        #expect(SpaceAlertRules.isOver(.trash, reading: 2 * gigabyte + 1, threshold: 2 * gigabyte))
        #expect(!SpaceAlertRules.isOver(.trash, reading: 2 * gigabyte, threshold: 2 * gigabyte))
        #expect(SpaceAlertRules.isOver(.lowDisk, reading: 9 * gigabyte, threshold: 10 * gigabyte))
        #expect(!SpaceAlertRules.isOver(.lowDisk, reading: 10 * gigabyte, threshold: 10 * gigabyte))
    }

    @Test func alertsOpenTheModuleThatHelps() {
        #expect(SpaceAlert.trash.module == .cleanup)
        #expect(SpaceAlert.lowDisk.module == .smartScan)
        #expect(SpaceAlert.memoryPressure.module == .performance)
        #expect(SpaceAlert.restart.module == .performance)
        #expect(SpaceAlert.scanReminder.module == .smartScan)
    }

    @Test func messagesNameTheReading() {
        let trash = SpaceAlertRules.message(.trash, reading: 7_400_000_000)
        #expect(trash.title.contains(ByteFormat.string(7_400_000_000)))
        let disk = SpaceAlertRules.message(.lowDisk, reading: 6_200_000_000)
        #expect(disk.body.contains(ByteFormat.string(6_200_000_000)))
        #expect(SpaceAlertRules.message(.restart, reading: 16 * day + 3_600).title.contains("16"))
        #expect(SpaceAlertRules.message(.scanReminder, reading: 19 * day).title.contains("19"))
    }

    @Test func memoryIsOverOnceHighForFiveMinutes() {
        let sustained = SpaceAlertThresholds.memorySustained
        #expect(sustained == 300)
        #expect(!SpaceAlertRules.isOver(.memoryPressure, reading: 299, threshold: sustained))
        #expect(SpaceAlertRules.isOver(.memoryPressure, reading: 300, threshold: sustained))
    }

    @Test func uptimeAndTimeSinceAScanAreOverWhenLonger() {
        #expect(SpaceAlertRules.isOver(.restart, reading: 14 * day + 1, threshold: 14 * day))
        #expect(!SpaceAlertRules.isOver(.restart, reading: 14 * day, threshold: 14 * day))
        #expect(SpaceAlertRules.isOver(.scanReminder, reading: 8 * day, threshold: 7 * day))
        #expect(SpaceAlertRules.days(14 * day - 1) == 13)
        #expect(SpaceAlertRules.days(-5) == 0)
    }

    @Test func theScanReminderComesBackOncePerPeriod() {
        let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
        func due(sinceScan: Int64, shownDaysAgo: Double?) -> Bool {
            SpaceAlertRules.scanReminderIsDue(sinceScan: sinceScan, lastShown: shownDaysAgo.map { now.addingTimeInterval(-$0 * 86_400) },
                                              now: now, period: 14 * day)
        }
        #expect(!due(sinceScan: 13 * day, shownDaysAgo: nil))
        #expect(due(sinceScan: 15 * day, shownDaysAgo: nil))
        #expect(!due(sinceScan: 20 * day, shownDaysAgo: 5))
        #expect(due(sinceScan: 30 * day, shownDaysAgo: 15))
        // A reminder "in the future" means the clock went back: too soon.
        #expect(!due(sinceScan: 30 * day, shownDaysAgo: -20))
    }
}

struct AlertLimiterTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// Feeds (over?, seconds after start) readings to a fresh limiter and returns which ones alerted.
    private func alerts(_ readings: [(isOver: Bool, after: TimeInterval)]) -> [Bool] {
        var limiter = AlertLimiter()
        return readings.map { limiter.shouldAlert(isOver: $0.isOver, now: start.addingTimeInterval($0.after)) }
    }

    @Test func alertsOnceUntilTheReadingGoesBackUnder() {
        let day = 86_400.0
        // Still over days later: no second alert. Back under, then over again: a new one.
        #expect(alerts([(false, 0), (true, 0), (true, 3 * day), (false, 4 * day), (true, 5 * day)])
                == [false, true, false, false, true])
    }

    @Test func atMostOnceADayEvenWhenTheReadingCrossesAgain() {
        // Crossed again within the day, so it alerts once the day is up, if still over, and then not again.
        #expect(alerts([(true, 0), (false, 3_600), (true, 7_200), (true, 86_000), (true, 86_400), (true, 200_000)])
                == [true, false, false, false, true, false])
    }

    @Test func aClockSetBackDoesNotAlertAgain() {
        #expect(alerts([(true, 0), (false, 0), (true, -30 * 86_400)]) == [true, false, false])
    }
}

/// UserDefaults in their own suite, removed when the value goes away.
final class ScratchDefaults {
    let name = "DonDepTests-\(UUID().uuidString)"
    let defaults: UserDefaults

    init() { defaults = UserDefaults(suiteName: name)! }
    deinit { defaults.removePersistentDomain(forName: name) }
}

struct SpaceAlertSettingsTests {
    @Test func defaultsAreOnAtTwoGigabytesAndATenthOfTheDisk() {
        let scratch = ScratchDefaults()
        let settings = SpaceAlertSettings.load(from: scratch.defaults, volumeTotal: 494 * gigabyte)
        #expect(settings.isTrashEnabled && settings.isDiskEnabled)
        #expect(settings.trashThreshold == 2 * gigabyte)
        #expect(settings.diskThreshold == 50 * gigabyte)
    }

    @Test func savesOnlyWhatChanged() {
        let scratch = ScratchDefaults()
        let old = SpaceAlertSettings.load(from: scratch.defaults, volumeTotal: 494 * gigabyte)
        var new = old
        new.isTrashEnabled = false
        new.trashThreshold = 10 * gigabyte
        new.save(to: scratch.defaults, changedFrom: old)

        let reloaded = SpaceAlertSettings.load(from: scratch.defaults, volumeTotal: 994 * gigabyte)
        #expect(!reloaded.isTrashEnabled && reloaded.isDiskEnabled)
        #expect(reloaded.trashThreshold == 10 * gigabyte)
        // Never chosen, so it still follows the disk's size.
        #expect(reloaded.diskThreshold == 100 * gigabyte)
    }

    @Test func memoryStartsOffAndTheRemindersOnAtTwoWeeks() {
        let settings = SpaceAlertSettings.load(from: ScratchDefaults().defaults, volumeTotal: 494 * gigabyte)
        #expect(!settings.isMemoryEnabled)
        #expect(settings.isRestartEnabled && settings.restartDays == 14)
        #expect(settings.isScanReminderEnabled && settings.scanReminderDays == 14)
        #expect(settings.threshold(.restart) == 14 * day)
        #expect(settings.threshold(.memoryPressure) == SpaceAlertThresholds.memorySustained)
    }

    @Test func savesTheNewAlertsAndSnapsDaysToAnOption() {
        let scratch = ScratchDefaults()
        let old = SpaceAlertSettings.load(from: scratch.defaults, volumeTotal: 494 * gigabyte)
        var new = old
        new.isMemoryEnabled = true
        new.restartDays = 30
        new.isScanReminderEnabled = false
        new.save(to: scratch.defaults, changedFrom: old)
        scratch.defaults.set(9, forKey: "ScanReminderDays")

        let reloaded = SpaceAlertSettings.load(from: scratch.defaults, volumeTotal: 494 * gigabyte)
        #expect(reloaded.isMemoryEnabled && reloaded.restartDays == 30 && !reloaded.isScanReminderEnabled)
        #expect(reloaded.scanReminderDays == 7)
    }
}

@MainActor
private final class RecordingNotifier: AlertNotifying {
    var posted: [(alert: SpaceAlert, title: String)] = []
    var permissionRequests = 0

    func requestPermission() { permissionRequests += 1 }
    func post(_ alert: SpaceAlert, title: String, body: String) { posted.append((alert, title)) }
}

@MainActor
struct SpaceAlertsModelTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test func notifiesOnceForATrashOverItsThreshold() {
        let notifier = RecordingNotifier()
        let model = SpaceAlertsModel(defaults: nil, notifier: notifier, volumeTotal: 494 * gigabyte)
        model.record(trash: .size(1 * gigabyte), now: start)
        #expect(notifier.posted.isEmpty && model.activeReading(.trash) == nil)

        model.record(trash: .size(3 * gigabyte), now: start.addingTimeInterval(600))
        model.record(trash: .size(4 * gigabyte), now: start.addingTimeInterval(1_200))
        #expect(notifier.posted.map(\.alert) == [.trash])
        #expect(model.activeReading(.trash) == 4 * gigabyte)
    }

    @Test func staysSilentWhenTheTrashCannotBeRead() {
        let notifier = RecordingNotifier()
        let model = SpaceAlertsModel(defaults: nil, notifier: notifier, volumeTotal: 494 * gigabyte)
        model.record(trash: .noAccess, now: start)
        #expect(notifier.posted.isEmpty && model.activeReading(.trash) == nil)
    }

    @Test func notifiesForLowDiskOnlyWhileTheAlertIsOn() {
        let notifier = RecordingNotifier()
        let model = SpaceAlertsModel(defaults: nil, notifier: notifier, volumeTotal: 494 * gigabyte)
        model.settings.isDiskEnabled = false
        model.record(diskAvailable: 6 * gigabyte, now: start)
        #expect(notifier.posted.isEmpty && model.activeReading(.lowDisk) == nil)

        model.settings.isDiskEnabled = true
        #expect(notifier.permissionRequests == 1)
        model.record(diskAvailable: 6 * gigabyte, now: start.addingTimeInterval(60))
        model.record(diskAvailable: nil, now: start.addingTimeInterval(120))
        #expect(notifier.posted.map(\.alert) == [.lowDisk])
        #expect(model.activeReading(.lowDisk) == nil)
    }

    @Test func limitsSurviveARelaunch() {
        let scratch = ScratchDefaults()
        let first = RecordingNotifier()
        SpaceAlertsModel(defaults: scratch.defaults, notifier: first, volumeTotal: 494 * gigabyte)
            .record(diskAvailable: 6 * gigabyte, now: start)
        #expect(first.posted.count == 1)

        let second = RecordingNotifier()
        SpaceAlertsModel(defaults: scratch.defaults, notifier: second, volumeTotal: 494 * gigabyte)
            .record(diskAvailable: 5 * gigabyte, now: start.addingTimeInterval(2 * 86_400))
        #expect(second.posted.isEmpty)
    }
}

@MainActor
struct AssistantAlertTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    private func at(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func memoryAlertsOnlyWhenOnAndHighForFiveMinutesStraight() {
        let notifier = RecordingNotifier()
        let model = SpaceAlertsModel(defaults: nil, notifier: notifier, volumeTotal: 494 * gigabyte, now: start)
        model.record(memoryPressure: .warning, now: at(0))
        model.record(memoryPressure: .critical, now: at(400))
        #expect(notifier.posted.isEmpty && model.activeReading(.memoryPressure) == nil)  // off by default

        model.settings.isMemoryEnabled = true
        #expect(notifier.permissionRequests == 1)
        model.record(memoryPressure: .normal, now: at(500))
        model.record(memoryPressure: .warning, now: at(600))
        model.record(memoryPressure: .warning, now: at(840))
        #expect(notifier.posted.isEmpty)
        model.record(memoryPressure: .warning, now: at(900))
        #expect(notifier.posted.map(\.alert) == [.memoryPressure])
        #expect(model.activeReading(.memoryPressure) == 300)

        // Still high: no second alert. It recovers, and a day later is high again for long enough: a new one.
        model.record(memoryPressure: .critical, now: at(3_600))
        model.record(memoryPressure: .normal, now: at(7_200))
        #expect(model.activeReading(.memoryPressure) == nil && model.memoryHighFor == 0)
        model.record(memoryPressure: .warning, now: at(90_000))
        model.record(memoryPressure: .warning, now: at(90_300))
        #expect(notifier.posted.count == 2)
    }

    @Test func anUnreadablePressureLevelStaysSilent() {
        let notifier = RecordingNotifier()
        let model = SpaceAlertsModel(defaults: nil, notifier: notifier, volumeTotal: 494 * gigabyte, now: start)
        model.settings.isMemoryEnabled = true
        model.record(memoryPressure: .warning, now: at(0))
        model.record(memoryPressure: nil, now: at(200))
        model.record(memoryPressure: .warning, now: at(400))
        #expect(notifier.posted.isEmpty && model.memoryHighFor == 0)
    }

    @Test func restartReminderOncePerCrossing() {
        let notifier = RecordingNotifier()
        let model = SpaceAlertsModel(defaults: nil, notifier: notifier, volumeTotal: 494 * gigabyte, now: start)
        let booted = at(-15 * 86_400)
        model.record(bootTime: booted, now: at(0))
        #expect(notifier.posted.map(\.alert) == [.restart])
        #expect(model.activeReading(.restart) == 15 * day)
        model.record(bootTime: booted, now: at(3 * 86_400))
        #expect(notifier.posted.count == 1)

        // Restarted: under the threshold again, so the next crossing reminds again.
        let rebooted = at(4 * 86_400)
        model.record(bootTime: rebooted, now: at(4 * 86_400 + 600))
        #expect(model.activeReading(.restart) == nil)
        model.record(bootTime: rebooted, now: at(19 * 86_400))
        #expect(notifier.posted.count == 2)

        model.settings.isRestartEnabled = false
        #expect(model.activeReading(.restart) == nil)
    }

    @Test func scanReminderAtMostOncePerPeriodUntilAScan() {
        let notifier = RecordingNotifier()
        let model = SpaceAlertsModel(defaults: nil, notifier: notifier, volumeTotal: 494 * gigabyte, now: start)
        model.checkScanReminder(now: at(13 * 86_400))
        #expect(notifier.posted.isEmpty && model.activeReading(.scanReminder) == nil)
        // Never scanned: counted from when CLMM first looked.
        model.checkScanReminder(now: at(15 * 86_400))
        model.checkScanReminder(now: at(20 * 86_400))
        #expect(notifier.posted.map(\.alert) == [.scanReminder])
        #expect(model.activeReading(.scanReminder) == 20 * day)
        model.checkScanReminder(now: at(29 * 86_400 - 60))
        #expect(notifier.posted.count == 1)
        model.checkScanReminder(now: at(30 * 86_400))
        #expect(notifier.posted.count == 2)

        model.recordScan(at: at(31 * 86_400))
        #expect(model.activeReading(.scanReminder) == nil && model.lastScan == at(31 * 86_400))
        model.checkScanReminder(now: at(44 * 86_400))
        #expect(notifier.posted.count == 2)
        model.checkScanReminder(now: at(46 * 86_400))
        #expect(notifier.posted.count == 3)
    }

    @Test func theLastScanAndTheStartSurviveARelaunch() {
        let scratch = ScratchDefaults()
        _ = SpaceAlertsModel(defaults: scratch.defaults, volumeTotal: 494 * gigabyte, now: start)
        let second = RecordingNotifier()
        let relaunched = SpaceAlertsModel(defaults: scratch.defaults, notifier: second, volumeTotal: 494 * gigabyte, now: at(10 * 86_400))
        relaunched.checkScanReminder(now: at(15 * 86_400))
        #expect(second.posted.map(\.alert) == [.scanReminder])

        relaunched.recordScan(at: at(16 * 86_400))
        let third = SpaceAlertsModel(defaults: scratch.defaults, volumeTotal: 494 * gigabyte)
        #expect(third.lastScan == at(16 * 86_400))
    }

    @Test func theKernelGivesABootTimeAndAPressureLevel() {
        #expect(BootTime.read().map { $0 < .now && $0 > Date(timeIntervalSince1970: 0) } == true)
        #expect(MemoryPressure.read() != nil)
    }
}

struct TrashReadingTests {
    @Test func measuresTheTrashOrReportsNoTrash() throws {
        let home = try TemporaryDirectory()
        #expect(TrashReading.read(home: home.url) == .size(0))
        try home.write(bytes: 100_000, to: ".Trash/old.zip")
        let size = try #require(TrashReading.read(home: home.url).size)
        #expect(size >= 100_000)
    }
}
