import SwiftUI

struct LargeFilesView: View {
    @Environment(LargeFilesModel.self) private var model
    @Environment(ActivityModel.self) private var activity
    /// The section whose removal waits for confirmation.
    @State private var confirming: LargeFilesModel.Section?
    @State private var cursor: URL?
    private let module = Module.largeFiles

    private enum Phase { case intro, scanning, results, done }

    private var phase: Phase {
        if model.isScanning { return .scanning }
        if model.lastRemoved != nil { return .done }
        if model.hasScanned { return .results }
        return .intro
    }

    var body: some View {
        @Bindable var model = model
        ModuleScaffold {
            ChipPicker(options: LargeFilesModel.Section.allCases, selection: $model.section, title: \.title, tint: module.theme.accent)
        } content: {
            // The header stays put across sections: only its figures roll. Only the part below it changes section.
            VStack(alignment: .leading, spacing: 16) {
                if let header {
                    header.transition(.opacity)
                }
                ZStack {
                    switch model.section {
                    case .largeAndOld: largeAndOld.transition(.screen)
                    case .downloads:
                        OldDownloadsPane(model: model.downloads, isConfirming: confirmation(for: .downloads)).transition(.screen)
                    case .installers:
                        InstallersPane(model: model.installers, isConfirming: confirmation(for: .installers)).transition(.screen)
                    case .backups:
                        DeviceBackupsPane(model: model.backups, isConfirming: confirmation(for: .backups)).transition(.screen)
                    case .models:
                        LocalModelsPane(model: model.models, isConfirming: confirmation(for: .models)).transition(.screen)
                    case .cloud:
                        CloudFilesPane(model: model.cloud, isConfirming: confirmation(for: .cloud)).transition(.screen)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(.section, value: model.section)
            .animation(.screen, value: header == nil)
        } footer: {
            // One footer for every section: the main button stays, its caption changes.
            footer
        }
        .confirmationDialog("Move \(model.selectedVisibleFiles.count) files to the Trash?", isPresented: confirmation(for: .largeAndOld)) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text("You can put them back from the Trash until you empty it.")
        }
    }

    private func confirmation(for section: LargeFilesModel.Section) -> Binding<Bool> {
        Binding { confirming == section } set: { if !$0 { confirming = nil } }
    }

    // MARK: Header

    /// The results header of the section in front, or nil when it isn't showing results.
    private var header: SectionHeader? {
        @Bindable var model = model
        switch model.section {
        case .largeAndOld:
            guard phase == .results else { return nil }
            let files = model.visibleFiles
            return SectionHeader(value: files.count, caption: String(localized: "files · \(ByteFormat.string(files.reduce(0) { $0 + $1.size }))"),
                                 undo: activity.undoAction(for: model.lastSession), sort: $model.sort, theme: module.theme) {
                Task { await model.scan() }
            }
        case .downloads:
            @Bindable var downloads = model.downloads
            guard downloads.phase == .results else { return nil }
            let items = downloads.visibleItems
            return SectionHeader(value: items.count, caption: String(localized: "items · \(ByteFormat.string(items.reduce(0) { $0 + $1.size }))"),
                                 undo: activity.undoAction(for: downloads.lastSession), sort: $downloads.sort, theme: module.theme) {
                Task { await downloads.scan() }
            }
        case .installers:
            @Bindable var installers = model.installers
            guard installers.phase == .results else { return nil }
            return SectionHeader(value: installers.items.count, caption: String(localized: "items · \(ByteFormat.string(installers.totalSize))"),
                                 undo: activity.undoAction(for: installers.lastSession), sort: $installers.sort, theme: module.theme) {
                Task { await installers.scan() }
            }
        case .backups:
            let backups = model.backups
            guard backups.phase == .results, !backups.needsFullDiskAccess else { return nil }
            return SectionHeader(value: backups.backups.count, caption: String(localized: "backups · \(ByteFormat.string(backups.totalSize))"),
                                 undo: activity.undoAction(for: backups.lastSession), sort: nil, theme: module.theme) {
                Task { await backups.scan() }
            }
        case .models:
            @Bindable var models = model.models
            guard models.phase == .results else { return nil }
            return SectionHeader(value: models.visibleModels.count, caption: String(localized: "models · \(ByteFormat.string(models.totalSize))"),
                                 undo: activity.undoAction(for: models.lastSession), sort: $models.sort, theme: module.theme) {
                Task { await models.scan() }
            }
        case .cloud:
            @Bindable var cloud = model.cloud
            guard cloud.phase == .results else { return nil }
            return SectionHeader(value: cloud.visibleFiles.count, caption: String(localized: "files · \(ByteFormat.string(cloud.totalVisibleSize)) downloaded"),
                                 undo: nil, sort: $cloud.sort, theme: module.theme) {
                Task { await cloud.scan() }
            }
        }
    }

    // MARK: Large & Old

    private var largeAndOld: some View {
        ZStack {
            switch phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "Find big files in your home folder that you haven’t changed in months. Nothing is selected until you choose."),
                            features: [("arrow.up.doc.fill", String(localized: "Biggest files first")), ("calendar", String(localized: "Filter by age")),
                                       ("trash.fill", String(localized: "Move to Trash"))])
                    .transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking for large files…"),
                            detail: model.currentFolder ?? String(localized: "macOS may ask for access to Desktop, Documents and Downloads"),
                            steps: [WorkStep(title: String(localized: "Items looked at"), symbol: "doc.text.magnifyingglass", state: .running,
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
        .animation(.screen, value: phase)
    }

    private var footer: ActionFooter {
        switch model.section {
        case .largeAndOld: largeAndOldFooter
        case .downloads: OldDownloadsPane.footer(model.downloads, activity: activity) { confirming = .downloads }
        case .installers: InstallersPane.footer(model.installers, activity: activity) { confirming = .installers }
        case .backups: DeviceBackupsPane.footer(model.backups, activity: activity) { confirming = .backups }
        case .models: LocalModelsPane.footer(model.models, activity: activity) { confirming = .models }
        case .cloud: CloudFilesPane.footer(model.cloud, activity: activity) { confirming = .cloud }
        }
    }

    private var largeAndOldFooter: ActionFooter {
        switch phase {
        case .intro:
            ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .scanning:
            ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .results:
            ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                         caption: model.selectedVisibleFiles.isEmpty ? String(localized: "Select files to remove")
                             : String(localized: "\(model.selectedVisibleFiles.count) selected · \(ByteFormat.string(model.selectedVisibleSize))"),
                         message: activity.message(for: model.lastSession) ?? model.lastMessage,
                         isEnabled: !model.selectedVisibleFiles.isEmpty,
                         reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil,
                         details: activity.message(for: model.lastSession) == nil ? model.lastFailures : []) {
                if model.reviewIsCurrent() { confirming = .largeAndOld }
            }
        case .done:
            ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                withAnimation(.screen) { model.dismissCompletion() }
            }
        }
    }

    private var review: some View {
        @Bindable var model = model
        let files = model.visibleFiles
        return VStack(alignment: .leading, spacing: 16) {
            // One row in a wide window, then two, then the two dates on rows of their own.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 16) {
                    sizeFilter; kindFilter; ageFilter; openedFilter
                    Spacer(minLength: 0)
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) { sizeFilter; kindFilter; Spacer(minLength: 0) }
                    HStack(spacing: 16) { ageFilter; openedFilter; Spacer(minLength: 0) }
                }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 16) { sizeFilter; kindFilter; Spacer(minLength: 0) }
                    HStack(spacing: 16) { ageFilter; Spacer(minLength: 0) }
                    HStack(spacing: 16) { openedFilter; Spacer(minLength: 0) }
                }
            }

            ZStack {
                if files.isEmpty {
                    EmptyPanelMessage(symbol: "line.3.horizontal.decrease.circle",
                                      title: "No files match. Try a smaller size, a shorter time or another kind.")
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(files) { file in
                                ReviewRow(title: file.name, detail: Self.modified(file), path: file.url.deletingLastPathComponent().abbreviatedPath,
                                          size: file.size, isOn: model.selection.contains(file.url), tint: module.theme.accent,
                                          icon: NSWorkspace.shared.icon(forFile: file.url.path(percentEncoded: false))) { model.toggle(file.url) }
                                    .listCursorRow(file.url)
                                    .revealInFinderMenu(file.url, canIgnore: true)
                                    .transition(.row)
                            }
                        }
                        .padding(.vertical, 8)
                        // A filter keeps the rows that still match where they are; only the others leave or arrive.
                        .animation(.easeOut(duration: 0.2), value: files.map(\.id))
                    }
                    .listEdgeFade()
                    .keyboardList(files.map(\.url), cursor: $cursor, takesFocusOnAppear: true) { model.toggle($0) }
                    // A new order swaps the whole list in one quick fade, instead of sliding rows through each other.
                    .id(ListKey(model.sort))
                    .transition(.listSwap)
                }
            }
            .animation(.easeOut(duration: 0.18), value: ListKey(model.sort))
            .animation(.easeOut(duration: 0.18), value: files.isEmpty)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassPanel()
        }
        .selectionCommands {
            model.selection.formUnion(model.visibleFiles.map(\.url))
        } deselectAll: {
            model.selection.subtract(model.visibleFiles.map(\.url))
        }
    }

    private var sizeFilter: some View {
        @Bindable var model = model
        return FilterLabel(title: "Larger than") {
            ChipPicker(options: LargeFilesModel.sizeOptions, selection: $model.minimumSizeMB,
                       title: { ByteFormat.threshold($0 * 1_000_000) }, tint: module.theme.accent)
        }
    }

    private var kindFilter: some View {
        @Bindable var model = model
        return FilterLabel(title: "Kind") { KindMenu(selection: $model.kind) }
    }

    private var ageFilter: some View {
        @Bindable var model = model
        return FilterLabel(title: "Unchanged for") {
            ChipPicker(options: LargeFilesModel.Age.allCases, selection: $model.age, title: \.title, tint: module.theme.accent)
        }
    }

    /// By last opened, or added to its folder when that is later, as Old Downloads judges.
    private var openedFilter: some View {
        @Bindable var model = model
        return FilterLabel(title: "Not opened for") {
            ChipPicker(options: LargeFilesModel.Age.allCases, selection: $model.lastOpened, title: \.title, tint: module.theme.accent)
        }
        .help("Counts the date it was last opened, or added to its folder when that is later")
    }

    /// "Modified 3 months ago · last opened 1 year ago".
    static func modified(_ file: LargeFile) -> String {
        let opened = file.dates.lastOpened
        switch (file.modified == .distantPast ? nil : file.modified, opened) {
        case let (modified?, opened?):
            return String(localized: "Modified \(ListDate.string(modified)) · last opened \(ListDate.string(opened))")
        case let (modified?, nil): return String(localized: "Modified \(ListDate.string(modified))")
        case let (nil, opened?): return String(localized: "Last opened \(ListDate.string(opened))")
        case (nil, nil): return String(localized: "Unknown date")
        }
    }
}

/// The results header of a Large & Old Files section: the figure, then Undo, Sort and Scan Again. One view for every
/// section, so switching sections rolls the figure and keeps the buttons where they are.
struct SectionHeader: View {
    let value: Int
    let caption: String
    let undo: (() -> Void)?
    let sort: Binding<LargeFilesModel.Sort>?
    let theme: ModuleTheme
    let rescan: () -> Void

    var body: some View {
        ResultsHeader(figure: HeadlineFigure(value: Int64(value), caption: caption, countStyle: .count(suffix: ""))) {
            UndoButton(action: undo, tint: theme.accent)
            if let sort {
                SortMenu(options: LargeFilesModel.Sort.allCases, selection: sort, title: \.title)
                    .transition(.opacity)
            }
            RescanButton(action: rescan)
        }
        .animation(.easeOut(duration: 0.15), value: sort == nil)
    }
}

/// The Kind filter: a compact menu instead of a row of seven chips.
private struct KindMenu: View {
    @Binding var selection: FileKind?

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                Text("All Kinds").tag(FileKind?.none)
                Divider()
                ForEach(FileKind.allCases) { Text($0.title).tag(FileKind?.some($0)) }
            } label: {
                Text("Kind")
            }
            .pickerStyle(.inline)
        } label: {
            Text(selection?.title ?? String(localized: "All Kinds")).font(.app(12, .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .tint(Color.navy)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(Capsule().fill(.white.opacity(selection == nil ? 0.7 : 1)))
        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.1), radius: 8, y: 3)
        .accessibilityLabel(Text("Kind"))
    }
}
