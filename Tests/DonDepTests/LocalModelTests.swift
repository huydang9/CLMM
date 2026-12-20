import Foundation
import Testing
@testable import DonDep

/// A fake home with Ollama and LM Studio folders laid out as the apps write them, with small files.
private final class ModelHome {
    let home: TemporaryDirectory
    var url: URL { home.url }
    var ollama: String { home.url.path(percentEncoded: false).trimmingSuffix("/") + "/.ollama/models" }

    init() throws { home = try TemporaryDirectory() }

    static func digest(_ hex: Character) -> String { "sha256:" + String(repeating: hex, count: 64) }

    func blobPath(_ hex: Character) -> String { ollama + "/blobs/sha256-" + String(repeating: hex, count: 64) }

    @discardableResult
    func blob(_ hex: Character, bytes: Int, contents: Data? = nil) throws -> URL {
        let url = URL(filePath: blobPath(hex))
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (contents ?? Data(repeating: 7, count: bytes)).write(to: url)
        return url
    }

    /// A manifest naming `config` and `layers` by digest, at `manifests/registry.ollama.ai/<namespace>/<model>/<tag>`.
    @discardableResult
    func manifest(_ model: String, _ tag: String, config: String, layers: [String], namespace: String = "library",
                  registry: String = "registry.ollama.ai") throws -> URL {
        let url = URL(filePath: ollama + "/manifests/\(registry)/\(namespace)/\(model)/\(tag)")
        let body: [String: Any] = [
            "schemaVersion": 2, "mediaType": "application/vnd.docker.distribution.manifest.v2+json",
            "config": ["mediaType": "application/vnd.docker.container.image.v1+json", "digest": config, "size": 500],
            "layers": layers.map { ["mediaType": "application/vnd.ollama.image.model", "digest": $0, "size": 1_000] },
        ]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: body).write(to: url)
        return url
    }

    @discardableResult
    func write(bytes: Int, to path: String) throws -> URL { try home.write(bytes: bytes, to: path) }

    func size(_ path: String) -> Int64 { FileSize.allocatedSize(of: URL(filePath: path)) }

    func scan(exclusions: Exclusions = .none) -> LocalModelCatalog {
        LocalModelScanner(home: url, exclusions: exclusions).scan()
    }

    /// Two tags of llama3.1 sharing weights `w` and licence `l`; qwen with its own weights `q`, also using `l`.
    func pullThreeModels() throws {
        let config = try JSONSerialization.data(withJSONObject: ["model_type": "8.0B", "file_type": "Q4_K_M", "model_format": "gguf"])
        try blob("a", bytes: 0, contents: config)
        try blob("b", bytes: 300)
        try blob("c", bytes: 300)
        try blob("e", bytes: 90_000) // w
        try blob("f", bytes: 5_000)  // l
        try blob("d", bytes: 70_000) // q
        try manifest("llama3.1", "latest", config: Self.digest("a"), layers: [Self.digest("e"), Self.digest("f")])
        try manifest("llama3.1", "8b", config: Self.digest("b"), layers: [Self.digest("e"), Self.digest("f")])
        try manifest("qwen2.5", "7b", config: Self.digest("c"), layers: [Self.digest("d"), Self.digest("f")], namespace: "someone")
    }

    func policy(for catalog: LocalModelCatalog) -> RemovalPolicy {
        var policy = RemovalPolicy(home: url)
        policy.exclusions = .none
        policy.allowedItems = Set(catalog.requests.map { CleanupPlan.canonicalPath($0.url) })
        return policy
    }
}

private func model(_ catalog: LocalModelCatalog, _ name: String, _ tag: String) throws -> LocalModel {
    try #require(catalog.models.first { $0.name == name && $0.tag == tag })
}

struct LocalModelLayoutTests {
    @Test func digestsBecomeBlobNamesOnlyWhenWellFormed() {
        let hex = String(repeating: "0a", count: 32)
        #expect(LocalModelScanner.blobName(for: "sha256:" + hex) == "sha256-" + hex)
        for bad in ["sha256:" + hex.uppercased(), "sha256:" + hex.dropLast(), "sha512:" + hex, "sha256:../../../../etc/passwd",
                    "sha256:" + String(repeating: "g", count: 64), hex, ""] {
            #expect(LocalModelScanner.blobName(for: bad) == nil, "\(bad)")
        }
    }

    @Test func recognisesShardsAndQuantizations() {
        #expect(LocalModelScanner.shardBase("gemma-2-27b-it-Q8_0-00001-of-00002") == "gemma-2-27b-it-Q8_0")
        #expect(LocalModelScanner.shardBase("model-00001-of-00002") == "model")
        #expect(LocalModelScanner.shardBase("model-0001-of-0002") == nil)
        #expect(LocalModelScanner.shardBase("model-00001-to-00002") == nil)
        #expect(LocalModelScanner.shardBase("00001-of-00002") == nil)

        #expect(LocalModelScanner.quantization("Meta-Llama-3.1-8B-Instruct-Q4_K_M") == "Q4_K_M")
        #expect(LocalModelScanner.quantization("qwen2.5-7b-instruct-q5_k_s") == "Q5_K_S")
        #expect(LocalModelScanner.quantization("Llama-3.2-1B-IQ2_XS") == "IQ2_XS")
        #expect(LocalModelScanner.quantization("gemma-2-9b-it-f16") == "F16")
        #expect(LocalModelScanner.quantization("phi-4.BF16") == "BF16")
        #expect(LocalModelScanner.quantization("Q8_0") == "Q8_0")
        #expect(LocalModelScanner.quantization("model") == nil)
        #expect(LocalModelScanner.quantization("llama-3-8b") == nil)
    }

    @Test func onlyModelShapedPathsAreItems() {
        let home = "/Users/someone", hex = String(repeating: "1a", count: 32)
        let ollama = home + "/.ollama/models", lms = home + "/.lmstudio/models"
        #expect(LocalModelScanner.itemKind(of: "\(ollama)/blobs/sha256-\(hex)", home: home) == .file)
        #expect(LocalModelScanner.itemKind(of: "\(ollama)/manifests/registry.ollama.ai/library/llama3/latest", home: home) == .file)
        #expect(LocalModelScanner.itemKind(of: "\(lms)/lmstudio-community/Qwen3-8B-GGUF", home: home) == .folder)
        #expect(LocalModelScanner.itemKind(of: "\(lms)/lmstudio-community/Qwen3-8B-GGUF/Qwen3-8B-Q4_K_M.gguf", home: home) == .file)

        for path in [ollama, "\(ollama)/blobs", "\(ollama)/blobs/sha256-xyz", "\(ollama)/blobs/sha256-\(hex.uppercased())",
                     "\(ollama)/manifests/registry.ollama.ai/library/llama3", "\(ollama)/manifests/a/b/c/d/e",
                     "\(ollama)/manifests/registry.ollama.ai/library/llama3/.hidden", "\(ollama)/other/x",
                     home + "/.ollama/id_ed25519", home + "/.ollama/history",
                     lms, "\(lms)/publisher", "\(lms)/.internal/x", "\(lms)/publisher/model/config.json",
                     "\(lms)/publisher/model/nested/model.gguf", home + "/.lmstudio/settings.json",
                     home + "/Documents/model.gguf", "/Users/other/.ollama/models/blobs/sha256-\(hex)"] {
            #expect(LocalModelScanner.itemKind(of: path, home: home) == nil, "\(path)")
        }
    }
}

struct LocalModelScannerTests {
    @Test func listsOllamaModelsByNameAndCountsOnlyExclusiveBlobs() throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        let catalog = fake.scan()

        #expect(catalog.models.count == 3)
        let latest = try model(catalog, "llama3.1", "latest")
        let eight = try model(catalog, "llama3.1", "8b")
        let qwen = try model(catalog, "someone/qwen2.5", "7b")
        #expect(latest.store == .ollama)
        #expect(latest.details == ["8.0B", "Q4_K_M"])
        #expect(latest.downloaded != nil)
        #expect(latest.items.map(\.path) == [fake.ollama + "/manifests/registry.ollama.ai/library/llama3.1/latest"])

        let manifest = { (model: LocalModel) in model.items[0].size }
        let (a, b, c, d, w, l) = (fake.size(fake.blobPath("a")), fake.size(fake.blobPath("b")), fake.size(fake.blobPath("c")),
                                  fake.size(fake.blobPath("d")), fake.size(fake.blobPath("e")), fake.size(fake.blobPath("f")))
        // Alone, a tag frees its manifest and config; the weights and licence other tags use stay.
        #expect(catalog.freedSize([latest.id]) == manifest(latest) + a)
        #expect(catalog.sharedSize(of: latest) == w + l)
        #expect(catalog.freedSize([qwen.id]) == manifest(qwen) + c + d)
        // Both llama tags together free the weights, not the licence qwen still uses.
        #expect(catalog.freedBlobs([latest.id, eight.id]) == [fake.blobPath("a"), fake.blobPath("b"), fake.blobPath("e")])
        #expect(catalog.freedSize([latest.id, eight.id]) == manifest(latest) + manifest(eight) + a + b + w)
        #expect(catalog.freedSize(Set(catalog.models.map(\.id))) == catalog.models.reduce(0) { $0 + manifest($1) } + a + b + c + d + w + l)
    }

    @Test func unsureManifestsLeaveOllamaOut() throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        // Finder's .DS_Store where a manifest could be is not a manifest; Ollama passes it over too.
        try fake.write(bytes: 10, to: ".ollama/models/manifests/registry.ollama.ai/library/llama3.1/.DS_Store")
        #expect(fake.scan().models.count == 3)

        // A manifest with a digest that isn't plain lowercase hex: nobody can tell what it uses.
        let odd = try fake.manifest("odd", "latest", config: ModelHome.digest("a"), layers: ["sha256:../../../secret"])
        #expect(fake.scan().models.isEmpty)
        try FileManager.default.removeItem(at: odd)
        #expect(fake.scan().models.count == 3)

        // A namespace reached through a symbolic link: Ollama follows it, so its manifests count, and they can't be read safely.
        let elsewhere = try fake.write(bytes: 10, to: "Elsewhere/model/tag").deletingLastPathComponent().deletingLastPathComponent()
        let link = URL(filePath: fake.ollama + "/manifests/registry.ollama.ai/linked")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: elsewhere)
        #expect(fake.scan().models.isEmpty)
        #expect(LocalModelScanner(home: fake.url).ollamaReferences() == nil)
    }

    @Test func modelsWithLinkedOrIgnoredBlobsAreLeftOut() throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        // qwen's weights hard-linked elsewhere: removing them would free nothing, so the model isn't offered.
        try FileManager.default.linkItem(at: URL(filePath: fake.blobPath("d")), to: fake.home.path("weights-copy.bin"))
        #expect(Set(fake.scan().models.map(\.tag)) == ["latest", "8b"])

        // An ignored shared blob leaves out every model using it.
        let ignored = fake.scan(exclusions: Exclusions([fake.blobPath("e")]))
        #expect(ignored.models.isEmpty)
        let ignoredManifest = fake.scan(exclusions: Exclusions([fake.ollama + "/manifests/registry.ollama.ai/library/llama3.1/8b"]))
        #expect(ignoredManifest.models.map(\.tag) == ["latest"])
        // The ignored tag still uses the weights, so they stay even when the other tag goes.
        let latest = try model(ignoredManifest, "llama3.1", "latest")
        #expect(!ignoredManifest.freedBlobs([latest.id]).contains(fake.blobPath("e")))
    }

    @Test func listsLMStudioModelsByFolderOrFile() throws {
        let fake = try ModelHome()
        let lms = ".lmstudio/models"
        // One model in a folder, with its vision projector: the folder goes whole.
        try fake.write(bytes: 40_000, to: "\(lms)/lmstudio-community/Qwen2-VL-7B-GGUF/Qwen2-VL-7B-Instruct-Q4_K_M.gguf")
        try fake.write(bytes: 5_000, to: "\(lms)/lmstudio-community/Qwen2-VL-7B-GGUF/mmproj-Qwen2-VL-7B-f16.gguf")
        // Two quantizations, one split into shards, beside a shared projector: each model's own files.
        try fake.write(bytes: 30_000, to: "\(lms)/bartowski/gemma-2-27b-it-GGUF/gemma-2-27b-it-Q8_0-00001-of-00002.gguf")
        try fake.write(bytes: 30_000, to: "\(lms)/bartowski/gemma-2-27b-it-GGUF/gemma-2-27b-it-Q8_0-00002-of-00002.gguf")
        try fake.write(bytes: 20_000, to: "\(lms)/bartowski/gemma-2-27b-it-GGUF/gemma-2-27b-it-Q4_K_M.gguf")
        try fake.write(bytes: 5_000, to: "\(lms)/bartowski/gemma-2-27b-it-GGUF/mmproj-gemma.gguf")
        // MLX: config.json with model_type, and safetensors.
        let config = try JSONSerialization.data(withJSONObject: ["model_type": "qwen3", "quantization": ["bits": 4, "group_size": 64]])
        try fake.write(bytes: 0, to: "\(lms)/mlx-community/Qwen3-8B-4bit/config.json")
        try config.write(to: fake.home.path("\(lms)/mlx-community/Qwen3-8B-4bit/config.json"))
        try fake.write(bytes: 50_000, to: "\(lms)/mlx-community/Qwen3-8B-4bit/model.safetensors")
        // Not models: LM Studio's own folder, a folder of other files, a GGUF too deep, a folder with no config.
        try fake.write(bytes: 10_000, to: "\(lms)/.internal/cache/x.gguf")
        try fake.write(bytes: 10_000, to: "\(lms)/someone/notes/readme.md")
        try fake.write(bytes: 10_000, to: "\(lms)/someone/deep/nested/model.gguf")
        try fake.write(bytes: 10_000, to: "\(lms)/someone/weights-only/model.safetensors")

        let catalog = fake.scan()
        #expect(catalog.models.count == 4)
        #expect(catalog.models.allSatisfy { $0.store == .lmStudio && $0.blobs.isEmpty })
        let qwenVL = try model(catalog, "lmstudio-community/Qwen2-VL-7B-GGUF", "Q4_K_M")
        #expect(qwenVL.items.map(\.path) == [fake.home.path("\(lms)/lmstudio-community/Qwen2-VL-7B-GGUF").path(percentEncoded: false)])
        #expect(qwenVL.items[0].size >= 45_000)
        #expect(qwenVL.details == ["GGUF"])

        let q8 = try model(catalog, "bartowski/gemma-2-27b-it-GGUF", "Q8_0")
        #expect(q8.items.map(\.url.lastPathComponent) == ["gemma-2-27b-it-Q8_0-00001-of-00002.gguf", "gemma-2-27b-it-Q8_0-00002-of-00002.gguf"])
        let q4 = try model(catalog, "bartowski/gemma-2-27b-it-GGUF", "Q4_K_M")
        #expect(q4.items.map(\.url.lastPathComponent) == ["gemma-2-27b-it-Q4_K_M.gguf"])

        let mlx = try model(catalog, "mlx-community/Qwen3-8B-4bit", "4-bit")
        #expect(mlx.details == ["MLX"])
        #expect(mlx.items.count == 1)
        #expect(catalog.freedSize([mlx.id]) == mlx.items[0].size)
    }

    @Test func foldersReachedThroughALinkAreNotRead() throws {
        let fake = try ModelHome()
        try fake.write(bytes: 20_000, to: "External/models/publisher/model/model-Q4_K_M.gguf")
        try FileManager.default.createDirectory(at: fake.home.path(".lmstudio"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: fake.home.path(".lmstudio/models"), withDestinationURL: fake.home.path("External/models"))
        #expect(fake.scan().models.isEmpty)

        // Ollama's blobs moved to another folder behind a link.
        let moved = try ModelHome()
        try moved.manifest("llama3", "latest", config: ModelHome.digest("a"), layers: [])
        try moved.write(bytes: 100, to: "External/blobs/sha256-" + String(repeating: "a", count: 64))
        try FileManager.default.createSymbolicLink(at: URL(filePath: moved.ollama + "/blobs"), withDestinationURL: moved.home.path("External/blobs"))
        #expect(moved.scan().models.isEmpty)
        try FileManager.default.removeItem(at: URL(filePath: moved.ollama + "/blobs"))
        #expect(moved.scan().models.map(\.name) == ["llama3"])
    }

    @Test func largeAndOldFilesLeavesModelFoldersOut() throws {
        let fake = try ModelHome()
        try fake.blob("e", bytes: 1_200_000)
        try fake.write(bytes: 1_200_000, to: ".lmstudio/models/publisher/model/model-Q4_K_M.gguf")
        try fake.write(bytes: 1_200_000, to: "Movies/big.mov")
        let files = LargeFileScanner(root: fake.url, minimumSize: 1_000_000, exclusions: .none).scan()
        #expect(files.map(\.name) == ["big.mov"])
    }
}

struct LocalModelPolicyTests {
    @Test func onlyReviewedModelItemsMayGo() throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        let lms = ".lmstudio/models"
        try fake.write(bytes: 20_000, to: "\(lms)/publisher/single/model-Q4_K_M.gguf")
        try fake.write(bytes: 20_000, to: "\(lms)/publisher/several/model-Q4_K_M.gguf")
        try fake.write(bytes: 20_000, to: "\(lms)/publisher/several/model-Q8_0.gguf")
        let catalog = fake.scan()
        let policy = fake.policy(for: catalog)
        #expect(catalog.models.count == 6)

        // Every reviewed item: manifests, blobs, LM Studio folders and files.
        for request in catalog.requests {
            #expect(policy.check(request.url, scope: .localModel, reviewed: request.reviewed) == nil, "\(request.url.path)")
        }

        // The same paths without review, or deleted outright, are refused.
        let manifest = try model(catalog, "llama3.1", "latest").items[0]
        let blob = URL(filePath: fake.blobPath("e"))
        #expect(RemovalPolicy(home: fake.url).check(manifest.url, scope: .localModel, reviewed: nil) == .outsideAllowedFolders)
        #expect(policy.check(blob, scope: .localModel, reviewed: nil, permanently: true) == .outsideAllowedFolders)

        // Anything else in or near the model folders, even when listed as allowed.
        let others = [
            fake.home.path(".ollama/models"), fake.home.path(".ollama/models/blobs"),
            fake.home.path(".ollama/models/manifests/registry.ollama.ai/library/llama3.1"),
            try fake.write(bytes: 100, to: ".ollama/id_ed25519"), try fake.write(bytes: 100, to: ".ollama/models/blobs/sha256-partial"),
            fake.home.path("\(lms)/publisher"), try fake.write(bytes: 100, to: ".lmstudio/settings.json"),
            try fake.write(bytes: 100, to: "\(lms)/publisher/single/config.json"),
            try fake.write(bytes: 100, to: "\(lms)/.internal/x/y.gguf").deletingLastPathComponent(),
            try fake.write(bytes: 100, to: "Documents/model.gguf"),
        ]
        var permissive = policy
        permissive.allowedItems.formUnion(others.map(CleanupPlan.canonicalPath))
        for url in others {
            #expect(permissive.check(url, scope: .localModel, reviewed: nil) == .outsideAllowedFolders, "\(url.path)")
        }

        // A folder where a file belongs, or a file where a model folder belongs.
        let folderAsFile = fake.home.path("\(lms)/publisher/several/odd.gguf")
        try FileManager.default.createDirectory(at: folderAsFile, withIntermediateDirectories: true)
        let fileAsFolder = try fake.write(bytes: 100, to: "\(lms)/publisher/loose.gguf")
        permissive.allowedItems.formUnion([folderAsFile, fileAsFolder].map(CleanupPlan.canonicalPath))
        #expect(permissive.check(folderAsFile, scope: .localModel, reviewed: nil) == .unsupportedKind)
        #expect(permissive.check(fileAsFolder, scope: .localModel, reviewed: nil) == .unsupportedKind)

        // Changed since the scan, or hard-linked so removal frees nothing.
        let qwenWeights = try #require(catalog.blobs[fake.blobPath("d")])
        try Data(repeating: 1, count: 100).write(to: qwenWeights.url)
        #expect(policy.check(qwenWeights.url, scope: .localModel, reviewed: qwenWeights.fingerprint) == .changedSinceReview)
        try FileManager.default.linkItem(at: blob, to: fake.home.path("copy.bin"))
        #expect(policy.check(blob, scope: .localModel, reviewed: nil) == .hardLinked)

        // Other scopes gain nothing: junk and backups still can't reach model folders.
        let plain = RemovalPolicy(home: fake.url)
        #expect(plain.check(manifest.url, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(plain.check(manifest.url, scope: .deviceBackup, reviewed: nil) == .outsideAllowedFolders)
        #expect(plain.check(manifest.url, scope: .appLeftover, reviewed: nil) == .outsideAllowedFolders)
    }
}

struct LocalModelRemovalTests {
    @Test func removesAModelWithOnlyTheBlobsNothingElseUses() throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        let catalog = fake.scan()
        let policy = fake.policy(for: catalog)
        let latest = try model(catalog, "llama3.1", "latest"), eight = try model(catalog, "llama3.1", "8b")
        let references = LocalModelScanner(home: fake.url).ollamaReferences()

        let alone = LocalModelRemoval.paths(for: [latest], in: catalog, inUse: [:], references: references, policy: policy)
        #expect(alone.failures.isEmpty)
        #expect(alone.urls.map(CleanupPlan.canonicalPath) == [latest.id, fake.blobPath("a")])

        // Both tags: manifests first, then their config blobs and the weights; the licence qwen uses stays.
        let both = LocalModelRemoval.paths(for: [latest, eight], in: catalog, inUse: [:], references: references, policy: policy)
        #expect(both.urls.map(CleanupPlan.canonicalPath) == [latest.id, eight.id, fake.blobPath("a"), fake.blobPath("b"), fake.blobPath("e")])

        // A model pulled after the scan that uses the weights keeps them.
        try fake.manifest("llama3.1", "8b-instruct", config: ModelHome.digest("b"), layers: [ModelHome.digest("e")])
        let newer = LocalModelScanner(home: fake.url).ollamaReferences()
        let kept = LocalModelRemoval.paths(for: [latest, eight], in: catalog, inUse: [:], references: newer, policy: policy)
        #expect(kept.urls.map(CleanupPlan.canonicalPath) == [latest.id, eight.id, fake.blobPath("a")])
    }

    @Test func holdsBackRunningStoresUnreadableManifestsAndChangedModels() throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        let catalog = fake.scan()
        let policy = fake.policy(for: catalog)
        let latest = try model(catalog, "llama3.1", "latest"), qwen = try model(catalog, "someone/qwen2.5", "7b")
        let references = LocalModelScanner(home: fake.url).ollamaReferences()

        let running = LocalModelRemoval.paths(for: [latest], in: catalog, inUse: [.ollama: "Ollama is running"],
                                              references: references, policy: policy)
        #expect(running.urls.isEmpty)
        #expect(running.failures.map(\.message) == ["Ollama is running"])

        let unknown = LocalModelRemoval.paths(for: [latest], in: catalog, inUse: [:], references: nil, policy: policy)
        #expect(unknown.urls.isEmpty)
        #expect(unknown.failures.count == 1)

        // Its own weights changed since the scan: the whole model stays, manifest included; the other one goes.
        try Data(repeating: 2, count: 1_000).write(to: URL(filePath: fake.blobPath("d")))
        let changed = LocalModelRemoval.paths(for: [qwen, latest], in: catalog, inUse: [:], references: references, policy: policy)
        #expect(changed.failures.map(\.message) == [RemovalPolicy.Refusal.changedSinceReview.description])
        #expect(changed.urls.map(CleanupPlan.canonicalPath) == [latest.id, fake.blobPath("a")])
    }

    @Test func trashesTheItemsAndForgetsRemovedModels() throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        let catalog = fake.scan()
        let policy = fake.policy(for: catalog)
        let latest = try model(catalog, "llama3.1", "latest"), eight = try model(catalog, "llama3.1", "8b")
        let (urls, failures) = LocalModelRemoval.paths(for: [latest, eight], in: catalog, inUse: [:],
                                                       references: LocalModelScanner(home: fake.url).ollamaReferences(), policy: policy)
        #expect(failures.isEmpty)

        let trash = fake.home.path(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let requests = catalog.requests.filter { urls.map(CleanupPlan.canonicalPath).contains(CleanupPlan.canonicalPath($0.url)) }
        let outcome = Cleaner.remove(requests, scope: .localModel, permanently: false, policy: policy, moveToTrash: { url in
            let destination = trash.appending(path: UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
        #expect(outcome.failures.isEmpty)
        #expect(outcome.removed.count == 5)
        #expect(!FileManager.default.fileExists(atPath: fake.blobPath("e")))
        #expect(FileManager.default.fileExists(atPath: fake.blobPath("f")))
        #expect(FileManager.default.fileExists(atPath: fake.blobPath("d")))

        var remaining = catalog
        remaining.forget(removed: Set(outcome.removed.map(CleanupPlan.canonicalPath)))
        #expect(remaining.models.map(\.name) == ["someone/qwen2.5"])
        // The licence is now qwen's alone.
        let qwen = try model(remaining, "someone/qwen2.5", "7b")
        #expect(remaining.sharedSize(of: qwen) == 0)
        #expect(remaining.freedBlobs([qwen.id]).contains(fake.blobPath("f")))
        // What Ollama would now read agrees.
        #expect(fake.scan().models.map(\.name) == ["someone/qwen2.5"])
    }
}

@MainActor
struct LocalModelsModelTests {
    @Test func neverPreselectsAndHoldsBackARunningStore() async throws {
        let fake = try ModelHome()
        try fake.pullThreeModels()
        try fake.write(bytes: 20_000, to: ".lmstudio/models/publisher/model/model-Q4_K_M.gguf")
        let model = LocalModelsModel()
        model.scanner = LocalModelScanner(home: fake.url)
        model.running = { (["com.example.editor"], ["zsh", "ollama"]) }
        await model.scan()

        #expect(model.catalog.models.count == 4)
        #expect(model.selection.isEmpty)
        #expect(model.inUse == [.ollama: "Ollama is running"])
        let ollama = try #require(model.visibleModels.first { $0.store == .ollama })
        let lmStudio = try #require(model.visibleModels.first { $0.store == .lmStudio })
        model.toggle(ollama)
        #expect(model.selection.isEmpty)
        model.toggle(lmStudio)
        #expect(model.selection == [lmStudio.id])
        #expect(model.selectedSize == lmStudio.items[0].size)

        // Ignoring a model's folder drops it and its selection.
        model.applyExclusions(Exclusions([lmStudio.id]))
        #expect(model.selection.isEmpty)
        #expect(model.catalog.models.count == 3)
    }

    @Test func storesAreInUseByAppHelperOrCommand() {
        #expect(LocalModel.Store.lmStudio.inUseReason(runningBundleIDs: ["ai.elementlabs.lmstudio.helper"], runningTools: []) == "LM Studio is running")
        #expect(LocalModel.Store.lmStudio.inUseReason(runningBundleIDs: [], runningTools: ["lms"]) == "LM Studio is running")
        #expect(LocalModel.Store.lmStudio.inUseReason(runningBundleIDs: [], runningTools: ["lm studio"]) == "LM Studio is running")
        #expect(LocalModel.Store.ollama.inUseReason(runningBundleIDs: [], runningTools: ["ollama"]) == "Ollama is running")
        #expect(LocalModel.Store.ollama.inUseReason(runningBundleIDs: ["com.electron.ollama"], runningTools: []) == "Ollama is running")
        #expect(LocalModel.Store.ollama.inUseReason(runningBundleIDs: ["com.example.ollamaish"], runningTools: ["llama-server"]) == nil)
        // The app's own executable name, as RunningTools reports it.
        #expect(RunningTools.nameTokens("/Applications/LM Studio.app/Contents/MacOS/LM Studio").contains("lm studio"))
        #expect(RunningTools.nameTokens("/Applications/Ollama.app/Contents/Resources/ollama").contains("ollama"))
    }
}
