# Screen-QA Benchmark

Measures how well different models answer questions about what's on screen, which is what Glance's eye toggle does. The results pick the app's default model and screenshot size, and form the main model-evaluation section of the report.

This folder is platform-independent Python. It calls models through OpenRouter, the same API the app uses.

## Setup

```bash
cd eval/screen_qa
python3.12 -m venv .venv && source .venv/bin/activate
pip install -r requirements.txt
cp .env.example .env   # then put your OpenRouter key in .env
```

Never commit `.env`. Set a spending limit on the OpenRouter key.

The OCR condition needs the Tesseract binary: `brew install tesseract` (macOS), `sudo apt install tesseract-ocr` (Linux), or the Windows installer from the Tesseract project.

## Layout

```
eval/screen_qa/
  data/
    images/         # screenshots (committed; see privacy note)
    items.jsonl     # one question per line
  run.py            # runs the experiment grid, writes raw results
  score.py          # exact match + LLM-judge scoring
  analyze.py        # tables and plots
  results/          # raw outputs, scores, plots for the report
```

## Dataset

50–100 desktop screenshots with questions. Cover a mix of apps (browser, IDE, terminal, docs, spreadsheets, settings, chats) and question types:

| category | example |
|---|---|
| `read` | "What's the total in cell D12?" |
| `locate` | "Which menu has the export option?" |
| `explain` | "What does this error mean?" |
| `summarize` | "Summarize this email thread." |
| `code` | "Why does this function return None?" |

`data/items.jsonl`, one object per line:

```json
{"id": "q001", "image": "images/vscode_error_01.png", "question": "What line is the error on?", "answer": "42", "answer_type": "exact", "category": "read", "app": "vscode"}
```

`answer_type` is `exact` (short factual answer, string-matched after normalizing) or `open` (free-form, graded by the LLM judge against `answer`).

**Privacy:** this repo is public. Make screenshots on purpose for the dataset: no real names, emails, messages, API keys or account info.

## Experiment grid

For each item, run every combination of:

- **model:** 4–5 vision-capable models on OpenRouter, across different providers and price points
- **image size:** longest side 512, 1024, 1568 px, and full resolution
- **input:** `image` (screenshot only), `ocr` (Tesseract text only), `both`

Use the same system prompt for every run, and log everything raw so scoring can be re-run without new API calls.

`results/raw.jsonl`, one line per run:

```json
{"id": "q001", "model": "...", "size": 1024, "input": "image", "response": "...", "ttft_s": 0.8, "total_s": 2.4, "prompt_tokens": 1100, "completion_tokens": 60, "cost_usd": 0.0004}
```

Use streaming so time to first token (`ttft_s`) can be measured; that's what the user feels in the notch. Compute cost from token usage and OpenRouter's listed prices.

## Scoring

- **`exact` items:** normalized string match
- **`open` items:** LLM judge (a model not under test) rates each answer correct / partially correct / incorrect against the reference
- **Validate the judge:** hand-grade about 20% of the open answers and report how often you agree with the judge

## What to report

- Accuracy per model, image size, input type and category
- Latency (time to first token and total) and cost per query
- Accuracy vs cost and accuracy vs latency charts, to show the trade-off
- Where image beats OCR and vice versa (e.g. dense text vs charts and UI layout)

Note: the app would use Apple Vision for OCR, not Tesseract. Mention this in the report, or run Vision OCR text through the same grid as an extra condition.

## Deliverables

- Recommended default model and screenshot size for the app
- Tables and plots in `results/`
- The screen-QA sections of the report (Data, Experiments & Results)

## Results (Nov 30, 2026)

36 staged screenshots at 3024 × 1964 across 9 kinds of app, 40 questions, 4 models through OpenRouter. Total spend $0.82. Gemini 3.8 Flash was dropped: OpenRouter rate-limited it to too few completed runs. GPT-6 Luna (83% of runs) and Claude Sonnet 5.5 (56%) are partial, so `matched_vs_haiku.csv` compares each model with Haiku on the same runs. Failed calls count as missing, not wrong.

| Condition (mean over models) | Accuracy |
|---|---|
| image 512 px | 76.1% |
| image 1024 px | 96.0% |
| image 1568 px | 98.5% |
| image full (3024 px) | 100% |
| OCR text only (Tesseract) | 57.3% |
| image 1568 px + OCR | 99.6% |

- OCR text alone fails on visual questions: chart 0%, settings toggles 7%, calendar 13%, spreadsheet 19%. It is fine on terminal, code and PDF text (100%).
- Claude Haiku 5.5 at 1568 px: 100%, median time to first token 0.88 s, about $0.0002 per question. Claude Sonnet 5.5 matched it at 24× the cost. Glance keeps Haiku 5.5 at 1568 px.
- The LLM judge (GPT-5.4 mini) agreed with hand grades on 16 of the 18 sampled open answers it graded (`results/judge_sample.csv`).
- Limitation: staged screenshots are easier than real work, so most models reach the ceiling from 1024 px up.

Reproduce: `python build_dataset.py && python run.py && python score.py && python analyze.py`.
