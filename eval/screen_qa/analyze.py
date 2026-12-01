"""
Tables and plots from results/scored.jsonl.

    python analyze.py    # writes results/*.csv and results/*.png, prints the summary
"""

import json

import matplotlib
import pandas as pd

matplotlib.use("Agg")
import matplotlib.pyplot as plt

from run import RESULTS

EXCLUDE = ["google/gemini-3.8-flash"]
SIZE_NAME = {512: "512", 1024: "1024", 1568: "1568", 0: "full"}


def label(row):
    if row["input"] == "image":
        return f"image {SIZE_NAME[row['size']]}"
    if row["input"] == "both":
        return "image 1568 + OCR"
    return "OCR text only"


def main():
    d = pd.DataFrame([json.loads(l) for l in (RESULTS / "scored.jsonl").read_text().splitlines()])
    # Failed calls (rate limits) are missing data, not wrong answers. Gemini was dropped:
    # OpenRouter rate-limited it to too few completed runs.
    attempted = len(d)
    d = d[d.error.isna() & d.response.astype(bool) & ~d.model.isin(EXCLUDE)].copy()
    d["condition"] = d.apply(label, axis=1)
    d["short"] = d["model"].str.split("/").str[1]
    order = ["image 512", "image 1024", "image 1568", "image full", "OCR text only", "image 1568 + OCR"]

    acc = d.pivot_table(index="short", columns="condition", values="score", aggfunc="mean")[order] * 100
    acc.round(1).to_csv(RESULTS / "accuracy_model_condition.csv")
    cat = d[d.condition == "image 1568"].pivot_table(index="short", columns="category", values="score", aggfunc="mean") * 100
    cat.round(1).to_csv(RESULTS / "accuracy_model_category_1568.csv")
    inp = d[d.condition.isin(["image 1568", "OCR text only", "image 1568 + OCR"])] \
        .pivot_table(index="app", columns="condition", values="score", aggfunc="mean") * 100
    inp.round(1).to_csv(RESULTS / "accuracy_app_input.csv")

    ok = d[d.error.isna() & d.response.astype(bool)]
    perf = ok.groupby(["short", "condition"]).agg(
        accuracy=("score", lambda s: 100 * s.mean()), ttft_median_s=("ttft_s", "median"), total_median_s=("total_s", "median"),
        cost_per_q_usd=("cost_usd", "mean"), prompt_tokens=("prompt_tokens", "median"), n=("score", "size")).reset_index()
    perf.round(5).to_csv(RESULTS / "performance.csv", index=False)
    errors = attempted - len(d)
    counts = d.pivot_table(index="short", columns="condition", values="score", aggfunc="size")[order]
    counts.to_csv(RESULTS / "runs_model_condition.csv")
    # Matched comparison: each model against Haiku on exactly the same (question, condition) runs.
    base = d[d.short == "claude-haiku-5.5"].set_index(["id", "condition"]).score
    rows = []
    for m, g in d.groupby("short"):
        g = g.set_index(["id", "condition"]).score
        common = g.index.intersection(base.index)
        rows.append({"model": m, "runs": len(common), "accuracy": 100 * g[common].mean(), "haiku_same_runs": 100 * base[common].mean()})
    matched = pd.DataFrame(rows)
    matched.round(1).to_csv(RESULTS / "matched_vs_haiku.csv", index=False)

    print(f"{len(d)} runs, {errors} errors, {d.id.nunique()} questions, {d.short.nunique()} models\n")
    print("Accuracy % by model and condition\n", acc.round(1).to_string(), "\n")
    print("Completed runs per cell\n", counts.to_string(), "\n")
    print("Each model vs Haiku on the same runs\n", matched.round(1).to_string(index=False), "\n")
    print("Accuracy % by category (image 1568)\n", cat.round(1).to_string(), "\n")
    print("Accuracy % by app and input (all models)\n", inp.round(1).to_string(), "\n")
    print("Speed and cost at image 1568\n", perf[perf.condition == "image 1568"].round(4).to_string(index=False), "\n")
    print("Mean over models by condition\n", d.groupby("condition").score.mean().reindex(order).mul(100).round(1).to_string(), "\n")
    print("Median TTFT / cost by condition (all models)\n",
          ok.groupby("condition").agg(ttft=("ttft_s", "median"), cost=("cost_usd", "mean"), tokens=("prompt_tokens", "median"))
          .reindex(order).round(5).to_string())

    sample = RESULTS / "judge_sample.csv"
    if sample.exists():
        js = pd.read_csv(sample)
        js = js[js.human.notna() & (js.human.astype(str) != "")]
        if len(js):
            agree = (js.human.astype(float) == js.judge.astype(float)).mean() * 100
            print(f"\nJudge agreement with hand grades: {agree:.0f}% of {len(js)}")

    # Plots
    p = perf[perf.condition == "image 1568"]
    fig, axes = plt.subplots(1, 2, figsize=(12, 4.5))
    for ax, x, xl in ((axes[0], "cost_per_q_usd", "Cost per question (USD)"), (axes[1], "ttft_median_s", "Median time to first token (s)")):
        ax.scatter(p[x], p.accuracy, s=60, color="#2E5BC7")
        for _, r in p.iterrows():
            ax.annotate(r.short, (r[x], r.accuracy), textcoords="offset points", xytext=(6, 4), fontsize=9)
        ax.set_xlabel(xl)
        ax.set_ylabel("Accuracy (%)")
        ax.grid(alpha=.3)
    axes[0].set_xscale("log")
    fig.suptitle("Screen-QA: accuracy vs cost and latency (screenshot at 1568 px)")
    fig.tight_layout()
    fig.savefig(RESULTS / "accuracy_vs_cost_latency.png", dpi=150)

    fig, ax = plt.subplots(figsize=(9, 4.5))
    for m, row in acc.iterrows():
        ax.plot(["512", "1024", "1568", "full"], row[order[:4]].values, marker="o", label=m)
    ax.set_xlabel("Screenshot longest side (px)")
    ax.set_ylabel("Accuracy (%)")
    ax.legend(fontsize=8)
    ax.grid(alpha=.3)
    fig.tight_layout()
    fig.savefig(RESULTS / "accuracy_by_size.png", dpi=150)


if __name__ == "__main__":
    main()
