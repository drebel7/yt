#!/usr/bin/env python3
"""Deterministic triage for drug topics in local transcript files.

Scans every *.txt transcript for a set of drug patterns and writes:
  - a CSV with per-file counts per drug, evidence keywords and safety keywords;
  - a Markdown table sorted by total drug hits.

No network, no LLM, no model calls.

Spec format (JSON):
{
  "topic": "antiparasitic-drugs",
  "drugs": {
    "ivermectin": "iwermektyn|ivermect",
    "fenbendazole": "fenbendazol",
    "mebendazole": "mebendazol"
  }
}

Usage:
  python3 .opencode/skills/transcript-drug-research/scripts/drug_triage.py \
    --spec drugs.json --root transkrypcje \
    --csv transkrypcje/_tematy/antiparasitic-drugs.csv \
    --md transkrypcje/_tematy/antiparasitic-drugs-triage.md
"""
import argparse
import csv
import json
import os
import re
from datetime import date

HEADER_RE = {
    "title": re.compile(r"^Title:\s*(.+)$", re.M),
    "url": re.compile(r"^URL:\s*(\S+)$", re.M),
    "published": re.compile(r"^Published:\s*(\d{4}-\d{2}-\d{2})", re.M),
    "language": re.compile(r"^Language:\s*(\S+)$", re.M),
}

EVIDENCE = {
    "in_vitro": r"in vitro|cell line|komórk|hodowl",
    "animal": r"\bmice\b|\bmouse\b|\brat[s]?\b|zwierz|mysz",
    "case_series": r"case series|case report|seria przypadk|opis przypadku",
    "rct": r"randomi[sz]|randomi[sz]ed|\bRCT\b|placebo",
    "trial": r"\btrial\b|badani[eau] klinicz|clinical trial",
    "meta": r"meta.?analys|przegląd systematyczn|systematic review",
    "regulator": r"\bFDA\b|\bEMA\b|\bWHO\b|\bURPL\b|regulator",
}

SAFETY = {
    "pregnancy": r"pregnan|ciąż|ciąż|беремен",
    "liver": r"hepatotox|wątrob|proby wątrob|ALT\b|AST\b",
    "neuro": r"neurotox|drętw|spląt|zawroty|seizure|padaczk",
    "overdose": r"overdos|przedawkow|toxicit|toksyczn",
    "interaction": r"interaction|interakcj|CYP3A4|P-?gp",
    "veterinary": r"veterinar|weterynar|dog deworm|preparat dla zwierz",
}

OFFLABEL = r"off.?label|poza wskazan|poza rejestracj|repurpos|reposition"


def read_header(text):
    out = {}
    for key, rx in HEADER_RE.items():
        m = rx.search(text)
        out[key] = m.group(1).strip() if m else ""
    return out


def count(rx, text):
    return len(re.findall(rx, text, re.I))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--spec", required=True)
    ap.add_argument("--root", default="transkrypcje")
    ap.add_argument("--csv", required=True)
    ap.add_argument("--md", required=True)
    args = ap.parse_args()

    spec = json.load(open(args.spec, encoding="utf-8"))
    drugs = spec["drugs"]
    rows = []

    for dirpath, dirnames, filenames in os.walk(args.root):
        dirnames[:] = [d for d in dirnames if d not in (".staging", ".archives", "_tematy")]
        for fn in filenames:
            if not fn.endswith(".txt"):
                continue
            path = os.path.join(dirpath, fn)
            try:
                text = open(path, encoding="utf-8", errors="ignore").read()
            except OSError:
                continue
            counts = {name: count(rx, text) for name, rx in drugs.items()}
            total = sum(counts.values())
            if total == 0:
                continue
            h = read_header(text)
            row = {
                "date": h["published"],
                "channel": os.path.basename(dirpath),
                "title": h["title"],
                "url": h["url"],
                "language": h["language"],
                "file": os.path.relpath(path, args.root),
                "total": total,
            }
            row.update(counts)
            row["offlabel"] = count(OFFLABEL, text)
            for name, rx in EVIDENCE.items():
                row[f"ev_{name}"] = count(rx, text)
            for name, rx in SAFETY.items():
                row[f"safe_{name}"] = count(rx, text)
            rows.append(row)

    rows.sort(key=lambda r: (-r["total"], r["date"]))
    fields = ["date", "channel", "title", "url", "language", "file", "total"] + \
             list(drugs.keys()) + ["offlabel"] + \
             [f"ev_{k}" for k in EVIDENCE] + [f"safe_{k}" for k in SAFETY]

    os.makedirs(os.path.dirname(args.csv) or ".", exist_ok=True)
    with open(args.csv, "w", newline="", encoding="utf-8") as f:
        w = csv.DictWriter(f, fieldnames=fields)
        w.writeheader()
        w.writerows(rows)

    lines = [
        f"# Drug triage — {spec.get('topic', '')}",
        "",
        f"Deterministic regex triage (no LLM). Files with any match: **{len(rows)}**. "
        f"Total drug hits: **{sum(r['total'] for r in rows)}**.",
        "",
        "| Date | Channel | Title | " + " | ".join(drugs) + " | off-label | evidence | safety |",
        "| --- | --- | --- | " + " | ".join(["---:"] * len(drugs)) + " | ---: | --- | --- |",
    ]
    for r in rows:
        ev = ", ".join(k.replace("ev_", "") for k in EVIDENCE if r.get(f"ev_{k}", 0) > 0)
        sf = ", ".join(k.replace("safe_", "") for k in SAFETY if r.get(f"safe_{k}", 0) > 0)
        drug_cells = " | ".join(str(r[d]) for d in drugs)
        title = r["title"].replace("|", "\\|")
        lines.append(f"| {r['date']} | {r['channel']} | {title} | {drug_cells} | {r['offlabel']} | {ev} | {sf} |")
    lines += ["", f"_Generated: {date.today().isoformat()}_"]
    open(args.md, "w", encoding="utf-8").write("\n".join(lines) + "\n")
    print(f"{len(rows)} files, {sum(r['total'] for r in rows)} hits -> {args.csv}, {args.md}")


if __name__ == "__main__":
    main()
