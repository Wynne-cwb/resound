# 决策 & 已完成实践日志 (DECISIONS)

> 增长型日志：定下的选型/参数/结论 + 已完成功能 + 关键踩坑。带日期，别删历史。
> 当前快照看 [STATE.md](STATE.md)。

---

## 说话人识别三问题诊断 + 声纹库第二次清空（2026-11-02）

**用户反馈**：①短时间多人接话被并进一个片段、归为一人 ②未标注的人基本会被标成某个已识别的人 ③仍有认错人，疑阈值没调好。

**取证（真实数据，未改代码）**：
- **声纹库（②③主因）**：`speaker_refs` 58 人，两两 1653 对里 cos>0.5 有 184 对、>0.6 有 59 对；每人与「最像的他人」cos **中位 0.65**，而 MOSS 命名门 `SpeakerMatcher(tauAbs: 0.5)`、`tauMargin=0`（[MossSpeakers.swift:113](../Sources/ResoundCore/MossSpeakers.swift)）。开集识别下库越大，陌生声音越容易在某人身上过 0.5。Ben–GGBond 0.736（即 06-23 的 Ben→GGBond 误配）；库里还有 `CR`（代码里 `speakerFix` 已注明 CR=GGbond 误标），10/22 EU region 评审被它认领 1203s。半数以上的人只有 5 个样本。**07-24 清过一次库，3 个月后又回到同等污染度**→光清库不够，流程本身会再污染。
- **短标签硬配名**：命名不看证据量，6–19s 的 MOSS 标签照样按 0.5 配名（10/30 Team Sprite P2_S07 12s→Boyd、P1_S03 19s→Leeyo；10/22 评审 P1_S07 6s→Fate）。
- **注册卫生**：改名「记住声音」不做 VAD 去静音；`mergeASRSegments` 只按 gap<1s 拼该人的段，会把中间别人的短插话一起拼进样本；增量守门 `mergeGuard=0.45` 偏松。
- **①是 MOSS 自身**：4 场录音核对 moss-diar / transcript / diarization 三者 1:1 对齐，下游把不同标签误并成同一人导致相邻段合并仅 1/103、1/180、2/82、0/198。MOSS 片段 p50≈5s、p90≈14s、max 24s；>30min 分片后每片独立标签。MOSS 无词级时间戳，切长段只能「CAM++ 滑窗检测换人 + 就近句末标点 + 按字数估时」，误差约 0.5–1s。

**本次动作（用户拍板「先清库重标，复查后再下结论」）**：`.dump speaker_refs` 备份到 `experiments/moss-eval/speaker_refs.backup-20261102-100034.sql`（gitignored），校验 58=58 且还原到临时库成功后 `DELETE FROM speaker_refs`（只动此表，chunks 5991 行未动；各录音 diarization.json 里的旧名字保留）。生成重标参考文档（按 App 列表的文件夹顺序 + 组内时间升序，每人时长/首次出现/最长 3 段原文+时间点，<20s 标 ⚠️）。

**同日续：用 1 on 1 重建声纹库（用户：「1 on 1 基本准，直接做」）**：
- 新增 CLI `speaker-rebuild`（[SpeakerRebuild.swift](../Sources/ResoundCore/SpeakerRebuild.swift)）：plan JSON 给录音 id + 「diarization 标签→真名」；取样只在同一说话人连续 run 内、其自身分段区间的 VAD 有声部分（不跨别人插话拼窗），3–10s 窗、每录音每人最长 8 窗；每录音每人先求录音级质心，跨录音 leave-one-out cos < 0.5 整条剔除；输出 genuine/impostor 分布与参考两两相似度；`--dry-run` 只报告。
- plan：6 个「1 on 1 with X」文件夹 59 条，Wynne→Wynne、其余最长标签→文件夹对应人（HRBP=Abby，用户告知）；两处纠正：10-30 Jerry 1on1 对方旧标 `Lex`→Jerry，HRBP 场 `说话人1`→Abby。
- 结果：**59 条全部通过一致性，0 剔除**（LOO 最低 0.63/Hydra，Wynne 59 条 min 0.77）。写入 7 人：Wynne 472 / Jerry 128 / GGBond 96 / Tao 88 / Ben 74 / Hydra 62 / Abby 8 窗。
- **阈值标定（录音级质心，即 MOSS 命名同口径）**：本人 genuine n=116 min 0.63 / p5 0.76 / 中位 0.86；他人 impostor n=702 中位 0.41 / p95 0.58 / max 0.70。干净库下 Ben–GGBond 参考仍 0.703、Tao–Wynne 0.617 → **0.5 门放过 >5% 的他人；且同性别相近嗓音仅靠绝对门分不开，必须加 margin 门**。注意 impostor 只覆盖库内 7 人互比，未注册陌生人的分布要拿多人会再测。
- 已知限制：CAM++ 在本录音链路下不同人可到 0.70（可能有同一麦克风/房间的信道成分）。

**同日续 2：收紧匹配（用户拍板「收紧」）**：
- `speaker-rebuild --dry-run` 加「匹配规则模拟」：对每条 1 on 1 的录音级质心，closed-set（参考质心排除本条）看认对/认错/拒识，open-set（参考排除本人＝模拟未注册者）看误认；证据取 8/2/1 窗。结果（证据 8 窗）：0.50/0 → 未注册误认 **70.4%**；0.60/0 → 20.0%；0.60/0.10 → 13.0%；0.65/0.10 → 7.0%（认对 99.1%）；**0.70/0.10 → 0.9%（认对 98.3%、拒识 1.7%、认错 0%）**。证据 1 窗时 0.70/0.10 拒识升到 6.1%、误认 0%。
- **决策：簇/标签级命名统一用 `SpeakerMatchPolicy`（[SpeakerID.swift](../Sources/ResoundCore/SpeakerID.swift)）= tauAbs 0.70 + tauMargin 0.10 + 有声证据 ≥6s 才自动命名**。依据=上面模拟 + 「质量>速度 / 宁匿名不误配」。接入：MOSS 标签命名、diar 簇命名、`reidentifySpeakers` 堆命名（原来默认 0.35！）、`reassignBySpeakerprint` 第二票（原 0.6/0.10）。逐窗路径（`identifySpeakers` 0.35、IndexPipeline 逐窗标注）粒度不同、未标定，**未改**。MOSS 命名对未过门/证据不足的标签打日志（最像者 cos / margin）。
- **验证**（临时 vault + 索引副本跑 `speaker-identify`，真实数据未动）：1 on 1 三条全对（Tao 0.91 / Abby 0.97 / Jerry 0.74——10-30 那条旧标 Lex 自动纠正）；EU region 评审 11 人全落匿名（旧标 CR/Fate/Neo/Boyd… 全是库里的错配，最像者 cos 0.25–0.59）；Platform 周会只认出 Wynne（0.72），主讲 Mason 未注册→匿名；Team Sprite 只认出 Wynne（0.87），旧标 Jerry 的 P2_S03（27s）cos 0.65/margin 0.33 未过门→匿名（多人会房间声学下本人分数偏低，代价可接受，命名一次后库会补上该声学条件）。

**同日续 3：旧多人会重置（用户：「备份后重置」，并会全部手动重标）**：
- 备份 `~/Library/Application Support/Resound/backups/speaker-reset-20261102-112207`（83 个 diarization.json，cmp 逐字节一致；`chunks-person.csv` 4238 行；`ids.json`）。参数化 `update chunks set person_id=NULL where recording_id=?` 清掉 83 条的 4065 个旧名（1 on 1 的 1452 段未动）→ 新 CLI `speaker-identify --id` 逐条重命名，0 失败。
- **踩坑**：5 条非 MOSS 录音走 diar 路径，其中 4 条「合并后仍 4 簇」回退**逐窗法**，逐窗 `SpeakerMatcher()` 默认 0.35 → 又冒出 Abby/Hydra/Jerry 4003s 等误配。**修**：逐窗路径也改用 `SpeakerMatchPolicy`（单窗 0.70/0.10 在标定中误认 0%），清掉这 5 条的 290 个 chunk 名后重跑 → 只剩 Wynne/Ben 两处高置信命名。代价：这几条 whisper 回退录音里 Wynne 本人也多落匿名（逐窗短证据 + whisper 碎段），可接受，或日后用 MOSS 重转录。
- 结果：83 条里 45 条带自动名字，只有 Wynne 43 / GGBond 7 / Ben 4 / Tao 3 / Jerry 3，其余全部「说话人N」。

**待复查后定的候选修法**：①收紧匹配：提 tauAbs + 加 margin 门 + 证据时长下限（不足不自动命名）②注册卫生：VAD + 只取本人连续段 + 收紧守门 ③阈值用用户确认过的录音标定 genuine/impostor 分布再定 ④长段滑窗切分（单独做，先拿用户例子验）。
## 新方向立项：Google Meet 云端摄取 + 管线上云（2026-09-29）

**触发**：用户提出三条需求——①会议主要都用 Google Meet ②想把转录/校对流程承接成 Meet 的插件或 App（不确定 Meet 有什么承接方式）③上云但只上传转录文本、不上传语音。

### 调研：Meet 官方承接方式盘点（2026-09 查证）

- **Meet Add-on（插件）**：只是 UI 容器（侧栏/主舞台），**拿不到音频和字幕流** → 做不了转录承接，不立项。
- **Meet Media API**（实时音频）：**Developer Preview**，条款禁止用于公开产品 → 不可依赖。
- **Meet REST API Conference Records**：会后 `transcripts.entries`（说话人+时间戳+语言码），**30 天后过期**；转录 Doc 落组织者 Drive 长期保留 → ✅ 正解。
- **原生转录**：需 Workspace Business Standard+ / Enterprise / Education Plus / Individual；recurring 会议可预配自动转录；2026-05 起管理员可强制参会者显式同意（默认关）。
- Chrome 扩展（脆弱）、第三方 bot（音频进第三方）→ 排除。

### 决策（与用户逐条确认）

1. **形态 = 云端摄取服务 + 云端管线 + Web/Slack 入口**，不做 Meet 插件、不做云端 App。
2. **转录 = Google 原生**：音频不出 Google，天然满足「只传文本不传语音」；Meet 场景下本地音频链路（双路录音/VAD/归一/MOSS/CAM++）整体退役，说话人来自 Google 账号身份。
3. **质量先 A/B 实测再定**（用户拍板）：Google ASR 可能不如 MOSS（中英混杂术语），拿真实会四维对比（术语错听/说话人归属/时间戳粒度/繁简），可接受才动工。
4. **团队多用户起步**（用户拍板）：每用户 OAuth（Workspace Internal 应用，免 Marketplace 审核），会议文本进各自知识库；跨人共享库后置。
5. **Mac App 保留，双轨并行**（用户拍板）：非 Meet 场景 + 历史数据继续走现有链路。

### 关键工程判断

ResoundCore **后半段是纯 Swift + SQLite(FTS5/sqlite-vec)，Linux 云端可直接复用**（ZhConverter/Glossary/TranscriptCorrector/Chunker/ContextualEnricher/EmbeddingClient/Index/Summarizer/QueryPlanner/Reranker/Synthesizer）；**不用搬** macOS/音频部分（AVFoundation/ScreenCaptureKit/WhisperKit/FluidAudio/sherpa-onnx）。新增的只有 Google OAuth + Calendar 会议发现 + Conference Records 拉取。

### 风险

Google ASR 质量（Phase 0 一票裁决）· 同事会议文本出 Google 域的合规（倾向部署公司基础设施）· 30 天窗口要求摄取及时可靠 · Workspace 版本不足则整条路不通。

详见 [spec](../superpowers/specs/2026-09-29-meet-cloud-ingest-design.md)。

---

## 摘要空白事故：`max_tokens` 被思维链吃光，空结果静默落盘（2026-08-31）

**触发**：用户报告两场会（07-31 Team Sprite / 08-28 A-Frontend）的摘要是空白。查下来 `summary.md` 是 **0 字节**，但 `transcript.json` 正常、无任何报错。

### 取证：不是生成失败，是模型只吐了思维链

用同参数重放 08-13 那场（同样 0 字节）：

| max_tokens | finish_reason | completion_tokens | 其中 reasoning | content |
|---|---|---|---|---|
| 3000（当时线上值） | **length** | 3000 | **3000（100%）** | **0 字** |
| 16000 | stop | 4981 | 2609 | 4884 字 |
| **不发送该字段** | stop | 8361 | 6478 | 3915 字 |

**根因链**：`deepseek-v4-pro` / `-flash` 都是推理模型，DeepSeek 把 `reasoning_content` 和 `content` 算进**同一份** `max_tokens` 预算 → 思考先花光 3000 → 正文一个字吐不出来 → **HTTP 仍是 200**，`content` 是空串 → [ChatClient](../Sources/ResoundCore/ChatClient.swift) 原样返回 → [IndexPipeline.summarizeRecording](../Sources/ResoundCore/IndexPipeline.swift) 不校验就 `write` → 0 字节文件，索引照常更新，UI 无任何异常标记。

**为什么是这个时间点爆发**：`summary-templates.json` 的「通用模板」在 **07-31 13:45** 换成 3427 字符的专业模板（多板块 + 表格 + 内部检查流程 + detailed 1000–2000 字），思维链随之变长，3000 的预算就此不够用。

**范围远大于「两条空白」**：模板换新后生成的 **17 条全部中招**——6 条 0 字节，另外 11 条是**句中硬切断的残缺纪要**（08-27 结尾停在「包括 Ticket、R4C、Source、Gowmos、Shopify 等，」），而这 11 条肉眼看「有内容」，是最隐蔽的部分。同一个 bug 还有两处早被误诊的表现：①[AutoClassifier](../Sources/ResoundCore/AutoClassifier.swift) 里「推理模型 temp 0 偶发返回空 → 重试一次」的注释，实为 `maxTokens: 200` 被思维链吃光；②`suggestMergedTitle` 给 60 token，**实测 100% 失败**、一直静默走 fallback 拼接原标题。

### 决策：删掉所有「按预计输出长度估的」`max_tokens`，并把截断当失败

**①不发送 `max_tokens`**（`Int? = nil`，nil 则不放进 payload）而不是改成某个大数字：服务端按模型上限放行，实测单次到 8361 token 未截；换 provider 也不会因为猜的数字被拒。**用户的判断是对的——这是一次请求就该完成的事，不需要循环重试或分片**。

**②截断必须抛错**（新增 `ChatError.truncated`）：`finish_reason == "length"` 或正文为空一律抛，绝不返回空串。这才是事故的真正教训——数值设错只是慢一点贵一点，**护栏缺失才让错误静默了三个月**。`ChatClient` 此前把 `finish_reason` 整个丢掉，等于把服务端明说的「我没说完」扔进垃圾桶。

**③`timeoutInterval` 120s → 300s**：非流式响应在生成完之前不回任何数据，等待间隔≈整次生成耗时。不限上限后实测单条摘要要 **105.7s**，120s 余量太薄。

**④`enrichAll` 单 chunk 降级不中断**（用户拍板）：contextual 是可选增强，此前 `try await` 在 TaskGroup 里，一次网络抖动就让整条录音索引失败；改为失败退化成「无上下文」+ 计数告警，空结果不入缓存（下次重建可再试）。

### 落地与验证

清掉 11 个调用点的估值（`60 / 200 / 500 / 1500 / 3000 / 4096 / 8192`）：QueryPlanner、MarkdownTidier、TranscriptCorrector、Synthesizer、ContextualEnricher、Summarizer×2、IndexPipeline×2、AutoClassifier×2、LibraryModel。逐点核过失败路径：QueryPlanner/MarkdownTidier 自带 catch 回退，TranscriptCorrector 每批 `try?` 不中断，AutoClassifier/标题合并上层 `try?` 走 fallback，摘要与 Ask 正是要让错误浮到 UI。

`swift build` 全绿。单条端到端验证 08-28：**0 字节 → 7578 字节（3364 字）、结尾完整**。17 条按各自原模板（15 条 general / 2 条 t1782268540）批量重跑。

**教训（下次遇到「AI 功能偶发返回空」先查这个）**：推理模型下，任何按「这个任务大概输出多长」估的 `max_tokens` 都是定时炸弹，且失效方式是静默的。**HTTP 200 不等于成功——要看 `finish_reason`**。

---

## 撤销「说话人名字自动进偏置词表」（2026-07-31）

**决策**：移除 2026-07-02 上的那个特性（见本文件同名旧条目），并清掉词表里已积累的人名。**依据（用户判断 + 代码证据）**：①收益模糊——人名进偏置只影响拼写，但说话人归属本身已由 diarization/声纹解决，转录里人名拼错的代价低；②代价确凿——名字无上限地往 glossary.txt 里堆，直接顶破 aihubmix whisper 的 896 **字节** prompt 上限，2026-07-03 那次「转录全挂 HTTP 500」就是它引入的回归；截断护栏（`cappedPrompt`）虽在，但**挤掉的是真正的产品/技术术语**——偏置额度被人名占了，是纯亏；③人名还污染了「设置 › 专有词表」这份用户手工维护的列表（52/110 条是人名，人得在里面翻找术语）。

**落地**：删 `Glossary.syncSpeakerNames`、删 `renameSpeakerInRecording` 里的 2.5 步同步块和它专用的 `vaultRoot` 参数（[SpeakerNaming.swift](../Sources/ResoundCore/SpeakerNaming.swift)，App 调用点同步简化）、删 CLI `sync-speaker-names` 及其注册、改掉 [OnlineTranscriber](../Sources/ResoundCore/OnlineTranscriber.swift) 里「自动加入的说话人名在后」这类过时注释（`cappedPrompt` **保留**——词表本身仍可能长）。README 双语删掉「命名的人名会自动加入专有词表」那句 + CLI 表那一行。

**数据清理**：vault `glossary.txt` 110 条 → 58 条，移除 52 条纯偏置人名。**判定人名靠索引取证而非拍脑袋**：`sqlite3 index.sqlite "select name from speaker_refs"` 拿到 46 个已注册说话人做对照，剩下的中文昵称（锐珊/凯哥/源神…）是用户手写但同样是人名。**保留 3 条带手写变体的人名**（`Christine = Question`、`Abby = Abi`、`聪哥 = 冲哥`，用户拍板）——它们是在修真实错听、有独立价值；`CR` 虽也在 speaker_refs 里但按术语（code review）保留。**验证**：`swift build` 全绿、`resound --help` 里 `sync-speaker-names` 已消失、全库 grep 无残留引用。

---

## MOSS 静默截断：分片阈值 80min→30min（推翻 07-28 的决策前提）+ 整合外部 PR #1（2026-07-29）

**触发**：外部贡献者 [PR #1](https://github.com/Wynne-cwb/resound/pull/1)（aniu201701，07-24 提）报告「80+ 分钟走 MOSS 必失败」，含 8 项修复。评估时做了全库取证，**结论比 PR 说的严重**。

### 取证：静默截断真实存在，且 30–70 分钟区间普遍中招

方法：全库 80 条录音，比对「音频时长」vs「transcript 末段时间戳」得覆盖率；对低覆盖的逐条测**转录结束点之后的音量** vs 会议中段音量——用来区分「真漏转」和「会议结束忘挂断的静音尾巴」。

| 覆盖率 | 音频 | 转录到 | 尾部 mean vs 中段 mean | 判定 |
|---|---|---|---|---|
| 48.8% | 56.4min | 27.5min | -25.9 vs -27.0 dB | **漏转 28.9min** |
| 64.1% | 68.3min | 43.8min | -27.2 vs **-44.7** dB（尾部更响） | **漏转 24.5min** |
| 68.0% | 58.8min | 40.0min | -25.5 vs -26.1 dB | **漏转 18.8min** |
| 74.7% | 59.6min | 44.5min | -37.4 vs -36.4 dB | **漏转 15.1min** |
| 79.8% | 58.3min | 46.5min | -21.5 vs -21.3 dB | **漏转 11.8min** |
| 86.2% | 23.4min | 20.2min | **-39.0 vs -24.1** dB（静 15dB） | 静音尾巴，**误报** |

**9 条确认漏转**（37.8–68.3min 区间），全部 `asr_model = moss-transcribe-diarize-0.9b`（非 `-chunked`）→ 都因 <80min 走了单次提交。1 条（23.4min）复核为静音尾巴。

**关键**：截断时 `segments` 非空、HTTP 200、无任何报错 → 入库、索引、摘要、问答全部照常跑完，**用户和代码都看不出异常**。79.8% 那条正是 STATE 里记着「58min 会议跑通全流程验证」的那场——当时以为验收通过，实际丢了 11.8 分钟人声。

### 决策：阈值 4800s(80min) → 1800s(30min)

**这直接推翻 07-28「按质量>速度暂不降默认阈值，先补重叠去重+短簇归并再开」的前提**——那条决策假设 80min 以下安全（依据「MOSS 官方设计 90 分钟」），于是把权衡看成「分片的碎片化代价（说话人 3→6、内容 -1.1%）vs 不分片零代价」。实测证明不分片的真实代价是**丢 12–51% 的内容**，量级完全不对等。**教训：把上游文档的设计上限当成自家实测边界，是没有证据的推断。**

阈值选 30min 而非更低：9 条真漏转样本全部 >37min，30min 有余量；而 23.4min 那条是误报，把它拖进分片只会白吃碎片化。影响面：全库 >30min 的 28 条（原走分片仅 4 条），新增 24 条走分片、每条 2–3 片。

### 从 PR 采纳（8 项）

1. **切片改 AVFoundation**（`M4AExporter(range:)` + `AVURLAsset.load(.duration)`），删掉 `ffmpegSlice`/`probeDuration`/`locateTool`。原实现硬依赖 brew 的 ffmpeg/ffprobe，且 `probeDuration` 是 `try?` 吞错——**没装 ffmpeg 的机器不会报「请装 ffmpeg」，而是静默退回单次提交然后被截断**，这是最隐蔽的一条失败路径。
2. **`MossError.empty`** 独立成错误类型：分片路径只跳过该片（`runChunk` 返回 nil）而非整条失败；部署自检把「合成静音跑通链路」判成成功。
3. **服务端降级解析** `_fallback_segments`：`parse_transcript` 出 0 段但 `text` 非空时，按 `[Sxx]` 切分、合并同说话人、超 120 字按句再切、时间戳按字符比例分摊。离线验证：149 字 4 段、时间戳单调不倒挂、覆盖到音频结尾、内容零丢失、空输入/无标签输入安全返回 `[]`。**⚠️ 需重新 `modal deploy` 才生效。残留缺口：模型输出连 `[Sxx]` 都没有时仍救不回。**
4. **在线转录不再有「必死」分支**：无 key → 直接走本地 WhisperKit；在线请求失败 → 回退本地。MOSS 失败本来就回退到这条路，这里再死就没兜底了。
5. **`MossDeployer` venv 同装 `fastapi`**（`modal deploy` 在本地执行 moss_modal.py，顶层 `import fastapi`，而 modal 包不依赖它）。
6. **CLI `index-prune`**：清索引里已不在 vault 的录音（归档/删目录后 `index` 增量重建不会删，残留 chunk 污染检索且跳转是死链）。实跑当前库 = 无残留。
7. **`bundle-app.sh` 随包分发 `libswiftCompatibilitySpan.dylib`** 并在签 App 前先签它（其 rpath 指向本机 Xcode 工具链，异机无 Xcode 起不来）。
8. **FluidAudio 版本约束**——已验证 `v0.15.4` 有 `Sources/FluidAudio/DownloadUtils.swift`、**`v0.15.5` 该文件 404 已移除**，而 `Diarizer.swift` 在用 `DownloadUtils.loadModels`。

### 与 PR 不同的三处取舍

- **保留我们的并发闸** `chunkConcurrency = 5`（PR 把所有片一次性 `addTask`，无上限）。Modal 按调用扩容但免费额度有限（本月已用 ~$14/$30）、并发过高会限流。
- **保留时间戳倒挂保护** `end: max(s.end, s.start) + offset`（PR 是裸 `s.end + offset`）；保留 07-28 那套上传/GPU 分离埋点（PR 的 `transcribeWhole` 没有）。
- **依赖锁法改了**：PR 用 `exact: "0.15.4"`（锁死，后续 patch 修复也进不来）。改为**上界约束 `"0.15.0"..<"0.15.5"`（问题精确始于 0.15.5）+ 把 `Package.resolved` 移出 `.gitignore`**。根因是 `Package.resolved` 被 ignore 了——Resound 是应用不是库，本该提交；不提交的后果是新用户 clone 后 fresh resolve 拉到未验证版本，**「clone 下来就编译不过」**。

### 存量数据（用户拍板：暂不动）

9 条漏转录音已入库，检索/问答/摘要都建立在残缺转录上。修复只保证**以后**的录音不再丢；这 9 条要 `retranscribe` 重跑才能补回，用户决定暂不处理。

**验收点（待实机）**：①转一条 30–70min 录音 → 日志出现「切 N 片并发」且覆盖率回到 ~100%；②`swift build` 后 `Package.resolved` 仍锁 0.15.4；③重新 `modal deploy` 后降级解析生效；④未配转写 key 时不再吃 401 而是走本地 WhisperKit；⑤`index-prune` 对归档后的库能清残留。

---

## 转写不再堵住录音：转写挪进后台队列，停录即可开下一场（2026-07-29）

**现象（用户报告）**：录完一场会、这场正在转录时，**没法接着立马录下一场**。

**根因**：`RecordingController` 是**单一 phase 状态机**，而「转写+建索引」整段被塞在 `.processing` 里（`stopAndIngest`）。三个入口全被它锁住：①顶栏「录音」按钮 `if rec.isIdle` 才渲染 → processing 时**按钮直接消失** ②菜单栏「立即开始录音」`.disabled(rec.isProcessing)` ③MeetWatcher 检测到新会议时 `phase == .processing` **直接 return，连弹窗都不弹 → 第二场会静默漏录**。而这个封锁窗口 = 0.40× 音频时长（见 2026-07-28 耗时分析），20min 会 = **8min 录不了**。

**关键观察：这是疏漏不是设计**——文件导入路径 `startImport` 早就是非阻塞的（排进 `pendingImports` 后台转写，UI 不锁），说话人识别+摘要也有现成的后台串行 worker（`enqueueSpeakerID`）。**只有录音这条路把转写绑死在状态机上**。所以修法是让录音复用导入那条队列，而不是新造机制。

**落地**：
- `RecordingController`：`.processing` → **`.finishing`**（只覆盖「停设备 + 对齐混音落盘」的秒级收尾），收尾完把音频交 `LibraryModel.enqueueRecording` 后**立刻回 `.idle`**。整个 ingest/index/git-push/失败兜底那 60 行从 controller 删除（本就与 `ingestOne` 重复）。`procStep`/`procLabels`/`addRecorded` 随之删掉（死代码）。
- `LibraryModel`：新增**统一转写队列** `ingestQueue` + `pumpIngestQueue()`，导入/录音/重试三条路共用。`ImportItem` 加 `micURL`/`sysURL` → 录音走队列也**保留分轨独立转录**（dual-track 能力不丢）。
- **并发上限（用户拍板）**：云端后端（`mossEnabled || transcribeOnline`）**2 条**，本地 WhisperKit **1 条**（多条抢 GPU/ANE 反而更慢）。每次取活时重算 → 设置里换后端立即生效。上限选 2 而非更高：MOSS 内部已有 5 并发分片，叠太多会顶到 Modal 免费额度。
- 「合并录音」必须同步等结果（成败决定是否归档原录音），故不入队列，改用 `awaitIngestSlot()` 等一个并发位再跑——保留 await 语义又不越过上限。
- `startRecording` 加**重入保护**（`guard phase == .idle || meetingDetected`）：并发门放开后，录音中再开一场会覆盖 `recorder`，把正在录的那场连引擎带音频一起丢掉。

**两个被改造放大的风险，一并堵掉**：
1. **音频留在 tmp 有被系统清的风险**（排队期间可能已在录下一场）→ `enqueueRecording` 用 `stashAudio` 把混音+分轨先搬到 `App Support/Resound/pending-recordings/`。
2. **`pendingImports` 是内存态，排队途中退出 App 就丢登记**（音频在磁盘却对用户不可见 = 等于丢）→ 新增 `recoverOrphanRecordings()`（启动时扫 pending-recordings，登记成可重试失败项）+ **会议名 sidecar**（`<audio>.wav.title`）：不写它的话恢复后标题只能落回文件名（还会撞 2026-07-07 那个「从 UUID 里抠出日期」的坑）。分轨按 v1 约定清掉，重试只走混音。
   - 配套：`dismissPending` 对会议录音**搬去 failed-recordings 而不是删**——既让「移除」真的生效（否则下次启动又被回收捞回来），又不主动销毁录好的会议，仍可 Finder 取回。

**取舍**：停录后仍有秒级 `.finishing` 不能开新录音（混音是流式的，很快）——没为省这几秒去做双录音并存，因为 `MeetingRecorder` 双实例（两个 AVAudioEngine + 两条 SCStream）的采集路径无法离线验证，风险远大于收益。

**验收点（待实机）**：①录完 A 立刻能点「录音」开 B，A 在录音库顶部显示「转写中…」；②A 转写中 Meet 检测到新会议**照常弹窗**（不再静默漏录）；③连开三场 → 第三条显示「排队等待转写…」，逐条转完；④转写途中退出 App → 重启后顶部出现「上次退出前未完成转写」且**标题是会议名不是文件名**，点重试能补回；⑤录音中再点「录音」→ toast「已在录音中」，正在录的那场不受影响；⑥导入/合并/失败重试零回归。

---

## 转录耗时分析：瓶颈是 MOSS GPU 推理（占 77%），不是说话人识别（2026-07-28）

**背景**：用户反馈"转录会议很慢"。按「性能优化先埋点」原则，先补齐分阶段埋点再实测，不猜。

**埋点**（本轮新增，永久保留）：`MossTranscriber.runSinglePass` 拆开「上传」vs「GPU 等待」（两种性质的等待）+ 轮询次数；`IngestPipeline` 的 VAD/归一/转录/校对；`IndexPipeline` 的说话人标注/contextual/embed；`MossSpeakers` 的解码/VAD/CAM++；`summarizeRecording` 的 LLM。CLI `retranscribe` 收尾打四阶段占比表 + 实时倍率。

**测量方法**：隔离测量——真录音目录拷到 `/tmp/resound-perf-vault` + `--index` 指向 scratch sqlite（缓存全冷，等价一场新会议），不碰真 vault/index。样本=当天真实会议「对齐性能优化 H2 的目标」20.1 min。

**实测（单片路径 = 现状）**：合计 **483.8s = 8.1 min，0.40× 音频时长**
| 阶段 | 耗时 | 占比 |
|---|---|---|
| 转录（MOSS + AI 校对） | 413.9s | **85.5%** |
| ├ VAD 门控 | 3.2s | 剪掉 170s 静音（省 14% GPU） |
| ├ 响度归一 | 0.9s | |
| ├ 上传（3.1MB） | 8.5s | |
| ├ **MOSS GPU 等待** | **371.4s** | **76.8%（全流程单一最大项）** |
| └ AI 校对（7 批 ×5 并发） | 29.0s | |
| 索引（contextual 20.4s + embed 7.9s） | 28.4s | 5.9% |
| 说话人识别（CAM++） | 3.6s | 0.8% |
| 摘要（LLM 单次调用） | 37.9s | 7.8% |

**关键结论 1：GPU 那 371s 里没有水分**。VAD 后语音 1038s × 实测 RTF 0.357 = 374s ≈ 实测 371s → **几乎全是纯推理，无排队/无冷启动/无轮询浪费**。所以调参（poll 间隔、超时、上传）都救不了，**只能靠并行**。轮询 10s 粒度只浪费 ≤10s（1.3%），不值得动。

**关键结论 2：旧结论「说话人识别占导入 ~80%」已过时**（那是 whisper+Sortformer 时代）。MOSS 路径下 diar 随转写一次产出，命名只剩 CAM++ 声纹 → **3.6s，占 0.8%**。已改掉 [LibraryModel.swift](../Sources/ResoundApp/LibraryModel.swift) 里那条误导注释。

**关键结论 3：分片并发是现成的 1.8× 提速，但要付质量代价**。`chunkThresholdSec=4800`(80min) 当初只为规避 MOSS 90min 上限，不是为提速。实测把阈值临时降到 10min（4 片 ×4.4min，5 并发）跑同一条录音：
- 转录 413.9s → **190.9s**；合计（不含摘要）483.8-37.9=445.9s → **227.5s**，即 **0.40× → 0.19×，20min 会议 8.1min → 4.4min**
- 单片 GPU 371s vs 分片 GPU wall ~150s。注意 **没到理论值 93s**（261s×0.357）——差的 ~50s 是新起 Modal 容器的冷启动税，**故片数越多收益递减**，不是线性。
- ✅ **跨片说话人自动合并确实工作**（此前 STATE 记的"需手动合并"过于悲观）：现有簇级质心 + cos>0.80 凝聚合并对标签名不敏感，实测 P1_S01+P2_S01+P3_S01+P4_S01 以 cos 0.89–0.93 全并成一人，主讲时长 815s vs 单片 814s 几乎一致。
- ⚠️ **代价一：说话人碎片化 3 人 → 6 人**。片边界切开的短附和各片独立编号、又太短不敢并（多出 19s/2s/2s 三个伪说话人）。
- ⚠️ **代价二：内容 -1.1%**（6621 → 6549 字，段数 275 → 234）。硬切边界处截断，无重叠切片。

**决策**：**暂不改默认阈值**。按项目原则「质量 > 速度」，1.8× 提速换 3→6 说话人碎片化 + 1% 内容损失，不能无脑开。**要开得先补两个护栏**：①重叠切片（overlap + 边界去重）治内容损失；②短簇（<5s）归并/丢弃治说话人碎片化。补齐后再降阈值，届时 20min 会议 4.4min、60min 会议约 8–10min（现状 24min）。

**次要杠杆（各省 ~20s，独立可做）**：contextual 上下文与摘要互不依赖却串行跑，可并行；两者都是纯 LLM 等待。

---

## MOSS 全库迁移：清库 → 73 条 retranscribe → chunked 集成主流水线（2026-07-24）

**背景**：07-22/23 才启用 MOSS，vault 里只有 2 条录音走了 MOSS，剩 73 条仍是老 whisper + FluidAudio diarization 流水线的产物。用户要求"能不能把这批老录音也全部换成 MOSS，同时把注册库脏 centroid 一次清理干净"。

**Step 1 — 注册库健康度审计（脏得没法救）**：直接从 `speaker_refs` 表读所有 37 个 centroid 两两算余弦相似度：
- **46 对不同人的 centroid cos > 0.60**（远超 SpeakerMatcher tauAbs=0.5 匹配阈值）
- **Wynne vs Sara = 0.864**（按余弦看基本是同一个人）
- **Wynne vs Jerry = 0.733**（最高频两个说话人的 centroid 严重重叠）
- 几乎所有 `count=5` 小样本（Len/Mark/Chico/Fate/Hulk…）跟别人都 cos > 0.7 → "从错分片段学出来的伪 centroid"

根因：老 FluidAudio diarization 切错 → CAM++ 拿脏音频段算 centroid → SpeakerMatcher 用脏 centroid 匹配又强化污染。**不能救、必须重建**。

**方案**：备份 `speaker_refs` → 清空（`DELETE FROM speaker_refs`）→ 全量 MOSS 重跑 → 用户手动重新命名建库（这次是干净 MOSS 切分产生的 centroid）。备份到 `experiments/moss-eval/speaker_refs.backup-20260723-223644.sql`（gitignored）。

**Step 2 — CLI 加 `--skip-speakers` flag**：为了让用户按"命名第 1 条 → 库变干净 → 触发第 2 条自动识别"的节奏推进，不能在 retranscribe 时就用空库跑 CAM++ 匹配（浪费+污染）。给 `resound retranscribe` 加了 `@Flag var skipSpeakers = false`（[ResoundCLI.swift:28-30](../Sources/resound/ResoundCLI.swift)），跳过说话人识别，保留 MOSS 匿名 `S01/S02` 待手动命名。

**误解纠错**：用户以为跳过 speaker naming 能省 Modal credit——**不能**。MOSS 转写 + 端到端切分产生 `S01/S02` 匿名 label 是花钱那部分，CAM++ 匹配是本地跑的免费部分。但"等库变干净了再匹配"这个诉求本身是对的（脏/空库匹配没意义）。

**Step 3 — 批量脚本演进（3 版）**：
- V1 `rerun-all.sh` 串行 —— 顺利但太慢（10h 跑 41/70）；先前批处理版发现 whisper fallback 语言参数 bug（"Chinese" → aihubmix 拒识，只认 ISO "zh"），8 条失败。
- V2 `rerun-parallel.sh` batch-3 —— 引入并发 + 自动重试（单条 fail 重试 2 次），但**批处理 barrier 拖累**：一批 3 个必须都完才起下一批，最慢那条卡全批 20 分钟。
- V3 `rerun-rolling.sh` **xargs -P 5 滚动窗口** —— 任一 worker 完成立刻起下一个，wall-clock ≈ 最慢单条。加了 Modal 预算监控（`modal billing report --for "this month" --json`）：本月累计 >= `BUDGET_STOP_USD`（默认 $20，触顶剩 $10 停）就 touch STOP 文件、后续 worker 见到 flag 自动退出。
- 结果：73 条中 70 条 MOSS 成功、3 条长 group 讨论（103/119/149 min）三次 attempt 一致挂在"返回空转录/推理 >3600s"。

**Step 4 — 长音频挂的根因 = MOSS 90min 官方设计上限**。全录音按时长分档验证：
- ≤ 30 min: 46/46 ✅
- 30-60 min: 22/22 ✅
- 60-90 min: 2/2 ✅（最长成功 85 min）
- **> 90 min: 0/3 ❌**（103/119/149 min）

界限严丝合缝对上 MOSS 官方"单次 90 分钟"设计，不是随机运气。**再重试盲试没意义**（`do_sample=False` 已 greedy 无参数空间，prompt 已最简）。

**Step 5 — chunked 应急路径 → 集成主流水线**：
- **应急版**（`chunked_retranscribe.py`）：Python 独立脚本，ffmpeg 切 15min/片、5 片并发提交 Modal、按 chunk.start 偏移时间戳、speaker label 加 `P{n}_` 前缀（跨片对齐留给用户在 App 里手动合并）。**3 条大 group 会议 25 chunks 全 ok**（round-3=1604 段/group-1=2322 段/round-2=2412 段）。
- **主流水线集成**（[MossTranscriber.swift](../Sources/ResoundCore/MossTranscriber.swift)）：`transcribe()` 入口用 ffprobe 探测时长，> `chunkThresholdSec = 4800`（80 min）自动走 `transcribeChunked()`；每片 `chunkTargetSec = 1500`（25 min）均匀切、`chunkConcurrency = 5` 并发。`runSinglePass()` 抽出来共享单次 submit/poll 逻辑。ffmpeg/ffprobe 走 `locateTool()`（Homebrew /opt/homebrew 优先→/usr/local→/usr/bin）。
- **副作用**：`transcribe`/`transcribeChunked` 的 log 参数改成 `@escaping (String) -> Void`（TaskGroup 需要）；`IngestPipeline.ingest/retranscribe/transcribeMoss` 的 log 参数也随之改 escaping。
- **冒烟验证**：临时把阈值改成 300s、用 hydra 9 min 录音跑一次——`✂️ 音频 8.4 min > 5 min 阈值，切成 3 片各 ~2.8 min，5 片并发` → 三片各 65/66/64 段 → 拼接 195 段 → moss-diar.json 里 `P1_S01/P1_S02/P2_S01/P2_S02/P3_S01/P3_S02` 六个标签 → 跨片时间戳偏移正确（片 2 首段 187s = 片 1 长度 168s + 片内 19.97s）。改回生产阈值 4800/1500 rebuild。

**Step 6 — 收尾**：
- 3 条 chunked 录音用 `resound transcribe-correct` 各跑一遍 AI 校对（改动 40/57/106 段）。
- 全量 `resound index --vault ...` reindex。**中途 aihubmix embedding 端点断网**（NSURLErrorDomain -1009）跑到 42/76 条挂——网络恢复后重跑，靠 `embedding_cache(hash,vec,model)` 表兜底：前 42 条命中缓存秒过，只有失败那批和后续重新调 API。最终 73 录音 / 2369 chunks + 4 文档 / 161 chunks 全部入库。

**Modal 预算实际消耗**：本月累计 ~$14（含冒烟测试 + 3 版批量 + chunked 3 条）——$30 免费额度剩 $16 空间。

**教训**：
1. **注册库健康度可以量化审计**：centroid 两两余弦矩阵直接暴露污染程度，不用凭直觉猜。
2. **批处理 vs 滚动窗口**：并发处理不齐工作量时（RTF 变化大），batch barrier 造成的等待可能吃掉一半 wall-clock。默认走 xargs -P。
3. **"模型能力硬上限"是硬约束**：MOSS 90min 是设计边界，不是随机故障，不能靠重试解决——**看时长分布判断天花板 vs 网络抖动**。
4. **失败录音数据没被污染**：老 whisper 转写还在 recording.yaml/transcript.json、失败的 MOSS 没写入任何产物文件。"整体失败不落地"是好的原子性设计，重试无副作用。
5. **网络断连中途失败**：`resound index` 全量重跑 + embedding_cache 是 idempotent 兜底——同 model + 同 text hash 命中缓存，不再花钱、不再等 API。这层缓存救了这次事故。

**待用户**：所有录音已进 App 可命名。建议按 Wynne 密度倒序（1-on-1 会议先），命名一条 → 触发下一条重新识别，跨片 `P{n}_S0x` 标签手动合并。跨片 CAM++ 自动对齐（Unit B）留作后续。

**代码涉及**：
- 新增：[MossTranscriber.swift](../Sources/ResoundCore/MossTranscriber.swift) chunked 分支 + ffprobe/ffmpeg helpers（Process wrappers）
- 修改：[IngestPipeline.swift](../Sources/ResoundCore/IngestPipeline.swift) log 参数 escaping、[ResoundCLI.swift](../Sources/resound/ResoundCLI.swift) Retranscribe.skipSpeakers flag
- 实验区（gitignored）：`experiments/moss-eval/chunked_retranscribe.py`、`rerun-rolling.sh`、`finalize-chunked.sh`、`speaker_refs.backup-*.sql`

---

## "切了 MOSS 却仍走 whisper"：二进制比代码老 64 分钟（2026-07-23）

**现象**：用户 07-23 录的 Platform Department Weekly Meeting 转录满是噪音，怀疑双轨合并 bug——"online 那条清晰、本地基本没说话，可能是 mic 那条误识别 + 合并出问题"。

**诊断链**（4 层证据环环相扣）：
1. **配置层无误**：`providers.json` 里 `transcribeBackend: "moss"` + submit/result URL 齐全；`Config.load()` 走 `ProvidersStore.load()?.toConfig()` → `mossEnabled = true`。理论上 IngestPipeline 应走 MOSS 分支。
2. **但 recording.yaml 里 `asr_model: aihubmix-whisper-large-v3-turbo`**——实际走了 whisper。且录音目录里有 `track-mic.m4a`/`track-system.m4a`（分轨路径产物，MOSS 分支不产生）。
3. **根因** = **二进制里没有 MOSS 分支代码**：
   - `build/Resound.app/Contents/MacOS/Resound` mtime = **Jul 22 15:40:04**
   - MOSS 代码 commit b8ac745 = **Jul 22 16:44:09**（**晚了 64 分钟**）
   - `grep -S "mossEnabled"` 确认 `mossEnabled` 分支只在这个 commit 里被引入 [IngestPipeline.swift:69,171](../Sources/ResoundCore/IngestPipeline.swift)
   - STATE 里那句"App 运行中未重打包——待用户 killall + bundle" 是 07-22 写的准确观察，用户之后 8 天没重打包过。运行中的 App 就是那个 15:40 版，二进制里根本没有 `if cfg.mossEnabled { transcribeMoss(...) }`——**静默回落到走 whisper 分轨**。
4. **whisper + 分轨 + 用户没说话 = 大量幻觉**（这是"噪音"的直接来源）：`ffmpeg volumedetect` 量出 mic 轨 mean_volume=**-39.2dB**（几乎全静音，用户没说话验证），但 whisper 对着这条静音轨转出了 **272 段 / 1402s** 幻觉——30-40 秒不换句、内容飘散是典型 whisper 幻觉/重复循环形态。system 轨 -33.5dB 只出了 15 段 / 60s 真人话。[TranscriptMerge](../Sources/ResoundCore/TranscriptMerge.swift) 的去重规则是"时间重叠>50% 且 bigram Jaccard≥0.4 → 丢 mic 保 sys"，mic 幻觉段和 sys 真话既不时间重叠也不文本相似，全部作为独立段保留——用户看到的"噪音"就是这 272 段幻觉。**改合并层救不了幻觉**。

**用户假设纠错**：怀疑对了一半——**mic 那条链路确实是"噪音"的源头**，但不是"合并 bug"，而是"whisper 对超低响度轨的静音幻觉 + 合并层无法识别幻觉去重"。真正的根因在更上游：二进制没被重打包。

**修复**（三步）：
1. `killall Resound && ./scripts/bundle-app.sh release && open build/Resound.app`——重打包让 App 二进制真的带上 MOSS 分支。
2. `.build/release/resound retranscribe --vault vaults/wayne-resound --id 2026-07-23-1829-platform-department-weekly-meeting`——07-22 才做好的通用入口，原地重转录（保 id/目录 → MOSS 混音 → 重索引 → 声纹命名 → 重摘要）。
3. **结果**：248 段（无幻觉，从 287 段砍下）、VAD 自动剪静音 103s（~7% 静音）、Mason 主讲 1254s（20.9min，占全场 84%）、认出 Mason(cos=0.84)/Tony(0.64)/River(0.68) 3 熟人、27 chunks 干净入索引。

**教训**（都记进 memory）：
1. **"配置文件立即生效"是错觉**——`providers.json` 是数据文件（改一次就落盘、Config.load() 下次能读到），但**消费这份配置的代码在二进制里**——二进制不重打包，改哪个 JSON 都白改。Swift/编译型语言尤其明显。这类"数据 vs 代码"的分离系统里，配置切换后**必须重新构建**才能生效。
2. **静默回落是最坏的行为**——App 设置页明明写着"MOSS 云端"，实际却在跑 whisper，用户完全没有肉眼可辨的信号。**下次可以加一条 App 启动时 `AppLog` 记录实际生效的 backend + 转录首次调用时 log 是走 MOSS 还是 whisper**，能提前一天定位到问题（不紧急待做）。
3. **诊断顺序对了才快**：从"录音走了 whisper"这个事实开始 → 查配置（正确）→ 查 backend 读取逻辑（正确）→ 查代码是否在二进制里（**这才是真凶**）。中间容易停在"用户设置里没切"或"MOSS 失败回退"这种猜测——**始终要问"我怀疑的这层代码/二进制真的存在吗"**。
4. **用户直觉 30% 对时也是有效信号**——用户说"mic 那条链路有噪音"完全对（幻觉都在 mic 那条），只是他把归因指向"合并"是错的。别因为归因错就否定整个观察。

---

## MOSS 转写后端全量落地：三选后端 + 一键部署（2026-07-22）

**需求（用户定）**：设置页优先推荐 MOSS；新装用户选 MOSS 可一键登录 Modal 自动部署；不用则回退 whisper 在线/本地。spec [2026-07-22-moss-transcription-backend-design.md](../superpowers/specs/2026-07-22-moss-transcription-backend-design.md)。三波全部编译通过，Wave 1 已 CLI 端到端验证。

**Wave 1 Core**：
- 配置：`Config` 加 `transcribeBackend/mossSubmitURL/mossResultURL/mossKey`（.env 键 `TRANSCRIBE_BACKEND`/`MOSS_*`）+ `mossEnabled`；`ProvidersConfig` 同名可选字段（旧 json 解码不变，零回归），`toConfig` 回落 env。
- [MossTranscriber.swift](../Sources/ResoundCore/MossTranscriber.swift)：submit(multipart)→10s 轮询（网络抖动容忍连续 6 次）→ 解析成 `Transcript`（段级无词级）+ 平行说话人标签数组；热词=glossary.terms 前 24 个/400 字节拼官方 prompt；语言启发式判 zh/en。
- [IngestPipeline](../Sources/ResoundCore/IngestPipeline.swift)：`transcribeMoss`（VAD 剪静音省 GPU 费→归一→MOSS→VADGate.remap 回原轴）；MOSS 启用时**分轨也走混音**（联合模型自带分离，分开转两遍会得到两个互不相认的标签空间）；失败自动回退原 whisper 路径（抽成 `whisperTranscribe`，行为不变）；transcript.json 后写 **moss-diar.json 暂存**（S01/S02 匿名段，待命名，保留供重识别）。
- [MossSpeakers.swift](../Sources/ResoundCore/MossSpeakers.swift) `nameSpeakersFromMossDiarization`：**不做 diarization/归属投票/平滑**（MOSS 已产出干净轮次，平滑反而吞合法短附和），只做「标签→谁」：每标签取最长 6 段→VAD 清静音→CAM++ 质心→cos>0.80 凝聚合并（MOSS 也会拆同一人，实测 RMA S03/S04 同为一人）→注册库 tauAbs=0.5 双门+互斥→真名/说话人N→写 diarization.json+同步 index chunk。
- 接线：LibraryModel worker/analyze/reidentify + CLI speaker-identify 都按 `hasMossDiarStaging` 分流。
- **CLI 验证**（60s 真实剪辑 + 临时 vault）：MOSS 转写 87s 出 16 段 2 说话人 → 命名 S01(43s)→**Wynne cos=0.83** 自动认出、S02(2s 附和)正确落匿名、VAD 时间戳映射回原轴无误。

**Wave 2 设置页**：转写卡三选「MOSS 云端 ★ / 在线 Whisper / 本地 Whisper」（[ProvidersView](../Sources/ResoundApp/ProvidersView.swift) mossCard：未部署=一键部署+进度日志滚动；已部署=endpoint+测试连接+重新部署）。[MossDeployer.swift](../Sources/ResoundCore/MossDeployer.swift) 六步状态机：找 python3(≥3.9,防 CLT stub)→App Support venv+pip modal→`modal app list` 探测登录否则 `modal setup`（自动开浏览器，流式抓 token-flow URL 显示）→随机 key+`modal secret create --force`（保证本地与云端一致）→`modal deploy` 内置脚本（[Resources/moss_modal.py](../Sources/ResoundCore/Resources/moss_modal.py) 随 bundle 分发）正则抓两 endpoint→合成 1.2s WAV 真打一遍验证（顺路预热权重）。轻量「测试连接」不动 GPU：带 key 打 result 端点按状态码区分密钥错/可达。

**Wave 3**：Onboarding 转写卡（collapsible=false）未配置时默认落 MOSS 面板（推荐位）；README 双语同步（转录 bullet/env 表/架构图）。

**已知取舍**（评测时已确认）：MOSS 无词级时间戳→逐句点跳退化为段级 2–5s 粒度；跨录音识人仍靠 CAM++（MOSS 只给场内标签）。**当前用户的 providers.json 已预填此前部署好的 endpoint+key（backend 仍 whisper，设置里点「MOSS 云端」即启用，免重部署）**。**待实机验收 + commit**：①设置切 MOSS→导入录音→moss-diar.json→列表徽标→说话人自动命名 ②MOSS 故意断网→回退 whisper ③重新识别 ④一键部署全流程（可在删掉 venv/token 的干净环境试）。

---

## MOSS 云端推理服务部署上 Modal（2026-07-22）

**背景**：用户拍板用 MOSS 但本地跑太卡（Mac 上 RTF≈0.5 且占 GPU 影响使用），问能否部署免费云服务。**Vercel 类不行**（无 GPU、函数超时 10–60s、放不下 1.8GB 权重）；选型 **Modal**（Starter 档每月 $30 免费额度自动刷新——未绑卡只解锁 $1，绑卡后解锁完整 $30/月；T4 $0.59/hr、L4 约 $0.80/hr）。官方 MOSS API 已上线但文档要注册 mosi.cn 才可见、定价未知，留作备选。

**落地**：[experiments/moss-eval/moss_modal.py](../experiments/moss-eval/moss_modal.py)，`modal deploy` 即可。架构 = **异步提交+轮询**（`POST …-submit.modal.run` 传 multipart 音频 → 返回 `call_id`；`GET …-result.modal.run?call_id=…` → 202 running / 200 结果 JSON）。L4 GPU + transformers 裸 generate，权重缓存 Modal Volume（云端从 HF 下载很快，不用 ModelScope），Bearer 鉴权（key 在 Modal Secret `moss-api-key` + 本地 gitignored `.moss-api-key`），`scaledown_window=180` 无流量缩零。

**实测**：16 分钟录音 infer 356s（**RTF 0.36**），输出与本地 MLX 一致（337 vs 342 段、说话人结构相同）；60s 短音频 infer 44s（短音频 prefill 占比高 RTF 差些）；冷启动（权重已在 Volume）约 2 分钟。**成本**：每天 1 小时会议 ≈ $0.3/天 ≈ $9/月，$30 免费额度内。**提速后手**：换 vLLM serving（官方支持，OpenAI 兼容 transcription API）或升 A10G/A100。

**踩坑**（都修了）：①Modal web endpoint 对 >150s 的同步请求回 **303 转轮询**，curl `-L` 对 303+POST 处理不兼容（`bad redirect method`）——别用同步 endpoint 扛长推理，一开始就走 spawn+FunctionCall 异步；②fastapi.Request 用字符串注解会被 FastAPI 当 query 参数（422）——顶层真 import；③**redeploy 后 `.spawn` 仍可能落到旧版热容器**（跑旧代码），要 `modal container stop -y <id>` 强制换代；④ffmpeg 输入输出同名（上传 .wav 时）原地转换失败——输出固定命名 `out-16k.wav`。

**下一步（待用户确认）**：把 Modal endpoint 接进 Resound 当一个转写 backend（配置放 providers.json，submit/poll 逻辑进 ResoundCore），跨录音识人仍走本地 CAM++。

---

## MOSS-Transcribe-Diarize 0.9B 评测：说话人归属显著更强，建议影子模式接入（2026-07-22）

**背景**：用户发现 [OpenMOSS/MOSS-Transcribe-Diarize](https://github.com/OpenMOSS/MOSS-Transcribe-Diarize)（复旦，Apache-2.0，2026-07 开源，INTERSPEECH 2026 MLC-SLM 冠军）——端到端「转录+说话人+时间戳」联合模型（Whisper-Medium 编码器 + Qwen3-0.6B 解码器，0.9B/1.8GB BF16），与我们「whisper 转录 ⊕ diarization 事后拼接」架构本质不同。已用 mlx-audio（Python，Apple Silicon 本地）对两条真实录音实测，完整报告在 `experiments/moss-eval/REPORT.md`（gitignored，含个人数据）。

**实测结论**：
1. **说话人归属明显赢**（正是拼接式的死穴）：多人评审会上，pipeline 把两人争论整段归给一人、把一问一答塞进同一 30s 块，MOSS 都正确拆轮次；1-on-1 里 MOSS 抓到 ~94 个被 pipeline 吞进主讲长段的「嗯/对」短附和，且支持重叠语音区间（拼接式表达不了）。说话人结构跨运行稳定。
2. **难音频转录可读性更好**：pipeline 乱码段（如「两边的距离出发」应为「两边notification触发」）MOSS 对应处通顺；静音「Thank you.」类幻觉 MOSS 没有。
3. **中英夹杂术语是裸输出弱点**（AI coding→「A群的扣顶」、Claude Code→「CROKOR」）：**热词长列表（全量词表 114 词）无效——列表过长稀释注意力**；精简 12 词部分有效（Cursor/Codex/H2 修对，Claude Code→"Cloud Call" 接近仍错）。兜底仍靠现有 glossary 替换 + AI 校对层（对 MOSS 输出同样适用）。
4. **性能**：M 系 Mac MLX 稳态 RTF≈0.5（20.7min 音频跑 9.6min），内存压力小。质量>速度可接受。
5. **网络坑**：HF 直连/hf-mirror 拉大权重都 ~70KB/s 不可用，**ModelScope ~4MB/s**（`modelscope.cn/models/OpenMOSS/MOSS-Transcribe-Diarize` resolve/master 直链 curl 即可）。
6. **mlx-audio 的 `--context` 参数对 MOSS 无效**（静默忽略，输出与无热词逐字节相同）——热词要按官方格式拼进 `--prompt`（默认 prompt + `热词提示：w1, w2, …`）。

**集成缺口**（若切换）：①无声纹 embedding，跨录音识人仍需 CAM++（用 MOSS 分段取音频段算声纹走现有注册库匹配）；②产品集成走 mlx-audio Swift Package（0.1.3+ day-0 支持），成熟度待验证；③**无词级时间戳**，逐句点跳/引用定位会退化成段级（2–5s）粒度；④输出段偏碎需句级重组（可改造现有 SpeakerAttribution 平滑逻辑）。

**建议路线（待用户拍板）**：影子模式——现管线不动，加可选 backend 对新录音并行跑 MOSS 对比展示，攒几场体感再决定切默认；切换后 Sortformer/逐窗回退可退役、FluidAudio 只留 CAM++ 命名。**待用户抽听裁判**：Hydra 1-on-1 的 554s/679s/829s/896s 四处归属分歧（MOSS 归对方、pipeline 归 Wynne，对话逻辑上 MOSS 更像对的）。

---

## 录音合并功能（2026-07-09）

**需求**：录音列表多选 2+ 条 → 合并成一条 → 按创建时间排时间轴 → 合并后重跑完整转录流程。**确认的决策**（问用户）：①原录音→**移到归档**（不删，可恢复）②音频→**按创建时间首尾相接**（不还原真实间隔、不插静音——相隔可能几天会产出巨量死区）③新标题→**flash 模型基于原标题建议**、弹窗可改。**实现**：Core 新增 [AudioMerge.swift](../Sources/ResoundCore/AudioMerge.swift)（`AVMutableComposition` 按序 `insertTimeRange` 拼接→AppleM4A 导出，镜像 VADGate 的成熟写法）+ [VaultBrowser.archiveRecording](../Sources/ResoundCore/VaultBrowser.swift)（移目录到 `<vault>/archive/recordings/<id>/`——在 `recordings/` 之外故不被 `findRecordings` 扫描/重索引，可手动恢复）。App [LibraryModel](../Sources/ResoundApp/LibraryModel.swift)：`selectionMode`/`mergeSelection`/`mergeSheet`/`merging` 状态 + `beginMerge`（按 recordedAt 升序排定顺序 + flash 建议标题）+ `confirmMerge`（拼音频→复用 `ingestOne` 走导入全流程转录/索引/后台说话人/摘要→**仅入库成功后**归档原录音+删索引+清本场对话）。[LibraryView](../Sources/ResoundApp/LibraryView.swift)：头部多选开关按钮、行内勾选框（多选模式改点击为勾选、隐藏 hover 操作/拖拽/右键菜单）、底部 `mergeBar`（已选 N + 合并/取消）。[Overlays](../Sources/ResoundApp/Overlays.swift) `mergeRecModal`（合并顺序列表 + 可编辑标题 + AI 建议中 spinner）。**关键取舍/护栏**：归档只在 ingest 成功后做（原文件合并期间需在场供 AVAsset 导出）；失败保留原录音+保留临时拼接文件供列表顶部重试（source=import）；成功才删临时文件。编译+打包+重启通过，README 双语同步。**待实机验收**：多选 2+ → 合并 → 看新录音转录/说话人/摘要齐全、原录音从列表消失且在 `<vault>/archive/` 里、AI 标题合理可改、失败时原录音不动可重试。**待 commit**。

---

## 单录音提问纳入关联文档（2026-07-09）

**现象/需求**：向「Project EU Region Kickoff」录音提问时，明明关联了文档「AfterShip 欧洲区域部署调研 - WIP」（document.yaml `links: ["recording:…"]`），回答却完全没吸收文档内容。**根因**：[IndexPipeline.answerInRecording](../Sources/ResoundCore/IndexPipeline.swift) 检索写死 `filters: .init(recordingId: recordingId)`——严格按 `recording_id` 等值过滤，而关联文档的 chunk 是 `recording_id=NULL`/`doc_id=文档id`/`source_kind=document`，被整体排除。P2「纪要纳入关联文档」只把文档喂给了**摘要**、没接 **Ask**；`answerInDocument` 又是反向只查单篇——两者中间没桥。**修复（检索层+UI 层，全链路）**：①[Index.Filters](../Sources/ResoundCore/Index.swift) 加 `linkedDocIds`，`filterClause` 在 recordingId 非空且 linkedDocIds 非空时把 scope 扩成 `and (c.recording_id=? or c.doc_id in (?,…))`（无关联时行为逐字节同以前，零回归）；②`answerInRecording` 用现成的 `Index.documentsLinked(toRecording:)` 反查关联文档 id 传入。③App 引用层：`RecCite`/`StoredRecCite` 加 `docId`/`docTitle`（旧数据缺省 nil 向后兼容），引用构建时文档命中走文档分支，[recCitesView](../Sources/ResoundApp/LibraryView.swift) 文档引用渲染成蓝色文档卡（doc.text 图标+标题+「关联文档」角标）、点击复用 `documents.openFromCite` 跳 Documents 页高亮（录音引用仍跳时间点）——否则文档命中会被硬套「说话人」且点击去 seek 无意义时间。**DB 验证**：该录音 27 chunk + 文档 29 chunk，旧过滤候选 27、新 OR 过滤 56（27+29），文档 chunk 正确纳入候选池。编译+打包+重启通过，README 双语已同步「单录音提问纳入关联文档」。**待实机验收**：向该录音问文档里才有的内容→回答吸收 + 出现蓝色文档引用可点跳转。**待 commit**。

---

## 录音日期解析成 2026-01-08：parseTitleDate 从 UUID 里抠出「1-8」（2026-07-07）

**现象**：`2026-07-07 月度 1 on 1 会议 with GGBond` 刚录完，详情/列表日期却是 `2026-01-08`。**定位**：manifest `recorded_at: 2026-01-08T12:00:00`——**正午 12:00 是 `parseTitleDate` 的指纹**（`make()` 硬编码 hour=12），说明日期是标题解析来的。同一天另 3 条 1-1 录音 recorded_at 都是真实时刻（带秒、非正午）不受影响。区别：这条 id 是 `2026-07-07-1558-resound-meeting-1ac059e1-8c1e-…`（UUID 乱码 id = 「转写失败→重试→丢会议名」那条老 bug 的产物）。**根因链**：①这条会议入库某步失败→抢救进 failed-recordings 以 UUID 命名 ②重试入库时 title 为空→`defaultTitle` 取了 UUID 串当标题 ③`parseTitleDate` 正则4（裸 `MM-dd`，边界只挡 `[\d.]`）在 UUID `…9e**1-8**c1e…` 里抠出 `1-8`→当成 1月8日→`inferYear`→2026-01-08 ④用户后来手动重命名成带日期的正确标题，但**重命名不回填 recorded_at**，错值留存。实测确认：正则4 对该 UUID 命中 `["1-8"]`。**两处修复**：①**数据**：`resound redate --apply` 按当前正确标题重解析→改回 2026-07-07（只动这一条，同日其余跳过；索引同步）。②**代码加固**：[TitleDate.swift](../Sources/ResoundCore/TitleDate.swift) 正则4 边界 `(?<![\d.])…(?![\d.])` → `(?<![\w.-])…(?![\w.-])`，禁止裸 MM-dd 两侧接字母/数字/下划线/连字符/点。实测：UUID/`v3-2` 版本号不再误抠，合法 `6-10`/`6/10` 仍命中。**教训**：无年份的裸 `MM-dd` 是最松的模式，必须严守 token 边界；面对可能含噪声（UUID/hash/版本号）的标题，宽松正则会静默出错。会议名丢失的源头（重试丢 title）代码已修、两处调用都传了 title；加固后即便再撞 UUID 兜底标题，日期也只会退回文件时间而非离谱值。App 已重建重启。**待 commit**。

---

## Embedding 429 限流无重试 → Ask 直接失败（2026-07-07）

**现象**：Ask 提问时「正在阅读相关片段…」阶段报错 `embedding HTTP 429: Model qwen3-embedding-8b rate limited by provider ... cluster_rate_limit_exceeded`，原始 JSON 直接甩给用户，重试仍失败。**根因**：[EmbeddingClient.swift](../Sources/ResoundCore/EmbeddingClient.swift) 的 `embed` 对任何非 200 一律立即 `throw`，**全链路零重试/退避**——服务商集群并发瞬时超限（429）本该退避几秒重试即可自愈，却被当成硬错误抛出。查询侧（Ask 的 `embedQuery`）和文档侧（`embedDocuments`/`embedAll`）都受影响。**对策**：`embed` 包一层重试循环（`maxAttempts=5`）——429 / 5xx / URLSession 网络错误可重试，真正的 400（参数错）/401（鉴权）立即失败；退避优先遵守响应头 `Retry-After`（秒），否则 1→2→4→8s 指数退避 + 抖动、上限 30s。**补充坑（同日第二个报错）**：aihubmix 临时路由不到模型时返回的不是 429/5xx，而是 **HTTP 400 + `no_available_channel`**（"The current model cannot be routed at the moment, please try again later" / `Aihubmix_api_error`）——本质瞬时可重试却伪装成 400。故重试条件特判：`code==400 && body 含 no_available_channel|cannot be routed` 也算 transient 重试，避免把临时容量不足当硬参数错误抛给用户。**教训**：网关的"稍后再试"类错误不一定用规范状态码，得按 body 关键字兜。**取舍**：只改 embedding（本次报错点）；ChatClient 同样无重试，是同类隐患但未在本次扩范围，留作后续。编译通过，待 App 重建后实机验证。

---

## 手动识别说话人后列表仍「待识别」修复（2026-07-03）

**现象**：一条录音详情里说话人+摘要都有了，列表却一直显示「待识别」徽标。**根因**：`identified` 标志 = 扫描时 diarization.json 是否存在（内存缓存，不每行重扫）。手动点「识别说话人」走 `LibraryModel.analyze()`（重新识别走 `reidentify()`）——它们创建了 diarization.json 且 `refreshDetail()`（所以详情显示说话人），但**只有后台 worker `runSpeakerWorker` 调了 `markIdentified`，手动两条路径漏了** → 列表内存标志仍 false。**对策**：`analyze()`/`reidentify()` 识别成功后补调 `markIdentified(rec.id)`。（重启 App 重扫也能清，但那是绕过；根治是补 markIdentified。）触发场景：CLI 恢复/导入的录音在 App 里手动识别时最易撞上。

---

## 转录 prompt 超长 HTTP 500 修复：按 UTF-8 字节截断（2026-07-03）

**现象**：最新录音「Group Round 3」一直在线转录失败——`HTTP 500: prompt length must be 896 characters or fewer, but provided prompt contains 915`。**根因**：aihubmix whisper `prompt` 字段（=词表偏置词 `promptString`）有上限，而**前一天「说话人名字自动进词表」把 27 个名字加进 glossary 后，promptString 顶破了上限**（我引入的回归）。**关键坑**：上限是按 **UTF-8 字节**算，不是字符——词表里的中文词（取而代之/抽共…）每字 3 字节，843 字符 = **915 字节**。**对策**：[OnlineTranscriber.swift](../Sources/ResoundCore/OnlineTranscriber.swift) `cappedPrompt` 在发请求前把 prompt 按**字节**截到 ≤880（留余量于 896），逐词累加、在 ", " 边界切不切碎词；glossary.txt 里用户手写词在前、自动说话人名在后，故超长时优先保手写词、先舍多余人名。**第一版按 `String.count`（字符）截错了**（843<880 不触发 → 仍发 915 字节被拒），改按 `utf8.count` 才对。**验证**：修后重转录「Group Round 3」成功（911 段），入库+索引。**教训**：字符 vs 字节的坑——面向字节上限的截断必须按字节量。

---

## 说话人名字自动进偏置词表（2026-07-02）

需求：会议里常念到与会者名字，把说话人真名纳入转录偏置词表能让 whisper 把人名拼对。**落地**：新增 [Glossary.swift](../Sources/ResoundCore/Glossary.swift) `syncSpeakerNames(vaultRoot:names:)`——把名字写进 glossary.txt 的自动管理小节「# --- 说话人（自动加入，转录偏置用）---」，纯偏置词（不加变体纠正，避免误替换）、去重（用户手写过或本节已有则跳过）、忽略匿名「说话人N」。`renameSpeakerInRecording` 在命名任一路径（记不记声纹都算）+ enroll 早退之前调用，并顺带回填索引里已注册的其他人名；新增可选 `vaultRoot` 参数（App 传 config.vaultPath，缺省从 rec.dir 上溯 4 级 + resound.yaml 存在性守卫）。新增 CLI `sync-speaker-names` 一次性回填 + 无头验证。**验证**：对真 vault 回填 27 个说话人、Christine 已在词表正确去重、二次跑幂等无新增。名字进 glossary.txt（vault 事实源）后，所有转录路径经现成 `Glossary.load` 自动偏置，零额外改动。README 双语已同步。

---

## 🚨 卡死整机 + 抢救丢失会议：三事故定位、修复、成功恢复（2026-07-02）

用户结束一场 2.5h 会后**整机卡死、硬盘狂写、内存耗尽**。取证定位出三个相扣的问题，全部修复，丢失的会**已成功抢救入库**。

**事故1：AEC 把麦克风变成 7 声道 48kHz 怪异格式（回退 AEC）**。本会日早些时加的 `setVoiceProcessingEnabled(true)`（VPIO）在本机把 inputNode 输入变成 **7 声道 48kHz Float32**（`afinfo` 实证：7 ch discrete）→ 2.5h mic.caf **11.2GB**（=7×48000×4×8969s）。**更正一处误判**：曾据"混音救出来是静音"断言 AEC 让麦克风静音——错。逐声道查源文件：**7 声道全是健康人声**（RMS 0.05、峰值满档、66% 非零），音频一直都在。仍回退 AEC：7 声道 48k 录制中就 11GB（磁盘 96% 满时危险）+ VPIO 格式脆弱，而回声本就该由**分轨分别转录去重**（[TranscriptMerge](../Sources/ResoundCore/TranscriptMerge.swift)）解决，不该动采集。已从 [MeetingRecorder.swift](../Sources/ResoundCore/MeetingRecorder.swift) `startMic` 移除。⚠️ 采集路径无法离线验证，重建后仍建议先短录确认 mic 有声。

**事故2：StreamingMix 对离散多声道下混吐静音（真凶，已修）**。"救出来是静音"的真因：`AVAudioConverter` 把 **7 声道 discrete 布局 → mono** 时**没有下混系数、直接产出全零**（离散布局无 downmix matrix，已知坑）。这才是静音来源，不是 AEC。**对策**：[AudioMix.swift](../Sources/ResoundCore/AudioMix.swift) `StreamResampler16k` 改为**自己手动平均各声道成单声道**（`monoInFormat`），只让转换器做 rate（单声道→单声道无布局问题），对任意声道数都稳。**验证**：修复后对 7 声道源混音 RMS=0.041（修前 0.000）。

**事故3：finishCapture 整读大文件 OOM 卡死整机（已修）**。`resampleAudioFile(micURL)` 把整条 mic（11GB）读进 `[Float]`（我的分轨版更糟：`insert(contentsOf:at:0)` 整段复制 + 写 3 文件 + 转 2 轨各再整读）→ 交换区冲到 24.8GB、压缩内存 3.1M 页 → 卡死。旧单轨 `mixTo16k` 本就有此雷，分轨放大它。**对策**：新增 `StreamingMix.mixTo16k`——两路**按需读小块→手动下混单声道→重采样 16k→前导静音对齐（不用 array insert）→混音→边写三文件**，只持几个 16384 帧缓冲。`alignAndMix` 改调它；新增离线抢救 CLI `recover-meeting`。**验证**：真 11GB 文件跑，**峰值 RSS 498MB**（旧版会 20+GB），8969s 处理完不崩。

**✅ 抢救成功**：取 7 声道之一（内容一致）→ `transcribe` 入库 `2026-07-02-2003-group1-讨论-round-2`（1530 段、内容连贯、AI 校对 124 段、已进索引 32 chunks）。

**次要决定**：麦克风"录制时就降 16k"曾实现（治原生大文件）但**同批回退**——它走未验证的实时 tap 转换器，采集路径无法离线测，宁可保持与已知能用的原生写盘一致；大文件由结束时流式混音兜底。in-tap 降采样列为"需真机短录验证"的后续增强。

**教训**：①**碰采集路径（AEC/VPIO/格式/tap）风险极高且难离线验证，改完必须真机短录验证**；②**任何"整读音频进数组"都是长录音下的定时炸弹**，一律流式；③**下结论前先验证源数据**——差点因 mixer 的下混 bug 误判"会议丢失"而放弃一场真实录音，逐声道一查才发现音频完好。

---

## 说话人归属三档改进：重叠投票 + 词级句级平滑 + 声纹重验（2026-07-02）

**触发**：用户反馈"一个片段常包含多人说话 → 整段标错说话人"。先做 5 路深度调研（[research spec](../superpowers/specs/2026-07-02-speaker-attribution-research.md)），结论：**全行业无一例外用「词级×diar轮次重叠时长最大」归属,Resound 却用「段中点」——被公认最弱**。按用户定的 1→3→2 顺序落地：

- **第一档：段中点 → 重叠时长投票**（[SpeakerDiarize.swift](../Sources/ResoundCore/SpeakerDiarize.swift) `overlapRep`）。段与每个 diar 轮次算交集、按合并簇累加秒数取最多者，取代 `diarAt(中点)`。不切段、无碎片、不需词级时间戳。**验证**：ggbond 1-on-1 重识别仍干净 2 人无回归，8/276 段(2%)相对中点被纠到说得更多的人。⚠️**只加在 diar 优先路径**；多人会(≥4簇)走的逐窗回退法 `identifySpeakers` 无细粒度轮次,天生受益有限（Sortformer ≤4 人天花板）。
- **第三档：CAM++ 段级声纹重验**（[SpeakerNaming.swift](../Sources/ResoundCore/SpeakerNaming.swift) `reassignBySpeakerprint`，arXiv:2406.03155）。归属后对每个「连续同说话人 run」重提声纹作**第二票**,仅当 run≥2s、cos≥0.6、margin≥0.10 且命中的注册名≠当前 才改判。**两条路径都接**（逐窗法尤其需要）。刻意保守（防重蹈 2026-06-24"乱翻更误导"覆辙）：**RMA(9人相似嗓音)上改判 0 段**——门太严,对极难多人会帮助小,但零回归。阈值可调。
- **第二档：词级时间戳 + 句级众数平滑 + 按句重组**（新增 [SpeakerAttribution.swift](../Sources/ResoundCore/SpeakerAttribution.swift)）。重开在线 `word` 粒度（[OnlineTranscriber.swift](../Sources/ResoundCore/OnlineTranscriber.swift) 请求 word + 解析顶层 words 双指针分配进段）；词级重叠归属→**句级众数平滑**（换人点落句中→整句按词众数归一,众数≥半数才覆写,中英句末标点,窗上限50词,找不到句边界保守不改）→按说话人变化重组 spans（切点落句/词边界）。**补上了 2026-06-24 回退时缺的核心护栏**（当时在 diar 边界硬切+deflicker，缺句级投票）。**验证**：合成数据 selftest——句中错词被众数拉回、跨两人的段在句边界切成两段（临时命令已删）。仅加在 diar 优先路径；无词转录自动退回第一档。
- **诚实结论**：三档对 **≤3 人会（1-on-1/小会,走 diar 路径）** 是实打实改进；对 **RMA 类多人会（≥4人,逐窗回退）** 改善有限——根因是 Sortformer ≤4 人上限 + 逐窗法无细粒度轮次,这道天花板本轮未破（要破需换支持更多人的 diar 模型或重做逐窗法）。
- **待实机验收**（阻塞同 dual-track：需 App 重建 + 真实录音；第二档还需新录音带词级时间戳才走得到）：①1-on-1 重识别说话人更准、跨人段被正确切分归属；②声纹重验日志出现高置信改判且无误翻；③旧无词转录零回归。

---

## 会议录音质量三连修：AEC + 分窗归一 + 分轨转录（2026-07-02）

**触发**：RMA design review 录音（混合会：人在现场 + 线上双链路）转录极差。**实测诊断**（autocorrelation + 分段 RMS）：①前 240s 响度只有后段 1/25（-28dB，峰值 0.04 vs 0.8）→ whisper 对近静音幻觉（「文文文文…」循环、30s 不断句大块）；②`MeetingRecorder.mixTo16k` 把 mic+sys 逐样本相加、无 AEC 无对齐、混完删分轨（不可逆）→ 同一声音双链路重影。**旧归一化盲区确认**：全局 peak 0.83 → gain≈1.08 ≈ 没救——「治整条小声、治不了前小后大」。

**修复（用户拍板顺序 2→3→1 = 止血→缓解→根治）**：
1. **AEC**（[MeetingRecorder.swift](../Sources/ResoundCore/MeetingRecorder.swift)）：`inputNode.setVoiceProcessingEnabled(true)`，必须在读格式/installTap **之前**（会改 inputNode 输出格式）；失败降级不阻断。只治「本机外放→本机麦克风」，治不了网络级重复（→修复3）。
2. **分窗自适应归一**（[AudioNormalizer.swift](../Sources/ResoundCore/AudioNormalizer.swift)）：全局 peak 单增益 → 5s 窗独立测峰/算增益（target 0.9 / cap 18dB / 噪声底 0.004 以下不提），`setVolumeRamp` 平滑；**不对称 ramp**——降增益提前到上一窗末尾完成（防大声窗开头挂高增益削波，实测从 50 个削波样本→0），升增益放窗首。RMA 实测前 240s RMS 0.0037→0.031（8×，正好触 cap）。调试 CLI `normalize-audio`。**注意：归一只作用转录上传副本，vault audio.m4a 播放仍小声（未根治采集侧）**。
3. **分轨保留+分开转录**（spec [2026-07-02-meeting-dual-track-design.md](../superpowers/specs/2026-07-02-meeting-dual-track-design.md)）：`MeetingRecorder` 记录两轨 mach host time 起点→后起轨补零对齐（顺带修了旧混音起点错位 bug）→`Capture{mixed,mic,sys}`；ingest 存 `track-mic.m4a`/`track-system.m4a` 进录音目录（事实源）、两轨各自 VAD→归一→转录→[TranscriptMerge](../Sources/ResoundCore/TranscriptMerge.swift) 按时间合并+去重（时间重叠>50% 且 bigram Jaccard≥0.4 → 丢 mic 保 sys）；Segment 加可选 `track` 字段（ZhConverter/Glossary/Corrector/VADGate/LibraryModel replace 全部透传，防洗掉）。下游（diarization/索引/摘要）零改——合并转录与混音同轴。失败重试路径 v1 仍只保混音。
- **RMA 录音抢救**：分轨已删无法根治，用新归一重转录整条→前 4 分钟从全乱码变基本可读（残留两三段重影窗仍花，是分轨才能治的部分）→ 回填 transcript.json（旧版备份 /tmp + vault git 历史可回溯）→ 重建索引 + speaker-identify（4 人→9 人+1 匿名，多人会逐窗法）+ 重生成摘要（从乱码摘要变成结构化可用纪要）。
- **验证**：normalize-audio 前后 RMS/峰值/削波数字化对比；重转录端到端对比；编译全绿。**分轨录音待实机验收**（下一场会议：录音目录出现 track-*.m4a、transcript 段带 track、重影不再重复；纯手动录音零回归）。

---

## 富文本两档复制：绕开 SwiftUI 跨块选择限制（2026-07-01）

**现象/根因**：用户反馈自绘 Markdown 只能选中单行、无法跨多行选中复制会议结论。根因=SwiftUI `.textSelection(.enabled)` 的选择范围**被限定在单个 `Text` 视图内**，无法跨多个 `Text` 选择；而 [MarkdownNative.swift](../Sources/ResoundApp/MarkdownNative.swift) 每个块（段/列表项/表格单元格/代码块）都是独立 `Text`。这是 SwiftUI 多年未解限制，纯 SwiftUI 无法跨块连选。

**评估的三条路**：①AppKit NSTextView 承载全文（体验最佳但要重写渲染成 NSAttributedString + NSTextTable，放弃 LazyVStack 虚拟化，改动最大）；②散文合并进单个 Text（保 SwiftUI/性能，但仍无法跨表格/代码块边界）；③加显式复制按钮。**用户选③**，且要**两档**：复制带样式文本 + 复制原始 Markdown。

**落地**：
- 新增 [MarkdownAttributed.swift](../Sources/ResoundApp/MarkdownAttributed.swift)：`MarkdownAttributed.make(_:)` 走 swift-markdown AST 生成带真实 `NSFont`/`NSParagraphStyle` 的 `NSAttributedString`（标题/粗斜删/行内码/链接/多级列表/引用/代码块/表格→管道分隔）；`RichCopy.styled` 写 **RTF**（`.documentType: .rtf`）+ 纯文本兜底到 `NSPasteboard`，`RichCopy.plain` 写原始源码。**颜色刻意中性**（正文不设前景色，交目标应用默认文字色）→ 跨浅/深色文档粘贴都可读。
- [LibraryView.swift](../Sources/ResoundApp/LibraryView.swift) `SummaryMarkdown` body 包成 `VStack{ MarkdownNative; MarkdownCopyBar }`——因是全 App 富文本唯一入口，**5 处调用点（会议摘要卡/录音问答/文档正文/文档问答/全局问答）一次生效**。`MarkdownCopyBar` 两个 ghost 按钮 + 「已复制」1.5s 反馈（本地 @State，不破坏 `SummaryMarkdown` 的 Equatable 剪枝）。
- **为何不用 `NSAttributedString(markdown:)`**：Foundation 的 markdown 解析只存 `presentationIntent` 语义属性、不解析成真实字体，写 RTF 会丢粗体/标题视觉 → 必须手搓 AST→NSAttributedString 才能让样式随 RTF 存活。

编译+打包通过、App 已重启。**验收点**：①摘要/文档/问答底部出现两按钮；②「复制文本」粘到 Notion/Word/飞书保留标题粗体列表；③「复制 Markdown」粘出的是原始 `#`/`-`/`|` 源码；④点击后按钮短暂变「已复制」。

---

## MCP 双向接入：架构讨论定型（未写代码，待 Claude design 出稿）（2026-06-26）

需求=两个独立模块：**A 接入 MCP（消费方）**把 Notion/Jira/Google 等外部文档拉进来与录音绑定、喂检索/生成；**B 提供 MCP（生产方）**把会议知识库暴露给 Claude Code/Codex。各自一份 spec，**先 A 后 B**（A 是主菜也喂养 B；B 几乎是现成 CLI 包一层）。本条只记**讨论拍板的选型**，mockup 后再落正式 spec。

**模块 A 定论**：
- **消费形态=绑定时拉取入库**（走现有文档管线 chunk→embed→SQLite），检索/Ask 不变（本地/快/可引用/离线）。**否决**查询时实时 agentic 拉取（要把 App 改成托管 agent loop 的 MCP 客户端，慢/引用难/破坏离线/与固定 retrieve→synthesize 管线冲突）。
- **新鲜度=版本戳判变更**：Notion `last_edited_time`/Jira `updated`/Drive `modifiedTime` 这种廉价信号——戳没变用缓存，变了重拉。**不每查都判**，加 TTL + 显式「同步最新」按钮（尤其生成纪要前）。重拉很便宜：`embedding_cache`（上轮做的）让只有真正变了的 chunk 重嵌。冷门源不给戳→退化为定时重拉/仅手动刷新。
- **接入架构=通用 MCP 客户端**（MCP swift-sdk + HTTP/SSE + JSON-RPC）。**否决**每家专写 REST 适配器（做不到"接任意自定义源"，且要实现 Notion/Jira/Google 三套 OAuth）。**走 MCP 反而收敛鉴权**：托管 MCP server 自己搞定到后端的上游鉴权，Resound 只对 MCP server 做一种 OAuth。
- **鉴权可行**：OAuth 2.1 + PKCE 经 `ASWebAuthenticationSession`（AuthenticationServices），回调走自定义 scheme/loopback，token 存 Keychain，401 自动 refresh。**支持 DCR（动态客户端注册）的源（Notion/Atlassian 托管 MCP）真一键**——临场注册无需预建 OAuth app；不支持 DCR 的退化为"贴一次 client_id 后一键"。
- **内置预设**：Notion / Jira·Confluence / Google Workspace / Figma + 自定义任意 MCP server。
- **绑定机制 MVP=粘贴链接**（复用现有"关联文档"机制，零检索 UI）；后续可加应用内 MCP 搜索、自动推荐（像智能推算 tag）。
- **URL 路由 + 两级降级**（治"贴的 URL 不属任何已连 MCP/内网/不支持"）：按 host 匹配已连来源→①命中已连=拉全文成**「已索引外部文档」**（进检索带引用）；②像已知源但未连=引导一键连接；③未知/内网/拉空=存成**「仅链接引用」**（可点书签，不进检索）；④能连但无权限=同③+权限提示。数据模型复用现有文档模块（`source_kind=notion/jira/…`）关联录音。

**模块 B 定论**：
- **承载=`resound mcp` stdio 子命令**，被 agent 拉起为子进程，只读共享 `index.sqlite`，GUI 开不开都不影响、零 IPC。
- **暴露粒度=检索原语**（非高层 ask 黑盒）：`search_meetings(query,filters?,topK?)`（复用 hybrid/RRF/filters 时间·说话人·来源·文件夹）+ `get_recording(id,include:transcript|summary|both)` + `get_document(id)`（+可选 `list_recordings`）。coding agent 用自己的模型综合。
- **一键安装=代写配置**：shell out 调两家官方命令 `claude mcp add resound -- <path> mcp` / `codex mcp add resound -- <path> mcp`（Codex 现也有 `codex mcp add`），检测 CLI 在否点亮按钮，命令展出兜底。
- **外部文档传输方式（全局开关）**：服务 coding agent 时,**已索引外部文档**(模块 A 拉进来的 Notion/Jira/…)怎么呈现可配——`完整内容`(塞全文,适合 agent 没接该源/要自包含/离线) / `仅链接`(只给 URL+元信息,适合 agent 自己接了该源、要实时+自己的权限) / `片段+链接`(命中片段/摘要+URL,**默认**,agent 自己决定要不要拉全文)。**作用范围**：只管外部文档、只在 MCP 出口生效——**录音/转录/摘要永远返回内容**(agent 别处拿不到)、「仅链接引用」天然只有 URL、**不影响模块 A 的本地索引**(Resound 自己 Ask/纪要照常用全文)。`search_meetings` 命中片段无论如何都返回。**粒度=全局一个开关**(否决每来源可配/agent 请求时参数控——前者 UI 重、后者用户端不可控)。

**设计稿验收 + spec/计划（2026-06-26 同日稍后）**：Claude Design handoff `Resound.dc.html` 整份读过——忠实且优秀，覆盖全部讨论状态，另补 API Token 认证/授权过期重连/每来源同步态/手动命令兜底/URL 四路降级。**范围拍板**：①**不做 Cursor**（无官方 `cursor mcp add`，靠写 `~/.cursor/mcp.json`，本期略）；②**本地 stdio 自定义来源纳入 v1**（add-source modal 的「本地·stdio 命令」分支，Resound 起子进程）。**SDK 核实**：官方 `modelcontextprotocol/swift-sdk`（product MCP, from 0.11.0）——`Server`+`StdioTransport`（模块B✓）、`Client`+`HTTPClientTransport`（远程，含SSE）+本地子进程stdio（模块A✓）；HTTP **服务器**端不成熟(issue #165)但我们服务器只走 stdio 不受影响；**OAuth 自实现**（ASWebAuthenticationSession+PKCE+DCR+Keychain，token 注入 HTTP 头）。**实现顺序按风险**（非模块先后）：Wave1 模块B服务器(最小最稳) → Wave2 模块A后端(远程优先,CLI验绿) → Wave3 App UI → Wave4 本地stdio。spec/计划 = [specs/2026-06-26-mcp-bidirectional-design.md](superpowers/specs/2026-06-26-mcp-bidirectional-design.md) / [plans/2026-06-26-mcp-bidirectional-plan.md](superpowers/plans/2026-06-26-mcp-bidirectional-plan.md)。**最大不确定点**=每来源「取正文/取版本戳」工具映射（内置写适配器，通用靠 MCP Resources）。

**Wave 0 踩坑（2026-06-26）：swift-sdk 版本必须锁 `<0.10.2`**。`from:"0.11.0"` 解析到 0.12.1，编译在 swift-sdk **内部** `HTTPClientTransport.swift` 报 `withThrowingTaskGroup` 缺 `of:`——因 0.10.2+ 的 `swift-tools-version` 跳到 **6.1**，用了 6.1 才有的 `withThrowingTaskGroup {…}`（无 `of:`，靠 body 推断子结果）重载；当前机器工具链是 **Swift 6.0.3**（`swift-tools 6.0`）编不过。**0.10.1 是最后一个 swift-tools 6.0 兼容版**（无该写法）。Package.swift 锁 `"0.9.0"..<"0.10.2"`→解析 0.10.1，`swift build` exit 0。验证过 0.10.1 仍有 Server/StdioTransport/Client/HTTPClientTransport（够用）。**教训**：引第三方 SwiftPM 包先核对它的 swift-tools-version vs 本机 `swift --version`，新包常领先工具链。要用最新 SDK 得先升 Xcode/工具链到 6.1+（用户机器、暂不动）。

**Wave 1 ✅ 模块B服务器（2026-06-26）**：`resound mcp serve`（[MCPServer.swift](../Sources/ResoundCore/MCPServer.swift)）= swift-sdk `Server`+`StdioTransport`，4 工具 search_meetings/get_recording/get_document/list_recordings（snake_case，SDK 要求），复用 `IndexPipeline.search`/`Index.Filters`/`listRecordings`/`loadTranscript`。工具逻辑抽成可独立调的方法，CallTool handler 与 `runSelftest` 共用（后者免传输无头验）。内容策略 [MCPServerSettings.swift](../Sources/ResoundCore/MCPServerSettings.swift)（`mcp-server.json` full/link/summary，默认 summary；`parseExternalBlock` 读 document.yaml `external:` 块——为 Wave2 就位）。安装 [MCPInstall.swift](../Sources/ResoundCore/MCPInstall.swift)：`claude/codex mcp add resound -- <path> mcp serve`，`command -v` 检测，登录 shell 跑（拿用户 PATH）。**`mcp selftest` 实跑全绿**：4 工具返真实数据、Claude Code+Codex 都检测到、serve 启动 EOF 干净退出不崩。

**Wave 2 ✅ 模块A后端编译+离线验（2026-06-26）**：[MCPSource.swift](../Sources/ResoundCore/MCPSource.swift)（来源模型+4 内置预设+`mcp-sources.json` 存储〔load 时内置∪磁盘，host/url 以预设为准防漂移〕+host 后缀匹配）、[MCPClient.swift](../Sources/ResoundCore/MCPClient.swift)（`MCPClientSession` actor 包 swift-sdk `Client`+`HTTPClientTransport`，Bearer 经 **`requestModifier`** 注入〔SDK 的官方注入点〕；`SourceAdapter` 通用取正文=先 `readResource(uri:)` 后找 fetch 类工具调；`ExternalLinkResolver` host→来源→四路 imported/unconnected/unknown/noPermission）、[MCPOAuth.swift](../Sources/ResoundCore/MCPOAuth.swift)（PKCE〔SecRandom+SHA256 base64url〕、DCR 注册、authorizeURL 构造、code↔token、refresh、Keychain `MCPTokenStore`、`validAccessToken` 过期自动续；**交互 ASWebAuthenticationSession 留 Wave 3**）、[MCPIngest.swift](../Sources/ResoundCore/MCPIngest.swift)（imported→DocumentStore.importDocument(external块)+indexDocument；link-only 不索引；resync 重取重建）。DocumentManifest 加 `external` 块（yaml 读写 + updateManifest/resync 保留）。CLI `mcp sources/fetch/sync`。**离线验过**：sources 列 4 预设、fetch 路由 Notion未连→unconnected/内网→unknown。**未验（需用户账号）**：真 OAuth 授权、连上来源后实取正文、每来源真实工具名（通用适配器对支持 Resources 的 server 即可用，内置来源具体工具名待实连时按各家最新文档细化）。**剩 Wave 3 App UI + Wave 4 本地 stdio。**

**Wave 3 ✅ App UI + Wave 4 ✅ 本地 stdio（编译+打包通过，待用户经 UI 实测）（2026-06-26）**：
- **Wave 4 先于 Wave 3 接通**（被 Wave 3 的添加自定义源「本地」分支依赖）：[MCPStdioProcessTransport.swift](../Sources/ResoundCore/MCPStdioProcessTransport.swift)=符合 swift-sdk `Transport` 协议（actor，`logger/connect/disconnect/send/receive`）的子进程传输。swift-sdk 自带 `StdioTransport` 读写**本进程** stdin/stdout（用于「我作 server」），反过来作 client 连本地子进程得自实现：经 `/bin/zsh -lc` 起 `command args`（拿用户 PATH 找 npx/homebrew）、`Pipe` 接子进程 stdin/stdout/stderr、`readabilityHandler` 读 stdout 按换行切 JSON-RPC 喂 `AsyncThrowingStream`、`send` 写 stdin+换行。`MCPClientSession` 泛化成持 `any Transport`，加 `init(command:args:env:)` + `static make(for source:bearer:)` 按 `transport` 远程/本地分流；`ExternalLinkResolver`/`MCPIngest.resync` 改走 `make`。
- **Wave 3 App UI**：[MCPModel.swift](../Sources/ResoundApp/MCPModel.swift)（@MainActor，来源/OAuth/添加源/粘贴链接/服务/内容策略/安装全状态）；OAuth 交互=`ASWebAuthenticationSession`（`callbackURLScheme:"resound"`，回调取 code 校验 state→`MCPOAuth.exchange`→Keychain），`WebAuthPresenter` 提供窗口锚点，DCR 无 client_id 时临场注册。粘贴链接四路接 `ExternalLinkResolver`，imported→`MCPIngest.ingestImported`，其余→`saveLinkOnly`/提示连接。两设置区 [MCPSettingsViews.swift](../Sources/ResoundApp/MCPSettingsViews.swift) + 三模态 [MCPModals.swift](../Sources/ResoundApp/MCPModals.swift)。LibraryView「相关文档」按 `DocumentSummary.external` 拆本地/外部行（新增字段）。
- **⚠️ 踩坑：随包 CLI 不能叫 `resound`**。`bundle-app.sh` 初版把 CLI 拷成 `Contents/MacOS/resound`——**macOS 文件系统大小写不敏感**，`resound` 与 App 主可执行 `Resound` 同名 → cp 直接**覆盖掉 App 二进制**（开 App 会跑成 CLI）。实测确认（bundle 内 38MB=CLI 而非 49MB=App）。改名 `resound-cli`，`appResoundPath` 同步找 `resound-cli`。一键安装命令写 `<app>/Contents/MacOS/resound-cli mcp serve`。
- **打包**：`bundle-app.sh` 加 `swift build --product resound` 并拷 `resound-cli` 入包；App 内 `MCPInstall.appResoundPath(bundleMacOSDir:)` 优先包内 `resound-cli` 回退 `which resound`。Package.swift 加 swift-log 直依赖（自定义 Transport 的 `logger: Logging.Logger` 需要；swift-sdk 已传递依赖）。
- **服务开关语义（v1 简化）**：App「Resound MCP」开关写 `mcp-server.json.enabled`（偏好/展示），但实际暴露由「是否 `claude mcp add` 安装」决定；`mcp serve` 当前不因 enabled=false 拒服务（避免 agent 端静默失效）。一键装/卸才是真开关。
- **待用户经 UI 实测**：①一键装 Claude Code/Codex→进真 agent 查；②连一个来源走 OAuth 浏览器授权；③录音「关联链接」粘 URL→取回入库→相关文档外部行→Ask 引用；④四路提示；⑤内容策略切换；⑥本地 stdio 源（`npx -y @notionhq/notion-mcp-server`）连+取。**OAuth 浏览器授权 + 真取回需用户账号，今晚无法验。**

**来源品牌图标（2026-06-27）**：用户提供 5 个官方 logo SVG。**NSImage 原生支持 SVG**（`_NSSVGImageRep`，矢量），故打包进 App 资源（`Sources/ResoundApp/Resources/MCPIcons/{notion,atlassian,google,figma,mcp}.svg`，Package.swift ResoundApp 加 `resources:[.copy(...)]`，经 `Bundle.module` 读——与 ResoundCore TSCharacters 同机制，bundle-app.sh 已拷 `*.bundle` 入 Contents/Resources）。新增 [SourceIcon.swift](../Sources/ResoundApp/SourceIcon.swift)：彩色 logo（Jira/Google/Figma）`.renderingMode(.original)` 原样、黑白 logo（Notion/自定义=通用 MCP 标）`.template` 随主题着色，取不到回退字母。替换设置来源卡 / 三模态 / 录音外部文档行的字母占位块；删掉各处旧 `monoTile` + `MCPModel.sourceMono`。

**内置来源调研定型：移除 Figma、Google 改手动凭证 + loopback（2026-06-29）**：用户反馈 Figma/Google 连不上，先调研后改。**结论**：
- **Figma**（`mcp.figma.com/mcp`）真有托管 OAuth MCP，但**对第三方客户端封闭**——MCP 访问靠服务端 `mcp:connect` scope 控，**不开放给普通第三方 OAuth 应用**（仅 VS Code/Cursor/Claude Code 等审批过的目录客户端，新客户端排 waitlist）。即便走通 DCR+OAuth 也会被服务端拒。→ **移除 Figma 预设**（保留 `.figma` 枚举 case + 图标，避免旧 mcp-sources.json 解码失败；只从 `builtins()` 删，UI 不再出现）。
- **Google Workspace** 官方远程 MCP **真实存在但与 Notion/Atlassian 三处不同**：①**按产品拆 endpoint**（无聚合入口）——取文档用 Drive `https://drivemcp.googleapis.com/mcp/v1`（原预设 `workspace.googleapis.com/mcp` 是设计稿占位、不存在）；②**无 DCR**——须用户在 Cloud Console 手建「Desktop」OAuth 客户端，手动填 **client_id + client_secret**；③**redirect 不收自定义 scheme**——Desktop 客户端走 **loopback `http://127.0.0.1:<port>`**（`resound://` 不行）；④token 交换/刷新**需带 client_secret**（`client_secret_post`）；⑤需报名 Workspace Developer Preview + 启用 Drive API & Drive MCP API；scope=`drive.readonly`+`drive.file`。
- **落地**：MCPSource 加 `needsClientSecret`/`oauthScopes`（均 Optional，旧 JSON 兼容；load 合并时配置字段以预设为准防漂移）。新增 [MCPLoopbackOAuth.swift](../Sources/ResoundCore/MCPLoopbackOAuth.swift)（`LoopbackOAuthServer`：NWListener 起一次性本机 HTTP，捕获浏览器回跳的 code/校验 state；非沙盒 App 无需 entitlement）。MCPOAuth：`OAuthServerMetadata.google` 已知端点（不依赖发现）、`authorizeURL` 加 `extraParams`（Google `access_type=offline`+`prompt=consent` 拿 refresh）、`exchange`/`refresh`/`tokenRequest` 透传 client_secret、`MCPToken` 存 clientSecret 供刷新。MCPModel：`connect` 按 `needsClientSecret` 分流——Google 先弹**手动凭证录入**（`credsEntry`，client_secret 只进 Keychain）→ `runManualLoopbackOAuth`（loopback redirect + 默认浏览器开授权页 + 带 secret 换 token）；标准 DCR 流抽成 `startConnect`。新增凭证录入模态（[MCPModals.swift](../Sources/ResoundApp/MCPModals.swift) `credsModal`，附 Cloud Console 链接 + 步骤说明）。
- **追加（同日稍后）：Google 预设也移除**。用户是**企业 Google 账号**——Cloud Console 被 IT 锁,**无法自建 OAuth 客户端**(只有一个普通 API key,不能做用户 OAuth),且 Drive MCP API 需 Workspace Developer Preview 资格(企业普遍未开)。结论:Google 这条**不在用户侧能解决**,从 `builtins()` 移除该预设。**但手动凭证 + loopback 全套骨架保留**(`needsClientSecret`/[MCPLoopbackOAuth.swift](../Sources/ResoundCore/MCPLoopbackOAuth.swift)/`credsModal`/`runManualLoopbackOAuth`/`OAuthServerMetadata.google`)——dead 但功能完整,IT 配合后恢复一个预设即可。**给用户的替代路径**:企业 Drive 文档走 Resound 现成「文档导入」(PDF/Word/PPT/HTML/图片 OCR)入同一知识库(失自动同步,但内容进检索/问答/纪要);或用零配置的 Notion/Jira。内置预设现仅 **Notion + Jira/Confluence**(`.google`/`.figma` 枚举 case + 图标保留防旧 JSON 解码失败)。README 双语再同步(去 Google Drive)。**编译+打包通过、App 已重启,未 commit。**

**踩坑：取回外部文档"无权限"实为取回工具没调对（2026-06-29）**：用户连上 Notion 后粘自己的 Notion 页面链接,弹「无权访问这条内容」。**根因不是权限**,是 `SourceAdapter` 取回逻辑两处错,且错误被笼统归成 `.noPermission`:
- ① **工具名精确匹配漏了带前缀的**:Notion 取回工具叫 **`notion-fetch`**(不是 `fetch`),旧代码 `fetchToolNames.contains(name.lowercased())` 精确比对 → 匹配不到 → 抛 noContent。
- ② **参数名/键乱传**:旧代码一次性传 `url`+`uri`+`id` 三个键。查实(ToolSearch 拉真实 schema):Notion `notion-fetch` 必填 **`id`**(接受 notion.so URL);Atlassian `fetch` 是 **`additionalProperties:false`** 且 `id` 要 **ARI**(非普通 URL)——多传键会被服务端直接拒。
- **修法=按工具真实 schema 调**:`MCPClientSession.tools()` 返回每个工具的 `paramNames`/`required`(从 `Tool.inputSchema` 的 `.object` 里取 `properties`/`required` 键);`SourceAdapter.bestFetchTool` 按关键字优先级(fetch>retrieve>get_page>read>get,排除 create/update/delete/search)选工具;`argKey` 从该工具声明的参数里挑(url 类优先,其次 id 类,再退化唯一必填/唯一参数);**只传那一个键、URL 当值**。错误分流:`noFetchTool`/`noContent` → `.unknown`(非权限),其余 → `.noPermission`;真实 error 经 `AppLog` 落盘(`resound.log`)便于排查。**教训**:托管 MCP 取回工具的「名字 + 参数名 + 是否严格 schema」三家都不同,不能写死一张名单/硬塞多个键,必须读 schema 适配。**Atlassian 仍有遗留**:它 `fetch` 收 ARI 不收 URL,得先 `search` 拿 ARI 再 fetch——本次未做(用户当前测 Notion)。编译+打包+重启,待用户复测 Notion 链接取回。

**外部文档取回/显示/反馈 一组修复（2026-06-29，接上条 UI 实测）**：用户连上 Notion 实测,连环修：
- **取回正文是 JSON 一坨**：`notion-fetch` 返回的是 JSON 包裹 `{title,url,text,...}`,正文在 `text` 且带一句 "Here is the result …" 前言。`SourceAdapter.normalize` 拆包:取 `text`/`content`/`markdown`、去前言、用 JSON 里的真实 `title`(代替 URL slug)、读 `last_edited_time` 当版本戳。
- **正文渲染空白**：拆包后 `text` 是 Notion **"enhanced markdown"**——混入 `<page>/<ancestor-path>/<properties>/<table>/<details>/<span>` 等 HTML 式标签 + **tab 缩进**;原生 markdown 渲染器把标签当 HTML 丢弃、tab 当代码块 → 显示空白(但 53KB 正文确实在盘上)。新增 [NotionMarkdown.swift](../Sources/ResoundCore/NotionMarkdown.swift)`clean()`(确定性、无 LLM):删元数据块(ancestor-path/properties/colgroup)、表格 `<tr><td>`→`cell | cell` 文本行、其余标签整体去除保留内文、去前导 tab、去标题尾 `{toggle=…}`、折叠空行;`looksLikeEnhanced` 探测后才清。**原始增强格式仍留档 `original.md`**。`normalize` 里接上。
- **关联无反馈 + 列表不刷新 + 像失败**：根因=`confirmLink` 一点就秒关弹窗,`importDocument`(写盘)→`indexDocument`(embedding,几秒/可能失败)在后台静默跑;若 indexDocument 抛错则文档已写盘但 `refresh()` 不调 → 文档页能看到、录音页没刷新、像失败。改:入库期间保持弹窗显示 `.importing` 转圈;成功才关弹窗+toast+`refresh()`;失败留弹窗显示红色原因+「重试」、`AppLog` 落盘、两条路径都 `refresh()`(反映磁盘真实)。
- **文档详情标题栏按钮压住标题**：标题 `VStack` 无 `maxWidth` 约束,长标题撑满与右上角按钮重叠。改:标题区 `.frame(maxWidth:.infinity)` 内部截断、按钮组 `.fixedSize()` 不被压缩。
- **Atlassian 遗留**(未做):`fetch` 收 ARI 非 URL,得先 search 拿 ARI 再 fetch。
- **「向本文档提问」空 + 索引脏**(2026-06-29 续):查索引发现三态不一致——`documents` 有干净 id 行、`doc_links` 有干净 id、但 `chunks` 只有**旧 hex 后缀 id 的 249 条孤儿**(第一次导入标题还是 URL slug 带 hex 时留下、删除时没清),当前文档 0 chunk → doc 问答按 id 过滤命中 0 → 空。两个根因:① **外部大文档建索引太重/易失败**——35KB 切 249 chunk,默认每 chunk 一次 LLM 做 contextual enrichment=249 次 LLM,慢且脆,正是入库时 `indexDocument` 在 `setDocLinks` 后、写 chunk 前抛异常的点(documents/doc_links 已写、chunks 没写)。改:外部文档入库/同步 `enrichContext: false`(只切块+embedding;`ingestImported` 调用 + `MCPIngest.resync` 都改)。② **删文档/改 id 的索引孤儿无人清**——`Index.deleteDocument` 逻辑本身对,但更早的删除没走到、或取回后标题变更导致 id 改变留下旧 id chunks。新增 `Index.purgeOrphanDocuments(validDocIds:)`(清 chunks/documents/doc_links 里不在 vault 的文档,复用 deleteDocument 走 vec0 连接——普通 sqlite3 CLI 删不了 `chunks_vec`),`DocumentsModel.load()` 启动跑一次兜底。实测启动后 249 孤儿清净。**chunk 偏多**(249/35KB≈140 字)留意但 enrich 关掉后非瓶颈,暂不动 chunker。全部编译+打包+重启通过,未 commit。

## Markdown 渲染器原生化 + 去 keep-alive + 一组性能修复（用户实测「好很多了」）（2026-06-26）

设计 [spec](superpowers/specs/2026-06-26-native-markdown-renderer-design.md)。用户反馈 Ask/转录/切页一系列卡顿，**全程先埋点（Perf.swift 卡顿看门狗+body 计数+measure）再改，数据驱动**——印证「性能优化先埋点别猜」原则：前几轮我猜的根因（替换字符串处理、reindex 阻塞主线程）都被数据否掉，真凶靠日志逐个揪出。

**埋点定位到的真凶链**（按发现顺序）：
1. 转录页替换/交互卡：`transcriptRow` 重渲 ~597 次/秒（157 行转录全列表重渲）——根因=行是 LibraryView 内联方法、读 vm.@Published，任何无关变更都全量重渲。`findMatchCount` 每次 body 重拼全文+不敏感扫描 4~9ms。→ **转录行抽成 `TranscriptLineRow: Equatable`**（值字段不变即剪枝）+ **findMatchCount 缓存**（lines/summaryText 变才失效）+ 查找跳转**去动画**（长转录里动画 scrollTo 会强制 LazyVStack 一次性实例化沿途所有行＝最早那 14s 冻结元凶之一）。
2. 「先进 Documents 再回 Library 查找」必卡（用户给的 A/B 实锤：A 不进 Documents 顺、B 进了卡）：根因=keep-alive 的 `pageVisible` 用 opacity 0 常驻，**SwiftUI 对 opacity 0 视图仍布局**，Library 查找触发布局时反复重排隐藏 DocumentsView 那篇整文 MarkdownUI（多秒冻结，且开销不在任何 body=纯布局）。
3. 即使加了「隐藏不布局」gate + Markdown 解析缓存，**切页仍 300~890ms**：残余是 **MarkdownUI 的布局**——它每块一棵嵌套 SwiftUI 视图树，整篇几百节点一次性布局。这是结构性瓶颈。

**根治（用户拍板：原生自绘替换 MarkdownUI；嵌套列表硬需求；解析器选 swift-markdown）**：
- 新增 [MarkdownNative.swift](../Sources/ResoundApp/MarkdownNative.swift)：`swift-markdown`（Apple 官方 cmark-gfm 包装，纯解析）解成 AST → 递归自绘原生 SwiftUI。**段落塌缩成单个 `Text(AttributedString)`**（MarkdownUI 每段几十个嵌套视图 → 1 个）；**顶层块装进 LazyVStack 虚拟化**（大文档只布局可见 ~15 块，不再一次性 100+）；Document 按原文缓存。覆盖标题 h1–h4/粗斜删/行内码/链接/**多级嵌套列表（逐层缩进 18pt + •◦▪）**/有序/任务列表 ☐☑/引用/代码块/**GFM 表格**，观感对齐原 resound 主题。`SummaryMarkdown` 内部换实现，7 处调用点零改；`Package.swift` 依赖 `gonzalezreal/swift-markdown-ui` → `apple/swift-markdown`。
- **去掉 keep-alive**：渲染够快后，`RootView` 从「懒挂载+常驻 ZStack（opacity 切换）」回归「只渲染当前页」条件渲染；删 `pageVisible` 环境键/gate/`mounted`。隐藏页根本不存在 → 跨页布局干扰类问题（含上面 #2）从根上消失。代价：切页丢失视图本地 @State（滚动位置回顶），数据由 app 级 @StateObject 保活不丢——用户认可。
- 实测：切页卡顿从 500~890ms（偶发 3~14s 冻结）→ 多数无卡顿条目（<100ms）、零星 100~312ms，长冻结消失。

**踩坑**：①`swift-markdown` 的 `Text`/`Table`/`Link`/`Image` 节点名与 SwiftUI 冲突 → 一律 `Markdown.` 限定。②`plainText` 只在 `PlainTextConvertibleMarkup` 上，`any Markup` 要 `as?` 转。③节点 children 的 Element 类型（`Markup` 存在类型 vs `InlineMarkup`）不能直接喂泛型 `Sequence`，统一 `Array(node.children)`（[Markup]）。④keep-alive 的「切页重解析」曾是当初引入它的理由——现 Markdown 解析已缓存 + Ask 早已 LazyVStack，重解析成本没了，故能安全回退条件渲染。

**另修：本场/文档提问追问不带上下文**。`answerInRecording`/`answerInDocument` 原检索用追问原文（「时间线呢」嵌入差→空命中→「没有相关内容」），历史只喂了综合层。修=检索前先 `condensedQuery`（有历史则复用 `QueryPlanner` 带历史改写成可独立检索的查询，只取其 query；无历史原样），与全局 Ask 一致。CLI/实测：「时间线呢」→检索「客户迁移 时间线」hits=6。

## 录音浮窗（屏幕级可拖动指示器）落地（编译+打包+启动通过，待实机）（2026-06-26）

**来源**：Claude Design handoff（`Resound.dc.html`）。原型里浮窗是 App 窗口内的绝对定位药丸（脉冲红点 + 计时 + 停止方钮，底部居中，可在窗口内拖拽），并在「设置 › 通用」给了 `recBadge`「录音浮窗」开关（默认开）。

**关键设计决策——做成屏幕级浮动 NSPanel，而非窗口内覆盖层**。原型受限于单一 HTML 画布只能画在窗口内，但这个功能的本意是「录音时（人在 Meet/Chrome 里、Resound 主窗常被最小化/关闭，App 仅在菜单栏后台）也要持续可见并能一键停录」。所以唯一有用的原生形态是**跨 App、跨 Space、全屏可见**的浮动面板。仓库已有 [MeetingPanel.swift](../Sources/ResoundApp/MeetingPanel.swift) 同样的成熟范式（borderless + nonactivatingPanel + `.floating` + canJoinAllSpaces），直接同构复用，不另造轮子。

**实现**（新增 [RecBadgePanel.swift](../Sources/ResoundApp/RecBadgePanel.swift)）：
- `RecBadgePanelController` 单例，App 启动 `configure(recorder:app:)` 一次（在 [ResoundApp.swift](../Sources/ResoundApp/ResoundApp.swift) onAppear，紧跟 MeetingPanel）。订阅 `recorder.$phase` 显隐、`app.$isDark` 主题重建。
- `RecBadgeCard`（SwiftUI）= 脉冲红点 + 计时 + 停止方钮，外形按原型（Capsule、pal.elev 底、borderStrong 描边、大阴影）。**计时靠 `@ObservedObject var rec` 自动刷新，浮窗 NSHostingView 只建一次不重建**（避免每秒重建丢动画/抖动）。停止钮调 `recorder.stopAndIngest()`。
- 拖拽=`isMovableByWindowBackground=true`（药丸主体即拖拽区，停止按钮自吃点击不触发拖窗）；位置记忆=`setFrameAutosaveName`；首次默认主屏底部居中略高于 Dock。
- 开关：键 `resound.toggle.recbadge`（`RecBadgePanelController.recBadgeKey`，默认开），SettingsModel 加 `@Published recBadge`，didSet 写 UserDefaults + 发 `RecBadgePanelController.toggleChanged` 通知 → 录音中切换即时显隐；SettingsView「通用」加 toggleRow。
- 显示条件：`recorder.isRecording && badgeEnabled`（读 UserDefaults 取最新值，与 RecordingController 读 autoDetect 等开关同模式）。

**零回归**：纯新增独立面板 + 一个开关，不碰录音/转写/检索任何既有路径；关掉开关行为同现状。

## Ask 统一检索架构 · 第一批地基（落地+CLI 全绿，待 App 重建）（2026-06-26）

**背景**：Ask 原只有 qa/digest 两形状，擅长小窗口回顾/具体事实，但跨长时间主题回顾撞墙（digest 无上限塞全库摘要+主题盲；qa 仅 top-8 太浅），且缺人物/时间线/对比维度。设计见 [spec](superpowers/specs/2026-06-26-ask-scenarios-unified-retrieval-design.md)。

**架构决策**：检索 = **过滤层（圈子集，可 AND 组合）× 综合层（选一种输出形状）** 两个正交维度。这是"7 场景不互斥"的根本——多数是同一引擎换收尾。②长跨度/⑦演变/⑧对比**共用一台引擎**（主题检索圈子集→综合），只换形状。综合数据源=**混合**（录音摘要 + 语义命中片段；用户拍板，不只读摘要也不全量原文 map-reduce）。

**第一批实现（覆盖 ①②③④⑤ + 顺带 ⑦）**：
- **QueryPlanner v2**：单次 LLM 输出 `{query, shape∈qa/digest/timeline/compare, filters{date_from,date_to,speakers,source}, recency, compare_sets}` + 意图分类规则（含上轮"时间是过滤 vs 话题"的区分）。`dropFutureRange` 防御保留。
- **过滤层零 schema 改**：`chunks` 已有 `recording_date`/`person_id`/`source_kind`/`doc_id` 四列全可查。新增 `Index.Filters` 结构 + 统一 `filterClause` 拼 SQL（vector/FTS 共用），speaker→`person_id in (...)`、source→`source_kind`。
- **检索宽度随 shape 自适应**：qa 保持 final≈8（防稀释）；digest pool 放大到 120、候选 60、片段 40、子集最多 60 条录音——目的是**找全相关录音**而非挑 8 段。
- **digest 引擎重构**：短跨度（≤40 天，这周/这个月）= 只喂范围内全部录音摘要（**零回归** ≈ 旧 digestAnswer）；长跨度 / 无时间范围 = 主题检索定子集 + 每条录音附命中片段佐证。超 12 条或 24k 字 → **map-reduce**（分批 map 出局部要点 → reduce 合并）。彻底替掉 `recordingsInRange` 无 LIMIT 全拼的隐患。
- **qa 安全兜底（根治"没有录音"挡死）**：带过滤检索为空 → 按 speaker→time→source 顺序逐步放宽再试，最后无过滤兜底。**绝不空手挡死**。

**踩坑**：规划器对"**我和 Jerry**""**Jerry 和我**"会把说话人整个丢空——因为它把"我"也当成一个待筛说话人后犯晕。`person_id` 里"我"=提问者本人根本不是可筛项。**对策（prompt）**：明确"我/我们/自己=提问者本人，不是可筛说话人，只筛另一方"，补例后两种措辞都正确抽出 ["Jerry"]。又一次印证 LLM 抽取的杠杆在 prompt。

**CLI 实测全过**：③"OS 最新迁移策略"→qa+识别近因；④"这个月开了哪些会"→digest 短窗口只摘要；②"我做了哪些管理改进"→无范围走主题子集；⑤"我和 Jerry 聊过什么"→👤Jerry 过滤；⑦"OS 迁移怎么演变的"→真按 2025-12→2026-06 时序串叙事且跨越全史（证明绕开了 8 段限制）；兜底"上周 Zhang2333 聊火星殖民"→放宽后诚实答"无此内容"而非挡死；普通无过滤 qa 零回归。

**残留（已在同日批2+批3 补完，见下）**。

## Ask 统一检索架构 · 批2 近因加权 + 批3 compare + App 意图 chip（落地+CLI 全绿+已重建，待实机）（2026-06-26）

- **批2 近因加权（③）**：`applyRecency` 把 rerank 名次（相关度 rel）与录音日期的时间衰减（半衰 120 天、文档中性 0.5）融合 `0.6·rel + 0.4·rec` 重排取 topK。仅 `recency=true` 触发（"最新/目前/现状"），并先多取候选（fetchK=max(topK,24)）再加权，避免污染普通检索。
- **批3 compare（⑧）**：`compareAnswer` 对 `compareSets` 两个集合各自带过滤检索（各 10 段），喂"分两栏概述各自要点 + 一段点明差异"的 prompt。判不出两集合则返 nil 落 qa 兜底。
- **踩坑：flash 不认 compare**："这周和上周的1on1有什么不同"先被判成 qa。加规则没用，**加 few-shot 示例**（compare/我和X/下半年/最新 四条 input→JSON）后立刻正确判 compare 且不破坏"下半年"回归。再次印证 flash 的强杠杆是 few-shot，不是堆规则。
- **App 意图 chip**：`ChatVM.intentChip(plan)` 生成"汇总/时间线/对比 · 👤人 · 仅文档/仅录音 · 最新优先"（qa 无过滤返 nil 不打扰），`Msg`/`StoredMsg` 加 `intent` 字段持久化，渲染成 scope 图标药丸（让用户看见系统怎么理解了问题、便于发现误判）。`.emptyTime` 文案改成"放宽筛选后仍无相关内容"（兜底后空只意味着真没匹配，不再是"这段时间没录音"）。
- **CLI 复验**：⑧→双栏对比 + 两周日期正确；③→qa+近因；"下半年规划"仍 qa 不误筛。编译+`bundle-app.sh release`+启动通过。

---

## 踩坑：时间感知问答把「话题里的时间词」误当录音筛选（已修，编译+CLI 实测）（2026-06-26）

**现象**：问「AfterShip OS **下半年**的规划是什么」→ App 显示「🗓 时间范围 7月1日–12月31日」+「（这段时间没有录音）」。明明 vault 里有大量相关录音/文档，却被一句话挡死。

**根因**：`QueryPlanner`（LLM 抽时间范围）把「下半年」解析成了**录音发生的时间**（Jul1–Dec31）去过滤 `recording_date`，但这里「下半年」其实是**被讨论话题的一部分**（问的是"关于下半年规划的内容"，不是"在下半年录的音"）。原 prompt 没区分这两种语义 → digest 路径按这段日期查录音 → 空 → 兜底文案。叠加一个巧合：相对今天（2026-06-26）「下半年」整段都在**未来**，录音不可能存在，必空。

**修复**（两道，`QueryPlanner.swift`）：
1. **改 prompt（主修，杠杆所在）**：明确「date_from/date_to 仅用于按**录音发生的时间**筛选」，并给出区分规则 + 正反例——时间词修饰"录音/会议/对话发生在何时"才填日期（"昨天的1on1""上周开了哪些会""6月有哪些会议"）；时间词若是话题名词的一部分（修饰"规划/计划/目标/预算/路线图"，问内容而非录音时间）则两端必须 null、时间词保留在 query（"下半年的规划""Q3 目标""明年的计划""2025年的预算"）。
2. **加防御 `dropFutureRange`**：`date_from` 字典序严格晚于今天 ⇒ 整段在未来（date_to≥date_from）⇒ 录音不可能在未来 ⇒ 丢弃范围退回无过滤问答。纯未来窗口做录音筛选必空，安全网不会误伤任何合法过去/含今天的范围。

**CLI 实测**：①「AfterShip OS 下半年的规划」→ 不再出时间范围，正常 qa 检索给出带引用真实答案（混引 📄 文档 + 🎙️ 录音）；②回归——「上周开了哪些会」→ 仍抽 06-15~06-21 digest ✓、「这个月录的会议都聊了什么」→ 仍抽 06-01~06-26 digest ✓，合法录音时间筛选无误伤。

**教训**：时间表达天生歧义（修饰录音事件 vs 修饰话题）。LLM 抽取类逻辑的杠杆还是 **prompt**（给清区分规则 + 正反例），与上一条 tidy「真正杠杆是 prompt」同源。代码侧只补"物理不可能"的硬防御（未来录音）。

**待实机**：App 需重建才生效（改在 ResoundCore），与 P3 等同批——**录音结束后**再 `killall Resound`+`bundle-app.sh release`+`open`。重建后在 Ask 里复测这条问句即可。

---

## 文档 P3 增强：PDF/图片 OCR 提取后 LLM 排版整理（编译+CLI 实测，已重启待实机）（2026-06-25）

**诉求**：用户传 PDF 后提取出文本但 markdown 排版乱（标题被拆成多行、每页重复 Notion 页眉页脚/页码、表格挤成一行）不可读。要在文本识别后用 LLM 保语义整理排版。

**做了什么**：新增 [MarkdownTidier.swift](../Sources/ResoundCore/MarkdownTidier.swift)——`tidy()` 按行分批（≤4000 字/批、限并发 4）调 ChatClient 整理，严格 reflow prompt（保全部实质信息、删重复页眉页脚页码、合并拆行标题、重建 markdown 表格；禁改写/总结/翻译）；双重安全闸（单批输出<原 50% 回退该批 / 全局<原 50% 回退原文）+ 异常回退，**绝不丢内容**。`tidiedExtraction(result:config:model:)` 仅对 `sourceFormat ∈ {pdf,image}` 生效，接在 extractDocument 之后、写 content.md 之前（App `ingestFile` + CLI `import-doc` 共用）。新增 `.tidying`「整理排版中…」进度档；CLI `extract-doc --tidy [--model X]` 供无头调试。

**关键决策与依据（含一次自我纠错）**：默认模型 = **`config.correctModel`（v4-flash）**，即用户原意「沿用转录校对那套」。
- **踩坑+纠错**：我一度误判「flash 整理不动、必须上 pro」。真相是**第一次测 flash 用的是保守版 prompt**（"不准删任何内容+拿不准就原样保留" 与 "去页眉页脚" 自相矛盾→模型选择不动）。我随后**同时**改强 prompt 又换 pro，把功劳错记到模型上。用户质疑后**重新公平对比**：同一版强 prompt 下，**flash 连跑 3 次都能正确整理**（标题合并/删页眉页脚/重建表格，14243→~13.5k），与 pro 基本同档。**真正的杠杆是 prompt（给够"删噪声/合并/重建表"的明确授权），不是模型**。故默认回 flash；`--model`/`tidiedExtraction(model:)` 仍可覆盖成强模型。
- **教训**：A/B 一次只改一个变量。同时改 prompt + 模型，把 prompt 的功劳错算给了模型，差点把默认模型钉错。

**旧文档回溯**：tidy 只在导入时跑 → 上线前导入的旧文档不会自动整理。新增 CLI **`retidy-doc <docDir>`**（从 original.* 重提取→整理→重写 content.md→重建该文档索引）补这个缺口；已对用户那份 AfterShip OS doc 跑过（14243→13309、33 chunks 重建）。

**取舍/残留**：分批拼回可能跨批标题层级略不一致（可接受）；flash 偶发一次性"原样回吐"过（多次未复现，安全闸不拦"原样"但不丢内容，重导即可）。

---

## 踩坑：会议录音转写失败重试后「丢会议名、id 变文件名」（已修，编译通过待实机）（2026-06-25）

**现象**：用户报「录音本来拿 Google Meet 名字，转换后名字变了」。查真实 vault：有条 `source:meeting` 录音 `id=2026-06-25-1912-1782385867-resound-meeting-<uuid>`（文件夹名是抢救音频的临时文件名）而非会议名 slug，旁边还有条同会议、id 正常的 `…-platform-department-weekly-meeting`。

**根因**：`LibraryModel.ingestOne`（导入/重试/会议失败兜底重试**共用**路径）**写死 `title: nil`** 调 `IngestPipeline.ingest` → `displayTitle` 落回 `defaultTitle(from: audioPath)` = 抢救音频文件名 `<ts>-resound-meeting-<uuid>`。而 `recordFailedRecording` 明明把会议名存进了 `ImportItem.name`（仅用于显示），却没传给 ingest。直录成功路径（`RecordingController.stopAndIngest` 直接调 ingest 带 title）不受影响——**仅"会议录音转写失败→重试"这条会中招**：重试后 title+id 都变成文件名乱码（用户多半事后手动 `renameRecording` 改回 title，故 manifest.title 看着对、但文件夹 id 仍是乱码）。

**修复**：`ImportItem` 加独立 `title: String?`；`recordFailedRecording` 写 `item.title = 会议名`；`ingestOne` 改传 `title: p.title`；`startImport` 重建 ImportItem 时保留 `source/title`。普通文件导入仍 `title:nil` 走 `defaultTitle`（文件名去扩展名）——**零回归**。已坏的历史文件夹 id 不迁移（只是目录名，功能无碍）。

**教训**：共用 ingest 辅助函数图省事写死 `title:nil`，把上游辛苦保留的标题在汇聚点丢了。多入口共用的辅助函数，**该透传的字段要透传到底**，别在中途硬编码默认值。

---

## 文档模块 P3：富格式解析（PDF/docx/pptx/HTML/图片）—— 自研零依赖（M1 CLI 验证全绿，M2 待实机）（2026-06-25）

**背景/诉求**：导入只吃 md/txt；用户要导入真实会议材料（PDF/Word/PPT/HTML/图片含扫描件）。spec [specs/2026-06-25-documents-p3-rich-formats-design.md](superpowers/specs/2026-06-25-documents-p3-rich-formats-design.md) / 计划 [plans/…-p3-…-plan.md](superpowers/plans/2026-06-25-documents-p3-rich-formats-plan.md)。

**关键决策与依据**：
1. **选「自研零依赖」而非用库**。调研最优库 **SwiftText**（MIT，自带标题推断+表格、macOS 26 自动升级结构化 OCR），但它用 **Swift package traits（SE-0450）需 tools-version 6.1**；而升 6.1 要么升 macOS 15（Xcode 16.3 要求；用户在 14.5，**动静太大**），要么装独立 toolchain（build/打包要切 `TOOLCHAINS`、SwiftPM 无完整 Xcode 有小毛病）。用户原选「升级用库」，确认要升系统后改判 → **退回自研**。底层能力同源（都是 PDFKit/Vision），自研只多写标题推断/表格/mini-zip 代码，换来**零升级零依赖**，当前 Swift 6.0.3/macOS 14.5 直接可跑。`Package.swift` 不动、不加 SPM/C 依赖（系统框架 import 即自动链接）。
2. **PDF 不直接 OCR**：数字版用 PDFKit `attributedString` 取文本+字号（字号/加粗→`#`/`##` 排版推断标题），**仅扫描件**（文本层近空）才渲染每页走 Vision OCR——直接 OCR 数字 PDF 反而丢真字、引识别错。
3. **OCR 范围/语言**：图片必走 + 扫描型 PDF 回退；`recognitionLanguages=["zh-Hans","zh-Hant","en-US"]`、accurate。
4. **mini-zip 用 Apple Compression 框架**：docx/pptx 是 zip+XML，手写 ~150 行最小 zip 读取器，`compression_decode_buffer(COMPRESSION_ZLIB)` 正好解 zip 条目的 raw deflate（Apple 的 COMPRESSION_ZLIB = 无头 raw deflate），**不 shell out、不加依赖**。
5. **架构=单一入口 + 一处接入**：新增 `DocumentExtractor.extractDocument(url)→ExtractResult{markdown,sourceFormat,warnings}`（**失败不抛**，空正文+warnings，原件照常留档）；`DocumentStore.importDocument` 加 `originalFileURL`（拷贝真原件为 `original.<ext>`，nil 时与现状逐字节一致）；下游切块/embedding/检索/问答/纪要纳入**零改**。

**做了什么**：新增 [DocumentExtractor.swift](../Sources/ResoundCore/DocumentExtractor.swift) + [MiniZip.swift](../Sources/ResoundCore/MiniZip.swift)；改 `Document.swift` importDocument；CLI `import-doc` 接 extractDocument + 新增 `extract-doc` 调试命令；App 侧 `importFiles/importFile/ingestFile`（后台 Task.detached 解析 + 真原件 + warnings→toast）、`DocImportItem.Status.parsing`、文件选择器 `docImportContentTypes()`。

**踩坑**：①HTML 粗体正则 `<(?:strong|b)[^>]*>` 把 **`<body>`** 当成 `<b>`（b+"ody"）→ 开头多 `**`、错位。**对策**：标签名后须接 `>` 或 `\s` 属性（`<(?:strong|b)(?:\s[^>]*)?>`），同样修 h1-6/li/a。②自制测试 PDF（headless swift 渲染）PingFang 被替换成 Times → 中文标点落私用区乱码——**是造样例的副作用，非提取器问题**（真 Word/Pages PDF 正常），但提醒：测 PDF 解析要用真实/嵌字体 PDF。

**验证**：CLI `extract-doc` 无头实测 md/txt/html/docx/pptx/pdf/png 全过（docx 表格、pptx 分页、pdf 字号标题、png OCR 均正确），broken.docx 兜底告警不崩，完整 `import-doc` 落 content.md + 真 original.pdf + 建索引全绿。**M2 App 仅编译验证**（用户录音中，未 `killall` 重建）。

**未做/留后续**：macOS 26 的 Vision `RecognizeDocumentsRequest`（结构化表格/列表，以后 `#available` 接）；Excel；P4 在线源；内嵌图片图注 OCR。PDF 表格/多列在 14.5 受 PDFKit 文本层限制偏弱（已记取舍）。

---

## 文档模块 P2：纪要生成纳入关联文档（编译通过，待实机验收）（2026-06-25）

**背景**：P1 把文档做成与录音平级的检索/问答来源后，用户的原始诉求「文档辅助 LLM 生成」进入 P2。经三轮澄清锁定**最小形态**：录音侧「会议摘要」生成时自动把本场关联文档当背景。spec [specs/2026-06-25-documents-p2-summary-with-docs-design.md](superpowers/specs/2026-06-25-documents-p2-summary-with-docs-design.md)。

**三个定调决策**：①核心形态=增强现有录音侧纪要（非独立生成新文档）；②文档注入=**全文 + 字数上限兜底**（非检索式裁剪）；③可见性=**自动用 + 可见**（复用 P1 的「相关文档」卡 + 摘要区一行提示）。

**做了什么**：
- Core：`Document.swift` 加 `linkedDocumentTexts(vaultRoot:recordingId:)`（按 document.yaml.links 反查关联文档正文）；`Prompting` 加 `maxReferenceDocChars=16000`；`Summarizer` 加 `buildReferenceDocsBlock`（拼「参考文档」块，顶部消歧提示，超限边界截断+标注「已截断」/「其余 N 篇未纳入」）；`summarize(referenceDocs:)` 加 `{documents}` 占位符（模板含则用、不含但有文档则注入到 `{transcript}` 前——镜像现有 `{transcript}` 兜底）。
- **关键决策：gather 放在 Core 的 `IndexPipeline.summarizeRecording`**（从 `config.vaultPath` 反查 + 传 referenceDocs），而非 App 各处——所有摘要触发路径（手动生成 / 重新生成 / 录音入库后自动摘要）**一处改、全路径生效**，比原 plan 的「App 侧 gather(T2.1)」更省更不易漏。
- App：`LibraryView` 摘要区加可点提示「本场关联的 N 篇文档已作为背景纳入」（点击滚到上方「相关文档」卡，复用 ScrollViewReader + `id("rs-related-docs")`）；空状态加「将纳入 N 篇文档」提示。Templates 页占位符说明 + 插入 chip + `SummaryTemplate` 注释加 `{documents}`。README 双语 + STATE/DECISIONS 同步。

**取舍**：
1. **不持久化「本次实际用了哪几篇」**：提示由当前 links 实时推导，事后改关联会轻微不一致——可接受，省存储 schema。
2. **全文+上限**而非检索式裁剪：会议文档多为中等体量，全文最忠实；检索式留作后续可选。
3. **零回归是硬约束**：referenceDocs 为空时 `summarize` 组出的 prompt 与改动前逐字节一致（{documents} 不注入、replace 为 no-op）。
4. **消歧提示**写进块顶（「文档是背景、请优先以转录为准，别当成会上说过的话」），降低 LLM 把文档内容误当作发言。

**未做（仍留后续独立 spec）**：Documents 页独立「生成新文档」(手选多来源)、Ask 答案存成文档、P3 富格式、P4 在线源。

**待实机验收**：①给录音关联文档→生成摘要应体现文档背景+提示出现；②无关联→同今天（零回归）；③超长文档→截断不崩；④模板手写 `{documents}`→位置正确。

## 文档模块 P1 UI 接线落地（M3，App 编译通过）（2026-06-25）

**做了什么（Wave 3，按用户的 Claude Design handoff 设计稿 `Resound.dc.html` 落地）**：
- **主题/导航**：Theme 加 `doc`/`docSoft` 蓝色 token（浅 `#3f72b8` / 深 `#7aa7e0`，取自设计稿），与录音橙、警示色并列；`AppModel.Page` 加 `.documents`；RootView 主导航入口（侧栏 `doc.text` + 角标）、TopBar 标题、content 懒挂载常驻；ResoundApp 注入 `DocumentsModel` 并启动即 `load()`（录音详情「相关文档」反查依赖它，不能等进 Documents 页才加载）。
- **文档主面** [DocumentsView.swift](../Sources/ResoundApp/DocumentsView.swift)：左列表（标题/导入按钮、搜索、标签筛选 chips、导入进度行、文档行带标签+日期+关联数、空态）；右详情（header+编辑/查看原件/删除、元数据标签、关联录音卡、tab=文档/向本文档提问）。正文用 `SummaryMarkdown` 渲染；「向本文档提问」镜像 recAskTab（打字机+本篇引用折叠）。
- **导入/关联弹窗**（DocumentsView 内两个 struct，自带 @State 表单）：`DocImportModal`（选择文件/粘贴文本切换 + 标题 + 标签 chips）；`DocLinkPickerModal`（两模式 staged：fromDoc 选录音 / fromRec 选文档，复选 + 「完成」才落盘；fromRec 还有「导入新文档…」自动回关）。编辑/删除模态在 Overlays。
- **关联双向**：DocumentsModel 重构 link picker 为 `LinkPickerMode{fromDoc,fromRec}` + `linkWorking` 工作集 + `applyDocLinks`/`applyRecLinks`（后者对受影响的每篇文档增删 `recording:<id>`）；`relatedDocuments(forRecording:)` 给录音详情反查。录音详情 [LibraryView.swift](../Sources/ResoundApp/LibraryView.swift) 加「相关文档」卡（PlayerBar 与 tabBar 之间）。
- **Ask 跨源引用** [ChatView.swift](../Sources/ResoundApp/ChatView.swift)/[ChatStore.swift](../Sources/ResoundApp/ChatStore.swift)：`Cite` 加 `isDoc/docId/docTitle`（StoredCite 同步、缺省 false 向后兼容）；`ask()` 按 `hit.isDocument` 分流；MessageRow 引用卡分「🎙️录音(橙、点击跳录音)」「📄文档(蓝、点击跳文档)」；点文档引用→`DocumentsModel.openFromCite(docId:snippet:)` 切到 Documents、选中、正文 tab、`docHighlight` 在正文上方显示被引原文高亮卡。

**取舍**：
1. **正文渲染复用 MarkdownUI（`SummaryMarkdown`）**，不照搬设计稿的手写 markdown block 渲染器——保持全 App 一致、复用既有高质量渲染。代价：无法精确高亮「被引的那一段」，故文档引用跳转改为「正文上方一张高亮卡展示被引原文」，达成「看到被引内容」的意图。后续若要精确段落高亮需引入带 anchor 的 block 渲染器（留作 P 后续）。
2. **DocumentsModel 启动即全量 `load()`**（不像 Library 的 prefetchCount 懒加载）——因为录音详情「相关文档」要随时反查，文档扫盘很轻（小 yaml），值得。
3. **改关联不重 embedding**（沿用 M2 决策）；关联事实源是各 document.yaml 的 links，`doc_links` 表只是检索镜像。

**待实机验收**：侧栏入口/角标、导入(文件+粘贴)→建索引→入列表、详情正文/编辑/删除/查看原件、关联双向(三入口)、全局 Ask 文档引用+跳转高亮、向本文档提问。

## 开源：repo 设为 public + 体检（2026-06-25）

**做了**：把 `Wynne-cwb/resound` 设为公开前的安全体检 + 收尾。结论：代码与全部 git 历史**无任何 key/token 泄露**，`.env`/`*.sqlite`/`vaults/` 从未进过 git。处理项：①`experiments/diar-py/*.py` 写死的 `/Users/wb.chen/...` 绝对路径 → `os.path.dirname(__file__)`（不再泄露用户名）；②README 拆**英文为主双语**（[README.md](../README.md) + [README.zh-CN.md](../README.zh-CN.md)），顶部互切；③`.gitignore` 补 `__pycache__/`。**坑/取舍**：提交者邮箱（QQ）在全 commit 上，公开即永久——用户判断可接受，**不改写历史**（改写会变所有 SHA、收益低）。私有 vault repo `wayne-resound` 含个人数据，**不应在公开文档当模板**：删掉 README 的模板 TIP，改成「从零建自己 Vault」可复制脚手架；data-contract/DECISIONS/CLAUDE 里的具体引用泛化为 `<你>/my-resound-vault`（名字仍残留在旧 commit 历史里，但私有 repo 名≠访问权，无实际风险）。

## 文档模块 P1 视图模型落地（M2，App 编译通过）（2026-06-25）

**做了什么（Wave 2，无 UI 依赖，为 M3 接线准备）**：
- Core 补 [Document.swift](../Sources/ResoundCore/Document.swift)：`DocumentSummary`(Identifiable/Hashable) + `listDocuments`/`loadDocumentSummary` + `DocumentStore.updateManifest`（就地重写 document.yaml 改标题/标签/关联，保留 id/format/importedAt）。
- App 新增 [DocAskStore.swift](../Sources/ResoundApp/DocAskStore.swift)：doc-chats.json 按 docId 分桶（镜像 RecAskStore；文档 cite 只有 snippet，无说话人/时间）。
- App 新增 [DocumentsModel.swift](../Sources/ResoundApp/DocumentsModel.swift)（@MainActor ObservableObject，镜像 LibraryModel）：列表/搜索、导入（文件 NSOpenPanel + 粘贴文本，异步 importDocument+indexDocument，进度 DocImportItem）、编辑元数据、删除、**关联录音双向**（改关联只重写 yaml + `Index.setDocLinks` 镜像，不重 embedding）、**向本文档提问**（answerInDocument + 打字机 reveal + 按 docId 持久化）。

**取舍**：①改关联不重新 embedding——关联是元数据，重写 document.yaml + 更新 doc_links 镜像即可，省去整篇重嵌入。②DocumentsModel 与 LibraryModel 各自持有私有 cfg()/vaultURL()/dim()（轻量重复，避免耦合，与现有风格一致）。③M2 视图模型暂为「未接 UI 的就绪件」，待 M3 拿设计稿后绑定 + 注入 app 环境 + 加主导航入口。

## 文档模块 P1 后端落地（M1，CLI 验证通过）（2026-06-25）

**做了什么（Wave 1 后端，UI 无关）**，按 [plans/2026-06-25-documents-p1-plan.md](superpowers/plans/2026-06-25-documents-p1-plan.md)：
- **T1.1** 新增 [Document.swift](../Sources/ResoundCore/Document.swift)：`DocumentManifest`（resound.document/1：id/title/source_format/imported_at/tags/links）+ `DocumentStore`（写 documents/YYYY/MM/<id>/ 的 document.yaml+content.md+original；日期-slug id，冲突追加序号）+ `parseDocumentManifest`/`documentContent`/`findDocuments` 自由函数。复用既有 `slugify`/`iso8601`（删了重复定义）。
- **T1.2** [Index.swift](../Sources/ResoundCore/Index.swift)：`chunks` 加 `source_kind`('recording'|'document', default recording) + `doc_id`（`addColumnIfMissing` 增量迁移）；新增 `documents`/`doc_links` 表；`insertChunk` 的 recordingId 改可空 + 加 sourceKind/docId；`SearchHit` 加 sourceKind/docId/docTitle；`vector/ftsSearch` select 出新列 + left join documents 取标题 + 加 docId scoping；新增 upsertDocument/deleteChunks(docId:)/setDocLinks/documentsLinked(toRecording:)/deleteDocument。
- **T1.3** Chunker 加 `chunk(text:)`（无时间轴：空行/Markdown 标题分块，累积到 targetChars 切，超 maxChars 硬切，start/end=0）；IndexPipeline 加 `indexDocument`/`indexOneDocument`（读 yaml+content→切块→enrichment+embedding 复用→insertChunk(document)+镜像 doc_links；recording_date=null 故不参与时间过滤），`build` 加 documents/ 并行循环。
- **T1.4** CLI 新增 `import-doc <file> --vault [--title --tags --link --index --no-context]`（无头验证主入口）；注册进 subcommands。
- **T1.5** IndexPipeline `search` 加 docId 参数；新增 `answerInDocument`（按 docId scoping）；Synthesizer 与 CLI Ask「来源」按 sourceKind 区分 `📄文档：标题` / `🎙️录音 日期 id @时间 👤人`。

**验证（CLI，真跑 embedding + chat；临时 vault/index 不污染真实数据）**：
1. 导入一篇含独有事实的 md（--no-context）→ vault 结构正确、1 chunk 入库 source_kind=document；
2. 纯文档问答 → 答案命中 + 来源标 `📄`；
3. 真实旧 index 打开自动迁移出 source_kind/doc_id 两列，录音问答零回归（🎙️ 引用含说话人+时间完好）；
4. **真·跨源**（复制真实 index + 加该文档）问横跨问题 → 一段答案里同时引用 📄文档[1] 与 🎙️录音[2-8]，正确区分。

**坑/取舍**：①`slugify`/`iso8601` ResoundCore 里已有（IngestPipeline），首版重复定义致编译冲突 → 删重复、复用现有（slug 加 60 字上限）。②文档块 `recording_date=null`：有意为之——避免「上周导入的文档」污染「上周的会议」这类时间过滤查询；文档仍进全局/无时间过滤问答。③`insertChunk` recordingId 由 String 改 String?，旧录音调用（传 String）隐式兼容、零改。

## 文档模块 P1 设计（地基）（2026-06-25）

**背景**：Resound 定位「会议知识库」，会议常伴文档做信息同步，需支持文档上传并与录音结合、辅助 LLM 检索与生成。整体是大方向（3 类生成诉求 + md/PDF/docx/PPT/在线多格式），故**分期**，本轮只设计 **P1 地基**。spec：[superpowers/specs/2026-06-25-documents-p1-design.md](superpowers/specs/2026-06-25-documents-p1-design.md)。

**关键决策（与用户对齐）**：
- **D1 文档=wiki 一等公民，可关联 0~N 场录音、也可不关联**（不是「会议附件」）。最 wiki-native，现有 `notes/`+`chunks` 几乎已备好。
- **D2 主干方案 A：边缘归一化**——各格式入库转纯文本/markdown，下游只认归一化文本、原件留档；结构感知（页码/页号）作后续增量增强（方案 B），外部转换器/LLM（方案 C）仅难格式局部兜底、默认本地优先。
- **D3 分期 P1→P4**：P1 地基（md/txt 一等公民+跨源检索问答+手动关联）/ P2 生成 / P3 富格式抽取(PDF/PPT/docx，OCR 最后) / P4 在线集成(Google Docs/Notion/URL)。第一期即可用，不必等所有格式做完。
- **D4 `documents/` 与 `notes/` 分两个实体**：notes=app 内手写自由笔记；documents=导入的外部文档（带原件/格式/导入溯源）。P1 都是 md 但语义与未来不同。

**技术地基（已核对现状）**：检索/问答管线（hybrid→RRF→rerank→synthesize）是 **source-agnostic** 的——文档切块进 `chunks` 即自动可检索/问答；`chunks` 的 source 本就是个 `recording_id` 文本列、`start/end/person_id` 可空。P1 后端改动仅三处：① vault 新增 `documents/<id>/`(document.yaml + content.md + original) ② `chunks` 加 `source_kind`('recording'|'document') + `doc_id` 两列（`addColumnIfMissing` 增量迁移）+ `doc_links` 镜像表 ③ 复用 Chunker/embedding 的文档 ingest 循环。问答引用按 `source_kind` 区分 🎙️录音(跳时间轴)/📄文档(跳原文段落)。

**UI（功能定，视觉交 Claude Design）**：5 个功能面=文档主面/导入流程/文档详情(含「向本文档提问」)/关联录音(双向)/问答跨源引用区分。spec §8.1 附**不预设视觉方向**的 handoff prompt，用户拿去让 Claude Design 出图。

**下一步**：用户 review spec → 转 writing-plans 出实现计划。

## 会议自动开始/停止录音（对称双开关 + 起止弹窗）（2026-06-25）

**需求**：①会议结束自动停录；②设置里加「会议开始自动开录」开关。追加：自动停录也做成开关，且**会议结束时弹「停止录音？」一键弹窗**（关掉自动停时）。

**最终模型（对称）**——通用区两个新开关，行为左右对称：
- **自动开始录音**（`resound.toggle.autostart`，默认关）：检测到会议→ON 直接开录 / OFF 弹「会议已开始」卡片由用户确认。
- **自动停止录音**（`resound.toggle.autostop`，默认关）：会议结束→ON 直接停录+转写 / OFF 弹「会议已结束 · 停止录音？」一键卡片（录音继续，用户点「停止录音」才停）。
- 顺手把原本**未接线**的「自动检测会议」(`autodetect`) 真正接上：`.started` 时若它为 false 则既不提示也不录。删掉原同样未接线、且与「自动开始」语义矛盾的「显示录音提醒」开关。

**实现要点**：
- `MeetWatcher.watch` 加 `endConfirmations`（连续 N 轮检测不到才判 `.ended`，默认 1；RecordingController 传 2≈10s）——Chrome 标签轮询/麦克风占用会瞬时抖动，自动停录依赖 `.ended`，误触发会把录音中途掐掉，故防抖。
- `RecordingController`：`startRecording(fromMeeting:)` 标记录音是否会议触发（手动工具栏录音 `fromMeeting=false`，**会议结束不影响手动录音**）；保留零参 `startRecording()` 给工具栏按钮（避免方法引用 + 默认参数歧义）。新增 `@Published promptStop`（结束待确认）+ `confirmStopFromPrompt`/`dismissStopPrompt`。开关值用 `UserDefaults` 直接读（SettingsModel 写、Controller 读，始终最新，免耦合）。
- `MeetingPanel`：浮窗改为同时订阅 `$phase` 与 `$promptStop`→`refresh()` 决定显示开始卡/停止卡/隐藏；`MeetingPopupCard` 泛化成 headline/subtitle/primary/secondary + `isStop`（停止态主按钮用录音红 `pal.rec` + stop 图标）。
- **仅会议触发的录音**才会自动停/弹停止窗；停止弹窗出现时录音仍继续，点「继续录音」只关弹窗。

**待验收**：①设置通用区出现「自动开始/自动停止录音」两开关；②开自动开始→进 Meet 自动开录；③开自动停止→离会自动停+转写；④关自动停止→离会弹「停止录音？」，点停止即停、点继续录音继续；⑤手动工具栏录音不被会议结束影响；⑥短暂网络/标签抖动不会误停（10s 防抖）。

---

## 「向本场提问」：录音详情新增第三 Tab，检索限定单条录音（2026-06-25）

**需求**：用户想针对**某一条录音**做 Ask（不是全库）。Claude Design 出了设计稿（handoff `Resound-handoff (1).zip` → `Resound.dc.html`）。录音详情区从两个 Tab（会议摘要 / 逐句转录）增加第三个 **向本场提问**。

**设计要点（照还原）**：空态只一个输入框「就这场会议提问…」+ 脚注「仅检索本场会议 · 本地模型生成，请核对引用。」；有对话时右上「重置对话」+ 消息流（用户右气泡、助手左带波形头像）+ loading 文案「正在检索这场会议… / 正在阅读相关片段…」+ 打字机光标 + 可折叠「本场引用 · N」（每条引用=说话人+时间+斜体原文，点击跳到逐句转录对应时间）；每轮用户提问前有时间分隔（首条显示时间、间隔>20min 显「继续对话 · 时间」）。

**实现**：
- **检索限定单录音**：`Index.vectorSearch/ftsSearch` 加 `recordingId: String?` 过滤（`and c.recording_id = ?`；vec 的 KNN 不支持前置过滤→限定时把候选放大到 4000 再过滤，同 dateRange 的处理）。`IndexPipeline.search` 透传 `recordingId`；新增 `answerInRecording(question:recordingId:…)`——**不走 QueryPlanner**（单录音无需时间范围/digest 判定），直接 hybrid+rerank→Synthesizer。
- **持久化**：新增 [RecAskStore](../Sources/ResoundApp/RecAskStore.swift) 落盘 `~/Library/Application Support/Resound/rec-chats.json`，按 `recId` 分桶（切录音/重启各自保留，不进 vault）。与全局 Ask 的 `conversations.json` 分开。
- **Model**：`LibraryModel` 加 `DetailTab.ask` + `RecAskMsg`/`RecCite` + `recChats[recId]`/`recAskBusy`/`recCiteOpen`；`askRecording`/`clearRecChat`/`toggleRecCite`/`openRecCite(time:)`（切到逐句转录+定位+跳播）；打字机 `recReveal` 计时器（同 ChatVM 节奏）；引用说话人用 `hit.personId ?? speakerAt(start)`（从已载入 lines 映射）；删录音连带删本场对话。
- **View**：`recAskTab` + `recMsgView`/`recAssistantBody`/`recCitesView` + 文件作用域 `RecAskInputBar`（本地 @State，键入不写 LibraryModel.@Published、不波及详情）；detailScroll 在 `recMsgs.count` 变 / `recAskBusy` 转 false 时滚到底部锚点 `recAskBottom`。
- 复用既有 `SummaryMarkdown`（done 富文本）、`WaveMark`/`Spinner`/`mmss`/`card`/`stroke` 等。

**待验收**：①详情区出现第三 Tab，空态/有对话态视觉对；②就某条录音提问能返回**只基于该录音**的答案 + 本场引用，点引用跳到逐句转录对应时间；③切到别的录音是各自独立的对话、重启后仍在；④「重置对话」清空。

---

## 踩坑：录音后在 Library「找不到」——keep-alive 下 reloadLibrary token 丢失（2026-06-25）

**现象**：用户录了一场会议、转录也成功，但 Library 里找不到。排查：磁盘 38 条录音、App 只显示 37，缺的正是最新这条（`2026-06-25-1002-os-migration-regroup...`，audio/transcript/diarization/summary/git 提交**全在**，`recording.yaml` 干净可解析、`listRecordings` 重扫必返回它）。即数据没丢，是**内存列表漏掉了**。

**根因**：录音落库后 `RecordingController` 只 `app.reloadLibrary()` bump `libraryReloadToken`，靠 `LibraryView.onChange(of: token){ vm.refresh() }` 去重扫。但性能优化那轮把页面改成**懒挂载 + keep-alive**（[RootView](../Sources/ResoundApp/RootView.swift) 的 `mounted` 集合 + `pageVisible`）：录音时若用户还没进过 Library 页，LibraryView 没挂载 → `.onChange` 不存在 → token bump 直接丢；而 `.onAppear{ vm.load() }` 又幂等（`didInitialLoad` 只跑一次），切页回来也不再扫盘。于是这条永远进不了 `recordings`。**对比**：导入流程（`LibraryModel.ingestOne`）一直是直接 `insertRecording(sum)` 塞进数组、不依赖 token，故从不丢——录音流程没对齐这套，就是 bug。

**修复**：新增 `LibraryModel.addRecorded(sum)`（= `insertRecording` + `enqueueSpeakerID`），`RecordingController` 成功分支改为直接 `library?.addRecorded(sum)`（仍保留 `reloadLibrary()` bump 给已挂载的 LibraryView 顺带全量刷新，幂等）。和导入同样稳，与 LibraryView 是否挂载无关。**老的那条**靠重启冷启动全量扫盘即恢复（已重启验证）。**教训**：keep-alive 懒挂载后，任何「靠某页 `.onChange`/`.onAppear` 才生效」的副作用都可能在该页未挂载时丢失——跨页状态更新应直接打到 model，别绕 view 的生命周期。

**同源 bug（同日，紧接着发现）**：进 Library → 关主窗口 → 菜单栏重开 → 内容区**全白**。根因同样是 keep-alive 的 `mounted` @State：关窗再开会**重建 RootView**，`mounted` 复位成 `[.ask]`，但 `app.page`（App 级 @StateObject 不重建）仍是 `.library` → `mounted.contains(.library)` 为 false 故不渲染，而 `.ask` 又被 `pageVisible` 隐藏 → 啥都不显示。`.onChange(of: app.page)` 只在 page **变化**时插入，重开时 page 没变所以补不上。修复：`content` 加 `.onAppear { mounted.insert(app.page) }`，RootView 一出现就确保当前页在挂载集合里。**教训补充**：用 @State 缓存「挂载过哪些页」时要记住它会随 view 重建丢失，凡当前必须可见的状态都要在 onAppear 兜底重建。

---

## Settings 重设计（Claude Design handoff 还原）（2026-06-25）

**触发**：Settings 功能越堆越多、一条长滚动太挤。用户在 Claude Design 重做了设计稿（handoff zip：`Resound.dc.html`），让我还原。

**设计要点（照还原）**：
- 整页 = 固定 **header**（标题「设置」+ 本地处理副标题）+ 下方 **左侧子导航栏(206px) + 右侧单区内容**。子导航五项：AI 服务 / 存储与同步 / 权限 / 通用 / 专有词表；选中态 = accentSoft 底 + accent 字；AI 项/权限项带 warn 圆点（providers.needsOnboarding / vm.needsAttention）；栏底「全程本地 · 即时生效」小卡。右侧内容 maxWidth 680 居中、每次只显示选中区。
- **AI 服务区 = 三张手风琴卡**（最大改动）：收起只显示 图标 + 标题 + 必填/可选标 + 「服务商 · 模型」摘要 + 验证状态药丁（未验证/测试中/已验证/验证失败）+ 旋转 chevron；展开露出表单。**服务商、模型预设由原横向芯片改成下拉菜单**（SwiftUI `Menu`），API Key 加显示/隐藏眼睛，转写区「在线服务 / 本地 Whisper」分段切换（本地显示 whisper-large-v3 内置卡）。设置页单卡展开（手风琴，点另一张收起当前），首启引导里 `collapsible:false` 常驻展开——同一个 `CapabilityCard` 复用。
- 存储区：录音库目录卡（文件夹图标 + 路径/未设置 warn + 选择目录）+ 版本同步卡（git 开关）+ 保存。权限/通用：单卡分隔行。词表：标题+新增、智能建议收件箱（accentSoft 头）、>8 条出搜索、列表卡、空态。

**补漏（用户发现）**：旧 UI 一直没暴露**转录后 AI 校对**（`transcribeCorrect` 默认开 + `correctModel`，跑在 chat 服务商上、迁移默认 flash 省成本）。按用户选择放进**对话模型卡**底部：开关 + 校对模型框（默认跟随对话模型，可填更便宜的）。`transcribeCorrect` 提升进 `ProvidersConfig`（原只在 .env），`toConfig` 优先用它否则回退 .env/true。另：用户发现对话模型被手滑改成了 flash（非 bug，.env 原值 pro），UI 改回即可。

**后续打磨（同日）**：①「预设/服务商」下拉原用原生 `Menu`，与设计稿不一致 → 改成**自定义下拉**（字段正下方整宽面板、等宽模型名、选中打勾，inline 展开不浮层，靠单一 `openMenu` 状态切换）。②删掉 Settings 左导航底部 + 主侧栏底部两张「全程本地」凑数卡片。③**验证状态持久化**：原 `probe` 仅内存，重启变「未验证」。改为把验证指纹（`baseURL|apiKey|model`）按能力存进 `providers.json` 的 `verified`，启动/导入时指纹一致即恢复「已验证」；`set()` 一旦改了 Provider/BaseURL/Key/模型指纹不匹配即失效。④**侧栏 Library 角标启动即正确**：性能优化后 Library 懒加载，没进过就显示 0；新增 `prefetchCount()` 启动时后台只数 `listRecordings().count`（不加载详情/声纹/sqlite），`recordingCount` 由 `recordings.didSet` 同步为权威值。

**实现**：纯重皮 + 重排，ProvidersModel/SettingsModel 逻辑零改（仅新增 setCorrection / 验证指纹持久化 / prefetchCount）。[SettingsView.swift](../Sources/ResoundApp/SettingsView.swift) 重写为 header+rail+content（Tab 枚举 + 本地 @State），StorageContent/VocabContent 各自本地 @State（沿用性能约定不每键失效整页）；[ProvidersView.swift](../Sources/ResoundApp/ProvidersView.swift) 的 CapabilityCard 重写成手风琴 + 下拉。主题 token 与现有 Palette 一一对应，无需新增颜色。编译+打包+启动通过，待实机验收。

## 开源化第一步：AI Provider 配置 + 验证 + 首启引导（2026-06-25）

**触发**：要把 Resound 做成开源可下载软件。原配置为个人写死（chat=DeepSeek、embedding=AIHUBMIX），无 provider 概念、不能验证、新用户无从下手。

**用户拍板（AskUserQuestion）**：① provider 范围 = **OpenAI 兼容预设 + 自定义**（不做原生 Anthropic，Claude 经 AIHUBMIX/OpenRouter 兼容端点用）；② 首启 = **引导页 + 强制门禁**，但**转写是可选 Provider，不配则兜底本地 WhisperKit**（只有 chat+embedding 强制）；③ 验证 = **chat+embedding 实时验证**，**填了转写也要验证**。

**架构决策**：`Config` 作为运行时契约**不动**（CLI+App 20+ 处零改动），背后换数据源——新增 `providers.json`（App Support）作为 GUI 真源，`Config.load()` **优先读它（chat+embedding 配齐时）、否则回退旧 `.env`**（dev/CLI 无缝）。vault 路径等非 provider 项仍留 `.env`。**能力中心式**建模（不做"provider 池+指派"那套）：chat/embedding/转写三个能力各管一条专属 provider（id `p-chat`/`p-embed`/`p-transcribe`），契合用户"至少一个 chat、一个 embedding"的原话、UI 最简。

**落地**：
- Core 新增 [Providers.swift](../Sources/ResoundCore/Providers.swift)（`AIProvider`/`ModelRef`/`ProvidersConfig`/`ProvidersStore` + `ProviderPreset.all` 七个预设：OpenAI/DeepSeek/OpenRouter/Groq/SiliconFlow/AIHUBMIX/Ollama，各带 baseURL+建议模型+取 key 链接 + `.env→providers.json` 一次性迁移）、[ProviderProbe.swift](../Sources/ResoundCore/ProviderProbe.swift)（chat/embedding/transcribe 三种实时探测；统一把 401/404/超时/TLS 翻译成中文；embedding 顺带返回真实维度取代写死 4096；transcribe 在内存合成 0.3s/16k WAV 测 `/audio/transcriptions`，零打包资源）。改 [Config.swift](../Sources/ResoundCore/Config.swift)：`load()` 加 providers.json 优先分支，旧逻辑抽成 `loadFromEnv`。
- App 新增 [ProvidersModel.swift](../Sources/ResoundApp/ProvidersModel.swift)（能力增删改/验证/落盘/导入导出 providers.json/`needsOnboarding`）、[ProvidersView.swift](../Sources/ResoundApp/ProvidersView.swift)（可复用 `CapabilityCard`：预设芯片+Base URL+Key+模型下拉+测试✓✗，本地 @State 草稿仅在提交点回写——沿用性能约定 + 设置页 `ProvidersSection`）、[OnboardingView.swift](../Sources/ResoundApp/OnboardingView.swift)（单页三卡，chat+embedding 验证通过才解锁"进入"）。Settings 旧"连接与模型"裸字段 → `ProvidersSection`+`StorageSection`（vault 仍走 .env）。RootView 加 `app.showOnboarding` 门禁。
- **迁移保真踩坑**：旧 `loadFromEnv` 里 `correctModel`/`rerankModel`/`contextModel` 缺省硬编码 `deepseek-v4-flash`（省成本），.env 没这些键 → 初版迁移回退到 `chat.model`(pro)= 把 AI 校对偷偷升级、更贵更慢。修：迁移时精确补回 flash 默认，零行为变更。

**验证**：编译通过；删旧 providers.json 后重启实测——迁移正确生成（chat=DeepSeek/deepseek-v4-pro、embedding=AIHUBMIX/qwen3-embedding-8b 维度 4096、transcribe=AIHUBMIX/whisper-large-v3-turbo、correctModel/rerankModel=flash、summaryModel=nil→回退 pro），老用户 isComplete=true 故不弹引导。**待用户实机验收**：①Settings 三张能力卡是否正确预填+「测试连接」对各 provider 真能报通/报错；②临时删 providers.json 重启是否进引导、配 OpenAI 等异构 provider 能否走通；③embedding 验证后维度是否自动写对。

## 性能审计 #2：三页卡顿根因 + 深度优化（2026-06-25）

**触发**：用户报 Ask 折叠按钮折叠时卡、切 Library 卡、Settings 偏卡。用 workflow（`resound-perf-audit`）并行审计四区（Ask/Library/Settings/公共层）→ 逐条敌对验证 → 统合，确认 7 条真卡点，找到跨页**共同根因**。

**共同根因（最高优先，亲自核对属实）**：`Palette` 是**非 Equatable** struct（Theme.swift），且 `AppModel.palette` 每次访问都 `.make(dark:)` 现造新实例（AppModel.swift），`RootView.body` 又把它 `.environment(\.palette,)` 注入全树。SwiftUI 对非 Equatable 的 environment 值无法判等 → 每次注入都当变更 → 所有读 `@Environment(\.palette)` 的子视图（几乎整棵树）失效。RootView 同时观察 AppModel + RecordingController，于是**侧栏折叠动画（每帧改 sidebarCollapsed）/ toast / 录音计时器**都会每帧重建 Palette → 整棵树（含 Ask 的 Markdown）重渲染。**这正是「折叠按钮折叠时很卡」的元凶**（折叠按钮= RootView 里的侧栏 toggle，带 withAnimation）。

**修复（7 项，按优先级）**：
1. **Palette: Equatable + AppModel 缓存**（共同根因，几行）：`struct Palette: Equatable`（成员全 Bool/Color 自动合成）；AppModel 把 palette 存成 `@Published private(set)`，仅 isDark.didSet 时重建。→ 折叠/toast/录音时即便 RootView.body 重算、注入的 Palette 相等，SwiftUI 跳过全树环境失效。**单点掐断三页放大器**。
2. **录音计时器相等守卫**（RecordingController.swift）：`if v != recSeconds { recSeconds = v }`，4×/s → 1×/s 的 @Published 通知。
3. **Ask 消息行抽 `MessageRow: View, Equatable`**（ChatView.swift）：打字机 ~60fps 改 `@Published msgs` + 折叠 `expandedCites` 都会重算 ChatView.body，原 messageRow 是 @ViewBuilder 函数无法剪枝 → 每次重求值所有历史消息（含 SummaryMarkdown 重跑 cmark）。改 `.equatable()`（比较 id/phase/revealed/full/cites.count/expanded/pal）→ 只重渲染变化的那一行，其余整片剪枝。
4. **Ask 输入栏抽 `InputBar: View, Equatable`**（本地 @State 文本）：键入不再写 `$vm.input`（@Published）→ 不失效消息列表；resetToken=currentId 切换对话时清草稿。
5. **Settings 抽 `ConnectionSection` + `VocabBrowser` 子视图**（各持本地 @State）：原 API Key/URL 字段绑 `$vm.editConfig.*`（整 @Published struct）、搜索框绑 `$vm.vocabFilter`，每敲一字重算整页（权限/通用/词表 ScrollView）。下沉到本地草稿，仅「保存」时回写 vm（`saveConfig(_:)`），导入/选路径经 `onChange(of: vm.editConfig)` 同步。`EditConfig: Equatable`；删掉 vm 上的 vocabFilter/filteredVocab 死代码。子视图自带精简 helper 与父视图隔离（不动父视图既有 helper，最低风险）。
6. **Library 切页幂等**（LibraryModel.swift）：`load()` 加 `didInitialLoad` 守卫——切到 Library 不再无条件 `reload→refreshDetail`（原会先把转录/名册塌空再后台重解码 JSON+flatten+roster，啥都没改也重算两轮）。拾取新录音改由 `libraryReloadToken` → `refresh()`。
7. **Library 日期格式化器单例化**（LibraryView.swift）：ISO8601/DateFormatter 提为文件级 `let` 单例（创建昂贵），原每行每次重绘现建 3 个。

**追加修复（用户反馈「打开对话后频繁切 Ask↔Library 仍很卡」）**：上面 7 项降的是「重渲染」成本，没动「重建」成本。根因在 [RootView.swift](../Sources/ResoundApp/RootView.swift) 的 `content` 用 `switch app.page` 返回不同视图类型 → **每次切页旧页整个销毁、新页从零重建**：打开了对话的 Ask 切回来要把整段对话所有 Markdown 重新解析+重新布局（`MessageRow.equatable` 只在「已存在视图重渲染」时剪枝，对「从零创建」无效）。**修复**：改成「懒挂载 + 保活」——`mounted: Set<Page>`（只增不减，默认含 .ask），content 用 ZStack 把**访问过的页面常驻**，切页只切 `pageVisible`（opacity + allowsHitTesting + disabled + zIndex），不再销毁重建。`disabled(!visible)` 同时屏蔽隐藏页的快捷键（防隐藏 Library 抢 ⌘F）。懒挂载避免启动即扫盘 Library / 全载 Settings。注：模型都是 App 根级 @StateObject（[ResoundApp.swift](../Sources/ResoundApp/ResoundApp.swift)），保活的是视图树、状态本就持久。SettingsView 不观察 app 故切页不重算；ChatView/LibraryView 观察 app 切页会重跑 body，但有 equatable/sections 缓存兜底只构造结构、不重渲 Markdown，成本可接受。

**再追加修复（用户反馈「切导航/折叠仍卡，且都发生在 Ask、Library 显示 Markdown 时」）**：定位到真正的大头——**MarkdownUI 在 body 里解析 cmark，而 ChatView/LibraryView 都 `@EnvironmentObject var app`，于是 app 上任意 @Published 变化（尤其侧栏折叠动画每帧改 `sidebarCollapsed`、toast 显隐）都让两页 body 频繁重跑**。Library detail 的 `SummaryMarkdown`（[LibraryView.swift](../Sources/ResoundApp/LibraryView.swift):491）**没有 Equatable 边界** → 每帧重新解析整段摘要 = 卡（Ask 的消息行有 MessageRow.equatable 保护，但 `==` 里比较整个 Palette 25 个 Color、×N 条也有成本）。**修复**：①`SummaryMarkdown: View, Equatable`（比较 text+highlight+pal.isDark；text 同实例时 == 走 O(1) 缓冲区判等）+ 调用处加 `.equatable()` → 容器 body 重跑也不重解析；②所有 Equatable 视图（MessageRow/InputBar/SummaryMarkdown）的 `==` 一律用 `pal.isDark`（O(1)）而非整个 Palette。**关键认知**：keep-alive 解决了「切页重建」，但没解决「容器因观察 app 而 body 频繁重跑时，内部重内容（Markdown）被重新构造解析」——重内容必须有自己的 Equatable 边界才能在父 body 重跑时被剪枝。

**最终修复（埋点实测后定位，推翻前几轮猜测）**：前几轮（Equatable/keep-alive/瞬时折叠）凭推理改，用户反馈「反而更卡」。遂加性能埋点 [Perf.swift](../Sources/ResoundApp/Perf.swift)（主线程卡顿看门狗 + 各 view body 计数 + 关键块计时 → 写 resound.log，`Perf.enabled` 开关；排查完置 false），让用户复现后读数据。**数据结论（颠覆性）**：①body 重算次数全程个位数、`SummaryMarkdown(parse)` 每秒 0~2 → Equatable 优化早已生效，**根本没在疯狂重渲染**；②但主线程卡顿高达 500ms~1.8s，**与 body 次数无关** → 真凶是 **MarkdownUI「构建+布局一篇文档」单次就要 500ms~1s**（主线程），keep-alive/瞬时折叠只是挪动「何时布局」、没减少布局本身。**真正的大杀器**：Ask 消息列表是**饿汉 `VStack`**——打开长对话时**一次性给每一条消息的 Markdown 做布局**（N×单篇成本，叠成几秒）。改成 **`LazyVStack`** 后只渲染屏幕内可见的几条 → 切换 Ask↔Library 从 460~950ms 卡顿降到多数 0、偶尔 100~300ms。配套保留：keep-alive（切页不重建视图状态）+ 瞬时折叠（避免动画逐帧重排）。残留：停在 Library 摘要页折叠时，那**一篇**摘要仍重排一次（~300~600ms 单次 hitch），用户拍板可接受、暂不处理（彻底解需让内容区宽度不随折叠变，或换原生 AttributedString 渲染——有取舍）。**最大教训：性能优化必须先埋点测量，不要凭 SwiftUI 直觉猜——这轮前三次改动方向基本都偏了，数据一上来 5 分钟定位。**

**方法论沉淀**：SwiftUI 卡顿五大反模式（第 4、5 条为本轮追加）：⑤**饿汉 VStack 装可变长列表**——尤其每行含重内容（Markdown）时，一次性布局全部 = 卡；列表一律用 LazyVStack（只渲染可见）。④用 `switch` 做主导航 → 切页销毁重建重内容页。前三条——④用 `switch` 做主导航 → 切页销毁重建重内容页（Markdown/长列表从零重解析）。修法：访问过的页面用 ZStack + opacity 常驻保活，别用 switch 换 identity。前三条————①非 Equatable 的 environment 值注入全树（每注入即全树失效）；②单个大 ObservableObject 承载高频/输入状态（一字一失效全页）；③重内容（Markdown/大列表）所在视图不是 Equatable 子视图、无法被 diff 剪枝。修法对应：environment 值 Equatable + 缓存、状态下沉到本地 @State 子视图、重内容抽 `Equatable` struct 用 `.equatable()`。

全部编译+打包（Resound Dev 签名）+启动通过。**待用户实机验收**：①侧栏折叠是否顺；②切 Library 是否不再卡；③Settings/Ask 输入是否跟手；④Ask 折叠「来源」是否顺。

---

## 转写失败兜底：可诊断 + 不丢音频 + 可重试（2026-06-25）

**背景**：用户昨晚一条导入转写失败，无报错、无重试、无法取回音频，重新导入才成功，现已无法复现。来查日志。

**排查结论（重要踩坑）**：**查不到原因**——根因三连：①失败处理是 `catch { setPendingStatus(.failed) }`，**把 error 直接吞了**；②App 全程 `print` 输出，而 `open` 启动的 GUI App 的 stdout **不进系统统一日志、关掉即丢**（`log show --predicate 'process=="Resound"'` 零条），代码里也无 `os_log`/文件日志；③崩溃报告显示昨晚无 crash → 是流程内部抛错被吞。**教训：关键失败必须落盘，否则不可复现 = 抓瞎。**

**决策：全套兜底（用户选）**，覆盖导入与录音两条路径。

**实现**：
1. **持久化日志** 新增 [AppLog.swift](../Sources/ResoundCore/AppLog.swift)：追加到 App Support `resound.log`，串行队列线程安全，超 1MB 截前半。`AppLog.error(ctx, err)` 带 NSError domain/code。所有 ingest 失败都 `AppLog.error` 落盘。
2. **导入失败可恢复**：`ImportItem` 加 `error`/`source` 字段；抽出 `ingestOne(_:)` 复用（startImport 批量 + 重试 + 录音兜底都走它）；失败行 UI（[LibraryView.swift](../Sources/ResoundApp/LibraryView.swift) `importingRow`）显示**具体原因**（截断+`.help` tooltip 看全文）+ 三个按钮：**重试**（原地重跑）/ **在 Finder 中显示音频**（`NSWorkspace.activateFileViewerSelecting`）/ 移除。
3. **录音(Meet)失败不丢音频**（最危险的洞）：[RecordingController.swift](../Sources/ResoundApp/RecordingController.swift) `stopAndIngest` 重构成两段 do/catch——收尾(混音)失败=无音频可救只报错；转写/入库失败则 `library.recordFailedRecording(url:title:error:)` 把抢救出的临时音频**搬到 App Support/Resound/failed-recordings/**（`preserveFailedAudio`，系统不会清）并登记成失败占位，复用导入失败行的重试/Finder UI。未设 VAULT_PATH 也走同路径（不再静默丢录音）。入库成功则清临时混音。
4. `ingestOne` 对缺 vault 显式置失败带提示（重试无 vault 时也优雅）。

**设计取舍**：录音兜底**复用 `pendingImports` 失败行**而非另造 UI——一套重试/取回交互覆盖两条路径，最省。"下载"在 Mac App 等价于"在 Finder 中显示"（文件就在本地）。

编译+打包+启动通过。**待验收**：制造一次失败（如断网导入）看是否显示原因+能重试+能在 Finder 取回；`resound.log` 是否落下报错。

---

## 5 项 UI/逻辑小优化（2026-06-25）

用户列了 5 个体验问题，一并实现。决定**自己逐个改、不开 subagent/workflow 并行**——4/5 改动集中在 [LibraryModel.swift](../Sources/ResoundApp/LibraryModel.swift) 同一文件，并行 worktree 只会撞合并冲突，串行更干净。

1. **窗口只能从标题栏拖动**。现象：主窗口空白处拖拽会带着整窗跑。根因 `window.isMovableByWindowBackground = true`（[ResoundApp.swift](../Sources/ResoundApp/ResoundApp.swift)）让整个内容背景都可拖窗，之前靠到处贴 `WindowDragBlocker` 打地鼠。**改**：置 `false`（内容区默认不拖窗），自绘顶栏背后加 `TitlebarDragArea`（NSView `mouseDownCanMoveWindow=true`，[LibraryView.swift](../Sources/ResoundApp/LibraryView.swift)）→ 只有这条 46pt 顶栏能拖。系统真标题栏区一直可拖不受影响。残留的 `WindowDragBlocker` 变成无害冗余，留着不动（低风险）。

2. **⌘F 查找替换统一大小写不敏感**。现象：高亮大小写不敏感、替换却敏感，口径不一致。根因 `replacingOccurrences`/`components(separatedBy:)` 默认大小写敏感，而高亮用 `.caseInsensitive`。**改**：新增 `LibraryModel.ciCount`（`.caseInsensitive` 计数），`replaceAll`（转录段+词级、摘要）与 `findMatchCount` 全改 `.caseInsensitive`。`firstMatchLineID` 本就是不敏感。

3. **说话人头像配色稳定 + 按说话占比排序**。现象：同一个人头像底色时而这色时而那色。根因 `speakerColor(index:)` 按**本条录音内首次出现顺序** `index` 取色 → 跨录音/重识别顺序变 → 同一人变色。**改**：`speakerColor(for name:anon:)` 改用名字 **djb2 确定性哈希**取色——同一人无论哪条录音、跨重启都恒定。**关键坑**：不能用 `String.hashValue`，Swift 它每次进程启动带随机种子，会导致每次开 App 都变色。匿名说话人仍统一 `pal.inset` 灰。排序：`makeRoster` 末尾按 `lineCount` 降序（说得多的排前），`index` 字段保留作兼容、已不参与配色。

4. **多录音并发重新生成摘要各自独立状态**。现象：A 正在重生成，切去重生成 B，A 的 loading 状态没了（但后台 A 其实还在跑）。根因 `summarizingId: String?` 单值被 B 覆盖。**改**：`summarizingId: String?` → `summarizingIds: Set<String>`；`runSummary` insert/remove 各自 id（`defer { summarizingIds.remove(rec.id) }`），`summarizing` 计算属性看 `selectedId` 是否在集合内；列表行 `vm.summarizingIds.contains(r.id)`。每条录音独立显示 loading，互不冲掉。

5. **文件夹展开/折叠持久化**。现象：重进 App 折叠状态丢失。**决策**：折叠是**机器本地 UI 偏好、非 vault 事实**，存 `UserDefaults`（key `resound.collapsedFolders`）而非 `library.json`（守数据契约：vault 只放事实）。`toggleCollapse` 即时 `saveCollapsed`，`reload` 的主线程块里 `loadCollapsed` 沿用上次。

验收见 STATE。编译+打包（Resound Dev 稳定签名）+启动通过。

---

## 转录前 VAD 门控：剪静音/噪声减 whisper 幻觉（2026-06-24）

**背景**：用户复盘录音发现很多段没人说话（背景音/杂音）。whisper 这类模型「必须吐字」，在静音/噪声段上三种典型翻车：①**幻觉**——凭空编训练语料高频套话（「谢谢观看」「字幕由…提供」）；②**重复**——decoder 卡循环刷同句；③**时间戳漂移**——长静音把后续段落 start/end 整体推偏。杂音还会污染说话人识别（噪声窗提出垃圾声纹→幽灵「说话人N」）。

**现状盘点**：silero VAD 当时**只用在说话人识别**那条线（切窗给 CAM++），**没用在转录前**；转录是整段原样上传在线 whisper。事后只有 LLM 校对能补救一部分明显幻觉，兜不干净。

**方案对比**：A 转录前 VAD 预切（根治、附带修时间戳漂移+省 token）；B whisper 解码参数收紧（aihubmix OpenAI 兼容端点旋钮有限、效果存疑）；C 后处理幻觉黑名单（治标）。**决策：A 为主**，C 留作后续兜底，B 不碰。

**实现**（新增 [VADGate.swift](../Sources/ResoundCore/VADGate.swift)，接入 [IngestPipeline.swift](../Sources/ResoundCore/IngestPipeline.swift) 在线分支）：
- 复用 `DiarModelCache.shared.vad()` + `AudioConverter` → 取语音区间；每块前后 padding 0.2s（防削软起音）、间隙 <0.5s（`bridge`）的近邻并块（保自然停顿不切碎）。
- `AVMutableComposition` 只把人声块按序拼接（**保原音质**，不走 16k 重采样上传），块间留 0.35s（`gapPad`）静音给 whisper 断句锚点 → 导出小 m4a（AppleM4A preset）。
- 返回 `spans`（压缩轴↔原始轴映射），转录回来后 `VADGate.remap` 把段落/词时间戳映回原始轴 → 与原音频、说话人分割（在原始音频独立算）对齐。
- **跑在响度归一之前**（先剪后归一）；只作用于在线转录上传副本，存储/播放 `audio.m4a` 不动。
- **自限定**（同 AudioNormalizer 思路）：预计可剪静音 <3s（`minCutSavings`，人声占比高）/VAD 无语音/导出失败 → 返回 nil 退回原文件，零风险。

**实测验证（CLI 跑临时 vault，2026-06-24）**：
- Jerry 1-on-1（2268s）：剪 111s（4.9%）静音；末段 end 2268.4s（映射回原始轴 ✓）、时间戳 0 非单调、0 幻觉、最长段 14.2s（正常）。
- Annual Review（1782s，杂音多）：剪 **340s（19%）**；转录耗时 13s（垃圾没上传，省时省 token）；0 套话幻觉。

**踩坑 + 修复（关键）**：起初 `remap` 把段落 start/end **独立映射**回原始轴。Annual Review 里开场闲聊（~77s）到正式开会（~297s）之间约 3.6min 是等待/静音（被 VAD 剪掉），whisper 在压缩音频里把这段零星嘟囔归并成一个段「我现在要来我耶」——独立映射把它的 start→77.6、end→296.8，**段被拉成横跨死区的 219s**（其余段最长才 15s）。
- **根因**：跨被剪静音的段，end 落到死区另一侧的块里 → 映射后横跨几分钟。gapPad 0.35s 对"零星嘟囔被归并"这种拦不住。
- **修复**：end 不独立映射，改为 **end = 映射后 start + whisper 在压缩轴的原始时长**（`ns + (s.end - s.start)`，词级同理）。块内映射是平移、dur 不变 → 对不跨界段**完全精确**；跨界段则收缩回它真实说话的那一小段、不再横跨死区。复跑确认「我现在要来我耶」从 219s→2s，开场「哈啰」仍精确落 296.8s，末段仍 1775≈1782、0 非单调。

**待用户验收**：实机导入杂音多的录音，看幻觉/重复是否变少、逐句点跳是否对齐（尤其原本有大段等待/静音的录音）、说话人贴标是否仍准。不行→调 `minCutSavings`/`bridge`/`gapPad`；漏网幻觉再上 C（后处理黑名单）。

---

## Sortformer 提速：ANE + highContext（2026-06-23）

**背景**：说话人识别慢(1-on-1 也走 Sortformer，28min 录音 ~7min)、质量没明显提升。深挖发现两个可叠加旋钮。

**实测**（机器 M3/16G；CLI 临时 `sortformer-bench`，已用完删除）：
- **computeUnits**（692s 1-on-1，默认档）：`.cpuAndGPU`(现状) 推理 186s / RTF 3.7x；**`.all`(含 ANE) 73s / 9.5x**；`.cpuAndNeuralEngine` 85s。→ ANE 推理快 ~2.5x。
- **ANE 编译缓存**：首次 `.all` 加载含 ~150s ANE 编译，但**落盘缓存、跨进程持久**，后续加载 ~6s（偶发被系统回收会重编译一次，因后台跑可忍）。
- **配置档**（均 .all）：default(chunk6) 推理 91s；**highContextV2_1(chunk340) 推理 12s / RTF 59x**（推理调用 ~437→~8）；balancedV2_1 反而更慢。
- **质量代理（簇数）**：6 人 OS 会 default 与 highContext **都检出 4 簇** → ≥4 回退逐窗法路由不变、**多人会零风险**（不用 Sortformer 输出）；2 人 Hydra 1-on-1 default 检出 **4 簇**、highContext **3 簇**——highContext 更接近真实 2，过检更少、下游幽灵说话人更少。

**决策**：production 改用 **`.all`(ANE) + `highContextV2_1`**。1-on-1 识别从 ~7min 级直奔 ~30s 级。理由：多人会路由不变零风险；1-on-1 不只快 ~8x 且更干净。单一出处 `sortformerConfig`/`sortformerComputeUnits`（[Diarizer.swift](../Sources/ResoundCore/Diarizer.swift)），DiarModelCache 加载与 runDiarization 推理一致。编译+打包+启动通过。
**待用户验收**：实机重识别一条 1-on-1（如 Hydra/GGbond），肉眼确认最后干净落成 2 个说话人、贴得对；不对则回退到只用 `.all`（改 `sortformerConfig = .default`）。残留风险=highContext 大块边界更粗、无 ground truth 实测准确率（OS 文件已从 Downloads 删除）。

---

## 换人处切句：一句横跨两人 → 按词切成多行（2026-06-24）

**现象**：转录一句里同时包含两人对话（Whisper 按停顿/长度断句，不按说话人），整句只能贴一个说话人。

**前提验证**：在线转写原只要 `timestamp_granularities[]=segment`、`words:[]`。改成**也要 `word` 粒度**并解析顶层 `words`（[OnlineTranscriber.swift](../Sources/ResoundCore/OnlineTranscriber.swift)）。实测 aihubmix whisper-large-v3-turbo **返回字级时间戳**（690/698 段有词，每个汉字独立 start/end，比本地 WhisperKit 的短语级更细）。

**实现**（显示层切分，不动 transcript.json/索引，安全可逆）：
1. 识别时把**细粒度命名 diar 轮次**写 sidecar `diar_turns.json`（[SpeakerDiarize.swift](../Sources/ResoundCore/SpeakerDiarize.swift)，每个原始 diar 轮次→合并簇名，合并相邻同名）。diarization.json（一句一标）保持不变向后兼容。
2. 显示层 `LibraryModel.buildLines`：每句若有词 + 有轮次，逐词查所属轮次说话人，连续同说话人合成子句 → 一句横跨两人就切成多行；首子句保留原段 id（引用跳转仍能定位），后续子句 id=`1_000_000+段id*100+k`。英文词间补空格、中文直接拼。
3. 有轮次时**不再二次 `smoothSpeakers`**（会把切出的短插话并回邻居、抵消切分）；旧录音无 sidecar 仍走整句+平滑兜底。

**实测**（Jerry 59min 1-on-1）：698 段中 **90 段被正确切开**（如"现在它还是,只是内部在用的创改是吧?"→[Wynne,说话人1]）。识别 4 簇→合并 3：Wynne + 说话人1(Jerry 475s) + 说话人2(7s 碎片,瑕疵)。
**过碎修复（同日）**：diar 轮次在换人/卡顿附近亚秒级抖动 → 把「文飞」切成「文」+「飞…」、单字「他」蹦独立行。`buildLines` 加**双闸去毛刺**：一段说话人翻动满足「时长 < 1.2s **或** 字数 ≤ 2」任一即判毛刺、并入更长的相邻 run（句内词级 + 跨句小段两层都做）。字数闸专治"卡顿时单字被拉成长时长"（如「效」横跨 1.16s 躲过时长闸）。阈值 **1.2s / ≤2 字**（用户定，3 字以上短回应保留）。实测 Jerry 切分段 90→约 33，单字碎片消失。
**遗留**：极短簇（7s）合并阈值没收住 → 冒一个幽灵说话人2（可加"短簇并入最近"）；旧录音要重转才有词级时间戳；中文字级粒度下切点偶尔差一两字。

**⛔ 决定回退、暂不做（2026-06-24，用户+我一致判定净负优化）**：根因——切分质量的**天花板=diar 准确度**，而 diar 在难场景（相似嗓音如 Tao/Wynne、highContext 粗边界、卡顿）本就不准；切错的碎片"显得很笃定"反而比"整句归主讲者"更误导。收益面仅 ~5%（Jerry 698 段中约 33 段是真混合句），却让**整条转录**暴露在切错风险下；且 deflicker 去毛刺与切分本身相互抵消（越去噪越接近老行为）。**结论：句级归属（一句=主讲者）更诚实稳定。** 已回退 4 处改动：OnlineTranscriber 词粒度请求、SpeakerDiarize 的 `diar_turns.json` sidecar、VaultBrowser.loadDiarTurns、LibraryModel.buildLines（恢复整句按中点贴标签 + smoothSpeakers）。其余无关改动（ANE 提速、簇合并+命名互斥、列表徽标换行、导入弹窗高度）保留。若日后重启：天花板仍是 diar，应先解决相似嗓音可分性。

---

## 说话人过检 → 全员误配修复：簇合并 + 命名互斥（2026-06-23）

**现象**：新导入「2025-11-26 with Tao」1-on-1（2 人）被识别成单一一人（全 Wynne）。

**诊断**（CLI `speaker-identify` 带日志 + `diarize`）：
1. Sortformer（**default 与 highContext 都一样**，与配置无关）把这条 2 人会**过检成 4 簇**；
2. 4 ≥ saturationLimit(4) → 误触发「多人会回退逐窗法」（本是给真·多人会的）；
3. 逐窗回退不可靠：App 跑→全 Wynne，CLI 跑→GGBond(没在场!)+Wynne+4 匿名，**还不稳定**。
- 深挖：Tao 4 簇两两 cos **全 0.70~0.96**——Tao/Wynne 两男声压缩音频**声纹本就相似**（跨人 cos 高达 0.70~0.75），但同人簇 cos 0.86~0.96，**中间有缝**。

**修法**（[SpeakerDiarize.swift](../Sources/ResoundCore/identifySpeakersByDiarization)）——把"先路由后提声纹"改成"先提声纹、合并、再路由"：
1. **簇级声纹提前**：每个原始簇先提 CAM++ 质心。
2. **凝聚式合并**：质心 cos > `mergeTau=0.80` 视为同一人被切开 → 并（union-find）。0.80 落在"跨人 0.75 ↔ 同人 0.86"的缝里：过检的 1-on-1 收敛、相似的两人不被并。
3. **路由用合并后簇数**：`mergedSegs.count >= saturationLimit` 才回退逐窗法 → 过检 1-on-1 不再误入坏回退。
4. **命名互斥**：同一注册者只认领得分最高的那个簇，其余命中同名的降级匿名（相似嗓音会让陌生人也命中 Wynne，cos 0.53>τ0.5——互斥后落匿名）。

**实测**：Tao 4 簇→合并 2→**Wynne + 说话人1(Tao)** ✓；GGbond 本就 2 簇→**Wynne(0.90)+GGBond(0.90)** 零回归 ✓。这也顺带根治了"过检冒幽灵说话人"和旧的"陌生人误配已注册者(Ben→GGBond 那类)"。
**遗留**：相似嗓音下时长分配可能偏（Tao 这条 Wynne 1808s vs Tao 398s，疑似部分 Tao 段并进 Wynne 簇）；无 ground truth，靠实机肉眼 + 手动重分配兜底。highContext 边界更粗对 1-on-1 逐句归属的精度影响仍待实机看，不行则 `sortformerConfig` 退回 `.default`（保留 ANE）。

---

## Sortformer 提速：ANE + highContext（2026-06-23）

**动机**：用户手动判断「哪个词该进词表」是重操作。改成「系统观察 ⌘F 错词替换 + 一键确认」。

**设计决策**（与用户讨论后定）：
- **计数维度=不同录音数**：一次 `replaceAll` 把当前转录里所有 `q` 一次换掉只算 1；反复跨会议出现才是系统性 ASR 错误，值得进表。`recordingIds` 去重累计。
- **已知词 vs 新词阈值**：`to` 已是词表规范词（已知术语被听错）→ **第 1 次**就提示；全新词 → 攒够 **2** 条不同录音再提示（用户选 2 次）。仅在「刚跨过阈值」当下提示一次，避免重复打扰；后续仍留收件箱。
- **⚠️ 关键坑：短中文变体子串替换会污染未来转录**（如「学」→Share）。**按安全度分流**（用户选）：`isHardReplaceSafe`=含 ASCII 字母数字 或 长度≥4 → 硬（进 glossary 变体，确定性子串替换）；否则软（只把规范词加进偏置 + 错听例子 few-shot 喂 [TranscriptCorrector]，靠上下文判断，不做子串替换）。这是本系统「智能」的真正含金量：把学到的更正路由到正确的修正机制。
- **过滤非术语更正**：`shouldObserve` 挡掉整句改写（任一侧 >32 字）、纯空格/盘古之白差异（去空白后相同）。
- **dismiss 不再打扰**；观察日志放 App Support（`correction-observations.json`，派生/机器本地/噪声大），只有确认结果才落 vault 的 glossary.txt。
- **提示方式**（用户选）：即时 toast 只做提醒（无动作按钮、3.2s 消失，不适合决策）+ 设置页「待确认词表建议」收件箱做一键加入/忽略。

**落地**：新增 [CorrectionLearner.swift](../Sources/ResoundCore/CorrectionLearner.swift)（record/pending/accept/dismiss/mishearExamples + 安全分流）；[TranscriptCorrector](../Sources/ResoundCore/TranscriptCorrector.swift) 加 `mishearExamples` few-shot；[IngestPipeline](../Sources/ResoundCore/IngestPipeline.swift) 两处校对器传入；[LibraryModel](../Sources/ResoundApp/LibraryModel.swift) `replaceAll` 后 `observeCorrection`；[SettingsModel](../Sources/ResoundApp/SettingsModel.swift)+[SettingsView](../Sources/ResoundApp/SettingsView.swift) 收件箱 UI。编译+打包+启动通过，待实机验收。

---

## 性能审计：批量导入卡顿 & 长转录滚动卡顿（perf-audit workflow，2026-06-23）

**背景**：用户反馈 ①导入 ~10 文件、后台转写+识别说话人时整个 UI 卡；②长转录滚动明显卡。起 4 维并行 workflow（主线程阻塞/SwiftUI 渲染/ingest 管线/数据状态），每条发现对抗式验证，得 29 条确认问题。

**症状①(批量卡) 因果链**（主线程被 stall）：
1. **`startImport` 每文件 `load()` 全量重扫盘**（[LibraryModel.swift:671](../Sources/ResoundApp/LibraryModel.swift) **critical**，首要根因）——10 文件=10 次主线程全扫+manifest 解析+开 sqlite，逐次更大。
2. `load()` 本身同步在 @MainActor（:149-167）放大上条。
3. **模型每文件冷加载**（[Diarizer.swift:33-35](../Sources/ResoundCore/Diarizer.swift)）——~30 次 CoreML/ONNX 冷编译抢 GPU/CPU，与 WindowServer 合成器争用 → **系统级**卡（非仅本 app）。
4. `sections()` body 内算两遍（[LibraryView.swift:59,81](../Sources/ResoundApp/LibraryView.swift)）+ `recordingRow` 每行 `fileExists` syscall（:190）+ 巨型 `LibraryModel` ~50 @Published fan-out（任一变更失效整 body）。
5. 次要：worker 每条全扫库取一条（:489）、转录单/双 16k 解码（[SpeakerDiarize.swift:27,30](../Sources/ResoundCore/SpeakerDiarize.swift)）、index 阶段标注被 diarize 覆盖的冗余 embed（[IndexPipeline.swift:76-89](../Sources/ResoundCore/IndexPipeline.swift)）。

**症状②(长转录卡) 因果链**：
1. **0.25s 播放计时器把 `currentTime` 设 `@Published`**（[LibraryModel.swift:751-754](../Sources/ResoundApp/LibraryModel.swift) **high**，首要根因）——4×/s 失效整 `LibraryView.body` 重算转录 ForEach（**仅播放中触发**，静止滚动不受此影响）。
2. `Line`/`Block` 非 Equatable + UUID 每次重载重生（:13-25）——行无法 prune、全量重建、丢滚动位置。
3. LazyVStack 不回收行（[LibraryView.swift:640-651](../Sources/ResoundApp/LibraryView.swift)）——滚越远常驻越多，每次失效成本随之涨。

**落地顺序（分组，每组独立可 ship+测）**：
- **A 批量主线程扫盘**（症状① 主攻，收益最大）：`startImport` 去每文件 `load()`→增量插单条 + 末尾一次 reconcile；`load()` 迁 `Task.detached`；worker 队列改存 `RecordingSummary`。
- **B 模型缓存+解码去重**：进程级 `actor DiarModelCache`（N 冷加载→1）；`runDiarization(samples:)` 消双解码；`indexRecording(labelSpeakers:false)` 导入时跳冗余标注。
- **C 列表渲染廉价热点**（纯 view 层、低风险）：`RecordingSummary.identified` 预算去行内 stat；`sections()` 提取单次复用。
- **D 长转录稳态**（症状② 主攻，step 9→10→11 有序）：发布 `activeLineID`（仅跨行变）；抽 `TranscriptRow`(取 `isActive:Bool`)+`Line`/`Block` 合成 Equatable+稳定 id；抽 `PlayerBar`/`PlayheadModel` 让计时器只刷播放条。
- **E 收尾(可选)**：缓存 `findMatchCount`；评估转录迁 `List`/拍平 block→lines；拆巨型 `LibraryModel`/迁 `@Observable`。

**关键注意**（验证时踩坑预防）：sqlite 写**不要**挪进 `Task.detached`（并发损坏风险）；`listColumn` 是 `some View`，提取 `sections()` 复用需显式 return；E 的 `List` 迁移要先验完 D 再决定是否需要。

---

## 性能优化 A–D 落地（编译+打包+启动通过，待实机验收，2026-06-23）

用户拍板做 **A+B+C+D**（E 结构性重构暂不做）。实现要点：

**A 批量导入主线程扫盘**（症状①主因）
- `startImport`：删每文件 `load()`，改 `insertRecording(_:)` 增量插入单条（按 `recordedAt` 倒序就位、按 id 去重）。文件夹/声纹库导入时不变，无需重扫。
- `load()` → 私有 `reload(reselect:then:)`：`listRecordings`+`LibraryStore.load`+`loadSpeakerRefs` 全进 `Task.detached(.userInitiated)`，算完回主线程一次性发布。保留 `pendingCiteTime` guard 与 selectedId 选择逻辑。
- `openCitation`：列表已含该录音→直接 `applyCitation`；否则 `reload(then:)` 异步就绪后再 select+seek+定位（不再同步卡主线程；引用跳转 seek 仍 work）。
- 说话人 worker：`speakerQueue` 由 `[String]`→`[RecordingSummary]`，`enqueueSpeakerID(_ rec:)` 入队，worker 直接用 rec，**不再每条 `listRecordings().first{id}` 全扫库**。`RecordingController`/`startImport` 都用 `loadRecordingSummary(dir:)` 建 summary 入队。
- `saveRenameRec`/`confirmDeleteRec` 改 `reload(reselect:)`/`reload()`。

**B 模型缓存 + 解码/标注去重**（症状①系统级抢占）
- 新增 `public actor DiarModelCache.shared`：懒缓存 `SortformerModels`/`DiarizerModels`/`VadManager`/`[model:SpeakerEmbedder]`。`runDiarization(samples:)`/`SpeakerDiarize` 改用缓存（N 文件 ~30 次 CoreML/ONNX 冷加载→1 次）。worker 串行执行，单实例复用安全。
- `runDiarization` 拆成 `audio:`（解码后转发；offline 仍走 URL）+ `samples:`（已解码 16k）两版；`identifySpeakersByDiarization` 单次解码后传 samples，**消除同文件二次解码**。
- `IndexPipeline.indexRecording(labelSpeakers:Bool=true)`：导入(`startImport`)与录音(`RecordingController`)路径传 **false**，跳过随后会被 diarization 覆盖的整段提声纹标注；手动改文本 reindex 仍 true。

**C 列表渲染廉价热点**（症状①放大器）
- `RecordingSummary` 加 `let identified: Bool`，`listRecordings`/`loadRecordingSummary` 扫描时一次性 `fileExists(diarization.json)`；列表行读内存标志，**去掉每行每次重绘的 syscall**。worker 完成调 `markIdentified(id:)` 即时翻标志（「待识别」徽标消失，免重扫）。
- `LibraryView.listColumn`：`let secs = vm.sections()` 提取一次复用（原 body 内跑两遍 O(folders×recordings)），`some View` 故显式 `return`。

**D 长转录稳态**（症状②主因）
- 拆 `@MainActor final class Playhead: ObservableObject { @Published var time }`，`LibraryModel.playhead`；`currentTime` 改为代理 `playhead.time` 的计算属性——**不再触发 LibraryModel.objectWillChange**。`PlayerBar` 独立子视图 `@ObservedObject playhead`，0.25s 跳动只重绘播放条，父视图（观察 LibraryModel）不读 `playhead.time` 故不重绘 → 长转录列表不再每秒 4 次重算。
- 转录高亮：新增 `@Published activeLineID:Int?`，计时器二分算当前行、**仅跨行时发布**；`transcriptRow.active = vm.activeLineID == ln.id`（不再读每秒跳动的 currentTime）。`scrub`/`scrubEnded` 同步 `activeLineID`。
- `Line`/`Block` 改 `Identifiable, Equatable`，`Line.id` 用 transcript 段 id（稳定，非每次新 UUID）、`Block.id` 取首行 id；`scrollToLine`/`firstMatchLineID`→`Int?`。重载/识别完成不再全量重建行、不丢滚动位置；`proxy.scrollTo(Int)` 正常。

**验证**：`swift build -c release` 通过（仅 v5 下的 Swift6-mode 非 Sendable 警告，语言模式 v5 不报错）；`RESOUND_SIGN_ID="Resound Dev"` 打包+启动通过。待用户实机验四个验收点（见 STATE）。

**录音按「真实会议日期」排序（方案 B 治本，同日）**：问题=`recordedAt` 一直写的是**入库时刻**（`iso8601(now)`），导入的旧录音（如 6/10 的 1on1 在 6/23 导入）排序/详情/Ask 全用导入日，错位；真实会议日只在标题里（「2026-06-10 月度 1on1」）。决策（用户拍板 B、不做 C 手动菜单）：
- 新建 [TitleDate.swift](../Sources/ResoundCore/TitleDate.swift) `parseTitleDate`：多格式（`yyyy-MM-dd`/`/`/`.`、`yyyy年M月d日`、`M月d日`、`MM-dd`/`M/d`，任意位置），无年按「不晚于今天」推断年份；回读校验拒非法日期；`MM-dd` 仅认 `-`/`/`（避开 v3.2/GPT-4）。
- 导入时 `recordedAt = parseTitleDate(title) ?? 文件 mtime ?? now`（[IngestPipeline.swift](../Sources/ResoundCore/IngestPipeline.swift)）；**id/目录仍用 now 保唯一**（解耦：id 是内部标识、recordedAt 是会议日）。排序/详情/Ask 口径统一。
- 已有录音一次性修正：CLI `resound redate`（默认 dry-run，`--apply` 落盘），改 recording.yaml `recorded_at` + 索引 `recordings.recorded_at` & `chunks.recording_date`（[Index.setRecordingDate](../Sources/ResoundCore/Index.swift)，不重嵌入）。已对 14 条 1on1 apply 成功（年份含 2025 正确）。App 列表本就按 recordedAt 倒序，无需改、自动生效。

**摘要/问答 prompt 完善（同日）**：①摘要 system prompt 写入会议日期为权威事实（不依赖模板 `{date}` 占位符）——修「LLM 不知日期把 2026 年事写成 2025」。②Ask 的 qa 综合回答 + digest 汇总回答 system 加「今天」锚点（QueryPlanner 本就有）。③新建 [Prompting.swift](../Sources/ResoundCore/Prompting.swift) 共享常量：`zhWritingStyle`（盘古之白：中↔英字母/数字间加空格，Q2/v3/GPT-4 不拆、中文标点旁不加）+ `todayAnchor()`，摘要/qa/digest 三处复用避免漂移。

**踩坑：引用跳转能跳但不滚动（同日修）**——`openCitation` 在用户**还在 Ask 页**时就触发后台 `refreshDetail`，转录载入很快、常在 `LibraryView` 挂载**之前**就设好 `scrollToLine` → 原来只用 `.onChange(of: scrollToLine)` 监听，挂载前的那次变更被错过 → 永不滚动（但选中+切转录页正常，所以"能跳不滚"）。对策：待定滚动改由三处触发——`onAppear` + `.onChange(of: blocks.count)`（转录载入后）+ `.onChange(of: scrollToLine)`，滚完清空 `scrollToLine`、并 `guard scrollToLine == id` 防被新跳转串扰（[LibraryView.swift](../Sources/ResoundApp/LibraryView.swift) `scrollToCitation`）。教训：跨页跳转时，依赖"目标视图 onChange"接收挂载前设的状态不可靠，要在目标视图 onAppear 也消费一次。

---

## 转录质量评测：根因=中英混说的领域专名漏出词表（2026-06-23）

**背景**：用户给一条 29min 真实 1-on-1（中英混杂，GGbond）+ 商用参考转写做基准，问当前转录能否优化（并附知乎文推荐 FunASR/Paraformer）。

**实跑**（`resound transcribe` 进临时 vault，真实链路：在线 `whisper-large-v3-turbo`@aihubmix + glossary 偏置/别名 + DeepSeek 校对；RTF≈0.05~0.09，速度非瓶颈）：
- **常见短英词正确**：skill/OS/PR/memory/GSD 等基本无误。
- **glossary 真的有效**：词表里有的词被修正——`Tracking = checking` 别名把 "checking notification"→"Tracking notification"；"PM" 偏置把 "片说了"→"PM 说了"。
- **仍错的全是没进词表的领域专名**：Share→"学一下屏幕"、platform notification→"Premium/Plan Phone Notification"、Polaris→"Paris13"、AfterShip OS→"AOS"。
- 对照实验证伪了"换引擎才行"：**错误强相关于"是否在词表"，与引擎关系小**。参考转写之所以好，也是同类原因（商用服务有 hotword/术语注入），且它自己也错了 Mailcraft/anypoe 等没注入的词。

**结论（优化优先级）**：
1. **立刻、最高性价比**：扩充 glossary——把高频领域专名 + 实测误转写法补进去（platform notification = Premium Notification/Plan Phone；Polaris = Paris；Share；AfterShip OS = AOS；Mailcraft；Flow v3；email/SMS editor…）。直接喂给 whisper prompt 偏置 + 别名纠正 + 校对器，零改码、已验证有效。
2. **中等**：强化 AI 校对——把领域术语表 + 常见英文专名误听模式显式传给 corrector（现在拿到 glossaryTerms 但不够激进，误转写仍漏过）。
3. **可选、较大**：引擎 spike。文章推的 FunASR/Paraformer 杀手锏正是 **hotword 强偏置**，但我们 whisper+glossary 已能做到同类效果；真要离线/省 API，**走已链接的 sherpa-onnx（CAM++ 同款依赖）跑 Paraformer-zh + hotwords，纯 C++ 不需 Python/torch**——比 FunASR 的 Python 路径更契合本仓。"快 170×"对我们无意义（在线已够快）。
**FunASR/Paraformer 活体实测（2026-06-23 补，清华镜像装 torch 才成）**：在同一条音频上真跑了 `paraformer-zh`（SeACo-Paraformer，vocab8404）+ VAD + 标点，无 hotword 与带 hotword 两轮：
- **对中英混说明显比 whisper 差**：platform notification→"protiplfication"/"pronotification"（乱码）、AfterShip OS→"approach OS"、Share→"需要"、PM→"天"。根因=**中文模型小词表(8404)**，英文专名被音译成中文乱码；whisper-large-v3 多语种、英文底子强，至少吐可读英文（Premium Notification）可纠。
- **hotword 几乎没救回英文专名**（SeACo hotword 偏中文词/人名，对英文短语在小词表里无力）。
- **速度也不占优**：本机 CPU 实跑 RTF 0.21~0.32，比我们在线 whisper(0.05~0.09)还慢。文章"170×"是 GPU 理想值，且全篇只比速度、零准确率对比。
- **定论**：我们场景（zh-en 混说 + 英文术语密集）**不该换 Paraformer-zh，whisper-large-v3 是更优底座**。真正杠杆仍是扩 glossary（已证：词表里的 PM/Tracking 都修对）。实验产物在 `/tmp/resound-cmp/`（funasr_base.txt / funasr_hot.txt / resound2_full.txt），venv 在 `/tmp/resound-cmp/funasr-venv`。

## 踩坑：录在线会议「屏幕录制权限被拒」反复出现（2026-06-23）

**现象**：系统设置里 Resound 的「屏幕录制」明明已勾，录在线会议仍报「用户拒绝 TCC / 捕获启动失败」；权限列表还有两个残留的「AfterShip Meeting」。

**根因**：`bundle-app.sh` 用 **ad-hoc 签名**（`codesign --sign -`）。**屏幕录制权限(TCC)对 ad-hoc 应用是按 cdhash(可执行哈希)记的**——每次重新打包代码变 → cdhash 变 → 系统里那条 grant 绑的是旧 cdhash，当前启动的二进制对不上 → 被拒。开关看着是亮的（按 bundle id+路径留着），但授权实质失效。残留的「AfterShip Meeting」是更早不同 bundle id/名的旧 grant。

**对策**：用**稳定的代码签名证书**签 → Designated Requirement 稳定 → 屏幕录制授权一次后所有重新打包长期有效。
- 本机的 `Developer ID Application: AfterShip Limited` **不可用**：`codesign` 报 `unable to build chain to self-signed root` + `errSecInternalComponent`（证书链不完整；且公司证书不宜用于个人项目）。
- 方案=**自签名「代码签名」证书**（无证书链问题、最适合本地）。`bundle-app.sh` 已改：读环境变量 `RESOUND_SIGN_ID`，存在则用它签（失败稳妥回退 ad-hoc，不会把 app 留成坏签名），未设则 ad-hoc + 提示。
- 一次性设置：钥匙串访问 › 证书助理 › 创建证书 → 自签名根 + 代码签名类型 → `export RESOUND_SIGN_ID="证书名"` → 重新打包 → 授权一次永久生效。
- **已落地（2026-06-23）**：用户建了自签名「Resound Dev」。脚本检测从 `find-identity -v` 改为 **`-p codesigning`（不带 -v）**——自签名根未受信(`CSSMERR_TP_NOT_TRUSTED`)会被 `-v` 过滤掉，但本地签名/TCC 用途不需受信。现签名后 DR=`identifier "com.wynne.resound" and certificate leaf = H"92bf0e…"`，跨重打包稳定。切到稳定签名后需**再授权一次屏幕录制**（签名变了），之后永久有效；旧的 ad-hoc / 残留「AfterShip Meeting」TCC 记录可在系统设置删掉。

## 导入耗时占比实测 + 转录优化落地（2026-06-23）

**29min 录音全链路实测（M3/16G，CLI 分段计时）**：导出 ~4s／转录(在线 whisper-v3-turbo) ~85s／AI 校对(v4-flash) ~35s／切块入库+embedding ~38s／摘要 ~15s／**说话人识别(Sortformer+回退) ~707s(11m47)**。**说话人识别独占 ~80%**，其余全部加起来 ~3min。
- 这条是 4 人会 → 检出 ≥4 簇触发回退逐窗法，等于 **Sortformer 整跑一遍被丢弃 + 逐窗法重算**（`user 6m11/real 11m47`，差值=ANE 推理等待，不计 CPU%）。
- **但双跑只发生在 ≥4 人会**；用户常见的 1-on-1（≤3 簇）不回退，成本=Sortformer 本身(~5–6min 估)。故"去双跑"对常见场景收益小（上轮"省 40%"说法已修正）。
- **优化定调**：① 砍回退会掉多人会质量（不做）；② **真正零质量损失的是"说话人识别后台化/可延后"**——转录+入库(~2min)就绪即可用，说话人名字后台补，Sortformer+回退逻辑不动。Sortformer 慢是 ANE 固有成本。

**说话人识别后台化（编译通过，待实机验收）**：导入/录音不再等 ~6–12min 的说话人识别。
- 流程改成：转写+入库(~2min)一完成就**露出录音**（可读/可搜/可问答），说话人识别(Sortformer)+摘要进 `LibraryModel` 的**后台串行 worker**（`enqueueSpeakerID`/`runSpeakerWorker`，一次一条避免多 Sortformer 抢 ANE）。摘要放识别之后→自带真名。
- UI 提示：列表行显示「识别说话人中…」(spinner)；摘要 Tab 显示「正在识别说话人，完成后自动生成带姓名的摘要」；逐句 Tab 顶部 identifying 卡片。`identifyingIds: Set` 驱动。
- **顺带修了潜在 bug**：直播录音(RecordingController)原来 `procStep=1「识别说话人」`只闪标签、**根本没调 identify**（现场录音从来没说话人、摘要也没真名）。现在录完经 `recorder.library?.enqueueSpeakerID` 走同一后台路径，真正补上识别+带名摘要。procLabels 改为 2 步「转写/加入录音库」。

**转录优化已落地（编译通过，待打包实机验收）**：
1. **扩 glossary**（vault/glossary.txt）：加 `platform notification = Premium Notification, Plan Phone notification, Planet phone`、`Polaris = Paris`、`AfterShip OS = AOS`（无歧义→别名纠正）+ `Mailcraft/Flow v3/Share/SMS editor/Email editor`（易误伤→仅偏置）。同时喂 whisper 偏置 + 别名纠正 + 校对器术语表。注意 `Glossary.apply` 是字面子串替换、大小写敏感、无词边界，故易误伤的词坚决不做别名。
2. **校对器(v4-flash)增强**（[TranscriptCorrector.swift](Sources/ResoundCore/TranscriptCorrector.swift)）：temperature 0→**0.3**（纯 0 太死、不敢碰可疑专名）；prompt 显式加"**英文专名读音错听**"指令——让模型用它对英文发音的了解，把读音接近术语表某词、上下文也对得上的错听（Premium Notification→platform notification、Paris→Polaris、学→Share）纠回，拿不准就保持原样。靠覆盖率闸 + "拿不准别改"兜对齐。

## 说话人「重分配」+ 单注册者误配治理（2026-06-23，编译+打包+启动通过，待实机验收）

**现象**：Ben 的录音（删除后重导仍）被误识别成 GGBond，且用户感觉无从纠错。

**根因**：`identifySpeakersByDiarization` 簇级匹配用 `SpeakerMatcher(tauAbs: 0.45)`，而声纹库里**只注册了 GGBond 一个人**——没有竞争者，margin 门（tauMargin=0）形同虚设。CAM++ 同语种跨人 cosine 常达 0.45~0.55，0.45 太松，于是陌生人 Ben 的簇质心被这唯一的参考"吸"成 GGBond。重导也一样，因为库没变。

**对策（两条线）**：
1. **准度**：簇级绝对门 0.45→**0.5**（真同人 cosine 通常 0.6+，0.5 仍宽松；宁可陌生人落匿名也别误配）。并在每簇匹配处**打印 cos/margin**（命中）或最近参考 cos（落匿名），CLI `speaker-identify` 日志里能看到真实数字，便于按 Ben 这条真实录音再调门限。
2. **重分配交互**：`renameSpeakerInRecording` 的 enroll **只 upsert 新名字的 ref，从不动原来那个人（GGBond）的声纹**——机制本就安全，缺的是 UX：
   - `LibraryModel.openRenameSpeaker`：纠正已识别者时 `remember` 默认由**关→开**（重分配的本意就是"登记成新说话人，下次自动认出"；纯改错别字用户可手动取消勾）。这关键修复了"重分配后下次仍误配"——一旦把 Ben 登记，他自己的质心（≈0.7）会压过 GGBond（≈0.48）。
   - 命名弹窗（Overlays.swift）按 `isAnon` **分文案**：匿名→"认领并命名"；已命名→"**重新分配说话人**"，明确"只改这条标注、**不会改动「GGBond」已记住的声音**"、并把 TA 登记为**新**说话人。

**为何重分配能根治复发**：误配的本质是"库里只有 A、陌生人 B 离 A 不够远"。把 B 登记后，下条录音 B 的簇对 B 自己的质心 cosine 远高于对 A 的 → 正确归 B。即"标一次就收敛"。

## UI 全量还原 Claude design 设计稿(2026-06-22，编译+打包+启动验证)

设计稿 `Resound.dc.html`(Claude design 导出的 HTML/CSS/JS mock)→ 按视觉 1:1 还原成 SwiftUI。

- **两处岔路（用户拍板）**:①**窗口外壳=原生窗口 + 菜单栏驻留**(不复刻 mock 里的假交通灯/假系统菜单栏/壁纸相框)。用 `.windowStyle(.hiddenTitleBar)` + 自绘 46px 顶栏(左留 78pt 给真交通灯)+ `WindowConfigurator`(NSViewRepresentable 设 titlebarTransparent/movableByWindowBackground/背景色)+ `MenuBarExtra`(状态/录音开关/模拟会议/主题/退出)。②**两块缺口后端都打通**(见下)。
- **架构**:四个 App 级 `@MainActor ObservableObject`,经 environmentObject 注入,以便在全窗范围渲染模态——`AppModel`(导航/主题/toast/`libraryReloadToken`)、`RecordingController`(录音引擎,toast 改走 app)、`LibraryModel`、`SettingsModel`。模态浮层全部挂 `OverlayHost`(RootView 顶层 ZStack),`ModalScrim` 半透明背景覆盖侧栏+内容。
- **配色**:`Palette` struct 把设计稿浅/深两套 token 全量落地(bg/sidebar/elev/inset/text 三档/border 两档/accent·rec·ok·warn + soft 变体),经 `\.palette` Environment 注入;主题开关存 UserDefaults,`preferredColorScheme` 强制。
- **三页**:Ask(空态 hero+6 chips、流式逐字回答+光标、时间范围徽标、qa 引用/digest 来源卡,全接 `IndexPipeline.answer` 的 `AnswerResult`:digest→sources、hits 空+有 dateRange→emptyTime、否则 cites);Library(列表+导入+自绘 `Scrubber` 播放器+摘要/转录 Tab;摘要读 `summary.md` 用 `SummaryMarkdown` 渲染+模板菜单+重新生成;转录页说话人名册+逐句高亮+点名册/点行命名);Settings(就绪状态/权限[AVCaptureDevice+CGPreflightScreenCaptureAccess]/通用开关/模板 CRUD/词表 CRUD)。
- **可选模型字段绑定**:模态 TextField 直接 `Binding(get:{model.x?.field ?? ""}, set:{model.x?.field=$0})` 用 Swift 可选链赋值(nil 时 no-op)。**踩坑**:一开始想用 `KeyPath<OverlayHost,_>` 泛型 helper 包装,但那些字段在 env model 上、不在 View 上,编译不过 → 退回内联 Binding。
- 验证:`swift build` 全过、`bundle-app.sh release` 打包、`open` 后进程存活无崩溃。**视觉细节(像素/间距/手感)待用户实机截图验收**——我看不到 GUI。

### 打通：说话人命名 → 声纹注册（2026-06-22）

- `SpeakerNaming.swift::renameSpeakerInRecording`:①改写该录音 `diarization.json`(oldLabel→真名);②对 index 里**该说话人在 chunk 内占主导**(`personFor` 判定 == 新名)的 chunk `setChunkPerson` 打真名(让问答引用也显示真名,且不覆盖其他说话人/已有声纹标);③勾「记住」时:`mergeASRSegments` 把该说话人的转录段并成窗口→取最长 5 个 `SpeakerEmbedder.embed`→`SpeakerMatcher` setReference/enroll→`Index.upsertSpeakerRef`,以后新录音 `recognizeSpansFromFile` 自动认出(越用越准闭环)。**依据**:diarization.json(匿名 N) 与 index chunk persons(声纹名/nil) 是两套独立标注,所以命名时两边都要动。

### Library 文件夹 + 检索 + 词表内置项（2026-06-22）

- **内置词表**:往 vault/glossary.txt 批量加了 27 个团队/产品术语(AfterShip/Notification/Flow/Shopify/MF/ARR/GSD…),均为裸规范词(只偏置不纠正)。脚本读旧表→去重→追加,保留原条目。
- **Library 文件夹**:新增组织层 `vault/library.json`(`LibraryStore` + `LibraryFolder`/`LibraryOrganization`:folders[] + assign{recId→folderId}),**不动录音目录/契约**(纯 sidecar)。`LibraryModel` 加 folders/assign/collapsed/query + CRUD/move/sections()。
- **左列改造**:顶部「新建文件夹 + 导入」图标 + **搜索框**(按标题过滤,带清除);列表按**文件夹分组**(folder.fill 组 + 末尾「未分类/全部录音」托盘组),组头 chevron **可折叠**(搜索时强制展开);组头右键重命名/删除文件夹;录音行右键「移动到 ▸ 文件夹/未分类/新建」。删文件夹→内部录音回未分类(不删录音)。
- **决策**:文件夹放 Library 左列分组(Apple Notes/语音备忘录式),不放主导航侧栏——主导航保持 3 项简洁;"左侧栏展开折叠"理解为左列文件夹组的折叠。检索 v1 只按标题(快);全文语义检索本就是 Ask Resound 的职责。

### 第三轮优化 + Meet 名称调研（2026-06-22）

1. **摘要模板名没显示**:`templateMenu` 之前 `.menuStyle(.borderlessButton)` 吞了 label 文本/叠了两个箭头。改:label 改成「📄 模板 · <名称> ⌄」单行,加 `.menuIndicator(.hidden)` 去掉系统箭头。
2. **Cmd+F 查找/替换**(修识别错误):录音详情按 ⌘F 弹查找条,作用于当前 Tab(转录/摘要)。`LibraryModel.replaceAll` 全部替换并写回事实源(transcript.json / summary.md + index summary),刷新展示。**注**:替换 transcript.json 不重嵌入 index chunk(检索向量仍旧);够用于改显示+摘要,要彻底进检索得重建索引。Line.text 改 var。
3. **Google Meet 会议名(调研 + 落地)**:之前只拿 URL id。**结论:最划算是读 Chrome 标签标题** —— 日历预订的会议,标签标题通常就是事件名(形如 "(3) 团队周会 - Google Meet")。已实现:`MeetWatcher.chromeMeeting()` 同时取 URL+title,`cleanMeetingTitle` 去未读数前缀/「Google Meet」装饰;`Event.started(url,title,mic)`;`RecordingController.meetingTitle` → 入库时作录音标题(替代 UUID),并显示在弹窗副标题。**更准但更重的方案(未做,留备选)**:Google Calendar API(OAuth)按 `conferenceData.entryPoints` 的 meet id 匹配当前事件取 summary —— 能拿到准确事件名+参与者,但要 OAuth+联网+权限,过重;标签标题已覆盖绝大多数日历会议场景。备选②:Chrome「允许 Apple 事件执行 JS」后 `execute javascript` 读 Meet DOM 标题,比标题更脏,不如直接用 tab title。

### 一批 UI/后端优化（2026-06-22，用户反馈第二轮）

1. **转写改在线 turbo**（核心）:本地 WhisperKit 太慢 → 默认改走 aihubmix `whisper-large-v3-turbo`。`OnlineTranscriber.swift` 多部分 POST `{AIHUBMIX_BASE_URL}/audio/transcriptions`(verbose_json + segment 时间戳,复用 embedding 同域同 key),上传 ingest 已导出的 `audio.m4a`(压缩,绕 25MB 限)。Config 加 `transcribeModel`(TRANSCRIBE_MODEL,默认 whisper-large-v3-turbo)+ `transcribeOnline`(TRANSCRIBE_ONLINE,默认 true;设 false 回退本地)。**已用 `say` 生成短 clip curl 实测端点**:返回 `{language,duration,segments:[{start,end,text}]}` 与解码结构吻合。CLI/App 入库都自动走在线。
2. **菜单栏型 App**:`AppDelegate`(NSApplicationDelegateAdaptor)`applicationShouldTerminateAfterLastWindowClosed=false`;监听 `NSWindow.willCloseNotification`,关掉主窗后若无可见主窗 → `setActivationPolicy(.accessory)`(退出 Dock,只剩菜单栏图标);`WindowConfigurator` 窗口出现时设 `.regular`(恢复 Dock);菜单栏「打开主窗口」先 `.regular` 再 `openWindow("main")`。**澄清**:窗口内顶栏只是自绘标题栏(录音/主题按钮),不是菜单 —— 下拉菜单是系统菜单栏的 `MenuBarExtra` 图标。
3. **弹窗阴影裁切**:之前 padding(16) < shadow radius(30) → 阴影被 panel 边界裁成硬矩形(看着像半透明渐变底)。改 padding(24) + shadow(radius16,y6),panel 贴 visibleFrame 右上角(留白即视觉边距)。
4. **摘要可选中复制**:`SummaryMarkdown` 加 `.textSelection(.enabled)`。
5. **说话人试听**:`LibraryModel` 存 `diarSpans` + `playSpeakerSample(label)`(取该说话人最长 diar 段,seek+play,`stopAt` 到点自停;再点暂停),名册行加播放按钮 —— 标注前快速辨认谁是谁。

### 会议检测弹窗改为屏幕级浮窗（2026-06-22，用户反馈）

- **现象/诉求**:初版把弹窗做成主窗口内的 SwiftUI overlay(OverlayHost),贴 App 右上角;但用户要它贴**屏幕**右上角,且窗口最小化/关闭(App 仍在菜单栏后台)时也要弹。
- **方案**:`MeetingPanel.swift::MeetingPanelController`(单例)持一个独立 `NSPanel`(`.borderless+.nonactivatingPanel`、`level=.floating`、`collectionBehavior=[.canJoinAllSpaces,.fullScreenAuxiliary,.stationary]`、透明背景由 SwiftUI 卡片自绘),贴 `NSScreen.main.visibleFrame` 右上角。内容 `MeetingPopupCard`(从 OverlayHost 抽出复用)。
- **关键**:用 **Combine 订阅 `recorder.$phase`**(不是 View 的 onChange)来 show/hide —— 窗口关了 View 不渲染,但单例订阅和 `RecordingController`(App 级 @StateObject)都活着,所以后台仍能弹。`nonactivatingPanel` 让后台点按钮不抢焦点也能用。
- 顺带:`WindowGroup(id:"main")` + 菜单栏 `openWindow("main")`,窗口被关后能从菜单栏重新打开。

### 打通：专有词表读写（2026-06-22）

- `GlossaryStore.swift`:`GlossaryEntry{canonical,variants}` 结构化读写 `vault/glossary.txt`(沿用 `Glossary` 的 `规范词 = 变体1, 变体2` 格式)。`save` 覆盖写+保留头注释(词表已由 App「设置›专有词表」接管,丢弃用户手写注释)。`Glossary`(消费:偏置+纠正)保持只读不变,本类型只管 CRUD。
- `Index.recordingSummaryInfo(id:)` 新增:读已存摘要正文+模板 id,供录音库摘要页展示。

---

## App 套壳阶段决策(2026-06-22，开工前定)

- **形态**:不只是 Chat——三块。①Chat 页(问答,答案带可点引用:录音/时间点/说话人,= `ask`);②录音库页(列表+带说话人标注全文+播放跳转);③录音采集(菜单栏/悬浮窗 + Meet 弹窗);④设置(vault repo/说话人命名/密钥)。心智模型="只懂你自己录音的私人 ChatGPT"。
- **Meet 检测**(用户选):轮询 Chrome 标签 URL(AppleScript/Apple Events 匹配 `meet.google.com/xxx-xxxx-xxx` 会议室)+ 麦克风占用(CoreAudio 输入设备 running)确认在通话 → 弹窗。**无需 Chrome 扩展**,只要自动化权限(TCC)。以后要更准可加扩展+原生消息。
- **录音范围**(用户选):**麦克风 + 会议对方音双路** → 用 **ScreenCaptureKit**(macOS 13+,抓 Chrome/系统音频)+ 麦克风,混音。需屏幕录制权限。**现 CLI Recorder 只录麦克风,会议录音要新写采集器。**
- **待定结构岔路**:GUI+TCC 权限(麦克风/屏幕录制/自动化)需要正式 .app bundle。SPM CLI 现状 → 要么建 Xcode app 工程(依赖本地 SPM 包 ResoundCore),要么 SPM+手动打 .app bundle。Claude 不能开 Xcode GUI,影响谁来 build/授权。

### App 阶段1：会议录音器(2026-06-22，代码完成待实测)

- `MeetingRecorder.swift`:系统音频用 **ScreenCaptureKit**(SCStream `capturesAudio`→AVAssetWriter,直接 append CMSampleBuffer 免手动音频格式转换)+ 麦克风用 **AVAudioEngine** input tap→AVAudioFile;停止后两路各用 `AudioConverter().resampleAudioFile` 重采样到 16k 单声道 → 相加(0.8 增益+硬限幅)→ 写 wav。CLI `record-meeting --vault`→混音→走 IngestPipeline.ingest 入库(source 默认 meeting)。
- **为何后混而非实时混**:避开 SCStream 缓冲实时进 AVAudioEngine 的格式/同步复杂度;复用现成 resampleAudioFile;混音是纯数组运算易正确。代价:16k 单声道存档(够转录/检索,非高保真)——后续要高保真再改实时混/离线 AVMutableComposition。
- macOS 14:SCStream 抓系统音(13+)、麦克风单独抓(SCStream 抓麦是 15+)。
- 验证:编译过;沙箱无屏幕录制权限→优雅报 `screenPermission` 错+指引,不崩。**实测待用户授权屏幕录制(系统设置→隐私→屏幕录制 勾选终端)后跑 `record-meeting`**。

### App 阶段3-1：SwiftUI 骨架(2026-06-22，编译+打包通过)

- **工程结构(用户选)**:SPM 应用 + 打包脚本(非 Xcode 工程)。新增 `ResoundApp` executableTarget(SwiftUI,依赖 ResoundCore),product `ResoundApp`。`resound` CLI 与 `ResoundApp` GUI 共存同一包。
- **界面**:`ResoundApp.swift`(@main App/WindowGroup)、`RootView.swift`(TabView:问答/录音库/设置;后两者占位)、`ChatView.swift`(ChatViewModel 接真实管线:IndexPipeline.search+rerank → Synthesizer,答案带可点来源含 👤说话人)。
- **打包**:`scripts/bundle-app.sh [debug|release]` → `build/Resound.app`(gitignored):组装 Contents/{MacOS/Resound,Resources/资源bundle,Info.plist} + ad-hoc 签名。**坑**:资源 bundle 放 Contents/Resources(非 MacOS)、签名**去掉 --deep**(纯数据 bundle 不可 --deep 签),否则 codesign 报 "bundle format unrecognized"。Info.plist 含 NSMicrophoneUsageDescription / NSAppleEventsUsageDescription。
- **配置发现**:Config.loadDotEnv 加 `RESOUND_ENV` 环境变量 + `~/Library/Application Support/Resound/.env`(.app 启动 cwd=/ 找不到仓库 .env)。**用户需把 .env 复制到 App Support**。
- 验证:swift build 全过、bundle-app.sh 产出的 .app `codesign --verify` 通过。**GUI 渲染/Chat 实际问答待用户运行(我看不到渲染)**。
- 待:Chat 实测;录音库页(列表+带说话人转录+播放跳转);设置页(可视化 vault/密钥/说话人);把 record-meeting/watch-meet 接进 UI(菜单栏 + Meet 弹窗);说话人命名 UI。

### App 阶段3-5：录音库页(2026-06-22，编译+打包通过，用户迭代中)

- `VaultBrowser.swift`(ResoundCore 公开):`RecordingSummary` / `listRecordings(vault)` / `loadTranscript` / `renameRecording`(改 recording.yaml title 行) / `deleteRecording`(删目录) / `SpeakerSeg`+`loadDiarization` / `analyzeSpeakers`(冷启动 onlineCluster→匿名「说话人N」→按段标注→缓存 vault `diarization.json`)。
- Index 加 `chunkPersons(recordingId)`(段级 person)、`deleteRecording(id)`。
- `LibraryView.swift`:左录音列表 + 右详情(播放条 + 转录)。AVAudioPlayer 播 audio.m4a。
  - 用户反馈 4 项已做:① 整卡可点(contentShape+onTapGesture,非只文本) ② 右键重命名/删除(alert 确认,删连索引) ③ hover 变手型(`hoverCursor()`=onHover+NSCursor.pointingHand,Theme.swift) ④ 可拖拽进度条(Slider+scrubbing 标志防 timer 抢)+ 转录标 👤说话人(来源:diarization.json>index person;无则「识别说话人」按钮触发 analyzeSpeakers)。
- 说话人来源优先级:diarization.json(缓存) → index chunk person → 「识别说话人」现算。匿名「说话人N」待命名 UI 改真名+存声纹。

### App 阶段3-4：样式重构 v2(2026-06-22，用户认可方向)

- **方向**(ui-ux-pro-max skill 印证):磨砂玻璃 + 冷蓝点缀(品牌色=waveform蓝+recording红)+ 通透冷调近白底。玻璃拟态要诀:磨砂材质需"可模糊的底"才不发灰 → **背景加极淡蓝色辉光(呼应图标涟漪)治"太闷"**。
- `Theme.swift`:`accent`冷蓝/`accentGradient`、`AppBackground`(渐变+双辐射辉光,双模式)、`SoftCard`(.ultraThinMaterial+细边+柔光)、`WaveMark`(波形标识)、`hoverCursor()`。
- 自定义**顶部分段切换器**(磨砂胶囊+matchedGeometry 滑动白药丸)替代系统 TabView tab(用户嫌默认 tab 没设计感)。标签英文:**Ask Resound / Library / Settings**。
- ChatView:用户气泡蓝渐变+白字+柔光、发送按钮蓝、**输入框实心白底**(.textBackgroundColor,用户嫌磨砂太透)、助手卡片磨砂+波形头像、来源带👤。
- 双模式:靠系统语义色(.textBackgroundColor/.controlBackgroundColor)+材质自动适配。
- **坑**:`open build/Resound.app` 若旧实例在跑只切前台不重启 → 改样式看不到,需 `killall Resound` 再 open。

### App 阶段3-3：闭环 — 录完自动索引(2026-06-22)

- IndexPipeline 抽出 `indexOneRecording`(build 与单条共用),新增公开 `indexRecording(recDir:indexPath:)` 只索引一条(chunk→说话人标注→上下文→embed→入库,幂等)。
- RecordingController.stopAndIngest:ingest 后调 `indexRecording(out.recordingDir)` → 录完即可在问答搜到、带 👤(若已 enroll)。不重嵌全部录音。
- 验证:`resound index`(走重构后的 indexOneRecording)对 vault 2 条录音(含用户 App 实录的会议)正常入库 26 chunks。**用户实测:问答/Meet弹窗/录音全通过。**
- 注:用户那条测试录音是在加自动索引前录的,未自动进索引;新版起自动。large-v3 首次 ~13min 编译仍未预热。

### App 阶段3-2：Meet 检测→弹窗→录音 旗舰功能(2026-06-22，编译+打包通过)

- `MeetingRecorder` 重构出 `startCapture()`/`finishCapture()`(GUI 用开始/停止分离,`record(maxSeconds:)` CLI 便利方法基于其上)。
- `RecordingController`(@MainActor ObservableObject):App 启动后台 `MeetWatcher.watch` 监听 → 进会议置 `.meetingDetected` → RootView `.alert` 弹"开始录音?" → `startRecording()`(startCapture)→ 横幅"录音中[停止并转录]" → `stopAndIngest()`(finishCapture → IngestPipeline.ingest 入 vault)。
- RootView 加录音横幅(红/处理中)+ Meet `.alert` 弹窗 + toast;ResoundApp `@StateObject` 控制器 + onAppear startWatching。
- Config 加 `vaultPath`(VAULT_PATH);App 录音入库需要 → 用户须在 .env 配 VAULT_PATH。
- 验证:swift build 全过、bundle-app.sh 产 .app 签名校验通过。**GUI 运行/权限流/Meet 实际弹窗待用户测**。
- 已知:转录 large-v3 ~1.7x 实时 + 首次 Metal 编译 ~13min(App 需预热,暂未做);录完需手动 `resound index` 重建索引才进检索(后续自动化)。

### App 阶段2：Meet 检测器(2026-06-22，代码完成)

- `MeetWatcher.swift`:`chromeMeetingURL()` 用 NSAppleScript 轮询 Chrome 标签(先判 `is running` 不启动 Chrome),正则 `meet\.google\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}` 匹配会议室(排除落地页);`micInUse()` 用 CoreAudio 查默认输入设备 `kAudioDevicePropertyDeviceIsRunningSomewhere`;`watch()` 状态机进/离会议触发 `started/ended`(requireMic 默认 true=需会议室URL+麦克风占用)。
- CLI `watch-meet [--interval 4] [--no-require-mic]`:命中打印(App 里改弹窗)。无权限/无 Chrome → 优雅返回 nil 当无会议。
- 验证:编译过;无 Meet 时跑 7s 无误报、无崩溃、干净停。**检测真实 Meet 待用户授权「控制 Google Chrome」(首次弹 TCC)+ 开个会测**。
- 录音器与检测器独立;App 阶段3 由 UI 把"检测→弹窗→录音"串起来。

### App 阶段1：会议录音器(2026-06-22，代码完成待实测)

- **三边界**：App(本仓库，纯实现) / Vault(用户自配的数据 repo，事实源) / Index(本地 SQLite，派生物可重建)。不变量：删 Index 能从 Vault 完整重建。
- **Vault 可配置**：App 不写死数据 repo，用户在设置里指定；App 操作本地工作副本，git 当同步层。音频走 Git LFS。
- 完整契约见 [data-contract.md](data-contract.md)。源 vs 派生分四档：纯事实 / 昂贵可修正(转录、diarization) / 免费可重算(embedding、FTS) / LLM 派生(必须缓存)。
- repos：App=`Wynne-cwb/resound`(公开)，Vault=用户自配的私有数据 repo(起始含 resound.yaml/people.yaml/glossary.txt/.gitattributes)。

## 核心原则

- **质量 > 速度**(用户定)：个人自用，凡"快 vs 准"默认选准，宁慢宁多花点 API 钱也要准。

## 模型选型(已定 + 实测依据)

| 用途 | 选定 | 依据 |
|---|---|---|
| 转录 ASR | **WhisperKit large-v3** | 比 small 强(Resound/scope/术语都对)；small 转录糙但检索召回≈持平(6x快)。turbo 本机编译死锁不可用；降 fallback 不提速(瓶颈在解码本身)。**默认 large-v3 + 转录后台化**，`--model small` 留快速通道。 |
| 文本 embedding | **aihubmix `qwen3-embedding-8b`**(4096维,cosine,query 侧加 instruction) | 中文强；质量优先顶格选 8B。OpenAI 兼容，base_url `https://aihubmix.com/v1`。专用 key 仅授权这一模型。 |
| rerank | **DeepSeek `deepseek-v4-flash`** | A/B：flash≈pro(3查询 top 高度一致)，flash ~3x 快(5s vs 15s)→ 默认 flash。 |
| contextual 增强 | **`deepseek-v4-flash`** | A/B：flash 41s vs pro 66s，质量打平→默认 flash。 |
| 最终综合(ask) | **`deepseek-v4-pro`** | 综合重推理、每问一调量小，用 pro。pro/flash A/B 待做。 |

- DeepSeek base_url `https://api.deepseek.com/v1`；v4-pro 是推理模型(返回 content+reasoning_content，max_tokens 给足)。模型配置在 `.env`：EMBEDDING_MODEL/RERANK_MODEL/CONTEXT_MODEL/ANSWER_MODEL。

## 检索链路(已完成)

```
transcribe → 繁简归一(ZhConverter) → glossary 别名纠正 → 切块(Chunker) → contextual 增强(ContextualEnricher, enrichment_cache 按 hash 缓存) → embed(8B) → SQLite[FTS5 trigram + sqlite-vec 4096, L2归一化≈cosine] → RRF 融合 → LLM rerank → Synthesizer 带引用作答
```
- **sqlite-vec**：amalgamation 编进 CSQLiteVec C target(`-DSQLITE_CORE` 静态链系统 libsqlite3，绕开扩展加载限制)。`resound doctor` 自检。
- **FTS5 trigram** tokenizer：中文子串匹配。
- **glossary**：`vault/glossary.txt`(规范词=变体)，偏置(promptTokens)+确定性别名纠正，改写 transcript.json。
- **繁→简**：ZhConverter 用 OpenCC TSCharacters 表(打包资源)，字符级；`resound normalize` 可对已有转录重做。
- 真实会议(21.6min/539段→25chunk)实测：检索命中相关、ask 输出结构化带引用答案。

## 关键踩坑

- **WhisperKit ANE**：默认 ANE 计算单元加载 small/large-v3 首次**卡死**(进程睡眠、CPU 极低)→ 改默认 `.cpuAndGPU` 绕过。tiny 中文不可用(误判语言+翻译成英文)。中文词级时间戳是短语级非逐字。
- **large-v3 首次 Metal 编译 ~13min**(一次性，之后缓存)→ app 必须首启预热。
- **转录速度 ~1.7x 实时**(large-v3 质量模式，多人会议触发大量温度回退)→ 转录必须后台任务。
- **AudioConverter 撞名**：FluidAudio 模块里有同名 `AudioConverter` + 命名空间类型 `FluidAudio`，故 `FluidAudio.AudioConverter` 解析失败。把自有的改名 **M4AExporter**，diarizer 里用 FluidAudio 的 `AudioConverter`(不加前缀)。
- 真实会议转录质量：清晰单人段好；会前闲聊/抢话/远场碎成乱码；繁简混输(已归一)。

## 说话人识别 — 决定性结论(2026-06-18 Python 快验)：弃聚类，走「分割+注册匹配」

**实测翻盘**：sherpa-onnx 盲聚类同样失败，但**声纹注册匹配大获成功**。两段 ground truth(GGbond 2人 / OS 6人)：

| 方法 | GGbond(2人) | OS(6人) | 速度 |
|---|---|---|---|
| **盲聚类**(seg + FastClustering，强制 num_clusters=N) | 55% **=基线**(两簇都随机混) | 38.5%(基线29%) | CAM++ RTF0.22 / ERes RTF1.02 |
| **注册匹配** CAM++(每人挑最长3条发言注册 + 最近邻) | **89.4%** | **92.3%** | 14-16s |
| **注册匹配** ERes2NetV2 | 87.8% | 93.4% | 73-84s(慢5x) |

- **根因诊断**：`num_clusters=2` 强制分簇后，两簇仍是 Wynne/GGbond 随机混合 → 不是声纹不行，是**聚类那一步**在真实会议(重叠/短附和/远场单麦)上分不开。**而参考声纹两两 cosine 仅 0.24~0.66(CAM++)→ embedding 区分力很强**。换言之 FluidAudio/sherpa 都栽在同一步：聚类。
- **决定 1：架构弃用盲聚类 diarization，改「分割定边界 + 逐段声纹注册匹配」**。这正好是产品要的「标几次变准」：用户标几条 → 存参考声纹 → 其余段最近邻匹配 → 填 person_id；无匹配(低于阈值)进 unknown 待标。
- **决定 2：声纹模型选 CAM++ `3dspeaker_speech_campplus_sv_zh_en_16k-common_advanced`(28MB)**。准确率与 ERes2NetV2(71MB)打平但快 5x、人间区分更干净(ERes 的 GGbond↔Carlos 高达 0.83，余量小)；中英夹杂专训，正合我们语料。质量>速度在此不冲突——快的反而更准更稳。
- **决定 3：声纹窗口必须 ≥~4s，不能用原始 ASR 碎片**(2026-06-18 实测修正)。用 vault 真实 ASR 边界(539 段，均 2.4s)跑注册匹配只有 **53.5%**(vs GT 纯轮次长窗口 92%)——碎片太短、跨说话人，声纹被污染。**把相邻 ASR 段(gap<1s)贪婪合并成 ≥4s 窗口 → 回到 85.3%**(≥6s 84.7%、≥8s 83.8%，4s 是甜点)。85% vs 92% 的剩余差距=naive 合并会跨说话人;未来加说话人变化点检测/pyannote-seg 可补回。**工程流程:ASR 段 → 合并 ≥4s 窗口 → 逐窗提声纹 → 匹配 → 把人贴回该窗内所有 ASR 子段**。验证脚本 `asr_enroll_eval.py --merge-to 4`。
- **决定 4：跨录音注册用 sherpa-onnx `SpeakerEmbeddingManager`**(add 按名注册/同名自动平均、search cosine 检索)或导裸 embedding 自建 sqlite-vec 声纹库(与现有 vec 设施一致)。
- **误差集中**：短附和("嗯/哦"<1s，GGbond→Wynne 11条)、相似嗓音对(GGbond↔Carlos)。对策：太短的段不强判、可并入相邻同人段；可调匹配阈值，低置信进 unknown。
- **环境**：`experiments/diar-py/`(gitignored venv)，sherpa-onnx 1.13.3 pip 装；模型在 `experiments/diar-py/models/`；脚本 `eval.py`(盲聚类) / `enroll_eval.py`(GT边界注册) / `asr_enroll_eval.py`(ASR边界+合并)。音频用 macOS `afconvert` 转 16k 单声道(无 ffmpeg)。release tag 拼写是 `speaker-recongition-models`(打错的)。

### 工程参数速查(2026-06-18 业界最佳实践调研，落 Swift 时照此)

业界先例:`whisper-diarization`(MahmoudAshraf97)正是"Whisper 段→逐段提声纹→打标",路线是正路。参数:

| 项 | 推荐值 | 依据 |
|---|---|---|
| 声纹窗口 | **合并相邻 ASR 段(gap<1s)到 ≥4s** | 我们实测:碎片53%→合并85% |
| cosine 绝对拒识门 τ_abs | 起步 **0.35**，标注集扫 0.30–0.45 | EER 阈值经验区间 0.2–0.5，须自标定(我们参考间 cosine 0.24–0.66) |
| 相对 margin 门 (s1−s2) | **0.06–0.10**，小于判模糊→unknown | 治相似嗓音对(GGbond↔Carlos) |
| 可信段下限 | **1.5s**(独立打标 + 可更新质心) | <2s SV 显著退化 |
| 弱段 0.5–1.5s | 降权、**不更新质心** | x-vector 短时退化陡 |
| 过短段 <0.5s | 不独立判，前后同人→继承标签；异人→时间加权+邻段多数票 | VBx 风格"剔除-重插入" |
| 注册量 | 每人 3–5 条、单条尽量 ≥3s、累计 ≥10–15s | 多会话 centroid 标配 |
| 聚合 | **L2归一后求均值(centroid)**；难例可试 keep-all + max | GE2E centroid |
| 增量更新 | 在线均值 μ_new=(n·μ_old+e_new)/(n+1) 再 L2 归一 | 不必存全部 embedding |
| 合并守门 | cosine(e_new,μ_old)≥0.45 才并入；<τ_abs 拒并并提示重注册 | 防坏样本污染质心 |
| score norm | 暂用"减去对其余参考均值"的简化 S-Norm；正式 AS-Norm(top-300 cohort)后置 | 小规模不值得 full AS-Norm |
| 段内跨人护栏 | 长段(>8s/跨明显停顿)切 1.5–2s 子窗，子窗标签不一致则标"可能跨人"降信度/拆段 | 零成本 |
| 评测 | 主:段/词级 identification accuracy + 混淆矩阵；补 WDER、按段时长分桶 | DER/JER 是 diarization 指标，confusion 子项最该盯 |

### ✅ Swift 集成完成并验证(2026-06-18 夜)

sherpa-onnx 声纹 C API 已桥进 Swift,`resound speaker-eval` 复现 Python 结论。

- **库构建**:为 macOS arm64 构建 sherpa-onnx **纯静态** C API 库(裁掉 TTS、仅 arm64、deploy 14.0、`BUILD_SHARED_LIBS=OFF`)→ libtool 合并成 `libsherpa-onnx.a`(14MB) + 独立 `libonnxruntime.a`(62MB，cmake 自动下 csukuangfj/onnxruntime-libs 预编译静态库 v1.24.4)。脚本 `scripts/build-sherpa-onnx.sh` 可重建;产物 vendor 到 `Vendor/sherpa-onnx/`(lib gitignored,header 留作 API 契约)。**选静态:免 rpath/dylib 加载/code-signing,单可执行自包含,与 CSQLiteVec 风格一致**。
- **桥接**:`Sources/CSherpaOnnx` C target(modulemap `header "shim.h"`,shim.h `#include "sherpa-onnx/c-api/c-api.h"`)。**坑:`-I` cSettings 不传播到 Swift importer 触发的 clang module 编译** → 用**相对符号链接** `Sources/CSherpaOnnx/include/sherpa-onnx → ../../../Vendor/sherpa-onnx/include/sherpa-onnx` 让头文件在 target 自己的 include/ 下可见(SPM 只可靠搜 target 自身 include)。
- **链接 flag**:`-lsherpa-onnx -lonnxruntime` + `.linkedLibrary("c++")` + `.linkedFramework("Foundation")`(onnxruntime 引用了 CF/NSLog 符号,**必须 Foundation**;不需要 Accelerate)。
- **Swift 封装**:`SherpaSpeaker.swift` 的 `SpeakerEmbedder`(config 4 扁平字段 model/num_threads/debug/provider;`embed([Float])` 提 L2 归一声纹,内存契约 defer 释放)。`SpeakerID.swift`:`mergeASRSegments`(合并≥4s)、`SpeakerMatcher`(centroid + 双门拒识 + 在线均值守门更新)、`speakerIDEval`。音频复用 FluidAudio `AudioConverter().resampleAudioFile`→[Float]@16k。
- **验证**:`resound speaker-eval` OS 6人会议 **82.5%**(th=0.3→84.4%、0.4→85%、0.5→87.6%、0.6→94.6%),复现 Python merge-to-4 的 85.3%。我写的 Swift 源码**零改动**编译通过。CAM++ dim=192。
- **混淆**:ZiYang 87.5%/Carlos 72.6% 担主量,Carlos↔Sierra 是主混淆;GGbond 50% 是 n=8 噪声非系统失败。

### ✅ 跨录音认人验证(2026-06-18，产品核心承诺「标几次变准」)

在一段会议用 GT 标注建参考声纹 → 到另一段识别同一批人(Wynne/GGbond 两段都出现)。`cross_eval.py`：

| 方向 | 共同人识别准确率 | 备注 |
|---|---|---|
| 注册 GGbond会议 → 测 OS会议 | **88.2%**(15/17) | Wynne 9/10、GGbond 6/7；陌生人(Carlos等)72.8% 被 τ=0.35 拒识为 unknown |
| 注册 OS会议 → 测 GGbond会议 | 74.4%(96/129) | Wynne 90%(64/71)；GGbond 弱(OS里仅7句短附和→参考声纹差) |

- **结论：跨录音识别成立,Wynne 稳定 ~90%**。弱点=用稀疏/短发言注册时参考差——正是「标几次变准」要解的(累积标注→在线均值更新质心变准)。
- **开集拒识**：τ=0.35 漏进 ~27% 陌生人(多因 GGbond↔Carlos 相似 0.66)。对策:加相对 margin 门(s1−s2)、或注册质量变好后提高 τ。SpeakerMatcher 已实现双门,默认 margin=0 待调。
- 验证脚本均在 `experiments/diar-py/`：eval.py(盲聚类)/enroll_eval.py(GT边界)/asr_enroll_eval.py(ASR边界合并)/cross_eval.py(跨录音)。

### ✅ 冷启动自动分堆验证(2026-06-22，解"不能一开始就标所有人")

问题：实际使用时没法预先给每人注册。解法=渐进式(每人首次出现标一次，非预先标全部) + 冷启动靠自动分堆。
测了**在线增量聚类(leader-follower)**：按时间逐窗，和已见"堆"比 cosine，像就归入更新质心、不像开新堆——用强两两比对(非失败的全局 FastClustering)。`online_eval.py`，OS 6人会议(236窗)：

| 阈值 | 分出堆数 | 纯度 |
|---|---|---|
| 0.4 | 15 | 90.7% |
| 0.5 | 37 | 91.9% |
| 0.6 | 83 | 95.3% |

- **纯度高(90-95%)=几乎不把不同人混进一堆**(安全错误)；但**过分裂**(6人→15~83堆，同一人拆多堆)。
- 错误方向是"安全的":不会犯"两人当一人"(不可补救)，只犯"一人拆多堆"(可补救)。
- **冷启动 UX 决定**：①在线分堆(不混人)→②把最大几堆给用户命名→③剩余小堆用 enrollment matcher 自动归并到已命名的人，只有真新声音再问。→ 不需预先标全部，也不会被错分坑。
- 待办：过分裂的归并步(命名后自动吸收 / 合并近质心)；阈值调参(0.4~0.5 堆数较少)。

**冷启动闭环数字(coldstart_eval.py / Swift coldStartEval，OS 6人会议)**：命名最大 K 堆→其余按质心归并到已命名人(absorb-th)→算最终。

| 命名次数 K | 覆盖率 | 整体准确率 | 已识部分准确率 | 认出人数 |
|---|---|---|---|---|
| 1 | 43% | 42% | 97% | 1 |
| 3 | ~83% | 72% | 86% | 3 |
| **6** | **~92%** | **83%** | **~90%** | **6(全)** |
| 10+ | ~93% | ~84% | ~90% | 6 饱和 |

- **结论:第一条录音点 ~6 次名(≈一人一次)→ 覆盖 92%、命名部分 ~90% 准**。虽自动分 38 堆,但按时长命名,前 6 大堆即含全部 6 人,余 32 小堆自动归并,无需逐堆命名。"命名了就准、不确定留 unknown 问用户"。后续录音这些人已注册→近零点击。
- **Swift 已复现**(K=6:覆盖93%/整体83.3%/认出6人,≈Python)。

### ✅ 冷启动引擎 Swift 化(2026-06-22)
- `SpeakerID.swift` 加 `onlineCluster`(leader-follower)、`clusterRecording`(录音→合窗→提声纹→分堆,按时长排序)、`coldStartEval`(命名K vs 准确率闭环评测)。
- CLI `speaker-cluster <audio> <asr> --model ...`:列出匿名说话人堆(含样例试听时间戳供命名);带 `--ground-truth` 跑闭环评测。
- 至此 Swift 引擎件齐全:提声纹/合窗/匹配双门/JSON声纹库/注册/识别/在线分堆/冷启动评测。**缺的只是交互命名 UX + 接入 ingest 持久化 person_id**(有设计岔路待用户)。

### ✅ 接入检索索引(2026-06-22)：search/ask 显示说话人

把验证好的说话人识别接进 RAG 检索,enroll→打标→落库→检索展示端到端打通。

- **架构(按用户决策)**:标注=源(应落 vault,待做)；**声纹向量=派生→存 index** 的 `speaker_refs(name, count, vec)` 表。chunks 表 `person_id` 列早已预留。
- **打标与嵌入解耦**:新 `speaker-label --vault --index` 用声纹库给已有索引**就地 UPDATE person_id,不重跑 embedding**(注册新人后重打标很便宜)。`index` build 时若配 SPEAKER_MODEL + 有声纹库也会自动标注。
- **person 粒度**:chunk 的 person_id = 该 chunk 时间区间内**重叠时长占多数**的说话人(`personFor`);unknown/无匹配则 nil。代价:少量发言者(如 Sara)会被同 chunk 的主导者并掉——chunk 比说话人轮次粗。
- **新增**:Config.speakerModel(env SPEAKER_MODEL);Index speaker_refs CRUD + person_id 进检索 SQL + SearchHit.personId;SpeakerID recognizeSpans/recognizeSpansFromFile/personFor/enrollToIndex;IndexPipeline labelExisting + build 内标注;CLI speaker-enroll --index / speaker-label / search·ask 显示 👤。
- **验证**:OS会议(真实索引副本)enroll 6人→speaker-label→**25/25 chunk 落 person_id**、person 分布 ZiYang11/Carlos9/GGbond2/Sierra2/Wynne1、`search` 输出每条带 👤人名且语义一致。swift 源码**零改动首编过**。
- **待**:标注写 vault(labels.json)闭合"index 可重建"不变量;冷启动命名→归并交互闭环;τ 调参;SPEAKER_MODEL 入 .env。

## 说话人识别(diarization) — 早期：FluidAudio 阶段(已被上面取代)

- **FluidAudio 不达标**(ground truth 钉死，eval 对齐已验证)：DiarizerManager 2人会议 99%归一簇/55.8%；Offline VBx Bus error 崩；Sortformer 57.4%≈基线且慢。根因：纯聚类无 EEND，分不开相似嗓音/重叠。
- **eval 工具**：`diarize-eval <audio> <transcript>` 解析 `HH:MM:SS 说话人` 算发言级准确率+簇→人映射。`DiarBackend` 抽象(manager/sortformer)，换库可秒级验。
- **Kaldi 评估(2026-06-18 agent 调研)**：3/10 不推荐——无开箱中文模型(CN-Celeb x-vector EER 14.24%)、聚类不处理重叠、macOS/Swift 集成 High(官方对嵌入消极)、无 ANE。**其现代后代是出路**。
- **当前最强线索**：**sherpa-onnx**(next-gen Kaldi，官方 Swift/C API + speaker-identification API)+ **3D-Speaker ERes2Net/CAM++**(CN-Celeb EER 6.11%) + **pyannote segmentation-3.0**(powerset 抗重叠，中文 AISHELL/AliMeeting 训练)。混合(聚类+EEND)是 SOTA。
- **待**：实现 Top 方案 + diarize-eval 实测定夺。

### 说话人识别方案调研结论(2026-06-18)

workflow(7方案) + Kaldi agent 调研排序(契合分)：

| 排名 | 方案 | 中文 | 跨录音声纹注册 | Swift/Mac 集成 | 速度(26min/M3) | 分 |
|---|---|---|---|---|---|---|
| 1 | **sherpa-onnx + 3D-Speaker zh-cn** | 声纹 CN-Celeb EER 6.1-6.8%；分割训练含 AISHELL/AliMeeting | **强(内置 EmbeddingManager 注册+检索)** | medium(自 build dylib+C 桥) | ~5min(CPU RTF≈0.2) | 7 |
| 2 | FunASR/3D-Speaker/CAM++ | **最强(AISHELL-4 DER 10.30% 胜 pyannote)** | 支持但要自拼 | high(无 Swift 封装) | 几分钟 | 7 |
| 3 | WhisperX→只取 pyannote 分割 | pyannote 系 | 导 embedding 自匹配 | high(Python sidecar) | 仅分割可几分钟 | 6 |
| 4 | pyannote.audio 3.1 | 最透明中文 benchmark(AISHELL-4 12.2/AliMeeting 24.4) | 导 embedding 干净 | high(无 Swift，CoreML 移植即已否的 FluidAudio) | M3 慢 10min+，MPS 不稳 | 5 |
| 5 | FluidAudio LS-EEND | 弱(训练全英文/电话域) | 不出 embedding | low(同库) | 最快 1-2min | 5 |
| 6 | NVIDIA NeMo(Sortformer) | 分割最强(SF v2 Mandarin DER 9.2%)但 TitaNet 声纹英文 | 不出 embedding | high(CUDA-first，M3 不可行) | M3 不可行 | 4 |
| 7 | 云 API | 中文 STT 有但无重叠 DER 公开数 | 多数不提供注册/embedding | medium(REST) | 数十秒-2min | 4 |

**决定：走首选 sherpa-onnx + 3D-Speaker zh-cn**。
- 价值点：中文声纹 + **内置跨录音注册**(EmbeddingManager Add 按名注册/同名自动平均/Search cosine 检索)，正合"标几次变准"；本地离线；C API 可桥 Swift(官方 ios-swiftui 示例范式)。
- **核心风险**：分割模型与 FluidAudio 同源(pyannote ONNX)，issue #1708 报告"全归一簇"=我们 99% 归一簇同病。**换框架不自动治病**，解药是 sherpa-onnx 暴露 `num-clusters/cluster-threshold` 可调，已知人数强制 `num-clusters=N`。
- **铁律：上 Swift 前先用 Python API 在中文会议样本固定人数验证能否分开**，再投集成。
- Kaldi 3/10(老一代研究工具、聚类不处理重叠、集成 High、无 ANE)；其现代后代就是 sherpa-onnx，方向正确。
- 声纹模型选 CAM++(性价比) / ERes2NetV2(最佳 6.14%) / `campplus_sv_zh_en_advanced`(中英夹杂)。

## 待办对比/实验

- synthesis(ask) 的 pro vs flash A/B 还没做。
- diarization 选型实测(workflow 结果回来后)。

## 时间感知检索 + AI Summary（2026-06-22 决策）

**背景**：检索链路里录音时间是"死数据"——`recordings.recorded_at` 已入库但 chunk 表无时间列、检索 SQL 不按时间过滤、问答引用不带日期，LLM 不知道某条是哪天说的。"汇总昨天的 1-on-1" 这类查询本质是 **recording 级时间筛选**，不是 chunk 级语义检索。

**决策**：
- **时间索引**：`chunks` 加 `recording_date`（本地 `yyyy-MM-dd`，denormalized 便于单表 WHERE）；`recordings` 加 `summary` 列。旧库 `ALTER TABLE ADD COLUMN` 迁移（pragma 检测列是否存在）。
- **时间检索**：`vectorSearch/ftsSearch/search()` 加 `dateRange` 过滤；`SearchHit` 带 `recordingDate`；`Synthesizer` 引用格式带日期，LLM 看得到时间。vec0 KNN 不支持前置过滤 → 有日期范围时把内部 k 放大（个人 wiki 规模可接受）。
- **查询规划（LLM 抽取，非规则）**：问答前一步 `QueryPlanner` 让 LLM（传入今天日期+星期）从问题抽出 dateFrom/dateTo + 判定 mode=qa/digest，解析 JSON，失败回退普通问答。能处理"上周三/这个月/五月初"等任意表达。
- **AI Summary**：转写后生成；**模板列表**（不同场景不同 prompt：1-on-1/团队会/头脑风暴/通用），JSON 存 `~/Library/Application Support/Resound/summary-templates.json`，占位符 `{date}{weekday}{title}{speakers}{transcript}`，传入录音时间作锚点。写 `summary.md`（事实源在 vault）+ 入 `recordings.summary`（可检索）。"汇总昨天"走 summary 合并而非碎片。
- **依据**：summary 与时间检索咬合——digest 模式直接取范围内录音的 summary，又快又准。模板列表满足"不同场景不同摘要重点"。
- **顺序**：先做后端链路（Core + CLI + index），UI 展示等新设计回来再接。

## UI 微调：选中遮挡 / 进度条拖窗 / 文本可选中（2026-06-22）

- **Markdown 渲染换库**：自制解析器搞不定嵌套列表层级/表格 → 改用 `gonzalezreal/swift-markdown-ui`（MarkdownUI），以 `.gitHub` 主题为底叠 Resound 调色板。`Package.swift` 加依赖 + ResoundApp 加 product。
- **主题色**：浅色 accent `#bd6a2e`（赤陶橙，accentSoft α0.10）、深色 `#e3a35f`（暖金，α0.18）。
- **侧栏折叠按钮**：从头部移出，改圆形浮在侧栏右边框上——`.overlay(alignment:.topLeading)` 加 `offset(x: 侧栏宽-半径, y: 21)`，圆心 x 落边框、y 与 Logo 中心齐平（14 sidebar pad + 4 header pad + 15 半图标 = 33；按钮半高 12 → y=21）。
- **录音行操作图标遮挡**：原 `if on || hover` 导致选中态 pencil/trash 常驻盖住标题尾巴 → 改 `if hover` 仅悬停出现。
- **拖进度条带动整窗**：根因 `window.isMovableByWindowBackground=true`，自绘 Scrubber 的 mouseDown 被 AppKit 当成拖窗。**对策**：`WindowDragBlocker`（NSViewRepresentable，内部 NSView `override mouseDownCanMoveWindow { false }`）`.background()` 垫在 Scrubber 下——它是该处最深的 hit NSView，AppKit 据此放弃拖窗，而 SwiftUI 的 DragGesture 仍由 hosting view 处理不受影响。比全局关 movableByWindowBackground 更稳（不牺牲其它区域拖窗）。
- **文本可选中**：摘要正文早已 `.textSelection`，但标题/日期/「会议摘要」标题是裸 `Text` 不可选 → 各自加 `.textSelection(.enabled)`，与摘要一致可复制。

## 全局按钮命中区：`.plainHit`（2026-06-22）

- **现象**：`.buttonStyle(.plain)` 的 Tab/按钮，若 label 背景透明（如未选中的「会议摘要/逐句转录」背景 `.clear`），macOS 上只有不透明文字/图标可点，padding 空白点不动。
- **根因**：SwiftUI 在 macOS 下 plain button 的命中区取 label 的不透明内容，透明区不计入。
- **统一对策**：自定义 `PlainHitButtonStyle`（`extension ButtonStyle ... static var plainHit`），`makeBody` 把 `configuration.label` 加 `.contentShape(Rectangle())` + 按下变暗 0.55。全 App 41 处 `.buttonStyle(.plain)` 一次性 sed 换 `.plainHit`。比逐处补 `contentShape` 更彻底，新按钮统一用它。

## Ask 聊天历史 + 多轮上下文（2026-06-22）

- **现状确认**：此前 Ask 每次提问完全独立——`answer()`→`QueryPlanner.plan(question)`/`Synthesizer.answer(query:hits:)` 都只看当前一轮，不带历史；且 ChatVM 是 ChatView 内 `@StateObject`，切页/重启即丢。追问「他还说了啥」无法解析指代。
- **持久化**：新增 `ChatStore`，对话存 `~/Library/Application Support/Resound/conversations.json`（本地 App 状态，**不进 vault**——vault 数据契约只收音频/转录/标注/人物/笔记，聊天记录是便利日志、非事实源，且非可重建派生物，故独立放 App Support）。模型 `Conversation{id,title,createdAt,updatedAt,messages:[StoredMsg]}`，StoredMsg 连引用/来源一并存，重开可点。
- **ChatVM 升 App 级**：移到 `ResoundApp` 的 `@StateObject` + environmentObject，切页不丢；新增 conversations/currentId + newChat/open/delete/saveCurrent。每轮提问前存一份（留痕），回答 finalize 后再存一份。title 取首条用户问题截断 30 字。
- **多轮上下文**：Core 加 `ChatTurn` + `renderHistory`（助手回答截 600 字控 token）。`plan/answer/Synthesizer.answer/digestAnswer` 均加 `history: [ChatTurn] = []`（默认空 → CLI `ask` 不受影响）。规划器用历史补全 query 指代（提升追问检索召回），综合器用历史让答案接上文。ChatVM 取最近 8 条已完成消息为历史。
- **UI**：Ask 页改双列（仿 Library）：左 240pt 对话列表（新对话按钮/选中高亮/hover 删除/相对时间），右聊天区。

## 转录更正同步进检索（2026-06-22）

- **现象/疑问**：用户在 Library ⌘F 替换错字后，Ask 是否用更正后的数据？
- **查明**：**摘要**替换会写 `Index.setRecordingSummary` → digest/汇总答案用更正后内容 ✅；**转录**替换只写 vault `transcript.json` + 刷新 UI 行，**不动索引** → qa 检索与引用片段仍是旧错字 ❌（chunk 文本与 embedding 都没更新）。
- **对策**：转录 `replaceAll` 后调 `scheduleReindex(rec)` —— 防抖 1.5s（连续多次替换合并一次），到点 `IndexPipeline.indexRecording` 幂等重建该条（重切块→上下文(命中缓存只重算变化块)→重 embed），`reindexing` 标志驱动 findBar「同步检索…」spinner + 完成 toast。这样 Ask 的 qa 检索/引用都用更正文本。
- **取舍**：重建会顺带重跑说话人标注（有声纹库时），比纯改文本重，但只在用户显式改字时触发、单条耗时可接受；防抖避免逐次重嵌入。

## 第二版设计稿还原（2026-06-22）

Claude design 重做了「侧栏折叠按钮 / Library 文件夹 / Ask 历史」三块 + 亮色主题色，按新 `Resound.dc.html` 还原：

- **亮色 accent**：`#bd6a2e` → **`#e85f2c`**（accentSoft α0.10）。深色不变 `#e3a35f`。其余 token 与现状一致。
- **侧栏折叠按钮**：26px 圆形，`top:22 / right:-13`（圆心压在侧栏右边框，比 Logo 中心略低 2px——设计如此）；折叠态导航图标 40×40 r10、icon 17、间距 6。
- **Library 文件夹**：
  - 行内「移动到」浮层：行 hover 出 文件夹/改名/删除 三图标，点文件夹图标弹 186pt 浮层（列全部文件夹+未分类+✓当前+「新建文件夹…」）。`moveMenuFor` 控制；行 zIndex 提升避免被下一行盖住。
  - **拖拽**：行 `.onDrag`(置 `dragRecId`，拖拽中 opacity .4)；每个文件夹组 `.dropDestination(for:String)` 接收 → `move`，`isTargeted` 高亮组头（accentSoft + 虚线 accent）。`dragRecId` 在 move/select 时清，规避取消拖拽残留半透明。
  - 空文件夹占位「该文件夹暂无录音 · 可拖拽录音到此」；文件夹头 hover 用改名/删除图标替换计数。
  - 「新建文件夹…」带 `pendingMoveRecId`：建完把该条移入。
- **Ask 历史**：对话行两行（标题+相对时间 / 首条回答预览 38 字）；hover 出改名/删除；会话**重命名**弹窗 + **删除确认**弹窗（移到 OverlayHost，注入 `ChatVM`）。`Conversation.customTitle` 标记手动改名，`saveCurrent` 不再用首条提问覆盖。列宽 240→236。

## 声纹/分段「散」诊断 + 逐句行合并·标签平滑（2026-06-22）

**用户反馈**：声纹识别仍有较大问题，逐句转录「分段特别散」；问参考 `yeyupiaoling/VoiceprintRecognition-Pytorch` 是否有帮助；并提议音频预处理（降噪/提人声）。

**诊断（根因，反直觉）**：production 录音库展示的说话人分段**根本没跑真 diarization**。`Diarizer.swift` 里的 Sortformer/DiarizerManager 只在 CLI `diarize`/`diarize-eval` 用。实际链路（`IndexPipeline.swift:74`）是「ASR段(~2-4s)→`mergeASRSegments` 贪婪并≥4s窗→逐窗 CAM++ 声纹→注册库双门匹配→`personFor` 按重叠多数」。「散」有两个独立病因：
- **A 显示层**：`transcriptLines` 一条 ASR 段渲染一行、每行都重复贴名字 → 同一人连说几分钟变几十行。
- **B 标签抖**：每个 4s 窗**各自独立**匹配、各自过阈值，相邻同人窗一个匹中真名一个掉 unknown/说话人N → 标签逐窗闪烁；且窗边界由 ASR 停顿决定，可能跨说话人切换。
两者都是**架构问题，不是声纹模型不好**。

**对参考项目的判断**：`VoiceprintRecognition-Pytorch` 是声纹**训练框架**，印证我们已用其一线模型 **CAM++**（换模型无质变），它**没有 diarization**，治不了「散」。可选边际升级：ERes2NetV2/ECAPA-TDNN 的 ONNX（sherpa-onnx 可直接换）。

**对「音频预处理」的判断**：方向对但有坑——**重降噪反而削弱声纹**（抹掉说话人特征），最佳实践是轻降噪 + **VAD 去静音/非人声**。更大的杠杆被浪费：`MeetingRecorder` 录的是 mic(=你)/sys(=对方) **两条独立轨**，`mixTo16k` 却混成单声道——保留双轨 = 「我」零成本精确定位（仅 Meet 录音适用，导入历史文件不适用）。

**本轮决策（用户在 ①②③④ 中只选 ① 最小改）**：纯 App 层修「散」，不动后端识别：
- `LibraryModel.smoothSpeakers`：扫描 runs，把**被前后同一人夹住、且时长 <3s** 的小段并入两侧（反复到稳定，最多 6 趟）。保守——仅两侧确为同一人且与本段不同才改，绝不凭空并不同人。压病因 B 的逐窗抖动。
- `LibraryModel.Block` + `groupBlocks`：连续同一(平滑后)说话人的行合并成块；`buildRoster` 用平滑后标签统计；`replaceAll` 改字后重 `groupBlocks`。
- `LibraryView`：逐句转录改按 `vm.blocks` 渲染，**说话人名每块只贴一次**（`transcriptRow` 保留逐行时间戳/点击跳播/播放高亮/查找滚动）。压病因 A。

**待推进（按性价比，已记 STATE 待办）**：②production 换真 diarization（Sortformer 拿干净轮次→声纹按簇映射真名，治本）；③Meet 双声道分离 + 每窗 silero VAD；④升声纹模型 + 轻降噪（边际）。

## 声纹「完全没识别」根因 = 接线 bug，非模型质量（2026-06-22）

**现象**：用户给 Wynne/GGBond 标注过声纹后，导入一条新的 Wynne+GGBond 1-on-1，**完全没识别出来**（diarization.json 全是「说话人1/2」），由此怀疑声纹准确度差。

**实验（决定性）**：导出 index 的 6 人声纹 → `/tmp/refs.json`，对新录音跑 `resound speaker-recognize ... --tau 0.35`：
```
识别 190 窗：Wynne 120 / GGBond 67 / Sara 2 / unknown 1
```
**声纹本身近乎完美**（τ=0.35 生产阈值下只有 1 窗未过门）。所以不是模型问题，不需要换模型/做预处理——参考的 PyTorch 项目对此无意义。

**根因（接线 bug，两处）**：
1. 首次「识别说话人」按钮 `analyze()` → `analyzeSpeakers`（`VaultBrowser.swift`）是**纯冷启动在线聚类**，`winToSpk = "说话人\(rank+1)"`，**从不加载/查询已注册声纹库**。只有「重新识别」`reidentifySpeakers` 才查库——但那是按**簇质心**匹配（受聚类过分裂/误并影响），不如逐窗直接匹配准。用户点的是前者 → 永远匿名。
2. **导入路径不写 diarization.json**。`indexOneRecording` 用 `recognizeSpansFromFile` 填的是 **index chunk 的 person_id**（仅供 search/ask 引用），而录音库逐句转录 UI 读的是 **diarization.json**（`loadDiarization`）。导入后 UI 看不到任何说话人，逼用户手点「识别」→ 触发上面的纯聚类。

**修复**：
- 新增 `identifySpeakers(rec, model, indexPath, embeddingDim)`（`SpeakerNaming.swift`）：**已注册声纹逐窗直接匹配**（实验同款，最准）→ 命中真名；没匹中的窗（库里没有的人）再 `onlineCluster` 成匿名「说话人N」；写 diarization.json + 同步 index 真名。库为空时自动退化为纯聚类（兼容旧冷启动）。
- `LibraryModel.analyze()` 改调 `identifySpeakers`（首次识别就吃声纹库，toast 报「自动认出 N 人」）。
- `startImport`：indexRecording 后、summarize **前**自动调 `identifySpeakers`（导入即显真名，摘要也带名）。
- 新增 CLI `speaker-identify --vault [--id]`：注册新人后批量重标旧录音。已用它把问题录音就地修成 **Wynne 240 / GGBond 115 / Sara 5 / 说话人1 1**（5 Sara+1 匿名是零星误标，前一轮的逐行平滑会在展示时吸收掉大部分短抖）。

**结论**：先前「准确度差」的判断是误诊——错在没把已注册声纹接到首次识别/导入路径。真 diarization（Sortformer）、双声道、换模型等仍在 STATE 待办，但已非当务之急。

## 转场边界「幽灵说话人」清理：ephemeral-speaker 平滑（2026-06-22）

**现象**：声纹接线修好后，导入 1-on-1（如 04-08 与 GGBond）逐句转录的说话人名册仍混进 Sara(6)、说话人1-4(10) 等幽灵人，给人「识别出很多错误的人」的观感。Wynne/GGBond 本身占 ~98%（307/304）。

**根因**：strays 全是**转场边界的短窗**——`mergeASRSegments` 把 ASR 段贪婪并成 ≥4s 窗，跨 Wynne→GGBond 切换的窗拿到**混合声纹**，要么误配到某个登记人（Sara），要么分数低被聚成匿名「说话人N」。一个坏窗会把落在其中的几条 ASR 段全标错。它们都很短(0.6–6.2s)、夹在两个真实说话人之间。

**为什么旧平滑没治住**：旧规则只处理「被**同一个人**夹住的 <3s 掉点」，而这些 strays 多被**两个不同**的真实说话人夹住（Wynne | stray | GGBond）。

**关键判据**：真实说话人一定在某处**说满过一整段**；边界噪点说话人**只会以零碎短段出现**。→ 定义 established = 该说话人最长单段 ≥ `ephemeralMax`(7s)。

**对策（`LibraryModel.smoothSpeakers`，display-only）**：
- 规则 A（保留）：同一人夹住的 <3s 掉点并入两侧。
- 规则 B（新）：**ephemeral 说话人**（最长段 <7s，含匿名「说话人N」）的短段 → 并入相邻 established 说话人（优先 established 邻居，都满足取较长一侧）；established 说话人永不被吸收。反复扫到稳定。
- **不改 diarization.json/index**，纯展示层；名册/分块用平滑后标签。阈值 7s 可调。

**验证（Python 复刻跑真实数据）**：
- 04-08 1-on-1：`Wynne307/GGBond304/Sara6/说话人1-4(10)` → **Wynne321 / GGBond306**（幽灵全清）。
- 06-18 六人会：`ZiYang246/Carlos144/Sierra88/GGBond28/Sara23/Wynne4 + 5匿名blip` → **ZiYang/Carlos/Sierra/Sara24/GGBond30**（**5 个真人全保留**；仅匿名 blip + Wynne 那 4 段「从未持续」被吸收）。

**取舍**：多人会议里若某人**真的只说过一两句且都 <7s**，会被并入邻居（如本例 Wynne 的 4 段）。对个人 1-on-1/小会场景可接受，且 display-only 可逆、阈值可调。更根治仍是 STATE 待办的②真 diarization / ③双声道。

## 转录后 AI 校对（保持原意纠错）（2026-06-22）

**需求**：用户觉得 ASR 转录错别字仍多，希望转录后结合术语表 + AI 上下文，让 DeepSeek-flash 跑一轮「保持原意」的检验修复。

**核心约束**：转录不是纯文本，是**带时间戳的段(segments)**，逐句 seek / 说话人映射 / 查找都依赖段边界。Whisper 直接给段，没有「分片前的完整文本」中间态（全文=段拼接）。全文重写再回切对齐很脆。

**方案（`TranscriptCorrector`）**：把段以**「带行号的有序列表」整批**送 LLM（模型仍看到上下文），逐行返回 `[行号] 修正文本`，按行号回填——**段边界/时间戳完全不变**。
- 批大小 40 段/次；temperature 0；system 严令只改同音/形近错别字+分词+术语、**禁止**改写/增删/合并拆分/动口语词。
- 术语表(glossary.terms)注入 system，作为规范写法权威。
- **安全闸**：某批返回覆盖 <3/4 → 整批回退原文，宁可不改也不错位。失败批/网络错 → 静默保留原转录，不丢转录。
- 模型 `CORRECT_MODEL`(默认 deepseek-v4-flash)；开关 `TRANSCRIBE_CORRECT`(默认 true)。

**接入**：`IngestPipeline.ingest` 在 繁简归一+别名纠正之后、写盘之前跑（新导入/录音自动校对，且在摘要前→摘要也吃到正确文本）；`correctExisting(id:)` + CLI `transcribe-correct --vault [--id]` 批量修旧录音（改完需 `resound index` 重建检索）。

**实测（04-08 1-on-1，627 段）**：段数 627→627 不变，改 31 段，全是真错：`rvanced→advanced`、`方架→框架`、`数结构→树结构`、`实际势力→实际实例`、`开始病情任务→开始并行任务`、`偷看→Token`、`丢age→丢edge`、`sharp store→shared store`、`很难找权→很难找全`、`取求→需求`，以及术语表生效的 `Reswantz/瑞赛→Resound`、`Dungle→Jungle`（全篇统一）。语义/口语风格保持。已对该条重建索引。

**取舍**：每条多 ~16 次 flash 调用(40段/批)、约 1-2 分钟，放后台 ingest 可接受（质量>速度）。词级 words[] 不随文本改（本就多为空，不影响展示/检索）。

## 摘要两个 bug：全局 loading + 摘要仍含幽灵说话人（2026-06-22）

**Bug 1：点「重新生成」摘要，所有录音都进入 loading。**
根因：`summarizing`/`analyzing` 是 LibraryModel 上的**全局 @Published bool**，详情页 `summaryTab`/roster 直接读它；正在给 A 生成时切到 B，B 的详情也读到 true → 显示「正在生成」。
对策：改为 `summarizingId`/`analyzingId: String?`，计算属性 `summarizing { id != nil && id == selectedId }`（只当前选中那条显示 loading）；`runSummary` 完成后仅当 `selectedId == rec.id` 才更新详情（切走则 summary.md 已落盘，回来重载）；defer 仅在 id 仍等于自己时清空，避免并发互相清。

**Bug 2：04-08 逐句转录已只剩 Wynne/GGBond，但摘要里仍列一堆 speaker。**
根因：上一轮的「幽灵说话人」平滑是 **display-only**（只在 `LibraryModel` 渲染时跑），**没有改 diarization.json**；而 `summarizeRecording` 读 `loadDiarization(recDir)` 取 `meta.speakers` 喂给摘要 LLM → 摘要照列幽灵。Ask 的 chunk person_id 同理仍脏。
对策：**把平滑持久化到源头**。`smoothSpeakerSegs([SpeakerSeg])` 提升到 Core（SpeakerNaming.swift，"?" 视为未知不可成真人/不作目标）；`identifySpeakers` 与 `reidentifySpeakers` 写 diarization.json **前**调用，并据平滑结果同步 index person_id；`LibraryModel.smoothSpeakers` 改为 nil↔"?" 映射后**委托同一 Core 函数**（消除两处算法漂移）。
修复存量：`resound speaker-identify --id 04-08` 重写 diarization.json → **Wynne321/GGBond306**；`resound summarize --rec … --force` 重生成摘要 → 只剩 Wynne/GGBond。

**结论**：平滑从「展示层补丁」升级为「源头事实」，逐句/名册/摘要/检索四处口径一致。阈值仍 7s 可调、diarization.json 可由 speaker-identify 重建（可逆）。

## 踩坑：替换后「同步检索失败: cancelled」（2026-06-22）
连续替换/多次触发时，`scheduleReindex` 用 `reindexTask?.cancel()` 取消上一次防抖重建，被取消的那次在 `indexRecording`（网络 embedding）中抛 `CancellationError`/`URLError.cancelled`，落进 catch → 弹「同步检索失败: cancelled」。其实是被新一次替换取代，非失败。对策：catch 分支单独吞掉 `CancellationError` 与 `URLError.cancelled`，且成功 toast 前加 `guard !Task.isCancelled`。最终那次（不被取消）正常完成，结果最终一致。

## 摘要模板独立 Nav 页 + 模板 AI 协助（第三版设计稿，2026-06-22）

用户把摘要模板从 Settings 提到左侧导航，Claude design 重绘（Resound-handoff.zip → Resound.dc.html），按稿还原：

- **导航/页面**：`AppModel.Page` 加 `templates`；侧栏 `navRow(.templates,"Templates","square.grid.2x2", count)`（展开+折叠共用 navRow）；TopBar 标题补 `Templates`；内容路由加 `TemplatesView`。`ResoundApp.onAppear` 提前 `settings.load()` 让侧栏计数即时正确。
- **TemplatesView（新）**：900 宽居中，2 列卡片网格。每卡=图标+名称+「默认」徽标 + 提示词等宽预览(120 高，底部 LinearGradient 渐隐) + 使用到的占位符 chips + 编辑/设为默认/删除；末尾「新增模板」虚线卡。CRUD 仍复用 `SettingsModel`（与设置页同一份状态）。Settings 里的 `templatesSection` 删除。
- **模板编辑器加「AI 协助」**：编辑器底部加 accentSoft 区块——用途 textarea + 「生成提示词」/「润色当前」+ busy spinner。`SettingsModel.aiAssist(mode)` 用 `cfg.correctModel`(deepseek-v4-flash) 调用新 Core `assistTemplatePrompt(mode,intent,base,chat)`。
- **内置占位符注入（用户强调）**：`assistTemplatePrompt` 的 system 硬性要求「末尾原样包含 会议:{title}({date}) / 参与者:{speakers} / 转录:{transcript}」；**返回后兜底**——若结果不含 `{transcript}` 就自动补一段标准占位符块；模型/网络失败走本地 `templateAssistFallback`（也含占位符）。保证 AI 产出的模板一定能被 `Summarizer` 正确填充。
- **摘要模板选择器**：对齐设计稿，从「模板 · name ▾」改成描边下拉「模板：name ▾」(去掉前置 doc 图标，elev 底+borderStrong 边)。
- **「设为默认」生效**：原 `LibraryModel.currentTemplateId()` 回退用 store.first；改为回退读 `UserDefaults["resound.defaultTemplate"]`（Templates 页设默认写的同一 key），默认模板真正驱动摘要生成。

**取舍**：`SummaryTemplate` 模型未加 `kind`/`isDefault` 字段（默认仍由 UserDefaults 单独存，卡片图标统一用 doc.text），避免改数据格式；AI 协助用 flash 走 .env 的 CHAT_API_KEY/CHAT_BASE_URL（DeepSeek）。

## 摘要失败「请提供原始会议文本」+ 承接语 + 模板丢失（2026-06-22）

**现象 1**：05-13 与 GGBond 的 1-on-1 摘要失败，AI 回「请提供原始会议文本，以便我整理纪要」。
**根因**：存储的 `one-on-one` 模板**丢了 `{transcript}` 占位符**（旧版内置模板，加占位符前就被持久化了），于是转录从未被填进 prompt → AI 反问要原文。
**对策**：① `Summarizer.summarize` 兜底——模板若不含 `{transcript}` 自动追加「转录：\n{transcript}」再填充；② `SummaryTemplateStore.load()` 自愈——缺 `{transcript}` 的模板在内存里补回（任何脏模板都不会再产出无转录的 prompt）。

**现象 2**：另外两条 GGBond 摘要带承接语「好的，这是根据您提供的转录内容整理的会议纪要。」
**对策**：`Summarizer` system prompt 明确「直接输出纪要正文，不要任何开场白/承接语/客套话（如『好的』『以下是』『这是根据您提供的…』），不要复述提示、不要代码块包裹」。

**踩坑（数据丢失）**：第一版自愈把 `save(healed)` **写在了 `load()` 里**。`load()` 调用极频繁，且此时后台还跑着旧的 App 实例同样在读写同一个 templates.json → 并发存盘相互覆盖，把 `team-meeting` 模板冲掉了（4→3）。
**修正**：`load()` 只在内存自愈、**绝不写盘**（文件在用户下次保存模板时自然落正）；并手动把 `team-meeting` 从内置恢复进文件。**教训：纯读取函数不要有写文件副作用**，尤其有多进程/实例并发时。

已对三条 GGBond 录音重生成摘要（均正常、无承接语、含真实内容），05-13 顺带重跑 speaker-identify → 参与者干净（Wynne/GGBond）。

## 摘要模板下拉改自绘（2026-06-22）
原生 SwiftUI `Menu`（即便 `.menuStyle(.borderlessButton)+.menuIndicator(.hidden)`）在 macOS 上渲染不出设计稿那种干净胶囊（系统会加自己的按钮 chrome/箭头）。改为**自绘下拉**：胶囊按钮（模板：name ⌄，elev 底+borderStrong 边）toggle `tplMenuOpen`，`.overlay` 弹自绘列表（210 宽、圆角 11、阴影、行 hover 高亮 + 选中勾）。给摘要头部 HStack 加 `.zIndex(1)` 让下拉浮在摘要卡之上；选项/切录音/切 tab 关闭。关闭沿用现有 move 菜单的「点 toggle/选项即关」模式，不加全局 scrim。

## 摘要模板名显示错 + Library 点开性能优化（2026-06-22）

**现象 1（模板名）**：选「1-on-1」点重新生成，下拉胶囊与 loading 文案却显示「通用」。
**根因**：`LibraryModel.currentTemplateId()` 优先级是 `summaryTemplateId`（已有摘要当初用的模板）> `chosenTemplateId`（用户本次选的）。选录音时会从 index 读出旧摘要的模板填进 `summaryTemplateId`（=通用）；用户改选 1-on-1 只写了 `chosenTemplateId`，于是显示仍取旧值。**生成本身没错**——`chooseTemplate`/`regenerate` 把正确 id 显式传给 `runSummary`，只是 UI 显示滞后到下一轮完成。
**对策**：调换优先级——`chosenTemplateId`（用户最新意图）优先于 `summaryTemplateId`。新选录音时 `chosenTemplateId=nil`，仍正确回退到旧摘要模板名；一旦用户选了就立刻反映。

**现象 2（卡顿）**：点开 Library / 切录音响应慢，录音越多越慢。
**根因**：`refreshDetail()` 在主线程**同步**做全部重活：读 transcript.json/diarization.json + JSON 解码 + 8 趟标签平滑 + 开 SQLite 查模板 id + **`AVAudioPlayer(contentsOf:)`+`prepareToPlay` 解码整段长音频**（28 分钟录音尤甚）。每次选中都把这些堆在主线程 → 卡。
**对策**：
1. **重活全进后台**：`refreshDetail` 立即清状态 + 用 `rec.durationSec` 占位时长，然后 `Task.detached(.userInitiated)` 做文件读/解码/平滑/索引查询，算完 `await MainActor.run` 一次性发布。引入 `detailToken`（每次切录音自增），回主线程前比对，**用户已切走就丢弃过期结果**（防快速切换错配）。
2. **播放器懒加载**：新增 `ensurePlayer()`，按下播放/跳转时才解码音频；`togglePlay/seek/playSpeakerSample` 改用它。时长先用元数据，解码后用真实 `p.duration` 校正。
3. 把 `smoothSpeakers`/`groupBlocks`/`isAnon` 标 `nonisolated`，新增 `nonisolated static makeRoster(from:known:)`，使平滑/分块/名册可在 detached 任务里跑（语言模式 v5，结构体跨 actor 不报 Sendable）。

**另**：用户提出「不要限制用户 prompt，缺 `{transcript}` 就在摘要时兜底补」——核对已满足：`saveTemplate()` 原样存用户 prompt 无校验，`Summarizer.summarize()` 运行时缺占位符自动追加转录块。无需改动。

## 声纹/分段三块后续——性价比评估（2026-06-22，待用户拍板）

之前列的 ②③④ 现在是否还要做，结论：
- **当前已够用**：①行合并+平滑（已持久化进 diarization.json）+ `identifySpeakers` 注册匹配，实测 1-on-1 干净到只剩两人、6 人会真人全保留。日常 1-on-1 / 小会基本不需要再投入。
- **② 真 diarization（Sortformer）**：治本，但工程量最大（要把 `Diarizer.swift` 的 Sortformer 从 CLI 接进 production 流程、再把注册声纹按簇映射真名）。**建议仅当出现「平滑治不好的多人重叠/抢话」误配时再做**；否则边际收益有限。
- **③ Meet 双声道 + 每窗 silero VAD**：性价比最高的一块。麦克风轨=「我」零成本精确，对方轨单独分割能显著减少跨人误配；VAD 去静音也直接提声纹质量。**建议只在 Meet 实时录音路径做**（导入的单轨文件用不上双声道）。
- **④ 升声纹模型(ERes2NetV2/ECAPA)+降噪**：边际。CAM++ 实验已近完美，**暂不做**，除非换更嘈杂场景。

**建议落地顺序**：③（仅 Meet 路径）> ②（按需）> ④（搁置）。等用户确认。

## Library 加载态（2026-06-22）
配合 `refreshDetail` 异步化补两个 loading（用户要求）：①**点开录音**——`loadingDetail` 在 refreshDetail 起手置 true、后台算完回主线程置 false，详情正文区显示「正在载入…」卡片（标题/日期/播放条用元数据即时渲染，不等）。②**首次播放解码**——把懒解码从同步 `ensurePlayer` 改为异步 `withPlayer(_:)`：`decodingAudio=true` 后台 `AVAudioPlayer(contentsOf:)+prepareToPlay`，完成回主线程比对 detailToken 再播；播放键解码期间转圈并禁用。切录音时 `decodingAudio=false` 复位，避免旧解码留转圈。

## 声纹/分段三块——最终拍板（2026-06-22）

经讨论确认实际场景：用户日常多为「同一会议室开会、Meet 仅投屏无音频，全场共用其录音设备」。
- **「麦克风轨=我」前提崩**：该场景下麦克风轨=全场所有人、系统音频轨≈静音；硬判 mic=我会把所有人标成用户，比现状更糟。且用户常在 Meet 内静音——但录音走 `AVAudioEngine` 直抓硬件输入，与 Meet 静音无关，真正问题是「共用单麦」。
- **决定**：
  - **② 做**——production 接真 diarization(Sortformer)。对「一屋子人单麦」主场景最对症，且可用 `~/Downloads` 多人会议**离线验证**，不依赖实机录 Meet。
  - **③ 只做 silero VAD**（每窗去静音/噪声再提声纹，声道无关、普遍提质量）。**「麦克风轨=我」彻底不做，连自动判别也不做**（用户明确）。
  - **④ 搁置**。

## ② 真 diarization + ③ silero VAD —— 实现 + 离线验证 + 混合路由（2026-06-22）

**实现**：Core `identifySpeakersByDiarization`（[SpeakerDiarize.swift](../Sources/ResoundCore/SpeakerDiarize.swift)）。流程：真 diarization 拿干净「谁何时说」轮次 → 每个 diar 簇汇总其轮次音频、**silero VAD（FluidAudio VadManager）清掉静音/噪声**后提 CAM++ 簇级声纹质心 → 去注册库匹配真名（否则匿名「说话人N」）→ ASR 段按所在轮次贴标签 → `smoothSpeakerSegs` 平滑 → 写 diarization.json + 同步 index。diar 后端 `Diarizer.swift` 加 `.offline`（OfflineDiarizerManager）。加 CLI `diarize-compare`（旧 vs 新，不落盘）+ 两个 identify 函数的 `dryRun`。

**离线验证（`diarize-compare`，vault 实录，silero VAD 开）**：
- **2 人 GGbond 1-on-1**：旧逐窗法 raw 认出 3 人（GGBond/Sara/**幽灵**/+1 匿名）靠平滑救回 2 人；**新法 Sortformer 4 簇 → 精确映射 GGBond/Wynne，0 匿名**。新法源头更干净（不靠平滑兜底）。
- **6 人 OS 会**：旧法 raw 6 人 +13 匿名 → 5 人；**新法被 Sortformer 4-cap 并掉**，6→4 簇丢了 GGBond/Wynne（只剩 Carlos/Sara/Sierra/ZiYang）。

**踩坑**：① `OfflineDiarizerManager`（pyannote community-1，本可任意人数）**在本机 M3/16G segfault（exit 139）**，处理到 chunk 0 就崩，不可用。② Sortformer 处理 28min 录音约 **~7 分钟**（cpuAndGPU，~4x RTF），是明显的速度代价。

**决策——混合路由**：`identifySpeakersByDiarization` 内 `saturationFallback`：Sortformer 检出 **≥4 簇视为多人会且 4-cap 已饱和 → 回退旧逐窗法**（多人场景旧法反而保得住小发言者）；**≤3 簇（1-on-1/三方，用户主场景）走干净的 diar 优先**。production `analyze()`/导入/CLI `speaker-identify` 全切到此（带回退）。`diarize-compare` 传 `saturationFallback:false` 看纯 diar 行为。

**遗留/待用户拍板**：① ~7min 等待是否可接受（质量>速度按原则选了质量，但 UX 偏慢）；② offline segfault 若修好可去掉 4-cap 回退、多人会也走 diar——属后续。

## 六项批量：配置化 / 转录提速 / 纠错 / UI（2026-06-23）

用户一次性提了 6 项，休息前确认了 3 个分歧点后开工。

**#2 Settings 全量配置化 + 导入导出 + git 自动推送**（用户意图：App 后续可能分享，不该让人改代码重 build；导入导出为方便迁移）：
- `ConfigStore`（Config.swift）读写 **App Support `.env`**：`current()` 回填、`save([k:v?])` 合并写回（空值=删键）、`export(to:)`/`importFrom(:)`。运行时即时生效（Config.load 每次现读）。Settings 加「连接与模型」段：Chat/Embedding Key+BaseURL、在线转写开关+模型/Key/URL、录音库路径选择器、git 自动推送开关、导入/导出按钮。Config 加 `transcribeBaseURL/transcribeKey`（缺省同 embedding）、`vaultAutoPush`；OnlineTranscriber 改用独立转写端点。
- **自动推送=仅文本派生物**（用户选）：`Git.syncTextOnly` 先把音频写进 `.gitignore`（`*.m4a/wav/mp3/...`）再 `add -A`→有改动 commit→push；非 git 区/无改动安静跳过。接到 import 完成、录音完成、改名、摘要、查找替换之后（`LibraryModel.autoPushVault`）。

**#1 转录耗时定位 + 优化 + 人声归一**：
- ingest 各阶段加 `⏱` 计时日志（导出/转录/AI校对）定位瓶颈。
- **AI 校对批次并发**（`TranscriptCorrector.correct` 用限流 TaskGroup，maxConcurrent=5）：批次互相独立，长录音从「串行 16 次 LLM」降到「约 3-4 轮」。安全闸/回退原文逻辑不变。
- **响度归一**（`AudioNormalizer.normalizedM4A`）：测峰值→增益（封顶 +18dB）→用 `AVAssetExportSession` 套 `audioMix` 增益导出**压缩 m4a**（关键：不导 WAV，否则上传暴涨反而更慢）。仅作用于**上传转录的临时副本**，存储/播放的 audio.m4a 不变；已够响（增益≤1.05）直接跳过用原文件，自限定只救小声场景。

**#3 说话人纠错（Ben 被误识别成 GGBond，且没法纠错）**：
- 根因：Ben 未注册声纹，其簇在 τ_abs=0.35 下误配到已注册的 GGBond。**对策**：diar 簇级匹配门提到 **0.45**（簇质心更稳，可严格），宁可让没注册的人落「说话人N」（一键命名）也不误配成别人。
- 改名交互本就可用（名册「改名」+ 逐句胶囊点击）。用户倾向「纠错只改这条显示名、不动 GGBond 声纹」→ `openRenameSpeaker` 的「记住声音」默认改为**随场景**：命名匿名者=开（教 App），纠正已识别名字=关（多半误配，别拿误配音频污染声纹库；要记仍可手动勾）。

**#4/#5/#6（UI/杂项）**：#4 列表录音标题 `.semibold`→`.medium`（去杂乱）；#5 权限/就绪状态原只在启动算一次→Settings `onAppear` + `NSApplication.didBecomeActiveNotification` 重算（从系统设置授权回来即时反映，不再卡「打开系统设置…」）；#6 菜单栏删 simulateMeeting debug 按钮。

## 再修 offline diarizer（pyannote+VBx）—— 仍崩，定性为库 bug（2026-06-23）

目标：修好 offline 后端去掉 Sortformer 4 人上限。三次尝试均在 **embedding 提取 chunk 0**（segmentation 出 `[0, N, M]` 后）硬崩：
1. `process(audio: samples)`（自动 prepare + 数组源）→ **SIGSEGV(139)**。
2. CLI 同款 `OfflineDiarizerModels.load` + `initialize` + `process(url:)` 磁盘源 → **SIGBUS(138)**，同一处。
3. **自建 cpuOnly 加载**（公开 `DownloadUtils.loadModels(computeUnits:.cpuOnly)` + 公开 `OfflineDiarizerModels.init` + 自读 `plda-parameters.json` 还原 pldaPsi，绕开官方 `load()` 硬编码的 `.all`/ANE）→ **仍 SIGBUS(138)**，同一处。

**结论**：原以为是 ANE 崩，**cpuOnly 证伪**——CPU 也崩，是 FluidAudio 0.15.4 离线 embedding extractor 的内存 bug（SIGBUS=非法/未对齐访问），与算力无关。库已是最新版（0.15.4，无更新可升）。硬崩是 signal、**无法 try/catch**，接 production 会拖垮整个 App。
**决策**：offline 后端**保持禁用/仅 CLI 实验**（代码留 `loadOfflineModelsCPUOnly` + 醒目警告注释）；production 维持 **Sortformer(≤4，干净) + 逐窗回退(>4)**。真要去 4 人上限只能 **vendor/fork FluidAudio 打补丁**（工作量+维护成本大）——等用户拍板是否值得。

## Onboarding 自动建 Vault（2026-06-26）

**需求**：用户在 Onboarding 选好本地存储地址后，自动帮他创建 vault 数据结构（不再要求用户手动 `mkdir`+写 `resound.yaml`）。

**两个决策（用户拍板）**：
1. **录音库必填**——未设合法 vault 不能进主界面（与 chat+embedding 同级门禁）。理由：没 vault 主功能（录音/索引/问答）全都没法落地，引导期一次配齐最干净。
2. **只建数据结构，不做 git init**——脚手架只创建文件/目录，git 同步交给用户自行 `git init`+关联远端（与「git 自动推送是可选项」一致，避免替用户决定 remote）。

**落地**：
- `Vault.ensureScaffold(timezone:language:)`（[Vault.swift](../Sources/ResoundCore/Vault.swift)）：**幂等**——根目录已有 `resound.yaml` 直接返回 `false`（采用现有 vault、绝不覆盖）；否则按数据契约 §2/§3 建最小结构（`resound.yaml` + `people/people.yaml` + `recordings`/`documents`/`notes`(各放 `.gitkeep`) + `glossary.txt` + `.gitattributes`(m4a/flac/wav 走 LFS) + `.gitignore`(.DS_Store)），返回 `true`。timezone 默认取系统、language 默认 zh。错误统一包成 `VaultError.ioFailure`。
- `AppModel`（[AppModel.swift](../Sources/ResoundApp/AppModel.swift)）：`vaultReady`/`vaultPath` 状态；`refreshVaultReady()` 读 `Config.load().vaultPath` 并用 `Vault.validate()` 校验；`chooseVault()` 走 NSOpenPanel（`canCreateDirectories`）→ `ensureScaffold` → `ConfigStore.save(["VAULT_PATH":…])` → toast「已创建/已使用现有录音库」。
- `OnboardingView`：新增「录音库位置」卡片（folder 图标，已设显示路径+「更换」，未设显示「选择文件夹…」），`canEnter = chatOK && embeddingOK && vaultReady`，statusHint 加录音库状态点。
- `ResoundApp.onAppear`：`refreshVaultReady()` 后 `showOnboarding = providers.needsOnboarding || !vaultReady`（老用户已配 vault 不受影响）。
- `SettingsModel.pickVaultPath`：选目录时也调 `ensureScaffold`，所以「设置›存储›录音库目录」改路径同样自动建库——也是老用户的验证入口。
- README 双语「建一个属于自己的 Vault」段顶加 `[!TIP]`：应用内选文件夹即自动建库，手动脚手架步骤改定位为「CLI 用户/想预配 git 的人」。

**零回归**：`ensureScaffold` 对已有 vault 是 no-op；CLI 走 `.env` 的 `VAULT_PATH` 路径不变。

## Token 优化审计 + P0 embedding 内容缓存（2026-06-26）

**审计结论（哪些已优化、哪些没）**：
- ✅ **Contextual 上下文生成**（LLM，1 次/chunk，最贵的 LLM 派生物）：已用 `enrichment_cache(hash,context,model)` 按 `hash(contextModel+chunk文本)` 缓存（[IndexPipeline.enrichAll](../Sources/ResoundCore/IndexPipeline.swift)），重建索引命中不重付；且 [ContextualEnricher](../Sources/ResoundCore/ContextualEnricher.swift) 刻意把整篇文档放 prompt 前部 + 限并发 4，吃 DeepSeek 自动 prefix 缓存（整篇只为输入付一次）。
- ✅ **AI 校对**：系统提示在各批次相同 → DeepSeek 自动缓存该前缀（小赢），且只在转写时跑一次。
- ⚠️ **embedding 无缓存**（本次修的缺口）：`indexRecording` 走 `deleteChunks`→对全部 chunk `embedDocuments`，而触发点是 **⌘F 查找替换改错字→`scheduleReindex`**（[LibraryModel.swift:473](../Sources/ResoundApp/LibraryModel.swift)）。即改一个词→整条录音几十上百 chunk 全部重新 embedding。embedding API 无服务端 prompt 缓存，只能客户端按内容哈希省。高频路径，浪费最直接。
- ⚠️ **测不了缓存命中率**：[ChatClient](../Sources/ResoundCore/ChatClient.swift) 只取 `content`，丢了响应里的 `usage`（含 `prompt_cache_hit_tokens`），所以「上下文靠 prefix 缓存省钱」目前无数据验证。

**决策**：用户拍板只做 **P0（embedding 内容缓存）**，P1（记 usage 埋点）/P2（把缓存从可重建的 index.sqlite 搬到 App Support，使全量删库重建也不重付）暂不做。

**P0 落地**：
- `Index`：新增 `embedding_cache(hash text primary key, vec text, model text)` 表 + `cachedEmbedding(hash)->[Float]?` / `setCachedEmbedding(hash:vec:model:)`，存 **embedDocuments 返回的原始向量**（vectorJSON 序列化），归一化仍由 `insertChunk` 统一做（避免双重归一/口径分叉）。新增 `parseVectorJSON`（坏数据→nil，当未命中安全重嵌）。
- `IndexPipeline`：新增 `embedAll(texts:index:embedder:log:)`——按 `chunkHash(model: config.embeddingModel, text)` 查缓存，只对未命中文本调一次 `embedDocuments`，新结果写回缓存；录音/文档两处 `embedder.embedDocuments(texts)` 调用点改走它。key 复用 `chunkHash`（与上下文缓存同函数但分属不同表，无冲突）。
- **零回归**：首次索引全 miss（行为同前）；二次/改错字后只重嵌变化 chunk。embedding 文本含 context 前缀，context 变则 hash 变、自然重嵌，正确。
- **验证**：纯 Foundation 单测确认 `vectorJSON↔parseVectorJSON` **bitwise 无损**（含极值/负数/科学计数）、坏数据/空串→nil。`swift build` 通过。缓存命中流与已在生产跑的 `enrichAll` 同构。
- **未做完整 CLI 实测**：全量 `index` 首跑缓存空要真花 embedding token，没必要只为验证而预付全库；下一次真实 re-index（用户改错字）会自然首付该条→之后命中。

## 智能推算文件夹 / Tag（2026-06-26）

设计/计划见 specs + plans 同名文件。共识：①建议+确认（绝不擅改）②优先复用现有、必要时提新建③入库自动算+详情/右键重算④录音 1 文件夹、文档 1-2 tag⑤列表角标呈现⑥路径 2 独立分类器。

**实现**：
- Core `AutoClassifier`（[AutoClassifier.swift](../Sources/ResoundCore/AutoClassifier.swift)）：`suggestFolder(summary:title:existingFolders:)→FolderSuggestion?`、`suggestTags(content:title:existingTags:)→[TagSuggestion]`。纯函数无副作用；JSON 输出 + 大小写归一去重（提的新名命中现有 → 归并为选现有，不重复建）；无合适返回 nil/空（不硬凑）；默认 `correctModel`（flash），正文截断 16000 字。
- 调试 CLI `suggest-folder`/`suggest-tags`（仿 ExtractDoc）：先无头把 prompt 调绿再接 UI。
- App `SuggestionStore<Record>`（[SuggestionStore.swift](../Sources/ResoundApp/SuggestionStore.swift)）：App Support `folder-suggestions.json`/`tag-suggestions.json`，按 id 存 `{suggestion,state}`。**未确认绝不进 vault**；采纳才写 library.json（assign + 需要则建 LibraryFolder）/ document.yaml（updateManifest tags）。
- 挂载：LibraryModel 在 worker 摘要生成后 `computeFolderSuggestion(force:false)`（仅 assign 为空）；DocumentsModel 两条 ingest 路径 indexDocument 后 `computeTagSuggestion`（仅 tags 空）。失败静默落 AppLog、不阻断入库。
- UI：录音/文档列表行 pending 时显示赤陶橙「建议：…」角标 → 点开确认浮层（采纳/忽略，新建项标「新」）；右键菜单「重新推算」（force=true，含已忽略）。
- **dismissed 不自动复现**，只手动重算可覆盖；只对「未归类/无 tag」的资产自动建议（已组织的不打扰）。

**踩坑：文件夹 prompt 初版过保守**。初版强调「宁缺勿滥/只有都明显不合适才…」，导致一条通篇讲 AfterShip OS 的录音、库里明明有「AfterShip OS」文件夹，却返回「无建议」。改为「按序判断：明显吻合现有文件夹就**果断选**；都不沾边但主题清晰才提新建；只有模糊+无合适才不归类」后修正。教训：分类类 prompt 的「保守」和「果断复用现有」要分开表述，否则模型把两者混在一起一律退守 none。CLI 无头迭代正是为快速暴露这类问题。

**实机验收修的 3 个问题（2026-06-26）**：
1. **重算无角标**：`pendingFolderSuggestion` 初版要求 `assign==nil` 才显示 → 已归类录音重算看不到。改判据为「建议目标 ≠ 当前所在文件夹才显示」（已归入同一个就无需提示），重算已归类录音可建议「换文件夹」。
2. **确认浮层被遮盖**：手写 overlay 在 LazyVStack 里被相邻行盖+被行边界裁剪 → 两处确认浮层改用原生 `.popover(arrowEdge:.bottom)`（独立窗口层）。
3. **tag 偶发「暂无建议」**：推理模型 temp 0 仍有采样方差，~1/5 返回空。两道：prompt 把「返回空」压成「仅正文空白/乱码的极少数情况」+ `suggestTags` 空结果重试一次。CLI 连跑 5/5 稳定出建议。
4. 补「推算中…」转圈药丸（`recomputingFolder`/`recomputingTags`）作即时反馈，同「识别说话人中…」。

## 踩坑：Notion(MCP) token 每次弹 Keychain 密码框（2026-07-20）

**现象**：连了 Notion 后，App 每次读 token 都弹「输入 keychain 密码授权 Resound 访问」，很烦。

**根因（三叠加，均非"密码难记"）**：
- login keychain 的 generic-password item 默认带 **per-app ACL**——只有 ACL 里「受信的那个二进制」能静默读，签名对不上就弹框。
- `MCPTokenStore.save` 原本每次 `SecItemDelete` + `SecItemAdd` **重建 item**；Notion access token ~1h 过期，每次 refresh 续期都重建 → ACL 被重置 → 之前点的 "Always Allow" 作废。
- item 早期可能由 **ad-hoc 签名 / 裸 CLI（`.build/debug/resound`，未签名）** 创建，ACL 里混进对不上现在 DR（`Resound Dev` 稳定签名）的条目（dump 出来 `access: 5 entries`）。
- **反直觉点**：App 其实早已用 `Resound Dev` 稳定签名（为 TCC 屏幕录制做的），DR 稳定，本该点一次 Always Allow 就静默——但上面 save 每次重建 item 把这份授权反复清掉。

**方案（用户拍板方案 A：本机任意 app 可无提示读）**：给 token item 附一份「开放 ACL」，与签名彻底解耦（重 build / ad-hoc / 裸 CLI 都不弹）。
- 新增 `MCPTokenStore.openAccess()`：`SecAccessCreate(descriptor, nil, &access)` 建默认 access，再 `SecAccessCopyACLList` 逐个 ACL 调 `SecACLSetContents(acl, nil, desc, promptSelector=0)`——**applicationList=nil = 任意 app、prompt=0 = 不要求密码**（注意 `SecAccessCopyACLList` 是 OSStatus + out 指针，不是直接返回数组；`SecAccessCreate` trustedlist 传 `nil` 避免 `[] as CFArray` 的类型歧义；这些是 macOS 10.10 deprecated 的 SecKeychain ACL API，仍是 file-based login keychain 控 prompt 的唯一途径，仅剩 deprecation warning）。
- `save` 加 `add[kSecAttrAccess] = access`；**保留 delete+add**（不改 update）——这样旧的被污染 item 会被 delete 掉、重建为开放 ACL，**自愈历史污染**，用户零手动清理。
- **安全取舍**：同机任意进程理论上可读该 Notion token——个人本机 wiki 风险低；item 仍受 login keychain 加密 + 登录解锁保护。

**生效路径**：改动只在**新写入**时套开放 ACL，旧 item 不会自己变。让用户打开新打包 App → 设置›外部 MCP 把 Notion **断开重连一次**（走一次 save = delete 旧 item + add 开放 ACL）→ 之后重 build/重启/续 token 都不再弹。

**验证**：编译通过、`bundle-app.sh` 打包 `Resound Dev` 签名完成。真机「重连后不再弹」待用户确认。README 双语无需改（"tokens live in the Keychain / 令牌存 Keychain" 仍成立，未新增/改动用户可见能力）。**待 commit。**


## 10/08 DeepSeek ~655 次请求溯源 + 断网不回退 Whisper + LLM 用量账本（2026-10-10）

**溯源（代码逐点核算，无请求级日志）**：10/08 入库 4 场会——每场 = AI 校对 ⌈段数/40⌉ 批 + contextual 增强每 chunk 1 次（整篇转录做前缀）+ 摘要 1 + 文件夹建议 ≤1。合计 ≈455：校对 19+16+10+**81**、增强 52+91+39+**141**。**Platform 周会一场 ~222 次**：19:31:58 断网（`-1009`）→ MOSS submit 失败 → 回退 whisper 双轨 → 3218 段 2.6s 碎句（mic 1369 + system 1849）→ 校对批次 ×5、chunk 也更多；且该场摘要缺失。余下 ~200 次本地无从归因：ChatClient 无重试；Claude Code 会话里 0 次 `search_meetings`（MCP 检索 `rerank:true` 每次 = 1 次 DeepSeek，Codex/Desktop 调用未覆盖）。**教训**：没有请求级账本就只能事后反推——这正是补 LLMUsageLog 的原因。

**决策 1：网络类失败不回退 Whisper**（用户 10/10 拍板）。依据：断网是瞬时状态，回退 whisper 质量更差（碎句、无说话人联合建模）且 LLM 调用暴涨。实现：
- `NetworkWait.isConnectivityError`：URLError 的断网/DNS/连不上主机/超时/TLS 失败；服务端 HTTP 错误不算。
- `ConnectivityPatience`：系统路径离线 → `NWPathMonitor` 无限期等待恢复（不计次）；路径在线却连不上 → 15s→2min 退避，12 次（约 20min）后抛原错。
- MOSS submit：等网后重提交；poll：**保留 call_id 续轮询**（服务端 GPU 照跑），离线时长顺延 deadline。
- `ingest`/`retranscribe`：网络类错误 rethrow（队列项失败可重试，音频在 pending-recordings 不丢），**不回退**；其它 MOSS 错误仍回退 whisper（建议默认，未改）。
- App：`ImportItem.Status.waitingNetwork`，行内显示「网络已断开，等待恢复后继续 MOSS 转写…」。
- 已知边界：MossDeployer 部署自检也走同一 patience（端点不可达时最长 ~20min 才报错）；Modal call 结果保留期未核实，超长断网后 poll 若拿到 HTTP 错误会按服务端错误回退 whisper。

**决策 2：先埋点再降耗**（遵循「性能优化先埋点」）。`ChatClient` 每次请求（含失败/断网）写 `llm-usage.jsonl`：purpose（correct/context/summary/rerank/plan/answer/classify/tidy/merge-title/template-assist）、`prompt_cache_hit/miss_tokens`、`completion_tokens`、`reasoning_tokens`、耗时；只记计数不记内容。CLI `resound llm-usage [--day]` 按用途汇总。写入用 `queue.sync`——`async` 时 CLI 进程退出前来不及落盘（冒烟时实测漏记）。

**决策 3：contextual 增强缓存预热**（零质量影响）。DeepSeek V4 磁盘缓存规则（官方 kv_cache 文档）：缓存单元需**完整匹配**；公共前缀要在**两个请求完成后**才被识别持久化。原实现一上来 4 并发 → 前 4 次整篇转录全价。改为前 2 条串行、其余 4 并发。

**新发现（待拍板，未改）**：
- DeepSeek 思维模式**默认开启**（effort=high），且思维模式下 **`temperature` 被忽略**——校对的 0.3、其它的 0 都不生效。冒烟：classify 输出 193 token 中 169 是思维链（88%）。可对机械任务传 `{"thinking":{"type":"disabled"}}`（增强/分类/合并标题/rerank/plan），校对是否关需 A/B。
- contextual 增强成本 = chunk 数 × 整篇转录；最大杠杆是**一次请求处理 K 个 chunk**（请求数与输入 token 均 ÷K），有轻微质量风险。
- 校对按固定 40 段分批对 whisper 碎句极不划算，可改按字数分批。


## LLM 降耗三项落地 + A/B 结论（2026-10-10，接上条「待拍板」）

用户拍板「都做」，按「质量>速度」每项先用 `resound llm-bench` 拿真实录音 A/B，再决定上不上：

| 项 | A/B 证据 | 结论 |
|---|---|---|
| contextual 增强：8 chunk/请求 + 关思维链 | 1738 迁移会 16 chunk：请求 16→2，输出 7876→480 token（旧 89% 是思维链），输入 103k→15k。初版批量 prompt 丢了全局背景（「继续讨论…」），加「每条自带整篇大背景、即使重复也写全」后与逐条版对齐 | **上线**。生产路径（scratch 索引）39 chunk=5 请求、缓存命中≈80%、9.1s、39/39 有上下文；批内缺失的单条补跑 |
| 校对：按 2000 字/≤120 段分批（原固定 40 段） | MOSS 200 段：5→3 批，改动质量相当；whisper 碎句 300 段：8→3 批，改动 11→20 且更准（WhatsApp/拉齐/确实/QA），每批上下文更多 | **上线**（13→6 请求，输出 108.7k→68.7k） |
| 校对关思维链 | MOSS 改 0 段、whisper 改 1 段——几乎不纠错 | **不上**，保留思维链 |
| 查询规划关思维链 | 「上周」（今天周六 10-10）解析成本周 10-05~11（应为 09-28~10-04）；「昨天那场会」shape/source 判错 | **不上** |
| 重排关思维链 | 「老客户迁移时间节点」top5 只重合 3/5，丢了带具体日期的片段、换进无关 action item | **不上** |
| 分类（文件夹）关思维链 | Working Group 会被提议新建「知识库建设」，用户实际归在「AI-Native Delivery」；开思维链 2/2 判对 | **不上**（tag 关后 3/3 稳定且同结果，但单次调用省得少，统一不动） |
| 合并标题关思维链 | 低频、未 A/B | **不动** |

**原则沉淀**：思维链对「判断类」任务（时间换算、相关度、归类、错听纠正）是真有用的；只对「复述/概括类」高频任务（contextual 增强）关掉。`ChatClient(thinking:)` 只在 DeepSeek 端点发送（严格 OpenAI 兼容服务会拒未知字段）；账本里关思维链的请求记为 `<purpose>/nothink` 便于对比。
**新坑**：思维模式下 `temperature` 被服务端忽略——AutoClassifier 注释里「temp 0 仍有采样方差」的真因就是它。

## 踩坑：单屏/多屏切换后录音浮窗、会议弹窗看不到（2026-10-21）

**现象**：用户在单屏/外接多屏之间来回切换，录音浮窗和 Meet 检测弹窗有时都看不到。
**根因**（两个浮窗都没处理屏幕变化）：①录音浮窗每次 App 运行只在首次 `setFrameUsingName` 恢复一次记忆坐标、之后不再校验——defaults 里实测留着外接屏时代的坐标（y=1941，屏在内置屏上方），拔屏后落在不存在的屏上；**borderless NSPanel 不会被 AppKit 拉回屏内**。②会议弹窗用 `NSScreen.main` 定位，后台 App 的 main screen 可能是用户没在看/刚拔掉/休眠的那块屏。
**修**：新增 [FloatingPanelPlacement](../Sources/ResoundApp/FloatingPanelPlacement.swift)——目标屏取**鼠标所在屏**（回退 main/首屏）；`isOnScreen` 要求浮窗 ≥50% 面积落在某屏 visibleFrame 内。录音浮窗每次 show + `didChangeScreenParametersNotification` 都校验，不在屏上就贴目标屏右上角；会议弹窗每次 show 贴鼠标所在屏、屏幕变化时若正显示则重定位。
**验证**：编译通过；判定逻辑对旧外接屏坐标返回 false、当前内置屏坐标返回 true。用户实机验收（2026-10-21）：浮窗正常显示。
**附**：worktree 编译需 `Vendor/sherpa-onnx`（gitignored 派生物）→ 软链到主仓库那份，并加进 `.git/info/exclude`（`.gitignore` 的 `Vendor/sherpa-onnx/` 带斜杠匹配不到软链）。

## 踩坑：Meet 会议检测静默失效——URL 多了 `/meet/` 路径段（2026-10-21）

**现象**：修完浮窗多屏问题后，用户开着 Google Meet 会议，仍不弹「开始录音」。
**取证**：Chrome 标签 URL 实为 `https://meet.google.com/meet/qzq-ityb-ztv`；麦克风 `DeviceIsRunningSomewhere=1`（通话条件满足）。[MeetWatcher.isMeetingRoom](../Sources/ResoundCore/MeetWatcher.swift) 的正则 `meet\.google\.com/[a-z]{3}-[a-z]{4}-[a-z]{3}` 要求会议码紧跟域名 → 多一段 `/meet/` 就整场匹配不上，**零报错、零提示**。用户感知为「浮窗看不到」，实际是检测根本没触发（与上条浮窗定位 bug 症状相同、根因不同）。
**修**：正则改为允许任意路径段前缀 `meet\.google\.com/(?:[A-Za-z0-9_-]+/)*[a-z]{3}-[a-z]{4}-[a-z]{3}(?![a-z])`；尾部负向前瞻防误吞更长的串。
**验证**：9 条 URL 用例全过（含 `/meet/`、`/lookup/`、带 query 的会议码为真；`/`、`/landing`、`/new`、超长码为假）；release 编译通过；重打包重启后对着真实 `/meet/` 会议 3s 内弹窗上屏（CGWindowList 取证：内置屏右上角 348×160）。
**教训**：外部 URL 格式是会变的，检测失败要可见——目前 `chromeMeeting()` 匹配不上时无任何日志，下次同类问题仍只能靠人肉取证。

**Notion 新域名 `app.notion.com` 识别不到（2026-10-22）**
**现象**：粘贴 `https://app.notion.com/p/<workspace>/<slug>-<id>` 关联链接，Resound 不认作 Notion（落到「无法识别来源」）。
**根因**：Notion 已迁到 `app.notion.com`（`notion-fetch` 返回的 canonical URL 也是这个域名），而内置来源 [MCPSource.swift](../Sources/ResoundCore/MCPSource.swift) 的 `hostPatterns` 只有 `notion.so`/`notion.site` → host 路由匹配失败，根本没走到取回。
**修**：`hostPatterns` 加 `notion.com`（`MCPSourceStore.load()` 对内置来源以预设覆盖 hostPatterns，老用户的 `mcp-sources.json` 无需迁移）。
**验证**：`resound mcp sources` 显示 hosts 含 notion.com；`resound mcp fetch <app.notion.com URL>` 已路由到 Notion（不再是 unknown）；用 Notion MCP 直接 `notion-fetch` 该 URL 能取回全文，证明 server 端接受新域名、无需改写 URL。CLI 取回报 `Authentication required`——Keychain 里 Notion token 自 2026-10-13 起未刷新，属另一问题（token 过期/刷新失败），需在 App 里实测或重连。

**外部来源授权过期：401 → 强制刷新 → 仍失败标 expired（2026-10-22）**
**现象**：修完域名后 Notion 链接仍取不回，App 提示「无权访问」，来源却一直显示「已连接」。新旧域名链接都报 `[-32603] Internal error: Authentication required`。
**根因**：① swift-sdk `HTTPClientTransport` 把 HTTP 401 抛成 `MCPError.internalError("Authentication required")`，而 resolver 把所有非 MCPClientError 都归成 noPermission → 授权过期被误报成「无权限」；② `validAccessToken` 只在**本地** `expiresAt` 判过期时才刷新——服务端先吊销/token 无 expiresAt 时永远不刷新；③ 没有任何路径把来源标成 `.expired`，所以设置页已有的「重新授权」横幅从来不出现。
**修**：`MCPOAuth.forceRefresh`（无视本地过期时间强制刷新）+ `ExternalLinkResolver.fetch`（401 → 刷新一次重试 → 仍 401/无法刷新抛 `MCPClientError.authExpired`），粘贴链接与 `MCPIngest.resync` 共用；新增 `LinkResolution.authExpired`，App 把来源标 `.expired`（设置页出横幅）并在关联弹窗显示「授权已过期 · 重新授权」，重新授权后自动重解析；取回成功会把 expired 来源自愈回 connected；`.expired` 来源仍会尝试取回（刷新可能成功）。401 判定集中在 `MCPClientError.isAuthFailure`；403 仍归无权限。
**验证**：`resound mcp fetch <app.notion.com URL>` → 日志「token 刷新失败 → token 获取失败」（Notion 拒绝了 refresh token）→ 输出「授权已过期」→ `mcp sources` 显示 `[expired] Notion`。用户在 App 里重新授权 Notion 后，该 `app.notion.com` 链接成功取回正文（实机验收通过）。

**macOS 27.2 升级后：录音浮窗拖不动 + Meet 检测不到 + 打包失败（2026-10-30）**
**现象**：系统升到 macOS 27.2 后，录音药丸能点停止但拖不动；Google Meet 不再弹「开始录音」。
**取证**：①运行中的 App 是**主仓库 `main` 在 10-10 打的旧包**（`/Users/.../Resound/build/Resound.app`），Meet `/meet/` 链接修复（f2b6aad）与多屏浮窗修复（8e1a734）只在 worktree 分支、**未合进 main** → 升级重启后开的是旧包，`/meet/<code>` 链接检测不到；②Xcode 同时升到 27.1（Swift 6.4）：许可协议需重新同意（未同意前 `swift`/`git`/`python3` 等 xcrun 垫片全报 license 错，可临时 `DEVELOPER_DIR=/Library/Developer/CommandLineTools` 跑 git）；swift-sdk 0.10.1 在 Swift 6.4 下编译报 data race 错误；新 SDK 的 SwiftUI 出了 `Document` 类型，与 swift-markdown 冲突；CLT 的 Swift 没有 `SwiftUIMacros` 插件（`@State` 宏），App 只能用 Xcode 编。
**修**：swift-sdk 解除 `<0.10.2` 上限 → 0.12.1（旧上限只为 Swift 6.0 工具链），适配 `Tool.Content.text` 新增的两个关联值；`MarkdownNative` 显式写 `Markdown.Document`；用 Xcode 27 重新打包 worktree 分支并替换运行中的 App。
**验证**：用户实测浮窗可拖、Meet 弹窗恢复。**拖动没改任何代码**——旧 SDK 编的二进制在 macOS 27 上拖不动，用新 SDK 重编即恢复（`isMovableByWindowBackground` 原样）。原计划的「显式 performDrag 拖动区」和「AppleScript 失败写日志」两处改动因当时 `python3` 被 Xcode license 拦截**并未写入**，验证通过的包不含它们。
**教训**：①worktree 分支上的修复不合进 main，用户一重启开主目录的包就「回归」；②Xcode license 未同意时所有 xcrun 垫片都会失败，报错容易被淹没在其他输出里——改完文件要看 diff 确认落盘。

**修「同一场会议出现两条录音」：入库幂等，同一份音频只入库一次（2026-11-02）**
**现象**：用户反馈偶尔同一场会在 Library 里出现两条。
**取证**：①vault git：`2026-10-22-1627-account-x-notification-os-迁移流程讨论` 与 `2026-10-23-1730-account-x-…` 两条 recording.yaml 的 `recorded_at`（2026-10-22T16:27:04）、`duration_sec`（1468）、标题完全相同；日志 10-22 16:41:57「转写入库失败…aihubmix.com/v1/embeddings timed out」（`ingest` 已写完 vault，失败在随后的 `indexRecording`）→ 10-23 17:30:52「♻️ 回收 1 条」→ 重试 → 第二条；用户 10-23 18:00 手删旧那条（commit 64135cc）。②`1792567299-…b941c017`（10-21 Tao 1on1）在 vault 有三个目录 15:21 / 15:24 / 18:06，audio.m4a 都是 6022932 字节；日志 15:24:54、15:29:24 两次「回收 1 条」——转写中 App 退出两次，每次重试新建目录，前两个半成品（无 recording.yaml，Library 不显示）残留。③10-30 11:55 MOSS 超时回退 whisper 时 `pending-recordings/1793328891-…-mic.wav`/`-sys.wav` 已不存在、且当天无「回收」日志：唯一会删在途分轨的代码是 `recoverOrphanRecordings`（分轨删除在 pendingImports 守卫之前），它挂在主窗口 `.onAppear`，关窗后从菜单栏重开（`applicationShouldTerminateAfterLastWindowClosed=false`）就会再跑——代码路径排除法推断，未直接复现。
**根因**：录音 id = `yyyy-MM-dd-HHmm-<slug>`，`now` 取每次入库调用的时刻；`ingestOne` 失败（含 ingest 成功后的索引失败）一律保留占位可重试，重试又铸新 id → 新目录。
**修**：`IngestPipeline.Plan{id, createdAt}` + `ingest(plan:)`：第一次尝试前就绑定 id/目录；会议录音写 `pending-recordings/<音频>.ingest` sidecar（跨重启），导入项存在内存 `ImportItem.plan`。重试时目标目录已有 recording.yaml → 只补索引；半成品目录 → 原地续写（删旧 audio.m4a 重导；没有新分轨时保留已有 track-*.m4a，它可能是唯一副本）；`ingest(plan:)` 对已完成目录抛 `IngestError.alreadyIngested` 兜底。`recoverOrphanRecordings` 每进程只跑一次，分轨删除跳过在途项，路径比对改 `standardizedFileURL.path`。失败提示区分「已入库，索引失败（重试只补索引）」。未改 vault 数据契约。
**验证**：`swift build` 通过；临时离线 harness（未提交）6/6：Plan JSON 往返精确、半成品目录续写只落在计划目录且删旧 audio.m4a 留 track、已完成目录抛 alreadyIngested、不带 plan 时新 id 不同（旧 bug 对照）。**未验证**：App 内实机的「索引失败→重试」「转写中退出→回收→重试」「关窗重开不删分轨」三条路径（需重打包 App + 人为制造失败）。
**已有重复的处理**：10-22/10-23 那对用户已手删；10-21 两个半成品目录经用户同意移到废纸篓（2026-11-02，可恢复；15:21 那个里有 track-mic/track-system.m4a，是该场分轨的唯一副本，完整那条只有混音）。


**主窗口关闭后打不开：Dock / `open` 重开不建窗（2026-11-02，macOS 27.2 + Xcode 27.1）**
**现象**：关掉主窗口后，点 Dock 图标、`open Resound.app` 都不出窗口，只能重启 App；菜单栏「打开 Resound 窗口」在一个跑了一阵的实例上也失败过一次。
**取证**（无辅助功能权限，全程用 lldb 附加进程：`performClose:` 关窗、`performActionForItemAtIndex:` 点菜单项、断点跟踪）：
- Dock / `open` 都是 reopen Apple Event：`_handleAEReopen:` → SwiftUI 的 `AppDelegate.applicationShouldHandleReopen`（`hasVisibleWindows=0`）→ 转发给我们的 delegate（没实现）→ 返回 YES → AppKit `_doOpenUntitled` → SwiftUI `applicationShouldOpenUntitledFile` 的闭包返回 false（它数的可开场景列表为空）→ `applicationOpenUntitledFile` 从不调用 → 不建窗。新起的实例关窗后 100% 复现。
- 排除项（各自实测仍失败）：不切 `.accessory`（lldb 拦掉 setActivationPolicy）、去掉 `CommandGroup(replacing: .newItem)`、把 `RootView` 换成 Text、跳过整个 onAppear（环境变量开关的临时包）。对照：最小 SwiftUI App（WindowGroup+MenuBarExtra、同样的 delegate/`hiddenTitleBar`/`contentMinSize`/`.newItem`/onOpenURL/`WindowConfigurator`、`-target macos14.0`）在同一系统上关窗后 reopen **正常**——Resound 里具体哪一处让 SwiftUI 认为「无可开场景」**未定位**（剩 StateObject 初始化、环境对象、菜单栏 content、SwiftPM 链接等未二分）。
- 菜单栏路径：干净实例上关窗→菜单、关窗→reopen 失败→菜单都能出窗（`openWindow(id:)` 本身可用）。旧实例那次失败没能在新实例复现；当时还观察到 `windowWillClose` 被非主窗（菜单/状态栏窗）触发后把 App 切回 `.accessory`。
**修**（[ResoundApp.swift](../Sources/ResoundApp/ResoundApp.swift)）：①`MainWindow.show()` 统一入口：切 `.regular` + activate → 有主窗（含最小化，最小化时 `canBecomeMain` 为 false，故兼认 SwiftUI 的 `main-AppWindow-N` 标识）就前置，否则 `openWindow(id:"main")`；②`AppDelegate.applicationShouldHandleReopen` 调它并返回 false，不再走 SwiftUI 的「打开无标题」路径；`openWindow` 在 `WindowConfigurator.makeNSView` 从主窗环境捕获；③菜单「打开窗口」「开始录音」同走 `MainWindow.show(using:)`；④`windowWillClose` 只响应 `canBecomeMain` 的主窗，避免菜单/浮窗关闭时误切 accessory。
**验证**（lldb 驱动，release 包）：关窗→`open` 连续 3 轮都出窗；关窗→菜单出窗；窗口可见时 reopen 不多开；最小化→reopen 复原同一窗口不多开；每次关窗后 policy=accessory（Dock 隐藏行为不变）。
**未决**：通过 `openWindow` 新建的窗口关闭后，窗口服务器里残留同尺寸 onscreen 窗口（进程内已无对应 NSWindow）；菜单原有路径同样出现，非本修复引入，但可能是 lldb 暂停打断关闭动画的假象——用户手动验收（⌘W/红点关窗 + 菜单/Dock/`open` 重开）确认屏幕上无残影，判定为 lldb 暂停打断关闭动画的假象。
**附**：lldb 驱动脚本、最小 App 对照在会话 scratchpad，未入库。

### 续 4：全库手标后重建声纹库 + 批量命名（2026-11-02 17:00）
- **重建**：用户在 App 手标 37 场多人会（diarization.json mtime 晚于 12:28 重置即视为手标）+ 59 场 1 on 1 → `speaker-rebuild` 写入 54 人。录音级质心：本人 p5 0.71 / 中位 0.85，他人 p95 0.58 / max 0.79；0.70+0.10 门限模拟：已注册认错 0%，未注册误认 1.4%（拒识约 18%，多为只出现 1 场、无法交叉校验的人）。
- **剔除**：Boyd（两场 team sprite 周会互相 0.45）、Samon（两场 0.43）整人剔除，旧的 App「记住声音」声纹仍留在库里，需用户确认哪场标对；Len 07-23（只有 1 段）剔除。CR 与 GGBond 0.27，确认是两个人（旧库里的 CR=GGBond 误标说法作废）；Neo 与 Neo Peng 0.36，按两人处理。
- **批量命名**：其余 46 场未手标会议备份后清索引旧名、`speaker-identify` 逐条重命名，0 失败；19 处命名相似度在 0.70–0.75，列入核对清单优先抽查。
- **为什么不用 App 的「记住声音」直接建库**：那条注册路径不做 VAD、会把别人插话拼进窗口；重建只取同一人连续 run 内的有声段 + 跨录音一致性剔除，能把标错的场次挡在库外（本次就挡下了 Boyd/Samon）。

## 声纹模型横评：保持 CAM++（2026-11-03）
- **做法**：临时给 `speaker-rebuild` 加导出开关，导出与重建完全相同的取样窗口（2141 窗 / 7.8h / 54 人，排除标注不一致的 Boyd、Samon），再用 Python sherpa-onnx 给各模型提声纹、同一套 leave-one-out 打分。结论为不换模型，导出开关与评测脚本均未保留（如需复测按此思路重写）。只统计 ≥2 场录音的人（270 个人×录音样本）；工作点 = 认错 ≤0.5% 且未注册误认 ≤2% 下的最大认对率（门限按模型各自搜索，绝对值偏乐观但对各模型同等）。
- **速度门槛（用户定）**：本测试量级（7.8h 音频）30 分钟出不来就不考虑。
- **结果**（EER 8段/1段，工作点认对 8段/1段，耗时）：CAM++ zh_en advanced（现用）1.85%/2.96%，91.5%/88.1%，10 分钟（并行测得）；TitaNet-large 3.33%/5.12%，87.8%/71.1%，9.7 分钟；ERes2Net-base-200k 3.33%/4.11%，76.7%/78.5%，14 分钟；WeSpeaker ResNet34 CN-Celeb 12.2%/13.7%，38.5%/35.9%，11 分钟；ERes2NetV2、ERes2Net-large、WeSpeaker ResNet293 均超 30 分钟淘汰。
- **打分后端（CAM++ 上）**：多声纹（每场一个取 max）、AS-norm、二者组合在开集工作点都更差（AS-norm EER 降到 1.48% 但认对率 91.5%→83.0%），现行质心打分不改。
- **没测到的**：WeSpeaker VoxBlink2 多语言 SimAM-ResNet（理论最对口中英混杂）——官方 HF 仓库为空、wenet.org.cn 证书过期，第三方转存不用。
- **决策**：保持 CAM++ + 质心打分；测试用的候选模型与窗口缓存（含会议音频）已删除。上次报告的「拒识约 18%」主要是只出现 1 场、本就不可能认出的人；对可识别的人认对约 91%。

## 录音自动关联日历日程 P1（2026-11-03 ~ 11-04）
- **决策（用户确认）**：读 macOS 系统日历（EventKit），不走 Google API / GCP；Notion 链接自动导入（P3）；参会人作说话人参考、非参会人用更严门限（P2）；参会人邮箱可存进 vault；标题优先级 浏览器标签 > 日程 > 默认名；MCP 默认带日历信息、邮箱默认不给。设计见 [specs/2026-11-03-calendar-link-design.md](superpowers/specs/2026-11-03-calendar-link-design.md)。
- **P1 已实现**：录音时记 Meet 会议码（sidecar `.meet` 跨重启）→ 入库后、建索引前 `CalendarLinker.linkNewRecording`（只在已授权时查，不弹窗、失败吞掉）→ `calendar.json` + `meet_code`；CLI `calendar-link`；设置页「关联日历日程」开关 + 「关联历史录音」按钮 + 权限页「日历」行；MCP `list_recordings`/`get_recording`/`search_meetings` 带会议信息、`attendee` 过滤、`include_emails`；Info.plist 加 `NSCalendarsFullAccessUsageDescription`。
- **坑 1：会议录音的 `recorded_at` 是停录时刻**（混音文件 mtime），不是开始时刻。按开始时刻匹配会让 Platform 周会「对不上日程」、多场并列。时间区间 = `recorded_at − 时长 … recorded_at`。
- **坑 2：38 场录音的 `recorded_at` 被「按标题改日期」写成当天正午 `T12:00:00`**，真实时刻丢了（07-07 GGBond 1 on 1 因此被挂到上午的会）。对策：哨兵值时改用 id 前缀时间戳，日期不符就不做时间匹配。
- **坑 3：只看时间会把背靠背的临时 1 on 1 挂到隔壁时段**。对策：录音 id 里的原标签名当第二标题（Tao 的 1 on 1 → `1:1 meeting with Yi Xuan`）；已命名说话人都在邀请名单才算吻合、取邀请人数最少的；无名字时还要求录音覆盖日程 ≥ 50%。
- **坑 4：Google 入会说明块的分隔线本身能匹配 `-::~…::-` 懒惰正则**，结果只删掉分隔线、且 NSRegularExpression 跑了 80 秒。改为按行识别分隔线。
- **验证**：单测 19 条（CalendarLinkTests）+ 全量 27 条通过；真实 vault `calendar-link --dry-run`（经带 usage 说明的临时 .app 取得日历授权）：104 场会议录音 → 关联 100 / 歧义 2 / 无日程 2，非标题证据关联的 21 场逐条核对无误挂。**未验证**：新录音的会议码精确匹配（需真实开一场 Meet，打包后由用户验收）；尚未对 vault 实际写入（等用户在 App 里点「关联历史录音」）。
- **实测数据（供 P2）**：69 场可信配对里已标说话人约 25% 不在邀请名单；参会人名字格式多样（`全名, 英文名` / `英文名, 中文名` / `英文名 姓` / 纯邮箱），P2 需要「邮箱 ↔ 说话人名」别名层（如 Tao ↔ yx.xie）。

## 日历关联 P2：参会人作说话人参考 + 纪要 {meeting}（2026-11-04）
- **规则**：受邀者照常规门；未受邀者 cos ≥ 0.80；最像者受邀且第二像者未受邀（自身 < 0.80）时按受邀对手算 margin，最像者需 ≥ 0.75。没关联日程的录音行为不变。别名（Tao ↔ yx.xie@）从历史已关联会议现学，不落盘。纪要加 `{meeting}`（不写也自动注入）。
- **反直觉结论**：用户最初的诉求是「避免认成参会人之外的人」，但回放显示**只加严对历史数据几乎没影响**（认错本来就只有 0.13%）；真正的收益在反方向——**用邀请名单解开 margin 平局**，匿名 5.1% → 1.3%、认对 94.8% → 98.5%。
- **坑**：消歧不设下限时多出一次 83s 认错（cos 0.70）；加 0.75 下限后消失，消歧从 22 次降到 13 次，收益不变。
- **验证**：单测 33 条全过（新增 AttendeeGateTests 7 条）；回放方法与完整数据见 [设计文档 P2 节](superpowers/specs/2026-11-03-calendar-link-design.md)。回放副本已删除；**真实 vault 未改动**（日历关联要用户在 App 里点「关联历史录音」，已关联的录音要「重新识别说话人」才会套用新门限）。

## 实验：麦克风轨 / 系统轨重复语音去重后再送 MOSS（2026-11-02）
**现象**：约一半带分轨的会议（55 场里 22 场）两轨包络高度相关——一轨是另一轨的延迟副本，回放有重音。
**成因（含大滞后 +640/+820ms）**：同一套两种机制，只是延迟不同。①同房间的人说话 → 本机麦克风先收到 → 同事电脑开着 Meet 麦克风 → 从系统轨回来（系统轨晚 0.2–0.6s）；②远端声音 → 系统轨 → 扬声器外放 → 麦克风再收一遍（笔记本外放约 60–70ms；会议室里另一台设备外放 0.5–0.9s）。10-22 周会是②，0.70→0.87s 缓慢漂移；10-08 前半段是①（+0.6s）、后半段是②（−0.7s）；07-31 在约 50 分钟处从 0.22s 跳到 0.62s。**不是对齐 bug**，所以必须按窗口跟踪滞后、两个方向都查、搜索范围 ±1.5s。
**方法**（原型 Python，在会话 scratchpad）：10ms log-RMS 包络按 8s 窗口互相关，两个方向各取峰（只认区间内部的局部极大；弱方向要超过主峰旁瓣解释量 +0.15，否则判为误检）→ STFT 512/160、24 个 mel 频带，用另一轨移位 D（±30ms 容差）预测副本功率，按频带估计耦合（响帧上 |X|²/|R|² 的 0.7 分位）→ 软增益 max(0.05, 1−3·P/|X|²)，不硬切。**保留哪一份按信噪比定**，不是一律压较晚的那份：07-31 这类同房间回传，较晚的 Meet 副本比远处的麦克风响 24 dB、也干净得多。
**离线指标**：重复帧压掉 12–13 dB；往晚到那条轨里注入真实双讲，叠在副本上的部分只降 3.5–6 dB，其他部分约 0 dB。
**MOSS 对比**（4 段 × 4 分钟，`resound moss-bench`；参照 = 系统轨单独跑的结果，同房间回传和外放回声场景里它最干净）：
| 片段 | 输入 | 回声重复句对数 | 说话人标签与参照一致率 | 文本与参照相似度 |
|---|---|---|---|---|
| 07-31 3120s（同房间，0.62s） | 原混音 / 去重 / 只压较晚 | 64 / **0** / 17 | 0.63 / **1.00** / 0.86 | 0.69 / **0.93** / 0.62 |
| 09-08 4080s（同房间，0.3s） | 原混音 / 去重 / 只压较晚 | 45 / **0** / 0 | 0.71 / **0.95** / 0.99 | 0.69 / **0.92** / 0.81 |
| 07-31 600s（同房间，0.24s，原本重复就少） | 原混音 / 去重 | 0 / 0（幻影说话人 6→5） | 0.99 / 0.99 | 0.94 / 0.96 |
| 10-30 840s（外放回声，70ms） | 原混音 / 去重 | 0 / 0 | 0.94 / **1.00** | 0.89 / 0.94 |
原混音的典型错误：主讲人的回声被 MOSS 当成第二个人（幻影说话人），同一句话在两个标签下各出现一次。现有全场转录里，07-31 有 49 对重复、09-08 有 41 对，其中 48/49 和 38/41 是「不同标签、间隔 = 回声滞后」；单人 1on1 只有 1 对。
**结论**：按信噪比保留的去重，在重复密集的时段明显更好（重复句清零、幻影说话人消失），在原本就干净的时段不变或略好；「只压较晚那份」在大音量回传场景里压不干净（剩 17 对），不采用。用户拍板接入。
**落地**（[TrackDedup.swift](../Sources/ResoundCore/TrackDedup.swift)）：Swift + Accelerate 移植，参数与原型一致；接在 `IngestPipeline.transcribeMoss` 最前面（ingest、retranscribe 共用；入库失败重试时 `tracks` 为 nil，就用录音目录里已存档的两条分轨）。两个方向都检测不到重复（均 <2% 的帧）→ 原混音原样上传；去重出错 → 记日志、用原混音，不让任务失败。只改上传副本，`audio.m4a` 和时间轴不变（87 分钟会议逐样本对齐，偏移 0）。全程流式：分轨解码成临时 raw float 后 mmap，按 8s 一块处理；87 分钟会议耗时 14s、峰值内存占用 50MB。
**移植时补的坑：滞后连续性校验**。单测里两条**互不相关**的合成轨被误判出 10% 的「麦克风晚 420ms」——8s 窗口在 ±1.5s 里搜 297 个滞后，偶然相关到 0.45 并不难；误检会压掉真实内容。对策：某个窗口的滞后，必须在 ±3 个窗口（±6s）内有 ≥2 个窗口与它相差 ≤40ms 才认（真实回声路径的延迟是连续的，偶然峰值的落点是随机的）。已送 MOSS 的 4 段输出和改动前相差 −29～−51 dB（D 段那 4% 的「麦克风晚 1000ms」被正确去掉）。
**验证**：①Swift 输出和 Python 原型逐样本相差 −43～−50 dB；②单测 `TrackDedupTests` 4 条（独立两轨 → nil；系统轨晚 250ms、麦克风晚 70ms 都认得出；副本被压、本人声音保留 ±1 dB）；③全库 81 场带分轨的录音只做检测：Python 判为重复（>50% 窗口相关 >0.5）的约 30 场全部检出，滞后、方向一致；Python 判为 0% 的里只有 2 场检出少量（7%、4%，滞后稳定在 60–90ms 的外放回声），其余都是「无跨轨重复」。④端到端（`moss-bench --mic --sys`，走生产路径「去重 → VAD → 归一 → MOSS」，07-31 3120s 片段）：重复句 64 对 → 1 对（只剩 1 处 1 秒的残片），主讲人 210s 归为同一人，和系统轨单独跑（214s）一致。调试命令：`resound track-dedup <mic> <sys> [--out]`、`resound moss-bench <audio> [--mic --sys]`。
**未做**：回放用的 `audio.m4a` 仍有重音（另行决定是否也用去重混音）；已入库的约 30 场重复会议要重转才会受益（retranscribe 会删 `diarization.json` 并重跑说话人识别，需等声纹 session 结束后再定）。

## 录音浮窗拖不动（2026-11-05）
- **现象**：录音浮窗药丸按住拖不动（停止按钮能点）。
- **根因**：浮窗靠 `isMovableByWindowBackground` 拖窗，但 macOS 27.2 上 SwiftUI `NSHostingView` 把药丸上的 mouseDown 全部吞掉，AppKit 的背景拖窗收不到；在药丸背后垫 `NSViewRepresentable`（`mouseDownCanMoveWindow` / `performDrag`）同样收不到 mouseDown。
- **对策**：药丸加 SwiftUI `DragGesture(minimumDistance: 2)`，每次把窗口移动「当前位置 − 按下位置」（窗口坐标）；窗口自身位移会让下一事件的窗口坐标同步回退，故无需全局光标。拖完 `saveFrame` 记位置。
- **验证**：同结构独立程序用 `NSWindow.sendEvent` 发事件（终端无 CGEvent 发送权限）：拖 (+200,−100) → 窗口移动 (+200,−100)，拖后单击停止按钮照常触发、窗口不动。真实鼠标拖动由用户在打包后确认。

## 踩坑：Meet 检测再次静默失效——同 bundle id 的第二个 Chrome 实例（2026-11-09）
**现象**：开着 `https://meet.google.com/meet/abq-bbqr-roz` 的会，麦克风占用中，仍不弹「开始录音」。
**取证**：URL 正则早已兼容 `/meet/`（非上次的坑）。`ps` 看到两个 Chrome：日常 Chrome（pid 66290，会议窗口在此）+ 当天 14:27 起的爬虫 Chrome（`--user-data-dir=~/.cn_scraper_login_dianping --remote-debugging-port`）。`tell application id "com.google.Chrome" to count windows` 返回 **0**——`application id` 解析到了零窗口的爬虫实例；爬虫退出后立刻变回 1。同 bundle id 多实例时 AppleScript 只能寻址其中一个，真正开会的实例根本没被问到，零报错。
**修**：[MeetWatcher.browserTabs()](../Sources/ResoundCore/MeetWatcher.swift) 弃 NSAppleScript，改 ScriptingBridge `SBApplication(processIdentifier:)` 按 pid 遍历 `NSRunningApplication.runningApplications(withBundleIdentifier:)` 的每个实例；每级 KVC 先 `responds(to:)`（键不存在会抛 ObjC 异常，Swift 接不住会崩）；tabs 用批量 getter（每窗每属性 1 个 Apple event）；`timeout` 5s 防挂死实例卡住轮询。只寻址已运行进程，不会拉起浏览器（保留原 `is running` 语义）。
**验证**：`swift build` + CalendarLinkTests 19 条过（新增 `firstMeeting(in:)` 断言）；起第二个 Chrome 实例（独立 user-data-dir）同时在跑时，worktree 版 `resound watch-meet` 正确检出该会议与会议名。注：这次自起的第二实例下旧路径恰好解析到了原实例（返回 1），——更正：那个「1」其实是新实例的 about:blank 窗口，旧版 App 随即连续两轮读不到会议、触发 `.ended` 自动停录，把用户进行中的会议录音切成两段（17:14:56 停、17:15:06 用户手动续上，丢约 10s）。**教训：在用户录音期间做会影响检测输入的实测（起浏览器实例、改标签）会直接触发自动停录——这类验证必须等录音结束。** 会后（18:25）入库完成后重打包替换 App，确认包内链接 ScriptingBridge。**未验证**：新包对真实会议的弹窗（需下一场 Meet）。

## 踩坑：MOSS 转写连续超时——线上 Modal 部署停在 07-22，只要 L4（2026-11-12）
**现象**：「AI-Native Delivery: Progress & Blockers」（52min，切 3 片）两次都在提交后整 1 小时报 `MOSS 推理超时（>3600s）`。
**取证**：Modal 日志 21:36–21:46 只有客户端 `GET → 202` 轮询、没有推理容器；容器 22:04 才起来（客户端 21:46 已放弃）——是**排队等 GPU**，不是推理慢/挂。`modal app history moss-transcribe` 显示用户 workspace（wynne2chan）最后部署是 **2026-07-22 v5**：11-01 的 `gpu=["L4","A10G"]` 备选卡型（7b6c932，Pino 在自己 workspace 部署过）和 07-29 的服务端降级解析**都没上线**，线上只要 L4，L4 荒时一直排队。
**修**：重新 `modal deploy Sources/ResoundCore/Resources/moss_modal.py` → v6（22:41，endpoint/密钥不变）。重试后 GPU 3 分钟内就位（中途一次 preemption，Modal 自动用同输入重跑），23:13 转写完成。
**部署踩坑**：系统 python3 是 3.9，`str | None` 注解在本地解析就挂（未上传，线上未受影响）→ 用 `uv venv --python 3.12`；modal 客户端 1.6.4 在本机网络报「Could not connect to the Modal server」，1.2.6 正常 → 固定 `modal==1.2.6`。
**连带**：转写成功后建索引时 aihubmix `qwen3-embedding-8b` 返回 400 `no_available_channel`（服务商临时无通道，客户端已有 5 次退避重试仍失败）；几分钟后恢复，App 重试走「已入库只补索引」路径，不重跑 MOSS。
**模型版本现状**：HF 权重自 07-08 未变；`from_pretrained` 未锁 revision，每次冷启动跟随 HF main（volume 已有最新 `10304d9`）；镜像里的 GitHub 推理包/transformers 冻结在 07-22 构建时。用户决定**暂不**加版本锁定和定期更新检查。
**教训**：改了 `moss_modal.py` 不等于线上生效——提交后必须在用户自己的 workspace 重新部署，并用 `modal app history` 核对线上版本。

## 录音时实时转录 + 英文译成中文：从 GuGu 移植（2026-12-22）
**是什么**：录音时浮窗第二行实时显示最新说的话，可展开成转录列表；可选「英文译成中文」。只供会上参考——不保存、不分说话人，会后完整转写不变。来源是 GuGu（Resound 引擎已并入 GuGu）的三个提交：8e4d31a（实时转录）、2fdede1（模型下载改走普通 HTTP，进度才会动；报错不取进度条残片）、a604349（翻译 + 自适应停顿规则）。
**沿用 GuGu 的选型与评测结论**（这次没重测）：
- ASR：`mlx-community/Qwen3-ASR-0.6B-8bit`（mlx-audio 0.6.12），Python 旁路进程，stdin 收 16 kHz int16，stdout 出 JSON 行（draft / line）。每 2 s 重转一次开放窗口出 draft；中英混说时英文词召回约 61%，纯英文（Earnings-21）WER 约 12%。热词 = vault 词表的规范词；上一段文字作 system prompt；`max_tokens` 封顶防复读。
- **自适应停顿规则**：最近一句以英文为主（英文词 /（英文词 + 汉字/1.5）≥ 0.5）且有声时，尾部静 0.35 s 就提交；否则沿用旧规则（只在 2 s 边界、尾部静 0.5 s 才提交，保中英混说整句）；12 s 强制在最后 3 s 最静处切。
- 翻译：`mlx-community/HY-MT1.5-1.8B-6bit`（mlx-lm 0.32.2），第二个旁路进程，只翻英文为主（share ≥ 0.5）的句子，不带上一句作上下文（带了会把上一句再翻一遍），流式回传；一句说完约 2 s 内出中文，多占约 1.7 GB 内存。翻译进程死了：待翻的句子标「（翻译中断）」，本场后面不再翻，转录照常。
- 运行环境：uv 建 Python 3.11 venv，装 mlx-audio + mlx-lm（钉版本），`HF_HOME` 指向自己的缓存，`HF_HUB_DISABLE_XET=1`（Xet 整文件在内存里、最后才落盘，磁盘进度一直 0%）；`ready.json` / `mt-ready.json` 记版本，版本不符即视为未就绪重跑 pip（venv 和模型保留）。
**Resound 里的落法**（Resound 没有 ResoundServe/JSON-RPC）：
- 可复用逻辑全进 ResoundCore：`LiveAsrStore`（准备运行环境）、`LiveAudio`（重采样 / 混音 / tap）、`LiveTranscriber`（旁路进程生命周期：检测到会议就预加载、开录接上、停录关 stdin 等最后一句提交和翻译收尾后才发 off、回 idle 杀掉预加载）、`LiveTranscript`（UI 侧的增量合并、浮窗第二行文字），由 App 的 `LiveTranscriptController` 驱动；`RecordingController.phase` 的 didSet 把阶段同步过去。
- `MeetingRecorder.startCapture(livePCM:)`：可选实时回调，在系统音回调和麦克风 tap 里各加一行把 buffer 交给 `LiveTap`，**写文件那条路一行没改**；不传就和以前一模一样（CLI 照旧）。
- 数据目录：`~/Library/Application Support/Resound/live-asr/`（venv + 标记 + hotwords.txt）、`.../models/hf/`。开关存 UserDefaults（`resound.toggle.liveTranscript` / `resound.toggle.liveTranslate`），列表展开状态 `resound.live.expanded`。
**和 GuGu 不一样的地方（决定）**：
- **先复制已有模型，不重下 2.4 GB**：准备模型前先看 GuGu 的缓存（`~/Library/Application Support/com.wynne.personal-assistant/meetings/models/hf/hub/`）和 `~/.cache/huggingface/hub/`，有完整快照（`refs/main` 指向的版本里有 `config.json` + `*.safetensors`、字节数 ≥ 预期 90%、没有 `.incomplete`）就把 `refs/main` + `snapshots/<rev>/` 复制过来（解开符号链接；同一卷上 APFS 是 clone，不占额外空间），先写临时目录再改名，半截复制不会被当成完整。然后**离线**跑一次 `snapshot_download` 校验，过了就不联网；不过才在线下载。venv 仍是 Resound 自己的。
- **晚到的旧录音更新直接丢**：上一场的旁路进程还在收尾时就开了下一场，旧场的 line/off 带着旧 `startedAt`，按 GuGu 的合并规则会把新一场的列表清空；控制器只收当前录音的更新。
- UI 用原生 SwiftUI：浮窗宽 420 pt，尺寸变化时**右上角不动**（停止按钮不跑位）并夹回屏幕内；列表挂在同一个 NSPanel 里药丸下方（GuGu 是另开一个 webview 窗口）。列表「跟随最新」靠内容高度判断：内容变高 = 新字（跟随中就滚到底），内容高度没变但位置变了 = 用户在滚（离底 < 24 pt 又算回到最新）；没用 LazyVStack（懒加载会在滚动时改内容高度，误判成新字）。
- 设置放在 设置 › 通用 的单独一组；运行环境「失败」只在用户点「重试」时重来，打开开关时只准备「还没准备」的部分（同 GuGu）。
**验证**：`swift test` 新增 4 个测试类共 42 条（LiveAsrStore 18、LiveAudio 3、LiveTranscriber 16、LiveTranscript 5；其中真机准备 / 真旁路进程端到端两条默认跳过，靠环境变量打开）；GuGu 的 `testPreloadThenRecord…` 用固定 sleep 300 ms 等就绪，机器忙时会偶发失败，改成等 `isReady`。可选端到端：`RESOUND_LIVE_PREPARE_DIR=<临时目录>` 实跑准备——两个模型都从已有缓存复制、离线校验通过，uv 缓存命中时 2 s 就绪；再用这个 venv 跑 `RESOUND_LIVE_ASR_PYTHON/WAV` + `RESOUND_LIVE_MT=1`（`say` 合成的 17 s 英文、句间 0.9 s 停顿）：5 句全对，音频结束到出句 p50 0.27 s，出句到首段中文 p50 0.27 s、到完整中文 p50 0.41 s。`./scripts/bundle-app.sh release` 通过。**没验证**：真实录音（麦克风 + 系统音 tap）和浮窗/列表/设置的实际观感——没启动 GUI。

## 修实时转录展开列表不自动滚动（2026-12-22）
**现象**：录音浮窗展开后，新的转录内容要手动滚动才看得到；「回到最新」按钮也不出现。
**根因**：`LiveTranscriptList` 在 ScrollView **内容**里用 PreferenceKey 上报高度/位置，在 ScrollView **外面**用 `.onPreferenceChange` 接。在 macOS 27.2.1（26.5 SDK 编译）上，它只在首次收到一次默认值 (0,0)，之后不再触发 → `scrollTo` 从不执行，`follow` 也从不变化。
**对策**：改为在内容的 GeometryReader 里直接用 `.onAppear` / `.onChange(of:)` 调 `metricsChanged`，去掉 PreferenceKey；跟随规则（离底 < 24 pt 算在最新、上滑即停）不变。
**验证**：用真实的 `LiveTranscriptList` + `RecBadgeCard` 在屏幕外的 NSPanel 里喂合成更新。改前：新句子、流式翻译、滚回底部后、收起再展开共 4 项失败；改后 6 项全过（另含：上滑后位置不动、积累多句后再展开直接在底部）。**没验证**：真实录音；`swift test`（本机没有 Xcode，缺 XCTest）。

## 修录音中途换耳机后麦克风断录、实时字幕停止（2026-12-22）
**现象**：录音中戴上蓝牙耳机，实时字幕不再更新。查正在写的临时文件：mic.caf 从那一刻起不再增长，sys.m4a 正常——**麦克风轨也断了**，界面没有任何提示。
**根因**：默认输入设备一变，`AVAudioEngine` 就自己停下并发 `AVAudioEngineConfigurationChange`，`MeetingRecorder` 没有处理，之后不再有麦克风数据；`LiveMixer` 由麦克风驱动，所以系统音也不再送去转录。断录问题早于实时转录就存在，只是以前看不出来。
**对策**：
- 麦克风部分抽成 `MicCapture`：收到配置变化通知（等 0.5 s 让蓝牙稳定）或 2 s 没有数据（每秒检查，连续无效时放宽到最多 10 s）就用新的 `AVAudioEngine` 重连，连不上会一直重试。
- `MicTrack`：文件格式固定为首个设备的格式，换设备后的数据转成它；断开的那段按 host clock 补静音，保证 `StreamingMix` 的对齐仍成立。没换设备时写盘路径不变。
- `LiveTap`：0.8 s 没有麦克风数据时，系统音单独送去转录；麦克风回来后恢复由它驱动。
**验证**：`LiveAudioTests` 新增 2 条（系统音单独送出；48k 双声道 → 16k 单声道 → 48k 切换后时长、静音段、频率都对）。本机没有 XCTest，用替身跑了同一份测试文件，5 条全过。**没验证**：真机上录音中途戴/摘耳机。

## 修录音浮窗底板来回晃（2026-12-22）
**现象**（用户录屏）：展开的浮窗里，白色底板和药丸朝左上来回滑，约 2.2 s 一个来回，列表文字不动；重启 App 后第一次录音出现，停掉再录就没有。
**根因**：红点用 `withAnimation(.repeatForever)` 启动闪烁，这个事务会带上同一次更新里的所有变化。浮窗尺寸变化（小药丸 129×64 → 展开 448×331）若正好落在同一次更新，底板的位移也被无限循环播放。列表文字在 ScrollView 里，不跟着动。录屏佐证：红点最淡时底板正好在原位，位移比例等于两个尺寸差的一半（160:133）。只有首次显示会恢复记忆的 frame，与「只在重启后第一次」吻合；但真机上两者具体怎么撞到一起没有直接抓到。
**对策**：抽出 `PulsingDot`，用 `.animation(_:body:)` 把动画限定在红点的透明度和缩放上，状态也归它自己。附带修好：转录行晚于浮窗出现时，新红点停在淡色不闪。**以后不要在会改变尺寸的视图里用 `withAnimation(.repeatForever)`。**
**验证**：离屏脚本，每种情况单独起进程，在红点 `onAppear` 时改窗口尺寸：旧代码底板位移约 144 pt，转录行晚到时红点不闪；新代码 16 种情况底板位移都是 0，红点都在闪。**没验证**：真机重启后的第一次录音。

## 麦克风改用 AVCaptureSession：第一版换耳机修复在蓝牙耳机上无效（2026-12-22）
**现象**：装上第一版修复（AVAudioEngine + 自动重连）后，用户录音中换到蓝牙耳机，21:34:30 起麦克风轨全是静音，`resound.log` 每约 1.5 s 一条 `mic: reopened`，直到停录。
**根因**（系统日志）：`AVAudioEngine.inputNode` 会把默认输入和默认输出合成一个聚合设备。蓝牙耳机每次启动都要切到通话模式，引擎判定 `iounit configuration changed > stopping the engine`；重连又新建引擎，再切一次，无限循环。第一版只用合成数据测过，没在真耳机上测，所以没发现。
**对策**：`MicCapture` 改用 `AVCaptureSession`，只打开麦克风、不碰输出。监听系统默认输入设备，换了才重连；4 s 没有数据才当作卡住（连续无效时放宽到 16 s）。`MicTrack` 按缓冲时间戳自己识别断档补静音（> 0.25 s 才补，抖动不补）。文件统一为单声道 float32。
**验证**：`LiveAudioTests` 5 条用替身跑过。**没验证**：真耳机（测试工具没有麦克风权限）。

## 实时转录浮窗可拖动改大小（2026-12-22）
**做法**：展开时拖左边、下边或左下角（有小标记），右上角固定；最小 320×120，最大 1000×1000 且不超出屏幕；松手后记住（`resound.recBadge.liveWidth` / `listHeight`），收起时只保留宽度，字号不变。
**踩坑**：① NSHostingView 作 contentView 时会自己撑大窗口（往右），要把 `sizingOptions` 设为只有 intrinsic 并把优先级降到 100，尺寸只由 `fitToContent` 决定。② 窗口变大时列表会被误判为「用户往上翻了」，可视高度要和内容位置放在同一个 metrics 里比较。
**验证**：离屏脚本跑真实的 `RecBadgePanelController`：16 项通过（各边拖动、上下限、右上角不动、记忆、收起展开、鼠标命中区域）；列表跟随 8 项通过，含改大小时跟随。**没验证**：真机手动拖。

## 真机验收：换耳机、晃动、改大小（2026-12-22）
用户装机后反馈没问题。换耳机另核对了数据：21:46–21:48 录音中换了 3 次麦克风，`resound.log` 每次只有 1 条重连，没有循环；205 s 的麦克风轨每 5 s 都有信号，没有断录。

## 暂停录音：先不做（2026-12-22）
用户决定。当时拟的方案（未定稿）：浮窗和录音条加暂停/继续，暂停的部分从录音里剪掉，忘了继续时提醒。

## 修读取浏览器窗口时闪退（2026-12-18 发生，2026-12-22 提交）
**现象**：录会议途中 App 崩溃。
**根因**：`MeetWatcher` 用 ScriptingBridge 枚举浏览器窗口时，窗口或标签页恰好关闭会抛 `NSRangeException`，Swift 接不住 ObjC 异常，整个 App 中止。
**对策**：新增 `CObjCSafe`（`RSCatchObjCException`），每个浏览器实例的读取包在里面，出异常就跳过这一轮。

## review 补修：多声道麦克风录不进去、麦克风晚出声时两轨错位（2026-12-23）
两处都是 PR 5 review 时用合成数据测出来的，不是真机上碰到的。
**① 超过 2 个声道的麦克风整场录不进去**（外置声卡、麦克风阵列）
- **根因**：`AVAudioFormat(streamDescription:)` 对 2 声道以上且没有声道布局的格式返回 nil，`LiveResampler.pcmBuffer` 把每一块数据都丢了；`MicCapture` 又因此认为没有数据，反复重连。
- **对策**：超过 2 声道时补一个 discrete 布局（反正是自己平均各声道，不需要真实布局）。`downmix` 读不了的采样格式（如 24-bit）先转成 Float32。
**② 麦克风比系统音晚 5 秒以上出声，整条麦克风轨错位**
- **根因**：`StreamingMix` 把超过 5 s 的起点差当成异常、按 0 对齐。换成 `MicCapture` 后，开录 4 s 没数据会重连，再加上蓝牙启动，真实的起点差就可能超过 5 s。
- **对策**：只要后开始的一轨起点落在先开始那一轨的时长之内（+5 s），就按真实时间补静音；超出才算两个时钟对不上，仍按 0 对齐。
**验证**：`LiveAudioTests` 新增 2 条（1/2/3/4/8 声道写进麦克风轨、24-bit 1/2/4 声道），新增 `StreamingMixTests`（两个方向各 6 种起点差）；修之前 3/4/8 声道全丢，晚 6 s 被放到第 0 秒。**没验证**：真的多声道 / 24-bit 设备。

## 开着实时转录 + 翻译开会，电脑整机卡死（2026-12-23）
**现象**：Sara 开会时电脑几乎动不了，会议一结束马上恢复。**没有在 Sara 的电脑上复现**，下面是在 M3 / 16GB 上测到的开销，不能断定是哪一条。
**① 浮窗红点一直占约 80% 的一个 CPU 核**（只要在录音就有，和实时转录无关）
- **根因**：SwiftUI 的 `repeatForever` 动画每次屏幕刷新都重画整个浮窗。
- **对策**：`PulsingDot` 改成 `CABasicAnimation`，由系统合成。复测 2%。
**② 两个模型让 GPU 平均约 59%，合计约 2.8GB 内存**
- **对策（GPU）**：`live_asr.py` 每次识别花了 t 秒，之后 1.5t 秒内不刷新草稿。机器越慢、越忙，草稿越少；定稿和断句规则不变。同一段英文录音，新旧各跑 2 遍，定稿文字完全一致。
- **对策（内存）**：`LiveMemory`。启动翻译前可用内存不足 2.5GB，或者运行中连续两次（间隔 5 s）不足 1GB，或者系统内存压力到「严重」，就这一场只转录、不翻译，浮窗上说明原因。压力「警告」不算：16GB 的机器忙起来经常是警告。两个脚本另把 MLX 缓存限制在 256MB。
**③ 展开列表越长越慢**（600 句时每次刷新 50–100 ms）
- **试过没用的**：行视图 `Equatable`、20 句一段分块。时间花在整列排版上；关掉文字选择能省一半，但就不能复制了。
- **对策**：跟随最新时只排最近 100 句，顶部「显示更早的 N 句」点开看全部；往上翻时固定起点，内容不会滑动。2000 句时每次约 40 ms，CPU 约 16%。
**验证**：单测新增 4 条；用真实浮窗离屏测了 CPU、滚动跟随、点「显示更早的」。**没验证**：Sara 的电脑；真实的内存不足（只用假的判断测过流程）。同样的模型脚本 GuGu 也在用，两边要一起改。

## 浮窗「翻译」开关 + 开始翻译的内存标准改为 3.5 GB（2026-12-23）
**现象**：在 Sara 的电脑（M3 / 16GB）上，`kern.memorystatus_level` 偏宽松：早上会后 swap 用了 9.6 GB，它还是 31%（折合 4.9 GB），不会触发保护；另一次同一时间它算 7.5 GB，「空闲 + 可清除 + 文件缓存」只有 2.6 GB。
**决策**：
- 开始翻译前改看「空闲 + 可清除 + 文件缓存」，不足 3.5 GB 或内存压力高于正常就先不翻译。3.5 GB 是估算值：两个模型约 2.8 GB 加一点余量。运行中的保护不变（压力「严重」或 `memorystatus_level` 连续两次不足 1 GB）。
- 展开的列表标题栏加「翻译」开关：内存不足时可以手动打开，卡了可以随时关（翻译进程直接结束）。只影响这一场，下一场重新判断。手动打开后，运行中的保护仍然有效。
- 每次判断和开关都把可用内存写进日志，供以后调整。
**实现**：`LiveTranscriber.startTranslating` / `stopTranslating`；每个翻译进程有编号（`mtID`），已关掉的那个迟到的输出和退出不影响新的。`LiveUpdate.notice` 为空字符串表示收回提示。打开后只翻译之后的句子；关掉时还没译完的显示「（翻译已关）」。
**验证**：`LiveTranscriberTests`（含新增的开、关、再开）、`LiveTranscriptTests` 用 XCTest 替身跑通，App 编译通过。开关的上一版（基于旧 main）在真机上手动打开过一次：可用 2.8 GB，不到 1 分钟，没有卡。**没验证**：这一版装机、手动关闭、长会议、`swift test`。

## 录音中的内存保护改看可用内存和 swap（2026-12-23）
**问题**：录音中的保护还在用 `memorystatus_level`，偏宽松（swap 用了 9.6 GB 时仍报 31%），内存紧张时手动打开翻译，卡住也不会自动停。
**实测**（M3 / 16GB，同时跑两个模型 45 s，没有卡）：压力一直是「警告」，可用内存 2.0–2.4 GB，swap 读写平时低于 35 MB/s，但有一次 5 s 平均到 290 MB/s。所以「警告」、2 GB 可用、单次 swap 高峰都不能单独触发。
**决策**：录音中每 5 s 看一次，连续两次满足任一条就停掉翻译：压力「严重」；「空闲 + 可清除 + 文件缓存」不足 1 GB；压力高于正常且 swap 读写 ≥ 100 MB/s。不再使用 `memorystatus_level`。触发时把可用内存、压力和 swap 速度写进日志。
**没验证**：1 GB 和 100 MB/s 是估算值，没有在真正卡死的电脑上测过（不想把正在用的电脑弄卡）；等 Sara 的日志再调。GuGu 的录音中保护同步改了；它没有手动开关，开始翻译的标准仍是原来的宽松版。

## 会议从 GuGu 迁回 Resound：两级文件夹、关键词搜索、安装命令（2026-12-24）
**背景**：用户决定 GuGu 的 Slack 部分改由固定的 Claude 会话处理，会议回到 Resound。GuGu 独有的功能里，用户只要**两级文件夹**和**关键词搜索**；声纹认本人 /「跟我有关」、最近删除不要；说话人仍手动标注，但 GuGu 里标过的名字要完整迁过来。
**两级文件夹**：`LibraryFolder.parentId`，最多两级，规则（建、移、删）集中在 `LibraryOrganization`。删除文件夹时，里面的录音和子文件夹移到上一级（原来是回到未分类）。`library.json` 里 GuGu 写的 `migrations` 原样保留。旧版 Resound 不认识 `parentId`，改一次文件夹就会丢层级，所以**迁移后不要再开 c03e38c 及更早的包**。
**关键词搜索**：移植 GuGu 的 `KeywordQuery` + `Index.keywordSearch`（分词、BM25、短词用 LIKE、标题也参与）。问答和 MCP 检索的关键词一路换成它；向量服务没配或失败时只用关键词，不再整个报错。向量维度变化时只重建 `chunks_vec`，不再连带清掉正文和全文索引。
**录音库搜索框**：标题匹配仍按文件夹分组，下面加「转录里提到」，点开跳到那一句。纯本地，停止输入 250 ms 后查。规则是**整场要包含全部关键词**：试过「沾一个词就算」，乱输一句也出 29 场；也试过「同一段要包含全部」，口语把词拆散在相邻段落，「数据驻留 欧洲」一场都搜不到。
**安装命令**：App 在状态变化时、工作开始之前同步写 `busy.json`（pid、是否录音、后台处理数）。`install-app.sh` 在打包前和退出前各查一次；App 开着但 pid 对不上或没有文件时按「可能在录音」处理，拒绝安装。包打到 `build/install/`，不覆盖可能正在运行的 `build/Resound.app`。
**顺带修**：「移动到」浮层被下面几行的文字盖住（行没有 zIndex）。
**没验证**：真实录音过程中运行安装命令（只用替身进程和直接改状态测过）。

## 踩坑：词表「org = O」把英文词里的 O 都换成 org（2026-12-24）
**现象**：摘要里出现「CorgNDITIorgN」。词表变体原来按子串替换，11-19 加入的「org = O」把 OS 变成 orgS、OK 变成 orgK，26 场转录受影响；之后又从错词里学出了「OKR = orgK」。
**修**：`Glossary.replace` 对以英文字母或数字开头（结尾）的变体要求完整单词，中文变体仍按子串替换。代价：「Trekkings」这类带词尾的变体不再替换，需要时把完整写法加进词表。
**恢复**：删掉那两条规则；夹在英文词里的 org 改回 O（转录、摘要、索引正文和全文索引）。单独的 org 分不清原来是不是 O，没动。向量没有重算。备份在 `~/Library/Application Support/Resound/backups/before-org-fix-*`。

## 界面卡顿实测 + 「改成内置 web」的结论 + Liquid Glass 改版设计稿（2026-12-25）
**问题**：用户觉得 Resound 性能差，考虑改成内置 web。
**测法**：在代码和文本数据的副本里（186 场、最长一场 3218 句）离屏渲染真实 `RootView`，release 包，统计每个动作占用主线程的时间。机器 M3 / 16GB，swap 已用 9.2 / 10 GB，两轮之间波动约 30%，只看量级。**没测**：真实鼠标操作（电脑控制没开）、录音过程中。
- **空闲没有问题**：正在运行的 App 占 47 MB、CPU 约 0%，但内存基本都被换到 swap，隔一阵再点开要先读回来。
- **整页重算是界面卡的主要来源**：`hoverId` 是 `LibraryView` 的 `@State`，`LibraryModel` 又有约 60 个 `@Published`，鼠标划过一行或任何状态变化都会重算整页。文件夹全展开时每次中位 22–44 ms，全折叠时 8–15 ms；60 Hz 一帧是 16.7 ms。
- **侧栏行不是懒加载**：每个文件夹是一个 `VStack`，里面的行一次全建。副本里改成 `Group` 后，打开录音库的主线程占用从 369–539 ms 降到 209–470 ms，全展开时每次重算降到 15–18 ms。有帮助，但不够，还要把悬停状态下放到行、拆小 model。
- **切页**：文档 271 ms、模板 318 ms、设置 471 ms（首次）。
**WebView 对照**（只放同样的列表和 3218 句转录，没有业务代码）：四个进程合计约 181 MB，原生整个 App 约 70–80 MB；冷启动加载 3.1–4.3 s；滚动时脚本加排版约 2 ms（不含绘制，不能和原生数字直接比）。
**结论（建议，待用户确认）**：不改 web。长列表 web 确实更顺，但内存翻倍，这台机器缺的正是内存；录音、转录、模型的开销不会变；Liquid Glass 也只有原生控件才有。
**改版设计稿**：https://claude.ai/artifact/5SXLm9CupzmWgKyErvqjQn （用户看过，喜欢）。玻璃只用在侧栏、工具栏、播放条和浮窗，正文保持不透明。去掉 Ask Resound 和 Documents；会议页右侧显示日历信息（现在只存在 `calendar.json`，界面上没有）和「补充说明」文本，两者都交给 agent；模板移进设置。
**注意**：`glassEffect` 需要 macOS 26，项目最低支持 macOS 14，旧系统要退回普通材质。

## Liquid Glass 改版实施 + 界面卡顿修复 + 补充说明（2026-12-25）
**范围（用户定）**：按设计稿原生实施，不改 web；去掉 Ask Resound、Documents、「向本场提问」；旧数据保留。
- **旧数据没有动**：vault 里的 `documents/`、索引里的文档、`rec-chats.json` 等聊天记录、外部 MCP 来源和令牌都还在，只是 App 不再读。CLI 的 `ask` / `import-doc` / `mcp sources` 等命令保留。
- **外部 MCP 接入（Notion / Jira 链接挂到录音）一起去掉**：它只为文档功能服务。Agent 自己能连这些工具，链接写进补充说明就行。
**补充说明**：每条录音一个 `note.md`（事实源，契约 §3.11）。停止输入 0.6 秒后写盘，切换录音和退出时立即写；写完 20 秒才推 git，免得每停顿一次就多一个 commit。摘要自动当背景；MCP `get_recording` 单独一节返回，列表和搜索结果带 `has_note`。合并录音时拼到新录音。MCP 去掉 `get_document`；转录改成每句带时间和说话人。
**日历**：右侧显示已关联的日程；没关联上的可以在 App 里手动选（前后 12 小时内的日程），以前只能用 CLI。
**卡顿修复**：`LibraryModel` 从 `ObservableObject` 改成 `@Observable`（视图只跟踪自己读过的属性）；悬停状态放到每一行自己身上；文件夹和录音拍平成一个 `LazyVStack`；会议页拆成小视图，转录行按值比较。同样的数据和测法（186 场、最长 3218 句，release，离屏）：

| 动作（文件夹全展开） | 改前 | 改后 |
|---|---|---|
| 任何状态变化 / 播放状态变化 | 22–44 ms | 3–4 ms |
| 转录滚动 120pt（中位） | 15–28 ms | 8–9 ms |
| 打开转录标签 | 288 ms | 68–163 ms |
| 打开录音库 | 369–539 ms | 444–723 ms |
| 切换到另一场 | 171–189 ms | 98–130 ms（启动后第一次 390–460 ms） |

「改前」那一行测的是整页失效，改后没有对应的操作，用播放状态变化代替，不是严格的同一个动作。打开录音库没有变快，多出来的是右侧信息栏和玻璃。首次打开设置窗口约 430 ms。机器当时负载很高（load 40 左右），只看量级。
**玻璃的坑**：`Glass.tint` 不会让玻璃更不透明，浅色主题的浮窗压在深色窗口上时文字看不清；要在玻璃上面另铺一层底色（`Palette.panelTint`）。系统输入框的占位文字切换深浅色后不变色，改用自己画的 `PlainField`。
**列表顺序**：侧栏按设计稿改成最新的在最上面（原来最新的在最下面）；`listRecordings` 仍是升序。
**验证**：编译通过；129 项单测，127 项通过、2 项按环境跳过；假数据离屏截图看过深色 / 浅色、窄窗口、空状态、查找、合并、弹窗、设置各页和浮窗。有一轮截图是空白，当时用户锁了屏，解锁后同样的代码重拍正常。**没验**：真实鼠标操作（悬停、拖拽、右键菜单）、真实录音时的浮窗和它的 WindowServer 开销、macOS 26 以下的材质退回。

## 浅色主题对比度整体排查（2026-12-25）
**现象**（用户反馈）：浅色下「摘要 / 转录」分不出选中哪个。
**根因**：玻璃浮在白色正文上几乎是纯白，选中的格子也是半透明白。之前的截图窗口没有激活，玻璃偏灰，没看出来。
**改动**
- 选中状态统一成橙色浅底 + 橙色字（分段切换、工具栏按钮、转写后端切换），和侧栏选中行一致。
- 浮在正文上的玻璃控件（分段、工具组、查找条、播放条）用 `controlGlass`：多铺一层底色和细边（`Palette.control`）。
- 新增 `Palette.track`：关着的开关、没勾的方框、进度条轨道，按色值算和正文背景至少 3:1（原来 1.35:1）。
- 小字颜色整体加深（浅色）/ 提亮（深色）：绿色状态字 3.3 → 6.0，三级灰字 4.6 → 5.6。
- 输入框占位文字全部用 `PlainField`；系统弹出按钮跟着主题色走会变成白字白底，用自己画的 `MenuPill`。
**以后看界面截图要用激活窗口的样子**：未激活的窗口玻璃偏灰，会盖住对比度问题。
**验证**：按激活窗口的样子离屏截图看过深浅两套；编译 + 129 项单测（2 项跳过）。

## 会议检测支持 ego lite，并且不再只看默认浏览器（2026-12-31）
**现象**（用户反馈）：在 ego lite 里开会没有检测到，换回 Chrome 才行。
**根因**（两层）：① `com.citrolabs.ego.lite` 不在支持名单里，被当成不支持的浏览器；② ego lite 的标签标题字段是 `name`（`title` 只是同义词，ScriptingBridge 不认），原来的代码读不到 `title` 就跳过整个窗口，所以只加名单仍然检测不到，而且没有任何提示。
另外检测只看系统默认浏览器：默认是 ego lite 时，在 Chrome 里开会也会漏掉。
**对策**（[MeetWatcher](../Sources/ResoundCore/MeetWatcher.swift)）
- 名单加 ego lite；标题先找 `title` 再找 `name`，都没有也照样认会议，只是没有会议名。
- 默认浏览器一直查；麦克风被占用时再查其他正在运行的已知浏览器。这样平时不会因为开着别的浏览器就弹自动化授权。
- 名单外的默认浏览器，只要自带脚本字典（`OSAScriptingDefinition`）就试着读，新的 Chromium 分支不用再改代码。
- 名单用完整 bundle id，不用前缀：Chrome 网页应用的 id 是 `com.google.Chrome.app.*`，按前缀会给每个网页应用都弹一次授权。
**验证**：132 项单测（2 项按环境跳过）；用网址形状相同的本地测试页，`watch-meet` 在 ego lite 和 Chrome 里都认出来，会议名正确，关掉页面后不再报。**没验**：ego lite 里的真实会议，以及 App 对 ego lite 的首次授权弹窗。

### 补：浏览器的自动化授权弹窗自己消失（2026-12-31）
**现象**：装上后 ego lite 的授权弹窗约每 10 秒出现一次，停 5 秒就消失，几乎点不到。
**根因**：弹窗跟着触发它的那次 Apple Event 走，读标签的超时是 5 秒，超时弹窗就关。以前换新浏览器也有这个问题。
**对策**：`AutomationAccess` 先用 `AEDeterminePermissionToAutomateTarget` 查授权；没授权就在单独线程里问，弹窗一直等到用户回答，同一个浏览器同时只问一次。
**坑**：某个浏览器的弹窗开着时，它不处理任何 Apple Event，连「只查不问」的调用也会一直卡住（第一版因此让所有浏览器的检测都停了）。所以查询也放到单独线程，最多等 2 秒，等不到就跳过这个浏览器。
**验证**：134 项单测（2 项按环境跳过）；ego lite 的弹窗真实开着时，Chrome 里的测试页照样检测到。

## MCP：读不到录音库要报错，app 更新后旧进程自己退出（2026-12-31）
**现象**：更新 Resound 后，一个早就开着的 agent 会话里 `list_recordings` 一直返回空，没有报错，看起来像录音全没了。重新连接 MCP、换成新进程也还是空。
**根因**
1. 会话里的 `resound-cli mcp serve` 从 app 更新前就在跑，程序文件已被删除。它一读「文稿」文件夹，macOS 查不到它是哪个程序，就拒绝（系统日志：`proc_pidpath_audittoken() failed`，接着 `deny file-read-data …/recordings`）。
2. **这个拒绝会连累整个会话**：权限按启动它的 claude 进程算，被拒一次后，同一会话里新起的 MCP 也被拒，系统不再重新查。用两个临时会话重现过：只起新进程的能列出 188 场；先让旧进程读一次的，新进程也是 0 场。只有重开会话（换掉 claude 进程）才恢复。
3. 没有权限时遍历文件夹得到的是空结果，代码把它当成「没有录音」。
**对策**
- `MCPServerRunner.checkReadable`：三个工具读录音库前先确认能列出文件夹，读不到就报错。录音库能读、但还没有录音，仍然返回空列表。
- `ExecutableWatch`：程序文件一旦不在原位，就不再读录音库，直接回「刚更新，请再调用一次」；新文件到位、并且 2 秒内没有调用在跑，就退出。文件暂时不在时不退出（这时重启会找不到程序）。
- `scripts/install-app.sh`：新版放好之后、旧文件删除之前，先结束旧的 MCP 进程。这样没有上面这套逻辑的旧版进程也不会连累会话。
**验证**：138 项单测（2 项按环境跳过）；真实的 `claude -p` 会话在替换前后各调一次，第二次自动重连；在独立权限的临时会话里用真录音库（只读）演练：走安装脚本（装到临时目录）、不走安装脚本直接替换，新进程都能列出 188 场。**没验**：Codex 会不会自动重连。
