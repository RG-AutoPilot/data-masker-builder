<#
Proposal-Lib.ps1
----------------
Proposal I/O and rendering (PowerShell-only; no external modules):
  - JSON read/write (canonical source of truth)
  - CSV round-trip (write for editing; re-ingest reviewer edits)
  - HTML at-a-glance report
  - Export to Data Masker mapping.json + manual-rules worklist
  - FK / consistency gap detection from the live schema
Dot-source after DataMaskerLib.ps1 + Classify-Lib.ps1.
#>
Set-StrictMode -Version Latest

$script:DmProposalFields = @('id','schema','table','column','data_type','max_length','nullable',
    'source_intent','security','notes','mask','decision_basis','rule_type','column_template',
    'dataset','options','confidence','basis','buildable','reviewer_decision',
    'reviewer_override_template','reviewer_notes')

function _dm_html([string]$s) {
    if ($null -eq $s) { return '' }
    return ($s -replace '&','&amp;' -replace '<','&lt;' -replace '>','&gt;' -replace '"','&quot;')
}

function ConvertTo-DmCleanRecord {
    param([Parameter(Mandatory)]$Rec)
    $o = [ordered]@{}
    foreach ($f in $script:DmProposalFields) {
        if ($Rec -is [hashtable] -or $Rec -is [System.Collections.Specialized.OrderedDictionary]) {
            $o[$f] = if ($Rec.Contains($f)) { $Rec[$f] } else { $null }
        } else {
            $o[$f] = if ($Rec.PSObject.Properties[$f]) { $Rec.$f } else { $null }
        }
    }
    return $o
}

function Write-DmProposalJson {
    param([Parameter(Mandatory)]$Columns,[hashtable]$Meta,[string[]]$Assumptions,
          $ConsistencyFindings=@(),[Parameter(Mandatory)][string]$Path)
    $clean = @($Columns | ForEach-Object { ConvertTo-DmCleanRecord $_ })
    $obj = [ordered]@{
        meta = $Meta
        assumptions = @($Assumptions)
        consistency_findings = @($ConsistencyFindings)
        columns = $clean
    }
    $obj | ConvertTo-Json -Depth 8 | Set-Content -Path $Path -Encoding UTF8
    return $Path
}

function Read-DmProposalJson { param([Parameter(Mandatory)][string]$Path); Get-Content $Path -Raw -Encoding UTF8 | ConvertFrom-Json }

function Write-DmProposalCsv {
    param([Parameter(Mandatory)]$Proposal,[Parameter(Mandatory)][string]$Path)
    $rows = foreach ($c in $Proposal.columns) {
        $o = [ordered]@{}
        foreach ($f in $script:DmProposalFields) { $o[$f] = $c.$f }
        [pscustomobject]$o
    }
    $rows | Export-Csv -Path $Path -NoTypeInformation -Encoding UTF8
    return $Path
}

# Re-ingest an edited CSV: apply reviewer edits + any flipped mask back onto the JSON proposal.
function Import-DmProposalCsv {
    param([Parameter(Mandatory)][string]$CsvPath,[Parameter(Mandatory)]$Proposal,$Ref)
    $edited = Import-Csv -Path $CsvPath
    $byId = @{}; foreach ($e in $edited) { $byId[$e.id] = $e }
    foreach ($c in $Proposal.columns) {
        if (-not $byId.ContainsKey($c.id)) { continue }
        $e = $byId[$c.id]
        if ($e.mask)             { $c.mask = $e.mask }
        if ($e.reviewer_decision){ $c.reviewer_decision = $e.reviewer_decision }
        if ($e.reviewer_notes)   { $c.reviewer_notes = $e.reviewer_notes }
        if ($e.reviewer_override_template) { $c.reviewer_override_template = $e.reviewer_override_template }
        switch (($c.reviewer_decision + '').Trim().ToLowerInvariant()) {
            'exclude' { $c.mask = 'no' }
            'override' {
                if ($c.reviewer_override_template) {
                    $c.column_template = $c.reviewer_override_template
                    $valid = $Ref -and ($Ref.Templates -contains $c.reviewer_override_template)
                    $c.rule_type = if ($valid) { 'Substitution' } else { $c.rule_type }
                    $c.buildable = [bool]$valid
                    $c.basis = 'Reviewer override'
                }
            }
        }
    }
    return $Proposal
}

# ---------------------------------------------------------------------------
# HTML at-a-glance report
# ---------------------------------------------------------------------------
function Write-DmProposalHtml {
    param([Parameter(Mandatory)]$Proposal,[Parameter(Mandatory)][string]$Path,[string]$Title='Masking Proposal',[string[]]$Templates)
    if (-not $Templates) {
        $tf = Join-Path (Split-Path $PSScriptRoot -Parent) 'reference/column-templates.txt'
        if (Test-Path $tf) { $Templates = @(Get-Content $tf -Encoding UTF8 | Where-Object { $_.Trim() }) } else { $Templates = @() }
    }
    $dataObj = [ordered]@{
        meta                 = $Proposal.meta
        assumptions          = @($Proposal.assumptions)
        consistency_findings = @($Proposal.consistency_findings)
        columns              = @($Proposal.columns)
        templates            = @($Templates)
    }
    $dataJson = ($dataObj | ConvertTo-Json -Depth 8 -Compress) -replace '</','<\/'
    $tpl = Get-DmProposalHtmlTemplate
    $html = $tpl.Replace('@@TITLE@@', (_dm_html $Title)).Replace('@@DATA@@', $dataJson)
    Set-Content -Path $Path -Value $html -Encoding UTF8
    return $Path
}

# The Redgate-branded, data-driven report shell (mirrors the Flyway Reports look:
# dark top bar + red DM logo + redgate wordmark, framed page, tabbed dashboard,
# in-browser editable proposal, Made-with-Redgate footer). ASCII-only source.
function Get-DmProposalHtmlTemplate {
    return @'
<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>Data Masker Reports - @@TITLE@@</title>
<style>
  :root{--bar:#2f2f2f;--rg-red:#e60028;--blue:#2563c9;--blue-d:#1e4fa3;--ink:#232323;--muted:#6b7280;--line:#e6e6e6;--page:#ffffff;--frame:#dcdcdc;
    --danger-bg:#f7dddd;--warn-bg:#fbe9c9;--info-bg:#dce8f6;--ok-bg:#d9edd6;--neutral-bg:#e4e5e7;--danger:#b42318;--warn:#9a6700;--info:#1e4fa3;--ok:#1a7f37;--neutral:#5f6368;}
  *{box-sizing:border-box}html,body{margin:0}
  body{font-family:'Segoe UI',Arial,Helvetica,sans-serif;color:var(--ink);background:var(--frame);font-size:14px}
  .app{max-width:1160px;margin:16px auto;background:var(--page);border:1px solid var(--frame);min-height:90vh}
  .topbar{background:var(--bar);color:#fff;display:flex;align-items:center;gap:12px;padding:0 18px;height:48px}
  .logo{width:26px;height:26px;background:var(--rg-red);border-radius:4px;display:flex;align-items:center;justify-content:center;color:#fff;font-size:13px;font-weight:700}
  .topbar .title{font-weight:600;font-size:15px}.topbar .rg{margin-left:auto;font-size:14px;color:#e9e9e9;letter-spacing:.02em}
  .body{padding:18px 26px 30px}.updated{font-size:13px;color:#333;margin:4px 0 4px}.metaline{font-size:12.5px;color:var(--muted);margin:0 0 12px}
  .tabs{display:flex;gap:26px;border-bottom:1px solid var(--line);margin-bottom:22px;flex-wrap:wrap}
  .tab{padding:8px 2px 12px;font-size:14px;color:var(--muted);cursor:pointer;border-bottom:2px solid transparent;margin-bottom:-1px;background:none;border:none;font-family:inherit}
  .tab.active{color:var(--blue);border-bottom-color:var(--blue);font-weight:600}
  .grid{display:grid;grid-template-columns:1fr 1fr;gap:22px}
  .card{border:1px solid var(--line);border-radius:6px;padding:22px 22px 18px;display:flex;flex-direction:column;box-shadow:0 1px 2px rgba(0,0,0,.03)}
  .card h2{margin:0 0 16px;font-size:18px;font-weight:700;color:#222}
  .statrow{display:flex;align-items:center;gap:10px;border-radius:6px;padding:11px 14px;margin:8px 0;font-size:13.5px}
  .statrow .ic{width:18px;height:18px;flex:0 0 18px;display:flex;align-items:center;justify-content:center;border-radius:50%;font-size:12px;font-weight:700;color:#fff}
  .danger{background:var(--danger-bg)}.danger .ic{background:#c0392b}.warn{background:var(--warn-bg)}.warn .ic{background:#c9822a}
  .info{background:var(--info-bg)}.info .ic{background:#3f74c4}.ok{background:var(--ok-bg)}.ok .ic{background:#2a9d43}
  .neutral{background:var(--neutral-bg)}.neutral .ic{background:#9a9da2}
  .btnrow{margin-top:auto;padding-top:16px;display:flex;justify-content:flex-end}
  .btn{background:var(--blue);color:#fff;border:none;border-radius:5px;padding:9px 16px;font-size:13.5px;cursor:pointer;font-family:inherit}
  .btn:hover{background:var(--blue-d)}.btn.ghost{background:#fff;color:var(--blue);border:1px solid var(--blue)}
  footer{background:#f4f4f4;border-top:1px solid var(--line);padding:14px 26px;display:flex;align-items:center}
  footer .made{color:var(--muted);font-size:12.5px}footer .fb{margin-left:auto}
  .view{display:none}.view.active{display:block}
  table{width:100%;border-collapse:collapse;font-size:12.5px;border:1px solid var(--line);border-radius:6px;overflow:hidden}
  thead th{background:#f3f4f6;text-align:left;padding:9px 10px;font-size:11px;color:#444;border-bottom:1px solid var(--line);text-transform:uppercase;letter-spacing:.03em}
  tbody td{padding:6px 10px;border-top:1px solid var(--line);vertical-align:middle}tbody tr:hover{background:#fafbff}
  .pill{display:inline-block;padding:2px 9px;border-radius:999px;font-size:11px;font-weight:700;white-space:nowrap}
  .pill.high{background:var(--ok-bg);color:var(--ok)}.pill.medium{background:var(--warn-bg);color:var(--warn)}.pill.low{background:var(--danger-bg);color:var(--danger)}.pill.na{background:var(--neutral-bg);color:var(--neutral)}
  select,input[type=text]{font-family:inherit;font-size:12px;padding:4px 6px;border:1px solid #cfd3da;border-radius:4px;background:#fff;max-width:150px}
  select.mask-yes{background:var(--ok-bg)}select.mask-no{background:var(--neutral-bg)}select.mask-review{background:var(--warn-bg)}
  code{background:#f3f4f6;padding:1px 5px;border-radius:4px}
  .toolbar{display:flex;align-items:center;gap:12px;margin-bottom:12px}.toolbar .hint{color:var(--muted);font-size:12.5px}
  h3.tbl{margin:16px 0 6px;font-size:13px;color:var(--blue-d);font-weight:700}
  ul.asm{font-size:13px;color:#333;line-height:1.7}ul.asm code{font-size:12px}
  .qitem{padding:10px 12px;border:1px solid #f0d9a2;background:#fffaf0;border-radius:6px;margin:8px 0;font-size:13px}
  .citem{padding:10px 12px;border:1px solid #c7d6ef;background:#eef3fb;border-radius:6px;margin:8px 0;font-size:13px}
</style></head>
<body><div class="app">
  <div class="topbar"><div class="logo">DM</div><div class="title">Data Masker Reports</div><div class="rg">redgate</div></div>
  <div class="body">
    <div class="updated" id="updated"><b>@@TITLE@@</b></div>
    <div class="metaline" id="metaline"></div>
    <div class="tabs">
      <button class="tab active" data-v="dash">Dashboard</button>
      <button class="tab" data-v="proposal">Proposal</button>
      <button class="tab" data-v="review">Needs Review</button>
      <button class="tab" data-v="consistency">Consistency</button>
      <button class="tab" data-v="assumptions">Assumptions</button>
    </div>
    <div class="view active" id="v-dash"><div class="grid">
      <div class="card"><h2>Masking coverage</h2><div id="cov"></div><div class="btnrow"><button class="btn" data-goto="proposal">Inspect proposal</button></div></div>
      <div class="card"><h2>Confidence</h2><div id="conf"></div><div class="btnrow"><button class="btn" data-goto="proposal">Inspect proposal</button></div></div>
      <div class="card"><h2>How the technique was decided</h2><div id="basis"></div><div class="btnrow"><button class="btn" data-goto="proposal">Inspect proposal</button></div></div>
      <div class="card"><h2>Needs review &amp; consistency</h2><div id="revsummary"></div><div class="btnrow"><button class="btn" data-goto="review">Review queue</button></div></div>
    </div></div>
    <div class="view" id="v-proposal">
      <div class="toolbar"><button class="btn" id="dl">Download reviewed JSON</button>
        <span class="hint">Edit <b>Mask?</b>, <b>Reviewer decision</b>, <b>Override template</b> and <b>Notes</b> in the table. Then download the JSON (or edit the CSV) and feed it to <code>Build-MaskingSet.ps1</code>.</span></div>
      <div id="tables"></div>
    </div>
    <div class="view" id="v-review"><div id="queue"></div></div>
    <div class="view" id="v-consistency"><div id="consistency"></div></div>
    <div class="view" id="v-assumptions"><ul class="asm" id="asm"></ul></div>
  </div>
  <footer><span class="made">Made with the power of Redgate</span><span class="fb"><button class="btn ghost">Give feedback</button></span></footer>
</div>
<script>
const DATA = @@DATA@@;
const $ = s => document.querySelector(s);
const esc = s => (s==null?'':String(s)).replace(/&/g,'&amp;').replace(/</g,'&lt;').replace(/>/g,'&gt;');
const TEMPLATES = DATA.templates || [];
(function(){
  const m=DATA.meta||{};
  $('#updated').innerHTML = '<b>'+esc(document.title.split(' - ').slice(1).join(' - ')||'Masking Proposal')+'</b>';
  const bits=[]; if(m.mode)bits.push('mode: '+esc(m.mode)); if(m.database)bits.push('DB: '+esc(m.database));
  if(m.source_files)bits.push('source: '+esc([].concat(m.source_files).join(', '))); if(m.generated)bits.push('generated '+esc(m.generated).replace('T',' '));
  $('#metaline').innerHTML = bits.join(' &middot; ');
})();
function statrow(kind,icon,text){return '<div class="statrow '+kind+'"><span class="ic">'+icon+'</span><span>'+text+'</span></div>';}
function count(pred){return DATA.columns.filter(pred).length;}
function renderDash(){
  const mask=count(c=>c.mask==='yes'),excl=count(c=>c.mask==='no'),rev=count(c=>c.mask==='review');
  $('#cov').innerHTML=statrow('ok','\u2713','<b>'+mask+'</b> column(s) proposed to mask')+statrow('neutral','\u2013','<b>'+excl+'</b> excluded / not proposed')+statrow('warn','!','<b>'+rev+'</b> need review');
  const cand=DATA.columns.filter(c=>c.mask!=='no');
  const hi=cand.filter(c=>c.confidence==='high').length,me=cand.filter(c=>c.confidence==='medium').length,lo=cand.filter(c=>c.confidence==='low').length;
  $('#conf').innerHTML=statrow('ok','\u2713','<b>'+hi+'</b> high confidence')+statrow('warn','!','<b>'+me+'</b> medium confidence')+statrow('danger','!','<b>'+lo+'</b> low confidence');
  const groups={}; cand.forEach(c=>{const b=c.basis||'(none)';groups[b]=(groups[b]||0)+1;});
  $('#basis').innerHTML=Object.keys(groups).sort((a,b)=>groups[b]-groups[a]).map(b=>{
    const kind=(b.indexOf('No match')>=0||b.indexOf('not set')>=0)?'danger':(b.indexOf('Given')>=0?'info':(b.indexOf('Discovered')>=0?'ok':'info'));
    return statrow(kind,'\u2013','<b>'+groups[b]+'</b> '+esc(b));}).join('');
  const q=DATA.columns.filter(c=>c.mask==='review'||(c.confidence==='low'&&c.mask!=='no'));
  const cons=(DATA.consistency_findings||[]).length;
  $('#revsummary').innerHTML=statrow('warn','!','<b>'+q.length+'</b> column(s) need a human decision')+statrow('info','!','<b>'+cons+'</b> referential/consistency check(s)');
}
function maskSelect(c){const cls=c.mask==='yes'?'mask-yes':c.mask==='no'?'mask-no':'mask-review';
  return '<select class="'+cls+'" data-id="'+c.id+'" data-f="mask"><option value="yes"'+(c.mask==='yes'?' selected':'')+'>Yes</option><option value="no"'+(c.mask==='no'?' selected':'')+'>No</option><option value="review"'+(c.mask==='review'?' selected':'')+'>Review</option></select>';}
function revSelect(c){const opts=['','Approve','Override','Exclude','Needs more info'];
  return '<select data-id="'+c.id+'" data-f="reviewer_decision">'+opts.map(o=>'<option'+(c.reviewer_decision===o?' selected':'')+'>'+o+'</option>').join('')+'</select>';}
function ovSelect(c){return '<select data-id="'+c.id+'" data-f="reviewer_override_template"><option value="">(keep)</option>'+
  TEMPLATES.map(t=>'<option'+(c.reviewer_override_template===t?' selected':'')+'>'+esc(t)+'</option>').join('')+'</select>';}
function renderProposal(){
  const byTable={}; DATA.columns.forEach(c=>{const k=c.schema+'.'+c.table;(byTable[k]=byTable[k]||[]).push(c);});
  const host=$('#tables'); host.innerHTML='';
  Object.keys(byTable).sort().forEach(t=>{
    const h=document.createElement('h3');h.className='tbl';h.textContent=t;host.appendChild(h);
    const rows=byTable[t].map(c=>{
      const type=(c.data_type&&c.data_type!=='(unknown)')?(esc(c.data_type)+(c.max_length?('('+c.max_length+')'):'')):'<span style="color:#9aa0a6">unknown</span>';
      const ds=c.column_template?('<code>'+esc(c.column_template)+'</code> '+esc(c.dataset||'')):('<span style="color:#9aa0a6">'+esc(c.dataset||'')+'</span>');
      const bnote=c.source_intent?(' &rarr; '+esc(c.source_intent)):(c.options?(' &middot; '+esc(c.options)):'');
      return '<tr><td>'+esc(c.column)+'</td><td>'+type+'</td><td>'+maskSelect(c)+'</td><td>'+esc(c.rule_type)+'</td><td>'+ds+'</td>'+
        '<td><span class="pill '+c.confidence+'">'+String(c.confidence).toUpperCase()+'</span></td><td style="color:#6b7280">'+esc(c.basis)+bnote+'</td>'+
        '<td>'+revSelect(c)+'</td><td>'+ovSelect(c)+'</td><td><input type="text" data-id="'+c.id+'" data-f="reviewer_notes" value="'+esc(c.reviewer_notes)+'"></td></tr>';}).join('');
    const tbl=document.createElement('table');
    tbl.innerHTML='<thead><tr><th>Column</th><th>Type</th><th>Mask?</th><th>Rule</th><th>Dataset / technique</th><th>Conf.</th><th>Basis</th><th>Reviewer</th><th>Override template</th><th>Notes</th></tr></thead><tbody>'+rows+'</tbody>';
    host.appendChild(tbl);
  });
  host.querySelectorAll('select,input').forEach(elm=>elm.addEventListener('change',e=>{
    const id=e.target.dataset.id,f=e.target.dataset.f,rec=DATA.columns.find(c=>c.id===id); if(!rec)return; rec[f]=e.target.value;
    if(rec.reviewer_decision==='Exclude'){rec.mask='no';}
    if(f==='reviewer_override_template'&&e.target.value){rec.column_template=e.target.value;rec.rule_type='Substitution';rec.buildable=true;rec.basis='Reviewer override';rec.dataset=e.target.value;}
    renderProposal(); renderDash(); renderQueue();
  }));
}
function renderQueue(){
  const q=DATA.columns.filter(c=>c.mask==='review'||(c.confidence==='low'&&c.mask!=='no'));
  $('#queue').innerHTML='<h3 class="tbl">'+q.length+' column(s) need a decision before generating the masking set</h3>'+
    (q.length?q.map(c=>'<div class="qitem"><b>'+esc(c.schema+'.'+c.table+'.'+c.column)+'</b> &mdash; '+esc(c.reviewer_notes||c.basis)+'. <span style="color:#9a6700">('+esc(c.basis)+' &middot; '+esc(c.confidence)+' confidence)</span></div>').join(''):'<div class="qitem">Nothing outstanding - every column has a decision.</div>');
}
function renderConsistency(){
  const cf=DATA.consistency_findings||[];
  $('#consistency').innerHTML='<h3 class="tbl">'+cf.length+' referential / consistency check(s)</h3>'+
    (cf.length?cf.map(f=>'<div class="citem"><b>'+esc([].concat(f.columns).join(' <-> '))+'</b> &mdash; '+esc(f.risk)+'<br><span style="color:#1e4fa3">Suggestion: '+esc(f.suggestion)+'</span></div>').join(''):'<div class="citem">No cross-table consistency risks detected.</div>');
}
function renderAsm(){$('#asm').innerHTML=(DATA.assumptions||[]).map(a=>'<li>'+esc(a)+'</li>').join('');}
function show(v){document.querySelectorAll('.view').forEach(x=>x.classList.remove('active'));document.querySelectorAll('.tab').forEach(x=>x.classList.remove('active'));
  document.getElementById('v-'+v).classList.add('active');document.querySelector('.tab[data-v="'+v+'"]').classList.add('active');}
document.querySelectorAll('.tab').forEach(t=>t.addEventListener('click',()=>show(t.dataset.v)));
document.querySelectorAll('[data-goto]').forEach(b=>b.addEventListener('click',()=>show(b.dataset.goto)));
$('#dl').addEventListener('click',()=>{const out={meta:DATA.meta,assumptions:DATA.assumptions,consistency_findings:DATA.consistency_findings,columns:DATA.columns};
  const blob=new Blob([JSON.stringify(out,null,2)],{type:'application/json'});const a=document.createElement('a');a.href=URL.createObjectURL(blob);a.download='masking-proposal.json';a.click();});
renderDash();renderProposal();renderQueue();renderConsistency();renderAsm();
</script></body></html>
'@
}

# ---------------------------------------------------------------------------
# Export approved proposal -> Data Masker mapping.json (+ manual worklist)
# ---------------------------------------------------------------------------
function Export-DmMapping {
    param([Parameter(Mandatory)]$Proposal,[Parameter(Mandatory)][string]$MappingPath,[string]$ManualPath)
    $build = @($Proposal.columns | Where-Object { $_.mask -eq 'yes' -and $_.buildable -and $_.column_template })
    $manual = @($Proposal.columns | Where-Object { $_.mask -eq 'yes' -and (-not $_.buildable -or -not $_.column_template) })
    $byT = @{}
    foreach ($c in $build) {
        if (-not $byT.ContainsKey($c.column_template)) { $byT[$c.column_template] = @() }
        $byT[$c.column_template] += [ordered]@{ schema=$c.schema; table=$c.table; column=$c.column }
    }
    $mappings = foreach ($t in $byT.Keys) { [ordered]@{ template=$t; independentlyMasked=@($byT[$t]) } }
    $obj = [ordered]@{ source='data-masker-builder (approved proposal)'; mappings=@($mappings) }
    $obj | ConvertTo-Json -Depth 6 | Set-Content -Path $MappingPath -Encoding UTF8

    if ($ManualPath) {
        $lines = @('# Manual rules worklist',''
            'These masked columns need a rule type the CLI `build --mapping-file` cannot generate'
            '(Search-Replace, Row-Internal, Table-to-Table). Add them in the Data Masker GUI on the built set.','')
        if ($manual.Count) {
            $lines += '| Schema | Table | Column | Rule type | Technique | Notes |'
            $lines += '|---|---|---|---|---|---|'
            foreach ($m in $manual) { $lines += "| $($m.schema) | $($m.table) | $($m.column) | $($m.rule_type) | $($m.dataset) | $($m.options) $($m.reviewer_notes) |" }
        } else { $lines += '_None - every masked column is a buildable Substitution rule._' }
        Set-Content -Path $ManualPath -Value ($lines -join "`n") -Encoding UTF8
    }
    return [pscustomobject]@{ MappingFile=$MappingPath; BuildableCount=$build.Count; ManualCount=$manual.Count; ManualFile=$ManualPath }
}

# ---------------------------------------------------------------------------
# Validation report (post-build/run): did the classification + masking hold up?
# ---------------------------------------------------------------------------
function Write-DmValidationReport {
    param([Parameter(Mandatory)]$Proposal,[Parameter(Mandatory)]$BuildInfo,$Verify=@(),[Parameter(Mandatory)][string]$Path)
    $css = @'
<style>
:root{--bar:#2f2f2f;--rg-red:#e60028;--blue:#2563c9;--blue-d:#1e4fa3;--ink:#232323;--muted:#6b7280;--line:#e6e6e6;--page:#fff;--frame:#dcdcdc;--green:#1a7f37;--amber:#9a6700;--red:#b42318;}
*{box-sizing:border-box}html,body{margin:0}
body{font-family:'Segoe UI',Arial,Helvetica,sans-serif;color:var(--ink);background:var(--frame);font-size:14px}
.app{max-width:1160px;margin:16px auto;background:var(--page);border:1px solid var(--frame);min-height:90vh}
.topbar{background:var(--bar);color:#fff;display:flex;align-items:center;gap:12px;padding:0 18px;height:48px}
.logo{width:26px;height:26px;background:var(--rg-red);border-radius:4px;display:flex;align-items:center;justify-content:center;color:#fff;font-size:13px;font-weight:700}
.topbar .title{font-weight:600;font-size:15px}.topbar .rg{margin-left:auto;font-size:14px;color:#e9e9e9;letter-spacing:.02em}
.body{padding:18px 26px 30px}h1{color:#222;margin:0 0 4px;font-size:20px}.sub{color:var(--muted);font-size:12.5px;margin-bottom:20px}
.tiles{display:grid;grid-template-columns:repeat(4,1fr);gap:16px;margin-bottom:8px}
.tile{border:1px solid var(--line);border-radius:6px;padding:16px 18px;box-shadow:0 1px 2px rgba(0,0,0,.03)}.tile .n{font-size:26px;font-weight:700;color:var(--blue-d)}.tile .l{font-size:12px;color:var(--muted);margin-top:6px;text-transform:uppercase;letter-spacing:.03em}
h2{color:var(--blue-d);font-size:15px;margin:26px 0 10px;border-bottom:1px solid var(--line);padding-bottom:6px}
table{width:100%;border-collapse:collapse;border:1px solid var(--line);border-radius:6px;overflow:hidden;font-size:12.5px}
thead th{background:#f3f4f6;color:#444;text-align:left;padding:9px 10px;font-size:11px;text-transform:uppercase;letter-spacing:.03em;border-bottom:1px solid var(--line)}tbody td{padding:7px 10px;border-top:1px solid var(--line)}tbody tr:hover{background:#fafbff}
.pill{display:inline-block;padding:2px 9px;border-radius:999px;font-size:11px;font-weight:700}.p-green{background:#d9edd6;color:var(--green)}.p-amber{background:#fbe9c9;color:var(--amber)}.p-red{background:#f7dddd;color:var(--red)}
.cons{background:#eef3fb;border:1px solid #c7d6ef;border-radius:6px;padding:14px 16px;margin:8px 0}.cons li{margin:5px 0;font-size:13px}
.assump{font-size:13px;color:#333;line-height:1.7}code{background:#f3f4f6;padding:1px 5px;border-radius:4px}
footer{background:#f4f4f4;border-top:1px solid var(--line);padding:14px 26px;color:var(--muted);font-size:12.5px}
</style>
'@
    $ok = ($BuildInfo.RunExitCode -eq 0)
    $verOk = @($Verify | Where-Object { $_.PercentChanged -ge 99 -or ($_.Mode -eq 'checksum' -and $_.PercentChanged -eq 100) }).Count
    $avg = if (@($Verify).Count) { [math]::Round((@($Verify | Measure-Object PercentChanged -Average).Average),1) } else { 0 }
    $sb = New-Object System.Text.StringBuilder
    [void]$sb.Append("<!DOCTYPE html><html lang=""en""><head><meta charset=""utf-8""><meta name=""viewport"" content=""width=device-width, initial-scale=1"">$css<title>Data Masker Reports - Validation</title></head><body><div class=""app"">")
    [void]$sb.Append("<div class=""topbar""><div class=""logo"">DM</div><div class=""title"">Data Masker Reports</div><div class=""rg"">redgate</div></div><div class=""body"">")
    [void]$sb.Append("<h1>Masking validation report</h1><div class=""sub"">$(_dm_html $BuildInfo.Database) on $(_dm_html $BuildInfo.Instance) &middot; generated $(_dm_html $BuildInfo.Generated) &middot; build exit $($BuildInfo.BuildExitCode), run exit $($BuildInfo.RunExitCode)</div>")
    [void]$sb.Append("<div class=""tiles"">")
    [void]$sb.Append("<div class=""tile""><div class=""n"">$($BuildInfo.BuildableCount)</div><div class=""l"">Substitution rules built</div></div>")
    [void]$sb.Append("<div class=""tile""><div class=""n"">$verOk/$(@($Verify).Count)</div><div class=""l"">Columns verified changed</div></div>")
    [void]$sb.Append("<div class=""tile""><div class=""n"">$avg%</div><div class=""l"">Avg rows changed</div></div>")
    [void]$sb.Append("<div class=""tile""><div class=""n"">$($BuildInfo.ManualCount)</div><div class=""l"">Manual (GUI) rules pending</div></div>")
    [void]$sb.Append("</div>")

    if (@($Verify).Count) {
        [void]$sb.Append("<h2>Per-column verification (before vs after)</h2><table><thead><tr><th>Column</th><th>Template</th><th>Rows compared</th><th>% changed</th><th>Status</th></tr></thead><tbody>")
        foreach ($v in $Verify) {
            $status = if ($v.PercentChanged -ge 99) { '<span class="pill p-green">masked</span>' } elseif ($v.PercentChanged -gt 0) { '<span class="pill p-amber">partial</span>' } else { '<span class="pill p-red">unchanged</span>' }
            $rc = if ($null -ne $v.RowsCompared) { $v.RowsCompared } else { '(checksum)' }
            [void]$sb.Append("<tr><td>$(_dm_html $v.Column)</td><td>$(_dm_html $v.Template)</td><td>$rc</td><td>$($v.PercentChanged)%</td><td>$status</td></tr>")
        }
        [void]$sb.Append("</tbody></table>")
    }

    $cf = @($Proposal.consistency_findings)
    if ($cf.Count) {
        [void]$sb.Append("<h2>Referential / consistency checks to confirm</h2><div class=""cons""><ul>")
        foreach ($f in $cf) { [void]$sb.Append("<li><b>$(_dm_html (@($f.columns) -join ' &harr; '))</b> - $(_dm_html $f.risk)<br><span style=""color:#6b7280"">Suggestion: $(_dm_html $f.suggestion)</span></li>") }
        [void]$sb.Append("</ul></div>")
    }

    $manual = @($Proposal.columns | Where-Object { $_.mask -eq 'yes' -and (-not $_.buildable -or -not $_.column_template) })
    if ($manual.Count) {
        [void]$sb.Append("<h2>Rules to add in the Data Masker GUI ($($manual.Count))</h2><table><thead><tr><th>Column</th><th>Rule type</th><th>Technique</th></tr></thead><tbody>")
        foreach ($m in $manual) { [void]$sb.Append("<tr><td>$(_dm_html "$($m.schema).$($m.table).$($m.column)")</td><td>$(_dm_html $m.rule_type)</td><td>$(_dm_html $m.dataset)</td></tr>") }
        [void]$sb.Append("</tbody></table>")
    }

    [void]$sb.Append("<h2>What to check</h2><ul class=""assump"">")
    [void]$sb.Append("<li>Every column above should show ~100% rows changed. A row that stayed the same is usually NULL/empty in the source (not a failure).</li>")
    [void]$sb.Append("<li>Confirm the consistency findings: masked values that must stay consistent across tables need a Table-to-Table sync rule.</li>")
    [void]$sb.Append("<li>Add the manual (GUI) rules, re-run, and re-generate this report to close the loop.</li>")
    [void]$sb.Append("</ul>")
    [void]$sb.Append("</div><footer>Made with the power of Redgate &middot; data-masker-builder. Masking is destructive - verify on a restored copy, never production.</footer></div></body></html>")
    Set-Content -Path $Path -Value $sb.ToString() -Encoding UTF8
    return $Path
}

# ---------------------------------------------------------------------------
# FK / consistency gap detection (connected mode)
# ---------------------------------------------------------------------------
function Find-DmConsistencyGaps {
    param([Parameter(Mandatory)][string]$Instance,[Parameter(Mandatory)][string]$Database,[Parameter(Mandatory)]$Proposal)
    $maskedSet = @{}
    foreach ($c in ($Proposal.columns | Where-Object { $_.mask -eq 'yes' })) {
        $maskedSet["$($c.schema).$($c.table).$($c.column)".ToLowerInvariant()] = $true
    }
    if ($maskedSet.Count -eq 0) { return @() }
    $findings = @()

    # (a) same column name across tables: one masked, another not -> denormalized-copy risk
    $allCols = Invoke-DmQuery -Instance $Instance -Database $Database -Sql @"
SELECT s.name AS SchemaName, t.name AS TableName, c.name AS ColumnName
FROM sys.columns c JOIN sys.tables t ON t.object_id=c.object_id JOIN sys.schemas s ON s.schema_id=t.schema_id
WHERE TYPE_NAME(c.system_type_id) IN ('varchar','nvarchar','char','nchar','text','ntext');
"@
    $byName = @{}
    foreach ($r in $allCols.Rows) {
        $nm = ([string]$r.ColumnName).ToLowerInvariant()
        if (-not $byName.ContainsKey($nm)) { $byName[$nm] = @() }
        $byName[$nm] += "$($r.SchemaName).$($r.TableName).$($r.ColumnName)"
    }
    foreach ($nm in $byName.Keys) {
        $places = @($byName[$nm])
        if ($places.Count -lt 2) { continue }
        $maskedPlaces = @($places | Where-Object { $maskedSet.ContainsKey($_.ToLowerInvariant()) })
        $unmaskedPlaces = @($places | Where-Object { -not $maskedSet.ContainsKey($_.ToLowerInvariant()) })
        if ($maskedPlaces.Count -ge 1 -and $unmaskedPlaces.Count -ge 1) {
            $findings += [ordered]@{
                kind='same-name-across-tables'
                columns=@($maskedPlaces + $unmaskedPlaces)
                risk="'$nm' is masked in $($maskedPlaces.Count) table(s) but left unmasked in $($unmaskedPlaces.Count) - copies of the same value will disagree."
                suggestion="Mask all copies with the same template, or add a Table-to-Table sync rule from the masked source."
            }
        }
    }

    # (b) FK where referenced (parent) column is masked but child column isn't -> child holds stale copies
    $fks = Invoke-DmQuery -Instance $Instance -Database $Database -Sql @"
SELECT ps.name AS PSchema, pt.name AS PTable, pc.name AS PCol,
       rs.name AS RSchema, rt.name AS RTable, rc.name AS RCol
FROM sys.foreign_key_columns f
JOIN sys.tables pt ON pt.object_id=f.parent_object_id JOIN sys.schemas ps ON ps.schema_id=pt.schema_id
JOIN sys.columns pc ON pc.object_id=f.parent_object_id AND pc.column_id=f.parent_column_id
JOIN sys.tables rt ON rt.object_id=f.referenced_object_id JOIN sys.schemas rs ON rs.schema_id=rt.schema_id
JOIN sys.columns rc ON rc.object_id=f.referenced_object_id AND rc.column_id=f.referenced_column_id;
"@
    foreach ($r in $fks.Rows) {
        $child  = "$($r.PSchema).$($r.PTable).$($r.PCol)"
        $parent = "$($r.RSchema).$($r.RTable).$($r.RCol)"
        if ($maskedSet.ContainsKey($parent.ToLowerInvariant()) -or $maskedSet.ContainsKey($child.ToLowerInvariant())) {
            if ($maskedSet.ContainsKey($parent.ToLowerInvariant()) -ne $maskedSet.ContainsKey($child.ToLowerInvariant())) {
                $findings += [ordered]@{
                    kind='shared-fk-column'
                    columns=@($parent,$child)
                    risk="FK-linked columns: one side is masked, the other is not - the foreign key will break or point to a value that no longer exists."
                    suggestion="Do not mask key columns directly; mask the data and add a Table-to-Table sync rule to propagate keys, or mask both sides identically."
                }
            }
        }
    }
    return @($findings)
}
