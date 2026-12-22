import Foundation

/// The local runtime of the live transcript (2026-12-22, ported from GuGu's engine): a uv-managed
/// Python 3.11 venv with mlx-audio + mlx-lm, plus the Qwen3-ASR model, under `<dataDir>/live-asr/`
/// (model files in `<dataDir>/models/hf`, the Hugging Face cache used with `HF_HOME`). The app uses
/// `~/Library/Application Support/Resound` as `dataDir`.
///
/// One shared store per data directory, so a preparation in progress is visible to every caller;
/// `prepare()` starts (or retries) it in the background; `status` reports missing / preparing (with
/// the current step and, while downloading, progress) / ready / failed. Steps (each one idempotent,
/// so a retry simply runs them again):
///   ① find `uv` ② `uv venv -p 3.11` + `uv pip install mlx-audio==<pinned> mlx-lm==<pinned>` ③ the
///   model: copied from a cache that already has it (GuGu's, or `~/.cache/huggingface/hub`) and
///   checked offline, otherwise downloaded with `huggingface_hub.snapshot_download` ④ write
///   `ready.json` (versions).
/// Live translation (optional): while `liveTranslate` is on `prepare(translate: true)` then gets the
/// HY-MT1.5 model the same way (⑤) and writes `mt-ready.json` (⑥). The translation model has its own
/// status (`mtStatus`); the runtime and the ASR model always come first.
/// The command runner, the uv lookup and the caches to copy from are injectable for tests.
public final class LiveAsrStore: @unchecked Sendable {

    // MARK: Pinned versions

    public static let modelRepo = "mlx-community/Qwen3-ASR-0.6B-8bit"
    public static let mlxAudioVersion = "0.6.12"
    /// mlx-lm for the translation sidecar (validated with mlx 0.33.0 next to mlx-audio 0.6.12).
    public static let mlxLmVersion = "0.32.2"
    /// Translation model (English → Chinese), only downloaded while `liveTranslate` is on.
    public static let mtModelRepo = "mlx-community/HY-MT1.5-1.8B-6bit"
    /// Size of the translation model snapshot on disk (≈1456 MB), for download progress.
    public static let mtModelBytes: Int64 = 1_456_000_000
    public static let pythonVersion = "3.11"
    /// Size of the model snapshot on disk (≈1011 MB), for download progress.
    public static let modelBytes: Int64 = 1_011_000_000

    /// User-visible step names (also `EngineHealth.liveAsrDetail` while preparing).
    public static let stepInstall = "安装运行环境"
    public static let stepDownload = "下载模型"
    /// The model is copied from a cache on this Mac that already has it (no download).
    public static let stepCopy = "复制已下载的模型"
    public static let needUV = "需要先装 uv"

    public enum State: String, Sendable { case missing, preparing, ready, failed }

    public struct Status: Equatable, Sendable {
        public var state: State
        /// preparing: the step; failed: why (Chinese).
        public var detail: String?
        /// preparing + downloading: 0–1.
        public var progress: Double?
        public init(state: State, detail: String? = nil, progress: Double? = nil) {
            self.state = state; self.detail = detail; self.progress = progress
        }
    }

    /// Runs one command (exe + args, environment given in full) and returns its exit code and the
    /// tail of its output.
    public protocol Runner: Sendable {
        func run(_ exe: String, _ args: [String], env: [String: String], timeout: TimeInterval) async throws -> (code: Int32, tail: String)
    }

    // MARK: Paths

    public let dataDir: URL
    public var dir: URL { dataDir.appendingPathComponent("live-asr", isDirectory: true) }
    public var venvDir: URL { dir.appendingPathComponent(".venv", isDirectory: true) }
    public var python: URL { venvDir.appendingPathComponent("bin/python") }
    public var hfHome: URL { dataDir.appendingPathComponent("models/hf", isDirectory: true) }
    public var marker: URL { dir.appendingPathComponent("ready.json") }
    /// The translation model's marker.
    public var mtMarker: URL { dir.appendingPathComponent("mt-ready.json") }
    /// Where the hotwords of the current recording are written (one word per line).
    public var hotwordsFile: URL { dir.appendingPathComponent("hotwords.txt") }
    /// The model's folder inside the Hugging Face cache (`models--org--name`).
    var modelCacheDir: URL { cacheDir(Self.modelRepo) }
    var mtModelCacheDir: URL { cacheDir(Self.mtModelRepo) }
    private func cacheDir(_ repo: String) -> URL {
        hfHome.appendingPathComponent("hub/models--" + repo.replacingOccurrences(of: "/", with: "--"))
    }

    /// The sidecar script shipped in the ResoundCore resource bundle.
    public static var scriptURL: URL? { Bundle.resoundCore.url(forResource: "live_asr", withExtension: "py") }
    /// The translation sidecar script.
    public static var mtScriptURL: URL? { Bundle.resoundCore.url(forResource: "live_mt", withExtension: "py") }

    /// Environment for every command and for the sidecar: a sane PATH, no secrets from the app's
    /// environment (API keys live there), the model cache.
    public func environment(offline: Bool) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = ["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
        for k in ["HOME", "TMPDIR", "LANG", "USER"] { if let v = inherited[k] { env[k] = v } }
        env["HF_HOME"] = hfHome.path
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        // Xet downloads keep the file in memory and write it at the end, so the on-disk progress
        // stayed at 0 %; plain HTTP streams into blobs/*.incomplete, which downloadProgress counts.
        env["HF_HUB_DISABLE_XET"] = "1"
        env["TOKENIZERS_PARALLELISM"] = "false"
        if offline { env["HF_HUB_OFFLINE"] = "1" }
        return env
    }

    /// Hugging Face caches (`.../hub`) that may already hold the models: GuGu's meetings cache and
    /// the user's default cache. A complete snapshot found there is copied instead of downloading
    /// ~2.4 GB again (symlinks dereferenced, same `refs/` + `snapshots/<rev>/` layout).
    public static let defaultSeedHubs: [URL] = {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return [
            home.appendingPathComponent("Library/Application Support/com.wynne.personal-assistant/meetings/models/hf/hub"),
            home.appendingPathComponent(".cache/huggingface/hub"),
        ]
    }()

    /// Resound's data directory (`~/Library/Application Support/Resound`).
    public static var defaultDataDir: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Resound", isDirectory: true)
    }

    // MARK: State

    private let runner: Runner
    private let findUV: @Sendable () -> String?
    private let seedHubs: [URL]
    private let lock = NSLock()
    private var inFlight: Task<Void, Error>?
    /// Which part the task is on: the runtime + ASR model, or the translation model.
    private enum Phase { case runtime, mt }
    private var phase: Phase = .runtime
    private var step: String?
    private var lastError: String?
    /// The translation model was asked for (by a `prepare(translate: true)` since the last run ended).
    private var wantMt = false
    private var lastMtError: String?

    public init(dataDir: URL, runner: Runner = ProcessRunner(), findUV: @escaping @Sendable () -> String? = LiveAsrStore.locateUV,
                seedHubs: [URL] = LiveAsrStore.defaultSeedHubs) {
        self.dataDir = dataDir.standardizedFileURL
        self.runner = runner
        self.findUV = findUV
        self.seedHubs = seedHubs
    }

    private static let registryLock = NSLock()
    private static var registry: [String: LiveAsrStore] = [:]

    /// The process-wide store for `dataDir` (real commands).
    public static func shared(dataDir: URL) -> LiveAsrStore {
        let key = dataDir.standardizedFileURL.path
        registryLock.lock(); defer { registryLock.unlock() }
        if let s = registry[key] { return s }
        let s = LiveAsrStore(dataDir: dataDir)
        registry[key] = s
        return s
    }

    /// Ready when the marker names the pinned versions and the venv's python is there. A marker
    /// written before mlx-lm was pinned is not ready, so the pip step runs again (quick: the venv and
    /// the model are kept).
    public var isReady: Bool {
        guard FileManager.default.isExecutableFile(atPath: python.path),
              let d = try? Data(contentsOf: marker),
              let m = try? JSONDecoder().decode(Marker.self, from: d) else { return false }
        return m.mlxAudio == Self.mlxAudioVersion && m.mlxLm == Self.mlxLmVersion && m.model == Self.modelRepo
    }

    /// The translation model is ready (and so is the runtime it runs in).
    public var isMtReady: Bool {
        guard isReady, let d = try? Data(contentsOf: mtMarker),
              let m = try? JSONDecoder().decode(MtMarker.self, from: d) else { return false }
        return m.model == Self.mtModelRepo && m.mlxLm == Self.mlxLmVersion
    }

    public var status: Status {
        lock.lock()
        let running = inFlight != nil && phase == .runtime, step = self.step, err = lastError
        lock.unlock()
        if running {
            let progress = step == Self.stepDownload || step == Self.stepCopy ? downloadProgress() : nil
            return Status(state: .preparing, detail: step ?? Self.stepInstall, progress: progress)
        }
        if isReady { return Status(state: .ready) }
        if let err { return Status(state: .failed, detail: err) }
        return Status(state: .missing)
    }

    /// The translation model. While the runtime is still being prepared for it, it reads as preparing
    /// 「安装运行环境」 (mlx-lm is installed in that step).
    public var mtStatus: Status {
        lock.lock()
        let running = inFlight != nil && wantMt, phase = self.phase, step = self.step, err = lastMtError
        lock.unlock()
        if running {
            if phase == .runtime { return Status(state: .preparing, detail: Self.stepInstall) }
            let progress = step == Self.stepDownload || step == Self.stepCopy ? mtDownloadProgress() : nil
            return Status(state: .preparing, detail: step ?? Self.stepDownload, progress: progress)
        }
        if isMtReady { return Status(state: .ready) }
        if let err { return Status(state: .failed, detail: err) }
        return Status(state: .missing)
    }

    /// Bytes of the model snapshot on disk / expected size (blobs, partial downloads included).
    func downloadProgress() -> Double { Self.bytes(in: modelCacheDir, of: Self.modelBytes) }
    func mtDownloadProgress() -> Double { Self.bytes(in: mtModelCacheDir, of: Self.mtModelBytes) }

    private static func bytes(in dir: URL, of expected: Int64) -> Double {
        let fm = FileManager.default
        guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in e {
            guard let v = try? u.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
            total += Int64(v.fileSize ?? 0)
        }
        return min(1, max(0, Double(total) / Double(expected)))
    }

    // MARK: Prepare

    /// Starts (or retries) preparing in the background: the runtime and the ASR model, then (with
    /// `translate`) the translation model. False when everything asked for is already ready. Asking for
    /// translation while a runtime-only preparation runs adds the translation model to it.
    @discardableResult
    public func prepare(translate: Bool = false) -> Bool {
        if isReady && (!translate || isMtReady) { return false }
        _ = startTask(translate: translate)
        return true
    }

    /// Prepares and waits; throws `LiveAsrError` (its description is the text kept in `status`, or in
    /// `mtStatus` when the translation model failed).
    public func ensure(translate: Bool = false) async throws {
        if isReady && (!translate || isMtReady) { return }
        try await startTask(translate: translate).value
    }

    private func startTask(translate: Bool) -> Task<Void, Error> {
        lock.lock(); defer { lock.unlock() }
        if translate && !wantMt { wantMt = true; lastMtError = nil }
        if let t = inFlight { return t }
        lastError = nil
        // Runtime ready (only the translation model is missing): straight to the translation phase,
        // so the ASR status never reads as preparing.
        let runtimeReady = isReady
        phase = runtimeReady ? .mt : .runtime
        step = runtimeReady ? Self.stepDownload : Self.stepInstall
        let t = Task<Void, Error>.detached(priority: .utility) { [self] in
            do {
                if !self.isReady { try await self.run() }
                // The translation model, if asked for (also when asked while the runtime was prepared).
                // Deciding and ending happen under the lock, so a late `prepare(translate: true)` either
                // sees this task running and is picked up here, or starts a new one.
                var attempts = 0
                while self.nextMtRound(attempts) {
                    attempts += 1
                    try await self.runMt()
                }
            } catch {
                self.fail(error)
                AppLog.error("live-asr runtime not prepared", error)
                throw error
            }
        }
        inFlight = t
        return t
    }

    /// Whether the task goes on with the translation model; if not, the task ends here (under the same
    /// lock `startTask` uses, so a concurrent `prepare(translate: true)` is never lost).
    private func nextMtRound(_ attempts: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard wantMt && !isMtReady && attempts < 2 else {
            inFlight = nil; step = nil; phase = .runtime; wantMt = false
            return false
        }
        phase = .mt
        step = Self.stepDownload
        return true
    }

    /// A step failed: the runtime's error also stops the translation model (it runs in that runtime).
    private func fail(_ error: Error) {
        let text = (error as? LiveAsrError)?.description ?? error.localizedDescription
        lock.lock(); defer { lock.unlock() }
        if phase == .runtime { lastError = text }
        if wantMt { lastMtError = text }
        inFlight = nil
        step = nil
        phase = .runtime
        wantMt = false
    }

    private func setStep(_ s: String) { lock.lock(); step = s; lock.unlock() }

    private func run() async throws {
        guard let uv = findUV() else { throw LiveAsrError.uvMissing }
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try fm.createDirectory(at: hfHome, withIntermediateDirectories: true)
        } catch { throw LiveAsrError.filesystem(error.localizedDescription) }
        try? fm.removeItem(at: marker)
        let env = environment(offline: false)

        // ② venv + mlx-audio
        setStep(Self.stepInstall)
        if !fm.isExecutableFile(atPath: python.path) {
            let r = try await runner.run(uv, ["venv", "--quiet", "-p", Self.pythonVersion, venvDir.path], env: env, timeout: 600)
            guard r.code == 0 else { throw LiveAsrError.step(Self.stepInstall, r.tail) }
        }
        let pip = try await runner.run(uv, ["pip", "install", "--quiet", "-p", python.path,
                                            "mlx-audio==\(Self.mlxAudioVersion)", "mlx-lm==\(Self.mlxLmVersion)"],
                                       env: env, timeout: 1800)
        guard pip.code == 0 else { throw LiveAsrError.step(Self.stepInstall, pip.tail) }

        // ③ model
        setStep(Self.stepDownload)
        try await fetchModel(Self.modelRepo, expectedBytes: Self.modelBytes)

        // ④ marker
        try write(Marker(mlxAudio: Self.mlxAudioVersion, mlxLm: Self.mlxLmVersion, model: Self.modelRepo,
                         python: Self.pythonVersion, preparedAt: ISO8601DateFormatter().string(from: Date())), to: marker)
    }

    /// ⑤ the translation model, ⑥ its marker.
    private func runMt() async throws {
        try? FileManager.default.removeItem(at: mtMarker)
        try await fetchModel(Self.mtModelRepo, expectedBytes: Self.mtModelBytes)
        try write(MtMarker(model: Self.mtModelRepo, mlxLm: Self.mlxLmVersion,
                           preparedAt: ISO8601DateFormatter().string(from: Date())), to: mtMarker)
    }

    /// The model in the cache: copied from another cache when one has it, then checked offline; a
    /// download when there is no local copy or the check fails.
    private func fetchModel(_ repo: String, expectedBytes: Int64) async throws {
        if localSnapshot(repo, in: hfHome.appendingPathComponent("hub"), expectedBytes: expectedBytes) == nil {
            setStep(Self.stepCopy)
            if seed(repo, expectedBytes: expectedBytes) { AppLog.log("live-asr: \(repo) copied from an existing cache") }
            setStep(Self.stepDownload)
        }
        if localSnapshot(repo, in: hfHome.appendingPathComponent("hub"), expectedBytes: expectedBytes) != nil {
            let check = try await runner.run(python.path, snapshotArgs(repo), env: environment(offline: true), timeout: 600)
            if check.code == 0 { return }
            AppLog.log("live-asr: local \(repo) did not pass the offline check, downloading: \(LiveAsrError.lastMessage(check.tail))")
        }
        let dl = try await runner.run(python.path, snapshotArgs(repo), env: environment(offline: false), timeout: 4 * 3600)
        guard dl.code == 0 else { throw LiveAsrError.step(Self.stepDownload, dl.tail) }
    }

    private func snapshotArgs(_ repo: String) -> [String] {
        ["-I", "-c", "import sys, huggingface_hub; huggingface_hub.snapshot_download(sys.argv[1])", repo]
    }

    // MARK: Copying a model another cache already has

    /// The snapshot folder of `repo` in the hub cache `hub` when it looks complete: `refs/main` names a
    /// revision whose folder has `config.json`, a `*.safetensors` file and at least 90 % of the
    /// expected bytes (symlinks followed), and nothing half-downloaded.
    func localSnapshot(_ repo: String, in hub: URL, expectedBytes: Int64) -> URL? {
        let fm = FileManager.default
        let repoDir = hub.appendingPathComponent("models--" + repo.replacingOccurrences(of: "/", with: "--"))
        guard let rev = try? String(contentsOf: repoDir.appendingPathComponent("refs/main"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rev.isEmpty, !rev.contains("/"), !rev.contains("..") else { return nil }
        let snap = repoDir.appendingPathComponent("snapshots/\(rev)", isDirectory: true)
        guard let names = try? fm.contentsOfDirectory(atPath: snap.path),
              names.contains("config.json"), names.contains(where: { $0.hasSuffix(".safetensors") }),
              !names.contains(where: { $0.hasSuffix(".incomplete") }) else { return nil }
        var total: Int64 = 0
        for n in names {
            let f = snap.appendingPathComponent(n).resolvingSymlinksInPath()
            guard let v = try? f.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), v.isRegularFile == true else { continue }
            total += Int64(v.fileSize ?? 0)
        }
        return Double(total) >= Double(expectedBytes) * 0.9 ? snap : nil
    }

    /// Copies a complete snapshot of `repo` from the first seed cache that has one into this store's
    /// cache: `refs/main` and `snapshots/<rev>/` with every file dereferenced (APFS clones it when the
    /// cache is on the same volume). Written to a temporary folder and renamed, so a half copy never
    /// looks complete. False when no cache has it or the copy failed (the download then runs).
    func seed(_ repo: String, expectedBytes: Int64) -> Bool {
        let fm = FileManager.default
        let target = hfHome.appendingPathComponent("hub", isDirectory: true)
        for hub in seedHubs where hub.standardizedFileURL != target.standardizedFileURL {
            guard let src = localSnapshot(repo, in: hub, expectedBytes: expectedBytes) else { continue }
            let rev = src.lastPathComponent
            let repoDir = target.appendingPathComponent("models--" + repo.replacingOccurrences(of: "/", with: "--"), isDirectory: true)
            let snaps = repoDir.appendingPathComponent("snapshots", isDirectory: true)
            let tmp = snaps.appendingPathComponent(".\(rev).copying-\(UUID().uuidString)", isDirectory: true)
            let dst = snaps.appendingPathComponent(rev, isDirectory: true)
            do {
                try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
                for n in try fm.contentsOfDirectory(atPath: src.path) {
                    let from = src.appendingPathComponent(n).resolvingSymlinksInPath()
                    var isDir: ObjCBool = false
                    guard fm.fileExists(atPath: from.path, isDirectory: &isDir), !isDir.boolValue else { continue }
                    try fm.copyItem(at: from, to: tmp.appendingPathComponent(n))
                }
                try? fm.removeItem(at: dst)
                try fm.moveItem(at: tmp, to: dst)
                let refs = repoDir.appendingPathComponent("refs", isDirectory: true)
                try fm.createDirectory(at: refs, withIntermediateDirectories: true)
                try Data(rev.utf8).write(to: refs.appendingPathComponent("main"), options: .atomic)
                return true
            } catch {
                try? fm.removeItem(at: tmp)
                AppLog.error("live-asr: copying \(repo) from \(hub.path) failed", error)
            }
        }
        return false
    }

    // MARK: Launching the sidecars

    /// How to start the live-transcript sidecar with these hotwords (written to `hotwordsFile`); nil
    /// while the runtime is not ready.
    public func launch(hotwords: [String]) -> LiveLaunch? {
        guard isReady, let script = Self.scriptURL else { return nil }
        var args = ["-I", script.path, "--model", Self.modelRepo]
        let words = hotwords.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.contains(where: \.isNewline) }
        if (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil,
           (try? (words.joined(separator: "\n") + "\n").write(to: hotwordsFile, atomically: true, encoding: .utf8)) != nil {
            args += ["--hotwords", hotwordsFile.path]
        }
        return LiveLaunch(executable: python, arguments: args, environment: environment(offline: true))
    }

    /// How to start the translation sidecar; nil while its model is not ready.
    public func mtLaunch() -> LiveLaunch? {
        guard isMtReady, let script = Self.mtScriptURL else { return nil }
        return LiveLaunch(executable: python, arguments: ["-I", script.path, "--model", Self.mtModelRepo],
                          environment: environment(offline: true))
    }

    private func write(_ v: some Encodable, to url: URL) throws {
        do {
            let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try enc.encode(v).write(to: url, options: .atomic)
        } catch { throw LiveAsrError.filesystem(error.localizedDescription) }
    }

    /// `ready.json`. `mlxLm` is optional so markers from before translation still decode (as not ready).
    struct Marker: Codable { var mlxAudio: String; var mlxLm: String?; var model: String; var python: String; var preparedAt: String }
    /// `mt-ready.json`.
    struct MtMarker: Codable { var model: String; var mlxLm: String; var preparedAt: String }

    // MARK: uv

    public static let uvCandidates: [String] = {
        let home = NSHomeDirectory()
        return ["/opt/homebrew/bin/uv", "/usr/local/bin/uv", home + "/.local/bin/uv", home + "/.cargo/bin/uv"]
    }()

    @Sendable public static func locateUV() -> String? {
        uvCandidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    // MARK: Default runner

    /// Runs commands with `Process`; output is collected (the tail is kept for error messages).
    public struct ProcessRunner: Runner {
        public init() {}
        public func run(_ exe: String, _ args: [String], env: [String: String], timeout: TimeInterval) async throws -> (code: Int32, tail: String) {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .utility).async {
                    let p = Process()
                    p.executableURL = URL(fileURLWithPath: exe)
                    p.arguments = args
                    p.environment = env
                    p.qualityOfService = .utility
                    p.standardInput = FileHandle.nullDevice
                    let pipe = Pipe()
                    p.standardOutput = pipe; p.standardError = pipe
                    let out = TailBuffer(limit: 4000)
                    pipe.fileHandleForReading.readabilityHandler = { h in
                        let d = h.availableData
                        if !d.isEmpty { out.append(d) }
                    }
                    do { try p.run() } catch {
                        pipe.fileHandleForReading.readabilityHandler = nil
                        cont.resume(throwing: error); return
                    }
                    let killer = DispatchWorkItem { if p.isRunning { p.terminate() } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: killer)
                    p.waitUntilExit()
                    killer.cancel()
                    pipe.fileHandleForReading.readabilityHandler = nil
                    if let rest = try? pipe.fileHandleForReading.readToEnd() { out.append(rest) }
                    cont.resume(returning: (p.terminationStatus, String(out.text.suffix(400))))
                }
            }
        }
    }
}

/// Keeps the last `limit` bytes written to it (thread-safe).
public final class TailBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private let limit: Int
    public init(limit: Int) { self.limit = limit }
    public func append(_ d: Data) {
        lock.lock(); defer { lock.unlock() }
        data.append(d)
        if data.count > limit { data = data.suffix(limit) }
    }
    public var text: String {
        lock.lock(); defer { lock.unlock() }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum LiveAsrError: Error, CustomStringConvertible, Equatable {
    case uvMissing
    case step(String, String)
    case filesystem(String)
    public var description: String {
        switch self {
        case .uvMissing: return LiveAsrStore.needUV
        case .step(let s, let tail):
            let t = Self.lastMessage(tail)
            return t.isEmpty ? "\(s)失败" : "\(s)失败：\(t)"
        case .filesystem(let m): return "写不了实时转录目录：\(m)"
        }
    }

    /// The last meaningful line of a command's output: tqdm progress bars (\r-separated, "it/s",
    /// "%|") are skipped so a cut-off bar never becomes the error shown in settings.
    static func lastMessage(_ tail: String) -> String {
        let lines = tail.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.contains("it/s") && !$0.contains("%|") && !$0.contains("s/it") }
        guard let last = lines.last else { return "" }
        return last.count > 200 ? String(last.prefix(200)) + "…" : last
    }
}
