import SwiftUI

/// What takes up space, folder by folder: a treemap beside a list, after one full scan.
struct SpaceMapView: View {
    @Environment(SpaceModel.self) private var model
    @Environment(ActivityModel.self) private var activity
    @State private var hoveredID: Int64?
    @State private var isConfirming = false
    @State private var cursor: Int64?
    private let module = Module.spaceMap

    private enum Phase { case intro, scanning, browser, done }

    private var phase: Phase {
        if model.isScanning { return .scanning }
        if model.lastRemoved != nil { return .done }
        return model.hasScanned ? .browser : .intro
    }

    var body: some View {
        ModuleScaffold {
            EmptyView()
        } content: {
            ZStack {
                switch phase {
                case .intro:
                    ModuleIntro(module: module,
                                subtitle: String(localized: "See what takes up space in your home folder. One scan, then open any folder instantly; bigger tiles are bigger folders."),
                                features: [("square.grid.2x2.fill", String(localized: "A map of every folder")), ("folder.fill", String(localized: "Browse folder by folder")),
                                           ("icloud.slash.fill", String(localized: "Never downloads iCloud files"))])
                        .transition(.screen)
                case .scanning:
                    WorkingView(module: module, title: String(localized: "Mapping your files…"), detail: model.scanned.folder,
                                steps: [
                                    WorkStep(title: String(localized: "Items looked at"), symbol: "doc.on.doc.fill", state: .running,
                                             detail: model.scanned.items.formatted()),
                                    WorkStep(title: String(localized: "Space counted"), symbol: "internaldrive.fill", state: .running,
                                             detail: ByteFormat.string(model.scanned.bytes)),
                                ])
                        .transition(.screen)
                case .browser:
                    browser.transition(.screen)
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
        } footer: {
            switch phase {
            case .intro:
                ActionFooter(title: String(localized: "Scan"), theme: module.theme, caption: String(localized: "Home folder")) { Task { await model.scan() } }
            case .scanning:
                // The total is unknown until the walk ends, so the ring spins instead of inventing a percentage.
                ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
            case .browser:
                ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                             caption: model.selection.isEmpty ? String(localized: "Select items to remove")
                                 : String(localized: "\(model.selection.count) selected · \(ByteFormat.string(model.selectedSize))"),
                             message: activity.message(for: model.lastSession) ?? model.lastMessage,
                             progress: model.isRemoving ? .indeterminate : .none,
                             isEnabled: !model.selection.isEmpty && !model.isRemoving,
                             reviewExpired: model.isReviewExpired ? { Task { await model.recheck() } } : nil,
                             details: activity.message(for: model.lastSession) == nil ? model.lastFailures : []) {
                    if model.reviewIsCurrent() { isConfirming = true }
                }
            case .done:
                ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                    withAnimation(.screen) { model.dismissCompletion() }
                }
            }
        }
        // Live updates follow the scanned folder only while the map is on screen.
        .onAppear { model.viewAppeared() }
        .onDisappear { model.viewDisappeared() }
        .confirmationDialog("Move \(model.selection.count) items to the Trash?",
                            isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.removeSelected() } }
        } message: {
            Text("\(ByteFormat.string(model.selectedSize)) will be moved to the Trash, including everything inside selected folders. You can put them back until you empty the Trash.")
        }
    }

    // MARK: Browser

    private var browser: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            ResultsHeader(figure: HeadlineFigure(value: model.totalSize,
                                                 caption: String(localized: "in \(model.current.map(DisplayName.of) ?? "")"))) {
                UndoButton(action: activity.undoAction(for: model.lastSession), tint: module.theme.accent)
                Button("Choose Folder…") { Task { await model.chooseFolder() } }.buttonStyle(PillButtonStyle())
                RescanButton { Task { await model.scan(root: model.trail.first ?? FileFacts.userHome) } }
            }
            .padding(.bottom, -8)

            SpaceInfoLine(disk: model.disk, showsLegend: model.showsCloudLegend, isUpdating: model.isUpdating)

            MasterDetail {
                list.glassPanel()
                chart
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .selectionCommands {
            for node in model.nodes where node.url.map({ model.removable.contains($0) && !model.selection.contains($0) }) ?? false {
                model.toggle(node)
            }
        } deselectAll: {
            for node in model.nodes where node.url.map(model.selection.contains) ?? false { model.toggle(node) }
        }
    }

    private var breadcrumbs: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(Array(model.trail.enumerated()), id: \.offset) { index, url in
                    if index > 0 {
                        TablerIcon("chevron.compact.right").font(.app(12, .bold)).foregroundStyle(.inkGlyph)
                            .accessibilityHidden(true)
                    }
                    let isLast = index == model.trail.count - 1
                    Button {
                        Task { await model.goBack(to: index) }
                    } label: {
                        HStack(spacing: 6) {
                            TablerIcon(index == 0 ? "house.fill" : "folder.fill").font(.app(11))
                            Text(DisplayName.sanitized(index == 0 ? url.abbreviatedPath : url.lastPathComponent)).lineLimit(1)
                                .font(.app(12, .semibold))
                        }
                    }
                    .buttonStyle(PillButtonStyle(tint: isLast ? module.theme.accent : .white))
                    .allowsHitTesting(!isLast)
                    .help(url.abbreviatedPath)
                    .transition(.move(edge: .leading).combined(with: .opacity))
                }
            }
        }
        .scrollIndicators(.never)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var chart: some View {
        ZStack {
            if model.isMeasuring {
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large).tint(Color.navy)
                    Text("Measuring \(model.current.map(DisplayName.of) ?? "folder")…").foregroundStyle(.inkSecondary)
                }
                .transition(.opacity)
            } else if model.nodes.isEmpty {
                EmptyPanelMessage(symbol: "folder", title: "This folder is empty or can’t be read.")
            } else {
                // A new folder zooms in or out.
                Treemap(nodes: model.nodes, hoveredID: $hoveredID, selection: model.selection, activate: activate)
                    .padding(6)
                    .glassPanel(cornerRadius: 22)
                    .id(model.current?.path ?? "")
                .transition(.asymmetric(
                    insertion: .scale(scale: model.isGoingDeeper ? 0.7 : 1.25).combined(with: .opacity),
                    removal: .scale(scale: model.isGoingDeeper ? 1.25 : 0.7).combined(with: .opacity)))
            }
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.85), value: model.current)
    }

    private var list: some View {
        let largest = Double(model.nodes.first?.size ?? 1)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if model.trail.count > 1 {
                    Button { Task { await model.goBack(to: model.trail.count - 2) } } label: {
                        TablerIcon("chevron.left").font(.app(11, .bold)).frame(width: 26, height: 26)
                            .foregroundStyle(Color.navy)
                            .background(Circle().fill(.white.opacity(0.9)))
                            .shadow(color: Color(hex: 0x3A55A8).opacity(0.12), radius: 6, y: 2)
                            .contentShape(Circle())
                    }
                    .buttonStyle(PressScaleStyle())
                    .keyboardShortcut("[", modifiers: .command)
                    .help("Back (⌘[)")
                    .accessibilityLabel("Back")
                    .transition(.scale.combined(with: .opacity))
                }
                breadcrumbs
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .animation(.screen, value: model.trail.count)
            Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.nodes) { node in
                        SpaceRow(node: node, fraction: Double(node.size) / largest, color: SpacePalette.color(for: node),
                                 isHovered: hoveredID == node.id, isRemovable: node.url.map(model.removable.contains) ?? false,
                                 lockReason: node.url.flatMap { model.refusals[$0]?.description },
                                 isSelected: node.url.map(model.selection.contains) ?? false,
                                 toggle: { model.toggle(node) }, activate: { activate(node) })
                            .onHover { hovering in withAnimation(.easeOut(duration: 0.12)) { hoveredID = hovering ? node.id : nil } }
                            .listCursorRow(node.id, cornerRadius: 11, inset: 0)
                    }
                    if !model.cloudOnly.isEmpty {
                        CloudOnlyRow(cloudOnly: model.cloudOnly)
                    }
                }
                .padding(6)
            }
            .scrollIndicators(.never)
            .listEdgeFade()
            .keyboardList(model.nodes.map(\.id), cursor: $cursor, takesFocusOnAppear: true, toggle: { id in
                if let node = model.nodes.first(where: { $0.id == id }) { withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { model.toggle(node) } }
            }, open: { id in
                if let node = model.nodes.first(where: { $0.id == id }), node.canOpen { activate(node) }
            })
            .id(model.current)
        }
    }

    /// Folders open; files and packages toggle their selection.
    private func activate(_ node: SpaceNode) {
        if node.canOpen {
            hoveredID = nil
            Task { await model.open(node) }
        } else {
            withAnimation(.spring(response: 0.3, dampingFraction: 0.7)) { model.toggle(node) }
        }
    }
}

enum SpacePalette {
    static let colors: [Color] = [
        Color(hex: 0x52E0FF), Color(hex: 0x7A8BFF), Color(hex: 0xB07BFF), Color(hex: 0x3BE0B0),
        Color(hex: 0xFF7EB6), Color(hex: 0xFFB454), Color(hex: 0x5BC8FF), Color(hex: 0x9C8CFF),
    ]

    static func color(for node: SpaceNode) -> Color {
        node.kind == .other ? Color(hex: 0x8A93A6) : colors[Int(node.id) % colors.count]
    }
}

// MARK: - List

private struct SpaceRow: View {
    let node: SpaceNode
    let fraction: Double
    let color: Color
    let isHovered: Bool
    let isRemovable: Bool
    /// Why it can't be removed, when the checks said no.
    var lockReason: String?
    let isSelected: Bool
    let toggle: () -> Void
    let activate: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            if isRemovable {
                SelectionCheck(state: isSelected ? .on : .off, tint: ModuleTheme.spaceMap.accent, action: toggle)
            } else if node.isIgnored {
                TablerIcon("eye.slash.fill").font(.app(11)).foregroundStyle(.inkGlyph).frame(width: 20)
                    .help("On your ignore list: CLMM won’t remove it.")
                    .accessibilityLabel("On your ignore list: CLMM won’t remove it.")
                    .transition(.scale.combined(with: .opacity))
            } else {
                TablerIcon("lock.fill").font(.app(11)).foregroundStyle(.inkGlyph).frame(width: 20)
                    .help(node.kind == .other ? "Open the folder in Finder to see these items."
                          : lockReason.map { LocalizedStringKey($0) } ?? "Protected location: CLMM won’t remove it.")
                    .accessibilityLabel(node.kind == .other ? "Open the folder in Finder to see these items."
                          : lockReason.map { LocalizedStringKey($0) } ?? "Protected location: CLMM won’t remove it.")
            }
            icon
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(DisplayName.sanitized(node.name)).font(.app(13, .medium)).lineLimit(2).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(DisplayName.sanitized(node.name))
                    if let mark = node.cloudMark {
                        CloudMarkIcon(mark: mark, cloudOnly: node.cloudOnly).font(.app(11))
                    }
                    Spacer(minLength: 6)
                    Text(ByteFormat.string(node.size)).font(.app(12)).monospacedDigit().foregroundStyle(Color.ink)
                        .fixedSize()
                }
                GeometryReader { proxy in
                    Capsule().fill(Color.brand.opacity(0.12)).overlay(alignment: .leading) {
                        Capsule().fill(LinearGradient(colors: [color, color.opacity(0.6)], startPoint: .leading, endPoint: .trailing))
                            .frame(width: max(3, proxy.size.width * fraction))
                    }
                }
                .frame(height: 4)
            }
            TablerIcon("chevron.right").font(.app(10, .bold))
                .foregroundStyle(.inkGlyph)
                .opacity(node.canOpen ? 1 : 0)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(.white.opacity(isHovered ? 0.55 : 0)))
        .contentShape(.rect)
        .onTapGesture(perform: activate)
        .revealInFinderMenu(node.url, canIgnore: !node.isIgnored)
    }

    @ViewBuilder private var icon: some View {
        if let url = node.url, FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) {
            AppIcon(url: url, size: 26)
        } else {
            TablerIcon(node.kind == .other ? "ellipsis.circle.fill" : node.canOpen ? "folder.fill" : "doc.fill")
                .font(.app(18))
                .foregroundStyle(color)
                .frame(width: 26, height: 26)
        }
    }
}

// MARK: - Treemap

private struct Treemap: View {
    let nodes: [SpaceNode]
    @Binding var hoveredID: Int64?
    let selection: Set<URL>
    let activate: (SpaceNode) -> Void

    var body: some View {
        GeometryReader { proxy in
            let bounds = CGRect(origin: .zero, size: proxy.size).insetBy(dx: 6, dy: 6)
            let rects = SpaceLayout.layout(items: nodes.map { ($0.id, Double($0.size)) }, in: bounds)
            let byID = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            ZStack(alignment: .topLeading) {
                ForEach(rects, id: \.id) { entry in
                    if let node = byID[entry.id], entry.rect.width >= 6, entry.rect.height >= 6 {
                        Tile(node: node, color: SpacePalette.color(for: node), size: entry.rect.size, isHovered: hoveredID == node.id,
                             isSelected: node.url.map(selection.contains) ?? false)
                            .frame(width: entry.rect.width, height: entry.rect.height)
                            // Gestures sit on the tile's own frame, before it is placed, so they cover exactly the tile.
                            .contentShape(Rectangle())
                            .onTapGesture { activate(node) }
                            .onHover { hovering in
                                (hovering ? NSCursor.pointingHand : NSCursor.arrow).set()
                                withAnimation(.easeOut(duration: 0.12)) { hoveredID = hovering ? node.id : (hoveredID == node.id ? nil : hoveredID) }
                            }
                            .revealInFinderMenu(node.url, canIgnore: !node.isIgnored)
                            .help(Text(verbatim: "\(DisplayName.sanitized(node.name)) — \(ByteFormat.string(node.size))"))
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(verbatim: "\(DisplayName.sanitized(node.name)), \(ByteFormat.string(node.size))"))
                            .accessibilityAddTraits(.isButton)
                            .accessibilityAction { activate(node) }
                            .position(x: entry.rect.midX, y: entry.rect.midY)
                            .zIndex(hoveredID == node.id ? 1 : 0)
                    }
                }
            }
        }
    }
}

private struct Tile: View {
    let node: SpaceNode
    let color: Color
    let size: CGSize
    let isHovered: Bool
    let isSelected: Bool

    /// The label sizes to try, largest first, down to 11 points.
    static func labelSizes(largest: CGFloat) -> [CGFloat] {
        let top = (largest * 2).rounded() / 2
        return [top] + [14, 12, 11].filter { $0 < top }
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(LinearGradient(colors: [color.opacity(isHovered ? 0.95 : 0.8), color.opacity(isHovered ? 0.62 : 0.45)],
                                 startPoint: .topLeading, endPoint: .bottomTrailing)
                .shadow(.inner(color: .white.opacity(0.35), radius: 4, x: 0, y: 2)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(isSelected ? 1 : isHovered ? 0.7 : 0.2), lineWidth: isSelected ? 3 : 1))
            .overlay(alignment: .topLeading) {
                // Name and size on a dark pill; smaller before cut, and no label at all on a tile too small for one.
                if size.width >= 70, size.height >= 40 {
                    ViewThatFits(in: .horizontal) {
                        ForEach(Self.labelSizes(largest: size.width > 170 ? 14 : 12), id: \.self) { nameSize in
                            pill(nameSize: nameSize)
                        }
                        Color.clear.frame(width: 1, height: 1)
                    }
                    .frame(maxWidth: size.width - 16, alignment: .leading)
                    .padding(8)
                }
            }
            .overlay(alignment: .topTrailing) {
                if isSelected {
                    TablerIcon("checkmark.circle.fill").foregroundStyle(.white).padding(8)
                }
            }
            .padding(3)
            .scaleEffect(isHovered ? 1.02 : 1)
            .shadow(color: color.opacity(isHovered ? 0.6 : 0), radius: 16)
            .contentShape(.rect)
    }

    private func pill(nameSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(spacing: 5) {
                if node.canOpen { TablerIcon("folder.fill").font(.app(10)) }
                Text(DisplayName.sanitized(node.name)).font(.app(nameSize, .semibold)).lineLimit(1).fixedSize()
                if let mark = node.cloudMark { CloudMarkIcon(mark: mark, cloudOnly: node.cloudOnly).font(.app(10)) }
            }
            Text(ByteFormat.string(node.size)).font(.app(11)).monospacedDigit().fixedSize()
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(0.88)))
        .fixedSize()
    }
}

// MARK: - Disk and cloud

/// Under the header: the disk's free space as Finder words it, and what the cloud marks mean when any show.
private struct SpaceInfoLine: View {
    let disk: DiskSpace?
    let showsLegend: Bool
    let isUpdating: Bool

    var body: some View {
        HStack(spacing: 14) {
            if let disk, disk.total > 0 {
                Label {
                    Text(verbatim: [disk.name, disk.availableText].compactMap { $0 }.joined(separator: ": "))
                } icon: {
                    TablerIcon("internaldrive")
                }
                .help(disk.purgeable > 0 ? DiskSpace.purgeableHelp : "")
            }
            if isUpdating {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Updating changed folders…")
                }
                .transition(.opacity)
            }
            Spacer(minLength: 8)
            if showsLegend {
                HStack(spacing: 12) {
                    Label { Text("Downloaded from the cloud") } icon: { CloudMarkIcon(mark: .downloaded) }
                        .help(String(localized: "In iCloud or cloud storage, downloaded on this Mac"))
                    Label { Text("Partly in the cloud") } icon: { CloudMarkIcon(mark: .partlyInCloud) }
                        .help(String(localized: "Partly only in the cloud, not counted"))
                }
                .transition(.opacity)
            }
        }
        .font(.app(11))
        .foregroundStyle(.inkSecondary)
        .lineLimit(1)
        .labelStyle(CompactLabelStyle())
        .animation(.easeOut(duration: 0.2), value: isUpdating)
        .animation(.easeOut(duration: 0.2), value: showsLegend)
    }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon
            configuration.title
        }
    }
}

/// The cloud mark of an item: filled when its data is on this Mac, outlined when some of it is only in the cloud.
private struct CloudMarkIcon: View {
    let mark: SpaceNode.CloudMark
    var cloudOnly = CloudOnly()

    var body: some View {
        TablerIcon(mark == .downloaded ? "icloud.fill" : "icloud")
            .foregroundStyle(.inkSecondary)
            .help(help)
            .accessibilityLabel(help)
    }

    private var help: String {
        switch mark {
        case .downloaded: String(localized: "In iCloud or cloud storage, downloaded on this Mac")
        case .partlyInCloud:
            cloudOnly.isEmpty ? String(localized: "Partly only in the cloud, not counted")
                : String(localized: "\(cloudOnly.items) items inside are only in the cloud (\(ByteFormat.string(cloudOnly.bytes))), not counted")
        }
    }
}

/// The last row of the list: what the folder on screen holds only in the cloud, which its size leaves out.
private struct CloudOnlyRow: View {
    let cloudOnly: CloudOnly

    var body: some View {
        HStack(spacing: 10) {
            TablerIcon("icloud").font(.app(11)).foregroundStyle(.inkGlyph).frame(width: 20)
            TablerIcon("icloud.and.arrow.down").font(.app(16)).foregroundStyle(.inkSecondary).frame(width: 26, height: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(cloudOnly.items) items only in the cloud").font(.app(13, .medium))
                Text("Not downloaded, so not counted here. Opening one downloads it.").font(.app(11)).foregroundStyle(.inkTertiary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 6)
            Text(ByteFormat.string(cloudOnly.bytes)).font(.app(12)).monospacedDigit().foregroundStyle(.inkSecondary).fixedSize()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}
