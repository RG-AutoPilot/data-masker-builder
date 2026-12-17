# Building Redgate Data Masker sets — a guide for a Claude agent

**Purpose:** enable an AI agent to build, run, and verify Redgate **Data Masker for SQL Server** masking sets reliably and autonomously. Every "VERIFIED" claim below was confirmed end-to-end on SQL Server 2025 with Data Masker 7.1.50 against the shipped `DMTest` sample and a restored `AdventureWorks` database.

---

## 0. The one rule that matters most

**Do NOT hand-author the `.DMSMaskSet` XML from scratch.** It is a proprietary format that embeds a *complete serialized snapshot of the database schema* (every table, column, index) inside the Rule Controller, plus an encrypted connection field. Hand-writing that snapshot is infeasible and fragile.

**Instead, let the CLI generate the set, then drive it with a mapping file.** This is the reliable, verified path:

```
DataMaskerCmdLine.exe build using-windows-auth \
  --instance <server> --database <db> \
  --masking-set-file <out.DMSMaskSet> \
  --log-directory <logs> \
  --parfile <out.parfile> \
  --mapping-file <mapping.json> \
  -s <schema> [-s <schema> ...]
```

`build` connects, introspects the schema, writes a valid masking set **with substitution rules already created** from the mapping file, and emits a matching PARFILE. No XML editing required. (VERIFIED on AdventureWorks: 6 substitution rules over 11 PII columns across 3 schemas, 100% of rows masked.)

### Fastest path for a customer database — one command

`sql/New-MaskingSetForDatabase.ps1` does the whole thing from just an instance + database name: it **auto-discovers PII columns** (by name), writes the mapping file, calls `build`, and (with `-RunAndVerify`) runs the set and confirms each column changed.

```powershell
.\New-MaskingSetForDatabase.ps1 -Instance <server> -Database <db> -RunAndVerify
```

VERIFIED on a freshly restored AdventureWorks: discovered 9 PII columns (names, email, address, SSN, credit card, DOB), built + ran the set, **9/9 columns masked, exit 0** — no manual steps. The agent should always **review the discovered column list** it prints and add/remove columns before trusting it on real customer data. Discovery deliberately:
- resolves **alias / user-defined types** to their base type (customer DBs use these heavily — e.g. AdventureWorks `Name`, `Phone`);
- **excludes primary-key and foreign-key columns** (masking a key breaks relationships);
- **skips code/flag/type columns** and columns too short to hold realistic values (e.g. `nchar(1)` gender).

---

## 1. Concepts

| Term | Meaning |
|---|---|
| **Masking set** (`.DMSMaskSet`) | The project file (XML). Contains options, one or more **Rule Controllers**, and rules. |
| **Rule Controller** | A database connection + an embedded schema snapshot. One per schema/connection. Rules hang off a controller. |
| **Rule Block** | Two-digit ordering bucket `00`–`99`. `00` = pre-processing (e.g. disable triggers/FKs), `01` = normal masking, `99` = post-processing (re-enable). Lower blocks run first. |
| **Stage** | Coarser ordering than blocks (Stage 0 controller-start/stop, Stage 1 the work). |
| **Dataset** | The pool of replacement values a substitution rule draws from (names, emails, cards…). Files live in the install's `DataSets` folder. |
| **Column template** | A named information type ("Given name", "Email address", …) the mapping file maps columns to; `build` turns each into the right dataset. |

## 2. Install layout (default)

```
C:\Program Files\Red Gate\Data Masker for SQL Server 7\
  DataMaskerCmdLine.exe      <- automation entry point (run in place; do NOT copy out)
  DataMasker.exe             <- the GUI
  DataSets\                  <- 150+ .dmds/.udef replacement datasets
  MaskingSets\               <- shipped sample sets (DMTest, Northwind, pubs)
  SampleDatabase\            <- scripts to build the DMTest sample DB
```

## 3. The CLI

```
DataMaskerCmdLine.exe --help
  build   Build a masking set for a database (optionally from a --mapping-file)
  run     Run a masking set using a PARFILE
  column-template list                 # lists all built-in information types
  column-template build-mapping-file   # builds a mapping file FROM SQL Data Catalog

build using-windows-auth  | build using-sql-auth --username <u> --password <p>
run --parfile <parfile>   | run PARFILE=<parfile>
```

**Exit codes (VERIFIED):** `0` = success. `200` = a rule failed at run time (a rule error halts every later rule in that controller — always read the log). Other non-zero = open/parse/permission problems.

**Prefer Windows auth** so no password is ever handled. `build using-windows-auth` writes `AuthenticationMode="Windows_Authentication"` and an encrypted-empty password automatically.

## 4. The mapping file (recommended way to create rules)

JSON. `template` must be one of the names from `column-template list`. (VERIFIED format.)

```json
{
  "source": "agent",
  "mappings": [
    { "template": "Given name",
      "independentlyMasked": [ { "schema": "Person", "table": "Person", "column": "FirstName" } ] },
    { "template": "Family name",
      "independentlyMasked": [ { "schema": "Person", "table": "Person", "column": "LastName" } ] },
    { "template": "Email address",
      "independentlyMasked": [ { "schema": "Person", "table": "EmailAddress", "column": "EmailAddress" } ] }
  ]
}
```

Common templates: `Title, Given name, Family name, Full name, Date of birth, Gender, Email address, Phone number, Street address, City, State, ZIP code, Full address, Country, Bank account number, Debit/credit card number, Social Security number, URL, IP address, Integer, Decimal, Short string, Long string, Date`. (Full list: `DataMaskerCmdLine.exe column-template list`.)

**Agent workflow to build a substitution set for any database:**
1. Query `INFORMATION_SCHEMA.COLUMNS` (or `sys.columns`) to find PII-looking columns.
2. Emit a mapping JSON assigning each to a template.
3. Run `build using-windows-auth ... --mapping-file mapping.json -s <schemas>`.
4. Run it (section 6) and verify (section 7).

## 5. The PARFILE

Plain text, `KEY=value`, no spaces around `=`. (VERIFIED — `build` emits this automatically.)

```
MASKINGSET=C:\path\to\set.DMSMaskSet
LOGFILEDIR=C:\path\to\logs
REPORTSDIR=C:\path\to\reports
DATASETSDIR=C:\Program Files\Red Gate\Data Masker for SQL Server 7\DataSets
INTERIM_REPORTS=false
```
Optional: `LOGINSUB=` to swap the connection at run time; `DMSSUBVALUE00..19` for `%DMSSUBVALUExx%` substitution in Command rules / WHERE clauses.

## 6. Running

```
DataMaskerCmdLine.exe run --parfile C:\path\to\set.parfile
```
Check the exit code. A per-run **Rule Statistics Report** is written to `REPORTSDIR` listing every rule, its type, RunState (`Complete`/`Errored`/`Not Run`), and row/column operation counts — this is the authoritative record of what ran.

## 7. Verifying (don't trust exit 0 alone — confirm the data changed)

Snapshot the target columns keyed by primary key **before** and **after**, then diff. Windows-auth via .NET, no sqlcmd needed. See `sql/Verify-Helpers.ps1` in this project for `Get-TableSnapshot` / `Compare-Snapshot`. Expect ~100% of non-null rows changed for substitution; for sync rules, additionally check referential integrity (no orphaned child rows).

## 8. Rule types and how to produce them

| Rule type | How to create it reliably | Status |
|---|---|---|
| **Substitution** | Mapping file + `build` (section 4). | ✅ VERIFIED, 2 databases |
| **Search-and-Replace** | Present in shipped `DMTest` set; edit a copy. | ✅ VERIFIED (ran, data changed) |
| **Table-to-Table sync** | Shipped `DMTest`; needs a RID index (usually PK) on the target. | ✅ VERIFIED |
| **Table-Internal / Row-Internal sync** | Shipped `DMTest`. | ✅ VERIFIED |
| **Command (T-SQL)** | Shipped `DMTest`; `SqlStmt` element holds the T-SQL. | ✅ VERIFIED |
| **Sync Manager** | Shipped `DMTest` (orchestrates staging + FK/trigger toggles). | ✅ VERIFIED |
| **Trigger / FK Disable-Enable** | Shipped `DMTest` (blocks 00/99). | ✅ VERIFIED |
| **Shuffle** | Author in GUI (no dataset needed); automate via CLI. | ✅ VERIFIED (100% of rows reordered) |
| **Insertion** | Author in GUI; set insert quantity + a dataset per column. | ✅ VERIFIED (rows inserted) |
| **Index Disable/Enable** | Disable rule in block 00, enable in block 99. | ✅ VERIFIED (index re-enabled at end) |
| **XML Masker** | Author in GUI; one rule per XPath/element → dataset. | ✅ VERIFIED (all nodes masked) |
| **JSON Masker** | Author in GUI; one rule per JSONPath/key → dataset. | ✅ VERIFIED (all nodes masked) |
| **Cross-DB (Mover / T2T / Command)** | Set the target DB (`TargetDatabaseName`); select the sync columns (empty list fails with `Select [] ... where 1=2`); make the T2T **depend on** the source substitution so it runs after masking. | ✅ VERIFIED (DMTest→DMTest2 100/100 when serialized) |
| **Refresh (Index/Trigger/FK/RowCount)** | Design-time GUI operations, not run-time maskable rules. | n/a |

**Why the GUI for some types:** their XML config has no shipped example to clone and cannot be generated by `build`. The robust pattern is: build the base set with the CLI (correct connection + schema snapshot), open it in `DataMasker.exe`, add the one rule, save. The saved file then runs headless via the CLI like any other.

## 9. Anatomy of the XML (for editing existing sets)

Top level: `<DMSSetContainer_MaskingSet>` → `<MaskingSetOptions>` (worker threads, stats options) → `<DMSSetContainer><DMSRuleBindingList>` → one `<RuleController>` per connection → rules.

**Connection block** (inside the controller; VERIFIED Windows-auth shape):
```xml
<N2KSQLServerEntity_Login>
  <ServerName Value="localhost" />
  <AuthenticationMode Value="Windows_Authentication" />
  <UserName Value="" />
  <EnPassword Value="ThK++OXUUIo=" />   <!-- encrypted empty; written by the CLI -->
  <DatabaseName Value="AdventureWorks" />
  <SchemaName Value="Person" />
  <SchemaTables> ... full schema snapshot ... </SchemaTables>
</N2KSQLServerEntity_Login>
```

**A substitution rule** (VERIFIED, v7.1 — see `results/sample_substitution_rule.xml`):
```xml
<RuleSubstitution>
  <DMSRule>
    <RuleBlock Value="01" /><RuleNumber Value="0010" /><RuleSubscript Value="-01" />
    <SerializedParentRuleID Value="01-0001" />   <!-- ties the rule to its controller -->
  </DMSRule>
  <TargetTableName Value="Person" />
  <WhereClauseAndSamplingContainer><WhereClauseMode Value="Where_NotNullOrEmpty" /> ... </WhereClauseAndSamplingContainer>
  <DMSPickedColumnAndDataSetCollection>
    <DMSPickedColumnAndDataSet>
      <N2KSQLServerEntity_PickedColumn><ColumnName Value="FirstName" /><DataType Value="nvarchar" /> ...</N2KSQLServerEntity_PickedColumn>
      <DataSet_MFNAME><UpperCaseText Value="False" /><UniqueValuesOnly Value="False" /></DataSet_MFNAME>
    </DMSPickedColumnAndDataSet>
  </DMSPickedColumnAndDataSetCollection>
</RuleSubstitution>
```
The dataset is a type-specific element (`DataSet_MFNAME` = given name, `DataSet_LNAMEL` = family name, etc.). Let `build --mapping-file` pick these — do not guess dataset codes by hand.

## 10. Gotchas (all learned the hard way here)

- **Placeholder databases in shipped sets.** The shipped `DMTest` set uses the literal token `DatabaseName` not just in the connection but baked into `TargetDatabaseName`, `SyncManagerTargetDatabase`, and `SqlStmt` bodies (`[DatabaseName].[dbo].[TMP_...]`). Editing only the connection leaves sync/command rules pointing at a non-existent DB → *"could not find target table object"* → the run halts. Replace the token **everywhere**. (Northwind/pubs don't have this.)
- **A rule error stops the whole controller.** Everything after the failed rule shows `Not Run`. Fix the first error and re-run.
- **Sync/T2T rules need a RID index** (typically the primary key) on the target table, or they can't build a join.
- **Benign telemetry error.** `UsageReporting error: The path is empty` in the log is harmless; ignore it.
- **Re-run cleanly.** Masking is destructive; rebuild/restore the DB before a fresh before/after comparison.
- **`build` schema scope.** Pass `-s <schema>` for each schema you target to keep the snapshot small and the build fast; omit to include all.
- **Concurrent rules that touch the same data clobber each other / read stale data.** Independent rules run in parallel (default `numWorkerThreads=2`). Two problems: (a) multiple XML/JSON/substitution rules writing the *same column* overwrite each other, so only some nodes mask; (b) a rule that consumes another rule's output — e.g. a Cross-DB Table-to-Table that should propagate *masked* values — can start before the source substitution finishes and copy the **un-masked original** instead. Fix: give the dependent rule an explicit **dependency** on the one it follows (or put it in a later rule block, or set `numWorkerThreads=1`). VERIFIED both ways: serialized → XML/JSON masked 20/20 every node and Cross-DB synced 100/100; parallel → random nodes unmasked and Cross-DB propagated originals.
- **Auto-named constraints break on rebuild.** A masking rule stores the name of the RID index it uses. If the table's PK is an auto-named constraint (`PK__DM_DOCS__8AD0…`), recreating the table gives it a *new* random name and the rule fails to build (*"failed to build"* / can't find the index). Always create tables with **explicitly named** primary keys (`CONSTRAINT PK_DM_DOCS PRIMARY KEY …`).
- **Alias / user-defined types.** When discovering columns, resolve `TYPE_NAME(c.system_type_id)` (base type), not `sys.types.name` — customer schemas wrap `nvarchar` in alias types (AdventureWorks `Name`, `Phone`, `AccountNumber`) and a naïve type filter silently skips the very PII columns you want.
- **Dataset must fit the column.** A dataset whose values are longer than the column fails at run time (`DataSetInsufficientValuesException` — e.g. the `Genders` "Male"/"Female" dataset into an `nchar(1)` column). Match dataset to column length, or pick a shorter dataset.
- **Don't mask keys.** Masking primary-key or foreign-key columns breaks relationships; exclude them from auto-discovery (mask the *data* columns, and use sync rules to propagate key changes if you must).
- **JSON masker: key vs path.** "Wildcard key name" wants the bare key (`firstName`); "Full JSONPath specification" wants `$.firstName`. Putting `$.firstName` in the wildcard box matches nothing and silently leaves the node unmasked.
- **XML/JSON node names are case-sensitive** and namespace-sensitive. For non-namespaced XML use a plain path (`/customer/firstName`), not the `/ns:Customer/...` placeholder.

## 11. Minimal end-to-end recipe (copy/paste mental model)

```
1. mapping.json      # columns -> templates
2. DataMaskerCmdLine.exe build using-windows-auth --instance localhost --database <DB> \
      --masking-set-file set.DMSMaskSet --log-directory logs --parfile set.parfile \
      --mapping-file mapping.json -s <schema>
3. DataMaskerCmdLine.exe run --parfile set.parfile      # expect exit 0
4. before/after diff on the mapped columns             # expect ~100% changed
5. read the Rule Statistics Report for per-rule states
```

## 12. Datasets

Substitution / XML / JSON masker rules draw replacement values from **datasets**. There are 148 supplied datasets (`DataSets\*.dmds`) plus user-defined `.udef`/`.udefc` text files. Full catalogue, common-PII quick-picks, and the per-rule options (unique values, uppercase, ranges, seeding/repeatability, correlated multi-column datasets, `donothing`/`nulls` utilities) are in **`results/DATASETS.md`**. When using `build --mapping-file`, let the tool pick the dataset from the column template rather than hard-coding identifiers.

---

*Companion scripts in this project (`sql/`): `Sql-Helpers.ps1`, `Verify-Helpers.ps1`, `Run-AndVerify.ps1`, `Repoint-MaskingSet.ps1`, plus DB setup/restore scripts. Dataset reference: `results/DATASETS.md`.*
