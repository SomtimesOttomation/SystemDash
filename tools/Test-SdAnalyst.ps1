<#
.SYNOPSIS
    Offline self-test for the Analyst, remediation and Verify exposure code. Changes nothing on the PC.
.DESCRIPTION
    1. Parses every module file with the PowerShell parser.
    2. Redaction: Protect-SdText on a sample with this PC's own names and addresses.
    3. The read-only query guard: allowed and refused examples.
    4. Every built-in playbook's TEST script (read-only) on this PC.
    5. The API request body: tool schemas serialize as plain JSON (no {"value":..,"Count":..}).
    6. Verify exposure version ranges on made-up NVD data.
    -Live also sends one tiny request to the Anthropic API with the saved key (a few tokens, billed to you),
    and -Nvd one request to NVD for a real CVE.
.EXAMPLE
    powershell -ExecutionPolicy Bypass -File tools\Test-SdAnalyst.ps1
#>
param([switch]$Live, [switch]$Nvd)
$ErrorActionPreference = 'Stop'
Remove-TypeData System.Array -ErrorAction SilentlyContinue
$root = Split-Path $PSScriptRoot
$fail = 0
function Ok { param([string]$T) Write-Host "  ok    $T" -ForegroundColor Green }
function Bad { param([string]$T) Write-Host "  FAIL  $T" -ForegroundColor Red; $script:fail++ }

Write-Host '1. Parse'
foreach ($f in Get-ChildItem (Join-Path $root 'modules') -Include *.ps1, *.psm1 -Recurse) {
    $tok = $null; $err = $null
    [void][Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tok, [ref]$err)
    if ($err.Count) { Bad ('{0}: {1} (line {2})' -f $f.Name, $err[0].Message, $err[0].Extent.StartLineNumber) } else { Ok $f.Name }
}
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $root 'modules\SysDash.Checks.ps1'))))
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $root 'modules\SysDash.Analyst.Agent.ps1'))))
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $root 'modules\SysDash.Playbooks.ps1'))))
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $root 'modules\SysDash.Cve.ps1'))))

Write-Host '2. Redaction'
$sample = "User $env:USERNAME on $env:COMPUTERNAME, profile $env:USERPROFILE\Documents, ip 192.168.1.20, mac 00-1A-2B-3C-4D-5E, mail a.b@example.com, key ABCDE-12345-FGHIJ-67890-KLMNO, api sk-ant-api03-abcdefghijklmnop"
$out = Protect-SdText $sample
$leak = @($env:USERNAME, $env:COMPUTERNAME, '192.168.1.20', '00-1A-2B-3C-4D-5E', 'a.b@example.com', 'ABCDE-12345', 'sk-ant-api03') | Where-Object { $_ -and $out -match [regex]::Escape($_) }
if ($leak) { Bad ('still visible: ' + ($leak -join ', ')) } else { Ok $out }

Write-Host '3. Read-only query guard'
foreach ($q in @("Get-WinEvent -FilterHashtable @{LogName='System';Id=41} -MaxEvents 5 | Select-Object TimeCreated, Id", "Get-CimInstance Win32_OperatingSystem | Select-Object Caption, LastBootUpTime", "Get-Process | Sort-Object CPU -Descending | Select-Object -First 5 Name, CPU")) {
    $why = Test-SdReadOnlyQuery $q; if ($why) { Bad "refused a read: $q ($why)" } else { Ok "allowed: $q" }
}
foreach ($q in @('Remove-Item C:\x', 'Stop-Process -Name explorer', '[IO.File]::WriteAllText("x","y")', 'Get-Content $env:USERPROFILE\secret.txt', 'iex "calc"', 'Start-Process notepad', '(Get-Process explorer).Kill()', 'Get-WinEvent -LogName Security')) {
    $why = Test-SdReadOnlyQuery $q; if ($why) { Ok "refused: $q ($why)" } else { Bad "allowed: $q" }
}

Write-Host '4. Built-in playbooks: test scripts only (read-only)'
foreach ($pb in $script:SdBuiltinPlaybooks) {
    $P = @{}; if ($pb.id -eq 'startup-disable') { Ok 'startup-disable: needs a startup item name, skipped'; continue }
    try { $r = Invoke-SdPbScript $pb.test $P $null $null; Ok ('{0}: present={1}; {2}' -f $pb.id, $r.present, $r.evidence) } catch { Bad ('{0}: {1}' -f $pb.id, $_.Exception.Message) }
    $l = Test-SdDraft (@{ id = 'x' + $pb.id; test = $pb.test; apply = $pb.apply; rollback = $pb.rollback })
    if (@($l.blocked).Count) { Write-Host ('        (as a draft it would be blocked: {0})' -f (@($l.blocked) -join '; ')) -ForegroundColor DarkGray }
}

Write-Host '5. API request body'
$body = @{ model = 'claude-sonnet-5-5'; max_tokens = 10; system = $script:AgentSystem; tools = $script:AgentTools; messages = @(@{ role = 'user'; content = 'hi' }) }
$json = ConvertTo-Json -InputObject $body -Depth 40 -Compress
if ($json -match '"Count":') { Bad 'arrays serialize as {"value":..,"Count":..}' } else { Ok ('{0} tools, {1} bytes, plain arrays' -f $script:AgentTools.Count, $json.Length) }
$back = $json | ConvertFrom-Json
if (@($back.tools | Where-Object { $_.input_schema.required -and $_.input_schema.required -isnot [array] }).Count) { Bad 'a "required" list is not an array' } else { Ok 'required lists are arrays' }

Write-Host '6. Verify exposure ranges'
$cases = @(@('131.0.6778.86', @{ versionEndExcluding = '131.0.6778.108' }, $true), @('131.0.6778.140', @{ versionEndExcluding = '131.0.6778.108' }, $false),
    @('24.08', @{ versionStartIncluding = '24.00'; versionEndIncluding = '24.07' }, $false), @('24.07', @{ versionEndIncluding = '24.07' }, $true), @('3.0.20', @{ criteria = 'cpe:2.3:a:videolan:vlc_media_player:3.0.20:*:*:*:*:*:*:*' }, $true))
foreach ($c in $cases) { $m = [pscustomobject]$c[1]; if (-not $m.criteria) { $m | Add-Member criteria 'cpe:2.3:a:x:y:*:*:*:*:*:*:*:*' }; $r = Test-SdInRange $c[0] $m; if ($r -eq $c[2]) { Ok ('{0} vs {1}: {2}' -f $c[0], (ConvertTo-Json $c[1] -Compress), $r) } else { Bad ('{0} vs {1}: got {2}' -f $c[0], (ConvertTo-Json $c[1] -Compress), $r) } }
if (Test-SdCpeProduct 'cpe:2.3:a:google:chrome:*:*:*:*:*:*:*:*' 'Google Chrome') { Ok 'Chrome matches Google Chrome' } else { Bad 'Chrome does not match Google Chrome' }
if (-not (Test-SdCpeProduct 'cpe:2.3:a:google:chrome:*:*:*:*:*:*:*:*' 'Microsoft Edge')) { Ok 'Chrome does not match Edge (different version numbers)' } else { Bad 'Chrome matched Edge' }

if ($Nvd) {
    Write-Host '7. NVD (one request)'
    $lim = @{ cacheDir = (Join-Path $env:TEMP 'SystemDash-test'); userAgent = 'SystemDash-test' }
    if (-not (Test-Path $lim.cacheDir)) { New-Item -ItemType Directory $lim.cacheDir | Out-Null }
    try { $v = Get-SdCveVerdict 'CVE-2023-4863' 'Google Chrome' '116.0.5845.180' $lim $null; Ok ('{0}: {1}' -f $v.label, $v.reason); $v.evidence | ForEach-Object { Write-Host "        $_" } } catch { Bad $_.Exception.Message }
}
if ($Live) {
    Write-Host '8. Anthropic API (one tiny request)'
    $kf = Join-Path $env:LOCALAPPDATA 'SystemDash\analyst\key.dat'
    try {
        $key = Get-SdAnalystKey $kf
        if (-not $key) { throw 'No saved key: add it in Settings > Analyst first.' }
        $ctx = @{ A = [hashtable]::Synchronized(@{}); Limits = @{ userAgent = 'SystemDash-test' }; Shared = [hashtable]::Synchronized(@{ ByHost = @{}; Requests = 0; Bytes = [long]0; Errors = 0; Last = (New-Object System.Collections.ArrayList) }) }
        $model = 'claude-sonnet-5-5'
        try { $s = [IO.File]::ReadAllText((Join-Path $env:APPDATA 'SystemDash\settings.json')) | ConvertFrom-Json; if ($s.analystModel) { $model = [string]$s.analystModel } } catch { }
        $r = Invoke-SdClaude $ctx $key $model @(@{ role = 'user'; content = 'Reply with the single word OK.' })
        Ok ('{0} answered: {1} ({2} in / {3} out tokens)' -f $model, (@($r.content | Where-Object { $_.type -eq 'text' })[0].text), $r.usage.input_tokens, $r.usage.output_tokens)
    } catch { Bad $_.Exception.Message }
}
Write-Host ''
if ($fail) { Write-Host "$fail failed" -ForegroundColor Red; exit 1 } else { Write-Host 'All passed' -ForegroundColor Green }
