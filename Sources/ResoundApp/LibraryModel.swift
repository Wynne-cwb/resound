import SwiftUI
import AVFoundation
import AppKit
import ResoundCore

/// 录音库的全部状态（数据 / 播放器 / 摘要 / 说话人 / 各类弹窗）。App 级共享，便于在全窗范围渲染模态。
@MainActor
final class LibraryModel: ObservableObject {
    weak var app: AppModel?

    enum DetailTab { case summary, transcript, ask }

    /// 「向本场提问」的一条消息（绑定当前录音；持久化见 [RecAskStore]）。
    struct RecAskMsg: Identifiable, Equatable {
        enum Phase: Equatable { case searching, thinking, answering, done, empty }
        let id: UUID
        let isUser: Bool
        var full: String
        var revealed: Int
        var phase: Phase
        var cites: [RecCite]
        let ts: Date
    }
    struct RecCite: Identifiable, Equatable {
        let id = UUID()
        let speaker: String
        let time: Double        // 片段起点秒（文档引用忽略）
        let snippet: String
        // 关联文档来源：docId 非空 = 文档引用（渲染成文档卡、点击跳 Documents），否则本录音片段。
        var docId: String? = nil
        var docTitle: String? = nil
        var isDoc: Bool { docId != nil }
    }

    /// id 用转录段自身的稳定 id（transcript.json 的 segment id），不再每次载入用新 UUID——
    /// 否则重载/识别完成后所有行身份全变 → SwiftUI 全量重建、丢滚动位置。Equatable 让 SwiftUI 能跳过未变的行。
    struct Line: Identifiable, Equatable {
        let id: Int
        let start: Double
        let end: Double
        var text: String
        var speaker: String?     // diarization 标签（真名 / 说话人N / nil）
    }
    /// 连续同一说话人的若干行合并成的段落块——名字每段只贴一次，消除视觉「散」。仅作中间结构。
    struct Block: Identifiable, Equatable {
        let speaker: String?
        let lines: [Line]
        var id: Int { lines.first?.id ?? -1 }   // 稳定 id（首行段 id）
    }
    /// 拍平后的转录行（逐句转录渲染用）：每行都是单层 LazyVStack 的直接子项，
    /// 故 `scrollTo(line.id)` 必然可寻址（块嵌套 ForEach 里行 id 不可直接定位 → 引用跳转滚不过去）；
    /// 也避免长段落里一个块塞几百行非懒加载渲染的卡顿。chip 仅在说话人切换的段首非 nil。
    struct FlatLine: Identifiable, Equatable {
        let line: Line
        let chip: String?
        var id: Int { line.id }
    }
    /// 播放头——只放高频(0.25s/次)跳变的 currentTime。单独成 ObservableObject，
    /// 让逐句转录列表（观察 LibraryModel）不会因为播放头每秒 4 次而整页重算。
    @MainActor final class Playhead: ObservableObject {
        @Published var time: Double = 0
    }
    struct SpeakerStat: Identifiable {
        var id: String { label }
        let label: String        // diarization 里的原始标签（改名时作为 oldLabel）
        let name: String         // 展示名（同 label）
        let isAnon: Bool
        let isKnown: Bool
        let lineCount: Int
        let pct: Int
        let index: Int           // 配色用
    }
    struct RenameRecState: Identifiable { let id: String; var value: String }
    struct RenameSpeakerState: Identifiable {
        let id = UUID()
        let recId: String
        let label: String
        var value: String
        var remember: Bool
        let isAnon: Bool
    }
    struct ImportItem: Identifiable {
        let id = UUID()
        let url: URL
        var name: String
        var status: Status
        var error: String? = nil        // 失败原因（供 UI 显示 + 重试前清空）
        var source: String = "import"   // "import"（用户文件，原处可重导）/ "meeting"（录音，url 是收尾后的混音）
        var title: String? = nil        // 入库标题：录音带会议名（否则重试会落回文件名 id）；导入留 nil 用 defaultTitle
        var meetCode: String? = nil     // 会议录音的 Meet 会议码：入库后精确关联日历日程（sidecar `.meet` 跨重启保留）
        /// 会议录音分轨（已与 url 混音同轴）：给了就分开转录再合并（dual-track spec）。
        var micURL: URL? = nil
        var sysURL: URL? = nil
        /// Vault id/dir this audio is bound to once its first attempt starts; retries reuse it so the
        /// same audio is ingested into one recording only (meetings also persist it as a `.ingest` sidecar).
        var plan: IngestPipeline.Plan? = nil
        /// waitingNetwork: MOSS paused because the Mac is offline; resumes on its own when the network returns.
        enum Status { case queued, transcribing, waitingNetwork, identifying, done, failed }
    }

    // data
    @Published var recordings: [RecordingSummary] = [] { didSet { recordingCount = recordings.count } }
    /// 侧栏角标用的录音数。启动时由 `prefetchCount()` 轻量后台统计先填上（不等进 Library 全量加载）；
    /// 全量加载/增删后由 recordings.didSet 同步为权威值。
    @Published private(set) var recordingCount = 0
    @Published var selectedId: String?
    @Published var lines: [Line] = [] { didSet { matchCountCache.removeAll() } }   // 内容变 → 失效查找计数缓存
    @Published var blocks: [Block] = []        // lines 按连续同人合并后的段落块（中间结构）
    @Published var flatLines: [FlatLine] = []  // 拍平后的逐句转录行（渲染用，单层 LazyVStack）
    @Published var speakers: [SpeakerStat] = []
    @Published var loadError: String?
    @Published var loadingDetail = false   // 正在后台载入该条录音详情（转录/摘要/名册）
    @Published private(set) var knownPeople: [String] = []   // 已注册声纹的人名（命名时可选）
    private var knownNames: Set<String> { Set(knownPeople) }

    // player
    @Published var isPlaying = false
    @Published var decodingAudio = false    // 首次播放正在后台解码音频（播放键转圈）
    let playhead = Playhead()                // 高频 currentTime 单独发布（见上）
    /// currentTime 代理到 playhead.time：内部代码照常读写，但**不再触发 LibraryModel 的 objectWillChange**，
    /// 因此播放时不会每秒 4 次重算整个详情页/转录列表（只有观察 playhead 的播放条会刷新）。
    var currentTime: Double { get { playhead.time } set { playhead.time = newValue } }
    @Published var activeLineID: Int?        // 当前播放头所在的转录行（仅跨行时跳变 → 转录列表很少重绘）
    @Published var duration: Double = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var scrubbing = false
    private var diarSpans: [SpeakerSeg] = []
    private var stopAt: Double?              // 试听片段时的自动停点
    @Published var samplingSpeaker: String?  // 正在试听哪个说话人

    // detail
    @Published var tab: DetailTab = .summary

    // 「向本场提问」：按 recId 分桶的对话（切录音/重启都各自保留）
    @Published var recChats: [String: [RecAskMsg]] = [:]
    @Published var recAskBusy = false
    @Published var recCiteOpen: Set<UUID> = []
    private let recStore = RecAskStore()
    private var recReveal: Timer?
    /// 当前选中录音的本场对话。
    var recMsgs: [RecAskMsg] { selectedId.flatMap { recChats[$0] } ?? [] }
    @Published var scrollToLine: Int?       // 引用跳转：详情载入后要滚动定位到的转录行（段 id）
    private var pendingCiteTime: Double?     // 引用带的时间点，等详情后台载入完再定位
    @Published var analyzingId: String?     // 正在识别说话人的录音 id（仅该条显示 loading，不影响其他）
    var analyzing: Bool { analyzingId != nil && analyzingId == selectedId }
    @Published var identifyingIds: Set<String> = [] { didSet { reportBusy() } }   // 导入后台正在识别说话人(+摘要)的录音 id（可多条排队）
    var identifyingSelected: Bool { selectedId.map { identifyingIds.contains($0) } ?? false }
    private var speakerQueue: [RecordingSummary] = []  // 后台说话人识别串行队列（避免多条同时跑 Sortformer 抢 ANE）
    private var speakerWorking = false
    @Published var namingInProgress: String?   // 正在保存/注册声纹的说话人标签
    @Published var summaryText: String? { didSet { matchCountCache.removeAll() } }
    @Published var summaryTemplateId: String?
    @Published var summarizingIds: Set<String> = [] { didSet { reportBusy() } }   // 正在生成摘要的录音 id（可并发多条，各自显示 loading）
    var summarizing: Bool { selectedId.map { summarizingIds.contains($0) } ?? false }
    @Published var chosenTemplateId: String?
    @Published var tplMenuOpen = false

    // 文件夹组织 + 录音库检索
    @Published var query = "" { didSet { if query != oldValue { searchContent() } } }   // 录音库搜索（标题 + 转录内容）
    @Published var contentHits: [ContentHit] = []    // 转录里提到搜索词的录音（每条录音取最相关的一段）
    @Published var searchingContent = false
    struct ContentHit: Identifiable { let rec: RecordingSummary; let start: Double; let snippet: String; let speaker: String?; var id: String { rec.id } }
    private var searchTask: Task<Void, Never>?
    @Published var folders: [LibraryFolder] = []
    @Published var assign: [String: String] = [:]   // recId -> folderId
    private var orgMigrations: [String]?             // library.json 里不归这里管的字段，保存时原样写回
    @Published var collapsed: Set<String> = []       // 折叠的分组 key（folderId 或 "_none"）
    @Published var folderEditor: FolderEditor?       // 新建/重命名文件夹弹窗
    @Published var confirmDeleteFolderId: String?
    struct FolderEditor: Identifiable { let id = UUID(); var folderId: String?; var name: String; var parentId: String? = nil }
    static let unfiledKey = "_none"

    // 智能推算文件夹建议（派生存储，不进 vault；采纳才写 library.json）
    @Published var folderSuggestions: [String: FolderSuggestionRecord] = [:]
    @Published var recomputingFolder: Set<String> = []
    private static let folderStore = SuggestionStore<FolderSuggestionRecord>(fileName: "folder-suggestions.json")

    // 查找/替换（修正识别错误）
    @Published var findOpen = false
    @Published var findQuery = ""
    @Published var replaceText = ""
    @Published var reindexing = false { didSet { reportBusy() } }              // 转录改完后，正在把更正同步进检索索引
    private var reindexTask: Task<Void, Never>?

    // 文件夹：移动菜单 + 拖拽
    @Published var moveMenuFor: String?            // 哪条录音打开了「移动到」浮层
    @Published var dragRecId: String?              // 正在拖拽的录音（拖拽中半透明）
    @Published var dragOverFolder: String?         // 拖拽悬停到的目标文件夹组
    private var pendingMoveRecId: String?          // 「新建文件夹…」创建后要落入的录音

    // 多选合并
    @Published var selectionMode = false           // 列表进入多选模式（勾选录音以合并）
    @Published var mergeSelection: Set<String> = [] // 已勾选待合并的录音 id
    @Published var mergeSheet: MergeState?          // 合并确认弹窗（标题可编辑）
    @Published var merging = false { didSet { reportBusy() } }                  // 合并进行中（音频拼接+转录）
    struct MergeState {
        var ids: [String]            // 参与合并的录音 id，已按 recordedAt 升序（=合并时间轴顺序）
        var titles: [String]         // 与 ids 对应的原标题（弹窗里展示顺序）
        var title: String            // 合并后新标题（预填 AI 建议，可改）
        var suggesting: Bool         // flash 建议生成中
    }

    // modals
    @Published var renameRec: RenameRecState?
    @Published var deleteRecId: String?
    @Published var renameSpeaker: RenameSpeakerState?
    @Published var importOpen = false
    @Published var importing = false
    @Published var importItems: [ImportItem] = []
    @Published var pendingImports: [ImportItem] = []   // 已入列、正在后台转写的导入/录音项（显示在录音库顶部）
    private var ingestQueue: [ImportItem] = [] { didSet { reportBusy() } }         // 待转写队列（导入/录音/重试共用），按 maxIngestConcurrency 取活
    private var ingestRunning = 0 { didSet { reportBusy() } }
    /// 后台还有几件没做完的事（排队/转写/合并/识别说话人/摘要/重建索引）→ 告诉安装脚本别在这时退出 App。
    private func reportBusy() {
        BusyReporter.shared.setProcessing(ingestQueue.count + ingestRunning + identifyingIds.count + summarizingIds.count
                                          + (merging ? 1 : 0) + (reindexing ? 1 : 0))
    }

    var selected: RecordingSummary? { recordings.first { $0.id == selectedId } }
    var hasSpeakers: Bool { !speakers.isEmpty }
    var footerText: String { recordings.isEmpty ? "尚无录音" : "\(recordings.count) 段录音 · 全程本地" }

    private func cfg() -> Config? { try? Config.load() }
    private func vaultURL() -> URL? { cfg()?.vaultPath.flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) } }
    private func dim() -> Int { cfg()?.embeddingDim ?? 4096 }

    /// vault 是 git repo 且开了「自动推送」时，后台把文本派生物 commit+push（音频已 gitignore）。
    func autoPushVault(_ message: String) {
        guard let cfg = cfg(), cfg.vaultAutoPush, let vault = vaultURL() else { return }
        // 串成一条链：转写队列可并发跑（云端 2 条），两条几乎同时完成就会并发 `git add/commit/push`
        // 同一个 vault repo → 撞 index.lock，其中一条白报「自动同步失败」。前一次同步跑完再开下一次。
        let prev = pushChain
        pushChain = Task.detached {
            await prev?.value
            do {
                let pushed = try Git(repo: vault).syncTextOnly(message: message)
                if pushed { await MainActor.run { self.app?.toast("已同步到 vault 远端") } }
            } catch {
                await MainActor.run { self.app?.toast("自动同步失败：\(error.localizedDescription)") }
            }
        }
    }
    private var pushChain: Task<Void, Never>?

    // MARK: 加载

    private var didInitialLoad = false
    /// 切页进入 Library 调用。**幂等**：仅首次扫盘，之后什么都不做——
    /// 拾取新录音靠 `libraryReloadToken` 走 `refresh()`，导入/删除/改名各自走增量或显式 reload。
    /// 修复：原来每次切到 Library 都 reload→refreshDetail（先把转录/名册塌空再后台重解码 JSON+flatten+roster），
    /// 即「啥都没改也重算两轮整树失效」，长转录肉眼可感卡顿。
    func load() {
        guard !didInitialLoad else { return }
        didInitialLoad = true
        loadRecChats()
        reload()
    }

    /// 启动时轻量统计录音数（只扫盘数 manifest，不加载详情/声纹/sqlite），让侧栏角标即时正确——
    /// 不必等用户进 Library 触发全量加载。全量加载会接管为权威值。
    func prefetchCount() {
        guard !didInitialLoad, let vault = vaultURL() else { return }
        Task.detached(priority: .utility) { [weak self] in
            let n = listRecordings(vaultRoot: vault).count
            await MainActor.run { guard let self, !self.didInitialLoad else { return }; self.recordingCount = n }
        }
    }
    /// libraryReloadToken 变更（录音/导入完成）：强制全量刷新以拾取新录音。
    func refresh() { reload() }

    /// 全量刷新录音库。扫盘 + 解析 manifest + 开 sqlite 读声纹**全部放后台**（原来同步在主线程，
    /// 录音多了点开/切页/导入都卡）。算完回主线程一次性发布。
    /// - reselect: 刷新后要选中的录音 id（重命名/删除后保持选中）。
    /// - then: 列表就绪后在主线程执行（引用跳转用：先确保列表，再定位）。
    private func reload(reselect: String? = nil, then: (() -> Void)? = nil) {
        guard let vault = vaultURL() else {
            loadError = "未设置 VAULT_PATH（在设置里配置 vault 路径）"; recordings = []; return
        }
        let d = dim(); let indexPath = defaultIndexPath()
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let recs = listRecordings(vaultRoot: vault)
            let org = LibraryStore.load(vaultRoot: vault)
            let known = ((try? Index(path: indexPath, dim: d))?.loadSpeakerRefs().map { $0.name } ?? []).sorted()
            await MainActor.run {
                self.recordings = recs
                self.folders = org.folders; self.assign = org.assign; self.orgMigrations = org.migrations
                self.folderSuggestions = Self.folderStore.load()
                self.loadCollapsed()
                self.knownPeople = known
                self.loadError = recs.isEmpty ? "vault 里还没有录音" : nil
                if let reselect { self.selectedId = reselect }
                if let then { then(); return }
                // 引用跳转进行中：列表刷新即可，别再 select/refreshDetail（那会 bump detailToken，作废跳转）。
                if self.pendingCiteTime != nil { return }
                if self.selectedId == nil || !recs.contains(where: { $0.id == self.selectedId }) {
                    self.select(recs.last?.id)   // 默认选最新（现在排在最下）
                } else {
                    self.refreshDetail()
                }
            }
        }
    }

    /// 转写入库后增量插入单条录音（按时间倒序就位），避免每个文件都 reload() 全量扫盘。
    /// ⚠️ 录音/导入落库后**必须走这里直接插入**，不能只靠 `app.reloadLibrary()` 的 token——
    /// LibraryView 是懒挂载，录音时若没进过 Library 页则 `.onChange(libraryReloadToken)` 不存在、
    /// token 会丢，且 `.onAppear{load()}` 幂等不会再扫盘 → 刚录的那条永远进不了列表。
    private func insertRecording(_ r: RecordingSummary) {
        guard !recordings.contains(where: { $0.id == r.id }) else { return }
        var arr = recordings
        arr.append(r)
        arr.sort { $0.recordedAt < $1.recordedAt }   // 升序：最新在末（列表最下）
        recordings = arr
    }

    /// 后台识别说话人完成后，把该条的 identified 标志置真（列表「待识别」徽标即时消失，免重扫）。
    private func markIdentified(_ id: String) {
        guard let i = recordings.firstIndex(where: { $0.id == id }), !recordings[i].identified else { return }
        let r = recordings[i]
        recordings[i] = RecordingSummary(id: r.id, title: r.title, recordedAt: r.recordedAt,
                                         durationSec: r.durationSec, dir: r.dir, audioFile: r.audioFile, identified: true)
    }

    func select(_ id: String?) {
        stopPlayer()
        selectedId = id
        tab = .summary
        tplMenuOpen = false
        moveMenuFor = nil; dragRecId = nil
        currentTime = 0; duration = 0
        refreshDetail()
    }

    private var detailToken = 0   // 切换录音时自增；后台计算回主线程前比对，丢弃过期结果

    private func refreshDetail() {
        lines = []; blocks = []; flatLines = []; speakers = []
        summaryText = nil; summaryTemplateId = nil; chosenTemplateId = nil
        diarSpans = []; currentTime = 0; activeLineID = nil; decodingAudio = false
        player = nil   // 懒加载：旧播放器已由 select() 的 stopPlayer() 释放，按下播放时才解码音频
        guard let rec = selected else { duration = 0; loadingDetail = false; return }
        duration = Double(rec.durationSec)   // 用元数据时长即时占位，避免同步解码长音频卡住点开
        loadingDetail = true

        detailToken &+= 1
        let token = detailToken
        let d = dim(); let indexPath = defaultIndexPath(); let known = knownNames

        // 文件读取 + JSON 解码 + 标签平滑 + 索引查询全部放后台，算完回主线程一次性发布，
        // 否则点开每条录音都在主线程做这些 I/O，录音多了越来越卡。
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            var payload: (spans: [SpeakerSeg], lines: [Line], blocks: [Block], roster: [SpeakerStat])?
            if let t = loadTranscript(rec.transcriptURL) {
                let spans = loadDiarization(rec.dir) ?? []
                func speakerAt(_ time: Double) -> String? {
                    let p = spans.first(where: { $0.start <= time && time <= $0.end })?.speaker
                        ?? spans.min(by: { abs(($0.start + $0.end)/2 - time) < abs(($1.start + $1.end)/2 - time) })?.speaker
                    return (p == "?") ? nil : p
                }
                let raw = t.segments.map { Line(id: $0.id, start: $0.start, end: $0.end, text: $0.text,
                                                speaker: spans.isEmpty ? nil : speakerAt(($0.start + $0.end)/2)) }
                let ls = self.smoothSpeakers(raw)
                payload = (spans, ls, self.groupBlocks(ls), Self.makeRoster(from: ls, known: known))
            }
            let summary = (try? String(contentsOf: rec.dir.appendingPathComponent("summary.md"), encoding: .utf8))
            let tplId = (try? Index(path: indexPath, dim: d))?.recordingSummaryInfo(id: rec.id).template
            let result = payload
            await MainActor.run {
                guard self.detailToken == token else { return }   // 用户已切走，丢弃
                self.loadingDetail = false
                if let p = result {
                    self.diarSpans = p.spans
                    self.lines = p.lines; self.blocks = p.blocks; self.speakers = p.roster
                    self.flatLines = Self.flatten(p.blocks)
                    // 引用跳转：详情载入完成后，定位到该时间点所在的转录行（让 detailScroll 滚过去）
                    if let t = self.pendingCiteTime, !p.lines.isEmpty {
                        let hit = p.lines.first(where: { $0.start <= t && t < $0.end })
                            ?? p.lines.min(by: { abs(($0.start + $0.end)/2 - t) < abs(($1.start + $1.end)/2 - t) })
                        self.scrollToLine = hit?.id
                    }
                }
                self.pendingCiteTime = nil   // 一次详情载入后即清，避免后续 load() 一直被 guard 早退
                self.summaryText = summary; self.summaryTemplateId = tplId
            }
        }
    }

    private func buildRoster() { speakers = Self.makeRoster(from: lines, known: knownNames) }

    nonisolated static func makeRoster(from lines: [Line], known: Set<String>) -> [SpeakerStat] {
        let labels = lines.compactMap { $0.speaker }
        guard !labels.isEmpty else { return [] }
        let total = labels.count
        var order: [String] = []
        var counts: [String: Int] = [:]
        for l in labels { if counts[l] == nil { order.append(l) }; counts[l, default: 0] += 1 }
        let stats = order.map { label -> SpeakerStat in
            let c = counts[label] ?? 0
            let anon = isAnon(label)
            return SpeakerStat(label: label, name: label, isAnon: anon,
                               isKnown: !anon && known.contains(label),
                               lineCount: c, pct: Int((Double(c) / Double(total) * 100).rounded()), index: 0)
        }
        // 按说话占比降序（说得多的排前，更符合多人会议的直觉）；配色已改用名字稳定哈希，index 仅留作兼容。
        return stats.sorted { $0.lineCount > $1.lineCount }.enumerated().map { i, s in
            SpeakerStat(label: s.label, name: s.name, isAnon: s.isAnon, isKnown: s.isKnown,
                        lineCount: s.lineCount, pct: s.pct, index: i)
        }
    }

    /// 平滑逐行说话人：被前后「同一个人」夹住、且很短(<minDur)的小段，视为逐窗声纹匹配抖动，并入两侧。
    /// 平滑逐行说话人，消除两类抖动（反复扫描到稳定）：
    /// A. 被**同一个人**夹住的 <3s 短掉点 → 并入两侧（偶发误标）。
    /// B. **从不持续发言的「噪点说话人」**（最长一段都 < `ephemeralMax`，多为转场边界窗的混合声纹误配/匿名小堆）
    ///    → 其短段并入相邻的「真实说话人」。真实说话人=曾有过 ≥`ephemeralMax` 的完整发言段，永不被吸收，
    ///    因此 1-on-1 里的幽灵人(Sara/说话人N)被清掉，而多人会议里真有简短发言的人(曾说满一段)受保护。
    nonisolated private func smoothSpeakers(_ input: [Line]) -> [Line] {
        // 委托给 Core 的同一套算法（避免两处实现漂移）。nil ↔ "?" 互转。
        let segs = input.map { SpeakerSeg(start: $0.start, end: $0.end, speaker: $0.speaker ?? "?") }
        let sm = smoothSpeakerSegs(segs)
        return zip(input, sm).map { var l = $0; l.speaker = ($1.speaker == "?") ? nil : $1.speaker; return l }
    }

    /// 把连续同一说话人的行合并成段落块。
    nonisolated private func groupBlocks(_ lines: [Line]) -> [Block] {
        var out: [Block] = []
        var cur: [Line] = []
        for l in lines {
            if let last = cur.last, last.speaker != l.speaker {
                out.append(Block(speaker: cur[0].speaker, lines: cur)); cur = []
            }
            cur.append(l)
        }
        if !cur.isEmpty { out.append(Block(speaker: cur[0].speaker, lines: cur)) }
        return out
    }

    /// 段落块 → 拍平行：每段首行带 chip(说话人)，其余 nil。
    nonisolated static func flatten(_ blocks: [Block]) -> [FlatLine] {
        var out: [FlatLine] = []
        for b in blocks {
            for (i, l) in b.lines.enumerated() {
                out.append(FlatLine(line: l, chip: i == 0 ? b.speaker : nil))
            }
        }
        return out
    }

    /// 大小写不敏感地数 needle 在 hay 中的出现次数——与查找高亮、替换口径统一。
    nonisolated static func ciCount(_ hay: String, _ needle: String) -> Int {
        guard !needle.isEmpty else { return 0 }
        var n = 0, lo = hay.startIndex
        while let r = hay.range(of: needle, options: .caseInsensitive, range: lo..<hay.endIndex) {
            n += 1; lo = r.upperBound
        }
        return n
    }

    nonisolated static func isAnon(_ label: String) -> Bool {
        label == "?" || label.range(of: #"^(说话人|Speaker)\s?\d*$"#, options: .regularExpression) != nil
    }

    // MARK: 查找 / 替换（当前 Tab：转录或摘要）

    var findScopeLabel: String { tab == .transcript ? "逐句转录" : "会议摘要" }
    /// findMatchCount 缓存：键 = "tab|query"，内容变更（lines/summaryText）时清空。
    /// 避免在视图反复重算时每次都重拼全文 + 全文不敏感扫描（长转录这是卡顿放大器）。
    private var matchCountCache: [String: Int] = [:]
    var findMatchCount: Int {
        guard !findQuery.isEmpty else { return 0 }
        let key = "\(tab)|\(findQuery)"
        if let c = matchCountCache[key] { return c }
        return Perf.measure("findMatchCount") {
            let hay = tab == .transcript ? lines.map { $0.text }.joined(separator: "\n") : (summaryText ?? "")
            let c = Self.ciCount(hay, findQuery)
            matchCountCache[key] = c
            return c
        }
    }

    func openFind() { if selected != nil { findOpen = true } }
    func closeFind() { findOpen = false }

    /// 转录里第一条命中查询的行（用于自动滚动定位）。
    func firstMatchLineID() -> Int? {
        guard tab == .transcript, !findQuery.isEmpty else { return nil }
        return lines.first { $0.text.range(of: findQuery, options: .caseInsensitive) != nil }?.id
    }

    /// 全部替换：写回 transcript.json / summary.md（事实源），并刷新展示。
    func replaceAll() {
        let q = findQuery
        guard !q.isEmpty, let rec = selected else { return }
        let r = replaceText
        if tab == .transcript {
            guard let t = Perf.measure("replace.loadTranscript", { loadTranscript(rec.transcriptURL) }) else { return }
            var n = 0
            let segs = t.segments.map { seg -> Transcript.Segment in
                n += Self.ciCount(seg.text, q)
                return Transcript.Segment(id: seg.id, start: seg.start, end: seg.end,
                    text: seg.text.replacingOccurrences(of: q, with: r, options: .caseInsensitive),
                    words: seg.words.map { Transcript.Word(w: $0.w.replacingOccurrences(of: q, with: r, options: .caseInsensitive), start: $0.start, end: $0.end) },
                    track: seg.track)
            }
            guard n > 0 else { app?.toast("转录里没有匹配「\(q)」"); return }
            try? Transcript(language: t.language, segments: segs).jsonData().write(to: rec.transcriptURL)
            Perf.measure("replace.linesMap") {
                lines = lines.map { var l = $0; l.text = l.text.replacingOccurrences(of: q, with: r, options: .caseInsensitive); return l }
            }
            Perf.measure("replace.regroup") { blocks = groupBlocks(lines); flatLines = Self.flatten(blocks) }
            app?.toast("已替换 \(n) 处（转录）· 正在同步检索…")
            scheduleReindex(rec)   // 更正后重建该条索引，Ask 才会用到正确文本
            autoPushVault("edit: 转录更正 \(rec.title)")
            observeCorrection(from: q, to: r, rec: rec)   // 智能词表：跨录音累计同样的更正，够了就建议加入词表
        } else {
            guard var s = summaryText else { return }
            let n = Self.ciCount(s, q)
            guard n > 0 else { app?.toast("摘要里没有匹配「\(q)」"); return }
            s = s.replacingOccurrences(of: q, with: r, options: .caseInsensitive)
            summaryText = s
            try? s.data(using: .utf8)?.write(to: rec.dir.appendingPathComponent("summary.md"))
            try? Index(path: defaultIndexPath(), dim: dim()).setRecordingSummary(id: rec.id, summary: s, template: summaryTemplateId)
            app?.toast("已替换 \(n) 处（摘要）")
            autoPushVault("edit: 摘要更正 \(rec.title)")
        }
    }

    /// 智能错词标注：把这次「错→对」更正记进学习器（按不同录音去重累计）。
    /// 跨录音攒够阈值（已知词第 1 次 / 新词 2 次）即即时提示，去 设置 › 专有词表 收件箱一键加入。
    private func observeCorrection(from q: String, to r: String, rec: RecordingSummary) {
        guard let vault = vaultURL() else { return }
        let known = Set(GlossaryStore.load(vaultRoot: vault).map { $0.canonical })
        guard let sug = CorrectionLearner.record(from: q, to: r, recordingId: rec.id, knownCanonicals: known) else { return }
        let how = sug.hardReplace ? "自动替换" : "AI 校对"
        app?.toast("「\(q) → \(r)」已第 \(sug.count) 次更正 · 去 设置 › 专有词表 一键加入（\(how)）")
    }

    /// 转录更正后重建该条录音的检索索引（切块→上下文→embedding，幂等）。
    /// 防抖 1.5s，连续多次替换合并成一次重建，避免重复嵌入。
    private func scheduleReindex(_ rec: RecordingSummary) {
        reindexTask?.cancel()
        reindexTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.reindexing = true
            defer { self.reindexing = false }
            do {
                let cfg = try Config.load()
                try await IndexPipeline(config: cfg).indexRecording(recDir: rec.dir, indexPath: defaultIndexPath())
                guard !Task.isCancelled else { return }   // 被新一次替换取代，别报“成功”
                app?.toast("检索已同步，Ask 将用更正后的内容")
            } catch is CancellationError {
                // 被后续替换取代而取消，不是失败，静默
            } catch let e as URLError where e.code == .cancelled {
                // 网络请求随 Task 取消，静默
            } catch {
                app?.toast("同步检索失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: 文件夹 + 检索

    /// 文件夹 + 归属的整体视图：两级规则（建、移、删）都在 LibraryOrganization 里。
    var org: LibraryOrganization {
        get { LibraryOrganization(folders: folders, assign: assign, migrations: orgMigrations) }
        set { folders = newValue.folders; assign = newValue.assign; orgMigrations = newValue.migrations }
    }

    private func saveOrg() {
        guard let vault = vaultURL() else { return }
        try? LibraryStore.save(org, vaultRoot: vault)
    }

    /// 分组后的录音库（按搜索过滤）：每个文件夹一组（子文件夹紧跟上级）+ 末尾「未分类」。
    /// 搜索时不受折叠影响，也不缩进：子文件夹显示「上级 / 名字」。
    struct Section: Identifiable {
        let id: String; let name: String; let folderId: String?; let recordings: [RecordingSummary]
        var level = 0             // 1 = 子文件夹
        var total = 0             // 含子文件夹的录音数
        var hasChildren = false
    }
    func sections() -> [Section] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let org = self.org
        let validFolderIds = Set(folders.map { $0.id })
        var byFolder: [String: [RecordingSummary]] = [:]
        for r in recordings where q.isEmpty || r.title.lowercased().contains(q) {
            let fid = assign[r.id].flatMap { validFolderIds.contains($0) ? $0 : nil } ?? Self.unfiledKey
            byFolder[fid, default: []].append(r)
        }
        var out: [Section] = []
        for f in org.ordered() {
            let recs = byFolder[f.id] ?? []
            guard q.isEmpty else {
                if !recs.isEmpty { out.append(Section(id: f.id, name: org.path(of: f), folderId: f.id, recordings: recs, total: recs.count)) }
                continue
            }
            let parent = org.effectiveParent(of: f)
            if let parent, collapsed.contains(parent) { continue }
            let kids = org.children(of: f.id)
            out.append(Section(id: f.id, name: f.name, folderId: f.id, recordings: recs, level: parent == nil ? 0 : 1,
                               total: recs.count + kids.reduce(0) { $0 + (byFolder[$1.id]?.count ?? 0) }, hasChildren: !kids.isEmpty))
        }
        let unfiled = byFolder[Self.unfiledKey] ?? []
        if q.isEmpty || !unfiled.isEmpty {
            out.append(Section(id: Self.unfiledKey, name: folders.isEmpty ? "全部录音" : "未分类", folderId: nil, recordings: unfiled, total: unfiled.count))
        }
        return out
    }

    /// 搜转录内容：停止输入片刻后在后台查本地索引（关键词，不联网）；整场要包含全部关键词，每场取命中词最多的一段，保持相关度顺序。
    private func searchContent() {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { contentHits = []; searchingContent = false; return }
        searchingContent = true
        let indexPath = defaultIndexPath()
        searchTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            let hits = await Task.detached(priority: .userInitiated) { () -> [SearchHit] in
                guard FileManager.default.fileExists(atPath: indexPath.path) else { return [] }
                do {
                    return try Index(path: indexPath).keywordSearch(q, k: 400, filters: .init(sourceKind: "recording"))
                } catch { AppLog.error("library-search", error); return [] }
            }.value
            guard let self, !Task.isCancelled else { return }
            let recs = Dictionary(self.recordings.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let words = KeywordQuery(q).words
            self.contentHits = Array(KeywordQuery.groupMatches(hits.map { ($0.recordingId, $0.text) }, words: words)
                .compactMap { i, snippet -> ContentHit? in
                    recs[hits[i].recordingId].map { ContentHit(rec: $0, start: hits[i].start, snippet: snippet, speaker: hits[i].personId) }
                }.prefix(30))
            self.searchingContent = false
        }
    }
    func openContentHit(_ h: ContentHit) { openCitation(recId: h.rec.id, time: h.start) }

    func isCollapsed(_ key: String) -> Bool { query.isEmpty && collapsed.contains(key) }
    func toggleCollapse(_ key: String) {
        if collapsed.contains(key) { collapsed.remove(key) } else { collapsed.insert(key) }
        saveCollapsed()
    }

    // 折叠状态是机器本地的 UI 偏好（非 vault 事实），存 UserDefaults，下次进来沿用上次的展开/折叠。
    private static let collapsedKey = "resound.collapsedFolders"
    private func saveCollapsed() { UserDefaults.standard.set(Array(collapsed), forKey: Self.collapsedKey) }
    private func loadCollapsed() { collapsed = Set((UserDefaults.standard.array(forKey: Self.collapsedKey) as? [String]) ?? []) }

    func openNewFolder(moveRec: String? = nil, parentId: String? = nil) { pendingMoveRecId = moveRec; moveMenuFor = nil; folderEditor = FolderEditor(folderId: nil, name: "", parentId: parentId) }
    func openRenameFolder(_ id: String) { if let f = folders.first(where: { $0.id == id }) { folderEditor = FolderEditor(folderId: id, name: f.name) } }
    func openMoveMenu(_ id: String) { moveMenuFor = (moveMenuFor == id) ? nil : id }
    func closeMoveMenu() { moveMenuFor = nil }
    func saveFolder() {
        guard let e = folderEditor else { return }
        let name = e.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { folderEditor = nil; pendingMoveRecId = nil; return }
        if let id = e.folderId {
            if let i = folders.firstIndex(where: { $0.id == id }) { folders[i].name = name }
        } else {
            var o = org
            guard let nf = try? o.addFolder(name: name, parentId: e.parentId) else {
                folderEditor = nil; pendingMoveRecId = nil; app?.toast("文件夹没建成：上级文件夹不存在或层级太深"); return
            }
            if let rid = pendingMoveRecId { o.assign[rid] = nf.id }   // 「新建文件夹…」后把这条移进去
            org = o
            if let pid = nf.parentId, collapsed.remove(pid) != nil { saveCollapsed() }   // 展开上级，让新建的看得见
        }
        pendingMoveRecId = nil; folderEditor = nil; saveOrg()
        app?.toast("文件夹已保存")
    }
    func confirmDeleteFolder() {
        guard let id = confirmDeleteFolderId else { return }
        var o = org
        o.deleteFolder(id)   // 里面的录音和子文件夹移到上一级
        org = o
        confirmDeleteFolderId = nil; saveOrg()
        app?.toast("文件夹已删除")
    }
    /// 这个文件夹可以移到哪些上级下面（最多两级；自己有子文件夹时不能再放进别人里面）。
    func parentChoices(for id: String) -> [LibraryFolder] {
        let o = org
        return o.ordered().filter { $0.id != o.folder(id)?.parentId && (try? o.validateParent($0.id, for: id)) != nil }
    }
    func moveFolder(_ id: String, to parentId: String?) {
        var o = org
        do { try o.moveFolder(id, to: parentId) } catch { app?.toast("不能移到这里：文件夹最多两级"); return }
        org = o; saveOrg()
        app?.toast(parentId.flatMap { o.folder($0) }.map { "已移到「\($0.name)」里" } ?? "已移到最外层")
    }
    func move(_ recId: String, to folderId: String?) {
        if let folderId { assign[recId] = folderId } else { assign[recId] = nil }
        moveMenuFor = nil; dragRecId = nil; dragOverFolder = nil
        saveOrg()
        app?.toast(folderId == nil ? "已移出文件夹" : "已移到「\(folders.first { $0.id == folderId }?.name ?? "")」")
    }

    // MARK: 智能推算文件夹

    /// 摘要就绪后推算文件夹建议。force=false：已归类 / 已忽略则跳过（入库自动用）；force=true：详情页「重新推算」强制覆盖。
    private func computeFolderSuggestion(_ rec: RecordingSummary, force: Bool) async {
        guard let cfg = cfg() else { return }
        if !force {
            if assign[rec.id] != nil { return }                          // 已手动归类，不打扰
            if folderSuggestions[rec.id]?.dismissed == true { return }   // 已忽略，不自动复现
        }
        let summary = (try? String(contentsOf: rec.dir.appendingPathComponent("summary.md"), encoding: .utf8)) ?? ""
        guard !summary.isEmpty else { return }
        let existing = folders
        do {
            let s = try await AutoClassifier(config: cfg).suggestFolder(summary: summary, title: rec.title, existingFolders: existing)
            if let s, s.existingId != nil || s.newName != nil {
                folderSuggestions[rec.id] = FolderSuggestionRecord(folderId: s.existingId, newName: s.newName, dismissed: false)
            } else if force {
                folderSuggestions[rec.id] = nil   // 重算得到「无建议」→ 清掉旧的
            }
            Self.folderStore.save(folderSuggestions)
        } catch {
            AppLog.error("folder-suggest \(rec.id)", error)
        }
    }

    /// 列表角标用：返回该录音当前应展示的待确认建议。已归入「建议的同一个文件夹」→ 无需提示。
    /// （自动建议只对未归类录音生成；重算可对已归类录音建议「换个文件夹」，此时仍显示。）
    func pendingFolderSuggestion(_ recId: String) -> FolderSuggestionRecord? {
        guard let r = folderSuggestions[recId], r.hasContent, !r.dismissed else { return nil }
        if let fid = r.folderId, assign[recId] == fid { return nil }
        return r
    }
    func folderSuggestionLabel(_ r: FolderSuggestionRecord) -> String {
        if let id = r.folderId { return org.folder(id).map { org.path(of: $0) } ?? "" }
        return r.newName ?? ""
    }
    func folderSuggestionIsNew(_ r: FolderSuggestionRecord) -> Bool { r.folderId == nil && r.newName != nil }

    func acceptFolderSuggestion(_ recId: String) {
        guard let r = folderSuggestions[recId], r.hasContent else { return }
        var folderId = r.folderId
        if folderId == nil, let name = r.newName {
            if let existing = folders.first(where: { $0.name.lowercased() == name.lowercased() }) {
                folderId = existing.id
            } else {
                var o = org
                folderId = (try? o.addFolder(name: name, parentId: nil))?.id
                org = o
            }
        }
        if let folderId { assign[recId] = folderId; saveOrg() }
        folderSuggestions[recId] = nil; Self.folderStore.save(folderSuggestions)
        app?.toast("已归入「\(folders.first { $0.id == folderId }?.name ?? "")」")
    }

    func dismissFolderSuggestion(_ recId: String) {
        guard var r = folderSuggestions[recId] else { return }
        r.dismissed = true; folderSuggestions[recId] = r; Self.folderStore.save(folderSuggestions)
    }

    /// 详情页「重新推算」：强制重跑（含已忽略的）。
    func recomputeFolderSuggestion(_ recId: String) {
        guard let rec = recordings.first(where: { $0.id == recId }), !recomputingFolder.contains(recId) else { return }
        recomputingFolder.insert(recId)
        Task {
            await computeFolderSuggestion(rec, force: true)
            recomputingFolder.remove(recId)
            app?.toast(pendingFolderSuggestion(recId) == nil ? "暂无文件夹建议" : "已更新文件夹建议")
        }
    }

    /// 从问答引用跳转：选中录音、切到逐句转录、定位到时间点（页面切换由调用方设置）。
    func openCitation(recId: String, time: Double) {
        scrollToLine = nil
        pendingCiteTime = time > 0 ? time : nil   // 先置（reload 的 guard 靠它），select→refreshDetail 后台载入完再定位
        if recordings.contains(where: { $0.id == recId }) {
            applyCitation(recId, time)
        } else {
            // 列表还没加载（如直接从 Ask 跳来）：后台扫盘就绪后再定位，别同步卡主线程
            reload(then: { [weak self] in self?.applyCitation(recId, time) })
        }
    }
    private func applyCitation(_ recId: String, _ time: Double) {
        select(recId)                              // 注意：select 会把 tab 置为 .summary
        if time > 0 {
            tab = .transcript                      // 引用带时间→直接看逐句转录
            seek(to: time)                         // 同时把播放头移到该处
        } else {
            currentTime = 0
        }
    }

    // MARK: 识别说话人

    func analyze() {
        guard let rec = selected else { return }
        guard let model = cfg()?.speakerModel else { app?.toast("未设置 SPEAKER_MODEL，无法识别说话人"); return }
        let d = dim()
        analyzingId = rec.id
        Task {
            defer { if analyzingId == rec.id { analyzingId = nil } }
            do {
                // MOSS 录音：重跑「标签→谁」声纹命名；否则真 diarization 优先（多人会≥4簇自动回退逐窗法）
                let segs = hasMossDiarStaging(rec.dir)
                    ? try await nameSpeakersFromMossDiarization(rec, model: model, indexPath: defaultIndexPath(), embeddingDim: d)
                    : try await identifySpeakersByDiarization(rec, model: model, indexPath: defaultIndexPath(), embeddingDim: d)
                refreshDetail()
                markIdentified(rec.id)   // 手动识别也要清列表「待识别」徽标（否则详情有说话人、列表却仍待识别）
                let named = Set(segs.map { $0.speaker }.filter { !$0.hasPrefix("说话人") && $0 != "?" }).count
                app?.toast(named > 0 ? "已识别 · 自动认出 \(named) 人（命名匿名者后下次也能自动认出）"
                                     : "已识别说话人。命名后下次可自动认出。")
            } catch { app?.toast("识别失败：\(error)") }
        }
    }

    /// 重新识别：用已记住的声音合并重复的匿名说话人、并自动套上真名。
    func reidentify() {
        guard let rec = selected else { return }
        guard let model = cfg()?.speakerModel else { app?.toast("未设置 SPEAKER_MODEL，无法识别说话人"); return }
        let d = dim()
        analyzingId = rec.id
        Task {
            defer { if analyzingId == rec.id { analyzingId = nil } }
            do {
                let segs = hasMossDiarStaging(rec.dir)
                    ? try await nameSpeakersFromMossDiarization(rec, model: model, indexPath: defaultIndexPath(), embeddingDim: d)
                    : try await reidentifySpeakers(rec, model: model, indexPath: defaultIndexPath(), embeddingDim: d)
                refreshDetail(); buildRoster()
                markIdentified(rec.id)   // 同 analyze：确保列表「待识别」徽标清除
                let named = Set(segs.map { $0.speaker }.filter { !$0.hasPrefix("说话人") && $0 != "?" }).count
                app?.toast("已重新识别 · \(speakers.count) 位（自动认出 \(named) 人）")
            } catch { app?.toast("重新识别失败：\(error)") }
        }
    }

    /// 把一条录音排进后台说话人识别队列：识别说话人(Sortformer，慢)→生成摘要(带真名)。
    /// 串行执行（一次一条），期间 `identifyingIds` 含该 id，UI 显示「识别说话人中…」。
    /// 导入时调用——让转录+入库一完成就先露出录音（可读/可搜/可问答），重活后台慢慢补。
    func enqueueSpeakerID(_ rec: RecordingSummary) {
        if !speakerQueue.contains(where: { $0.id == rec.id }) { speakerQueue.append(rec) }
        identifyingIds.insert(rec.id)
        runSpeakerWorker()
    }
    private func runSpeakerWorker() {
        guard !speakerWorking else { return }
        guard let cfg = cfg(), let model = cfg.speakerModel else {
            identifyingIds.removeAll(); speakerQueue.removeAll(); return   // 没配 SPEAKER_MODEL：放弃后台识别
        }
        speakerWorking = true
        let d = cfg.embeddingDim
        Task {
            defer { speakerWorking = false }
            while !speakerQueue.isEmpty {
                let rec = speakerQueue.removeFirst()   // 队列直接存录音，不再每条全量扫盘取一条
                if hasMossDiarStaging(rec.dir) {
                    // MOSS 录音：分段已由联合模型产出，只做「标签→谁」的声纹命名（快得多）
                    _ = try? await nameSpeakersFromMossDiarization(rec, model: model, indexPath: defaultIndexPath(), embeddingDim: d)
                } else {
                    _ = try? await identifySpeakersByDiarization(rec, model: model, indexPath: defaultIndexPath(), embeddingDim: d)
                }
                _ = try? await IndexPipeline(config: cfg).summarizeRecording(recDir: rec.dir, indexPath: defaultIndexPath())
                await computeFolderSuggestion(rec, force: false)   // 摘要就绪 → 智能推算文件夹（未归类才给）
                identifyingIds.remove(rec.id)
                markIdentified(rec.id)
                autoPushVault("rec: 识别说话人+摘要 \(rec.title)")
                if selectedId == rec.id { refreshDetail() }   // 正在看这条→刷新详情（名册/摘要）；其它条靠 identifyingIds/列表变更自动重绘
            }
        }
    }

    // MARK: 录音改名 / 删除

    func openRenameRec(_ id: String) { if let r = recordings.first(where: { $0.id == id }) { renameRec = .init(id: id, value: r.title) } }
    func saveRenameRec() {
        guard let st = renameRec, let r = recordings.first(where: { $0.id == st.id }) else { return }
        let keep = selectedId
        try? renameRecording(r, to: st.value)
        renameRec = nil
        reload(reselect: keep)
        app?.toast("已重命名")
    }
    func confirmDeleteRec() {
        guard let id = deleteRecId, let r = recordings.first(where: { $0.id == id }) else { return }
        stopPlayer()
        try? deleteRecording(r)
        try? Index(path: defaultIndexPath(), dim: dim()).deleteRecording(id: id)
        deleteRecId = nil
        if recChats[id] != nil { recChats[id] = nil; saveRecChats() }   // 连带删本场对话
        if selectedId == id { selectedId = nil }
        reload()
        app?.toast("录音已删除")
    }

    // MARK: 多选合并

    func toggleSelectionMode() {
        selectionMode.toggle()
        if !selectionMode { mergeSelection.removeAll() }
    }
    func exitSelectionMode() { selectionMode = false; mergeSelection.removeAll() }
    func toggleMergeSelect(_ id: String) {
        if mergeSelection.contains(id) { mergeSelection.remove(id) } else { mergeSelection.insert(id) }
    }

    /// 打开合并弹窗：按 recordedAt 升序排定合并顺序，并用 flash 模型基于原标题建议一个新名（可改）。
    func beginMerge() {
        let picked = recordings.filter { mergeSelection.contains($0.id) }
            .sorted { $0.recordedAt < $1.recordedAt }
        guard picked.count >= 2 else { app?.toast("请至少选择 2 条录音"); return }
        let ids = picked.map(\.id)
        let titles = picked.map(\.title)
        mergeSheet = MergeState(ids: ids, titles: titles, title: "", suggesting: true)
        Task {
            let suggested = await suggestMergedTitle(titles)
            // 用户可能已在建议返回前手动改了标题 → 只在还空着时填入
            if var s = mergeSheet, s.suggesting {
                if s.title.isEmpty { s.title = suggested }
                s.suggesting = false
                mergeSheet = s
            }
        }
    }

    /// flash 模型：读几个原标题，给一个简洁的合并标题。失败/超时回退拼接原标题。
    private func suggestMergedTitle(_ titles: [String]) async -> String {
        let fallback = titles.joined(separator: " + ")
        guard let cfg = try? Config.load() else { return fallback }
        let chat = ChatClient(config: cfg, modelOverride: cfg.correctModel, purpose: "merge-title")
        let list = titles.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
        let sys = "你把多个会议录音标题合并成一个简洁、准确的新标题。只输出标题本身，不要解释、不要引号、不超过 30 字。"
        let user = "这些录音将被合并成一条，请给合并后的标题：\n\(list)"
        guard let out = try? await chat.complete(system: sys, user: user, temperature: 0.3) else { return fallback }
        let t = out.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "\"", with: "")
        return t.isEmpty ? fallback : t
    }

    /// 确认合并：拼接音频（按弹窗顺序）→ 走导入全流程（转录/索引/说话人/摘要）→ 成功后把原录音归档。
    func confirmMerge() {
        guard let st = mergeSheet, st.ids.count >= 2, !merging else { return }
        let title = st.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { app?.toast("请填写合并后的标题"); return }
        guard let vault = vaultURL() else { app?.toast("未设置录音库路径"); return }
        let originals = st.ids.compactMap { id in recordings.first { $0.id == id } }
        guard originals.count == st.ids.count else { app?.toast("部分录音已不存在，请重试"); return }

        merging = true
        mergeSheet = nil
        stopPlayer()
        app?.toast("正在合并音频…")
        Task {
            defer { merging = false }
            do {
                // 1. 拼接音频到临时文件
                let tmp = FileManager.default.temporaryDirectory
                    .appendingPathComponent("resound-merge-\(UUID().uuidString).m4a")
                _ = try await AudioMerge().merge(originals.map(\.audioURL), to: tmp) { AppLog.log($0) }
                // 2. 走导入全流程（转录→索引→后台说话人→摘要）；source=import 便于失败时原处重试
                var item = ImportItem(url: tmp, name: title, status: .queued)
                item.title = title
                pendingImports.append(item)
                // 合并要同步等结果（成败决定是否归档原录音），故不入队列而是等一个并发位后直接跑
                await awaitIngestSlot()
                ingestRunning += 1
                await ingestOne(item)
                ingestRunning -= 1
                pumpIngestQueue()
                // 3. 只在入库成功（占位已被移除、临时文件已消费）后归档原录音
                let ok = !pendingImports.contains { $0.id == item.id }
                if ok {
                    let idx = try? Index(path: defaultIndexPath(), dim: dim())
                    for r in originals {
                        try? archiveRecording(r, vaultRoot: vault)
                        try? idx?.deleteRecording(id: r.id)
                        if recChats[r.id] != nil { recChats[r.id] = nil }
                        if selectedId == r.id { selectedId = nil }
                    }
                    saveRecChats()
                    try? FileManager.default.removeItem(at: tmp)   // 音频已拷进 vault，临时拼接文件可清
                    autoPushVault("rec: 合并 \(originals.count) 条 → \(title)")
                    exitSelectionMode()
                    reload()
                    app?.toast("已合并 \(originals.count) 条录音，原录音已归档")
                } else {
                    // 转录失败：ingestOne 已把该项标为 failed 留在列表顶部，临时文件保留供重试，原录音不动。
                    app?.toast("合并转录失败，原录音保留未动（可在列表顶部重试）")
                }
            } catch {
                AppLog.error("录音合并失败", error)
                app?.toast("合并失败：\(error.localizedDescription)")
            }
        }
    }

    // MARK: 说话人命名

    /// 命名时的人名建议：按输入做模糊匹配（子串优先，其次字符子序列）。
    func suggestedPeople(for q: String) -> [String] {
        let query = q.trimmingCharacters(in: .whitespaces).lowercased()
        guard !query.isEmpty else { return knownPeople }
        func subsequence(_ name: String) -> Bool {
            var it = name.startIndex
            for ch in query {
                guard let f = name[it...].firstIndex(of: ch) else { return false }
                it = name.index(after: f)
            }
            return true
        }
        return knownPeople.filter { let n = $0.lowercased(); return n.contains(query) || subsequence(n) }
            .sorted { a, b in a.lowercased().contains(query) && !b.lowercased().contains(query) }
    }

    func openRenameSpeaker(_ label: String) {
        guard let rec = selected else { return }
        let anon = Self.isAnon(label)
        // 记住声音默认开：无论是命名匿名者，还是**重分配误识别的人**（如把误判的 GGBond 改成 Ben），
        // 都希望「下次自动认出」。重分配只会注册/更新**新名字**的声纹，绝不动原来那个人（GGBond）的声纹
        // （见 renameSpeakerInRecording：enroll 仅 upsert newName 的 ref）。纯改错别字时用户可手动取消勾选。
        // 预填：匿名者留空让用户输入；已命名者预填原名，便于改成正确的人。
        renameSpeaker = .init(recId: rec.id, label: label, value: anon ? "" : label, remember: true, isAnon: anon)
    }
    func saveRenameSpeaker() {
        guard let st = renameSpeaker, let rec = recordings.first(where: { $0.id == st.recId }) else { return }
        let name = st.value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { renameSpeaker = nil; return }
        let remember = st.remember
        let model = cfg()?.speakerModel
        let d = dim()
        let label = st.label
        renameSpeaker = nil
        namingInProgress = label
        app?.toast(remember ? "正在记住「\(name)」的声音…" : "正在重命名…")
        Task {
            defer { namingInProgress = nil }
            do {
                let msg = try await renameSpeakerInRecording(
                    rec: rec, oldLabel: label, newName: name, enroll: remember,
                    speakerModel: model, indexPath: defaultIndexPath(), embeddingDim: d)
                refreshDetail()
                knownPeople = ((try? Index(path: defaultIndexPath(), dim: d))?.loadSpeakerRefs().map { $0.name } ?? []).sorted()
                buildRoster()
                app?.toast(msg)
                autoPushVault("speaker: 命名 \(name)")
            } catch { app?.toast("命名失败：\(error)") }
        }
    }
    func resetSpeaker() {
        guard let st = renameSpeaker, let rec = recordings.first(where: { $0.id == st.recId }) else { return }
        let idx = (speakers.firstIndex { $0.label == st.label } ?? 0) + 1
        let anon = "说话人\(idx)"
        let d = dim()
        let label = st.label
        renameSpeaker = nil
        namingInProgress = label
        Task {
            defer { namingInProgress = nil }
            _ = try? await renameSpeakerInRecording(rec: rec, oldLabel: label, newName: anon,
                                                    enroll: false, speakerModel: nil, indexPath: defaultIndexPath(), embeddingDim: d)
            refreshDetail(); buildRoster()
            app?.toast("已恢复为匿名标签")
        }
    }

    // MARK: 摘要

    func currentTemplateId() -> String {
        // 用户本次显式选择的模板优先于「已有摘要用的模板」——否则刚选了 1-on-1、
        // 重新生成时下拉/loading 仍显示旧摘要的模板名（通用），看着像选错了。
        if let id = chosenTemplateId { return id }
        if let id = summaryTemplateId { return id }
        let tpls = SummaryTemplateStore.load()
        // 回退到「设为默认」的模板（Templates 页设置，存 UserDefaults），否则第一个
        if let def = UserDefaults.standard.string(forKey: "resound.defaultTemplate"),
           tpls.contains(where: { $0.id == def }) { return def }
        return tpls.first?.id ?? "t_general"
    }
    func chooseTemplate(_ id: String) {
        tplMenuOpen = false
        let hadSummary = summaryText != nil
        chosenTemplateId = id
        if hadSummary { runSummary(id) }
    }
    func generateSummary() { runSummary(currentTemplateId()) }
    func regenerate() { runSummary(currentTemplateId()) }

    private func runSummary(_ tplId: String) {
        guard let rec = selected else { return }
        summarizingIds.insert(rec.id); tplMenuOpen = false
        Task {
            defer { summarizingIds.remove(rec.id) }
            do {
                let cfg = try Config.load()
                let pipeline = IndexPipeline(config: cfg)
                _ = try await pipeline.summarizeRecording(recDir: rec.dir, indexPath: defaultIndexPath(), templateId: tplId)
                if selectedId == rec.id {   // 用户没切走才更新当前详情；切走了 summary.md 已落盘，回来会重新加载
                    summaryText = (try? String(contentsOf: rec.dir.appendingPathComponent("summary.md"), encoding: .utf8))
                    summaryTemplateId = tplId
                }
                let name = SummaryTemplateStore.load().first { $0.id == tplId }?.name ?? "默认"
                app?.toast("已用「\(name)」模板生成摘要")
                autoPushVault("summary: \(rec.title)")
            } catch { app?.toast("生成摘要失败：\(error)") }
        }
    }

    // MARK: 向本场提问（检索限定单条录音）

    func loadRecChats() {
        recChats = recStore.load().mapValues { stored in
            stored.map { s in
                RecAskMsg(id: s.id, isUser: s.isUser, full: s.text, revealed: s.text.count,
                          phase: .done, cites: s.cites.map { RecCite(speaker: $0.speaker, time: $0.time, snippet: $0.snippet, docId: $0.docId, docTitle: $0.docTitle) },
                          ts: s.ts)
            }
        }
    }
    private func saveRecChats() {
        let map = recChats.mapValues { msgs in
            msgs.filter { $0.isUser || $0.phase == .done }   // 进行中的不落盘
                .map { StoredRecMsg(id: $0.id, isUser: $0.isUser, text: $0.full,
                                    cites: $0.cites.map { StoredRecCite(speaker: $0.speaker, time: $0.time, snippet: $0.snippet, docId: $0.docId, docTitle: $0.docTitle) }, ts: $0.ts) }
        }
        recStore.save(map)
    }

    func toggleRecCite(_ id: UUID) {
        if recCiteOpen.contains(id) { recCiteOpen.remove(id) } else { recCiteOpen.insert(id) }
    }

    func clearRecChat() {
        guard let rid = selectedId else { return }
        recReveal?.invalidate()
        recChats[rid] = []
        recAskBusy = false
        saveRecChats()
    }

    /// 当前录音的本场对话历史（喂 LLM 理解多轮指代；取最近 8 条已完成消息）。
    private func recHistory(_ rid: String) -> [ChatTurn] {
        (recChats[rid] ?? []).suffix(8).compactMap { m in
            switch m.phase {
            case .searching, .thinking: return nil
            case .empty: return m.isUser ? ChatTurn(isUser: true, text: m.full) : ChatTurn(isUser: false, text: "（无相关内容）")
            default: return m.full.isEmpty ? nil : ChatTurn(isUser: m.isUser, text: m.full)
            }
        }
    }

    /// 把片段起点秒映射成说话人名（用当前已载入的逐行 + diar 平滑结果）。
    private func speakerAt(_ t: Double) -> String {
        let hit = lines.first(where: { $0.start <= t && t < $0.end })
            ?? lines.min(by: { abs(($0.start + $0.end)/2 - t) < abs(($1.start + $1.end)/2 - t) })
        return hit?.speaker ?? "未知"
    }

    func askRecording(_ question: String) {
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !recAskBusy, let rid = selectedId else { return }
        let now = Date()
        recAskBusy = true
        var arr = recChats[rid] ?? []
        arr.append(RecAskMsg(id: UUID(), isUser: true, full: q, revealed: q.count, phase: .done, cites: [], ts: now))
        let aid = UUID()
        arr.append(RecAskMsg(id: aid, isUser: false, full: "", revealed: 0, phase: .searching, cites: [], ts: now))
        recChats[rid] = arr
        let history = recHistory(rid)   // 含刚加的用户问题之前的上下文（已完成消息）
        saveRecChats()

        Task {
            defer { recAskBusy = false; saveRecChats() }
            do {
                let cfg = try Config.load()
                patchRec(rid, aid) { $0.phase = .thinking }
                let r = try await IndexPipeline(config: cfg).answerInRecording(
                    question: q, recordingId: rid, indexPath: defaultIndexPath(), history: history)
                if r.hits.isEmpty {
                    patchRec(rid, aid) { $0.phase = .empty; $0.revealed = 0 }
                    return
                }
                let cites = r.hits.prefix(4).map { h -> RecCite in
                    if h.isDocument {
                        return RecCite(speaker: "", time: 0, snippet: h.text,
                                       docId: h.docId, docTitle: h.docTitle)
                    }
                    return RecCite(speaker: h.personId ?? speakerAt(h.start), time: h.start, snippet: h.text)
                }
                patchRec(rid, aid) { $0.full = r.text; $0.cites = Array(cites) }
                startRecReveal(rid, aid)
            } catch {
                patchRec(rid, aid) { $0.full = "出错：\(error.localizedDescription)"; $0.phase = .done; $0.revealed = 9999 }
            }
        }
    }

    private func startRecReveal(_ rid: String, _ aid: UUID) {
        patchRec(rid, aid) { $0.phase = .answering }
        recReveal?.invalidate()
        recReveal = Timer.scheduledTimer(withTimeInterval: 0.016, repeats: true) { [weak self] t in
            Task { @MainActor in
                guard let self, let arr = self.recChats[rid], let i = arr.firstIndex(where: { $0.id == aid }) else { t.invalidate(); return }
                if self.recChats[rid]![i].revealed >= self.recChats[rid]![i].full.count {
                    t.invalidate(); self.recChats[rid]![i].phase = .done; self.saveRecChats(); return
                }
                self.recChats[rid]![i].revealed = min(self.recChats[rid]![i].full.count, self.recChats[rid]![i].revealed + 3)
            }
        }
    }

    private func patchRec(_ rid: String, _ id: UUID, _ f: (inout RecAskMsg) -> Void) {
        guard var arr = recChats[rid], let i = arr.firstIndex(where: { $0.id == id }) else { return }
        f(&arr[i]); recChats[rid] = arr
    }

    /// 点本场引用：切到逐句转录、定位到该时间点并跳播。
    func openRecCite(time: Double) {
        tab = .transcript
        let hit = lines.first(where: { $0.start <= time && time < $0.end })
            ?? lines.min(by: { abs(($0.start + $0.end)/2 - time) < abs(($1.start + $1.end)/2 - time) })
        scrollToLine = hit?.id
        seek(to: time)
    }

    // MARK: 导入

    func openImport() { importItems = []; importing = false; importOpen = true }
    func cancelImport() { if !importing { importOpen = false; importItems = [] } }
    func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .mp3, .wav, .aiff]
        if panel.runModal() == .OK {
            let have = Set(importItems.map { $0.url })
            importItems.append(contentsOf: panel.urls.filter { !have.contains($0) }
                .map { ImportItem(url: $0, name: $0.lastPathComponent, status: .queued) })
        }
    }
    func removeImport(_ id: UUID) { if !importing { importItems.removeAll { $0.id == id } } }

    /// 导入：立即入列 + 关闭弹窗，转写/索引/摘要全部放后台异步进行（适合批量迁移，不再卡等）。
    func startImport() {
        guard !importItems.isEmpty, vaultURL() != nil else { return }
        let queued = importItems.map {
            var it = ImportItem(url: $0.url, name: $0.name, status: .queued)
            it.source = $0.source; it.title = $0.title   // 保留来源/标题，别在重建时丢
            return it
        }
        importItems = []; importOpen = false; importing = false
        enqueueIngest(queued)
        app?.toast("已加入 \(queued.count) 个文件，正在后台转写…")
    }

    // MARK: 转写队列（导入 / 录音 / 重试共用）

    /// 转写并发上限：后端只剩云端（MOSS / 在线 whisper，本地 WhisperKit 已移除）→ 固定 2 条并行。
    private var maxIngestConcurrency: Int { 2 }

    /// 排进转写队列：立即返回，后台按并发上限自动取活。
    /// 录音（`enqueueRecording`）与导入共用同一条队列 → 录音停了就能马上开下一场，转写在后台排着。
    func enqueueIngest(_ items: [ImportItem]) {
        for it in items where !pendingImports.contains(where: { $0.id == it.id }) {
            pendingImports.append(it)
        }
        ingestQueue.append(contentsOf: items)
        pumpIngestQueue()
    }

    /// 等到有并发位再放行。给「合并录音」这类必须同步等结果（拿到成败才能决定是否归档原录音）
    /// 的路径用：既保留 await 语义，又不越过 maxIngestConcurrency 叠加负载。
    private func awaitIngestSlot() async {
        while ingestRunning >= maxIngestConcurrency {
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
    }

    private func pumpIngestQueue() {
        while ingestRunning < maxIngestConcurrency, !ingestQueue.isEmpty {
            let p = ingestQueue.removeFirst()
            ingestRunning += 1
            Task {
                await ingestOne(p)
                ingestRunning -= 1
                if ingestQueue.isEmpty && ingestRunning == 0 {
                    // 队列排空才汇报，避免每条都刷一次 toast
                    let failed = pendingImports.filter { $0.status == .failed }.count
                    app?.toast(failed == 0 ? "转写入库完成" : "转写完成，\(failed) 条失败（点失败项可重试）")
                } else {
                    pumpIngestQueue()   // 腾出的并发位立刻补活
                }
            }
        }
    }

    /// 会议录音收尾完成 → 排队转写，**立刻返回**（录音状态机随即回 idle，可以马上开下一场）。
    /// 混音+分轨先搬出 tmp 到 App Support：排队期间可能已在录下一场，留在 tmp 有被系统清掉的风险。
    /// 转写失败时该项留在录音库顶部，可重试 / Finder 取回，**音频不丢**。
    func enqueueRecording(mixed: URL, mic: URL?, sys: URL?, title: String?, meetCode: String? = nil) {
        let safeMixed = Self.stashAudio(mixed, into: Self.pendingRecordingsDir)
        let name = (title?.isEmpty == false) ? title! : safeMixed.deletingPathExtension().lastPathComponent
        var item = ImportItem(url: safeMixed, name: name, status: .queued)
        item.source = "meeting"
        item.title = (title?.isEmpty == false) ? title : nil
        item.micURL = mic.map { Self.stashAudio($0, into: Self.pendingRecordingsDir) }
        item.sysURL = sys.map { Self.stashAudio($0, into: Self.pendingRecordingsDir) }
        // 会议名写成 sidecar：排队期间 App 退出后靠它恢复标题（否则重试只能落回文件名）。
        if let t = item.title { try? t.write(to: Self.titleSidecar(for: safeMixed), atomically: true, encoding: .utf8) }
        item.meetCode = meetCode
        if let c = meetCode { try? c.write(to: Self.meetSidecar(for: safeMixed), atomically: true, encoding: .utf8) }
        enqueueIngest([item])
    }

    /// 「关联日历日程」开关键（SettingsModel 写、这里读）。
    static let calendarLinkKey = "resound.toggle.calendarlink"
    private static let pendingRecordingsDir = "pending-recordings"
    private nonisolated static func titleSidecar(for audio: URL) -> URL {
        audio.appendingPathExtension("title")
    }
    private nonisolated static func meetSidecar(for audio: URL) -> URL {
        audio.appendingPathExtension("meet")
    }
    private nonisolated static func loadMeetCode(for audio: URL) -> String? {
        let code = (try? String(contentsOf: meetSidecar(for: audio), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return code?.isEmpty == false ? code : nil
    }
    /// Persisted `IngestPipeline.Plan` of a pending meeting recording: survives an app quit, so a
    /// recovered retry resumes into the same vault dir instead of creating a duplicate recording.
    private nonisolated static func planSidecar(for audio: URL) -> URL {
        audio.appendingPathExtension("ingest")
    }
    private nonisolated static func loadPlan(for audio: URL) -> IngestPipeline.Plan? {
        guard let data = try? Data(contentsOf: planSidecar(for: audio)) else { return nil }
        return try? JSONDecoder().decode(IngestPipeline.Plan.self, from: data)
    }
    private nonisolated static func savePlan(_ plan: IngestPipeline.Plan, for audio: URL) {
        // Default date encoding keeps sub-second precision, so year/month dir == the id's stamp.
        try? JSONEncoder().encode(plan).write(to: planSidecar(for: audio), options: .atomic)
    }
    private nonisolated static func samePath(_ a: URL?, _ b: URL) -> Bool {
        a?.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// 回收只在进程内跑一次：调用点是主窗口 onAppear，而关窗后从菜单栏重开会再次触发——
    /// 那时队列里的录音正在转写，再扫一遍会删掉它们的分轨（2026-10-30 MOSS 超时后回退 whisper
    /// 找不到 -mic.wav / -sys.wav 即此因）。
    private var didRecoverOrphans = false

    /// 启动时回收孤儿录音：`pendingImports` 是内存态，排队/转写途中退出 App 就丢了登记，
    /// 而音频还躺在 App Support/pending-recordings 里——用户看不见就等于丢了。这里扫出来
    /// 登记成可重试的失败项（分轨按 v1 约定清掉，重试只走混音）。
    func recoverOrphanRecordings() {
        guard !didRecoverOrphans else { return }
        didRecoverOrphans = true
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Resound/\(Self.pendingRecordingsDir)", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: base, includingPropertiesForKeys: nil) else { return }
        var found = 0
        for f in files.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let name = f.lastPathComponent
            if name.hasSuffix(".title") || name.hasSuffix(".ingest") || name.hasSuffix(".meet") { continue }   // sidecar，跟着混音一起处理
            if name.hasSuffix("-mic.wav") || name.hasSuffix("-sys.wav") {  // 分轨：清掉（在队列里的除外）
                let inFlight = pendingImports.contains { Self.samePath($0.micURL, f) || Self.samePath($0.sysURL, f) }
                if !inFlight { try? FileManager.default.removeItem(at: f) }
                continue
            }
            guard !pendingImports.contains(where: { Self.samePath($0.url, f) }) else { continue }
            let sidecar = Self.titleSidecar(for: f)
            let title = (try? String(contentsOf: sidecar, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var item = ImportItem(url: f, name: (title?.isEmpty == false) ? title! : f.deletingPathExtension().lastPathComponent,
                                  status: .failed)
            item.source = "meeting"
            item.title = (title?.isEmpty == false) ? title : nil
            item.plan = Self.loadPlan(for: f)
            item.meetCode = Self.loadMeetCode(for: f)
            item.error = "上次退出前未完成转写（音频已保住，点重试即可）"
            if let plan = item.plan, let vault = vaultURL(),
               FileManager.default.fileExists(atPath: IngestPipeline(vaultRoot: vault).recordingDir(for: plan)
                   .appendingPathComponent("recording.yaml").path) {
                item.error = "已入库但索引未完成（点重试只补索引，不会重复入库）"
            }
            pendingImports.append(item)
            found += 1
        }
        if found > 0 {
            AppLog.log("♻️ 回收 \(found) 条未完成转写的录音（App Support/pending-recordings）")
            app?.toast("有 \(found) 条录音上次未完成转写，已放在录音库顶部可重试")
        }
    }

    /// 单个文件的转写→入库→后台识别。失败：把原因写进该项（UI 显示/重试用）+ 落盘日志，**不丢占位**。
    /// 既给 `startImport` 批量调用，也给 `retryImport`、录音兜底（`recordFailedRecording`）复用。
    private func ingestOne(_ p: ImportItem) async {
        guard let vault = vaultURL() else {
            setPendingStatus(p.id, .failed)
            setPendingError(p.id, "未设置录音库路径（去 设置 配置 vault 后重试）")
            return
        }
        let cfg = try? Config.load()
        setPendingStatus(p.id, .transcribing); setPendingError(p.id, nil)
        // 会议录音分轨齐全 → 分开转录合并（dual-track spec）；缺轨/导入文件 → 单文件转录
        let tracks: (mic: URL, sys: URL)? = { if let m = p.micURL, let s = p.sysURL { return (m, s) }; return nil }()
        // Bind this audio to one vault id before anything is written, and keep that binding across
        // retries / app restarts. Without it every retry minted a new timestamped id: an index failure
        // after a finished ingest, or a quit mid-transcription, produced a second recording of the same meeting.
        let pipeline = IngestPipeline(vaultRoot: vault)
        let plan = pendingImports.first(where: { $0.id == p.id })?.plan
            ?? (p.source == "meeting" ? Self.loadPlan(for: p.url) : nil)
            ?? pipeline.plan(audioPath: p.url, title: p.title, source: p.source)
        if let i = pendingImports.firstIndex(where: { $0.id == p.id }) { pendingImports[i].plan = plan }
        if p.source == "meeting" { Self.savePlan(plan, for: p.url) }
        let planDir = pipeline.recordingDir(for: plan)
        do {
            let out: IngestPipeline.Output
            if FileManager.default.fileExists(atPath: planDir.appendingPathComponent("recording.yaml").path) {
                // Ingest already finished on an earlier attempt (it was the indexing that failed): only re-index.
                AppLog.log("↩️ 「\(p.name)」已入库（\(plan.id)），重试只补索引，不重复入库")
                out = IngestPipeline.Output(recordingDir: planDir, id: plan.id)
            } else {
                out = try await pipeline
                    .ingest(audioPath: p.url, tracks: tracks, title: p.title, source: p.source, tags: [],
                            language: "zh", hints: [], push: false, plan: plan,
                            onNetworkWait: { [weak self] waiting in
                                Task { @MainActor in self?.setPendingStatus(p.id, waiting ? .waitingNetwork : .transcribing) }
                            })
            }
            // 日历关联放在建索引前：标题若从默认名换成日程名，索引镜像拿到的就是新标题。
            if p.source == "meeting", UserDefaults.standard.object(forKey: Self.calendarLinkKey) as? Bool ?? true {
                CalendarLinker.linkNewRecording(dir: out.recordingDir,
                                                meetCode: p.meetCode ?? Self.loadMeetCode(for: p.url))
            }
            if let cfg {
                // labelSpeakers:false——随后的 diarization worker 会重算并覆盖 chunk 说话人，
                // 这里再标注是纯浪费的整段解码+提声纹。
                try await IndexPipeline(config: cfg).indexRecording(
                    recDir: out.recordingDir, indexPath: defaultIndexPath(), labelSpeakers: false)
            }
            // 转录+入库完成即露出录音：可读/可搜/可问答。说话人识别+摘要后台串行补，
            // 期间该条显示「识别说话人中…」。摘要放识别之后→摘要自带真名。
            // 注：「说话人识别占导入 ~80%」是 whisper+Sortformer 时代的旧结论，已过时——
            // MOSS 路径下 diar 由转写一次产出，命名只做 CAM++ 声纹（20min 会实测 3.6s，占 0.8%）。
            // 真瓶颈是 MOSS GPU 推理（占 77%），见 DECISIONS 2026-07-28「转录耗时分析」。
            autoPushVault(p.source == "meeting" ? "rec: 会议录音 \(out.id)" : "rec: 导入 \(p.name)")
            // 录音（meeting）的待转写混音+分轨存在 App Support，成功入库后清掉，避免堆垃圾。
            if p.source == "meeting" {
                for u in [p.url, p.micURL, p.sysURL, Self.titleSidecar(for: p.url), Self.planSidecar(for: p.url),
                          Self.meetSidecar(for: p.url)].compactMap({ $0 }) {
                    try? FileManager.default.removeItem(at: u)
                }
            }
            pendingImports.removeAll { $0.id == p.id }   // 真录音已生成，移除占位
            // 增量插入这一条（免每个文件都全量扫盘 reload；文件夹/声纹库导入时不变，无需重扫）。
            if let sum = loadRecordingSummary(dir: out.recordingDir) {
                insertRecording(sum)
                enqueueSpeakerID(sum)
            }
        } catch {
            AppLog.error("转写入库失败「\(p.name)」(\(p.url.path))", error)
            setPendingStatus(p.id, .failed)
            let ingested = FileManager.default.fileExists(atPath: planDir.appendingPathComponent("recording.yaml").path)
            setPendingError(p.id, ingested
                ? "已入库，索引失败（点重试只补索引，不会重复入库）：\(error)"
                : String(describing: error))
            // v1：失败重试只保混音——分轨清掉避免堆积（见 dual-track spec「失败重试路径」）
            if p.source == "meeting" {
                for u in [p.micURL, p.sysURL].compactMap({ $0 }) { try? FileManager.default.removeItem(at: u) }
                if let i = pendingImports.firstIndex(where: { $0.id == p.id }) {
                    pendingImports[i].micURL = nil; pendingImports[i].sysURL = nil
                }
            }
        }
    }

    /// 重试一个失败项（原地重跑同一文件）。
    func retryImport(_ id: UUID) {
        guard let p = pendingImports.first(where: { $0.id == id }), p.status == .failed else { return }
        guard FileManager.default.fileExists(atPath: p.url.path) else {
            app?.toast("源音频已不在原位置，无法重试：\(p.url.lastPathComponent)"); return
        }
        app?.toast("重新转写「\(p.name)」…")
        setPendingStatus(p.id, .queued); setPendingError(p.id, nil)
        ingestQueue.append(p)   // 走同一条队列：与其它在跑的转写共用并发上限，不叠加负载
        pumpIngestQueue()
    }

    /// 在 Finder 中显示该项音频（失败时取回/另存原始录音）。
    func revealImport(_ id: UUID) {
        guard let p = pendingImports.first(where: { $0.id == id }) else { return }
        guard FileManager.default.fileExists(atPath: p.url.path) else {
            app?.toast("音频文件已不在：\(p.url.path)"); return
        }
        NSWorkspace.shared.activateFileViewerSelecting([p.url])
    }

    /// 录音收尾失败兜底（拿不到混音时）：把手上的音频登记成失败占位，复用导入失败行的「重试 / Finder 取回」。
    func recordFailedRecording(url: URL, title: String?, error: String) {
        let safe = Self.stashAudio(url, into: "failed-recordings")   // 临时文件 → App Support，免被系统清掉
        let name = (title?.isEmpty == false ? title! : safe.deletingPathExtension().lastPathComponent)
        var item = ImportItem(url: safe, name: name, status: .failed)
        item.error = error; item.source = "meeting"
        item.title = (title?.isEmpty == false) ? title : nil   // 重试时把会议名传进 ingest，别落回文件名 id
        pendingImports.append(item)
        AppLog.log("⚠️ 录音转写失败，音频已抢救到：\(safe.path)")
    }

    /// 把临时目录里的音频搬到 App Support/Resound/<sub>/（系统不会清），返回新位置。
    /// 搬动失败则退回原 url（至少暂时还在临时目录）。待转写的录音必须走这里——排队期间
    /// 可能已经在录下一场了，音频留在 tmp 有被系统清掉的风险。
    private nonisolated static func stashAudio(_ src: URL, into sub: String) -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Resound/\(sub)", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let dest = base.appendingPathComponent("\(Int(Date().timeIntervalSince1970))-\(src.lastPathComponent)")
        do { try FileManager.default.moveItem(at: src, to: dest); return dest }
        catch { return src }
    }

    private func setPendingStatus(_ id: UUID, _ s: ImportItem.Status) {
        if let i = pendingImports.firstIndex(where: { $0.id == id }) { pendingImports[i].status = s }
    }
    private func setPendingError(_ id: UUID, _ msg: String?) {
        if let i = pendingImports.firstIndex(where: { $0.id == id }) { pendingImports[i].error = msg }
    }
    /// 移除占位行。会议录音的占位是它在 UI 里的唯一登记，若把音频留在 pending-recordings，
    /// 下次启动 `recoverOrphanRecordings` 又会把它捞回来 → 用户点了「移除」却移不掉。
    /// 故搬去 failed-recordings（不再被回收扫到）而**不是删掉**——不主动销毁录好的会议，仍可从 Finder 取回。
    func dismissPending(_ id: UUID) {
        if let p = pendingImports.first(where: { $0.id == id }), p.source == "meeting",
           FileManager.default.fileExists(atPath: p.url.path) {
            let moved = Self.stashAudio(p.url, into: "failed-recordings")
            try? FileManager.default.removeItem(at: Self.titleSidecar(for: p.url))
            try? FileManager.default.removeItem(at: Self.planSidecar(for: p.url))
            for u in [p.micURL, p.sysURL].compactMap({ $0 }) { try? FileManager.default.removeItem(at: u) }
            AppLog.log("🗃️ 已从列表移除录音「\(p.name)」，音频归置到：\(moved.path)")
        }
        pendingImports.removeAll { $0.id == id }
    }

    // MARK: 播放器

    /// 懒解码：首次播放/跳转时才在后台解码音频（避免点开录音时同步解码长音频卡顿），
    /// 解码期间 `decodingAudio=true`（播放键转圈），完成后回主线程执行 `then` 真正播放。
    private func withPlayer(_ then: @escaping (AVAudioPlayer) -> Void) {
        if let p = player { then(p); return }
        guard let rec = selected, !decodingAudio else { return }
        decodingAudio = true
        let token = detailToken
        Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            let p = try? AVAudioPlayer(contentsOf: rec.audioURL)
            p?.prepareToPlay()
            await MainActor.run {
                self.decodingAudio = false
                guard self.detailToken == token, let p else { return }   // 切走了就别播
                self.player = p
                if p.duration > 0 { self.duration = p.duration }
                then(p)
            }
        }
    }

    func togglePlay() {
        clearSample()
        if let p = player, p.isPlaying { p.pause(); isPlaying = false; stopTimer(); return }
        withPlayer { p in
            if self.currentTime >= self.duration { p.currentTime = 0; self.currentTime = 0 }
            p.play(); self.isPlaying = true; self.startTimer()
        }
    }
    func seek(to time: Double) {
        clearSample()
        withPlayer { p in
            p.currentTime = max(0, min(time, p.duration)); self.currentTime = p.currentTime
            if !p.isPlaying { p.play(); self.isPlaying = true; self.startTimer() }
        }
    }

    /// 试听某说话人最长的一段（用于标注前快速辨认）。
    func playSpeakerSample(_ label: String) {
        if let p = player, samplingSpeaker == label, p.isPlaying {
            p.pause(); isPlaying = false; clearSample(); stopTimer(); return
        }
        let segs = diarSpans.filter { $0.speaker == label }
        guard let best = segs.max(by: { ($0.end - $0.start) < ($1.end - $1.start) }) else { return }
        withPlayer { p in
            self.samplingSpeaker = label
            self.stopAt = min(best.end, p.duration)
            p.currentTime = max(0, min(best.start, p.duration)); self.currentTime = p.currentTime
            p.play(); self.isPlaying = true; self.startTimer()
        }
    }
    private func clearSample() { stopAt = nil; samplingSpeaker = nil }

    func scrubBegan() { clearSample(); scrubbing = true }
    func scrub(to time: Double) { if scrubbing { currentTime = max(0, min(time, duration)); syncActiveLine(currentTime) } }
    func scrubEnded(to time: Double) {
        scrubbing = false
        player?.currentTime = max(0, min(time, duration)); currentTime = player?.currentTime ?? time
        syncActiveLine(currentTime)
    }
    func stopPlayer() { clearSample(); player?.stop(); player = nil; isPlaying = false; stopTimer() }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let p = self.player, !self.scrubbing else { return }
                self.currentTime = p.currentTime            // 走 playhead，只刷新播放条，不重算转录
                self.syncActiveLine(p.currentTime)          // 仅跨行时才发布 → 转录列表很少重绘
                if let stop = self.stopAt, p.currentTime >= stop {   // 试听片段到点自动停
                    p.pause(); self.isPlaying = false; self.clearSample(); self.stopTimer(); return
                }
                if !p.isPlaying { self.isPlaying = false; self.stopTimer() }
            }
        }
    }
    private func stopTimer() { timer?.invalidate(); timer = nil }

    /// 当前时间所在的转录行（二分：start<=t 的最后一行，命中 [start,end) 才算 active，与旧逐行高亮一致）。
    private func lineID(at t: Double) -> Int? {
        guard !lines.isEmpty else { return nil }
        var lo = 0, hi = lines.count - 1, idx = -1
        while lo <= hi { let m = (lo + hi) / 2; if lines[m].start <= t { idx = m; lo = m + 1 } else { hi = m - 1 } }
        guard idx >= 0 else { return nil }
        return t < lines[idx].end ? lines[idx].id : nil
    }
    private func syncActiveLine(_ t: Double) {
        let id = lineID(at: t)
        if id != activeLineID { activeLineID = id }
    }
}
