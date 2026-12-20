import Darwin
import Foundation
import Testing
@testable import DonDep

/// A home with the model folders of Hugging Face's hub, Torch hub, Whisper and Keras, laid out as the libraries write
/// them: the hub's snapshots link to blobs, so a file two revisions share is stored once.
private final class PythonModelHome {
    let home: TemporaryDirectory
    var url: URL { home.url }
    var root: String { CleanupPlan.canonicalPath(home.url) }
    var hub: String { root + "/.cache/huggingface/hub" }

    init() throws { home = try TemporaryDirectory() }

    @discardableResult
    func write(bytes: Int, to path: String) throws -> URL { try home.write(bytes: bytes, to: path) }

    /// A hub repository folder with a blob per file, linked from each revision's snapshot as the hub does.
    func repo(_ folder: String, files: [String: Int], revisions: [String] = ["0123abcd"]) throws {
        for (name, bytes) in files {
            let blob = "\(folder)/blobs/\(String(name.hash, radix: 16).replacingOccurrences(of: "-", with: "f"))"
            try write(bytes: bytes, to: ".cache/huggingface/hub/" + blob)
            for revision in revisions {
                let link = URL(filePath: "\(hub)/\(folder)/snapshots/\(revision)/\(name)")
                try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "../../blobs/" + blob.split(separator: "/").last!)
            }
        }
        try Data("0123abcd".utf8).write(to: URL(filePath: "\(hub)/\(folder)/refs/main").creatingParent())
    }

    func allocated(_ path: String) -> Int64 {
        var info = stat()
        return lstat(path, &info) == 0 ? info.allocatedSize : -1
    }

    func scan() -> LocalModelCatalog { LocalModelScanner(home: url, exclusions: .none).scan() }

    func policy(for catalog: LocalModelCatalog) -> RemovalPolicy {
        var policy = RemovalPolicy(home: url)
        policy.exclusions = .none
        policy.allowedItems = Set(catalog.requests.map { CleanupPlan.canonicalPath($0.url) })
        return policy
    }
}

private extension URL {
    func creatingParent() throws -> URL {
        try FileManager.default.createDirectory(at: deletingLastPathComponent(), withIntermediateDirectories: true)
        return self
    }
}

private func model(_ catalog: LocalModelCatalog, _ store: LocalModel.Store, _ name: String) throws -> LocalModel {
    try #require(catalog.models.first { $0.store == store && $0.name == name })
}

struct PythonModelScanTests {
    @Test func listsEachHubRepositoryOnceWithItsBlobsCountedOnce() throws {
        let fake = try PythonModelHome()
        // Two revisions of one model share the tokenizer; the weights changed.
        try fake.repo("models--meta-llama--Llama-3.2-1B", files: ["model.safetensors": 300_000, "tokenizer.json": 40_000],
                      revisions: ["0123abcd", "4567ef01"])
        try fake.repo("models--gpt2", files: ["model.safetensors": 90_000])
        try fake.repo("datasets--openai--gsm8k", files: ["train.parquet": 50_000])
        // Not repositories: the hub's locks and version file, a Space, an empty model, a link to a folder elsewhere.
        try fake.write(bytes: 10, to: ".cache/huggingface/hub/.locks/models--gpt2/abc.lock")
        try fake.write(bytes: 10, to: ".cache/huggingface/hub/version.txt")
        try fake.repo("spaces--someone--demo", files: ["app.py": 2_000])
        try FileManager.default.createDirectory(atPath: fake.hub + "/models--empty--model/refs", withIntermediateDirectories: true)
        let elsewhere = try fake.write(bytes: 50_000, to: "Elsewhere/models--x--y/blobs/abc").deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.createSymbolicLink(atPath: fake.hub + "/models--linked--model", withDestinationPath: elsewhere.path)

        let catalog = fake.scan()
        #expect(Set(catalog.models.map(\.name)) == ["meta-llama/Llama-3.2-1B", "gpt2", "openai/gsm8k"])
        let llama = try model(catalog, .huggingFace, "meta-llama/Llama-3.2-1B")
        let blobs = try FileManager.default.contentsOfDirectory(atPath: fake.hub + "/models--meta-llama--Llama-3.2-1B/blobs")
        // Each blob once, and the ref naming the current revision; the snapshots' links take no space.
        let expected = blobs.reduce(Int64(0)) { $0 + fake.allocated(fake.hub + "/models--meta-llama--Llama-3.2-1B/blobs/" + $1) }
            + fake.allocated(fake.hub + "/models--meta-llama--Llama-3.2-1B/refs/main")
        #expect(llama.items.map(\.path) == [fake.hub + "/models--meta-llama--Llama-3.2-1B"])
        #expect(catalog.freedSize([llama.id]) == expected)
        #expect(llama.downloaded != nil)
        #expect(!llama.isDataset && llama.details.isEmpty)
        let dataset = try model(catalog, .huggingFace, "openai/gsm8k")
        #expect(dataset.isDataset && dataset.details == ["Dataset"])
    }

    @Test func dataAnotherPathSharesFreesNothing() throws {
        let fake = try PythonModelHome()
        try fake.repo("models--org--shared", files: ["model.safetensors": 200_000, "config.json": 4_000])
        let blobs = fake.hub + "/models--org--shared/blobs"
        let weights = try #require(try FileManager.default.contentsOfDirectory(atPath: blobs).first {
            fake.allocated(blobs + "/" + $0) > 100_000
        })
        let before = try model(fake.scan(), .huggingFace, "org/shared").items[0].size
        // The weights also hard-linked into a project: removing the cache folder doesn't free them.
        try FileManager.default.createDirectory(atPath: fake.root + "/Project", withIntermediateDirectories: true)
        try FileManager.default.linkItem(atPath: blobs + "/" + weights, toPath: fake.root + "/Project/model.safetensors")
        let after = try model(fake.scan(), .huggingFace, "org/shared").items[0].size
        #expect(after == before - fake.allocated(blobs + "/" + weights))
    }

    @Test func listsTorchWhisperAndKerasFilesOneByOne() throws {
        let fake = try PythonModelHome()
        try fake.write(bytes: 100_000, to: ".cache/torch/hub/checkpoints/resnet50-0676ba61.pth")
        try fake.write(bytes: 60_000, to: ".cache/whisper/large-v3.pt")
        try fake.write(bytes: 30_000, to: ".cache/whisper/base.en.pt")
        try fake.write(bytes: 40_000, to: ".keras/models/vgg16_weights_tf_dim_ordering_tf_kernels.h5")
        // Not models: Torch hub's code checkouts, a file Whisper doesn't write, Keras's settings, hidden, empty, linked
        // and hard-linked files.
        try fake.write(bytes: 5_000, to: ".cache/torch/hub/pytorch_vision_main/hubconf.py")
        try fake.write(bytes: 5_000, to: ".cache/whisper/notes.txt")
        try fake.write(bytes: 500, to: ".keras/keras.json")
        try fake.write(bytes: 5_000, to: ".cache/torch/hub/checkpoints/.partial")
        try fake.write(bytes: 0, to: ".keras/models/empty.h5")
        let shared = try fake.write(bytes: 50_000, to: ".cache/torch/hub/checkpoints/shared.pth")
        try FileManager.default.linkItem(at: shared, to: fake.home.path("copy.pth"))
        try FileManager.default.createSymbolicLink(atPath: fake.root + "/.cache/whisper/tiny.pt", withDestinationPath: shared.path)

        let catalog = fake.scan()
        #expect(Set(catalog.models.map { "\($0.store.rawValue):\($0.name)" })
                == ["torch:resnet50-0676ba61", "whisper:large-v3", "whisper:base.en", "keras:vgg16_weights_tf_dim_ordering_tf_kernels"])
        let whisper = try model(catalog, .whisper, "large-v3")
        #expect(whisper.details == ["PT"])
        #expect(whisper.items.map(\.path) == [fake.root + "/.cache/whisper/large-v3.pt"])
        #expect(whisper.items[0].size == fake.allocated(fake.root + "/.cache/whisper/large-v3.pt"))
    }

    @Test func removalReachesExactlyTheListedShapes() throws {
        let fake = try PythonModelHome()
        try fake.repo("models--org--name", files: ["model.safetensors": 20_000])
        try fake.write(bytes: 20_000, to: ".cache/torch/hub/checkpoints/model.pth")
        try fake.write(bytes: 20_000, to: ".cache/whisper/small.pt")
        try fake.write(bytes: 20_000, to: ".keras/models/model.h5")
        let catalog = fake.scan()
        #expect(catalog.models.count == 4)
        let policy = fake.policy(for: catalog)
        for item in catalog.models.flatMap(\.items) {
            #expect(policy.check(item.url, scope: .localModel, reviewed: item.fingerprint) == nil, "\(item.path)")
        }

        // Nothing else in or beside those folders, even when listed.
        let others = [fake.hub, fake.hub + "/models--org--name/blobs", fake.hub + "/models--org--name/refs/main",
                      fake.hub + "/.locks", fake.hub + "/version.txt", fake.root + "/.cache/huggingface/token",
                      fake.root + "/.cache/torch/hub/checkpoints", fake.root + "/.cache/torch/hub/pytorch_vision_main",
                      fake.root + "/.cache/whisper/notes.txt", fake.root + "/.keras/keras.json", fake.root + "/.keras/models"]
        for path in others where !FileManager.default.fileExists(atPath: path) { _ = try fake.write(bytes: 100, to: String(path.dropFirst(fake.root.count + 1))) }
        var permissive = policy
        permissive.allowedItems.formUnion(others)
        for path in others {
            #expect(permissive.check(URL(filePath: path), scope: .localModel, reviewed: nil) == .outsideAllowedFolders, "\(path)")
        }
        // A folder where a model file belongs, a file where a repository folder belongs.
        let folderAsFile = fake.root + "/.cache/whisper/folder.pt"
        try FileManager.default.createDirectory(atPath: folderAsFile, withIntermediateDirectories: true)
        let fileAsFolder = try fake.write(bytes: 100, to: ".cache/huggingface/hub/models--file--repo")
        permissive.allowedItems.formUnion([folderAsFile, fileAsFolder.path])
        #expect(permissive.check(URL(filePath: folderAsFile), scope: .localModel, reviewed: nil) == .unsupportedKind)
        #expect(permissive.check(fileAsFolder, scope: .localModel, reviewed: nil) == .unsupportedKind)

        // Junk and other scopes still can't reach models.
        let plain = RemovalPolicy(home: fake.url)
        let repo = URL(filePath: fake.hub + "/models--org--name")
        #expect(plain.check(repo, scope: .junk, reviewed: nil) == .outsideAllowedFolders)
        #expect(plain.check(repo, scope: .appLeftover, reviewed: nil) == .outsideAllowedFolders)
        #expect(plain.check(repo, scope: .localModel, reviewed: nil) == .outsideAllowedFolders)
    }

    @Test func readsHubFolderNames() {
        #expect(LocalModelScanner.huggingFaceRepo("models--meta-llama--Llama-3.2-1B")?.name == "meta-llama/Llama-3.2-1B")
        #expect(LocalModelScanner.huggingFaceRepo("models--gpt2")?.name == "gpt2")
        #expect(LocalModelScanner.huggingFaceRepo("datasets--openai--gsm8k")?.isDataset == true)
        for name in ["models--", "models----x", "models--a--b--c", "spaces--a--b", ".locks", "version.txt", "model--a--b", "models--a--"] {
            #expect(LocalModelScanner.huggingFaceRepo(name) == nil, "\(name)")
        }
    }
}

struct PythonModelRemovalTests {
    @Test func movesTheWholeRepositoryAndHoldsOneAProgramUses() throws {
        let fake = try PythonModelHome()
        try fake.repo("models--org--name", files: ["model.safetensors": 20_000], revisions: ["a1", "b2"])
        try fake.write(bytes: 20_000, to: ".cache/whisper/small.pt")
        let catalog = fake.scan()
        let policy = fake.policy(for: catalog)
        let repo = try model(catalog, .huggingFace, "org/name"), whisper = try model(catalog, .whisper, "small")

        // A program has the weights open (loading or downloading them): that model stays, the other goes.
        let blob = try #require(try FileManager.default.contentsOfDirectory(atPath: fake.hub + "/models--org--name/blobs").first)
        let usage = ModelUsage(open: PathsInUse([fake.hub + "/models--org--name/blobs/" + blob]))
        #expect(usage.reason(for: repo) == "Used by a running program")
        #expect(usage.reason(for: whisper) == nil)
        let held = LocalModelRemoval.paths(for: [repo, whisper], in: catalog, inUse: [:], usage: usage, references: [:], policy: policy)
        #expect(held.urls.map(CleanupPlan.canonicalPath) == [whisper.id])
        #expect(held.failures.map(\.message) == ["Used by a running program"])
        // A program given the file as an argument holds it too.
        let named = ModelUsage(used: PathsInUse([whisper.id]))
        #expect(LocalModelRemoval.paths(for: [whisper], in: catalog, inUse: [:], usage: named, references: [:], policy: policy).urls.isEmpty)

        let (urls, failures) = LocalModelRemoval.paths(for: [repo, whisper], in: catalog, inUse: [:], references: [:], policy: policy)
        #expect(failures.isEmpty)
        let trash = fake.home.path(".Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let requests = catalog.requests.filter { urls.map(CleanupPlan.canonicalPath).contains(CleanupPlan.canonicalPath($0.url)) }
        let outcome = Cleaner.remove(requests, scope: .localModel, permanently: false, policy: policy, moveToTrash: { url in
            let destination = trash.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: destination)
            return destination
        })
        #expect(outcome.failures.isEmpty)
        #expect(outcome.removed.count == 2)
        // The snapshots' links still lead to the blobs in the Trash, so Put Back returns a working repository.
        let snapshot = trash.appending(path: "models--org--name/snapshots/a1/model.safetensors").path
        #expect(FileManager.default.contents(atPath: snapshot)?.count == 20_000)
        #expect(fake.scan().models.isEmpty)
    }
}

@MainActor
struct PythonModelsModelTests {
    @Test func neverPreselectsAndHoldsAModelAProgramUses() async throws {
        let fake = try PythonModelHome()
        try fake.repo("models--org--name", files: ["model.safetensors": 20_000])
        try fake.write(bytes: 20_000, to: ".cache/whisper/small.pt")
        let whisperPath = fake.root + "/.cache/whisper/small.pt"
        let model = LocalModelsModel()
        model.scanner = LocalModelScanner(home: fake.url)
        model.running = { ([], ["zsh"]) }
        model.usage = { _ in ModelUsage(open: PathsInUse([whisperPath])) }
        await model.scan()

        #expect(model.catalog.models.count == 2)
        #expect(model.selection.isEmpty)
        let whisper = try #require(model.visibleModels.first { $0.store == .whisper })
        let repo = try #require(model.visibleModels.first { $0.store == .huggingFace })
        #expect(model.heldReason(whisper) == "Used by a running program")
        #expect(model.heldReason(repo) == nil)
        model.toggle(whisper)
        #expect(model.selection.isEmpty)
        model.toggle(repo)
        #expect(model.selection == [repo.id])
    }

    @Test func hubAndWhisperCommandsHoldTheirModels() {
        #expect(LocalModel.Store.huggingFace.inUseReason(runningBundleIDs: [], runningTools: ["hf"]) == "Hugging Face is running")
        #expect(LocalModel.Store.huggingFace.inUseReason(runningBundleIDs: [], runningTools: ["huggingface-cli"]) == "Hugging Face is running")
        #expect(LocalModel.Store.whisper.inUseReason(runningBundleIDs: [], runningTools: ["whisper"]) == "Whisper is running")
        #expect(LocalModel.Store.torch.inUseReason(runningBundleIDs: [], runningTools: ["python3"]) == nil)
        #expect(RunningTools.nameTokens("/opt/homebrew/bin/huggingface-cli").contains("huggingface-cli"))
    }
}
