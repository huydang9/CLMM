import SwiftUI

struct CleanupView: View {
    @Environment(JunkModel.self) private var model
    @Environment(ActivityModel.self) private var activity
    @State private var focusedKind: JunkKind?
    @State private var itemCursor: URL?
    @State private var isConfirming = false
    /// What the confirmation is about: the whole selection (nil), or the selected items of one category.
    @State private var cleanScope: JunkKind?
    /// The apps holding selected items when the confirmation opened, for Quit Apps and Clean.
    @State private var holders = JunkModel.Holders()
    @State private var reportAction: ReportAction?
    @State private var isManagingAgents = false
    private enum Filter { case all, selected, tools }
    @State private var filter: Filter = Self.opensAtReports ? .tools : .all
    /// The categories Selected shows, taken when it is picked: unchecking one there doesn't make it vanish under the
    /// pointer; picking Selected again takes a fresh list.
    @State private var selectedFilterKinds: Set<JunkKind> = []
    /// The category whose items are shown, in place of the overview of cards.
    @State private var openedKind: JunkKind?
    /// Categories as a table instead of a grid of cards; remembered.
    @AppStorage("cleanupCategoriesAsTable") private var showsTable = false
    /// Categories opened in place in the table, showing their items under their row.
    @State private var expandedKinds: Set<JunkKind> = []
    /// Opened categories showing every item, not only the first `tableItemLimit`.
    @State private var fullyShownKinds: Set<JunkKind> = []
    private static let tableItemLimit = 25
    private let module = Module.cleanup

    private enum Phase { case intro, scanning, results, clean, cleaning, done }

    private var phase: Phase {
        if model.isCleaning { return .cleaning }
        if model.isScanning { return .scanning }
        if model.lastCleanedSize != nil { return .done }
        if model.hasScanned { return model.categories.isEmpty && model.reports.isEmpty ? .clean : .results }
        return .intro
    }

    var body: some View {
        ModuleScaffold(footerHeight: phase == .results ? 0 : 84) {
            ZStack {
                switch phase {
                case .intro:
                    ModuleIntro(module: module,
                                subtitle: String(localized: "Remove caches, logs and other leftovers that only take up space. You see everything before it goes."),
                                features: [("archivebox.fill", String(localized: "Caches & logs")), ("hammer.fill", String(localized: "Xcode & developer junk")),
                                           ("trash.fill", String(localized: "Trash"))])
                        .transition(.screen)
                case .scanning:
                    WorkingView(module: module, title: String(localized: "Looking for junk…"), detail: model.currentItem, steps: scanSteps)
                        .transition(.screen)
                case .results:
                    review.transition(.screen)
                case .clean:
                    CompletionView(module: module, title: String(localized: "Your Mac is clean"), amount: 0, caption: String(localized: "of junk found"),
                                   message: String(localized: "Nothing to clean right now."))
                        .transition(.screen)
                case .cleaning:
                    WorkingView(module: module, title: String(localized: "Cleaning…"), detail: model.currentItem, steps: model.cleaningSteps)
                        .transition(.screen)
                case .done:
                    model.completion(module: module, activity: activity)
                        .transition(.screen)
                }
            }
            .animation(.screen, value: phase)
            .safeAreaInset(edge: .top, spacing: 0) {
                if phase == .intro || phase == .results { FullDiskAccessBanner(theme: module.theme) }
            }
        } footer: {
            switch phase {
            case .intro, .clean:
                ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
            case .scanning:
                ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .determinate(model.progress), isEnabled: false) {}
            case .results:
                // Clean lives on the hero card and the detail page's bar.
                EmptyView()
            case .cleaning:
                ActionFooter(title: String(localized: "Cleaning"), theme: module.theme, progress: .determinate(model.progress), isEnabled: false) {}
            case .done:
                ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                    withAnimation(.screen) { model.finishReview() }
                }
            }
        }
        .confirmationDialog("Clean \(ByteFormat.string(scopeSize)) of junk?", isPresented: $isConfirming) {
            if !holders.isEmpty {
                Button("Quit Apps and Clean", role: .destructive) {
                    let kinds = scopeKinds
                    Task { await model.clean(only: kinds, quittingApps: true) }
                }
            }
            Button("Clean", role: .destructive) {
                let kinds = scopeKinds
                Task { await model.clean(only: kinds) }
            }
        } message: {
            Text(verbatim: [model.confirmationMessage(for: scopeKinds), JunkModel.holdingNote(holders)].compactMap { $0 }
                .joined(separator: "\n\n"))
        }
        .confirmationDialog(reportAction?.title ?? "", isPresented: isConfirmingReportAction, presenting: reportAction) { action in
            Button(action.button, role: .destructive) { Task { await run(action) } }
        } message: { action in
            Text(verbatim: action.message)
        }
        .sheet(isPresented: $isManagingAgents) { LaunchAgentsSheet(theme: module.theme) }
        .onChange(of: model.isScanning) {
            filter = .all
            openedKind = nil
        }
        // After a clean every category shows again; what was skipped is marked on its category, not filtered to.
        .onChange(of: model.isCleaning) {
            if !model.isCleaning { filter = .all }
        }
        .onChange(of: model.reports.isEmpty) { if model.reports.isEmpty { filter = .all } }
        .onChange(of: filter) {
            if filter == .selected {
                selectedFilterKinds = Set(model.categories.filter { model.selectedSize(in: $0) > 0 }.map(\.kind))
            }
        }
        .onAppear {
            #if DEBUG
            if PreviewLaunch.current?.module == .cleanup, PreviewLaunch.current?.variant == "agents" { isManagingAgents = true }
            // `--preview cleanup:results:detail` opens the first category's items.
            // "detail" opens the first category, "detail-<kind>" that one, e.g. detail-aiHistory.
            if PreviewLaunch.current?.module == .cleanup, let variant = PreviewLaunch.current?.variant, variant.hasPrefix("detail") {
                let named = variant.split(separator: "-").dropFirst().first.map(String.init)
                openedKind = model.categories.first { named == nil || "\($0.kind)" == named }?.kind
            }
            #endif
        }
    }

    /// `--preview cleanup:results:reports` opens the tools tab.
    private static var opensAtReports: Bool {
        #if DEBUG
        PreviewLaunch.current?.module == .cleanup && PreviewLaunch.current?.variant == "reports"
        #else
        false
        #endif
    }

    private var isConfirmingReportAction: Binding<Bool> {
        Binding(get: { reportAction != nil }, set: { if !$0 { reportAction = nil } })
    }

    private func run(_ action: ReportAction) async {
        switch action {
        case .pruneDocker(let target, _): await model.pruneDocker(target)
        case .deleteSimulators: await model.deleteUnavailableSimulators()
        case .deleteRuntime(let runtime): await model.deleteRuntime(runtime)
        case .simulator(let action, let simulator): await model.perform(action, on: simulator)
        case .android(let action, let emulator): await model.perform(action, on: emulator)
        case .thinSnapshots: await model.thinSnapshots()
        }
    }

    private var showsTools: Bool {
        model.categories.isEmpty || (filter == .tools && !model.reports.isEmpty)
    }

    /// The categories the overview shows: all of them, or those with something selected.
    private var visibleCategories: [JunkCategory] {
        filter == .selected ? model.categories.filter { selectedFilterKinds.contains($0.kind) } : model.categories
    }

    private var canClean: Bool { !model.selection.isEmpty && model.busyReport == nil }

    private var scopeKinds: Set<JunkKind>? { cleanScope.map { [$0] } }
    private var scopeSize: Int64 { model.selectedItems(in: scopeKinds).reduce(0) { $0 + $1.item.size } }

    /// Asks before cleaning the whole selection, or (from a category's page) only that category's selected items.
    private func askToClean(only kind: JunkKind? = nil) {
        cleanScope = kind
        holders = model.holders(model.selectedItems(in: kind.map { [$0] }))
        if model.reviewIsCurrent() { isConfirming = true }
    }

    private func rescan() {
        Task { await model.scan(rewalkingProjects: true) }
    }

    private var review: some View {
        Group {
            if showsTools {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    ScrollView {
                        ReportSection(reports: model.reports, busy: model.busyReport, busyRow: model.busyRow,
                                      confirm: { reportAction = $0 }, manageAgents: { isManagingAgents = true })
                            .padding(18)
                    }
                    .glassPanel()
                    .padding(.bottom, 20)
                }
            } else if let kind = openedKind, let category = model.categories.first(where: { $0.kind == kind }) {
                detail(category)
                    .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
            } else {
                overview
                    .transition(.opacity)
            }
        }
        .animation(.snappy(duration: 0.3), value: openedKind)
        .selectionCommands {
            model.selection.formUnion(model.categories.flatMap(\.items).map(\.url))
        } deselectAll: {
            model.selection.removeAll()
        }
    }

    // MARK: Overview

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            // The module's name is in the title bar above; this line says what the scan found.
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(ByteFormat.string(model.totalSize)).font(.app(20, .bold)).monospacedDigit()
                Text("of junk found").font(.app(14)).foregroundStyle(.inkSecondary)
            }
            .lineLimit(1)
            Spacer(minLength: 12)
            if !model.categories.isEmpty {
                ChipPicker(options: model.reports.isEmpty ? [.all, .selected] : [.all, .selected, .tools], selection: $filter,
                           title: { filter in
                               switch filter {
                               case .all: String(localized: "All")
                               case .selected: String(localized: "Selected")
                               case .tools: String(localized: "Tools")
                               }
                           }, tint: module.theme.accent)
                .accessibilityLabel(Text("Review"))
            }
            RescanButton { rescan() }.disabled(model.busyReport != nil)
        }
    }

    private var overview: some View {
        let categories = visibleCategories
        let allOn = !model.categories.isEmpty && model.categories.allSatisfy { model.checkState(of: $0) == .on }
        return VStack(alignment: .leading, spacing: 20) {
            header
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    HStack(alignment: .firstTextBaseline) {
                        Text("Categories").font(.app(19, .bold))
                        Spacer()
                        LayoutToggle(showsTable: $showsTable)
                            .padding(.trailing, 8)
                        Button(allOn ? String(localized: "Deselect All") : String(localized: "Select All")) {
                            if allOn { model.selection.removeAll() } else { model.selection.formUnion(model.categories.flatMap(\.items).map(\.url)) }
                        }
                        .buttonStyle(.plain)
                        .font(.app(13, .semibold))
                        .foregroundStyle(Color.brand)
                    }
                    .padding(.horizontal, 4)
                    if categories.isEmpty {
                        VStack(spacing: 12) {
                            EmptyPanelMessage(symbol: "checkmark.circle", title: "Select items to remove")
                            Button("Show All") { filter = .all }.buttonStyle(PillButtonStyle())
                        }
                        .frame(height: 220)
                        .frame(maxWidth: .infinity)
                        .glassPanel()
                    } else if showsTable {
                        let failures = failureReasons
                        CategoryTable(categories: categories, expanded: expandedKinds, selectedSize: { model.selectedSize(in: $0) },
                                      skipped: { skippedCount(in: $0, failures: failures) },
                                      state: { model.checkState(of: $0) }, toggle: { model.toggle($0) },
                                      // At once, not animated: animating would lay the whole screen out again every frame.
                                      expand: { category in
                                          if expandedKinds.contains(category.kind) { expandedKinds.remove(category.kind) }
                                          else { expandedKinds.insert(category.kind) }
                                      },
                                      open: { openedKind = $0.kind }) { category in
                            // A long category shows its first items; the rest on request, or on its own page.
                            let showsAll = fullyShownKinds.contains(category.kind) || category.items.count <= Self.tableItemLimit
                            ForEach(showsAll ? category.items : Array(category.items.prefix(Self.tableItemLimit))) { item in
                                let reason = failures[item.url] ?? item.contents?.lazy.compactMap { failures[$0.url] }.first
                                CategoryItemRow(item: item, note: reason ?? item.note, isOn: model.selection.contains(item.url)) {
                                    model.toggle(item.url)
                                }
                                .revealInFinderMenu(item.url, canIgnore: true)
                            }
                            if !showsAll {
                                HStack(spacing: 14) {
                                    Color.clear.frame(width: 20 + 14 + 32, height: 1)
                                    Button { fullyShownKinds.insert(category.kind) } label: {
                                        Text("Show All \(category.items.count) Items").font(.app(12, .semibold)).foregroundStyle(Color.brand)
                                            .contentShape(.rect)
                                    }
                                    .buttonStyle(.plain)
                                    Spacer()
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 6)
                            }
                        }
                        .transition(.opacity)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 16)], spacing: 16) {
                            ForEach(categories) { category in
                                CategoryCard(category: category, selectedSize: model.selectedSize(in: category),
                                             skipped: skippedCount(in: category, failures: failureReasons),
                                             state: model.checkState(of: category),
                                             toggle: { model.toggle(category) },
                                             open: { openedKind = category.kind })
                            }
                        }
                    }
                }
                // Room inside the scroll area for the cards' soft shadows, which it clips.
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.never)
            // Cards scroll under the header and fade out at the top edge, never over it.
            .mask(VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 18)
                Color.black
            })
            // The shadow room reaches past the header's edges, so the cards still line up with the title.
            .padding(.horizontal, -24)
            .padding(.top, -14)
        }
    }

    private var hero: some View {
        let selected = model.selectedItems
        let count = selected.reduce(0) { $0 + $1.item.itemCount }
        let permanent = selected.contains { $0.kind.deletesPermanently }
        let fraction = model.totalSize > 0 ? Double(model.selectedSize) / Double(model.totalSize) : 0
        return HStack(spacing: 26) {
            HeroRing(fraction: fraction)
            VStack(alignment: .leading, spacing: 8) {
                Text("Ready to clean").font(.app(14)).foregroundStyle(.white.opacity(0.88))
                Text(ByteFormat.string(model.selectedSize))
                    .font(.app(38, .bold)).monospacedDigit()
                    .contentTransition(.numericText(value: Double(model.selectedSize)))
                    .animation(.snappy(duration: 0.25), value: model.selectedSize)
                HStack(spacing: 8) {
                    if permanent {
                        GlassChip(symbol: "exclamationmark.triangle.fill", text: String(localized: "Includes permanent deletion"))
                    } else {
                        GlassChip(symbol: "trash", text: String(localized: "\(count) items"))
                    }
                    if !model.lastFailures.isEmpty {
                        SkippedDetailsButton(failures: model.lastFailures, tint: .white)
                    }
                }
                if let message = model.lastMessage {
                    Text(message).font(.app(12)).foregroundStyle(.white.opacity(0.88)).lineLimit(2).help(message)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 10) {
                if model.isReviewExpired {
                    Text(CleanupPlan.expiredMessage).font(.app(12)).foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.trailing).frame(maxWidth: 220, alignment: .trailing)
                    Button("Scan Again", action: rescan).buttonStyle(HeroButtonStyle(kind: .light))
                } else {
                    if filter != .selected {
                        Button("Review Selected") { filter = .selected }
                            .buttonStyle(HeroButtonStyle(kind: .light))
                            .disabled(model.selection.isEmpty)
                    }
                    Button("Clean") { askToClean() }
                        .buttonStyle(HeroButtonStyle(kind: .dark))
                        .keyboardShortcut(.defaultAction)
                        .disabled(!canClean)
                }
            }
            .fixedSize()
        }
        .foregroundStyle(.white)
        .padding(26)
        .background(HeroBackground())
    }

    // MARK: Detail

    private func detail(_ category: JunkCategory) -> some View {
        let failures = failureReasons
        let state = model.checkState(of: category)
        let items = category.items
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                CircleIconButton(symbol: "chevron.left", help: String(localized: "Back")) { openedKind = nil }
                    .keyboardShortcut(.cancelAction)
                Text("Categories").font(.app(17, .semibold)).foregroundStyle(.inkSecondary)
                Spacer()
                RescanButton { rescan() }.disabled(model.busyReport != nil)
            }

            HStack(alignment: .center, spacing: 20) {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(.white.opacity(0.22))
                    .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(.white.opacity(0.55), lineWidth: 1))
                    .frame(width: 64, height: 64)
                    .overlay(TablerIcon(category.kind.symbol).font(.app(28)).tablerFilled())
                VStack(alignment: .leading, spacing: 6) {
                    Text(category.kind.title).font(.app(26, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                    Text(category.kind.detail).font(.app(13)).foregroundStyle(.white.opacity(0.88))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        GlassChip(symbol: "checkmark", text: ByteFormat.string(model.selectedSize(in: category)) + " " + String(localized: "selected"))
                        GlassChip(symbol: "square.stack", text: String(localized: "\(items.count) items"))
                    }
                    .padding(.top, 4)
                }
                .layoutPriority(1)
                Spacer(minLength: 8)
                Button(state == .on ? String(localized: "Deselect All") : String(localized: "Select All")) { model.toggle(category) }
                    .buttonStyle(HeroButtonStyle(kind: .light))
                    .fixedSize()
            }
            .foregroundStyle(.white)
            .padding(24)
            .background(HeroBackground())

            Text("Items").font(.app(19, .bold)).padding(.horizontal, 4)

            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                        itemRow(item, failures: failures)
                            .listCursorRow(item.url)
                        if index < items.count - 1 {
                            Rectangle().fill(.white.opacity(0.9)).frame(height: 1).padding(.leading, 64).padding(.trailing, 16)
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            .listEdgeFade()
            .glassPanel()
            .keyboardList(items.map(\.url), cursor: $itemCursor, takesFocusOnAppear: true) { model.toggle($0) }

            cleanBar(category)
                .padding(.bottom, 14)
        }
    }

    /// How many of a category's items the last clean skipped.
    private func skippedCount(in category: JunkCategory, failures: [URL: String]) -> Int {
        guard !failures.isEmpty else { return 0 }
        return category.items.filter { item in
            failures[item.url] != nil || (item.contents?.contains { failures[$0.url] != nil } ?? false)
        }.count
    }

    /// Why the last clean skipped each item, by item.
    private var failureReasons: [URL: String] {
        Dictionary(model.lastFailures.map { ($0.url, $0.message) }, uniquingKeysWith: { first, _ in first })
    }

    /// One item to review, on a category's page and opened in place in the table: its check, why it is held or was
    /// skipped, its size, and Reveal in Finder and Ignore in its menu.
    private func itemRow(_ item: JunkItem, failures: [URL: String]) -> some View {
        let reason = failures[item.url] ?? item.contents?.lazy.compactMap { failures[$0.url] }.first
        return ReviewRow(title: item.displayName, detail: item.owner,
                         path: item.url.deletingLastPathComponent().abbreviatedPath,
                         note: reason ?? item.note, size: item.size, isOn: model.selection.contains(item.url),
                         tint: module.theme.accent,
                         symbol: item.fingerprint?.isRegularFile == true ? "doc.fill" : "folder.fill") {
            model.toggle(item.url)
        }
        .revealInFinderMenu(item.url, canIgnore: true)
    }

    /// The floating bar under a category's items: what is selected in this category, Back, and Clean for those only.
    @ViewBuilder private func cleanBar(_ category: JunkCategory) -> some View {
        if model.isReviewExpired {
            ReviewExpiredNotice(theme: module.theme, rescan: rescan)
                .padding(.horizontal, 24).padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(ActionBarBackground())
        } else {
            let selected = model.selectedItems(in: [category.kind])
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ByteFormat.string(model.selectedSize(in: category))).font(.app(18, .bold)).monospacedDigit()
                        .foregroundStyle(.white)
                    Text(String(localized: "\(selected.reduce(0) { $0 + $1.item.itemCount }) items") + " · " + String(localized: "Selected"))
                        .font(.app(12)).foregroundStyle(.white.opacity(0.88))
                }
                .padding(.leading, 18)
                Spacer(minLength: 8)
                Button("Back") { openedKind = nil }.buttonStyle(HeroButtonStyle(kind: .light))
                Button("Clean") { askToClean(only: category.kind) }
                    .buttonStyle(HeroButtonStyle(kind: .dark))
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty || model.busyReport != nil)
            }
            .padding(6)
            .background(ActionBarBackground())
        }
    }

    private var scanSteps: [WorkStep] {
        let counts = model.counts
        return [
            WorkStep(title: String(localized: "Running apps checked"), symbol: "app.badge.checkmark", state: .done),
            WorkStep(title: String(localized: "Items measured"), symbol: "archivebox.fill", state: .running,
                     detail: counts.total > 0 ? String(localized: "\(counts.done.formatted()) of \(counts.total.formatted())") : nil),
        ]
    }
}

/// The ring on the hero card: how much of the junk found is selected.
/// How much of what was found is selected, as a white ring on a hero card.
struct HeroRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.22), lineWidth: 11)
            Circle()
                .trim(from: 0, to: min(max(fraction, 0.001), 1))
                .stroke(.white, style: StrokeStyle(lineWidth: 11, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeOut(duration: 0.4), value: fraction)
            VStack(spacing: 0) {
                Text(verbatim: "\(Int((fraction * 100).rounded()))%").font(.app(26, .bold)).monospacedDigit()
                Text("selected").font(.app(11)).foregroundStyle(.white.opacity(0.85))
            }
        }
        .frame(width: 118, height: 118)
        .accessibilityElement(children: .combine)
    }
}

/// One category on the overview, as a card: a coloured tile, the check, the size selected with a
/// bar against the whole, and how many items. Clicking the card opens its items; the check selects them all.
private struct CategoryCard: View {
    let category: JunkCategory
    let selectedSize: Int64
    /// Items the last clean skipped, marked so it's clear why the category is still here.
    var skipped = 0
    let state: CheckState
    let toggle: () -> Void
    let open: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                GlossyIcon(symbol: category.kind.symbol, theme: category.kind.tileTheme, size: 44)
                Spacer()
                SelectionCheck(state: state, tint: Color.brand, action: toggle)
            }
            Text(category.kind.title).font(.app(15, .semibold)).lineLimit(2, reservesSpace: true)
                .padding(.top, 4)
                .help(category.kind.title)
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                AnimatedBytes(value: Double(selectedSize)).font(.app(22, .bold))
                    .animation(.easeOut(duration: 0.3), value: selectedSize)
                Text("selected").font(.app(12)).foregroundStyle(.inkSecondary)
            }
            ProgressCapsule(fraction: category.totalSize > 0 ? Double(selectedSize) / Double(category.totalSize) : 0)
            // The whole size stands out next to what is selected; the item count stays quiet.
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text("Total").font(.app(12)).foregroundStyle(.inkSecondary)
                Text(ByteFormat.string(category.totalSize)).font(.app(14, .bold)).monospacedDigit().foregroundStyle(Color.ink)
                Spacer(minLength: 6)
                // What the last clean skipped, in place of the count, so it's clear why the category is still here.
                if skipped > 0 {
                    SkippedBadge(count: skipped)
                } else {
                    Text(String(localized: "\(category.items.count) items")).font(.app(12)).foregroundStyle(.inkSecondary)
                }
            }
            .lineLimit(1)
        }
        .padding(18)
        .glassPanel(cornerRadius: 24)
        .offset(y: isHovering ? -3 : 0)
        .contentShape(.rect)
        .onTapGesture(perform: open)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.18)) { isHovering = hovering } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: Text("Select")) { toggle() }
        .help(category.kind.title)
    }
}

/// Grid or table, for the categories: two icons in a pill, the picked one on the brand blue.
private struct LayoutToggle: View {
    @Binding var showsTable: Bool

    var body: some View {
        HStack(spacing: 2) {
            option(table: false, symbol: "square.grid.2x2.fill", title: "Grid")
            option(table: true, symbol: "list.bullet", title: "Table")
        }
        .padding(3)
        .background(Capsule().fill(.white.opacity(0.55)))
        .overlay(Capsule().strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.08), radius: 8, y: 3)
    }

    private func option(table: Bool, symbol: String, title: LocalizedStringKey) -> some View {
        let isOn = showsTable == table
        return Button {
            withAnimation(.snappy(duration: 0.25)) { showsTable = table }
        } label: {
            TablerIcon(symbol)
                .font(.app(15))
                .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(Color.navy))
                .frame(width: 36, height: 28)
                .background { if isOn { Capsule().fill(LinearGradient.brand) } }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(Text(title))
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The categories as one glass table: a row each, with the check, the tile, the name, the size selected over its bar,
/// the whole size and how many items. Clicking a row opens its items in place, under it (laid out as they scroll in);
/// "Open Category" at their end leads to the category's own page, to clean it alone.
private struct CategoryTable<Items: View>: View {
    let categories: [JunkCategory]
    let expanded: Set<JunkKind>
    let selectedSize: (JunkCategory) -> Int64
    let skipped: (JunkCategory) -> Int
    let state: (JunkCategory) -> CheckState
    let toggle: (JunkCategory) -> Void
    let expand: (JunkCategory) -> Void
    let open: (JunkCategory) -> Void
    @ViewBuilder let items: (JunkCategory) -> Items

    var body: some View {
        LazyVStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("Category").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 80)
                Text("Selected").frame(width: CategoryColumns.selectedWidth, alignment: .leading)
                Text("Total").frame(width: CategoryColumns.totalWidth, alignment: .trailing)
                Text("Items").frame(width: CategoryColumns.itemsWidth, alignment: .trailing)
                Color.clear.frame(width: 14, height: 1)
            }
            .font(.app(12, .semibold))
            .foregroundStyle(.inkSecondary)
            .lineLimit(1)
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            Rectangle().fill(.white.opacity(0.9)).frame(height: 1)
            ForEach(Array(categories.enumerated()), id: \.element.id) { index, category in
                let isExpanded = expanded.contains(category.kind)
                let row = CategoryTableRow(category: category, selectedSize: selectedSize(category), skipped: skipped(category),
                                           state: state(category),
                                           isExpanded: isExpanded, toggle: { toggle(category) }, expand: { expand(category) })
                if isExpanded {
                    // The category and its items together on one raised card, its check included; the items set
                    // in a little, one compact line each in the table's columns.
                    let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
                    VStack(spacing: 0) {
                        row
                        Rectangle().fill(Color.ink.opacity(0.07)).frame(height: 1).padding(.horizontal, 18)
                        items(category)
                            .padding(.top, 4)
                        HStack(spacing: 14) {
                            Color.clear.frame(width: 20 + 14 + 32, height: 1)
                            Button { open(category) } label: {
                                Label("Open Category", tabler: "arrow.up.right")
                                    .font(.app(12, .semibold))
                                    .foregroundStyle(Color.brand)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            Spacer()
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 6)
                        .padding(.bottom, 10)
                    }
                    // A border, not a shadow: a shadow this size is drawn again on every scroll step.
                    .background(shape.fill(Color.white.opacity(0.95)))
                    .overlay(shape.strokeBorder(Color.brand.opacity(0.28), lineWidth: 1))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                } else {
                    row
                }
                // No rule next to a card: its edge already separates it.
                let nextExpanded = index + 1 < categories.count && expanded.contains(categories[index + 1].kind)
                if index < categories.count - 1, !isExpanded, !nextExpanded {
                    Rectangle().fill(.white.opacity(0.9)).frame(height: 1).padding(.leading, 98).padding(.trailing, 18)
                }
            }
        }
        .padding(.bottom, 6)
        .glassPanel(cornerRadius: 24)
    }
}

/// Column widths, the same for every `CategoryTable`.
private enum CategoryColumns {
    static let selectedWidth: CGFloat = 150
    static let totalWidth: CGFloat = 90
    static let itemsWidth: CGFloat = 60
}

private struct CategoryTableRow: View {
    let category: JunkCategory
    let selectedSize: Int64
    let skipped: Int
    let state: CheckState
    let isExpanded: Bool
    let toggle: () -> Void
    let expand: () -> Void

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 14) {
            SelectionCheck(state: state, tint: Color.brand, action: toggle)
            GlossyIcon(symbol: category.kind.symbol, theme: category.kind.tileTheme, size: 32)
            HStack(spacing: 8) {
                Text(category.kind.title).font(.app(14, .semibold)).lineLimit(1)
                    .help(category.kind.title)
                if skipped > 0 { SkippedBadge(count: skipped) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                AnimatedBytes(value: Double(selectedSize)).font(.app(14, .bold))
                    .animation(.easeOut(duration: 0.3), value: selectedSize)
                ProgressCapsule(fraction: category.totalSize > 0 ? Double(selectedSize) / Double(category.totalSize) : 0, height: 5)
            }
            .frame(width: CategoryColumns.selectedWidth)
            Text(ByteFormat.string(category.totalSize)).font(.app(14, .bold)).monospacedDigit().foregroundStyle(Color.ink)
                .frame(width: CategoryColumns.totalWidth, alignment: .trailing)
            Text(verbatim: category.items.count.formatted()).font(.app(13)).monospacedDigit().foregroundStyle(.inkSecondary)
                .frame(width: CategoryColumns.itemsWidth, alignment: .trailing)
            TablerIcon("chevron.right").font(.app(13)).foregroundStyle(.inkGlyph).frame(width: 14)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .animation(.easeOut(duration: 0.15), value: isExpanded)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(.white.opacity(!isExpanded && isHovering ? 0.55 : 0)).padding(.horizontal, 6))
        .contentShape(.rect)
        .onTapGesture(perform: expand)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
        .accessibilityAction(named: Text("Select")) { toggle() }
    }
}

/// "Skipped 3" on a category the last clean left items in, with why on hover.
private struct SkippedBadge: View {
    let count: Int

    var body: some View {
        NoteBadge(text: String(localized: "Skipped \(count)"), showsHelp: false)
            .fixedSize()
            .help(String(localized: "The last clean skipped these items; each one says why. Select them again to retry."))
    }
}

/// One item opened in place in the table, in the table's columns: its check under the category's tile, its name, any
/// note and its folder under the category's name, its size under Total.
private struct CategoryItemRow: View {
    let item: JunkItem
    let note: String?
    let isOn: Bool
    let toggle: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 14) {
            Color.clear.frame(width: 20, height: 1)
            SelectionCheck(state: isOn ? .on : .off, tint: Color.brand, action: toggle)
                .scaleEffect(0.85)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 8) {
                    Text(item.displayName).font(.app(13)).lineLimit(1).truncationMode(.middle)
                    if let note { NoteBadge(text: note).fixedSize() }
                }
                // The folder it is in, shortened from its start so its last folders stay readable.
                Text(DisplayName.sanitized(item.url.deletingLastPathComponent().abbreviatedPath))
                    .font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1).truncationMode(.head)
            }
            // Items have no Selected figure, so the name, its note and its folder may run into that column.
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(ByteFormat.string(item.size)).font(.app(12.5, .semibold)).monospacedDigit().foregroundStyle(.inkSecondary)
                .frame(width: CategoryColumns.totalWidth, alignment: .trailing)
            Color.clear.frame(width: CategoryColumns.itemsWidth + 14 + 14, height: 1)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 4)
        .background(Rectangle().fill(.white.opacity(isHovering ? 0.5 : 0)))
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .onHover { isHovering = $0 }
        .help(Text(verbatim: DisplayName.sanitized(item.url.path(percentEncoded: false))))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? Text("Selected") : Text("Not selected"))
    }
}

private extension JunkKind {
    /// A tile colour for each category, cycling through the module palette, so neighbouring cards differ.
    var tileTheme: ModuleTheme {
        let palette: [ModuleTheme] = [.cleanup, .largeFiles, .applications, .performance, .duplicates, .spaceMap, .activity, .smartScan]
        let index = JunkKind.allCases.firstIndex(of: self) ?? 0
        return palette[index % palette.count]
    }
}

/// An action a report row offers, each confirmed on its own and never part of Clean. Everything it does is permanent.
enum ReportAction: Identifiable {
    case pruneDocker(DockerReport.Prune, size: Int64)
    case deleteSimulators(count: Int, size: Int64)
    case deleteRuntime(SimulatorReport.Runtime)
    case simulator(SimulatorReport.DeviceAction, SimulatorReport.Simulator)
    case android(AndroidEmulatorReport.Action, AndroidEmulatorReport.Emulator)
    case thinSnapshots(request: Int64)

    var id: String {
        switch self {
        case .pruneDocker(let target, _): "docker-\(target)"
        case .deleteSimulators: "simulators"
        case .deleteRuntime(let runtime): "runtime-\(runtime.identifier)"
        case .simulator(let action, let simulator): "simulator-\(action.verb)-\(simulator.udid)"
        case .android(let action, let emulator): "android-\(action)-\(emulator.name)"
        case .thinSnapshots: "snapshots"
        }
    }

    var title: String {
        switch self {
        case .pruneDocker(.buildCache, _): String(localized: "Remove Docker's build cache?")
        case .pruneDocker(.unusedImages, _): String(localized: "Remove Docker images no container uses?")
        case .pruneDocker(.stoppedContainers, _): String(localized: "Remove Docker's stopped containers?")
        case .deleteSimulators: String(localized: "Delete the unavailable simulators?")
        case .deleteRuntime(let runtime): String(localized: "Delete the \(runtime.name) runtime?")
        case .simulator(.erase, let simulator): String(localized: "Erase \(simulator.name)?")
        case .simulator(.delete, let simulator): String(localized: "Delete \(simulator.name)?")
        case .android(.wipeData, let emulator): String(localized: "Wipe \(emulator.displayName)'s data?")
        case .android(.delete, let emulator): String(localized: "Move \(emulator.displayName) to the Trash?")
        case .thinSnapshots: String(localized: "Thin Time Machine's local snapshots?")
        }
    }

    var button: String {
        switch self {
        case .pruneDocker(.buildCache, _): String(localized: "Remove Build Cache")
        case .pruneDocker(.unusedImages, _): String(localized: "Remove Images")
        case .pruneDocker(.stoppedContainers, _): String(localized: "Remove Containers")
        case .deleteSimulators: String(localized: "Delete Simulators")
        case .deleteRuntime: String(localized: "Delete Runtime")
        case .simulator(.erase, _): String(localized: "Erase Simulator")
        case .simulator(.delete, _): String(localized: "Delete Simulator")
        case .android(.wipeData, _): String(localized: "Wipe Data")
        case .android(.delete, _): String(localized: "Move to Trash")
        case .thinSnapshots: String(localized: "Thin Snapshots")
        }
    }

    var message: String {
        switch self {
        case .pruneDocker(.buildCache, let size):
            String(localized: "Docker deletes \(ByteFormat.string(size)) of build cache for good. Images, containers and volumes stay; the next builds take longer.")
        case .pruneDocker(.unusedImages, let size):
            String(localized: "Docker deletes every image no container uses, running or stopped (\(ByteFormat.string(size))). This is permanent; Docker downloads an image again when something needs it. Containers and volumes stay.")
        case .pruneDocker(.stoppedContainers, let size):
            String(localized: "Docker deletes its stopped containers (\(ByteFormat.string(size))) with any files written inside them. This is permanent. Running containers, images and volumes stay.")
        case .deleteSimulators(let count, let size):
            String(localized: "simctl deletes \(count) simulators that can no longer run, with their apps and data (\(ByteFormat.string(size))). This is permanent: nothing goes to the Trash. Simulators that still run stay.")
        case .deleteRuntime(let runtime):
            String(localized: "simctl deletes \(runtime.name) (\(ByteFormat.string(runtime.size))) for good: it doesn't go to the Trash. No simulator uses it, and Xcode downloads it again when a project needs it.")
        case .simulator(.erase, let simulator):
            String(localized: "simctl erases \(simulator.name) (\(simulator.system)): its apps, their data and its settings go for good (\(ByteFormat.string(simulator.size))). The simulator stays, ready to use as new.")
        case .simulator(.delete, let simulator):
            String(localized: "simctl deletes \(simulator.name) (\(simulator.system)) for good, with its apps and data (\(ByteFormat.string(simulator.size))). Xcode › Devices and Simulators can add it again.")
        case .android(.wipeData, let emulator):
            String(localized: "\(emulator.displayName)'s data disk and snapshots (\(ByteFormat.string(emulator.dataSize))) go to the Trash, as Android Studio's Wipe Data does: the emulator starts again as new, without the apps you installed. Put them back from Activity if needed.")
        case .android(.delete, let emulator):
            String(localized: "\(emulator.displayName) (\(ByteFormat.string(emulator.size))) goes to the Trash with its data. Put it back from Activity if needed; Android Studio's Device Manager can make a new one.")
        case .thinSnapshots(let request):
            String(localized: "Time Machine deletes older local snapshots for good to free up to \(ByteFormat.string(request)), keeping the ones it still needs. They can't be put back. Backups on your backup disk stay.")
        }
    }
}

/// Space DonDep only reports, such as Docker's data: no checkbox, and the tooltip says how to free it. A row can offer
/// to have its tool free the space (Docker's build cache, unavailable simulators, a simulator runtime, Time Machine's
/// snapshots), each after its own confirmation, or open the Launch Agents list.
private struct ReportSection: View {
    let reports: [JunkReport]
    let busy: JunkReport.Kind?
    let busyRow: String?
    let confirm: (ReportAction) -> Void
    let manageAgents: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Freed by other tools")
                .font(.app(11, .semibold))
                .foregroundStyle(.inkTertiary)
                .padding(.horizontal, 10)
                .padding(.top, 10)
            ForEach(reports) { report in
                HStack(spacing: 12) {
                    TablerIcon("info.circle").font(.app(17)).foregroundStyle(.inkGlyph).frame(width: 20)
                        .accessibilityHidden(true)
                    GlossyIcon(symbol: report.symbol, theme: .cleanup, size: 32).opacity(0.75)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: report.title).font(.app(14, .semibold)).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(verbatim: report.detail).font(.app(11)).foregroundStyle(.inkSecondary).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .layoutPriority(1)
                    Spacer(minLength: 4)
                    if let size = report.size {
                        Text(ByteFormat.string(size)).font(.app(12, .medium)).monospacedDigit()
                            .foregroundStyle(Color.ink)
                            .fixedSize()
                    }
                }
                .padding(10)
                .contentShape(.rect)
                .help(Text(verbatim: report.help))
                .accessibilityElement(children: .combine)
                .accessibilityHint(Text(verbatim: report.help))
                actions(for: report)
            }
        }
    }

    @ViewBuilder
    private func actions(for report: JunkReport) -> some View {
        let isBusy = busy == report.kind
        switch report.kind {
        case .docker:
            let offers: [(DockerReport.Prune, Int64?, String)] = [
                (.buildCache, report.buildCache, String(localized: "Build Cache")),
                (.unusedImages, report.unusedImages, String(localized: "Unused Images")),
                (.stoppedContainers, report.stoppedContainers, String(localized: "Stopped Containers")),
            ]
            let available = offers.compactMap { target, size, name in size.map { (target, $0, name) } }
            if !available.isEmpty {
                HStack(spacing: 8) {
                    if isBusy { ProgressView().controlSize(.small) }
                    ForEach(available, id: \.2) { target, size, name in
                        Button(String(localized: "\(name): \(ByteFormat.string(size))…")) { confirm(.pruneDocker(target, size: size)) }
                            .buttonStyle(PillButtonStyle())
                            .disabled(busy != nil)
                    }
                }
                .padding(.leading, 74)
                .padding(.bottom, 8)
            }
        case .simulators:
            if report.unavailableSimulators > 0 {
                actionButton(isBusy ? String(localized: "Deleting simulators…") : String(localized: "Delete Simulators…"),
                             isBusy: isBusy) {
                    confirm(.deleteSimulators(count: report.unavailableSimulators, size: report.size ?? 0))
                }
            }
        case .simulatorDevices:
            VStack(alignment: .leading, spacing: 2) {
                ForEach(report.simulators) { simulator in
                    DeviceRow(name: simulator.name, size: simulator.size, system: simulator.system, lastUsed: simulator.lastBooted,
                              isRunning: !simulator.isShutDown, isBusy: busyRow == simulator.udid, isEnabled: busy == nil,
                              emptyHelp: String(localized: "Erase its apps and data; the simulator stays"),
                              deleteHelp: String(localized: "Delete this simulator with simctl"),
                              runningHelp: String(localized: "It is running. Shut it down first."),
                              empty: { confirm(.simulator(.erase, simulator)) }, delete: { confirm(.simulator(.delete, simulator)) })
                }
            }
            .padding(.leading, 64)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
        case .androidEmulators:
            VStack(alignment: .leading, spacing: 2) {
                ForEach(report.emulators) { emulator in
                    DeviceRow(name: emulator.displayName, size: emulator.size, system: emulator.system, lastUsed: emulator.lastUsed,
                              isRunning: emulator.isRunning, isBusy: busyRow == emulator.name, isEnabled: busy == nil,
                              emptyHelp: String(localized: "Wipe its data, as Android Studio does; the emulator stays"),
                              deleteHelp: String(localized: "Move this emulator to the Trash"),
                              runningHelp: String(localized: "The emulator is running. Close it first."),
                              empty: { confirm(.android(.wipeData, emulator)) }, delete: { confirm(.android(.delete, emulator)) })
                }
            }
            .padding(.leading, 64)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
        case .simulatorRuntimes:
            VStack(alignment: .leading, spacing: 2) {
                ForEach(report.runtimes) { runtime in
                    RuntimeRow(runtime: runtime, isBusy: busyRow == runtime.identifier, isEnabled: busy == nil) {
                        confirm(.deleteRuntime(runtime))
                    }
                }
            }
            .padding(.leading, 64)
            .padding(.trailing, 10)
            .padding(.bottom, 8)
        case .localSnapshots:
            if let request = report.thinRequest, report.snapshots > 0 {
                actionButton(isBusy ? String(localized: "Thinning snapshots…") : String(localized: "Thin Snapshots…"), isBusy: isBusy) {
                    confirm(.thinSnapshots(request: request))
                }
            }
        case .launchAgents:
            actionButton(String(localized: "Manage Launch Agents…"), isBusy: false, action: manageAgents)
        case .mailDownloads:
            EmptyView()
        }
    }

    private func actionButton(_ title: String, isBusy: Bool, action: @escaping () -> Void) -> some View {
        HStack(spacing: 8) {
            if isBusy { ProgressView().controlSize(.small) }
            Button(title, action: action)
                .buttonStyle(PillButtonStyle())
                .disabled(busy != nil)
        }
        .padding(.leading, 74)
        .padding(.bottom, 8)
    }
}

/// One installed simulator runtime: name, version, size, how many simulators use it, and Delete when none does.
private struct RuntimeRow: View {
    let runtime: SimulatorReport.Runtime
    let isBusy: Bool
    let isEnabled: Bool
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: runtime.name).font(.app(12, .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ByteFormat.string(runtime.size)).font(.app(11, .medium)).monospacedDigit()
                        .foregroundStyle(.inkSecondary).fixedSize()
                }
                Text(verbatim: usage).font(.app(10)).foregroundStyle(.inkTertiary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isBusy {
                ProgressView().controlSize(.small).frame(width: 34)
            } else {
                Button(action: delete) { TablerIcon("trash").font(.app(11, .semibold)) }
                    .buttonStyle(PillButtonStyle())
                    .fixedSize()
                    .disabled(!isEnabled || refusal != nil)
                    .help(Text(verbatim: refusal ?? String(localized: "Delete this runtime with simctl")))
                    .accessibilityLabel(Text("Delete…"))
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    /// Why this runtime can't be deleted.
    private var refusal: String? {
        if runtime.devices > 0 { return SimulatorReport.inUseNote }
        return runtime.isDeletable ? nil : String(localized: "macOS doesn't let this runtime be deleted.")
    }

    private var usage: String {
        let version = runtime.build.map { "\(runtime.version) (\($0))" } ?? runtime.version
        let devices = runtime.devices > 0 ? String(localized: "Used by \(runtime.devices) simulators")
            : String(localized: "No simulator uses it")
        return [version, devices].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// One simulator or emulator that holds apps or data: its name, system, size and last use, with a button that empties
/// it (it stays) and one that deletes it.
private struct DeviceRow: View {
    let name: String
    let size: Int64
    let system: String?
    let lastUsed: Date?
    let isRunning: Bool
    let isBusy: Bool
    let isEnabled: Bool
    let emptyHelp: String
    let deleteHelp: String
    let runningHelp: String
    let empty: () -> Void
    let delete: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: name).font(.app(12, .semibold)).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(ByteFormat.string(size)).font(.app(11, .medium)).monospacedDigit()
                        .foregroundStyle(.inkSecondary).fixedSize()
                }
                Text(verbatim: detail).font(.app(10)).foregroundStyle(.inkTertiary).lineLimit(1)
            }
            if isBusy {
                ProgressView().controlSize(.small).frame(width: 76)
            } else {
                button("arrow.clockwise.circle", help: emptyHelp, label: String(localized: "Erase…"), action: empty)
                button("trash", help: deleteHelp, label: String(localized: "Delete…"), action: delete)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .contain)
    }

    private func button(_ symbol: String, help: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { TablerIcon(symbol).font(.app(11, .semibold)) }
            .buttonStyle(PillButtonStyle())
            .fixedSize()
            .disabled(!isEnabled || isRunning)
            .help(Text(verbatim: isRunning ? runningHelp : help))
            .accessibilityLabel(Text(verbatim: label))
    }

    private var detail: String {
        let used = lastUsed.map { String(localized: "Last opened \(ListDate.string($0))") }
        return [system, used, isRunning ? String(localized: "Running") : nil].compactMap { $0 }.joined(separator: " · ")
    }
}

extension JunkModel {
    /// The done screen of a clean, for Cleanup and Smart Scan: where the items went, how many, what was skipped.
    func completion(module: Module, activity: ActivityModel) -> CompletionView {
        CompletionView(module: module, title: RemovalWords.title(count: lastRemovedCount, deleted: lastDeletedCount),
                       amount: lastCleanedSize ?? 0, caption: RemovalWords.caption(count: lastRemovedCount),
                       message: activity.message(for: lastSession)
                           ?? RemovalWords.message(failures: lastFailures, count: lastRemovedCount, deleted: lastDeletedCount),
                       undo: activity.undoAction(for: lastSession), outcome: lastSession)
    }

    /// The step under the title while cleaning: how many of the selected items are done.
    var cleaningSteps: [WorkStep] {
        [WorkStep(title: String(localized: "Items removed"), symbol: "trash.fill", state: .running,
                  detail: counts.total > 0 ? String(localized: "\(counts.done.formatted()) of \(counts.total.formatted())") : nil)]
    }
}
