# Classification playbook

How a customer classification sheet becomes a reviewed masking proposal. The **deterministic tables do the classifying**; the AI assistant only handles the messy edges and genuine judgement calls. This keeps results reproducible, auditable, and portable across assistants.

## What is deterministic (scripts + versioned tables) vs. AI-at-the-edges

**Deterministic (always):**
- Header detection & aliasing → `reference/header-aliases.json`
- The WHAT/HOW two-step resolution → `reference/proposal-format.md`
- Transformer → template → `reference/transformer-map.json`
- Classification → template → `reference/classification-map.json`
- Column-name inference → `reference/name-inference.json`
- Noise/precision knobs → `reference/classification-config.json`

`Import-Classification.ps1` runs all of the above and writes `masking-proposal.json`. Re-running on the same input gives the same output.

**AI-at-the-edges (only when the deterministic pass can't decide):**
1. **Unrecognised headers.** If `Import-Classification` reports headers it couldn't alias to `table`/`column`, read them and propose additions to `header-aliases.json` (show the user the diff; don't guess silently).
2. **Ambiguous flag semantics (spec G2).** If a sheet has several intent columns (`Masking`, `Obfuscate`, `DummyInfo`, `Approved`), confirm with the user which is authoritative, then set `mask_flag_precedence` in `classification-config.json`. Do not assume.
3. **Genuinely novel column names** the inference table misses. Suggest a new `name-inference.json` rule (with a template that exists in `column-templates.txt`) rather than hand-classifying one row — so the knowledge is captured and reused.
4. **Locale.** If the data is clearly one region (UK postcodes/NI numbers, US ZIP/SSN), note it so the dataset options and the correct national-ID template are chosen.

The rule: **the AI edits the tables, the tables classify the data.** Never let the AI free-classify rows in a way that isn't captured back into a versioned table — that reintroduces non-determinism and breaks portability to Copilot/Gemini.

## Archetype detection (from the two questions each sheet answers)

| Archetype | WHAT to mask | HOW to mask | Data types? | Detect by |
|---|---|---|---|---|
| A — column list only | presence ⇒ candidate | infer from name | usually no | only schema/table/column headers |
| B — TDM masking plan | `APPROVED` Y/N | given via `TRANSFORMER`/`DEFINEDSET` | no | a `TRANSFORMER` header present |
| C — audit sheet | `Masking`=Yes (+`Obfuscate`,`Security`) | infer from name **+ data type** | yes | `Masking`/`Obfuscate` + `Data Type` headers |

WHAT and HOW are resolved **independently** — a sheet can tell you what but not how (A, C) or give both (B).

## Precision bias (evaluation-critical)

In an evaluation, a false positive (masking a non-PII `StatusCode`) reads as "the tool is dumb" and is worse than a flagged miss. So:
- Apply the `noise_regex` and `min_char_len` filters before inference.
- Exclude key/FK columns from auto-mask (masking a key breaks joins) — the connected engine detects these from the live schema; in offline mode, exclude obvious `*_id`/`*key` names.
- A weak/low-confidence name match ⇒ `mask="review"`, surfaced in the needs-review queue, not auto-masked.

## Nothing disappears

Every input row lands in the proposal exactly once: masked, excluded (kept as a disabled rule), or flagged for review. Customer `Notes`, `Security` and lifecycle flags (`Deletable`, `To be Deleted from Prod`) travel through verbatim — surfaced for context, out of masking scope.

## Then

Hand the HTML to the customer for sign-off; hand them the CSV to edit. Re-ingest the edited CSV, regenerate, and — in **connected mode** — build/run/verify and produce the validation report. See `SKILL.md` for the end-to-end flow.
