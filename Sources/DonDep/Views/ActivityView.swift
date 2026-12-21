import SwiftUI
import UniformTypeIdentifiers

/// What DonDep removed, by day and session, with Put Back for items still in the Trash.
struct ActivityView: View {
    @Environment(ActivityModel.self) private var model
    /// Opens another module: an empty history leads to Smart Scan.
    var open: (Module) -> Void
    private let module = Module.activity

    private enum Phase { case loading, empty, history }

    private var phase: Phase {
        if !model.hasLoaded { return .loading }
        return model.entries.isEmpty ? .empty : .history
    }

    var body: some View {
        ModuleScaffold {
            ZStack {
                switch phase {
                case .loading:
                    Color.clear
                case .empty:
                    ModuleIntro(module: module,
                                subtitle: String(localized: "Everything you clean is listed here. Items moved to the Trash can be put back where they were, until you empty it."),
                                features: [("clock.arrow.circlepath", String(localized: "History of every clean")),
                                           ("arrow.uturn.backward", String(localized: "Put back from the Trash")),
                                           ("checkmark.shield.fill", String(localized: "Checked before restoring"))])
                        .transition(.screen)
                case .history:
                    history.transition(.screen)
                }
            }
            .animation(.screen, value: phase)
        } footer: {
            footer
        }
        .task { await model.load() }
    }

    /// The main button puts back the most recent session; with no history yet, it leads to Smart Scan.
    @ViewBuilder private var footer: some View {
        let latest = model.sessions.first
        let restorable = latest?.restorable ?? []
        if phase == .empty {
            ActionFooter(title: String(localized: "Start"), theme: module.theme,
                         caption: String(localized: "Nothing cleaned yet. Start with Smart Scan.")) { open(.smartScan) }
        } else {
            putBackFooter(restorable)
        }
    }

    /// Put Back acts at once (each item is checked first), so it takes no Return shortcut.
    private func putBackFooter(_ restorable: [ActivityLog.Entry]) -> some View {
        ActionFooter(title: String(localized: "Put Back"), theme: module.theme,
                            caption: restorable.isEmpty ? String(localized: "Nothing to put back")
                                : String(localized: "Last clean · \(ByteFormat.string(restorable.reduce(0) { $0 + $1.size }))"),
                            message: model.lastMessage
                                ?? String(localized: "Each item is checked again first and only put back if its place is still free."),
                            progress: model.isRestoring ? .indeterminate : .none,
                            isEnabled: !restorable.isEmpty && !model.isRestoring, shortcut: nil) {
            Task { await model.putBack(restorable) }
        }
    }

    private var history: some View {
        let sessions = model.sessions
        return VStack(alignment: .leading, spacing: 16) {
            ResultsHeader(figure: HeadlineFigure(value: model.totalFreed, caption: String(localized: "across \(sessions.count) cleans"))) {
                RescanButton(title: "Refresh") { Task { await model.load() } }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(model.days) { day in
                        DaySection(day: day, theme: module.theme, latestSession: sessions.first?.id)
                    }
                }
                .padding(14)
                .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.entries)
            }
            .scrollIndicators(.never)
            .listEdgeFade()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassPanel()
        }
    }
}

private struct DaySection: View {
    let day: ActivityModel.Day
    let theme: ModuleTheme
    let latestSession: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(title).font(.app(13, .semibold)).foregroundStyle(.inkSecondary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(ByteFormat.string(day.freed)).font(.app(12)).monospacedDigit().foregroundStyle(.inkSecondary)
            }
            .padding(.horizontal, 12)
            ForEach(day.sessions) { session in
                // The main button below already puts back the newest session.
                SessionCard(session: session, theme: theme, offersPutBackAll: session.id != latestSession)
            }
        }
    }

    private var title: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day.date) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day.date) { return String(localized: "Yesterday") }
        return ListDate.absolute(day.date)
    }
}

private struct SessionCard: View {
    @Environment(ActivityModel.self) private var model
    let session: ActivityModel.Session
    let theme: ModuleTheme
    var offersPutBackAll = true
    /// A clean can hold hundreds of items: the first few show, the rest on request, laid out as they scroll in.
    @State private var showsAll = false
    static let collapsedCount = 12

    var body: some View {
        let restorable = session.restorable
        let entries = showsAll ? session.entries : Array(session.entries.prefix(Self.collapsedCount))
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                GlossyIcon(symbol: session.module?.symbol ?? "trash.fill", theme: session.module?.theme ?? theme, size: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: "\(session.module?.title ?? String(localized: "Removed")) · \(ListDate.time(session.date))")
                        .font(.app(14, .semibold))
                    Text("\(session.entries.count) items · \(ByteFormat.string(session.freed))")
                        .font(.app(11)).monospacedDigit().foregroundStyle(.inkSecondary)
                        .contentTransition(.numericText())
                }
                Spacer()
                if offersPutBackAll && !restorable.isEmpty {
                    Button { Task { await model.putBack(restorable) } } label: {
                        Label("Put Back All", tabler: "arrow.uturn.backward")
                    }
                    .buttonStyle(PillButtonStyle(tint: theme.accent))
                    .disabled(restorable.allSatisfy(model.isRestoring))
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1).padding(.horizontal, 12)
            LazyVStack(spacing: 0) {
                ForEach(entries) { entry in
                    ActivityRow(entry: entry, theme: theme)
                }
            }
            .padding(.vertical, 6)
            if session.entries.count > Self.collapsedCount {
                Button {
                    withAnimation(.easeOut(duration: 0.2)) { showsAll.toggle() }
                } label: {
                    Text(showsAll ? String(localized: "Show Fewer") : String(localized: "Show All \(session.entries.count) Items"))
                        .font(.app(12, .semibold))
                        .foregroundStyle(Color.brand)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .padding(.bottom, 4)
            }
        }
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.62)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.white, lineWidth: 1))
        .shadow(color: Color(hex: 0x3A55A8).opacity(0.08), radius: 12, y: 5)
    }
}

private struct ActivityRow: View {
    @Environment(ActivityModel.self) private var model
    let entry: ActivityLog.Entry
    let theme: ModuleTheme
    @State private var isHovering = false

    var body: some View {
        let problem = model.problems[entry.id]
        HStack(spacing: 12) {
            Image(nsImage: ActivityIcon.icon(for: entry)).resizable().frame(width: 28, height: 28)
                .opacity(entry.isRestored || entry.deletedPermanently ? 0.6 : 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(DisplayName.sanitized(entry.name)).font(.app(13, .medium)).lineLimit(1).truncationMode(.middle)
                Text(problem ?? DisplayName.sanitized(URL(filePath: entry.originalPath).deletingLastPathComponent().abbreviatedPath))
                    .font(.app(11))
                    .foregroundStyle(problem == nil ? AnyShapeStyle(.inkTertiary) : AnyShapeStyle(Color.warningText))
                    .lineLimit(1).truncationMode(problem == nil ? .head : .tail)
            }
            Spacer(minLength: 12)
            status
            SizeText(bytes: entry.size, dimmed: entry.isRestored)
                .strikethrough(entry.isRestored, color: Color.ink.opacity(0.5))
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 12)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.white.opacity(isHovering ? 0.55 : 0)))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .help(Text(verbatim: [DisplayName.sanitized(entry.originalPath), problem].compactMap { $0 }.joined(separator: " — ")))
        .accessibilityElement(children: .combine)
        .revealInFinderMenu(revealURL)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: entry.isRestored)
    }

    @ViewBuilder private var status: some View {
        if model.isRestoring(entry) {
            ProgressView().controlSize(.small).transition(.opacity)
        } else if entry.isRestored {
            StatusChip(text: String(localized: "Put back"), symbol: "checkmark", color: theme.accent).transition(.scale.combined(with: .opacity))
        } else if entry.isEvicted {
            StatusChip(text: String(localized: "Download removed"), symbol: "icloud", color: Color.inkNote)
                .help(PutBack.evictedNote)
        } else if entry.deletedPermanently {
            StatusChip(text: String(localized: "Deleted permanently"), symbol: nil, color: Color.inkNote)
        } else if entry.canPutBack {
            Button("Put Back") { Task { await model.putBack([entry]) } }
                .buttonStyle(PillButtonStyle())
                .transition(.opacity)
        } else {
            StatusChip(text: String(localized: "Can’t put back"), symbol: nil, color: Color.inkNote)
                .help(PutBack.Refusal.notChecked.description)
        }
    }

    /// The item where it is now: back in place (or still there, only in the cloud), or its Trash copy. Whether it is
    /// still there is checked when Reveal in Finder is chosen, not on every redraw.
    private var revealURL: URL? {
        (entry.isRestored || entry.isEvicted ? entry.originalPath : entry.trashPath).map { URL(filePath: $0) }
    }
}

private struct StatusChip: View {
    let text: String
    let symbol: String?
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { TablerIcon(symbol).font(.app(9, .heavy)) }
            Text(text)
        }
        .font(.app(11, .semibold))
        .lineLimit(1)
        .fixedSize()
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: .capsule)
    }
}

/// Finder icons for history rows. The item is usually in the Trash, so its icon comes from there, or from its kind.
private enum ActivityIcon {
    /// Icons already looked up, by path and state: a redraw (a hover, a Put Back) doesn't ask the disk again.
    @MainActor private static var cache: [String: NSImage] = [:]

    @MainActor static func icon(for entry: ActivityLog.Entry) -> NSImage {
        let path = entry.isRestored || entry.isEvicted ? entry.originalPath : entry.trashPath
        let key = "\(path ?? entry.originalPath)|\(entry.isRestored)|\(entry.isEvicted)"
        if let cached = cache[key] { return cached }
        if cache.count > 2_000 { cache.removeAll() }
        let icon = lookUp(entry, path: path)
        cache[key] = icon
        return icon
    }

    @MainActor private static func lookUp(_ entry: ActivityLog.Entry, path: String?) -> NSImage {
        if let path, FileManager.default.fileExists(atPath: path) {
            return NSWorkspace.shared.icon(forFile: path)
        }
        let pathExtension = (entry.originalPath as NSString).pathExtension
        let isDirectory = entry.identity?.isDirectory ?? pathExtension.isEmpty
        let type: UTType = if pathExtension == "app" {
            .applicationBundle
        } else if isDirectory {
            .folder
        } else {
            UTType(filenameExtension: pathExtension) ?? .data
        }
        return NSWorkspace.shared.icon(for: type)
    }
}
