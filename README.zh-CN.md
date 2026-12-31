<div align="center">

<img src="assets/AppIcon.png" alt="Resound" width="120" />

# Resound

**把每一场对话变成可检索的个人记忆。**

macOS 原生（Swift / SwiftUI · Apple Silicon）个人 wiki：
录音 → 转录 → 说话人识别 → 摘要 → 交给你的 agent，全链路打通。

![platform](https://img.shields.io/badge/platform-macOS%2014%2B-black)
![arch](https://img.shields.io/badge/arch-Apple%20Silicon-orange)
![swift](https://img.shields.io/badge/Swift-6%20(lang%20mode%205)-f05138)

[English](README.md) · **简体中文**

</div>

---

Resound 帮你录下会议与一对一谈话，自动转成带说话人、带时间轴的逐句文稿，
生成结构化会议纪要，并把全部内容切块建索引——之后你可以像查个人知识库一样
**在 Claude Code / Codex 里用自然语言问自己的会议**。

它会越用越懂你：给说话人命名一次，下次同一个声音自动认出；
把团队黑话加进词表，转录里就不再写错。

> [!NOTE]
> Resound 本身是**纯实现，不含任何个人数据**。你的音频、转录、标注都存在
> 你自己指定的、符合[数据契约](docs/data-contract.md)的 git 仓库（vault）中。

## 功能特性

- **会议录音** — 一键录制麦克风 + Google Meet 对方声音（ScreenCaptureKit 双路捕获；两轨按真实起点对齐后混音存档，且**分轨同时保留**。如果一条轨里是另一条轨的延迟副本——同房间同事的电脑开着 Meet 把现场声音传回来，或者扬声器外放被麦克风再收一遍——**转录前会先压掉这份副本**，回声不会变成「幻影说话人」把每句话重复一遍）；检测到 Meet（支持 Chrome、ego lite、Safari、Edge、Brave、Arc、Dia、Vivaldi，不支持 Firefox）自动弹屏级提示，可设为**会议开始自动开录 / 结束自动停录**（或弹一键确认窗），全程无需手动。录音时屏幕上常驻一颗**可拖动的小浮窗**（脉冲红点 + 计时 + 停止按钮），悬浮在其它 App 之上，让你随时知道正在录音、一键即可停——即使主窗口已隐藏也看得到。可在**设置 › 通用 › 录音浮窗**里开关。停止录音只花「对齐混音」那几秒，**转写随后在后台排队进行**（云端后端最多两条并行，本地一条一条来），所以一场会刚录完就能**立刻开始录下一场**，不必等上一场转完。排队/转写进度显示在录音库顶部；排队途中退出 App 也不丢音频——下次启动自动捞回，一键重试——重试会续写到同一条录音，同一场会不会入库两次。
- **录音时实时转录（可选）** — 打开 **设置 › 通用 › 录音时实时转录**，录音浮窗会变宽，第二行实时显示最新说的话（本地模型 [Qwen3-ASR-0.6B](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-8bit)，经 mlx-audio 在本机跑；专有词表作热词传入）。还在说的那句颜色更浅；停止按钮旁的箭头可展开浮窗下方的转录列表（`mm:ss` + 文字，自动跟到最新一句，往上翻就停下并出现「回到最新」），拖它的左边、下边或左下角可改大小，下次录音沿用。再打开 **英文译成中文**，英文为主的句子下面会流式加一行中文（[HY-MT1.5-1.8B](https://huggingface.co/mlx-community/HY-MT1.5-1.8B-6bit)，经 mlx-lm，一句说完约 2 秒出中文；多占约 1.7GB 内存），浮窗里也只显示看得懂的中文。它只供会上参考：不保存、不分说话人，会后的完整转写照旧。第一次会用 [uv](https://docs.astral.sh/uv/) 装好 Python 3.11 运行环境、准备模型（约 1GB + 1.5GB；本机已有的 Hugging Face 缓存会直接复制，不重下），放在 `~/Library/Application Support/Resound/live-asr` 和 `models/hf`，设置里能看进度、失败可重试。本地模型中途停了，录音照常继续。
- **转录** — 两种云端后端：**MOSS（推荐）**、在线 whisper。MOSS（[MOSS-Transcribe-Diarize](https://github.com/OpenMOSS/MOSS-Transcribe-Diarize)，Apache-2.0）是端到端「转录+说话人」联合模型——谁说了什么一次产出、说话人归属显著强于拼接式方案，设置里**一键部署到你自己的 Modal 账号**（免费额度内基本零成本）。云端瞬时故障（5xx / 响应异常）**按单次提交自动重试**（最多 3 次退避重试；分片模式只重跑失败的那一片），仍失败则任务**显式失败、可一键重试**——绝不静默降级成质量差一截的转录。断网也不会让任务失败：暂停（显示「等待网络」），恢复后续上服务端同一个任务。whisper 路径默认在线 `whisper-large-v3-turbo`（快）；上传前用 silero VAD **剪掉长静音/噪声**（减 whisper「谢谢观看」类幻觉、省 token，时间戳映射回原始轴）再做**分窗自适应响度归一**（整条小声、前小后大都能救）。会议录音上传前先做**跨轨去重**：按窗口跟踪麦克风轨和系统轨之间的延迟（两个方向都查，最大 ±1.5s，跟得上漂移和跳变），保留更干净的一份、软性压低另一份（不硬切，真实的抢话、插话都保留），再重新混音。在重复密集的会议片段上实测，MOSS 输出里的回声重复句从 64/45 对降到 0，幻影说话人消失；没有重复的会议（比如戴耳机开会）原样上传。只改转录输入，存档的 `audio.m4a` 保持原样。whisper 路径仍是两条分轨各自独立转录，再按时间戳合并去重。转录后繁→简归一 + 词表纠错 + **LLM 校对**（修同音错字、英文专名错听）。
- **说话人识别** — Sortformer 神经分割（跑 Apple Neural Engine）→ silero VAD 去静音 → CAM++ 声纹 → 注册库匹配真名；声纹相近时按簇合并 + 命名互斥防误配；匹配门经实测标定（相似度 ≥0.70 且比第二像的人高 0.10，有声证据 <6s 不自动命名），没注册的人落匿名「说话人N」而不是被认成别人。录音关联了日历日程时，邀请名单作参考：受邀的人照常规门限，没受邀的人要更像（≥0.80）才自动命名——不直接排除，因为常有人经转发链接或会议室设备入会。参会人按昵称 / 名 / 邮箱前缀对上声纹库里的名字，仍对不上的（比如声纹叫「Tao」、邀请里只有邮箱）会从已关联的历史会议里学出来。命名一次即记住声纹，跨录音自动认人，标得越多越准。
- **AI 会议纪要** — 模板化摘要（通用 / 一对一 / 团队会 / 头脑风暴），写入可检索索引。关联的**日历日程**和你写的**补充说明**会自动当背景一起给模型。在 **设置 › 摘要模板** 可增删改模板（占位符含 `{meeting}` 和 `{notes}`，不写也会自动纳入）、让 AI 协助生成 / 润色提示词、设默认。
- **补充说明** — 每场会议右侧有一块可以随手写字的地方：转录里没有的背景、决定的原因、相关链接、要 agent 注意什么。自动保存成录音文件夹里的 `note.md`；生成摘要时会用上，agent 读取这场会议时也会拿到。合并录音时，各场的补充说明会拼到新录音里。
- **问答交给你的 agent** — App 里不再内置聊天：在 Claude Code / Codex 里直接问会议内容（见下面「Agent 接入」）。检索用关键词（FTS5/BM25，向量服务连不上时只用关键词）+ 向量召回 + RRF 融合 + LLM 重排。命令行的 `resound ask` / `search` 仍可用。
- **录音库** — 搜标题和转录内容（关键词，全程本地；点转录里的结果直接跳到那一句）、文件夹分组（可以有一层子文件夹）、⌘F 查找替换（修转录错字）、逐句点跳播放、说话人试听；反复改同一个错词会**自动建议加入词表**，一键确认。新录音还会**智能推算文件夹**——LLM 读摘要挑最合适的现有文件夹（或提议新建），以列表角标给出，你确认或忽略（不点头绝不擅自移动）。还能**合并录音**——多选 2 条以上，按创建时间首尾相接成一条新录音并重新完整转录（新标题由 AI 建议、可改）；被合并的原录音移到归档（可恢复，不删）。
- **日历关联** — 会议录音自动关联到 Google Calendar 日程：录音时记下 Meet 会议码精确匹配，读的是 macOS 系统日历（公司 Google 账号同步过去即可，无需 Google API / 审批）。日程标题、参会人、议程描述和其中的链接存进录音（`calendar.json`）；录音标题只在还是默认名时才换成日程名。历史录音可在 **设置 › 通用 › 关联历史录音** 一键补关联——按时间兜底时会结合标题、录音时的原标签名和已命名说话人是否都在邀请里来判断，拿不准的宁可不挂。没自动关联上的，可以在会议右侧手动选日程。首次使用需授权日历（**设置 › 权限**）。
- **Agent 接入（MCP 服务器）** — 把会议知识库作为本地 stdio MCP 服务器提供给编码助手（**Claude Code / Codex**），全程在本机。一键安装会替你写好助手配置（附手动命令兜底）。`get_recording` 一次给齐**日历、补充说明、摘要、带时间和说话人的转录**；`list_recordings` / `search_meetings` 可按参会人过滤，并标出哪些会议写了补充说明（`has_note`）；参会人邮箱默认不返回（`include_emails: true` 才给）。在 **设置 › Agent 接入** 配置。
- **自带 Provider 配置** — 接入任意 OpenAI 兼容服务（OpenAI / Claude / DeepSeek / Groq / AIHUBMIX / 本地 Ollama / 自定义）：对话、向量、转写三种能力分别配置，一键「测试连接」实时验证（验证状态持久化，改 Key/模型自动失效）；首次启动有引导，对话、向量、转写后端（MOSS 云端或在线 whisper）三项均为必填。录音库路径 / git 自动推送也在应用内配，改完即时生效、无需重编。
- **原生界面** — SwiftUI + Liquid Glass（macOS 26 及以上；更旧的系统用半透明材质）：侧栏、工具栏、播放条和录音浮窗是玻璃，正文保持不透明。设置是独立窗口（⌘,）。
- **菜单栏驻留** — 关掉主窗口不退出，常驻菜单栏随时开录；浅 / 深双主题。

## 架构边界

Resound 把三样东西**物理分开**，互不混存：

| | 内容 | 位置 | 性质 |
|---|---|---|---|
| **App**（本仓库） | Swift / SwiftUI 实现 | `Wynne-cwb/resound` | 程序，不含数据 |
| **Vault** | 音频 / 转录 / 标注 / 人物 / 笔记 | 用户配置的 git repo | **事实源**，可移植 |
| **Index** | SQLite + FTS5 + sqlite-vec + 声纹向量 | 本地 App Support | **派生物**，可重建 |

> [!IMPORTANT]
> 核心不变量：**删掉整个 Index，App 能从 Vault 完整重建。**
> 这条决定了什么进 Vault、什么进 Index——详见[数据契约](docs/data-contract.md)。

### 建一个属于自己的 Vault

> [!TIP]
> 在应用内你不用手动建：首次启动引导（以及 **设置 › 存储 › 录音库目录**）会让你选一个文件夹，然后**自动创建好 vault 数据结构**（`resound.yaml`、`people/people.yaml`、`recordings/` `documents/` `notes/`、用于 LFS 的 `.gitattributes`）。选已有 vault 则原样采用。下面的手动步骤面向 CLI 用户，或想自己预先配好 git 的人。

Vault 就是一个你自己拥有的文件夹（一个 git repo），结构小而固定。最小可用的脚手架：

```bash
mkdir my-resound-vault && cd my-resound-vault && git init

# 音频走 Git LFS（让 repo 文本可 diff、可移植）
cat > .gitattributes <<'EOF'
*.m4a  filter=lfs diff=lfs merge=lfs -text
*.flac filter=lfs diff=lfs merge=lfs -text
*.wav  filter=lfs diff=lfs merge=lfs -text
EOF

# Vault 配置（schema 带版本号，保留 schema 行）
cat > resound.yaml <<'EOF'
schema: resound.vault/1
vault_name: my-wiki
timezone: Asia/Singapore
default_language: zh
EOF

# 人物注册表——先只有你自己；之后给说话人命名都记在这里
mkdir people && cat > people/people.yaml <<'EOF'
schema: resound.people/1
people:
  - id: p_self
    name: 我
    aliases: [本人]
EOF

mkdir recordings
git add -A && git commit -m "init vault"
```

然后在 **设置 › 存储 › 录音库目录** 里把 Resound 指向这个文件夹（CLI 则在 `.env` 设 `VAULT_PATH`）。App 会校验 `resound.yaml` + `recordings/` + `people/`，全程读写这份本地副本，并在开启 git 同步后 commit + push 回你的 repo。

> [!IMPORTANT]
> Vault 里是你的个人数据（音频、转录、谁说了什么）。**请 push 到你自己的「私有」repo**，绝不要用公开 repo。每个文件的完整 schema 见[数据契约](docs/data-contract.md)。

## 快速上手

### 前置条件

- macOS 14+ / Apple Silicon
- Swift 6 工具链（Xcode 16+ 或 `swiftly`）
- 声纹依赖 sherpa-onnx 静态库（首次需本地编出，约百 MB，已 gitignore）
- 可选，实时转录用：[uv](https://docs.astral.sh/uv/)（`brew install uv`）

```bash
# 1. 编译 sherpa-onnx 声纹静态库（一次性）
scripts/build-sherpa-onnx.sh

# 2. 配置密钥：在仓库根目录创建 .env（见下方「配置」表）

# 3. 编译（首次会拉 FluidAudio / swift-markdown 等依赖）
swift build
```

### 跑 CLI

```bash
.build/debug/resound doctor                      # 自检关键依赖
.build/debug/resound record                      # 录音 → 转录 → 写入 vault
.build/debug/resound index                       # 从 vault 重建检索索引
.build/debug/resound ask "上周的一对一聊了什么"     # 带引用的问答
```

### 打包并运行 App

```bash
scripts/bundle-app.sh release    # 产物：build/Resound.app（含权限声明 + ad-hoc 签名）
open build/Resound.app
```

> [!TIP]
> 旧实例还在跑时，`open` 只会切前台。更新已安装的 App 用下面的命令。

### 安装 / 更新 App

```bash
scripts/install-app.sh                 # 打包 → 退出正在运行的 App → 替换 /Applications/Resound.app → 重新打开
scripts/install-app.sh --no-build      # 用上次打好的包安装
scripts/install-app.sh --dry-run       # 只检查现在能不能装
```

**正在录音时拒绝安装**，还有录音在转写、合并、识别说话人或生成摘要时也一样（App 把状态写在 `~/Library/Application Support/Resound/busy.json`）；App 开着却读不到状态时也不装。`--even-if-busy` 会强制安装并打断这些工作。

## 配置

**普通用户（应用内）**：首次启动按引导，在 **设置 › AI 服务** 里选服务商预设（或自定义）、填 Base URL / API Key / 模型，「测试连接」通过即用。需要一个**对话模型**、一个**向量模型**（可来自不同服务商）和一个**转写后端**（MOSS 云端或在线 whisper）。配置存本机 `~/Library/Application Support/Resound/providers.json`，密钥不出本机，可导入导出，改完即时生效。

**CLI / 进阶**：也可用仓库根目录 `.env`（已 gitignore，**绝不提交**），接口均为 OpenAI 兼容。App 优先读 `providers.json`、缺失时回退 `.env`（已有 `.env` 的老用户首启会自动迁移）。下表为 `.env` 变量：

| 变量 | 用途 |
|---|---|
| `AIHUBMIX_API_KEY` / `AIHUBMIX_BASE_URL` | Embedding（向量），缺省也用于在线转录 |
| `EMBEDDING_MODEL` / `EMBEDDING_DIM` | 向量模型与维度 |
| `CHAT_API_KEY` / `CHAT_BASE_URL` | LLM（DeepSeek 官方，OpenAI 兼容） |
| `TRANSCRIBE_ONLINE` / `TRANSCRIBE_MODEL` | 在线 whisper 转录开关与模型 |
| `TRANSCRIBE_API_KEY` / `TRANSCRIBE_BASE_URL` | 转录端点，缺省同 Embedding |
| `TRANSCRIBE_BACKEND` | `moss` = MOSS 云端转写（瞬时故障自动重试，仍失败则任务显式失败；断网暂停、恢复续跑） |
| `MOSS_SUBMIT_URL` / `MOSS_RESULT_URL` / `MOSS_API_KEY` | MOSS 服务端点与密钥（应用内一键部署自动写入） |
| `CONTEXT_MODEL` | 逐 chunk contextual 增强（高频，默认 flash） |
| `CORRECT_MODEL` | 转录 AI 校对（默认 flash） |
| `RERANK_MODEL` | 召回重排 |
| `ANSWER_MODEL` / `SUMMARY_MODEL` | 最终综合 / 摘要（默认 pro） |

App 运行时会把根目录 `.env` 复制到 `~/Library/Application Support/Resound/.env`，并补 `VAULT_PATH`、`SPEAKER_MODEL`。

**实时转录（可选，应用内）**：**设置 › 通用 › 录音时实时转录**（默认关），其下缩进一行 **英文译成中文**。两个开关存 UserDefaults；需要先装 [uv](https://docs.astral.sh/uv/)（`brew install uv`）。运行环境在 `~/Library/Application Support/Resound/live-asr/`（venv、`ready.json`、`mt-ready.json`），模型在 `~/Library/Application Support/Resound/models/hf/`（Hugging Face 缓存）；想从头来就删掉这两个目录。两个模型一起约占 2.8GB 内存；开始录音时可用内存不足 3.5GB 或系统已报内存紧张，就先只转录、不翻译，浮窗上会说明；展开的列表右上角有「翻译」开关，录音中可随时开关，只影响这一场。

## CLI 命令

| 命令 | 说明 |
|---|---|
| `record` / `record-meeting` | 麦克风录音 / 会议双路录音 → 转录 → 写入 vault |
| `transcribe` | 把已有音频转录并写入 vault |
| `transcribe-correct` | 对已有转录补做 AI 校对（修同音错字 / 术语） |
| `watch-meet` | 监听浏览器是否在开 Google Meet |
| `diarize` / `speaker-recognize` | 说话人分割 / 用声纹库识别说话人 |
| `speaker-identify` | 用注册声纹识别并写回（注册新人后批量修旧录音） |
| `speaker-enroll` / `speaker-label` | 注册声纹 / 给已有索引就地打标签 |
| `calendar-link` | 把会议录音关联到系统日历里的日程（写 `calendar.json`）；`--dry-run` 预览，有歧义的用 `--id` + `--pick N` 指定。终端进程通常没有日历权限，日常用 App 设置里的「关联历史录音」 |
| `speaker-rebuild` | 从标注可信的录音重建声纹库（plan JSON 列录音 id + 标签→真名），跨录音一致性检查剔除标错的录音，并输出本人/他人分数分布供定阈值；`--dry-run` 只出报告 |
| `diarize-eval` / `diarize-compare` | 用 ground-truth 评测 / 对比说话人识别方案 |
| `normalize` | 对已有转录重做繁→简归一 + 别名纠正 |
| `redate` | 按标题里的日期修正录音的会议日期 |
| `normalize-audio` | 对音频跑分窗自适应响度归一（调试用；与转录前归一同一实现） |
| `track-dedup` | 对一对麦克风轨/系统轨做跨轨去重，输出 MOSS 实际会收到的混音（调试用；与入库同一实现）；不带 `--out` 只报告检测到的延迟 |
| `moss-bench` | 调试：对单个音频跑入库同款 MOSS 链路（VAD → 归一 → MOSS），原始段落和说话人标签写成 JSON，不写 vault |
| `recover-meeting` | 从残留 mic/sys 临时轨流式混音（内存安全）抢救卡死丢失的会议 |
| `import-doc` | 导入本地文档到 vault + 建索引（md/txt/pdf/docx/pptx/html/图片；`resound ask` / `search` 能搜到，App 里不再显示） |
| `extract-doc` | 解析文档为 markdown 并打印（调试用，无需索引/配置） |
| `suggest-folder` / `suggest-tags` | 打印某条录音/文档的智能文件夹/tag 建议（调试用，调分类器 prompt） |
| `retidy-doc` | 对已导入文档就地重提取 + LLM 重排版，并重建其索引 |
| `index` | 从 vault 重建检索索引（切块 → embedding → SQLite/FTS5/vec） |
| `index-prune` | 清掉索引里已不在 vault 的录音（归档/删目录后跑一次，去检索残留） |
| `llm-usage` | 按用途汇总 LLM 请求数/token（含 DeepSeek 缓存命中率、思维链 token），数据来自本机账本 `llm-usage.jsonl`；`--day 2026-10-08` 过滤 |
| `llm-bench` | 调试：用真实录音 A/B 对比 LLM 降耗设置（`context` / `correct` / `plan` / `rerank`），只读不写盘，结果记入用量账本的 `bench-*` |
| `search` | hybrid 检索（FTS5 + 向量 + RRF） |
| `summarize` | 为录音生成 AI 摘要（写 summary.md + 入索引） |
| `ask` | 问答：检索 + 重排 + LLM 综合，输出带引用的答案 |
| `mcp serve` | 把 Resound 作为 stdio MCP 服务器，供编码助手（Claude Code / Codex）检索你的会议与文档（通常由助手拉起，不手动跑） |
| `mcp selftest` | 无头自检 MCP 服务器的工具（search/get/list）与安装命令 |
| `mcp sources` / `mcp fetch` / `mcp sync` | 查看外部 MCP 来源、解析粘贴的链接、重新同步外部文档（外部接入功能的调试命令） |
| `doctor` | 自检 sqlite-vec 等关键依赖 |

## 工作原理

```
录音 ─►（会议：跨轨去重）─► VAD 门控(剪静音/噪声) ─► 转录(MOSS 云端·转录+说话人一体 / 在线 whisper) ─► 繁简归一 + 词表纠错 + LLM 校对
   └─► 说话人识别(MOSS: 标签→CAM++ 声纹命名；whisper: Sortformer 分割@ANE → VAD → CAM++ 声纹 → 注册匹配)
                          │
切块 ─► contextual 增强 ─► embedding ─► SQLite(FTS5 + sqlite-vec)
                                              │
提问 ─► QueryPlanner(LLM 抽时间范围 / 判 qa·digest)
   └─► FTS5 + 向量召回 ─► RRF 融合 ─► LLM 重排 ─► 综合(带引用·带日期)
```

## 技术栈

- **本地**：AVAudioEngine · ScreenCaptureKit · FluidAudio（Sortformer 分割 / silero VAD）· sherpa-onnx（CAM++ 声纹）· SQLite（FTS5 + sqlite-vec）· 可选实时转录：uv venv 里的 Python 旁路进程（mlx-audio Qwen3-ASR、mlx-lm HY-MT1.5）
- **依赖**：[FluidAudio](https://github.com/FluidInference/FluidAudio) · [swift-markdown](https://github.com/apple/swift-markdown)（仅解析；渲染是自研原生 SwiftUI 渲染器） · [swift-argument-parser](https://github.com/apple/swift-argument-parser)
- **API**：任意 OpenAI 兼容服务——对话 / 向量 / 转写三种能力可分别指派给不同服务商

## 项目结构

```
Sources/
  ResoundApp/    SwiftUI App（窗口 / 录音库 / 设置 / 弹窗）
  ResoundCore/   核心逻辑（转录 / 声纹 / 切块 / 索引 / 检索 / 摘要）
  resound/       CLI 入口
  CSQLiteVec/    sqlite-vec C 桥接
  CSherpaOnnx/   sherpa-onnx 声纹 C API 桥接
scripts/         build-sherpa-onnx.sh · bundle-app.sh · install-app.sh · migrate-from-gugu.py
docs/            data-contract.md · DECISIONS.md · STATE.md
```

## 文档

- [数据契约](docs/data-contract.md) — 项目地基，所有模块遵守
- [决策日志](docs/DECISIONS.md) — 选型、踩坑与已完成实践
- [当前状态](docs/STATE.md) — 进行中 / 下一步快照
