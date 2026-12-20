import Darwin
import Foundation
import os

extension SpaceIndex {
    /// How `build` reads the tree. The defaults suit the app; tests change them.
    struct BuildOptions: Sendable {
        /// Threads reading folders at once; nil picks `ScanThreads.count` for the root's volume.
        var threads: Int?
        /// A folder whose listing has returned nothing for this long is given up and counted as unreadable, so one stuck
        /// folder (a File Provider or network folder that never answers) can't hold the scan.
        var stallTimeout: Duration = .seconds(20)
        /// How often the calling thread reports progress, checks for cancellation and looks for stalled folders.
        var checkInterval: Duration = .milliseconds(100)
        /// Called on the reading thread with each folder's path just before it is listed.
        var willList: (@Sendable (String) -> Void)?

        /// Nothing heard from a reading thread for more than `limit` nanoseconds. The thread may stamp its heartbeat after
        /// `now` was read, which is not a stall.
        static func hasStalled(lastHeard: UInt64, now: UInt64, limit: UInt64) -> Bool {
            now > lastHeard && now - lastHeard > limit
        }
    }
}

/// How many threads read folders at once in a walk of `path`'s volume: one per core, at most eight, on a built-in
/// solid-state disk; one on a hard disk (a Fusion Drive has one), a removable or external disk, a network volume or a
/// disk whose kind macOS doesn't report, where reads at once only make the heads jump (`VolumeFacts`, as Duplicates
/// picks its readers). Looked up once per mounted disk.
enum ScanThreads {
    static let most = 8
    private static let byVolume = OSAllocatedUnfairLock(initialState: [String: Int]())

    static func count(for path: String) -> Int {
        var volume = statfs()
        guard statfs(path, &volume) == 0 else { return 1 }
        let mountPoint = withUnsafeBytes(of: volume.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        let device = withUnsafeBytes(of: volume.f_mntfromname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        // Another disk mounted at the same place later is another key.
        let key = mountPoint + "\0" + device
        if let known = byVolume.withLock({ $0[key] }) { return known }
        let threads = count(for: VolumeFacts.of(URL(filePath: mountPoint, directoryHint: .isDirectory)))
        byVolume.withLock { $0[key] = threads }
        return threads
    }

    static func count(for facts: VolumeFacts, cores: Int = ProcessInfo.processInfo.activeProcessorCount) -> Int {
        let isFast = facts.isLocal == true && facts.isInternal == true && facts.isRemovable == false && facts.medium == .solidState
        return isFast ? max(1, min(cores, most)) : 1
    }
}

/// `URLResourceKey.isPackageKey` for a folder a walk reached, without asking Launch Services about every folder (about
/// 70 µs each, a quarter of a home scan): only a folder Finder's rules call a package (`FinderRules.PackageCheck`) is
/// confirmed with it. On the 495,000 folders of a home folder and /Applications that were not inside a package, those
/// rules missed none Launch Services called a package. One per thread.
struct PackageTest {
    private var finder = FinderRules.PackageCheck()

    mutating func isPackage(_ item: FileWalk.Item, url: URL) -> Bool {
        finder.isPackage(name: item.name, path: item.cPath, mayHaveFinderInfo: item.mayHaveExtendedAttributes)
            && (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }
}

/// A folder of the tree `SpaceWalk` measures.
private final class SpaceFolder {
    let parent: SpaceFolder?
    let url: URL
    let name: String
    let isPackage: Bool
    let isIgnored: Bool
    let holdsIgnored: Bool
    let isInCloud: Bool
    /// Device and inode the folder had when its parent was listed; nil for the root.
    let identity: (dev_t, UInt64)?
    /// 1 for the root, as `FileWalk.Item.level` counts its children.
    let level: Int
    /// Read only by the thread that lists the folder, then dropped.
    var path: [CChar]
    /// Inodes from the root down to this folder, for `FileWalk`'s loop check. Dropped once listed.
    var lineage: [UInt64]

    // Everything below is guarded by the walk's lock.
    var frame: SpaceIndex.Frame
    var isListed = false
    var isAbandoned = false
    /// Child folders not yet complete.
    var pending = 0
    /// Files here whose data may also be elsewhere; their sizes wait until owners are chosen.
    var sharedCount = 0
    var sharedBytes: Int64 = 0
    /// Complete child folders whose totals still wait for shared files.
    var deferred: [SpaceFolder] = []
    /// The most this folder can hold once shared files are settled.
    var upperBound: Int64 = 0
    var keepsEntries = true

    init(parent: SpaceFolder?, url: URL, name: String, isPackage: Bool, isIgnored: Bool, holdsIgnored: Bool, isInCloud: Bool,
         identity: (dev_t, UInt64)?, level: Int, path: [CChar], lineage: [UInt64]) {
        self.parent = parent
        self.url = url
        self.name = name
        self.isPackage = isPackage
        self.isIgnored = isIgnored
        self.holdsIgnored = holdsIgnored
        self.isInCloud = isInCloud
        self.identity = identity
        self.level = level
        self.path = path
        self.lineage = lineage
        frame = SpaceIndex.Frame(url: url, isPackage: isPackage, isIgnored: isIgnored, holdsIgnored: holdsIgnored, isInCloud: isInCloud)
    }

    /// Only folders holding an ignored item check their children, so a walk without one compares nothing.
    func ignores(_ child: URL, _ exclusions: Exclusions) -> Bool { isIgnored || (holdsIgnored && exclusions.excludes(child)) }
}

/// The tree walk behind `SpaceIndex.build`: a pool of threads lists one folder at a time each (`FileWalk.FolderReader`,
/// so the same rules as `FileWalk.walk`), taking the most recently found folder first. A folder whose children are all
/// complete is folded into its parent, as a depth-first walk closes it, so memory stays small.
///
/// Data reached through several paths (hard links, whole APFS clones of at least `SharedFiles.smallestCheckedClone`) is
/// set aside while walking. Once every folder is read, each piece goes to the path that sorts first by its bytes, and the
/// folders that held such files are folded last. Totals, kept levels and their order are therefore the same whatever the
/// number of threads or the order folders finish in. A folder holding shared files keeps its largest children only while
/// it may still reach `minimumStoredSize`.
private final class SpaceWalk: @unchecked Sendable {
    private struct SharedKey: Hashable {
        let device: dev_t
        let id: UInt64
        let isClone: Bool
    }

    private struct Shared {
        let key: SharedKey
        /// The file's path bytes, without a NUL.
        let path: [CChar]
        let size: Int64
        let folder: SpaceFolder
    }

    /// What a thread found in one folder.
    private struct Found {
        var frame: SpaceIndex.Frame
        var children: [SpaceFolder] = []
        var shared: [Shared] = []
        var items = 0
        var bytes: Int64 = 0
        var device: dev_t = 0
    }

    private final class Worker: @unchecked Sendable {
        /// When the worker last heard from the kernel, in `CLOCK_UPTIME_RAW` nanoseconds.
        let heartbeat = OSAllocatedUnfairLock(initialState: UInt64(0))
        /// Guarded by the walk's lock.
        var folder: SpaceFolder?
        var isRetired = false
    }

    private let rootFolder: SpaceFolder
    private let minimumStoredSize: Int64
    private let exclusions: Exclusions
    private let cloudFolders: Set<String>
    private let options: SpaceIndex.BuildOptions
    private let threadLimit: Int
    private let qos = qos_class_self()
    private let finished = DispatchSemaphore(value: 0)

    private let condition = NSCondition()
    // Guarded by `condition`:
    private var index: SpaceIndex
    private var queue: [SpaceFolder] = []
    private var workers: [Worker] = []
    private var idle = 0
    private var isDone = false
    private var rootDevice: dev_t = 0
    private var shared: [Shared] = []
    private var items = 0
    private var bytes: Int64 = 0
    private var lastFolder: URL?
    /// Levels folded folders keep, not sorted yet.
    private var toStore: [(URL, SpaceIndex.Frame)] = []
    /// Workers sorting levels they took from `toStore`.
    private var storing = 0
    /// Sorted levels by `SpaceIndex.key`, with the placeholders inside each.
    private let stored = OSAllocatedUnfairLock(initialState: [String: ([SpaceIndex.Entry], CloudOnly)]())

    init(index: SpaceIndex, isPackage: Bool, minimumStoredSize: Int64, exclusions: Exclusions, options: SpaceIndex.BuildOptions) {
        let root = index.root
        self.index = index
        self.minimumStoredSize = minimumStoredSize
        self.exclusions = exclusions
        self.options = options
        cloudFolders = Set(index.cloudRoots)
        threadLimit = max(1, options.threads ?? ScanThreads.count(for: root.path(percentEncoded: false)))
        rootFolder = SpaceFolder(parent: nil, url: root, name: root.lastPathComponent, isPackage: isPackage,
                                 isIgnored: exclusions.excludes(root), holdsIgnored: exclusions.hasExcludedItems(inside: root),
                                 isInCloud: index.isInCloud(SpaceIndex.key(root)), identity: nil, level: 1,
                                 path: FileWalk.PathBuffer(root.path(percentEncoded: false)).bytes, lineage: [])
    }

    /// Walks the tree and returns the index, reporting progress about ten times a second. When the calling task is
    /// cancelled, the folders not read yet count as empty.
    func run(progress: (@Sendable (Int, Int64, String) -> Void)?) -> SpaceIndex {
        condition.lock()
        queue = [rootFolder]
        spawnWorker()
        condition.unlock()

        var reported = -1
        let interval = Self.nanoseconds(options.checkInterval)
        while finished.wait(timeout: .now() + .nanoseconds(Int(clamping: interval))) == .timedOut {
            condition.lock()
            if Task.isCancelled { stopAll() }
            retireStalledWorkers()
            let snapshot = (items, bytes, lastFolder)
            condition.unlock()
            if let progress, snapshot.0 != reported, let folder = snapshot.2 {
                reported = snapshot.0
                progress(snapshot.0, snapshot.1, folder.abbreviatedPath)
            }
        }
        condition.lock()
        defer { condition.unlock() }
        // Workers may still be sorting levels they took.
        while storing > 0 { condition.wait() }
        settleShared()
        store(toStore)
        toStore = []
        for (key, level) in stored.withLock({ $0 }) {
            index.levels[key] = level.0
            index.cloudOnly[key] = level.1
        }
        let root = rootFolder.frame
        index.levels[SpaceIndex.key(rootFolder.url)] = root.finishedEntries()
        index.cloudOnly[SpaceIndex.key(rootFolder.url)] = root.cloudOnly
        index.size = root.size
        progress?(items, index.size, rootFolder.url.abbreviatedPath)
        return index
    }

    // MARK: Threads

    /// Call with the lock held.
    private func spawnWorker() {
        let worker = Worker()
        workers.append(worker)
        let thread = Thread { [self] in work(worker) }
        thread.qualityOfService = Self.quality(qos)
        thread.start()
    }

    private static func quality(_ qos: qos_class_t) -> QualityOfService {
        switch qos {
        case QOS_CLASS_USER_INTERACTIVE: .userInteractive
        case QOS_CLASS_USER_INITIATED: .userInitiated
        case QOS_CLASS_UTILITY: .utility
        case QOS_CLASS_BACKGROUND: .background
        default: .default
        }
    }

    private func work(_ worker: Worker) {
        FileFacts.withoutMaterializing {
            let reader = FileWalk.FolderReader()
            let path = FileWalk.PathBuffer("/")
            var packages = PackageTest()
            while let (folder, device) = next(for: worker) {
                let found = list(folder, rootDevice: device, reader: reader, path: path, packages: &packages, worker: worker)
                let levels = finish(folder, found: found, worker: worker)
                guard !levels.isEmpty else { continue }
                store(levels)
                condition.lock()
                storing -= 1
                if storing == 0 { condition.broadcast() }
                condition.unlock()
            }
        }
    }

    private func next(for worker: Worker) -> (SpaceFolder, dev_t)? {
        condition.lock()
        defer { condition.unlock() }
        while true {
            if worker.isRetired || isDone { return nil }
            if let folder = queue.popLast() {
                worker.folder = folder
                worker.heartbeat.withLock { $0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }
                return (folder, rootDevice)
            }
            idle += 1
            condition.wait()
            idle -= 1
        }
    }

    /// Gives up the folders of workers that have heard nothing for `stallTimeout`, and puts a new worker in each one's
    /// place. The stuck thread ends whenever its call returns. Call with the lock held.
    private func retireStalledWorkers() {
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let limit = Self.nanoseconds(options.stallTimeout)
        for worker in workers {
            guard let folder = worker.folder, Self.hasStalled(lastHeard: worker.heartbeat.withLock { $0 }, now: now, limit: limit)
            else { continue }
            worker.isRetired = true
            worker.folder = nil
            workers.removeAll { $0 === worker }
            abandon(folder)
            if !queue.isEmpty, !isDone { spawnWorker() }
        }
    }

    private static func hasStalled(lastHeard: UInt64, now: UInt64, limit: UInt64) -> Bool {
        SpaceIndex.BuildOptions.hasStalled(lastHeard: lastHeard, now: now, limit: limit)
    }

    private static func nanoseconds(_ duration: Duration) -> UInt64 {
        let parts = duration.components
        return UInt64(max(0, parts.seconds)) * 1_000_000_000 + UInt64(max(0, parts.attoseconds) / 1_000_000_000)
    }

    /// Counts every folder not read yet as empty, so the walk ends now. Call with the lock held.
    private func stopAll() {
        let waiting = queue
        queue = []
        for folder in waiting { abandon(folder) }
        for worker in workers {
            if let folder = worker.folder {
                worker.folder = nil
                abandon(folder)
            }
        }
    }

    /// Call with the lock held.
    private func abandon(_ folder: SpaceFolder) {
        guard !folder.isListed else { return }
        folder.isAbandoned = true
        folder.isListed = true
        complete(folder)
    }

    // MARK: One folder

    /// Lists `folder` and measures its files, without the lock.
    private func list(_ folder: SpaceFolder, rootDevice: dev_t, reader: FileWalk.FolderReader, path: FileWalk.PathBuffer,
                      packages: inout PackageTest, worker: Worker) -> Found? {
        path.reset(to: folder.path)
        if let willList = options.willList { willList(path.withRoot { String(cString: $0) }) }
        let heartbeat = { worker.heartbeat.withLock { $0 = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) } }
        guard let listing = path.withRoot({ reader.list($0, expecting: folder.identity, heartbeat: heartbeat) }) else { return nil }
        let device = folder.parent == nil ? listing.device : rootDevice
        let lineage = folder.lineage.isEmpty ? [listing.inode] : folder.lineage
        var found = Found(frame: folder.frame, device: listing.device)
        _ = listing.forEachItem(under: path, prefix: path.rootLength, level: folder.level, rootDevice: device, ancestors: lineage,
                                skip: nil) { item, entry in
            found.items += 1
            switch item.kind {
            case .symlink: break
            case .directory:
                guard item.isEntered else {
                    // A placeholder folder stays in the cloud; one on another disk counts nothing here.
                    if CloudOnly.isPlaceholder(item.info) { found.frame.cloudOnly += .placeholder(item.info) }
                    break
                }
                let url = item.url
                let isPackage = folder.isPackage || packages.isPackage(item, url: url)
                let isIgnored = folder.ignores(url, exclusions)
                let isInCloud = folder.isInCloud || (!cloudFolders.isEmpty && cloudFolders.contains(item.path.lowercased()))
                found.children.append(SpaceFolder(
                    parent: folder, url: url, name: url.lastPathComponent, isPackage: isPackage, isIgnored: isIgnored,
                    holdsIgnored: !isIgnored && folder.holdsIgnored && exclusions.hasExcludedItems(inside: url), isInCloud: isInCloud,
                    identity: (entry.info.st_dev, entry.info.st_ino), level: folder.level + 1, path: path.bytes,
                    lineage: lineage + [entry.info.st_ino]))
            case .file:
                // Its data is only in the cloud: counted apart, never as a file of the folder.
                if CloudOnly.isPlaceholder(item.info) {
                    found.frame.cloudOnly += .placeholder(item.info)
                    break
                }
                let size = item.allocatedSize
                guard size > 0 else { break }
                if let key = Self.sharedKey(item, size: size) {
                    found.shared.append(Shared(key: key, path: path.bytes, size: size, folder: folder))
                    break
                }
                found.bytes += size
                found.frame.size += size
                // A URL only for files a folder lists: not package contents or empty files.
                if !folder.isPackage {
                    let url = item.url
                    found.frame.add(SpaceIndex.Entry(url: url, name: item.name, size: size, kind: .file,
                                                     isIgnored: folder.ignores(url, exclusions), isInCloud: folder.isInCloud))
                }
            }
            return true
        }
        return found
    }

    /// Hard-linked files by (device, inode), and files big enough to be checked that may be whole clones by
    /// (device, clone ID), as `SharedFiles` counts them; nil for a file whose data is its own.
    private static func sharedKey(_ item: FileWalk.Item, size: Int64) -> SharedKey? {
        if size >= SharedFiles.smallestCheckedClone, let clone = item.cloneID {
            return SharedKey(device: item.info.st_dev, id: clone, isClone: true)
        }
        return item.info.st_nlink > 1 ? SharedKey(device: item.info.st_dev, id: item.info.st_ino, isClone: false) : nil
    }

    /// Sorts the levels folded folders keep and adds them to `stored`, without the walk's lock.
    private func store(_ levels: [(URL, SpaceIndex.Frame)]) {
        guard !levels.isEmpty else { return }
        let finished = levels.map { (SpaceIndex.key($0.0), $0.1.finishedEntries(), $0.1.cloudOnly) }
        stored.withLock { stored in
            for (key, entries, cloudOnly) in finished { stored[key] = (entries, cloudOnly) }
        }
    }

    /// Takes in what a worker found in `folder`, and returns the levels to `store`.
    private func finish(_ folder: SpaceFolder, found: Found?, worker: Worker) -> [(URL, SpaceIndex.Frame)] {
        condition.lock()
        defer { condition.unlock() }
        record(folder, found: found, worker: worker)
        let levels = toStore
        toStore = []
        if !levels.isEmpty { storing += 1 }
        return levels
    }

    /// Call with the lock held.
    private func record(_ folder: SpaceFolder, found: Found?, worker: Worker) {
        if worker.folder === folder { worker.folder = nil }
        // Given up while it was read (stalled or cancelled): already counted as empty.
        guard !folder.isAbandoned else { return }
        folder.isListed = true
        folder.path = []
        folder.lineage = []
        guard let found else {
            complete(folder)
            return
        }
        if folder.parent == nil { rootDevice = found.device }
        folder.frame = found.frame
        items += found.items
        bytes += found.bytes
        lastFolder = folder.url
        shared += found.shared
        folder.sharedCount += found.shared.count
        folder.sharedBytes += found.shared.reduce(0) { $0 + $1.size }
        folder.pending += found.children.count
        guard !found.children.isEmpty else {
            complete(folder)
            return
        }
        // The first child listed is read first.
        queue.append(contentsOf: found.children.reversed())
        // This worker takes one; idle ones and new ones the rest, up to the limit.
        let more = min(found.children.count - 1 - idle, threadLimit - workers.count)
        if more > 0 { for _ in 0 ..< more { spawnWorker() } }
        if idle > 0 { found.children.count == 1 ? condition.signal() : condition.broadcast() }
    }

    // MARK: Totals

    /// Folds a folder whose children are all complete into its parent, and the parent too when that was its last child.
    /// A folder that holds shared files, directly or below, waits for `settleShared`. Call with the lock held.
    private func complete(_ folder: SpaceFolder) {
        var folder = folder
        while let parent = folder.parent {
            if folder.sharedCount > 0 || !folder.deferred.isEmpty {
                folder.upperBound = folder.frame.size + folder.sharedBytes + folder.deferred.reduce(0) { $0 + $1.upperBound }
                if folder.isPackage || folder.upperBound < minimumStoredSize {
                    folder.keepsEntries = false
                    folder.frame.entries = []
                }
                parent.deferred.append(folder)
            } else {
                fold(folder, into: parent)
            }
            parent.pending -= 1
            guard parent.pending == 0, parent.isListed else { return }
            folder = parent
        }
        // The root is complete: every folder has been read.
        isDone = true
        condition.broadcast()
        finished.signal()
    }

    /// What a depth-first walk does when it leaves a folder. A level to keep is only noted: sorting it is left to
    /// `store`, outside the lock. Call with the lock held.
    private func fold(_ folder: SpaceFolder, into parent: SpaceFolder) {
        let frame = folder.frame
        if !folder.isPackage, frame.size >= minimumStoredSize { toStore.append((folder.url, frame)) }
        parent.frame.size += frame.size
        parent.frame.cloudOnly += frame.cloudOnly
        parent.frame.add(SpaceIndex.Entry(url: folder.url, name: folder.name, size: frame.size, kind: folder.isPackage ? .package : .folder,
                                          isIgnored: folder.isIgnored, isInCloud: folder.isInCloud, cloudOnly: frame.cloudOnly))
    }

    /// Gives each piece of shared data to the path that sorts first by its bytes, then folds the folders that waited for
    /// it, deepest first. Call with the lock held, once every folder is complete.
    private func settleShared() {
        var owners: [SharedKey: Int] = [:]
        for (position, file) in shared.enumerated() {
            if let current = owners[file.key], !Self.precedes(file.path, shared[current].path) { continue }
            owners[file.key] = position
        }
        for position in owners.values {
            let file = shared[position]
            let folder = file.folder
            folder.frame.size += file.size
            bytes += file.size
            guard folder.keepsEntries, !folder.isPackage else { continue }
            let url = (file.path + [0]).withUnsafeBufferPointer {
                URL(fileURLWithFileSystemRepresentation: $0.baseAddress!, isDirectory: false, relativeTo: nil)
            }
            let name = String(decoding: file.path.suffix(from: (file.path.lastIndex(of: 0x2F) ?? -1) + 1).map { UInt8(bitPattern: $0) },
                              as: UTF8.self)
            folder.frame.add(SpaceIndex.Entry(url: url, name: name, size: file.size, kind: .file,
                                              isIgnored: folder.ignores(url, exclusions), isInCloud: folder.isInCloud))
        }
        shared = []

        // Children before their parents: the reverse of a depth-first order.
        var order: [SpaceFolder] = []
        var stack = rootFolder.deferred
        while let folder = stack.popLast() {
            order.append(folder)
            stack += folder.deferred
        }
        for folder in order.reversed() {
            if let parent = folder.parent { fold(folder, into: parent) }
        }
    }

    /// Byte order of two paths, as `strcmp` sorts them.
    private static func precedes(_ lhs: [CChar], _ rhs: [CChar]) -> Bool {
        lhs.lexicographicallyPrecedes(rhs) { UInt8(bitPattern: $0) < UInt8(bitPattern: $1) }
    }
}

extension SpaceIndex {
    /// Builds the index with `SpaceWalk`. See `build`.
    static func walk(_ index: SpaceIndex, isPackage: Bool, minimumStoredSize: Int64, exclusions: Exclusions, options: BuildOptions,
                     progress: (@Sendable (Int, Int64, String) -> Void)?) -> SpaceIndex {
        SpaceWalk(index: index, isPackage: isPackage, minimumStoredSize: minimumStoredSize, exclusions: exclusions, options: options)
            .run(progress: progress)
    }
}
