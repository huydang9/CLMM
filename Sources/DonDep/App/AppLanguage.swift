import AppKit

/// DonDep's display language: Vietnamese until someone picks another. `system` follows macOS; the others override it
/// with the `AppleLanguages` default in DonDep's own preferences (never the system-wide list), which takes effect the
/// next time DonDep starts.
enum AppLanguage: String, CaseIterable, Identifiable {
    case vietnamese = "vi", english = "en", system

    var id: Self { self }

    /// Each language is named in itself, so it can be found whatever the current language is.
    var title: String {
        switch self {
        case .system: String(localized: "System")
        case .english: "English"
        case .vietnamese: "Tiếng Việt"
        }
    }

    private static let key = "AppleLanguages"
    /// Set once a language has been picked, so choosing "System" is remembered rather than read as "not chosen yet".
    private static let choiceKey = "DonDepLanguageChoice"
    static let `default`: AppLanguage = .vietnamese

    /// Called first thing at launch, before any text is looked up: with no choice made yet, DonDep starts in
    /// Vietnamese whatever the Mac's language.
    static func applyDefaultIfUnchosen() {
        let defaults = UserDefaults.standard
        guard defaults.string(forKey: choiceKey) == nil, savedLanguages == nil else { return }
        defaults.set([Self.default.rawValue], forKey: key)
    }

    private static var savedLanguages: [String]? {
        Bundle.main.bundleIdentifier.flatMap(UserDefaults.standard.persistentDomain(forName:))?[key] as? [String]
    }

    /// The choice saved in DonDep's preferences.
    static var saved: AppLanguage {
        guard let first = savedLanguages?.first else {
            return UserDefaults.standard.string(forKey: choiceKey) == nil ? Self.default : .system
        }
        return allCases.first { $0 != .system && first.hasPrefix($0.rawValue) } ?? .system
    }

    /// The choice this run of DonDep started with.
    static let atLaunch = saved

    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.choiceKey)
        if self == .system {
            UserDefaults.standard.removeObject(forKey: Self.key)
        } else {
            UserDefaults.standard.set([rawValue], forKey: Self.key)
        }
    }

    /// Only a packaged app can be opened again; `swift run` builds can't.
    static var canRelaunch: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    /// Quits, and opens DonDep again once this copy has fully exited.
    @MainActor static func relaunch() {
        guard canRelaunch else { return }
        let reopen = Process()
        reopen.executableURL = URL(filePath: "/bin/sh")
        reopen.arguments = ["-c", "while kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null; do sleep 0.2; done; /usr/bin/open \"$0\"",
                            Bundle.main.bundleURL.path(percentEncoded: false)]
        do {
            try reopen.run()
            NSApp.terminate(nil)
        } catch {
            NSSound.beep()
        }
    }
}
