import XCTest
import AVFoundation
@testable import ResoundCore

/// Live transcript (ported from GuGu's LiveTranscriberTests): sidecar protocol parsing, LiveUpdate
/// mapping, and the process lifecycle against a /bin/sh stand-in for the Python sidecar (no model, no
/// audio devices, no network). The real-sidecar run is opt-in (environment variables).
final class LiveTranscriberTests: XCTestCase {

    // MARK: Parsing + mapping

    func testParsesSidecarLines() {
        XCTAssertEqual(LiveSidecarMessage.parse(Data(#"{"type":"ready"}"#.utf8)), .ready)
        XCTAssertEqual(LiveSidecarMessage.parse(Data(#"{"type": "draft", "start": 2.5, "text": "大家好"}"#.utf8)),
                       .draft(start: 2.5, text: "大家好"))
        XCTAssertEqual(LiveSidecarMessage.parse(Data(#"{"type":"line","start":0,"end":3.25,"text":"开会"}"#.utf8)),
                       .line(start: 0, end: 3.25, text: "开会"))
        XCTAssertNil(LiveSidecarMessage.parse(Data("Fetching 9 files".utf8)))
        XCTAssertNil(LiveSidecarMessage.parse(Data(#"{"type":"line","start":0,"text":"no end"}"#.utf8)))
        XCTAssertNil(LiveSidecarMessage.parse(Data(#"{"type":"other"}"#.utf8)))
    }

    func testSessionMapsMessagesToUpdates() {
        var s = LiveSession(startedAt: "T1")
        XCTAssertEqual(s.opening, LiveUpdate(startedAt: "T1", state: .loading))
        XCTAssertEqual(s.apply(.ready), LiveUpdate(startedAt: "T1", state: .listening))
        XCTAssertNil(s.apply(.ready), "ready only once")
        XCTAssertEqual(s.apply(.draft(start: 0, text: " 大家 ")),
                       LiveUpdate(startedAt: "T1", state: .listening, draft: .set(LiveDraft(start: 0, text: "大家"))))
        XCTAssertEqual(s.apply(.draft(start: 4, text: "")), LiveUpdate(startedAt: "T1", state: .listening, draft: .clear))
        XCTAssertEqual(s.apply(.line(start: 0, end: 4, text: "大家好")),
                       LiveUpdate(startedAt: "T1", state: .listening, line: LiveLine(seq: 1, start: 0, end: 4, text: "大家好"), draft: .clear))
        XCTAssertNil(s.apply(.line(start: 4, end: 5, text: "  ")), "empty lines are not numbered")
        XCTAssertEqual(s.apply(.line(start: 5, end: 9, text: "开始吧"))?.line?.seq, 2)
        XCTAssertEqual(s.fail(), LiveUpdate(startedAt: "T1", state: .failed, draft: .clear, error: "实时转录中断"))
        XCTAssertNil(s.fail())
        XCTAssertNil(s.apply(.line(start: 9, end: 10, text: "late")), "nothing after a failure")
        XCTAssertEqual(s.closing, LiveUpdate(startedAt: "T1", state: .off, draft: .clear))
        XCTAssertEqual(LiveSession(startedAt: "T2", ready: true).opening.state, .listening)
    }

    /// Same numbers as `english_share` in live_asr.py (checked against it).
    func testEnglishShare() {
        let cases: [(String, Double)] = [
            ("好，那这块我们 PN 那边下周二先发 staging。", 0.1875),
            ("So the main thing we need to decide today is whether we ship it.", 1.0),
            ("", 0),
            ("这个 API 的 rate limit 是多少", 0.4286),
            ("Okay, let's use the staging branch, 好吗", 0.8182),
            ("don't rock''n roll", 1.0),
            ("12345 ...", 0),
            ("OK 好的", 0.4286),
            ("我们用 Slack 和 Notion", 0.4286),
            ("We use 飞书 for this", 0.75),
        ]
        for (text, want) in cases {
            XCTAssertEqual(LiveText.englishShare(text), want, accuracy: 0.0001, text)
        }
        XCTAssertFalse(LiveText.shouldTranslate("好，那这块我们 PN 那边下周二先发 staging。"))
        XCTAssertTrue(LiveText.shouldTranslate("So the main thing we need to decide today is whether we ship it."))
        XCTAssertTrue(LiveText.shouldTranslate("Okay, let's use the staging branch, 好吗"))
    }

    func testParsesMTLines() throws {
        XCTAssertEqual(LiveMtMessage.parse(Data(#"{"type":"ready"}"#.utf8)), .ready)
        XCTAssertEqual(LiveMtMessage.parse(Data(#"{"type": "zh", "seq": 3, "zh": "我们", "done": false}"#.utf8)),
                       .zh(seq: 3, zh: "我们", done: false))
        XCTAssertEqual(LiveMtMessage.parse(Data(#"{"type":"zh","seq":3,"zh":"我们走吧。","done":true}"#.utf8)),
                       .zh(seq: 3, zh: "我们走吧。", done: true))
        XCTAssertNil(LiveMtMessage.parse(Data(#"{"type":"zh","zh":"no seq"}"#.utf8)))
        XCTAssertNil(LiveMtMessage.parse(Data("Fetching 7 files".utf8)))
        let req = LiveMtMessage.request(seq: 7, text: "Let's \"ship\" it")
        XCTAssertEqual(req.last, 0x0A)
        let o = try XCTUnwrap(JSONSerialization.jsonObject(with: req.dropLast()) as? [String: Any])
        XCTAssertEqual(o["seq"] as? Int, 7)
        XCTAssertEqual(o["text"] as? String, "Let's \"ship\" it")
    }

    // MARK: Process lifecycle (/bin/sh sidecar)

    private func sh(_ script: String) -> LiveLaunch {
        LiveLaunch(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"])
    }

    /// Prints ready, counts stdin bytes until EOF, then prints one line with the count and exits.
    private let echoSidecar = #"""
    echo '{"type":"ready"}'
    n=$(wc -c | tr -d ' ')
    echo "{\"type\":\"line\",\"start\":0,\"end\":1,\"text\":\"bytes $n\"}"
    """#

    private func states(_ log: LiveLog) -> [LiveState] { log.updates.map(\.state) }

    func testPreloadThenRecordFeedsPCMAndEndsWithOff() async throws {
        let log = LiveLog()
        let launches = Counter()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { launches.inc(); return self.sh(self.echoSidecar) })
        t.recorderChanged(.meetingDetected)
        XCTAssertTrue(t.isRunning, "preloaded at meetingDetected")
        XCTAssertTrue(log.updates.isEmpty, "no events before the recording")
        let ready = await waitUntil { t.isReady }   // let it get ready (no fixed sleep: slow under load)
        XCTAssertTrue(ready)

        t.recorderChanged(.recording(startedAt: "T1"))
        t.recorderChanged(.recording(startedAt: "T1"))   // same recording again: no second process
        XCTAssertEqual(launches.value, 1, "the preloaded process serves the recording")
        let sink = try XCTUnwrap(t.sink())
        for _ in 0..<3 { sink([Float](repeating: 0.1, count: 1600)) }
        t.recorderChanged(.finishing)
        let off = await waitUntil { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        let u = log.updates
        XCTAssertEqual(u.first?.startedAt, "T1")
        XCTAssertEqual(u.first?.state, .listening, "already ready from the preload")
        XCTAssertEqual(u.compactMap(\.line), [LiveLine(seq: 1, start: 0, end: 1, text: "bytes 9600")],
                       "3 × 1600 samples as int16, delivered before off")
        XCTAssertTrue(u.allSatisfy { $0.startedAt == "T1" })
        t.recorderChanged(.idle)
        XCTAssertEqual(log.updates.count, u.count, "idle after the end adds nothing")
        XCTAssertNil(t.sink())
    }

    func testSidecarDyingMidRecordingReportsFailedThenOff() async throws {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: {
            self.sh(#"echo '{"type":"ready"}'; sleep 0.3; echo boom >&2; exit 3"#)
        })
        t.recorderChanged(.recording(startedAt: "T2"))
        XCTAssertEqual(log.updates.first, LiveUpdate(startedAt: "T2", state: .loading))
        let failed = await waitUntil { log.updates.contains { $0.state == .failed } }
        XCTAssertTrue(failed)
        XCTAssertEqual(log.updates.last?.error, "实时转录中断")
        XCTAssertEqual(states(log), [.loading, .listening, .failed])
        // The capture may still send audio: dropped without harm.
        t.sink()?([0.1, 0.2])
        t.recorderChanged(.finishing)
        XCTAssertEqual(states(log), [.loading, .listening, .failed, .off])
    }

    func testIdleWithoutRecordingKillsThePreload() async throws {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh("echo '{\"type\":\"ready\"}'; cat > /dev/null; sleep 30") })
        t.recorderChanged(.meetingDetected)
        XCTAssertTrue(t.isRunning)
        t.recorderChanged(.idle)
        XCTAssertFalse(t.isRunning)
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(log.updates.isEmpty)
    }

    func testSlowExitIsKilledAfterTimeout() async throws {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh("cat > /dev/null; sleep 30") })
        t.exitTimeout = 0.3
        t.recorderChanged(.recording(startedAt: "T3"))
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        XCTAssertEqual(states(log), [.loading, .off])
    }

    func testNoLaunchMeansNoEvents() {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { nil })
        t.recorderChanged(.meetingDetected)
        t.recorderChanged(.recording(startedAt: "T4"))
        XCTAssertNil(t.sink())
        t.recorderChanged(.finishing)
        XCTAssertTrue(log.updates.isEmpty)
    }

    /// Fake ASR: two lines at once (English, Chinese), one more English line after stdin EOF.
    private let bilingualSidecar = #"""
    echo '{"type":"ready"}'
    echo '{"type":"line","start":0,"end":2,"text":"Let us ship it on Tuesday."}'
    echo '{"type":"line","start":2,"end":4,"text":"好，那这块我们 PN 那边下周二先发 staging。"}'
    cat > /dev/null
    echo '{"type":"line","start":4,"end":5,"text":"Sounds good."}'
    """#

    /// Fake translator: per request a partial, the same partial again (deduplicated), then the full text.
    private let fakeMT = #"""
    echo '{"type":"ready"}'
    while IFS= read -r l; do
      seq=$(printf '%s' "$l" | sed 's/.*"seq":\([0-9]*\).*/\1/')
      echo "{\"type\":\"zh\",\"seq\":$seq,\"zh\":\"译\",\"done\":false}"
      echo "{\"type\":\"zh\",\"seq\":$seq,\"zh\":\"译\",\"done\":false}"
      sleep 0.1
      echo "{\"type\":\"zh\",\"seq\":$seq,\"zh\":\"译文$seq\",\"done\":true}"
    done
    """#

    func testEnglishLinesAreTranslatedAndStreamedBeforeOff() async throws {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh(self.bilingualSidecar) }, mtLaunch: { self.sh(self.fakeMT) })
        t.recorderChanged(.recording(startedAt: "M1"))
        XCTAssertTrue(t.isTranslating)
        let two = await waitUntil { log.updates.compactMap(\.translation).contains { $0.zh == "译文1" } }
        XCTAssertTrue(two)
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        let u = log.updates
        let lines = u.compactMap(\.line)
        XCTAssertEqual(lines.map(\.seq), [1, 2, 3])
        XCTAssertEqual(lines.map(\.translate), [true, nil, true], "only English-dominant lines are translated")
        XCTAssertEqual(u.compactMap(\.translation), [LiveTranslation(seq: 1, zh: "译"), LiveTranslation(seq: 1, zh: "译文1"),
                                                     LiveTranslation(seq: 3, zh: "译"), LiveTranslation(seq: 3, zh: "译文3")],
                       "partials repeat as they grow (duplicates dropped), the full text last; the last line too")
        XCTAssertTrue(u.allSatisfy { $0.startedAt == "M1" })
        XCTAssertTrue(u.filter { $0.translation != nil }.allSatisfy { $0.state == .listening && $0.line == nil && $0.draft == .keep })
        XCTAssertEqual(u.filter { $0.state == .off }.count, 1)
        XCTAssertFalse(t.isTranslating)
    }

    func testTranslatorDyingMarksPendingLinesAndTheTranscriptGoesOn() async throws {
        let log = LiveLog()
        let asr = #"""
        echo '{"type":"ready"}'
        echo '{"type":"line","start":0,"end":2,"text":"First English sentence here."}'
        sleep 0.6
        echo '{"type":"line","start":2,"end":4,"text":"Second English sentence here."}'
        cat > /dev/null
        """#
        let mt = #"echo '{"type":"ready"}'; read l; echo dead >&2; exit 3"#
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh(asr) }, mtLaunch: { self.sh(mt) })
        t.recorderChanged(.recording(startedAt: "M2"))
        let second = await waitUntil(5) { log.updates.contains { $0.line?.seq == 2 } }
        XCTAssertTrue(second)
        XCTAssertEqual(log.updates.compactMap(\.translation), [LiveTranslation(seq: 1, zh: "（翻译中断）")])
        XCTAssertEqual(log.updates.compactMap(\.line).map(\.translate), [true, nil], "no more translation for this recording")
        XCTAssertFalse(log.updates.contains { $0.state == .failed }, "the transcript itself is fine")
        XCTAssertTrue(t.isRunning)
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        XCTAssertEqual(log.updates.compactMap(\.translation).count, 1)
    }

    func testTranslatorThatCannotStartLeavesLinesUntranslated() async throws {
        let log = LiveLog()
        let bad = LiveLaunch(executable: URL(fileURLWithPath: "/nonexistent/python"), arguments: [], environment: [:])
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh(self.bilingualSidecar) }, mtLaunch: { bad })
        t.recorderChanged(.recording(startedAt: "M3"))
        XCTAssertFalse(t.isTranslating)
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        XCTAssertEqual(log.updates.compactMap(\.line).map(\.translate), [nil, nil, nil])
        XCTAssertTrue(log.updates.compactMap(\.translation).isEmpty)
    }

    func testTranslatorKilledAtTheEndMarksPendingLinesBeforeOff() async throws {
        let log = LiveLog()
        // Takes requests but never answers and never exits on EOF.
        let stuck = #"echo '{"type":"ready"}'; cat > /dev/null; sleep 30"#
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh(self.bilingualSidecar) }, mtLaunch: { self.sh(stuck) })
        t.exitTimeout = 1
        t.recorderChanged(.recording(startedAt: "M4"))
        let started = await waitUntil(5) { log.updates.contains { $0.line?.seq == 2 } }
        XCTAssertTrue(started)
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        let u = log.updates
        XCTAssertEqual(u.compactMap(\.translation), [LiveTranslation(seq: 1, zh: "（翻译中断）"), LiveTranslation(seq: 3, zh: "（翻译中断）")])
        let offAt = try XCTUnwrap(u.firstIndex { $0.state == .off })
        XCTAssertEqual(offAt, u.count - 1, "off comes last")
    }

    /// Fake ASR: ready, then one English line per 0.2 s of audio fed (3200 samples = 6400 bytes).
    private let linePerChunk = #"""
    echo '{"type":"ready"}'
    n=0
    while [ "$(head -c 6400 | wc -c)" -eq 6400 ]; do
      n=$((n+1)); echo "{\"type\":\"line\",\"start\":$n,\"end\":$n,\"text\":\"This is sentence number $n.\"}"
    done
    """#

    func testTranslationTurnedOnOffAndOnAgainDuringARecording() async throws {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh(self.linePerChunk) },
                                mtLaunch: { self.sh(self.fakeMT) }, memoryTight: { $0 })   // short of memory at the start
        XCTAssertFalse(t.startTranslating(sh(fakeMT)), "no recording yet")
        t.recorderChanged(.recording(startedAt: "M5"))
        let feed = try XCTUnwrap(t.sink())
        let chunk = [Float](repeating: 0.1, count: 3200)
        func line(_ n: Int) async -> Bool { feed(chunk); return await waitUntil(5) { log.updates.contains { $0.line?.seq == n } } }
        func zh(_ n: Int) -> [String] { log.updates.compactMap(\.translation).filter { $0.seq == n }.map(\.zh) }

        let l1 = await line(1); XCTAssertTrue(l1)
        XCTAssertTrue(t.startTranslating(sh(fakeMT)))
        XCTAssertTrue(t.isTranslating)
        let l2 = await line(2); XCTAssertTrue(l2)
        let z2 = await waitUntil(5) { zh(2).last == "译文2" }; XCTAssertTrue(z2)

        // A translator that never answers: turned off, the waiting line says so.
        t.stopTranslating()
        XCTAssertFalse(t.isTranslating)
        XCTAssertTrue(t.startTranslating(sh("cat > /dev/null; sleep 30")))
        let l3 = await line(3); XCTAssertTrue(l3)
        t.stopTranslating()
        XCTAssertEqual(zh(3), ["（翻译已关）"])
        let l4 = await line(4); XCTAssertTrue(l4)

        // On again at once: the exits of the earlier ones must not stop this one.
        XCTAssertTrue(t.startTranslating(sh(fakeMT)))
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertTrue(t.isTranslating)
        let l5 = await line(5); XCTAssertTrue(l5)
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        XCTAssertEqual(zh(5).last, "译文5", "the last line is finished before off")
        XCTAssertEqual(log.updates.compactMap(\.line).map(\.translate), [nil, true, true, nil, true])
        XCTAssertFalse(log.updates.contains { $0.state == .failed })
        XCTAssertEqual(log.updates.compactMap(\.notice).prefix(2), [LiveSession.mtPausedText, ""], "turning it on takes the notice back")
        XCTAssertFalse(t.startTranslating(sh(fakeMT)), "the recording is over")
    }

    func testPreloadStartsTheTranslatorAndIdleKillsIt() async throws {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh("echo '{\"type\":\"ready\"}'; cat > /dev/null; sleep 30") },
                                mtLaunch: { self.sh("echo '{\"type\":\"ready\"}'; cat > /dev/null; sleep 30") })
        t.recorderChanged(.meetingDetected)
        XCTAssertTrue(t.isRunning)
        XCTAssertTrue(t.isTranslating, "preloaded together")
        t.recorderChanged(.idle)
        XCTAssertFalse(t.isRunning)
        XCTAssertFalse(t.isTranslating)
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(log.updates.isEmpty)
    }

    // MARK: Memory

    func testStartingNeedsRoomForBothModelsAndNoWarning() {
        let gb: UInt64 = 1 << 30
        func start(_ pressure: Int, _ available: UInt64) -> Bool {
            LiveMemory.isTight(starting: .init(pressure: pressure, available: available, swapped: 0, at: 0))
        }
        XCTAssertFalse(start(1, 7 * gb / 2))
        XCTAssertTrue(start(1, 3 * gb), "no room for both models")
        XCTAssertTrue(start(2, 6 * gb), "the system already complains")
        XCTAssertTrue(start(4, 6 * gb))
    }

    func testRunningMemoryIsTightWhenLittleIsLeftOrItKeepsSwapping() {
        let gb: UInt64 = 1 << 30
        let mb = 1_048_576.0
        func run(_ pressure: Int, _ available: UInt64, swap: Double = 0) -> Bool {
            LiveMemory.isTight(running: .init(pressure: pressure, available: available, swapped: 0, at: 0), swapPerSecond: swap * mb)
        }
        XCTAssertFalse(run(2, 2 * gb, swap: 33), "both models running well on a 16 GB M3")
        XCTAssertTrue(run(2, 2 * gb, swap: 150), "it keeps swapping")
        XCTAssertFalse(run(1, 2 * gb, swap: 300), "the system does not complain")
        XCTAssertTrue(run(1, gb - 1), "little is left")
        XCTAssertTrue(run(4, 6 * gb))
    }

    func testSwapPerSecondNeedsTwoReadingsCloseTogether() {
        func r(_ swapped: UInt64, _ at: TimeInterval) -> LiveMemory.Reading { .init(pressure: 1, available: 0, swapped: swapped, at: at) }
        XCTAssertEqual(LiveMemory.swapPerSecond(nil, r(500, 5)), 0)
        XCTAssertEqual(LiveMemory.swapPerSecond(r(500, 5), r(1500, 10)), 200)
        XCTAssertEqual(LiveMemory.swapPerSecond(r(500, 5), r(1500, 100)), 0, "an old reading says nothing about now")
        XCTAssertEqual(LiveMemory.swapPerSecond(r(1500, 5), r(500, 10)), 0)
    }

    func testReadsTheMemoryOfThisMac() throws {
        let r = try XCTUnwrap(LiveMemory.read())
        XCTAssertGreaterThan(r.available, 0)
        XCTAssertLessThan(r.available, ProcessInfo.processInfo.physicalMemory)
        XCTAssertTrue([1, 2, 4].contains(r.pressure))
    }

    func testShortOfMemoryAtTheStartRecordsWithoutTranslation() async throws {
        let log = LiveLog()
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh(self.bilingualSidecar) },
                                mtLaunch: { self.sh(self.fakeMT) }, memoryTight: { _ in true })
        t.recorderChanged(.recording(startedAt: "P1"))
        XCTAssertFalse(t.isTranslating)
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        XCTAssertEqual(log.updates.compactMap(\.notice), [LiveSession.mtPausedText])
        XCTAssertEqual(log.updates.compactMap(\.line).map(\.translate), [nil, nil, nil])
    }

    func testRunningShortOfMemoryStopsTheTranslatorAndTheTranscriptGoesOn() async throws {
        let log = LiveLog()
        let asr = #"""
        echo '{"type":"ready"}'
        echo '{"type":"line","start":0,"end":2,"text":"First English sentence here."}'
        head -c 2 > /dev/null
        echo '{"type":"line","start":2,"end":4,"text":"Second English sentence here."}'
        cat > /dev/null
        """#
        let stuck = #"echo '{"type":"ready"}'; cat > /dev/null; sleep 30"#
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { self.sh(asr) }, mtLaunch: { self.sh(stuck) },
                                memoryTight: { starting in !starting && log.updates.contains { $0.line?.seq == 1 } })
        t.memoryPoll = 0.1
        t.recorderChanged(.recording(startedAt: "P2"))
        XCTAssertTrue(t.isTranslating)
        let told = await waitUntil(5) { log.updates.contains { $0.notice != nil } }
        XCTAssertTrue(told)
        t.sink()?([0, 0])   // the fake ASR says its second line now
        let second = await waitUntil(5) { log.updates.contains { $0.line?.seq == 2 } }
        XCTAssertTrue(second)
        XCTAssertFalse(t.isTranslating)
        XCTAssertTrue(t.isRunning)
        XCTAssertEqual(log.updates.compactMap(\.notice), [LiveSession.mtPausedText], "told once")
        XCTAssertEqual(log.updates.compactMap(\.translation), [LiveTranslation(seq: 1, zh: "（翻译中断）")])
        XCTAssertEqual(log.updates.compactMap(\.line).map(\.translate), [true, nil])
        t.recorderChanged(.finishing)
        let off = await waitUntil(5) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
    }

    func testInt16Encoding() {
        let d = LiveSidecar.int16LE([0, 1, -1, 2, 0.5])
        let v = d.withUnsafeBytes { Array($0.bindMemory(to: Int16.self)) }.map { Int16(littleEndian: $0) }
        XCTAssertEqual(v, [0, 32767, -32767, 32767, 16384])
    }

    /// Opt-in end-to-end run against the real sidecar (skipped unless RESOUND_LIVE_ASR_PYTHON points to a
    /// venv python with mlx-audio and the model is in the default Hugging Face cache; offline).
    /// RESOUND_LIVE_ASR_WAV: any audio file; its first RESOUND_LIVE_ASR_SECONDS (default 20) s are fed in real time.
    func testRealSidecarEndToEnd() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let py = env["RESOUND_LIVE_ASR_PYTHON"], let wav = env["RESOUND_LIVE_ASR_WAV"] else {
            throw XCTSkip("set RESOUND_LIVE_ASR_PYTHON and RESOUND_LIVE_ASR_WAV to run")
        }
        let script = try XCTUnwrap(LiveAsrStore.scriptURL, "live_asr.py is in the resource bundle")
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: wav))
        let r = try XCTUnwrap(LiveResampler(inputFormat: file.processingFormat))
        let log = LiveLog()
        let env0 = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "HF_HUB_OFFLINE": "1"]
        let launch = LiveLaunch(executable: URL(fileURLWithPath: py),
                                arguments: ["-I", script.path, "--model", LiveAsrStore.modelRepo], environment: env0)
        // RESOUND_LIVE_MT=1: translate too (the venv needs mlx-lm and the HY-MT model in the cache).
        let translate = env["RESOUND_LIVE_MT"] == "1"
        let mtScript = try XCTUnwrap(LiveAsrStore.mtScriptURL, "live_mt.py is in the resource bundle")
        let mtLaunch = LiveLaunch(executable: URL(fileURLWithPath: py),
                                  arguments: ["-I", mtScript.path, "--model", LiveAsrStore.mtModelRepo], environment: env0)
        let t = LiveTranscriber(emit: { log.add($0) }, launch: { launch }, mtLaunch: { translate ? mtLaunch : nil })
        t.exitTimeout = 60
        t.recorderChanged(.recording(startedAt: "E2E"))
        // Like a real meeting: the models load during meetingDetected / the first seconds; wait for ready.
        let ready = await waitUntil(120) { log.updates.contains { $0.state == .listening } }
        XCTAssertTrue(ready)
        if translate { try? await Task.sleep(nanoseconds: 8_000_000_000) }   // translator warm-up
        let sink = try XCTUnwrap(t.sink())
        let start = Date()
        log.origin = start
        let chunk = AVAudioFrameCount(file.processingFormat.sampleRate / 10)
        let seconds = Int(env["RESOUND_LIVE_ASR_SECONDS"] ?? "") ?? 20
        for i in 0..<(seconds * 10) {
            let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: chunk))
            try file.read(into: b, frameCount: chunk)
            if b.frameLength == 0 { break }
            sink(r.process(b))
            let wait = start.addingTimeInterval(Double(i + 1) / 10).timeIntervalSinceNow
            if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        }
        t.recorderChanged(.finishing)
        let off = await waitUntil(120) { log.updates.last?.state == .off }
        XCTAssertTrue(off)
        let lines = log.updates.compactMap(\.line)
        // RESOUND_LIVE_E2E_REPORT: also write the report to this file (`swift test` can drop child output).
        var report = ""
        func print(_ items: String...) {
            let l = items.joined(separator: " ") + "\n"
            report += l
            FileHandle.standardError.write(Data(l.utf8))
        }
        defer { if let f = env["RESOUND_LIVE_E2E_REPORT"] { try? report.write(toFile: f, atomically: true, encoding: .utf8) } }
        for (u, at) in log.timed {
            print("E2E", String(format: "%7.2f", at), u.state.rawValue,
                  u.line.map { "line \($0.seq) [\($0.start)-\($0.end)]\($0.translate == true ? " (translate)" : "") \($0.text)" } ?? "",
                  u.translation.map { "zh \($0.seq): \($0.zh)" } ?? "",
                  { if case .set(let d) = u.draft { return "draft [\(d.start)] \(d.text)" }; return "" }())
        }
        // Timings: line emitted − its audio end (the quiet tail, 0.35 / 0.5 s, comes on top for
        // speech end → line); line → first / final Chinese.
        let timed = log.timed
        var lineLag: [Double] = [], firstZh: [Double] = [], finalZh: [Double] = []
        for (u, at) in timed {
            guard let l = u.line else { continue }
            lineLag.append(at - l.end)
            guard l.translate == true else { continue }
            let zh = timed.filter { $0.0.translation?.seq == l.seq }
            if let f = zh.first { firstZh.append(f.1 - at) }
            if let f = zh.last { finalZh.append(f.1 - at) }
        }
        func pct(_ v: [Double]) -> String {
            let s = v.sorted()
            guard !s.isEmpty else { return "-" }
            return String(format: "n=%d p50=%.2f p90=%.2f max=%.2f", s.count, s[s.count / 2], s[min(s.count - 1, Int(Double(s.count) * 0.9))], s.last!)
        }
        print("E2E timing audio-end→line", pct(lineLag))
        print("E2E timing line→first-zh", pct(firstZh))
        print("E2E timing line→final-zh", pct(finalZh))
        XCTAssertFalse(lines.isEmpty)
        if translate {
            // A mostly-Chinese clip has no English-dominant lines, so nothing is translated there.
            if lines.contains(where: { $0.translate == true }) {
                XCTAssertFalse(firstZh.isEmpty, "some English lines were translated")
            }
            XCTAssertFalse(log.updates.contains { $0.translation?.zh == "（翻译中断）" })
        }
        XCTAssertEqual(lines.map(\.seq), Array(1...lines.count))
        XCTAssertFalse(log.updates.contains { $0.state == .failed })
    }
}

final class LiveLog: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [(LiveUpdate, Date)] = []
    /// Times in `timed` are seconds since this (set when the audio starts).
    var origin = Date()
    func add(_ u: LiveUpdate) { lock.lock(); list.append((u, Date())); lock.unlock() }
    var updates: [LiveUpdate] { lock.lock(); defer { lock.unlock() }; return list.map(\.0) }
    var timed: [(LiveUpdate, Double)] {
        lock.lock(); defer { lock.unlock() }
        return list.map { ($0.0, $0.1.timeIntervalSince(origin)) }
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func inc() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

/// Polls `cond` until it holds or `timeout` passes.
func waitUntil(_ timeout: TimeInterval = 5, _ cond: () -> Bool) async -> Bool {
    let end = Date().addingTimeInterval(max(timeout, 60))   // returns as soon as it holds; a busy Mac can take long to start a process
    while Date() < end {
        if cond() { return true }
        try? await Task.sleep(nanoseconds: 20_000_000)
    }
    return cond()
}
