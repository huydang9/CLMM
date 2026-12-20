import Foundation
import Security

struct InstalledApp: Identifiable, Hashable, Sendable {
    let url: URL
    let name: String
    let bundleID: String?
    let version: String?
    /// Another installed copy has the same bundle ID, so support files cannot be attributed to this one.
    var hasDuplicateBundleID = false
    /// `CFBundleName`, when it differs from `name`; folders named after a verified app are matched on either.
    var bundleName: String? = nil
    /// `CFBundleExecutable`: the process name its crash reports are filed under.
    var executable: String? = nil
    /// An app, or a plug-in or pane in ~/Library (`BundleKind`).
    var kind: BundleKind = .app

    var id: URL { url }
}

enum AppCatalog {
    static let defaultDirectories = [
        URL(filePath: "/Applications"),
        FileFacts.userHome.appending(path: "Applications"),
    ]

    /// Third-party apps in the given folders and one level of subfolders. Apple apps and DonDep itself are left out.
    static func installedApps(in directories: [URL] = defaultDirectories) -> [InstalledApp] {
        sortedMarkingDuplicates(listApps(in: directories))
    }

    static func listApps(in directories: [URL]) -> [InstalledApp] {
        var apps: [InstalledApp] = []
        for directory in directories {
            for url in FileSize.children(of: directory) {
                if url.pathExtension == "app" {
                    if let app = makeApp(at: url) { apps.append(app) }
                } else if FileSize.isDirectory(url), Fingerprint(url: url)?.isSymlink == false {
                    apps += FileSize.children(of: url).filter { $0.pathExtension == "app" }.compactMap { makeApp(at: $0) }
                }
            }
        }
        return apps
    }

    /// By name, each bundle whose ID another one also has marked, so neither claims the support files.
    static func sortedMarkingDuplicates(_ list: [InstalledApp]) -> [InstalledApp] {
        var apps = list
        var counts: [String: Int] = [:]
        for id in apps.compactMap({ $0.bundleID?.lowercased() }) { counts[id, default: 0] += 1 }
        for index in apps.indices {
            if let id = apps[index].bundleID?.lowercased(), counts[id, default: 0] > 1 { apps[index].hasDuplicateBundleID = true }
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func makeApp(at url: URL, kind: BundleKind = .app) -> InstalledApp? {
        guard let facts = Fingerprint(url: url), facts.isDirectory, !facts.isSymlink else { return nil }
        let bundle = Bundle(url: url)
        let bundleID = bundle?.bundleIdentifier
        if let bundleID, bundleID.hasPrefix("com.apple.") || bundleID == Bundle.main.bundleIdentifier { return nil }

        let info = bundle?.infoDictionary ?? [:]
        let name = (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String)
            ?? url.deletingPathExtension().lastPathComponent
        let bundleName = (info["CFBundleName"] as? String).flatMap { $0 == name ? nil : $0 }
        return InstalledApp(url: url, name: name, bundleID: bundleID, version: info["CFBundleShortVersionString"] as? String,
                            bundleName: bundleName, executable: info["CFBundleExecutable"] as? String, kind: kind)
    }
}

/// Who signed an app, read from its code signature with the Security framework (read-only). A valid signature whose identifier is the app's bundle ID shows the support files named after that ID
/// belong to this app.
struct CodeSignature: Hashable, Sendable {
    enum Kind: String, Sendable {
        case apple, appStore, developerID
        /// A certificate that is none of the above, such as a development or self-signed one.
        case otherCertificate
        case adHoc, unsigned
    }

    /// How far the signature backs the app's bundle ID, which decides whether its support files start selected.
    enum Trust: Sendable {
        /// Apple, App Store or Developer ID, valid, and signed for this bundle ID.
        case verified
        /// Unsigned, ad-hoc or an unknown certificate: nothing confirms who made it, but nothing contradicts it either.
        case unverified
        /// The signature is broken, or it was made for another identifier.
        case mismatched
    }

    var kind: Kind
    /// `SecStaticCodeCheckValidity` passed for the code directory, the Info.plist it seals and the main executable.
    var isValid: Bool
    /// The signing identifier (`kSecCodeInfoIdentifier`).
    var identifier: String? = nil
    var teamID: String? = nil
    /// From the signing certificate's common name, e.g. "Developer ID Application: Name (TEAMID)" gives "Name".
    var developerName: String? = nil
    /// The signing identifier is exactly the Info.plist `CFBundleIdentifier`.
    var matchesBundleID = false

    var trust: Trust {
        if kind == .unsigned { return .unverified }
        guard isValid, kind == .adHoc || matchesBundleID else { return .mismatched }
        // Ad-hoc identifiers are often just the executable name, so a different one proves nothing either way.
        return [.apple, .appStore, .developerID].contains(kind) ? .verified : .unverified
    }

    /// Short label for the app list.
    var title: String {
        if trust == .mismatched { return String(localized: "Signature doesn't match") }
        // Apple, App Store and Developer ID are names and stay as they are.
        switch kind {
        case .apple: return "Apple"
        case .appStore: return developerName ?? "App Store"
        case .developerID: return developerName ?? teamID ?? "Developer ID"
        case .otherCertificate: return String(localized: "Unidentified developer")
        case .adHoc: return String(localized: "Ad-hoc signed")
        case .unsigned: return String(localized: "Unsigned")
        }
    }

    /// Tooltip explaining what was checked. Whole sentences, so each language can word them its own way.
    var explanation: String {
        switch trust {
        case .mismatched where !isValid:
            return String(localized: "The code signature is broken, or the app was changed after it was signed. Its support files start unselected, so check them before removing.")
        case .mismatched:
            let signed = identifier ?? String(localized: "unknown")
            return String(localized: "Signed as “\(signed)”, which isn't the app's bundle ID. Its support files start unselected, so check them before removing.")
        case .verified:
            let signer: String = switch (kind, teamID) {
            case (.apple, _): String(localized: "Signed by Apple.")
            case (.appStore, let team?): String(localized: "Signed by the Mac App Store (team \(team)).")
            case (.appStore, nil): String(localized: "Signed by the Mac App Store.")
            case (_, let team?): String(localized: "Signed with the Developer ID of \(developerName ?? String(localized: "a registered developer")) (team \(team)).")
            case (_, nil): String(localized: "Signed with the Developer ID of \(developerName ?? String(localized: "a registered developer")).")
            }
            return signer + " " + String(localized: "The signature is valid and was made for this bundle ID, so its support files can be matched safely.")
        case .unverified:
            let reason: String = switch (kind, teamID) {
            case (.adHoc, _): String(localized: "This app is ad-hoc signed, without a developer certificate, so nothing confirms who made it.")
            case (.unsigned, _): String(localized: "This app has no code signature, so nothing confirms who made it.")
            case (_, let team?): String(localized: "This app is signed with a certificate that isn't Developer ID or App Store (team \(team)), so nothing confirms who made it.")
            case (_, nil): String(localized: "This app is signed with a certificate that isn't Developer ID or App Store, so nothing confirms who made it.")
            }
            return reason + " " + String(localized: "Support files are matched by bundle ID only.")
        }
    }

    /// Changes when the bundle is replaced or its Info.plist, executable or signature is rewritten, so a cached
    /// result is reused only for the same build.
    struct Stamp: Hashable, Sendable {
        let parts: [Int64]

        init?(bundle: URL) {
            guard let root = Fingerprint(url: bundle) else { return nil }
            let inside = ["Contents", "Contents/Info.plist", "Contents/MacOS", "Contents/_CodeSignature"]
                .map { Fingerprint(url: bundle.appending(path: $0)) }
            parts = ([root] + inside).flatMap { [Int64(bitPattern: $0?.inode ?? 0), $0?.modifiedNanos ?? 0, $0?.size ?? 0] }
        }
    }

    struct Checked: Sendable {
        let stamp: Stamp?
        let signature: CodeSignature
    }

    /// Reuses `cached` while the bundle's stamp is unchanged, otherwise checks it again.
    static func check(_ app: InstalledApp, cached: Checked? = nil) -> Checked {
        let stamp = Stamp(bundle: app.url)
        if let cached, let stamp, cached.stamp == stamp { return cached }
        return Checked(stamp: stamp, signature: check(app.url, bundleID: app.bundleID))
    }

    /// Checks apps `limit` at a time, passing each result to `found` as it arrives.
    static func checkAll(_ apps: [InstalledApp], cached: [URL: Checked], limit: Int = 4,
                         found: @escaping @Sendable (URL, Checked) async -> Void) async {
        await withTaskGroup(of: (URL, Checked).self) { group in
            var pending = apps[...]
            func next() {
                guard let app = pending.popFirst() else { return }
                let previous = cached[app.url]
                group.addTask { (app.url, check(app, cached: previous)) }
            }
            for _ in 0 ..< limit { next() }
            for await (url, result) in group {
                await found(url, result)
                next()
            }
        }
    }

    /// Resource seals are skipped (`kSecCSDoNotValidateResources`): they cover images and other files rather than who
    /// made the app, and hashing them took up to seconds per app. The code directory, the Info.plist it seals (so the
    /// bundle ID) and the main executable are still checked: about 100 ms per app instead of 200 ms to many seconds.
    static func check(_ bundle: URL, bundleID: String?) -> CodeSignature {
        var created: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &created) == errSecSuccess, let code = created else {
            return CodeSignature(kind: .unsigned, isValid: false)
        }
        let status = SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), nil)
        if status == errSecCSUnsigned { return CodeSignature(kind: .unsigned, isValid: false) }

        var information: CFDictionary?
        _ = SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &information)
        let info = information as? [String: Any] ?? [:]
        let identifier = info[kSecCodeInfoIdentifier as String] as? String
        let teamID = (info[kSecCodeInfoTeamIdentifier as String] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0

        let kind: Kind
        if flags & SecCodeSignatureFlags.adhoc.rawValue != 0 {
            kind = .adHoc
        } else if status == errSecSuccess, let match = anchors.first(where: { satisfies(code, $0.requirement) }) {
            kind = match.kind
        } else {
            kind = .otherCertificate
        }

        var developerName: String?
        if let leaf = (info[kSecCodeInfoCertificates as String] as? [SecCertificate])?.first {
            var commonName: CFString?
            if SecCertificateCopyCommonName(leaf, &commonName) == errSecSuccess, let commonName {
                developerName = Self.developerName(fromCommonName: commonName as String, teamID: teamID)
            }
        }

        let matches = identifier != nil && bundleID != nil && identifier!.utf8.elementsEqual(bundleID!.utf8)
        return CodeSignature(kind: kind, isValid: status == errSecSuccess, identifier: identifier, teamID: teamID,
                             developerName: kind == .apple ? "Apple" : developerName, matchesBundleID: matches)
    }

    /// Apple's published requirements for each kind of certificate, so a self-signed "Developer ID" is not taken for one.
    private static let anchors: [(kind: Kind, requirement: String)] = [
        (.apple, "anchor apple"),
        (.appStore, "anchor apple generic and certificate leaf[field.1.2.840.113635.100.6.1.9]"),
        (.developerID, "anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13]"),
    ]

    /// The signature was already validated, so only the requirement is evaluated here (well under a millisecond).
    private static func satisfies(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess, let requirement else { return false }
        return SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), requirement) == errSecSuccess
    }

    /// "Developer ID Application: Name (TEAMID)" gives "Name"; names without a team suffix, like the App Store's
    /// "Apple Mac OS Application Signing", give nil.
    static func developerName(fromCommonName commonName: String, teamID: String?) -> String? {
        guard let teamID, let colon = commonName.range(of: ": "), commonName.hasSuffix(" (\(teamID))") else { return nil }
        let name = commonName[colon.upperBound...].dropLast(teamID.count + 3).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }
}

/// Whether an app's support files start selected, from its code signature.
enum LeftoverReview {
    static var mismatchNote: String { String(localized: "Signature doesn't match") }

    /// `signature` is nil when it was not checked, which keeps the plain bundle-ID behaviour.
    static func preselection(for signature: CodeSignature?) -> (selected: Bool, note: String?) {
        guard let signature else { return (true, nil) }
        switch signature.trust {
        case .verified: return (true, nil)
        case .mismatched: return (false, mismatchNote)
        case .unverified: return (true, signature.kind == .unsigned ? String(localized: "Unsigned app") : signature.title)
        }
    }
}

/// Reads what a bundle's signature claims, without validating it (that is `CodeSignature`'s job).
enum Entitlements {
    static let applicationGroupsKey = "com.apple.security.application-groups"

    /// The bundle's signed entitlements, or nil when it is unsigned or has none.
    static func read(_ bundle: URL) -> [String: Any]? {
        var created: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle as CFURL, [], &created) == errSecSuccess, let code = created else { return nil }
        var information: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation | kSecCSRequirementInformation)
        guard SecCodeCopySigningInformation(code, flags, &information) == errSecSuccess else { return nil }
        return (information as? [String: Any])?[kSecCodeInfoEntitlementsDict as String] as? [String: Any]
    }

    /// The app groups a bundle's signature names (`com.apple.security.application-groups`).
    @Sendable static func applicationGroups(of bundle: URL) -> [String] {
        read(bundle)?[applicationGroupsKey] as? [String] ?? []
    }
}

/// The exact names, besides its bundle ID, under which macOS keeps an app's data: the bundle IDs of the extensions and
/// helpers inside it (each sandboxed one gets its own container) and the app groups their signatures name.
struct AppIdentifiers: Sendable, Equatable {
    var embeddedIDs: [String] = []
    var groups: [String] = []
}

/// Finds an app's support files by exact paths: bundle-identifier templates in the Library folders, the sandbox containers
/// of the app and of the extensions inside it, the group containers their signatures name, the crash reports of its
/// process, and the items named after its bundle ID in your temporary and cache folders (`AppTraces`). No company or
/// substring matching, so another app's files are never claimed. Folders named exactly after the app are offered only
/// when its signature is verified, and never start selected.
struct LeftoverFinder: Sendable {
    struct Template: Sendable {
        let folder: String
        let suffix: String
        let expectsDirectory: Bool
    }

    static let templates = [
        Template(folder: "Caches", suffix: "", expectsDirectory: true),
        Template(folder: "Logs", suffix: "", expectsDirectory: true),
        Template(folder: "Application Support", suffix: "", expectsDirectory: true),
        Template(folder: "Preferences", suffix: ".plist", expectsDirectory: false),
        Template(folder: "Saved Application State", suffix: ".savedState", expectsDirectory: true),
        Template(folder: "HTTPStorages", suffix: "", expectsDirectory: true),
        Template(folder: "HTTPStorages", suffix: ".binarycookies", expectsDirectory: false),
        Template(folder: "WebKit", suffix: "", expectsDirectory: true),
        Template(folder: "Cookies", suffix: ".binarycookies", expectsDirectory: false),
        Template(folder: "Containers", suffix: "", expectsDirectory: true),
        Template(folder: "Application Scripts", suffix: "", expectsDirectory: true),
    ]
    /// Where the data of the app's extensions and helpers, and of its app groups, is kept under their exact IDs.
    static let embeddedFolders = ["Containers", "Application Scripts"]
    static let groupFolders = ["Group Containers", "Application Scripts"]
    /// Electron and other cross-platform apps name these after the app instead of its bundle ID.
    static let nameFolders = ["Application Support", "Caches"]
    static let byHostFolder = "Preferences/ByHost"
    static let launchAgentsFolder = "LaunchAgents"

    /// Every folder support files are looked for in, for `RemovalPolicy` (ByHost preferences are inside Preferences).
    static var folders: [String] {
        var seen = Set<String>()
        return (templates.map(\.folder) + groupFolders + [launchAgentsFolder]).filter { seen.insert($0).inserted }
    }

    /// Where extensions and helpers sit inside an app, and the extension of each kind of bundle.
    static let embeddedLocations = [("Contents/PlugIns", "appex"), ("Contents/Library/LoginItems", "app"),
                                    ("Contents/Helpers", "app"), ("Contents/XPCServices", "xpc")]

    /// Names too generic to tie a folder to one app, even when an app is called exactly that.
    static let genericNames: Set<String> = [
        "app", "apps", "application", "applications", "backup", "backups", "cache", "caches", "common", "config", "data",
        "default", "documents", "downloads", "electron", "extensions", "files", "helper", "installer", "launcher", "library",
        "logs", "plugins", "preferences", "settings", "setup", "shared", "storage", "support", "temp", "tmp", "uninstaller",
        "update", "updater", "user", "users",
    ]

    static var nameMatchNote: String { String(localized: "Matched by name") }

    static func sharedNote(_ apps: [String]) -> String {
        let names = ListFormatter.localizedString(byJoining: unique(apps).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        return String(localized: "Shared with \(names)")
    }

    var library: URL = FileFacts.userHome.appending(path: "Library")
    /// Support files on the ignore list, or holding something on it, are not offered.
    var exclusions: Exclusions = .saved
    /// Reads the app groups a bundle's signature names; tests give fixed lists instead.
    var appGroups: @Sendable (URL) -> [String] = Entitlements.applicationGroups(of:)
    /// Your temporary and cache folders; nil means the real ones, but only while `library` is your own.
    var darwinFolders: [URL]? = nil

    private struct Candidate {
        let folder: String
        let name: String
        /// Nil when the item may be a file or a folder (an item in your temporary or cache folder).
        let expectsDirectory: Bool?
        /// Why it starts unselected whatever the signature says.
        var hold: String? = nil
        /// Where `folder` is, when it isn't inside `library`.
        var base: URL? = nil
    }

    private var resolvedDarwinFolders: [URL] {
        if let darwinFolders { return darwinFolders }
        let own = FileFacts.userHome.appending(path: "Library")
        return CleanupPlan.canonicalPath(library) == CleanupPlan.canonicalPath(own) ? AppTraces.darwinFolders : []
    }

    /// Items start selected unless `signature` says the bundle ID can't be trusted (see `LeftoverReview`). Containers
    /// that one of `otherApps` also claims, and folders matched by the app's name, start unselected with a note.
    func leftovers(for app: InstalledApp, signature: CodeSignature? = nil, otherApps: [InstalledApp] = []) -> [JunkItem] {
        guard let bundleID = app.bundleID, Self.isValidBundleID(bundleID), !app.hasDuplicateBundleID,
              !Self.isAppleName(bundleID) else { return [] }

        let (selected, note) = LeftoverReview.preselection(for: signature)
        return FileFacts.withoutMaterializing {
            // The file system ignores case, so each name must also be listed in its folder with exactly this spelling.
            var listings: [String: Set<String>] = [:]
            func listing(_ folder: URL) -> Set<String> {
                let key = CleanupPlan.canonicalPath(folder)
                if let known = listings[key] { return known }
                let names = Set(FileSize.children(of: folder).map(\.lastPathComponent))
                listings[key] = names
                return names
            }
            func listing(_ folder: String) -> Set<String> { listing(library.appending(path: folder)) }

            var candidates = Self.templates.map {
                Candidate(folder: $0.folder, name: bundleID + $0.suffix, expectsDirectory: $0.expectsDirectory)
            }
            candidates += listing(Self.byHostFolder).filter { Self.isByHostPreference($0, of: bundleID) }.sorted()
                .map { Candidate(folder: Self.byHostFolder, name: $0, expectsDirectory: false) }
            candidates += listing(Self.launchAgentsFolder).filter { isLaunchAgent($0, of: bundleID) }.sorted()
                .map { Candidate(folder: Self.launchAgentsFolder, name: $0, expectsDirectory: false) }

            // Containers of the app's extensions and groups. Other apps are read only when one of them exists.
            let ids = identifiers(of: app)
            let present = (ids.embeddedIDs.flatMap { id in Self.embeddedFolders.map { ($0, id) } }
                + ids.groups.flatMap { id in Self.groupFolders.map { ($0, id) } })
                .filter { folder, id in listing(folder).contains(id) }
            let claims = present.isEmpty ? [:] : self.claims(of: otherApps)
            candidates += present.map { folder, id in
                let owners = claims[id.lowercased()] ?? []
                return Candidate(folder: folder, name: id, expectsDirectory: true, hold: owners.isEmpty ? nil : Self.sharedNote(owners))
            }

            let otherNames = Set(otherApps.flatMap { [$0.name, $0.bundleName, $0.executable].compactMap { $0 } })
            if signature?.trust == .verified {
                let names = Self.unique([app.name, app.bundleName].compactMap { $0 })
                    .filter { Self.isDistinctiveName($0) && !otherNames.contains($0) }
                candidates += names.flatMap { name in
                    Self.nameFolders.map { Candidate(folder: $0, name: name, expectsDirectory: true, hold: Self.nameMatchNote) }
                }
            }

            // Crash reports of its process, unless another installed app's process could have the same name.
            let processes = Self.unique([app.executable, app.name, app.bundleName].compactMap { $0 })
                .filter { Self.isDistinctiveName($0) && !otherNames.contains($0) }
            if !processes.isEmpty {
                candidates += listing(AppTraces.reportsFolder).filter { name in processes.contains { AppTraces.isReport(name, of: $0) } }
                    .sorted().map { Candidate(folder: AppTraces.reportsFolder, name: $0, expectsDirectory: false) }
            }
            // Its items, and its extensions' and helpers', in your temporary and cache folders, by their exact IDs.
            let traceIDs = ([bundleID] + ids.embeddedIDs).filter(AppTraces.isAppItemName)
            for base in resolvedDarwinFolders {
                // Listed (for the exact spelling) only when something is there, since the temporary folder can be huge.
                candidates += traceIDs.filter { Fingerprint(url: base.appending(path: $0)) != nil && listing(base).contains($0) }
                    .map { Candidate(folder: base.lastPathComponent, name: $0, expectsDirectory: nil, base: base) }
            }

            var seen = Set<String>()
            return candidates.compactMap { candidate -> JunkItem? in
                let folder = candidate.base ?? library.appending(path: candidate.folder)
                guard seen.insert(CleanupPlan.canonicalPath(folder.appending(path: candidate.name)).lowercased()).inserted,
                      let facts = Fingerprint(url: folder.appending(path: candidate.name)), !facts.isSymlink, !facts.isDataless,
                      facts.isDirectory || facts.isRegularFile, candidate.expectsDirectory.map({ $0 == facts.isDirectory }) ?? true,
                      listing(folder).contains(candidate.name) else { return nil }
                let url = folder.appending(path: candidate.name, directoryHint: facts.isDirectory ? .isDirectory : .notDirectory)
                guard !exclusions.excludes(url), !exclusions.hasExcludedItems(inside: url) else { return nil }
                return JunkItem(url: url, size: FileSize.allocatedSize(of: url), selectedByDefault: selected && candidate.hold == nil,
                                note: candidate.hold ?? note, fingerprint: facts)
            }
            .sorted { $0.size > $1.size }
        }
    }

    /// The bundle IDs of the extensions and helpers inside `app` and the app groups named by its signature and theirs.
    /// Apple's IDs and groups are left out.
    func identifiers(of app: InstalledApp) -> AppIdentifiers {
        let embedded = Self.embeddedBundles(in: app.url)
        let own = app.bundleID?.lowercased()
        let ids = embedded.compactMap(Self.bundleID(of:)).filter { $0.lowercased() != own }
        let groups = ([app.url] + embedded).flatMap(appGroups)
        let usable = { (id: String) in Self.isValidBundleID(id) && !Self.isAppleName(id) }
        return AppIdentifiers(embeddedIDs: Self.unique(ids.filter(usable)), groups: Self.unique(groups.filter(usable)))
    }

    /// For each ID or group that one of `apps` claims (lowercased, as the file system compares), those apps' names.
    func claims(of apps: [InstalledApp]) -> [String: [String]] {
        var owners: [String: [String]] = [:]
        for app in apps {
            let ids = identifiers(of: app)
            for id in Set(([app.bundleID].compactMap { $0 } + ids.embeddedIDs + ids.groups).map { $0.lowercased() }) {
                owners[id, default: []].append(app.name)
            }
        }
        return owners
    }

    /// Extension and helper bundles inside `app`, not following symbolic links.
    static func embeddedBundles(in app: URL) -> [URL] {
        embeddedLocations.flatMap { location, pathExtension in
            FileSize.children(of: app.appending(path: location)).filter { url in
                guard url.pathExtension == pathExtension, let facts = Fingerprint(url: url) else { return false }
                return facts.isDirectory && !facts.isSymlink
            }
        }
    }

    static func bundleID(of bundle: URL) -> String? {
        info(of: bundle)?["CFBundleIdentifier"] as? String
    }

    /// A bundle's `Contents/Info.plist`.
    static func info(of bundle: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: bundle.appending(path: "Contents/Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// A launch agent among an app's support files, which keeps the app working rather than holding its data.
    static func isLaunchAgent(_ url: URL, in library: URL = FileFacts.userHome.appending(path: "Library")) -> Bool {
        CleanupPlan.canonicalPath(url.deletingLastPathComponent()) == CleanupPlan.canonicalPath(library.appending(path: launchAgentsFolder))
    }

    /// `<bundle ID>.<hardware UUID>.plist`, or the older `<bundle ID>.<12 hex digits>.plist`.
    static func isByHostPreference(_ name: String, of bundleID: String) -> Bool {
        guard name.hasPrefix(bundleID + "."), name.hasSuffix(".plist"), name.count > bundleID.count + 7 else { return false }
        let host = name.dropFirst(bundleID.count + 1).dropLast(".plist".count)
        return host.count == 12 ? host.allSatisfy(\.isHexDigit) : UUID(uuidString: String(host)) != nil
    }

    /// A launch agent whose file name and `Label` are the bundle ID, or start with it and a dot (`<bundle ID>.helper`).
    func isLaunchAgent(_ name: String, of bundleID: String) -> Bool {
        func belongs(_ label: String) -> Bool { label == bundleID || label.hasPrefix(bundleID + ".") }
        guard name.hasSuffix(".plist"), belongs(String(name.dropLast(".plist".count))) else { return false }
        let url = library.appending(path: Self.launchAgentsFolder).appending(path: name)
        guard let facts = Fingerprint(url: url), facts.isRegularFile, facts.size < 1_000_000, let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String else { return false }
        return belongs(label)
    }

    /// At least 3 characters, a single folder name, and neither Apple's, a vendor folder shared by several apps
    /// (`JunkRules.sharedVendorNames`) nor a common word.
    static func isDistinctiveName(_ name: String) -> Bool {
        let folded = name.lowercased()
        guard name.count >= 3, !name.contains("/"), !name.contains(":"), !name.hasPrefix("."), !isAppleName(name) else { return false }
        return !JunkRules.sharedVendorNames.contains(folded) && !genericNames.contains(folded)
    }

    /// Apple's bundle IDs and groups: `com.apple.*`, `group.com.apple.*`, `<team>.com.apple.*`, `<team>.groups.com.apple.*`.
    static func isAppleName(_ name: String) -> Bool {
        let folded = name.lowercased()
        return folded.hasPrefix(JunkRules.applePrefix) || folded.contains("." + JunkRules.applePrefix)
    }

    /// ASCII letters, digits, `-` and `.`, up to 255 bytes, and no `.`/`..` path tricks.
    static func isValidBundleID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 255, id != ".", id != ".." else { return false }
        return id.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == ".") }
    }

    /// First spelling of each name, compared ignoring case.
    static func unique(_ names: [String]) -> [String] {
        var seen = Set<String>()
        return names.filter { seen.insert($0.lowercased()).inserted }
    }
}
