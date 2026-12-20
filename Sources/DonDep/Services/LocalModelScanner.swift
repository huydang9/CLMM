import Darwin
import Foundation

/// A model Ollama, LM Studio or a Python library downloaded, listed by name so it can be judged, instead of as
/// anonymous blobs.
struct LocalModel: Identifiable, Hashable, Sendable {
    enum Store: String, CaseIterable, Sendable {
        case ollama, lmStudio, huggingFace, torch, whisper, keras

        var title: String {
            switch self {
            case .ollama: "Ollama"
            case .lmStudio: "LM Studio"
            case .huggingFace: "Hugging Face"
            case .torch: "PyTorch"
            case .whisper: "Whisper"
            case .keras: "Keras"
            }
        }

        /// Command names whose running holds the store's models back: the CLI, the server and the app's own executable.
        /// The Python libraries run inside any Python program, which no name tells apart; their models are held back
        /// while a program has one open or names it instead (`ModelUsage`).
        var tools: [String] {
            switch self {
            case .ollama: ["ollama"]
            case .lmStudio: ["LM Studio", "lms", "llmster"]
            case .huggingFace: ["hf", "huggingface-cli"]
            case .whisper: ["whisper"]
            case .torch, .keras: []
            }
        }

        /// Bundle IDs of the store's app; its helpers count too (`JunkRules.isInUse`). The executable names in `tools`
        /// catch the app whatever its bundle ID.
        var appIDs: [String] {
            switch self {
            case .ollama: ["com.electron.ollama", "com.ollama.ollama"]
            case .lmStudio: ["ai.elementlabs.lmstudio"]
            case .huggingFace, .torch, .whisper, .keras: []
            }
        }

        var symbol: String {
            switch self {
            case .ollama: "cpu"
            case .lmStudio: "cube.fill"
            case .huggingFace: "face.smiling.inverse"
            case .torch: "flame.fill"
            case .whisper: "waveform"
            case .keras: "square.stack.3d.down.right.fill"
            }
        }

        /// "Ollama is running" while the app, its server or its CLI runs: a model may be loaded or downloading.
        func inUseReason(runningBundleIDs: Set<String>, runningTools: Set<String>) -> String? {
            let lowered = Set(runningBundleIDs.map { $0.lowercased() })
            let inUse = appIDs.contains { JunkRules.isInUse($0, runningBundleIDs: lowered) }
                || tools.contains { runningTools.contains($0.lowercased()) }
            return inUse ? String(localized: "\(title) is running") : nil
        }
    }

    /// A file or folder removal moves to the Trash, as it was when listed.
    struct Item: Equatable, Sendable {
        let url: URL
        /// Allocated size.
        let size: Int64
        let fingerprint: Fingerprint?

        var path: String { CleanupPlan.canonicalPath(url) }
    }

    let store: Store
    /// "llama3.2", "huihui_ai/deepseek-r1" or "lmstudio-community/Qwen3-8B-GGUF".
    let name: String
    /// Ollama's tag ("latest", "8b"), or the quantization of an LM Studio model ("Q4_K_M", "4-bit").
    let tag: String?
    /// Parameter count, quantization or format, e.g. ["8.0B", "Q4_K_M"] or ["MLX"].
    let details: [String]
    /// When it was downloaded: the Ollama manifest's modification date, or the newest of the LM Studio files.
    let downloaded: Date?
    /// What removing it moves to the Trash besides blobs: an Ollama manifest, an LM Studio model folder or model files.
    let items: [Item]
    /// Paths of the Ollama blobs it uses; `LocalModelCatalog` knows which other models use them too.
    var blobs: [String] = []
    /// A Hugging Face dataset rather than a model.
    var isDataset = false

    /// The first item's path: the manifest for Ollama, so blob users and selections speak of the same thing.
    var id: String { items[0].path }
    var anchor: URL { items[0].url }

    static func == (lhs: LocalModel, rhs: LocalModel) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Every listed model with the Ollama blobs they use. Ollama keeps one copy of a layer that several models share (the
/// same weights under two tags, a common licence or template), so removing a model frees only the blobs no other
/// manifest names. Sizes here are always what removal really frees.
struct LocalModelCatalog: Sendable {
    var models: [LocalModel] = []
    /// Blobs that listed models use, by path.
    var blobs: [String: LocalModel.Item] = [:]
    /// Which manifests use each blob, by manifest path: every readable manifest, also those not listed (ignored ones).
    var users: [String: Set<String>] = [:]

    /// The blobs removing `selection` frees: used by a selected model and by nothing outside the selection.
    func freedBlobs(_ selection: Set<String>, users: [String: Set<String>]? = nil) -> [String] {
        let users = users ?? self.users
        let used = Set(models.filter { selection.contains($0.id) }.flatMap(\.blobs))
        return used.filter { blob in
            guard blobs[blob] != nil, let names = users[blob], !names.isEmpty else { return false }
            return names.isSubset(of: selection)
        }.sorted()
    }

    /// What removing `selection` frees: the models' own items and the blobs only they use.
    func freedSize(_ selection: Set<String>) -> Int64 {
        let own = models.filter { selection.contains($0.id) }.flatMap(\.items).reduce(0) { $0 + $1.size }
        return own + freedBlobs(selection).reduce(0) { $0 + (blobs[$1]?.size ?? 0) }
    }

    /// Bytes of `model`'s blobs that another model also uses, which stay when it alone is removed.
    func sharedSize(of model: LocalModel) -> Int64 {
        model.blobs.filter { (users[$0]?.count ?? 0) > 1 }.reduce(0) { $0 + (blobs[$1]?.size ?? 0) }
    }

    /// Every path the review covers, models' own items before blobs, so removal trashes a manifest before its data.
    var requests: [Cleaner.Request] {
        let items = models.flatMap(\.items) + blobs.keys.sorted().compactMap { blobs[$0] }
        return items.map { Cleaner.Request(url: $0.url, reviewed: $0.fingerprint, size: $0.size) }
    }

    func size(of path: String) -> Int64? {
        blobs[path]?.size ?? models.lazy.flatMap(\.items).first { $0.path == path }?.size
    }

    /// Drops what was removed: whole models, and blobs that went with them.
    mutating func forget(removed: Set<String>) {
        let gone = Set(models.filter { $0.items.allSatisfy { removed.contains($0.path) } }.map(\.id))
        models.removeAll { gone.contains($0.id) }
        for path in removed { blobs[path] = nil }
        for (blob, names) in users { users[blob] = names.subtracting(gone) }
    }

    /// Leaves out models with anything on the ignore list among their items or blobs.
    mutating func apply(_ exclusions: Exclusions) {
        models.removeAll { model in
            model.items.contains { exclusions.excludes($0.url) || exclusions.hasExcludedItems(inside: $0.url) }
                || model.blobs.contains { exclusions.excludes($0) }
        }
        let used = Set(models.flatMap(\.blobs))
        blobs = blobs.filter { used.contains($0.key) }
    }
}

/// Finds the models of Ollama (`~/.ollama/models`) and LM Studio (`~/.lmstudio/models`), and those Python libraries
/// downloaded: Hugging Face's hub cache (`~/.cache/huggingface/hub`, one folder per model or dataset), Torch hub's
/// checkpoints, Whisper's and Keras's models; read-only. Only these default folders are read: `OLLAMA_MODELS`,
/// `HF_HOME`, `HF_HUB_CACHE`, `TORCH_HOME`, `XDG_CACHE_HOME`, `KERAS_HOME` and a models folder moved in LM Studio's
/// settings are not followed, because an app started from the Dock doesn't see the shell's variables and any other
/// folder would widen what removal may reach. A folder reached through a symbolic link is not read either. When
/// something can't be told for sure (an unreadable Ollama manifest, a blob or model file that is a link or
/// hard-linked), the models it concerns are left out.
struct LocalModelScanner: Sendable {
    static let ollamaFolder = ".ollama/models"
    static let lmStudioFolder = ".lmstudio/models"
    /// `models--<org>--<name>` and `datasets--<org>--<name>` folders, each holding blobs, the snapshots that link to them
    /// and refs.
    static let huggingFaceFolder = ".cache/huggingface/hub"
    /// Weights `torch.hub.load_state_dict_from_url` downloaded (torchvision's included), one file each.
    static let torchFolder = ".cache/torch/hub/checkpoints"
    /// OpenAI Whisper's models, one `.pt` file each.
    static let whisperFolder = ".cache/whisper"
    /// Weights Keras applications downloaded, one file each.
    static let kerasFolder = ".keras/models"
    /// Every folder models are looked for in, and the only ones removal of models may reach into.
    static let folders = [ollamaFolder, lmStudioFolder, huggingFaceFolder, torchFolder, whisperFolder, kerasFolder]
    /// Manifests and MLX `config.json` files are small; anything bigger is not a model description.
    static let jsonLimit: Int64 = 1_024 * 1_024

    var home: URL = FileFacts.userHome
    var exclusions: Exclusions = .saved

    var homePath: String { CleanupPlan.canonicalPath(home) }
    var ollamaRoot: String { homePath + "/" + Self.ollamaFolder }
    var lmStudioRoot: String { homePath + "/" + Self.lmStudioFolder }

    func scan(progress: (@Sendable (String) -> Void)? = nil) -> LocalModelCatalog {
        FileFacts.withoutMaterializing {
            var catalog = LocalModelCatalog()
            if let ollama = scanOllama(progress: progress) { catalog = ollama }
            catalog.models += scanLMStudio(progress: progress)
            catalog.models += scanHuggingFace(progress: progress)
            catalog.models += scanFiles(of: .torch, in: Self.torchFolder, progress: progress)
            catalog.models += scanFiles(of: .whisper, in: Self.whisperFolder, progress: progress)
            catalog.models += scanFiles(of: .keras, in: Self.kerasFolder, progress: progress)
            catalog.apply(exclusions)
            return catalog
        }
    }

    // MARK: Ollama

    /// One manifest: `manifests/<registry>/<namespace>/<model>/<tag>`, JSON naming its config and layers by digest.
    struct OllamaManifest: Sendable {
        let path: String
        let registry: String, namespace: String, model: String, tag: String
        /// Digests of the config and every layer, each `sha256:` and 64 hex digits.
        let digests: [String]
        let configDigest: String?

        /// What `ollama list` shows: the short name for the default registry's library.
        var name: String {
            if registry == "registry.ollama.ai" { return namespace == "library" ? model : "\(namespace)/\(model)" }
            return "\(registry)/\(namespace)/\(model)"
        }

        /// Nil when the data is not a manifest at all (no `layers`), which names no blob. A manifest with a digest that
        /// isn't `sha256:` and 64 lowercase hex digits is returned as it is; `isWellFormed` tells.
        static func parse(_ data: Data, path: String, components: [String]) -> OllamaManifest? {
            struct Layer: Decodable { let digest: String }
            struct Body: Decodable { let config: Layer?; let layers: [Layer] }
            guard components.count == 4, let body = try? JSONDecoder().decode(Body.self, from: data) else { return nil }
            let digests = ([body.config].compactMap { $0 } + body.layers).map(\.digest)
            return OllamaManifest(path: path, registry: components[0], namespace: components[1], model: components[2],
                                  tag: components[3], digests: digests, configDigest: body.config?.digest)
        }

        /// Every digest leads to a blob file, so none can lead out of `blobs`.
        var isWellFormed: Bool { digests.allSatisfy { LocalModelScanner.blobName(for: $0) != nil } }
    }

    /// `sha256:<64 hex>` becomes the blob file `sha256-<hex>`; anything else is nil.
    static func blobName(for digest: String) -> String? {
        guard digest.hasPrefix("sha256:") else { return nil }
        let hex = digest.dropFirst("sha256:".count)
        guard hex.count == 64, hex.allSatisfy({ $0.isHexDigit && !$0.isUppercase }) else { return nil }
        return "sha256-" + hex
    }

    /// Every manifest under `manifests`, four levels down, where Ollama's own `*/*/*/*` pattern finds them (hidden names
    /// included, as it matches those too). Nil when the folder or anything that may be a manifest can't be read with
    /// certainty (a symbolic link on the way, a placeholder, an unreadable or oversized file, a malformed digest): then
    /// no one can tell which blobs are still needed. A file that isn't JSON with `layers` names no blob and is passed over.
    func ollamaManifests() -> [OllamaManifest]? {
        let root = ollamaRoot + "/manifests"
        guard isReadableRoot(ollamaRoot) else { return nil }
        guard let rootFacts = Fingerprint(path: root) else { return [] }
        guard rootFacts.isDirectory else { return nil }
        var manifests: [OllamaManifest] = []
        var unreadable = false
        func visit(_ folder: String, _ components: [String]) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { unreadable = true; return }
            for name in names.sorted() {
                let path = folder + "/" + name, parts = components + [name]
                guard let facts = Fingerprint(path: path) else { unreadable = true; continue }
                if facts.isSymlink || facts.isDataless {
                    unreadable = true
                } else if parts.count < 4 {
                    if facts.isDirectory { visit(path, parts) }
                } else if facts.isRegularFile {
                    guard let data = Self.smallFile(path, facts: facts) else { unreadable = true; continue }
                    guard let manifest = OllamaManifest.parse(data, path: path, components: parts) else { continue }
                    if manifest.isWellFormed { manifests.append(manifest) } else { unreadable = true }
                }
            }
        }
        visit(root, [])
        return unreadable ? nil : manifests
    }

    /// Blob path → paths of the manifests using it, read again right before removal. Nil when unsure.
    func ollamaReferences() -> [String: Set<String>]? {
        guard let manifests = FileFacts.withoutMaterializing({ ollamaManifests() }) else { return nil }
        return references(of: manifests)
    }

    private func references(of manifests: [OllamaManifest]) -> [String: Set<String>] {
        var users: [String: Set<String>] = [:]
        for manifest in manifests {
            for digest in manifest.digests {
                guard let blob = Self.blobName(for: digest) else { continue }
                users[ollamaRoot + "/blobs/" + blob, default: []].insert(manifest.path)
            }
        }
        return users
    }

    private func scanOllama(progress: (@Sendable (String) -> Void)?) -> LocalModelCatalog? {
        guard let manifests = ollamaManifests(), !manifests.isEmpty else { return nil }
        // Blobs moved elsewhere behind a link could only be refused at removal; better not to offer them.
        let blobFolder = ollamaRoot + "/blobs"
        if Fingerprint(path: blobFolder) != nil, FileFacts.realPath(blobFolder) != blobFolder { return nil }
        var catalog = LocalModelCatalog(users: references(of: manifests))
        for manifest in manifests {
            if Task.isCancelled { break }
            progress?(manifest.name)
            // Hidden names count as references above but are never offered, as removal would refuse them.
            guard Self.itemKind(of: manifest.path, home: homePath) == .file, let facts = Fingerprint(path: manifest.path) else { continue }
            var blobs: [String] = []
            var usable = true
            for digest in Set(manifest.digests) {
                guard let name = Self.blobName(for: digest) else { usable = false; break }
                let path = ollamaRoot + "/blobs/" + name
                if catalog.blobs[path] != nil { blobs.append(path); continue }
                guard let blob = Fingerprint(path: path) else { continue } // Missing: nothing to remove.
                // Only a plain file of its own: a link or hard link would make removal free nothing, or something else.
                guard blob.isRegularFile, blob.linkCount == 1, !blob.isDataless else { usable = false; break }
                let url = URL(filePath: path)
                catalog.blobs[path] = LocalModel.Item(url: url, size: FileSize.allocatedSize(of: url), fingerprint: blob)
                blobs.append(path)
            }
            guard usable else { continue }
            let url = URL(filePath: manifest.path)
            let item = LocalModel.Item(url: url, size: FileSize.allocatedSize(of: url), fingerprint: facts)
            catalog.models.append(LocalModel(store: .ollama, name: manifest.name, tag: manifest.tag,
                                             details: ollamaDetails(manifest), downloaded: Date(nanoseconds: facts.modifiedNanos),
                                             items: [item], blobs: blobs.sorted()))
        }
        let used = Set(catalog.models.flatMap(\.blobs))
        catalog.blobs = catalog.blobs.filter { used.contains($0.key) }
        return catalog
    }

    /// Parameter count and quantization from the model's config blob (`model_type` "8.0B", `file_type` "Q4_K_M").
    private func ollamaDetails(_ manifest: OllamaManifest) -> [String] {
        struct Config: Decodable {
            let model_type: String?
            let file_type: String?
        }
        guard let digest = manifest.configDigest, let name = Self.blobName(for: digest) else { return [] }
        let path = ollamaRoot + "/blobs/" + name
        guard let facts = Fingerprint(path: path), facts.isRegularFile, let data = Self.smallFile(path, facts: facts),
              let config = try? JSONDecoder().decode(Config.self, from: data) else { return [] }
        return [config.model_type, config.file_type].compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    // MARK: LM Studio

    /// Models in `<publisher>/<model>/`: GGUF files (shards `<base>-00001-of-00003.gguf` together) and MLX folders
    /// (`config.json` with `model_type`, and `.safetensors`). A folder holding one model goes whole, with its vision
    /// projector and readme; from a folder holding several, each model's own files go and shared files stay.
    private func scanLMStudio(progress: (@Sendable (String) -> Void)?) -> [LocalModel] {
        let root = lmStudioRoot
        guard isReadableRoot(root), let publishers = Self.folders(in: root) else { return [] }
        var models: [LocalModel] = []
        for publisher in publishers {
            for folder in Self.folders(in: root + "/" + publisher) ?? [] {
                if Task.isCancelled { return models }
                progress?(folder)
                models += lmStudioModels(publisher: publisher, folder: folder)
            }
        }
        return models
    }

    private func lmStudioModels(publisher: String, folder: String) -> [LocalModel] {
        let path = lmStudioRoot + "/" + publisher + "/" + folder
        guard let folderFacts = Fingerprint(path: path),
              let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return [] }
        var groups: [String: [String]] = [:]
        var hasSafetensors = false, mlxConfig: Data?
        for name in names where !name.hasPrefix(".") {
            let lowered = name.lowercased()
            if lowered.hasSuffix(".safetensors") { hasSafetensors = true }
            if name == "config.json", let facts = Fingerprint(path: path + "/" + name), facts.isRegularFile {
                mlxConfig = Self.smallFile(path + "/" + name, facts: facts)
            }
            guard lowered.hasSuffix(".gguf"), !lowered.hasPrefix("mmproj") else { continue }
            let stem = String(name.dropLast(".gguf".count))
            groups[Self.shardBase(stem) ?? stem, default: []].append(name)
        }
        let mlx = hasSafetensors && mlxConfig.map(Self.isMLXConfig) == true
        let modelName = publisher + "/" + folder

        // One model in the folder: the folder itself.
        if (groups.count == 1 && !mlx) || (groups.isEmpty && mlx) {
            let url = URL(filePath: path, directoryHint: .isDirectory)
            let measured = FileSize.measure(url)
            guard !measured.containsGitRepository else { return [] }
            let tag = groups.keys.first.flatMap(Self.quantization) ?? mlxConfig.flatMap(Self.mlxQuantization)
            return [LocalModel(store: .lmStudio, name: modelName, tag: tag, details: [mlx ? "MLX" : "GGUF"],
                               downloaded: measured.newestModification,
                               items: [LocalModel.Item(url: url, size: measured.allocated, fingerprint: folderFacts)])]
        }

        // Several: each GGUF model's own files, all plain files of their own, or the model is left out.
        return groups.sorted { $0.key < $1.key }.compactMap { base, files in
            var items: [LocalModel.Item] = []
            var newest: Date?
            for name in files.sorted() {
                let filePath = path + "/" + name
                guard let facts = Fingerprint(path: filePath), facts.isRegularFile, facts.linkCount == 1, !facts.isDataless else { return nil }
                let url = URL(filePath: filePath)
                items.append(LocalModel.Item(url: url, size: FileSize.allocatedSize(of: url), fingerprint: facts))
                let modified = Date(nanoseconds: facts.modifiedNanos)
                if modified > (newest ?? .distantPast) { newest = modified }
            }
            return LocalModel(store: .lmStudio, name: modelName, tag: Self.quantization(base) ?? base, details: ["GGUF"],
                              downloaded: newest, items: items)
        }
    }

    /// The base of a shard stem `<base>-NNNNN-of-MMMMM` (both numbers five digits), or nil.
    static func shardBase(_ stem: String) -> String? {
        let parts = stem.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count >= 4, parts[parts.count - 2].lowercased() == "of" else { return nil }
        let index = parts[parts.count - 3], total = parts[parts.count - 1]
        guard [index, total].allSatisfy({ $0.count == 5 && $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }) else { return nil }
        return parts.dropLast(3).joined(separator: "-")
    }

    /// The quantization at the end of a GGUF name, uppercased: "…-Q4_K_M" → "Q4_K_M", also IQ2_XS, F16, BF16 and F32.
    static func quantization(_ stem: String) -> String? {
        let pattern = /(?i)(?:^|[-_.])((?:i?q\d+(?:_[a-z0-9]+)*)|bf16|fp16|f16|f32)$/
        return stem.firstMatch(of: pattern).map { String($0.1).uppercased() }
    }

    static func isMLXConfig(_ data: Data) -> Bool {
        ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["model_type"] != nil
    }

    /// "4-bit" from an MLX config's `quantization.bits`.
    static func mlxQuantization(_ data: Data) -> String? {
        guard let config = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let quantization = config["quantization"] as? [String: Any], let bits = quantization["bits"] as? Int else { return nil }
        return "\(bits)-bit"
    }

    // MARK: Hugging Face, Torch hub, Whisper and Keras

    /// One item per `models--<org>--<name>` folder, named "org/name" as the hub does, and per `datasets--…` folder,
    /// marked as a dataset. Snapshots hold symbolic links to the blobs, which the walk doesn't follow, so each blob counts
    /// once; data another path also links to or clones counts as nothing, as removing the folder doesn't free it.
    private func scanHuggingFace(progress: (@Sendable (String) -> Void)?) -> [LocalModel] {
        let root = homePath + "/" + Self.huggingFaceFolder
        guard isReadableRoot(root), let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        var models: [LocalModel] = []
        for name in names.sorted() {
            if Task.isCancelled { break }
            let path = root + "/" + name
            guard let repo = Self.huggingFaceRepo(name), Self.itemKind(of: path, home: homePath) == .folder,
                  let facts = Fingerprint(path: path), facts.isDirectory, !facts.isDataless else { continue }
            progress?(repo.name)
            let url = URL(filePath: path, directoryHint: .isDirectory)
            let measured = FileSize.measure(url, privateOnly: true)
            guard measured.allocated > 0, !measured.containsGitRepository else { continue }
            models.append(LocalModel(store: .huggingFace, name: repo.name, tag: nil,
                                     details: repo.isDataset ? [String(localized: "Dataset")] : [],
                                     downloaded: measured.newestModification,
                                     items: [LocalModel.Item(url: url, size: measured.allocated, fingerprint: facts)],
                                     isDataset: repo.isDataset))
        }
        return models
    }

    /// "org/name" and whether it is a dataset, from the hub's folder name (`models--org--name`, `datasets--name`); nil
    /// for anything else (spaces, `.locks`, `version.txt`). The hub forbids "--" in names, so the parts are unambiguous.
    static func huggingFaceRepo(_ folder: String) -> (name: String, isDataset: Bool)? {
        for (prefix, isDataset) in [("models--", false), ("datasets--", true)] where folder.hasPrefix(prefix) {
            let parts = folder.dropFirst(prefix.count).components(separatedBy: "--")
            guard (1...2).contains(parts.count), parts.allSatisfy({ !$0.isEmpty }) else { return nil }
            return (parts.joined(separator: "/"), isDataset)
        }
        return nil
    }

    /// One item per model file directly in `folder`: a plain file of its own (a link or a hard link would free nothing,
    /// or something else), named without its extension, dated by its modification, which is when it was downloaded.
    private func scanFiles(of store: LocalModel.Store, in folder: String, progress: (@Sendable (String) -> Void)?) -> [LocalModel] {
        let root = homePath + "/" + folder
        guard isReadableRoot(root), let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        var models: [LocalModel] = []
        for name in names.sorted() {
            if Task.isCancelled { break }
            let path = root + "/" + name
            guard Self.itemKind(of: path, home: homePath) == .file, let facts = Fingerprint(path: path), facts.isRegularFile,
                  facts.linkCount == 1, !facts.isDataless else { continue }
            let url = URL(filePath: path)
            let size = FileSize.allocatedSize(of: url)
            guard size > 0 else { continue }
            let stem = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            progress?(name)
            models.append(LocalModel(store: store, name: stem.isEmpty ? name : stem, tag: nil,
                                     details: ext.isEmpty ? [] : [ext.uppercased()], downloaded: Date(nanoseconds: facts.modifiedNanos),
                                     items: [LocalModel.Item(url: url, size: size, fingerprint: facts)]))
        }
        return models
    }

    // MARK: Layout, shared with RemovalPolicy

    enum ItemKind: Equatable { case file, folder }

    /// What may be removed under a models folder, and only that: an Ollama manifest
    /// (`manifests/<registry>/<namespace>/<model>/<tag>`) or blob (`blobs/sha256-<64 hex>`), both files; an LM Studio
    /// model folder (`<publisher>/<model>`) or a GGUF file in one; a Hugging Face `models--…` or `datasets--…` folder
    /// directly in the hub; a file directly in Torch hub's checkpoints or Keras's models, or a `.pt` file directly in
    /// Whisper's folder. Nil for anything else, including hidden names.
    static func itemKind(of path: String, home: String) -> ItemKind? {
        func relative(to folder: String) -> [String]? {
            let root = home + "/" + folder
            guard path.isStrictDescendant(of: root) else { return nil }
            let parts = path.dropFirst(root.count + 1).split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            return parts.allSatisfy { !$0.isEmpty && !$0.hasPrefix(".") } ? parts : []
        }
        if let parts = relative(to: ollamaFolder) {
            if parts.count == 2, parts[0] == "blobs", parts[1].hasPrefix("sha256-"),
               blobName(for: "sha256:" + parts[1].dropFirst("sha256-".count)) == parts[1] { return .file }
            if parts.count == 5, parts[0] == "manifests" { return .file }
            return nil
        }
        if let parts = relative(to: lmStudioFolder) {
            if parts.count == 2 { return .folder }
            if parts.count == 3, parts[2].lowercased().hasSuffix(".gguf") { return .file }
            return nil
        }
        if let parts = relative(to: huggingFaceFolder) {
            return parts.count == 1 && huggingFaceRepo(parts[0]) != nil ? .folder : nil
        }
        if let parts = relative(to: whisperFolder) {
            return parts.count == 1 && parts[0].lowercased().hasSuffix(".pt") ? .file : nil
        }
        for folder in [torchFolder, kerasFolder] {
            if let parts = relative(to: folder) { return parts.count == 1 ? .file : nil }
        }
        return nil
    }

    // MARK: Helpers

    /// The folder exists as itself (no symbolic link on the way, as removal requires) and is a folder.
    private func isReadableRoot(_ path: String) -> Bool {
        guard FileFacts.realPath(path) == path, let facts = Fingerprint(path: path) else { return false }
        return facts.isDirectory
    }

    /// Real folders directly inside `path`, not hidden (LM Studio's `.internal`), sorted; nil when unreadable.
    private static func folders(in path: String) -> [String]? {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return nil }
        return names.filter { name in
            !name.hasPrefix(".") && Fingerprint(path: path + "/" + name).map { $0.isDirectory && !$0.isDataless } == true
        }.sorted()
    }

    private static func smallFile(_ path: String, facts: Fingerprint) -> Data? {
        guard facts.isRegularFile, !facts.isDataless, facts.size <= jsonLimit else { return nil }
        return FileManager.default.contents(atPath: path)
    }
}

/// What running programs use among the models: where they work, what they run from and the paths they were given
/// (`RunningTools.pathsInUse`), and the files they have open in the models' folders (a download being written, weights
/// being read). A Python program loading a model from the hub shows up only this way.
struct ModelUsage: Sendable {
    var used = PathsInUse()
    var open = PathsInUse()

    /// A running program uses `path` or something inside it.
    func isUsed(_ path: String) -> Bool { used.contains(path) || open.contains(path) }

    /// Why `model` can't be selected now, or nil.
    func reason(for model: LocalModel) -> String? {
        model.items.contains { isUsed($0.path) } ? RunningTools.inUseNote : nil
    }

    /// Read now, for the models folders of `home` (canonical).
    static func current(home: String) -> ModelUsage {
        let roots = LocalModelScanner.folders.map { home + "/" + $0 }.filter { JunkScanner.isRealFolder($0) }
        return ModelUsage(used: RunningTools.pathsInUse(), open: PathsInUse(roots.flatMap { RunningTools.openPaths(under: $0) }))
    }
}

/// Decides what a removal of local models moves to the Trash, right before it happens.
enum LocalModelRemoval {
    /// The paths to remove for `selection`, models' own items first, and why any selected model is left alone. A model
    /// goes whole or not at all: if its store runs, a running program uses one of its items (`usage`), or any of its
    /// items or the blobs only it uses would be refused, nothing of it is removed. A blob goes only when every manifest
    /// now on disk that names it is being removed (`references`, re-read just before; nil when the manifests couldn't be
    /// read, which leaves every Ollama model alone).
    static func paths(for selection: [LocalModel], in catalog: LocalModelCatalog, inUse: [LocalModel.Store: String],
                      usage: ModelUsage = ModelUsage(), references: [String: Set<String>]?,
                      policy: RemovalPolicy) -> (urls: [URL], failures: [Cleaner.Failure]) {
        var failures: [Cleaner.Failure] = []
        var ready: [LocalModel] = []
        for model in selection {
            if let reason = inUse[model.store] ?? usage.reason(for: model) {
                failures.append(Cleaner.Failure(url: model.anchor, message: reason))
            } else if model.store == .ollama, references == nil {
                failures.append(Cleaner.Failure(url: model.anchor,
                                                message: String(localized: "Ollama’s list of models couldn’t be read. Scan again.")))
            } else {
                ready.append(model)
            }
        }

        func freed(_ models: [LocalModel]) -> Set<String> {
            Set(catalog.freedBlobs(Set(models.map(\.id)), users: references ?? [:]))
        }
        let candidates = freed(ready)
        ready = ready.filter { model in
            let blobs = model.blobs.filter(candidates.contains).compactMap { catalog.blobs[$0] }
            for item in model.items + blobs {
                if let refusal = policy.check(item.url, scope: .localModel, reviewed: item.fingerprint) {
                    failures.append(Cleaner.Failure(url: model.anchor, message: refusal.description))
                    return false
                }
            }
            return true
        }
        let blobs = freed(ready).sorted().compactMap { catalog.blobs[$0]?.url }
        return (ready.flatMap(\.items).map(\.url) + blobs, failures)
    }
}

private extension Date {
    init(nanoseconds: Int64) { self.init(timeIntervalSince1970: Double(nanoseconds) / 1_000_000_000) }
}
