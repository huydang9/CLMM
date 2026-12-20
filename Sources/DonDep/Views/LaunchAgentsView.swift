import SwiftUI

/// Every Launch Agent, opened from Cleanup's Launch Agents row: what each belongs to, whether it is running or disabled,
/// and Stop, Disable/Enable and Move to Trash, each confirmed. Apple's, CLMM's own and all users' agents are only shown.
struct LaunchAgentsSheet: View {
    let theme: ModuleTheme
    @State private var model = LaunchAgentsModel()
    @State private var pending: Pending?
    @Environment(\.dismiss) private var dismiss

    struct Pending: Identifiable {
        let action: LaunchAgentManager.Action
        let agent: LaunchAgentManager.Agent
        var id: String { "\(action)\(agent.url.path(percentEncoded: false))" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                GlossyIcon(symbol: "gearshape.2.fill", theme: theme, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Launch Agents").font(.app(20, .semibold))
                    Text("Background helpers apps start when you log in. Stopping or disabling one turns off what it does for its app, such as updates or sync.")
                        .font(.app(12))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    section(String(localized: "Yours"), agents: model.userAgents)
                    if !model.sharedAgents.isEmpty {
                        section(String(localized: "For all users (needs an administrator)"), agents: model.sharedAgents)
                    }
                }
                .padding(8)
            }
            .overlay {
                if model.isLoading && model.agents.isEmpty {
                    ProgressView().controlSize(.small)
                } else if model.agents.isEmpty {
                    Text("No Launch Agents").font(.app(13)).foregroundStyle(.inkSecondary)
                }
            }
            .frame(height: 400)
            .scrollIndicators(.never)
            .listEdgeFade()
            .glassPanel(cornerRadius: 14)

            HStack(spacing: 10) {
                if let message = model.lastMessage {
                    Text(verbatim: message).font(.app(12)).foregroundStyle(.inkSecondary)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        .transition(.opacity)
                }
                Spacer()
                Button("Refresh") { Task { await model.load() } }
                    .buttonStyle(PillButtonStyle())
                    .disabled(model.isLoading || model.busy != nil)
                Button("Done") { dismiss() }
                    .buttonStyle(PillButtonStyle(tint: theme.accent))
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 900)
        .background {
            LinearGradient(colors: [theme.top, theme.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
        .animation(.easeOut(duration: 0.2), value: model.lastMessage)
        .task {
            #if DEBUG
            if PreviewLaunch.current != nil { model.applyPreview(); return }
            #endif
            await model.load()
        }
        .confirmationDialog(pending.map(Self.title) ?? "", isPresented: isConfirming, presenting: pending) { pending in
            Button(Self.button(pending.action), role: pending.action == .enable ? nil : .destructive) {
                Task { await model.perform(pending.action, on: pending.agent) }
            }
        } message: { pending in
            Text(Self.message(pending))
        }
    }

    private var isConfirming: Binding<Bool> {
        Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })
    }

    @ViewBuilder
    private func section(_ title: String, agents: [LaunchAgentManager.Agent]) -> some View {
        Text(verbatim: title)
            .font(.app(11, .semibold))
            .foregroundStyle(.inkTertiary)
            .padding(.horizontal, 10)
            .padding(.top, 8)
        ForEach(agents) { agent in
            AgentRow(agent: agent, theme: theme, isBusy: model.busy == agent.url,
                     isEnabled: model.busy == nil && !model.isLoading) { pending = Pending(action: $0, agent: agent) }
        }
    }

    static func title(_ pending: Pending) -> String {
        let name = DisplayName.sanitized(pending.agent.name)
        return switch pending.action {
        case .stop: String(localized: "Stop \(name)?")
        case .disable: String(localized: "Disable \(name)?")
        case .enable: String(localized: "Enable \(name)?")
        case .moveToTrash: String(localized: "Move \(name) to the Trash?")
        }
    }

    static func button(_ action: LaunchAgentManager.Action) -> String {
        switch action {
        case .stop: String(localized: "Stop")
        case .disable: String(localized: "Disable")
        case .enable: String(localized: "Enable")
        case .moveToTrash: String(localized: "Move to Trash")
        }
    }

    static func message(_ pending: Pending) -> String {
        let app = pending.agent.app.map(DisplayName.sanitized) ?? String(localized: "Its app")
        return switch pending.action {
        case .stop:
            String(localized: "launchctl stops the agent now. It starts again at your next login, or when \(app) asks for it, unless you disable it.")
        case .disable:
            String(localized: "launchctl keeps the agent from starting, at login or on request, until you enable it. If it is running, it runs until you stop it or log out.")
        case .enable:
            String(localized: "launchctl lets the agent start again at your next login, or when \(app) asks for it.")
        case .moveToTrash:
            String(localized: "CLMM stops the agent, then moves its .plist to the Trash; it is checked again first. \(app) may add it back the next time it opens.")
        }
    }
}

private struct AgentRow: View {
    let agent: LaunchAgentManager.Agent
    let theme: ModuleTheme
    let isBusy: Bool
    let isEnabled: Bool
    let act: (LaunchAgentManager.Action) -> Void

    var body: some View {
        HStack(spacing: 12) {
            GlossyIcon(symbol: agent.place == .user ? "gearshape.fill" : "lock.fill", theme: theme, size: 28)
                .opacity(agent.lock == nil ? 1 : 0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: DisplayName.sanitized(agent.name))
                    .font(.app(13, .semibold)).lineLimit(1).truncationMode(.middle)
                Text(verbatim: agent.app.map(DisplayName.sanitized) ?? String(localized: "No app found"))
                    .font(.app(11)).foregroundStyle(.inkSecondary).lineLimit(1)
                Text(verbatim: DisplayName.sanitized(agent.program.map { URL(filePath: $0).abbreviatedPath } ?? agent.url.abbreviatedPath))
                    .font(.app(10)).foregroundStyle(.inkTertiary).lineLimit(1).truncationMode(.head)
                    .help(Text(verbatim: agent.program ?? agent.url.path(percentEncoded: false)))
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                badge(stateTitle, tint: agent.isLoaded ? Color.success : Color.inkNote)
                if agent.isDisabled { badge(String(localized: "Disabled"), tint: .warning) }
                if agent.isProgramMissing { badge(String(localized: "Program missing"), tint: .warning) }
            }
            .fixedSize()
            if let lock = agent.lock {
                Text(verbatim: LaunchAgentManager.lockNote(lock))
                    .font(.app(11)).foregroundStyle(.inkTertiary)
                    .fixedSize()
            } else {
                HStack(spacing: 6) {
                    if isBusy { ProgressView().controlSize(.small) }
                    Button("Stop…") { act(.stop) }
                        .disabled(!agent.isLoaded && agent.state != .unknown)
                    Button(agent.isDisabled ? String(localized: "Enable…") : String(localized: "Disable…")) {
                        act(agent.isDisabled ? .enable : .disable)
                    }
                    Button("Move to Trash…") { act(.moveToTrash) }
                }
                .buttonStyle(PillButtonStyle())
                .disabled(!isEnabled)
                .fixedSize()
            }
        }
        .padding(10)
        .accessibilityElement(children: .contain)
    }

    private var stateTitle: String {
        switch agent.state {
        case .running: String(localized: "Running")
        case .loaded: String(localized: "Loaded")
        case .notLoaded: String(localized: "Not loaded")
        case .unknown: String(localized: "Unknown")
        }
    }

    private func badge(_ title: String, tint: Color) -> some View {
        Text(verbatim: title)
            .font(.app(10, .semibold))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .foregroundStyle(tint)
            .background(Capsule().fill(tint.opacity(0.14)))
    }
}
