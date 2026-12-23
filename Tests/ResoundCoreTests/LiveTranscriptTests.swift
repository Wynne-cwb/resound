import XCTest
@testable import ResoundCore

/// What the app shows of the live transcript: updates applied in order, the pill's second row
/// (Chinese-readable with translation on), clock text.
final class LiveTranscriptTests: XCTestCase {
    private func line(_ seq: Int, _ text: String, translate: Bool? = nil) -> LiveLine {
        LiveLine(seq: seq, start: Double(seq * 2), end: Double(seq * 2 + 2), text: text, translate: translate)
    }

    func testAppliesLinesDraftsAndTranslations() {
        var t = LiveTranscript()
        t.apply(LiveUpdate(startedAt: "A", state: .loading))
        XCTAssertEqual(t.startedAt, "A"); XCTAssertEqual(t.state, .loading)
        t.apply(LiveUpdate(startedAt: "A", state: .listening, draft: .set(LiveDraft(start: 0, text: "大家"))))
        XCTAssertEqual(t.draft?.text, "大家")
        t.apply(LiveUpdate(startedAt: "A", state: .listening, line: line(1, "大家好"), draft: .clear))
        XCTAssertNil(t.draft)
        t.apply(LiveUpdate(startedAt: "A", state: .listening, line: line(1, "大家好")))
        XCTAssertEqual(t.lines.count, 1, "the same seq is not added twice")
        t.apply(LiveUpdate(startedAt: "A", state: .listening, line: line(2, "Let us ship it.", translate: true)))
        t.apply(LiveUpdate(startedAt: "A", state: .listening, translation: LiveTranslation(seq: 2, zh: "我们")))
        t.apply(LiveUpdate(startedAt: "A", state: .listening, translation: LiveTranslation(seq: 2, zh: "我们发布吧。")))
        t.apply(LiveUpdate(startedAt: "A", state: .listening, translation: LiveTranslation(seq: 9, zh: "unknown")))
        XCTAssertEqual(t.lines.map(\.zh), [nil, "我们发布吧。"])
        XCTAssertEqual(t.lines[1].translate, true)

        t.apply(LiveUpdate(startedAt: "A", state: .failed, draft: .clear, error: "实时转录中断"))
        XCTAssertEqual(t.error, "实时转录中断")
        XCTAssertEqual(t.lines.count, 2, "the lines stay after a failure")
        t.apply(LiveUpdate(startedAt: "A", state: .off, draft: .clear))
        XCTAssertEqual(t, LiveTranscript(startedAt: "A"), "off empties it")

        t.apply(LiveUpdate(startedAt: "B", state: .listening, line: line(1, "新的一场")))
        XCTAssertEqual(t.startedAt, "B")
        XCTAssertEqual(t.lines.map(\.text), ["新的一场"], "a new recording starts over")
    }

    func testNoticeShowsInThePillThenOnlyInTheList() {
        var t = LiveTranscript()
        t.apply(LiveUpdate(startedAt: "A", state: .listening, line: line(1, "Hello there.", translate: true)))
        t.apply(LiveUpdate(startedAt: "A", state: .listening, notice: "内存紧张"))
        XCTAssertEqual(t.tail(translate: true), "内存紧张")
        t.apply(LiveUpdate(startedAt: "A", state: .listening, line: line(2, "Second one.")))
        XCTAssertEqual(t.tail(translate: true), "内存紧张")
        t.apply(LiveUpdate(startedAt: "A", state: .listening, line: line(3, "Third one."),
                           draft: .set(LiveDraft(start: 6, text: "Still speaking now"))))
        XCTAssertEqual(t.tail(translate: true), "Second one. Third one.")
        XCTAssertEqual(t.draftText(translate: true), "Still speaking now", "no Chinese is coming any more")
        XCTAssertEqual(t.notice?.text, "内存紧张", "the list keeps it")
        var on = t
        on.apply(LiveUpdate(startedAt: "A", state: .listening, notice: ""))
        XCTAssertNil(on.notice, "translation was turned on")
        t.apply(LiveUpdate(startedAt: "B", state: .loading))
        XCTAssertNil(t.notice)
    }

    func testKeepCapsTheLines() {
        var t = LiveTranscript(startedAt: "A", state: .listening)
        for i in 1...5 { t.apply(LiveUpdate(startedAt: "A", state: .listening, line: line(i, "l\(i)")), keep: 3) }
        XCTAssertEqual(t.lines.map(\.seq), [3, 4, 5])
    }

    func testTailAndDraftForThePill() {
        var t = LiveTranscript(startedAt: "A", state: .listening)
        for (i, s) in ["一", "Two words here.", "三", "四", "五"].enumerated() {
            t.lines.append(line(i + 1, s, translate: i == 1 ? true : nil))
        }
        XCTAssertEqual(t.tail(), "Two words here. 三 四 五", "the last four lines")
        XCTAssertEqual(t.tail(maxChars: 5), "三 四 五", "cut at the head, the newest stay")
        // Translation on: the English line shows nothing until its Chinese starts, then the Chinese.
        XCTAssertEqual(t.tail(translate: true), "一 三 四 五")
        t.lines[1].zh = "两个词。"
        XCTAssertEqual(t.tail(translate: true), "两个词。 三 四 五")

        t.draft = LiveDraft(start: 10, text: " So we ship it on Tuesday ")
        XCTAssertEqual(t.draftText(), "So we ship it on Tuesday")
        XCTAssertEqual(t.draftText(translate: true), "", "English drafts never show with translation on")
        t.draft = LiveDraft(start: 10, text: "这个 API 的 rate limit 是多少")
        XCTAssertEqual(t.draftText(translate: true), "这个 API 的 rate limit 是多少", "Chinese-dominant drafts do")
    }

    func testBarRow() {
        let off = LiveTranscript()
        XCTAssertNil(LiveBarRow.make(recording: false, setting: true, live: off, asr: .ready, translate: false))
        XCTAssertNil(LiveBarRow.make(recording: true, setting: false, live: off, asr: .ready, translate: false), "setting off: the pill as before")
        XCTAssertEqual(LiveBarRow.make(recording: true, setting: true, live: off, asr: .ready, translate: false), .loading)
        XCTAssertEqual(LiveBarRow.make(recording: true, setting: true, live: off, asr: .preparing, translate: false), .loading)
        XCTAssertNil(LiveBarRow.make(recording: true, setting: true, live: off, asr: .missing, translate: false), "no way for it to run")
        XCTAssertNil(LiveBarRow.make(recording: true, setting: true, live: off, asr: .failed, translate: false))

        var t = LiveTranscript(startedAt: "A", state: .listening)
        XCTAssertEqual(LiveBarRow.make(recording: true, setting: true, live: t, asr: .ready, translate: false), .waiting)
        t.lines = [line(1, "Hello everyone.", translate: true)]
        t.draft = LiveDraft(start: 2, text: "好的")
        XCTAssertEqual(LiveBarRow.make(recording: true, setting: true, live: t, asr: .ready, translate: false),
                       .words(text: "Hello everyone.", draft: "好的"))
        XCTAssertEqual(LiveBarRow.make(recording: true, setting: true, live: t, asr: .ready, translate: true),
                       .words(text: "", draft: "好的"), "the English line waits for its Chinese")
        t.state = .failed
        XCTAssertEqual(LiveBarRow.make(recording: true, setting: true, live: t, asr: .ready, translate: false), .failed)
        t.state = .loading
        XCTAssertEqual(LiveBarRow.make(recording: true, setting: true, live: t, asr: .ready, translate: false), .loading)
        XCTAssertEqual(LiveBarRow.loadingText, "实时转录准备中…")
        XCTAssertEqual(LiveBarRow.waitingText, "正在听…")
        XCTAssertEqual(LiveBarRow.failedText, "实时转录中断")
    }

    func testClock() {
        XCTAssertEqual(LiveTranscript.clock(0), "00:00")
        XCTAssertEqual(LiveTranscript.clock(187.9), "03:07")
        XCTAssertEqual(LiveTranscript.clock(3723), "1:02:03")
        XCTAssertEqual(LiveTranscript.clock(-5), "00:00")
        XCTAssertEqual(LiveTranscript.clock(.nan), "00:00")
    }
}
