import Foundation

/// What an installed bundle is: an app, or a plug-in or pane in ~/Library that is uninstalled the same way, with its own
/// support files found by its exact bundle ID.
enum BundleKind: String, CaseIterable, Sendable {
    case app, preferencePane, audioUnit, vst, vst3, audioDriver, internetPlugin, quickLook, screenSaver, spotlight

    /// Where each kind of plug-in lives, relative to the home folder, with the extensions its bundles have (lowercased).
    static let pluginFolders: [(folder: String, extensions: Set<String>, kind: BundleKind)] = [
        ("Library/PreferencePanes", ["prefpane"], .preferencePane),
        ("Library/Audio/Plug-Ins/Components", ["component"], .audioUnit),
        ("Library/Audio/Plug-Ins/VST", ["vst"], .vst),
        ("Library/Audio/Plug-Ins/VST3", ["vst3"], .vst3),
        ("Library/Audio/Plug-Ins/HAL", ["driver", "plugin"], .audioDriver),
        ("Library/Internet Plug-Ins", ["plugin", "webplugin"], .internetPlugin),
        ("Library/QuickLook", ["qlgenerator"], .quickLook),
        ("Library/Screen Savers", ["saver"], .screenSaver),
        ("Library/Spotlight", ["mdimporter"], .spotlight),
    ]

    var isPlugin: Bool { self != .app }

    var title: String {
        switch self {
        case .app: String(localized: "Application")
        case .preferencePane: String(localized: "Preference Pane")
        case .audioUnit: String(localized: "Audio Unit")
        case .vst: String(localized: "VST Plug-in")
        case .vst3: String(localized: "VST3 Plug-in")
        case .audioDriver: String(localized: "Audio Driver")
        case .internetPlugin: String(localized: "Internet Plug-in")
        case .quickLook: String(localized: "Quick Look Plug-in")
        case .screenSaver: String(localized: "Screen Saver")
        case .spotlight: String(localized: "Spotlight Importer")
        }
    }

    /// The plug-in folder (canonical, in `home`) that holds `path` directly with the right extension, if any: the only
    /// place a plug-in may be uninstalled from.
    static func pluginFolder(holding path: String, home: String) -> String? {
        let parent = (path as NSString).deletingLastPathComponent, ext = (path as NSString).pathExtension.lowercased()
        return pluginFolders.first { parent == home + "/" + $0.folder && $0.extensions.contains(ext) }.map { home + "/" + $0.folder }
    }
}

extension AppCatalog {
    /// Third-party bundles directly in the plug-in folders of `home`'s Library (no subfolders, no symbolic links), each
    /// with the kind of its folder. Apple's and CLMM's own are left out.
    static func installedPlugins(home: URL = FileFacts.userHome) -> [InstalledApp] {
        BundleKind.pluginFolders.flatMap { folder, extensions, kind in
            FileSize.children(of: home.appending(path: folder)).filter { extensions.contains($0.pathExtension.lowercased()) }
                .compactMap { makeApp(at: $0, kind: kind) }
        }
    }

    /// Apps and plug-ins together, sorted by name, a bundle ID shared between any of them marked on each.
    static func installedBundles(in directories: [URL] = defaultDirectories, home: URL = FileFacts.userHome) -> [InstalledApp] {
        sortedMarkingDuplicates(listApps(in: directories) + installedPlugins(home: home))
    }
}
