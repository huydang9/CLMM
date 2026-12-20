import SwiftUI
import UniformTypeIdentifiers

struct ApplicationsView: View {
    @Environment(UninstallerModel.self) private var model
    @Environment(ActivityModel.self) private var activity
    @State private var isConfirming = false
    @State private var confirmsReset = false
    @State private var confirmsLeftovers = false
    /// The app Force Quit was asked for, until the warning is answered.
    @State private var forceQuitting: InstalledApp?
    @State private var leftoverCursor: URL?
    @Namespace private var selectionHighlight
    private let module = Module.applications

    private enum Phase { case intro, loading, browser, done }

    private var phase: Phase {
        if model.lastOutcome != nil { return .done }
        if model.isLoading { return .loading }
        if model.hasLoaded { return .browser }
        return .intro
    }

    var body: some View {
        @Bindable var model = model
        ModuleScaffold {
            ChipPicker(options: UninstallerModel.Section.allCases, selection: $model.section, title: \.title, tint: module.theme.accent)
        } content: {
            // The header stays put across sections: only its figures roll. Only the part below it changes section.
            VStack(alignment: .leading, spacing: 16) {
                if let header {
                    header.transition(.opacity)
                }
                ZStack {
                    switch model.section {
                    case .installed: installed.transition(.screen)
                    case .leftovers: RemovedAppsPane(model: model.removedApps, isConfirming: $confirmsLeftovers).transition(.screen)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .animation(.section, value: model.section)
            .animation(.screen, value: header == nil)
        } footer: {
            // One footer for both sections: the main button stays, its caption changes.
            footer
        }
        .task(id: model.selectedAppID) { await model.loadDetails() }
        // Whether an app runs decides what the main button does, so it follows apps starting and quitting, also
        // while this screen was away.
        .onAppear { model.refreshRunning() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didLaunchApplicationNotification)) { _ in
            model.refreshRunning()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { _ in
            model.refreshRunning()
        }
        .confirmationDialog("Uninstall \(model.selectedApp?.name ?? String(localized: "App"))?", isPresented: $isConfirming) {
            Button("Move to Trash", role: .destructive) { Task { await model.uninstall() } }
        } message: {
            Text(uninstallWarning)
        }
        .confirmationDialog("Reset \(DisplayName.sanitized(model.selectedApp?.name ?? String(localized: "App")))?", isPresented: $confirmsReset) {
            Button("Reset", role: .destructive) { Task { await model.reset() } }
        } message: {
            Text(resetWarning)
        }
        .confirmationDialog("Force quit \(DisplayName.sanitized(forceQuitting?.name ?? String(localized: "App")))?", isPresented: Binding {
            forceQuitting != nil
        } set: { if !$0 { forceQuitting = nil } }) {
            Button("Force Quit", role: .destructive) {
                if let app = forceQuitting { Task { await model.forceQuit(app) } }
            }
        } message: {
            Text("It closes at once, without asking to save. Anything you haven't saved in its windows is lost.")
        }
    }

    /// What the uninstall confirmation says will happen.
    private var uninstallWarning: String {
        var parts = [String(localized: "The app and the selected support files are moved to the Trash. macOS may ask for your password for apps installed by an administrator or the App Store.")]
        let system = model.selectedSystemFiles.count
        if system > 0 { parts.append(String(localized: "Finder then asks for your administrator password to move \(system) files in /Library to the Trash.")) }
        if model.resetsPrivacy { parts.append(String(localized: "Its privacy permissions are reset too: if you install it again, macOS asks again before it uses the camera, microphone, screen or your files.")) }
        return parts.joined(separator: " ")
    }

    /// What the reset confirmation says will happen, in plain words: what stays and what is lost.
    private var resetWarning: String {
        let name = DisplayName.sanitized(model.selectedApp?.name ?? String(localized: "App"))
        var parts = [String(localized: "\(name) stays installed, but the selected support files go to the Trash: its settings, saved sign-ins and the data it keeps on this Mac are lost, and it opens as if it were new.")]
        if model.resetsPrivacy { parts.append(String(localized: "macOS also forgets the camera, microphone, screen and file access you gave it, and asks again.")) }
        parts.append(String(localized: "You can put the files back from the Trash until you empty it."))
        return parts.joined(separator: " ")
    }

    /// The results header of the section in front, or nil when it isn't showing results.
    private var header: AppsHeader? {
        switch model.section {
        case .installed:
            guard phase == .browser else { return nil }
            @Bindable var model = model
            let caption = model.hasPlugins ? String(localized: "apps and plug-ins · \(ByteFormat.string(model.totalAppsSize))")
                : String(localized: "apps · \(ByteFormat.string(model.totalAppsSize))")
            return AppsHeader(value: model.apps.count, caption: caption,
                              signaturesPending: model.signaturesPending, undo: nil, sort: $model.sort, theme: module.theme) {
                Task { await model.load() }
            }
        case .leftovers:
            let removed = model.removedApps
            guard removed.phase == .results else { return nil }
            return AppsHeader(value: removed.apps.count, caption: String(localized: "removed apps · \(ByteFormat.string(removed.totalSize))"),
                              signaturesPending: 0, undo: activity.undoAction(for: removed.lastSession), sort: nil, theme: module.theme) {
                Task { await removed.scan() }
            }
        }
    }

    private var footer: ActionFooter {
        switch model.section {
        case .installed: installedFooter
        case .leftovers: RemovedAppsPane.footer(model.removedApps, activity: activity) { confirmsLeftovers = true }
        }
    }

    private var installed: some View {
        ZStack {
            switch phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "Uninstall apps completely, together with the support files they leave in your Library."),
                            features: [("xmark.app.fill", String(localized: "Uninstaller")), ("folder.fill", String(localized: "Leftover files")),
                                       ("scope", String(localized: "Exact matching only"))])
                    .transition(.screen)
            case .loading:
                WorkingView(module: module, title: String(localized: "Finding your apps…"), detail: String(localized: "/Applications and ~/Applications"))
                    .transition(.screen)
            case .browser:
                browser.transition(.screen)
            case .done:
                let outcome = model.lastOutcome
                let name = DisplayName.sanitized(outcome?.name ?? String(localized: "App"))
                let privacy = outcome?.privacyReset.map(UninstallerModel.privacyMessage)
                CompletionView(module: module,
                               title: outcome?.action == .reset ? String(localized: "Reset \(name)") : String(localized: "Moved \(name) to the Trash"),
                               amount: outcome?.size ?? 0, caption: RemovalWords.caption(count: outcome?.count ?? 1),
                               message: activity.message(for: model.lastSession)
                                   ?? [privacy, RemovalWords.message(failures: model.lastFailures, count: outcome?.count ?? 1)]
                                       .compactMap { $0 }.joined(separator: " "),
                               undo: activity.undoAction(for: model.lastSession), outcome: model.lastSession)
                    .transition(.screen)
            }
        }
        .animation(.screen, value: phase)
        .safeAreaInset(edge: .top, spacing: 0) {
            if phase == .intro || phase == .browser { FullDiskAccessBanner(theme: module.theme) }
        }
    }

    private var installedFooter: ActionFooter {
        switch phase {
        case .intro:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.load() } }
        case .loading:
            return ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .browser:
            let app = model.selectedApp
            if let app, model.isRunning(app) || model.quitting.contains(app.id) { return quitFooter(app) }
            let isReset = model.action == .reset
            return ActionFooter(title: model.action.title, theme: module.theme,
                         caption: uninstallCaption(app), message: model.lastMessage,
                         progress: model.isUninstalling ? .indeterminate : .none,
                         isEnabled: app != nil && !model.isLoadingDetails && !model.isUninstalling && (!isReset || model.canReset),
                         reviewExpired: model.isReviewExpired ? { Task { await model.loadDetails() } } : nil, details: model.lastFailures) {
                guard model.reviewIsCurrent() else { return }
                if isReset { confirmsReset = true } else { isConfirming = true }
            }
        case .done:
            return ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) { model.dismissCompletion() }
        }
    }

    /// Next to the main button: what uninstalling or resetting frees, or why it can't be pressed now.
    private func uninstallCaption(_ app: InstalledApp?) -> String {
        guard app != nil else { return String(localized: "Select an app") }
        if model.action == .reset, !model.canReset { return String(localized: "Select what to reset") }
        return ByteFormat.string(model.selectedSize)
    }

    /// While the app runs, the main button quits it: as its own Quit command does, then, if it is still running after
    /// a few seconds, by force after a warning.
    private func quitFooter(_ app: InstalledApp) -> ActionFooter {
        let names = model.runningNames(of: app)
        if model.quitRefused.contains(app.id), !model.quitting.contains(app.id) {
            return ActionFooter(title: String(localized: "Force Quit"), theme: module.theme,
                                caption: String(localized: "\(names) didn't quit"), message: model.lastMessage) {
                forceQuitting = app
            }
        }
        let isQuitting = model.quitting.contains(app.id)
        return ActionFooter(title: String(localized: "Quit"), theme: module.theme,
                            caption: isQuitting ? String(localized: "Quitting \(names)…") : String(localized: "Quit \(names) first"),
                            message: model.lastMessage, progress: isQuitting ? .indeterminate : .none, isEnabled: !isQuitting,
                            shortcut: nil) {
            Task { await model.quit(app) }
        }
    }

    private var browser: some View {
        @Bindable var model = model
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                if model.hasPlugins {
                    ChipPicker(options: UninstallerModel.KindFilter.allCases, selection: $model.kindFilter, title: \.title, tint: module.theme.accent)
                        .help("Plug-ins and panes in your Library: audio plug-ins, Quick Look, Spotlight, screen savers and System Settings panes.")
                }
                // Plug-ins are never opened on their own, so the filter would always be empty for them.
                if model.kindFilter != .plugins {
                    FilterLabel(title: "Unused for") {
                        ChipPicker(options: UninstallerModel.unusedOptions, selection: $model.unusedFor, title: \.title, tint: module.theme.accent)
                    }
                    TablerIcon("info.circle").font(.app(12)).foregroundStyle(.inkGlyph)
                        .help("When each app was last opened, as Spotlight recorded it. Apps Spotlight hasn’t indexed are left out of this filter.")
                        .accessibilityLabel("When each app was last opened, as Spotlight recorded it. Apps Spotlight hasn’t indexed are left out of this filter.")
                }
                Spacer(minLength: 0)
            }
            masterDetail
        }
    }

    private var masterDetail: some View {
        @Bindable var model = model
        let apps = model.filteredApps
        return MasterDetail {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TablerIcon("magnifyingglass").foregroundStyle(.inkGlyph).accessibilityHidden(true)
                    // The system placeholder is too faint on the dark field; this one reads at 4.5:1.
                    TextField("Search apps", text: $model.searchText)
                        .textFieldStyle(.plain)
                        .overlay(alignment: .leading) {
                            if model.searchText.isEmpty {
                                Text("Search apps").foregroundStyle(.inkSecondary).allowsHitTesting(false).accessibilityHidden(true)
                            }
                        }
                }
                .padding(10)
                .background(.white.opacity(0.7), in: .rect(cornerRadius: 14))
                .padding(10)
                ScrollView {
                    if apps.isEmpty, model.unusedFor != .any {
                        EmptyPanelMessage(symbol: "line.3.horizontal.decrease.circle", title: "No apps have gone unused that long. Try a shorter time.")
                            .padding(.top, 40)
                    }
                    LazyVStack(spacing: 2) {
                        ForEach(apps) { app in
                            AppRow(app: app, size: model.appSizes[app.url], lastUse: model.lastUse[app.url],
                                   isRunning: model.isRunning(app), signature: model.signature(of: app),
                                   folder: sharesName(app) ? app.url.deletingLastPathComponent().abbreviatedPath : nil,
                                   isSelected: app.id == model.selectedAppID, namespace: selectionHighlight)
                                .onTapGesture {
                                    withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { model.selectedAppID = app.id }
                                }
                                .listCursorRow(app.id, inset: 0)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 12)
                    .animation(.easeOut(duration: 0.2), value: apps.map(\.id))
                }
                .scrollIndicators(.never)
                .listEdgeFade()
                .keyboardList(apps.map(\.id), cursor: $model.selectedAppID, takesFocusOnAppear: true)
            }
            .glassPanel()

            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .glassPanel()
        }
        // Files in /Library are only ever picked one by one.
        .selectionCommands {
            model.leftoverSelection.formUnion(model.actionLeftovers.map(\.url))
        } deselectAll: {
            model.leftoverSelection.removeAll()
        }
    }

    /// Another listed app has the same name, so its row also names its folder.
    private func sharesName(_ app: InstalledApp) -> Bool {
        model.apps.contains { $0.id != app.id && $0.name == app.name }
    }

    @ViewBuilder private var detail: some View {
        if let app = model.selectedApp {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 18) {
                    AppIcon(url: app.url, size: 76)
                        .shadow(color: Color(hex: 0x3A55A8).opacity(0.2), radius: 14, y: 8)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(DisplayName.sanitized(app.name)).font(.app(26, .bold)).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text([app.version, app.bundleID].compactMap { $0 }.joined(separator: " · "))
                            .font(.app(12)).foregroundStyle(.inkSecondary).textSelection(.enabled)
                            .lineLimit(1).truncationMode(.middle)
                        if let signature = model.signature(of: app) {
                            SignatureBadge(signature: signature, isDetailed: true)
                        }
                        if model.isRunning(app) {
                            Label("Running", tabler: "circle.fill")
                                .font(.app(12, .semibold)).foregroundStyle(Color.warningText)
                                .labelStyle(RunningLabelStyle())
                        } else if let use = model.lastUse[app.url]?.description {
                            Text(use).font(.app(12)).foregroundStyle(.inkSecondary)
                        }
                        // Running: the main button offers to quit it, so the reason isn't repeated here.
                        if app.hasDuplicateBundleID {
                            Label("Another copy is installed, so support files are kept.", tabler: "info.circle.fill")
                                .font(.app(12, .semibold)).foregroundStyle(.inkSecondary)
                        }
                    }
                    Spacer()
                }
                .padding(20)
                .id(app.id)
                .transition(.opacity.combined(with: .move(edge: .trailing)))

                // On a line of its own, so a long name keeps the width it needs; the privacy choice stays in sight beside it.
                let offersReset = app.bundleID != nil && !app.hasDuplicateBundleID
                if offersReset || model.canResetPrivacy(app) {
                    HStack(spacing: 12) {
                        if offersReset {
                            ChipPicker(options: UninstallerModel.Action.allCases, selection: Binding { model.action } set: { model.choose($0) },
                                       title: \.title, tint: module.theme.accent)
                                .disabled(model.isUninstalling)
                                .help("Uninstall removes the app and its support files. Reset keeps the app and removes its settings and data, so it starts as new.")
                        }
                        Spacer(minLength: 12)
                        if model.canResetPrivacy(app) {
                            OptionToggle(title: String(localized: "Reset privacy permissions"),
                                         detail: String(localized: "macOS forgets the camera, microphone, screen recording, files and other access you gave it, and asks again next time."),
                                         isOn: model.resetsPrivacy, tint: module.theme.accent) { model.resetsPrivacy.toggle() }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, -6)
                    .padding(.bottom, 14)
                }

                Rectangle().fill(Color.ink.opacity(0.08)).frame(height: 1)

                if model.isLoadingDetails {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text("Looking for support files…").font(.app(12)).foregroundStyle(.inkSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    let items = model.actionLeftovers
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            if model.action == .reset {
                                Label(String(localized: "Reset keeps \(DisplayName.sanitized(app.name)) installed and moves the selected support files to the Trash. It opens as if it were new: its settings, sign-ins and anything it keeps only on this Mac are gone.").keepingLastWordsTogether,
                                      tabler: "exclamationmark.triangle.fill")
                                    .font(.app(12, .medium)).foregroundStyle(Color.warningText)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 2)
                            } else {
                                sectionTitle(app.kind.title)
                                ReviewRow(title: app.url.lastPathComponent, path: app.url.deletingLastPathComponent().abbreviatedPath,
                                          size: model.appSize ?? 0, isOn: true, tint: module.theme.accent,
                                          icon: AppIcon.icon(of: app.url), isLocked: true) {}
                                    .revealInFinderMenu(app.url)
                            }
                            sectionTitle(items.isEmpty ? String(localized: "No support files found") : String(localized: "Support files"))
                            if items.contains(where: { $0.note == LeftoverFinder.nameMatchNote }) {
                                Text(String(localized: "Files marked “Matched by name” were found by the app’s name, not its ID, so they start unselected. Check them before removing.").keepingLastWordsTogether)
                                    .font(.app(12))
                                    .foregroundStyle(.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 18)
                                    .padding(.bottom, 6)
                            }
                            ForEach(items) { item in
                                ReviewRow(title: item.name, path: SupportFileText.folder(of: item.url),
                                          note: item.note, noteTint: leftoverNoteTint(for: app),
                                          size: item.size, isOn: model.leftoverSelection.contains(item.url),
                                          tint: module.theme.accent, symbol: SupportFileText.symbol(of: item)) { model.toggleLeftover(item.url) }
                                    .listCursorRow(item.url)
                                    .revealInFinderMenu(item.url, canIgnore: true)
                            }
                            let system = model.actionSystemFiles
                            if !system.isEmpty {
                                sectionTitle(String(localized: "Files in /Library"))
                                Text(String(localized: "Installed for every user of this Mac. None is selected: Finder asks for your administrator password to move the ones you pick to the Trash.").keepingLastWordsTogether)
                                    .font(.app(12))
                                    .foregroundStyle(.inkSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.horizontal, 18)
                                    .padding(.bottom, 6)
                                ForEach(system) { item in
                                    ReviewRow(title: item.name, path: item.url.deletingLastPathComponent().abbreviatedPath, note: item.note,
                                              noteTint: Color.inkNote, size: item.size, isOn: model.leftoverSelection.contains(item.url),
                                              tint: module.theme.accent, symbol: "lock.fill") { model.toggleLeftover(item.url) }
                                        .listCursorRow(item.url)
                                        .revealInFinderMenu(item.url, canIgnore: true)
                                }
                            }
                        }
                        .padding(.vertical, 8)
                    }
                    .listEdgeFade()
                    .keyboardList((items + model.actionSystemFiles).map(\.url), cursor: $leftoverCursor) { model.toggleLeftover($0) }
                }
            }
        } else {
            Text("Select an app").foregroundStyle(.inkSecondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// Yellow when the signature doesn't back the bundle ID; dimmer for unsigned or ad-hoc apps, which is only a heads-up.
    private func leftoverNoteTint(for app: InstalledApp) -> Color {
        model.signature(of: app)?.trust == .mismatched ? .warning : Color.inkNote
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.app(10, .bold))
            .tracking(0.8)
            .foregroundStyle(.inkTertiary)
            .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 6)
            .accessibilityAddTraits(.isHeader)
    }
}

private struct AppRow: View {
    let app: InstalledApp
    let size: Int64?
    let lastUse: AppLastUse?
    let isRunning: Bool
    let signature: CodeSignature?
    /// Shown when another app has the same name, so the two rows differ.
    var folder: String? = nil
    let isSelected: Bool
    let namespace: Namespace.ID
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 10) {
            AppIcon(url: app.url, size: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(DisplayName.sanitized(app.name)).font(.app(13, .medium)).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    if app.kind.isPlugin {
                        Text(app.kind.title).font(.app(11, .medium)).foregroundStyle(.inkSecondary).lineLimit(1).fixedSize()
                    }
                    if let version = app.version {
                        Text(version).font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1).fixedSize()
                    }
                    if let folder {
                        Text(verbatim: folder).font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1).truncationMode(.head)
                    } else if let signature {
                        SignatureBadge(signature: signature).transition(.opacity)
                    }
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let size {
                    Text(ByteFormat.string(size)).font(.app(12)).monospacedDigit().foregroundStyle(.inkSecondary)
                        .fixedSize()
                        .transition(.opacity)
                }
                if let use = isRunning ? String(localized: "Running") : lastUse?.shortDescription {
                    Text(use).font(.app(10.5)).monospacedDigit().foregroundStyle(.inkTertiary).lineLimit(1).fixedSize()
                        .transition(.opacity)
                }
            }
        }
        .padding(8)
        .background {
            if isSelected {
                RowHighlight(isSelected: true, isHovering: false, cornerRadius: 10)
                    .matchedGeometryEffect(id: "app", in: namespace)
            } else if isHovering {
                RowHighlight(isSelected: false, isHovering: true, cornerRadius: 10)
            }
        }
        .contentShape(.rect)
        .help(Text(verbatim: [DisplayName.sanitized(app.name), app.version, folder, lastUse?.description].compactMap { $0 }.joined(separator: " — ")))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected, .isButton] : .isButton)
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
    }
}

/// A seal and the developer for a verified signature, a warning when it doesn't match, and a tooltip saying what was checked.
private struct SignatureBadge: View {
    let signature: CodeSignature
    /// The detail header also names the kind of signature and the Team ID.
    var isDetailed = false

    var body: some View {
        HStack(spacing: 3) {
            TablerIcon(symbol).imageScale(.small)
            Text(text).lineLimit(1).truncationMode(.tail)
        }
        .font(.app(isDetailed ? 12 : 11, signature.trust == .mismatched ? .semibold : .regular))
        .foregroundStyle(color)
        .help(Text(verbatim: "\(text)\n\(signature.explanation)"))
    }

    private var text: String {
        guard isDetailed, signature.trust == .verified else { return signature.title }
        let kind = switch signature.kind {
        case .apple: String(localized: "Signed by Apple")
        case .appStore: "App Store"
        default: "Developer ID"
        }
        let team = signature.teamID.map { " (\($0))" } ?? ""
        return ([kind] + (signature.kind == .apple ? [] : [signature.developerName].compactMap { $0 })).joined(separator: " · ") + team
    }

    private var symbol: String {
        switch signature.trust {
        case .verified: "checkmark.seal.fill"
        case .unverified: "seal"
        case .mismatched: "exclamationmark.triangle.fill"
        }
    }

    private var color: Color {
        switch signature.trust {
        case .verified: Color.inkNote
        case .unverified: Color.inkNote
        case .mismatched: .warning
        }
    }
}

/// How a support file is shown: its folder, named when it is your temporary or cache folder (whose paths say nothing),
/// and a symbol for a file or a folder.
enum SupportFileText {
    static func folder(of url: URL) -> String {
        let parent = CleanupPlan.canonicalPath(url.deletingLastPathComponent())
        var temporary = [FileFacts.userTemporaryFolder], caches = [FileFacts.userCacheFolder]
        #if DEBUG
        temporary.append(PreviewFixtures.temporaryFolder)
        caches.append(PreviewFixtures.cacheFolder)
        #endif
        if temporary.compactMap({ $0 }).map(CleanupPlan.canonicalPath).contains(parent) { return String(localized: "Your temporary folder") }
        if caches.compactMap({ $0 }).map(CleanupPlan.canonicalPath).contains(parent) { return String(localized: "Your cache folder") }
        return url.deletingLastPathComponent().abbreviatedPath
    }

    static func symbol(of item: JunkItem) -> String {
        if AppTraces.reportExtensions.contains(item.url.pathExtension) { return "exclamationmark.bubble.fill" }
        return item.fingerprint?.isDirectory == false || item.url.pathExtension == "plist" ? "doc.fill" : "folder.fill"
    }
}

/// A choice that goes along with removing, such as resetting an app's privacy permissions: a check and a short title, with
/// what it does in the tooltip. Never on by itself.
struct OptionToggle: View {
    let title: String
    let detail: String
    let isOn: Bool
    var tint: Color = .white
    let toggle: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            SelectionCheck(state: isOn ? .on : .off, tint: tint, action: toggle)
            Label(title, tabler: "hand.raised.fill")
                .font(.app(12, .medium))
                .foregroundStyle(Color.ink)
                .lineLimit(1)
        }
        .contentShape(.rect)
        .onTapGesture(perform: toggle)
        .help(detail)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: "\(title), \(detail)"))
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(isOn ? String(localized: "Selected") : String(localized: "Not selected"))
        .accessibilityAction { toggle() }
    }
}

struct AppIcon: View {
    let url: URL
    let size: CGFloat

    var body: some View {
        Image(nsImage: Self.icon(of: url))
            .resizable()
            .interpolation(.high)
            .frame(width: size, height: size)
    }

    /// Finder's icon, or for a bundle that isn't there (preview data) the icon of its kind.
    static func icon(of url: URL) -> NSImage {
        let path = url.path(percentEncoded: false)
        if FileManager.default.fileExists(atPath: path) { return NSWorkspace.shared.icon(forFile: path) }
        return NSWorkspace.shared.icon(for: UTType(filenameExtension: url.pathExtension) ?? .applicationBundle)
    }
}

/// The results header of an Applications section: the figure, the signature check while it runs, Undo and Scan Again.
/// One view for both sections, so switching rolls the figure and keeps the buttons where they are.
private struct AppsHeader: View {
    let value: Int
    let caption: String
    let signaturesPending: Int
    let undo: (() -> Void)?
    let sort: Binding<UninstallerModel.Sort>?
    let theme: ModuleTheme
    let rescan: () -> Void

    var body: some View {
        ResultsHeader(figure: HeadlineFigure(value: Int64(value), caption: caption, countStyle: .count(suffix: ""))) {
            if signaturesPending > 0 {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.mini)
                    Text("Checking signatures · \(signaturesPending) left")
                        .font(.app(12)).monospacedDigit().foregroundStyle(.inkSecondary)
                        .contentTransition(.numericText())
                }
                .help("Each app's code signature is checked to confirm its support files really belong to it.")
                .transition(.opacity)
            }
            UndoButton(action: undo, tint: theme.accent)
            if let sort {
                SortMenu(options: UninstallerModel.Sort.allCases, selection: sort, title: \.title)
                    .transition(.opacity)
            }
            RescanButton(action: rescan)
        }
        .animation(.easeOut(duration: 0.3), value: signaturesPending > 0)
        .animation(.easeOut(duration: 0.15), value: sort == nil)
    }
}

/// A small dot before "Running", in the label's own colour.
private struct RunningLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 5) {
            configuration.icon.font(.app(6))
            configuration.title
        }
    }
}
