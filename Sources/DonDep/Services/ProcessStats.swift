import AppKit
import Darwin

struct AppUsage: Identifiable, Sendable {
    /// The app's main process: the one Quit asks, through `NSRunningApplication`. Never a helper's.
    let id: pid_t
    let name: String
    let bundleURL: URL?
    /// The memory footprint of the main process and every helper counted with it.
    let memory: UInt64
    /// The main process and its helpers whose memory was read; at least 1.
    var processCount: Int = 1
}

/// Which running app each process belongs to, so an app's memory includes its helpers: Chrome's renderers, Slack's
/// Electron helpers, XPC services inside the bundle. A process belongs to the running app whose bundle holds its
/// executable, the innermost one when bundles nest (Xcode's Simulator.app inside Xcode.app counts as Simulator when
/// Simulator runs). A helper app inside a bundle, like `Google Chrome Helper (Renderer).app`, isn't a running app of
/// its own, so it falls to the outer one. Pure: tests pass made-up lists.
enum ProcessGrouping {
    struct App: Equatable, Sendable {
        let pid: pid_t
        /// The bundle's path as the kernel reports executables: absolute, symbolic links resolved.
        let bundlePath: String
    }

    struct Process: Equatable, Sendable {
        let pid: pid_t
        let executablePath: String
        /// Nil when the process couldn't be read (another user's, or gone); it is skipped.
        let footprint: UInt64?
    }

    struct Total: Equatable, Sendable {
        var memory: UInt64 = 0
        var processCount = 0
    }

    /// Bundles longest first, so the first one holding a path is the innermost. When the same bundle runs twice
    /// (`open -n`), its helpers count with the instance started first (lowest pid); each main process counts with its own.
    /// Compares bytes, not Strings: paths come from the file system on both sides (`realpath`, `proc_pidpath`), so the
    /// same file has the same bytes, and byte comparison keeps a sample of hundreds of processes cheap.
    struct Matcher: Sendable {
        private let bundles: [(prefix: [UInt8], pid: pid_t)]

        init(apps: [App]) {
            var owners: [String: pid_t] = [:]
            for app in apps where !app.bundlePath.isEmpty {
                let path = app.bundlePath.hasSuffix("/") ? String(app.bundlePath.dropLast()) : app.bundlePath
                owners[path] = min(owners[path] ?? app.pid, app.pid)
            }
            bundles = owners.map { (prefix: Array(($0.key + "/").utf8), pid: $0.value) }
                .sorted { $0.prefix.count != $1.prefix.count ? $0.prefix.count > $1.prefix.count : $0.pid < $1.pid }
        }

        /// The main pid of the running app whose bundle holds `path`, nil for a process outside every running app.
        func owner(ofExecutable path: String) -> pid_t? {
            Array(path.utf8).withUnsafeBufferPointer { owner(ofExecutable: $0) }
        }

        func owner(ofExecutable path: UnsafeBufferPointer<UInt8>) -> pid_t? {
            bundles.first { bundle in
                bundle.prefix.count <= path.count && bundle.prefix.withUnsafeBufferPointer {
                    memcmp($0.baseAddress!, path.baseAddress!, bundle.prefix.count) == 0
                }
            }?.pid
        }
    }

    /// Memory and process count per app main pid. Every app's main process counts with it wherever its executable is;
    /// other processes count with the app whose bundle holds them, or with none.
    static func totals(apps: [App], processes: [Process]) -> [pid_t: Total] {
        let matcher = Matcher(apps: apps)
        let mainPIDs = Set(apps.map(\.pid))
        var totals: [pid_t: Total] = [:]
        for process in processes {
            guard let footprint = process.footprint,
                  let owner = mainPIDs.contains(process.pid) ? process.pid : matcher.owner(ofExecutable: process.executablePath)
            else { continue }
            totals[owner, default: Total()].memory += footprint
            totals[owner, default: Total()].processCount += 1
        }
        return totals
    }
}

enum ProcessStats {
    /// Memory footprint as Activity Monitor's "Memory" column shows it. Nil for processes we may not inspect.
    static func footprint(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? info.ri_phys_footprint : nil
    }

    /// The executable's absolute path, nil when the process is gone or can't be read.
    static func executablePath(of pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: Int(4 * MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decoding: buffer.prefix(Int(length)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// The pids of this user's processes. Other users' processes are never listed, so never counted.
    static func ownProcessIDs() -> [pid_t] {
        let uid = getuid()
        // The count can grow between the two calls; room for 64 more, and asking again when full, covers that.
        var capacity = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, nil, 0)) / MemoryLayout<pid_t>.stride + 64
        while true {
            var pids = [pid_t](repeating: 0, count: capacity)
            let bytes = proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, Int32(capacity * MemoryLayout<pid_t>.stride))
            guard bytes > 0 else { return [] }
            let count = Int(bytes) / MemoryLayout<pid_t>.stride
            if count < capacity { return pids.prefix(count).filter { $0 > 0 } }
            capacity *= 2
        }
    }

    /// This user's processes inside one of `apps`' bundles, or one of their main processes, with their footprints.
    /// Paths are read for every process (one call each); footprints only for those that match.
    static func sampleProcesses(for apps: [ProcessGrouping.App]) -> [ProcessGrouping.Process] {
        let matcher = ProcessGrouping.Matcher(apps: apps)
        let mainPIDs = Set(apps.map(\.pid))
        // One buffer for every path; a String is made only for the processes that match.
        var buffer = [UInt8](repeating: 0, count: Int(4 * MAXPATHLEN))
        return buffer.withUnsafeMutableBufferPointer { buffer in
            ownProcessIDs().compactMap { pid in
                let length = Int(proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)))
                guard length > 0 else { return nil }
                let path = UnsafeBufferPointer(rebasing: buffer[..<length])
                guard mainPIDs.contains(pid) || matcher.owner(ofExecutable: path) != nil else { return nil }
                return ProcessGrouping.Process(pid: pid, executablePath: String(decoding: path, as: UTF8.self), footprint: footprint(of: pid))
            }
        }
    }

    /// The bundle path with symbolic links resolved, as `proc_pidpath` reports executables (`/private/var`, not `/var`).
    static func resolvedPath(_ url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else { return url.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Regular (Dock) apps of this user with their helpers' memory counted in, heaviest first.
    @MainActor static func appsByMemory(limit: Int = 10) async -> [AppUsage] {
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
        let apps = running.map { ProcessGrouping.App(pid: $0.processIdentifier, bundlePath: $0.bundleURL.map(resolvedPath) ?? "") }
        let totals = await Task.detached(priority: .utility) {
            ProcessGrouping.totals(apps: apps, processes: sampleProcesses(for: apps))
        }.value
        return running
            .compactMap { app in
                totals[app.processIdentifier].map {
                    AppUsage(id: app.processIdentifier, name: app.localizedName ?? String(localized: "App"), bundleURL: app.bundleURL,
                             memory: $0.memory, processCount: $0.processCount)
                }
            }
            .sorted { $0.memory > $1.memory }
            .prefix(limit)
            .map { $0 }
    }

    @MainActor static func runningBundleIDs() -> Set<String> {
        Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    }
}
