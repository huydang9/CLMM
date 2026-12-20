import Foundation
import Observation

/// A frozen copy of the ignore list for scanners and the removal policy, which run off the main actor.
///
/// An entry covers its own path and everything inside it, compared component by
/// component ("/a/bc" is not inside "/a/b"). Paths are canonical, and compared ignoring case and Unicode normalization,
/// as APFS does by default, so another spelling of an ignored path still matches.
struct Exclusions: Sendable, Equatable {
    static let none = Exclusions([])

    /// The saved list, read again on every use so work started anywhere sees the latest choice.
    static var saved: Exclusions { Exclusions(ExclusionStore.standard.load()) }

    let paths: [String]
    /// Folded paths with their "/" suffix, built once rather than for every path a scan looks at.
    private let rules: [(path: String, withSlash: String)]

    init(_ paths: [String]) {
        self.paths = paths
        rules = paths.map { path in
            let folded = Self.fold(path)
            return (folded, folded == "/" ? "/" : folded + "/")
        }
    }

    var isEmpty: Bool { paths.isEmpty }

    /// The path is on the list or inside something that is.
    func excludes(_ path: String) -> Bool {
        guard !rules.isEmpty else { return false }
        let path = Self.fold(path)
        return rules.contains { path == $0.path || path.hasPrefix($0.withSlash) }
    }

    func excludes(_ url: URL) -> Bool { excludes(url.path(percentEncoded: false)) }

    /// Something on the list is inside the path, so removing the path would remove it too.
    func hasExcludedItems(inside path: String) -> Bool {
        guard !rules.isEmpty else { return false }
        let path = Self.fold(path)
        let prefix = path == "/" ? "/" : path + "/"
        return rules.contains { $0.path != path && $0.path.hasPrefix(prefix) }
    }

    func hasExcludedItems(inside url: URL) -> Bool { hasExcludedItems(inside: url.path(percentEncoded: false)) }

    static func fold(_ path: String) -> String {
        path.trimmingSuffix("/").precomposedStringWithCanonicalMapping.lowercased()
    }

    static func == (lhs: Exclusions, rhs: Exclusions) -> Bool { lhs.paths == rhs.paths }
}

/// Where the ignore list is kept: a small JSON file in Application Support, so tests can use a temporary one.
struct ExclusionStore: Sendable {
    let file: URL

    static let standard = ExclusionStore(
        file: FileFacts.userHome.appending(path: "Library/Application Support/com.huydang.DonDep/Ignore List.json"))

    /// Empty when the file is missing or unreadable.
    func load() -> [String] {
        guard let data = try? Data(contentsOf: file),
              let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return [] }
        return saved.paths
    }

    func save(_ paths: [String]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Saved(paths: paths)).write(to: file, options: .atomic)
    }

    private struct Saved: Codable {
        var version = 1
        let paths: [String]
    }
}

/// Files and folders the user never wants DonDep to touch. Every scan leaves them out and removal refuses them.
@MainActor @Observable
final class ExclusionList {
    /// Canonical paths, sorted for display.
    private(set) var paths: [String]
    private(set) var lastError: String?

    @ObservationIgnored private let store: ExclusionStore

    init(store: ExclusionStore = .standard) {
        self.store = store
        paths = store.load()
    }

    var snapshot: Exclusions { Exclusions(paths) }
    var urls: [URL] { paths.map { URL(filePath: $0) } }

    /// The item is on the list or inside something that is.
    func contains(_ url: URL) -> Bool { snapshot.excludes(url) }

    /// Adds items by their real path, so a symbolic link or another spelling on the way cannot slip past.
    func add(_ urls: [URL]) {
        var known = Set(paths.map(Exclusions.fold))
        var next = paths
        for path in urls.map(Self.canonicalPath) where known.insert(Exclusions.fold(path)).inserted {
            next.append(path)
        }
        guard next.count > paths.count else { return }
        update(next.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    func remove(_ removed: Set<String>) {
        guard paths.contains(where: removed.contains) else { return }
        update(paths.filter { !removed.contains($0) })
    }

    private func update(_ next: [String]) {
        paths = next
        do {
            try store.save(next)
            lastError = nil
        } catch {
            lastError = String(localized: "The ignore list could not be saved: \(error.localizedDescription)")
        }
    }

    static func canonicalPath(_ url: URL) -> String {
        let path = url.path(percentEncoded: false)
        return FileFacts.realPath(path) ?? url.standardizedFileURL.path(percentEncoded: false).trimmingSuffix("/")
    }
}
