import SwiftUI

/// Photos Library: photos and videos imported more than once, compared by their original data. Photos is asked for
/// access only when you scan, and removal goes through Photos, which confirms and keeps them in Recently Deleted.
struct PhotoDuplicatesPane: View {
    let model: PhotoDuplicatesModel
    @Binding var isConfirming: Bool
    @State private var hovered: PhotoAsset.ID?
    @State private var cursor: PhotoDuplicateGroup.ID?
    private let module = Module.duplicates

    var body: some View {
        ZStack {
            switch model.screen {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "Find photos and videos you imported more than once, compared by their original data. CLMM asks for access to Photos only when you scan."),
                            features: [("photo.on.rectangle.angled", String(localized: "Same original, byte for byte")),
                                       ("icloud.slash.fill", String(localized: "Never downloads from iCloud")),
                                       ("arrow.uturn.backward.circle.fill", String(localized: "Photos keeps them in Recently Deleted"))],
                            title: String(localized: "Photos Library"))
                    .transition(.screen)
            case .noAccess:
                PhotosAccessNotice(access: model.access ?? .denied).transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking for duplicates in Photos…"), detail: scanDetail, steps: scanSteps)
                    .transition(.screen)
            case .none:
                CompletionView(module: module, title: String(localized: "No duplicates found"), amount: 0,
                               caption: String(localized: "of duplicates"), message: noneMessage)
                    .transition(.screen)
            case .results:
                review.transition(.screen)
            case .removing:
                WorkingView(module: module, title: String(localized: "Waiting for Photos…"),
                            detail: String(localized: "Photos asks you to confirm, then moves them to Recently Deleted."))
                    .transition(.screen)
            case .done:
                CompletionView(module: module, title: String(localized: "Moved to Recently Deleted"), amount: model.lastFreed ?? 0,
                               caption: RemovalWords.caption(count: model.lastRemovedCount), message: doneMessage)
                    .transition(.screen)
            }
        }
        .animation(.screen, value: model.screen)
        .onAppear { model.refreshAccess() }
        .confirmationDialog("Delete \(model.selectedAssets.count) items in Photos?", isPresented: $isConfirming) {
            Button("Continue in Photos", role: .destructive) { Task { await model.deleteSelected() } }
        } message: {
            Text("One of each stays. Photos asks you to confirm too, then moves them to Recently Deleted, where you can recover them for 30 days. With iCloud Photos, they also go from your other devices.")
        }
    }

    // MARK: Scanning

    private var scanDetail: String {
        let progress = model.progress
        switch progress.stage {
        case .listing: return String(localized: "Only what is on this Mac is read; nothing is downloaded from iCloud.")
        case .comparing:
            guard progress.bytesToRead > 0 else { return String(localized: "Only what is on this Mac is read; nothing is downloaded from iCloud.") }
            return String(localized: "Read \(ByteFormat.string(progress.bytesRead)) of at most \(ByteFormat.string(progress.bytesToRead))")
        }
    }

    private var scanSteps: [WorkStep] {
        let progress = model.progress
        let listing = progress.stage == .listing
        return [
            WorkStep(title: String(localized: "Photos and videos"), symbol: "photo.on.rectangle.angled", state: listing ? .running : .done,
                     detail: listing ? nil : progress.assets.formatted()),
            WorkStep(title: String(localized: "Same size"), symbol: "ruler.fill", state: listing ? .pending : .done,
                     detail: listing ? nil : progress.toCompare.formatted()),
            WorkStep(title: String(localized: "Same content"), symbol: "equal.square.fill", state: listing ? .pending : .running,
                     detail: listing ? nil : "\(progress.compared.formatted()) / \(progress.toCompare.formatted())"),
        ]
    }

    private var noneMessage: String {
        let base = String(localized: "No two photos or videos in your library have the same original.")
        return [base, notLocalNote].compactMap { $0 }.joined(separator: " ")
    }

    private var notLocalNote: String? {
        model.notLocal > 0 ? String(localized: "\(model.notLocal) items are only in iCloud, so they weren't compared.") : nil
    }

    private var doneMessage: String {
        [model.lastSkipped > 0 ? PhotoDuplicatesModel.summary(deleted: 0, skipped: model.lastSkipped, failed: false) : nil,
         String(localized: "Photos keeps them in Recently Deleted for 30 days; the space comes back when they leave it.")]
            .compactMap { $0 }.joined(separator: " ")
    }

    // MARK: Review

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            ResultsHeader(figure: HeadlineFigure(value: model.reclaimableSize, caption: String(localized: "in \(model.duplicateCount) duplicates"))) {
                RescanButton { Task { await model.scan() } }
            }

            HStack(spacing: 12) {
                if let notLocalNote {
                    Label(notLocalNote, tabler: "icloud")
                        .font(.app(12))
                        .foregroundStyle(.inkSecondary)
                        .lineLimit(1)
                        .help(notLocalNote)
                }
                Spacer(minLength: 12)
                KeepMenu(scope: .everyGroup) { rule in
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.applyKeep(rule) }
                }
                Button("Select All Duplicates") { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.selectAll() } }
                    .buttonStyle(PillButtonStyle())
                    .help("Every copy but the kept one, edited ones and those in albums too (⌘A)")
                Button("Deselect All") { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.deselectAll() } }
                    .buttonStyle(PillButtonStyle())
                    .disabled(model.selectedAssets.isEmpty)
                    .help("Deselect all (⇧⌘A)")
            }

            MasterDetail {
                groupList
                if let focused = model.focusedGroup { detail(focused) } else { Color.clear }
            }
        }
        .selectionCommands {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.selectAll() }
        } deselectAll: {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { model.deselectAll() }
        }
    }

    private var groupList: some View {
        ScrollView {
            LazyVStack(spacing: 4) {
                ForEach(model.groups) { group in
                    PhotoGroupRow(group: group, library: model.library, isFocused: group.id == model.focusedGroup?.id,
                                  selectedSize: model.selectedSize(in: group), state: model.checkState(of: group), theme: module.theme,
                                  toggle: { model.toggle(group) },
                                  focus: { withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.focusedGroupID = group.id } })
                        .listCursorRow(group.id, cornerRadius: 12, inset: 0)
                        .transition(.row)
                }
            }
            .padding(8)
            .animation(.easeOut(duration: 0.2), value: model.groups.map(\.id))
        }
        .scrollIndicators(.never)
        .listEdgeFade()
        // ↑ and ↓ move through the groups and show each one; Space checks or unchecks it.
        .keyboardList(model.groups.map(\.id), cursor: $cursor, takesFocusOnAppear: true) { id in
            if let group = model.groups.first(where: { $0.id == id }) { model.toggle(group) }
        }
        .onChange(of: cursor) { _, id in
            guard let id else { return }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.focusedGroupID = id }
        }
        .glassPanel()
    }

    private func detail(_ group: PhotoDuplicateGroup) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                if let kept = group.kept ?? group.assets.first {
                    PhotoThumbnail(asset: kept, library: model.library, side: 58)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: group.name).font(.app(18, .semibold)).lineLimit(1).truncationMode(.middle)
                        .help(group.name)
                    Text(String(localized: "\(group.assets.count) copies · \(ByteFormat.string(group.size)) each"))
                        .font(.app(12)).foregroundStyle(.inkSecondary).lineLimit(1)
                    Text(group.reclaimable > 0 ? String(localized: "\(ByteFormat.string(group.reclaimable)) can be freed")
                        : String(localized: "Photos can’t delete these"))
                        .font(.app(12, .medium)).foregroundStyle(module.theme.accent).lineLimit(1)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                KeepMenu(scope: .oneGroup) { rule in
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.applyKeep(rule, to: [group.id]) }
                }
                SelectionCheck(state: model.checkState(of: group), tint: module.theme.accent) { model.toggle(group) }
                    .disabled(group.removable.isEmpty)
                    .opacity(group.removable.isEmpty ? 0.35 : 1)
            }
            .padding(18)
            Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(group.assets) { asset in
                        PhotoCopyRow(asset: asset, library: model.library, isKept: asset.id == group.keep, isSelected: model.isSelected(asset),
                                     canSelect: group.removable.contains(asset), theme: module.theme,
                                     toggle: { model.toggle(asset, in: group) },
                                     keep: { withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) { model.keep(asset, in: group.id) } })
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .padding(.vertical, 8)
                .animation(.spring(response: 0.4, dampingFraction: 0.85), value: group.assets.map(\.id))
                .animation(.spring(response: 0.4, dampingFraction: 0.8), value: group.keep)
            }
            .listEdgeFade()
            .id(group.id)
            .transition(.opacity)
            Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                TablerIcon("info.circle").font(.app(11)).accessibilityHidden(true)
                Text("CLMM keeps a favourite, else one in an album, an edited one or the oldest. Edited copies and those in albums start unselected.")
                    .lineLimit(3)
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
}

extension PhotoDuplicatesPane {
    /// The main button of Photos Library; `confirm` asks before handing anything to Photos.
    static func footer(_ model: PhotoDuplicatesModel, confirm: @escaping () -> Void) -> ActionFooter {
        let module = Module.duplicates
        switch model.screen {
        case .intro, .noAccess, .none:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme, message: model.lastMessage) {
                Task { await model.scan() }
            }
        case .scanning:
            let progress = model.progress
            return ActionFooter(title: String(localized: "Stop"), theme: module.theme,
                                caption: progress.stage == .listing ? nil : progress.fraction.formatted(.percent.precision(.fractionLength(0))),
                                progress: progress.stage == .listing ? .indeterminate : .determinate(progress.fraction),
                                shortcut: .cancelAction) {
                model.cancelScan()
            }
        case .results:
            let selected = model.selectedAssets
            return ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                                caption: selected.isEmpty ? String(localized: "Select copies to remove")
                                    : String(localized: "\(selected.count) selected · \(ByteFormat.string(model.selectedSize))"),
                                message: model.lastMessage ?? String(localized: "Photos asks you to confirm, then moves them to Recently Deleted."),
                                isEnabled: !selected.isEmpty,
                                reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil) {
                if model.reviewIsCurrent() { confirm() }
            }
        case .removing:
            return ActionFooter(title: String(localized: "Removing"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .done:
            return ActionFooter(title: String(localized: "Done"), theme: module.theme) {
                withAnimation(.screen) { model.finishReview() }
            }
        }
    }
}

extension PhotoDuplicatesModel {
    enum Screen { case intro, noAccess, scanning, none, results, removing, done }

    var screen: Screen {
        if isRemoving { return .removing }
        if isScanning { return .scanning }
        if lastFreed != nil { return .done }
        if let access, access == .denied || access == .restricted { return .noAccess }
        if hasScanned { return groups.isEmpty ? .none : .results }
        return .intro
    }
}

/// Shown instead of the intro when macOS doesn't let CLMM see the Photos library. The round Scan below it tries again.
private struct PhotosAccessNotice: View {
    let access: PhotoAccess
    private let theme = Module.duplicates.theme

    var body: some View {
        VStack(spacing: 18) {
            GlossyIcon(symbol: "lock.shield.fill", theme: theme, size: 72)
            Text("Access to Photos is off").font(.app(24, .bold))
            Text(access == .restricted
                ? "Access to Photos is restricted on this Mac, for example by Screen Time or a profile, so CLMM can’t look for duplicates there."
                : "Turn on CLMM in System Settings › Privacy & Security › Photos, then scan again. CLMM only reads what is on this Mac and deletes nothing without asking.")
                .font(.app(14))
                .foregroundStyle(.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
            if access != .restricted {
                Button("Open Photos Settings") { NSWorkspace.shared.open(SystemPhotoLibrary.settings) }
                    .buttonStyle(PillButtonStyle(tint: theme.accent))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Rows

private struct PhotoGroupRow: View {
    let group: PhotoDuplicateGroup
    let library: any PhotoLibrary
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
                if let asset = group.kept ?? group.assets.first {
                    PhotoThumbnail(asset: asset, library: library, side: 32)
                }
                Text(verbatim: "\(group.assets.count)")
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
                        Text("Photos can’t delete these")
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

/// One asset in the focused group: its name, date, what Photos knows about it and whether it stays.
private struct PhotoCopyRow: View {
    let asset: PhotoAsset
    let library: any PhotoLibrary
    let isKept: Bool
    let isSelected: Bool
    let canSelect: Bool
    let theme: ModuleTheme
    let toggle: () -> Void
    let keep: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if isKept {
                    // The asset that stays: a pin, never a check, so it can't be mistaken for one that goes.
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
                        .help(PhotoKeepChoice.cannotDeleteNote)
                        .accessibilityHidden(true)
                }
            }
            .frame(width: 20)
            PhotoThumbnail(asset: asset, library: library, side: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: asset.name).font(.app(13, .medium)).lineLimit(1).truncationMode(.middle)
                Text(created).font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1)
                if !marks.isEmpty {
                    Text(verbatim: marks.joined(separator: " · ")).font(.app(11)).foregroundStyle(.inkSecondary).lineLimit(1)
                }
                if let note, !isKept {
                    Text(verbatim: note).font(.app(11)).foregroundStyle(Color.warningText)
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
            SizeText(bytes: asset.size ?? 0, dimmed: isKept || !canSelect)
        }
        .padding(.vertical, 7)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(isKept ? 0.75 : isHovering ? 0.5 : 0)))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onTapGesture { if canSelect { toggle() } }
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
        .accessibilityValue(isKept ? "" : isSelected ? String(localized: "Selected") : String(localized: "Not selected"))
        .accessibilityAddTraits(canSelect ? .isButton : [])
        .accessibilityAction { if canSelect { toggle() } }
        .accessibilityAction(named: Text("Keep This")) { if !isKept { keep() } }
    }

    /// Why it can't go, or why it starts unselected.
    private var note: String? {
        asset.canDelete ? PhotoKeepChoice.holdReason(asset) : PhotoKeepChoice.cannotDeleteNote
    }

    private var created: String {
        asset.created.map { String(localized: "Created \(ListDate.string($0))") } ?? String(localized: "Unknown date")
    }

    /// What sets it apart: favourite, in an album, edited, hidden.
    private var marks: [String] {
        var marks: [String] = []
        if asset.isFavorite { marks.append(String(localized: "Favourite")) }
        if asset.isInAlbum { marks.append(String(localized: "In an album")) }
        if asset.isEdited { marks.append(String(localized: "Edited")) }
        if asset.isHidden { marks.append(String(localized: "Hidden")) }
        return marks
    }

    private var spoken: String {
        let state = isKept ? String(localized: "Kept") : note
        return ([asset.name, state, created] + marks + [asset.size.map(ByteFormat.string)]).compactMap { $0 }.joined(separator: ", ")
    }
}

/// A thumbnail Photos already has on this Mac, never downloaded, over a plain tile until it is ready.
private struct PhotoThumbnail: View {
    let asset: PhotoAsset
    let library: any PhotoLibrary
    let side: CGFloat
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: side > 40 ? 8 : 6, style: .continuous).fill(Color.brand.opacity(0.1))
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
                    .transition(.opacity)
            } else {
                TablerIcon(asset.media == .video ? "video" : "photo").font(.app(side * 0.38)).foregroundStyle(.inkGlyph)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: side > 40 ? 8 : 6, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            if asset.media == .video {
                TablerIcon("play.fill").font(.app(max(7, side * 0.2), .bold)).foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 2)
                    .padding(side > 40 ? 5 : 3)
            }
        }
        .shadow(color: .black.opacity(side > 40 ? 0.3 : 0), radius: 6, y: 3)
        .accessibilityHidden(true)
        .task(id: asset.id) {
            image = nil
            if let thumbnail = await library.thumbnail(of: asset.id, side: side) {
                withAnimation(.easeOut(duration: 0.25)) { image = thumbnail }
            }
        }
    }
}
