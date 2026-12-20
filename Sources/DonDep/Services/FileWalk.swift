import Darwin
import Foundation
import os

/// A physical walk of a folder tree, with the rules every measuring walk here follows: symbolic links are reported but
/// never followed, and folders on another volume, mount points (also of the same volume group, like
/// /System/Volumes/Data under /) and iCloud placeholders are reported but not entered.
///
/// Each folder is opened with `O_DIRECTORY | O_NOFOLLOW` and read with `getattrlistbulk(2)` (`FolderReader`), which
/// returns a batch of entries with every field `lstat` would give: allocated size (`st_blocks`, equal to
/// `totalFileAllocatedSize`), modification time, device, inode, link count and flags. On APFS the same call also gives
/// each file's clone ID, so measuring clones costs no call per file. A folder whose volume can't answer that way, or whose
/// listing breaks off, is read again with `readdir` and `lstat`, as `fts` did. (`fts` itself reads folders with
/// `getattrlistbulk` on macOS, so a plain walk is about as fast; the gain is in what comes with it.)
/// Items come depth first, a folder's contents right after it, in the order each folder lists them, as with `fts`.
/// Run it inside `FileFacts.withoutMaterializing`.
enum FileWalk {
    enum Kind { case directory, file, symlink }

    /// What a folder listing knows about a file's data being shared with an APFS clone.
    enum Clone: Equatable, Sendable {
        /// Not read with the listing: asked with one `getattrlist` when needed.
        case unknown
        /// Shares no blocks with another file, or the volume has no clones.
        case unshared
        /// May share blocks; files with the same ID are whole clones of each other.
        case id(UInt64)
    }

    struct Item {
        let kind: Kind
        /// False for folders the walk reports but does not go into.
        let isEntered: Bool
        /// 1 for the root's children, as `FileManager.DirectoryEnumerator.level`.
        let level: Int
        /// What `lstat` gives for the item.
        let info: stat
        /// Valid until `visit` returns.
        let cPath: UnsafePointer<CChar>
        /// False when the listing said the item has no extended attributes (so no Finder info either).
        let mayHaveExtendedAttributes: Bool
        fileprivate let nameStart: Int
        fileprivate let clone: Clone
        fileprivate let skip: UnsafeMutablePointer<Bool>?

        var path: String { String(cString: cPath) }
        var url: URL { URL(fileURLWithFileSystemRepresentation: cPath, isDirectory: kind == .directory, relativeTo: nil) }
        var allocatedSize: Int64 { info.allocatedSize }
        var modified: Date { info.modified }
        var name: String { String(cString: cName) }
        /// Valid until `visit` returns.
        var cName: UnsafePointer<CChar> { cPath + nameStart }

        /// `SharedFiles.cloneID` for this file, from the listing when it had it.
        var cloneID: UInt64? {
            switch clone {
            case .unshared: nil
            case let .id(id): id
            case .unknown: SharedFiles.cloneID(cPath)
            }
        }

        /// Leaves this folder's contents out of the walk (packages, hidden or ignored folders). Call it from `visit`.
        func skipDescendants() {
            if kind == .directory { skip?.pointee = true }
        }
    }

    /// Calls `visit` for every item under the folder `root`, not `root` itself, until `visit` returns false.
    /// Items that cannot be read or `lstat`ed are left out; a folder that cannot be opened is reported without contents.
    /// Returns false when something was left out that way (the root itself included), so a walk that must see
    /// everything (a search for a Git repository before removal) can fail closed. Folders skipped on purpose, other
    /// volumes, mount points and placeholders don't count, nor does a walk `visit` stopped.
    @discardableResult
    static func walk(_ root: URL, reader: FolderReader = FolderReader(), visit: (Item) -> Bool) -> Bool {
        let path = PathBuffer(root.path(percentEncoded: false))
        guard let top = path.withRoot({ reader.list($0, expecting: nil) }) else { return false }
        let skip = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
        defer { skip.deallocate() }
        var ancestors = [top.inode]
        var isComplete = true

        func descend(_ listing: Listing, prefix: Int, level: Int) -> Bool {
            if listing.unreadEntries > 0 { isComplete = false }
            return listing.forEachItem(under: path, prefix: prefix, level: level, rootDevice: top.device, ancestors: ancestors,
                                       skip: skip) { item, entry in
                skip.pointee = false
                guard visit(item) else { return false }
                guard item.isEntered, !skip.pointee else { return true }
                guard let inner = reader.list(item.cPath, expecting: (entry.info.st_dev, entry.info.st_ino)) else {
                    isComplete = false
                    return true
                }
                ancestors.append(entry.info.st_ino)
                defer { ancestors.removeLast() }
                return descend(inner, prefix: path.length, level: level + 1)
            }
        }
        _ = descend(top, prefix: path.rootLength, level: 1)
        return isComplete
    }

    /// One folder's entries, as `FolderReader` read them.
    struct Listing {
        struct Entry {
            var info: stat
            /// Where the name starts in `names`, and its length without the terminating NUL.
            var nameStart: Int32
            var nameLength: Int32
            var clone: Clone = .unknown
            /// A volume is mounted on this folder (its `info` is the mounted root's, as `lstat` gives).
            var isMountPoint = false
            var mayHaveExtendedAttributes = true

            var kind: Kind {
                switch info.st_mode & S_IFMT {
                case S_IFDIR: .directory
                case S_IFLNK: .symlink
                default: .file
                }
            }
        }

        /// The folder's own device and inode.
        var device: dev_t = 0
        var inode: UInt64 = 0
        /// The names, each followed by a NUL.
        var names: [CChar] = []
        var entries: [Entry] = []
        /// True when the folder was read with `readdir` and `lstat` instead of `getattrlistbulk`.
        var isFallback = false
        /// Entries the folder listed whose facts could not be read, so they are not in `entries`.
        var unreadEntries = 0

        /// Whether the walk goes into a folder entry: not when it is on another volume, a mount point or an iCloud
        /// placeholder.
        static func isEntered(_ entry: Entry, rootDevice: dev_t) -> Bool {
            entry.info.st_dev == rootDevice && entry.info.st_flags & UInt32(SF_DATALESS) == 0 && !entry.isMountPoint
        }

        /// Calls `body` with each entry as an item whose path is the first `prefix` bytes of `path`, "/" and the name,
        /// until `body` returns false. A folder that is one of `ancestors` (a loop of hard-linked folders) is left out, as
        /// `fts` did.
        func forEachItem(under path: PathBuffer, prefix: Int, level: Int, rootDevice: dev_t, ancestors: [UInt64],
                         skip: UnsafeMutablePointer<Bool>?, _ body: (Item, Entry) -> Bool) -> Bool {
            names.withUnsafeBufferPointer { names in
                for entry in entries {
                    let kind = entry.kind
                    var isEntered = false
                    if kind == .directory {
                        if entry.info.st_dev == rootDevice, ancestors.contains(entry.info.st_ino) { continue }
                        isEntered = Self.isEntered(entry, rootDevice: rootDevice)
                    }
                    let start = Int(entry.nameStart)
                    path.set(prefix: prefix, name: UnsafeBufferPointer(rebasing: names[start ..< start + Int(entry.nameLength)]))
                    let item = Item(kind: kind, isEntered: isEntered, level: level, info: entry.info, cPath: path.cPath,
                                    mayHaveExtendedAttributes: entry.mayHaveExtendedAttributes, nameStart: prefix + 1,
                                    clone: entry.clone, skip: skip)
                    if !body(item, entry) { return false }
                }
                return true
            }
        }
    }

    /// A path held as bytes, so walking deeper only writes a name after its folder's. The root is kept without trailing
    /// slashes, and "/" as an empty prefix, so no path ever holds "//". Not thread-safe: one per walk or thread.
    final class PathBuffer {
        private var storage: UnsafeMutablePointer<CChar>
        private var capacity = 1_024
        /// Bytes of the root, without its NUL; 0 for "/".
        private(set) var rootLength = 0
        /// Bytes of the current path, without its NUL.
        private(set) var length = 0

        init(_ root: String) {
            var trimmed = Substring(root)
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed = trimmed.dropLast() }
            storage = .allocate(capacity: capacity)
            reset(to: trimmed.utf8.map { CChar(bitPattern: $0) })
        }

        deinit { storage.deallocate() }

        /// The current path. Valid until the buffer changes.
        var cPath: UnsafePointer<CChar> { UnsafePointer(storage) }

        /// The current path as bytes, without its NUL.
        var bytes: [CChar] { Array(UnsafeBufferPointer(start: storage, count: length)) }

        /// Makes `path` (bytes without a NUL) the root.
        func reset(to path: [CChar]) {
            let count = path == [0x2F] ? 0 : path.count
            reserve(count + 1)
            path.withUnsafeBufferPointer { if count > 0 { storage.update(from: $0.baseAddress!, count: count) } }
            storage[count] = 0
            rootLength = count
            length = count
        }

        func withRoot<T>(_ body: (UnsafePointer<CChar>) -> T) -> T {
            rootLength == 0 ? body("/") : body(cPath)
        }

        /// The path of `name` in the folder made of the first `prefix` bytes.
        func set(prefix: Int, name: UnsafeBufferPointer<CChar>) {
            reserve(prefix + name.count + 2)
            storage[prefix] = 0x2F
            if let base = name.baseAddress { (storage + prefix + 1).update(from: base, count: name.count) }
            length = prefix + 1 + name.count
            storage[length] = 0
        }

        private func reserve(_ needed: Int) {
            guard needed > capacity else { return }
            let grown = max(needed, capacity * 2)
            let larger = UnsafeMutablePointer<CChar>.allocate(capacity: grown)
            larger.update(from: storage, count: capacity)
            storage.deallocate()
            storage = larger
            capacity = grown
        }
    }

    /// Reads folders with `getattrlistbulk`, reusing one buffer. Not thread-safe: one per thread.
    final class FolderReader {
        static let bufferSize = 128 * 1_024

        private let buffer = UnsafeMutableRawPointer.allocate(byteCount: FolderReader.bufferSize, alignment: 16)
        /// Cleared once a volume refuses the extended attributes (clone ID), for the rest of this reader's folders.
        private var asksForClones = true
        /// Tests turn it off to read every folder the fallback way.
        var usesBulk = true

        deinit { buffer.deallocate() }

        private static let common = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_ERROR)
            | attrgroup_t(ATTR_CMN_DEVID) | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_CHGTIME) | attrgroup_t(ATTR_CMN_ACCTIME) | attrgroup_t(ATTR_CMN_OWNERID) | attrgroup_t(ATTR_CMN_GRPID)
            | attrgroup_t(ATTR_CMN_ACCESSMASK) | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_FILEID)
        private static let directory = attrgroup_t(ATTR_DIR_ENTRYCOUNT) | attrgroup_t(ATTR_DIR_MOUNTSTATUS)
            | attrgroup_t(ATTR_DIR_ALLOCSIZE) | attrgroup_t(ATTR_DIR_IOBLOCKSIZE) | attrgroup_t(ATTR_DIR_DATALENGTH)
        private static let file = attrgroup_t(ATTR_FILE_LINKCOUNT) | attrgroup_t(ATTR_FILE_ALLOCSIZE)
            | attrgroup_t(ATTR_FILE_IOBLOCKSIZE) | attrgroup_t(ATTR_FILE_DEVTYPE) | attrgroup_t(ATTR_FILE_DATALENGTH)
        private static let extended = attrgroup_t(ATTR_CMNEXT_CLONEID) | attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        /// Common attributes an entry needs for a complete `stat`.
        private static let neededCommon = common & ~(attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_ERROR))

        /// Lists the folder at `path`, or returns nil when it cannot be opened, or when `expecting` (device, inode) is
        /// given and the folder there is another one (it was replaced since its parent was read). `heartbeat` is called
        /// after each batch the kernel returns, and every `heartbeatEntries` entries of a folder read the other way.
        func list(_ path: UnsafePointer<CChar>, expecting: (dev_t, UInt64)?, heartbeat: (() -> Void)? = nil) -> Listing? {
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var own = stat()
            guard fstat(fd, &own) == 0, expecting.map({ $0.0 == own.st_dev && $0.1 == own.st_ino }) ?? true else {
                close(fd)
                return nil
            }
            var listing = Listing(device: own.st_dev, inode: own.st_ino)
            if usesBulk, readBulk(fd, into: &listing, heartbeat: heartbeat) {
                close(fd)
                return listing
            }
            close(fd)
            // Read again from the start, the way `fts` did; readdir and getattrlistbulk must not share a descriptor.
            return readWithLstat(path, expecting: (own.st_dev, own.st_ino), heartbeat: heartbeat)
        }

        static let heartbeatEntries = 256

        /// False when the folder has to be read the other way.
        private func readBulk(_ fd: Int32, into listing: inout Listing, heartbeat: (() -> Void)?) -> Bool {
            var request = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: Self.common, volattr: 0,
                                   dirattr: Self.directory, fileattr: Self.file, forkattr: asksForClones ? Self.extended : 0)
            var hasRead = false
            while true {
                let options = UInt64(request.forkattr != 0 ? FSOPT_ATTR_CMN_EXTENDED : 0)
                let count = getattrlistbulk(fd, &request, buffer, Self.bufferSize, options)
                if count < 0 {
                    let error = errno
                    if error == EINTR { continue }
                    if !hasRead, request.forkattr != 0, error == EINVAL || error == ENOTSUP {
                        asksForClones = false
                        request.forkattr = 0
                        lseek(fd, 0, SEEK_SET)
                        continue
                    }
                    return false
                }
                hasRead = true
                heartbeat?()
                if count == 0 { return true }
                guard Self.parse(UnsafeRawBufferPointer(start: buffer, count: Self.bufferSize), records: Int(count), fd: fd, into: &listing)
                else { return false }
            }
        }

        /// Adds `records` records from the start of `batch` to `listing`, `fd` being the folder they came from. False
        /// when one is malformed or does not fit in `batch`.
        static func parse(_ batch: UnsafeRawBufferPointer, records: Int, fd: Int32, into listing: inout Listing) -> Bool {
            var offset = 0
            for _ in 0 ..< records {
                // Each record starts with its length.
                guard batch.count - offset >= 4 else { return false }
                let length = Int(batch.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                guard length >= 4 + MemoryLayout<attribute_set_t>.size, length <= batch.count - offset,
                      parse(UnsafeRawBufferPointer(rebasing: batch[offset ..< offset + length]), fd: fd, into: &listing) else { return false }
                offset += length
            }
            return true
        }

        /// Adds one record to `listing`. False when the record is malformed.
        private static func parse(_ record: UnsafeRawBufferPointer, fd: Int32, into listing: inout Listing) -> Bool {
            var cursor = Cursor(record: record, position: 4)
            guard let returned = cursor.read(attribute_set_t.self) else { return false }
            let common = returned.commonattr
            var error: UInt32 = 0
            if common & attrgroup_t(ATTR_CMN_ERROR) != 0 {
                guard let value = cursor.read(UInt32.self) else { return false }
                error = value
            }
            guard common & attrgroup_t(ATTR_CMN_NAME) != 0, let name = cursor.name() else { return false }
            if name.count <= 2, name.allSatisfy({ $0 == 0x2E }) { return true } // "." and ".."

            // Attributes come in the order of their bits; ones the volume did not return take no space.
            func take<T>(_ group: attrgroup_t, _ bit: Int32, _ type: T.Type) -> T? {
                group & attrgroup_t(bit) != 0 ? cursor.read(type) : nil
            }
            let device = take(common, ATTR_CMN_DEVID, dev_t.self)
            let type = take(common, ATTR_CMN_OBJTYPE, fsobj_type_t.self)
            let created = take(common, ATTR_CMN_CRTIME, timespec.self)
            let modified = take(common, ATTR_CMN_MODTIME, timespec.self)
            let changed = take(common, ATTR_CMN_CHGTIME, timespec.self)
            let accessed = take(common, ATTR_CMN_ACCTIME, timespec.self)
            let owner = take(common, ATTR_CMN_OWNERID, uid_t.self)
            let group = take(common, ATTR_CMN_GRPID, gid_t.self)
            let access = take(common, ATTR_CMN_ACCESSMASK, UInt32.self)
            let flags = take(common, ATTR_CMN_FLAGS, UInt32.self)
            let fileID = take(common, ATTR_CMN_FILEID, UInt64.self)

            let isDirectory = type == VDIR.rawValue
            var complete = error == 0 && common & Self.neededCommon == Self.neededCommon
            var linkCount: UInt32?, allocated: Int64?, blockSize: UInt32?, deviceType: UInt32?, length: Int64?
            var mountStatus: UInt32 = 0
            if isDirectory {
                let entries = take(returned.dirattr, ATTR_DIR_ENTRYCOUNT, UInt32.self)
                mountStatus = take(returned.dirattr, ATTR_DIR_MOUNTSTATUS, UInt32.self) ?? 0
                allocated = take(returned.dirattr, ATTR_DIR_ALLOCSIZE, Int64.self)
                blockSize = take(returned.dirattr, ATTR_DIR_IOBLOCKSIZE, UInt32.self)
                length = take(returned.dirattr, ATTR_DIR_DATALENGTH, Int64.self)
                // APFS gives a folder as many links as entries plus "." and "..", which is what `lstat` reports.
                linkCount = entries.map { $0 &+ 2 }
                deviceType = 0
                complete = complete && returned.dirattr & Self.directory == Self.directory
            } else {
                linkCount = take(returned.fileattr, ATTR_FILE_LINKCOUNT, UInt32.self)
                allocated = take(returned.fileattr, ATTR_FILE_ALLOCSIZE, Int64.self)
                blockSize = take(returned.fileattr, ATTR_FILE_IOBLOCKSIZE, UInt32.self)
                deviceType = take(returned.fileattr, ATTR_FILE_DEVTYPE, UInt32.self)
                length = take(returned.fileattr, ATTR_FILE_DATALENGTH, Int64.self)
                complete = complete && returned.fileattr & Self.file == Self.file
            }
            let cloneID = take(returned.forkattr, ATTR_CMNEXT_CLONEID, UInt64.self)
            let extendedFlags = take(returned.forkattr, ATTR_CMNEXT_EXT_FLAGS, UInt64.self)
            guard !cursor.isBroken else { return false }

            let typeBits: mode_t? = switch type {
            case VREG.rawValue: S_IFREG
            case VDIR.rawValue: S_IFDIR
            case VLNK.rawValue: S_IFLNK
            case VBLK.rawValue: S_IFBLK
            case VCHR.rawValue: S_IFCHR
            case VSOCK.rawValue: S_IFSOCK
            case VFIFO.rawValue: S_IFIFO
            default: nil
            }
            let nameStart = listing.names.count
            listing.names.append(contentsOf: name)
            listing.names.append(0)
            var entry = Listing.Entry(info: stat(), nameStart: Int32(nameStart), nameLength: Int32(name.count))
            let isMountPoint = isDirectory && mountStatus & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0
            // A mount point or a firmlink is listed with the attributes of the folder underneath, not of what `lstat` reaches.
            if complete, let typeBits, let device, let created, let modified, let changed, let accessed, let owner, let group,
               let access, let flags, let fileID, let linkCount, let allocated, let blockSize, let deviceType, let length,
               !isMountPoint, flags & UInt32(SF_FIRMLINK) == 0 {
                entry.info.st_dev = device
                entry.info.st_mode = typeBits | mode_t(truncatingIfNeeded: access) & ~S_IFMT
                entry.info.st_nlink = UInt16(clamping: linkCount)
                entry.info.st_ino = fileID
                entry.info.st_uid = owner
                entry.info.st_gid = group
                entry.info.st_rdev = dev_t(bitPattern: deviceType)
                entry.info.st_atimespec = accessed
                entry.info.st_mtimespec = modified
                entry.info.st_ctimespec = changed
                entry.info.st_birthtimespec = created
                entry.info.st_size = off_t(length)
                entry.info.st_blocks = blkcnt_t((allocated + 511) / 512)
                entry.info.st_blksize = blksize_t(bitPattern: blockSize)
                entry.info.st_flags = flags
                if let cloneID, let extendedFlags {
                    entry.clone = extendedFlags & UInt64(EF_MAY_SHARE_BLOCKS) != 0 ? .id(cloneID) : .unshared
                }
            } else {
                // Asked on its own, as `fts` would: an entry the listing could not describe fully, or described as
                // something other than what its path reaches.
                let found = listing.names.withUnsafeBufferPointer {
                    fstatat(fd, $0.baseAddress! + nameStart, &entry.info, AT_SYMLINK_NOFOLLOW)
                }
                guard found == 0 else {
                    listing.names.removeSubrange(nameStart...)
                    listing.unreadEntries += 1
                    return true
                }
            }
            entry.isMountPoint = isMountPoint
            if let extendedFlags { entry.mayHaveExtendedAttributes = extendedFlags & UInt64(EF_NO_XATTRS) == 0 }
            listing.entries.append(entry)
            return true
        }

        /// `readdir` and `lstat` for each entry: the old way, for folders `getattrlistbulk` cannot read.
        private func readWithLstat(_ path: UnsafePointer<CChar>, expecting: (dev_t, UInt64), heartbeat: (() -> Void)?) -> Listing? {
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else { return nil }
            var own = stat()
            guard fstat(fd, &own) == 0, own.st_dev == expecting.0, own.st_ino == expecting.1, let folder = fdopendir(fd) else {
                close(fd)
                return nil
            }
            defer { closedir(folder) }
            var listing = Listing(device: own.st_dev, inode: own.st_ino, isFallback: true)
            var read = 0
            while true {
                // readdir returns nil both at the end and on an error, which only errno tells apart.
                errno = 0
                guard let found = readdir(folder) else {
                    if errno != 0 { listing.unreadEntries += 1 }
                    break
                }
                read += 1
                if read.isMultiple(of: Self.heartbeatEntries) { heartbeat?() }
                let count = Int(found.pointee.d_namlen)
                let name = withUnsafeBytes(of: found.pointee.d_name) { Array($0.bindMemory(to: CChar.self).prefix(count)) }
                if name.count <= 2, name.allSatisfy({ $0 == 0x2E }) { continue }
                var info = stat()
                guard (name + [0]).withUnsafeBufferPointer({ fstatat(dirfd(folder), $0.baseAddress!, &info, AT_SYMLINK_NOFOLLOW) }) == 0
                else {
                    listing.unreadEntries += 1
                    continue
                }
                listing.entries.append(Listing.Entry(info: info, nameStart: Int32(listing.names.count), nameLength: Int32(count)))
                listing.names.append(contentsOf: name)
                listing.names.append(0)
            }
            return listing
        }
    }

    /// Reads one `getattrlistbulk` record from the front, never past its end.
    private struct Cursor {
        let record: UnsafeRawBufferPointer
        var position: Int
        private(set) var isBroken = false

        mutating func read<T>(_: T.Type) -> T? {
            guard !isBroken, record.count - position >= MemoryLayout<T>.size else {
                isBroken = true
                return nil
            }
            defer { position += MemoryLayout<T>.size }
            return record.loadUnaligned(fromByteOffset: position, as: T.self)
        }

        /// The bytes of the name an `attrreference_t` points to, without the NUL; nil when it lies outside the record.
        /// Valid while the record is.
        mutating func name() -> UnsafeBufferPointer<CChar>? {
            let start = position
            guard let reference = read(attrreference_t.self), let base = record.baseAddress else { return nil }
            let from = start + Int(reference.attr_dataoffset), count = Int(reference.attr_length)
            guard reference.attr_dataoffset > 0, count > 0, from + count <= record.count else { return nil }
            let bytes = UnsafeBufferPointer(start: (base + from).assumingMemoryBound(to: CChar.self), count: count)
            let end = bytes.firstIndex(of: 0) ?? count
            guard end > 0 else { return nil }
            return UnsafeBufferPointer(rebasing: bytes[..<end])
        }
    }
}

extension stat {
    /// Bytes on disk, the same number as `URLResourceKey.totalFileAllocatedSizeKey`.
    var allocatedSize: Int64 { Int64(st_blocks) * 512 }
    var modified: Date { Date(timeIntervalSince1970: Double(st_mtimespec.tv_sec) + Double(st_mtimespec.tv_nsec) / 1_000_000_000) }
}

/// Data that more than one path points at, so that one walk counts it once: hard links by (device, inode) and, when
/// `includesClones`, APFS clones by (device, content identifier). APFS gives a clone a new content identifier as soon as
/// either copy is written, so an equal identifier means all data is still shared; partly shared clones count in full.
///
/// The first path a walk reaches gets the size and later paths add 0, so totals are the space the data really takes
/// (which path carries it depends on walk order; `SpaceIndex.build` instead gives it to the first path by name). Only
/// files with more than one link, or that may share blocks, are remembered, which keeps memory small. Thread-safe, so
/// parallel measurements can share one.
///
/// Only files of at least `smallestCheckedClone` are checked for clones: on most trees that skips most files but little
/// of the space. A `FileWalk` item brings its clone ID from the folder listing; a single path costs one `getattrlist`.
final class SharedFiles: Sendable {
    private struct Key: Hashable {
        let device: dev_t
        let id: UInt64
        let isClone: Bool
    }

    static let smallestCheckedClone: Int64 = 65_536

    let includesClones: Bool
    private let seen = OSAllocatedUnfairLock(initialState: Set<Key>())

    init(includesClones: Bool = false) { self.includesClones = includesClones }

    /// `size` the first time a walk reaches this file's data, 0 afterwards.
    func countedSize(_ size: Int64, info: stat, path: UnsafePointer<CChar>) -> Int64 {
        countedSize(size, info: info) { Self.cloneID(path) }
    }

    func countedSize(of item: FileWalk.Item) -> Int64 { countedSize(item.allocatedSize, info: item.info) { item.cloneID } }

    private func countedSize(_ size: Int64, info: stat, cloneID: () -> UInt64?) -> Int64 {
        guard size > 0 else { return size }
        if info.st_nlink > 1, !isFirstLink(device: info.st_dev, inode: info.st_ino) { return 0 }
        if includesClones, size >= Self.smallestCheckedClone, let clone = cloneID(),
           !insert(Key(device: info.st_dev, id: clone, isClone: true)) { return 0 }
        return size
    }

    /// True for the first path of a hard-linked file, false for its other links.
    func isFirstLink(device: dev_t, inode: UInt64) -> Bool { insert(Key(device: device, id: inode, isClone: false)) }

    private func insert(_ key: Key) -> Bool { seen.withLock { $0.insert(key).inserted } }

    /// The content identifier (`URLResourceKey.fileContentIdentifierKey`) of a file that may share blocks with a clone,
    /// read with one `getattrlist`; nil for files that share nothing or on volumes without clones.
    static func cloneID(_ path: UnsafePointer<CChar>) -> UInt64? {
        let wanted = attrgroup_t(ATTR_CMNEXT_CLONEID) | attrgroup_t(ATTR_CMNEXT_EXT_FLAGS)
        var request = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0, commonattr: attrgroup_t(ATTR_CMN_RETURNED_ATTRS),
                               volattr: 0, dirattr: 0, fileattr: 0, forkattr: wanted)
        return withUnsafeTemporaryAllocation(byteCount: 64, alignment: 8) { buffer in
            guard getattrlist(path, &request, buffer.baseAddress, buffer.count, UInt32(FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED)) == 0
            else { return nil }
            // u_int32_t length, attribute_set_t (common, volume, directory, file, extended), then clone ID and flags.
            let returned = buffer.loadUnaligned(fromByteOffset: 20, as: attrgroup_t.self)
            guard returned & wanted == wanted,
                  buffer.loadUnaligned(fromByteOffset: 32, as: UInt64.self) & UInt64(EF_MAY_SHARE_BLOCKS) != 0 else { return nil }
            return buffer.loadUnaligned(fromByteOffset: 24, as: UInt64.self)
        }
    }
}
