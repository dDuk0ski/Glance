"""
Runs the screen-QA grid through OpenRouter and logs every response raw.

For every question and model:
  - input "image" at four sizes (longest side 512, 1024, 1568, full 3024)
  - input "ocr"   (Tesseract text of the full-resolution screenshot, no image)
  - input "both"  (the 1568 px image plus the OCR text)

Images are sent as JPEG quality 80, like the app. Replies are streamed so time to
first token can be measured. Results go to results/raw.jsonl (one line per run);
rerunning skips runs already logged.

    python run.py                       # full grid
    python run.py --models anthropic/claude-haiku-5.5 --limit 5
"""

import argparse
import base64
import io
import json
import os
import subprocess
import threading
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
DATA = HERE / "data"
RESULTS = HERE / "results"
RAW = RESULTS / "raw.jsonl"
URL = "https://openrouter.ai/api/v1/chat/completions"

MODELS = [
    "anthropic/claude-haiku-5.5",   # Glance's default
    "openai/gpt-6-luna",
    "qwen/qwen3.8-flash",
    "google/gemini-3.8-flash",
    "anthropic/claude-sonnet-5.5",  # premium reference
]
CONDITIONS = [("image", 512), ("image", 1024), ("image", 1568), ("image", 0), ("ocr", None), ("both", 1568)]

# Glance's own system prompt, plus a nudge for short factual answers so they can be matched.
SYSTEM = ("You are Glance, an assistant that answers inside the MacBook notch. The answer area is small, so be concise: "
          "a few sentences unless the user asks for more. Use plain text with light Markdown (bold, inline code, short lists). "
          "The user is asking about what is on their screen. For a factual question, answer in a few words.")


def load_key() -> str:
    key = os.environ.get("OPENROUTER_API_KEY")
    env = HERE / ".env"
    if not key and env.exists():
        for line in env.read_text().splitlines():
            if line.startswith("OPENROUTER_API_KEY="):
                key = line.split("=", 1)[1].strip()
    if not key:
        raise SystemExit("Put OPENROUTER_API_KEY=... in eval/screen_qa/.env")
    return key


def ocr_text(image: Path) -> str:
    cache = DATA / "ocr" / (image.stem + ".txt")
    if not cache.exists():
        cache.parent.mkdir(exist_ok=True)
        out = subprocess.run(["tesseract", str(image), "-", "--psm", "3"], capture_output=True, text=True, check=True).stdout
        cache.write_text(out)
    return cache.read_text()


_jpeg_cache, _lock = {}, threading.Lock()


def jpeg_b64(image: Path, size: int) -> str:
    key = (image, size)
    with _lock:
        if key in _jpeg_cache:
            return _jpeg_cache[key]
    im = Image.open(image).convert("RGB")
    if size:
        im.thumbnail((size, size), Image.LANCZOS)
    buf = io.BytesIO()
    im.save(buf, "JPEG", quality=80)
    data = base64.b64encode(buf.getvalue()).decode()
    with _lock:
        _jpeg_cache[key] = data
    return data


def build_messages(item, inp, size):
    image = DATA / item["image"]
    parts = []
    if inp in ("image", "both"):
        parts.append({"type": "image_url", "image_url": {"url": "data:image/jpeg;base64," + jpeg_b64(image, size)}})
    text = item["question"]
    if inp in ("ocr", "both"):
        text = f"Text on the user's screen (from OCR):\n<ocr>\n{ocr_text(image)}\n</ocr>\n\n{text}"
    parts.append({"type": "text", "text": text})
    return [{"role": "system", "content": SYSTEM}, {"role": "user", "content": parts}]


def call(key, model, messages):
    body = json.dumps({"model": model, "messages": messages, "stream": True, "max_tokens": 2048,
                       "usage": {"include": True}}).encode()
    req = urllib.request.Request(URL, data=body, headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json",
                                                          "X-Title": "screen-qa-benchmark"})
    t0 = time.perf_counter()
    ttft, chunks, usage, err = None, [], {}, None
    with urllib.request.urlopen(req, timeout=180) as resp:
        for raw in resp:
            line = raw.decode("utf-8", "replace").strip()
            if not line.startswith("data:"):
                continue
            payload = line[5:].strip()
            if payload == "[DONE]":
                break
            ev = json.loads(payload)
            if "error" in ev:
                err = str(ev["error"])
            for ch in ev.get("choices", []):
                piece = (ch.get("delta") or {}).get("content")
                if piece:
                    if ttft is None:
                        ttft = time.perf_counter() - t0
                    chunks.append(piece)
            if ev.get("usage"):
                usage = ev["usage"]
    return {"response": "".join(chunks), "ttft_s": ttft, "total_s": time.perf_counter() - t0,
            "prompt_tokens": usage.get("prompt_tokens"), "completion_tokens": usage.get("completion_tokens"),
            "cost_usd": usage.get("cost"), "error": err}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--models", nargs="*", default=MODELS)
    ap.add_argument("--limit", type=int, default=0, help="only the first N questions")
    ap.add_argument("--workers", type=int, default=12)
    args = ap.parse_args()

    key = load_key()
    items = [json.loads(l) for l in (DATA / "items.jsonl").read_text().splitlines()]
    if args.limit:
        items = items[:args.limit]
    for it in items:                      # OCR once, up front
        ocr_text(DATA / it["image"])
    RESULTS.mkdir(exist_ok=True)
    done = set()
    if RAW.exists():
        for l in RAW.read_text().splitlines():
            r = json.loads(l)
            if not r.get("error"):
                done.add((r["id"], r["model"], r["input"], r["size"]))
    jobs = [(it, m, inp, size) for m in args.models for it in items for inp, size in CONDITIONS
            if (it["id"], m, inp, size) not in done]
    print(f"{len(jobs)} runs to do ({len(done)} already logged)")
    write = threading.Lock()

    def run(job):
        it, m, inp, size = job
        try:
            for attempt in range(6):  # back off on rate limits (HTTP 429)
                try:
                    out = call(key, m, build_messages(it, inp, size))
                    break
                except urllib.error.HTTPError as e:
                    if e.code != 429 or attempt == 5:
                        raise
                    time.sleep(5 * 2 ** attempt)
        except Exception as e:  # logged and retried on the next run
            out = {"response": "", "ttft_s": None, "total_s": None, "prompt_tokens": None, "completion_tokens": None,
                   "cost_usd": None, "error": f"{type(e).__name__}: {e}"}
        rec = {"id": it["id"], "model": m, "size": size, "input": inp, **out}
        with write, open(RAW, "a") as f:
            f.write(json.dumps(rec, ensure_ascii=False) + "\n")
        return rec

    n = 0
    with ThreadPoolExecutor(args.workers) as pool:
        for rec in pool.map(run, jobs):
            n += 1
            if rec["error"] or n % 50 == 0:
                print(f"{n}/{len(jobs)} {rec['model']} {rec['input']} {rec['size']} {('ERROR ' + rec['error'][:120]) if rec['error'] else ''}",
                      flush=True)
    print("done")


if __name__ == "__main__":
    main()
