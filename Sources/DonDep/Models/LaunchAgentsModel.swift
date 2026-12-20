import Foundation
import Observation

/// The Launch Agents sheet: every agent with its state, and one confirmed action at a time, after which the list is
/// read again.
@MainActor @Observable
final class LaunchAgentsModel {
    private(set) var agents: [LaunchAgentManager.Agent] = []
    private(set) var isLoading = false
    /// The agent an action is running on.
    private(set) var busy: URL?
    private(set) var lastMessage: String?
    /// When the list was read; like a review, it is read again before acting once it is older than
    /// `CleanupPlan.lifetime`.
    @ObservationIgnored private var listedAt = Date.distantPast
    @ObservationIgnored private var isPreview = false

    var userAgents: [LaunchAgentManager.Agent] { agents.filter { $0.place == .user } }
    var sharedAgents: [LaunchAgentManager.Agent] { agents.filter { $0.place == .allUsers } }

    func load() async {
        guard !isPreview, !isLoading else { return }
        isLoading = true
        agents = await Task.detached { LaunchAgentManager(home: FileFacts.userHome).list() }.value
        listedAt = .now
        isLoading = false
    }

    func perform(_ action: LaunchAgentManager.Action, on agent: LaunchAgentManager.Agent) async {
        guard !isPreview, busy == nil, !isLoading else { return }
        let age = Date.now.timeIntervalSince(listedAt)
        guard age >= 0, age <= CleanupPlan.lifetime else {
            await load()
            lastMessage = String(localized: "This list was more than 10 minutes old, so CLMM read it again. Check the agent and try again.")
            return
        }
        busy = agent.url
        let running = ProcessStats.runningBundleIDs()
        let session = ActivitySession(module: .cleanup)
        let outcome = await Task.detached {
            LaunchAgentManager(home: FileFacts.userHome).perform(action, on: agent, runningBundleIDs: running, session: session)
        }.value
        agents = await Task.detached { LaunchAgentManager(home: FileFacts.userHome).list() }.value
        listedAt = .now
        lastMessage = Self.message(for: outcome, action: action, agent: agent.name)
        busy = nil
    }

    nonisolated static func message(for outcome: ReportOutcome, action: LaunchAgentManager.Action, agent: String) -> String {
        switch outcome {
        case .done:
            switch action {
            case .stop: String(localized: "Stopped \(agent). It starts again at your next login unless you disable it.")
            case .disable: String(localized: "Disabled \(agent). It won't start again until you enable it.")
            case .enable: String(localized: "Enabled \(agent). It starts at your next login, or when its app asks.")
            case .moveToTrash: String(localized: "Moved \(agent) to the Trash. Put it back from Activity if its app needs it.")
            }
        case .refused(let reason): String(localized: "\(agent): \(reason)")
        case .needsAdministrator: String(localized: "macOS needs an administrator to change \(agent).")
        case .failed: String(localized: "launchctl couldn't change \(agent).")
        }
    }

    #if DEBUG
    func applyPreview() {
        isPreview = true
        agents = PreviewFixtures.launchAgents
    }
    #endif
}
