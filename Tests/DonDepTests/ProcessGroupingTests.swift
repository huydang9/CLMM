import AppKit
import Darwin
import Foundation
import Testing
@testable import DonDep

private typealias App = ProcessGrouping.App
private typealias Process = ProcessGrouping.Process

private let megabyte: UInt64 = 1 << 20

struct ProcessGroupingTests {
    private let chrome = App(pid: 100, bundlePath: "/Applications/Google Chrome.app")
    private let slack = App(pid: 200, bundlePath: "/Applications/Slack.app")

    @Test func helpersAndXPCServicesCountWithTheirApp() {
        let frameworks = "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers"
        let processes = [
            Process(pid: 100, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", footprint: 300 * megabyte),
            Process(pid: 101, executablePath: "\(frameworks)/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)",
                    footprint: 500 * megabyte),
            Process(pid: 102, executablePath: "\(frameworks)/Google Chrome Helper (GPU).app/Contents/MacOS/Google Chrome Helper (GPU)",
                    footprint: 200 * megabyte),
            Process(pid: 103, executablePath: "/Applications/Google Chrome.app/Contents/XPCServices/Updater.xpc/Contents/MacOS/Updater",
                    footprint: 10 * megabyte),
            Process(pid: 200, executablePath: "/Applications/Slack.app/Contents/MacOS/Slack", footprint: 150 * megabyte),
            Process(pid: 201, executablePath: "/Applications/Slack.app/Contents/Frameworks/Slack Helper (Renderer).app/Contents/MacOS/Slack Helper (Renderer)",
                    footprint: 400 * megabyte),
        ]
        let totals = ProcessGrouping.totals(apps: [chrome, slack], processes: processes)
        #expect(totals[100] == .init(memory: 1_010 * megabyte, processCount: 4))
        #expect(totals[200] == .init(memory: 550 * megabyte, processCount: 2))
        #expect(totals.count == 2)
    }

    /// Simulator.app inside Xcode.app: its processes are its own while it runs, Xcode's when only Xcode runs.
    @Test func innermostRunningAppWins() {
        let xcode = App(pid: 10, bundlePath: "/Applications/Xcode.app")
        let simulator = App(pid: 20, bundlePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app")
        let processes = [
            Process(pid: 10, executablePath: "/Applications/Xcode.app/Contents/MacOS/Xcode", footprint: 1_000),
            Process(pid: 20, executablePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/MacOS/Simulator",
                    footprint: 100),
            Process(pid: 21, executablePath: "/Applications/Xcode.app/Contents/Developer/Applications/Simulator.app/Contents/XPCServices/Render.xpc/Contents/MacOS/Render",
                    footprint: 10),
            Process(pid: 11, executablePath: "/Applications/Xcode.app/Contents/SharedFrameworks/SourceKit.framework/sourcekit-lsp", footprint: 1),
        ]
        let both = ProcessGrouping.totals(apps: [xcode, simulator], processes: processes)
        #expect(both[10] == .init(memory: 1_001, processCount: 2))
        #expect(both[20] == .init(memory: 110, processCount: 2))

        let xcodeOnly = ProcessGrouping.totals(apps: [xcode], processes: processes.filter { $0.pid != 20 })
        #expect(xcodeOnly[10] == .init(memory: 1_011, processCount: 3))
    }

    @Test func sameNamedAppsInOtherFoldersStayApart() {
        let system = App(pid: 1, bundlePath: "/Applications/Notes.app")
        let mine = App(pid: 2, bundlePath: "/Users/me/Applications/Notes.app")
        let processes = [
            Process(pid: 1, executablePath: "/Applications/Notes.app/Contents/MacOS/Notes", footprint: 10),
            Process(pid: 2, executablePath: "/Users/me/Applications/Notes.app/Contents/MacOS/Notes", footprint: 20),
            Process(pid: 3, executablePath: "/Users/me/Applications/Notes.app/Contents/XPCServices/Sync.xpc/Contents/MacOS/Sync", footprint: 5),
            // A sibling whose name only starts the same.
            Process(pid: 4, executablePath: "/Applications/Notes.app Copy/Contents/MacOS/Notes", footprint: 1_000),
            Process(pid: 5, executablePath: "/Applications/Notes.application/helper", footprint: 1_000),
        ]
        let totals = ProcessGrouping.totals(apps: [system, mine], processes: processes)
        #expect(totals[1] == .init(memory: 10, processCount: 1))
        #expect(totals[2] == .init(memory: 25, processCount: 2))
    }

    @Test func processesOutsideEveryRunningAppAreLeftOut() {
        let processes = [
            Process(pid: 100, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", footprint: 300),
            Process(pid: 7, executablePath: "/usr/libexec/trustd", footprint: 1_000),
            Process(pid: 8, executablePath: "/opt/homebrew/bin/node", footprint: 1_000),
            // Slack quit but its helper lingers: no running app to count it with.
            Process(pid: 9, executablePath: "/Applications/Slack.app/Contents/Frameworks/Slack Helper.app/Contents/MacOS/Slack Helper", footprint: 1_000),
        ]
        let totals = ProcessGrouping.totals(apps: [chrome], processes: processes)
        #expect(totals == [100: .init(memory: 300, processCount: 1)])
    }

    @Test func unreadableProcessesAreSkipped() {
        let processes = [
            Process(pid: 100, executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome", footprint: 300),
            Process(pid: 101, executablePath: "/Applications/Google Chrome.app/Contents/Frameworks/Helper.app/Contents/MacOS/Helper", footprint: nil),
        ]
        #expect(ProcessGrouping.totals(apps: [chrome], processes: processes)[100] == .init(memory: 300, processCount: 1))
    }

    /// A main process counts with its app even when its executable sits outside the bundle (a launcher that execs).
    @Test func mainProcessCountsWithItsAppWherever() {
        let app = App(pid: 50, bundlePath: "/Applications/Wrapped.app")
        let processes = [Process(pid: 50, executablePath: "/usr/local/lib/wrapped/runtime", footprint: 42)]
        #expect(ProcessGrouping.totals(apps: [app], processes: processes)[50] == .init(memory: 42, processCount: 1))
    }

    /// The same bundle launched twice (`open -n`): each main process is its own, helpers go to the first instance.
    @Test func twoInstancesOfOneBundle() {
        let first = App(pid: 300, bundlePath: "/Applications/Foo.app")
        let second = App(pid: 310, bundlePath: "/Applications/Foo.app/")
        let processes = [
            Process(pid: 300, executablePath: "/Applications/Foo.app/Contents/MacOS/Foo", footprint: 10),
            Process(pid: 310, executablePath: "/Applications/Foo.app/Contents/MacOS/Foo", footprint: 20),
            Process(pid: 320, executablePath: "/Applications/Foo.app/Contents/MacOS/Foo Helper", footprint: 5),
        ]
        let totals = ProcessGrouping.totals(apps: [second, first], processes: processes)
        #expect(totals[300] == .init(memory: 15, processCount: 2))
        #expect(totals[310] == .init(memory: 20, processCount: 1))
    }

    @Test func appWithoutBundlePathKeepsOnlyItsMainProcess() {
        let app = App(pid: 60, bundlePath: "")
        let processes = [
            Process(pid: 60, executablePath: "/tmp/tool", footprint: 3),
            Process(pid: 61, executablePath: "/tmp/other", footprint: 4),
        ]
        #expect(ProcessGrouping.totals(apps: [app], processes: processes) == [60: .init(memory: 3, processCount: 1)])
    }
}

struct ProcessSamplingLiveTests {
    @Test func readsThisProcess() throws {
        let path = try #require(ProcessStats.executablePath(of: getpid()))
        #expect(path.hasPrefix("/"))
        #expect(ProcessStats.ownProcessIDs().contains(getpid()))
        // Launchd is root's; it is never listed among this user's processes.
        #expect(!ProcessStats.ownProcessIDs().contains(1))
    }

    @Test func resolvesSymbolicLinksLikeTheKernel() {
        #expect(ProcessStats.resolvedPath(URL(filePath: "/var")) == "/private/var")
    }

    /// `DONDEP_BENCHMARK=1 swift test --filter ProcessSamplingLiveTests` prints what one Performance sample costs: every
    /// process of this user read once, footprints for those inside a running app.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["DONDEP_BENCHMARK"] != nil))
    @MainActor func sampleCost() async {
        let pids = ProcessStats.ownProcessIDs()
        let runs = 20
        let clock = ContinuousClock()
        var apps: [AppUsage] = []
        let elapsed = await clock.measure {
            for _ in 0 ..< runs { apps = await ProcessStats.appsByMemory() }
        }
        let main = clock.measure { for _ in 0 ..< runs { _ = pids.compactMap { ProcessStats.footprint(of: $0) } } }
        let list = clock.measure { for _ in 0 ..< runs { _ = ProcessStats.ownProcessIDs() } }
        let paths = clock.measure { for _ in 0 ..< runs { _ = pids.compactMap { ProcessStats.executablePath(of: $0) } } }
        let workspace = clock.measure { for _ in 0 ..< runs { _ = NSWorkspace.shared.runningApplications.map { ($0.bundleURL, $0.activationPolicy) } } }
        print("ProcessStats parts: list \(list / runs), paths \(paths / runs), workspace \(workspace / runs)")
        print("ProcessStats: \(pids.count) own processes; appsByMemory \(elapsed / runs) per sample (\(apps.count) apps, "
            + "\(apps.map(\.processCount).reduce(0, +)) processes counted); footprint of every own process \(main / runs)")
    }
}

@MainActor
struct SystemMonitorWatchTests {
    @Test func samplesOnlyWhileWatched() async throws {
        let monitor = SystemMonitor(interval: .milliseconds(20))
        #expect(!monitor.isSampling)
        let first = Task { await monitor.watch() }
        let second = Task { await monitor.watch() }
        try await Task.sleep(for: .milliseconds(100))
        #expect(monitor.isSampling)
        #expect(!monitor.cpuHistory.isEmpty)

        first.cancel()
        await first.value
        #expect(monitor.isSampling)
        second.cancel()
        await second.value
        #expect(!monitor.isSampling)

        // Nothing is read after the last watcher left.
        let count = monitor.cpuHistory.count
        try await Task.sleep(for: .milliseconds(100))
        #expect(monitor.cpuHistory.count == count)
    }
}
