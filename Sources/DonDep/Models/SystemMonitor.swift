import Foundation
import Observation

/// CPU, memory and disk readings for the screens that show them live: the main window and the menu bar window. It
/// samples only while one of them is open (`watch()`), every `interval`; alerts don't depend on it, they read on their
/// own timer (`SpaceAlertsModel`).
@MainActor @Observable
final class SystemMonitor {
    private(set) var snapshot = SystemSnapshot()
    /// Recent CPU readings, oldest first, for the Performance chart.
    private(set) var cpuHistory: [Double] = []
    static let historyLength = 60
    @ObservationIgnored private var previousTicks: SystemStats.CPUTicks?
    @ObservationIgnored private let interval: Duration
    @ObservationIgnored private var lastRefresh: ContinuousClock.Instant?
    @ObservationIgnored private var watchers = 0
    @ObservationIgnored private var sampling: Task<Void, Never>?
    /// The last free-space reading, and the one under way off the main thread.
    @ObservationIgnored private var disk: DiskSpace?
    @ObservationIgnored private var diskReading: Task<Void, Never>?
    /// True while some screen is watching and readings are being taken.
    var isSampling: Bool { sampling != nil }

    init(interval: Duration = .seconds(2)) {
        self.interval = interval
        // One reading straight away, so the first frame of either window shows real numbers.
        refresh()
    }

    /// Keeps readings coming until the calling task is cancelled, e.g. a view's `.task`. Several screens may watch at
    /// once; sampling stops when the last one goes.
    func watch() async {
        watchers += 1
        if sampling == nil { startSampling() }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(3_600))
        }
        watchers -= 1
        if watchers == 0 {
            sampling?.cancel()
            sampling = nil
        }
    }

    private func startSampling() {
        // After a pause the chart's "last 2 minutes" would join readings across the gap, and the first CPU reading would
        // average the whole pause; start both again instead.
        if let lastRefresh, ContinuousClock.now - lastRefresh > interval * 2 {
            cpuHistory = []
            previousTicks = nil
            refresh()
        }
        sampling = Task { [weak self, interval] in
            while !Task.isCancelled {
                try? await Task.sleep(for: interval)
                guard let self, !Task.isCancelled else { return }
                self.refresh(disk: self.disk)
                self.readDiskInBackground()
            }
        }
    }

    #if DEBUG
    /// Preview launches: two minutes of plausible CPU readings, so the chart shows a full line from the first frame.
    func seedPreviewHistory() {
        cpuHistory = (0 ..< Self.historyLength).map { index in
            let t = Double(index)
            let base = 0.22 + 0.08 * sin(t / 6) + 0.05 * sin(t / 2.3)
            let spike = index >= 38 && index <= 43 ? 0.34 * sin(Double(index - 38) / 5 * .pi) : 0
            return min(max(base + spike, 0.04), 0.95)
        }
    }
    #endif

    /// Free space asks the purgeable-space service, which takes tens of milliseconds: while sampling it is read off the
    /// main thread, or every reading would stall the window for a few frames. CPU and memory don't wait for it; the
    /// next reading shows the new free space.
    private func readDiskInBackground() {
        guard diskReading == nil else { return }
        diskReading = Task { [weak self] in
            let reading = await Task.detached(priority: .utility) { DiskSpace.read() }.value
            guard let self else { return }
            self.disk = reading
            self.diskReading = nil
        }
    }

    /// `disk` is a reading already taken off the main thread; without one, the disk is read here.
    func refresh(disk: DiskSpace? = nil) {
        lastRefresh = .now
        var next = SystemSnapshot()
        let disk = disk ?? DiskSpace.read()
        self.disk = disk
        (next.diskTotal, next.diskAvailable, next.diskPurgeable) = (disk.total, disk.available, disk.purgeable)
        (next.memoryUsed, next.memoryTotal) = SystemStats.memory()
        // The first reading has nothing to compare with, so it is not a real CPU sample.
        var hasCPUSample = false
        if let ticks = SystemStats.cpuTicks() {
            if let previousTicks {
                next.cpuUsage = SystemStats.cpuUsage(from: previousTicks, to: ticks)
                hasCPUSample = true
            }
            previousTicks = ticks
        }
        if next != snapshot { snapshot = next }
        guard hasCPUSample else { return }
        cpuHistory.append(next.cpuUsage)
        if cpuHistory.count > Self.historyLength { cpuHistory.removeFirst(cpuHistory.count - Self.historyLength) }
    }
}
