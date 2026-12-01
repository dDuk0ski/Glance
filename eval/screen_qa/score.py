"""
Scores results/raw.jsonl.

  exact items: normalized match of any accepted answer as a whole word or phrase
               (for on/off questions, the opposite word must not appear)
  open items:  an LLM judge (a model not under test) grades the reply against the
               reference as correct (1), partially correct (0.5) or incorrect (0)

Writes results/scored.jsonl and results/judge_sample.csv (20% of open answers, for
checking the judge by hand: fill in the `human` column, then run analyze.py).

    python score.py
"""

import json
import random
import re
import time
import urllib.request
from pathlib import Path

import pandas as pd

from run import HERE, RESULTS, RAW, load_key, URL

JUDGE = "openai/gpt-5.4-mini"
SCORED = RESULTS / "scored.jsonl"
JUDGE_CACHE = RESULTS / "judge_cache.jsonl"

SYMBOLS = {"⇧": " shift ", "⌘": " cmd ", "⌥": " option ", "⌃": " control ", "command": "cmd", "opt ": "option ",
           "**": "", "`": "", "+": " ", "-": " "}


def norm(s: str) -> str:
    s = s.lower()
    for a, b in SYMBOLS.items():
        s = s.replace(a, b)
    s = s.replace(",", "")
    s = re.sub(r"[^\w$:./ ]", " ", s)
    return " " + re.sub(r"\s+", " ", s).strip() + " "


def has(text: str, phrase: str) -> bool:
    p = norm(phrase).strip()
    return re.search(r"(?<![\w$])" + re.escape(p) + r"(?![\w])", norm(text)) is not None


def exact_correct(item, response: str) -> float:
    acc = item["accept"]
    if acc in (["on"], ["off"]):
        other = "off" if acc == ["on"] else "on"
        return float(has(response, acc[0]) and not has(response, other))
    months = {"Jan": "January", "Feb": "February", "Mar": "March", "Apr": "April", "Jun": "June", "Jul": "July", "Aug": "August"}
    acc = acc + [months[a] for a in acc if a in months]
    words = ["zero", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve"]
    acc = acc + [words[int(a)] for a in acc if a.isdigit() and int(a) < len(words)]
    return float(any(has(response, a) for a in acc))


def judge(key, item, response, cache):
    ck = f"{item['id']}||{response}"
    if ck in cache:
        return cache[ck]
    prompt = (f"Question about a screenshot: {item['question']}\nReference answer: {item['answer']}\n"
              f"Candidate answer: {response}\n\nGrade the candidate against the reference. Reply with exactly one word: "
              "correct (all key facts right), partial (some key facts right, none wrong), or incorrect.")
    body = json.dumps({"model": JUDGE, "messages": [{"role": "user", "content": prompt}], "max_tokens": 600}).encode()
    for attempt in range(4):
        try:
            req = urllib.request.Request(URL, data=body, headers={"Authorization": f"Bearer {key}", "Content-Type": "application/json"})
            with urllib.request.urlopen(req, timeout=120) as r:
                out = json.loads(r.read())["choices"][0]["message"]["content"].strip().lower()
            break
        except Exception:
            time.sleep(2 * (attempt + 1))
    else:
        return None
    grade = 1.0 if out.startswith("correct") else 0.5 if out.startswith("partial") else 0.0
    cache[ck] = grade
    with open(JUDGE_CACHE, "a") as f:
        f.write(json.dumps({"key": ck, "grade": grade}) + "\n")
    return grade


def main():
    items = {json.loads(l)["id"]: json.loads(l) for l in (HERE / "data" / "items.jsonl").read_text().splitlines()}
    raw = [json.loads(l) for l in RAW.read_text().splitlines()]
    # Keep the last successful record per run.
    runs = {}
    for r in raw:
        k = (r["id"], r["model"], r["input"], r["size"])
        if not r.get("error") or k not in runs:
            runs[k] = r
    cache = {}
    if JUDGE_CACHE.exists():
        for l in JUDGE_CACHE.read_text().splitlines():
            c = json.loads(l)
            cache[c["key"]] = c["grade"]
    key = None
    out = []
    for r in runs.values():
        it = items[r["id"]]
        r = dict(r, category=it["category"], app=it["app"], answer_type=it["answer_type"])
        if r.get("error") or not r["response"]:
            r["score"] = 0.0
        elif it["answer_type"] == "exact":
            r["score"] = exact_correct(it, r["response"])
        else:
            key = key or load_key()
            r["score"] = judge(key, it, r["response"], cache)
        out.append(r)
    with open(SCORED, "w") as f:
        for r in out:
            f.write(json.dumps(r, ensure_ascii=False) + "\n")
    opens = [r for r in out if r["answer_type"] == "open" and not r.get("error") and r["response"]]
    sample = random.Random(0).sample(opens, max(1, len(opens) // 5)) if opens else []
    sample_path = RESULTS / "judge_sample.csv"
    if not sample_path.exists():
        pd.DataFrame([{"id": r["id"], "model": r["model"], "input": r["input"], "size": r["size"],
                       "reference": items[r["id"]]["answer"], "response": r["response"], "judge": r["score"], "human": ""}
                      for r in sample]).to_csv(sample_path, index=False)
    print(f"scored {len(out)} runs ({len(opens)} judged); judge sample: {sample_path}")


if __name__ == "__main__":
    main()
