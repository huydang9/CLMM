import Foundation

/// Xcode's simulators and simulator runtimes, read with `simctl` and never removed as files: `simctl` deletes them
/// itself, for good, after a confirmation. Read only when Xcode is selected (`xcode-select -p` holds `usr/bin/simctl`)
/// and needs nothing installed first (`xcodebuild -checkFirstLaunchStatus`), so a scan never brings up the "install
/// command line tools" prompt or makes `simctl` install Xcode's system components.
struct SimulatorReport: Sendable {
    static let xcrun = "/usr/bin/xcrun"
    static let xcodeSelect = "/usr/bin/xcode-select"
    static let devicesFolder = "Library/Developer/CoreSimulator/Devices"
    /// Where runtimes are mounted and recorded. Without it, and without `devicesFolder`, `simctl` is not asked at all.
    static let runtimesFolder = "/Library/Developer/CoreSimulator"
    /// Simulator and Xcode: while either runs, nothing is deleted.
    static let holdingApps: Set<String> = ["com.apple.iphonesimulator", "com.apple.dt.xcode"]
    static let runtimePrefix = "com.apple.CoreSimulator.SimRuntime."

    struct Device: Equatable, Sendable {
        let udid: String
        let name: String
        /// The runtime identifier it runs on, `com.apple.CoreSimulator.SimRuntime.iOS-26-5`.
        let runtime: String
        let isAvailable: Bool
        /// "Shutdown", "Booted"…; only a shut-down simulator is erased or deleted.
        var state = "Shutdown"
        var lastBooted: Date? = nil

        var isShutDown: Bool { state == "Shutdown" }
    }

    /// A simulator that can still run, with what its apps and data take: offered to erase (it stays, empty, as new) or
    /// to delete.
    struct Simulator: Identifiable, Equatable, Sendable {
        let udid: String
        let name: String
        /// "iOS 26.5", from its runtime identifier.
        let system: String
        let size: Int64
        let lastBooted: Date?
        let isShutDown: Bool

        var id: String { udid }
    }

    struct Runtime: Identifiable, Equatable, Sendable {
        /// The UUID `simctl runtime delete` takes.
        let identifier: String
        let runtimeIdentifier: String
        /// "iOS 26.5", from the runtime bundle's name.
        let name: String
        let version: String
        let build: String?
        let size: Int64
        let isDeletable: Bool
        /// Simulators that can still run and use this runtime; while there is one, the runtime is not offered.
        var devices = 0

        var id: String { identifier }
    }

    struct Listing: Equatable, Sendable {
        var devices: [Device]
        var runtimes: [Runtime]
        /// What the unavailable simulators' folders take on disk.
        var unavailableSize: Int64 = 0
        /// The simulators that can run, largest first, with their folders' sizes.
        var simulators: [Simulator] = []

        var unavailable: [Device] { devices.filter { !$0.isAvailable } }
    }

    var home: URL = FileFacts.userHome
    var runner: CommandRunner.Runner = CommandRunner.live
    var isExecutable: @Sendable (String) -> Bool = { FileManager.default.isExecutableFile(atPath: $0) }
    var folderExists: @Sendable (String) -> Bool = { FileSize.isDirectory(URL(filePath: $0)) }

    // MARK: Reading

    /// The selected Xcode's developer folder, when it has `simctl` and nothing left to install.
    func developerDirectory() -> String? {
        guard let selected = runner(Self.xcodeSelect, ["-p"], 5), selected.status == 0 else { return nil }
        let path = selected.output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard path.hasPrefix("/"), !path.contains("\n"), !path.split(separator: "/").contains(".."),
              isExecutable(path + "/usr/bin/simctl"), isExecutable(path + "/usr/bin/xcodebuild"),
              let firstLaunch = runner(path + "/usr/bin/xcodebuild", ["-checkFirstLaunchStatus"], 15),
              firstLaunch.status == 0 else { return nil }
        return path
    }

    /// Every simulator and runtime, or nil when Xcode isn't ready or `simctl` doesn't answer. Without the device list
    /// runtimes can't be told apart from the ones in use, so nothing is listed then.
    func list() -> Listing? {
        let devicesFolder = home.appending(path: Self.devicesFolder).path(percentEncoded: false)
        guard folderExists(devicesFolder) || folderExists(Self.runtimesFolder), developerDirectory() != nil,
              let listed = runner(Self.xcrun, ["simctl", "list", "-j", "devices"], 30), listed.status == 0,
              let devices = Self.parseDevices(listed.output) else { return nil }
        // `simctl runtime` came with Xcode 14; older ones list no runtimes here.
        let runtimes = runner(Self.xcrun, ["simctl", "runtime", "list", "-j"], 30)
            .flatMap { $0.status == 0 ? Self.parseRuntimes($0.output) : nil } ?? []
        var listing = Listing(devices: devices, runtimes: Self.counting(devices, in: runtimes))
        let sizes = Dictionary(devices.map { ($0.udid, size(of: $0)) }, uniquingKeysWith: { first, _ in first })
        listing.unavailableSize = listing.unavailable.reduce(0) { $0 + (sizes[$1.udid] ?? 0) }
        listing.simulators = devices.filter(\.isAvailable).map { device in
            Simulator(udid: device.udid, name: device.name, system: Self.system(of: device.runtime), size: sizes[device.udid] ?? 0,
                      lastBooted: device.lastBooted, isShutDown: device.isShutDown)
        }
        .sorted { $0.size != $1.size ? $0.size > $1.size : $0.udid < $1.udid }
        return listing
    }

    /// What a simulator's folder takes on disk: its apps, their data and the system's own files for it.
    private func size(of device: Device) -> Int64 {
        let folder = home.appending(path: Self.devicesFolder).appending(path: device.udid, directoryHint: .isDirectory)
        return FileSize.isDirectory(folder) ? FileSize.allocatedSize(of: folder) : 0
    }

    /// A simulator that has never had an app installed takes about 20 MB; those aren't worth listing.
    static let listedSimulatorSize: Int64 = 100_000_000

    /// The simulators and runtimes rows, each left out when there is nothing to show.
    func reports() -> [JunkReport] {
        guard let listing = list() else { return [] }
        var reports: [JunkReport] = []
        let unavailable = listing.unavailable
        if !unavailable.isEmpty {
            let names = unavailable.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            reports.append(JunkReport(kind: .simulators, size: listing.unavailableSize,
                                      detail: String(localized: "\(unavailable.count) simulators can no longer run"),
                                      help: [names.joined(separator: ", "), Self.simulatorAdvice].joined(separator: "\n"),
                                      unavailableSimulators: unavailable.count, tool: Self.xcrun))
        }
        let large = listing.simulators.filter { $0.size >= Self.listedSimulatorSize }
        if !large.isEmpty {
            reports.append(JunkReport(kind: .simulatorDevices, size: large.reduce(0) { $0 + $1.size },
                                      detail: String(localized: "\(large.count) simulators hold apps and data"),
                                      help: Self.devicesAdvice, simulators: large, tool: Self.xcrun))
        }
        if !listing.runtimes.isEmpty {
            let runtimes = listing.runtimes.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            reports.append(JunkReport(kind: .simulatorRuntimes, size: runtimes.reduce(0) { $0 + $1.size },
                                      detail: String(localized: "\(runtimes.count) runtimes"),
                                      help: [runtimes.map(\.name).joined(separator: ", "), Self.runtimeAdvice].joined(separator: "\n"),
                                      runtimes: runtimes, tool: Self.xcrun))
        }
        return reports
    }

    static var simulatorAdvice: String {
        String(localized: "These simulators' runtimes are gone or no longer supported by this Xcode, so they can't start again. CLMM can ask simctl to delete them, with their apps and data. Simulators that still run stay.")
    }

    static var devicesAdvice: String {
        String(localized: "Each simulator keeps the apps you ran on it and their data. Erase empties one and leaves it ready to use, as new; Delete removes it, and Xcode › Devices and Simulators can add it again. Both are permanent.")
    }

    static var runtimeAdvice: String {
        String(localized: "Each runtime is a disk image of iOS, watchOS, tvOS or visionOS for the simulators. CLMM can ask simctl to delete one no simulator uses; Xcode downloads it again when a project needs it.")
    }

    // MARK: Actions

    /// Why nothing may be deleted right now: Xcode or Simulator is running.
    static func holdReason(runningBundleIDs: Set<String>) -> String? {
        runningBundleIDs.contains(where: holdingApps.contains) ? String(localized: "Quit Xcode and Simulator first.") : nil
    }

    /// `simctl delete unavailable`: deletes, for good, every simulator that can't run, with its apps and data.
    func deleteUnavailable(runningBundleIDs: Set<String>) -> ReportOutcome {
        if let reason = Self.holdReason(runningBundleIDs: runningBundleIDs) { return .refused(reason) }
        guard developerDirectory() != nil, let result = runner(Self.xcrun, ["simctl", "delete", "unavailable"], 300) else { return .failed }
        return result.status == 0 ? .done : .failed
    }

    /// `simctl runtime delete <UUID>` for one runtime, read again first: it must still be installed, deletable, and
    /// used by no simulator that can run.
    func deleteRuntime(_ identifier: String, runningBundleIDs: Set<String>) -> ReportOutcome {
        guard Self.isUUID(identifier) else { return .refused(String(localized: "This runtime can't be named safely.")) }
        if let reason = Self.holdReason(runningBundleIDs: runningBundleIDs) { return .refused(reason) }
        guard let listing = list() else { return .failed }
        guard let runtime = listing.runtimes.first(where: { $0.identifier == identifier }) else {
            return .refused(String(localized: "It is no longer installed."))
        }
        guard runtime.isDeletable else { return .refused(String(localized: "macOS doesn't let this runtime be deleted.")) }
        guard runtime.devices == 0 else { return .refused(Self.inUseNote) }
        guard let result = runner(Self.xcrun, ["simctl", "runtime", "delete", identifier], 300) else { return .failed }
        return result.status == 0 ? .done : .failed
    }

    enum DeviceAction: Sendable {
        /// `simctl erase`: its apps, data and settings go; the simulator stays.
        case erase
        /// `simctl delete`: the simulator goes, with everything in it.
        case delete

        var verb: String {
            switch self {
            case .erase: "erase"
            case .delete: "delete"
            }
        }
    }

    /// Erases or deletes one simulator, read again first: it must still exist, be able to run and be shut down.
    func perform(_ action: DeviceAction, on udid: String, runningBundleIDs: Set<String>) -> ReportOutcome {
        guard Self.isUUID(udid) else { return .refused(String(localized: "This simulator can't be named safely.")) }
        if let reason = Self.holdReason(runningBundleIDs: runningBundleIDs) { return .refused(reason) }
        guard let listing = list() else { return .failed }
        guard let device = listing.devices.first(where: { $0.udid == udid && $0.isAvailable }) else {
            return .refused(String(localized: "It no longer exists."))
        }
        guard device.isShutDown else { return .refused(String(localized: "It is running. Shut it down first.")) }
        guard let result = runner(Self.xcrun, ["simctl", action.verb, udid], 300) else { return .failed }
        return result.status == 0 ? .done : .failed
    }

    static var inUseNote: String {
        String(localized: "Simulators still use it. Delete them in Xcode › Devices and Simulators first.")
    }

    // MARK: Parsing

    /// `simctl list -j devices`: `{"devices": {"<runtime identifier>": [{"udid", "name", "isAvailable"}, …]}}`.
    /// A device without a UUID is skipped; one that doesn't say whether it can run counts as one that can.
    static func parseDevices(_ output: String) -> [Device]? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any],
              let byRuntime = root["devices"] as? [String: Any] else { return nil }
        return byRuntime.flatMap { runtime, value -> [Device] in
            ((value as? [Any]) ?? []).compactMap { entry in
                guard let device = entry as? [String: Any], let udid = device["udid"] as? String, isUUID(udid) else { return nil }
                return Device(udid: udid, name: (device["name"] as? String) ?? udid, runtime: runtime,
                              isAvailable: (device["isAvailable"] as? Bool) ?? true,
                              state: (device["state"] as? String) ?? "Shutdown",
                              lastBooted: (device["lastBootedAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) })
            }
        }
        .sorted { $0.udid < $1.udid }
    }

    /// `simctl runtime list -j`: `{"<UUID>": {"identifier", "runtimeIdentifier", "version", "sizeBytes", "deletable", …}}`.
    /// Entries whose key and identifier differ, that aren't UUIDs or aren't a simulator runtime are left out.
    static func parseRuntimes(_ output: String) -> [Runtime]? {
        guard let root = try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any] else { return nil }
        return root.compactMap { key, value -> Runtime? in
            guard let entry = value as? [String: Any], let identifier = entry["identifier"] as? String, identifier == key,
                  isUUID(identifier), let runtimeIdentifier = entry["runtimeIdentifier"] as? String,
                  runtimeIdentifier.hasPrefix(runtimePrefix), let size = (entry["sizeBytes"] as? NSNumber)?.int64Value, size >= 0
            else { return nil }
            let version = (entry["version"] as? String) ?? ""
            let bundle = ((entry["runtimeBundlePath"] as? String).map { ($0 as NSString).lastPathComponent } ?? "")
            let name = bundle.hasSuffix(".simruntime") ? String(bundle.dropLast(".simruntime".count))
                : "\(platform(of: runtimeIdentifier)) \(version)".trimmingCharacters(in: .whitespaces)
            return Runtime(identifier: identifier, runtimeIdentifier: runtimeIdentifier, name: name, version: version,
                           build: entry["build"] as? String, size: size, isDeletable: (entry["deletable"] as? Bool) ?? false)
        }
        .sorted { $0.identifier < $1.identifier }
    }

    /// Each runtime with how many simulators that can still run use it.
    static func counting(_ devices: [Device], in runtimes: [Runtime]) -> [Runtime] {
        runtimes.map { runtime in
            var counted = runtime
            counted.devices = devices.filter { $0.isAvailable && $0.runtime == runtime.runtimeIdentifier }.count
            return counted
        }
    }

    /// "iOS 26.5" from `com.apple.CoreSimulator.SimRuntime.iOS-26-5`.
    static func system(of runtimeIdentifier: String) -> String {
        let parts = runtimeIdentifier.dropFirst(runtimePrefix.count).split(separator: "-")
        guard let platform = parts.first else { return runtimeIdentifier }
        return ([String(platform)] + [parts.dropFirst().joined(separator: ".")]).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// "iOS" from `com.apple.CoreSimulator.SimRuntime.iOS-26-5`.
    static func platform(of runtimeIdentifier: String) -> String {
        String(runtimeIdentifier.dropFirst(runtimePrefix.count).prefix { $0 != "-" })
    }

    /// The 8-4-4-4-12 hexadecimal form simulators and runtimes are named by, nothing else.
    static func isUUID(_ text: String) -> Bool {
        text.wholeMatch(of: /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/) != nil
    }
}
