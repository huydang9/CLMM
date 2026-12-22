import Foundation

/// The Android emulators (AVDs) in `~/.android/avd`: each a `<name>.avd` folder beside a `<name>.ini` that points to it.
/// Read from the files alone, so a scan never starts Java or the SDK tools. Each can have its data wiped, as Android
/// Studio's Wipe Data does (the emulator starts again as new from its system image), or be deleted; both move the files
/// to the Trash, logged in Activity for Put Back, and never while the emulator runs.
struct AndroidEmulatorReport: Sendable {
    static let folder = ".android/avd"
    /// Emulators smaller than this hold no data worth listing.
    static let listedSize: Int64 = 100_000_000

    struct Emulator: Identifiable, Equatable, Sendable {
        /// The AVD's name, `chichi_test`.
        let name: String
        /// `avd.ini.displayname`, or the name with "_" as spaces.
        let displayName: String
        /// "Android 36", from `target=android-36`.
        let system: String?
        let folder: URL
        let size: Int64
        /// What Wipe Data frees: the data disk, its overlays and the snapshots.
        let dataSize: Int64
        let lastUsed: Date?
        let isRunning: Bool

        var id: String { name }
    }

    enum Action: Sendable {
        /// Its data disk, the disk overlays and the snapshots go; the emulator starts again as new.
        case wipeData
        /// The `.avd` folder and its `.ini` go.
        case delete
    }

    var home: URL = FileFacts.userHome
    /// Paths running programs have open in a folder; tests pass their own.
    var openPaths: @Sendable (String) -> [String] = { RunningTools.openPaths(under: $0) }

    private var avdFolder: URL { home.appending(path: Self.folder, directoryHint: .isDirectory) }

    // MARK: Reading

    /// Every emulator, largest first; nil without the folder.
    func list() -> [Emulator]? {
        guard JunkScanner.isRealFolder(CleanupPlan.canonicalPath(avdFolder)) else { return nil }
        return FileSize.children(of: avdFolder).compactMap { url -> Emulator? in
            let fileName = url.lastPathComponent
            guard fileName.hasSuffix(".avd"), JunkScanner.isRealFolder(CleanupPlan.canonicalPath(url)) else { return nil }
            let name = String(fileName.dropLast(4))
            guard Self.isSafeName(name) else { return nil }
            let config = Self.keyValues(url.appending(path: "config.ini"))
            let ini = Self.keyValues(avdFolder.appending(path: name + ".ini"))
            let measurement = FileSize.measure(url)
            let data = Self.dataItems(in: url).reduce(Int64(0)) { $0 + FileSize.measure($1).allocated }
            return Emulator(name: name,
                            displayName: config["avd.ini.displayname"].flatMap { $0.isEmpty ? nil : $0 }
                                ?? name.replacingOccurrences(of: "_", with: " "),
                            system: (ini["target"] ?? config["target"]).flatMap(Self.system),
                            folder: url, size: measurement.allocated, dataSize: data,
                            lastUsed: measurement.newestModification, isRunning: isRunning(url))
        }
        .sorted { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
    }

    func report() -> JunkReport? {
        guard let emulators = list()?.filter({ $0.size >= Self.listedSize }), !emulators.isEmpty else { return nil }
        return JunkReport(kind: .androidEmulators, size: emulators.reduce(0) { $0 + $1.size },
                          detail: String(localized: "\(emulators.count) emulators"), help: Self.advice, emulators: emulators,
                          tool: Self.folder)
    }

    static var advice: String {
        String(localized: "Each Android emulator keeps its own data disk with the apps you installed. Wipe Data empties it, as Android Studio does, and the emulator starts again as new; Delete removes the emulator. Both move the files to the Trash, so you can put them back from Activity.")
    }

    /// While the emulator runs it has its disks open. Its `*.lock` files are no sign: they stay after it quits.
    private func isRunning(_ folder: URL) -> Bool {
        !openPaths(CleanupPlan.canonicalPath(folder)).isEmpty
    }

    /// What Wipe Data removes, those that exist: `userdata-qemu.img`, every `*.qcow2` overlay and `snapshots`. The system
    /// image, `config.ini`, the SD card and the hardware settings stay.
    static func dataItems(in folder: URL) -> [URL] {
        FileSize.children(of: folder).filter { url in
            let name = url.lastPathComponent
            return name == "userdata-qemu.img" || name.hasSuffix(".qcow2") || name == "snapshots"
        }
    }

    // MARK: Acting

    /// Wipes or deletes one emulator after reading the folder again: it must still be there and not running. The files
    /// go to the Trash through the removal rules, logged in `session`.
    func perform(_ action: Action, on name: String, session: ActivitySession? = nil, policy: RemovalPolicy? = nil,
                 moveToTrash: @escaping @Sendable (URL) throws -> URL? = Cleaner.systemTrash) -> ReportOutcome {
        guard Self.isSafeName(name) else { return .refused(String(localized: "This emulator can't be named safely.")) }
        guard let emulator = list()?.first(where: { $0.name == name }) else { return .refused(String(localized: "It no longer exists.")) }
        guard !emulator.isRunning else { return .refused(String(localized: "The emulator is running. Close it first.")) }
        let targets: [URL] = switch action {
        case .wipeData: Self.dataItems(in: emulator.folder)
        case .delete: [emulator.folder] + [avdFolder.appending(path: name + ".ini")].filter {
            FileManager.default.fileExists(atPath: $0.path(percentEncoded: false))
        }
        }
        guard !targets.isEmpty else { return .refused(String(localized: "It has no data to wipe.")) }
        var policy = policy ?? RemovalPolicy(home: home)
        policy.allowedItems = Set(targets.map(CleanupPlan.canonicalPath))
        let requests = targets.map { Cleaner.Request(url: $0, reviewed: Fingerprint(url: $0), size: FileSize.measure($0).allocated) }
        let outcome = Cleaner.remove(requests, scope: .userFile, permanently: false, policy: policy, session: session,
                                     moveToTrash: moveToTrash)
        if let failure = outcome.failures.first { return .refused(failure.message) }
        return outcome.removed.isEmpty ? .failed : .done
    }

    // MARK: Parsing

    /// The `key=value` lines of an `.ini` file (at most 64 KB).
    static func keyValues(_ file: URL) -> [String: String] {
        guard let data = try? Data(contentsOf: file), data.count <= 64 * 1024 else { return [:] }
        var values: [String: String] = [:]
        for line in String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline) {
            guard let equals = line.firstIndex(of: "=") else { continue }
            values[line[..<equals].trimmingCharacters(in: .whitespaces)] = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
        }
        return values
    }

    /// "Android 36" from `android-36`; the target itself otherwise.
    static func system(_ target: String) -> String {
        target.hasPrefix("android-") ? "Android " + target.dropFirst("android-".count) : target
    }

    /// An AVD name as Android Studio makes them: letters, digits, `._-` and spaces, nothing that leads elsewhere.
    static func isSafeName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 255 && !name.hasPrefix(".")
            && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._- ".contains($0)) }
    }
}
