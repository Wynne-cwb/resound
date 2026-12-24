import XCTest
@testable import ResoundCore

/// Glossary variants replace whole English words only (2026-12-24: 「org = O」 turned OS into orgS in 26 transcripts).
final class GlossaryTests: XCTestCase {
    private func glossary(_ lines: String) throws -> Glossary {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("gl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try lines.write(to: dir.appendingPathComponent("glossary.txt"), atomically: true, encoding: .utf8)
        return Glossary.load(vaultRoot: dir)
    }

    private func fix(_ text: String, _ g: Glossary) -> (String, Int) {
        let t = Transcript(language: "zh", segments: [.init(id: 0, start: 0, end: 1, text: text, words: [])])
        let r = g.apply(to: t)
        return (r.transcript.segments[0].text, r.replacements)
    }

    func testEnglishVariantInsideAWordIsLeftAlone() throws {
        let g = try glossary("org = O\nLLM = LM\nPhase = base")
        for s in ["OS 的 CONDITION 说 OK", "LLM 的 database", "O2 和 3O"] {
            let r = fix(s, g)
            XCTAssertEqual(r.0, s)
            XCTAssertEqual(r.1, 0)
        }
    }

    func testWholeWordsAreReplacedNextToChineseAndPunctuation() throws {
        let g = try glossary("org = O\nLLM = LM\nTracking = check in, checking")
        let r = fix("这个O的LM，check in一下。checking", g)
        XCTAssertEqual(r.0, "这个org的LLM，Tracking一下。Tracking")
        XCTAssertEqual(r.1, 4)
    }

    func testChineseVariantsAndSpecialCharacters() throws {
        let g = try glossary("Qwen3 = 昆3, 坤3\nA$1 = C++")
        XCTAssertEqual(fix("用昆3跑，坤3也行", g).0, "用Qwen3跑，Qwen3也行")
        XCTAssertEqual(fix("写C++的", g).0, "写A$1的", "neither side is read as a pattern")
    }
}
