# data-masker-builder

Build, review, and verify a **Redgate Data Masker for SQL Server** masking set from a
customer classification spreadsheet or a live database — with a report the customer can
sign off and iterate on. Designed for prospects evaluating **Redgate Data Masker /
Test Data Manager / Provision**.

Runs two ways:

- **As a Claude Code skill** — drop this folder into `.claude/skills/` and invoke it; `SKILL.md` drives the workflow. (Portable in principle to other assistants: the intelligence lives in the PowerShell scripts + the versioned tables in `reference/`, not in model-specific behaviour. A thin per-assistant instruction file is all that differs.)
- **Standalone** — run the PowerShell scripts directly; no AI required for the core path.

## What it produces

1. `masking-proposal.html` — at-a-glance review report (what will be masked, how, confidence, needs-review queue, FK/consistency findings).
2. `masking-proposal.csv` — the editable, round-trip version (approve / override / exclude per column).
3. `masking-proposal.json` — canonical source of truth.
4. `<db>.DMSMaskSet` + `.parfile` — the real masking set (connected mode).
5. `validation-report.html` — after running: per-column before/after % changed, consistency to confirm, GUI rules pending.
6. `manual-rules.md` — rules that need a GUI step (Search-Replace / Row-Internal / Table-to-Table).

## Layout

> **Testing this? Start with [TESTING.md](TESTING.md)** — a step-by-step tester walkthrough using the bundled synthetic examples in `examples/`.

```
data-masker-builder/
  SKILL.md                       # workflow entrypoint (Claude Code)
  README.md                      # this file
  TESTING.md                     # tester hand-off guide
  examples/                      # synthetic sample sheets (no real data)
  reference/
    AGENT_GUIDE.md               # how Data Masker works; verified rule types; gotchas
    DATASETS.md                  # dataset catalogue
    classification-playbook.md   # the ingestion/classification method
    proposal-format.md           # canonical JSON schema + round-trip contract
    column-templates.txt         # authoritative Data Masker column templates
    name-inference.json          # column-name -> template  (editable)
    transformer-map.json         # TDM transformer -> template  (editable)
    classification-map.json      # classification tag -> template  (editable)
    header-aliases.json          # sheet-header detection  (editable)
    classification-config.json   # noise filter, precision, precedence  (editable)
  scripts/
    DataMaskerLib.ps1  Classify-Lib.ps1  Proposal-Lib.ps1   # libraries
    New-MaskingProposal.ps1      # ingest -> proposal
    Import-Proposal.ps1          # re-ingest reviewer edits (round-trip)
    Build-MaskingSet.ps1         # proposal -> build -> run -> verify -> report
```

## Quickstart

```powershell
# From a live database (connected)
.\scripts\New-MaskingProposal.ps1 -FromDatabase -Instance localhost -Database AdventureWorks -OutDir .\out
.\scripts\Build-MaskingSet.ps1 -Proposal .\out\masking-proposal.json -Run

# From a spreadsheet (offline; save Excel as CSV first)
.\scripts\New-MaskingProposal.ps1 -FromCsv .\customer.csv -OutDir .\out
# ...customer edits masking-proposal.csv...
.\scripts\Import-Proposal.ps1 -Proposal .\out\masking-proposal.json -EditedCsv .\out\masking-proposal.csv
```

## Requirements

- Data Masker for SQL Server installed (`DataMaskerCmdLine.exe`; override with `$env:DATAMASKER_CMDLINE`).
- Windows PowerShell 5.1+ (scripts are ASCII, StrictMode-clean, no external modules).
- Connected mode: Windows-auth access to the SQL Server instance. No passwords are handled.

## Sharing with a customer

Zip the `data-masker-builder/` folder and send it. It contains **no customer data** — the
mapping tables are generic. A customer with Data Masker + PowerShell can run the scripts
directly; a customer with Claude Code can drop it into `.claude/skills/`. The editable
`reference/*.json` tables let an SE tune classification per engagement without touching code.

## Tuning

Edit the `reference/*.json` tables (add header aliases, name patterns, transformer/classification
mappings, adjust the noise filter or the confidence->mask policy). Changes are picked up on the
next run; classification stays deterministic and reproducible.

## Known limitations (v1)

- Auto-builds **Substitution** rules only (the CLI mapping-file path supports `independentlyMasked`
  substitution). Search-Replace / Row-Internal / **Table-to-Table sync** are surfaced in the report and
  `manual-rules.md` for a GUI step. FK/consistency risks are **detected and reported**, not yet auto-fixed.
- SQL Server only (Oracle is out of scope for v1).
- Excel `.xlsx` must be converted to CSV first (or read by an assistant); PowerShell 5.1 has no native xlsx reader.
- Avoid `--` in the output path — Data Masker's parfile parser treats it as a comment.
```
