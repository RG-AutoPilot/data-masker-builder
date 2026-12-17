---
name: data-masker-builder
description: >
  Build a Redgate Data Masker for SQL Server masking set from a customer classification
  spreadsheet (Excel/CSV) or a live database connection, then verify it and produce a
  review report. Use whenever someone wants to mask/anonymise/obfuscate PII in a SQL
  Server database, evaluate Redgate Data Masker or Test Data Manager / Provision, turn a
  data-classification sheet into masking rules, generate or review a .DMSMaskSet, or check
  that the right columns are masked and referential integrity is preserved.
---

# Data Masker builder

Turn any of these into a reviewed, verified Data Masker masking set:

- **A classification spreadsheet** (CSV/Excel) — a column list, a TDM masking plan, or an audit sheet with a `Masking` flag. Structure varies; the skill normalises it.
- **A live SQL Server database** — auto-discover PII columns from the schema.

The flow is always: **ingest -> propose -> review -> generate -> verify -> iterate.** You never hand-author the `.DMSMaskSet` XML; the CLI builds it from a mapping file.

## Prerequisites

- **Data Masker for SQL Server** installed (the skill finds `DataMaskerCmdLine.exe`; override with `$env:DATAMASKER_CMDLINE`).
- **Windows PowerShell 5.1+** (guaranteed on Windows). All scripts are PowerShell; no other runtime needed.
- **Connected mode** also needs Windows-auth access to the SQL Server instance (no passwords are ever handled).

## Two modes

| Mode | You have | What you get |
|---|---|---|
| **Connected** | A reachable SQL Server + (optionally) a sheet | Full path: proposal -> real `.DMSMaskSet` -> run -> before/after verification -> validation report, plus FK/consistency checks. |
| **Offline** | Only a spreadsheet, no DB from here | The reviewable **proposal** (HTML+CSV+JSON). The customer builds the set later against their DB (open the mapping in Data Masker, or run the build step where the DB is reachable). |

## Workflow

### 1. Ingest + propose

**From a spreadsheet** (CSV/TSV). If the customer sent `.xlsx`, first convert it to CSV — either ask them to *Save As CSV*, or (if you are an assistant with spreadsheet tooling) read the sheet and write a CSV with the same columns. Do **not** copy customer data into the skill folder.

```powershell
.\scripts\New-MaskingProposal.ps1 -FromCsv <path-to.csv> -OutDir .\out
# add -Instance <srv> -Database <db> to also run FK/consistency checks
```

**From a live database:**

```powershell
.\scripts\New-MaskingProposal.ps1 -FromDatabase -Instance <srv> -Database <db> -OutDir .\out [-Schemas dbo,Sales]
```

This writes `out\masking-proposal.{json,html,csv}`. The **JSON** is the source of truth; the **HTML** is the at-a-glance sign-off report; the **CSV** is the editable round-trip.

### 2. Review

Give the customer `masking-proposal.html` (open in a browser) to review, and `masking-proposal.csv` to edit. They can:
- flip **`mask`** (yes/no/review),
- set **`reviewer_decision`** = Approve / Override / Exclude,
- name a different template in **`reviewer_override_template`**,
- add **`reviewer_notes`**.

Pay attention to the **needs-review queue** (blank flags, no-match, low confidence) and the **consistency findings** (same value in multiple tables; FK-linked columns).

### 3. Re-ingest the edits (round-trip)

```powershell
.\scripts\Import-Proposal.ps1 -Proposal .\out\masking-proposal.json -EditedCsv .\out\masking-proposal.csv
```

Regenerates the HTML/CSV from the merged JSON. Deterministic: only what the reviewer changed changes.

### 4. Generate + verify (connected mode)

```powershell
.\scripts\Build-MaskingSet.ps1 -Proposal .\out\masking-proposal.json -Instance <srv> -Database <db> -Run
```

Proposal -> `mapping.json` -> `DataMaskerCmdLine build using-windows-auth` -> `.DMSMaskSet` + parfile -> run -> before/after verification -> `validation-report.html`. Columns whose technique the CLI can't build (Search-Replace, Row-Internal, Table-to-Table) are written to `manual-rules.md` for a GUI step. Omit `-Run` to build without executing.

### 5. Iterate

The customer reads `validation-report.html` (per-column % changed, consistency to confirm, GUI rules pending), edits the CSV, and you loop from step 3. This is how they reach confidence.

## Your job at the edges (keep it deterministic)

The classification is done by versioned tables in `reference/` — not by free reasoning. You step in only to:
1. **Fix unrecognised headers** — if ingestion can't find `table`/`column`, add aliases to `reference/header-aliases.json`.
2. **Resolve ambiguous flags** — if a sheet has several intent columns (`Masking` vs `Obfuscate` vs `DummyInfo`), ask which is authoritative and set `mask_flag_precedence` in `reference/classification-config.json`.
3. **Teach new patterns** — a genuinely novel PII column name the tables miss: add a rule to `reference/name-inference.json` (template must exist in `column-templates.txt`), don't hand-classify one row.
4. **Note locale** — UK vs US etc., so national-ID/postcode templates and dataset options fit.

See `reference/classification-playbook.md` for the full method and `reference/proposal-format.md` for the schema.

## Safety

- **Masking is destructive.** Always run against a **restored copy**, never production. The scripts say so; repeat it to the customer.
- **Never mask primary-key or foreign-key columns** — it breaks joins. The connected path excludes them automatically; in offline mode, exclude obvious `*_id`/`*key` names.
- **Avoid `--` in the output path** — Data Masker's parfile parser treats `--` as a comment and truncates the path.
- Windows authentication throughout; no passwords are stored or handled.

## Reference

`reference/AGENT_GUIDE.md` (how Data Masker works, verified rule types, gotchas), `reference/DATASETS.md` (dataset catalogue), `reference/classification-playbook.md`, `reference/proposal-format.md`, and the editable mapping tables (`name-inference.json`, `transformer-map.json`, `classification-map.json`, `header-aliases.json`, `classification-config.json`).
