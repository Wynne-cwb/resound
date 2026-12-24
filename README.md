<div align="center">

<img src="assets/AppIcon.png" alt="Resound" width="120" />

# Resound

**Turn every conversation into searchable personal memory.**

A native macOS (Swift / SwiftUI · Apple Silicon) personal wiki:
record → transcribe → diarize → chunk & index → search & ask, end to end.

![platform](https://img.shields.io/badge/platform-macOS%2014%2B-black)
![arch](https://img.shields.io/badge/arch-Apple%20Silicon-orange)
![swift](https://img.shields.io/badge/Swift-6%20(lang%20mode%205)-f05138)

**English** · [简体中文](README.zh-CN.md)

</div>

---

Resound records your meetings and one-on-ones, turns them into speaker-labeled,
timestamped, sentence-level transcripts, generates structured meeting notes, and
chunks and indexes everything — so you can query your own knowledge base in
**natural language and get answers with citations and dates**.

It gets to know you the more you use it: name a speaker once and the same voice is
recognized automatically next time; add your team's jargon to the glossary and the
transcripts stop getting it wrong.

> [!NOTE]
> Resound itself is a **pure implementation that contains no personal data**. Your
> audio, transcripts, and annotations all live in a git repository (vault) that you
> designate yourself and that conforms to the [data contract](docs/data-contract.md).

## Features

- **Meeting recording** — One click captures your mic + the other side of a Google Meet call (dual-track capture via ScreenCaptureKit; both tracks are aligned by true start time, mixed for archival, and **kept as separate tracks**. When one track carries a delayed copy of the other — a colleague in the same room whose laptop sends your voices back through Meet, or the call's audio replayed by a speaker into your mic — the copy is **suppressed before transcription**, so the echo doesn't turn into a phantom second speaker repeating every sentence). When a Meet call is detected it pops a screen-level prompt; you can set it to **auto-start on meeting begin / auto-stop on meeting end** (or surface a one-click confirmation panel), no manual steps needed. While recording, a small **draggable on-screen indicator** (pulsing dot + elapsed time + stop button) floats above other apps so you always know you're recording and can stop in one click — even when the main window is hidden. Toggle it in **Settings › General › Recording indicator**. Stopping only takes the seconds needed to align and mix the two tracks — **transcription then runs in a background queue** (up to two at a time on cloud backends, one at a time locally), so you can **start recording the next meeting immediately** instead of waiting for the previous one to finish transcribing. Queue and transcription progress show at the top of the library, and audio survives quitting mid-queue: it's picked back up on the next launch, retryable in one click — and a retry resumes into the same recording, so a meeting is never ingested twice.
- **Live transcript while recording (optional)** — Turn on **Settings › General › Live transcript while recording** and the recording indicator widens to show the newest words as people speak (a local model, [Qwen3-ASR-0.6B](https://huggingface.co/mlx-community/Qwen3-ASR-0.6B-8bit) via mlx-audio, on your Mac; your glossary is passed as hotwords). The sentence still being spoken shows lighter; a chevron next to stop expands a scrolling transcript under the indicator (`mm:ss` + text, follows the newest line, "back to latest" once you scroll up); drag its left or bottom edge or the bottom-left corner to resize it, and the size is remembered. With **English → Chinese** on, English-dominant sentences get a streamed Chinese line underneath ([HY-MT1.5-1.8B](https://huggingface.co/mlx-community/HY-MT1.5-1.8B-6bit) via mlx-lm, about 2 s after a sentence ends; ~1.7 GB more memory) and the indicator shows Chinese-readable text. It is for reading along in the meeting only: nothing is saved, there are no speaker labels, and the full transcription after the meeting is unchanged. The first time, Resound sets up a Python 3.11 environment with [uv](https://docs.astral.sh/uv/) and fetches the models (~1 GB + ~1.5 GB; reused from an existing Hugging Face cache on the Mac when present) under `~/Library/Application Support/Resound/live-asr` and `models/hf`; progress and retry are in Settings. If the local model stops, the recording carries on.
- **Transcription** — Two cloud backends: **MOSS (recommended)** and online whisper. MOSS ([MOSS-Transcribe-Diarize](https://github.com/OpenMOSS/MOSS-Transcribe-Diarize), Apache-2.0) is an end-to-end joint "transcription + diarization" model — who-said-what comes out in a single pass, with speaker attribution notably stronger than stitched pipelines. Settings offers **one-click deployment to your own Modal account** (effectively free within the monthly credit). Transient cloud failures (5xx / malformed responses) are **retried automatically per submission** (up to 3 times with backoff; in chunked mode only the failed chunk is resubmitted); if it still fails, the task **fails explicitly and can be retried** — never a silent downgrade to a worse transcript. A dropped network never fails the job either: it pauses ("waiting for network") and resumes on the same server-side job once you're back. The whisper path defaults to online `whisper-large-v3-turbo` (fast). Before upload, silero VAD **trims long silences/noise** (cutting whisper's "thanks for watching"-style hallucinations and saving tokens, with timestamps mapped back to the original timeline), then applies **windowed adaptive loudness normalization** (rescues both all-quiet recordings and quiet-start/loud-rest ones). For meeting recordings, **cross-track dedup** runs before upload: it tracks the delay between mic and system audio window by window (both directions, up to ±1.5s, following drift and jumps), keeps the cleaner copy and softly attenuates the other (no hard cuts, so real cross-talk survives), then remixes. Measured on duplicate-heavy meeting segments, MOSS's echo-duplicated sentences dropped from 64/45 pairs to 0 and the phantom echo speaker disappeared; meetings without duplicates (e.g. headphones) are sent unchanged. Only the transcription input changes — the archived `audio.m4a` stays as recorded. On the whisper path each track is transcribed independently and merged by timestamp with dedup. After transcription: Traditional→Simplified normalization + glossary correction + **LLM proofreading** (fixing homophone typos and misheard English proper nouns).
- **Speaker diarization** — Sortformer neural segmentation (running on the Apple Neural Engine) → silero VAD to drop silence → CAM++ voiceprints → match against the enrollment library for real names; clusters are merged when voiceprints are close, with naming kept mutually exclusive to prevent mismatches; the match gate is calibrated on real recordings (similarity ≥0.70 and at least 0.10 above the runner-up, no auto-naming with under 6s of voiced evidence), so unenrolled people stay anonymous ("Speaker N") instead of being mistaken for someone enrolled. For recordings linked to a calendar event, the invite list is used as a reference: invited people pass the normal gate, anyone not invited needs a stronger match (≥0.80) — not excluded outright, since people often join via a forwarded link or a room device. Attendee names are matched by nickname / first name / email prefix, and the cases that still don't line up (e.g. a voiceprint named "Tao" vs. an invite that is only an email) are learned from past linked meetings. Name a voice once and its voiceprint is remembered, recognized automatically across recordings — the more you label, the more accurate it gets.
- **AI meeting notes** — Templated summaries (general / one-on-one / team meeting / brainstorm), written into the searchable index. When a recording has **linked documents**, their full text is automatically fed in as background (with a length cap), so summaries reflect the PRD/agenda/minutes too. The **Templates page** lets you add, edit, and delete templates (placeholders include `{documents}` and `{meeting}` — the linked calendar event's title, organizer, invitees and agenda, also injected automatically when present), get AI help generating/polishing prompts, and set a default.
- **Search & Q&A** — Keyword (FTS5/BM25, falls back to keywords alone when the embedding service is unreachable) + vector recall + RRF fusion + LLM rerank + synthesis; answers come **with citations and dates**. A planner reads each question and routes it to the right shape: pinpoint facts, **digest** ("what did we cover this month"), **timeline** ("how did the migration strategy evolve"), or **compare** ("this week's vs last week's 1-on-1"). Filters compose freely — by time, **by speaker** ("what have Jerry and I discussed"), or by source — and **recency-aware** queries ("the latest plan") favor the most recent discussions. Broad reviews retrieve across your whole history (map-reduce when large), not just a handful of snippets; when a filter matches nothing it **relaxes automatically** instead of dead-ending. Citations are **source-aware** — a single answer can mix 🎙️ recordings and 📄 documents, each clickable (recordings jump to the timestamp, documents open with the cited passage highlighted). You can also **ask about a single recording** (retrieval also pulls in its **linked documents**, so the answer reflects the attached PRD/agenda/material) or **a single document** (scoped strictly to that document).
- **Documents** — Import external material alongside your recordings: meeting PRDs, minutes, compliance docs. Rich formats are parsed into searchable text using native macOS frameworks (zero dependencies): **PDF** (text layer + heading inference, with **OCR fallback for scanned PDFs**), **Word (.docx)**, **PowerPoint (.pptx)**, **HTML**, **images** (Vision OCR, Chinese + English), plus Markdown / plain text. For PDFs and images, the messy extracted text is then **auto-reformatted into clean, readable Markdown by an LLM** (semantics strictly preserved — merge broken lines, drop repeated headers/footers, rebuild tables). The real original file is archived alongside the extracted text. Each document is indexed into the same knowledge base, so it **joins recordings in global Q&A**. Documents and recordings can be **linked both ways** (manage from either side), and each document has its own metadata, tags, and "Ask this document" tab. On import, a document with no tags gets a **smart tag suggestion** (1-2 core tags, reusing existing tags where it can), shown as a list-row badge you accept or ignore.
- **Recording library** — Search over titles and transcripts (keywords, fully local; a transcript match opens at that sentence), folders with one level of subfolders, ⌘F find & replace (to fix transcription typos), click-to-jump sentence playback, and speaker preview; repeatedly fixing the same wrong word **auto-suggests adding it to the glossary** with one-click confirm. New recordings also get a **smart folder suggestion** — the LLM reads the summary and picks the best-fitting existing folder (or proposes a new one), shown as a list-row badge you confirm or ignore (nothing is moved without your OK). You can also **merge recordings** — multi-select 2 or more, concatenate them into one new recording in creation-time order and fully re-transcribe (the new title is AI-suggested and editable); the originals are moved to an archive (recoverable, not deleted).
- **External knowledge via MCP (in)** — Connect Notion, Jira / Confluence, or any MCP server (built-in OAuth 2.1 + PKCE + dynamic client registration, or API token; tokens live in the Keychain). Then **paste a document link onto a recording** — Resound fetches the content through MCP, ingests it into the same knowledge base, and it joins recordings + local docs in search, Q&A, and meeting notes. Smart degradation when a link can't be fully fetched: unconnected source → prompts you to connect; expired authorization → Resound refreshes the token automatically, and if the provider rejects it the source is flagged expired with a one-click re-authorize prompt; unknown / intranet URL or no-permission → saved as a clickable **link-only** reference. Custom sources can be remote (HTTP) or **local stdio** (a subprocess like `npx -y @org/mcp-server`, env vars stay on-device). Configure in **Settings › External MCP**.
- **Calendar linking** — Meeting recordings are linked to their Google Calendar event automatically: the Meet code is captured while recording for an exact match, read from the macOS system calendar (just sync your work Google account there — no Google API, no admin approval). The event title, attendees, agenda description and its links are stored with the recording (`calendar.json`); the recording title is replaced by the event name only while it is still the default. Past recordings can be linked in one click under **Settings › General › Link past recordings** — the time-based fallback weighs the title, the original tab title captured at recording time and whether every named speaker was invited, and leaves anything uncertain unlinked. Grant calendar access once under **Settings › Permissions**.
- **Resound as an MCP server (out)** — Expose your meeting knowledge base as a local stdio MCP server so coding agents (**Claude Code / Codex**) can query your meetings and documents — entirely on-device. One-click install writes the agent config for you (manual command provided as fallback); a global **content policy** (full / summary+link / link-only) controls how much of *external-source* documents is shared (your own recordings are always served in full). For calendar-linked recordings, `list_recordings` / `get_recording` include the meeting (event title, series, attendees, agenda description), and `list_recordings` / `search_meetings` can filter by attendee; attendee emails are omitted unless `include_emails: true`. Configure in **Settings › Resound MCP**.
- **Bring-your-own provider** — Connect to any OpenAI-compatible service (OpenAI / Claude / DeepSeek / Groq / AIHUBMIX / local Ollama / custom): chat, embedding, and transcription are each configured separately, with a one-click "Test connection" that validates live (validation state is persisted and auto-invalidated when you change the key/model). First launch has an onboarding flow; chat, embedding, and a transcription backend (MOSS cloud or online whisper) are all required. The vault path and git auto-push are also configured in-app, taking effect immediately with no rebuild.
- **Menu-bar resident** — Closing the main window doesn't quit; it stays in the menu bar ready to record anytime. Light / dark themes.

## Architecture boundaries

Resound keeps three things **physically separate** and never mixes them:

| | Contents | Location | Nature |
|---|---|---|---|
| **App** (this repo) | Swift / SwiftUI implementation | `Wynne-cwb/resound` | Program, no data |
| **Vault** | Audio / transcripts / annotations / people / notes | A git repo you configure | **Source of truth**, portable |
| **Index** | SQLite + FTS5 + sqlite-vec + voiceprint vectors | Local App Support | **Derived**, rebuildable |

> [!IMPORTANT]
> Core invariant: **delete the entire Index and the App can fully rebuild it from the Vault.**
> This decides what goes into the Vault vs. the Index — see the [data contract](docs/data-contract.md).

### Create your own vault

> [!TIP]
> In the app you don't need to do this by hand: onboarding (and **Settings › Storage › Recording library**) asks you to pick a folder, then **auto-creates the vault structure** for you (`resound.yaml`, `people/people.yaml`, `recordings/` `documents/` `notes/`, `.gitattributes` for LFS). Pick an existing vault and it's adopted as-is. The manual steps below are for CLI users or if you want to pre-configure git.

A vault is just a folder (a git repo you own) with a small, fixed structure. Scaffold a minimal one:

```bash
mkdir my-resound-vault && cd my-resound-vault && git init

# Audio goes through Git LFS (keeps the repo text-diffable and portable)
cat > .gitattributes <<'EOF'
*.m4a  filter=lfs diff=lfs merge=lfs -text
*.flac filter=lfs diff=lfs merge=lfs -text
*.wav  filter=lfs diff=lfs merge=lfs -text
EOF

# Vault config (schema versioned — keep the schema line)
cat > resound.yaml <<'EOF'
schema: resound.vault/1
vault_name: my-wiki
timezone: Asia/Singapore
default_language: en
EOF

# People registry — starts with just you; speakers get named here over time
mkdir people && cat > people/people.yaml <<'EOF'
schema: resound.people/1
people:
  - id: p_self
    name: Me
    aliases: [myself]
EOF

mkdir recordings
git add -A && git commit -m "init vault"
```

Then point Resound at this folder — in **Settings › Storage › Recording library**, or set `VAULT_PATH` in `.env` for the CLI. The app validates `resound.yaml` + `recordings/` + `people/`, reads and writes this local copy, and (if you enable git sync) commits and pushes back to your repo.

> [!IMPORTANT]
> Your vault holds your personal data (audio, transcripts, who-said-what). **Push it to a _private_ repo you own** — never a public one. The full schema for every file is in the [data contract](docs/data-contract.md).

## Getting started

### Prerequisites

- macOS 14+ / Apple Silicon
- Swift 6 toolchain (Xcode 16+ or `swiftly`)
- Voiceprints depend on the sherpa-onnx static library (built locally on first use, ~hundreds of MB, gitignored)
- Optional, for the live transcript: [uv](https://docs.astral.sh/uv/) (`brew install uv`)

```bash
# 1. Build the sherpa-onnx voiceprint static library (one-time)
scripts/build-sherpa-onnx.sh

# 2. Configure keys: create .env in the repo root (see the "Configuration" table below)

# 3. Build (first run pulls FluidAudio / swift-markdown etc.)
swift build
```

### Run the CLI

```bash
.build/debug/resound doctor                      # self-check key dependencies
.build/debug/resound record                      # record → transcribe → write to vault
.build/debug/resound index                       # rebuild the search index from the vault
.build/debug/resound ask "what did last week's one-on-one cover"   # Q&A with citations
```

### Bundle and run the App

```bash
scripts/bundle-app.sh release    # output: build/Resound.app (with entitlements + ad-hoc signing)
open build/Resound.app
```

> [!TIP]
> If an old instance is still running, `open` just brings it to the front. To update the installed app, use the command below.

### Install or update the App

```bash
scripts/install-app.sh                 # build, quit the running app, replace /Applications/Resound.app, reopen it
scripts/install-app.sh --no-build      # install the bundle built last time
scripts/install-app.sh --dry-run       # only check whether it could install now
```

It **refuses to install while a recording is running** or while recordings are still being transcribed, merged, identified or summarized (the app reports this in `~/Library/Application Support/Resound/busy.json`), and also when a running app does not report its state. `--even-if-busy` overrides this and interrupts that work.

## Configuration

**Regular users (in-app):** Follow the onboarding on first launch — in **Settings › AI Services**, pick a provider preset (or go custom), fill in Base URL / API Key / model, and you're good once "Test connection" passes. You need a **chat model**, an **embedding model** (they can be from different providers), and a **transcription backend** (MOSS cloud or online whisper). Config is stored on-device at `~/Library/Application Support/Resound/providers.json`, keys never leave your machine, can be imported/exported, and changes take effect immediately.

**CLI / advanced:** You can also use a `.env` in the repo root (gitignored, **never committed**); all endpoints are OpenAI-compatible. The App reads `providers.json` first and falls back to `.env` when missing (existing `.env` users are auto-migrated on first launch). The `.env` variables:

| Variable | Purpose |
|---|---|
| `AIHUBMIX_API_KEY` / `AIHUBMIX_BASE_URL` | Embeddings (vectors); also used for online transcription by default |
| `EMBEDDING_MODEL` / `EMBEDDING_DIM` | Embedding model and dimension |
| `CHAT_API_KEY` / `CHAT_BASE_URL` | LLM (DeepSeek official, OpenAI-compatible) |
| `TRANSCRIBE_ONLINE` / `TRANSCRIBE_MODEL` | Online whisper transcription toggle and model |
| `TRANSCRIBE_API_KEY` / `TRANSCRIBE_BASE_URL` | Transcription endpoint; defaults to the Embedding one |
| `TRANSCRIBE_BACKEND` | `moss` = MOSS cloud transcription (transient failures auto-retried, then the task fails explicitly; network outages pause and resume) |
| `MOSS_SUBMIT_URL` / `MOSS_RESULT_URL` / `MOSS_API_KEY` | MOSS service endpoints and key (written automatically by in-app one-click deploy) |
| `CONTEXT_MODEL` | Per-chunk contextual enrichment (high frequency, defaults to flash) |
| `CORRECT_MODEL` | Transcription AI proofreading (defaults to flash) |
| `RERANK_MODEL` | Recall reranking |
| `ANSWER_MODEL` / `SUMMARY_MODEL` | Final synthesis / summary (defaults to pro) |

At runtime the App copies the root `.env` to `~/Library/Application Support/Resound/.env` and adds `VAULT_PATH` and `SPEAKER_MODEL`.

**Live transcript (optional, in-app):** **Settings › General › Live transcript while recording** (off by default) and, under it, **English → Chinese**. Both are stored in UserDefaults; they need [uv](https://docs.astral.sh/uv/) installed (`brew install uv`). The runtime lives in `~/Library/Application Support/Resound/live-asr/` (venv, `ready.json`, `mt-ready.json`) and the models in `~/Library/Application Support/Resound/models/hf/` (Hugging Face cache); delete those folders to start over. The two models take about 2.8 GB of memory together; when a recording starts with less than 3.5 GB available or the system under memory pressure, it is transcribed without translation and the overlay says so. The 翻译 switch at the top right of the expanded list turns translation on or off at any time, for that recording only.

## CLI commands

| Command | Description |
|---|---|
| `record` / `record-meeting` | Mic recording / dual-track meeting recording → transcribe → write to vault |
| `transcribe` | Transcribe existing audio and write to vault |
| `transcribe-correct` | Run AI proofreading over an existing transcript (fix homophone typos / terms) |
| `watch-meet` | Watch whether Chrome has a Google Meet open |
| `diarize` / `speaker-recognize` | Speaker segmentation / identify speakers via the voiceprint library |
| `speaker-identify` | Identify with enrolled voiceprints and write back (batch-fix old recordings after enrolling someone new) |
| `speaker-enroll` / `speaker-label` | Enroll a voiceprint / label an existing index in place |
| `calendar-link` | Link meeting recordings to events in the system calendar (writes `calendar.json`); `--dry-run` previews, `--id` + `--pick N` resolves an ambiguous one. Terminal processes usually lack calendar access — day to day, use **Link past recordings** in the app's Settings |
| `speaker-rebuild` | Rebuild the voiceprint library from recordings you trust (plan JSON of recording id + label→name); cross-recording consistency check drops mislabeled recordings and reports genuine/impostor score distributions; `--dry-run` reports only |
| `diarize-eval` / `diarize-compare` | Evaluate against ground truth / compare diarization approaches |
| `normalize` | Redo Traditional→Simplified normalization + alias correction over an existing transcript |
| `redate` | Fix a recording's meeting date from the date in its title |
| `normalize-audio` | Windowed adaptive loudness normalization on an audio file (debug; same implementation as the pre-transcription step) |
| `track-dedup` | Cross-track duplicate suppression of a mic/system track pair, written as the mix MOSS would receive (debug; same implementation as ingest); without `--out` it only reports the detected delays |
| `moss-bench` | Debug: run ingest's MOSS chain (VAD → normalize → MOSS) on one audio file and dump raw segments + speaker labels as JSON; never writes the vault |
| `recover-meeting` | Stream-mix leftover mic/sys temp tracks (memory-safe) to salvage a meeting lost to a crash |
| `import-doc` | Import a local document into the vault + index it (md/txt/pdf/docx/pptx/html/image; documents join recordings in Q&A) |
| `extract-doc` | Parse a document to markdown and print it (debug; no index/config needed) |
| `suggest-folder` / `suggest-tags` | Print the smart folder / tag suggestion for a recording / document (debug; for tuning the classifier prompt) |
| `retidy-doc` | Re-extract + LLM-reformat an already-imported document in place, then rebuild its index |
| `index` | Rebuild the search index from the vault (chunk → embedding → SQLite/FTS5/vec) |
| `index-prune` | Drop index entries for recordings no longer in the vault (run after archiving/deleting) |
| `llm-usage` | Per-purpose LLM request/token totals (incl. DeepSeek prompt-cache hit rate and reasoning tokens) from the local ledger `llm-usage.jsonl`; `--day 2026-10-08` to filter |
| `llm-bench` | Debug: A/B the LLM cost settings (`context` / `correct` / `plan` / `rerank`) on a real recording, read-only; results land in the usage ledger under `bench-*` |
| `search` | Hybrid retrieval (FTS5 + vector + RRF) |
| `summarize` | Generate an AI summary for a recording (writes summary.md + indexes it) |
| `ask` | Q&A: retrieve + rerank + LLM synthesis, output an answer with citations |
| `mcp serve` | Run Resound as a stdio MCP server so coding agents (Claude Code / Codex) can search your meetings & documents (usually launched by the agent, not by hand) |
| `mcp selftest` | Headless check of the MCP server tools (search/get/list) and install commands |
| `mcp sources` / `mcp fetch` / `mcp sync` | Inspect external MCP sources, resolve a pasted link, re-sync an external doc (debug for the external-sources feature) |
| `doctor` | Self-check key dependencies such as sqlite-vec |

## How it works

```
record ─► (meetings: cross-track dedup) ─► VAD gating (trim silence/noise) ─► transcribe (MOSS cloud, joint transcription+diarization / online whisper) ─► zh normalization + glossary correction + LLM proofread
   └─► diarization (MOSS: labels → CAM++ voiceprint naming; whisper: Sortformer segmentation @ANE → VAD → CAM++ voiceprints → enrollment match)
                          │
chunk ─► contextual enrichment ─► embedding ─► SQLite (FTS5 + sqlite-vec)
                                              │
ask ─► QueryPlanner (LLM extracts time range / decides qa·digest)
   └─► FTS5 + vector recall ─► RRF fusion ─► LLM rerank ─► synthesis (with citations · with dates)
```

## Tech stack

- **Local:** AVAudioEngine · ScreenCaptureKit · FluidAudio (Sortformer segmentation / silero VAD) · sherpa-onnx (CAM++ voiceprints) · SQLite (FTS5 + sqlite-vec) · optional live transcript: Python sidecars (mlx-audio Qwen3-ASR, mlx-lm HY-MT1.5) in a uv venv
- **Dependencies:** [FluidAudio](https://github.com/FluidInference/FluidAudio) · [swift-markdown](https://github.com/apple/swift-markdown) (parse only; rendering is a native SwiftUI renderer) · [swift-argument-parser](https://github.com/apple/swift-argument-parser)
- **API:** Any OpenAI-compatible service — chat / embedding / transcription can each be assigned to a different provider

## Project structure

```
Sources/
  ResoundApp/    SwiftUI App (windows / library / settings / panels)
  ResoundCore/   Core logic (transcription / voiceprints / chunking / indexing / retrieval / summaries)
  resound/       CLI entry point
  CSQLiteVec/    sqlite-vec C bridge
  CSherpaOnnx/   sherpa-onnx voiceprint C API bridge
scripts/         build-sherpa-onnx.sh · bundle-app.sh · install-app.sh · migrate-from-gugu.py
docs/            data-contract.md · DECISIONS.md · STATE.md
```

## Documentation

- [Data contract](docs/data-contract.md) — the project's foundation, followed by every module
- [Decision log](docs/DECISIONS.md) — choices, pitfalls, and completed practices
- [Current state](docs/STATE.md) — in-progress / next-step snapshot
