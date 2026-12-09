<#
.SYNOPSIS
    Runs SystemDash's checks on their own, without the window, and prints what each found and how long it took.
.DESCRIPTION
    Windows PowerShell 5.1, as a normal user (no admin). Read-only: it changes nothing. Use it to see what a check
    returns on this PC, or why one is slow or empty. Nothing is saved unless you pass -OutFile; that file can hold
    identifying details about the PC (names, serial numbers, addresses), so keep it out of the repo and check it before
    sharing it with anyone.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\Test-SdChecks.ps1
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\Test-SdChecks.ps1 -Only stability, memory -Detail
#>
param(
    [string[]]$Only,
    [switch]$Detail,
    [switch]$Live,
    [string]$OutFile,
    [switch]$Online,      # also run the online check (software updates: WinGet asks Microsoft's catalog)
    [switch]$Sensors      # read HWiNFO's shared sensors twice and print them
)
$ErrorActionPreference = 'Continue'
$root = Split-Path $PSScriptRoot
. ([scriptblock]::Create([IO.File]::ReadAllText((Join-Path $root 'modules\SysDash.Checks.ps1'))))

# The same ids, order and limits as the backend (modules\SystemDash.Host.psm1).
$ids = 'system', 'cpu', 'memory', 'storage', 'gpu', 'network', 'battery', 'updates', 'startup', 'services', 'stability', 'events', 'devices', 'drivers', 'apps'
$limits = @{
    uptimeDays = 14; biosYears = 4; memPct = 90; diskCritPct = 5; diskWarnPct = 15; driverYears = 3; wifiPct = 40
    batteryWearPct = 30; updateDays = 45; startupCount = 15; stabilityDays = 30; crashDays = 7; wheaRepeat = 3
    eventDays = 7; eventMax = 300; eventRepeat = 20
}
if ($Online) { $ids += 'software' }
$limits.wingetTimeoutSec = 180; $limits.kevDays = 120; $limits.kevMaxAgeHours = 20; $limits.patchGraceDays = 7
$limits.cacheDir = $env:TEMP; $limits.userAgent = 'SystemDash-Test'
if ($Only) { $ids = @($ids | Where-Object { $Only -contains $_ }) }

$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if ($isAdmin) { Write-Host 'Note: running as admin. SystemDash itself runs as a normal user, so "Needs admin" items may show here but not in the dash.' -ForegroundColor Yellow }

$all = [ordered]@{}
$total = [Diagnostics.Stopwatch]::StartNew()
foreach ($id in $ids) {
    $fn = 'Get-SdCheck' + $id.Substring(0, 1).ToUpper() + $id.Substring(1)
    if ($id -eq 'cpu') { $fn = 'Get-SdCheckCpu' } elseif ($id -eq 'gpu') { $fn = 'Get-SdCheckGpu' }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    try {
        $r = & $fn -Limits $limits
        $sw.Stop()
        $json = ConvertTo-Json -InputObject $r -Depth 8 -Compress
        $all[$id] = $r
        Write-Host ('{0,-10} {1,6} ms {2,8:N0} bytes  {3} issue(s), {4} unavailable' -f $id, $sw.ElapsedMilliseconds, $json.Length, @($r.issues).Count, @($r.unavailable).Count) -ForegroundColor Cyan
        foreach ($f in $r.facts) { Write-Host ('    {0}: {1}' -f $f.l, $(if ($f.p) { '[identifier]' } else { $f.v })) }
        foreach ($i in $r.issues) { Write-Host ('    [{0}] {1}' -f $i.sev, $i.text) -ForegroundColor $(switch ($i.sev) { 'critical' { 'Red' } 'warning' { 'Yellow' } default { 'Gray' } }) }
        foreach ($u in $r.unavailable) { Write-Host ('    (skipped) {0}: {1}' -f $u.what, $u.why) -ForegroundColor DarkGray }
        if ($Detail) {
            foreach ($s in $r.sections) {
                Write-Host ('  -- {0} ({1})' -f $s.title, $s.kind)
                if ($s.kind -eq 'kv') { foreach ($row in $s.rows) { Write-Host ('     {0}: {1}' -f $row.l, $(if ($row.p) { '[identifier]' } else { $row.v })) } }
                else { Write-Host ('     {0} rows' -f @($s.rows).Count) }
            }
        }
    } catch {
        $sw.Stop()
        Write-Host ('{0,-10} FAILED after {1} ms: {2}' -f $id, $sw.ElapsedMilliseconds, $_.Exception.Message) -ForegroundColor Red
        Write-Host ('    at {0}' -f $_.InvocationInfo.PositionMessage)
    }
}
Write-Host ('All checks: {0:N1} s' -f $total.Elapsed.TotalSeconds) -ForegroundColor Green

if ($Live) {
    Write-Host 'Live counters, 5 readings 2 s apart:' -ForegroundColor Cyan
    for ($i = 0; $i -lt 5; $i++) {
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $s = Get-SdLiveSample -WithGpu $true
        Write-Host ('  {0} ms  CPU {1}%  perf {2}%  mem {3:N1}/{4:N1} GB  disk R {5:N0} W {6:N0} B/s  net rx {7:N0} tx {8:N0} B/s  GPU {9}%' -f $sw.ElapsedMilliseconds, $s.cpu, $s.perfPct, ($s.memUsed / 1GB), ($s.memTotal / 1GB), $s.diskR, $s.diskW, $s.netRx, $s.netTx, $s.gpu)
        Start-Sleep -Seconds 2
    }
}
if ($Sensors) {
    Write-Host 'HWiNFO sensors:' -ForegroundColor Cyan
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $h = Get-SdHwinfo -WithNames $true
    Write-Host ('  source: {0}  count: {1}  {2} ms  {3}' -f $(if ($h.source) { $h.source } else { 'none' }), $h.count, $sw.ElapsedMilliseconds, $h.error)
    for ($i = 0; $i -lt [Math]::Min(40, @($h.names).Count); $i++) { $n = $h.names[$i]; Write-Host ('  [{0}] {1} | {2} = {3} {4}' -f $n.kind, $n.dev, $n.label, $h.v[$i], $n.unit) }
    $sw.Restart(); $h2 = Get-SdHwinfo -WithNames $false
    Write-Host ('  second reading without names: {0} ms' -f $sw.ElapsedMilliseconds)
}
if ($OutFile) {
    ConvertTo-Json -InputObject $all -Depth 8 | Set-Content -Path $OutFile -Encoding UTF8
    Write-Host "Saved to $OutFile (it holds identifying details: check it before sharing)." -ForegroundColor Yellow
}
