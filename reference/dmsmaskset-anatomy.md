# `.DMSMaskSet` anatomy

There is no published XSD for Data Masker for SQL Server masking sets, and none ships with the product install. This is a map of the XML, worked out by reading real files. It is not an official schema.

**Sources.** The tree in sections 1 to 3 was checked against a set that `DataMaskerCmdLine.exe build` generated on 2026-12-17 (`DMSVersion` 7.1.50.9893). The Row-Internal, Search-Replace and Table-to-Table rules in section 4 come from an earlier GUI-built sample (7.1.38) and were not regenerated, so treat them as less certain.

**Read before editing.** Don't hand-build a set from scratch. The Rule Controller holds a full snapshot of the database schema and an encrypted connection field. Generate the set with the CLI (`build` plus a mapping file, which is what `scripts/Build-MaskingSet.ps1` does), then add anything else in the GUI. See `AGENT_GUIDE.md` sections 0 and 9.

---

## 1. Top level

Every element stores its value in a `Value` attribute, for example `<RuleBlock Value="01" />`.

```
DMSSetContainer_MaskingSet
├── DMSVersion                  Value = product version that wrote the file
├── MaskingSetId
├── MaskingSetOptions           ~30 set-wide options (numWorkerThreads, logging, stats tables...)
└── DMSSetContainer
    └── DMSRuleBindingList      every rule, in order
        ├── RuleController      connection + schema snapshot (one per set)
        ├── TriggerMgrRule      block 00: DISABLE_TRIGGERS
        ├── TriggerMgrRule      block 99: ENABLE_TRIGGERS
        └── Rule...             the masking rules (RuleSubstitution, etc.)
```

## 2. The DMSRule header (on every rule)

```
DMSRule
├── RuleBlock               execution group: 00 = pre, 01 = main, 99 = post
├── RuleNumber              0001, 0002... unique within the set
├── RuleSubscript
├── SerializedParentRuleID  dependency, e.g. 01-0001 = runs after that rule
├── IsDisabled, IsBulk, CommitFreq, IsManagedRule
├── WantMultipleActiveResultSets, ForceIsNullsOff, ExpandedState
├── UserSpecifiedRIDIndexEnabled, UserSpecifiedRIDIndex
└── Description
```

`TriggerMgrRule` adds `TriggerManagerActionType` (`DISABLE_TRIGGERS` / `ENABLE_TRIGGERS`).

## 3. The Rule Controller

```
RuleController
├── DMSRule
├── DMSSchemaEntity_Login
│   └── N2KSQLServerEntity_Login
│       ├── ServerName, DatabaseName, SchemaName
│       ├── AuthenticationMode, UserName, RememberPassword
│       ├── EnPassword                     encrypted; don't edit
│       ├── WantCloudConnection, ConnectionTimeout
│       ├── OnlyTablesWithRowsWereFetched
│       ├── SchemaTables       → DMSSchemaEntity_Table (each with its columns)
│       ├── ExcludedTables
│       ├── SchemaIndexes      → DMSSchemaEntity_Index
│       ├── ExcludedIndexes
│       ├── SchemaForeignKeys  → DMSSchemaEntity_ForeignKey
│       ├── SchemaTriggers
│       └── SchemaIndexWithTableLists
└── IDColName, PKNamePrefix, StatsTabPrefix, StatsInTableDB, StatsDatabaseName, StatsSchemaName
```

Rules only bind to columns the controller knows about. This is why a set has to be built (or refreshed) against the real database.

## 4. Rule types

### RuleSubstitution (verified, 7.1.50)

Replaces column values from a dataset. One rule can cover several columns in one table.

```
RuleSubstitution
├── DMSRule
├── TargetTableName
├── UseDefaultCommitFrequency
├── WhereClauseAndSamplingContainer
│   └── WhereClause, WhereClauseMode (default Where_NotNullOrEmpty),
│       WantSamplePercent, SamplePercentage, WantRowLimit, RowLimit,
│       WantDistinctSet, ForceInLineNullSkips
├── RangeOptionsContainer   RangeClause, RangeLow, RangeHigh
└── DMSPickedColumnAndDataSetCollection
    └── DMSPickedColumnAndDataSet           one per column
        ├── N2KSQLServerEntity_PickedColumn
        │   └── ColumnName, ColumnFullDataType (e.g. nvarchar(50)), DataType,
        │       OrdinalPosition, ColumnConversionWrapper, ColumnConversionEnabled,
        │       IsPseudoColumn, DisplayUndefinedTextIfDatatypeNotDefined
        └── DataSet_<CODE>                  the dataset and its options
```

Dataset codes seen so far (Data Masker ships 100+; `DATASETS.md` has the catalogue):

| Code | Masks | Seen in |
|---|---|---|
| `DataSet_MFNAME` | First names | 7.1.50 build |
| `DataSet_LNAMEL` | Last names | both |
| `DataSet_NAMFLX` | Full names | 7.1.50 build |
| `DataSet_EMADDR` | Email addresses | 7.1.50 build |
| `DataSet_DATFUD` | Dates | 7.1.50 build |
| `DataSet_ZIPCOR` | ZIP / postcode (correlated) | 7.1.50 build |
| `DataSet_RDUSTL` | Phone numbers | 7.1.50 build |
| `DataSet_FNAMES` | First names | 7.1.38 sample |
| `DataSet_CONAME` | Company names | 7.1.38 sample |
| `DataSet_STADDR` | Street address | 7.1.38 sample |
| `DataSet_UKPCOR` | UK postcode/region (correlated) | 7.1.38 sample |
| `DataSet_RNDALN` | Random alphanumeric (`TemplateString`) | 7.1.38 sample |
| `DataSet_RWORDS` | Random words | 7.1.38 sample |
| `DataSet_USRDEF` | User-defined file (`DataSetFilename`) | 7.1.38 sample |

Common options on name datasets: `UpperCaseText`, `UniqueValuesOnly`.

### RuleRowInternal (7.1.38 sample only)

Builds a column from other columns in the same row, for example an email from first and last name:

```
TargetColumnName  = "EmailAddress"
ReplacementClause = "FirstName+'.'+LastName+'@'+DMSPARAM1+DMSPARAM2"
DMSPickedParamAndDataSetCollection   binds DMSPARAMn to datasets
```

### RuleSearchReplace (7.1.38 sample only)

Pattern-based redaction inside free text, e.g. `DMSSeaRepOperation_RndOut` with `SelectAlpha` / `SelectNumeric`. A sensible default for notes columns.

### RuleTableToTable (7.1.38 sample only)

Copies masked values across tables so the same person is masked the same way everywhere: `JoinColumnCollection` (how rows match) plus `SyncColumnCollection` (what gets copied). Give it a dependency on the rule that masks the source, or it can copy the unmasked originals (see `AGENT_GUIDE.md` section 10).
