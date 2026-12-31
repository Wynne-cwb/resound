import Foundation
import MCP

/// 模块 B：把 Resound 会议知识库作为 MCP 服务器（stdio）暴露给 coding agent（Claude Code / Codex）。
/// 只读共享 index.sqlite + vault；被 agent 作为子进程拉起，GUI 开不开都不影响、零 IPC。
/// 暴露**检索原语**（非高层 ask 黑盒）：search_meetings / get_recording / list_recordings。
///
/// 工具逻辑放在可独立调用的方法上（`searchMeetings`/`getRecording`/…），CallTool handler 与
/// `mcp-selftest` 都走它们——后者免起真实传输即可无头验证。
public struct MCPServerRunner: Sendable {
    let config: Config
    let indexPath: URL

    public init(config: Config, indexPath: URL) {
        self.config = config
        self.indexPath = indexPath
    }

    // MARK: 启动（stdio）

    public func run() async throws {
        let server = Server(
            name: "resound",
            version: "0.1.0",
            instructions: """
            Resound 是用户的个人会议知识库（录音转录、日历日程、用户写的补充说明）。\
            先用 search_meetings 找相关片段，再用 get_recording 取全文。\
            list_recordings 可浏览全部会议。
            """,
            capabilities: .init(tools: .init(listChanged: false)))

        await server.withMethodHandler(ListTools.self) { _ in
            ListTools.Result(tools: MCPServerRunner.toolList)
        }
        let activity = CallActivity()
        let watch = ExecutableWatch()
        await server.withMethodHandler(CallTool.self) { params in
            await activity.begin()
            let result: CallTool.Result
            do {
                // Before anything reads the vault: see ExecutableWatch for what a single read would break.
                if watch?.isGone == true { throw MCPServerError.appUpdated }
                let json = try await self.dispatch(name: params.name, args: params.arguments)
                result = CallTool.Result(content: [.text(json)], isError: false)
            } catch {
                result = CallTool.Result(content: [.text("错误：\(error)")], isError: true)
            }
            await activity.end()
            return result
        }

        let transport = StdioTransport()
        try await server.start(transport: transport)
        if let watch {
            Task.detached { await Self.exitWhenReplaced(watch, activity: activity) }
        }
        await server.waitUntilCompleted()
    }

    /// Ends this process once the app was updated and no call is running; the client starts the new version.
    private static func exitWhenReplaced(_ watch: ExecutableWatch, activity: CallActivity) async {
        while true {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard watch.wasReplaced, await activity.isIdle(for: 2) else { continue }
            // stderr only: stdout carries the protocol.
            FileHandle.standardError.write(Data("Resound was updated; this MCP server exits so that the new version can start.\n".utf8))
            exit(0)
        }
    }

    /// 无头自检（`resound mcp selftest` 用）：列工具 + 跑 list/search + 打印安装命令，返回可读报告。
    /// 不起真实传输，直接调工具逻辑——验证检索/取文/内容策略全链路。
    public func runSelftest(query: String) async -> String {
        var out = "== 已注册工具 ==\n"
        for t in Self.toolList { out += "· \(t.name) — \(t.description)\n" }
        out += "\n== list_recordings (limit 5) ==\n"
        out += (try? listRecordingsTool(["limit": 5])) ?? "(失败)"
        out += "\n\n== search_meetings(\"\(query)\") ==\n"
        do { out += try await searchMeetings(["query": .string(query), "top_k": 5]) }
        catch { out += "(失败：\(error))" }
        out += "\n\n== 安装命令（手动兜底）==\n"
        let path = MCPInstall.resoundExecutablePath()
        for k in MCPClientKind.allCases {
            out += "· \(k.displayName)\(MCPInstall.isClientDetected(k) ? "（已检测到）" : "（未检测到）"): "
                + "\(MCPInstall.installCommand(k, resoundPath: path))\n"
        }
        return out
    }

    func dispatch(name: String, args: [String: Value]?) async throws -> String {
        let a = args ?? [:]
        switch name {
        case "search_meetings":  return try await searchMeetings(a)
        case "get_recording":    return try await getRecording(a)
        case "list_recordings":  return try listRecordingsTool(a)
        default: throw MCPServerError.unknownTool(name)
        }
    }

    // MARK: 工具定义（snake_case；swift-sdk 要求）

    static let toolList: [Tool] = [
        Tool(name: "search_meetings",
             description: "在所有会议录音里做混合检索，返回最相关的片段及出处。has_note=true 的会议有用户写的补充说明。先用它定位，再用 get_recording 取全文。",
             inputSchema: [
                "type": "object",
                "properties": [
                    "query": ["type": "string", "description": "检索词或自然语言问题"],
                    "speaker": ["type": "string", "description": "可选：按说话人 person_id 过滤"],
                    "date_from": ["type": "string", "description": "可选：录音日期下界 yyyy-MM-dd"],
                    "date_to": ["type": "string", "description": "可选：录音日期上界 yyyy-MM-dd"],
                    "attendee": ["type": "string", "description": "可选：只看这位参会人（日程参会人名字/邮箱子串，不区分大小写）参加的会议录音"],
                    "top_k": ["type": "integer", "description": "返回条数（默认 8）"],
                ],
                "required": ["query"],
             ]),
        Tool(name: "get_recording",
             description: "按 id 取一场录音的全文（摘要 / 逐句转录 / 两者）；关联了日历日程的，开头附会议信息（组织者、参会人、议程描述、链接）；用户写过补充说明的，也一并附上。id 来自 search_meetings 或 list_recordings。",
             inputSchema: [
                "type": "object",
                "properties": [
                    "id": ["type": "string", "description": "录音 id"],
                    "include": ["type": "string", "description": "返回哪部分（默认 both）", "enum": ["transcript", "summary", "both"]],
                    "include_emails": ["type": "boolean", "description": "会议信息里是否附参会人邮箱（默认 false）"],
                ],
                "required": ["id"],
             ]),
        Tool(name: "list_recordings",
             description: "列出全部会议录音（最新在前），可选按日期范围 / 参会人过滤。关联了日历日程的附 meeting（日程标题、系列、参会人）。用于浏览与拿 id。",
             inputSchema: [
                "type": "object",
                "properties": [
                    "date_from": ["type": "string", "description": "可选 yyyy-MM-dd"],
                    "date_to": ["type": "string", "description": "可选 yyyy-MM-dd"],
                    "limit": ["type": "integer", "description": "最多返回条数（默认 50）"],
                    "attendee": ["type": "string", "description": "可选：只列这位参会人（名字/邮箱子串，不区分大小写）参加的会议"],
                    "include_emails": ["type": "boolean", "description": "meeting.attendees 是否带邮箱（默认 false，只给名字）"],
                ],
             ]),
    ]

    // MARK: 工具实现

    func searchMeetings(_ args: [String: Value]) async throws -> String {
        guard let query = args["query"]?.stringValue, !query.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw MCPServerError.badArgs("query 必填")
        }
        // No vault configured is fine here (the index alone can answer); an unreadable one is not:
        // calendar data and notes would silently be missing, and the attendee filter would drop everything.
        if config.vaultPath?.isEmpty == false { _ = try vaultURL() }
        let topK = args["top_k"]?.intValue ?? 8
        var filters = Index.Filters()
        if let sp = args["speaker"]?.stringValue, !sp.isEmpty { filters.speakers = [sp] }
        filters.sourceKind = "recording"   // documents were removed as a feature; old ones stay in the index untouched
        let from = args["date_from"]?.stringValue
        let to = args["date_to"]?.stringValue
        if from != nil || to != nil {
            filters.dateRange = (from: from ?? "0000-01-01", to: to ?? "9999-12-31")
        }

        let attendee = args["attendee"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
        let calendars = recordingCalendars()
        var hits = try await IndexPipeline(config: config).search(
            query: query, indexPath: indexPath, topK: attendee == nil ? topK : topK * 4, rerank: true, filters: filters)
        if let attendee {
            // Calendar data lives in the vault, not the index: over-fetch, then keep this person's meetings.
            hits = Array(hits.filter { Self.attended(calendars[$0.recordingId], attendee) }.prefix(topK))
        }

        // 录音命中补标题（一次批量查）。
        let recIds = Array(Set(hits.map { $0.recordingId }))
        var titleById: [String: String] = [:]
        if !recIds.isEmpty {
            let index = try Index(path: indexPath, dim: config.embeddingDim)
            for r in index.recordings(ids: recIds) { titleById[r.id] = r.title }
        }
        let noted = recordingsWithNotes(recIds)

        let results: [[String: Any]] = hits.map { h in
            var o: [String: Any] = [
                "id": h.recordingId,
                "title": titleById[h.recordingId] ?? h.recordingId,
                "time": "\(fmtTime(h.start))-\(fmtTime(h.end))",
                "snippet": h.text,
            ]
            if let d = h.recordingDate { o["date"] = d }
            if let p = h.personId { o["speaker"] = p }
            if let c = calendars[h.recordingId] { o["meeting_title"] = c.event.title }
            if noted.contains(h.recordingId) { o["has_note"] = true }
            return o
        }
        return jsonString(["count": results.count, "results": results])
    }

    func getRecording(_ args: [String: Value]) async throws -> String {
        guard let id = args["id"]?.stringValue else { throw MCPServerError.badArgs("id 必填") }
        let include = args["include"]?.stringValue ?? "both"
        let vault = try vaultURL()
        guard let rec = listRecordings(vaultRoot: vault).first(where: { $0.id == id }) else {
            throw MCPServerError.notFound("录音 \(id)")
        }
        var parts: [String] = ["# \(rec.title)", "日期：\(String(rec.recordedAt.prefix(10)))  时长：\(rec.durationSec)s"]
        if let cal = CalendarLinker.load(dir: rec.dir) {
            parts.append(Self.renderMeeting(cal, emails: args["include_emails"]?.boolValue ?? false))
        }
        let note = RecordingNote.load(dir: rec.dir).trimmingCharacters(in: .whitespacesAndNewlines)
        if !note.isEmpty { parts.append("## 补充说明（用户自己写的）\n\n\(note)") }
        if include != "transcript" {
            if let s = try? String(contentsOf: rec.dir.appendingPathComponent("summary.md"), encoding: .utf8),
               !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                parts.append("## 摘要\n\n\(s)")
            }
        }
        if include != "summary" {
            if let t = loadTranscript(rec.transcriptURL) {
                let body = Self.renderTranscript(t, diarization: loadDiarization(rec.dir) ?? [])
                parts.append("## 逐句转录\n\n\(body)")
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// 逐句转录：`[时间] 说话人：文本`；还没识别说话人的录音只有时间和文本。
    static func renderTranscript(_ t: Transcript, diarization: [SpeakerSeg]) -> String {
        let segs = t.segments.map { seg -> SpeakerSeg in
            let mid = (seg.start + seg.end) / 2
            let hit = diarization.first { $0.start <= mid && mid <= $0.end }
                ?? diarization.min { abs(($0.start + $0.end) / 2 - mid) < abs(($1.start + $1.end) / 2 - mid) }
            return SpeakerSeg(start: seg.start, end: seg.end, speaker: hit?.speaker ?? "?")
        }
        // Same smoothing as the app's transcript, so an agent and the user see the same names.
        let names = diarization.isEmpty ? segs : smoothSpeakerSegs(segs)
        return zip(t.segments, names).map { seg, n in
            "[\(fmtTime(seg.start))] \(n.speaker == "?" ? "" : n.speaker + "：")\(seg.text)"
        }.joined(separator: "\n")
    }

    func listRecordingsTool(_ args: [String: Value]) throws -> String {
        let vault = try vaultURL()
        let limit = args["limit"]?.intValue ?? 50
        let from = args["date_from"]?.stringValue
        let to = args["date_to"]?.stringValue
        var recs = listRecordings(vaultRoot: vault).reversed().map { $0 }   // 最新在前
        if from != nil || to != nil {
            let lo = from ?? "0000-01-01", hi = to ?? "9999-12-31"
            recs = recs.filter { let d = String($0.recordedAt.prefix(10)); return d >= lo && d <= hi }
        }
        let emails = args["include_emails"]?.boolValue ?? false
        var rows: [(RecordingSummary, CalendarRecord?)] = recs.map { ($0, CalendarLinker.load(dir: $0.dir)) }
        if let who = args["attendee"]?.stringValue, !who.isEmpty {
            rows = rows.filter { Self.attended($0.1, who) }
        }
        let out: [[String: Any]] = rows.prefix(limit).map { rec, cal in
            var o: [String: Any] = ["id": rec.id, "title": rec.title, "date": String(rec.recordedAt.prefix(10)),
                                    "duration_sec": rec.durationSec]
            if let cal { o["meeting"] = Self.meetingJSON(cal, emails: emails) }
            if RecordingNote.exists(dir: rec.dir) { o["has_note"] = true }
            return o
        }
        return jsonString(["count": out.count, "recordings": out])
    }

    // MARK: helpers

    /// 录音 id → calendar.json（只读 vault；没设 vault 时为空，检索照常）。
    private func recordingCalendars() -> [String: CalendarRecord] {
        guard let vault = try? vaultURL() else { return [:] }
        var out: [String: CalendarRecord] = [:]
        for r in listRecordings(vaultRoot: vault) { if let c = CalendarLinker.load(dir: r.dir) { out[r.id] = c } }
        return out
    }

    private func recordingsWithNotes(_ ids: [String]) -> Set<String> {
        guard !ids.isEmpty, let vault = try? vaultURL() else { return [] }
        return Set(listRecordings(vaultRoot: vault).filter { ids.contains($0.id) && RecordingNote.exists(dir: $0.dir) }.map(\.id))
    }

    static func attended(_ cal: CalendarRecord?, _ who: String) -> Bool {
        guard let cal else { return false }
        let q = who.lowercased()
        return (cal.event.attendees + [cal.event.organizer].compactMap { $0 })
            .contains { $0.name.lowercased().contains(q) || $0.email.lowercased().contains(q) }
    }

    static func meetingJSON(_ cal: CalendarRecord, emails: Bool) -> [String: Any] {
        var o: [String: Any] = [
            "title": cal.event.title, "start": iso8601(cal.event.start), "end": iso8601(cal.event.end),
            "match": cal.match,
            "attendees": cal.event.attendees.map { p -> Any in emails ? ["name": p.name, "email": p.email] : p.name },
        ]
        if let s = cal.event.seriesId { o["series_id"] = s }
        return o
    }

    static func renderMeeting(_ cal: CalendarRecord, emails: Bool) -> String {
        let e = cal.event
        let hf = DateFormatter(); hf.dateFormat = "yyyy-MM-dd HH:mm"
        let tf = DateFormatter(); tf.dateFormat = "HH:mm"
        func who(_ p: CalendarEvent.Person) -> String {
            let n = p.name.isEmpty ? p.email : p.name
            return emails && !p.email.isEmpty && !p.name.isEmpty ? "\(n) <\(p.email)>" : n
        }
        var lines = ["## 会议信息", "日程：\(e.title)（\(hf.string(from: e.start))–\(tf.string(from: e.end))\(e.seriesId != nil ? "，重复会议" : "")）"]
        if let o = e.organizer { lines.append("组织者：\(who(o))") }
        if !e.attendees.isEmpty { lines.append("参会人（\(e.attendees.count)）：" + e.attendees.map(who).joined(separator: "、")) }
        if !e.links.isEmpty { lines.append("日程链接：\n" + e.links.map { "- \($0)" }.joined(separator: "\n")) }
        if !e.description.isEmpty { lines.append("日程描述：\n\(e.description)") }
        return lines.joined(separator: "\n")
    }

    private func vaultURL() throws -> URL {
        guard let v = config.vaultPath, !v.isEmpty else { throw MCPServerError.noVault }
        let vault = URL(fileURLWithPath: v)
        try Self.checkReadable(vault)
        return vault
    }

    /// Listing a folder without permission looks the same as an empty one, so check it explicitly.
    /// A readable vault that has no recordings yet is fine.
    static func checkReadable(_ vault: URL) throws {
        let fm = FileManager.default
        do {
            let names = try fm.contentsOfDirectory(atPath: vault.path)
            if names.contains("recordings") {
                _ = try fm.contentsOfDirectory(atPath: vault.appendingPathComponent("recordings").path)
            }
        } catch {
            throw MCPServerError.vaultUnreadable(vault.path, (error as NSError).localizedDescription)
        }
    }
}

public enum MCPServerError: Error, CustomStringConvertible {
    case unknownTool(String)
    case badArgs(String)
    case notFound(String)
    case noVault
    case vaultUnreadable(String, String)
    case appUpdated
    public var description: String {
        switch self {
        case .unknownTool(let n): return "未知工具：\(n)"
        case .badArgs(let m): return "参数错误：\(m)"
        case .notFound(let w): return "未找到：\(w)"
        case .noVault: return "未配置录音库（vault）路径"
        case .vaultUnreadable(let path, let why):
            return "读不到录音库 \(path)（\(why)）。这不代表没有录音。如果别的会话能读到，请重开当前会话"
                + "（只重新连接 MCP 不够）；否则请检查这个文件夹还在不在，以及「系统设置 › 隐私与安全性 › 文件与文件夹」里的权限"
        case .appUpdated:
            return "Resound 刚更新，这个旧的 MCP 进程马上退出，这次没有查询。请过几秒再调用一次"
        }
    }
}

func fmtTime(_ sec: Double) -> String {
    let s = Int(sec.rounded()); return String(format: "%d:%02d", s / 60, s % 60)
}

/// 把 JSON 兼容对象序列化成紧凑字符串（不转义斜杠，URL 更干净）。
func jsonString(_ obj: Any) -> String {
    guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.withoutEscapingSlashes]),
          let s = String(data: data, encoding: .utf8) else { return "{}" }
    return s
}
