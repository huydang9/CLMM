import SwiftUI

/// The main button of a screen: a navy pill with white text. While it shows progress, a lighter blue fills it from
/// the left (determinate) or a small spinner turns beside the title (indeterminate).
struct ScanButton: View {
    enum Progress: Equatable {
        case none
        case determinate(Double)
        case indeterminate
    }

    let title: String
    let theme: ModuleTheme
    var progress: Progress = .none
    /// Return for a button that starts a scan or opens a confirmation, Esc for Stop, nothing for one that acts at once.
    var shortcut: KeyboardShortcut? = .defaultAction
    let action: () -> Void

    @State private var isHovering = false
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if progress == .indeterminate {
                    SpinningArc(lineWidth: 1.6).frame(width: 12, height: 12)
                }
                Text(title)
                    .font(.app(14, .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 26)
            .frame(minWidth: 150, minHeight: 42)
            .background { face }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleStyle())
        .keyboardShortcut(shortcut)
        .opacity(isDimmed ? 0.45 : 1)
        .onHover { isHovering = $0 }
        .help(helpText)
        .accessibilityLabel(title)
    }

    /// Disabled without progress means unavailable; with progress it is simply busy.
    private var isDimmed: Bool { !isEnabled && progress == .none }

    private var helpText: String {
        switch shortcut {
        case .defaultAction?: "\(title) (↩)"
        case .cancelAction?: "\(title) (esc)"
        default: title
        }
    }

    @ViewBuilder private var face: some View {
        let shape = Capsule()
        switch progress {
        case .none:
            shape.fill(Color.navy)
                .overlay(shape.fill(.white.opacity(isHovering && isEnabled ? 0.1 : 0)))
                .shadow(color: Color.navy.opacity(0.35), radius: 10, y: 5)
                .animation(.easeOut(duration: 0.12), value: isHovering)
        case .determinate(let fraction):
            shape.fill(Color.navy.opacity(0.75))
                .overlay(alignment: .leading) {
                    GeometryReader { proxy in
                        Rectangle().fill(LinearGradient.brand)
                            .frame(width: proxy.size.width * max(0.02, min(fraction, 1)))
                            .animation(.easeOut(duration: 0.3), value: fraction)
                    }
                }
                .clipShape(shape)
        case .indeterminate:
            shape.fill(Color.navy.opacity(0.75))
        }
    }
}

/// A turning arc for work without a known end; a still dotted ring under Reduce Motion.
struct SpinningArc: View {
    var lineWidth: CGFloat = 2
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduceMotion)) { context in
            let angle = reduceMotion ? -90 : context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.1) / 1.1 * 360
            ZStack {
                Circle().stroke(.white.opacity(0.2), lineWidth: lineWidth)
                Circle()
                    .trim(from: 0, to: reduceMotion ? 1 : 0.3)
                    .stroke(.white, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, dash: reduceMotion ? [1, 3] : []))
                    .rotationEffect(.degrees(angle))
            }
        }
    }
}

/// Common frame of a module: a top bar (the section picker, when the module has one), the content, and the action
/// bar pinned to the bottom. Every module has the same bar, so titles sit at the same height in all.
struct ModuleScaffold<Toolbar: View, Content: View, Footer: View>: View {
    var footerHeight: CGFloat = 84
    @ViewBuilder var toolbar: Toolbar
    @ViewBuilder var content: Content
    @ViewBuilder var footer: Footer

    var body: some View {
        VStack(spacing: 0) {
            ScreenTitleBar { toolbar }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
                .frame(height: footerHeight)
        }
        .padding(.horizontal, 32)
        .padding(.bottom, 8)
    }
}

private struct ScreenTitleKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The open module's name, set by the window, for the title at the top of its screen.
    var screenTitle: String? {
        get { self[ScreenTitleKey.self] }
        set { self[ScreenTitleKey.self] = newValue }
    }
}

/// The top of every screen: the module's name large on the left, the screen's sections (or other controls) on the right.
/// Always the same height, so content starts at the same place on every screen.
struct ScreenTitleBar<Trailing: View>: View {
    @ViewBuilder var trailing: Trailing
    @Environment(\.screenTitle) private var title

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            if let title {
                Text(title)
                    .font(.app(28, .bold))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            Spacer(minLength: 12)
            trailing
        }
        .frame(maxWidth: .infinity)
        .frame(height: Metrics.toolbarHeight)
        .padding(.top, 22)
        .padding(.bottom, 10)
    }
}

extension ModuleScaffold where Toolbar == EmptyView {
    init(footerHeight: CGFloat = 84, @ViewBuilder content: () -> Content, @ViewBuilder footer: () -> Footer) {
        self.init(footerHeight: footerHeight, toolbar: { EmptyView() }, content: content, footer: footer)
    }
}

/// The action bar: a frosted pill floating over the bottom, with what the action covers (a figure and a status line)
/// on the left and the main button on the right. With nothing to say beside it (an intro screen), the button sits alone
/// in the middle.
struct ActionFooter: View {
    let title: String
    let theme: ModuleTheme
    var caption: String? = nil
    var message: String? = nil
    var progress: ScanButton.Progress = .none
    var isEnabled = true
    /// Return for a button that starts a scan or opens a confirmation, Esc for Stop, nothing for one that acts at once.
    var shortcut: KeyboardShortcut? = .defaultAction
    /// Set when the review is too old to act on: the button is disabled and a notice offers to scan again.
    var reviewExpired: (() -> Void)? = nil
    /// Items the last action skipped; a Details button next to the message lists each one with its reason.
    var details: [Cleaner.Failure] = []
    let action: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            if hasSummary {
                VStack(alignment: .leading, spacing: 3) {
                    if let caption, !caption.isEmpty {
                        Text(caption)
                            .font(.app(18, .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .contentTransition(.opacity)
                    }
                    if let reviewExpired {
                        ReviewExpiredNotice(theme: theme, rescan: reviewExpired).transition(.opacity)
                    } else if message != nil || !details.isEmpty {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let message {
                                Text(message)
                                    .font(.app(12))
                                    .foregroundStyle(.white.opacity(0.88))
                                    .lineLimit(2)
                                    .help(message)
                            }
                            if !details.isEmpty { SkippedDetailsButton(failures: details, tint: .white) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            ScanButton(title: title, theme: theme, progress: progress, shortcut: shortcut, action: action)
                .disabled(!isEnabled || reviewExpired != nil)
                .id(title)
                .transition(.opacity)
        }
        .padding(.leading, hasSummary ? 24 : 0)
        .padding(6)
        .background { if hasSummary { ActionBarBackground() } }
        .frame(maxWidth: .infinity, alignment: .center)
        .animation(.easeOut(duration: 0.2), value: reviewExpired != nil)
        .animation(.easeOut(duration: 0.15), value: caption)
    }

    private var hasSummary: Bool {
        !(caption ?? "").isEmpty || message != nil || !details.isEmpty || reviewExpired != nil
    }
}

/// The pill behind an action bar: the hero cards' blue, so what an action covers reads the same on every screen.
struct ActionBarBackground: View {
    var body: some View {
        HeroBackground(cornerRadius: 40)
            .shadow(color: Color(hex: 0x3F67C4).opacity(0.1), radius: 6, y: 2)
    }
}

/// "Details" next to a summary: a popover listing each skipped item under its reason.
struct SkippedDetailsButton: View {
    let failures: [Cleaner.Failure]
    var tint: Color = .brand
    @State private var isShowing = false

    var body: some View {
        Button { isShowing.toggle() } label: {
            Label("Details", tabler: "info.circle").font(.app(12, .medium))
        }
        .buttonStyle(.plain)
        .foregroundStyle(tint)
        .fixedSize()
        .help("Show each skipped item and why")
        .popover(isPresented: $isShowing, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Skipped \(failures.count)").font(.app(13, .semibold))
                // Short lists fit as they are; long ones scroll.
                if failures.count <= 8 {
                    list
                } else {
                    ScrollView { list }.frame(height: 320)
                }
            }
            .padding(14)
            .frame(width: 400, alignment: .leading)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(Array(Cleaner.skipGroups(failures).enumerated()), id: \.offset) { _, group in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: "\(group.reason) (\(group.count))")
                        .font(.app(11, .semibold))
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    ForEach(Array(group.failures.enumerated()), id: \.offset) { _, failure in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: DisplayName.of(failure.url)).font(.app(12, .medium))
                            Text(verbatim: DisplayName.sanitized(failure.url.deletingLastPathComponent().abbreviatedPath))
                                .font(.app(10)).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(DisplayName.sanitized(failure.url.path(percentEncoded: false)))
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Shown beside the main button when a review expired, instead of acting on what may have changed.
struct ReviewExpiredNotice: View {
    let theme: ModuleTheme
    let rescan: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            // Always on an action bar's blue: white text, the clock in the warning colour's light tint.
            TablerIcon("clock.badge.exclamationmark").font(.app(13)).foregroundStyle(Color(hex: 0xFFE2A8))
            Text(CleanupPlan.expiredMessage).font(.app(12)).foregroundStyle(.white.opacity(0.92)).lineLimit(1)
            Button("Scan Again", action: rescan).buttonStyle(PillButtonStyle())
        }
    }
}

struct WorkStep: Identifiable, Equatable {
    enum State: Equatable { case pending, running, done }

    let title: String
    let symbol: String
    var state: State
    var detail: String? = nil

    var id: String { title }
}

/// Active artwork with a title, the item being looked at and an optional list of steps.
struct WorkingView: View {
    let module: Module
    let title: String
    var detail: String? = nil
    var steps: [WorkStep] = []

    var body: some View {
        HeroLayout {
            Illustration(module: module, size: 300, isActive: true)
        } text: {
            VStack(alignment: .leading, spacing: 14) {
                Text(title).font(.app(26, .bold)).lineLimit(1).minimumScaleFactor(0.8)
                Text(detail ?? " ")
                    .font(.app(13))
                    .foregroundStyle(.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !steps.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(steps) { step in
                            StepRow(step: step, theme: module.theme)
                        }
                    }
                    .padding(.top, 8)
                }
            }
        }
    }
}

private struct StepRow: View {
    let step: WorkStep
    let theme: ModuleTheme

    var body: some View {
        HStack(spacing: 12) {
            GlossyIcon(symbol: step.symbol, theme: theme, size: 26)
                .opacity(step.state == .pending ? 0.5 : 1)
            Text(step.title).font(.app(14)).opacity(step.state == .pending ? 0.6 : 1)
            Spacer(minLength: 16)
            if let detail = step.detail {
                Text(detail).font(.app(13)).monospacedDigit().foregroundStyle(.inkSecondary)
                    .contentTransition(.numericText())
            }
            Group {
                switch step.state {
                case .pending:
                    Circle().strokeBorder(.inkGlyph, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                case .running:
                    ProgressView().controlSize(.small)
                case .done:
                    TablerIcon("checkmark.circle.fill")
                        .font(.app(16))
                        .foregroundStyle(Color.success)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .frame(width: 20, height: 20)
        }
        .frame(maxWidth: .infinity)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: step.state)
        .accessibilityElement(children: .combine)
    }
}

/// The outcomes already shown, so coming back to a done screen shows its figure and badge as they ended, instead of
/// counting from zero and drawing the check again.
@MainActor enum CompletionMemory {
    private static var shown: Set<AnyHashable> = []
    static func contains(_ key: AnyHashable) -> Bool { shown.contains(key) }
    static func insert(_ key: AnyHashable) { shown.insert(key) }
}

/// Big check, the amount and the outcome. The amount counts up and the check draws once per removal (`outcome`), the
/// first time its screen shows; never again when you come back to it.
struct CompletionView: View {
    let module: Module
    let title: String
    let amount: Int64
    var caption: String? = nil
    var message: String? = nil
    /// Puts the session back from the Trash; shown while something can still be put back.
    var undo: (() -> Void)? = nil
    private let key: AnyHashable
    @State private var isFirstShowing: Bool

    /// `outcome` names the removal (its Activity session); without one, the module, title and amount do.
    init(module: Module, title: String, amount: Int64, caption: String? = nil, message: String? = nil,
         undo: (() -> Void)? = nil, outcome: AnyHashable? = nil) {
        self.module = module
        self.title = title
        self.amount = amount
        self.caption = caption
        self.message = message
        self.undo = undo
        let key = outcome ?? AnyHashable("\(module.rawValue)|\(title)|\(amount)")
        self.key = key
        _isFirstShowing = State(initialValue: !CompletionMemory.contains(key))
    }

    var body: some View {
        HeroLayout {
            CompletionBadge(theme: module.theme, size: 300, animates: isFirstShowing)
        } text: {
            VStack(alignment: .leading, spacing: 12) {
                Text(title.keepingLastWordsTogether).font(.app(15, .medium)).foregroundStyle(.inkSecondary)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    FigureText(value: Double(amount), countsIn: isFirstShowing && amount > 0).font(.app(40, .bold))
                    if let caption {
                        Text(caption).font(.app(15)).foregroundStyle(.inkSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let message {
                    Text(message.keepingLastWordsTogether).font(.app(13)).foregroundStyle(.inkSecondary).lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                UndoButton(action: undo, tint: module.theme.accent)
                    .padding(.top, 4)
            }
            .animation(.spring(response: 0.4, dampingFraction: 0.8), value: undo == nil)
        }
        .onAppear { CompletionMemory.insert(key) }
    }
}

/// The words of a removal's outcome, the same in every module: where the items went, how many, what was skipped.
enum RemovalWords {
    /// "Moved to the Trash", or "Deleted permanently" / "Cleaned" when items already in the Trash were emptied for good.
    static func title(count: Int, deleted: Int = 0) -> String {
        if deleted == 0 { return String(localized: "Moved to the Trash") }
        return deleted >= count ? String(localized: "Deleted for good") : String(localized: "Cleaned up")
    }

    /// "214 items", beside the amount.
    static func caption(count: Int) -> String { String(localized: "\(count) items") }

    /// What the amount doesn't say: what was skipped, and how to get the rest back.
    static func message(failures: [Cleaner.Failure], count: Int, deleted: Int = 0) -> String {
        let back: String? = if deleted == 0 {
            String(localized: "You can put them back from the Trash until you empty it.")
        } else if deleted < count {
            String(localized: "\(deleted) items were already in the Trash and are gone for good; you can put the rest back until you empty the Trash.")
        } else {
            nil
        }
        return [Cleaner.skipSummary(failures), back].compactMap { $0 }.joined(separator: " ")
    }
}

/// Puts the last removal back from the Trash; hidden once nothing can be put back.
struct UndoButton: View {
    let action: (() -> Void)?
    var tint: Color = .white

    var body: some View {
        if let action {
            Button(action: action) { Label("Undo", tabler: "arrow.uturn.backward") }
                .buttonStyle(PillButtonStyle(tint: tint))
                .help("Put the removed items back from the Trash")
                .transition(.opacity.combined(with: .scale(scale: 0.9)))
        }
    }
}

/// Large figure with a caption: the headline of every results screen.
struct HeadlineFigure: View {
    let value: Int64
    let caption: String
    var countStyle: FigureText.Style = .bytes

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            FigureText(value: Double(value), style: countStyle).font(.app(20, .bold))
            Text(caption).font(.app(14)).foregroundStyle(.inkSecondary).lineLimit(1)
                .contentTransition(.opacity)
                .animation(.easeOut(duration: 0.15), value: caption)
        }
        .accessibilityElement(children: .combine)
    }
}

/// The results header shared by every module: the figure on the left, then the screen's own actions, then Scan Again.
struct ResultsHeader<Actions: View>: View {
    let figure: HeadlineFigure
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            figure.layoutPriority(1)
            Spacer(minLength: 12)
            actions
        }
        .frame(height: 40)
    }
}

/// Shown inside a list panel when a filter leaves nothing, a folder can't be read, or there is nothing to list.
struct EmptyPanelMessage: View {
    let symbol: String
    let title: LocalizedStringKey
    var detail: String? = nil

    var body: some View {
        VStack(spacing: 10) {
            TablerIcon(symbol).font(.app(32)).foregroundStyle(.inkGlyph).accessibilityHidden(true)
            Text(title).font(.app(14, .medium)).multilineTextAlignment(.center)
            if let detail {
                Text(detail.keepingLastWordsTogether).font(.app(12)).foregroundStyle(.inkSecondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .transition(.opacity)
    }
}

extension View {
    /// `canIgnore` adds an Ignore item that puts the item on the ignore list; results drop it as the list changes.
    func revealInFinderMenu(_ url: URL?, canIgnore: Bool = false) -> some View {
        modifier(FileContextMenu(url: url, canIgnore: canIgnore))
    }
}

private struct FileContextMenu: ViewModifier {
    let url: URL?
    let canIgnore: Bool
    @Environment(ExclusionList.self) private var exclusions: ExclusionList?

    func body(content: Content) -> some View {
        content.contextMenu {
            if let url {
                // Checked when chosen, not while drawing: a long list would ask the disk for every row.
                Button("Reveal in Finder") {
                    let gone = !FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
                    NSWorkspace.shared.activateFileViewerSelecting([gone ? url.deletingLastPathComponent() : url])
                }
                if canIgnore, let exclusions {
                    Divider()
                    Button("Ignore") { exclusions.add([url]) }
                }
            }
        }
    }
}
