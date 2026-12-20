import SwiftUI
import UniformTypeIdentifiers

/// Leftovers: support files of apps that are no longer installed, one entry per app, nothing selected until you choose.
struct RemovedAppsPane: View {
    @Bindable var model: RemovedAppsModel
    @Binding var isConfirming: Bool
    @Environment(ActivityModel.self) private var activity
    @State private var itemCursor: URL?
    private let module = Module.applications

    var body: some View {
        ZStack {
            switch model.phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "Find the support files of apps you deleted by dragging them to the Trash. Nothing is selected until you choose."),
                            features: [("folder.badge.questionmark", String(localized: "Files of apps that are gone")),
                                       ("checkmark.shield.fill", String(localized: "Never Apple's or an installed app's")),
                                       ("calendar.badge.clock", String(localized: "Unchanged for \(RemovedAppFinder.minimumIdleDays) days or more"))],
                            title: String(localized: "Leftovers"))
                    .transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking for leftovers…"), detail: model.currentItem ?? "~/Library")
                    .transition(.screen)
            case .results, .done:
                review.transition(.screen)
            }
        }
        .animation(.screen, value: model.phase)
        .safeAreaInset(edge: .top, spacing: 0) {
            if model.phase != .scanning { FullDiskAccessBanner(theme: module.theme) }
        }
        .confirmationDialog("Move \(model.selectedItems.count) items to the Trash?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text(confirmation)
        }
    }

    private var confirmation: String {
        var text = String(localized: "Each item is checked again first, and an app's files are left alone if it was installed or opened since the scan. You can put them back from the Trash until you empty it.")
        let resets = model.selectedPrivacyResets.map { DisplayName.sanitized($0.name) }
        if !resets.isEmpty {
            text += " " + String(localized: "The privacy permissions of \(ListFormatter.localizedString(byJoining: resets)) are reset too.")
        }
        return text
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let focused = model.focusedApp {
                MasterDetail {
                    ScrollView {
                        VStack(spacing: 4) {
                            ForEach(model.apps) { app in
                                RemovedAppRow(app: app, isFocused: app.id == focused.id, selectedSize: model.selectedSize(in: app),
                                              state: model.checkState(of: app), toggle: { model.toggle(app) },
                                              focus: { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.focusedID = app.id } })
                                    .listCursorRow(app.id, cornerRadius: 12, inset: 0)
                            }
                        }
                        .padding(8)
                    }
                    .scrollIndicators(.never)
                    .listEdgeFade()
                    .keyboardList(model.apps.map(\.id), cursor: $model.focusedID) { id in
                        if let app = model.apps.first(where: { $0.id == id }) { model.toggle(app) }
                    }
                    .glassPanel()

                    detail(focused)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .glassPanel()
                }
            } else {
                EmptyPanelMessage(symbol: "checkmark.circle", title: "No leftovers of removed apps",
                                  detail: String(localized: "Files changed in the last \(RemovedAppFinder.minimumIdleDays) days, and anything an installed app may use, are never listed."))
                    .glassPanel()
            }
        }
        .selectionCommands {
            model.selection.formUnion(model.apps.flatMap(\.items).map(\.url))
        } deselectAll: {
            model.selection.removeAll()
        }
    }

    private func detail(_ app: RemovedApp) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 14) {
                Image(nsImage: Self.appIcon).resizable().frame(width: 44, height: 44).opacity(0.85).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(DisplayName.sanitized(app.name)).font(.app(18, .semibold)).lineLimit(1)
                        .help(DisplayName.sanitized(app.name))
                    // The ID and the date each have a line, so neither is cut.
                    VStack(alignment: .leading, spacing: 2) {
                        if app.name != app.bundleID {
                            Text(verbatim: app.bundleID).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                                .help(app.bundleID)
                        }
                        if let changed = app.lastChange {
                            Text("Last changed \(ListDate.string(changed))").lineLimit(1)
                        }
                    }
                    .font(.app(12)).foregroundStyle(.inkSecondary)
                    Label(String(localized: "No installed app uses these files. Check that you no longer need them before removing.").keepingLastWordsTogether,
                          tabler: "exclamationmark.triangle.fill")
                        .font(.app(12, .medium)).foregroundStyle(Color.warningText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 2)
                    // Only while a copy is in the Trash, which is how tccutil finds the app.
                    if app.canResetPrivacy {
                        OptionToggle(title: String(localized: "Also reset its privacy permissions"),
                                     detail: String(localized: "When you remove its files, macOS forgets the camera, microphone, screen recording and file access it had."),
                                     isOn: model.privacyResets.contains(app.id), tint: module.theme.accent) { model.togglePrivacyReset(app) }
                            .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SelectionCheck(state: model.checkState(of: app), tint: module.theme.accent) { model.toggle(app) }
            }
            .padding(18)
            Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(app.items) { item in
                        ReviewRow(title: item.name, path: SupportFileText.folder(of: item.url),
                                  note: item.note, noteTint: Color.inkNote, size: item.size,
                                  isOn: model.selection.contains(item.url), tint: module.theme.accent,
                                  symbol: SupportFileText.symbol(of: item)) { model.toggle(item.url) }
                            .listCursorRow(item.url)
                            .revealInFinderMenu(item.url, canIgnore: true)
                    }
                }
                .padding(.vertical, 8)
            }
            .listEdgeFade()
            .id(app.id)
            .transition(.opacity)
            // Outside the list's identity, so picking another app doesn't pull the keyboard back here.
            .keyboardList(app.items.map(\.url), cursor: $itemCursor, takesFocusOnAppear: true) { model.toggle($0) }
        }
    }

    /// The generic app icon: the app itself is gone.
    static let appIcon = NSWorkspace.shared.icon(for: .applicationBundle)
}

private struct RemovedAppRow: View {
    let app: RemovedApp
    let isFocused: Bool
    let selectedSize: Int64
    let state: CheckState
    let toggle: () -> Void
    let focus: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            SelectionCheck(state: state, tint: ModuleTheme.applications.accent, action: toggle)
            Image(nsImage: RemovedAppsPane.appIcon).resizable().frame(width: 32, height: 32).opacity(0.85).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayName.sanitized(app.name).wrappingAfterDots).font(.app(14, .semibold)).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(DisplayName.sanitized(app.name))
                Group {
                    if selectedSize == 0 {
                        Text(String(localized: "\(app.items.count) items"))
                    } else {
                        HStack(spacing: 3) {
                            AnimatedBytes(value: Double(selectedSize)).animation(.easeOut(duration: 0.4), value: selectedSize)
                            Text("selected")
                        }
                    }
                }
                .font(.app(11))
                .foregroundStyle(.inkSecondary)
            }
            .layoutPriority(1)
            Spacer(minLength: 4)
            Text(ByteFormat.string(app.size)).font(.app(12, .medium)).monospacedDigit()
                .foregroundStyle(Color.ink)
                .fixedSize()
        }
        .padding(10)
        .background { RowHighlight(isSelected: isFocused, isHovering: isHovering) }
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isFocused ? [.isSelected] : [])
        .onTapGesture(perform: focus)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
    }
}

extension RemovedAppsPane {
    /// The main button of Leftovers; `confirm` asks before moving anything.
    static func footer(_ model: RemovedAppsModel, activity: ActivityModel, confirm: @escaping () -> Void) -> ActionFooter {
        let module = Module.applications
        switch model.phase {
        case .intro:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .scanning:
            return ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .results, .done:
            let selected = model.selectedItems
            return ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                                caption: selected.isEmpty ? String(localized: "Select files to remove")
                                    : String(localized: "\(selected.count) selected · \(ByteFormat.string(model.selectedSize))"),
                                message: activity.message(for: model.lastSession) ?? model.lastMessage,
                                isEnabled: !selected.isEmpty,
                                reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil,
                                details: activity.message(for: model.lastSession) == nil ? model.lastFailures : []) {
                if model.reviewIsCurrent() { confirm() }
            }
        }
    }
}

extension RemovedAppsModel {
    var phase: SectionPhase { isScanning ? .scanning : hasScanned ? .results : .intro }
}
