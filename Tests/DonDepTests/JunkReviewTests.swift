import Foundation
import Testing
@testable import DonDep

struct JunkReviewTests {
    @Test func checksCacheFoldersIndependentlyOfTheProject() throws {
        let home = try TemporaryDirectory()
        try home.write(bytes: 100, to: "Code/api/requirements.txt")
        try home.write(bytes: 600_000, to: "Code/api/app/__pycache__/main.pyc")
        try home.write(bytes: 600_000, to: "Code/api/__pycache__/conf.pyc")
        let project = CleanupPlan.canonicalPath(home.path("Code/api"))
        let shell = PathsInUse([project])
        let scanner = ProjectScanner(home: home.url, exclusions: .none, pathsInUse: shell)
        let item = try #require(scanner.scan().first { $0.item.contents != nil }?.item)
        #expect(item.note != RunningTools.inUseNote)
        let selection: JunkModel.Selection = [(.pythonBuilds, item)]
        let (all, failures) = JunkModel.available(selection, running: [], tools: [], paths: shell, open: PathsInUse())
        #expect(all.first?.item.itemCount == 2)
        #expect(failures.isEmpty)

        let busy = project + "/app/__pycache__"
        let (ready, skipped) = JunkModel.available(selection, running: [], tools: [],
                                                  paths: PathsInUse([busy + "/main.pyc"]), open: PathsInUse())
        #expect(ready.first?.item.itemCount == 1)
        #expect(ready.first?.item.contents?.first.map { CleanupPlan.canonicalPath($0.url) } == project + "/__pycache__")
        #expect(skipped.map { CleanupPlan.canonicalPath($0.url) } == [busy])
        #expect(ready.first?.item.size == ready.first?.item.contents?.first?.size)
    }

    @Test @MainActor func skippedSelectionStaysReviewable() async throws {
        let model = JunkModel()
        let home = try TemporaryDirectory()
        let url = home.path("missing")
        let item = JunkItem(url: url, size: 100, selectedByDefault: true)
        model.beginReview([JunkCategory(kind: .userCaches, items: [item])], reports: [])
        await model.clean()
        #expect(model.lastCleanedSize == nil)
        #expect(model.lastSession == nil)
        #expect(model.lastFailures.map(\.url) == [url])
        #expect(model.lastMessage == Cleaner.skipSummary(model.lastFailures))
        // Still listed with why it was skipped, so the review stays; no longer selected, as Clean would only skip it again.
        #expect(model.categories.first?.items.map(\.url) == [url])
        #expect(model.selectedSize == 0)
        #expect(!model.isCleaning)
    }

    /// Clean on a category's page takes only that category's selected items; the rest stay selected and untouched.
    @Test @MainActor func cleaningOneCategoryLeavesTheOthersSelected() async throws {
        let model = JunkModel()
        let home = try TemporaryDirectory()
        let cache = JunkItem(url: home.path("missing-cache"), size: 100, selectedByDefault: true)
        let log = JunkItem(url: home.path("missing-log"), size: 50, selectedByDefault: true)
        model.beginReview([JunkCategory(kind: .userCaches, items: [cache]), JunkCategory(kind: .userLogs, items: [log])], reports: [])
        #expect(model.selectedItems(in: [.userLogs]).map(\.item.url) == [log.url])
        #expect(model.selectedItems(in: nil).count == 2)

        await model.clean(only: [.userLogs])
        // Only the log was tried (and skipped, as it doesn't exist); the cache was never touched and stays selected.
        // The skipped log stays listed but is no longer selected: cleaning again would only skip it again.
        #expect(model.lastFailures.map(\.url) == [log.url])
        #expect(model.selection.contains(cache.url))
        #expect(!model.selection.contains(log.url))
        #expect(model.categories.flatMap(\.items).map(\.url).contains(log.url))
        #expect(model.selectedSize == 100)
    }

    @Test @MainActor func toolsRemainAccessibleWithoutJunk() {
        let model = JunkModel()
        let report = JunkReport(kind: .docker, size: 100, detail: "", help: "")
        model.beginReview([], reports: [report])
        model.finishReview()
        #expect(model.hasScanned)
        #expect(model.report(.docker) != nil)
        model.beginReview([], reports: [])
        model.finishReview()
        #expect(!model.hasScanned)
    }

    @Test func containerPermissionFailureExplainsNextStep() {
        let error = NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM))
        let path = "/Users/test/Library/Containers/org.example.app/Data/Library/Caches/data"
        #expect(Cleaner.message(for: error, at: path, scope: .junk).contains("Full Disk Access"))
        #expect(Cleaner.message(for: error, at: "/tmp/data", scope: .junk) == error.localizedDescription)
    }
}
