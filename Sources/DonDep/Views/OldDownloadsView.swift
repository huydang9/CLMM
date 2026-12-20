import SwiftUI
import UniformTypeIdentifiers

/// Phases shared by the Old Downloads and iOS Backups views of Large & Old Files.
enum SectionPhase { case intro, scanning, results, done }

/// Old Downloads: top-level ~/Downloads items not opened for a while, judged by date added and last opened.
struct OldDownloadsPane: View {
    @Bindable var model: OldDownloadsModel
    @Binding var isConfirming: Bool
    @Environment(ActivityModel.self) private var activity
    @State private var cursor: URL?
    private let module = Module.largeFiles

    var body: some View {
        ZStack {
            switch model.phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "Find things in your Downloads folder that you haven’t opened in months, judged by when they arrived and when you last opened them. Nothing is selected until you choose."),
                            features: [("arrow.down.circle.fill", String(localized: "Files and folders, each as one item")),
                                       ("calendar.badge.clock", String(localized: "By last opened, not last modified")),
                                       ("trash.fill", String(localized: "Move to Trash"))],
                            title: String(localized: "Old Downloads"))
                    .transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking through Downloads…"),
                            detail: model.currentItem ?? String(localized: "macOS may ask for access to Downloads"),
                            steps: [WorkStep(title: String(localized: "Items looked at"), symbol: "arrow.down.doc.fill", state: .running,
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
        .confirmationDialog("Move \(model.selectedVisibleItems.count) items to the Trash?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text("You can put them back from the Trash until you empty it.")
        }
    }

    private var review: some View {
        let items = model.visibleItems
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                FilterLabel(title: "Not opened for") {
                    ChipPicker(options: OldDownloadsModel.ageOptions, selection: $model.age, title: \.title, tint: module.theme.accent)
                }
                TablerIcon("info.circle").font(.app(12)).foregroundStyle(.inkGlyph)
                    .help("Unfinished downloads are left out here; Installers lists the ones left alone for a week")
                    .accessibilityLabel("Unfinished downloads are left out here; Installers lists the ones left alone for a week")
                Spacer(minLength: 0)
            }

            ZStack {
                if items.isEmpty {
                    emptyState.transition(.opacity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(items) { item in
                                ReviewRow(title: item.name, detail: Self.usage(of: item), size: item.size,
                                          isOn: model.selection.contains(item.url), tint: module.theme.accent,
                                          icon: Self.icon(for: item.url, isFolder: item.isFolder)) { model.toggle(item.url) }
                                    .listCursorRow(item.url)
                                    .revealInFinderMenu(item.url, canIgnore: true)
                                    .transition(.row)
                            }
                        }
                        .padding(.vertical, 8)
                        .animation(.easeOut(duration: 0.2), value: items.map(\.id))
                    }
                    .listEdgeFade()
                    .keyboardList(items.map(\.url), cursor: $cursor, takesFocusOnAppear: true) { model.toggle($0) }
                    .id(ListKey(model.sort))
                    .transition(.listSwap)
                }
            }
            .animation(.easeOut(duration: 0.18), value: ListKey(model.sort))
            .animation(.easeOut(duration: 0.18), value: items.isEmpty)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassPanel()
        }
        .selectionCommands {
            model.selection.formUnion(model.visibleItems.map(\.url))
        } deselectAll: {
            model.selection.subtract(model.visibleItems.map(\.url))
        }
    }

    @ViewBuilder private var emptyState: some View {
        if model.isUnreadable {
            EmptyPanelMessage(symbol: "lock.fill", title: "CLMM can’t open your Downloads folder.",
                              detail: String(localized: "Allow access in System Settings › Privacy & Security › Files and Folders, then scan again."))
        } else {
            EmptyPanelMessage(symbol: "checkmark.circle", title: "Nothing in Downloads has gone unopened that long. Try a shorter time.")
        }
    }

    /// "Added 5 months ago · last opened never".
    static func usage(of item: OldDownload) -> String { usage(of: item.dates, lastUse: item.lastUse) }

    /// `lastUse` is shown when neither the date added nor the last opened is known.
    static func usage(of dates: UsageDates, lastUse: Date) -> String {
        func ago(_ date: Date) -> String { ListDate.string(date) }
        switch (dates.added, dates.lastOpened) {
        case let (added?, opened?): return String(localized: "Added \(ago(added)) · last opened \(ago(opened))")
        case let (added?, nil): return String(localized: "Added \(ago(added)) · last opened never")
        case let (nil, opened?): return String(localized: "Last opened \(ago(opened))")
        case (nil, nil): return String(localized: "Last used \(ago(lastUse))")
        }
    }

    /// The Finder icon, or one for the kind of item when it isn't on disk (preview data).
    static func icon(for url: URL, isFolder: Bool) -> NSImage {
        let path = url.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
        let type = isFolder ? UTType.folder : UTType(filenameExtension: url.pathExtension) ?? .data
        return NSWorkspace.shared.icon(for: type)
    }
}

extension OldDownloadsPane {
    /// The main button of Old Downloads; `confirm` asks before moving anything.
    static func footer(_ model: OldDownloadsModel, activity: ActivityModel, confirm: @escaping () -> Void) -> ActionFooter {
        let module = Module.largeFiles
        switch model.phase {
        case .intro:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .scanning:
            return ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .results:
            let selected = model.selectedVisibleItems
            return ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                                caption: selected.isEmpty ? String(localized: "Select items to remove")
                                    : String(localized: "\(selected.count) selected · \(ByteFormat.string(model.selectedVisibleSize))"),
                                message: activity.message(for: model.lastSession) ?? model.lastMessage,
                                isEnabled: !selected.isEmpty,
                                reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil) {
                if model.reviewIsCurrent() { confirm() }
            }
        case .done:
            return ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                withAnimation(.screen) { model.dismissCompletion() }
            }
        }
    }
}

extension OldDownloadsModel {
    var phase: SectionPhase { isScanning ? .scanning : lastRemoved != nil ? .done : hasScanned ? .results : .intro }
}
