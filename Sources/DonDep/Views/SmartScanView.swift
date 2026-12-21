import SwiftUI

/// One scan across modules: junk to clean, large & old files, leftovers of removed apps and duplicates to review, and a
/// look at memory. Which tasks run is chosen on the intro (`SmartScanModel`); Clean only ever cleans the selected junk.
struct SmartScanView: View {
    @Environment(JunkModel.self) private var junk
    @Environment(SmartScanModel.self) private var smartScan
    @Environment(LargeFilesModel.self) private var largeFiles
    @Environment(UninstallerModel.self) private var uninstaller
    @Environment(DuplicatesModel.self) private var duplicates
    @Environment(SystemMonitor.self) private var monitor
    @Environment(ActivityModel.self) private var activity
    var open: (Module) -> Void

    @State private var isConfirming = false
    /// The apps holding selected junk when the confirmation opened, for Quit Apps and Clean.
    @State private var holders = JunkModel.Holders()
    private let module = Module.smartScan

    private enum Phase { case intro, scanning, results, cleaning, done }

    private var phase: Phase {
        if junk.isCleaning { return .cleaning }
        if smartScan.isScanning || junk.isScanning { return .scanning }
        if junk.lastCleanedSize != nil { return .done }
        if junk.hasScanned { return .results }
        return .intro
    }

    var body: some View {
        ModuleScaffold(footerHeight: phase == .results ? 0 : 84) {
            ZStack {
                switch phase {
                case .intro:
                    SmartScanIntro(model: smartScan, module: module, largeFilesFilters: largeFiles.filterSummary)
                        .transition(.screen)
                case .scanning:
                    WorkingView(module: module, title: String(localized: "Scanning your Mac…"), detail: workingDetail, steps: steps)
                        .transition(.screen)
                case .results:
                    results.transition(.screen)
                case .cleaning:
                    WorkingView(module: module, title: String(localized: "Cleaning…"), detail: junk.currentItem, steps: junk.cleaningSteps)
                        .transition(.screen)
                case .done:
                    junk.completion(module: module, activity: activity)
                        .transition(.screen)
                }
            }
            .animation(.screen, value: phase)
            .safeAreaInset(edge: .top, spacing: 0) {
                if phase == .intro || phase == .results { FullDiskAccessBanner(theme: module.theme) }
            }
        } footer: {
            footer
        }
        .confirmationDialog("Clean \(ByteFormat.string(junk.selectedSize)) of junk?", isPresented: $isConfirming) {
            if !holders.isEmpty {
                Button("Quit Apps and Clean", role: .destructive) { Task { await junk.clean(from: .smartScan, quittingApps: true) } }
            }
            Button("Clean", role: .destructive) { Task { await junk.clean(from: .smartScan) } }
        } message: {
            Text(verbatim: [junk.confirmationMessage, JunkModel.holdingNote(holders)].compactMap { $0 }.joined(separator: "\n\n"))
        }
    }

    /// The item the first task still running is looking at.
    private var workingDetail: String? {
        if junk.isScanning { return junk.currentItem }
        if largeFiles.isScanning { return largeFiles.currentFolder }
        if uninstaller.removedApps.isScanning { return uninstaller.removedApps.currentItem }
        if duplicates.isScanning { return duplicates.progress.folder }
        return nil
    }

    private var steps: [WorkStep] {
        let removed = uninstaller.removedApps
        var steps = [
            WorkStep(title: Module.cleanup.title, symbol: SmartScanTask.cleanup.symbol,
                     state: junk.isScanning ? .running : .done,
                     detail: junk.isScanning ? "\(Int(junk.progress * 100))%" : ByteFormat.string(junk.totalSize)),
        ]
        if smartScan.isEnabled(.largeFiles) {
            steps.append(WorkStep(title: Module.largeFiles.title, symbol: SmartScanTask.largeFiles.symbol,
                                  state: largeFiles.isScanning ? .running : .done,
                                  detail: largeFiles.isScanning ? String(localized: "\(largeFiles.scannedCount.formatted()) items")
                                      : String(localized: "\(largeFiles.visibleFiles.count) found")))
        }
        if smartScan.isEnabled(.leftovers) {
            steps.append(WorkStep(title: SmartScanTask.leftovers.title, symbol: SmartScanTask.leftovers.symbol,
                                  state: removed.isScanning ? .running : .done,
                                  detail: removed.isScanning ? nil : String(localized: "\(removed.apps.count) found")))
        }
        if smartScan.isEnabled(.duplicates) {
            steps.append(WorkStep(title: Module.duplicates.title, symbol: SmartScanTask.duplicates.symbol,
                                  state: duplicates.isScanning ? .running : .done,
                                  detail: duplicates.isScanning ? String(localized: "\(duplicates.progress.itemsVisited.formatted()) items")
                                      : String(localized: "\(duplicates.duplicateCount) found")))
        }
        steps.append(WorkStep(title: Module.performance.title, symbol: Module.performance.symbol, state: .done,
                              detail: String(localized: "\(Int((monitor.snapshot.memoryUsedFraction * 100).rounded()))% memory")))
        return steps
    }

    @ViewBuilder private var footer: some View {
        switch phase {
        case .intro:
            ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await scan() } }
        case .scanning:
            ActionFooter(title: String(localized: "Scanning"), theme: module.theme,
                         progress: junk.isScanning ? .determinate(junk.progress * 0.5) : .indeterminate, isEnabled: false) {}
        case .results:
            EmptyView() // Clean is on the results' blue card
        case .cleaning:
            ActionFooter(title: String(localized: "Cleaning"), theme: module.theme, progress: .determinate(junk.progress), isEnabled: false) {}
        case .done:
            ActionFooter(title: String(localized: "Done"), theme: module.theme, details: junk.lastFailures) {
                withAnimation(.screen) { junk.finishReview() }
            }
        }
    }

    /// Results as Cleanup shows them: what the scan found on one line, the junk ready to clean on a blue card with
    /// Clean on it, and below, a card for everything else found, each opening its module.
    private var results: some View {
        let oldFiles = largeFiles.visibleFiles
        let stats = monitor.snapshot
        return VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 12) {
                Text("Review the details, or clean the junk we selected for you.").font(.app(14)).foregroundStyle(.inkSecondary)
                    .lineLimit(1)
                Spacer(minLength: 12)
                // Runs every task again, as the first scan did; ⌘R too, from the View menu.
                RescanButton { Task { await scan() } }
                    .disabled(junk.isCleaning || junk.busyReport != nil)
            }
            .frame(height: 40)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    hero
                    Text("Also found").font(.app(19, .bold))
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 230), spacing: 16)], spacing: 16) {
                        if smartScan.isEnabled(.largeFiles) {
                            FindingCard(title: Module.largeFiles.title, symbol: Module.largeFiles.symbol, theme: Module.largeFiles.theme,
                                        value: Double(oldFiles.count), style: .count(suffix: " " + String(localized: "files")),
                                        detail: [ByteFormat.string(oldFiles.reduce(0) { $0 + $1.size }), largeFiles.filterSummary].joined(separator: " · ")) {
                                largeFiles.section = .largeAndOld
                                open(.largeFiles)
                            }
                        }
                        FindingCard(title: Module.performance.title, symbol: Module.performance.symbol, theme: Module.performance.theme,
                                    value: (stats.memoryUsedFraction * 100).rounded(), style: .count(suffix: "%"),
                                    detail: String(localized: "of memory in use, CPU at \(Int((stats.cpuUsage * 100).rounded()))%")) { open(.performance) }
                        ForEach(summaries) { summary in
                            FindingCard(title: summary.title, symbol: summary.symbol, theme: summary.theme, value: nil, style: .bytes,
                                        detail: summary.text, action: summary.review)
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 18)
                .padding(.bottom, 28)
            }
            .scrollIndicators(.never)
            // Content passes under the line above and fades there, with room for the cards' shadows at the sides.
            .mask(VStack(spacing: 0) {
                LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 18)
                Color.black
            })
            .padding(.horizontal, -24)
            .padding(.top, -14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    /// The junk ready to clean: the share selected as a ring, its size, and Review and Clean.
    private var hero: some View {
        let selected = junk.selectedItems
        let count = selected.reduce(0) { $0 + $1.item.itemCount }
        let fraction = junk.totalSize > 0 ? Double(junk.selectedSize) / Double(junk.totalSize) : 0
        return HStack(spacing: 26) {
            HeroRing(fraction: fraction)
            VStack(alignment: .leading, spacing: 8) {
                Text("Ready to clean").font(.app(14)).foregroundStyle(.white.opacity(0.88))
                Text(ByteFormat.string(junk.selectedSize))
                    .font(.app(38, .bold)).monospacedDigit()
                    .contentTransition(.numericText(value: Double(junk.selectedSize)))
                    .animation(.snappy(duration: 0.25), value: junk.selectedSize)
                HStack(spacing: 8) {
                    GlassChip(symbol: "trash", text: String(localized: "\(count) items"))
                    GlassChip(text: String(localized: "of \(ByteFormat.string(junk.totalSize))"))
                    if !junk.lastFailures.isEmpty {
                        SkippedDetailsButton(failures: junk.lastFailures, tint: .white)
                    }
                }
                if let message = junk.lastMessage {
                    Text(message).font(.app(12)).foregroundStyle(.white.opacity(0.88)).lineLimit(2).help(message)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 10) {
                if junk.isReviewExpired {
                    Text(CleanupPlan.expiredMessage).font(.app(12)).foregroundStyle(.white.opacity(0.9))
                        .multilineTextAlignment(.trailing).frame(maxWidth: 220, alignment: .trailing)
                    Button("Scan Again") { Task { await scan() } }.buttonStyle(HeroButtonStyle(kind: .light))
                } else {
                    Button("Review Details") { open(.cleanup) }
                        .buttonStyle(HeroButtonStyle(kind: .light))
                    Button("Clean") {
                        holders = junk.holders(junk.selectedItems)
                        if junk.reviewIsCurrent() { isConfirming = true }
                    }
                        .buttonStyle(HeroButtonStyle(kind: .dark))
                        .keyboardShortcut(.defaultAction)
                        .disabled(junk.selection.isEmpty || junk.busyReport != nil)
                }
            }
            .fixedSize()
        }
        .foregroundStyle(.white)
        .padding(26)
        .background(HeroBackground())
    }

    /// What the review-only tasks found, each leading to its module. Nothing here is selected for Smart Scan's Clean.
    private var summaries: [SummaryCard.Summary] {
        var summaries: [SummaryCard.Summary] = []
        let removed = uninstaller.removedApps
        if smartScan.isEnabled(.leftovers), removed.hasScanned {
            summaries.append(.init(task: .leftovers, theme: Module.applications.theme,
                                   text: removed.apps.isEmpty ? String(localized: "No leftovers of removed apps")
                                       : String(localized: "\(removed.apps.count) removed apps left \(ByteFormat.string(removed.totalSize))")) {
                uninstaller.section = .leftovers
                open(.applications)
            })
        }
        if smartScan.isEnabled(.duplicates), duplicates.hasScanned {
            summaries.append(.init(task: .duplicates, theme: Module.duplicates.theme,
                                   text: duplicates.duplicateCount == 0 ? String(localized: "No duplicates found")
                                       : String(localized: "\(duplicates.duplicateCount) duplicate copies, \(ByteFormat.string(duplicates.reclaimableSize))")) {
                open(.duplicates)
            })
        }
        // Already among Cleanup's results, never pre-selected; worth a line of its own.
        let agents = junk.categories.first { $0.kind == .launchAgents }?.items.count ?? 0
        if agents > 0 {
            summaries.append(.init(id: "launchAgents", title: JunkKind.launchAgents.title, symbol: JunkKind.launchAgents.symbol,
                                   theme: Module.cleanup.theme,
                                   text: String(localized: "\(agents) agents whose program is gone")) { open(.cleanup) })
        }
        return summaries
    }

    private func scan() async {
        await smartScan.scan(junk: junk, largeFiles: largeFiles, removedApps: uninstaller.removedApps, duplicates: duplicates)
    }
}

/// The intro, with a switch for each task: what is turned off is neither scanned nor shown. Cleanup always runs.
private struct SmartScanIntro: View {
    @Bindable var model: SmartScanModel
    let module: Module
    let largeFilesFilters: String

    var body: some View {
        HeroLayout {
            Illustration(module: module, size: 300)
        } text: {
            VStack(alignment: .leading, spacing: 16) {
                // The module's name is in the title bar; the subtitle leads here, a size up, as on other intros.
                Text(String(localized: "One scan that finds junk to clean, files you no longer use and what is slowing your Mac.").keepingLastWordsTogether)
                    .font(.app(17))
                    .foregroundStyle(.inkSecondary)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(SmartScanTask.allCases) { task in
                        TaskRow(task: task, detail: task.detail(largeFilesFilters: largeFilesFilters), isOn: Binding(get: { model.isEnabled(task) }, set: { model.set(task, enabled: $0) }),
                                theme: module.theme)
                    }
                }
                .padding(.top, 4)
            }
        }
    }
}

private struct TaskRow: View {
    let task: SmartScanTask
    let detail: String
    @Binding var isOn: Bool
    let theme: ModuleTheme

    var body: some View {
        HStack(spacing: 12) {
            GlossyIcon(symbol: task.symbol, theme: theme, size: 30)
                .opacity(isOn ? 1 : 0.45)
            VStack(alignment: .leading, spacing: 1) {
                Text(task.title).font(.app(14, .semibold))
                Text(detail).font(.app(12)).foregroundStyle(.inkSecondary).lineLimit(1)
            }
            .opacity(isOn ? 1 : 0.6)
            Spacer(minLength: 8)
            if task.isAlwaysOn {
                Text("Always").font(.app(12, .medium)).foregroundStyle(.inkTertiary)
                    .help(String(localized: "Smart Scan always looks for junk; its Clean button only cleans what Cleanup selected."))
            } else {
                Toggle(task.title, isOn: $isOn)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(Color.brand)
                    .labelsHidden()
                    .accessibilityLabel(task.title)
            }
        }
        .animation(.easeOut(duration: 0.2), value: isOn)
    }
}

/// Something else the scan found, as Cleanup's category cards: a coloured tile, the name, a figure when there is one,
/// and a line of detail. The whole card opens the module where it is reviewed.
private struct FindingCard: View {
    let title: String
    let symbol: String
    let theme: ModuleTheme
    /// The big figure; nil for a finding that is only a line of text.
    let value: Double?
    let style: FigureText.Style
    let detail: String
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    GlossyIcon(symbol: symbol, theme: theme, size: 44)
                    Spacer()
                    TablerIcon("chevron.right").font(.app(13, .semibold)).foregroundStyle(.inkGlyph)
                        .accessibilityHidden(true)
                }
                Text(title).font(.app(15, .semibold)).lineLimit(1).minimumScaleFactor(0.85)
                    .padding(.top, 4)
                if let value {
                    FigureText(value: value, style: style).font(.app(26, .bold))
                }
                Text(detail).font(.app(12)).foregroundStyle(.inkSecondary).monospacedDigit()
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(18)
            .frame(maxWidth: .infinity, minHeight: 196, alignment: .topLeading)
            .glassPanel(cornerRadius: 24)
            .offset(y: isHovering ? -2 : 0)
            .contentShape(.rect)
        }
        .buttonStyle(PressScaleStyle())
        .help(String(localized: "Review Details"))
        .accessibilityHint(String(localized: "Review Details"))
        .onHover { hovering in withAnimation(.easeOut(duration: 0.2)) { isHovering = hovering } }
    }
}

/// What a review-only task found, shown as a `FindingCard` leading to its module.
private enum SummaryCard {
    struct Summary: Identifiable {
        let id: String
        let title: String
        let symbol: String
        let theme: ModuleTheme
        let text: String
        let review: () -> Void

        init(id: String, title: String, symbol: String, theme: ModuleTheme, text: String, review: @escaping () -> Void) {
            (self.id, self.title, self.symbol, self.theme, self.text, self.review) = (id, title, symbol, theme, text, review)
        }

        init(task: SmartScanTask, theme: ModuleTheme, text: String, review: @escaping () -> Void) {
            self.init(id: task.rawValue, title: task.title, symbol: task.symbol, theme: theme, text: text, review: review)
        }
    }
}
