import Foundation
import Observation

/// What Smart Scan runs. Cleanup always runs, since its pre-selected junk is all Smart Scan's Clean button removes; the
/// others only look and lead to their module for review.
enum SmartScanTask: String, CaseIterable, Identifiable, Sendable {
    case cleanup, largeFiles, leftovers, duplicates

    var id: Self { self }
    var isAlwaysOn: Bool { self == .cleanup }

    /// Where its results are reviewed.
    var module: Module {
        switch self {
        case .cleanup: .cleanup
        case .largeFiles: .largeFiles
        case .leftovers: .applications
        case .duplicates: .duplicates
        }
    }

    var title: String {
        switch self {
        case .leftovers: String(localized: "Leftovers")
        default: module.title
        }
    }

    var symbol: String {
        switch self {
        case .leftovers: "shippingbox.and.arrow.backward.fill"
        default: module.symbol
        }
    }

    /// What the task looks for; Large Files follows the filters set in its module, given as `largeFilesFilters`.
    func detail(largeFilesFilters: String) -> String {
        switch self {
        case .cleanup: String(localized: "Caches, logs and other junk, selected when safe")
        case .largeFiles: String(localized: "Files \(largeFilesFilters)")
        case .leftovers: String(localized: "Files left behind by apps you deleted")
        case .duplicates: String(localized: "Identical files in your usual folders")
        }
    }
}

/// Which Smart Scan tasks are turned off, kept in UserDefaults as `SmartScanDisabledTasks`, so a task added later
/// starts on. Cleanup can't be turned off.
struct SmartScanTasks: Equatable, Sendable {
    static let key = "SmartScanDisabledTasks"

    private(set) var disabled: Set<SmartScanTask> = []

    func isEnabled(_ task: SmartScanTask) -> Bool { task.isAlwaysOn || !disabled.contains(task) }

    mutating func set(_ task: SmartScanTask, enabled: Bool) {
        guard !task.isAlwaysOn else { return }
        if enabled { disabled.remove(task) } else { disabled.insert(task) }
    }

    var enabled: [SmartScanTask] { SmartScanTask.allCases.filter(isEnabled) }

    /// Unknown names (from another version) are ignored.
    static func load(from defaults: UserDefaults?) -> SmartScanTasks {
        var tasks = SmartScanTasks()
        for name in defaults?.stringArray(forKey: key) ?? [] {
            if let task = SmartScanTask(rawValue: name) { tasks.set(task, enabled: false) }
        }
        return tasks
    }

    func save(to defaults: UserDefaults?) {
        defaults?.set(disabled.map(\.rawValue).sorted(), forKey: Self.key)
    }
}

/// Runs the Smart Scan tasks that are on, side by side, each in its own module's model, so the results Smart Scan
/// summarises are the ones each module shows for review.
@MainActor @Observable
final class SmartScanModel {
    var tasks: SmartScanTasks {
        didSet { if tasks != oldValue { tasks.save(to: defaults) } }
    }
    /// True while a Smart Scan runs; a module scanning on its own doesn't count.
    private(set) var isScanning = false

    @ObservationIgnored private let defaults: UserDefaults?

    /// `defaults` nil keeps the choice in memory only (previews, tests).
    init(defaults: UserDefaults? = .standard) {
        self.defaults = defaults
        tasks = .load(from: defaults)
    }

    func isEnabled(_ task: SmartScanTask) -> Bool { tasks.isEnabled(task) }

    func set(_ task: SmartScanTask, enabled: Bool) { tasks.set(task, enabled: enabled) }

    /// Duplicates looks in its own folders, the default ones unless chosen otherwise in Duplicates. A module already
    /// scanning on its own carries on, and Smart Scan shows what it finds.
    func scan(junk: JunkModel, largeFiles: LargeFilesModel, removedApps: RemovedAppsModel, duplicates: DuplicatesModel) async {
        guard !isScanning else { return }
        isScanning = true
        let tasks = tasks
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await junk.scan() }
            if tasks.isEnabled(.largeFiles) { group.addTask { await largeFiles.scan() } }
            if tasks.isEnabled(.leftovers) { group.addTask { await removedApps.scan() } }
            if tasks.isEnabled(.duplicates) { group.addTask { await duplicates.scan() } }
        }
        isScanning = false
    }

    #if DEBUG
    func applyPreview(_ state: PreviewLaunch.State) {
        isScanning = state == .working
    }
    #endif
}
