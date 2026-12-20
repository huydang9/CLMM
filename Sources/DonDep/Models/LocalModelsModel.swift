import Foundation
import Observation

/// AI models downloaded by Ollama, LM Studio, Hugging Face, Torch hub, Whisper and Keras. Nothing starts selected, a
/// store's models can't be selected while it runs, nor a model a running program uses, and removal goes to the Trash,
/// freeing only what no other model uses.
@MainActor @Observable
final class LocalModelsModel {
    var sort: LargeFilesModel.Sort = .size
    private(set) var selection: Set<String> = []
    private(set) var catalog = LocalModelCatalog()
    /// Why each store's models are held back, e.g. "Ollama is running", as of the last scan or removal.
    private(set) var inUse: [LocalModel.Store: String] = [:]
    private(set) var isScanning = false
    private(set) var hasScanned = false
    private(set) var currentItem: String?
    var lastMessage: String?
    private(set) var lastFailures: [Cleaner.Failure] = []
    private(set) var isReviewExpired = false
    @ObservationIgnored private var plan: CleanupPlan?
    @ObservationIgnored var scanner = LocalModelScanner()
    /// Running apps' bundle IDs and command names; tests replace it.
    @ObservationIgnored var running: @MainActor () -> (bundleIDs: Set<String>, tools: Set<String>) = {
        (ProcessStats.runningBundleIDs(), RunningTools.commandNames())
    }
    /// What running programs use among the models of a home folder; tests replace it.
    @ObservationIgnored var usage: @Sendable (String) -> ModelUsage = { ModelUsage.current(home: $0) }
    /// Why single models are held back ("Used by a running program"), by model ID, as of the last scan or removal.
    private(set) var modelsInUse: [String: String] = [:]
    private(set) var lastSession: UUID?
    /// Space the last removal moved to the Trash, while its outcome is on screen; nil once dismissed. Display only.
    private(set) var lastRemoved: Int64?
    /// How many items the last removal moved to the Trash, for its done screen.
    private(set) var lastRemovedCount = 0

    /// Leaves the outcome of the last removal for the list again.
    func dismissCompletion() { lastRemoved = nil }

    var visibleModels: [LocalModel] {
        switch sort {
        case .size: catalog.models.sorted { size(of: $0) > size(of: $1) }
        case .modified: catalog.models.sorted { ($0.downloaded ?? .distantPast) < ($1.downloaded ?? .distantPast) }
        case .name: catalog.models.sorted { "\($0.name):\($0.tag ?? "")".localizedStandardCompare("\($1.name):\($1.tag ?? "")") == .orderedAscending }
        }
    }

    var selectedModels: [LocalModel] { catalog.models.filter { selection.contains($0.id) } }
    /// What removing the selection frees: blobs shared only among selected models count once.
    var selectedSize: Int64 { catalog.freedSize(selection) }
    /// What removing every model would free.
    var totalSize: Int64 { catalog.freedSize(Set(catalog.models.map(\.id))) }

    /// What removing this model alone frees.
    func size(of model: LocalModel) -> Int64 { catalog.freedSize([model.id]) }
    func sharedSize(of model: LocalModel) -> Int64 { catalog.sharedSize(of: model) }
    func heldReason(_ model: LocalModel) -> String? { inUse[model.store] ?? modelsInUse[model.id] }

    /// Models of a running store can't be selected.
    func toggle(_ model: LocalModel) {
        if selection.contains(model.id) { selection.remove(model.id) } else if heldReason(model) == nil { selection.insert(model.id) }
    }

    func reviewIsCurrent() -> Bool {
        isReviewExpired = plan?.isExpired() ?? false
        return !isReviewExpired
    }

    func applyExclusions(_ exclusions: Exclusions) {
        catalog.apply(exclusions)
        selection.formIntersection(catalog.models.map(\.id))
    }

    func scan() async {
        guard !isScanning else { return }
        isScanning = true
        currentItem = nil
        lastRemoved = nil
        lastMessage = nil
        lastFailures = []
        isReviewExpired = false
        lastSession = nil
        inUse = Self.inUse(running())
        var scanner = scanner
        scanner.exclusions = .saved
        let usage = usage
        let (found, used) = await Task.detached { [weak self] in
            let found = scanner.scan { name in
                Task { @MainActor in self?.currentItem = name }
            }
            return (found, usage(scanner.homePath))
        }.value
        catalog = found
        modelsInUse = Self.modelsInUse(found.models, used)
        // Models are the user's own downloads: never pre-selected.
        selection = []
        let requests = catalog.requests
        plan = CleanupPlan(requests: requests, scope: .localModel, allowedItems: requests.map(\.url))
        isScanning = false
        hasScanned = true
    }

    func trashSelected() async {
        let targets = selectedModels
        guard !targets.isEmpty, let plan, reviewIsCurrent() else { return }
        // The app or a download may have started since the scan: check again, and read Ollama's manifests again so a
        // blob a newer model uses stays.
        inUse = Self.inUse(running())
        let inUse = inUse, catalog = catalog, scanner = scanner, usage = usage
        let session = ActivitySession(module: .largeFiles)
        let (outcome, used) = await Task.detached {
            let references = targets.contains { $0.store == .ollama } ? scanner.ollamaReferences() : [:]
            // A program may have started loading or downloading one since the scan.
            let used = usage(scanner.homePath)
            var policy = RemovalPolicy(home: scanner.home)
            policy.allowedItems = plan.allowedItems
            let (urls, refused) = LocalModelRemoval.paths(for: targets, in: catalog, inUse: inUse, usage: used,
                                                          references: references, policy: policy)
            let sizes = Dictionary(urls.map { ($0, catalog.size(of: CleanupPlan.canonicalPath($0)) ?? 0) }, uniquingKeysWith: { first, _ in first })
            var outcome = urls.isEmpty ? Cleaner.Outcome()
                : Cleaner.remove(urls, reviewedIn: plan, permanently: false, sizes: sizes, policy: policy, session: session)
            outcome.failures = refused + outcome.failures
            return (outcome, used)
        }.value

        let removed = Set(outcome.removed.map(CleanupPlan.canonicalPath))
        let freed = removed.reduce(Int64(0)) { $0 + (catalog.size(of: $1) ?? 0) }
        self.catalog.forget(removed: removed)
        modelsInUse = Self.modelsInUse(self.catalog.models, used)
        selection = selection.filter { id in self.catalog.models.contains { $0.id == id } && modelsInUse[id] == nil }
        // Counted as models, not as the manifests and blobs they were made of.
        var counted = outcome
        counted.removed = targets.filter { $0.items.allSatisfy { removed.contains($0.path) } }.map(\.anchor)
        lastMessage = Cleaner.summary(of: counted, freed: freed, verb: String(localized: "Moved to Trash:"))
        if !removed.isEmpty { lastRemoved = freed }
        lastRemovedCount = counted.removed.count
        lastFailures = outcome.failures
        lastSession = session.id
    }

    private static func modelsInUse(_ models: [LocalModel], _ usage: ModelUsage) -> [String: String] {
        Dictionary(models.compactMap { model in usage.reason(for: model).map { (model.id, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    private static func inUse(_ running: (bundleIDs: Set<String>, tools: Set<String>)) -> [LocalModel.Store: String] {
        var reasons: [LocalModel.Store: String] = [:]
        for store in LocalModel.Store.allCases {
            reasons[store] = store.inUseReason(runningBundleIDs: running.bundleIDs, runningTools: running.tools)
        }
        return reasons
    }

    #if DEBUG
    /// `running` holds Ollama back, to show how a running store looks.
    func applyPreview(_ state: PreviewLaunch.State) {
        catalog = PreviewFixtures.localModels
        inUse = [.ollama: String(localized: "\(LocalModel.Store.ollama.title) is running")]
        hasScanned = state != .intro && state != .working
        isScanning = state == .working
        currentItem = "llama3.1:8b"
        selection = []
        if state == .done { lastRemoved = 4_700_000_000; lastRemovedCount = 1 }
    }
    #endif
}
