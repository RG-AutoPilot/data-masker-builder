<#
Build-MaskingSet.ps1
--------------------
Phase 2 (connected mode): turn an APPROVED proposal into a real Data Masker
masking set, optionally run it, verify it, and write a validation report.

  .\Build-MaskingSet.ps1 -Proposal .\out\masking-proposal.json -Instance localhost -Database AdventureWorks -Run

Steps: proposal -> mapping.json (+ manual-rules.md) -> DataMaskerCmdLine build
using-windows-auth -> [run] -> before/after verify -> validation-report.html.

No passwords are handled (Windows auth throughout). Masking is destructive:
point it at a RESTORED copy, never production.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Proposal,
    [string]$Instance,
    [string]$Database,
    [string]$OutDir,
    [switch]$Run,
    [switch]$SkipVerify
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\DataMaskerLib.ps1"
. "$PSScriptRoot\Classify-Lib.ps1"
. "$PSScriptRoot\Proposal-Lib.ps1"

if (-not (Test-Path $Proposal)) { throw "Proposal not found: $Proposal" }
$prop = Read-DmProposalJson -Path $Proposal
if (-not $Instance) { $Instance = if ($prop.meta.PSObject.Properties['instance'] -and $prop.meta.instance) { $prop.meta.instance } else { 'localhost' } }
if (-not $Database) { $Database = if ($prop.meta.PSObject.Properties['database'] -and $prop.meta.database) { $prop.meta.database } else { $null } }
if (-not $Database) { throw "No target database. Pass -Database (or generate the proposal in connected mode)." }
if (-not $OutDir) { $OutDir = Split-Path $Proposal -Parent }
Test-DmDatabase -Instance $Instance -Database $Database

$now = (Get-Date).ToString('s')
$mapFile = Join-Path $OutDir 'mapping.json'
$manFile = Join-Path $OutDir 'manual-rules.md'
$setFile = Join-Path $OutDir ("{0}.DMSMaskSet" -f $Database)
$parFile = Join-Path $OutDir ("{0}.parfile" -f $Database)
$logDir  = Join-Path $OutDir 'logs'

# 1. proposal -> mapping.json + manual worklist
$exp = Export-DmMapping -Proposal $prop -MappingPath $mapFile -ManualPath $manFile
Write-Output "Mapping: $($exp.BuildableCount) buildable substitution column(s); $($exp.ManualCount) manual rule(s) -> $manFile"
if ($exp.BuildableCount -eq 0) { throw "No buildable (mask=yes + template) columns in the proposal. Approve some rows first." }

# schemas actually referenced
$schemas = @($prop.columns | Where-Object { $_.mask -eq 'yes' -and $_.buildable } | ForEach-Object { $_.schema } | Select-Object -Unique)

# 2. build the set
Write-Output "Building masking set for [$Database] schemas: $($schemas -join ', ') ..."
$build = Invoke-DmBuild -Instance $Instance -Database $Database -MappingFile $mapFile -SetFile $setFile -ParFile $parFile -LogDir $logDir -Schemas $schemas
if ($build.ExitCode -ne 0) { Write-Output $build.Output; throw "build failed (exit $($build.ExitCode))" }
Write-Output "Masking set: $setFile"

$maskedCols = @($prop.columns | Where-Object { $_.mask -eq 'yes' -and $_.buildable -and $_.column_template } |
    ForEach-Object { [pscustomobject]@{ Schema=$_.schema; Table=$_.table; Column=$_.column; Template=$_.column_template } })

$verify = @()
$runExit = $null
if ($Run) {
    $keyCache = @{}
    $before = @{}
    if (-not $SkipVerify) {
        Write-Output "Snapshotting $($maskedCols.Count) column(s) before masking ..."
        foreach ($c in $maskedCols) { Measure-DmColumnChange -Instance $Instance -Database $Database -Col $c -KeyCache $keyCache -Phase Before -Store $before }
    }
    Write-Output "Running masking set ..."
    $r = Invoke-DmRun -ParFile $parFile
    $runExit = $r.ExitCode
    Write-Output "Run exit code = $runExit"
    if ($runExit -ne 0) { Write-Warning "Run returned $runExit - read the log in $logDir and the rule report."; Write-Output $r.Output }
    if (-not $SkipVerify) {
        $after = @{}
        foreach ($c in $maskedCols) { Measure-DmColumnChange -Instance $Instance -Database $Database -Col $c -KeyCache $keyCache -Phase After -Store $after }
        $verify = foreach ($c in $maskedCols) { Compare-DmColumnChange -Col $c -Before $before -After $after }
        $verify | Format-Table Column,Template,RowsCompared,PercentChanged -AutoSize | Out-String | Write-Output
    }
}

# 3. validation report
$runExitDisplay = if ($null -ne $runExit) { $runExit } else { 'not run' }
$buildInfo = [pscustomobject]@{
    Instance=$Instance; Database=$Database; Generated=$now
    BuildExitCode=$build.ExitCode; RunExitCode=$runExitDisplay
    BuildableCount=$exp.BuildableCount; ManualCount=$exp.ManualCount
}
$repFile = Join-Path $OutDir 'validation-report.html'
Write-DmValidationReport -Proposal $prop -BuildInfo $buildInfo -Verify $verify -Path $repFile | Out-Null
Write-Output "Validation report: $repFile"

return [pscustomobject]@{ Set=$setFile; Parfile=$parFile; Mapping=$mapFile; Manual=$manFile; Report=$repFile
    BuildExit=$build.ExitCode; RunExit=$runExit; Verify=$verify }
