import Darwin
import Foundation

/// The Trash of each external disk: Finder keeps what you delete from a disk on that disk, in
/// `/Volumes/<disk>/.Trashes/<uid>`, one folder per user. Only this user's folder is read, and only on disks
/// `isSupported` accepts; the startup disk's Trash is ~/.Trash, which the junk sources cover.
enum VolumeTrash {
    static let volumesFolder = "/Volumes"
    static let trashesFolder = ".Trashes"

    /// File systems whose Trash Finder keeps the same way and that DonDep can delete from: APFS, HFS+, exFAT and FAT.
    /// NTFS (read-only without a driver), network shares and anything else are left alone.
    static let fileSystems: Set<String> = ["apfs", "hfs", "exfat", "msdos"]

    /// The startup disk: its system volume and its Data volume, where the home folder is.
    static let startupDevices: Set<Int32> = {
        var devices = Set<Int32>()
        for path in ["/", FileFacts.userHome.path(percentEncoded: false)] {
            var info = stat()
            if lstat(path, &info) == 0 { devices.insert(info.st_dev) }
        }
        return devices
    }()

    /// A local, writable, browsable disk of a supported file system that isn't the root file system. Disks macOS hides
    /// (Recovery, simulator runtimes, mounted installers) are not browsable.
    static func isSupported(type: String, flags: UInt32) -> Bool {
        fileSystems.contains(type) && flags & UInt32(MNT_LOCAL) != 0
            && flags & UInt32(MNT_RDONLY | MNT_ROOTFS | MNT_DONTBROWSE) == 0
    }

    /// The mount point (`<volumesFolder>/<disk>`) when `path` is exactly an item directly inside that disk's
    /// `.Trashes/<uid>`; nil for any other shape, another user's folder or a name like "." or "..".
    static func mountPoint(ofItem path: String, volumesFolder: String, uid: uid_t) -> String? {
        guard path.isStrictDescendant(of: volumesFolder) else { return nil }
        let parts = path.dropFirst(volumesFolder.count + 1).split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 4, parts[1] == Substring(trashesFolder), parts[2] == Substring(String(uid)),
              parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { return nil }
        return volumesFolder + "/" + parts[0]
    }

    /// The user's Trash folder on the disk mounted at `mountPoint`.
    static func folder(on mountPoint: String, uid: uid_t = getuid()) -> String {
        mountPoint + "/" + trashesFolder + "/" + String(uid)
    }
}

/// Lists the Trash of every external disk as one item per disk, holding exactly the items found in it, each checked as
/// removal will check it (`RemovalPolicy.Scope.volumeTrash`). Nothing is pre-selected: emptying deletes for good.
struct VolumeTrashScanner: Sendable {
    /// The same folders and rules removal uses, so a disk listed here is one removal accepts.
    var policy = RemovalPolicy()

    struct Disk: Equatable, Sendable {
        let name: String
        let mountPoint: String
    }

    /// Disks mounted directly in the volumes folder: real folders (the startup disk's "Macintosh HD" is a symbolic link),
    /// each its own mount, supported, and not the startup disk.
    func disks() -> [Disk] {
        let folder = policy.volumesFolder
        return FileSize.children(of: URL(filePath: folder, directoryHint: .isDirectory)).compactMap { url in
            let mountPoint = folder + "/" + url.lastPathComponent
            guard let facts = Fingerprint(path: mountPoint), facts.isDirectory, !policy.startupDevices.contains(facts.device),
                  let volume = policy.volumeFacts(mountPoint), volume.mountedOn == mountPoint,
                  VolumeTrash.isSupported(type: volume.type, flags: volume.flags) else { return nil }
            // macOS names the mount point after the disk ("Backup", or "Backup 1" beside another Backup), as Finder shows it.
            return Disk(name: url.lastPathComponent, mountPoint: mountPoint)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// One item per disk whose Trash holds something removal would accept. The item's URL is the Trash folder, which
    /// stays; cleaning deletes exactly its `contents`.
    func scan(exclusions: Exclusions = .saved) -> [JunkItem] {
        var policy = policy
        policy.exclusions = exclusions
        return disks().compactMap { disk in
            let folder = VolumeTrash.folder(on: disk.mountPoint)
            guard JunkScanner.isRealFolder(folder) else { return nil }
            let contents = FileSize.children(of: URL(filePath: folder, directoryHint: .isDirectory)).compactMap { url -> Cleaner.Request? in
                guard url.lastPathComponent != ".DS_Store", let facts = Fingerprint(url: url),
                      policy.check(url, scope: .volumeTrash, reviewed: facts, permanently: true) == nil else { return nil }
                let measurement = FileSize.measure(url)
                // A folder holding a Git repository is someone's work, as in ~/.Trash.
                guard measurement.allocated > 0, !measurement.containsGitRepository else { return nil }
                return Cleaner.Request(url: url, reviewed: facts, size: measurement.allocated)
            }
            guard !contents.isEmpty else { return nil }
            return JunkItem(url: URL(filePath: folder, directoryHint: .isDirectory), size: contents.reduce(0) { $0 + $1.size },
                            selectedByDefault: false, note: String(localized: "Deleted permanently"),
                            fingerprint: Fingerprint(path: folder), owner: String(localized: "\(contents.count) items"),
                            label: String(localized: "Trash on “\(disk.name)”"), contents: contents)
        }
    }
}
