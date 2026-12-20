import QuickLookThumbnailing
import SwiftUI
import UniformTypeIdentifiers

struct DuplicatesView: View {
    @Environment(DuplicatesModel.self) private var model
    @Environment(ActivityModel.self) private var activity
    @State private var isConfirming = false
    @State private var isConfirmingPhotos = false
    @State private var hoveredFile: URL?
    @FocusState private var isReviewFocused: Bool
    private let module = Module.duplicates

    private enum Phase { case intro, scanning, results, none, removing, done }

    private var phase: Phase {
        if model.isRemoving { return .removing }
        // Groups are listed as soon as they are confirmed, while the scan goes on.
        if model.isScanning { return model.groups.isEmpty ? .scanning : .results }
        if model.lastFreed != nil { return .done }
        if model.hasScanned { return model.groups.isEmpty ? .none : .results }
        return .intro
    }

    var body: some View {
        @Bindable var model = model
        ModuleScaffold {
            ChipPicker(options: DuplicatesModel.Section.allCases, selection: $model.section, title: \.title, tint: module.theme.accent)
        } content: {
            ZStack {
                switch model.section {
                case .files: files.transition(.screen)
                case .photos: PhotoDuplicatesPane(model: model.photos, isConfirming: $isConfirmingPhotos).transition(.screen)
                }
            }
            .animation(.section, value: model.section)
        } footer: {
            switch model.section {
            case .files: filesFooter
            case .photos: PhotoDuplicatesPane.footer(model.photos) { isConfirmingPhotos = true }
            }
        }
        .confirmationDialog("Move \(model.selectedFiles.count) files to the Trash?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text("One copy of each file stays where it is. Each copy is checked again first and skipped if it changed since the scan.")
        }
    }

    // MARK: Files

    private var files: some View {
        ZStack {
            switch phase {
            case .intro:
                intro.transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking for duplicates…"), detail: scanDetail, steps: scanSteps)
                    .transition(.screen)
            case .results:
                review.transition(.screen)
            case .none:
                CompletionView(module: module, title: String(localized: "No duplicates found"), amount: 0,
                               caption: String(localized: "of duplicates"),
                               message: String(localized: "Every file of 1 MB or more in these folders is one of a kind."))
                    .transition(.screen)
            case .removing:
                WorkingView(module: module, title: String(localized: "Moving duplicates to the Trash…"),
                            detail: String(localized: "Each copy is checked again first, and the one you keep must still be there."))
                    .transition(.screen)
            case .done:
                CompletionView(module: module, title: RemovalWords.title(count: model.lastRemovedCount),
                               amount: model.lastFreed ?? 0, caption: RemovalWords.caption(count: model.lastRemovedCount),
                               message: activity.message(for: model.lastSession)
                                   ?? RemovalWords.message(failures: model.lastFailures, count: model.lastRemovedCount),
                               undo: activity.undoAction(for: model.lastSession), outcome: model.lastSession)
                    .transition(.screen)
            }
        }
        .animation(.screen, value: phase)
    }

    @ViewBuilder private var filesFooter: some View {
        switch phase {
        case .intro, .none:
            ActionFooter(title: String(localized: "Scan"), theme: module.theme,
                         message: phase == .intro ? model.lastMessage : nil, isEnabled: !model.roots.isEmpty) {
                Task { await model.scan() }
            }
        case .scanning:
            stopFooter(message: nil)
        case .results where model.isScanning:
            stopFooter(message: String(localized: "Duplicates that free the most come first. More appear below as they are confirmed."))
        case .results:
            ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                         caption: model.selectedFiles.isEmpty ? String(localized: "Select copies to remove")
                             : String(localized: "\(model.selectedFiles.count) selected · \(ByteFormat.string(model.selectedSize))"),
                         message: activity.message(for: model.lastSession) ?? model.lastMessage,
                         isEnabled: !model.selectedFiles.isEmpty,
                         reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil) {
                if model.reviewIsCurrent() { isConfirming = true }
            }
        case .removing:
            ActionFooter(title: String(localized: "Removing"), theme: module.theme, progress: .determinate(model.removalProgress),
                         isEnabled: false) {}
        case .done:
            ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                withAnimation(.screen) { model.finishReview() }
            }
        }
    }

    private func stopFooter(message: String?) -> ActionFooter {
        ActionFooter(title: String(localized: "Stop"), theme: module.theme,
                     caption: model.progress.stage == .collecting ? nil : model.progress.fraction.formatted(.percent.precision(.fractionLength(0))),
                     message: message,
                     progress: model.progress.stage == .collecting ? .indeterminate : .determinate(model.progress.fraction),
                     shortcut: .cancelAction) {
            model.cancelScan()
        }
    }

    // MARK: Intro

    private var intro: some View {
        // The folders sit along the bottom, so the hero stays where it is on every other module.
        ModuleIntro(module: module,
                    subtitle: String(localized: "Find files you have more than once, compared by content, not by name. One copy of each always stays."),
                    features: [("equal.square.fill", String(localized: "Same content, any name")),
                               ("checkmark.seal.fill", String(localized: "Keeps the best copy")),
                               ("icloud.slash.fill", String(localized: "Never downloads from iCloud"))])
            .overlay(alignment: .bottom) { FolderStrip(theme: module.theme) }
    }

    // MARK: Scanning

    private var scanDetail: String {
        let progress = model.progress
        switch progress.stage {
        case .collecting:
            return progress.folder ?? String(localized: "macOS may ask for access to Desktop, Documents and Downloads")
        case .comparing, .checking:
            return String(localized: "Read \(ByteFormat.string(progress.bytesRead)) of at most \(ByteFormat.string(progress.bytesToRead))")
        }
    }

    private var scanSteps: [WorkStep] {
        let progress = model.progress
        let collecting = progress.stage == .collecting
        return [
            WorkStep(title: String(localized: "Files found"), symbol: "folder.fill", state: collecting ? .running : .done,
                     detail: progress.candidates.formatted()),
            WorkStep(title: String(localized: "Same size"), symbol: "ruler.fill", state: collecting ? .pending : .done,
                     detail: collecting ? nil : progress.filesToCompare.formatted()),
            WorkStep(title: String(localized: "Same content"), symbol: "equal.square.fill",
                     state: collecting ? .pending : progress.stage == .comparing ? .running : .done,
                     detail: collecting ? nil : "\(progress.filesCompared.formatted()) / \(progress.filesToCompare.formatted())"),
        ]
    }

    // MARK: Review

    private var review: some View {
        @Bindable var model = model
        let groups = model.visibleGroups
        return VStack(alignment: .leading, spacing: 16) {
            ResultsHeader(figure: HeadlineFigure(value: model.reclaimableSize,
                                                 caption: String(localized: "in \(model.duplicateCount) duplicates"))) {
                UndoButton(action: activity.undoAction(for: model.lastSession), tint: module.theme.accent)
                if !model.isScanning { RescanButton { Task { await model.scan() } } }
            }

            // In a narrow window the size label goes and Select All gets shorter; the chips and menus say enough.
            ViewThatFits(in: .horizontal) {
                filterRow(compact: false)
                filterRow(compact: true)
            }

            if groups.isEmpty {
                Group {
                    if model.kind == nil {
                        EmptyPanelMessage(symbol: "line.3.horizontal.decrease.circle", title: "No duplicates this large. Try a smaller size.")
                    } else {
                        EmptyPanelMessage(symbol: "line.3.horizontal.decrease.circle", title: "No duplicates match. Try a smaller size or another kind.")
                    }
                }
                .glassPanel()
            } else {
                MasterDetail {
                    groupList(groups)
                    if let focused = model.focusedGroup { detail(focused) } else { Color.clear }
                }
            }
        }
        .background(QuickLookAnchor(onSpace: previewFocused).frame(width: 0, height: 0))
        // Takes the keyboard so the space bar and arrow keys work without clicking first.
        .focusable()
        .focusEffectDisabled()
        .focused($isReviewFocused)
        .onAppear { isReviewFocused = true }
        .onKeyPress(.space) {
            previewFocused()
            return .handled
        }
        .onKeyPress(.upArrow) { moveFocus(by: -1) }
        .onKeyPress(.downArrow) { moveFocus(by: 1) }
        .selectionCommands {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.selectVisible() }
        } deselectAll: {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.deselectVisible() }
        }
    }

    private func filterRow(compact: Bool) -> some View {
        @Bindable var model = model
        return HStack(spacing: 12) {
            if compact {
                ChipPicker(options: DuplicatesModel.sizeOptions, selection: $model.minimumSizeMB,
                           title: { ByteFormat.threshold($0 * 1_000_000) }, tint: module.theme.accent)
            } else {
                FilterLabel(title: "Larger than") {
                    ChipPicker(options: DuplicatesModel.sizeOptions, selection: $model.minimumSizeMB,
                               title: { ByteFormat.threshold($0 * 1_000_000) }, tint: module.theme.accent)
                }
            }
            KindMenu(summaries: model.kindSummaries, selection: $model.kind)
            Spacer(minLength: 12)
            KeepMenu(scope: .everyGroup) { rule in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.applyKeep(rule) }
            } chooseFolder: {
                guard let folder = Self.chooseKeepFolder() else { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.applyKeep(.inFolder(folder)) }
            }
            Button(compact ? "Select All" : "Select All Duplicates") {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.selectVisible() }
            }
            .buttonStyle(PillButtonStyle())
            .help("Every copy but the kept one (⌘A)")
            Button("Deselect All") { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.deselectVisible() } }
                .buttonStyle(PillButtonStyle())
                .disabled(model.selectedFiles.isEmpty)
                .help("Deselect all (⇧⌘A)")
        }
    }

    /// Asks for the folder whose copies to keep.
    static func chooseKeepFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = FileFacts.userHome
        panel.prompt = String(localized: "Keep Copies Here")
        panel.message = String(localized: "Choose the folder whose copies you want to keep. The other copies are selected.")
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func groupList(_ groups: [DuplicateGroup]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(groups) { group in
                        GroupRow(group: group, isFocused: group.id == model.focusedGroup?.id, selectedSize: model.selectedSize(in: group),
                                 state: model.checkState(of: group), theme: module.theme,
                                 toggle: { model.toggle(group) },
                                 focus: { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.focusedGroupID = group.id } })
                            .overlay {
                                // The keyboard is on the picked group while the review has it.
                                if isReviewFocused && group.id == model.focusedGroup?.id {
                                    RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.brand.opacity(0.8), lineWidth: 2)
                                        .allowsHitTesting(false)
                                }
                            }
                            .id(group.id)
                            .transition(.row)
                    }
                }
                .padding(8)
                .animation(.easeOut(duration: 0.2), value: groups.map(\.id))
            }
            .scrollIndicators(.never)
            .listEdgeFade()
            .onChange(of: model.focusedGroupID) { _, id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id) }
            }
        }
        .glassPanel()
    }

    private func detail(_ group: DuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                FileThumbnail(file: group.kept ?? group.files[0], size: 58)
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: group.name).font(.app(18, .semibold)).lineLimit(1).truncationMode(.middle)
                        .help(group.name)
                    Text(String(localized: "\(group.files.count) copies · \(ByteFormat.string(group.size)) each"))
                        .font(.app(12)).foregroundStyle(.inkSecondary).lineLimit(1)
                    Text(group.reclaimable > 0 ? String(localized: "\(ByteFormat.string(group.reclaimable)) can be freed")
                        : String(localized: "Already sharing space"))
                        .font(.app(12, .medium)).foregroundStyle(module.theme.accent).lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                KeepMenu(scope: .oneGroup) { rule in
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.applyKeep(rule, to: [group.id]) }
                } chooseFolder: {
                    guard let folder = Self.chooseKeepFolder() else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.applyKeep(.inFolder(folder), to: [group.id]) }
                }
                Button {
                    QuickLook.shared.toggle(group.files.map(\.url), at: group.files.firstIndex { $0.url == hoveredFile } ?? 0)
                } label: {
                    Label("Quick Look", tabler: "eye").labelStyle(.iconOnly).font(.app(14, .semibold))
                }
                .buttonStyle(PillButtonStyle(tint: module.theme.accent))
                .accessibilityLabel("Quick Look")
                .help("Preview the copies (Space)")
                SelectionCheck(state: model.checkState(of: group), tint: module.theme.accent) { model.toggle(group) }
                    .disabled(group.removable.isEmpty)
                    .opacity(group.removable.isEmpty ? 0.35 : 1)
            }
            .padding(18)
            Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(group.files) { file in
                        CopyRow(file: file, isKept: file.url == group.keep, isSelected: model.isSelected(file),
                                canSelect: group.removable.contains(file), theme: module.theme,
                                toggle: { model.toggle(file, in: group) },
                                keep: { withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.keep(file, in: group.id) } },
                                preview: { QuickLook.shared.show(group.files.map(\.url), at: group.files.firstIndex(of: file) ?? 0) })
                            .onHover { hovering in
                                if hovering { hoveredFile = file.url } else if hoveredFile == file.url { hoveredFile = nil }
                            }
                            .revealInFinderMenu(file.url, canIgnore: true)
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .padding(.vertical, 8)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: group.files.map(\.id))
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: group.keep)
            }
            .listEdgeFade()
            .id(group.id)
            .transition(.opacity)
            Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TablerIcon("info.circle").font(.app(11)).accessibilityHidden(true)
                Text("CLMM keeps the copy in the most organised place, else the oldest. Choose Keep This on another copy to keep that one instead.")
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.app(11))
            .foregroundStyle(.inkSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassPanel()
    }

    private func previewFocused() {
        guard let group = model.focusedGroup else { return }
        QuickLook.shared.toggle(group.files.map(\.url), at: group.files.firstIndex { $0.url == hoveredFile } ?? 0)
    }

    private func moveFocus(by step: Int) -> KeyPress.Result {
        let groups = model.visibleGroups
        guard let current = groups.firstIndex(where: { $0.id == model.focusedGroup?.id }) else { return .ignored }
        let next = min(max(0, current + step), groups.count - 1)
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.focusedGroupID = groups[next].id }
        return .handled
    }
}

// MARK: - Folders

/// The folders a scan looks in, as chips, with Add and Reset.
private struct FolderStrip: View {
    let theme: ModuleTheme
    @Environment(DuplicatesModel.self) private var model

    var body: some View {
        HStack(spacing: 10) {
            Text("Look in").font(.app(12, .medium)).foregroundStyle(.inkSecondary).fixedSize()
            ScrollView(.horizontal) {
                HStack(spacing: 5) {
                    ForEach(model.roots, id: \.self) { root in
                        FolderChip(url: root, tint: theme.accent, canRemove: model.roots.count > 1) {
                            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.removeRoot(root) }
                        }
                        .transition(.scale(scale: 0.8).combined(with: .opacity))
                    }
                }
                .padding(.vertical, 6)
                .padding(.trailing, 6)
            }
            .scrollIndicators(.never)
            .fixedSize(horizontal: false, vertical: true)
            Button {
                choose()
            } label: {
                Label("Add Folder…", tabler: "plus")
            }
            .buttonStyle(PillButtonStyle(tint: theme.accent))
            if !model.isUsingDefaultRoots {
                Button("Reset") { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.resetRoots() } }
                    .buttonStyle(PillButtonStyle())
                    .help("Go back to Downloads, Desktop, Documents, Pictures, Movies and Music")
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 776)
        .glassPanel(cornerRadius: 16)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.directoryURL = FileFacts.userHome
        panel.prompt = String(localized: "Add")
        panel.message = String(localized: "Choose folders inside your home folder to look for duplicates in.")
        guard panel.runModal() == .OK else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.addRoots(panel.urls) }
    }
}

private struct FolderChip: View {
    let url: URL
    let tint: Color
    let canRemove: Bool
    let remove: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path(percentEncoded: false)))
                .resizable()
                .frame(width: 16, height: 16)
                .accessibilityHidden(true)
            Text(verbatim: FileManager.default.displayName(atPath: url.path(percentEncoded: false)))
                .font(.app(12, .semibold))
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Capsule().fill(tint.opacity(isHovering ? 0.32 : 0.2)))
        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
        .overlay(alignment: .topTrailing) {
            if canRemove && isHovering {
                Button(action: remove) {
                    TablerIcon("xmark").font(.app(7, .heavy))
                        .frame(width: 15, height: 15)
                        .foregroundStyle(.white)
                        .background(Circle().fill(Color.navy))
                }
                .buttonStyle(.plain)
                .offset(x: 4, y: -4)
                .transition(.scale.combined(with: .opacity))
                .accessibilityLabel("Remove")
            }
        }
        .help(url.abbreviatedPath)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
    }
}

// MARK: - Menus

/// "Kind: All": shows one kind of duplicates, each listed with how many copies may go and what they free.
private struct KindMenu: View {
    let summaries: [DuplicatesModel.KindSummary]
    @Binding var selection: DuplicateKind?

    var body: some View {
        Menu {
            Picker(selection: $selection) {
                Text(Self.title(String(localized: "All Kinds"), duplicates: summaries.reduce(0) { $0 + $1.duplicates },
                                reclaimable: summaries.reduce(0) { $0 + $1.reclaimable }))
                    .tag(DuplicateKind?.none)
                ForEach(shown) { summary in
                    Label(Self.title(summary.kind.title, duplicates: summary.duplicates, reclaimable: summary.reclaimable),
                          systemImage: summary.kind.symbol)
                        .tag(Optional(summary.kind))
                }
            } label: {
                Text("Kind")
            }
            .pickerStyle(.inline)
        } label: {
            Text("Kind: \(selection?.title ?? String(localized: "All"))").font(.app(13, .semibold))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.visible)
        .tint(Color.navy)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(.white.opacity(0.85)))
        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.1), radius: 8, y: 3)
        .help("Show one kind of file")
    }

    /// The kinds found, and the chosen one even when the size filter leaves none of it.
    private var shown: [DuplicatesModel.KindSummary] {
        guard let selection, !summaries.contains(where: { $0.kind == selection }) else { return summaries }
        return (summaries + [DuplicatesModel.KindSummary(kind: selection, duplicates: 0, reclaimable: 0)])
            .sorted { DuplicateKind.allCases.firstIndex(of: $0.kind)! < DuplicateKind.allCases.firstIndex(of: $1.kind)! }
    }

    private static func title(_ name: String, duplicates: Int, reclaimable: Int64) -> String {
        String(localized: "\(name) · \(duplicates) duplicates · \(ByteFormat.string(reclaimable))")
    }
}

/// "Keep": which copy to keep, in one group or in every group on screen; the other copies are then selected.
struct KeepMenu: View {
    enum Scope { case oneGroup, everyGroup }

    let scope: Scope
    let apply: (KeepRule) -> Void
    /// Opens a folder panel; nil where folders don't apply (the Photos library).
    var chooseFolder: (() -> Void)? = nil

    var body: some View {
        Menu {
            Button("Newest Copy") { apply(.newest) }
            Button("Oldest Copy") { apply(.oldest) }
            if let chooseFolder {
                Button("Copy in a Folder…", action: chooseFolder)
            }
            Divider()
            Button("CLMM’s Choice") { apply(.automatic) }
        } label: {
            switch scope {
            case .everyGroup: Text("Keep").font(.app(13, .semibold))
            case .oneGroup: Label("Keep", tabler: "pin").labelStyle(.iconOnly).font(.app(13, .semibold))
            }
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(scope == .everyGroup ? .visible : .hidden)
        .tint(Color.navy)
        .fixedSize()
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(.white.opacity(0.85)))
        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.1), radius: 8, y: 3)
        .accessibilityLabel("Keep")
        .help(help)
    }

    private var help: LocalizedStringKey {
        switch scope {
        case .oneGroup: "Choose which copy of this file to keep. The other copies are selected."
        case .everyGroup where chooseFolder == nil:
            "Choose which copy to keep in every group: the newest or oldest by creation date, or CLMM’s choice. The other copies are selected."
        case .everyGroup:
            "Choose which copy to keep in every group shown: the newest or oldest by creation date, the one in a folder, or CLMM’s choice. The other copies are selected."
        }
    }
}

// MARK: - Rows

private struct GroupRow: View {
    let group: DuplicateGroup
    let isFocused: Bool
    let selectedSize: Int64
    let state: CheckState
    let theme: ModuleTheme
    let toggle: () -> Void
    let focus: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            SelectionCheck(state: state, tint: theme.accent, action: toggle)
                .disabled(group.removable.isEmpty)
                .opacity(group.removable.isEmpty ? 0.35 : 1)
            ZStack(alignment: .bottomTrailing) {
                FileIcon(url: group.files[0].url).frame(width: 32, height: 32).accessibilityHidden(true)
                Text(verbatim: "\(group.files.count)")
                    .font(.app(9, .heavy))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .frame(minWidth: 15, minHeight: 15)
                    .background(Capsule().fill(theme.accent.opacity(0.9)).shadow(color: theme.accent.opacity(0.3), radius: 4, y: 2))
                    .offset(x: 4, y: 3)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: group.name).font(.app(13, .semibold)).lineLimit(1).truncationMode(.middle)
                    .help(group.name)
                Group {
                    if group.removable.isEmpty {
                        Text("Already sharing space")
                    } else if selectedSize == 0 {
                        Text(String(localized: "\(ByteFormat.string(group.reclaimable)) can be freed"))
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

/// One copy in the focused group: its folder, dates and whether it stays.
private struct CopyRow: View {
    let file: DuplicateFile
    let isKept: Bool
    let isSelected: Bool
    let canSelect: Bool
    let theme: ModuleTheme
    let toggle: () -> Void
    let keep: () -> Void
    let preview: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isKept {
                    // The copy that stays: a pin, never a check, so it can't be mistaken for one that goes.
                    TablerIcon("pin.fill")
                        .font(.app(13, .semibold))
                        .foregroundStyle(Color.ink)
                        .rotationEffect(.degrees(35))
                        .transition(.scale.combined(with: .opacity))
                        .accessibilityHidden(true)
                } else if canSelect {
                    SelectionCheck(state: isSelected ? .on : .off, tint: theme.accent, action: toggle)
                } else {
                    TablerIcon("lock.fill").font(.app(12)).foregroundStyle(.inkGlyph)
                        .help(file.blocker ?? String(localized: "This copy can’t be removed"))
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 20)
            FileIcon(url: file.url).frame(width: 28, height: 28)
                .onTapGesture(count: 2, perform: preview)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name).font(.app(13, .medium)).lineLimit(1).truncationMode(.middle)
                RowSubtitle(detail: nil, path: file.url.deletingLastPathComponent().abbreviatedPath)
                Text(dates).font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1)
                if let blocker = file.blocker, !isKept {
                    Text(verbatim: blocker).font(.app(11)).foregroundStyle(Color.warningText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            Group {
                if isKept {
                    Text("Kept")
                        .font(.app(11, .semibold))
                        .foregroundStyle(Color.ink)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.success.opacity(0.14)))
                        .fixedSize()
                        .transition(.opacity)
                } else {
                    Button(action: keep) {
                        Text("Keep This").font(.app(11, .semibold)).fixedSize()
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .foregroundStyle(Color.navy)
                            .background(Capsule().fill(.white.opacity(isHovering ? 1 : 0.85)))
                            .shadow(color: Color(hex: 0x3A55A8).opacity(0.12), radius: 6, y: 2)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(PressScaleStyle())
                    .help("Keep this copy instead")
                    .transition(.opacity)
                }
            }
            .frame(minWidth: 52, alignment: .trailing)
            SizeText(bytes: file.allocatedSize, dimmed: isKept || !canSelect)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(isKept ? 0.75 : isHovering ? 0.5 : 0)))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onTapGesture { if canSelect { toggle() } }
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .help(Text(verbatim: "\(file.name) — \(file.url.deletingLastPathComponent().abbreviatedPath)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityValue(isKept ? "" : isSelected ? String(localized: "Selected") : String(localized: "Not selected"))
        .accessibilityAddTraits(canSelect ? .isButton : [])
        .accessibilityAction { if canSelect { toggle() } }
        .accessibilityAction(named: Text("Keep This")) { if !isKept { keep() } }
    }

    private var spoken: String {
        let state = isKept ? String(localized: "Kept") : file.blocker
        return ([file.name, state, file.url.deletingLastPathComponent().abbreviatedPath, dates, ByteFormat.string(file.allocatedSize)]
            .compactMap { $0 }).joined(separator: ", ")
    }

    private var dates: String {
        let created = file.created == .distantFuture ? String(localized: "Unknown date")
            : String(localized: "Created \(ListDate.string(file.created))")
        return created
    }
}

// MARK: - Icons

/// The Finder icon of a file, or of its type when the file isn't there (as in preview data).
private struct FileIcon: View {
    let url: URL

    var body: some View {
        Image(nsImage: Self.icon(for: url)).resizable().aspectRatio(contentMode: .fit)
    }

    static func icon(for url: URL) -> NSImage {
        let path = url.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .data)
    }
}

/// A Quick Look thumbnail of the file's content, over its icon until the thumbnail is ready. iCloud placeholders
/// keep the icon, so showing a thumbnail never downloads anything.
private struct FileThumbnail: View {
    let file: DuplicateFile
    let size: CGFloat
    @State private var thumbnail: NSImage?

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(nsImage: thumbnail).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.3), radius: 6, y: 3)
                    .transition(.opacity)
            } else {
                FileIcon(url: file.url)
            }
        }
        .frame(width: size, height: size)
        .task(id: file.url) {
            thumbnail = nil
            guard let facts = Fingerprint(url: file.url), facts.isRegularFile, !facts.isDataless else { return }
            let scale = NSScreen.main?.backingScaleFactor ?? 2
            let request = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: size, height: size), scale: scale,
                                                       representationTypes: .thumbnail)
            if let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage {
                withAnimation(.easeOut(duration: 0.25)) { thumbnail = image }
            }
        }
    }
}
