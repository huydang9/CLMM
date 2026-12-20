import AppKit
import SwiftUI

/// A glass strip asking for Full Disk Access, shown above a module's content while it is missing. "Not now" hides it
/// everywhere until DonDep quits.
struct FullDiskAccessBanner: View {
    let theme: ModuleTheme
    private var access = FullDiskAccess.shared
    @State private var isExplaining = false

    init(theme: ModuleTheme) {
        self.theme = theme
    }

    var body: some View {
        ZStack {
            if access.showsBanner {
                HStack(spacing: 14) {
                    GlossyIcon(symbol: "lock.shield.fill", theme: theme, size: 34)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Give CLMM Full Disk Access to find more")
                            .font(.app(14, .semibold))
                            .lineLimit(1)
                        Text("macOS hides some caches and app files until you allow it.")
                            .font(.app(12))
                            .foregroundStyle(.inkSecondary)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 14) {
                        Button("How?") { isExplaining = true }
                            .buttonStyle(.plain)
                            .font(.app(13, .medium))
                            .foregroundStyle(.inkSecondary)
                        Button("Open Settings") {
                            access.openSystemSettings()
                            isExplaining = true
                        }
                        .buttonStyle(PillButtonStyle(tint: theme.accent))
                        Button("Not now") {
                            withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { access.isDismissed = true }
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                    // The buttons keep their labels on one line; the text gives way first.
                    .lineLimit(1)
                    .fixedSize()
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 10)
                .padding(.horizontal, 14)
                .background {
                    RadialGradient(colors: [theme.accent.opacity(0.22), .clear], center: .leading, startRadius: 0, endRadius: 320)
                }
                .glassPanel(cornerRadius: 16)
                .padding(.bottom, 14)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: access.showsBanner)
        .sheet(isPresented: $isExplaining) {
            FullDiskAccessSheet(theme: theme)
        }
    }
}

/// What Full Disk Access is for and how to turn it on. Notices when it has been turned on.
struct FullDiskAccessSheet: View {
    let theme: ModuleTheme
    private var access = FullDiskAccess.shared
    @Environment(\.dismiss) private var dismiss

    init(theme: ModuleTheme) {
        self.theme = theme
    }

    var body: some View {
        let granted = access.status == .granted
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                GlossyIcon(symbol: granted ? "checkmark.shield.fill" : "lock.shield.fill", theme: theme, size: 44)
                VStack(alignment: .leading, spacing: 4) {
                    Text(granted ? "Full Disk Access is on" : "Allow Full Disk Access")
                        .font(.app(20, .semibold))
                        .contentTransition(.opacity)
                    Text("CLMM only looks at files to measure them, and still asks before removing anything.")
                        .font(.app(12))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            VStack(alignment: .leading, spacing: 12) {
                step(1, "Click Open Settings. System Settings opens at Privacy & Security › Full Disk Access.")
                step(2, "Turn on CLMM. If it isn’t in the list, drag CLMM.app into it, or click + and choose it.")
                step(3, "Come back to CLMM. If macOS offers to quit and reopen it, choose Quit & Reopen.")
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassPanel(cornerRadius: 14)
            .opacity(granted ? 0.5 : 1)

            HStack(spacing: 10) {
                if granted {
                    Label("CLMM can now scan everything it needs.", tabler: "checkmark.circle.fill")
                        .font(.app(12, .semibold))
                        .foregroundStyle(theme.accent)
                        .transition(.opacity)
                } else {
                    Button("Show CLMM in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL]) }
                        .buttonStyle(PillButtonStyle())
                        .help("Drag CLMM from this Finder window into the Full Disk Access list.")
                }
                Spacer()
                if granted {
                    Button("Done") { dismiss() }
                        .buttonStyle(PillButtonStyle(tint: theme.accent))
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Not now") {
                        access.isDismissed = true
                        dismiss()
                    }
                    .buttonStyle(PillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    Button("Open Settings") { access.openSystemSettings() }
                        .buttonStyle(PillButtonStyle(tint: theme.accent))
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(24)
        .frame(width: 500)
        .background {
            LinearGradient(colors: [theme.top, theme.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)
                .ignoresSafeArea()
        }
        .foregroundStyle(Color.ink)
        .font(.app(13))
        .preferredColorScheme(.light)
        .animation(.easeOut(duration: 0.25), value: granted)
        // Granting it in System Settings and coming back is caught by FullDiskAccess on activation; this covers a sheet
        // left open in a window that never lost focus.
        .onAppear { access.refresh() }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: "\(number)")
                .font(.app(12, .bold))
                .frame(width: 22, height: 22)
                .foregroundStyle(.white)
                .background(Circle().fill(LinearGradient.brand))
            Text(text)
                .font(.app(13))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
