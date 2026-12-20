import SwiftUI

/// Installers: disk images, installer packages and unfinished downloads left in Downloads, Desktop and home.
struct InstallersPane: View {
    @Bindable var model: InstallersModel
    @Binding var isConfirming: Bool
    @Environment(ActivityModel.self) private var activity
    @State private var cursor: URL?
    private let module = Module.largeFiles

    /// Where installers are looked for, as the user would type it.
    static let folders = "~/Downloads · ~/Desktop · ~"

    var body: some View {
        ZStack {
            switch model.phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "Find disk images, installer packages and unfinished downloads left in Downloads, on the Desktop and in your home folder. Nothing is selected until you choose."),
                            features: [("shippingbox.fill", String(localized: "Shows when an app of that name is installed")),
                                       ("eject.fill", String(localized: "Mounted images stay until you eject them")),
                                       ("arrow.down.circle.dotted", String(localized: "Unfinished downloads left for a week"))],
                            title: String(localized: "Installers"))
                    .transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking for installers…"),
                            detail: model.currentItem ?? Self.folders,
                            steps: [WorkStep(title: String(localized: "Items looked at"), symbol: "shippingbox.fill", state: .running,
                                             detail: model.scannedCount.formatted())])
                    .transition(.screen)
            case .results:
                review.transition(.screen)
            case .done:
                CompletionView(module: module, title: RemovalWords.title(count: model.lastRemovedCount),
                               amount: model.lastRemoved ?? 0, caption: RemovalWords.caption(count: model.lastRemovedCount),
                               message: activity.message(for: model.lastSession)
                                   ?? RemovalWords.message(failures: model.lastFailures, count: model.lastRemovedCount),
                               undo: activity.undoAction(for: model.lastSession), outcome: model.lastSession)
                    .transition(.screen)
            }
        }
        .animation(.screen, value: model.phase)
        .confirmationDialog("Move \(model.selectedItems.count) items to the Trash?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text("You can put them back from the Trash until you empty it.")
        }
    }

    private var review: some View {
        let installers = model.installers, partial = model.partialDownloads
        let all = installers + partial
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                if model.attached == nil {
                    WarningLabel(text: String(localized: "Can’t tell which disk images are mounted"), symbol: "eject.fill")
                        .help("hdiutil didn’t answer, so no disk image can be removed. Scan again.")
                }
                if !model.unreadable.isEmpty {
                    WarningLabel(text: String(localized: "Some folders couldn’t be opened"), symbol: "lock.fill")
                        .help(String(localized: "Allow access in System Settings › Privacy & Security › Files and Folders, then scan again.")
                              + "\n" + model.unreadable.map(\.abbreviatedPath).joined(separator: "\n"))
                }
                TablerIcon("info.circle").font(.app(12)).foregroundStyle(.inkGlyph)
                    .help("Unfinished downloads appear once left alone for 7 days, and stay put while their browser runs")
                    .accessibilityLabel("Unfinished downloads appear once left alone for 7 days, and stay put while their browser runs")
                Spacer(minLength: 0)
            }

            ZStack {
                if all.isEmpty {
                    EmptyPanelMessage(symbol: "shippingbox", title: "No installers, disk images or unfinished downloads",
                                      detail: String(localized: "CLMM looks in \(Self.folders), and in the folders inside Downloads."))
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            if !installers.isEmpty {
                                ListGroupTitle(title: String(localized: "Installers & Disk Images"))
                                rows(installers)
                            }
                            if !partial.isEmpty {
                                ListGroupTitle(title: String(localized: "Unfinished Downloads"),
                                               detail: String(localized: "Left unchanged for at least a week. Each stays put while the browser that makes it is running."))
                                rows(partial)
                            }
                        }
                        .padding(.vertical, 8)
                        .animation(.easeOut(duration: 0.2), value: all.map(\.id))
                    }
                    .listEdgeFade()
                    .keyboardList(all.map(\.url), cursor: $cursor, takesFocusOnAppear: true) { url in
                        if let item = all.first(where: { $0.url == url }) { model.toggle(item) }
                    }
                    .id(ListKey(model.sort))
                    .transition(.listSwap)
                }
            }
            .animation(.easeOut(duration: 0.18), value: ListKey(model.sort))
            .animation(.easeOut(duration: 0.18), value: all.isEmpty)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassPanel()
        }
        .selectionCommands { model.selectAll() } deselectAll: { model.deselectAll() }
    }

    @ViewBuilder private func rows(_ items: [InstallerItem]) -> some View {
        ForEach(items) { item in
            InstallerRow(item: item, hold: model.hold(for: item), isOn: model.selection.contains(item.url), theme: module.theme,
                         toggle: { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.toggle(item) } },
                         reveal: { NSWorkspace.shared.activateFileViewerSelecting([item.url]) })
                .listCursorRow(item.url)
                .revealInFinderMenu(item.url, canIgnore: true)
                .transition(.row)
        }
    }
}

private struct InstallerRow: View {
    let item: InstallerItem
    /// Why it can't be selected now, e.g. mounted.
    let hold: InstallerHold?
    let isOn: Bool
    let theme: ModuleTheme
    let toggle: () -> Void
    let reveal: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            SelectionCheck(state: isOn ? .on : .off, tint: theme.accent, action: toggle)
                .disabled(hold != nil)
                .opacity(hold == nil ? 1 : 0.35)
            Image(nsImage: OldDownloadsPane.icon(for: item.url, isFolder: item.isFolder))
                .resizable().frame(width: 28, height: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: DisplayName.sanitized(item.name).wrappingAfterDots)
                    .font(.app(13, .medium)).lineLimit(2).truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if let hold { NoteBadge(text: hold.note) }
                    Text(verbatim: Self.detail(item)).font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1)
                }
                RowSubtitle(detail: item.installedApp.map { String(localized: "An app named \($0) is installed") },
                            path: item.url.deletingLastPathComponent().abbreviatedPath)
            }
            Spacer(minLength: 12)
            Button("Show in Finder", action: reveal)
                .buttonStyle(PillButtonStyle())
                .opacity(isHovering ? 1 : 0)
                .accessibilityHidden(!isHovering)
            SizeText(bytes: item.size)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(RowHighlight(isSelected: isOn, isHovering: isHovering))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onTapGesture { if hold == nil || isOn { toggle() } }
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: Text("Show in Finder"), reveal)
        .help(Text(verbatim: hold?.message ?? DisplayName.sanitized(item.name)))
    }

    /// "Disk image · Added 5 months ago · last opened never", or for an unfinished download when it last changed.
    static func detail(_ item: InstallerItem) -> String {
        let when = item.kind == .partialDownload
            ? String(localized: "Last changed \(ListDate.string(item.modified))")
            : OldDownloadsPane.usage(of: item.dates, lastUse: item.lastUse)
        return "\(item.kind.title) · \(when)"
    }
}

extension InstallersPane {
    /// The main button of Installers; `confirm` asks before moving anything.
    static func footer(_ model: InstallersModel, activity: ActivityModel, confirm: @escaping () -> Void) -> ActionFooter {
        let module = Module.largeFiles
        switch model.phase {
        case .intro:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .scanning:
            return ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .results:
            let selected = model.selectedItems
            return ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                                caption: selected.isEmpty ? (model.items.isEmpty ? nil : String(localized: "Select items to remove"))
                                    : String(localized: "\(selected.count) selected · \(ByteFormat.string(model.selectedSize))"),
                                message: activity.message(for: model.lastSession) ?? model.lastMessage,
                                isEnabled: !selected.isEmpty,
                                reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil,
                                details: activity.message(for: model.lastSession) == nil ? model.lastFailures : []) {
                if model.reviewIsCurrent() { confirm() }
            }
        case .done:
            return ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                withAnimation(.screen) { model.dismissCompletion() }
            }
        }
    }
}

extension InstallersModel {
    var phase: SectionPhase { isScanning ? .scanning : lastRemoved != nil ? .done : hasScanned ? .results : .intro }
}
