"""
Builds the screen-QA dataset: staged macOS desktop screenshots with questions.

Every screenshot is an HTML page we write here (no real data), rendered by headless
Chrome at the MacBook's native 3024 x 1964 (1512 x 982 points at 2x). Each page
mimics a common app: code editor, terminal, spreadsheet, chart, settings, mail,
web shop with an open menu, a dense document, and a calendar.

    python build_dataset.py            # writes data/pages/*.html, data/images/*.png, data/items.jsonl

Set CHROME to a Chrome or Chromium binary if it isn't found automatically.
"""

import html
import json
import os
import random
import subprocess
from pathlib import Path

HERE = Path(__file__).resolve().parent
PAGES = HERE / "data" / "pages"
IMAGES = HERE / "data" / "images"
W, H = 1512, 982

CHROME_CANDIDATES = [
    os.environ.get("CHROME", ""),
    "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
    *sorted(str(p) for p in (Path.home() / "Library/Caches/ms-playwright").glob(
        "chromium-*/chrome-mac*/Google Chrome for Testing.app/Contents/MacOS/Google Chrome for Testing")),
]

BASE_CSS = """
* { box-sizing: border-box; margin: 0; padding: 0; }
body { width: 1512px; height: 982px; overflow: hidden; font-family: -apple-system, 'Helvetica Neue', Arial, sans-serif;
       background: linear-gradient(135deg, #3b5f8a, #7a4f7d); position: relative; font-size: 13px; color: #1d1d1f; }
.menubar { position: absolute; top: 0; left: 0; right: 0; height: 32px; background: rgba(240,240,245,.85);
           display: flex; align-items: center; padding: 0 14px; gap: 18px; font-size: 13px; }
.menubar b { font-weight: 700; }
.notch { position: absolute; top: 0; left: 646px; width: 220px; height: 32px; background: #000; border-radius: 0 0 12px 12px; }
.clock { margin-left: auto; }
.win { position: absolute; top: 52px; left: 60px; width: 1392px; height: 890px; background: #fff; border-radius: 12px;
       overflow: hidden; box-shadow: 0 20px 60px rgba(0,0,0,.45); display: flex; flex-direction: column; }
.titlebar { height: 38px; background: #ececec; display: flex; align-items: center; padding: 0 14px; gap: 8px;
            border-bottom: 1px solid #d0d0d0; flex: none; }
.dot { width: 12px; height: 12px; border-radius: 6px; }
.title { margin: 0 auto; font-weight: 600; color: #444; }
"""


def page(app: str, title: str, body: str, css: str = "", dark_title=False) -> str:
    tb = "background:#2b2b2b;border-color:#111;" if dark_title else ""
    tc = "color:#ccc;" if dark_title else ""
    return f"""<!doctype html><html><head><meta charset="utf-8"><style>{BASE_CSS}{css}</style></head><body>
<div class="menubar"><b>{html.escape(app)}</b><span>File</span><span>Edit</span><span>View</span><span>Window</span><span>Help</span>
<span class="clock">Mon Nov 30&nbsp;&nbsp;4:12 PM</span></div><div class="notch"></div>
<div class="win"><div class="titlebar" style="{tb}"><div class="dot" style="background:#ff5f57"></div>
<div class="dot" style="background:#febc2e"></div><div class="dot" style="background:#28c840"></div>
<div class="title" style="{tc}">{html.escape(title)}</div></div>{body}</div></body></html>"""


def item(qid, image, question, answers, category, app, answer_type="exact", reference=None):
    return {"id": qid, "image": f"images/{image}.png", "question": question, "answer": answers if answer_type == "exact" else reference,
            "accept": answers if answer_type == "exact" else None, "answer_type": answer_type, "category": category, "app": app}


# --------------------------------------------------------------------------- #
# Templates. Each returns (html, [items]).
# --------------------------------------------------------------------------- #

def editor(rng, k, name):
    funcs = [("cart.py", "total", "totl", "subtotal"), ("report.py", "count", "cuont", "rows"),
             ("stats.py", "average", "avrage", "values"), ("billing.py", "amount", "amout", "invoice")]
    fname, good, bad, other = funcs[k % len(funcs)]
    lines = [
        "import math", "", "", f"def compute_{good}({other}):", f'    """Return the {good} for the given {other}."""',
        f"    {good} = 0", f"    for entry in {other}:", f"        {good} += entry.price * entry.qty",
        f"    if {good} < 0:", "        raise ValueError('negative')", f"    return round({bad}, 2)", "", "",
        "def format_line(entry):", "    return f\"{entry.name:<20}{entry.price:>8.2f}\"", "",
    ]
    pad = rng.randint(0, 6)
    lines = ["# helpers"] * pad + lines
    err_line = lines.index(f"    return round({bad}, 2)") + 1
    rows = "".join(
        f'<div class="ln{" err" if i + 1 == err_line else ""}"><span class="no">{i + 1}</span><span>{html.escape(l) or "&nbsp;"}</span></div>'
        for i, l in enumerate(lines))
    css = """.ed{display:flex;flex:1;background:#1e1e1e;color:#d4d4d4;font:14px Menlo,monospace}
    .side{width:220px;background:#252526;color:#ccc;padding:10px;font:13px -apple-system,Arial}
    .side div{padding:3px 6px}.side .on{background:#37373d}
    .code{flex:1;display:flex;flex-direction:column}.tabs{height:34px;background:#2d2d2d;display:flex}
    .tab{padding:8px 16px;color:#fff;background:#1e1e1e;font:13px -apple-system,Arial}
    .lines{flex:1;padding:8px 0}.ln{height:21px;display:flex;white-space:pre}.no{width:56px;color:#858585;text-align:right;padding-right:16px}
    .ln.err span:last-child{text-decoration:underline wavy #f14c4c}
    .prob{height:150px;border-top:1px solid #444;background:#1e1e1e;padding:8px 14px;font:13px -apple-system,Arial;color:#ccc}
    .prob .h{color:#fff;margin-bottom:8px;letter-spacing:1px}.prob .e{color:#f48771}"""
    body = f"""<div class="ed"><div class="side"><div>EXPLORER</div><div>src</div><div class="on">&nbsp;&nbsp;{fname}</div>
    <div>&nbsp;&nbsp;models.py</div><div>&nbsp;&nbsp;utils.py</div><div>tests</div></div>
    <div class="code"><div class="tabs"><div class="tab">{fname}</div></div><div class="lines">{rows}</div>
    <div class="prob"><div class="h">PROBLEMS 1</div><div class="e">✖ "{bad}" is not defined  Pylance(reportUndefinedVariable)  [Ln {err_line}, Col 18]</div></div></div></div>"""
    qs = [
        item(f"{name}_a", name, "What line number is the error on?", [str(err_line)], "read", "vscode"),
        item(f"{name}_b", name, "Which name in this code is undefined, and what was probably meant instead?", [bad],
             "code", "vscode"),
        item(f"{name}_c", name, "What does this error mean and how do I fix it?", None, "explain", "vscode", "open",
             f"The variable '{bad}' on line {err_line} is not defined; it is a typo for '{good}', so return round({good}, 2)."),
    ]
    return page("Code", f"{fname} — project", body, css, dark_title=True), [qs[k % 2], qs[2]] if k < 2 else [qs[k % 2]]


def terminal(rng, k, name):
    failed, passed = rng.randint(1, 6), rng.randint(20, 80)
    branch = ["feature/login-retry", "fix/cache-timeout", "dev/notch-sizing", "release/2.3"][k]
    tests = ["test_retry_backoff", "test_cache_expiry", "test_open_height", "test_export_csv", "test_parse_dates", "test_auth_token"]
    rng.shuffle(tests)
    fails = tests[:failed]
    out = [f"<span class=g>~/code/app</span> <span class=y>({branch})</span> $ pytest -q",
           "." * (passed // 2) + "F" + "." * (passed - passed // 2) + "F" * (failed - 1), ""]
    out += [f"FAILED tests/test_core.py::{t} - AssertionError: assert {rng.randint(1, 9)} == {rng.randint(10, 20)}" for t in fails]
    out += [f"<span class=r>==== {failed} failed, {passed} passed in {rng.uniform(1, 9):.2f}s ====</span>", "",
            f"<span class=g>~/code/app</span> <span class=y>({branch})</span> $ "]
    css = """.term{flex:1;background:#1c1c1c;color:#e6e6e6;font:15px Menlo,monospace;padding:14px;line-height:1.6;white-space:pre-wrap}
    .g{color:#5fd75f}.y{color:#d7af5f}.r{color:#ff6b6b}"""
    body = f'<div class="term">{"<br>".join(out)}</div>'
    qs = [item(f"{name}_a", name, "How many tests failed?", [str(failed)], "read", "terminal"),
          item(f"{name}_b", name, "Which git branch is checked out?", [branch], "read", "terminal"),
          item(f"{name}_c", name, "Which test failed first?", [fails[0]], "locate", "terminal")]
    return page("Terminal", "zsh — 120×40", body, css, dark_title=True), [qs[k % 3]]


def sheet(rng, k, name):
    cats = ["Rent", "Groceries", "Transport", "Utilities", "Dining", "Software", "Travel"]
    months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun"]
    data = {c: [rng.randint(40, 900) for _ in months] for c in cats}
    totals = [sum(data[c][i] for c in cats) for i in range(len(months))]
    mi = rng.randrange(len(months))
    best = max(cats, key=lambda c: data[c][mi])
    rows = "".join(f"<tr><td class=h>{i + 2}</td><td>{c}</td>" + "".join(f"<td class=n>{v:,}</td>" for v in data[c]) + "</tr>"
                   for i, c in enumerate(cats))
    css = """.ss{flex:1;padding:0;font-size:14px}table{border-collapse:collapse;width:100%}
    td,th{border:1px solid #dcdcdc;padding:6px 10px;height:30px}th{background:#f3f3f3;font-weight:500;color:#555}
    .h{background:#f3f3f3;color:#777;width:40px;text-align:center}.n{text-align:right}.tot td{font-weight:700;background:#eef5ee}
    .fx{height:34px;border-bottom:1px solid #ddd;display:flex;align-items:center;padding:0 10px;gap:12px;color:#666}"""
    head = "<tr><th></th><th>A</th>" + "".join(f"<th>{chr(66 + i)}</th>" for i in range(len(months))) + "</tr>"
    head += "<tr><td class=h>1</td><td><b>Category</b></td>" + "".join(f"<td class=n><b>{m}</b></td>" for m in months) + "</tr>"
    tot = f"<tr class=tot><td class=h>{len(cats) + 2}</td><td>Total</td>" + "".join(f"<td class=n>{t:,}</td>" for t in totals) + "</tr>"
    body = f'<div class="fx">fx&nbsp;&nbsp;=SUM(B2:B8)</div><div class="ss"><table>{head}{rows}{tot}</table></div>'
    qs = [item(f"{name}_a", name, f"What is the total for {months[mi]}?", [f"{totals[mi]:,}", str(totals[mi])], "read", "sheets"),
          item(f"{name}_b", name, f"Which category had the highest spend in {months[mi]}?", [best], "read", "sheets")]
    return page("Numbers", "Budget 2026.numbers", body, css), [qs[k % 2]]


def chart(rng, k, name):
    months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug"]
    vals = rng.sample(range(20, 100), len(months))
    top, low = months[vals.index(max(vals))], months[vals.index(min(vals))]
    bars = "".join(f'<rect x="{60 + i * 140}" y="{520 - v * 5}" width="90" height="{v * 5}" fill="#4a7bd0"/>'
                   f'<text x="{105 + i * 140}" y="550" text-anchor="middle" font-size="18" fill="#444">{m}</text>'
                   for i, (m, v) in enumerate(zip(months, vals)))
    grid = "".join(f'<line x1="40" x2="1180" y1="{520 - g * 50}" y2="{520 - g * 50}" stroke="#e5e5e5"/>' for g in range(1, 11))
    body = f"""<div style="padding:30px 60px"><div style="font-size:22px;font-weight:600;margin-bottom:6px">Monthly signups</div>
    <div style="color:#777;margin-bottom:20px">Dashboard · last 8 months</div>
    <svg width="1240" height="580">{grid}<line x1="40" x2="1180" y1="520" y2="520" stroke="#999"/>{bars}</svg></div>"""
    qs = [item(f"{name}_a", name, "Which month has the most signups in this chart?", [top], "read", "dashboard"),
          item(f"{name}_b", name, "Which month has the fewest signups?", [low], "read", "dashboard")]
    return page("Safari", "analytics.example.com", body), [qs[k % 2]]


def settings(rng, k, name):
    rows = ["Wi-Fi", "Bluetooth", "AirDrop", "Hotspot", "VPN"]
    state = {r: rng.random() < 0.5 for r in rows}
    target = rows[k % len(rows)]
    side = ["Wi-Fi", "Bluetooth", "Network", "Notifications", "Sound", "Focus", "General", "Appearance", "Displays", "Battery"]
    sel = side[(k * 3 + 2) % len(side)]
    css = """.st{flex:1;display:flex}.sb{width:260px;background:#f2f2f4;padding:14px 10px;border-right:1px solid #ddd}
    .sb div{padding:7px 10px;border-radius:6px;font-size:14px}.sb .on{background:#0a63e6;color:#fff}
    .pane{flex:1;padding:30px 40px}.pane h1{font-size:22px;margin-bottom:20px}
    .row{display:flex;align-items:center;justify-content:space-between;padding:14px 18px;background:#f7f7f9;border-radius:8px;margin-bottom:10px;font-size:15px}
    .sw{width:42px;height:24px;border-radius:12px;position:relative}.sw i{position:absolute;top:2px;width:20px;height:20px;border-radius:10px;background:#fff;box-shadow:0 1px 2px rgba(0,0,0,.3)}"""
    sw = lambda on: (f'<div class="sw" style="background:{"#34c759" if on else "#d1d1d6"}"><i style="left:{20 if on else 2}px"></i></div>')
    body = ('<div class="st"><div class="sb">' + "".join(f'<div class="{"on" if s == sel else ""}">{s}</div>' for s in side)
            + '</div><div class="pane"><h1>Connections</h1>'
            + "".join(f'<div class="row"><span>{r}</span>{sw(state[r])}</div>' for r in rows) + "</div></div>")
    qs = [item(f"{name}_a", name, f"Is {target} turned on or off?", ["on" if state[target] else "off"], "read", "settings"),
          item(f"{name}_b", name, "Which item is selected in the sidebar?", [sel], "locate", "settings")]
    return page("System Settings", "Connections", body, css), [qs[k % 2]]


def mail(rng, k, name):
    people = [("Priya Shah", "priya@example.com"), ("Tom Becker", "tom@example.com"), ("Ana Ruiz", "ana@example.com"),
              ("Lee Park", "lee@example.com")]
    rng.shuffle(people)
    old_t, new_t = rng.choice([("2:00 PM", "3:30 PM"), ("10:00 AM", "11:15 AM"), ("1:00 PM", "4:00 PM"), ("9:30 AM", "10:45 AM")])
    room = rng.choice(["Room 4B", "the Atrium", "Room 210", "the library"])
    msgs = [(people[0], "Mon 9:02 AM", f"Hi all, design review is on Thursday at {old_t} in {room}. Please bring the latest mockups."),
            (people[1], "Mon 11:40 AM", "I have a clash then. Could we push it later the same day?"),
            (people[2], "Mon 1:15 PM", f"Done: moved to Thursday at {new_t}, same place. Tom, can you share the slides beforehand?")]
    css = """.ml{flex:1;display:flex}.list{width:330px;border-right:1px solid #ddd;background:#fafafa}
    .li{padding:12px 16px;border-bottom:1px solid #eee}.li.on{background:#dbe8fd}.read{flex:1;padding:24px 34px;overflow:hidden}
    .subj{font-size:22px;font-weight:600;margin-bottom:18px}.msg{border-bottom:1px solid #eee;padding:14px 0;font-size:15px;line-height:1.5}
    .who{font-weight:600}.when{color:#888;float:right}"""
    lst = ('<div class="li on"><b>Design review</b><br>3 messages</div>'
           + "".join(f'<div class="li"><b>{s}</b><br>{p}</div>' for s, p in [("Invoice #2231", "Billing"), ("Team lunch", "Ana Ruiz"),
                                                                          ("Weekly update", "Lee Park")]))
    read = "".join(f'<div class="msg"><span class="who">{p[0]}</span> &lt;{p[1]}&gt;<span class="when">{t}</span><br>{html.escape(b)}</div>'
                   for p, t, b in msgs)
    body = f'<div class="ml"><div class="list">{lst}</div><div class="read"><div class="subj">Design review</div>{read}</div></div>'
    qs = [item(f"{name}_a", name, "What time was the meeting moved to?", [new_t, new_t.replace(" ", "").lower(), new_t.split()[0]], "read", "mail"),
          item(f"{name}_b", name, "Who sent the most recent email in this thread?", [people[2][0], people[2][0].split()[0]], "read", "mail"),
          item(f"{name}_c", name, "Summarize this email thread in one sentence.", None, "summarize", "mail", "open",
               f"The design review was moved from Thursday {old_t} to Thursday {new_t} (same place, {room}) because "
               f"{people[1][0].split()[0]} had a clash; {people[2][0].split()[0]} made the change and asked Tom to share "
               f"the slides beforehand.")]
    return page("Mail", "Inbox — Design review", body, css), [qs[k % 2], qs[2]] if k < 2 else [qs[k % 2]]


def shop(rng, k, name):
    product = ["Trail Running Shoe", "Noise-Cancelling Headphones", "Standing Desk Mat", "Ceramic Pour-Over Set"][k]
    was = rng.choice([129, 149, 89, 199])
    now = was - rng.choice([20, 30, 40, 25])
    menus = ["File", "Edit", "View", "History", "Bookmarks"]
    open_m = menus[k % len(menus)] if k % 2 == 0 else "File"
    shortcut = rng.choice(["⇧⌘E", "⌥⌘P", "⌘E", "⇧⌘S"])
    css = """.bar{height:40px;background:#f6f6f6;border-bottom:1px solid #ddd;display:flex;align-items:center;padding:0 16px;color:#666}
    .url{flex:1;margin:0 120px;background:#e9e9ec;border-radius:8px;padding:6px 12px;text-align:center}
    .prod{display:flex;gap:40px;padding:40px 60px}.img{width:520px;height:420px;background:linear-gradient(135deg,#ddd,#bbb);border-radius:12px}
    .info h1{font-size:30px;margin-bottom:14px}.old{text-decoration:line-through;color:#999;font-size:22px;margin-right:12px}
    .new{color:#c0392b;font-size:30px;font-weight:700}.btn{margin-top:30px;background:#111;color:#fff;padding:14px 28px;border-radius:24px;display:inline-block}
    .menu{position:absolute;top:32px;width:250px;background:rgba(246,246,246,.98);border-radius:8px;box-shadow:0 10px 30px rgba(0,0,0,.3);padding:6px;font-size:13px;z-index:5}
    .menu div{display:flex;justify-content:space-between;padding:4px 10px;border-radius:4px}.menu .hl{background:#0a63e6;color:#fff}"""
    idx = menus.index(open_m)
    left = 90 + idx * 58
    items = ["New Window", "New Tab", "Open File…", "Close Tab", "Save Page As…", "Export as PDF…", "Share", "Print…"]
    menu = (f'<div class="menu" style="left:{left}px">' + "".join(
        f'<div class="{"hl" if it.startswith("Export") else ""}"><span>{it}</span><span>{shortcut if it.startswith("Export") else ""}</span></div>'
        for it in items) + "</div>")
    body = f"""<div class="bar">‹ ›<div class="url">shop.example.com/{product.lower().replace(" ", "-")}</div></div>
    <div class="prod"><div class="img"></div><div class="info"><h1>{product}</h1><div><span class="old">${was}.00</span>
    <span class="new">${now}.00</span></div><p style="margin-top:16px;color:#555;font-size:16px;max-width:520px">Free shipping on orders over $50.
    Returns within 30 days.</p><div class="btn">Add to Bag</div></div></div>"""
    doc = page("Safari", product, body, css)
    doc = doc.replace('<div class="notch"></div>', '<div class="notch"></div>' + menu)
    doc = doc.replace("<span>File</span><span>Edit</span><span>View</span><span>Window</span><span>Help</span>",
                      "".join(f"<span>{m}</span>" for m in menus))
    qs = [item(f"{name}_a", name, "What is the sale price of the product?", [f"${now}", f"{now}"], "read", "browser"),
          item(f"{name}_b", name, "Which menu is open, and what is the keyboard shortcut for Export as PDF?", [shortcut, shortcut.replace("⌘", "cmd")],
               "locate", "browser")]
    return doc, [qs[k % 2]]


def document(rng, k, name):
    inv = f"INV-{rng.randint(10000, 99999)}"
    due = rng.choice(["December 14, 2026", "January 3, 2027", "December 22, 2026", "January 9, 2027"])
    filler = ("The parties agree that services described in Schedule A will be delivered in phases, with acceptance criteria "
              "set out for each milestone. Payment terms are net thirty days from the date of the invoice unless otherwise stated. ")
    paras = [filler * 3, f"This statement refers to invoice number {inv}, which covers the work completed in the previous period. "
             f"The balance is due on {due}. " + filler, filler * 4, filler * 3]
    body = ('<div style="flex:1;background:#8a8a8a;padding:30px;display:flex;justify-content:center">'
            '<div style="width:760px;background:#fff;padding:50px 60px;font:10.5px Georgia,serif;line-height:1.45;color:#222">'
            '<div style="font-size:16px;font-weight:700;margin-bottom:12px">Statement of Account</div>'
            + "".join(f"<p style='margin-bottom:10px'>{p}</p>" for p in paras) + "</div></div>")
    qs = [item(f"{name}_a", name, "What is the invoice number mentioned in this document?", [inv], "read", "pdf"),
          item(f"{name}_b", name, "When is the balance due?", [due, due.split(",")[0]], "read", "pdf")]
    return page("Preview", "statement.pdf", body), [qs[k % 2]]


def calendar(rng, k, name):
    days = ["Mon", "Tue", "Wed", "Thu", "Fri"]
    hours = list(range(9, 18))
    names = ["Standup", "1:1 with Sam", "Design crit", "Lunch", "Budget sync", "Interview", "Dentist", "Sprint planning", "Focus time"]
    events, used = [], set()
    while len(events) < 9:
        d, h = rng.randrange(5), rng.choice(hours[:-1])
        if (d, h) in used:
            continue
        used.add((d, h))
        events.append((d, h, names[len(events)]))
    qd, qh, qn = events[k % len(events)]
    css = """.cal{flex:1;display:grid;grid-template-columns:70px repeat(5,1fr);grid-auto-rows:84px;font-size:14px;position:relative}
    .cell{border-right:1px solid #eee;border-bottom:1px solid #eee}.hd{font-weight:600;text-align:center;padding-top:30px;color:#555}
    .hr{color:#999;text-align:right;padding-right:8px;font-size:12px}
    .ev{position:absolute;background:#dbe8fd;border-left:4px solid #0a63e6;border-radius:4px;padding:4px 8px;font-weight:600;color:#0a3f8f}"""
    cells = '<div class="cell"></div>' + "".join(f'<div class="cell hd">{d} {[30, 1, 2, 3, 4][i]}</div>' for i, d in enumerate(days))
    for h in hours:
        lab = f"{h if h <= 12 else h - 12} {'AM' if h < 12 else 'PM'}"
        cells += f'<div class="cell hr">{lab}</div>' + '<div class="cell"></div>' * 5
    colw = (1392 - 70) / 5
    evs = "".join(f'<div class="ev" style="left:{70 + d * colw + 4:.0f}px;top:{84 + (h - 9) * 84 + 4}px;width:{colw - 10:.0f}px;height:74px">{n}</div>'
                  for d, h, n in events)
    body = f'<div class="cal">{cells}{evs}</div>'
    full = {"Mon": "Monday", "Tue": "Tuesday", "Wed": "Wednesday", "Thu": "Thursday", "Fri": "Friday"}[days[qd]]
    lab = f"{qh if qh <= 12 else qh - 12} {'AM' if qh < 12 else 'PM'}"
    qs = [item(f"{name}_a", name, f"What is scheduled on {full} at {lab}?", [qn], "locate", "calendar")]
    return page("Calendar", "Week of Nov 30", body, css), qs


TEMPLATES = [editor, terminal, sheet, chart, settings, mail, shop, document, calendar]


def find_chrome() -> str:
    for c in CHROME_CANDIDATES:
        if c and Path(c).exists():
            return c
    raise SystemExit("Chrome not found; set CHROME=/path/to/chrome")


def main():
    PAGES.mkdir(parents=True, exist_ok=True)
    IMAGES.mkdir(parents=True, exist_ok=True)
    chrome = find_chrome()
    rng = random.Random(4130)
    items = []
    for tmpl in TEMPLATES:
        for k in range(4):
            name = f"{tmpl.__name__}_{k + 1}"
            doc, qs = tmpl(rng, k, name)
            (PAGES / f"{name}.html").write_text(doc)
            subprocess.run([chrome, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--no-first-run",
                            "--force-device-scale-factor=2", f"--window-size={W},{H}",
                            f"--screenshot={IMAGES / (name + '.png')}", (PAGES / f"{name}.html").as_uri()],
                           check=True, capture_output=True, timeout=60)
            items += qs
    for i, it in enumerate(items):
        it["id"] = f"q{i + 1:03d}_" + it["id"]
    with open(HERE / "data" / "items.jsonl", "w") as f:
        for it in items:
            f.write(json.dumps(it, ensure_ascii=False) + "\n")
    print(f"{len(items)} questions over {len(TEMPLATES) * 4} screenshots")


if __name__ == "__main__":
    main()
