import SwiftUI

/// System / English / Tiếng Việt. The choice applies after a restart, offered right below it.
/// Shown in the menu bar window and in Settings, which has its own heading and so hides the label.
struct LanguagePicker: View {
    var tint: Color = ModuleTheme.smartScan.accent
    var showsLabel = true
    /// For the menu bar window, where language is a setting, not the point; always shows the label.
    var isCompact = false
    @State private var choice = AppLanguage.saved

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // The app's pill picker in both places: the system pop-up menu drew its title in the dark system
            // appearance's white, invisible on the light menu bar window.
            if showsLabel || isCompact {
                Label("Language", tabler: "globe").font(.app(12, .medium))
            }
            ChipPicker(options: AppLanguage.allCases, selection: $choice, title: \.title, tint: tint)
            if choice != AppLanguage.atLaunch {
                HStack(spacing: 8) {
                    Text("CLMM needs to restart to change the language.")
                        .font(.app(11))
                        .foregroundStyle(.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if AppLanguage.canRelaunch {
                        Button("Restart Now") { AppLanguage.relaunch() }
                            .buttonStyle(PillButtonStyle(tint: tint))
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.2), value: choice)
        .onChange(of: choice) { _, new in new.save() }
    }
}
