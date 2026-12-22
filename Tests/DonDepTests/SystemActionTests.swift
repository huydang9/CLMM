import Foundation
import Testing
@testable import DonDep

/// Answers each command with sample output, by its arguments, and records every call. Nothing real ever runs.
final class FakeTools: @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: CommandRunner.Result] = [:]
    private var recorded: [[String]] = []

    func answer(_ arguments: [String], status: Int32 = 0, output: String = "", error: String = "") {
        lock.withLock { answers[arguments.joined(separator: " ")] = CommandRunner.Result(status: status, output: output, error: error) }
    }

    /// The executable followed by its arguments, for every call so far.
    var calls: [[String]] { lock.withLock { recorded } }

    func called(_ arguments: [String]) -> Bool { calls.contains { Array($0.dropFirst()) == arguments } }

    var runner: CommandRunner.Runner {
        { [self] executable, arguments, _ in
            lock.withLock {
                recorded.append([executable] + arguments)
                return answers[arguments.joined(separator: " ")]
            }
        }
    }
}

private let freeRuntime = "1F2E3D4C-5B6A-4798-8A9B-0C1D2E3F4A5B"
private let usedRuntime = "5DC18CA6-ED41-41FF-82AA-74EEC1E3FDF7"
private let goneDevice = "0F31B136-4CBA-43EA-9124-ED49A37317C5"

private let devicesJSON = """
{
  "devices" : {
    "com.apple.CoreSimulator.SimRuntime.iOS-26-5" : [
      { "udid" : "437F4C7A-5D3E-4746-9F56-C5AD4FD76C93", "isAvailable" : true, "state" : "Shutdown", "name" : "iPhone Air" },
      { "udid" : "not-a-uuid; rm -rf ~", "isAvailable" : false, "name" : "Bad" }
    ],
    "com.apple.CoreSimulator.SimRuntime.iOS-16-4" : [
      { "udid" : "\(goneDevice)", "isAvailable" : false, "availabilityError" : "runtime profile not found", "name" : "iPhone 14" }
    ],
    "com.apple.CoreSimulator.SimRuntime.iOS-18-6" : [
      { "udid" : "9635B805-6DCA-49A4-ABA1-DEAC716E643C", "name" : "No availability field" }
    ]
  }
}
"""

private let runtimesJSON = """
{
  "\(usedRuntime)" : {
    "build" : "23F77", "deletable" : true, "identifier" : "\(usedRuntime)",
    "runtimeBundlePath" : "/Library/Developer/CoreSimulator/Volumes/iOS_23F77/Library/Developer/CoreSimulator/Profiles/Runtimes/iOS 26.5.simruntime",
    "runtimeIdentifier" : "com.apple.CoreSimulator.SimRuntime.iOS-26-5", "sizeBytes" : 8494282293, "state" : "Ready", "version" : "26.5"
  },
  "\(freeRuntime)" : {
    "build" : "22G86", "deletable" : true, "identifier" : "\(freeRuntime)",
    "runtimeIdentifier" : "com.apple.CoreSimulator.SimRuntime.watchOS-11-5", "sizeBytes" : 7480000000, "version" : "11.5"
  },
  "9A8B7C6D-5E4F-4A3B-9C2D-1E0F9A8B7C6D" : {
    "identifier" : "9A8B7C6D-5E4F-4A3B-9C2D-000000000000", "runtimeIdentifier" : "com.apple.CoreSimulator.SimRuntime.iOS-17-0",
    "sizeBytes" : 1, "deletable" : true
  },
  "--all" : { "identifier" : "--all", "runtimeIdentifier" : "com.apple.CoreSimulator.SimRuntime.iOS-17-0", "sizeBytes" : 1 },
  "7B7B7B7B-1111-4222-8333-444444444444" : {
    "identifier" : "7B7B7B7B-1111-4222-8333-444444444444", "runtimeIdentifier" : "com.example.NotARuntime", "sizeBytes" : 1
  }
}
"""

struct SimulatorReportTests {
    private let developer = "/Applications/Xcode.app/Contents/Developer"

    /// Xcode selected and set up, with simulators on disk, answering like `simctl`.
    private func tools(firstLaunch: Int32 = 0) -> FakeTools {
        let tools = FakeTools()
        tools.answer(["-p"], output: developer + "\n")
        tools.answer(["-checkFirstLaunchStatus"], status: firstLaunch)
        tools.answer(["simctl", "list", "-j", "devices"], output: devicesJSON)
        tools.answer(["simctl", "runtime", "list", "-j"], output: runtimesJSON)
        tools.answer(["simctl", "delete", "unavailable"])
        tools.answer(["simctl", "runtime", "delete", freeRuntime])
        return tools
    }

    private func report(_ tools: FakeTools, home: URL = URL(filePath: "/nonexistent-home"), folders: Bool = true) -> SimulatorReport {
        SimulatorReport(home: home, runner: tools.runner, isExecutable: { _ in true }, folderExists: { _ in folders })
    }

    @Test func parsesDevicesAndKeepsOnlyUUIDs() throws {
        let devices = try #require(SimulatorReport.parseDevices(devicesJSON))
        #expect(devices.map(\.udid) == [goneDevice, "437F4C7A-5D3E-4746-9F56-C5AD4FD76C93", "9635B805-6DCA-49A4-ABA1-DEAC716E643C"])
        #expect(devices.filter { !$0.isAvailable }.map(\.name) == ["iPhone 14"])
        // Not saying whether it can run is not the same as saying it can't.
        #expect(devices.last?.isAvailable == true)
        #expect(SimulatorReport.parseDevices("Install Started\n{}") == nil)
        #expect(SimulatorReport.parseDevices("{\"devices\": []}") == nil)
    }

    @Test func parsesRuntimesAndCountsTheSimulatorsUsingThem() throws {
        let runtimes = try #require(SimulatorReport.parseRuntimes(runtimesJSON))
        #expect(runtimes.map(\.identifier) == [freeRuntime, usedRuntime])
        let ios = try #require(runtimes.last)
        #expect(ios.name == "iOS 26.5")
        #expect(ios.version == "26.5")
        #expect(ios.build == "23F77")
        #expect(ios.size == 8_494_282_293)
        #expect(ios.isDeletable)
        // Without a bundle path, the name comes from the runtime identifier.
        #expect(runtimes.first?.name == "watchOS 11.5")

        let counted = SimulatorReport.counting(try #require(SimulatorReport.parseDevices(devicesJSON)), in: runtimes)
        #expect(counted.map(\.devices) == [0, 1])
        #expect(SimulatorReport.parseRuntimes("[]") == nil)
    }

    @Test func acceptsOnlyTheUUIDForm() {
        #expect(SimulatorReport.isUUID(freeRuntime))
        #expect(SimulatorReport.isUUID(freeRuntime.lowercased()))
        for bad in ["", "--all", "unavailable", freeRuntime + " ", freeRuntime + ";ls", "1F2E3D4C5B6A479880A9B0C1D2E3F4A5B",
                    "1F2E3D4C-5B6A-4798-8A9B-0C1D2E3F4A5G", "../" + freeRuntime] {
            #expect(!SimulatorReport.isUUID(bad), "\(bad)")
        }
    }

    @Test func asksSimctlOnlyWhenXcodeIsSelectedAndSetUp() {
        // Only the command line tools: no simctl, so xcrun is never asked (it would offer to install them).
        let tools = tools()
        let commandLineTools = SimulatorReport(runner: tools.runner, isExecutable: { !$0.hasPrefix("/Library/Developer/CommandLineTools") },
                                               folderExists: { _ in true })
        tools.answer(["-p"], output: "/Library/Developer/CommandLineTools\n")
        #expect(commandLineTools.list() == nil)
        #expect(!tools.calls.contains { $0.first == SimulatorReport.xcrun })

        // Xcode still has components to install: simctl would install them, so it isn't asked.
        let firstLaunch = self.tools(firstLaunch: 1)
        #expect(report(firstLaunch).list() == nil)
        #expect(!firstLaunch.calls.contains { $0.first == SimulatorReport.xcrun })

        // No simulators or runtimes on disk: nothing is asked at all.
        let unused = self.tools()
        #expect(report(unused, folders: false).list() == nil)
        #expect(unused.calls.isEmpty)

        let none = FakeTools()
        none.answer(["-p"], status: 2)
        #expect(report(none).developerDirectory() == nil)
        let relative = FakeTools()
        relative.answer(["-p"], output: "Xcode.app\n")
        #expect(report(relative).developerDirectory() == nil)

        let ready = self.tools()
        #expect(report(ready).developerDirectory() == developer)
        #expect(ready.calls.first == [SimulatorReport.xcodeSelect, "-p"])
        #expect(ready.calls.last == [developer + "/usr/bin/xcodebuild", "-checkFirstLaunchStatus"])
    }

    @Test func reportsUnavailableSimulatorsWithTheirSizeAndTheRuntimes() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 300_000, to: "\(SimulatorReport.devicesFolder)/\(goneDevice)/data/app.bin")
        try home.write(bytes: 900_000, to: "\(SimulatorReport.devicesFolder)/437F4C7A-5D3E-4746-9F56-C5AD4FD76C93/data/app.bin")
        let reports = report(tools(), home: home.url).reports()
        #expect(reports.map(\.kind) == [.simulators, .simulatorRuntimes])

        let simulators = try #require(reports.first)
        #expect(simulators.unavailableSimulators == 1)
        // Only the unavailable simulator's folder counts.
        #expect((simulators.size ?? 0) >= 300_000 && (simulators.size ?? 0) < 900_000)
        #expect(simulators.detail == "1 simulators can no longer run")
        #expect(simulators.help.hasPrefix("iPhone 14\n"))

        let runtimes = try #require(reports.last)
        #expect(runtimes.runtimes.map(\.name) == ["iOS 26.5", "watchOS 11.5"])
        #expect(runtimes.size == Int64(8_494_282_293 + 7_480_000_000))
        #expect(runtimes.tool == SimulatorReport.xcrun)
    }

    @Test func deletesUnavailableSimulatorsOnlyWhileXcodeAndSimulatorAreClosed() {
        for app in ["com.apple.dt.xcode", "com.apple.iphonesimulator"] {
            let tools = tools()
            #expect(report(tools).deleteUnavailable(runningBundleIDs: [app]) == .refused("Quit Xcode and Simulator first."))
            #expect(!tools.called(["simctl", "delete", "unavailable"]))
        }
        let tools = tools()
        #expect(report(tools).deleteUnavailable(runningBundleIDs: ["com.vendor.app"]) == .done)
        #expect(tools.calls.last == [SimulatorReport.xcrun, "simctl", "delete", "unavailable"])

        let failing = self.tools()
        failing.answer(["simctl", "delete", "unavailable"], status: 1, error: "Unable to delete")
        #expect(report(failing).deleteUnavailable(runningBundleIDs: []) == .failed)
    }

    @Test func deletesOneRuntimeNoSimulatorUses() {
        let tools = tools()
        #expect(report(tools).deleteRuntime(freeRuntime, runningBundleIDs: []) == .done)
        #expect(tools.calls.last == [SimulatorReport.xcrun, "simctl", "runtime", "delete", freeRuntime])

        // iPhone Air still runs on iOS 26.5.
        let used = self.tools()
        #expect(report(used).deleteRuntime(usedRuntime, runningBundleIDs: []) == .refused(SimulatorReport.inUseNote))
        #expect(!used.calls.contains { $0.contains("delete") })

        let gone = self.tools()
        #expect(report(gone).deleteRuntime("ABCDEFAB-1111-4222-8333-444444444444", runningBundleIDs: []) == .refused("It is no longer installed."))

        // Never passed on unless it is a UUID; nothing runs at all.
        let injected = self.tools()
        #expect(report(injected).deleteRuntime("--all", runningBundleIDs: []) == .refused("This runtime can't be named safely."))
        #expect(injected.calls.isEmpty)

        let running = self.tools()
        #expect(report(running).deleteRuntime(freeRuntime, runningBundleIDs: ["com.apple.dt.xcode"]) == .refused("Quit Xcode and Simulator first."))
        #expect(!running.calls.contains { $0.contains("delete") })
    }

    @Test func refusesARuntimeSimctlCallsUndeletable() {
        let tools = tools()
        tools.answer(["simctl", "runtime", "list", "-j"], output: runtimesJSON.replacingOccurrences(of: "\"deletable\" : true, \"identifier\" : \"\(freeRuntime)\"",
                                                                                                    with: "\"deletable\" : false, \"identifier\" : \"\(freeRuntime)\""))
        #expect(report(tools).deleteRuntime(freeRuntime, runningBundleIDs: []) == .refused("macOS doesn't let this runtime be deleted."))
        #expect(!tools.called(["simctl", "runtime", "delete", freeRuntime]))
    }

    @Test func listsSimulatorsWithAppsAndData() throws {
        let home = try TemporaryDirectory()
        let air = "437F4C7A-5D3E-4746-9F56-C5AD4FD76C93", fresh = "9635B805-6DCA-49A4-ABA1-DEAC716E643C"
        try home.write(bytes: 150_000_000, to: "\(SimulatorReport.devicesFolder)/\(air)/data/app.bin")
        try home.write(bytes: 2_000_000, to: "\(SimulatorReport.devicesFolder)/\(fresh)/data/app.bin")
        let tools = tools()
        tools.answer(["simctl", "list", "-j", "devices"], output: devicesJSON.replacingOccurrences(
            of: "\"state\" : \"Shutdown\", \"name\" : \"iPhone Air\"",
            with: "\"state\" : \"Shutdown\", \"lastBootedAt\" : \"2026-11-02T09:30:00Z\", \"name\" : \"iPhone Air\""))
        let listing = try #require(report(tools, home: home.url).list())
        // Both that can run, largest first; the unavailable one is listed elsewhere.
        #expect(listing.simulators.map(\.udid) == [air, fresh])
        let first = try #require(listing.simulators.first)
        #expect(first.system == "iOS 26.5" && first.isShutDown && first.size >= 150_000_000)
        #expect(first.lastBooted == (try Date("2026-11-02T09:30:00Z", strategy: .iso8601)))
        // Only the one holding more than a fresh simulator's worth is reported.
        let devices = try #require(report(tools, home: home.url).reports().first { $0.kind == .simulatorDevices })
        #expect(devices.simulators.map(\.udid) == [air])
        #expect(SimulatorReport.system(of: "com.apple.CoreSimulator.SimRuntime.watchOS-11-5") == "watchOS 11.5")
    }

    @Test func erasesOrDeletesOneShutDownSimulator() {
        let air = "437F4C7A-5D3E-4746-9F56-C5AD4FD76C93"
        for action in [SimulatorReport.DeviceAction.erase, .delete] {
            let tools = tools()
            tools.answer(["simctl", action.verb, air])
            #expect(report(tools).perform(action, on: air, runningBundleIDs: []) == .done)
            #expect(tools.calls.last == [SimulatorReport.xcrun, "simctl", action.verb, air])
        }

        let booted = tools()
        booted.answer(["simctl", "list", "-j", "devices"], output: devicesJSON.replacingOccurrences(of: "\"state\" : \"Shutdown\"", with: "\"state\" : \"Booted\""))
        #expect(report(booted).perform(.erase, on: air, runningBundleIDs: []) == .refused("It is running. Shut it down first."))
        #expect(!booted.calls.contains { $0.contains("erase") })

        // An unavailable one, one that's gone, or anything that isn't a UUID: never passed on.
        let unavailable = tools()
        #expect(report(unavailable).perform(.delete, on: goneDevice, runningBundleIDs: []) == .refused("It no longer exists."))
        let injected = tools()
        #expect(report(injected).perform(.delete, on: "all", runningBundleIDs: []) == .refused("This simulator can't be named safely."))
        #expect(injected.calls.isEmpty)

        let running = tools()
        #expect(report(running).perform(.erase, on: air, runningBundleIDs: ["com.apple.iphonesimulator"]) == .refused("Quit Xcode and Simulator first."))
        #expect(!running.calls.contains { $0.contains("erase") })
    }
}

struct SnapshotThinningTests {
    private let gib: Int64 = 1 << 30

    private func tools(before: [String], running: Bool = false) -> FakeTools {
        let tools = FakeTools()
        tools.answer(["listlocalsnapshotdates", "/"], output: "Snapshot dates for disk /:\n" + before.joined(separator: "\n") + "\n")
        tools.answer(["status"], output: "Backup session status:\n{\n    ClientID = \"com.apple.backupd\";\n    Running = \(running ? 1 : 0);\n}\n")
        return tools
    }

    @Test func asksForThePurgeableSpaceWithinSensibleBounds() {
        #expect(SnapshotReport.requestedBytes(.init(total: 500 * gib, available: 40 * gib, availableForImportantUsage: 54 * gib)) == 14 * gib)
        #expect(SnapshotReport.requestedBytes(.init(total: 500 * gib, available: 40 * gib, availableForImportantUsage: 40 * gib)) == gib)
        #expect(SnapshotReport.requestedBytes(.init(total: 500 * gib, available: 60 * gib, availableForImportantUsage: 40 * gib)) == gib)
        #expect(SnapshotReport.requestedBytes(.init(total: 10 * gib, available: 0, availableForImportantUsage: 90 * gib)) == 10 * gib)
        #expect(SnapshotReport.requestedBytes(nil) == gib)
    }

    @Test func thinsAtUrgencyThreeAndCountsWhatWent() {
        let before = ["2026-10-20-211200", "2026-10-21-091500", "2026-10-22-101500"]
        let tools = tools(before: before)
        let disk = OSAllocatedUnfairLockBox(SnapshotReport.Capacity(total: 500 * gib, available: 40 * gib, availableForImportantUsage: 54 * gib))
        tools.answer(["thinlocalsnapshots", "/", String(14 * gib), "3"], output: "Thinned local snapshots:\n2026-10-20-211200\n2026-10-21-091500\n")
        let runner: CommandRunner.Runner = { executable, arguments, timeout in
            let result = tools.runner(executable, arguments, timeout)
            if arguments.first == "thinlocalsnapshots" {
                // What the disk and the list look like once Time Machine is done.
                disk.value = .init(total: 500 * gib, available: 49 * gib, availableForImportantUsage: 54 * gib)
                tools.answer(["listlocalsnapshotdates", "/"], output: "Snapshot dates for disk /:\n2026-10-22-101500\n")
            }
            return result
        }
        let outcome = SnapshotReport.thin(bytes: 14 * gib, runner: runner, capacity: { disk.value })
        #expect(outcome == .thinned(removed: 2, remaining: 1, freed: 9 * gib))
        #expect(tools.calls.contains([SnapshotReport.tmutil, "thinlocalsnapshots", "/", String(14 * gib), "3"]))
        #expect(JunkModel.message(for: outcome).hasPrefix("Time Machine removed 2 local snapshots; 1 left."))
    }

    @Test func clampsTheRequest() {
        let tools = tools(before: ["2026-10-20-211200"])
        let disk = SnapshotReport.Capacity(total: 100 * gib, available: 10 * gib, availableForImportantUsage: 10 * gib)
        _ = SnapshotReport.thin(bytes: -5, runner: tools.runner, capacity: { disk })
        _ = SnapshotReport.thin(bytes: 900 * gib, runner: tools.runner, capacity: { disk })
        let amounts = tools.calls.filter { $0.dropFirst().first == "thinlocalsnapshots" }.map { $0[3] }
        #expect(amounts == [String(gib), String(100 * gib)])
    }

    @Test func waitsForABackupAndNeverAsksForAnAdministrator() {
        let backingUp = tools(before: ["2026-10-20-211200"], running: true)
        #expect(SnapshotReport.thin(bytes: gib, runner: backingUp.runner, capacity: { nil })
            == .refused("A Time Machine backup is running. Try again when it's done."))
        #expect(!backingUp.calls.contains { $0.dropFirst().first == "thinlocalsnapshots" })

        let refused = tools(before: ["2026-10-20-211200"])
        refused.answer(["thinlocalsnapshots", "/", String(gib), "3"], status: 1, error: "thinlocalsnapshots requires root privileges.")
        #expect(SnapshotReport.thin(bytes: gib, runner: refused.runner, capacity: { nil }) == .needsAdministrator)
        // Only tmutil itself was asked; no sudo, no osascript.
        #expect(refused.calls.allSatisfy { $0.first == SnapshotReport.tmutil })

        let broken = tools(before: ["2026-10-20-211200"])
        broken.answer(["thinlocalsnapshots", "/", String(gib), "3"], status: 70, error: "Something went wrong.")
        #expect(SnapshotReport.thin(bytes: gib, runner: broken.runner, capacity: { nil }) == .failed)

        let empty = tools(before: [])
        #expect(SnapshotReport.thin(bytes: gib, runner: empty.runner, capacity: { nil }) == .refused("There are no local snapshots to thin."))
    }

    @Test func readsBackupStatus() {
        #expect(SnapshotReport.isBackingUp("Backup session status:\n{\n    BackupPhase = Copying;\n    Running = 1;\n}"))
        #expect(!SnapshotReport.isBackingUp("Backup session status:\n{\n    Running = 0;\n}"))
        #expect(!SnapshotReport.isBackingUp("Running = 10;"))
    }

    @Test func reportsWhatToThin() throws {
        let tools = tools(before: ["2026-10-20-211200", "2026-10-21-091500"])
        let report = try #require(SnapshotReport.report(runner: tools.runner,
                                                        capacity: .init(total: 500 * gib, available: 40 * gib, availableForImportantUsage: 45 * gib)))
        #expect(report.snapshots == 2)
        #expect(report.thinRequest == 5 * gib)
        #expect(report.tool == SnapshotReport.tmutil)
        let none = FakeTools()
        none.answer(["listlocalsnapshotdates", "/"], output: "Snapshot dates for disk /:\n")
        #expect(SnapshotReport.report(runner: none.runner, capacity: nil) == nil)
    }
}

/// A value tests change from inside a `@Sendable` closure.
private final class OSAllocatedUnfairLockBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value
    init(_ value: Value) { stored = value }
    var value: Value {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

struct CommandRunnerResultTests {
    @Test func returnsTheStatusAndBothOutputs() throws {
        let missing = try #require(CommandRunner.execute("/bin/ls", ["/nonexistent-\(UUID().uuidString)"]))
        #expect(missing.status != 0)
        #expect(missing.output.isEmpty)
        #expect(missing.error.contains("No such file"))
        #expect(CommandRunner.execute("/bin/echo", ["hi"]) == CommandRunner.Result(status: 0, output: "hi\n", error: ""))
        #expect(CommandRunner.execute("ls", []) == nil)
        #expect(CommandRunner.execute("/bin/sleep", ["5"], timeout: 0.3) == nil)
    }
}
