#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0
"""
token_usage.py - snapshot OpenCode token usage for this session into telemetry/.

Reads OpenCode's local SQLite database in read-only mode (no writes to the DB),
takes the authoritative session totals from `session_v2`, plus a per-model
breakdown from stored assistant `session_message.data` entries, and updates:

    telemetry/token-usage.csv   one row per snapshot (appended when totals change)
    telemetry/token-usage.md    latest snapshot + per-model breakdown + history

Usage:
    python tools/token_usage.py                 # snapshot current session
    python tools/token_usage.py --label "M1"    # tag the snapshot (recorded in .md)
    python tools/token_usage.py --json          # print JSON only, do not write files
    python tools/token_usage.py --db PATH --session ses_xxx

Notes:
  * The DB lives at ~/.local/share/opencode/opencode.db (override with --db or
    OPENCODE_DB). Session id defaults to $OPENCODE_SESSION_ID.
  * OpenCode flushes token usage for an assistant turn when that turn finishes,
    so a snapshot taken during an in-flight turn lags by that one turn.
  * `reasoning` is reported separately by OpenCode (it is not merged into
    `output`); cache_read is prompt tokens served from the prompt cache.
  * Cost is whatever OpenCode stores; for the free model it is 0.0.
"""
import argparse
import csv
import datetime as dt
import json
import os
import sqlite3
import sys

FIELDS = [
    "timestamp_utc", "label", "session_id", "title", "model", "agent",
    "llm_calls", "input", "output", "reasoning", "cache_read", "cache_write",
    "cost_usd", "reported_tokens_total",
]


def default_db():
    env = os.environ.get("OPENCODE_DB")
    if env:
        return env
    return os.path.join(os.path.expanduser("~"), ".local", "share", "opencode", "opencode.db")


def connect_ro(path):
    if not os.path.exists(path):
        sys.exit(f"OpenCode DB not found: {path}")
    uri = "file:" + os.path.abspath(path).replace("\\", "/") + "?mode=ro"
    con = sqlite3.connect(uri, uri=True, timeout=5)
    con.row_factory = sqlite3.Row
    return con


def snapshot(db, sid):
    con = connect_ro(db)
    cur = con.cursor()
    row = cur.execute("SELECT * FROM session_v2 WHERE id = ?", (sid,)).fetchone()
    if not row:
        sys.exit(f"session not found in {db}: {sid}")

    calls = 0
    by_model = {}
    first_ts = last_ts = None
    for r in cur.execute(
        "SELECT seq, time_created, data FROM session_message "
        "WHERE session_id = ? AND type = 'assistant' ORDER BY seq", (sid,)
    ):
        calls += 1
        first_ts = first_ts or r["time_created"]
        last_ts = r["time_created"]
        try:
            d = json.loads(r["data"])
        except Exception:
            continue
        t = d.get("tokens") or {}
        if not t:
            continue
        m = d.get("model") or {}
        key = f"{m.get('providerID', '?')}/{m.get('id', '?')}"
        a = by_model.setdefault(key, {"calls": 0, "input": 0, "output": 0,
                                      "reasoning": 0, "cache_read": 0,
                                      "cache_write": 0, "cost_usd": 0.0})
        cache = t.get("cache") or {}
        a["calls"] += 1
        a["input"] += int(t.get("input") or 0)
        a["output"] += int(t.get("output") or 0)
        a["reasoning"] += int(t.get("reasoning") or 0)
        a["cache_read"] += int(cache.get("read") or 0)
        a["cache_write"] += int(cache.get("write") or 0)
        a["cost_usd"] += float(d.get("cost") or 0.0)

    model = row["model"]
    try:
        m = json.loads(model) if model else {}
        model = m.get("id", "?") if isinstance(m, dict) else str(model)
    except Exception:
        pass

    inp = int(row["tokens_input"] or 0)
    out = int(row["tokens_output"] or 0)
    rea = int(row["tokens_reasoning"] or 0)
    cr = int(row["tokens_cache_read"] or 0)
    cw = int(row["tokens_cache_write"] or 0)
    total = inp + out + rea + cr + cw

    return {
        "timestamp_utc": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "session_id": sid,
        "title": row["title"] or "",
        "model": model,
        "agent": row["agent"] or "",
        "llm_calls": calls,
        "assistant_calls_with_tokens": sum(v["calls"] for v in by_model.values()),
        "input": inp, "output": out, "reasoning": rea,
        "cache_read": cr, "cache_write": cw,
        "cost_usd": float(row["cost"] or 0.0),
        "reported_tokens_total": total,
        "by_model": by_model,
        "session_created_utc": dt.datetime.fromtimestamp(int(row["time_created"]) / 1000, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "session_updated_utc": dt.datetime.fromtimestamp(int(row["time_updated"]) / 1000, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "first_assistant_utc": dt.datetime.fromtimestamp(first_ts / 1000, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ") if first_ts else "",
        "last_assistant_utc": dt.datetime.fromtimestamp(last_ts / 1000, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ") if last_ts else "",
    }


def fmt(n):
    return f"{n:,}"


def write_outputs(snap, label, csv_path, md_path):
    os.makedirs(os.path.dirname(csv_path), exist_ok=True)
    rows = []
    if os.path.exists(csv_path):
        with open(csv_path, newline="", encoding="utf-8") as f:
            rows = list(csv.DictReader(f))

    def same_totals(r):
        return (r.get("session_id") == snap["session_id"]
                and int(r.get("input") or 0) == snap["input"]
                and int(r.get("output") or 0) == snap["output"]
                and int(r.get("reasoning") or 0) == snap["reasoning"]
                and int(r.get("cache_read") or 0) == snap["cache_read"]
                and int(r.get("cache_write") or 0) == snap["cache_write"]
                and int(r.get("llm_calls") or 0) == snap["llm_calls"])

    appended = False
    if not rows or not same_totals(rows[-1]):
        rows.append({
            "timestamp_utc": snap["timestamp_utc"], "label": label,
            "session_id": snap["session_id"], "title": snap["title"],
            "model": snap["model"], "agent": snap["agent"],
            "llm_calls": snap["llm_calls"], "input": snap["input"],
            "output": snap["output"], "reasoning": snap["reasoning"],
            "cache_read": snap["cache_read"], "cache_write": snap["cache_write"],
            "cost_usd": f"{snap['cost_usd']:.6f}",
            "reported_tokens_total": snap["reported_tokens_total"],
        })
        with open(csv_path, "w", newline="", encoding="utf-8") as f:
            w = csv.DictWriter(f, fieldnames=FIELDS, lineterminator="\n")
            w.writeheader()
            w.writerows(rows)
        appended = True

    latest_label = rows[-1].get("label", "") if rows else label
    lines = [
        "# Token usage ledger",
        "",
        "Auto-generated by `tools/token_usage.py` from the local OpenCode session database (read-only).",
        "Each run snapshots the **cumulative** counters of the current session; CSV rows are appended only",
        "when a counter changes. OpenCode flushes a turn's usage when that turn completes, so the newest",
        "in-flight turn is not yet included in the latest snapshot.",
        "",
        "## Latest snapshot",
        "",
        f"- Session: `{snap['session_id']}` — {snap['title']}",
        f"- Window (UTC): {snap['session_created_utc']} → {snap['session_updated_utc']}",
        f"- Snapshot (UTC): {rows[-1]['timestamp_utc'] if rows else snap['timestamp_utc']} (label: `{latest_label or '-'}`)",
        f"- Model / agent: `{snap['model']}` / `{snap['agent']}`",
        f"- Assistant calls seen: {snap['llm_calls']} (with token records: {snap['assistant_calls_with_tokens']})",
        f"- Cost stored by OpenCode: ${snap['cost_usd']:.6f}",
        "",
        "| Metric | Tokens |",
        "|---|---:|",
        f"| Input (uncached prompt) | {fmt(snap['input'])} |",
        f"| Output | {fmt(snap['output'])} |",
        f"| Reasoning | {fmt(snap['reasoning'])} |",
        f"| Cache read (cached prompt) | {fmt(snap['cache_read'])} |",
        f"| Cache write | {fmt(snap['cache_write'])} |",
        f"| **Reported total (sum of the above)** | **{fmt(snap['reported_tokens_total'])}** |",
        "",
        "`reported_tokens_total` = input + output + reasoning + cache_read + cache_write, i.e. raw",
        "OpenCode counters added up (cache reads dominate because the prompt is mostly re-sent prefix).",
        "Input + output + reasoning is the non-cached token volume.",
        "",
        "### By model (sum of stored assistant-message token records)",
        "",
        "| Model | Calls | Input | Output | Reasoning | Cache read | Cache write | Cost USD |",
        "|---|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for m, a in sorted(snap["by_model"].items()):
        lines.append(f"| `{m}` | {a['calls']} | {fmt(a['input'])} | {fmt(a['output'])} | {fmt(a['reasoning'])} | {fmt(a['cache_read'])} | {fmt(a['cache_write'])} | {a['cost_usd']:.6f} |")
    lines += [
        "",
        "Note: per-model sums come from individual assistant messages and can differ slightly from the",
        "session totals (e.g. accounting updates after a turn, compaction/retries); treat `session_v2`",
        "totals above as authoritative.",
        "",
        "## History",
        "",
        "| Snapshot (UTC) | Label | Calls | Input | Output | Reasoning | Cache read | Cache write | Cost USD | Reported total |",
        "|---|---|---:|---:|---:|---:|---:|---:|---:|---:|",
    ]
    for r in rows:
        lines.append(
            f"| {r['timestamp_utc']} | {r.get('label', '')} | {r['llm_calls']} | {fmt(int(r['input']))} | "
            f"{fmt(int(r['output']))} | {fmt(int(r['reasoning']))} | {fmt(int(r['cache_read']))} | "
            f"{fmt(int(r['cache_write']))} | {float(r['cost_usd']):.6f} | {fmt(int(r['reported_tokens_total']))} |"
        )
    lines += [
        "",
        "Raw data: [`token-usage.csv`](token-usage.csv). Re-run `python tools/token_usage.py --label <tag>`",
        "to record a new snapshot (or from macOS/Linux with `OPENCODE_DB` pointing at the DB and `--session`).",
        "",
    ]
    with open(md_path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))
    return appended


def main():
    ap = argparse.ArgumentParser(description="Snapshot OpenCode token usage for a session")
    ap.add_argument("--db", default=default_db())
    ap.add_argument("--session", default=os.environ.get("OPENCODE_SESSION_ID", ""))
    ap.add_argument("--label", default="")
    ap.add_argument("--metrics-dir", default=os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "telemetry"))
    ap.add_argument("--json", action="store_true", help="print JSON snapshot and exit without writing files")
    args = ap.parse_args()
    if not args.session:
        sys.exit("no session id: pass --session or set OPENCODE_SESSION_ID")

    snap = snapshot(args.db, args.session)
    if args.json:
        print(json.dumps(snap, ensure_ascii=False, indent=2))
        return

    csv_path = os.path.join(args.metrics_dir, "token-usage.csv")
    md_path = os.path.join(args.metrics_dir, "token-usage.md")
    appended = write_outputs(snap, args.label, csv_path, md_path)
    print(f"session {snap['session_id']} ({snap['title']})")
    print(f"calls={snap['llm_calls']} input={snap['input']} output={snap['output']} reasoning={snap['reasoning']} "
          f"cache_read={snap['cache_read']} cache_write={snap['cache_write']} cost={snap['cost_usd']:.6f}")
    for m, a in sorted(snap["by_model"].items()):
        print(f"  {m}: calls={a['calls']} in={a['input']} out={a['output']} reasoning={a['reasoning']} cache_read={a['cache_read']}")
    print(f"ledger: {csv_path} ({'appended new snapshot' if appended else 'unchanged, not appended'})")
    print(f"report: {md_path}")


if __name__ == "__main__":
    main()
