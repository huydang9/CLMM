import SwiftUI

/// AI Models: what Ollama, LM Studio and the Python libraries (Hugging Face, Torch hub, Whisper, Keras) downloaded, by
/// name, with what removing each one really frees.
struct LocalModelsPane: View {
    @Bindable var model: LocalModelsModel
    @Binding var isConfirming: Bool
    @Environment(ActivityModel.self) private var activity
    @State private var cursor: String?
    private let module = Module.largeFiles

    var body: some View {
        ZStack {
            switch model.phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "See the AI models Ollama, LM Studio, Hugging Face, PyTorch, Whisper and Keras keep on this Mac, by name and size, and remove the ones you no longer use. Nothing is selected until you choose."),
                            features: [("cpu", String(localized: "Model name, tag and quantization")),
                                       ("square.stack.3d.up.fill", String(localized: "Counts only what no other model shares")),
                                       ("pause.circle.fill", String(localized: "Held back while their app or a program uses them"))],
                            title: String(localized: "AI Models"))
                    .transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking for AI models…"),
                            detail: model.currentItem ?? Self.folders)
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
        .confirmationDialog("Move \(model.selectedModels.count) models to the Trash?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text("The apps and programs that use them will have to download them again. You can put them back from the Trash until you empty it.")
        }
    }

    /// Where models are looked for, as the user would type it.
    static let folders = LocalModelScanner.folders.map { "~/" + $0 }.joined(separator: " · ")

    private var review: some View {
        let models = model.visibleModels
        let held = LocalModel.Store.allCases.filter { store in model.inUse[store] != nil && models.contains { $0.store == store } }
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                ForEach(held, id: \.self) { store in
                    WarningLabel(text: String(localized: "Quit \(store.title) to remove its models"), symbol: "pause.circle.fill")
                }
                TablerIcon("info.circle").foregroundStyle(.inkGlyph)
                    .help("Data another model uses stays")
                    .accessibilityLabel("Data another model uses stays")
                Spacer(minLength: 0)
            }
            .font(.app(12, .medium))

            ZStack {
                if models.isEmpty {
                    EmptyPanelMessage(symbol: "cpu", title: "No downloaded AI models on this Mac",
                                      detail: String(localized: "CLMM looks in \(Self.folders)."))
                } else {
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(models) { item in
                                LocalModelRow(model: item, size: model.size(of: item), shared: model.sharedSize(of: item),
                                              held: model.heldReason(item), isOn: model.selection.contains(item.id), theme: module.theme,
                                              toggle: { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.toggle(item) } },
                                              reveal: { NSWorkspace.shared.activateFileViewerSelecting([item.anchor]) })
                                    .listCursorRow(item.id)
                                    .revealInFinderMenu(item.anchor, canIgnore: true)
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .listEdgeFade()
                    .keyboardList(models.map(\.id), cursor: $cursor, takesFocusOnAppear: true) { id in
                        if let item = models.first(where: { $0.id == id }) {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.toggle(item) }
                        }
                    }
                    .id(ListKey(model.sort))
                    .transition(.listSwap)
                }
            }
            .animation(.easeOut(duration: 0.18), value: ListKey(model.sort))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassPanel()
        }
        .selectionCommands {
            for item in model.visibleModels where !model.selection.contains(item.id) { model.toggle(item) }
        } deselectAll: {
            for item in model.visibleModels where model.selection.contains(item.id) { model.toggle(item) }
        }
    }
}

private struct LocalModelRow: View {
    let model: LocalModel
    /// What removing it alone frees.
    let size: Int64
    /// Its data that another model also uses, which stays.
    let shared: Int64
    /// Why it can't be selected now, e.g. "Ollama is running".
    let held: String?
    let isOn: Bool
    let theme: ModuleTheme
    let toggle: () -> Void
    let reveal: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 14) {
            SelectionCheck(state: isOn ? .on : .off, tint: theme.accent, action: toggle)
                .disabled(held != nil)
                .opacity(held == nil ? 1 : 0.35)
            GlossyIcon(symbol: model.isDataset ? "tablecells.fill" : model.store.symbol, theme: theme, size: 36)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(verbatim: DisplayName.sanitized(model.name))
                        .font(.app(14, .semibold)).lineLimit(1).truncationMode(.middle)
                        .help(DisplayName.sanitized(model.name))
                    if let tag = model.tag {
                        Text(verbatim: DisplayName.sanitized(tag))
                            .font(.app(10, .semibold))
                            .foregroundStyle(Color.ink)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.brand.opacity(0.12), in: .capsule)
                    }
                }
                // A note (why it can't be picked now) leads the second line, as in every list.
                HStack(spacing: 6) {
                    if let held { NoteBadge(text: held) }
                    Text(verbatim: ([model.store.title] + model.details.map(DisplayName.sanitized)).joined(separator: " · "))
                        .font(.app(12)).foregroundStyle(.inkSecondary).lineLimit(1)
                }
                Text(verbatim: Self.caption(model, shared: shared))
                    .font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1)
            }
            Spacer(minLength: 12)
            Button("Show in Finder", action: reveal)
                .buttonStyle(PillButtonStyle())
                .opacity(isHovering ? 1 : 0)
                .accessibilityHidden(!isHovering)
            SizeText(bytes: size)
        }
        .padding(.vertical, 9)
        .padding(.horizontal, 14)
        .background(RowHighlight(isSelected: isOn, isHovering: isHovering))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onTapGesture { if held == nil { toggle() } }
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: Text("Show in Finder"), reveal)
    }

    /// "Downloaded 3 months ago · 1.2 GB shared with other models stays".
    static func caption(_ model: LocalModel, shared: Int64) -> String {
        var parts = [model.downloaded.map { String(localized: "Downloaded \(ListDate.string($0))") }
            ?? String(localized: "Download date unknown")]
        if shared > 0 { parts.append(String(localized: "\(ByteFormat.string(shared)) shared with other models stays")) }
        return parts.joined(separator: " · ")
    }
}

extension LocalModelsPane {
    /// The main button of AI Models; `confirm` asks before moving anything.
    static func footer(_ model: LocalModelsModel, activity: ActivityModel, confirm: @escaping () -> Void) -> ActionFooter {
        let module = Module.largeFiles
        switch model.phase {
        case .intro:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .scanning:
            return ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .results:
            let selected = model.selectedModels
            return ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                                caption: selected.isEmpty ? (model.catalog.models.isEmpty ? nil : String(localized: "Select models to remove"))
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

extension LocalModelsModel {
    var phase: SectionPhase { isScanning ? .scanning : lastRemoved != nil ? .done : hasScanned ? .results : .intro }
}
