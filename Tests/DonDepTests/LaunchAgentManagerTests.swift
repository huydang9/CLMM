import Foundation
import Testing
@testable import DonDep

struct LaunchAgentManagerTests {
    private let uid: uid_t = 501

    @Test func validatesLabels() {
        for label in ["com.vendor.updater", "homebrew.mxcl.postgresql@16", "org.foo.bar_baz-2", "a", "com.vendor.c++"] {
            #expect(LaunchAgentManager.isValidLabel(label), "\(label)")
        }
        for label in ["", "-x", ".hidden", "gui/501/com.vendor.x", "com.vendor x", "com.vendor;x", "com.vendor\nx", "com.véndor",
                      "$(reboot)", String(repeating: "a", count: 256)] {
            #expect(!LaunchAgentManager.isValidLabel(label), "\(label)")
        }
    }

    @Test func locksApplesOwnSharedAndUnsafeAgents() {
        typealias Manager = LaunchAgentManager
        #expect(Manager.lock(label: "com.vendor.agent", fileName: "com.vendor.agent.plist", place: .user) == nil)
        #expect(Manager.lock(label: "com.apple.something", fileName: "x.plist", place: .user) == .apple)
        #expect(Manager.lock(label: "com.vendor.x", fileName: "COM.APPLE.x.plist", place: .user) == .apple)
        #expect(Manager.lock(label: "com.huydang.DonDep.helper", fileName: "x.plist", place: .user) == .own)
        #expect(Manager.lock(label: "com.huydang.DonDep", fileName: "x.plist", place: .user) == .own)
        #expect(Manager.lock(label: "com.huydang.DonDepper", fileName: "x.plist", place: .user) == nil)
        #expect(Manager.lock(label: "com.vendor.agent", fileName: "com.vendor.agent.plist", place: .allUsers) == .administrator)
        #expect(Manager.lock(label: nil, fileName: "com.vendor.agent.plist", place: .user) == .unusableLabel)
        #expect(Manager.lock(label: "com.vendor agent", fileName: "x.plist", place: .user) == .unusableLabel)
    }

    @Test func readsLaunchctlState() {
        let running = "gui/501/com.vendor.agent = {\n\tactive count = 1\n\tpath = /Users/me/Library/LaunchAgents/x.plist\n"
            + "\tstate = running\n\n\tprogram = /x\n\tpid = 4242\n\tendpoints = {\n\t\tstate = active\n\t}\n}\n"
        #expect(LaunchAgentManager.state(fromPrint: .init(status: 0, output: running)) == .running(pid: 4242))
        let waiting = "gui/501/com.vendor.agent = {\n\tstate = not running\n\tsubsystem = {\n\t\tstate = running\n\t}\n}\n"
        #expect(LaunchAgentManager.state(fromPrint: .init(status: 0, output: waiting)) == .loaded)
        #expect(LaunchAgentManager.state(fromPrint: .init(status: 113, output: "", error: "Could not find service")) == .notLoaded)
        #expect(LaunchAgentManager.state(fromPrint: .init(status: 5, output: "")) == .unknown)
        #expect(LaunchAgentManager.state(fromPrint: nil) == .unknown)
    }

    @Test func readsDisabledServices() {
        let output = "\n\tdisabled services = {\n\t\t\"com.vendor.off\" => disabled\n\t\t\"com.vendor.on\" => enabled\n"
            + "\t\t\"org.old.style\" => true\n\t\t\"org.old.on\" => false\n\t\t\"weird\" => maybe\n\t}\n"
        #expect(LaunchAgentManager.parseDisabled(output) == ["com.vendor.off": true, "com.vendor.on": false, "org.old.style": true,
                                                             "org.old.on": false])
    }

    @Test func findsTheAppAnAgentBelongsTo() throws {
        let home = try TemporaryDirectory()
        let bundle = home.path("Support/Updater.app")
        try FileManager.default.createDirectory(at: bundle.appending(path: "Contents/MacOS"), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleName": "Vendor Updater", "CFBundleIdentifier": "com.vendor.Updater"],
                                           format: .xml, options: 0).write(to: bundle.appending(path: "Contents/Info.plist"))
        let apps = [InstalledApp(url: URL(filePath: "/Applications/Vendor.app"), name: "Vendor", bundleID: "com.vendor.App", version: nil),
                    InstalledApp(url: URL(filePath: "/Applications/Vendor Pro.app"), name: "Vendor Pro", bundleID: "com.vendor.App.Pro", version: nil)]
        typealias Agent = LaunchAgentScanner.Agent
        func owner(_ agent: Agent) -> [String?]? { LaunchAgentManager.owner(of: agent, apps: apps).map { [$0.0, $0.1] } }

        #expect(owner(Agent(label: "x.y.z", program: nil, associatedBundleIDs: ["com.vendor.app"])) == ["Vendor", "com.vendor.App"])
        // The longest bundle ID the label starts with.
        #expect(owner(Agent(label: "com.vendor.App.Pro.helper", program: nil)) == ["Vendor Pro", "com.vendor.App.Pro"])
        #expect(owner(Agent(label: "com.vendor.AppStore", program: nil)) == nil)
        let program = bundle.appending(path: "Contents/MacOS/Updater").path(percentEncoded: false)
        #expect(owner(Agent(label: "com.other.agent", program: program)) == ["Vendor Updater", "com.vendor.Updater"])
        #expect(owner(Agent(label: "com.other.agent", program: "/Applications/Gone.app/Contents/MacOS/gone")) == ["Gone", nil])
        #expect(owner(Agent(label: "com.other.agent", program: nil, associatedBundleIDs: ["com.gone.App"])) == ["com.gone.App", "com.gone.App"])
        #expect(owner(Agent(label: "com.other.agent", program: "/usr/local/bin/tool")) == nil)

        #expect(LaunchAgentManager.appBundle(containing: "/Applications/A.app/Contents/Helpers/B.app/Contents/MacOS/b") == "/Applications/A.app")
        #expect(LaunchAgentManager.appBundle(containing: "/Applications/A.app") == nil)
        #expect(LaunchAgentManager.appBundle(containing: "A.app/Contents/MacOS/a") == nil)
    }

    @Test func parsesAssociatedBundleIdentifiers() throws {
        let one = try PropertyListSerialization.data(fromPropertyList: ["Label": "a.b.c", "AssociatedBundleIdentifiers": "com.vendor.App"],
                                                     format: .binary, options: 0)
        #expect(LaunchAgentScanner.parse(one)?.associatedBundleIDs == ["com.vendor.App"])
        let several = try PropertyListSerialization.data(fromPropertyList: ["Label": "a.b.c", "AssociatedBundleIdentifiers": ["x.y.z", 3]],
                                                         format: .xml, options: 0)
        #expect(LaunchAgentScanner.parse(several)?.associatedBundleIDs == ["x.y.z"])
    }

    /// Holds the temporary home for as long as a test uses the manager.
    private struct Fixture {
        let home: TemporaryDirectory
        let folder: URL
        let tools: FakeTools
        let manager: LaunchAgentManager
    }

    /// A home with four agents of yours, one for all users, and launchctl answering for them.
    private func fixture() throws -> Fixture {
        let home = try TemporaryDirectory()
        let system = home.path("SystemLaunchAgents")
        let folder = home.path(LaunchAgentScanner.folder)
        for url in [folder, system] { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        let present = try home.write(bytes: 10, to: "Tools/agent").path(percentEncoded: false)
        let plists: [(URL, [String: Any])] = [
            (folder.appending(path: "com.vendor.agent.plist"), ["Label": "com.vendor.agent", "ProgramArguments": [present, "--run"],
                                                                "AssociatedBundleIdentifiers": ["com.vendor.App"]]),
            (folder.appending(path: "com.vendor.gone.plist"), ["Label": "com.vendor.gone", "Program": home.path("Gone/tool").path(percentEncoded: false)]),
            (folder.appending(path: "com.apple.thing.plist"), ["Label": "com.apple.thing", "Program": "/usr/libexec/thing"]),
            (folder.appending(path: "bad.plist"), ["Label": "bad label", "Program": present]),
            (system.appending(path: "com.vendor.shared.plist"), ["Label": "com.vendor.shared", "Program": present]),
        ]
        for (url, plist) in plists {
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
        }
        try Data("not a plist".utf8).write(to: folder.appending(path: "junk.plist"))
        let tools = FakeTools()
        tools.answer(["print-disabled", "gui/501"], output: "disabled services = {\n\t\"com.vendor.gone\" => disabled\n}\n")
        tools.answer(["print", "gui/501/com.vendor.agent"], output: "gui/501/com.vendor.agent = {\n\tstate = running\n\tpid = 77\n}\n")
        tools.answer(["print", "gui/501/com.vendor.gone"], status: 113)
        tools.answer(["print", "gui/501/com.vendor.shared"], output: "gui/501/com.vendor.shared = {\n\tstate = waiting\n}\n")
        for verb in ["bootout", "disable", "enable"] {
            for label in ["com.vendor.agent", "com.vendor.gone"] { tools.answer([verb, "gui/501/\(label)"]) }
        }
        let apps = [InstalledApp(url: URL(filePath: "/Applications/Vendor.app"), name: "Vendor", bundleID: "com.vendor.App", version: nil)]
        var manager = LaunchAgentManager(home: home.url, runner: tools.runner, uid: uid, systemFolder: system.path(percentEncoded: false),
                                         installedApps: { apps })
        let trash = home.path(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        manager.moveToTrash = { url in
            let destination = trash.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        }
        return Fixture(home: home, folder: folder, tools: tools, manager: manager)
    }

    private func policy(_ home: TemporaryDirectory) -> RemovalPolicy {
        var policy = RemovalPolicy(home: home.url)
        policy.exclusions = .none
        return policy
    }

    @Test func listsEveryAgentWithItsState() throws {
        let fixture = try fixture()
        let (tools, manager) = (fixture.tools, fixture.manager)
        let agents = manager.list()
        #expect(agents.map(\.name) == ["bad label", "com.apple.thing", "com.vendor.agent", "com.vendor.gone", "com.vendor.shared"])
        let agent = try #require(agents.first { $0.label == "com.vendor.agent" })
        #expect(agent.state == .running(pid: 77))
        #expect(agent.app == "Vendor")
        #expect(agent.lock == nil)
        #expect(!agent.isProgramMissing)
        let gone = try #require(agents.first { $0.label == "com.vendor.gone" })
        #expect(gone.state == .notLoaded)
        #expect(gone.isDisabled)
        #expect(gone.isProgramMissing)
        #expect(agents.first { $0.label == "com.vendor.shared" }?.place == .allUsers)
        #expect(agents.first { $0.label == "com.vendor.shared" }?.lock == .administrator)
        #expect(agents.first { $0.label == "com.vendor.shared" }?.state == .loaded)
        #expect(agents.first { $0.label == "com.apple.thing" }?.lock == .apple)
        #expect(agents.first { $0.name == "bad label" }?.lock == .unusableLabel)
        // An unusable label never reaches launchctl.
        #expect(!tools.calls.contains { $0.contains { $0.contains("bad label") } })

        let report = try #require(manager.report())
        #expect(report.detail == "5 agents · 2 loaded")
    }

    @Test func stopsDisablesAndEnablesByExactTarget() throws {
        let fixture = try fixture()
        let (tools, manager) = (fixture.tools, fixture.manager)
        let agent = try #require(manager.list().first { $0.label == "com.vendor.agent" })
        #expect(manager.perform(.stop, on: agent, runningBundleIDs: []) == .done)
        #expect(tools.calls.last == [LaunchAgentManager.launchctl, "bootout", "gui/501/com.vendor.agent"])
        #expect(manager.perform(.disable, on: agent, runningBundleIDs: []) == .done)
        #expect(tools.calls.last == [LaunchAgentManager.launchctl, "disable", "gui/501/com.vendor.agent"])
        #expect(manager.perform(.enable, on: agent, runningBundleIDs: []) == .done)
        #expect(tools.calls.last == [LaunchAgentManager.launchctl, "enable", "gui/501/com.vendor.agent"])

        let gone = try #require(manager.list().first { $0.label == "com.vendor.gone" })
        #expect(manager.perform(.stop, on: gone, runningBundleIDs: []) == .refused("It isn't loaded."))
        #expect(!tools.called(["bootout", "gui/501/com.vendor.gone"]))

        tools.answer(["disable", "gui/501/com.vendor.agent"], status: 1, error: "Disable failed: 1: Operation not permitted")
        #expect(manager.perform(.disable, on: agent, runningBundleIDs: []) == .needsAdministrator)
        tools.answer(["enable", "gui/501/com.vendor.agent"], status: 37, error: "Something else")
        #expect(manager.perform(.enable, on: agent, runningBundleIDs: []) == .failed)
    }

    @Test func neverChangesLockedOrChangedAgents() throws {
        let fixture = try fixture()
        let (folder, tools, manager) = (fixture.folder, fixture.tools, fixture.manager)
        let agents = manager.list()
        let before = tools.calls.count
        for locked in agents where locked.lock != nil {
            for action in [LaunchAgentManager.Action.stop, .disable, .enable, .moveToTrash] {
                if case .refused = manager.perform(action, on: locked, runningBundleIDs: []) {} else { Issue.record("\(locked.name) \(action)") }
            }
        }
        #expect(tools.calls.count == before)

        // Rewritten since the list was read: a different label now, and nothing runs.
        let agent = try #require(agents.first { $0.label == "com.vendor.agent" })
        try PropertyListSerialization.data(fromPropertyList: ["Label": "com.vendor.other", "Program": "/x"], format: .xml, options: 0)
            .write(to: folder.appending(path: "com.vendor.agent.plist"))
        #expect(manager.perform(.stop, on: agent, runningBundleIDs: []) == .refused("It changed after the list was read. Look again."))
        #expect(tools.calls.count == before)
        try FileManager.default.removeItem(at: folder.appending(path: "com.vendor.agent.plist"))
        #expect(manager.perform(.stop, on: agent, runningBundleIDs: []) == .refused("It no longer exists."))
    }

    @Test func movesOnlyTheReviewedPlistToTheTrashAfterStoppingIt() throws {
        let fixture = try fixture()
        let (home, folder, tools, manager) = (fixture.home, fixture.folder, fixture.tools, fixture.manager)
        let agents = manager.list()
        let agent = try #require(agents.first { $0.label == "com.vendor.agent" })
        let plist = folder.appending(path: "com.vendor.agent.plist")

        // Its app is running: nothing happens.
        #expect(manager.perform(.moveToTrash, on: agent, runningBundleIDs: ["com.vendor.app"], policy: policy(home))
            == .refused("Vendor is running. Quit it first."))
        #expect(FileManager.default.fileExists(atPath: plist.path(percentEncoded: false)))

        #expect(manager.perform(.moveToTrash, on: agent, runningBundleIDs: [], policy: policy(home)) == .done)
        #expect(tools.called(["bootout", "gui/501/com.vendor.agent"]))
        #expect(!FileManager.default.fileExists(atPath: plist.path(percentEncoded: false)))
        #expect(FileManager.default.fileExists(atPath: home.path(".Trash/com.vendor.agent.plist").path(percentEncoded: false)))

        // Not loaded: no bootout, straight to the Trash.
        let gone = try #require(agents.first { $0.label == "com.vendor.gone" })
        #expect(manager.perform(.moveToTrash, on: gone, runningBundleIDs: [], policy: policy(home)) == .done)
        #expect(!tools.called(["bootout", "gui/501/com.vendor.gone"]))

        // A bootout that fails keeps the plist where it is.
        let other = try self.fixture()
        other.tools.answer(["bootout", "gui/501/com.vendor.agent"], status: 5, error: "Boot-out failed: 5: Input/output error")
        let loaded = try #require(other.manager.list().first { $0.label == "com.vendor.agent" })
        #expect(other.manager.perform(.moveToTrash, on: loaded, runningBundleIDs: [], policy: policy(other.home)) == .failed)
        #expect(FileManager.default.fileExists(atPath: other.folder.appending(path: "com.vendor.agent.plist").path(percentEncoded: false)))
    }

    @Test func removalReachesOnlyPlistsDirectlyInLaunchAgents() throws {
        let home = try TemporaryDirectory()
        let plist = try home.write(bytes: 100, to: "Library/LaunchAgents/com.vendor.agent.plist")
        let nested = try home.write(bytes: 100, to: "Library/LaunchAgents/sub/com.vendor.agent.plist")
        let other = try home.write(bytes: 100, to: "Library/LaunchAgents/notes.txt")
        let outside = try home.write(bytes: 100, to: "Library/Preferences/com.vendor.agent.plist")
        var policy = policy(home)
        #expect(policy.check(plist, scope: .launchAgent, reviewed: Fingerprint(url: plist)) == .outsideAllowedFolders)
        for url in [plist, nested, other, outside] { policy.allowedItems.insert(url.path(percentEncoded: false)) }
        #expect(policy.check(plist, scope: .launchAgent, reviewed: Fingerprint(url: plist)) == nil)
        #expect(policy.check(plist, scope: .launchAgent, reviewed: Fingerprint(url: plist), permanently: true) == .outsideAllowedFolders)
        for url in [nested, other, outside] {
            #expect(policy.check(url, scope: .launchAgent, reviewed: Fingerprint(url: url)) == .outsideAllowedFolders, "\(url.path)")
        }
        let link = home.path("Library/LaunchAgents/linked.plist")
        try FileManager.default.linkItem(at: plist, to: link)
        policy.allowedItems.insert(link.path(percentEncoded: false))
        #expect(policy.check(link, scope: .launchAgent, reviewed: Fingerprint(url: link)) == .hardLinked)
    }

    @Test func describesWhatHappened() {
        #expect(LaunchAgentsModel.message(for: .done, action: .stop, agent: "com.vendor.agent").hasPrefix("Stopped com.vendor.agent."))
        #expect(LaunchAgentsModel.message(for: .refused("It isn't loaded."), action: .stop, agent: "a.b") == "a.b: It isn't loaded.")
        #expect(LaunchAgentsModel.message(for: .needsAdministrator, action: .disable, agent: "a.b") == "macOS needs an administrator to change a.b.")
    }
}
