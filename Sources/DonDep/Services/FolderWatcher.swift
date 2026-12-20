import CoreServices
import Foundation

/// Watches a folder tree with an FSEvents stream and reports the folders whose items changed. Folder-level events (not
/// one per file) coalesced over `latency` keep it cheap; changes on other disks mounted inside are left out, as Space
/// Map never walks into them. The stream can start from an earlier event ID, so changes made while nobody watched (or
/// while the first scan ran) arrive too.
final class FolderWatcher: @unchecked Sendable {
    struct Batch: Sendable {
        var changes: [SpaceChange] = []
        /// Events were dropped (too many at once), so nothing is known for sure: scan again.
        var isIncomplete = false
        /// The watched folder itself was moved, renamed or deleted.
        var rootChanged = false
    }

    let root: String
    private let latency: CFTimeInterval
    private let handler: @Sendable (Batch) -> Void
    private let queue = DispatchQueue(label: "com.huydang.DonDep.space-map.live-updates")
    private let lock = NSLock()
    private var stream: FSEventStreamRef?
    /// Where the stream started, and the newest event it delivered since: where a later stream picks up.
    private var latestID: FSEventStreamEventId = 0

    init(root: String, latency: CFTimeInterval = 1, handler: @escaping @Sendable (Batch) -> Void) {
        self.root = root
        self.latency = latency
        self.handler = handler
    }

    deinit { stop() }

    /// The newest event ID now, to start a later stream from: changes after this moment are reported.
    static var now: FSEventStreamEventId { FSEventsGetCurrentEventId() }

    /// Starts watching, from `since` when given (an ID from `now` or `stop`). False when FSEvents refused.
    @discardableResult
    func start(since: FSEventStreamEventId? = nil) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard stream == nil else { return true }
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(),
                                           retain: nil, release: nil, copyDescription: nil)
        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, ids in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
            watcher.receive(paths: paths, flags: Array(UnsafeBufferPointer(start: flags, count: count)),
                            ids: Array(UnsafeBufferPointer(start: ids, count: count)))
        }
        let from = since ?? Self.now
        guard let created = FSEventStreamCreate(kCFAllocatorDefault, callback, &context, [root] as CFArray, from, latency, flags)
        else { return false }
        FSEventStreamSetDispatchQueue(created, queue)
        guard FSEventStreamStart(created) else {
            FSEventStreamInvalidate(created)
            FSEventStreamRelease(created)
            return false
        }
        stream = created
        latestID = from
        return true
    }

    /// Stops watching and returns the last event ID seen, to pick up from later.
    @discardableResult
    func stop() -> FSEventStreamEventId {
        lock.lock()
        let current = stream
        stream = nil
        lock.unlock()
        if let current {
            // Delivers what the latency still held, so nothing reported before stopping is lost.
            FSEventStreamFlushSync(current)
            FSEventStreamStop(current)
            FSEventStreamInvalidate(current)
            FSEventStreamRelease(current)
        }
        return lock.withLock { latestID }
    }

    /// Hands on the events the latency still holds, without stopping; returns once the handler has seen them. Not to be
    /// called from the handler, or at the same time as `stop`.
    func flush() {
        // Not under the lock: the handler takes it.
        guard let current = lock.withLock({ stream }) else { return }
        FSEventStreamFlushSync(current)
    }

    private func receive(paths: [String], flags: [FSEventStreamEventFlags], ids: [FSEventStreamEventId]) {
        if let last = ids.max() { lock.withLock { latestID = max(latestID, last) } }
        let batch = Self.batch(paths: paths, flags: flags, root: root)
        if !batch.changes.isEmpty || batch.isIncomplete || batch.rootChanged { handler(batch) }
    }

    /// What a list of events means for the folder: the changed folders on the root's own disk, or that events were lost.
    static func batch(paths: [String], flags: [FSEventStreamEventFlags], root: String,
                      device: (String) -> Int32? = FolderWatcher.device) -> Batch {
        var batch = Batch()
        let rootDevice = device(root)
        for (path, flag) in zip(paths, flags) {
            let has = { (wanted: Int) in flag & FSEventStreamEventFlags(wanted) != 0 }
            if has(kFSEventStreamEventFlagUserDropped) || has(kFSEventStreamEventFlagKernelDropped) {
                batch.isIncomplete = true
                continue
            }
            if has(kFSEventStreamEventFlagRootChanged) {
                batch.rootChanged = true
                continue
            }
            // Disks mounted or ejected inside, and the marker after replayed history, change nothing Space Map counted.
            if has(kFSEventStreamEventFlagMount) || has(kFSEventStreamEventFlagUnmount) || has(kFSEventStreamEventFlagHistoryDone) { continue }
            let folder = path.trimmingSuffix("/")
            // Only what lies on the root's disk; a folder that is gone counts where its nearest existing parent is.
            if let rootDevice, let here = device(folder), here != rootDevice { continue }
            batch.changes.append(SpaceChange(path: folder, isDeep: has(kFSEventStreamEventFlagMustScanSubDirs)))
        }
        return batch
    }

    /// The device of `path`, or of its nearest existing parent.
    static func device(_ path: String) -> Int32? {
        var current = path
        while !current.isEmpty {
            var info = stat()
            if lstat(current, &info) == 0 { return info.st_dev }
            guard current != "/" else { return nil }
            current = (current as NSString).deletingLastPathComponent
        }
        return nil
    }
}
