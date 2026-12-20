import Darwin
import Foundation

/// The kernel's own memory pressure level, the one Activity Monitor's Memory Pressure graph shows in green, yellow and
/// red. Free memory says little on macOS, which fills spare memory with caches and compresses before it swaps; the
/// pressure level says when that is no longer enough. Read with `sysctl`, so the alert loop can poll it.
enum MemoryPressure: Int, Sendable {
    case normal = 1, warning = 2, critical = 4

    /// Warning or critical: macOS is compressing and swapping hard, and apps may slow down.
    var isHigh: Bool { self != .normal }

    /// Nil when the kernel doesn't say, or says something this version doesn't know.
    static func read() -> MemoryPressure? {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else { return nil }
        return MemoryPressure(rawValue: Int(level))
    }
}

/// When the Mac last started, from `kern.boottime`. Time asleep counts, as "days since the last restart" means.
enum BootTime {
    static func read() -> Date? {
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        var time = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctl(&mib, 2, &time, &size, nil, 0) == 0, time.tv_sec > 0 else { return nil }
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000)
    }
}
