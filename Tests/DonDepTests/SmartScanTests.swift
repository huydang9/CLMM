import Foundation
import Testing
@testable import DonDep

struct SmartScanTaskTests {
    @Test func everyTaskStartsOnAndCleanupStaysOn() {
        var tasks = SmartScanTasks.load(from: ScratchDefaults().defaults)
        #expect(tasks.enabled == SmartScanTask.allCases)
        tasks.set(.cleanup, enabled: false)
        #expect(tasks.isEnabled(.cleanup))
        tasks.set(.duplicates, enabled: false)
        #expect(tasks.enabled == [.cleanup, .largeFiles, .leftovers])
    }

    @Test func savesWhatIsTurnedOffAndIgnoresUnknownNames() {
        let scratch = ScratchDefaults()
        var tasks = SmartScanTasks()
        tasks.set(.largeFiles, enabled: false)
        tasks.set(.leftovers, enabled: false)
        tasks.set(.leftovers, enabled: true)
        tasks.save(to: scratch.defaults)
        #expect(scratch.defaults.stringArray(forKey: SmartScanTasks.key) == ["largeFiles"])

        // Cleanup can't be turned off, even by hand; a task from another version is skipped.
        scratch.defaults.set(["cleanup", "duplicates", "photos"], forKey: SmartScanTasks.key)
        #expect(SmartScanTasks.load(from: scratch.defaults).enabled == [.cleanup, .largeFiles, .leftovers])
    }

    @Test @MainActor func theModelKeepsTheChoice() {
        let scratch = ScratchDefaults()
        SmartScanModel(defaults: scratch.defaults).set(.duplicates, enabled: false)
        let relaunched = SmartScanModel(defaults: scratch.defaults)
        #expect(!relaunched.isEnabled(.duplicates) && relaunched.isEnabled(.leftovers))
        #expect(!relaunched.isScanning)
    }

    /// The Large Files tile and task say which filters found the files, not the defaults.
    @Test @MainActor func largeFilesDescribeTheFiltersInUse() {
        let model = LargeFilesModel()
        let threshold = { ByteFormat.threshold($0 * 1_000_000) }
        #expect(model.filterSummary == "over \(threshold(100)) · unchanged for 3 months")
        model.minimumSizeMB = 1_000
        model.age = .any
        model.lastOpened = .year
        model.kind = .videos
        #expect(model.filterSummary == "over \(threshold(1_000)) · not opened for 1 year · Videos")
        #expect(SmartScanTask.largeFiles.detail(largeFilesFilters: model.filterSummary).hasPrefix("Files over"))
    }

    @Test func tasksLeadToTheirModule() {
        #expect(SmartScanTask.leftovers.module == .applications)
        #expect(SmartScanTask.duplicates.module == .duplicates)
        #expect(SmartScanTask.cleanup.isAlwaysOn && !SmartScanTask.largeFiles.isAlwaysOn)
    }
}
