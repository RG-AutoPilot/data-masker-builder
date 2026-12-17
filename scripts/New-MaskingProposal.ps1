<#
New-MaskingProposal.ps1
-----------------------
Phase 1: ingest an input and emit a reviewable masking proposal (JSON + HTML + CSV).

Input modes (pick one):
  -FromDatabase  -Instance <srv> -Database <db> [-Schemas a,b]     # live schema -> candidates
  -FromCsv <path> [-Instance <srv> -Database <db>]                 # customer spreadsheet (CSV/TSV);
                                                                   # add instance/db to enrich + run consistency checks

Output (to -OutDir, default .\out): masking-proposal.json / .html / .csv

Examples:
  .\New-MaskingProposal.ps1 -FromDatabase -Instance localhost -Database AdventureWorks
  .\New-MaskingProposal.ps1 -FromCsv .\customer.csv -Instance localhost -Database Sales
#>
[CmdletBinding(DefaultParameterSetName='Db')]
param(
    [Parameter(ParameterSetName='Db',Mandatory)][switch]$FromDatabase,
    [Parameter(ParameterSetName='Csv',Mandatory)][string]$FromCsv,
    [string]$Instance = 'localhost',
    [string]$Database,
    [string[]]$Schemas,
    [string]$OutDir = (Join-Path (Get-Location) 'out'),
    [string]$RefDir
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\DataMaskerLib.ps1"
. "$PSScriptRoot\Classify-Lib.ps1"
. "$PSScriptRoot\Proposal-Lib.ps1"
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
$Ref = if ($RefDir) { Import-DmReferenceTables -RefDir $RefDir } else { Import-DmReferenceTables }
$now = (Get-Date).ToString('s')

function Get-DmHeaderMap {
    param([string[]]$Headers,$Ref)
    # Normalised lookup of header -> original header text.
    $normToHeader = @{}
    foreach ($h in $Headers) { $k = _dm_norm $h; if (-not $normToHeader.ContainsKey($k)) { $normToHeader[$k] = $h } }
    $map = @{}; $flagHeader = $null
    # Match by ALIAS PRIORITY: for each field, the first alias (in list order) that has a
    # matching header wins - so canonical aliases beat weaker ones regardless of column order.
    foreach ($field in $Ref.HeaderAliases.fields.PSObject.Properties.Name) {
        foreach ($alias in $Ref.HeaderAliases.fields.$field) {
            $an = _dm_norm $alias
            if ($normToHeader.ContainsKey($an)) {
                $map[$field] = $normToHeader[$an]
                if ($field -eq 'mask_flag') { $flagHeader = $normToHeader[$an] }
                break
            }
        }
    }
    return [pscustomobject]@{ Map=$map; FlagHeader=$flagHeader }
}

function Read-DmCsvRobust {
    param([string]$Path)
    $raw = @(Get-Content -Path $Path)
    if (-not $raw -or $raw.Count -eq 0) { throw "Empty file: $Path" }
    $delim = if (($raw[0] -split "`t").Count -gt ($raw[0] -split ',').Count) { "`t" } else { ',' }
    $hdr = ($raw[0] -split [regex]::Escape($delim)) | ForEach-Object { ($_ -replace '^"|"$','').Trim() }
    $names = New-Object System.Collections.Generic.List[string]
    for ($i=0; $i -lt $hdr.Count; $i++) {
        $nm = $hdr[$i]; if (-not $nm) { $nm = "col$i" }
        $base=$nm; $k=1; while ($names -contains $nm) { $nm = "${base}_$k"; $k++ }
        $names.Add($nm)
    }
    $rows = $raw | Select-Object -Skip 1 | ConvertFrom-Csv -Header $names -Delimiter $delim
    return [pscustomobject]@{ Headers=$names.ToArray(); Rows=@($rows) }
}

function _truthy($v,$Ref) {
    if ($null -eq $v) { return $null }
    $s = ("$v").Trim(); if ($s -eq '') { return $null }
    $u = $s.ToUpperInvariant()
    if ($Ref.HeaderAliases.mask_flag_truthy -contains $u) { return $true }
    if ($Ref.HeaderAliases.mask_flag_falsy  -contains $u) { return $false }
    return $null
}

$records = New-Object System.Collections.Generic.List[object]
$assumptions = New-Object System.Collections.Generic.List[string]
$sourceFiles = @()
$mode = 'offline'

if ($PSCmdlet.ParameterSetName -eq 'Db') {
    if (-not $Database) { throw "-Database is required with -FromDatabase" }
    Test-DmDatabase -Instance $Instance -Database $Database
    $mode = 'connected'; $sourceFiles = @("live schema: $Instance/$Database")
    $inv = Get-DmColumnInventory -Instance $Instance -Database $Database -Schemas $Schemas
    $skippedKeys = @($inv | Where-Object IsKeyOrFk).Count
    foreach ($col in ($inv | Where-Object { -not $_.IsKeyOrFk })) {
        $isDate = $col.DataType -in @('date','datetime','datetime2','smalldatetime')
        if (-not $isDate -and $col.CharLen -lt $Ref.Config.min_char_len) { continue }
        $rec = New-DmCanonicalRecord -Schema $col.Schema -Table $col.Table -Column $col.Column `
            -DataType $col.DataType -MaxLength $col.CharLen -Nullable $col.Nullable
        $records.Add($rec)
    }
    $assumptions.Add("Live schema read from $Instance/$Database; $skippedKeys primary-key/foreign-key columns excluded from masking (masking a key breaks relationships).")
    $assumptions.Add("Candidates limited to text/date columns at least $($Ref.Config.min_char_len) chars; code/flag/status-named columns are noise-filtered.")
} else {
    if (-not (Test-Path $FromCsv)) { throw "File not found: $FromCsv" }
    $sourceFiles = @([IO.Path]::GetFileName($FromCsv))
    $csv = Read-DmCsvRobust -Path $FromCsv
    $hm = Get-DmHeaderMap -Headers $csv.Headers -Ref $Ref
    $m = $hm.Map
    if (-not $m.ContainsKey('table') -or -not $m.ContainsKey('column')) {
        throw "Could not find table/column columns. Headers seen: $($csv.Headers -join ', '). Add aliases to reference/header-aliases.json."
    }
    $schemaDefault = $Ref.Config.schema_default
    if (-not $m.ContainsKey('schema')) { $assumptions.Add("No schema column found; defaulted to '$schemaDefault'.") }
    foreach ($row in $csv.Rows) {
        $tbl = "$($row.($m['table']))".Trim(); $coln = "$($row.($m['column']))".Trim()
        if (-not $tbl -or -not $coln -or $tbl -eq 'None' -or $coln -eq 'None') { continue }
        $schema = if ($m.ContainsKey('schema') -and "$($row.($m['schema']))".Trim()) { "$($row.($m['schema']))".Trim() } else { $schemaDefault }
        $dt = if ($m.ContainsKey('data_type') -and "$($row.($m['data_type']))".Trim() -and "$($row.($m['data_type']))".Trim() -ne 'None') { "$($row.($m['data_type']))".Trim() } else { '(unknown)' }
        $ml = if ($m.ContainsKey('max_length')) { $v="$($row.($m['max_length']))".Trim(); if ($v -match '^-?\d+$') { [int]$v } else { $null } } else { $null }
        $intent = if ($m.ContainsKey('transformer') -and "$($row.($m['transformer']))".Trim() -notin @('','None')) { "$($row.($m['transformer']))".Trim() } else { '' }
        $classif = if ($m.ContainsKey('classification') -and "$($row.($m['classification']))".Trim() -notin @('','None')) { "$($row.($m['classification']))".Trim() } else { '' }
        $sec = if ($m.ContainsKey('security_level')) { "$($row.($m['security_level']))".Trim() } else { $null }
        $notes = if ($m.ContainsKey('notes')) { "$($row.($m['notes']))".Trim() } else { '' }
        $flag = if ($hm.FlagHeader) { _truthy $row.($hm.FlagHeader) $Ref } else { $null }
        $flagHdr = if ($hm.FlagHeader) { $hm.FlagHeader } else { 'Masking' }
        $rec = New-DmCanonicalRecord -Schema $schema -Table $tbl -Column $coln -DataType $dt -MaxLength $ml `
            -SourceIntent $intent -Classification $classif -Security $sec -Notes $notes -MaskFlag $flag `
            -MaskFlagHeader $flagHdr -HasFlagColumn ([bool]$hm.FlagHeader)
        $records.Add($rec)
    }
    $assumptions.Add("Excluded/blank-flag rows are kept as review/disabled - nothing is dropped.")
    if ($Database) { $mode = 'connected' }
}

if ($records.Count -eq 0) { throw "No candidate columns found in the input." }

# de-dupe on schema.table.column
$seen = @{}; $deduped = New-Object System.Collections.Generic.List[object]
foreach ($r in $records) { $k = "$($r.schema).$($r.table).$($r.column)".ToLowerInvariant(); if (-not $seen.ContainsKey($k)) { $seen[$k]=$true; $deduped.Add($r) } }

# In DB-discovery mode a column's mere existence is NOT a sensitivity claim, so only
# actual PII matches are proposed. In spreadsheet mode a listed column IS a claim.
$presenceSensitive = ($PSCmdlet.ParameterSetName -eq 'Csv')
Invoke-DmClassify -Records $deduped -Ref $Ref -PresenceImpliesSensitive $presenceSensitive | Out-Null

# Split off columns with no PII signal (DB mode) so the review stays focused; nothing is lost.
$notProposed  = @($deduped | Where-Object { $_.decision_basis -eq 'No PII signal - not proposed' })
$proposalCols = @($deduped | Where-Object { $_.decision_basis -ne 'No PII signal - not proposed' })
if ($notProposed.Count -gt 0) {
    $npPath = Join-Path $OutDir 'not-proposed-columns.csv'
    $notProposed | ForEach-Object { [pscustomobject]@{ schema=$_.schema; table=$_.table; column=$_.column; data_type=$_.data_type; reason=$_.basis } } |
        Export-Csv -Path $npPath -NoTypeInformation -Encoding UTF8
    $assumptions.Add("$($notProposed.Count) scanned column(s) showed no PII signal and are NOT proposed for masking; the full list is in not-proposed-columns.csv (review it to catch anything missed).")
}
if ($proposalCols.Count -eq 0) { throw "No PII columns identified. See not-proposed-columns.csv for what was scanned." }

$metaInstance = if ($Database) { $Instance } else { $null }
$meta = @{ product='Data Masker for SQL Server'; generated=$now; source_files=$sourceFiles
          instance=$metaInstance; database=$Database; schema_default=$Ref.Config.schema_default; mode=$mode }

$consistency = @()
if ($Database) {
    try {
        $tmpProp = [pscustomobject]@{ columns = @($proposalCols | ForEach-Object { [pscustomobject](ConvertTo-DmCleanRecord $_) }) }
        # @() keeps an array: PS 5.1 unrolls an empty/one-item return to $null/a scalar, and strict mode then fails on .Count
        $consistency = @(Find-DmConsistencyGaps -Instance $Instance -Database $Database -Proposal $tmpProp)
        if ($consistency.Count) { $assumptions.Add("$($consistency.Count) referential/consistency check(s) flagged - see the consistency section.") }
    } catch { Write-Warning "Consistency check skipped: $($_.Exception.Message)" }
}

$jsonPath = Join-Path $OutDir 'masking-proposal.json'
$htmlPath = Join-Path $OutDir 'masking-proposal.html'
$csvPath  = Join-Path $OutDir 'masking-proposal.csv'
Write-DmProposalJson -Columns $proposalCols -Meta $meta -Assumptions $assumptions.ToArray() -ConsistencyFindings $consistency -Path $jsonPath | Out-Null
$prop = Read-DmProposalJson -Path $jsonPath
Write-DmProposalHtml -Proposal $prop -Path $htmlPath | Out-Null
Write-DmProposalCsv  -Proposal $prop -Path $csvPath  | Out-Null

$masked = @($prop.columns | Where-Object { $_.mask -eq 'yes' }).Count
$review = @($prop.columns | Where-Object { $_.mask -eq 'review' }).Count
Write-Output "Proposal written: $($prop.columns.Count) candidate columns, $masked to mask, $review to review."
Write-Output "  JSON: $jsonPath"
Write-Output "  HTML: $htmlPath"
Write-Output "  CSV : $csvPath"
return [pscustomobject]@{ Json=$jsonPath; Html=$htmlPath; Csv=$csvPath; Columns=$prop.columns.Count; Masked=$masked; Review=$review; Consistency=$consistency.Count }
