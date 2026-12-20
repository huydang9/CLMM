import Foundation
import os

/// Something that reports the folders whose items changed under a root, as `FolderWatcher` does with FSEvents.
protocol ChangeWatcher: AnyObject, Sendable {
    /// False when watching could not start; nothing under the root is then remembered.
    func startWatching() -> Bool
    /// Hands on what is still held back, before a scan trusts what was remembered.
    func flushEvents()
    func stopWatching()
}

extension FolderWatcher: ChangeWatcher {
    func startWatching() -> Bool { start(since: nil) }
    func flushEvents() { flush() }
    func stopWatching() { stop() }
}

/// The digests of files compared by an earlier duplicate scan in this session, so a scan again reads only what changed.
///
/// A digest is reused only when all of these hold:
/// - the file has the same path, device, inode, size, modification time and status-change time (`st_ctime`, which no
///   program can set back, so content written with the old modification time restored still misses);
/// - its folder was watched (FSEvents) from before the digest was stored, without a break, and reported no change since;
///   the watcher's held-back events are handed on at the start of every scan;
/// - nothing made the change history unknown: dropped events, a moved or deleted root, or a watcher that could not start
///   clear everything, and a scan begun before such a clear neither reads nor stores digests.
///
/// Memory stays bounded: at most `capacity` files are remembered, and a finished scan forgets the files it did not see.
final class DuplicateHashCache: @unchecked Sendable {
    typealias MakeWatcher = @Sendable (_ root: String, _ handler: @escaping @Sendable (FolderWatcher.Batch) -> Void) -> any ChangeWatcher

    /// About 300 bytes each, so 15 MB at most.
    static let defaultCapacity = 50_000

    /// One scan's right to use the cache.
    struct Token: Sendable, Equatable {
        fileprivate let epoch: Int
        fileprivate let scan: Int
    }

    private struct Entry {
        let device: dev_t
        let inode: UInt64
        let size: Int64
        let modifiedNanos: Int64
        let changedNanos: Int64
        var sample: DuplicateFinder.Digest?
        var content: DuplicateFinder.Digest?
        var lastScan: Int

        func matches(_ file: DuplicateFinder.Candidate) -> Bool {
            device == file.device && inode == file.inode && size == file.size && modifiedNanos == file.modifiedNanos
                && changedNanos == file.changedNanos
        }
    }

    private struct State {
        /// Entries by folder (lowercased, as FSEvents names a folder) and then by file name.
        var folders: [String: [String: Entry]] = [:]
        var count = 0
        /// Goes up whenever everything is forgotten, so a scan that began before cannot store or reuse what it read.
        var epoch = 0
        var scan = 0
        /// Set from an FSEvents handler: the change history is unknown until watching starts over.
        var needsRestart = false
    }

    let capacity: Int
    private let makeWatcher: MakeWatcher
    private let state = OSAllocatedUnfairLock(initialState: State())
    /// Watchers by root, only touched by `begin` and `deinit`.
    private var watchers: [String: any ChangeWatcher] = [:]
    private let watchersLock = NSLock()

    init(capacity: Int = defaultCapacity, makeWatcher: @escaping MakeWatcher = { root, handler in FolderWatcher(root: root, handler: handler) }) {
        self.capacity = capacity
        self.makeWatcher = makeWatcher
    }

    deinit { watchers.values.forEach { $0.stopWatching() } }

    var count: Int { state.withLock { $0.count } }

    /// Starts a scan of `roots` (real paths): watches each one, from now on if it was not watched yet, and hands on what
    /// the watchers held back. Nil when FSEvents can't watch them all, and then nothing is reused or stored.
    func begin(roots: [String]) -> Token? {
        watchersLock.lock()
        defer { watchersLock.unlock() }
        let wanted = Set(roots.map { $0.trimmingSuffix("/") })
        let restart = state.withLock { state in
            defer { state.needsRestart = false }
            return state.needsRestart
        }
        // Stopped outside the state lock: stopping hands on held events, and the handler takes that lock.
        for (root, watcher) in watchers where restart || !wanted.contains(root) {
            watcher.stopWatching()
            watchers[root] = nil
            forget(under: root)
        }
        if restart { clear() }
        var started = true
        for root in wanted.sorted() {
            if let watcher = watchers[root] {
                watcher.flushEvents()
                continue
            }
            // Nothing is remembered under a root before its watcher runs.
            forget(under: root)
            let watcher = makeWatcher(root) { [weak self] batch in self?.receive(batch) }
            if watcher.startWatching() { watchers[root] = watcher } else { started = false }
        }
        guard started else { return nil }
        return state.withLock { state in
            // A watcher reported a break while starting: nothing is known for sure yet.
            guard !state.needsRestart else { return nil }
            state.scan += 1
            return Token(epoch: state.epoch, scan: state.scan)
        }
    }

    /// Ends a scan. A finished one forgets the files it didn't see, so memory follows the folders scanned last.
    func end(_ token: Token, completed: Bool) {
        guard completed else { return }
        state.withLock { state in
            guard state.epoch == token.epoch else { return }
            for (folder, entries) in state.folders {
                let kept = entries.filter { $0.value.lastScan == token.scan }
                state.count -= entries.count - kept.count
                state.folders[folder] = kept.isEmpty ? nil : kept
            }
        }
    }

    func sample(of file: DuplicateFinder.Candidate, token: Token) -> DuplicateFinder.Digest? { lookup(file, token: token)?.sample }

    func content(of file: DuplicateFinder.Candidate, token: Token) -> DuplicateFinder.Digest? { lookup(file, token: token)?.content }

    /// Remembers what was read of `file`; a digest left nil keeps what was stored before.
    func store(sample: DuplicateFinder.Digest? = nil, content: DuplicateFinder.Digest? = nil, of file: DuplicateFinder.Candidate, token: Token) {
        let (folder, name) = Self.split(file.path)
        state.withLock { state in
            guard state.epoch == token.epoch, !state.needsRestart else { return }
            if var entry = state.folders[folder]?[name], entry.matches(file) {
                entry.sample = sample ?? entry.sample
                entry.content = content ?? entry.content
                entry.lastScan = token.scan
                state.folders[folder]![name] = entry
                return
            }
            let replaces = state.folders[folder]?[name] != nil
            guard replaces || state.count < capacity else { return }
            if !replaces { state.count += 1 }
            state.folders[folder, default: [:]][name] = Entry(device: file.device, inode: file.inode, size: file.size,
                                                             modifiedNanos: file.modifiedNanos, changedNanos: file.changedNanos,
                                                             sample: sample, content: content, lastScan: token.scan)
        }
    }

    private func lookup(_ file: DuplicateFinder.Candidate, token: Token) -> Entry? {
        let (folder, name) = Self.split(file.path)
        return state.withLock { state in
            guard state.epoch == token.epoch, !state.needsRestart, var entry = state.folders[folder]?[name], entry.matches(file)
            else { return nil }
            entry.lastScan = token.scan
            state.folders[folder]![name] = entry
            return entry
        }
    }

    /// What a watcher reported: the files directly in each changed folder (or under it, for a deep change) are
    /// forgotten; lost events or a moved root forget everything until watching starts over.
    func receive(_ batch: FolderWatcher.Batch) {
        guard !batch.isIncomplete, !batch.rootChanged else {
            state.withLock { state in
                state.needsRestart = true
                state.folders = [:]
                state.count = 0
                state.epoch += 1
            }
            return
        }
        for change in batch.changes {
            let folder = change.path.trimmingSuffix("/").lowercased()
            if change.isDeep { forget(under: folder) } else {
                state.withLock { state in
                    if let removed = state.folders.removeValue(forKey: folder) { state.count -= removed.count }
                }
            }
        }
    }

    func clear() {
        state.withLock { state in
            state.folders = [:]
            state.count = 0
            state.epoch += 1
        }
    }

    private func forget(under root: String) {
        let path = root.trimmingSuffix("/").lowercased()
        state.withLock { state in
            for folder in state.folders.keys where folder == path || folder.hasPrefix(path + "/") {
                state.count -= state.folders.removeValue(forKey: folder)?.count ?? 0
            }
        }
    }

    private static func split(_ path: String) -> (folder: String, name: String) {
        let slash = path.lastIndex(of: "/") ?? path.startIndex
        return (String(path[..<slash]).lowercased(), String(path[path.index(after: slash)...]))
    }
}
