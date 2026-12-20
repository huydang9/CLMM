import Darwin
import Foundation

/// A folder FSEvents reported: its own items changed, or with `isDeep` anything under it may have (events were
/// coalesced there).
struct SpaceChange: Hashable, Sendable {
    let path: String
    var isDeep = false
}

/// Brings a `SpaceIndex` up to date with folders that changed, without walking the whole tree again.
///
/// Each change is handed to the nearest folder the index keeps (a stored level). That folder is listed again: its files
/// are read with `lstat`, a child folder the index already knows keeps its size unless it changed itself, and any other
/// (new, renamed, folded into "other items", or holding the change) is measured. The difference then goes up through
/// every folder above it. Deepest folders go first, so a parent reuses what its children just found. A change marked
/// deep rebuilds that folder's whole tree; at the root that would be a full scan, so the caller asks for one instead.
/// Data hard-linked or cloned between a folder measured again and the rest of the tree may count twice until then.
extension SpaceIndex {
    struct Refresh: Sendable {
        /// The stored folders listed again, deepest first.
        var folders: [String] = []
        /// Too much changed to follow (the root itself moved or must be walked again): scan again.
        var needsFullScan = false
    }

    /// The changed folders inside the root, with paths FSEvents gave on the Data volume (/System/Volumes/Data/…) mapped
    /// back, trailing slashes dropped, and each folder once.
    static func changes(in events: [SpaceChange], root: String) -> [SpaceChange] {
        let dataVolume = "/System/Volumes/Data"
        var byPath: [String: Bool] = [:]
        for event in events {
            var path = event.path.trimmingSuffix("/")
            if path.isStrictDescendant(of: dataVolume), !root.isStrictDescendant(of: dataVolume) { path = String(path.dropFirst(dataVolume.count)) }
            guard path.isDescendant(orSameAs: root) else { continue }
            byPath[path] = (byPath[path] ?? false) || event.isDeep
        }
        return byPath.map { SpaceChange(path: $0.key, isDeep: $0.value) }.sorted { $0.path < $1.path }
    }

    mutating func refresh(_ events: [SpaceChange], exclusions: Exclusions = .saved,
                          minimumStoredSize: Int64 = SpaceIndex.minimumStoredSize) -> Refresh {
        let rootKey = Self.key(root)
        guard JunkScanner.isRealFolder(rootKey) else { return Refresh(needsFullScan: true) }
        // Each change goes to its nearest stored folder that still exists: the folder itself, or the one holding it, with
        // the child on the way to the change marked to be measured again.
        var plans: [String: (dirty: Set<String>, deep: Bool)] = [:]
        for change in Self.changes(in: events, root: rootKey) {
            var folder = change.path
            var child: String?
            while folder != rootKey, levels[folder] == nil || !JunkScanner.isRealFolder(folder) {
                child = folder
                folder = (folder as NSString).deletingLastPathComponent
            }
            var plan = plans[folder] ?? ([], false)
            if let child { plan.dirty.insert(child) } else if change.isDeep { plan.deep = true }
            plans[folder] = plan
        }
        if plans[rootKey]?.deep == true { return Refresh(needsFullScan: true) }

        var result = Refresh()
        let deepFolders = plans.filter(\.value.deep).map(\.key)
        let order = plans.keys.sorted { $0.split(separator: "/").count > $1.split(separator: "/").count }
        for folder in order {
            // A folder whose whole tree is walked again needs nothing listed inside it.
            if deepFolders.contains(where: { folder.isStrictDescendant(of: $0) }) { continue }
            guard let plan = plans[folder] else { continue }
            let before = (size: total(of: folder), cloudOnly: cloudOnly[folder] ?? CloudOnly())
            if plan.deep {
                rebuild(folder, exclusions: exclusions, minimumStoredSize: minimumStoredSize)
            } else {
                relist(folder, dirty: plan.dirty, exclusions: exclusions, minimumStoredSize: minimumStoredSize)
            }
            resizeAncestors(of: folder, by: total(of: folder) - before.size, cloudOnly: (cloudOnly[folder] ?? CloudOnly()) - before.cloudOnly)
            result.folders.append(folder)
        }
        return result
    }

    /// What a stored folder holds: its entries add up to it.
    private func total(of folder: String) -> Int64 { levels[folder]?.reduce(0) { $0 + $1.size } ?? 0 }

    /// Walks `folder`'s tree again and puts it in place of what the index knew there.
    private mutating func rebuild(_ folder: String, exclusions: Exclusions, minimumStoredSize: Int64) {
        let fresh = SpaceIndex.build(root: URL(filePath: folder, directoryHint: .isDirectory), minimumStoredSize: minimumStoredSize,
                                     exclusions: exclusions, cloudRoots: cloudRoots)
        forget(inside: folder, includingItself: true)
        levels.merge(fresh.levels) { _, new in new }
        cloudOnly.merge(fresh.cloudOnly) { _, new in new }
    }

    /// Lists `folder` again, reusing the sizes of child folders it knew unless they are `dirty`.
    private mutating func relist(_ folder: String, dirty: Set<String>, exclusions: Exclusions, minimumStoredSize: Int64) {
        let known = Dictionary((levels[folder] ?? []).compactMap { entry in entry.url.map { (Self.key($0), entry) } },
                               uniquingKeysWith: { first, _ in first })
        let isIgnored = exclusions.excludes(folder)
        var frame = Frame(url: URL(filePath: folder, directoryHint: .isDirectory), isPackage: false, isIgnored: isIgnored,
                          holdsIgnored: exclusions.hasExcludedItems(inside: folder), isInCloud: isInCloud(folder))
        let shared = SharedFiles(includesClones: true)
        var device = stat()
        guard lstat(folder, &device) == 0 else { return }
        var present = Set<String>()
        FileFacts.withoutMaterializing {
            for child in FileSize.children(of: frame.url) {
                let path = CleanupPlan.canonicalPath(child)
                var info = stat()
                guard lstat(path, &info) == 0 else { continue }
                present.insert(path)
                let type = info.st_mode & S_IFMT
                if type == S_IFLNK { continue }
                let childIgnored = frame.ignores(child, exclusions)
                if CloudOnly.isPlaceholder(info) {
                    frame.cloudOnly += .placeholder(info)
                    continue
                }
                guard type == S_IFDIR else {
                    let size = path.withCString { shared.countedSize(info.allocatedSize, info: info, path: $0) }
                    frame.size += size
                    frame.add(Entry(url: child, name: child.lastPathComponent, size: size, kind: .file, isIgnored: childIgnored,
                                    isInCloud: frame.isInCloud))
                    continue
                }
                // Another disk mounted here counts nothing, as in a full walk.
                guard info.st_dev == device.st_dev else { continue }
                if let entry = known[path], entry.kind != .file, !dirty.contains(path) {
                    var entry = entry
                    entry.isIgnored = childIgnored
                    frame.size += entry.size
                    frame.cloudOnly += entry.cloudOnly
                    frame.add(entry)
                    continue
                }
                let isPackage = (try? child.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
                let fresh = SpaceIndex.build(root: URL(filePath: path, directoryHint: .isDirectory), minimumStoredSize: minimumStoredSize,
                                             exclusions: exclusions, cloudRoots: cloudRoots, isPackage: isPackage)
                forget(inside: path, includingItself: true)
                if !isPackage, fresh.size >= minimumStoredSize {
                    levels.merge(fresh.levels) { _, new in new }
                    cloudOnly.merge(fresh.cloudOnly) { _, new in new }
                }
                let cloud = fresh.cloudOnly[path] ?? CloudOnly()
                frame.size += fresh.size
                frame.cloudOnly += cloud
                frame.add(Entry(url: child, name: child.lastPathComponent, size: fresh.size, kind: isPackage ? .package : .folder,
                                isIgnored: childIgnored, isInCloud: frame.isInCloud || isInCloud(path), cloudOnly: cloud))
            }
        }
        // Whatever the index kept below a child that is gone.
        for key in Array(levels.keys) where key.isStrictDescendant(of: folder) {
            let child = folder + "/" + key.dropFirst(folder.count + 1).prefix { $0 != "/" }
            if !present.contains(child) { levels[key] = nil; cloudOnly[key] = nil }
        }
        levels[folder] = frame.finishedEntries()
        cloudOnly[folder] = frame.cloudOnly
    }

    /// Drops what the index kept at and below `folder`.
    private mutating func forget(inside folder: String, includingItself: Bool) {
        for key in Array(levels.keys) where key.isStrictDescendant(of: folder) || (includingItself && key == folder) {
            levels[key] = nil
            cloudOnly[key] = nil
        }
    }

    /// Adds a folder's change to every stored folder above it, up to the root, keeping each list largest first.
    private mutating func resizeAncestors(of folder: String, by delta: Int64, cloudOnly cloudDelta: CloudOnly) {
        let rootKey = Self.key(root)
        guard folder != rootKey else {
            size = total(of: rootKey)
            return
        }
        var child = folder
        while child != rootKey, child.count > 1 {
            let parent = (child as NSString).deletingLastPathComponent
            guard var entries = levels[parent] else { break }
            if let position = entries.firstIndex(where: { $0.url.map(Self.key) == child }) {
                entries[position].size += delta
                entries[position].cloudOnly += cloudDelta
                if entries[position].size <= 0 { entries.remove(at: position) }
            } else if let other = entries.firstIndex(where: { $0.kind == .other }) {
                entries[other].size += delta
                entries[other].cloudOnly += cloudDelta
            } else if total(of: child) > 0 {
                entries.append(Entry(url: URL(filePath: child, directoryHint: .isDirectory), name: (child as NSString).lastPathComponent,
                                     size: total(of: child), kind: .folder, isInCloud: isInCloud(child), cloudOnly: cloudOnly[child] ?? CloudOnly()))
            }
            entries.sort { ($0.kind == .other ? 1 : 0, -$0.size, $0.name) < ($1.kind == .other ? 1 : 0, -$1.size, $1.name) }
            levels[parent] = entries
            cloudOnly[parent] = (cloudOnly[parent] ?? CloudOnly()) + cloudDelta
            child = parent
        }
        size += delta
    }
}
