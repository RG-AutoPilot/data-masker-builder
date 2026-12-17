# Tester guide - data-masker-builder

Thanks for helping us test this. It takes a **classification spreadsheet or a live SQL Server database** and produces a **Redgate Data Masker** masking set plus a review report. Your job: run it, see if the proposals make sense, and tell us where it's wrong.

Time needed: ~15 minutes for the offline walkthrough; ~30 with a database.

---

## 1. Prerequisites

- **Windows** with **Windows PowerShell 5.1+** (built in - open "Windows PowerShell").
- **Data Masker for SQL Server** installed (any 7.x). The scripts auto-find `DataMaskerCmdLine.exe`; if it's in a non-standard place, set it once:
  ```powershell
  $env:DATAMASKER_CMDLINE = "C:\Path\to\DataMaskerCmdLine.exe"
  ```
- Only for the **database** walkthrough (section 4): a SQL Server you can reach with **Windows authentication**, ideally a **restored copy** of a real DB (never production - masking overwrites data).

Unblock the scripts once after unzipping (they came from the internet):
```powershell
Get-ChildItem -Recurse .\data-masker-builder | Unblock-File
```

If PowerShell still refuses to run the scripts ("running scripts is disabled on this system"), allow them for the current window only:
```powershell
Set-ExecutionPolicy -Scope Process -ExecutionPolicy Bypass
```

---

## 2. Five-minute offline walkthrough (no database needed)

From the `data-masker-builder` folder:

```powershell
.\scripts\New-MaskingProposal.ps1 -FromCsv .\examples\sample-audit-sheet.csv -OutDir .\out
```

Open **`out\masking-proposal.html`** in a browser. You should see a tabbed report:
- **Dashboard** - coverage, confidence, how each decision was made, review queue.
- **Proposal** - every column, what we'd mask it with, editable (Mask? / Reviewer decision / Override template / Notes).
- **Needs Review** - the short list of genuine judgement calls.
- **Consistency** - cross-table risks (populated when run against a live DB).
- **Assumptions** - what we assumed.

Try the other two samples too - each is a different kind of sheet:
```powershell
.\scripts\New-MaskingProposal.ps1 -FromCsv .\examples\sample-columnlist.csv -OutDir .\out2
.\scripts\New-MaskingProposal.ps1 -FromCsv .\examples\sample-tdm-plan.csv  -OutDir .\out3
```

**What to check:** Do the masked columns look right? Is anything obviously PII missed, or obviously non-PII proposed? Are the review-queue items the ones a human should actually decide?

---

## 3. Try it with your own spreadsheet

Save your sheet as **CSV** (Excel: File > Save As > CSV). It can be any shape - a plain column list, a sheet with a `Masking` Yes/No column, or a Test Data Manager export with a `TRANSFORMER` column. Then:

```powershell
.\scripts\New-MaskingProposal.ps1 -FromCsv .\your-sheet.csv -OutDir .\out
```

If it says it can't find the table/column columns, note the header names it lists - that's useful feedback (we map header names in `reference\header-aliases.json`).

---

## 4. Try it against a database (produces a runnable set + verification)

> Use a **restored / disposable copy**. Masking permanently overwrites data. Avoid output paths containing `--`.

```powershell
# discover PII from the live schema -> proposal
.\scripts\New-MaskingProposal.ps1 -FromDatabase -Instance localhost -Database YourDb -OutDir .\out

# review out\masking-proposal.html / .csv, then build + run + verify:
.\scripts\Build-MaskingSet.ps1 -Proposal .\out\masking-proposal.json -Run
```

Then open **`out\validation-report.html`** - it shows the real `.DMSMaskSet` that was built and the before/after % of rows changed per column (expect ~100%).

---

## 5. The review loop (how a customer would use it)

1. Read `masking-proposal.html`.
2. Edit `masking-proposal.csv` - change `mask` (yes/no/review), set `reviewer_decision` (Approve/Override/Exclude), `reviewer_override_template`, `reviewer_notes`. (Or edit in the HTML Proposal tab and click **Download reviewed JSON**.)
   **Only rows with `mask` = `yes` are built.** Approve and Override do not change `mask`, so for a row that says `review`, set `mask` to `yes` as well.
3. Re-ingest and regenerate:
   ```powershell
   .\scripts\Import-Proposal.ps1 -Proposal .\out\masking-proposal.json -EditedCsv .\out\masking-proposal.csv
   ```
4. Re-open the HTML; only your changes should have changed.

---

## 6. What good looks like / what to report

Please capture:
- **Wrong classifications** - a column masked as the wrong type, PII missed, or non-PII proposed. (Column name + what you expected.)
- **Review queue** - too noisy? too empty? the right items?
- **Anything that errored** - copy the red PowerShell text and the command you ran.
- **The report itself** - is it clear enough to hand to a customer for sign-off? What's confusing?
- **Consistency findings** (DB mode) - did it catch/ miss cross-table copies?

A quick way to send results: zip just `masking-proposal.html`, `masking-proposal.csv`, `masking-proposal.json`, `not-proposed-columns.csv` and `validation-report.html` from your `out\` folder, plus a note. These hold column names and decisions, not data values. Don't send the rest of `out\` (`logs\`, the `.DMSMaskSet`, the `.parfile`): those carry your server and database names, and the logs haven't been checked for data.

---

## 7. Known limitations (expected, not bugs)

- Auto-builds **Substitution** rules only. Free-text (Search-Replace), email-from-name (Row-Internal), and cross-table sync (Table-to-Table) are **listed in `manual-rules.md`** for a GUI step, and consistency risks are **reported**, not auto-fixed.
- **SQL Server only.**
- Excel must be saved as **CSV** first.
- Output path must not contain `--` (Data Masker treats it as a comment).

Questions or results -> send back to Laura Copeland.
