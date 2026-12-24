import Foundation

/// 用户词表，来自 vault/glossary.txt（+ CLI --hint）。
///
/// glossary.txt 格式（一行一条，# 注释）：
///   Resound = Resount              # 规范词 = 变体（转录后把变体替换成规范词）
///   Qwen3 = 昆3, 坤3               # 多个变体用逗号分隔
///   sherpa-onnx                    # 只做偏置、不纠正
///
/// 两层作用：
///   - terms（所有规范词 + hints）→ 转录前注入 promptTokens 做偏置（预防）
///   - corrections（变体→规范词）→ 转录后确定性替换（兜底）
public struct Glossary {
    public let terms: [String]
    public let corrections: [(canonical: String, variant: String)]

    public static func load(vaultRoot: URL, extraHints: [String] = []) -> Glossary {
        var terms: [String] = []
        var corr: [(String, String)] = []

        let f = vaultRoot.appendingPathComponent("glossary.txt")
        if let s = try? String(contentsOf: f, encoding: .utf8) {
            for raw in s.split(whereSeparator: \.isNewline) {
                let line = raw.trimmingCharacters(in: .whitespaces)
                if line.isEmpty || line.hasPrefix("#") { continue }
                if let eq = line.firstIndex(of: "=") {
                    let canonical = line[..<eq].trimmingCharacters(in: .whitespaces)
                    let variants = line[line.index(after: eq)...]
                        .split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces) }
                        .filter { !$0.isEmpty }
                    if !canonical.isEmpty {
                        terms.append(canonical)
                        for v in variants { corr.append((canonical, v)) }
                    }
                } else {
                    terms.append(line)
                }
            }
        }
        terms.append(contentsOf: extraHints)   // hints 只做偏置

        // 变体按长度降序，避免短变体先替换破坏长变体
        corr.sort { $0.1.count > $1.1.count }
        return Glossary(terms: terms, corrections: corr)
    }

    public var promptString: String? {
        terms.isEmpty ? nil : terms.joined(separator: ", ")
    }

    /// 只替换完整的英文单词：变体以英文字母或数字开头（结尾）时，前面（后面）不能紧挨着英文字母或数字。
    /// 否则「org = O」会把 OS 变成 orgS、CONDITION 变成 CorgNDITIorgN。中文不分词，仍按子串替换。
    static func replace(_ variant: String, with canonical: String, in text: String) -> (text: String, count: Int) {
        func isWordChar(_ c: Character?) -> Bool { c.map { $0.isASCII && ($0.isLetter || $0.isNumber) } ?? false }
        let pattern = (isWordChar(variant.first) ? "(?<![A-Za-z0-9])" : "")
            + NSRegularExpression.escapedPattern(for: variant)
            + (isWordChar(variant.last) ? "(?![A-Za-z0-9])" : "")
        guard !variant.isEmpty, let re = try? NSRegularExpression(pattern: pattern) else { return (text, 0) }
        let range = NSRange(text.startIndex..., in: text)
        let n = re.numberOfMatches(in: text, range: range)
        guard n > 0 else { return (text, 0) }
        return (re.stringByReplacingMatches(in: text, range: range,
                                            withTemplate: NSRegularExpression.escapedTemplate(for: canonical)), n)
    }

    /// 别名纠正：把转录里的变体替换成规范词，返回纠正后 Transcript 和替换处数（仅按段文本计）。
    public func apply(to transcript: Transcript) -> (transcript: Transcript, replacements: Int) {
        guard !corrections.isEmpty else { return (transcript, 0) }

        var count = 0
        func fix(_ s: String, counting: Bool) -> String {
            var out = s
            for (canonical, variant) in corrections where out.contains(variant) {
                let r = Self.replace(variant, with: canonical, in: out)
                if counting { count += r.count }
                out = r.text
            }
            return out
        }

        let segs = transcript.segments.map { seg in
            Transcript.Segment(
                id: seg.id,
                start: seg.start,
                end: seg.end,
                text: fix(seg.text, counting: true),
                words: seg.words.map {
                    Transcript.Word(w: fix($0.w, counting: false), start: $0.start, end: $0.end)
                },
                track: seg.track
            )
        }
        return (Transcript(language: transcript.language, segments: segs), count)
    }
}
