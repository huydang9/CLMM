import Foundation
import UniformTypeIdentifiers

/// What a group of duplicates holds, for the Kind filter, from the type its file extension names (UTType conformance,
/// with a few common extensions macOS may not know without the app that makes them).
enum DuplicateKind: String, CaseIterable, Identifiable, Sendable {
    case pictures, videos, audio, documents, archives, installers, other

    var id: Self { self }

    var title: String {
        switch self {
        case .pictures: String(localized: "Pictures")
        case .videos: String(localized: "Videos")
        case .audio: String(localized: "Audio")
        case .documents: String(localized: "Documents")
        case .archives: String(localized: "Archives")
        case .installers: String(localized: "Disk Images & Apps")
        case .other: String(localized: "Other")
        }
    }

    var symbol: String {
        switch self {
        case .pictures: "photo"
        case .videos: "film"
        case .audio: "music.note"
        case .documents: "doc.text"
        case .archives: "archivebox"
        case .installers: "opticaldiscdrive"
        case .other: "doc"
        }
    }

    /// Disk images, installers and apps, checked before archives: a `.pkg` or `.xip` is an archive to UTType too.
    private static let installerExtensions: Set<String> = ["dmg", "iso", "img", "sparseimage", "toast", "pkg", "mpkg", "app", "ipa",
                                                           "xip", "exe", "msi", "apk"]
    private static let archiveExtensions: Set<String> = ["zip", "7z", "rar", "tar", "tgz", "gz", "bz2", "xz", "zst", "lz4", "lzma", "cab", "sit", "sitx"]
    private static let documentExtensions: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key", "odt",
                                                          "ods", "odp", "rtf", "txt", "csv", "epub", "md"]

    /// Raw data that UTType files under an old type (`.bin` is MacBinary to it, an archive).
    private static let dataExtensions: Set<String> = ["bin", "dat", "raw"]

    static func of(_ url: URL) -> DuplicateKind { of(extension: url.pathExtension) }

    static func of(extension rawExtension: String) -> DuplicateKind {
        let ext = rawExtension.lowercased()
        guard !ext.isEmpty, !dataExtensions.contains(ext) else { return .other }
        if installerExtensions.contains(ext) { return .installers }
        if archiveExtensions.contains(ext) { return .archives }
        if documentExtensions.contains(ext) { return .documents }
        guard let type = UTType(filenameExtension: ext), !type.isDynamic else { return .other }
        if type.conforms(to: .diskImage) || type.conforms(to: .application) { return .installers }
        if type.conforms(to: .image) { return .pictures }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .videos }
        if type.conforms(to: .audio) { return .audio }
        if type.conforms(to: .archive) { return .archives }
        if [.pdf, .text, .presentation, .spreadsheet, .epub, .compositeContent].contains(where: type.conforms(to:)) { return .documents }
        return .other
    }

    /// The kind of a group: that of its first copy with a known kind (copies may have been renamed), else Other.
    static func of(_ files: [DuplicateFile]) -> DuplicateKind {
        files.lazy.map { of($0.url) }.first { $0 != .other } ?? .other
    }
}

/// Developer and system files that are never offered as duplicates: in a copied project, an app's resources or a
/// package's internals, two identical files are part of what they belong to, and removing one breaks it. The walk
/// doesn't compare files with these extensions, and doesn't enter folders with these extensions or names.
enum DeveloperFiles {
    /// Source code, scripts, build products and libraries, project and configuration files, app resources, databases an
    /// app keeps open, certificates and keys, and downloads still in progress.
    static let fileExtensions: Set<String> = [
        // C, C++, Objective-C, Swift, Metal
        "c", "h", "m", "mm", "cc", "cpp", "cxx", "c++", "hh", "hpp", "hxx", "h++", "inl", "pch", "modulemap", "swift", "metal",
        // Other languages and scripts
        "java", "kt", "kts", "class", "jar", "scala", "sc", "groovy", "gradle", "py", "pyc", "pyo", "pyd", "pyi", "pth", "rb", "erb",
        "gemspec", "php", "go", "rs", "cs", "csx", "cshtml", "fs", "vb", "dart", "lua", "pl", "pm", "ex", "exs", "erl", "hrl", "hs",
        "ml", "clj", "zig", "nim", "asm", "s", "sh", "bash", "zsh", "fish", "ps1", "bat", "cmd", "applescript", "sql",
        // Web
        "js", "mjs", "cjs", "jsx", "ts", "mts", "cts", "tsx", "vue", "svelte", "coffee", "css", "scss", "sass", "less", "html", "htm",
        "wasm",
        // Build products and libraries
        "o", "a", "so", "dylib", "tbd", "dll", "lib", "ocx", "pdb", "bc", "ll", "swiftmodule", "swiftdoc", "swiftinterface",
        "swiftsourceinfo", "pcm", "dia", "hmap", "d", "dex", "node", "whl", "egg",
        // Project, package and configuration files
        "json", "jsonc", "json5", "plist", "yml", "yaml", "toml", "ini", "cfg", "conf", "properties", "xcconfig", "entitlements",
        "pbxproj", "xcscheme", "xcsettings", "xcuserstate", "xcworkspacedata", "resolved", "lock", "lockb", "xsd", "xsl", "xslt",
        // App resources: strings, interfaces and compiled asset catalogs
        "strings", "stringsdict", "xcstrings", "xib", "nib", "storyboard", "car", "mom", "omo",
        // Game engines
        "asset", "prefab", "unity", "meta",
        // Databases apps keep open
        "db", "db-wal", "db-shm", "sqlite", "sqlite3", "sqlite-wal", "sqlite-shm", "realm",
        // Certificates, keys and provisioning profiles
        "cer", "crt", "pem", "p12", "keychain", "keychain-db", "mobileprovision", "provisionprofile",
        // Downloads in progress and temporary files
        "crdownload", "download", "part", "partial", "tmp", "swp",
    ]

    /// Folders whose contents belong together: bundles of code and resources, Xcode projects and their asset catalogs,
    /// localizations, and disk images stored as bands (`.sparsebundle`).
    static let folderExtensions: Set<String> = [
        "lproj", "xcassets", "framework", "xcframework", "bundle", "dsym", "sparsebundle", "xcodeproj", "xcworkspace", "xcarchive",
        "xcdatamodeld", "xcdatamodel", "momd", "storyboardc", "playground", "swiftpm", "docc", "doccarchive", "appex", "plugin", "kext",
        "xpc", "app",
    ]

    /// Build output and installed packages of a project (besides `DuplicateFinder.dependencyFolderNames`).
    static let folderNames: Set<String> = ["deriveddata", "__pycache__", "site-packages", "dist-packages"]

    static func skipsFile(named name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return !ext.isEmpty && fileExtensions.contains(ext)
    }

    static func skipsFolder(named name: String) -> Bool {
        let lowered = name.lowercased()
        if folderNames.contains(lowered) { return true }
        let ext = (lowered as NSString).pathExtension
        return !ext.isEmpty && folderExtensions.contains(ext)
    }
}
