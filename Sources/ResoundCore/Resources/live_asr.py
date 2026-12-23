"""Live meeting transcript sidecar for resound-engine (Qwen3-ASR via mlx-audio).

Protocol
  stdin   raw PCM, int16 little-endian, 16 kHz mono, from the start of the recording.
  stdout  JSON lines only:
            {"type":"ready"}                                  model loaded and warmed up
            {"type":"draft","start":s,"text":"..."}           the open sentence (replaced each time;
                                                              empty text clears it)
            {"type":"line","start":s,"end":s,"text":"..."}    a settled sentence
          Times are seconds of audio received so far.
  stderr  diagnostics only.
  On stdin EOF the open window is committed, then the process exits 0. Errors exit non-zero.

Every STEP seconds of new audio the open window (audio since the last commit) is re-transcribed and
sent as a draft. The pause rule is checked every TICK seconds and adapts to the language:
  - the latest text (the last draft of the open window, or the last committed line right after a
    commit) is English-dominant (english_share >= 0.5) and the window has >= 4 voiced frames: commit
    as soon as its last 0.35 s is quiet (English sentences end on short pauses);
  - otherwise the old rule: commit only on the STEP draft boundaries, when the last 0.5 s is quiet
    (keeps mixed Chinese/English sentences whole).
A window is forced at MAX_WIN seconds at the quietest point of its last 3 s.

Load: a draft is skipped while the model is resting (REST times what the last run took), so a slow or
busy Mac gets fewer drafts instead of a GPU that is never free for the call and the screen. Settled
lines and the pause rule are not affected.

Run with `python -I live_asr.py --model <hf repo id> --hotwords <file, one word per line>`.
"""
import argparse
import json
import os
import re
import sys
import threading
import time

# Keep the real stdout for protocol frames only: anything a library prints goes to stderr.
_proto = os.fdopen(os.dup(1), "w", buffering=1, encoding="utf-8")
os.dup2(2, 1)
sys.stdout = sys.stderr

SR = 16000
STEP = 2.0            # seconds of new audio between drafts
TICK = 0.5            # seconds of new audio between pause checks
MAX_WIN = 12.0        # force a commit at this window length
HOP = int(0.05 * SR)  # energy frame: 50 ms
QUIET_FRAMES = 10     # 0.5 s quiet tail commits the window (checked on draft boundaries)
FAST_QUIET_FRAMES = 7  # 0.35 s quiet tail commits an English-dominant window (checked every tick)
MIN_VOICED = 4        # voiced frames a window needs to be worth transcribing / fast-committing
FORCE_LOOKBACK = 60   # forced commit: quietest frame of the last 3 s
REST = 1.5            # after a run that took t seconds, no draft for REST * t (drafts use <= 40% of the time)
CACHE_LIMIT = 256 << 20  # bytes of freed buffers MLX may keep for reuse (unbounded by default)
CONTEXT_CHARS = 200   # previous transcript passed as the system prompt
DEBUG = os.environ.get("LIVE_ASR_DEBUG") == "1"


def debug(msg):
    if DEBUG:
        print(f"live_asr {time.monotonic():.2f}: {msg}", file=sys.stderr, flush=True)


def send(obj):
    try:
        _proto.write(json.dumps(obj, ensure_ascii=False) + "\n")
        _proto.flush()
    except BrokenPipeError:
        os._exit(0)


_CJK = re.compile(r"[\u4e00-\u9fff]")
_EN_WORD = re.compile(r"[A-Za-z]+(?:'[A-Za-z]+)?")


def english_share(text):
    """English words / (English words + CJK characters / 1.5); 0 for text with neither."""
    en = len(_EN_WORD.findall(text))
    cjk = len(_CJK.findall(text))
    return en / max(1e-9, en + cjk / 1.5)


def load_hotwords(path):
    words = []
    if not path:
        return words
    try:
        with open(path, encoding="utf-8") as f:
            for line in f:
                w = line.strip()
                if w and not w.startswith("#") and w not in words:
                    words.append(w)
    except OSError as e:
        print(f"live_asr: hotwords not read: {e}", file=sys.stderr)
    return words


class Feed:
    """Reads stdin on a thread into a growing buffer; the main loop takes audio from it."""

    def __init__(self, np):
        self.np = np
        self.cond = threading.Condition()
        self.chunks = []
        self.received = 0      # samples received in total
        self.eof = False
        self.base = 0          # sample index of buf[0]
        self.buf = np.zeros(0, dtype=np.float32)
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        raw = sys.stdin.buffer
        odd = b""
        while True:
            try:
                data = raw.read1(65536) if hasattr(raw, "read1") else raw.read(65536)
            except (OSError, ValueError):
                data = b""
            if not data:
                break
            data = odd + data
            if len(data) % 2:
                odd, data = data[-1:], data[:-1]
            else:
                odd = b""
            if not data:
                continue
            x = self.np.frombuffer(data, dtype="<i2").astype(self.np.float32) / 32768.0
            with self.cond:
                self.chunks.append(x)
                self.received += len(x)
                self.cond.notify_all()
        with self.cond:
            self.eof = True
            self.cond.notify_all()

    def wait_for(self, n):
        """Blocks until `n` samples were received or stdin closed; returns (received, eof)."""
        with self.cond:
            while self.received < n and not self.eof:
                self.cond.wait()
            return self.received, self.eof

    def _collect(self):
        with self.cond:
            chunks, self.chunks = self.chunks, []
        if chunks:
            self.buf = self.np.concatenate([self.buf] + chunks)

    def slice(self, a, b):
        """Samples [a, b) (absolute indices, a >= base)."""
        self._collect()
        return self.buf[a - self.base:b - self.base]

    def drop_before(self, a):
        """Forget audio before absolute index `a` (it was committed)."""
        self._collect()
        if a > self.base:
            self.buf = self.buf[a - self.base:]
            self.base = a


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    ap.add_argument("--hotwords", default="")
    args = ap.parse_args()

    import numpy as np

    # Start reading before the model loads, so audio from a recording that starts meanwhile is kept.
    feed = Feed(np)
    hot = load_hotwords(args.hotwords)

    import mlx.core as mx
    from mlx_audio.stt import load

    mx.set_cache_limit(CACHE_LIMIT)
    model = load(args.model)
    prev_text = [""]
    rest_until = [0.0]  # no draft before this time (time.monotonic)

    def asr(x):
        sp = None
        if prev_text[0]:
            sp = "Previous transcript: " + prev_text[0][-CONTEXT_CHARS:]
        # Always cap the output length: the model can fall into runaway repetition.
        cap = int(len(x) / SR * 10) + 20
        t = time.monotonic()
        r = model.generate(x, hotwords=hot or None, system_prompt=sp, max_tokens=cap)
        took = time.monotonic() - t
        rest_until[0] = time.monotonic() + took * REST
        debug(f"asr {len(x) / SR:.1f}s audio in {took:.2f}s")
        return (r.text or "").strip()

    def frame_energy(x):
        n = len(x) // HOP
        if n == 0:
            return np.zeros(0, dtype=np.float32)
        return np.sqrt((x[: n * HOP].reshape(n, HOP) ** 2).mean(axis=1) + 1e-12)

    # Warm up so the first real step is not dominated by compilation.
    asr(np.zeros(SR * 2, dtype=np.float32))
    send({"type": "ready"})

    step = int(STEP * SR)
    tick = int(TICK * SR)
    commit_at = 0      # absolute sample index where the open window starts
    pos = 0            # absolute sample index processed up to
    last_step = 0      # pos of the last draft boundary (a draft or a commit)
    last_draft = None  # (start, text) last sent
    latest = [""]      # latest non-empty text (draft or committed line): picks the pause rule

    def draft(start, text):
        nonlocal last_draft
        if text:
            latest[0] = text
        if last_draft != (start, text):
            last_draft = (start, text)
            send({"type": "draft", "start": round(start / SR, 2), "text": text})

    while True:
        received, eof = feed.wait_for(pos + tick)
        if eof and received <= pos:
            if commit_at >= pos:
                break
            final = True                       # stdin closed: commit what is still open
        else:
            pos = min(pos + tick, received)
            final = eof and pos >= received
        behind = received - pos >= step        # catching up: skip drafts, keep commits
        win = feed.slice(commit_at, pos)
        if len(win) < SR * 0.5 and not final:
            continue
        boundary = pos - last_step >= step
        en = frame_energy(win)
        thr = max(0.01, float(np.percentile(en, 20)) * 2) if len(en) else 0.01
        voiced = int((en > thr).sum()) >= MIN_VOICED
        fast = voiced and english_share(latest[0]) >= 0.5
        need = FAST_QUIET_FRAMES if fast else (QUIET_FRAMES if boundary else 0)
        tail_quiet = need > 0 and len(en) >= need and bool((en[-need:] < thr).all())
        debug(f"received {received / SR:.1f} pos {pos / SR:.1f} window from {commit_at / SR:.1f} "
              f"behind {behind} fast {fast} quiet {tail_quiet}")
        cut = None
        if tail_quiet or final:
            cut = pos
        elif len(win) >= MAX_WIN * SR:
            last = en[-FORCE_LOOKBACK:]
            cut = commit_at + (len(en) - len(last) + int(np.argmin(last))) * HOP
        if cut is not None:
            seg = win[: cut - commit_at]
            text = asr(seg) if int((frame_energy(seg) > thr).sum()) >= MIN_VOICED else ""
            if text:
                send({"type": "line", "start": round(commit_at / SR, 2), "end": round(cut / SR, 2), "text": text})
                prev_text[0] = (prev_text[0] + " " + text)[-2 * CONTEXT_CHARS:]
                latest[0] = text
            commit_at = cut
            last_step = pos
            feed.drop_before(commit_at)
            if pos > cut and not behind:
                draft(commit_at, asr(feed.slice(commit_at, pos)))
            else:
                draft(commit_at, "")
        elif boundary:
            last_step = pos
            if not behind and time.monotonic() >= rest_until[0]:
                draft(commit_at, asr(win))
        if final:
            break

if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception as e:  # noqa: BLE001
        print(f"live_asr: {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(1)
    sys.exit(0)
