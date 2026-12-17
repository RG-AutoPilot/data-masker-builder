<#
Import-Proposal.ps1
-------------------
Round-trip: merge a reviewer's edits from the CSV back into the proposal JSON,
then regenerate the HTML + CSV so the views stay in sync. Deterministic - only
the reviewer's changes take effect.

  .\Import-Proposal.ps1 -Proposal .\out\masking-proposal.json -EditedCsv .\out\masking-proposal.csv
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Proposal,
    [Parameter(Mandatory)][string]$EditedCsv,
    [string]$RefDir
)
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot\DataMaskerLib.ps1"
. "$PSScriptRoot\Classify-Lib.ps1"
. "$PSScriptRoot\Proposal-Lib.ps1"

if (-not (Test-Path $Proposal)) { throw "Proposal not found: $Proposal" }
if (-not (Test-Path $EditedCsv)) { throw "Edited CSV not found: $EditedCsv" }
$Ref  = if ($RefDir) { Import-DmReferenceTables -RefDir $RefDir } else { Import-DmReferenceTables }
$prop = Read-DmProposalJson -Path $Proposal

$prop = Import-DmProposalCsv -CsvPath $EditedCsv -Proposal $prop -Ref $Ref

# persist merged JSON, then regenerate the two views
$prop | ConvertTo-Json -Depth 8 | Set-Content -Path $Proposal -Encoding UTF8
$dir = Split-Path $Proposal -Parent
Write-DmProposalHtml -Proposal $prop -Path (Join-Path $dir 'masking-proposal.html') | Out-Null
Write-DmProposalCsv  -Proposal $prop -Path (Join-Path $dir 'masking-proposal.csv')  | Out-Null

$masked = @($prop.columns | Where-Object { $_.mask -eq 'yes' }).Count
$review = @($prop.columns | Where-Object { $_.mask -eq 'review' }).Count
$excl   = @($prop.columns | Where-Object { $_.mask -eq 'no' }).Count
Write-Output "Merged reviewer edits: $masked to mask, $review to review, $excl excluded."
Write-Output "Regenerated masking-proposal.html and .csv in $dir"
return [pscustomobject]@{ Proposal=$Proposal; Masked=$masked; Review=$review; Excluded=$excl }
