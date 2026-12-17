# Masking proposal — canonical format & round-trip contract

The **proposal** is the single source of truth between ingestion (Phase 1) and set generation (Phase 2). It is a JSON file (`masking-proposal.json`). Two *views* are rendered from it:

- **`masking-proposal.html`** — the at-a-glance, sign-off report (tiles, confidence/basis bars, needs-review queue, per-table tables). Read-only.
- **`masking-proposal.csv`** — the editable, round-trip view. The reviewer edits the `reviewer_*` columns (and may flip `mask`), then hands it back; re-ingesting the CSV regenerates the JSON deterministically.

The JSON is authoritative. The CSV and HTML are always regenerated from it; when a reviewer edits the CSV, `Import-Proposal` merges the reviewer columns back into the JSON. Nothing is ever silently dropped — excluded and review rows stay in the file.

## Canonical record (one per candidate column)

```json
{
  "id": "c001",
  "schema": "dbo",
  "table": "Customer",
  "column": "FirstName",
  "data_type": "varchar",           // "(unknown)" if the sheet gave none and no schema export
  "max_length": 50,                  // null if unknown
  "nullable": true,                  // null if unknown
  "source_intent": "",               // verbatim transformer/classification the sheet gave, if any
  "security": null,                  // Low/Medium/High (Archetype C), else null
  "notes": "",                       // customer's free-text notes, preserved verbatim
  "mask": "yes",                     // yes | no | review   (the WHAT)
  "decision_basis": "Listed as sensitive",  // why we set mask (APPROVED=Y / Masking=Yes / classification / presence / flag blank)
  "rule_type": "Substitution",       // Substitution | Row-Internal | Search-Replace | Table-to-Table | (none)
  "column_template": "Given name",   // Data Masker template that drives the build; null if not buildable
  "dataset": "FNAMES",               // human-friendly label of the resulting dataset/technique
  "options": "",                     // e.g. "range 1940-2005", "UK postcode"
  "confidence": "high",              // high | medium | low | na       (the HOW)
  "basis": "Inferred from name",     // Given transformer | Mapped classification | Inferred from name | Inferred from name+type | No match | Excluded on sheet | Flag not set
  "buildable": true,                 // connected engine can auto-build this (Substitution + a template)
  "reviewer_decision": "",           // Approve | Override | Exclude   (reviewer fills in)
  "reviewer_override_template": "",  // reviewer can name a different column_template
  "reviewer_notes": ""
}
```

Top-level file:

```json
{
  "meta": { "product": "Data Masker for SQL Server", "generated": "<iso8601>",
            "source_files": ["..."], "instance": null, "database": null,
            "schema_default": "dbo", "mode": "connected|offline" },
  "assumptions": [ "..." ],
  "consistency_findings": [ /* see FK/consistency section below */ ],
  "columns": [ /* records */ ]
}
```

## Two-step resolution (never assume one implies the other)

1. **WHAT — `mask`.** Precedence (configurable in `classification-config.json` → `mask_flag_precedence`): explicit include/exclude flag (`Masking`/`APPROVED`/`Obfuscate`) → classification/security signal → presence-in-list. A blank flag ⇒ `mask="review"` (not a silent yes). Excluded rows are kept with `mask="no"` and become **disabled** rules, never deletions.
2. **HOW — `rule_type` + `column_template`.** Precedence: given transformer/defined-set (translate via `transformer-map.json`) → explicit classification (`classification-map.json`) → infer from column name (+ data type) via `name-inference.json`. Always record `basis` and `confidence`.

`confidence → mask` for inferred rows follows `classification-config.json → confidence_to_decision` (default: high/medium ⇒ yes, low ⇒ review). Bias to precision: a weak name match becomes `review`, not `yes`.

## CSV round-trip columns (exact order)

`id, schema, table, column, data_type, mask, rule_type, column_template, dataset, options, confidence, basis, security, notes, reviewer_decision, reviewer_override_template, reviewer_notes`

- The first 14 columns are the proposal (safe to read as context). The reviewer edits **`mask`** and the three **`reviewer_*`** columns.
- On re-ingest: `reviewer_decision=Exclude` ⇒ force `mask="no"`; `Override` + `reviewer_override_template` ⇒ replace `column_template` (and set `buildable` from whether that template is a real substitution template); `Approve` ⇒ lock the row as-is. `reviewer_notes` is preserved.

## FK / consistency findings

Populated by the connected engine (it has the live schema) — see `consistency_findings`:

```json
{ "kind": "shared-fk-column" | "same-name-across-tables" | "denormalized-copy",
  "columns": ["dbo.Orders.CustomerName", "dbo.Customer.Name"],
  "risk": "Masked in one table but not the other → values will disagree.",
  "suggestion": "Mask both with the same template, or add a Table-to-Table sync rule." }
```

These drive the report's **consistency** section and, if T2T auto-generation is enabled, the sync-rule generator.

## Mapping to the build

`Export-Mapping` turns the *approved* proposal into a Data Masker `mapping.json`: for every row with `mask="yes"` **and** `buildable=true` **and** a non-null `column_template`, emit `{ template: column_template, independentlyMasked: [ {schema,table,column} ] }`, grouped by template. Rows that are `mask="yes"` but not buildable (Search-Replace, Row-Internal, Table-to-Table) are written to a **`manual-rules.md`** worklist for the GUI, because `build --mapping-file` cannot express them (see memory: datamasker-mapping-file-schema).
