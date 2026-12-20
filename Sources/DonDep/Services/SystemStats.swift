import Darwin
import Foundation

struct SystemSnapshot: Equatable, Sendable {
    var diskTotal: Int64 = 0
    var diskAvailable: Int64 = 0
    /// The part of `diskAvailable` macOS still has to purge (`DiskSpace.purgeable`).
    var diskPurgeable: Int64 = 0
    var memoryTotal: UInt64 = 0
    var memoryUsed: UInt64 = 0
    /// 0...1 across all cores.
    var cpuUsage: Double = 0

    var diskSpace: DiskSpace { DiskSpace(total: diskTotal, important: diskAvailable, free: diskAvailable - diskPurgeable) }

    var diskUsedFraction: Double {
        diskTotal > 0 ? Double(diskTotal - diskAvailable) / Double(diskTotal) : 0
    }

    var memoryUsedFraction: Double {
        memoryTotal > 0 ? Double(memoryUsed) / Double(memoryTotal) : 0
    }
}

enum SystemStats {
    struct CPUTicks: Equatable, Sendable {
        var busy: UInt64
        var total: UInt64
    }

    private static let host = mach_host_self()

    static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let (user, system, idle, nice) = info.cpu_ticks
        let busy = UInt64(user) + UInt64(system) + UInt64(nice)
        return CPUTicks(busy: busy, total: busy + UInt64(idle))
    }

    static func cpuUsage(from old: CPUTicks, to new: CPUTicks) -> Double {
        guard new.total > old.total, new.busy >= old.busy else { return 0 }
        return min(1, Double(new.busy - old.busy) / Double(new.total - old.total))
    }

    /// Used memory as Activity Monitor counts it: active + wired + compressed pages.
    static func memory() -> (used: UInt64, total: UInt64) {
        let total = ProcessInfo.processInfo.physicalMemory
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return (0, total) }
        let pages = UInt64(stats.active_count) + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)
        return (pages * UInt64(getpagesize()), total)
    }

    static func disk() -> (total: Int64, available: Int64) {
        let space = DiskSpace.read()
        return (space.total, space.available)
    }
}

/// Space on a volume as Finder words it: what is available, including what macOS can purge by itself.
struct DiskSpace: Equatable, Sendable {
    var total: Int64 = 0
    /// Free space plus purgeable space (`volumeAvailableCapacityForImportantUsageKey`), what Finder calls available.
    var available: Int64 = 0
    /// Space macOS frees by itself when it runs low (iCloud files it can download again, caches, local snapshots): the
    /// part of `available` that isn't free yet. 0 when unknown.
    var purgeable: Int64 = 0
    /// The volume's name, as Finder shows it.
    var name: String?

    /// `important` is the available capacity for important usage, `free` the plain available capacity; without the
    /// first, available space is the free space and nothing counts as purgeable.
    init(total: Int64, important: Int64?, free: Int64?, name: String? = nil) {
        self.total = max(0, total)
        available = max(0, important ?? free ?? 0)
        purgeable = important.flatMap { important in free.map { max(0, important - $0) } } ?? 0
        self.name = name
    }

    init() {}

    static func read(_ url: URL = URL(filePath: "/")) -> DiskSpace {
        let values = try? url.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey, .volumeLocalizedNameKey,
        ])
        return DiskSpace(total: Int64(values?.volumeTotalCapacity ?? 0), important: values?.volumeAvailableCapacityForImportantUsage,
                         free: values?.volumeAvailableCapacity.map(Int64.init), name: values?.volumeLocalizedName)
    }

    /// "182 GB available, including 14 GB purgeable", or "182 GB available" when nothing is purgeable.
    var availableText: String {
        purgeable > 0 ? String(localized: "\(ByteFormat.string(available)) available, including \(ByteFormat.string(purgeable)) purgeable")
            : String(localized: "\(ByteFormat.string(available)) available")
    }

    static var purgeableHelp: String {
        String(localized: "Purgeable space is what macOS frees by itself when space runs low: iCloud files it can download again, caches and local Time Machine snapshots. Finder counts it as available.")
    }
}
