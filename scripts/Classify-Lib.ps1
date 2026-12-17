<#
Classify-Lib.ps1
----------------
Deterministic classification: turn raw sheet rows (or live-DB columns) into
canonical proposal records, using ONLY the versioned reference tables. No AI,
no randomness -> reproducible. Dot-source after DataMaskerLib.ps1.
#>
Set-StrictMode -Version Latest

function Import-DmReferenceTables {
    param([string]$RefDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'reference'))
    function _load($n) { Get-Content (Join-Path $RefDir $n) -Raw -Encoding UTF8 | ConvertFrom-Json }
    $templates = @(Get-Content (Join-Path $RefDir 'column-templates.txt') -Encoding UTF8 | Where-Object { $_.Trim() })
    return [pscustomobject]@{
        NameInference     = (_load 'name-inference.json')
        TransformerMap    = (_load 'transformer-map.json')
        ClassificationMap = (_load 'classification-map.json')
        HeaderAliases     = (_load 'header-aliases.json')
        Config            = (_load 'classification-config.json')
        Templates         = $templates
        RefDir            = $RefDir
    }
}

function _dm_norm([string]$s) { if ($null -eq $s) { return '' } ($s -replace '[\s_\-]','').ToLowerInvariant() }

# Human-friendly dataset label for the proposal's informational "dataset" column.
$script:DmTemplateLabel = @{
    'Given name'='first names'; 'Family name'='last names'; 'Full name'='full names';
    'Email address'='random email'; 'Phone number'='phone numbers'; 'Street address'='street address';
    'City'='town/city'; 'ZIP code'='postcode/ZIP'; 'County'='county'; 'State'='state/province';
    'Country'='country'; 'Nationality'='nationality'; 'Date of birth'='random date';
    'Debit/credit card number'='Luhn-valid card'; 'Debit/credit card expiry date'='card expiry';
    'Social Security number'='national ID'; 'Passport number'='passport'; 'Driving license number'='driving licence';
    'Bank account number'='bank account'; 'Bank sort code'='sort code'; 'SWIFT-BIC'='SWIFT/BIC';
    'IP address'='IP address'; 'MAC address'='MAC address'; 'URL'='URL'; 'Organization name'='company name';
    'Occupation'='occupation'; 'Gender'='gender'; 'Title'='title'; 'Password'='random alphanumeric';
    'Random alphanumeric string'='random alphanumeric'; 'Integer'='random integer'; 'Decimal'='random decimal';
    'Vehicle registration number'='vehicle reg'; 'Date'='random date'
}
function _dm_datasetLabel([string]$template) {
    if ($null -eq $template) { return '-- no match --' }
    if ($script:DmTemplateLabel.ContainsKey($template)) { return $script:DmTemplateLabel[$template] }
    return $template
}
function _dm_isValidTemplate($ref,[string]$t) { return ($null -ne $t -and ($ref.Templates -contains $t)) }

# --- HOW: resolve technique for one record (mutates the record in place) ---
function Resolve-DmTechnique {
    # NB: do NOT type $Rec as [hashtable] - that coerces an [ordered] dictionary into a
    # copy and in-place mutations are lost. Accept by reference (untyped).
    param([Parameter(Mandatory)]$Rec,[Parameter(Mandatory)]$Ref)

    # 1. Given transformer (Archetype B)
    if ($Rec.source_intent) {
        $n = _dm_norm $Rec.source_intent
        foreach ($m in $Ref.TransformerMap.map) {
            if ($n -like "*$(_dm_norm $m.transformer)*" -or (_dm_norm $m.transformer) -like "*$n*") {
                $Rec.rule_type = $m.rule_type; $Rec.column_template = $m.template
                $Rec.buildable = [bool]$m.buildable
                $Rec.dataset = if ($m.template) { _dm_datasetLabel $m.template } elseif ($m.PSObject.Properties['technique']) { $m.technique } else { '-- manual --' }
                $Rec.confidence = 'high'; $Rec.basis = 'Given transformer'
                return
            }
        }
        $Rec.rule_type='(none)'; $Rec.column_template=$null; $Rec.buildable=$false
        $Rec.dataset='-- no match --'; $Rec.confidence='low'; $Rec.basis='Transformer not in map'
        return
    }

    # 2. Explicit classification tag
    if ($Rec.classification) {
        $n = _dm_norm $Rec.classification
        foreach ($m in $Ref.ClassificationMap.map) {
            if ((_dm_norm $m.classification) -eq $n -or $n -like "*$(_dm_norm $m.classification)*") {
                $Rec.rule_type = if ($m.PSObject.Properties['rule_type']) { $m.rule_type } else { 'Substitution' }
                $Rec.column_template = $m.template; $Rec.buildable = [bool]$m.buildable
                $Rec.dataset = _dm_datasetLabel $m.template
                $Rec.confidence = 'high'; $Rec.basis = 'Mapped classification'
                return
            }
        }
    }

    # 3. Infer from column name (+ note if data type known -> name+type)
    $haveType = ($Rec.data_type -and $Rec.data_type -ne '(unknown)')
    foreach ($r in $Ref.NameInference.rules) {
        if ($Rec.column -match $r.pattern) {
            $Rec.rule_type = $r.rule_type; $Rec.column_template = $r.template
            $Rec.buildable = [bool]$r.buildable
            $Rec.dataset = if ($r.template) { _dm_datasetLabel $r.template } elseif ($r.PSObject.Properties['technique']) { $r.technique } else { '-- manual --' }
            $Rec.confidence = $r.confidence
            $Rec.basis = if ($haveType) { 'Inferred from name+type' } else { 'Inferred from name' }
            if ($r.PSObject.Properties['note'] -and $r.note) { $Rec.options = $r.note }
            return
        }
    }
    # No match
    $Rec.rule_type='(none)'; $Rec.column_template=$null; $Rec.buildable=$false
    $Rec.dataset='-- no match --'; $Rec.confidence='low'; $Rec.basis='No match'
}

# --- WHAT: resolve mask decision (mutates in place). Needs technique already set for confidence fallback. ---
function Resolve-DmMaskDecision {
    param([Parameter(Mandatory)]$Rec,[Parameter(Mandatory)]$Ref)
    $cfg = $Ref.Config
    foreach ($src in $cfg.mask_flag_precedence) {
        switch ($src) {
            'mask_flag' {
                if ($Rec.mask_flag -eq $true)  { $Rec.mask='yes'; $Rec.decision_basis="$($Rec.mask_flag_header) = Yes"; return }
                elseif ($Rec.mask_flag -eq $false) { $Rec.mask='no';  $Rec.decision_basis="$($Rec.mask_flag_header) = No"; $Rec.basis='Excluded on sheet'; return }
                elseif ($Rec.has_flag) {
                    # a flag column exists for this sheet but the cell was left blank -> reviewer must decide
                    $Rec.mask='review'; $Rec.decision_basis="$($Rec.mask_flag_header) = (blank)"; $Rec.basis='Flag not set'; return
                }
                # no flag column at all -> fall through to the next precedence source
            }
            'classification' {
                if ($Rec.classification -or $Rec.source_intent) { $Rec.mask='yes'; $Rec.decision_basis="classification: $($Rec.classification)$($Rec.source_intent)"; return }
            }
            'security_level' {
                if ($Rec.security -and (_dm_norm $Rec.security) -in @('medium','high')) { $Rec.mask='yes'; $Rec.decision_basis="Security = $($Rec.security)"; return }
            }
            'presence' {
                if ($cfg.presence_means_mask) {
                    $decision = $cfg.confidence_to_decision.$($Rec.confidence)
                    if (-not $decision) { $decision = 'review' }
                    if ($Rec.presence_sensitive) {
                        # the customer LISTED this column, so presence asserts sensitivity;
                        # a no-match still needs a human decision -> review.
                        $Rec.mask = $decision; $Rec.decision_basis = 'Listed as sensitive'; return
                    } else {
                        # DB discovery: presence just means the column exists. Only propose it
                        # if a PII pattern actually matched; otherwise it is out of scope.
                        if ($Rec.column_template) { $Rec.mask = $decision; $Rec.decision_basis = 'Discovered PII (name/type)'; return }
                        else { $Rec.mask = 'no'; $Rec.decision_basis = 'No PII signal - not proposed'; return }
                    }
                }
            }
        }
    }
    $Rec.mask='review'; $Rec.decision_basis='Undetermined'
}

function New-DmCanonicalRecord {
    param([string]$Schema,[string]$Table,[string]$Column,[string]$DataType='(unknown)',
          $MaxLength=$null,$Nullable=$null,[string]$SourceIntent='',[string]$Classification='',
          [string]$Security=$null,[string]$Notes='',$MaskFlag=$null,[string]$MaskFlagHeader='Masking',
          [bool]$HasFlagColumn=$false)
    return [ordered]@{
        id=$null; schema=$Schema; table=$Table; column=$Column; data_type=$DataType
        max_length=$MaxLength; nullable=$Nullable; source_intent=$SourceIntent
        classification=$Classification; security=$Security; notes=$Notes
        mask='review'; decision_basis=''; rule_type='(none)'; column_template=$null
        dataset='-- no match --'; options=''; confidence='low'; basis='No match'; buildable=$false
        reviewer_decision=''; reviewer_override_template=''; reviewer_notes=''
        mask_flag=$MaskFlag; mask_flag_header=$MaskFlagHeader; has_flag=$HasFlagColumn
        presence_sensitive=$true
    }
}

# Classify a list of canonical records (mutates each; assigns ids; drops helper fields at the end).
function Invoke-DmClassify {
    param([Parameter(Mandatory)][System.Collections.IEnumerable]$Records,[Parameter(Mandatory)]$Ref,
          [bool]$PresenceImpliesSensitive=$true)
    $noise = $Ref.Config.noise_regex
    $i = 0
    foreach ($rec in $Records) {
        $i++
        $rec.id = 'c{0:d4}' -f $i
        $rec.presence_sensitive = $PresenceImpliesSensitive
        # Precision filters only downgrade to 'review'/'no' when there's no explicit intent.
        $hasIntent = ($rec.source_intent -or $rec.classification -or ($null -ne $rec.mask_flag))
        Resolve-DmTechnique -Rec $rec -Ref $Ref
        if (-not $hasIntent -and ($rec.column -match $noise)) {
            if ($rec.basis -eq 'No match') {
                # nothing matched anyway -> just label why it was skipped
                $rec.dataset='-- noise-filtered --'; $rec.confidence='low'; $rec.basis='Looks like a code/flag/key'
            } else {
                # a technique matched but the name also smells like a code/type/flag: keep the
                # suggestion visible but downgrade so it lands in the review queue, not auto-masked.
                $rec.confidence='low'; $rec.basis="$($rec.basis) - name also looks like a code/type; confirm"
            }
        }
        Resolve-DmMaskDecision -Rec $rec -Ref $Ref
        # Reviewer overrides applied on re-ingest happen elsewhere.
    }
    return $Records
}
