import XCTest
@testable import ResoundCore

/// LiveAsrStore with a fake command runner (no uv, no network, no Python). Seed caches are always
/// injected (empty or temporary), so the real model caches on this Mac are never read or copied.
final class LiveAsrStoreTests: XCTestCase {
    private var dir: URL!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("live-asr-\(UUID().uuidString)")
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func testMissingUVFailsWithChineseHint() async throws {
        let store = LiveAsrStore(dataDir: dir, runner: FakeRunner(), findUV: { nil }, seedHubs: [])
        XCTAssertEqual(store.status, .init(state: .missing))
        do { try await store.ensure(); XCTFail("expected uv missing") }
        catch let e as LiveAsrError { XCTAssertEqual(e, .uvMissing) }
        XCTAssertEqual(store.status.state, .failed)
        XCTAssertEqual(store.status.detail, "需要先装 uv")
    }

    func testPreparesStepByStepThenReady() async throws {
        let runner = FakeRunner()
        runner.gate = Gate()
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        XCTAssertTrue(store.prepare())

        // Step 1: installing (the gate holds the first command).
        let installing = await poll { runner.calls.count == 1 }
        XCTAssertTrue(installing)
        XCTAssertEqual(store.status, .init(state: .preparing, detail: "安装运行环境"))
        XCTAssertEqual(runner.calls[0].exe, "/fake/uv")
        XCTAssertEqual(Array(runner.calls[0].args.prefix(4)), ["venv", "--quiet", "-p", "3.11"])
        runner.gate?.open()

        let done = await poll { store.status.state == .ready }
        XCTAssertTrue(done)
        let calls = runner.calls
        XCTAssertEqual(calls.count, 3)
        XCTAssertTrue(calls[1].args.contains("mlx-audio==0.6.12"))
        XCTAssertTrue(calls[1].args.contains("mlx-lm==0.32.2"), "the translation runtime is installed too")
        XCTAssertEqual(calls[1].args[calls[1].args.firstIndex(of: "-p")! + 1], store.python.path)
        XCTAssertEqual(calls[2].exe, store.python.path)
        XCTAssertTrue(calls[2].args.contains("mlx-community/Qwen3-ASR-0.6B-8bit"))
        XCTAssertEqual(calls[2].env["HF_HOME"], store.hfHome.path)
        XCTAssertNil(calls[2].env["HF_HUB_OFFLINE"], "the download must be online")
        XCTAssertTrue(calls.allSatisfy { $0.env["PATH"]?.hasPrefix("/opt/homebrew/bin") == true })
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.marker.path))
        XCTAssertTrue(store.isReady)
        XCTAssertFalse(store.prepare(), "already ready: nothing to do")
        XCTAssertEqual(store.mtStatus, .init(state: .missing), "the translation model is only prepared when asked for")
        XCTAssertFalse(calls.contains { $0.args.contains(LiveAsrStore.mtModelRepo) })
        XCTAssertEqual(store.environment(offline: true)["HF_HUB_OFFLINE"], "1")
    }

    func testDownloadProgressFromBytesOnDisk() async throws {
        let runner = FakeRunner()
        runner.holdDownload = Gate()
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        store.prepare()
        let downloading = await poll { store.status.detail == "下载模型" }
        XCTAssertTrue(downloading)
        // Half of the model on disk (sparse file).
        let blobs = store.hfHome.appendingPathComponent("hub/models--mlx-community--Qwen3-ASR-0.6B-8bit/blobs")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        let f = blobs.appendingPathComponent("abc.incomplete")
        FileManager.default.createFile(atPath: f.path, contents: nil)
        let h = try FileHandle(forWritingTo: f)
        try h.truncate(atOffset: UInt64(LiveAsrStore.modelBytes / 2))
        try h.close()
        let p = try XCTUnwrap(store.status.progress)
        XCTAssertEqual(p, 0.5, accuracy: 0.01)
        runner.holdDownload?.open()
        let done = await poll { store.status.state == .ready }
        XCTAssertTrue(done)
    }

    func testFailedStepThenRetry() async throws {
        let runner = FakeRunner()
        runner.failPip = true
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        do { try await store.ensure(); XCTFail("expected a failure") } catch {}
        XCTAssertEqual(store.status.state, .failed)
        XCTAssertEqual(store.status.detail, "安装运行环境失败：network down")
        runner.failPip = false
        try await store.ensure()
        XCTAssertEqual(store.status.state, .ready)
        XCTAssertEqual(runner.calls.filter { $0.args.first == "venv" }.count, 1, "the venv is reused on retry")
    }

    func testErrorSkipsProgressBars() {
        let tail = "Fetching 11 files:   9%|▉ | 1/11 [00:00<00:05,  1.81it/s]\rOSError: connection reset\nFetching 11 files:  91%|█ | 10/11 [00:01<00:00,  8.07it/s]"
        XCTAssertEqual(LiveAsrError.step("下载模型", tail).description, "下载模型失败：OSError: connection reset")
        XCTAssertEqual(LiveAsrError.step("下载模型", "Fetching 11 files:  91%|█ | 10/11 [00:01<00:00,  8.07it/s]").description, "下载模型失败")
    }

    func testPrepareWithTranslationRunsTheRuntimeFirstThenTheMTModel() async throws {
        let runner = FakeRunner()
        runner.holdDownload = Gate()
        runner.holdMt = Gate()
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        XCTAssertTrue(store.prepare(translate: true))
        let asrDownload = await poll { store.status.detail == "下载模型" }
        XCTAssertTrue(asrDownload)
        XCTAssertEqual(store.mtStatus, .init(state: .preparing, detail: "安装运行环境"), "waits for the runtime")
        runner.holdDownload?.open()

        let mtDownload = await poll { store.mtStatus.detail == "下载模型" }
        XCTAssertTrue(mtDownload)
        XCTAssertEqual(store.status, .init(state: .ready), "the live transcript is usable while the MT model downloads")
        let blobs = store.hfHome.appendingPathComponent("hub/models--mlx-community--HY-MT1.5-1.8B-6bit/blobs")
        try FileManager.default.createDirectory(at: blobs, withIntermediateDirectories: true)
        let f = blobs.appendingPathComponent("x.incomplete")
        FileManager.default.createFile(atPath: f.path, contents: nil)
        let h = try FileHandle(forWritingTo: f)
        try h.truncate(atOffset: UInt64(LiveAsrStore.mtModelBytes / 4))
        try h.close()
        XCTAssertEqual(try XCTUnwrap(store.mtStatus.progress), 0.25, accuracy: 0.01)
        XCTAssertEqual(store.mtStatus.state, .preparing)
        runner.holdMt?.open()

        let done = await poll { store.mtStatus.state == .ready }
        XCTAssertTrue(done)
        XCTAssertTrue(store.isMtReady)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.mtMarker.path))
        let downloads = runner.calls.filter { $0.args.contains("-c") }.compactMap(\.args.last)
        XCTAssertEqual(downloads, [LiveAsrStore.modelRepo, LiveAsrStore.mtModelRepo])
        XCTAssertFalse(store.prepare(translate: true), "both ready: nothing to do")
    }

    func testTranslationAskedForLaterOnlyDownloadsTheMTModel() async throws {
        let runner = FakeRunner()
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        try await store.ensure()
        XCTAssertEqual(store.mtStatus.state, .missing)
        let before = runner.calls.count
        runner.holdMt = Gate()
        XCTAssertTrue(store.prepare(translate: true))
        let downloading = await poll { store.mtStatus.detail == "下载模型" }
        XCTAssertTrue(downloading)
        XCTAssertEqual(store.status, .init(state: .ready), "the ASR status never reads as preparing")
        runner.holdMt?.open()
        let done = await poll { store.mtStatus.state == .ready }
        XCTAssertTrue(done)
        XCTAssertEqual(runner.calls.count - before, 1, "no venv / pip again, just the MT download")
    }

    func testTranslationAskedForWhileTheRuntimeIsPreparedJoinsTheRun() async throws {
        let runner = FakeRunner()
        runner.holdDownload = Gate()
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        XCTAssertTrue(store.prepare())
        let asrDownload = await poll { store.status.detail == "下载模型" }
        XCTAssertTrue(asrDownload)
        XCTAssertEqual(store.mtStatus.state, .missing)
        XCTAssertTrue(store.prepare(translate: true))
        XCTAssertEqual(store.mtStatus.state, .preparing)
        runner.holdDownload?.open()
        let done = await poll { store.mtStatus.state == .ready }
        XCTAssertTrue(done)
        XCTAssertEqual(runner.calls.filter { $0.args.first == "venv" }.count, 1)
    }

    func testMTDownloadFailureLeavesTheTranscriptReady() async throws {
        let runner = FakeRunner()
        runner.failMt = true
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        do { try await store.ensure(translate: true); XCTFail("expected a failure") } catch {}
        XCTAssertEqual(store.status.state, .ready)
        XCTAssertEqual(store.mtStatus, .init(state: .failed, detail: "下载模型失败：OSError: read timed out"))
        runner.failMt = false
        try await store.ensure(translate: true)
        XCTAssertEqual(store.mtStatus.state, .ready)
    }

    func testRuntimeFailureFailsTheMTModelToo() async throws {
        let runner = FakeRunner()
        runner.failPip = true
        let store = LiveAsrStore(dataDir: dir, runner: runner, findUV: { "/fake/uv" }, seedHubs: [])
        do { try await store.ensure(translate: true); XCTFail("expected a failure") } catch {}
        XCTAssertEqual(store.status.detail, "安装运行环境失败：network down")
        XCTAssertEqual(store.mtStatus, .init(state: .failed, detail: "安装运行环境失败：network down"))
    }

    func testMarkerFromBeforeMlxLmIsNotReady() throws {
        let store = LiveAsrStore(dataDir: dir, runner: FakeRunner(), findUV: { nil }, seedHubs: [])
        try FileManager.default.createDirectory(at: store.python.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: store.python.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        try #"{"mlxAudio":"0.6.12","model":"mlx-community/Qwen3-ASR-0.6B-8bit","python":"3.11","preparedAt":"x"}"#
            .write(to: store.marker, atomically: true, encoding: .utf8)
        XCTAssertFalse(store.isReady, "the pip step runs again to add mlx-lm")
        try #"{"mlxAudio":"0.6.12","mlxLm":"0.32.2","model":"mlx-community/Qwen3-ASR-0.6B-8bit","python":"3.11","preparedAt":"x"}"#
            .write(to: store.marker, atomically: true, encoding: .utf8)
        XCTAssertTrue(store.isReady)
        XCTAssertFalse(store.isMtReady)
        try #"{"model":"mlx-community/HY-MT1.5-1.8B-6bit","mlxLm":"0.32.2","preparedAt":"x"}"#
            .write(to: store.mtMarker, atomically: true, encoding: .utf8)
        XCTAssertTrue(store.isMtReady)
        XCTAssertEqual(store.mtStatus.state, .ready)
    }

    func testMarkerOfAnotherVersionIsNotReady() throws {
        let store = LiveAsrStore(dataDir: dir, runner: FakeRunner(), findUV: { nil }, seedHubs: [])
        try FileManager.default.createDirectory(at: store.python.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: store.python.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        try #"{"mlxAudio":"0.6.0","model":"mlx-community/Qwen3-ASR-0.6B-8bit","python":"3.11","preparedAt":"x"}"#
            .write(to: store.marker, atomically: true, encoding: .utf8)
        XCTAssertFalse(store.isReady)
        XCTAssertEqual(store.status.state, .missing)
    }

    // MARK: Copying models another cache already has (2026-12-22, Resound)

    /// A hub cache like huggingface_hub writes it: blobs + snapshot symlinks + refs/main. The model file
    /// is sparse (`bytes` long, no disk used).
    private func makeHub(_ root: URL, repo: String, rev: String = "abc123", bytes: Int64) throws -> URL {
        let hub = root.appendingPathComponent("hub")
        let repoDir = hub.appendingPathComponent("models--" + repo.replacingOccurrences(of: "/", with: "--"))
        let blobs = repoDir.appendingPathComponent("blobs"), snap = repoDir.appendingPathComponent("snapshots/\(rev)")
        let fm = FileManager.default
        try fm.createDirectory(at: blobs, withIntermediateDirectories: true)
        try fm.createDirectory(at: snap, withIntermediateDirectories: true)
        try fm.createDirectory(at: repoDir.appendingPathComponent("refs"), withIntermediateDirectories: true)
        try Data(rev.utf8).write(to: repoDir.appendingPathComponent("refs/main"))
        try Data(#"{"model_type":"x"}"#.utf8).write(to: blobs.appendingPathComponent("cfg"))
        let model = blobs.appendingPathComponent("weights")
        fm.createFile(atPath: model.path, contents: nil)
        let h = try FileHandle(forWritingTo: model)
        try h.truncate(atOffset: UInt64(bytes))
        try h.close()
        try fm.createSymbolicLink(atPath: snap.appendingPathComponent("config.json").path, withDestinationPath: "../../blobs/cfg")
        try fm.createSymbolicLink(atPath: snap.appendingPathComponent("model.safetensors").path, withDestinationPath: "../../blobs/weights")
        return hub
    }

    func testCopiesACompleteSnapshotFromAnotherCacheInsteadOfDownloading() async throws {
        let seedRoot = dir.appendingPathComponent("seed")
        let hub = try makeHub(seedRoot, repo: LiveAsrStore.modelRepo, bytes: LiveAsrStore.modelBytes)
        let runner = FakeRunner()
        let store = LiveAsrStore(dataDir: dir.appendingPathComponent("data"), runner: runner, findUV: { "/fake/uv" }, seedHubs: [hub])
        try await store.ensure()
        XCTAssertTrue(store.isReady)
        let snap = store.hfHome.appendingPathComponent("hub/models--mlx-community--Qwen3-ASR-0.6B-8bit/snapshots/abc123")
        let model = snap.appendingPathComponent("model.safetensors")
        let attrs = try FileManager.default.attributesOfItem(atPath: model.path)
        XCTAssertEqual(attrs[.type] as? FileAttributeType, .typeRegular, "symlinks are dereferenced")
        XCTAssertEqual((attrs[.size] as? NSNumber)?.int64Value, LiveAsrStore.modelBytes)
        XCTAssertEqual(try String(contentsOf: snap.appendingPathComponent("config.json"), encoding: .utf8), #"{"model_type":"x"}"#)
        XCTAssertEqual(try String(contentsOf: store.hfHome.appendingPathComponent("hub/models--mlx-community--Qwen3-ASR-0.6B-8bit/refs/main"), encoding: .utf8), "abc123")
        let models = runner.calls.filter { $0.args.contains("-c") }
        XCTAssertEqual(models.count, 1, "only the offline check, no download")
        XCTAssertEqual(models.first?.env["HF_HUB_OFFLINE"], "1")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hub.appendingPathComponent("models--mlx-community--Qwen3-ASR-0.6B-8bit/blobs/weights").path),
                      "the source cache is left as it was")
    }

    func testIncompleteSnapshotIsNotCopied() async throws {
        let hub = try makeHub(dir.appendingPathComponent("seed"), repo: LiveAsrStore.modelRepo, bytes: LiveAsrStore.modelBytes / 2)
        let runner = FakeRunner()
        let store = LiveAsrStore(dataDir: dir.appendingPathComponent("data"), runner: runner, findUV: { "/fake/uv" }, seedHubs: [hub])
        try await store.ensure()
        let models = runner.calls.filter { $0.args.contains("-c") }
        XCTAssertEqual(models.count, 1)
        XCTAssertNil(models.first?.env["HF_HUB_OFFLINE"], "half a model: downloaded")
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.hfHome.appendingPathComponent("hub/models--mlx-community--Qwen3-ASR-0.6B-8bit").path))
    }

    func testCopiedSnapshotThatFailsTheOfflineCheckIsDownloaded() async throws {
        let hub = try makeHub(dir.appendingPathComponent("seed"), repo: LiveAsrStore.modelRepo, bytes: LiveAsrStore.modelBytes)
        let runner = FakeRunner()
        runner.failOffline = true
        let store = LiveAsrStore(dataDir: dir.appendingPathComponent("data"), runner: runner, findUV: { "/fake/uv" }, seedHubs: [hub])
        try await store.ensure()
        XCTAssertTrue(store.isReady)
        let models = runner.calls.filter { $0.args.contains("-c") }
        XCTAssertEqual(models.map { $0.env["HF_HUB_OFFLINE"] }, ["1", nil], "offline check, then the download")
    }

    func testTranslationModelIsCopiedToo() async throws {
        let seedRoot = dir.appendingPathComponent("seed")
        _ = try makeHub(seedRoot, repo: LiveAsrStore.modelRepo, bytes: LiveAsrStore.modelBytes)
        let hub = try makeHub(seedRoot, repo: LiveAsrStore.mtModelRepo, rev: "def456", bytes: LiveAsrStore.mtModelBytes)
        let runner = FakeRunner()
        let store = LiveAsrStore(dataDir: dir.appendingPathComponent("data"), runner: runner, findUV: { "/fake/uv" }, seedHubs: [hub])
        try await store.ensure(translate: true)
        XCTAssertTrue(store.isMtReady)
        XCTAssertTrue(runner.calls.filter { $0.args.contains("-c") }.allSatisfy { $0.env["HF_HUB_OFFLINE"] == "1" })
    }

    func testLaunchWritesHotwordsAndRunsOffline() throws {
        let store = LiveAsrStore(dataDir: dir, runner: FakeRunner(), findUV: { nil }, seedHubs: [])
        XCTAssertNil(store.launch(hotwords: ["x"]), "not ready")
        try FileManager.default.createDirectory(at: store.python.deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: store.python.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        try #"{"mlxAudio":"0.6.12","mlxLm":"0.32.2","model":"mlx-community/Qwen3-ASR-0.6B-8bit","python":"3.11","preparedAt":"x"}"#
            .write(to: store.marker, atomically: true, encoding: .utf8)
        let l = try XCTUnwrap(store.launch(hotwords: [" Resound ", "", "two\nlines", "飞书"]))
        XCTAssertEqual(l.executable, store.python)
        XCTAssertEqual(Array(l.arguments.suffix(4)), ["--model", LiveAsrStore.modelRepo, "--hotwords", store.hotwordsFile.path])
        XCTAssertEqual(try String(contentsOf: store.hotwordsFile, encoding: .utf8), "Resound\n飞书\n")
        XCTAssertEqual(l.environment["HF_HUB_OFFLINE"], "1")
        XCTAssertNil(store.mtLaunch(), "the translation model is not ready")
    }

    /// Opt-in: prepares the real runtime (uv, PyPI, the default seed caches / Hugging Face) into
    /// RESOUND_LIVE_PREPARE_DIR, with the translation model. Skipped unless that is set.
    func testRealPrepare() async throws {
        guard let path = ProcessInfo.processInfo.environment["RESOUND_LIVE_PREPARE_DIR"] else {
            throw XCTSkip("set RESOUND_LIVE_PREPARE_DIR to run")
        }
        let store = LiveAsrStore(dataDir: URL(fileURLWithPath: path))
        let t0 = Date()
        try await store.ensure(translate: true)
        XCTAssertTrue(store.isReady)
        XCTAssertTrue(store.isMtReady)
        FileHandle.standardError.write(Data("prepared in \(Int(Date().timeIntervalSince(t0))) s: \(store.python.path)\n".utf8))
    }

    private func poll(_ timeout: TimeInterval = 5, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
        return cond()
    }
}

/// Opens once; waiters before that are held.
final class Gate: @unchecked Sendable {
    private let lock = NSLock()
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            lock.lock()
            if opened { lock.unlock(); c.resume() } else { waiters.append(c); lock.unlock() }
        }
    }
    func open() {
        lock.lock(); opened = true; let w = waiters; waiters = []; lock.unlock()
        w.forEach { $0.resume() }
    }
}

/// Pretends to be uv / the venv python: `venv` creates the python executable.
final class FakeRunner: LiveAsrStore.Runner, @unchecked Sendable {
    struct Call { var exe: String; var args: [String]; var env: [String: String] }
    private let lock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { lock.lock(); defer { lock.unlock() }; return _calls }
    var gate: Gate?
    /// Holds the ASR model download / the translation model download.
    var holdDownload: Gate?
    var holdMt: Gate?
    var failPip = false
    var failMt = false
    /// The offline check of a copied model fails.
    var failOffline = false

    func run(_ exe: String, _ args: [String], env: [String: String], timeout: TimeInterval) async throws -> (code: Int32, tail: String) {
        lock.withLock { _calls.append(Call(exe: exe, args: args, env: env)) }
        await gate?.wait()
        if args.first == "venv", let venv = args.last {
            let py = URL(fileURLWithPath: venv).appendingPathComponent("bin/python")
            try FileManager.default.createDirectory(at: py.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: py.path, contents: Data(), attributes: [.posixPermissions: 0o755])
        }
        if args.first == "pip" && failPip { return (1, "network down\n") }
        if args.contains("-c") {
            if env["HF_HUB_OFFLINE"] == "1" { return failOffline ? (1, "LocalEntryNotFoundError\n") : (0, "") }
            if args.contains(LiveAsrStore.mtModelRepo) {
                await holdMt?.wait()
                if failMt { return (1, "OSError: read timed out\n") }
            } else {
                await holdDownload?.wait()
            }
        }
        return (0, "")
    }
}
