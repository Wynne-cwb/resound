import XCTest
import MCP
@testable import ResoundCore

/// 补充说明：存取、进摘要提示词、经 MCP 交给 agent。
final class RecordingNoteTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("note-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    // MARK: 存取

    func testSaveLoadAndBlankRemovesFile() throws {
        XCTAssertEqual(RecordingNote.load(dir: root), "")
        XCTAssertFalse(RecordingNote.exists(dir: root))
        try RecordingNote.save("先内部灰度\n第二行", dir: root)
        XCTAssertEqual(RecordingNote.load(dir: root), "先内部灰度\n第二行")
        XCTAssertTrue(RecordingNote.exists(dir: root))
        try RecordingNote.save("  \n", dir: root)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("note.md").path))
        try RecordingNote.save("", dir: root)   // removing twice is fine
    }

    func testSaveDoesNotRecreateDeletedRecording() {
        let gone = root.appendingPathComponent("gone")
        XCTAssertThrowsError(try RecordingNote.save("x", dir: gone))
        XCTAssertFalse(FileManager.default.fileExists(atPath: gone.path))
    }

    func testMergedKeepsOrderAndSkipsEmpty() {
        XCTAssertEqual(RecordingNote.merged([("A", "一"), ("B", "  "), ("C", "三\n")]), "【A】\n一\n\n【C】\n三")
        XCTAssertEqual(RecordingNote.merged([("A", "")]), "")
    }

    // MARK: 摘要提示词

    private func fill(_ prompt: String, notes: String = "", meeting: String = "") -> String {
        Summarizer.fillPrompt(prompt, transcript: "TRANSCRIPT", meta: .init(
            title: "T", recordedAt: "2026-12-24T14:00:00+08:00", speakers: [], meeting: meeting, notes: buildNoteBlock(notes)))
    }

    func testNoteGoesBeforeTranscriptWithoutPlaceholder() throws {
        let out = fill("纪要\n{transcript}", notes: "老模板先抽查", meeting: "MEETING")
        let note = try XCTUnwrap(out.range(of: "老模板先抽查")), t = try XCTUnwrap(out.range(of: "TRANSCRIPT"))
        XCTAssertLessThan(note.lowerBound, t.lowerBound)
        XCTAssertTrue(out.contains("MEETING"))
    }

    func testNotePlaceholderIsUsedOnce() {
        let out = fill("{transcript}\n---\n{notes}", notes: "N1")
        XCTAssertEqual(out.components(separatedBy: "N1").count, 2)
        XCTAssertTrue(out.hasPrefix("TRANSCRIPT"))
    }

    func testEmptyNoteAndOldDocumentsPlaceholderLeaveNothing() {
        XCTAssertEqual(fill("A{documents}B{notes}C {transcript}"), "ABC TRANSCRIPT")
    }

    // MARK: MCP

    private func runner() throws -> (MCPServerRunner, URL) {
        let dir = root.appendingPathComponent("recordings/2026/12/r1")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try """
        schema: resound.recording/1
        id: r1
        title: 发布评审
        recorded_at: 2026-12-24T14:00:00+08:00
        duration_sec: 60
        audio_file: audio.m4a
        """.write(to: dir.appendingPathComponent("recording.yaml"), atomically: true, encoding: .utf8)
        let t = Transcript(language: "zh", segments: [
            .init(id: 0, start: 0, end: 10, text: "先灰度", words: [], track: nil),
            .init(id: 1, start: 10, end: 20, text: "同意", words: [], track: nil)])
        try t.jsonData().write(to: dir.appendingPathComponent("transcript.json"))
        // Built by hand: Config.load() would read this Mac's real provider settings.
        let cfg = Config(embeddingBaseURL: "", embeddingKey: "", embeddingModel: "", embeddingDim: 4,
                         chatBaseURL: "", chatKey: "", chatModel: "", rerankModel: "", contextModel: "", answerModel: "",
                         summaryModel: "", transcribeModel: "", transcribeOnline: false, transcribeBaseURL: "",
                         transcribeKey: "", correctModel: "", transcribeCorrect: false, transcribeBackend: "whisper",
                         mossSubmitURL: "", mossResultURL: "", mossKey: "", speakerModel: nil,
                         vaultPath: root.path, vaultAutoPush: false)
        return (MCPServerRunner(config: cfg, indexPath: root.appendingPathComponent("index.sqlite")), dir)
    }

    func testAgentGetsNoteWhateverPartIsRequested() async throws {
        let (r, dir) = try runner()
        let before = try await r.getRecording(["id": "r1"])
        XCTAssertFalse(before.contains("补充说明"))
        XCTAssertFalse(try r.listRecordingsTool([:]).contains("has_note"))
        try RecordingNote.save("放第一位", dir: dir)
        for part in ["both", "summary", "transcript"] {
            let out = try await r.getRecording(["id": "r1", "include": .string(part)])
            XCTAssertTrue(out.contains("放第一位"), part)
        }
        XCTAssertTrue(try r.listRecordingsTool([:]).contains("\"has_note\":true"))
    }

    func testTranscriptCarriesSpeakers() async throws {
        let (r, dir) = try runner()
        var out = try await r.getRecording(["id": "r1"])
        XCTAssertTrue(out.contains("[0:00] 先灰度"))
        try JSONEncoder().encode([SpeakerSeg(start: 0, end: 10, speaker: "林晓"), SpeakerSeg(start: 10, end: 20, speaker: "陈默")])
            .write(to: dir.appendingPathComponent("diarization.json"))
        out = try await r.getRecording(["id": "r1"])
        XCTAssertTrue(out.contains("[0:00] 林晓：先灰度"))
        XCTAssertTrue(out.contains("[0:10] 陈默：同意"))
    }

    func testDocumentToolIsGone() {
        XCTAssertFalse(MCPServerRunner.toolList.contains { $0.name == "get_document" })
    }

    // MARK: MCP: unreadable vault, updated app

    func testUnreadableVaultIsAnErrorNotAnEmptyList() async throws {
        let (r, _) = try runner()
        let recordings = root.appendingPathComponent("recordings").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: recordings)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: recordings) }
        for (tool, args) in [("list_recordings", [:]), ("get_recording", ["id": "r1"]), ("search_meetings", ["query": "x"])]
            as [(String, [String: Value])] {
            do {
                _ = try await r.dispatch(name: tool, args: args)
                XCTFail("\(tool) must fail")
            } catch MCPServerError.vaultUnreadable(let path, _) {
                XCTAssertEqual(path, root.path)
            }
        }
    }

    func testMissingVaultFailsButEmptyVaultIsFine() throws {
        XCTAssertNoThrow(try MCPServerRunner.checkReadable(root))
        XCTAssertThrowsError(try MCPServerRunner.checkReadable(root.appendingPathComponent("gone")))
    }

    func testExecutableWatchSeesReplacementButNotTheGapBefore() throws {
        let exe = root.appendingPathComponent("tool"), next = root.appendingPathComponent("tool.new")
        try Data("old".utf8).write(to: exe)
        try Data("new".utf8).write(to: next)
        let watch = try XCTUnwrap(ExecutableWatch(path: exe.path))
        XCTAssertFalse(watch.wasReplaced)
        XCTAssertFalse(watch.isGone)
        try FileManager.default.moveItem(at: exe, to: root.appendingPathComponent("tool.old"))
        XCTAssertFalse(watch.wasReplaced, "nothing to restart yet")
        XCTAssertTrue(watch.isGone, "but the vault is off limits already")
        try FileManager.default.moveItem(at: next, to: exe)
        XCTAssertTrue(watch.wasReplaced)
        XCTAssertTrue(watch.isGone)
    }

    func testServerWaitsForRunningCalls() async {
        let a = CallActivity()
        await a.begin()
        var idle = await a.isIdle(for: 0)
        XCTAssertFalse(idle)
        await a.end()
        idle = await a.isIdle(for: 60)
        XCTAssertFalse(idle, "the reply may still be on its way")
        idle = await a.isIdle(for: 0)
        XCTAssertTrue(idle)
    }
}
