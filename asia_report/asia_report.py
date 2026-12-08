#!/usr/bin/env python3
"""Asia market morning report: news from world media (RSS) + index quotes (Yahoo).

Usage:
  python asia_report.py            # build the report now
  python asia_report.py --daemon   # build every day at RUN_AT Moscow time (stay running)
Dependencies: pip install requests feedparser   (optional: deep-translator for RU headlines)
Output: reports/asia_YYYY-MM-DD.md and .html (open HTML in browser -> Print -> PDF)
"""
import argparse, datetime as dt, html, os, re, sys, time
from urllib.parse import quote

import feedparser
import requests

# ------------------------------ SETTINGS ------------------------------
RUN_AT = "06:30"                 # Moscow time (UTC+3)
OUT_DIR = "reports"
HOURS_BACK = 18                  # take news not older than this
MAX_PER_THEME = 5                # headlines per section (keeps the report at 1-2 pages)
TRANSLATE_TO_RU = False          # True: translate headlines (pip install deep-translator)
TIMEOUT = 15
TG_TOKEN = os.environ.get("TG_TOKEN", "")      # bot token from @BotFather (or put it here)
TG_CHAT = os.environ.get("TG_CHAT", "")        # chat id (your id or channel @name)
TG_PROXY = os.environ.get("TG_PROXY", "")      # e.g. socks5h://127.0.0.1:1080 (pip install requests[socks]); empty = none
TG_SEND_HTML = True                            # also attach the HTML file

INDICES = [                      # (Yahoo symbol, name)
    ("^N225", "Nikkei 225 (Japan)"), ("^HSI", "Hang Seng (Hong Kong)"),
    ("000001.SS", "Shanghai Composite"), ("^KS11", "KOSPI (Korea)"),
    ("^TWII", "TAIEX (Taiwan)"), ("^AXJO", "ASX 200 (Australia)"),
    ("^BSESN", "Sensex (India)"), ("^STI", "STI (Singapore)"),
]
OTHER = [                        # context: FX, oil, gold, US futures
    ("JPY=X", "USD/JPY"), ("CNY=X", "USD/CNY"), ("BZ=F", "Brent"),
    ("GC=F", "Gold"), ("ES=F", "S&P 500 futures"),
]

# Google News RSS aggregates world media (Reuters, Bloomberg, CNBC, Nikkei, SCMP ...)
def gnews(q):
    return f"https://news.google.com/rss/search?q={quote(q + ' when:1d')}&hl=en-US&gl=US&ceid=US:en"

THEMES = {   # section -> list of feeds (add / remove freely)
    "Markets and indices": [
        gnews("Asian markets stocks Nikkei OR \"Hang Seng\" OR Kospi OR \"Shanghai Composite\""),
        "https://www.cnbc.com/id/19832390/device/rss/rss.html",
    ],
    "China": [gnews("China economy OR PBOC OR yuan OR property stocks"),
              "https://www.scmp.com/rss/92/feed"],
    "Japan": [gnews("Japan economy OR BOJ OR yen OR Nikkei"),
              "https://asia.nikkei.com/rss/feed/nar"],
    "Central banks, rates, currencies": [gnews("Asia central bank rates yuan yen won rupee")],
    "Commodities and energy": [gnews("oil OR gold OR copper Asia demand China")],
}
# ----------------------------------------------------------------------

MSK = dt.timezone(dt.timedelta(hours=3))
UA = {"User-Agent": "Mozilla/5.0 (asia-report)"}


def quote_of(symbol):
    url = f"https://query1.finance.yahoo.com/v8/finance/chart/{quote(symbol)}?range=5d&interval=1d"
    try:
        r = requests.get(url, headers=UA, timeout=TIMEOUT)
        meta = r.json()["chart"]["result"][0]["meta"]
        last, prev = meta["regularMarketPrice"], meta.get("chartPreviousClose")
        pct = (last / prev - 1) * 100 if prev else None
        return last, pct
    except Exception as e:
        print(f"quote {symbol}: {e}", file=sys.stderr)
        return None, None


def fetch_news():
    limit = dt.datetime.now(dt.timezone.utc) - dt.timedelta(hours=HOURS_BACK)
    result, seen = {}, set()
    for theme, feeds in THEMES.items():
        items = []
        for url in feeds:
            try:
                resp = requests.get(url, headers=UA, timeout=TIMEOUT)
                feed = feedparser.parse(resp.content)
            except Exception as e:
                print(f"feed {url}: {e}", file=sys.stderr)
                continue
            for e in feed.entries:
                tm = e.get("published_parsed") or e.get("updated_parsed")
                when = dt.datetime(*tm[:6], tzinfo=dt.timezone.utc) if tm else None
                if when and when < limit:
                    continue
                title = re.sub(r"\s+", " ", html.unescape(e.get("title", ""))).strip()
                key = re.sub(r"\W+", "", title.lower())[:60]
                if not title or key in seen:
                    continue
                seen.add(key)
                src = (e.get("source") or {}).get("title") or feed.feed.get("title", "")
                items.append((when or dt.datetime.now(dt.timezone.utc), title, src, e.get("link", "")))
        items.sort(reverse=True)
        result[theme] = items[:MAX_PER_THEME]
    return result


def translate(texts):
    if not TRANSLATE_TO_RU:
        return texts
    try:
        from deep_translator import GoogleTranslator
        tr = GoogleTranslator(source="auto", target="ru")
        return [tr.translate(t) or t for t in texts]
    except Exception as e:
        print(f"translate: {e}", file=sys.stderr)
        return texts


def fmt(v, pct=False):
    if v is None:
        return "n/a"
    return f"{v:+.2f}%" if pct else f"{v:,.2f}"


def build():
    now = dt.datetime.now(MSK)
    quotes = [(n, *quote_of(s)) for s, n in INDICES]
    other = [(n, *quote_of(s)) for s, n in OTHER]
    news = fetch_news()

    up = [q for q in quotes if q[2] is not None and q[2] > 0]
    dn = [q for q in quotes if q[2] is not None and q[2] < 0]
    known = [q for q in quotes if q[2] is not None]
    if known:
        avg = sum(q[2] for q in known) / len(known)
        best, worst = max(known, key=lambda q: q[2]), min(known, key=lambda q: q[2])
        summary = (f"Asian indices: {len(up)} up, {len(dn)} down, average {avg:+.2f}%. "
                   f"Strongest: {best[0]} {best[2]:+.2f}%; weakest: {worst[0]} {worst[2]:+.2f}%.")
    else:
        summary = "Quotes unavailable (check internet access)."

    titles = [t for items in news.values() for _, t, _, _ in items]
    ru = dict(zip(titles, translate(titles)))

    md = [f"# Asian markets: morning review {now:%d.%m.%Y %H:%M} MSK", "", f"**Summary.** {summary}", "",
          "## Indices", "", "| Index | Last | Change |", "|---|---:|---:|"]
    md += [f"| {n} | {fmt(l)} | {fmt(p, True)} |" for n, l, p in quotes]
    md += ["", "## FX, commodities, futures", "", "| Instrument | Last | Change |", "|---|---:|---:|"]
    md += [f"| {n} | {fmt(l)} | {fmt(p, True)} |" for n, l, p in other]
    for theme, items in news.items():
        md += ["", f"## {theme}", ""]
        if not items:
            md.append("_no fresh news_")
        for when, title, src, link in items:
            t = ru.get(title, title)
            md.append(f"- {t} - *{src}*, {when.astimezone(MSK):%H:%M} [link]({link})")
    md += ["", "_Auto-generated from public RSS feeds and Yahoo Finance quotes. Not investment advice._"]
    return now, "\n".join(md) + "\n"


def to_html(md_text):
    out, in_ul, in_tbl = [], False, False
    inline = lambda s: re.sub(r"\[link\]\((.*?)\)", r'<a href="\1">link</a>',
                              re.sub(r"\*\*(.*?)\*\*", r"<b>\1</b>", re.sub(r"(?<!\*)\*(?!\*)(.*?)\*|_(.*?)_", lambda m: f"<i>{m.group(1) or m.group(2)}</i>", html.escape(s, quote=False))))
    for line in md_text.splitlines():
        if in_ul and not line.startswith("- "): out.append("</ul>"); in_ul = False
        if in_tbl and not line.startswith("|"): out.append("</table>"); in_tbl = False
        if line.startswith("# "): out.append(f"<h1>{inline(line[2:])}</h1>")
        elif line.startswith("## "): out.append(f"<h2>{inline(line[3:])}</h2>")
        elif line.startswith("|---"): continue
        elif line.startswith("|"):
            cells = [c.strip() for c in line.strip("|").split("|")]
            if not in_tbl: out.append("<table>"); tag = "th"; in_tbl = True
            else: tag = "td"
            out.append("<tr>" + "".join(f"<{tag}>{inline(c)}</{tag}>" for c in cells) + "</tr>")
        elif line.startswith("- "):
            if not in_ul: out.append("<ul>"); in_ul = True
            out.append(f"<li>{inline(line[2:])}</li>")
        elif line.strip(): out.append(f"<p>{inline(line)}</p>")
    if in_ul: out.append("</ul>")
    if in_tbl: out.append("</table>")
    css = ("body{font:12px Arial;max-width:800px;margin:20px auto}h1{font-size:18px}h2{font-size:14px;margin:12px 0 4px}"
           "table{border-collapse:collapse;width:100%}td,th{border:1px solid #ccc;padding:2px 6px;text-align:right}"
           "td:first-child,th:first-child{text-align:left}li{margin:2px 0}@page{margin:12mm}")
    return f"<!doctype html><meta charset='utf-8'><style>{css}</style>" + "\n".join(out)


def tg_text(md_text):
    out = []
    for line in md_text.splitlines():
        if line.startswith("|---") or line.startswith("| Index") or line.startswith("| Instrument"):
            continue
        if line.startswith("|"):
            c = [x.strip() for x in line.strip("|").split("|")]
            line = f"  {c[0]}: {c[1]} ({c[2]})"
        else:
            line = re.sub(r"\[link\]\(.*?\)", "", line)
            line = line.replace("**", "").replace("*", "").replace("_", "")
            line = re.sub(r"^#+\s*", "", line)
        out.append(line.rstrip())
    return "\n".join(out)


def send_telegram(md_text, html_path):
    if not (TG_TOKEN and TG_CHAT):
        print("telegram: TG_TOKEN / TG_CHAT not set, skipped")
        return
    api = f"https://api.telegram.org/bot{TG_TOKEN}/"
    px = {"https": TG_PROXY, "http": TG_PROXY} if TG_PROXY else None
    text, chunks = tg_text(md_text), []
    while text:                                   # Telegram limit is 4096 chars
        cut = len(text) if len(text) <= 4000 else text.rfind("\n", 0, 4000)
        chunks.append(text[:cut]); text = text[cut:].lstrip("\n")
    try:
        for ch in chunks:
            r = requests.post(api + "sendMessage", data={"chat_id": TG_CHAT, "text": ch,
                              "disable_web_page_preview": True}, proxies=px, timeout=30)
            if not r.ok: print("telegram error:", r.text, file=sys.stderr); return
        if TG_SEND_HTML:
            with open(html_path, "rb") as f:
                requests.post(api + "sendDocument", data={"chat_id": TG_CHAT},
                              files={"document": f}, proxies=px, timeout=60)
        print("telegram: sent")
    except Exception as e:
        print("telegram failed:", e, file=sys.stderr)


def run_once():
    now, md = build()
    os.makedirs(OUT_DIR, exist_ok=True)
    base = os.path.join(OUT_DIR, f"asia_{now:%Y-%m-%d}")
    with open(base + ".md", "w", encoding="utf-8") as f: f.write(md)
    with open(base + ".html", "w", encoding="utf-8") as f: f.write(to_html(md))
    print("saved", base + ".md /.html")
    send_telegram(md, base + ".html")


def daemon():
    h, m = map(int, RUN_AT.split(":"))
    while True:
        now = dt.datetime.now(MSK)
        nxt = now.replace(hour=h, minute=m, second=0, microsecond=0)
        if nxt <= now: nxt += dt.timedelta(days=1)
        print("next run", nxt.strftime("%Y-%m-%d %H:%M MSK"))
        time.sleep(max(1, (nxt - dt.datetime.now(MSK)).total_seconds()))
        try: run_once()
        except Exception as e: print("run failed:", e, file=sys.stderr)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--daemon", action="store_true", help="run daily at RUN_AT (Moscow time)")
    a = ap.parse_args()
    daemon() if a.daemon else run_once()
