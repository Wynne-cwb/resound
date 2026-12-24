import Foundation
import NaturalLanguage

/// A natural-language search query turned into keyword terms for `Index.keywordSearch`.
///
/// - Latin / digit runs are kept whole (`DKIM`, `C1`, `v2`, `kick-off`, `2026`) and lowercased.
/// - CJK runs go through `NLTokenizer(unit: .word)`. The tokenizer splits words it does not know
///   (names, slang: 海钊, 封网, 黑五) into single characters, so consecutive single characters are
///   glued back into one term; single characters left on their own are dropped as too ambiguous.
/// - Stopwords (function words, question words, relative time words that the date filter covers)
///   and punctuation are dropped; they also break runs, so they never glue into a term.
/// - Adjacent CJK words additionally form a pair term (域名 + 验证 → 域名验证). Pair terms reward
///   chunks that use the same compound, and are usually ≥ 3 characters so the trigram index serves them.
///
/// Terms only ever reach SQLite as bound parameters (quoted FTS5 phrases or escaped LIKE patterns).
public struct KeywordQuery: Equatable {
    /// Single words, in query order, deduplicated.
    public let words: [String]
    /// Adjacent CJK word pairs, deduplicated, excluding any already in `words`.
    public let pairs: [String]

    /// Every term used for matching and scoring.
    public var terms: [String] { words + pairs }

    /// Cap on terms so a pasted paragraph cannot turn into hundreds of LIKE scans.
    public static let maxWords = 12
    public static let maxPairs = 8

    public init(_ query: String) {
        var words: [String] = []
        var pairs: [String] = []
        var seen = Set<String>()
        func add(_ t: String, to list: inout [String]) {
            guard !t.isEmpty, !seen.contains(t) else { return }
            seen.insert(t); list.append(t)
        }

        for segment in Self.segments(query) {
            switch segment {
            case .latin(let s):
                let t = s.lowercased()
                if !Self.latinStopwords.contains(t) { add(t, to: &words) }
            case .cjk(let s):
                let cjkWords = Self.cjkWords(s)
                for w in cjkWords { add(w, to: &words) }
                // Pairs only between words that were adjacent in the query (no stopword between).
                for run in Self.adjacentRuns(s) where run.count > 1 {
                    for i in 0..<(run.count - 1) { add(run[i] + run[i + 1], to: &pairs) }
                }
            }
        }
        self.words = Array(words.prefix(Self.maxWords))
        self.pairs = Array(pairs.prefix(Self.maxPairs))
    }

    public var isEmpty: Bool { words.isEmpty && pairs.isEmpty }

    // MARK: Segmentation

    enum Segment { case latin(String), cjk(String) }

    /// Splits the query into Latin/digit runs and CJK runs; everything else (spaces, punctuation,
    /// quotes, FTS5 operators) is a separator and never reaches a term.
    static func segments(_ q: String) -> [Segment] {
        var out: [Segment] = []
        var latin = "", cjk = ""
        func flush() {
            if !latin.isEmpty { out.append(contentsOf: splitLatin(latin)); latin = "" }
            if !cjk.isEmpty { out.append(.cjk(cjk)); cjk = "" }
        }
        for ch in q {
            if isLatinWordChar(ch) {
                if !cjk.isEmpty { flush() }
                latin.append(ch)
            } else if isCJK(ch) {
                if !latin.isEmpty { flush() }
                cjk.append(ch)
            } else if (ch == "-" || ch == "." || ch == "_") && !latin.isEmpty {
                latin.append(ch)   // joiners inside a Latin term: kick-off, v2.1, feature_code
            } else {
                flush()
            }
        }
        flush()
        return out
    }

    /// Trims joiners at the ends (`kick-` → `kick`); a run made only of joiners yields nothing.
    private static func splitLatin(_ s: String) -> [Segment] {
        let t = s.trimmingCharacters(in: CharacterSet(charactersIn: "-._"))
        return t.isEmpty ? [] : [.latin(t)]
    }

    static func isLatinWordChar(_ ch: Character) -> Bool {
        guard let a = ch.unicodeScalars.first, ch.unicodeScalars.count == 1 else { return false }
        return (a.value < 0x80 && (CharacterSet.alphanumerics.contains(a)))
            || (a.properties.isAlphabetic && a.value >= 0xC0 && a.value < 0x2E80)   // é, ü, …
    }

    static func isCJK(_ ch: Character) -> Bool {
        guard let s = ch.unicodeScalars.first else { return false }
        switch s.value {
        case 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, 0x20000...0x2FA1F: return true
        default: return false
        }
    }

    /// NLTokenizer words of one CJK run.
    static func tokenize(_ s: String) -> [String] {
        let tok = NLTokenizer(unit: .word)
        tok.string = s
        tok.setLanguage(.simplifiedChinese)
        var out: [String] = []
        tok.enumerateTokens(in: s.startIndex..<s.endIndex) { r, _ in
            out.append(String(s[r])); return true
        }
        return out
    }

    /// Words of a CJK run after stopword removal and gluing of single characters, grouped into runs
    /// of words that were adjacent (a stopword ends a run).
    static func adjacentRuns(_ s: String) -> [[String]] {
        var runs: [[String]] = []
        var run: [String] = []
        var singles = ""
        func flushSingles() {
            // A lone single character is too ambiguous to search for; two or more glue into a word.
            if singles.count >= 2 { run.append(singles) }
            singles = ""
        }
        func endRun() {
            flushSingles()
            if !run.isEmpty { runs.append(run) }
            run = []
        }
        for w in tokenize(s) {
            if cjkStopwords.contains(w) { endRun(); continue }
            if w.count == 1 { singles.append(w); continue }
            flushSingles()
            run.append(w)
        }
        endRun()
        return runs
    }

    static func cjkWords(_ s: String) -> [String] { adjacentRuns(s).flatMap { $0 } }

    // MARK: Stopwords

    /// Function words, question words, light verbs, filler and relative-time words (dates go through
    /// the date filter, not keywords). Single-character entries also stop a stray character from being
    /// glued onto the next unknown word (要 + 封网 → 要封网). Kept short on purpose: anything content-bearing stays a term and BM25's
    /// IDF decides how much it counts.
    static let cjkStopwords: Set<String> = [
        "的", "了", "着", "过", "和", "与", "及", "或", "跟", "是", "在", "有", "没有", "吗", "呢", "吧", "啊",
        "呀", "嘛", "把", "被", "让", "给", "对", "也", "都", "就", "还", "又", "很", "不", "没", "从", "到",
        "我", "你", "他", "她", "它", "我们", "你们", "他们", "她们", "咱们", "这", "那", "哪", "谁", "其",
        "这个", "那个", "哪个", "这些", "那些", "这么", "那么", "怎么", "怎样", "怎么样", "什么", "为什么",
        "为何", "如何", "哪些", "多少", "是否", "一下", "一些", "一个", "一点", "里", "中", "上", "下",
        "之", "以", "等", "地", "得", "所", "而", "但", "但是", "如果", "因为", "所以", "然后", "可以",
        "能", "要", "想", "去", "来", "做", "用", "看", "再", "才", "先", "会议", "讨论", "提到", "提及", "说", "聊", "聊过", "说过", "问", "请问", "帮", "帮我",
        "上周", "本周", "这周", "下周", "上个月", "这个月", "本月", "下个月", "昨天", "今天", "明天", "前天",
        "最近", "之前", "以前", "目前", "当前",
    ]

    static let latinStopwords: Set<String> = [
        "a", "an", "the", "of", "to", "in", "on", "at", "for", "and", "or", "is", "are", "was", "were",
        "be", "by", "with", "about", "what", "how", "why", "when", "where", "who", "which", "did", "do",
        "does", "we", "i", "you", "it", "this", "that", "these", "those", "s",
    ]
}

// MARK: - SQLite helpers for keyword terms

extension KeywordQuery {
    /// FTS5 MATCH expression OR-ing the given terms, each as a quoted phrase (embedded `"` doubled,
    /// so nothing in a term can act as an FTS5 operator). Bind it as a parameter.
    static func ftsMatchExpression(_ terms: [String]) -> String {
        terms.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            .joined(separator: " OR ")
    }

    /// `%term%` LIKE pattern with `\`, `%`, `_` escaped (use with `ESCAPE '\'`). Bind it as a parameter.
    static func likePattern(_ term: String) -> String {
        var s = ""
        for ch in term {
            if ch == "\\" || ch == "%" || ch == "_" { s.append("\\") }
            s.append(ch)
        }
        return "%" + s + "%"
    }
}

// MARK: - Showing a match

extension KeywordQuery {
    /// Search box results from ranked chunks: groups (recordings) whose chunks together contain every word, in rank
    /// order, each shown by the chunk with the most words (the best ranked one on a tie). Matching one word of
    /// several, or only the title, is not enough. Returns the chunk's position and the text to show.
    public static func groupMatches(_ chunks: [(group: String, text: String)], words: [String]) -> [(index: Int, snippet: String)] {
        guard !words.isEmpty else { return [] }
        var found: [String: Set<String>] = [:]
        var best: [String: (index: Int, count: Int)] = [:]
        var order: [String] = []
        for (i, c) in chunks.enumerated() {
            let here = words.filter { !matchRanges(in: c.text, terms: [$0]).isEmpty }
            guard !here.isEmpty else { continue }
            if best[c.group] == nil { order.append(c.group) }
            found[c.group, default: []].formUnion(here)
            if here.count > best[c.group]?.count ?? 0 { best[c.group] = (i, here.count) }
        }
        return order.compactMap { g in
            guard found[g]?.count == Set(words).count, let i = best[g]?.index,
                  let s = snippet(chunks[i].text, terms: words) else { return nil }
            return (i, s)
        }
    }

    /// The part of `text` around the first matching term (one line), or nil when no term is in it.
    /// Short Latin terms count only as whole words, as in the ranking.
    public static func snippet(_ text: String, terms: [String], before: Int = 18, length: Int = 90) -> String? {
        let flat = text.split(whereSeparator: \.isNewline).joined(separator: " ")
        guard let first = matchRanges(in: flat, terms: terms).first else { return nil }
        let start = flat.index(first.lowerBound, offsetBy: -before, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(start, offsetBy: length, limitedBy: flat.endIndex) ?? flat.endIndex
        return (start > flat.startIndex ? "…" : "") + flat[start..<end] + (end < flat.endIndex ? "…" : "")
    }

    /// Where the terms occur in `text`, in order, without overlaps.
    public static func matchRanges(in text: String, terms: [String]) -> [Range<String.Index>] {
        func isWordChar(_ c: Character) -> Bool { c.isASCII && (c.isLetter || c.isNumber) }
        var found: [Range<String.Index>] = []
        for t in terms where !t.isEmpty {
            let wholeWord = t.count < 3 && t.allSatisfy { $0.isASCII }
            var from = text.startIndex
            while let r = text.range(of: t, options: .caseInsensitive, range: from..<text.endIndex) {
                from = r.upperBound
                if wholeWord {
                    if r.lowerBound > text.startIndex, isWordChar(text[text.index(before: r.lowerBound)]) { continue }
                    if r.upperBound < text.endIndex, isWordChar(text[r.upperBound]) { continue }
                }
                found.append(r)
            }
        }
        var out: [Range<String.Index>] = []
        for r in found.sorted(by: { ($0.lowerBound, $1.upperBound) < ($1.lowerBound, $0.upperBound) })
        where out.last.map({ $0.upperBound <= r.lowerBound }) ?? true { out.append(r) }
        return out
    }
}
