---
name: transcript-drug-research
description: Use when the user asks for a transcript-based review of a drug, drug class, or off-label use (e.g. ivermectin, fenbendazole, mebendazole, rapamycin, metformin). Deterministic regex search first, then LLM synthesis into three evidence-linked reports.
---

# Transcript Drug Research

Specialization of `transcript-topic-research` for drugs, drug classes and off-label
uses. It keeps the same rule: **search first without an LLM**, then read and synthesize.

Use it for questions like:

- “Find every transcript about <drug> and summarize off-label uses.”
- “Compare <drug A> and <drug B> across my transcripts.”
- “What do my sources say about <drug> in cancer / COVID / longevity?”

## Rules

- Deterministic search first. No model calls until the candidate list exists.
- Separate **approved use**, **off-label use**, **preclinical mechanism**,
  **human evidence**, and **regulatory position**.
- Never turn a case report or a mouse study into a clinical recommendation.
- No dosing advice. If doses appear in sources, label them as “reported in the source,
  not a recommendation”.
- For health topics add a disclaimer: educational material, not medical advice.
- Cite channel, date, YouTube link and local file for every claim.

## Step 1 — Build the drug spec

Create a JSON file, for example `transkrypcje/_tematy/<slug>-spec.json`:

```json
{
  "topic": "antiparasitic-drugs",
  "drugs": {
    "ivermectin": "iwermektyn|ivermect",
    "fenbendazole": "fenbendazol",
    "mebendazole": "mebendazol"
  }
}
```

Pattern tips:

- Use **stems**, not full words: `iwermektyn` matches `iwermektyna`, `iwermektyny`,
  `iwermektynie`, `iwermektyną`.
- Add English and local-language spellings: `ivermect`, `iwermektyn`.
- Add common brand names only when the user asks for them (e.g. `Stromectol`, `Vermox`).
- Auto-captions misspell names; add 1–2 likely variants if the first pass is thin
  (e.g. `fenbendazol|fenben`, `mebendazol|meben`).
- Keep patterns case-insensitive.

## Step 2 — Deterministic search

Full index (reuse the generic skill's script):

```bash
python3 .opencode/skills/transcript-topic-research/scripts/topic_search.py \
  --topic <slug> --label "<Label>" \
  --pattern 'iwermektyn|ivermect|fenbendazol|mebendazol' \
  --root transkrypcje \
  --out transkrypcje/_tematy/<slug>.md \
  --json transkrypcje/_tematy/<slug>.json
```

Drug-aware triage (per-drug counts, off-label/evidence/safety flags):

```bash
python3 .opencode/skills/transcript-drug-research/scripts/drug_triage.py \
  --spec transkrypcje/_tematy/<slug>-spec.json \
  --root transkrypcje \
  --csv transkrypcje/_tematy/<slug>-triage.csv \
  --md transkrypcje/_tematy/<slug>-triage.md
```

Read the triage table. Prioritize:

1. files with high per-drug counts;
2. titles containing `cancer`, `tumor`, `COVID`, `off-label`, `trial`, `FDA`;
3. files with both `offlabel > 0` and high drug counts;
4. specialist channels over general commentary.

## Step 3 — Read and label evidence

For each selected file, extract claims and tag them:

| Label | Meaning |
|---|---|
| **A — approved** | registered indication, label information |
| **B — RCT / systematic review** | randomized or pooled human evidence |
| **C — observational** | cohort, registry, case series |
| **D — preclinical** | in vitro, animal |
| **E — anecdote / opinion** | single case, personal experience, commentary |
| **R — regulatory** | FDA, EMA, WHO, URPL position |

Record: claim, drug, indication, dose if stated, channel, date, URL, local file.

## Step 4 — Write reports

Same layout as `transcript-topic-research`:

```text
docs/tematy/<slug>/
├─ README.md
├─ 01-short.md      # 250–600 words
├─ 02-medium.md     # 1000–1600 words
└─ 03-long.md       # 2000–5000 words
```

Mandatory sections for drug topics:

1. **Status rejestracyjny** — approved indications, human vs veterinary.
2. **Zastosowania off-label** — separate section per indication.
3. **Mechanizmy** — preclinical, clearly labelled.
4. **Dowody u ludzi** — RCT, observational, case series; quality table.
5. **Dawki opisywane w źródłach** — “not a recommendation”.
6. **Bezpieczeństwo** — contraindications, interactions, overdose, pregnancy.
7. **Kiedy zgłosić się do lekarza**.
8. **Różnice między źródłami** — who claims what.
9. **Otwarte pytania badawcze**.
10. **Bibliografia** — numbered, with YouTube link and local file.

Include a table:

| Evidence level | Example | What it supports |
|---|---|---|
| In vitro | cell lines | mechanism only |
| Animal | xenografts | potential, not human efficacy |
| Case series | 3 patients | hypothesis |
| RCT | large trial | clinical efficacy |
| Regulatory | FDA/EMA | market status |

## Step 5 — Quality check

- Every citation resolves to an existing file and URL.
- No claim is presented as fact without a source or an “outside context” label.
- No dosing recommendation; reported doses are explicitly labelled.
- Off-label and approved uses are not mixed.
- Veterinary drugs are flagged as not for human use.
- Word counts match the target ranges.
- Add the disclaimer to all three reports.

## Step 6 — Save the search artefacts

Keep these local (ignored by git if under `transkrypcje/`):

- `<slug>.md` / `<slug>.json` — thematic index;
- `<slug>-triage.csv` / `<slug>-triage.md` — per-drug triage;
- `<slug>-notes.md` — working notes.

Reports in `docs/tematy/<slug>/` are summaries, not copies of transcripts.
