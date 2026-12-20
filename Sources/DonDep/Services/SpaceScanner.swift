import Darwin
import Foundation

struct SpaceNode: Identifiable, Hashable, Sendable {
    enum Kind: Sendable { case folder, package, file, other }

    /// How Space Map marks an item of iCloud Drive or a File Provider folder.
    enum CloudMark: Sendable {
        /// In the cloud, with its data on this Mac (counted).
        case downloaded
        /// Holds items only in the cloud, whose data isn't here and isn't counted.
        case partlyInCloud
    }

    /// Index-based ID, as the layouts expect Int64 identities. -1 is the synthetic "other items" bucket.
    let id: Int64
    let url: URL?
    let name: String
    let size: Int64
    let kind: Kind
    var itemCount = 1
    /// On the ignore list: still counted, so the sizes add up, but never selectable.
    var isIgnored = false
    /// In iCloud Drive or a File Provider folder (`CloudRoot`), with its data on this Mac.
    var isInCloud = false
    /// Placeholders inside it, only in the cloud and left out of `size`.
    var cloudOnly = CloudOnly()

    /// Folders can be opened; files, packages (apps, libraries) and the bucket cannot.
    var canOpen: Bool { kind == .folder }

    var cloudMark: CloudMark? { !cloudOnly.isEmpty ? .partlyInCloud : isInCloud ? .downloaded : nil }
}

/// Items only in the cloud (iCloud or File Provider placeholders): their data isn't on this Mac, so sizes leave them
/// out, and nothing reads or downloads them.
struct CloudOnly: Equatable, Hashable, Sendable {
    var items = 0
    /// Their size in the cloud: the logical size of placeholder files (a placeholder folder adds none).
    var bytes: Int64 = 0

    var isEmpty: Bool { items == 0 }

    static func + (lhs: CloudOnly, rhs: CloudOnly) -> CloudOnly { CloudOnly(items: lhs.items + rhs.items, bytes: lhs.bytes + rhs.bytes) }
    static func - (lhs: CloudOnly, rhs: CloudOnly) -> CloudOnly { CloudOnly(items: lhs.items - rhs.items, bytes: lhs.bytes - rhs.bytes) }
    static func += (lhs: inout CloudOnly, rhs: CloudOnly) { lhs = lhs + rhs }

    /// A placeholder `lstat` reported: a file counts its size, a folder (not entered) only itself.
    static func placeholder(_ info: stat) -> CloudOnly {
        CloudOnly(items: 1, bytes: info.st_mode & S_IFMT == S_IFREG ? Int64(info.st_size) : 0)
    }

    static func isPlaceholder(_ info: stat) -> Bool { info.st_flags & UInt32(SF_DATALESS) != 0 }
}

/// Sizes of a whole folder tree from one walk, so every level opens instantly afterwards.
///
/// Threads read folders in parallel (`SpaceWalk`); each file's allocated size goes to its folder, and a folder's total is
/// folded into its parent once all its subfolders are done.
/// Symbolic links are not followed, other volumes, mount points and iCloud placeholders are not entered, and packages are
/// measured but kept as one item. Hard links and whole APFS clones are counted once, at the path that sorts first, so the
/// result does not depend on the order folders were read in. Only folders of at least `minimumStoredSize` keep their
/// child list, each capped at `entriesPerLevel` with the rest summed, which keeps memory small; smaller folders are
/// measured when opened.
/// Items on the ignore list are measured like any other and marked, rather than left out, so no folder looks smaller
/// than it is. Items in iCloud Drive or a File Provider folder are marked, and placeholders counted apart (`CloudOnly`).
struct SpaceIndex: Sendable {
    struct Entry: Sendable {
        let url: URL?
        let name: String
        var size: Int64
        let kind: SpaceNode.Kind
        var itemCount = 1
        var isIgnored = false
        var isInCloud = false
        var cloudOnly = CloudOnly()
    }

    static let entriesPerLevel = 40
    static let minimumStoredSize: Int64 = 20_000_000

    let root: URL
    /// Keyed by path, because the walker's folder URLs end in "/" and would not equal the same folder's other URLs.
    var levels: [String: [Entry]] = [:]
    /// The placeholders inside each stored folder, at any depth.
    var cloudOnly: [String: CloudOnly] = [:]
    /// The cloud folders (`CloudRoot`), lowercased, whose items are marked.
    var cloudRoots: [String] = []
    /// What the root holds in all.
    var size: Int64 = 0

    static func key(_ url: URL) -> String { url.path(percentEncoded: false).trimmingSuffix("/") }

    func nodes(for directory: URL) -> [SpaceNode]? {
        levels[Self.key(directory)].map(Self.nodes(from:))
    }

    static func nodes(from entries: [Entry]) -> [SpaceNode] {
        var nextID: Int64 = 0
        return entries.map { entry in
            defer { if entry.kind != .other { nextID += 1 } }
            return SpaceNode(id: entry.kind == .other ? -1 : nextID, url: entry.url, name: entry.name, size: entry.size,
                             kind: entry.kind, itemCount: entry.itemCount, isIgnored: entry.isIgnored, isInCloud: entry.isInCloud,
                             cloudOnly: entry.cloudOnly)
        }
    }

    /// Whether `path` lies in one of the cloud folders.
    func isInCloud(_ path: String) -> Bool {
        let folded = path.lowercased()
        return cloudRoots.contains { folded.isDescendant(orSameAs: $0) }
    }

    /// Forgets removed items in `trail.last` and shrinks every folder on the way down to it by `freed`.
    mutating func remove(_ urls: Set<URL>, freed: Int64, trail: [URL]) {
        guard let directory = trail.last else { return }
        let removedKeys = Set(urls.map(Self.key))
        levels[Self.key(directory)]?.removeAll { $0.url.map { removedKeys.contains(Self.key($0)) } ?? false }
        for (parent, child) in zip(trail, trail.dropFirst()) {
            let parentKey = Self.key(parent)
            if let index = levels[parentKey]?.firstIndex(where: { $0.url.map(Self.key) == Self.key(child) }) {
                levels[parentKey]?[index].size -= freed
            }
        }
        size -= freed
    }

    /// Marks again which items are on the ignore list, after it changed.
    mutating func applyExclusions(_ exclusions: Exclusions) {
        for key in levels.keys {
            levels[key] = levels[key]?.map { entry in
                var entry = entry
                entry.isIgnored = entry.url.map(exclusions.excludes) ?? false
                return entry
            }
        }
    }

    /// `progress` receives (items looked at, bytes counted, current folder) about ten times a second, and once at the end.
    /// With `isPackage` the root is measured as one package: nothing inside it is kept. Folders are read by several
    /// threads at once (`SpaceWalk`, `ScanThreads`); the result is the same as one thread's. When the calling task is
    /// cancelled, the walk stops and what was read so far is returned.
    static func build(root: URL, minimumStoredSize: Int64 = minimumStoredSize, exclusions: Exclusions = .saved,
                      cloudRoots: [String] = CloudRoot.all().map(\.path), isPackage: Bool = false,
                      options: BuildOptions = BuildOptions(),
                      progress: (@Sendable (Int, Int64, String) -> Void)? = nil) -> SpaceIndex {
        var index = SpaceIndex(root: root)
        index.cloudRoots = cloudRoots.map { $0.lowercased().trimmingSuffix("/") }
        guard let rootFacts = Fingerprint(url: root), rootFacts.isDirectory else { return index }
        return walk(index, isPackage: isPackage, minimumStoredSize: minimumStoredSize, exclusions: exclusions, options: options,
                    progress: progress)
    }

    /// A folder the walk is inside, with its running total and its largest children so far.
    struct Frame {
        let url: URL
        let isPackage: Bool
        /// The folder is on the ignore list, or inside something that is.
        let isIgnored: Bool
        /// Something on the ignore list is inside this folder, so its children have to be checked.
        let holdsIgnored: Bool
        var isInCloud = false
        var size: Int64 = 0
        var cloudOnly = CloudOnly()
        var entries: [Entry] = []
        var restSize: Int64 = 0
        var restCount = 0
        var restCloudOnly = CloudOnly()

        /// Only folders holding an ignored item check their children, so a walk without one compares nothing.
        func ignores(_ child: URL, _ exclusions: Exclusions) -> Bool {
            isIgnored || (holdsIgnored && exclusions.excludes(child))
        }

        mutating func add(_ entry: Entry) {
            guard !isPackage, entry.size > 0 else { return }
            entries.append(entry)
            if entries.count > SpaceIndex.entriesPerLevel * 2 { trim() }
        }

        mutating func trim() {
            entries.sort { $0.size != $1.size ? $0.size > $1.size : $0.name < $1.name }
            guard entries.count > SpaceIndex.entriesPerLevel else { return }
            let extra = entries[SpaceIndex.entriesPerLevel...]
            restSize += extra.reduce(0) { $0 + $1.size }
            restCount += extra.reduce(0) { $0 + $1.itemCount }
            restCloudOnly = extra.reduce(restCloudOnly) { $0 + $1.cloudOnly }
            entries.removeLast(extra.count)
        }

        func finishedEntries() -> [Entry] {
            var copy = self
            copy.trim()
            if copy.restCount > 0 {
                copy.entries.append(Entry(url: nil, name: String(localized: "\(copy.restCount) other items"), size: copy.restSize,
                                          kind: .other, itemCount: copy.restCount, cloudOnly: copy.restCloudOnly))
            }
            return copy.entries
        }
    }
}

/// One folder measured on its own: its largest children and the placeholders inside it.
struct SpaceLevel: Sendable {
    var nodes: [SpaceNode] = []
    var cloudOnly = CloudOnly()
}

enum SpaceScanner {
    /// Children shown per level when a folder is measured on its own, the rest summed into "other items".
    static let pageSize = SpaceIndex.entriesPerLevel

    /// Measures every child of `directory`, for folders too small to have been kept by the index.
    static func children(of directory: URL, exclusions: Exclusions = .saved,
                         progress: @escaping @Sendable (Int, Int) async -> Void) async -> [SpaceNode] {
        await level(of: directory, exclusions: exclusions, cloudRoots: [], progress: progress).nodes
    }

    /// The children of `directory` with their sizes, marked when they lie in one of `cloudRoots`, and the placeholders
    /// inside it, which are counted apart and never read.
    static func level(of directory: URL, exclusions: Exclusions = .saved, cloudRoots: [String],
                      progress: @escaping @Sendable (Int, Int) async -> Void) async -> SpaceLevel {
        let children = FileSize.children(of: directory).filter { $0.lastPathComponent != ".DS_Store" }
        let total = children.count
        await progress(0, total)
        // One set for all children, so data hard-linked or cloned into two of them is counted once.
        let shared = SharedFiles(includesClones: true)
        let roots = cloudRoots.map { $0.lowercased().trimmingSuffix("/") }

        let measured = await withTaskGroup(of: (URL, FileSize.Measurement, SpaceNode.Kind)?.self) { group in
            for child in children {
                group.addTask {
                    guard let facts = Fingerprint(url: child), !facts.isSymlink else { return nil }
                    let isPackage = (try? child.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                    let kind: SpaceNode.Kind = facts.isDirectory ? (isPackage ? .package : .folder) : .file
                    return (child, FileSize.measure(child, sharing: shared), kind)
                }
            }
            var results: [(URL, FileSize.Measurement, SpaceNode.Kind)] = []
            for await result in group {
                if let result { results.append(result) }
                await progress(results.count, total)
            }
            return results
        }
        let cloudOnly = measured.reduce(CloudOnly()) { $0 + $1.1.cloudOnly }
        let nodes = page(measured.filter { $0.1.allocated > 0 }.map { ($0.0, $0.1.allocated, $0.2) }).map { node in
            var node = node
            node.isIgnored = node.url.map(exclusions.excludes) ?? false
            if let url = node.url {
                let path = CleanupPlan.canonicalPath(url).lowercased()
                node.isInCloud = roots.contains { path.isDescendant(orSameAs: $0) }
                node.cloudOnly = measured.first { $0.0 == url }?.1.cloudOnly ?? CloudOnly()
            }
            return node
        }
        return SpaceLevel(nodes: nodes, cloudOnly: cloudOnly)
    }

    /// Largest first, capped at `pageSize` with the remainder folded into one "other items" node.
    static func page(_ items: [(URL, Int64, SpaceNode.Kind)]) -> [SpaceNode] {
        let sorted = items.sorted { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.lastPathComponent < $1.0.lastPathComponent }
        var nodes = sorted.prefix(pageSize).enumerated().map { index, item in
            SpaceNode(id: Int64(index), url: item.0, name: item.0.lastPathComponent, size: item.1, kind: item.2)
        }
        let rest = sorted.dropFirst(pageSize)
        if !rest.isEmpty {
            nodes.append(SpaceNode(id: -1, url: nil, name: String(localized: "\(rest.count) other items"), size: rest.reduce(0) { $0 + $1.1 },
                                   kind: .other, itemCount: rest.count))
        }
        return nodes
    }
}
