"""Live translation sidecar for resound-engine (HY-MT1.5-1.8B via mlx-lm): English -> Chinese.

Protocol
  stdin   JSON lines, one request each: {"seq": n, "text": "..."}; requests are handled in order.
  stdout  JSON lines only:
            {"type":"ready"}                                        model loaded and warmed up
            {"type":"zh","seq":n,"zh":"<translation so far>","done":false}
                                                                    streamed while generating (~every 0.15 s)
            {"type":"zh","seq":n,"zh":"<full translation>","done":true}
                                                                    always sent once per request, last
  stderr  diagnostics only.
  On stdin EOF the process exits 0 (after the request in progress). Errors exit non-zero.

The caller decides what to translate (English-dominant lines only). Each line is translated on its own:
passing the previous sentence as context made the model translate it again.

Run with `python -I live_mt.py --model <hf repo id>`.
"""
import argparse
import json
import os
import sys
import time

# Keep the real stdout for protocol frames only: anything a library prints goes to stderr.
_proto = os.fdopen(os.dup(1), "w", buffering=1, encoding="utf-8")
os.dup2(2, 1)
sys.stdout = sys.stderr

PROMPT = "将以下文本翻译为中文，注意只需要输出翻译后的结果，不要额外解释：\n\n"
THROTTLE = 0.15       # seconds between streamed partial results
CACHE_LIMIT = 256 << 20  # bytes of freed buffers MLX may keep for reuse (unbounded by default)
DEBUG = os.environ.get("LIVE_MT_DEBUG") == "1"


def debug(msg):
    if DEBUG:
        print(f"live_mt {time.monotonic():.2f}: {msg}", file=sys.stderr, flush=True)


def send(obj):
    try:
        _proto.write(json.dumps(obj, ensure_ascii=False) + "\n")
        _proto.flush()
    except BrokenPipeError:
        os._exit(0)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--model", required=True)
    args = ap.parse_args()

    import mlx.core as mx
    from mlx_lm import load, stream_generate
    from mlx_lm.sample_utils import make_sampler

    mx.set_cache_limit(CACHE_LIMIT)
    model, tok = load(args.model)
    sampler = make_sampler(temp=0.0)   # greedy

    def translate(text, on_partial):
        prompt = tok.apply_chat_template([{"role": "user", "content": PROMPT + text}],
                                         add_generation_prompt=True, tokenize=False)
        # Cap the output: a runaway generation must not hold up the lines behind it.
        cap = len(text.split()) * 4 + 40
        out = ""
        last = 0.0
        t = time.monotonic()
        for r in stream_generate(model, tok, prompt=prompt, max_tokens=cap, sampler=sampler):
            out += r.text
            now = time.monotonic()
            if on_partial and now - last >= THROTTLE:
                partial = out.strip()
                if partial:
                    last = now
                    on_partial(partial)
        debug(f"translated {len(text)} chars in {time.monotonic() - t:.2f}s")
        return out.strip()

    # Warm up so the first real line is not dominated by compilation.
    translate("Warm up.", None)
    send({"type": "ready"})

    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        try:
            req = json.loads(raw)
            seq = int(req["seq"])
            text = str(req.get("text") or "").strip()
        except (ValueError, KeyError, TypeError) as e:
            print(f"live_mt: bad request ignored: {e}", file=sys.stderr)
            continue
        sent = [""]

        def partial(zh, seq=seq):
            if zh != sent[0]:
                sent[0] = zh
                send({"type": "zh", "seq": seq, "zh": zh, "done": False})

        zh = translate(text, partial) if text else ""
        send({"type": "zh", "seq": seq, "zh": zh, "done": True})


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(130)
    except Exception as e:  # noqa: BLE001
        print(f"live_mt: {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(1)
    sys.exit(0)
