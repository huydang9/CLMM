import SwiftUI

/// iOS Backups: the iPhone and iPad backups Finder keeps on this Mac, with what each one is and when it was made.
struct DeviceBackupsPane: View {
    let model: DeviceBackupsModel
    @Binding var isConfirming: Bool
    @Environment(ActivityModel.self) private var activity
    @State private var cursor: URL?
    private let module = Module.largeFiles

    var body: some View {
        ZStack {
            switch model.phase {
            case .intro:
                ModuleIntro(module: module,
                            subtitle: String(localized: "See the iPhone and iPad backups stored on this Mac, with each device’s name and when it was last backed up. Nothing is selected until you choose."),
                            features: [("iphone", String(localized: "Device, model and iOS version")),
                                       ("calendar", String(localized: "Last backup date")),
                                       ("checkmark.shield.fill", String(localized: "One backup at a time, after you confirm"))],
                            title: String(localized: "iOS Backups"))
                    .transition(.screen)
            case .scanning:
                WorkingView(module: module, title: String(localized: "Looking for device backups…"),
                            detail: model.currentItem ?? DeviceBackupScanner.defaultRoot.abbreviatedPath)
                    .transition(.screen)
            case .results:
                Group {
                    if model.needsFullDiskAccess { FullDiskAccessNotice() } else { review }
                }
                .transition(.screen)
            case .done:
                CompletionView(module: module, title: String(localized: "Moved the backup to the Trash"), amount: model.lastRemoved ?? 0,
                               message: activity.message(for: model.lastSession)
                                   ?? RemovalWords.message(failures: model.lastFailures, count: 1),
                               undo: activity.undoAction(for: model.lastSession), outcome: model.lastSession)
                    .transition(.screen)
            }
        }
        .animation(.screen, value: model.phase)
        .confirmationDialog(confirmationTitle, isPresented: $isConfirming) {
            Button("Move Backup to Trash", role: .destructive) { Task { await model.trashSelected() } }
        } message: {
            Text("This may be the only copy of the device’s data. An encrypted backup can’t be restored without its password. You can put it back from the Trash until you empty it.")
        }
    }

    private var confirmationTitle: String {
        guard let backup = model.selectedBackup else { return "" }
        guard let date = backup.details.lastBackup else {
            return String(localized: "Move the backup of “\(backup.name)” to the Trash?")
        }
        return String(localized: "Move the backup of “\(backup.name)” from \(ListDate.exact(date)) to the Trash?")
    }

    private var review: some View {
        VStack(alignment: .leading, spacing: 16) {
            BackupWarning()

            ZStack {
                if model.backups.isEmpty {
                    EmptyPanelMessage(symbol: "iphone.slash", title: "No iPhone or iPad backups on this Mac",
                                      detail: String(localized: "Finder keeps them in \(DeviceBackupScanner.defaultRoot.abbreviatedPath)."))
                } else {
                    let complete = model.completeBackups, damaged = model.damagedBackups
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 2) {
                            rows(complete)
                            if !damaged.isEmpty {
                                ListGroupTitle(title: String(localized: "Incomplete or Damaged"),
                                               detail: String(localized: "Finder may not be able to restore these: a file every backup needs is missing or can’t be read, or the backup didn’t finish. A newer backup of the same device is the one to keep."))
                                rows(damaged)
                            }
                        }
                        .padding(.vertical, 8)
                        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: model.backups.map(\.id))
                    }
                    .listEdgeFade()
                    .keyboardList((complete + damaged).map(\.url), cursor: $cursor, takesFocusOnAppear: true) { url in
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.toggle(url) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .glassPanel()
        }
    }

    @ViewBuilder private func rows(_ backups: [DeviceBackup]) -> some View {
        let standings = model.standings
        ForEach(backups) { backup in
            BackupRow(backup: backup, standing: standings[backup.url], held: model.heldReason(backup),
                      isOn: model.selection == backup.url, theme: module.theme,
                      toggle: { withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { model.toggle(backup.url) } },
                      reveal: { NSWorkspace.shared.activateFileViewerSelecting([backup.url]) })
                .listCursorRow(backup.url)
                .revealInFinderMenu(backup.url, canIgnore: true)
                .transition(.opacity.combined(with: .move(edge: .leading)))
        }
    }
}

/// A small heading over one group of a list, with an optional line saying what the group holds.
struct ListGroupTitle: View {
    let title: String
    var detail: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased())
                .font(.app(10, .bold))
                .tracking(0.8)
                .foregroundStyle(.inkTertiary)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                Text(detail.keepingLastWordsTogether)
                    .font(.app(11))
                    .foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20).padding(.top, 12).padding(.bottom, 6)
        .accessibilityElement(children: .combine)
    }
}

/// Always shown above the list: what removing a backup can cost.
private struct BackupWarning: View {
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TablerIcon("exclamationmark.triangle.fill")
                .font(.app(16))
                .foregroundStyle(Color.warning)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("A backup may be the only copy of that device’s data")
                    .font(.app(13, .semibold))
                Text(String(localized: "Photos, messages and settings that aren’t in iCloud live only here. An encrypted backup can’t be restored without its password, so make sure you have a newer backup before removing one.").keepingLastWordsTogether)
                    .font(.app(12))
                    .foregroundStyle(.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.white.opacity(0.6), in: .rect(cornerRadius: 14, style: .continuous))
        .background(Color.warning.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.warning.opacity(0.35)))
        .accessibilityElement(children: .combine)
    }
}

private struct BackupRow: View {
    let backup: DeviceBackup
    /// "Latest for this device" or "Only backup of this device"; nil for an older or damaged backup.
    var standing: DeviceBackup.Standing? = nil
    /// Why it can't be selected now.
    var held: String? = nil
    let isOn: Bool
    let theme: ModuleTheme
    let toggle: () -> Void
    let reveal: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 14) {
            SelectionCheck(state: isOn ? .on : .off, tint: theme.accent, action: toggle)
                .disabled(held != nil && !isOn)
                .opacity(held == nil || isOn ? 1 : 0.35)
            GlossyIcon(symbol: backup.symbol, theme: theme, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(verbatim: backup.name).font(.app(14, .semibold)).lineLimit(1).help(backup.name)
                    if let standing {
                        Self.tag(standing == .latest ? String(localized: "Latest for this device") : String(localized: "Only backup of this device"),
                                 symbol: "checkmark.seal.fill")
                    }
                    if backup.details.isEncrypted == true {
                        Self.tag(String(localized: "Encrypted"), symbol: "lock.fill")
                    }
                }
                HStack(spacing: 6) {
                    if let held { NoteBadge(text: held) }
                    Text(verbatim: [backup.model, backup.system].compactMap { $0 }.joined(separator: " · "))
                        .font(.app(12)).foregroundStyle(.inkSecondary).lineLimit(1)
                }
                Text(verbatim: Self.backedUp(backup))
                    .font(.app(11)).foregroundStyle(.inkTertiary).lineLimit(1)
                if backup.isDamaged {
                    Text(verbatim: backup.problems.map(\.description).joined(separator: " · "))
                        .font(.app(11, .medium)).foregroundStyle(Color.warningText)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Button("Show in Finder", action: reveal)
                .buttonStyle(PillButtonStyle())
                .opacity(isHovering ? 1 : 0)
                .accessibilityHidden(!isHovering)
            SizeText(bytes: backup.size)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(RowHighlight(isSelected: isOn, isHovering: isHovering))
        .padding(.horizontal, 6)
        .contentShape(.rect)
        .onTapGesture { if held == nil || isOn { toggle() } }
        .onHover { hovering in withAnimation(.easeOut(duration: 0.15)) { isHovering = hovering } }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isOn ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(named: Text("Show in Finder"), reveal)
    }

    /// A capsule beside the device name.
    static func tag(_ text: String, symbol: String) -> some View {
        Label(text, tabler: symbol)
            .font(.app(10, .semibold))
            .foregroundStyle(.inkSecondary)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Color.brand.opacity(0.12), in: .capsule)
    }

    static func backedUp(_ backup: DeviceBackup) -> String {
        guard let date = backup.details.lastBackup else { return String(localized: "Backup date unknown") }
        return String(localized: "Backed up \(ListDate.string(date))")
    }
}

/// Shown instead of the list when macOS doesn't let DonDep read the backups folder.
/// The round Scan below it tries again once access is on.
private struct FullDiskAccessNotice: View {
    private let theme = Module.largeFiles.theme

    var body: some View {
        VStack(spacing: 18) {
            GlossyIcon(symbol: "lock.shield.fill", theme: theme, size: 72)
            Text("Full Disk Access is needed").font(.app(24, .bold))
            Text("macOS keeps iPhone and iPad backups in a protected folder. Turn on CLMM in System Settings › Privacy & Security › Full Disk Access, then scan again.")
                .font(.app(14))
                .foregroundStyle(.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Full Disk Access Settings") { NSWorkspace.shared.open(DeviceBackupsModel.fullDiskAccessSettings) }
                .buttonStyle(PillButtonStyle(tint: theme.accent))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension DeviceBackupsPane {
    /// The main button of iOS Backups; `confirm` asks before moving anything.
    static func footer(_ model: DeviceBackupsModel, activity: ActivityModel, confirm: @escaping () -> Void) -> ActionFooter {
        let module = Module.largeFiles
        switch model.phase {
        case .intro:
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .scanning:
            return ActionFooter(title: String(localized: "Scanning"), theme: module.theme, progress: .indeterminate, isEnabled: false) {}
        case .results where model.needsFullDiskAccess:
            // Nothing to remove until CLMM can read the folder.
            return ActionFooter(title: String(localized: "Scan"), theme: module.theme) { Task { await model.scan() } }
        case .results:
            let selected = model.selectedBackup
            return ActionFooter(title: String(localized: "Remove"), theme: module.theme,
                                caption: selected.map { "\($0.name) · \(ByteFormat.string($0.size))" }
                                    ?? (model.backups.isEmpty ? nil : String(localized: "Select a backup to remove")),
                                message: activity.message(for: model.lastSession) ?? model.lastMessage,
                                isEnabled: selected != nil,
                                reviewExpired: model.isReviewExpired ? { Task { await model.scan() } } : nil) {
                if model.reviewIsCurrent() { confirm() }
            }
        case .done:
            return ActionFooter(title: String(localized: "Done"), theme: module.theme, details: model.lastFailures) {
                withAnimation(.screen) { model.dismissCompletion() }
            }
        }
    }
}

extension DeviceBackupsModel {
    var phase: SectionPhase { isScanning ? .scanning : lastRemoved != nil ? .done : hasScanned ? .results : .intro }
}
