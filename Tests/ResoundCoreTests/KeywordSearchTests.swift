import XCTest
@testable import ResoundCore

/// Keyword search for natural-language queries: tokenization (Chinese, English, mixed), OR-ed terms
/// ranked by one BM25, LIKE fallback for terms shorter than the trigram index can match, safe handling
/// of quotes / FTS5 operators / LIKE wildcards, and the search filters.
final class KeywordSearchTests: XCTestCase {
    private var dir: URL!
    private var index: Index!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("kw-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        index = try Index(path: dir.appendingPathComponent("index.sqlite"))
        try seed()
    }

    override func tearDownWithError() throws {
        index = nil
        try? FileManager.default.removeItem(at: dir)
    }

    // MARK: Fixture

    private func rec(_ id: String, _ title: String, _ day: String) throws {
        try index.upsertRecording(id: id, title: title, recordedAt: "\(day)T10:00:00+08:00",
                                  durationSec: 600, source: "meeting", language: "zh")
    }

    private func chunk(_ rid: String, _ i: Int, _ text: String, person: String? = nil, day: String) throws {
        try index.insertChunk(recordingId: rid, idx: i, text: text, context: nil, start: Double(i * 10),
                              end: Double(i * 10 + 10), personId: person, recordingDate: day, embedding: nil)
    }

    private func seed() throws {
        try rec("eu", "Project EU Region kickoff", "2026-07-09")
        try chunk("eu", 0, "欧洲用户的数据默认存在欧洲，这是数据驻留的要求。", person: "Alice", day: "2026-07-09")
        try chunk("eu", 1, "方案 C1 是全部迁移，方案 C2 是只迁移新用户。", person: "Bob", day: "2026-07-09")
        try chunk("eu", 2, "下周再对一下时间安排。", person: "Bob", day: "2026-07-09")

        try rec("mail", "Email instant checkout solution", "2026-07-06")
        try chunk("mail", 0, "SPF 和 DKIM 已经包含在域名验证里了，不用商家单独配置。", person: "Ben", day: "2026-07-06")
        try chunk("mail", 1, "The release plan has a rollback step if the DNS check fails.", person: "Ben", day: "2026-07-06")

        try rec("weekly", "Platform Department Weekly Meeting", "2026-11-12")
        try chunk("weekly", 0, "AI 工具在组内的使用情况，OS 迁移进度正常。", person: "Fiona", day: "2026-11-12")
        try chunk("weekly", 1, "BFCM 期间要封网，黑五前完成上线。", person: "Alice", day: "2026-11-12")
        try chunk("weekly", 2, "折扣是 100% 返还，不是 10%。", person: "Alice", day: "2026-11-12")

        try index.upsertDocument(id: "doc1", title: "Offer v2 设计文档", importedAt: "2026-11-01T00:00:00+08:00")
        try index.insertChunk(recordingId: nil, idx: 0, text: "Notification 需要支持新的 landing page 模板。",
                              context: nil, start: 0, end: 0, personId: nil, recordingDate: nil, embedding: nil,
                              sourceKind: "document", docId: "doc1")
    }

    private func ids(_ q: String, k: Int = 5, _ f: Index.Filters = .init(),
                     tuning: Index.KeywordTuning = .init()) throws -> [String] {
        try index.keywordSearch(q, k: k, filters: f, tuning: tuning).map { $0.docId ?? $0.recordingId }
    }

    // MARK: Tokenization

    func testChineseQueryIsSplitIntoWordsAndPairs() {
        let q = KeywordQuery("SPF DKIM 域名验证 商家")
        XCTAssertEqual(Array(q.words.prefix(2)), ["spf", "dkim"])
        XCTAssertTrue(q.words.contains("域名"))
        XCTAssertTrue(q.words.contains("验证"))
        XCTAssertTrue(q.words.contains("商家"))
        XCTAssertEqual(q.pairs, ["域名验证"])
    }

    func testStopwordsAndPunctuationAreDropped() {
        let q = KeywordQuery("Bob 为什么不建议更换，思远和柏舟？")
        for stop in ["为什么", "不", "和", "，", "？"] { XCTAssertFalse(q.terms.contains(stop), stop) }
        XCTAssertTrue(q.words.contains("bob"))
        XCTAssertTrue(q.words.contains("建议"))
        // Names the tokenizer splits into single characters are glued back together.
        XCTAssertTrue(q.words.contains("柏舟"), "\(q.words)")
        XCTAssertTrue(KeywordQuery("什么 的 了").isEmpty)
    }

    func testEnglishTermsAndNumbersStayWhole() {
        let q = KeywordQuery("What is the kick-off plan for C1, C2 and Offer v2 in 2026?")
        for t in ["kick-off", "plan", "c1", "c2", "offer", "v2", "2026"] { XCTAssertTrue(q.words.contains(t), t) }
        for t in ["what", "is", "the", "for", "and", "in"] { XCTAssertFalse(q.words.contains(t), t) }
    }

    func testMixedQueryKeepsBothScripts() {
        let q = KeywordQuery("Offer v2 开发评审 Notification 要改什么")
        XCTAssertTrue(q.words.contains("notification"))
        XCTAssertTrue(q.words.contains("开发"))
        XCTAssertTrue(q.words.contains("评审"))
        XCTAssertTrue(q.pairs.contains("开发评审"))
        XCTAssertFalse(q.terms.contains("什么"))
    }

    func testTermCountIsBounded() {
        let long = String(repeating: "预算 人员 风险 上线 计划 灰度 回滚 监控 告警 值班 复盘 周报 月报 季度 ", count: 3)
        let q = KeywordQuery(long)
        XCTAssertLessThanOrEqual(q.words.count, KeywordQuery.maxWords)
        XCTAssertLessThanOrEqual(q.pairs.count, KeywordQuery.maxPairs)
    }

    func testQuotesAndOperatorsNeverReachTerms() {
        let q = KeywordQuery(#""预算" OR NEAR(a b) * ^col: -- '); drop table chunks; 100%_x"#)
        for t in q.terms {
            XCTAssertFalse(t.contains("\"") || t.contains("'") || t.contains("(") || t.contains("*")
                           || t.contains(":") || t.contains(";") || t.contains("%"), t)
        }
        XCTAssertEqual(KeywordQuery.ftsMatchExpression(["a\"b", "c"]), #""a""b" OR "c""#)
        XCTAssertEqual(KeywordQuery.likePattern(#"10%_\"#), #"%10\%\_\\%"#)
    }

    // MARK: Search

    func testNaturalLanguageChineseQueryMatchesWithoutExactPhrase() throws {
        // The old phrase match found nothing here: the sentence never appears verbatim.
        XCTAssertEqual(try ids("发信的域名验证需要商家配置吗").first, "mail")
        XCTAssertEqual(try ids("欧洲用户数据驻留方案").first, "eu")
    }

    func testEnglishQuery() throws {
        XCTAssertEqual(try ids("what is the rollback plan when DNS fails").first, "mail")
    }

    func testMixedQueryAndDocuments() throws {
        XCTAssertEqual(try ids("landing page Notification 模板").first, "doc1")
        XCTAssertEqual(try ids("SPF DKIM 商家").first, "mail")
    }

    func testShortTermsUseLikeFallback() throws {
        // "AI", "OS", "C1", "封网" are shorter than a trigram; only the LIKE leg can find them.
        XCTAssertEqual(try ids("AI").first, "weekly")
        XCTAssertEqual(try ids("OS 迁移").first, "weekly")
        XCTAssertEqual(try ids("C1").first, "eu")
        XCTAssertEqual(try ids("封网").first, "weekly")
        XCTAssertEqual(try index.keywordSearch("C2", k: 5).first?.text.contains("C2"), true)
    }

    func testRankingPrefersChunksMatchingMoreAndRarerTerms() throws {
        let hits = try index.keywordSearch("方案 C1 C2", k: 5)
        XCTAssertEqual(hits.first?.recordingId, "eu")
        XCTAssertEqual(hits.first?.start, 10, "the chunk with all three terms ranks first")
        XCTAssertTrue(zip(hits, hits.dropFirst()).allSatisfy { $0.score >= $1.score })
    }

    func testTitleMatchesCount() throws {
        XCTAssertEqual(try ids("Platform Weekly 进度").first, "weekly")
        var off = Index.KeywordTuning(); off.titleWeight = 0
        XCTAssertTrue(try ids("Platform Weekly", tuning: off).isEmpty, "only the title has these words")
    }

    func testSpecialCharactersAreSafe() throws {
        for q in [#""预算""#, "NEAR(封网 黑五)", "封网*", "col:封网", "') or 1=1 --", "%", "_", "\\", "\"\"\"", ""] {
            XCTAssertNoThrow(try index.keywordSearch(q, k: 5), q)
        }
        // A LIKE wildcard in the query is literal: "%" alone is not a term, "100%" matches only 100%.
        XCTAssertTrue(try ids("%").isEmpty)
        let hits = try index.keywordSearch("100%", k: 5)
        XCTAssertEqual(hits.first?.recordingId, "weekly")
        XCTAssertTrue(hits.allSatisfy { $0.text.contains("100") })
        XCTAssertEqual(index.counts().chunks, 9, "nothing was dropped")
    }

    func testFilters() throws {
        // Speaker
        XCTAssertEqual(try ids("方案 欧洲", Index.Filters(speakers: ["Bob"])), ["eu"])
        XCTAssertEqual(try index.keywordSearch("方案 欧洲 数据", k: 5, filters: .init(speakers: ["Bob"]))
            .allSatisfy { $0.personId == "Bob" }, true)
        XCTAssertTrue(try ids("SPF DKIM", Index.Filters(speakers: ["Bob"])).isEmpty)
        // Date range
        XCTAssertEqual(Set(try ids("封网 域名", Index.Filters(dateRange: ("2026-11-09", "2026-11-15")))), ["weekly"])
        XCTAssertEqual(Set(try ids("封网 域名", Index.Filters(dateRange: ("2026-07-01", "2026-07-08")))), ["mail"])
        // Source kind
        XCTAssertEqual(Set(try ids("Notification landing 迁移", Index.Filters(sourceKind: "document"))), ["doc1"])
        XCTAssertFalse(try ids("Notification landing 迁移", Index.Filters(sourceKind: "recording")).contains("doc1"))
        // Recording / document id, and recording + linked documents
        XCTAssertEqual(Set(try ids("方案 域名 封网", Index.Filters(recordingId: "mail"))), ["mail"])
        XCTAssertEqual(Set(try ids("Notification 方案", Index.Filters(docId: "doc1"))), ["doc1"])
        XCTAssertEqual(Set(try ids("Notification 方案", Index.Filters(recordingId: "eu", linkedDocIds: ["doc1"]))),
                       ["eu", "doc1"])
        // Title-only matches still respect filters.
        XCTAssertTrue(try ids("Platform Weekly", Index.Filters(dateRange: ("2026-07-01", "2026-07-31"))).isEmpty)
    }

    func testPipelineKeywordOnlySearch() async throws {
        let pipeline = IndexPipeline(config: Self.config(embeddingKey: ""))
        let hits = try await pipeline.search(query: "黑五之前要封网吗", indexPath: dir.appendingPathComponent("index.sqlite"),
                                             topK: 2, rerank: false,
                                             filters: .init(dateRange: ("2026-11-01", "2026-11-30")))
        XCTAssertEqual(hits.first?.recordingId, "weekly")
        XCTAssertLessThanOrEqual(hits.count, 2)
        XCTAssertGreaterThan(IndexPipeline.keywordRerankCandidates, IndexPipeline.hybridRerankCandidates)
    }

    /// The embedding service is unreachable: the search still answers from keywords and reports the failure.
    func testPipelineFallsBackToKeywordsWhenEmbeddingFails() async throws {
        let path = dir.appendingPathComponent("vec.sqlite")
        let idx = try Index(path: path, dim: 4)
        try idx.upsertRecording(id: "r", title: "周会", recordedAt: "2026-11-10T10:00:00+08:00", durationSec: 60, source: "meeting", language: "zh")
        try idx.insertChunk(recordingId: "r", idx: 0, text: "黑五之前要封网", context: nil, start: 0, end: 5,
                            personId: nil, recordingDate: "2026-11-10", embedding: [1, 0, 0, 0])
        var failures = 0
        let hits = try await IndexPipeline(config: Self.config(embeddingKey: "test"))
            .search(query: "封网", indexPath: path, topK: 3, onVectorFailure: { _ in failures += 1 })
        XCTAssertEqual(hits.map(\.recordingId), ["r"])
        XCTAssertEqual(failures, 1)
    }

    /// Every address is a closed local port: nothing leaves the machine.
    private static func config(embeddingKey: String) -> Config {
        let dead = "http://127.0.0.1:9/v1"
        return Config(embeddingBaseURL: dead, embeddingKey: embeddingKey, embeddingModel: "m", embeddingDim: 4,
                      chatBaseURL: dead, chatKey: "", chatModel: "m", rerankModel: "m", contextModel: "m", answerModel: "m",
                      summaryModel: "m", transcribeModel: "m", transcribeOnline: false, transcribeBaseURL: dead, transcribeKey: "",
                      correctModel: "m", transcribeCorrect: false, transcribeBackend: "whisper", mossSubmitURL: "", mossResultURL: "",
                      mossKey: "", speakerModel: nil, vaultPath: nil, vaultAutoPush: false)
    }
}

/// The text shown for a content match in the library search.
final class KeywordSnippetTests: XCTestCase {
    func testSnippetIsCutAroundTheFirstMatch() throws {
        let text = String(repeating: "前", count: 40) + "数据驻留在欧洲" + String(repeating: "后", count: 200)
        let s = try XCTUnwrap(KeywordQuery.snippet(text, terms: ["数据驻留"]))
        XCTAssertTrue(s.hasPrefix("…前") && s.hasSuffix("后…") && s.contains("数据驻留在欧洲"), s)
        XCTAssertEqual(KeywordQuery.snippet("很短\n一句", terms: ["一句"]), "很短 一句")
        XCTAssertNil(KeywordQuery.snippet("别的内容", terms: ["数据驻留"]))
        XCTAssertNil(KeywordQuery.snippet("", terms: ["x"]))
    }

    func testSearchBoxNeedsEveryWordSomewhereInTheRecording() {
        let words = KeywordQuery("数据驻留 欧洲").words
        let hits = KeywordQuery.groupMatches([
            ("onlyOne", "欧洲客户"), ("spread", "欧洲客户"), ("titleOnly", "别的内容"),
            ("spread", "数据流，驻留在本地"), ("onlyOne", "还是欧洲"), ("same", "欧洲的数据要驻留"),
        ], words: words)
        XCTAssertEqual(hits.map(\.index), [3, 5], "one entry per recording, shown by the chunk with the most words")
        XCTAssertEqual(hits.first?.snippet, "数据流，驻留在本地")
        XCTAssertTrue(KeywordQuery.groupMatches([("a", "任何内容")], words: []).isEmpty)
    }

    func testShortLatinTermsMatchWholeWordsOnly() {
        XCTAssertNil(KeywordQuery.snippet("a museum of neurons", terms: ["eu"]))
        XCTAssertNotNil(KeywordQuery.snippet("迁到EU区", terms: ["eu"]))
        let text = "EU region, eu"
        XCTAssertEqual(KeywordQuery.matchRanges(in: text, terms: ["region", "eu"]).map { String(text[$0]) }, ["EU", "region", "eu"])
    }
}
