import Darwin
import Foundation

/// What `lstat` reports for one path. Captured when an item is found and compared again right before removal,
/// so DonDep never removes something that was replaced or changed after you reviewed it.
struct Fingerprint: Equatable, Sendable {
    let device: Int32
    let inode: UInt64
    let isDirectory: Bool
    let isSymlink: Bool
    let isRegularFile: Bool
    let size: Int64
    let modifiedNanos: Int64
    let uid: uid_t
    let flags: UInt32
    let linkCount: UInt16

    init?(path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        let type = info.st_mode & S_IFMT
        device = info.st_dev
        inode = info.st_ino
        isDirectory = type == S_IFDIR
        isSymlink = type == S_IFLNK
        isRegularFile = type == S_IFREG
        size = Int64(info.st_size)
        modifiedNanos = Int64(info.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(info.st_mtimespec.tv_nsec)
        uid = info.st_uid
        flags = info.st_flags
        linkCount = info.st_nlink
    }

    init?(url: URL) { self.init(path: url.path(percentEncoded: false)) }

    var modificationDate: Date { Date(timeIntervalSince1970: Double(modifiedNanos) / 1_000_000_000) }

    /// An iCloud (or other file provider) item whose data is not on this Mac.
    var isDataless: Bool { flags & 0x4000_0000 != 0 } // SF_DATALESS
    var isLocked: Bool { flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND | SF_RESTRICTED | SF_NOUNLINK) != 0 }

    /// Same object, and for files the same size and modification time. A directory's own mtime changes whenever its
    /// contents do, so only its identity is compared.
    func isUnchanged(comparedTo current: Fingerprint) -> Bool {
        guard device == current.device, inode == current.inode,
              isDirectory == current.isDirectory, isSymlink == current.isSymlink else { return false }
        return !isRegularFile || (size == current.size && modifiedNanos == current.modifiedNanos)
    }
}

enum FileFacts {
    /// The user's home from the password database, resolved, rather than `$HOME`, which any process can change.
    static let userHome: URL = {
        var record = passwd()
        var result: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 4_096)
        guard getpwuid_r(getuid(), &record, &buffer, buffer.count, &result) == 0, result != nil,
              let directory = record.pw_dir, let resolved = realPath(String(cString: directory)) else {
            return FileManager.default.homeDirectoryForCurrentUser
        }
        return URL(filePath: resolved, directoryHint: .isDirectory)
    }()

    /// The user's own temporary folder (`$TMPDIR`, /private/var/folders/…/T), from `confstr` rather than the environment,
    /// resolved. Nil unless it is a real folder there owned by this user, so /tmp or another user's folder never qualify.
    static let userTemporaryFolder: URL? = darwinUserFolder(_CS_DARWIN_USER_TEMP_DIR)

    /// The user's own cache folder beside it (/private/var/folders/…/C), checked the same way.
    static let userCacheFolder: URL? = darwinUserFolder(_CS_DARWIN_USER_CACHE_DIR)

    private static func darwinUserFolder(_ name: Int32) -> URL? {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(name, &buffer, buffer.count)
        guard length > 0, length <= buffer.count,
              let resolved = realPath(String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)),
              resolved.hasPrefix("/private/var/folders/") else { return nil }
        var info = stat()
        guard lstat(resolved, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else { return nil }
        return URL(filePath: resolved, directoryHint: .isDirectory)
    }

    /// The temporary folder all users share (/tmp), resolved. Each user may only remove their own items in it.
    static let sharedTemporaryFolder: URL? = realPath("/tmp").map { URL(filePath: $0, directoryHint: .isDirectory) }

    static func realPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// What `statfs` reports about the volume holding a path.
    struct Volume: Equatable, Sendable {
        let type: String
        let flags: UInt32
        let mountedOn: String
    }

    static func volume(of path: String) -> Volume? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        return Volume(type: cString(info.f_fstypename), flags: info.f_flags, mountedOn: cString(info.f_mntonname))
    }

    /// Where every file system is mounted, via `getfsstat` (no shared buffer, unlike `getmntinfo`); nil on failure.
    static func mountedPaths() -> [String]? {
        let capacity = getfsstat(nil, 0, MNT_NOWAIT)
        guard capacity > 0 else { return nil }
        var buffer = Array<statfs>(repeating: .init(), count: Int(capacity) + 4)
        let count = buffer.withUnsafeMutableBufferPointer { pointer in
            getfsstat(pointer.baseAddress, Int32(pointer.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard count > 0 else { return nil }
        return buffer.prefix(Int(count)).map { cString($0.f_mntonname) }
    }

    /// `accessx_np` with `_DELETE_OK`: the kernel weighs the item's delete right and its folder's delete-child right,
    /// ACLs included, which `access(2)` ignores. Any failure to ask counts as denied.
    static func deleteAllowed(_ path: String) -> Bool {
        let headerSize = MemoryLayout<accessx_descriptor>.stride
        let name = Array(path.utf8) + [0]
        let size = headerSize + name.count
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: MemoryLayout<accessx_descriptor>.alignment)
        defer { buffer.deallocate() }
        buffer.initializeMemory(as: UInt8.self, repeating: 0, count: size)
        let descriptor = buffer.bindMemory(to: accessx_descriptor.self, capacity: 1)
        descriptor.pointee.ad_name_offset = UInt32(headerSize)
        descriptor.pointee.ad_flags = _DELETE_OK
        name.withUnsafeBytes { (buffer + headerSize).copyMemory(from: $0.baseAddress!, byteCount: name.count) }
        var result: Int32 = -1
        return accessx_np(descriptor, size, &result, getuid()) == 0 && result == 0
    }

    /// Names of the extended attributes on the path itself (never a symlink's target); nil when they cannot be read.
    static func attributeNames(_ path: String) -> [String]? {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size >= 0 else { return nil }
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        let read = listxattr(path, &buffer, size, XATTR_NOFOLLOW)
        guard read >= 0 else { return nil }
        return buffer.prefix(read).split(separator: 0).map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    }

    /// Whether iCloud or another file provider syncs the item; nil when it cannot be read.
    static func isUbiquitous(_ path: String) -> Bool? {
        guard let values = try? URL(filePath: path).resourceValues(forKeys: [.isUbiquitousItemKey]) else { return nil }
        return values.isUbiquitousItem ?? false
    }

    private static func cString<T>(_ tuple: T) -> String {
        withUnsafeBytes(of: tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    /// Runs `body` with this thread barred from downloading iCloud placeholders, so measuring never triggers a download.
    static func withoutMaterializing<T>(_ body: () throws -> T) rethrows -> T {
        let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES
        let previous = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        setiopolicy_np(type, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { if previous >= 0 { setiopolicy_np(type, IOPOL_SCOPE_THREAD, previous) } }
        return try body()
    }
}
