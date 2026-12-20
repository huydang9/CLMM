import Darwin
import Foundation

/// Finds LaunchAgents in `~/Library/LaunchAgents` whose program is gone, usually left behind by an app that was deleted.
/// Plists are read with `PropertyListSerialization`, so binary and XML ones both work. Removing one moves only the
/// `.plist` to the Trash (DonDep never calls `launchctl`); a loaded agent stops at the next login. Nothing starts selected.
struct LaunchAgentScanner: Sendable {
    static let folder = "Library/LaunchAgents"
    /// Programs here belong to macOS, so a missing one is not an app's leftover.
    static let systemPrefixes = ["/system/", "/usr/", "/bin/", "/sbin/", "/library/apple/"]
    /// Agents bigger than this are not plists anyone wrote by hand or by installer.
    static let largestPlist = 1_000_000

    struct Agent: Equatable, Sendable {
        var label: String?
        /// `Program`, or else the first of `ProgramArguments`.
        var program: String?
        /// `AssociatedBundleIdentifiers`: the apps it says it belongs to (a string or an array of them).
        var associatedBundleIDs: [String] = []
    }

    enum ProgramState { case present, missing, unknown }

    let home: URL
    var exclusions: Exclusions = .saved
    var programState: @Sendable (String) -> ProgramState = LaunchAgentScanner.state

    func scan() -> [JunkItem] {
        FileSize.children(of: home.appending(path: Self.folder, directoryHint: .isDirectory)).compactMap { url -> JunkItem? in
            guard url.pathExtension.lowercased() == "plist", !exclusions.excludes(url),
                  let print = Fingerprint(url: url), print.isRegularFile, !print.isDataless, print.size <= Self.largestPlist,
                  let data = try? Data(contentsOf: url), let agent = Self.parse(data),
                  Self.isOrphaned(agent, fileName: url.lastPathComponent, state: programState),
                  let program = agent.program else { return nil }
            var info = stat()
            let size = lstat(url.path(percentEncoded: false), &info) == 0 ? info.allocatedSize : print.size
            let name = (program as NSString).lastPathComponent
            return JunkItem(url: url, size: max(size, print.size), selectedByDefault: false,
                            note: String(localized: "\(name) is missing"), fingerprint: print)
        }
        .sorted { $0.name < $1.name }
    }

    /// The label and program of a launchd plist, or nil if it is not a dictionary plist.
    static func parse(_ data: Data) -> Agent? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        let program = (plist["Program"] as? String) ?? (plist["ProgramArguments"] as? [Any])?.first as? String
        let associated = plist["AssociatedBundleIdentifiers"]
        let bundleIDs = (associated as? [Any])?.compactMap { $0 as? String } ?? (associated as? String).map { [$0] } ?? []
        return Agent(label: plist["Label"] as? String, program: program, associatedBundleIDs: bundleIDs)
    }

    /// Only an absolute program path that is gone, outside macOS's own folders and not on a disk that may just be
    /// unmounted (`/Volumes`). Apple's agents (`com.apple.*`, by label or file name) never count.
    static func isOrphaned(_ agent: Agent, fileName: String, state: (String) -> ProgramState) -> Bool {
        let apple = "com.apple."
        if agent.label?.lowercased().hasPrefix(apple) == true || fileName.lowercased().hasPrefix(apple) { return false }
        guard let program = agent.program, program.hasPrefix("/") else { return false }
        let folded = (program as NSString).standardizingPath.lowercased()
        if folded.hasPrefix("/volumes/") || systemPrefixes.contains(where: folded.hasPrefix) { return false }
        return state(program) == .missing
    }

    /// Missing only when `lstat` says the path or a folder on the way does not exist; anything else (no permission,
    /// for example) is unknown and keeps the agent.
    @Sendable static func state(_ path: String) -> ProgramState {
        var info = stat()
        if lstat(path, &info) == 0 { return .present }
        return errno == ENOENT || errno == ENOTDIR ? .missing : .unknown
    }
}
