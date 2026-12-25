import Foundation

/// 「补充说明」：用户在会议旁边写的文本，存在录音目录的 `note.md`（事实源，随 vault 一起版本化）。
/// 摘要把它当背景；agent 经 MCP 读取会议时原样拿到。空文本 = 没有这个文件。
public enum RecordingNote {
    public static let fileName = "note.md"

    public static func load(dir: URL) -> String {
        (try? String(contentsOf: dir.appendingPathComponent(fileName), encoding: .utf8)) ?? ""
    }

    public static func exists(dir: URL) -> Bool {
        !load(dir: dir).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Blank text removes the file. Throws when the recording folder is gone: a note must not recreate it.
    public static func save(_ text: String, dir: URL) throws {
        let url = dir.appendingPathComponent(fileName)
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        } else {
            try text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// 合并录音时把各场的说明按顺序拼起来，每段带上原标题；都没有则为空串。
    public static func merged(_ notes: [(title: String, text: String)]) -> String {
        notes.map { ($0.title, $0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }
            .filter { !$0.1.isEmpty }
            .map { "【\($0.0)】\n\($0.1)" }
            .joined(separator: "\n\n")
    }
}

/// 给摘要提示词用的说明块；没有说明时为空串。
public func buildNoteBlock(_ note: String) -> String {
    let t = note.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !t.isEmpty else { return "" }
    return "## 补充说明（用户自己写的背景，和转录冲突时以这里为准）\n\(t)\n"
}
