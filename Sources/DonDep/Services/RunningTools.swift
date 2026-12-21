import Darwin
import Foundation

/// What this user's processes are running and holding open, read with `sysctl` and libproc. Used to hold back a
/// developer tool's cache while the tool runs and to leave temporary files a process has open. Processes of other users
/// cannot be inspected and are skipped, which is fine: their files are not ours to remove either.
enum RunningTools {
    /// Lowercased names of this user's running commands: each process's executable and the file names of its first
    /// arguments, because tools like brew, yarn, pip and Gradle run as a script or class under an interpreter (bash, node,
    /// python, ruby, java). See `nameTokens` for the forms kept.
    static func commandNames() -> Set<String> {
        var names = Set<String>()
        forEachCommandLine { _, line in
            for argument in line { names.formUnion(nameTokens(argument)) }
        }
        return names
    }

    /// Where this user's processes work and what they run from (`usedPaths`), to hold back a folder a running program
    /// still needs: an MCP server npx started from its cache, a dev server running from a project's node_modules.
    static func pathsInUse() -> PathsInUse {
        var paths: [String] = []
        forEachCommandLine { pid, line in
            var working = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            let folder = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &working, size) > 0 ? cString(working.pvi_cdir.vip_path) : nil
            paths += usedPaths(commandLine: line, workingFolder: folder)
        }
        return PathsInUse(paths)
    }

    /// The working folder, the executable, and the arguments that are paths, relative ones ("node_modules/.bin/vite")
    /// resolved against the working folder. Options ("--port") and plain words ("dev") are not paths.
    static func usedPaths(commandLine: [String], workingFolder: String?) -> [String] {
        var paths = workingFolder.map { [$0] } ?? []
        for argument in commandLine where !argument.hasPrefix("-") && argument.contains("/") {
            if argument.hasPrefix("/") {
                paths.append((argument as NSString).standardizingPath)
            } else if let workingFolder {
                paths.append(((workingFolder as NSString).appendingPathComponent(argument) as NSString).standardizingPath)
            }
        }
        return paths
    }

    static var inUseNote: String { String(localized: "Used by a running program") }

    /// When the oldest running process of `tool` started (by its command name or its executable's), or nil when none runs.
    static func oldestStart(of tool: String) -> Date? {
        var oldest: Date?
        forEachCommandLine { pid, line in
            guard line.prefix(2).contains(where: { ($0 as NSString).lastPathComponent == tool }) else { return }
            var info = proc_bsdinfo()
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0 else { return }
            let start = Date(timeIntervalSince1970: TimeInterval(info.pbi_start_tvsec) + TimeInterval(info.pbi_start_tvusec) / 1e6)
            if oldest.map({ start < $0 }) ?? true { oldest = start }
        }
        return oldest
    }

    /// A program running from or working in a folder (a dev server in a project's node_modules), for Quit Apps and Clean.
    struct Program: Hashable, Sendable {
        let pid: pid_t
        let name: String
    }

    /// The programs whose working folder, executable or path arguments are one of `roots` or inside one, as
    /// `pathsInUse` sees them. Never CLMM itself.
    static func programs(using roots: [String]) -> [Program] {
        let folded = roots.map { $0.lowercased().trimmingSuffix("/") }
        guard !folded.isEmpty else { return [] }
        let own = getpid()
        var found: [Program] = []
        forEachCommandLine { pid, line in
            guard pid > 1, pid != own else { return }
            var working = proc_vnodepathinfo()
            let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
            let folder = proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &working, size) > 0 ? cString(working.pvi_cdir.vip_path) : nil
            let used = usedPaths(commandLine: line, workingFolder: folder).map { $0.lowercased() }
            guard used.contains(where: { path in folded.contains { path == $0 || path.hasPrefix($0 + "/") } }) else { return }
            found.append(Program(pid: pid, name: programName(line)))
        }
        return found
    }

    /// What to call a program: its executable's name, or for an interpreter (node, python…) the script it runs, so a
    /// dev server reads as "vite", not "node".
    static func programName(_ line: [String]) -> String {
        guard let executable = line.first else { return "?" }
        let name = (executable as NSString).lastPathComponent
        let interpreters: Set<String> = ["node", "python", "python3", "ruby", "bun", "deno", "perl", "php"]
        if interpreters.contains(name.lowercased()), let script = line.dropFirst().first(where: { !$0.hasPrefix("-") && $0.contains("/") }) {
            return (script as NSString).lastPathComponent
        }
        return name
    }

    /// Asks each program to stop (SIGTERM, as Ctrl+C in Terminal or Quit in Activity Monitor does) and waits up to
    /// `patience` for them all. Returns the ones still running.
    static func stop(_ programs: [Program], patience: Duration = .seconds(5),
                     pollInterval: Duration = .milliseconds(200)) async -> [Program] {
        for program in programs { kill(program.pid, SIGTERM) }
        let clock = ContinuousClock()
        let deadline = clock.now + patience
        while programs.contains(where: isRunning), clock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
        return programs.filter(isRunning)
    }

    private static func isRunning(_ program: Program) -> Bool {
        kill(program.pid, 0) == 0 || errno == EPERM
    }

    /// Calls `body` with each process's ID and its command line (`commandLine`), for the processes that can be read.
    private static func forEachCommandLine(_ body: (pid_t, [String]) -> Void) {
        var maximum: Int32 = 0
        var size = MemoryLayout<Int32>.size
        var query = [CTL_KERN, KERN_ARGMAX]
        guard sysctl(&query, 2, &maximum, &size, nil, 0) == 0, maximum > 0 else { return }
        var buffer = [UInt8](repeating: 0, count: Int(maximum))
        for pid in processIDs() {
            var length = buffer.count
            var arguments = [CTL_KERN, KERN_PROCARGS2, pid]
            guard sysctl(&arguments, 3, &buffer, &length, nil, 0) == 0 else { continue }
            body(pid, commandLine(buffer.prefix(length)))
        }
    }

    /// The executable path and up to `limit` arguments from a `KERN_PROCARGS2` buffer: the argument count, the
    /// executable path, NUL padding, then the arguments, each NUL-terminated. Anything malformed ends the list.
    static func commandLine(_ buffer: ArraySlice<UInt8>, limit: Int = 64) -> [String] {
        guard buffer.count > 4 else { return [] }
        let start = buffer.startIndex
        let count = buffer[start..<start + 4].reversed().reduce(0) { $0 << 8 | Int($1) }
        var strings: [String] = []
        var index = start + 4
        func next() -> String? {
            guard let end = buffer[index...].firstIndex(of: 0) else { return nil }
            let text = String(decoding: buffer[index..<end], as: UTF8.self)
            index = end
            return text
        }
        guard let executable = next() else { return [] }
        strings.append(executable)
        for _ in 0..<min(count, limit) {
            while index < buffer.endIndex, buffer[index] == 0 { index += 1 }
            guard index < buffer.endIndex, let argument = next() else { break }
            strings.append(argument)
        }
        return strings
    }

    /// The file name, lowercased, and that name before its first dot ("brew.rb" → "brew", "pnpm.cjs" → "pnpm"). A
    /// Java-style class name with three or more parts also gives its last part ("org.gradle…GradleDaemon" → "gradledaemon").
    static func nameTokens(_ argument: String) -> Set<String> {
        guard let name = argument.split(separator: "/").last?.lowercased(), !name.isEmpty, !name.hasPrefix("-") else { return [] }
        var tokens: Set<String> = [name]
        let parts = name.split(separator: ".")
        if let first = parts.first { tokens.insert(String(first)) }
        if parts.count >= 3, !argument.contains("/"), let last = parts.last { tokens.insert(String(last)) }
        return tokens
    }

    /// Paths under `folder` that this user's processes have open as files or use as their working folder, as the
    /// kernel reports them (canonical, so /private/var rather than /var).
    static func openPaths(under folder: String) -> [String] {
        var paths: [String] = []
        let keep = { (path: String) in if path.isDescendant(orSameAs: folder) { paths.append(path) } }
        let pathInfoSize = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
        for pid in processIDs() {
            var working = proc_vnodepathinfo()
            if proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &working, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 {
                keep(cString(working.pvi_cdir.vip_path))
            }
            let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
            guard bytes > 0 else { continue }
            let stride = MemoryLayout<proc_fdinfo>.stride
            var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / stride + 16)
            let filled = descriptors.withUnsafeMutableBytes { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0.baseAddress, Int32($0.count)) }
            guard filled > 0 else { continue }
            for descriptor in descriptors.prefix(Int(filled) / stride) where descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
                var info = vnode_fdinfowithpath()
                if proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEPATHINFO, &info, pathInfoSize) == pathInfoSize {
                    keep(cString(info.pvip.vip_path))
                }
            }
        }
        return paths
    }

    private static func processIDs() -> [pid_t] {
        let estimate = proc_listallpids(nil, 0)
        guard estimate > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: Int(estimate) + 64)
        let count = pids.withUnsafeMutableBytes { proc_listallpids($0.baseAddress, Int32($0.count)) }
        return count > 0 ? pids.prefix(Int(count)).filter { $0 > 0 } : []
    }

    private static func cString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }
}

/// Folders running programs work in or run from, with every folder above them, so whether a folder holds something in
/// use is a single lookup. Compared without case, as the file system does.
struct PathsInUse: Sendable {
    private var folders: Set<String> = []

    init(_ paths: [String] = []) {
        for path in paths {
            var current = path.lowercased().trimmingSuffix("/")
            while current.count > 1, folders.insert(current).inserted {
                current = (current as NSString).deletingLastPathComponent
            }
        }
    }

    /// True when a running program works in or runs from `path` or anything inside it.
    func contains(_ path: String) -> Bool { folders.contains(path.lowercased().trimmingSuffix("/")) }
}
