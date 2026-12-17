<#
DataMaskerLib.ps1
-----------------
Shared library for the "data-masker-builder" skill. Self-contained (no external
modules): SQL Server access via .NET SqlClient with Windows Authentication, plus
all the logic to classify columns, drive Data Masker's command-line, verify a run,
and assemble the data for a validation report.

Dot-source it:  . "$PSScriptRoot\DataMaskerLib.ps1"

No passwords are ever handled: connections use Integrated Security, and the
Data Masker build uses `using-windows-auth`.
#>

Set-StrictMode -Version Latest

# ---------------------------------------------------------------------------
# 0. Locating Data Masker
# ---------------------------------------------------------------------------
function Get-DataMaskerExe {
    <# Resolve DataMaskerCmdLine.exe. Override with $env:DATAMASKER_CMDLINE. #>
    param([string]$Override = $env:DATAMASKER_CMDLINE)
    if ($Override -and (Test-Path $Override)) { return (Resolve-Path $Override).Path }
    $candidates = @(
        'C:\Program Files\Red Gate\Data Masker for SQL Server 7\DataMaskerCmdLine.exe'
        'C:\Program Files (x86)\Red Gate\Data Masker for SQL Server 7\DataMaskerCmdLine.exe'
    )
    # Also scan any versioned "Data Masker for SQL Server *" folder under Red Gate.
    foreach ($root in @('C:\Program Files\Red Gate','C:\Program Files (x86)\Red Gate')) {
        if (Test-Path $root) {
            Get-ChildItem $root -Directory -Filter 'Data Masker for SQL Server*' -ErrorAction SilentlyContinue |
                ForEach-Object { $candidates += (Join-Path $_.FullName 'DataMaskerCmdLine.exe') }
        }
    }
    foreach ($c in $candidates) { if (Test-Path $c) { return $c } }
    throw "DataMaskerCmdLine.exe not found. Set `$env:DATAMASKER_CMDLINE to its full path, or install Data Masker for SQL Server."
}

function Get-DataMaskerDataSetsDir {
    param([string]$Exe = (Get-DataMaskerExe))
    $dir = Join-Path (Split-Path $Exe -Parent) 'DataSets'
    if (-not (Test-Path $dir)) { throw "DataSets folder not found next to $Exe" }
    return $dir
}

# ---------------------------------------------------------------------------
# 1. SQL Server helpers (Windows Auth only)
# ---------------------------------------------------------------------------
function Get-DmSqlConnection {
    param([Parameter(Mandatory)][string]$Instance, [string]$Database = 'master')
    $cs = "Server=$Instance;Database=$Database;Integrated Security=True;TrustServerCertificate=True;Connect Timeout=15"
    $c = New-Object System.Data.SqlClient.SqlConnection $cs
    $c.Open(); return $c
}

function Invoke-DmQuery {
    param([Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Sql,
          [string]$Database = 'master',[int]$TimeoutSec = 120)
    $c = Get-DmSqlConnection -Instance $Instance -Database $Database
    try {
        $cmd = $c.CreateCommand(); $cmd.CommandTimeout = $TimeoutSec; $cmd.CommandText = $Sql
        $da = New-Object System.Data.SqlClient.SqlDataAdapter $cmd
        $dt = New-Object System.Data.DataTable; [void]$da.Fill($dt)
        return ,$dt        # comma stops PowerShell unrolling the DataTable
    } finally { $c.Close() }
}

function Invoke-DmScalar {
    param([Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Sql,
          [string]$Database = 'master',[int]$TimeoutSec = 120)
    $c = Get-DmSqlConnection -Instance $Instance -Database $Database
    try {
        $cmd = $c.CreateCommand(); $cmd.CommandTimeout = $TimeoutSec; $cmd.CommandText = $Sql
        return $cmd.ExecuteScalar()
    } finally { $c.Close() }
}

function Test-DmDatabase {
    <# Confirm the instance is reachable and the database exists. #>
    param([Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Database)
    $n = Invoke-DmScalar -Instance $Instance -Database 'master' `
        -Sql "SELECT COUNT(*) FROM sys.databases WHERE name = N'$($Database.Replace("'","''"))';"
    if ([int]$n -eq 0) { throw "Database [$Database] not found on instance [$Instance]." }
}

# ---------------------------------------------------------------------------
# 2. Classification heuristics  (name -> Data Masker column template)
# ---------------------------------------------------------------------------
# Templates are the exact names from `DataMaskerCmdLine.exe column-template list`.
# First match wins, so order from most-specific to least.
$script:DmClassificationRules = [ordered]@{
    '(?i)(first.?name|fore.?name|given.?name|\bfname\b)'      = 'Given name'
    '(?i)(last.?name|sur.?name|family.?name|\blname\b)'       = 'Family name'
    '(?i)(full.?name|contact.?name|person.?name|customer.?name|\bname\b)' = 'Full name'
    '(?i)(e.?mail)'                                           = 'Email address'
    '(?i)(phone|telephone|mobile|cell|\bfax\b|msisdn)'        = 'Phone number'
    '(?i)(address.?line|street|addr1|addressline1)'           = 'Street address'
    '(?i)(city|town)'                                         = 'City'
    '(?i)(province)'                                          = 'State'
    '(?i)(\bstate\b)'                                         = 'State'
    '(?i)(zip|postal|postcode|post.?code)'                    = 'ZIP code'
    '(?i)(county)'                                            = 'County'
    '(?i)(country)'                                           = 'Country'
    '(?i)(nationality)'                                       = 'Nationality'
    '(?i)(occupation|job.?title)'                             = 'Occupation'
    '(?i)(national.?id|\bssn\b|social.?security|\bnino\b|ni.?number)' = 'Social Security number'
    '(?i)(card.?number|credit.?card|ccnum|\bpan\b)'           = 'Debit/credit card number'
    '(?i)(card.?expiry|expir)'                                = 'Debit/credit card expiry date'
    '(?i)(passport)'                                          = 'Passport number'
    '(?i)(driv.?licen[cs]e|licen[cs]e.?number)'               = 'Driving license number'
    '(?i)(sort.?code)'                                        = 'Bank sort code'
    '(?i)(swift|\bbic\b)'                                     = 'SWIFT-BIC'
    '(?i)(iban|bank.?account|account.?number|acct)'           = 'Bank account number'
    '(?i)(vehicle.?reg|number.?plate|licence.?plate|license.?plate)' = 'Vehicle registration number'
    '(?i)(mac.?address)'                                      = 'MAC address'
    '(?i)(ip.?address|ipaddr)'                                = 'IP address'
    '(?i)(url|website|web.?site)'                             = 'URL'
    '(?i)(birth.?date|date.?of.?birth|\bdob\b|born)'          = 'Date of birth'
    '(?i)(gender|\bsex\b)'                                    = 'Gender'
    '(?i)(organi[sz]ation|company.?name|employer)'            = 'Organization name'
    '(?i)(\btitle\b|salutation|honorific)'                    = 'Title'
}

# Column-name fragments that look like PII but are usually codes/flags/keys.
$script:DmNoiseRegex = '(?i)(code|type|flag|status|approv|category|\bguid\b|rowversion|_?id$|indicator|_key$|_num$|number$)'

$script:DmMinCharLen = 5   # skip columns too short to hold a realistic value (e.g. nchar(1))

function Get-DmColumnInventory {
    <#
    Full inventory of string/date columns that are candidates for masking, with
    the base type resolved (alias/UDT-safe) and key/FK columns flagged.
    Returns rows: Schema, Table, Column, DataType, CharLen, IsKeyOrFk, Nullable, RowCount.
    #>
    param([Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Database,[string[]]$Schemas)
    $schemaFilter = if ($Schemas) { "AND s.name IN ('" + (($Schemas | ForEach-Object { $_.Replace("'","''") }) -join "','") + "')" } else { '' }
    $sql = @"
WITH keycols AS (
    SELECT ic.object_id, ic.column_id
    FROM sys.indexes i
    JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id
    WHERE i.is_primary_key = 1
    UNION
    SELECT parent_object_id, parent_column_id FROM sys.foreign_key_columns
    UNION
    SELECT referenced_object_id, referenced_column_id FROM sys.foreign_key_columns
)
SELECT s.name AS SchemaName, t.name AS TableName, c.name AS ColumnName,
       TYPE_NAME(c.system_type_id) AS DataType,
       CASE WHEN TYPE_NAME(c.system_type_id) IN ('nvarchar','nchar','ntext') AND c.max_length > 0 THEN c.max_length/2
            WHEN TYPE_NAME(c.system_type_id) IN ('varchar','char','text') THEN c.max_length
            ELSE 4000 END AS CharLen,
       CASE WHEN EXISTS (SELECT 1 FROM keycols k WHERE k.object_id=c.object_id AND k.column_id=c.column_id) THEN 1 ELSE 0 END AS IsKeyOrFk,
       c.is_nullable AS Nullable,
       ISNULL(p.rows,0) AS [RowCount]
FROM sys.columns c
JOIN sys.tables t   ON t.object_id = c.object_id
JOIN sys.schemas s  ON s.schema_id = t.schema_id
OUTER APPLY (SELECT TOP 1 rows FROM sys.partitions WHERE object_id=t.object_id AND index_id IN (0,1)) p
WHERE c.is_computed = 0
  AND TYPE_NAME(c.system_type_id) IN ('varchar','nvarchar','char','nchar','text','ntext','date','datetime','datetime2','smalldatetime')
  $schemaFilter
ORDER BY s.name, t.name, c.name;
"@
    $dt = Invoke-DmQuery -Instance $Instance -Database $Database -Sql $sql
    return @($dt.Rows | ForEach-Object {
        [pscustomobject]@{
            Schema    = $_.SchemaName; Table = $_.TableName; Column = $_.ColumnName
            DataType  = $_.DataType;   CharLen = [int]$_.CharLen
            IsKeyOrFk = ([int]$_.IsKeyOrFk -eq 1)
            Nullable  = ([int]$_.Nullable -eq 1)
            RowCount  = [int]$_.RowCount
        }
    })
}

function Get-DmCandidateClassification {
    <#
    Apply the name heuristics to an inventory and return the proposed mapping:
    rows of Schema, Table, Column, DataType, Template, Confidence, Reason.
    Skips key/FK columns, noise-named columns, and columns too short.
    #>
    param([Parameter(Mandatory)][object[]]$Inventory)
    $hits = foreach ($row in $Inventory) {
        if ($row.IsKeyOrFk) { continue }
        $isDate = $row.DataType -in @('date','datetime','datetime2','smalldatetime')
        if (-not $isDate -and $row.CharLen -lt $script:DmMinCharLen) { continue }
        if ($row.Column -match $script:DmNoiseRegex) { continue }
        $matched = $null
        foreach ($pat in $script:DmClassificationRules.Keys) {
            if ($row.Column -match $pat) { $matched = $script:DmClassificationRules[$pat]; break }
        }
        if (-not $matched) { continue }
        # Date templates only make sense on date columns and vice-versa.
        if ($matched -eq 'Date of birth' -and -not $isDate) { continue }
        if ($isDate -and $matched -ne 'Date of birth') { continue }
        [pscustomobject]@{
            Schema = $row.Schema; Table = $row.Table; Column = $row.Column
            DataType = $row.DataType; Template = $matched
            Confidence = 'heuristic'; Reason = "name matched '$matched'"
        }
    }
    return @($hits)
}

function ConvertTo-DmMapping {
    <# Turn classification rows (Schema/Table/Column/Template) into the mapping object. #>
    param([Parameter(Mandatory)][object[]]$Classification,[string]$Source = 'data-masker-builder')
    $byTemplate = @{}
    foreach ($h in $Classification) {
        if (-not $byTemplate.ContainsKey($h.Template)) { $byTemplate[$h.Template] = @() }
        $byTemplate[$h.Template] += [ordered]@{ schema = $h.Schema; table = $h.Table; column = $h.Column }
    }
    $mappings = foreach ($tmpl in $byTemplate.Keys) {
        [ordered]@{ template = $tmpl; independentlyMasked = $byTemplate[$tmpl] }
    }
    return [ordered]@{ source = $Source; mappings = @($mappings) }
}

function Read-DmMappingClassification {
    <# Flatten a mapping.json object back into Schema/Table/Column/Template rows. #>
    param([Parameter(Mandatory)]$Mapping)
    foreach ($m in $Mapping.mappings) {
        foreach ($c in $m.independentlyMasked) {
            [pscustomobject]@{ Schema=$c.schema; Table=$c.table; Column=$c.column; Template=$m.template }
        }
    }
}

# ---------------------------------------------------------------------------
# 3. Empty / existing masking set -> connection coordinates
# ---------------------------------------------------------------------------
function Read-DmMaskingSetCoordinates {
    <#
    Parse a .DMSMaskSet (e.g. one the customer created in the GUI with their
    connection configured) and return the instance, database and schemas it
    targets, so we can build against the same coordinates.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path $Path)) { throw "Masking set not found: $Path" }
    [xml]$xml = Get-Content -Path $Path -Raw
    $logins = $xml.SelectNodes('//N2KSQLServerEntity_Login')
    if (-not $logins -or $logins.Count -eq 0) { throw "No connection (N2KSQLServerEntity_Login) found in $Path" }
    $servers = @(); $dbs = @(); $schemas = @()
    foreach ($login in $logins) {
        $s = $login.SelectSingleNode('ServerName').Value
        $d = $login.SelectSingleNode('DatabaseName').Value
        $sc = $login.SelectSingleNode('SchemaName')
        if ($s) { $servers += $s }
        if ($d) { $dbs += $d }
        if ($sc -and $sc.Value) { $schemas += $sc.Value }
    }
    $servers = @($servers | Where-Object { $_ } | Select-Object -Unique)
    $dbs     = @($dbs     | Where-Object { $_ -and $_ -ne 'DatabaseName' } | Select-Object -Unique)
    $schemas = @($schemas | Where-Object { $_ } | Select-Object -Unique)
    return [pscustomobject]@{
        Instance = if ($servers.Count) { $servers[0] } else { $null }
        Database = if ($dbs.Count)     { $dbs[0] }     else { $null }
        Schemas  = $schemas
        AllServers = $servers; AllDatabases = $dbs
    }
}

# ---------------------------------------------------------------------------
# 4. Build / Run wrappers
# ---------------------------------------------------------------------------
function Invoke-DmBuild {
    <# Build a masking set from a mapping file via `build using-windows-auth`. #>
    param(
        [Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Database,
        [Parameter(Mandatory)][string]$MappingFile,[Parameter(Mandatory)][string]$SetFile,
        [Parameter(Mandatory)][string]$ParFile,[Parameter(Mandatory)][string]$LogDir,
        [string[]]$Schemas,[string]$Exe = (Get-DataMaskerExe)
    )
    foreach ($d in @((Split-Path $SetFile -Parent),(Split-Path $ParFile -Parent),$LogDir)) {
        if ($d -and -not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    $schemaArgs = @(); foreach ($s in $Schemas) { $schemaArgs += @('-s', $s) }
    $out = & $Exe build using-windows-auth --instance $Instance --database $Database `
        --masking-set-file $SetFile --log-directory $LogDir `
        --parfile $ParFile --mapping-file $MappingFile @schemaArgs 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{ ExitCode = $code; Output = ($out -join "`n"); SetFile = $SetFile; ParFile = $ParFile }
}

function Invoke-DmRun {
    <# Run a masking set via its PARFILE. Returns exit code + captured output. #>
    param([Parameter(Mandatory)][string]$ParFile,[string]$Exe = (Get-DataMaskerExe))
    $out = & $Exe run --parfile $ParFile 2>&1
    $code = $LASTEXITCODE
    return [pscustomobject]@{ ExitCode = $code; Output = ($out -join "`n") }
}

# ---------------------------------------------------------------------------
# 5. Verification (before/after)
# ---------------------------------------------------------------------------
function Get-DmTablePrimaryKey {
    param([Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Database,
          [Parameter(Mandatory)][string]$Schema,[Parameter(Mandatory)][string]$Table)
    $sql = @"
SELECT c.name AS ColumnName
FROM sys.indexes i
JOIN sys.index_columns ic ON ic.object_id=i.object_id AND ic.index_id=i.index_id
JOIN sys.columns c ON c.object_id=ic.object_id AND c.column_id=ic.column_id
JOIN sys.tables t ON t.object_id=i.object_id
JOIN sys.schemas s ON s.schema_id=t.schema_id
WHERE i.is_primary_key=1 AND s.name=N'$($Schema.Replace("'","''"))' AND t.name=N'$($Table.Replace("'","''"))'
ORDER BY ic.key_ordinal;
"@
    $dt = Invoke-DmQuery -Instance $Instance -Database $Database -Sql $sql
    return @($dt.Rows | ForEach-Object { [string]$_.ColumnName })
}

function Measure-DmColumnChange {
    <#
    For one mapped column, measure how many non-null rows changed between the
    before/after snapshots. Uses the table PK when available (exact per-row %),
    otherwise falls back to a CHECKSUM_AGG boolean (changed / not-changed).
    Populates the passed-in $Before hashtable on the first (before) call.
    #>
    param(
        [Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Database,
        [Parameter(Mandatory)][pscustomobject]$Col,   # Schema/Table/Column/Template
        [Parameter(Mandatory)][hashtable]$KeyCache,   # Schema.Table -> pk cols (or @())
        [Parameter(Mandatory)][ValidateSet('Before','After')]$Phase,
        [Parameter(Mandatory)][hashtable]$Store
    )
    $tblKey = "$($Col.Schema).$($Col.Table)"
    if (-not $KeyCache.ContainsKey($tblKey)) {
        $KeyCache[$tblKey] = Get-DmTablePrimaryKey -Instance $Instance -Database $Database -Schema $Col.Schema -Table $Col.Table
    }
    $pk = @($KeyCache[$tblKey])   # force array: a single-column PK unwraps to a scalar otherwise
    $colKey = "$($Col.Schema).$($Col.Table).$($Col.Column)"
    $qTbl = "[$($Col.Schema)].[$($Col.Table)]"
    $qCol = "[$($Col.Column)]"
    if ($pk.Count -gt 0) {
        $pkSel = ($pk | ForEach-Object { "[$_]" }) -join ','
        $dt = Invoke-DmQuery -Instance $Instance -Database $Database -Sql "SELECT $pkSel, $qCol FROM $qTbl;"
        $map = @{}
        foreach ($r in $dt.Rows) {
            $k = ($pk | ForEach-Object { [string]$r[$_] }) -join '|'
            $map[$k] = [string]$r[$Col.Column]
        }
        $Store[$colKey] = @{ Mode='pk'; Data=$map }
    } else {
        $chk = Invoke-DmScalar -Instance $Instance -Database $Database -Sql "SELECT CHECKSUM_AGG(CHECKSUM($qCol)) FROM $qTbl;"
        $Store[$colKey] = @{ Mode='checksum'; Data=$chk }
    }
}

function Compare-DmColumnChange {
    <# Diff before/after stores for one column; returns a result row. #>
    param([Parameter(Mandatory)][pscustomobject]$Col,[Parameter(Mandatory)][hashtable]$Before,[Parameter(Mandatory)][hashtable]$After)
    $colKey = "$($Col.Schema).$($Col.Table).$($Col.Column)"
    $b = $Before[$colKey]; $a = $After[$colKey]
    if ($b.Mode -eq 'pk') {
        $compared = 0; $changed = 0
        foreach ($k in $b.Data.Keys) {
            if (-not $a.Data.ContainsKey($k)) { continue }
            $bv = $b.Data[$k]; $av = $a.Data[$k]
            if ([string]::IsNullOrEmpty($bv)) { continue }   # only measure non-null source rows
            $compared++
            if ($bv -ne $av) { $changed++ }
        }
        $pct = if ($compared) { [math]::Round(100.0*$changed/$compared,1) } else { 0 }
        return [pscustomobject]@{ Column=$colKey; Template=$Col.Template; Mode='per-row'; RowsCompared=$compared; RowsChanged=$changed; PercentChanged=$pct }
    } else {
        $ch = ($b.Data -ne $a.Data)
        return [pscustomobject]@{ Column=$colKey; Template=$Col.Template; Mode='checksum'; RowsCompared=$null; RowsChanged=$null; PercentChanged= if($ch){100}else{0} }
    }
}
