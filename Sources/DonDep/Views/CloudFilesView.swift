import SwiftUI

/// Cloud: big iCloud Drive and cloud storage files downloaded on this Mac, whose downloads can go while the files stay
/// in the cloud.
struct CloudFilesPane: View {
    @Bindable var model: CloudFilesModel
    @Binding var isConfirming: Bool
    @Environment(ActivityModel.self) private var activity
    @State private var cursor: URL?
    private let module = Module.largeFiles

    var body: some View {
        ZStack {
            switch model.phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "Find big files of iCloud Drive, Dropbox, OneDrive, Google Drive and other cloud storage that are downloaded on this Mac. Removing a download frees the space and keeps the file in the cloud. Nothing is selected until you choose."),
                            features: [("icloud.and.arrow.down", String(localized: "Downloaded files, biggest first")),
                                       ("calendar.badge.clock", String(localized: "When you last opened each one")),
                                       ("icloud.fill", String(localized: "Files stay in the cloud"))],
                            title: String(localized: "Cloud"))
                    .transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking through your cloud folders…"),
                            detail: model.currentFolder ?? String(localized: "iCloud Drive and ~/Library/CloudStorage"),
                            steps: [WorkStep(title: String(localized: "Items looked at"), symbol: "icloud.fill", state: .running,
                                             detail: model.scannedCount.formatted())])
                    .transition(.screen)
            case .results:
                review.transition(.screen)
            case .done:
                CompletionView(module: module, title: String(localized: "Downloads removed"), amount: model.lastRemoved ?? 0,
                               caption: String(localized: "\(model.lastRemovedCount) files"),
                               message: [Cleaner.skipSummary(model.lastFailures), Self.staysInTheCloud].compactMap { $0 }.joined(separator: " "),
                               outcome: model.lastSession)
                    .transition(.screen)
            }
        }
        .animation(.screen, value: model.phase)
        .confirmationDialog("Remove the downloads of \(model.selectedVisibleFiles.count) files?", isPresented: $isConfirming) {
            Button("Remove Downloads", role: .destructive) { Task { await model.evictSelected() } }
        } message: {
            Text("\(ByteFormat.string(model.selectedVisibleSize)) will be freed on this Mac. \(Self.staysInTheCloud) Each file is checked again first: one that isn’t fully uploaded or is open in an app stays.")
        }
    }

    static var staysInTheCloud: String {
        String(localized: "The files stay in the cloud and download again when you open them.")
    }

    private var review: some View {
        let files = model.visibleFiles
        return VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    FilterLabel(title: "Larger than") { sizeChips }
                    FilterLabel(title: "Not opened for") { ageChips }
                    info
                    Spacer(minLength: 0)
                }
                HStack(spacing: 12) {
                    sizeChips
                    ageChips
                    Spacer(minLength: 0)
                }
            }

            ZStack {
                if files.isEmpty {
                    emptyState.transition(.opacity)
                } else {
                    ScrollView {
                        LazyVStack(spacing: 0) {
                            ForEach(files) { file in
                                ReviewRow(title: file.name, detail: Self.usage(of: file), path: file.location, note: file.held,
                                          size: file.size, isOn: model.selection.contains(file.url), tint: module.theme.accent,
                                          icon: OldDownloadsPane.icon(for: file.url, isFolder: false), isHeld: file.held != nil) {
                                    model.toggle(file.url)
                                }
                                .listCursorRow(file.url)
                                .revealInFinderMenu(file.url, canIgnore: true)
                                .transition(.row)
                            }
                        }
                        .padding(.vertical, 8)
                        .animation(.easeOut(duration: 0.2), value: files.map(\.id))
                    }
                    .listEdgeFade()
                    .keyboardList(files.map(\.url), cursor: $cursor, takesFocusOnAppear: true) { model.toggle($0) }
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
            model.selectAllVisible()
        } deselectAll: {
            model.selection.subtract(model.visibleFiles.map(\.url))
        }
    }

    private var sizeChips: some View {
        ChipPicker(options: LargeFilesModel.sizeOptions, selection: $model.minimumSizeMB,
                   title: { ByteFormat.threshold($0 * 1_000_000) }, tint: module.theme.accent)
    }

    private var ageChips: some View {
        ChipPicker(options: LargeFilesModel.Age.allCases, selection: $model.age, title: \.title, tint: module.theme.accent)
    }

    private var info: some View {
        TablerIcon("info.circle").font(.app(12)).foregroundStyle(.inkGlyph)
            .help("Files not fully uploaded, set to keep downloaded or open in an app can’t be selected")
            .accessibilityLabel("Files not fully uploaded, set to keep downloaded or open in an app can’t be selected")
    }

    @ViewBuilder private var emptyState: some View {
        if model.roots.isEmpty {
            EmptyPanelMessage(symbol: "icloud.slash", title: "No iCloud Drive or cloud storage folders on this Mac",
                              detail: String(localized: "CLMM looks in iCloud Drive and in ~/Library/CloudStorage, where Dropbox, OneDrive, Google Drive and Box keep their files."))
        } else {
            EmptyPanelMessage(symbol: "icloud", title: "No downloaded cloud files match. Try a smaller size or a shorter time.",
                              detail: String(localized: "Looked in \(model.roots.map(\.provider).uniqued().joined(separator: ", "))."))
        }
    }

    /// "Last opened 5 months ago · iCloud Drive", or "Never opened" when no date is known.
    static func usage(of file: CloudFile) -> String {
        if let opened = file.dates.lastOpened { return String(localized: "Last opened \(ListDate.string(opened))") }
        if let read = file.dates.accessed { return String(localized: "Last used \(ListDate.string(read))") }
        return String(localized: "Never opened")
    }
}

extension CloudFilesPane {
    /// The main button of Cloud; `confirm` asks before removing any download.
    static func footer(_ model: CloudFilesModel, activity: ActivityModel, confirm: @escaping () -> Void) -> ActionFooter {
        let module = Module.largeFiles
        switch model.phase {
        case .intro:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .scanning:
            return ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .results:
            let selected = model.selectedVisibleFiles
            return ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                                caption: selected.isEmpty ? String(localized: "Select files to remove their downloads")
                                    : String(localized: "\(selected.count) selected · \(ByteFormat.string(model.selectedVisibleSize))"),
                                message: model.lastMessage ?? staysInTheCloud,
                                progress: model.isEvicting ? .indeterminate : .none,
                                isEnabled: !selected.isEmpty && !model.isEvicting,
                                reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil,
                                details: model.lastFailures) {
                if model.reviewIsCurrent() { confirm() }
            }
        case .done:
            return ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                withAnimation(.screen) { model.dismissCompletion() }
            }
        }
    }
}

private extension Array where Element: Hashable {
    /// The elements in order, each once.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
