import Darwin
import Foundation
import os

/// Space DonDep reports but never removes files of itself: Docker's data, Xcode's simulators and runtimes, Time
/// Machine's local snapshots and your Launch Agents. Shown in Cleanup's results as rows that cannot be selected and
/// are never part of Clean, with how to free the space. Each action asks the tool to do it (Docker, `simctl`,
/// `tmutil`, `launchctl`), after its own confirmation, and the report is read again afterwards. Mail's downloads,
/// when macOS hides them, get a row saying Full Disk Access is needed.
struct JunkReport: Identifiable, Sendable {
    enum Kind: String, Sendable { case docker, simulators, simulatorDevices, simulatorRuntimes, androidEmulators, localSnapshots, launchAgents, mailDownloads }

    let kind: Kind
    /// What it takes on disk, when the tool says.
    let size: Int64?
    /// One line under the title.
    let detail: String
    /// The tooltip: what is there and how to free it.
    let help: String
    /// Docker's build cache no build is using, which `DockerReport.prune(.buildCache)` asks Docker to remove.
    var buildCache: Int64? = nil
    /// Images no container uses and stopped containers, each `DockerReport.prune` asks Docker to remove.
    var unusedImages: Int64? = nil
    var stoppedContainers: Int64? = nil
    /// Simulators that can no longer run, which `SimulatorReport.deleteUnavailable` asks `simctl` to delete.
    var unavailableSimulators = 0
    /// Simulators that can run and hold apps or data, each offered on its own.
    var simulators: [SimulatorReport.Simulator] = []
    /// Android emulators, each offered on its own.
    var emulators: [AndroidEmulatorReport.Emulator] = []
    /// Installed simulator runtimes, each offered on its own.
    var runtimes: [SimulatorReport.Runtime] = []
    /// Local snapshots listed, and the bytes `SnapshotReport.thin` asks Time Machine to free.
    var snapshots = 0
    var thinRequest: Int64? = nil
    /// The tool the report came from (Docker's, `xcrun`, `tmutil`, `launchctl`); nil in previews, where nothing runs.
    var tool: String? = nil

    var id: Kind { kind }

    var title: String {
        switch kind {
        case .docker: String(localized: "Docker")
        case .simulators: String(localized: "Unavailable Simulators")
        case .simulatorDevices: String(localized: "Simulators")
        case .simulatorRuntimes: String(localized: "Simulator Runtimes")
        case .androidEmulators: String(localized: "Android Emulators")
        case .localSnapshots: String(localized: "Time Machine Local Snapshots")
        case .mailDownloads: JunkKind.mailDownloads.title
        case .launchAgents: String(localized: "Launch Agents")
        }
    }

    var symbol: String {
        switch kind {
        case .docker: "server.rack"
        case .simulators: "iphone.slash"
        case .simulatorDevices: "iphone"
        case .simulatorRuntimes: "square.stack.3d.up.fill"
        case .androidEmulators: "iphone"
        case .localSnapshots: "clock.arrow.circlepath"
        case .mailDownloads: JunkKind.mailDownloads.symbol
        case .launchAgents: "gearshape.2.fill"
        }
    }

    /// Every report, each left out when its tool is missing, not running or has nothing to show. Read-only.
    static func collect(home: URL = FileFacts.userHome) -> [JunkReport] {
        [DockerReport.report(home: home)].compactMap { $0 } + SimulatorReport(home: home).reports()
            + [AndroidEmulatorReport(home: home).report(), SnapshotReport.report(), LaunchAgentManager(home: home).report(), MailDownloads.accessReport(home: home)].compactMap { $0 }
    }
}

/// How a report's action ended.
enum ReportOutcome: Equatable, Sendable {
    case done
    /// Not started, and why: something is running, or the item changed since it was listed.
    case refused(String)
    /// The tool said it lacks the rights; DonDep never asks for an administrator to run it.
    case needsAdministrator
    case failed
}

/// Runs a command-line tool directly (absolute path, argument array, never a shell). A tool that runs longer than
/// `timeout` is terminated.
enum CommandRunner {
    /// How a tool ended: its exit status and what it printed.
    struct Result: Equatable, Sendable {
        let status: Int32
        let output: String
        var error = ""
    }

    /// Runs tools for the report actions; tests pass one that records the calls and answers with sample output.
    typealias Runner = @Sendable (_ executable: String, _ arguments: [String], _ timeout: TimeInterval) -> Result?

    static let live: Runner = { execute($0, $1, timeout: $2) }

    /// The standard output, when the tool exits with 0.
    static func run(_ executable: String, _ arguments: [String], timeout: TimeInterval = 15) -> String? {
        guard let result = execute(executable, arguments, timeout: timeout), result.status == 0 else { return nil }
        return result.output
    }

    /// The exit status, standard output and standard error; nil when the tool can't start or runs too long.
    static func execute(_ executable: String, _ arguments: [String], timeout: TimeInterval = 15) -> Result? {
        guard executable.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: executable) else { return nil }
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        let output = Pipe(), errors = Pipe()
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return nil }

        // Read while the tool runs, so a full pipe never stalls it.
        let readers = [output, errors].map { pipe in
            let collected = OSAllocatedUnfairLock<Data?>(initialState: nil)
            let read = DispatchSemaphore(value: 0)
            let handle = pipe.fileHandleForReading
            DispatchQueue.global(qos: .utility).async {
                let data = handle.readDataToEndOfFile()
                collected.withLock { $0 = data }
                read.signal()
            }
            return (collected, read)
        }
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 2) == .timedOut { kill(process.processIdentifier, SIGKILL) }
            return nil
        }
        var texts: [String] = []
        for (collected, read) in readers {
            guard read.wait(timeout: .now() + 2) == .success, let data = collected.withLock({ $0 }) else { return nil }
            texts.append(String(decoding: data, as: UTF8.self))
        }
        return Result(status: process.terminationStatus, output: texts[0], error: texts[1])
    }
}

/// `docker system df`, from the first Docker command-line tool found (Docker Desktop, OrbStack, Homebrew).
enum DockerReport {
    struct Usage: Equatable, Sendable {
        let type: String
        let size: Int64
        let reclaimable: Int64
    }

    /// The types `docker system df` prints; anything else in its output is ignored.
    static let types = ["Images", "Containers", "Local Volumes", "Build Cache"]

    static func executables(home: URL) -> [String] {
        ["/Applications/Docker.app/Contents/Resources/bin/docker", home.appending(path: ".orbstack/bin/docker").path(percentEncoded: false),
         "/opt/homebrew/bin/docker", "/usr/local/bin/docker"]
    }

    /// Sockets of a running Docker engine. The tool is only asked when one exists, so a scan never starts a Docker VM.
    static func sockets(home: URL) -> [String] {
        [".docker/run/docker.sock", ".orbstack/run/docker.sock", ".colima/default/docker.sock"]
            .map { home.appending(path: $0).path(percentEncoded: false) } + ["/var/run/docker.sock"]
    }

    static func report(home: URL) -> JunkReport? {
        guard sockets(home: home).contains(where: isSocket),
              let docker = executables(home: home).first(where: FileManager.default.isExecutableFile),
              let output = CommandRunner.run(docker, ["system", "df", "--format", "{{.Type}}\t{{.Size}}\t{{.Reclaimable}}"]) else { return nil }
        let usage = parse(output)
        let total = usage.reduce(0) { $0 + $1.size }
        guard total > 0 else { return nil }
        let reclaimable = usage.reduce(0) { $0 + $1.reclaimable }
        let lines = usage.map { "\(localizedType($0.type)): \(ByteFormat.string($0.size))" }
        // Offered only from 1 MB: Docker's figures below that are rounding.
        func offered(_ type: String) -> Int64? {
            let bytes = usage.first { $0.type == type }?.reclaimable ?? 0
            return bytes >= 1_000_000 ? bytes : nil
        }
        return JunkReport(kind: .docker, size: total,
                          detail: String(localized: "\(ByteFormat.string(reclaimable)) reclaimable"),
                          help: (lines + [advice]).joined(separator: "\n"), buildCache: offered("Build Cache"),
                          unusedImages: offered("Images"), stoppedContainers: offered("Containers"), tool: docker)
    }

    /// What CLMM may ask Docker to remove. Volumes never: they hold databases and other data no download brings back.
    enum Prune: Sendable {
        /// All build cache no build is using: builds make it again, only slower the first time.
        case buildCache
        /// Every image no container, running or stopped, uses (`docker image prune --all`): pulled again when needed.
        case unusedImages
        /// Stopped containers, with whatever they wrote inside themselves; their images and volumes stay.
        case stoppedContainers

        var arguments: [String] {
            switch self {
            case .buildCache: ["builder", "prune", "--all", "--force"]
            case .unusedImages: ["image", "prune", "--all", "--force"]
            case .stoppedContainers: ["container", "prune", "--force"]
            }
        }
    }

    /// Asks Docker to remove one kind of unused data. Returns what Docker says it freed, 0 when it doesn't say, nil
    /// when it fails or takes over 10 minutes.
    static func prune(_ target: Prune, docker: String, runner: CommandRunner.Runner = CommandRunner.live) -> Int64? {
        guard let result = runner(docker, target.arguments, 600), result.status == 0 else { return nil }
        return reclaimed(result.output) ?? 0
    }

    /// The total on the last line, "Total:\t3.64GB" (or "Total reclaimed space: 3.64GB" from older versions).
    static func reclaimed(_ output: String) -> Int64? {
        guard let line = output.split(whereSeparator: \.isNewline).last(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("Total") }),
              let size = line.split(whereSeparator: \.isWhitespace).last else { return nil }
        return parseSize(String(size))
    }

    static var advice: String {
        String(localized: "Docker keeps this in its own disk image, which gives the space back to macOS once Docker frees it. CLMM can ask Docker to remove the build cache, images no container uses and stopped containers. Volumes always stay, since they hold data: remove the ones you don't need in Docker itself.")
    }

    static func localizedType(_ type: String) -> String {
        switch type {
        case "Images": String(localized: "Images")
        case "Containers": String(localized: "Containers")
        case "Local Volumes": String(localized: "Volumes")
        case "Build Cache": String(localized: "Build cache")
        default: type
        }
    }

    /// Lines of `type<TAB>size<TAB>reclaimable`, where reclaimable may end with a percentage: "358.6MB (7%)".
    static func parse(_ output: String) -> [Usage] {
        output.split(whereSeparator: \.isNewline).compactMap { line in
            let fields = line.split(separator: "\t").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count >= 3, types.contains(fields[0]), let size = parseSize(fields[1]) else { return nil }
            let reclaimable = fields[2].split(separator: " ").first.flatMap { parseSize(String($0)) } ?? 0
            return Usage(type: fields[0], size: size, reclaimable: reclaimable)
        }
    }

    /// Docker prints sizes in decimal units (go-units `HumanSize`): "1.2GB" is 1 200 000 000 bytes, "3.4kB" 3 400.
    static func parseSize(_ text: String) -> Int64? {
        let units: [(String, Double)] = [("PB", 1e15), ("TB", 1e12), ("GB", 1e9), ("MB", 1e6), ("KB", 1e3), ("B", 1)]
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        for (unit, multiplier) in units where trimmed.uppercased().hasSuffix(unit) {
            let number = trimmed.dropLast(unit.count).trimmingCharacters(in: .whitespaces)
            guard let value = Double(number), value >= 0, value.isFinite else { return nil }
            return Int64((value * multiplier).rounded())
        }
        return nil
    }

    private static func isSocket(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK
    }
}

/// `tmutil listlocalsnapshotdates /`. macOS doesn't say how much space each snapshot takes. Time Machine can be asked
/// to thin them (`tmutil thinlocalsnapshots / <bytes> 3`), which tmutil(8) doesn't list among the verbs needing root;
/// if it refuses anyway, DonDep says so and never asks for an administrator.
enum SnapshotReport {
    static let tmutil = "/usr/bin/tmutil"
    /// tmutil's urgency, 1 to 4: 3 lets Time Machine remove snapshots it would otherwise keep a while longer, short of
    /// the emergency level macOS itself uses when the disk is full.
    static let urgency = "3"
    /// Asked for at least this much, so a disk that reports little purgeable space still has its snapshots thinned.
    static let smallestRequest: Int64 = 1 << 30

    /// The startup disk's space: what is free, and what is free counting space macOS can purge (snapshots among it).
    struct Capacity: Equatable, Sendable {
        var total: Int64
        var available: Int64
        var availableForImportantUsage: Int64

        var purgeable: Int64 { max(0, availableForImportantUsage - available) }
    }

    enum Thinned: Equatable, Sendable {
        /// The snapshots that were there before and are gone now, how many are left, and how much more space is free.
        case thinned(removed: Int, remaining: Int, freed: Int64)
        case refused(String)
        case needsAdministrator
        case failed
    }

    static func report(runner: CommandRunner.Runner = CommandRunner.live, capacity: Capacity? = startupDisk()) -> JunkReport? {
        guard let dates = dates(runner: runner), let newest = dates.max() else { return nil }
        let list = String(localized: "Snapshots: \(dates.sorted().joined(separator: ", "))")
        return JunkReport(kind: .localSnapshots, size: nil,
                          detail: String(localized: "\(dates.count) snapshots, newest \(newest)"),
                          help: [list, advice].joined(separator: "\n"), snapshots: dates.count,
                          thinRequest: requestedBytes(capacity), tool: tmutil)
    }

    static var advice: String {
        String(localized: "Time Machine keeps local snapshots while there is free space and thins them automatically when space runs low, and after 24 hours. CLMM can ask Time Machine to thin them now; backups on your backup disk stay.")
    }

    /// What to ask Time Machine to free: what the startup disk counts as purgeable, which takes in the snapshots'
    /// space, at least `smallestRequest`, and never more than the disk holds. Asking for all of it lets Time Machine
    /// remove every snapshot it is willing to at `urgency`; it still keeps the ones it needs.
    static func requestedBytes(_ capacity: Capacity?) -> Int64 {
        guard let capacity else { return smallestRequest }
        return min(max(capacity.purgeable, smallestRequest), max(capacity.total, smallestRequest))
    }

    static func startupDisk() -> Capacity? {
        guard let values = try? URL(filePath: "/").resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
        ]), let total = values.volumeTotalCapacity, let available = values.volumeAvailableCapacity,
            let important = values.volumeAvailableCapacityForImportantUsage else { return nil }
        return Capacity(total: Int64(total), available: Int64(available), availableForImportantUsage: important)
    }

    /// Asks Time Machine to free `bytes` (clamped to 1 GiB…the disk's size) by thinning the startup disk's local
    /// snapshots, then lists them again. Not while a backup runs.
    static func thin(bytes: Int64, runner: CommandRunner.Runner = CommandRunner.live,
                     capacity: () -> Capacity? = startupDisk) -> Thinned {
        guard let before = dates(runner: runner) else { return .failed }
        guard !before.isEmpty else { return .refused(String(localized: "There are no local snapshots to thin.")) }
        if let status = runner(tmutil, ["status"], 15), status.status == 0, isBackingUp(status.output) {
            return .refused(String(localized: "A Time Machine backup is running. Try again when it's done."))
        }
        let start = capacity()
        let amount = min(max(bytes, smallestRequest), max(start?.total ?? smallestRequest, smallestRequest))
        guard let result = runner(tmutil, ["thinlocalsnapshots", "/", String(amount), urgency], 600) else { return .failed }
        guard result.status == 0 else { return lacksRights(result) ? .needsAdministrator : .failed }
        let after = dates(runner: runner) ?? before
        let removed = before.filter { !after.contains($0) }.count
        let freed = max(0, (capacity()?.available ?? 0) - (start?.available ?? Int64.max))
        return .thinned(removed: removed, remaining: after.count, freed: freed)
    }

    static func dates(runner: CommandRunner.Runner) -> [String]? {
        guard let result = runner(tmutil, ["listlocalsnapshotdates", "/"], 15), result.status == 0 else { return nil }
        return parse(result.output)
    }

    /// `Running = 1;` in `tmutil status`.
    static func isBackingUp(_ status: String) -> Bool {
        status.split(whereSeparator: \.isNewline).contains { $0.trimmingCharacters(in: .whitespaces) == "Running = 1;" }
    }

    /// tmutil's own words when it isn't allowed: "requires root", "Operation not permitted", a missing privilege.
    static func lacksRights(_ result: CommandRunner.Result) -> Bool {
        let text = (result.error + "\n" + result.output).lowercased()
        return ["root", "not permitted", "privilege", "permission", "authoriz", "full disk access"].contains { text.contains($0) }
    }

    /// Snapshot dates in the form 2026-10-20-123456; the header and anything else are ignored.
    static func parse(_ output: String) -> [String] {
        output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.wholeMatch(of: /\d{4}-\d{2}-\d{2}-\d{6}/) != nil }
    }
}
