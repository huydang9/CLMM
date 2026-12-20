import Darwin
import Foundation

/// Every Launch Agent in ~/Library/LaunchAgents, with its label, program, the app it belongs to, and whether launchd
/// has it loaded (`launchctl print gui/<uid>/<label>`) or disabled (`launchctl print-disabled gui/<uid>`). Agents in
/// /Library/LaunchAgents are listed too, read-only: changing them needs an administrator, which DonDep never asks for.
/// Each action is confirmed first and checks the agent again right before: the same file, unchanged since the list,
/// with the same label, not Apple's and not CLMM's own. Labels are validated before they reach `launchctl`.
struct LaunchAgentManager: Sendable {
    static let launchctl = "/bin/launchctl"
    static let systemFolder = "/Library/LaunchAgents"
    /// CLMM's bundle ID, whatever the running bundle says (the test runner has another).
    static let ownPrefix = "com.huydang.dondep"

    struct Agent: Identifiable, Equatable, Sendable {
        enum Place: Sendable { case user, allUsers }
        enum State: Equatable, Sendable { case running(pid: Int32?), loaded, notLoaded, unknown }
        /// Why an agent is shown but can't be changed.
        enum Lock: Equatable, Sendable { case apple, own, administrator, unusableLabel }

        let url: URL
        let place: Place
        let label: String?
        let program: String?
        /// The app it belongs to, by name, or its bundle ID when that app isn't installed.
        var app: String? = nil
        var appBundleID: String? = nil
        var state: State = .unknown
        var isDisabled = false
        var isProgramMissing = false
        var fingerprint: Fingerprint? = nil

        var id: URL { url }
        var name: String { label ?? url.deletingPathExtension().lastPathComponent }
        var lock: Lock? { LaunchAgentManager.lock(label: label, fileName: url.lastPathComponent, place: place) }

        var isLoaded: Bool {
            switch state {
            case .running, .loaded: true
            case .notLoaded, .unknown: false
            }
        }
    }

    enum Action: Sendable { case stop, disable, enable, moveToTrash }

    let home: URL
    var runner: CommandRunner.Runner = CommandRunner.live
    var uid: uid_t = getuid()
    var systemFolder = LaunchAgentManager.systemFolder
    var installedApps: @Sendable () -> [InstalledApp] = { AppCatalog.installedApps() }
    var moveToTrash: @Sendable (URL) throws -> URL? = Cleaner.systemTrash

    var userFolder: URL { home.appending(path: LaunchAgentScanner.folder, directoryHint: .isDirectory) }

    // MARK: Reading

    /// Your agents, then those for all users, each sorted by name.
    func list() -> [Agent] {
        let apps = installedApps()
        let disabled = runner(Self.launchctl, ["print-disabled", "gui/\(uid)"], 15)
            .map { $0.status == 0 ? Self.parseDisabled($0.output) : [:] } ?? [:]
        let places: [(URL, Agent.Place)] = [(userFolder, .user), (URL(filePath: systemFolder, directoryHint: .isDirectory), .allUsers)]
        return places.flatMap { folder, place in
            FileSize.children(of: folder).compactMap { url -> Agent? in
                guard url.pathExtension.lowercased() == "plist", let print = Fingerprint(url: url), print.isRegularFile,
                      !print.isDataless, print.size <= LaunchAgentScanner.largestPlist,
                      let data = try? Data(contentsOf: url), let parsed = LaunchAgentScanner.parse(data) else { return nil }
                var agent = Agent(url: url, place: place, label: parsed.label, program: parsed.program, fingerprint: print)
                if let owner = Self.owner(of: parsed, apps: apps) { (agent.app, agent.appBundleID) = owner }
                if let program = parsed.program, program.hasPrefix("/") {
                    agent.isProgramMissing = LaunchAgentScanner.state(program) == .missing
                }
                if let label = parsed.label, Self.isValidLabel(label) {
                    agent.isDisabled = disabled[label] ?? false
                    agent.state = Self.state(fromPrint: runner(Self.launchctl, ["print", target(label)], 15))
                }
                return agent
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
    }

    /// The Launch Agents row in Cleanup, when there is any agent.
    func report() -> JunkReport? {
        let agents = list()
        guard !agents.isEmpty else { return nil }
        let loaded = String(localized: "\(agents.filter(\.isLoaded).count) loaded")
        return JunkReport(kind: .launchAgents, size: nil, detail: String(localized: "\(agents.count) agents · \(loaded)"),
                          help: Self.advice, tool: Self.launchctl)
    }

    static var advice: String {
        String(localized: "Background helpers that start when you log in, from ~/Library/LaunchAgents. CLMM can stop one, disable or enable it, or move its .plist to the Trash. Agents for all users need an administrator and are only shown.")
    }

    func target(_ label: String) -> String { "gui/\(uid)/\(label)" }

    // MARK: Actions

    /// Stops, disables, enables or trashes `agent` after checking it again; trashing stops it first and waits while its
    /// app runs. `session` records what went to the Trash, for Put Back.
    func perform(_ action: Action, on agent: Agent, runningBundleIDs: Set<String>, session: ActivitySession? = nil,
                 policy: RemovalPolicy? = nil) -> ReportOutcome {
        let current: Agent
        switch verify(agent) {
        case .success(let agent): current = agent
        case .failure(let refusal): return .refused(refusal.message)
        }
        guard let label = current.label else { return .failed }
        let state = Self.state(fromPrint: runner(Self.launchctl, ["print", target(label)], 15))
        switch action {
        case .stop:
            guard state != .notLoaded else { return .refused(String(localized: "It isn't loaded.")) }
            return run(["bootout", target(label)])
        case .disable:
            return run(["disable", target(label)])
        case .enable:
            return run(["enable", target(label)])
        case .moveToTrash:
            if let id = current.appBundleID, JunkRules.isInUse(id, runningBundleIDs: runningBundleIDs) {
                return .refused(String(localized: "\(current.app ?? id) is running. Quit it first."))
            }
            // Exactly this reviewed file, and only to the Trash. Checked before stopping it too, so an agent the Trash
            // would refuse keeps running.
            var policy = policy ?? RemovalPolicy(home: home)
            policy.allowedItems = [CleanupPlan.canonicalPath(current.url)]
            if let refusal = policy.check(current.url, scope: .launchAgent, reviewed: agent.fingerprint) {
                return .refused(refusal.description)
            }
            if state != .notLoaded {
                let stopped = run(["bootout", target(label)])
                guard stopped == .done else { return stopped }
            }
            let request = Cleaner.Request(url: current.url, reviewed: agent.fingerprint, size: current.fingerprint?.size ?? 0)
            let outcome = Cleaner.remove([request], scope: .launchAgent, permanently: false, policy: policy, session: session,
                                         moveToTrash: moveToTrash)
            if let failure = outcome.failures.first { return .refused(failure.message) }
            return outcome.removed.isEmpty ? .failed : .done
        }
    }

    enum Refusal: Error, Equatable {
        case locked(Agent.Lock), changed, gone

        var message: String {
            switch self {
            case .locked(let lock): LaunchAgentManager.lockNote(lock)
            case .changed: String(localized: "It changed after the list was read. Look again.")
            case .gone: String(localized: "It no longer exists.")
            }
        }
    }

    /// The agent as it is now, if it is still the one listed: in your LaunchAgents folder, the same file unchanged, the
    /// same label, and nothing that locks it.
    func verify(_ agent: Agent) -> Result<Agent, Refusal> {
        if let lock = agent.lock { return .failure(.locked(lock)) }
        let folder = userFolder.path(percentEncoded: false).trimmingSuffix("/")
        let path = agent.url.path(percentEncoded: false)
        guard agent.place == .user, (path as NSString).deletingLastPathComponent == folder else {
            return .failure(.locked(.administrator))
        }
        guard let print = Fingerprint(path: path) else { return .failure(.gone) }
        guard let reviewed = agent.fingerprint, print.isRegularFile, reviewed.isUnchanged(comparedTo: print),
              print.size <= LaunchAgentScanner.largestPlist, let data = FileManager.default.contents(atPath: path),
              let parsed = LaunchAgentScanner.parse(data), parsed.label == agent.label else { return .failure(.changed) }
        var current = agent
        current.fingerprint = print
        if let lock = current.lock { return .failure(.locked(lock)) }
        return .success(current)
    }

    private func run(_ arguments: [String]) -> ReportOutcome {
        guard let result = runner(Self.launchctl, arguments, 30) else { return .failed }
        if result.status == 0 { return .done }
        // The domain refusing it: "Operation not permitted", or a privilege launchctl says is missing.
        let text = (result.error + "\n" + result.output).lowercased()
        return text.contains("not permitted") || text.contains("privilege") ? .needsAdministrator : .failed
    }

    // MARK: Rules

    /// Apple's and CLMM's own agents, those for all users, and labels that can't be passed on safely are never changed.
    static func lock(label: String?, fileName: String, place: Agent.Place) -> Agent.Lock? {
        let names = [label, fileName].compactMap { $0?.lowercased() }
        if names.contains(where: { $0.hasPrefix(JunkRules.applePrefix) }) { return .apple }
        if names.contains(where: { $0 == ownPrefix || $0.hasPrefix(ownPrefix + ".") }) { return .own }
        if place == .allUsers { return .administrator }
        guard let label, isValidLabel(label) else { return .unusableLabel }
        return nil
    }

    static func lockNote(_ lock: Agent.Lock) -> String {
        switch lock {
        case .apple: String(localized: "Part of macOS")
        case .own: String(localized: "CLMM's own")
        case .administrator: String(localized: "Needs an administrator")
        case .unusableLabel: String(localized: "Its label can't be used safely")
        }
    }

    /// ASCII letters, digits, `.`, `_`, `-`, `@` and `+` (Homebrew's `homebrew.mxcl.postgresql@16`), starting with a
    /// letter or digit, up to 255 bytes: nothing `launchctl` could read as another domain, service or option.
    static func isValidLabel(_ label: String) -> Bool {
        guard let first = label.unicodeScalars.first, label.utf8.count <= 255,
              first.isASCII, CharacterSet.alphanumerics.contains(first) else { return false }
        return label.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || "._-@+".unicodeScalars.contains($0)) }
    }

    /// The app an agent belongs to: an installed app named in `AssociatedBundleIdentifiers`, or whose bundle ID the label
    /// is or starts with (and a dot); else the app bundle its program is in; else the first bundle ID it names.
    static func owner(of agent: LaunchAgentScanner.Agent, apps: [InstalledApp]) -> (String, String?)? {
        func installed(_ id: String) -> InstalledApp? { apps.first { $0.bundleID?.caseInsensitiveCompare(id) == .orderedSame } }
        let associated = agent.associatedBundleIDs.filter(LeftoverFinder.isValidBundleID)
        if let app = associated.lazy.compactMap(installed).first { return (app.name, app.bundleID) }
        if let label = agent.label?.lowercased() {
            let matching = apps.filter { app in
                guard let id = app.bundleID?.lowercased() else { return false }
                return label == id || label.hasPrefix(id + ".")
            }
            if let app = matching.max(by: { ($0.bundleID?.count ?? 0) < ($1.bundleID?.count ?? 0) }) { return (app.name, app.bundleID) }
        }
        if let program = agent.program, let bundle = appBundle(containing: program) {
            let info = (try? Data(contentsOf: URL(filePath: bundle).appending(path: "Contents/Info.plist")))
                .flatMap { try? PropertyListSerialization.propertyList(from: $0, format: nil) as? [String: Any] } ?? [:]
            let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
                ?? ((bundle as NSString).lastPathComponent as NSString).deletingPathExtension
            return (name, info["CFBundleIdentifier"] as? String ?? associated.first)
        }
        return associated.first.map { ($0, $0) }
    }

    /// The outermost `.app` on the way to `program`: `/Applications/Vendor.app` for its helper deep inside.
    static func appBundle(containing program: String) -> String? {
        guard program.hasPrefix("/") else { return nil }
        let parts = program.split(separator: "/")
        guard let index = parts.firstIndex(where: { $0.lowercased().hasSuffix(".app") }), index < parts.count - 1 else { return nil }
        return "/" + parts[...index].joined(separator: "/")
    }

    /// `launchctl print` exits with 0 for a loaded service, printing `state = running` and its `pid` at the top level
    /// (one tab in), and with 113 when the domain has no such service. Anything else, or no answer, is unknown.
    static func state(fromPrint result: CommandRunner.Result?) -> Agent.State {
        guard let result else { return .unknown }
        switch result.status {
        case 0:
            var state: String?, pid: Int32?
            for line in result.output.split(whereSeparator: \.isNewline) where line.hasPrefix("\t") && !line.hasPrefix("\t\t") {
                let field = line.trimmingCharacters(in: .whitespaces)
                if field.hasPrefix("state = ") { state = String(field.dropFirst("state = ".count)) }
                if field.hasPrefix("pid = ") { pid = Int32(field.dropFirst("pid = ".count)) }
            }
            return state == "running" ? .running(pid: pid) : .loaded
        case 113: return .notLoaded
        default: return .unknown
        }
    }

    /// Lines of `"<label>" => disabled` (or `enabled`; older macOS prints `true` and `false`).
    static func parseDisabled(_ output: String) -> [String: Bool] {
        var disabled: [String: Bool] = [:]
        for line in output.split(whereSeparator: \.isNewline) {
            guard let match = line.trimmingCharacters(in: .whitespaces).wholeMatch(of: /"([^"]+)" => (\w+)/) else { continue }
            switch match.2 {
            case "disabled", "true": disabled[String(match.1)] = true
            case "enabled", "false": disabled[String(match.1)] = false
            default: continue
            }
        }
        return disabled
    }
}
