<#
.SYNOPSIS
    SystemDash backend for DashLauncher contract version 1: a read-only diagnostics report of this PC.
.DESCRIPTION
    Windows PowerShell 5.1. No admin rights, nothing changed on the machine, nothing fetched from the internet except
    the update check (GitHub, when the person asks or "check on start" is on).

      - The page asks for results by key ("check:cpu", "check:stability"). Keys are checked against the fixed list in
        $script:Checks; the page never names a command, class or path.
      - A worker runspace runs one check at a time (modules\SysDash.Checks.ps1), saves the result in the cache folder
        and queues it for the page. "Run diagnostics" (the sync) queues every check and reports progress to the page's
        strip and the launcher's rail. Re-checking one page queues only its checks.
      - A second, small runspace reads live counters (CPU, memory, disk, network, GPU) at a gentle interval, only while
        the tab is visible, the open page shows them, the setting is on and traffic is not paused (DASH-CONTRACT,
        fetching rule 2 for tool dashes).
      - Automatic re-runs of the full diagnostics are opt-in, behind a warning, only while the tab is visible.
      - The pause switch and the launcher's kill switch stop all of it: the run, the queue, the live counters and the
        automatic re-run, until the person resumes inside the dash.
      - Issues found (critical + warning) are the launcher's Badge. Live is always 0 (a tool dash).
      - Settings live in %APPDATA%\SystemDash; cache, reports and the WebView2 profile in %LOCALAPPDATA%\SystemDash.
        Reports hold identifying data, so they never go near the dash's own folder, the repo or a release zip.
#>

$script:Ctx = $null
$script:Root = Split-Path $PSScriptRoot
$script:Mutex = $null
$script:Version = '0.0.0'
$script:CacheDir = ''
$script:ReportDir = ''
$script:WebViewDataDir = ''
$script:SettingsFile = ''
$script:Settings = $null
$script:Visible = $false
$script:PageLive = $false
$script:PageSensors = $false
$script:SensorAlerts = @{ critical = 0; warning = 0 }
$script:NextAuto = [datetime]::MaxValue
$script:SyncKeys = $null
$script:SyncTotal = 1
$script:LastSyncPct = -1
$script:RunStarted = $null
$script:Shared = $null
$script:Queue = $null
$script:Out = $null
$script:Worker = $null
$script:WorkerHandle = $null
$script:Sampler = $null
$script:SamplerHandle = $null

# The checks, in run order. Id -> function in SysDash.Checks.ps1, title, where the data comes from (traffic panel).
$script:Checks = [ordered]@{
    system    = @{ Fn = 'Get-SdCheckSystem';    Title = 'Windows';            Source = 'CIM/WMI' }
    cpu       = @{ Fn = 'Get-SdCheckCpu';       Title = 'CPU';                Source = 'CIM/WMI' }
    memory    = @{ Fn = 'Get-SdCheckMemory';    Title = 'Memory';             Source = 'CIM/WMI' }
    storage   = @{ Fn = 'Get-SdCheckStorage';   Title = 'Storage';            Source = 'CIM/WMI' }
    gpu       = @{ Fn = 'Get-SdCheckGpu';       Title = 'Graphics';           Source = 'CIM/WMI' }
    network   = @{ Fn = 'Get-SdCheckNetwork';   Title = 'Network';            Source = 'CIM/WMI' }
    battery   = @{ Fn = 'Get-SdCheckBattery';   Title = 'Battery';            Source = 'CIM/WMI' }
    updates   = @{ Fn = 'Get-SdCheckUpdates';   Title = 'Windows Update';     Source = 'Windows Update' }
    startup   = @{ Fn = 'Get-SdCheckStartup';   Title = 'Startup apps';       Source = 'Registry' }
    services  = @{ Fn = 'Get-SdCheckServices';  Title = 'Services';           Source = 'CIM/WMI' }
    stability = @{ Fn = 'Get-SdCheckStability'; Title = 'Stability';          Source = 'Event log' }
    events    = @{ Fn = 'Get-SdCheckEvents';    Title = 'Recent errors';      Source = 'Event log' }
    devices   = @{ Fn = 'Get-SdCheckDevices';   Title = 'Devices';            Source = 'CIM/WMI' }
    drivers   = @{ Fn = 'Get-SdCheckDrivers';   Title = 'Drivers';            Source = 'CIM/WMI' }
    apps      = @{ Fn = 'Get-SdCheckApps';      Title = 'Installed apps';     Source = 'Registry' }
    # Online: only when the person presses Check for updates (never part of Run diagnostics or the automatic re-run)
    software  = @{ Fn = 'Get-SdCheckSoftware';  Title = 'Software updates';   Source = 'WinGet + CISA KEV (online)'; Online = $true }
}

# Issue thresholds, in one place.
$script:Limits = @{
    uptimeDays = 14; biosYears = 4; memPct = 90; diskCritPct = 5; diskWarnPct = 15; driverYears = 3; wifiPct = 40
    batteryWearPct = 30; updateDays = 45; startupCount = 15; stabilityDays = 30; crashDays = 7; wheaRepeat = 3
    eventDays = 7; eventMax = 300; eventRepeat = 20; wingetTimeoutSec = 180; kevDays = 120; kevMaxAgeHours = 20; patchGraceDays = 7; cacheDir = ''; userAgent = 'SystemDash'
}

# Remediation (not AI): the playbook library and the engine that applies approved plans, verifies and rolls back.
# Loaded whatever the Analyst's state, so changes it made can always be checked and undone.
$script:PlaybooksLoaded = $false
if (Test-Path -LiteralPath (Join-Path $PSScriptRoot 'SysDash.Playbooks.ps1')) { . (Join-Path $PSScriptRoot 'SysDash.Playbooks.ps1'); $script:PlaybooksLoaded = $true }
$script:Tasks = New-Object System.Collections.ArrayList

# Analyst (the opt-in AI agent) lives in its own files and loads only when they exist and the kill switch file is
# absent. Without them, SystemDash is the plain dashboard of v0.4.0: nothing below depends on the Analyst.
$script:AnalystLoaded = $false
$script:AnalystDisabledFile = Join-Path (Join-Path $env:LOCALAPPDATA 'SystemDash') 'analyst.disabled'
if ((Test-Path -LiteralPath (Join-Path $PSScriptRoot 'SysDash.Analyst.ps1')) -and -not (Test-Path -LiteralPath $script:AnalystDisabledFile)) {
    . (Join-Path $PSScriptRoot 'SysDash.Analyst.ps1')
    $script:AnalystLoaded = $true
}

function New-DefaultSettings {
    # sensorLayout: the Sensors page's widget and limits per HWiNFO sensor ("<device>|<label>" -> { w; warn; crit })
    return [ordered]@{ theme = 'system'; updateCheck = $true; liveOn = $true; liveSeconds = 2; autoRun = $false; autoAck = $false; autoRunMinutes = 60; sensorLayout = $null
        analystOn = $false; analystAck = $false; analystReview = $false; analystModel = 'claude-sonnet-5-5' }
}

# ---------------------------------------------------------------- page messages
function Send-Page {
    param([string]$Json)
    try { if ($script:Ctx -and $script:Ctx.Post) { & $script:Ctx.Post $Json } } catch { }
}
function Reply { param($Id, [string]$DataJson = 'null') Send-Page ('{{"id":{0},"ok":true,"data":{1}}}' -f [int]$Id, $DataJson) }
function ReplyError { param($Id, [string]$Message) Send-Page ('{{"id":{0},"ok":false,"error":{1}}}' -f [int]$Id, (ConvertTo-Json -InputObject $Message -Compress)) }
function ConvertTo-PageJson { param($Object) return (ConvertTo-Json -InputObject $Object -Depth 6 -Compress) }

# ---------------------------------------------------------------- settings
function Read-Settings {
    $s = New-DefaultSettings
    try {
        if (Test-Path $script:SettingsFile) {
            $j = [IO.File]::ReadAllText($script:SettingsFile) | ConvertFrom-Json
            foreach ($k in @($s.Keys)) { if ($null -ne $j.$k) { $s[$k] = $j.$k } }
        }
    } catch { }
    $s.updateCheck = [bool]$s.updateCheck; $s.liveOn = [bool]$s.liveOn; $s.autoRun = [bool]$s.autoRun; $s.autoAck = [bool]$s.autoAck
    $s.liveSeconds = Limit-Number $s.liveSeconds 1 10 2
    $s.autoRunMinutes = Limit-Number $s.autoRunMinutes 15 1440 60
    if (@('system', 'light', 'dark') -notcontains [string]$s.theme) { $s.theme = 'system' }
    $s.analystOn = [bool]$s.analystOn; $s.analystAck = [bool]$s.analystAck; $s.analystReview = [bool]$s.analystReview
    if ([string]$s.analystModel -notmatch '^claude-[a-z0-9][a-z0-9.\-]{2,60}$') { $s.analystModel = 'claude-sonnet-5-5' }
    return $s
}
function Save-Settings {
    try { [IO.File]::WriteAllText($script:SettingsFile, (ConvertTo-Json -InputObject $script:Settings -Compress -Depth 6)) } catch { }
}
function Limit-Number { param($Value, [int]$Min, [int]$Max, [int]$Default) $n = $Default; try { $n = [int]$Value } catch { }; return [Math]::Max($Min, [Math]::Min($Max, $n)) }

# ---------------------------------------------------------------- data keys
function Resolve-DataKey {
    <# check:<id> -> request spec, or $null if the key is not one of ours. #>
    param([string]$Key)
    if ([string]$Key -cmatch '^check:([a-z]{2,12})$' -and $script:Checks.Contains($Matches[1])) {
        $id = $Matches[1]
        return @{ Key = "check:$id"; Id = $id; Fn = $script:Checks[$id].Fn; Source = $script:Checks[$id].Source; File = "check-$id.json" }
    }
    return $null
}
function Get-CacheAge {
    param([string]$File)
    $p = Join-Path $script:CacheDir $File
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    return ((Get-Date) - (Get-Item -LiteralPath $p).LastWriteTime).TotalSeconds
}
function New-DataEvent {
    param($Spec, [bool]$FromCache)
    $p = Join-Path $script:CacheDir $Spec.File
    $at = (Get-Item -LiteralPath $p).LastWriteTimeUtc.ToString('o')
    return ('{{"event":"data","data":{{"key":{0},"ok":true,"cached":{1},"at":"{2}","body":' -f (ConvertTo-Json $Spec.Key), $FromCache.ToString().ToLower(), $at) + [IO.File]::ReadAllText($p) + '}}'
}
function Request-Data {
    <# Saved result unless forced (a check only runs again when the person asks). Returns 'cached', 'queued' or 'busy'. #>
    param($Spec, [bool]$Force)
    if (-not $Force -and $null -ne (Get-CacheAge $Spec.File)) {
        try { $script:Out.Enqueue((New-DataEvent $Spec $true)); return 'cached' } catch { }
    }
    if ($script:Shared.Pending.ContainsKey($Spec.Key)) { return 'busy' }
    $script:Shared.Pending[$Spec.Key] = $true
    $item = @{} + $Spec
    $item.Gen = $script:Shared.Gen
    $script:Queue.Add($item)
    return 'queued'
}

# ---------------------------------------------------------------- worker runspace: one check at a time
$script:WorkerScript = {
    param($Shared, $Queue, $Out, $CacheDir, $ChecksCode, $Limits)
    $utf8 = New-Object Text.UTF8Encoding($false)
    . ([scriptblock]::Create($ChecksCode))
    function Save-Issues {
        $sum = @{}
        foreach ($k in @($Shared.Issues.Keys)) { $sum[$k] = $Shared.Issues[$k] }
        try { [IO.File]::WriteAllText((Join-Path $CacheDir 'issues.json'), (ConvertTo-Json -InputObject $sum -Compress -Depth 4), $utf8) } catch { }
    }
    while (-not $Shared.Quit) {
        $item = $null
        if (-not $Queue.TryTake([ref]$item, 500)) { continue }
        try {
            if ($Shared.Halted -or $item.Gen -ne $Shared.Gen -or $Shared.Skip.ContainsKey($item.Key)) { continue }
            $Shared.Current = $item.Id
            $Shared.Requests++
            $src = $item.Source
            if (-not $Shared.ByHost.ContainsKey($src)) { $Shared.ByHost[$src] = @{ requests = 0; bytes = [long]0; errors = 0 } }
            if (-not $Shared.ByKind.ContainsKey($item.Id)) { $Shared.ByKind[$item.Id] = @{ requests = 0; bytes = [long]0 } }
            $hs = $Shared.ByHost[$src]; $hs.requests++; $Shared.ByKind[$item.Id].requests++
            $t0 = Get-Date
            $res = & $item.Fn -Limits $Limits
            $ms = [int]((Get-Date) - $t0).TotalMilliseconds
            $res.ms = $ms
            $res.at = [datetime]::UtcNow.ToString('o')
            $text = ConvertTo-Json -InputObject $res -Depth 8 -Compress
            $len = $utf8.GetByteCount($text)
            $Shared.Bytes += $len; $hs.bytes += $len; $Shared.ByKind[$item.Id].bytes += $len
            [void]$Shared.Last.Insert(0, @{ at = $t0.ToString('o'); key = $item.Key; host = $src; bytes = $len; ms = $ms; ok = $true })
            while ($Shared.Last.Count -gt 40) { $Shared.Last.RemoveAt(40) }
            if ($Shared.Halted -or $item.Gen -ne $Shared.Gen) { continue }
            [IO.File]::WriteAllText((Join-Path $CacheDir $item.File), $text, $utf8)
            $n = @{ critical = 0; warning = 0; info = 0 }
            foreach ($i in @($res.issues)) { if ($n.ContainsKey([string]$i.sev)) { $n[[string]$i.sev]++ } }
            $Shared.Issues[$item.Id] = $n
            Save-Issues
            $head = '{{"event":"data","data":{{"key":"{0}","ok":true,"cached":false,"at":"{1}","body":' -f $item.Key, [datetime]::UtcNow.ToString('o')
            $Out.Enqueue($head + $text + '}}')
            $Shared.LastError = $null
        } catch {
            if ($item.Gen -eq $Shared.Gen -and -not $Shared.Halted) {
                $Shared.Errors++
                try { if ($Shared.ByHost.ContainsKey($item.Source)) { $Shared.ByHost[$item.Source].errors++ }; [void]$Shared.Last.Insert(0, @{ at = (Get-Date).ToString('o'); key = $item.Key; host = $item.Source; bytes = 0; ms = 0; ok = $false }) } catch { }
                $msg = $_.Exception.Message
                $Shared.LastError = ('{0}: {1}' -f $item.Id, $msg)
                $Out.Enqueue('{"event":"data","data":{"key":' + (ConvertTo-Json $item.Key) + ',"ok":false,"error":' + (ConvertTo-Json -InputObject ([string]$msg) -Compress) + '}}')
            }
        } finally {
            $Shared.Current = $null
            if ($item) { $Shared.Pending.Remove($item.Key) }
        }
    }
}

# ---------------------------------------------------------------- sampler runspace: live counters
$script:SamplerScript = {
    # Light live values, one reading per interval, only while LiveOn (tab visible, page wants them, setting on, not
    # paused): Windows' counters for the live pages (WantCounters) and HWiNFO's sensors for the Sensors page (WantSensors).
    param($Shared, $Out, $ChecksCode)
    . ([scriptblock]::Create($ChecksCode))
    $tick = 0
    while (-not $Shared.Quit) {
        if ($Shared.LiveOn -and -not $Shared.Halted) {
            $t0 = Get-Date
            try {
                if ($Shared.WantCounters) {
                    $s = Get-SdLiveSample -WithGpu (($tick % 2) -eq 0)
                    if ($Shared.LiveOn -and -not $Shared.Halted) {
                        $Shared.Samples++
                        $Out.Enqueue('{"event":"live","data":' + (ConvertTo-Json -InputObject $s -Compress -Depth 4) + '}')
                    }
                }
                if ($Shared.WantSensors) {
                    $h = Get-SdHwinfo -WithNames ((($tick % 15) -eq 0) -or -not $Shared.SensorNamesSent)
                    if ($Shared.LiveOn -and -not $Shared.Halted) {
                        $Shared.Samples++
                        if ($h.names) { $Shared.SensorNamesSent = $true }
                        $Out.Enqueue('{"event":"sensors","data":' + (ConvertTo-Json -InputObject $h -Compress -Depth 5) + '}')
                    }
                }
                $tick++
            } catch { }
            $wait = [Math]::Max(200, [int]$Shared.LiveMs - [int]((Get-Date) - $t0).TotalMilliseconds)
        } else { $wait = 300; $Shared.SensorNamesSent = $false }
        $until = (Get-Date).AddMilliseconds($wait)
        while (-not $Shared.Quit -and (Get-Date) -lt $until -and ($Shared.LiveOn -and -not $Shared.Halted)) { Start-Sleep -Milliseconds 100 }
        if (-not ($Shared.LiveOn -and -not $Shared.Halted)) { Start-Sleep -Milliseconds 300 }
    }
}

function Get-ChecksCode {
    return [IO.File]::ReadAllText((Join-Path $script:Root 'modules\SysDash.Checks.ps1'))
}
function Start-WorkerRunspace {
    if ($script:Worker) { return }
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    $ps.Runspace.Open()
    [void]$ps.AddScript($script:WorkerScript).AddArgument($script:Shared).AddArgument($script:Queue).AddArgument($script:Out).AddArgument($script:CacheDir).AddArgument((Get-ChecksCode)).AddArgument($script:Limits)
    $script:WorkerHandle = $ps.BeginInvoke()
    $script:Worker = $ps
}
function Start-SamplerRunspace {
    if ($script:Sampler) { return }
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    $ps.Runspace.Open()
    [void]$ps.AddScript($script:SamplerScript).AddArgument($script:Shared).AddArgument($script:Out).AddArgument((Get-ChecksCode))
    $script:SamplerHandle = $ps.BeginInvoke()
    $script:Sampler = $ps
}
function Update-Live {
    <# Live counters run only while: tab visible, the open page shows them, the setting is on, traffic not paused. #>
    if (-not $script:Shared) { return }
    $on = $script:Visible -and ($script:PageLive -or $script:PageSensors) -and $script:Settings.liveOn -and -not $script:Shared.Halted
    $script:Shared.WantCounters = [bool]$script:PageLive
    $script:Shared.WantSensors = [bool]$script:PageSensors
    $script:Shared.LiveMs = 1000 * [int]$script:Settings.liveSeconds
    $script:Shared.LiveOn = [bool]$on
    if ($on) { Start-SamplerRunspace }
}
function Clear-Queue {
    $x = $null
    while ($script:Queue.TryTake([ref]$x)) { }
    $script:Shared.Pending.Clear()
}
function Get-IssueTotals {
    $t = @{ critical = 0; warning = 0; info = 0 }
    foreach ($k in @($script:Shared.Issues.Keys)) { $v = $script:Shared.Issues[$k]; foreach ($s in @('critical', 'warning', 'info')) { try { $t[$s] += [int]$v.$s } catch { } } }
    # sensors past their limits, as the Sensors page last reported them (this session only)
    $t.critical += [int]$script:SensorAlerts.critical; $t.warning += [int]$script:SensorAlerts.warning
    return $t
}
function Get-RemPaths {
    $a = Join-Path (Join-Path $env:LOCALAPPDATA 'SystemDash') 'analyst'
    return @{ Dir = $a; KeyFile = (Join-Path $a 'key.dat'); SessionDir = (Join-Path $a 'sessions'); PlanDir = (Join-Path $a 'plans'); DraftDir = (Join-Path $a 'drafts')
        ApprovedDir = (Join-Path $a 'playbooks'); RecordDir = (Join-Path $a 'records'); Quarantine = (Join-Path $a 'quarantine')
        ApprovedIndex = (Join-Path (Join-Path $env:APPDATA 'SystemDash') 'approved-playbooks.json'); Root = $script:Root }
}

# ---------------------------------------------------------------- remediation tasks: one short runspace each
$script:TaskScript = {
    param($Shared, $Out, $CacheDir, $ChecksCode, $PbCode, $Limits, $Paths, $Body, $Arg, $CheckIds)
    . ([scriptblock]::Create($ChecksCode))
    . ([scriptblock]::Create($PbCode))
    $Ctx = @{ Shared = $Shared; Out = $Out; CacheDir = $CacheDir; Limits = $Limits; Paths = $Paths; CheckIds = $CheckIds }
    try { & ([scriptblock]::Create($Body)) }
    catch { $Out.Enqueue((ConvertTo-Json -InputObject @{ event = 'remediation'; data = @{ type = 'error'; text = [string]$_.Exception.Message } } -Compress -Depth 4)) }
}
function Start-RemTask {
    param([string]$Name, [string]$Body, $Arg)
    if (-not $script:PlaybooksLoaded) { throw 'Remediation is not part of this version.' }
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    $ps.Runspace.Open()
    $code = [IO.File]::ReadAllText((Join-Path $script:Root 'modules\SysDash.Playbooks.ps1'))
    $cve = Join-Path $script:Root 'modules\SysDash.Cve.ps1'
    if (Test-Path -LiteralPath $cve) { $code += "`n" + [IO.File]::ReadAllText($cve) }
    [void]$ps.AddScript($script:TaskScript).AddArgument($script:Shared).AddArgument($script:Out).AddArgument($script:CacheDir).AddArgument((Get-ChecksCode)).AddArgument($code).AddArgument($script:Limits).AddArgument((Get-RemPaths)).AddArgument($Body).AddArgument($Arg).AddArgument(@($script:Checks.Keys))
    [void]$script:Tasks.Add(@{ Name = $Name; Ps = $ps; H = $ps.BeginInvoke(); Started = Get-Date })
}
function Test-RemBusy { return [bool](@($script:Tasks | Where-Object { $_.Name -ne 'verify' }).Count) }
function Update-RemTasks {
    foreach ($t in @($script:Tasks)) {
        if ($t.H.IsCompleted) { try { [void]$t.Ps.EndInvoke($t.H) } catch { }; try { $t.Ps.Runspace.Dispose(); $t.Ps.Dispose() } catch { }; $script:Tasks.Remove($t) }
    }
}
function Read-RemDir {
    param([string]$Dir, [int]$Max = 30)
    if (-not (Test-Path -LiteralPath $Dir)) { return @() }
    $list = New-Object System.Collections.ArrayList
    foreach ($f in @(Get-ChildItem -LiteralPath $Dir -Filter '*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First $Max)) {
        try { [void]$list.Add(([IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json)) } catch { }
    }
    return $list.ToArray()
}
function Start-DueVerifications {
    <# Remediations whose watch window has passed get checked once more (local only, after a diagnostics run). #>
    if (-not $script:PlaybooksLoaded -or $script:Shared.Halted -or @($script:Tasks).Count) { return }
    $now = Get-Date
    foreach ($r in @(Read-RemDir (Get-RemPaths).RecordDir 30)) {
        if ([string]$r.status -eq 'remediated' -and $r.watchUntil -and $now -ge [datetime]$r.watchUntil) { Start-RemTask 'verify' 'Invoke-SdVerify $Ctx $Arg' @{ recordId = [string]$r.id }; return }
    }
}
function Invoke-RemCommand {
    <# remediation.* and playbook.*: approve and run plans, verify, roll back, review the library. Not AI. #>
    param($Id, [string]$Cmd, $A)
    $paths = Get-RemPaths
    switch ($Cmd) {
        'remediation.list' {
            Update-RemTasks
            $pbs = @()
            if ($script:PlaybooksLoaded) { $pbs = @(Get-SdPlaybooks $paths -All | ForEach-Object { @{ id = $_.id; title = $_.title; description = $_.description; risk = $_.risk; undo = $_.undo; checks = @($_.checks); params = $_.params; steps = @($_.steps); source = $_.source; ok = $_.ok } }) }
            Reply $Id (ConvertTo-Json -InputObject @{ plans = @(Read-RemDir $paths.PlanDir 40); records = @(Read-RemDir $paths.RecordDir 40); drafts = @(Read-RemDir $paths.DraftDir 20); playbooks = $pbs; busy = (Test-RemBusy); available = $script:PlaybooksLoaded } -Depth 10 -Compress)
            return $true
        }
        'remediation.apply' {
            if (-not $A.confirmed) { ReplyError $Id 'Confirm the plan first.'; return $true }
            if ($script:Shared.Halted) { ReplyError $Id 'SystemDash is paused. Resume first.'; return $true }
            Update-RemTasks
            if (Test-RemBusy) { ReplyError $Id 'Another remediation is running. Wait for it to finish.'; return $true }
            $pp = Join-Path $paths.PlanDir ([string]$A.planId + '.json')
            if ([string]$A.planId -notmatch '^p[0-9a-f]{10}$' -or -not (Test-Path -LiteralPath $pp)) { ReplyError $Id 'Plan not found.'; return $true }
            $plan = Read-SdJsonFile $pp
            if ([string]$plan.status -ne 'pending' -and [string]$plan.status -ne 'failed') { ReplyError $Id ('This plan is already ' + $plan.status + '.'); return $true }
            $h = Copy-SdOrdered $plan; $h.status = 'approved'; $h.approved = (Get-Date).ToString('o')
            Write-SdJsonFile $pp $h
            Start-RemTask 'apply' 'Invoke-SdRemediation $Ctx $Arg' @{ planId = [string]$A.planId }
            [void]$script:Shared.Last.Insert(0, @{ at = (Get-Date).ToString('o'); key = 'Remediate: ' + [string]$plan.playbookTitle; host = 'this PC'; bytes = 0; ms = 0; ok = $true })
            Reply $Id (ConvertTo-Json @{ started = $true } -Compress); return $true
        }
        'remediation.dismiss' {
            $pp = Join-Path $paths.PlanDir ([string]$A.planId + '.json')
            if ([string]$A.planId -notmatch '^p[0-9a-f]{10}$' -or -not (Test-Path -LiteralPath $pp)) { ReplyError $Id 'Plan not found.'; return $true }
            $h = Copy-SdOrdered (Read-SdJsonFile $pp); if ([string]$h.status -eq 'pending') { $h.status = 'dismissed'; Write-SdJsonFile $pp $h }
            Reply $Id (ConvertTo-Json -InputObject $h -Depth 8 -Compress); return $true
        }
        'remediation.verify' {
            if ([string]$A.recordId -notmatch '^r\d{14}[0-9a-f]{4}$') { ReplyError $Id 'Record not found.'; return $true }
            if ($script:Shared.Halted) { ReplyError $Id 'SystemDash is paused. Resume first.'; return $true }
            Start-RemTask 'verify' 'Invoke-SdVerify $Ctx $Arg' @{ recordId = [string]$A.recordId }
            Reply $Id 'true'; return $true
        }
        'remediation.rollback' {
            if (-not $A.confirmed) { ReplyError $Id 'Confirm the rollback first.'; return $true }
            if ([string]$A.recordId -notmatch '^r\d{14}[0-9a-f]{4}$') { ReplyError $Id 'Record not found.'; return $true }
            Update-RemTasks
            if (Test-RemBusy) { ReplyError $Id 'A remediation is running. Wait for it to finish.'; return $true }
            Start-RemTask 'rollback' 'Invoke-SdRollback $Ctx $Arg | Out-Null' @{ recordId = [string]$A.recordId; by = 'you' }
            Reply $Id 'true'; return $true
        }
        'remediation.rollbackAll' {
            if (-not $A.confirmed) { ReplyError $Id 'Confirm first.'; return $true }
            Update-RemTasks
            if (Test-RemBusy) { ReplyError $Id 'A remediation is running. Wait for it to finish.'; return $true }
            Start-RemTask 'rollback' 'Invoke-SdRollbackAll $Ctx $Arg' @{}
            Reply $Id 'true'; return $true
        }
        'cve.verify' {
            # Verify exposure: one NVD request (cached 24 h), only when the person presses the button. Not AI.
            if ($script:Shared.Halted) { ReplyError $Id 'SystemDash is paused. Resume first.'; return $true }
            if (-not (Test-Path -LiteralPath (Join-Path $script:Root 'modules\SysDash.Cve.ps1'))) { ReplyError $Id 'CVE verification is not part of this version.'; return $true }
            if ([string]$A.cve -notmatch '^CVE-\d{4}-\d{4,7}$') { ReplyError $Id 'That is not a CVE id.'; return $true }
            Start-RemTask 'verify' 'Invoke-SdCveTask $Ctx $Arg' @{ cve = [string]$A.cve; product = [string]$A.product; version = [string]$A.version }
            Reply $Id 'true'; return $true
        }
        'cve.list' {
            $f = Join-Path $script:CacheDir 'cve-verdicts.json'
            Reply $Id $(if (Test-Path -LiteralPath $f) { [IO.File]::ReadAllText($f) } else { '{}' }); return $true
        }
        'playbook.get' {
            $pid_ = [string]$A.id
            $d = $null
            if ($pid_ -match '^[a-z0-9][a-z0-9-]{2,40}$') {
                $dp = Join-Path $paths.DraftDir ($pid_ + '.json')
                if ([string]$A.draft -and (Test-Path -LiteralPath $dp)) { $d = Read-SdJsonFile $dp }
                else { $d = @(Get-SdPlaybooks $paths -All) | Where-Object { $_.id -eq $pid_ } | Select-Object -First 1 }
            }
            if (-not $d) { ReplyError $Id 'Playbook not found.'; return $true }
            Reply $Id (ConvertTo-Json -InputObject $d -Depth 8 -Compress); return $true
        }
        'playbook.approve' {
            if (-not $A.confirmed) { ReplyError $Id 'Confirm that you reviewed the scripts first.'; return $true }
            $pid_ = [string]$A.id
            $dp = Join-Path $paths.DraftDir ($pid_ + '.json')
            if ($pid_ -notmatch '^[a-z0-9][a-z0-9-]{2,40}$' -or -not (Test-Path -LiteralPath $dp)) { ReplyError $Id 'Draft not found.'; return $true }
            $d = Copy-SdOrdered (Read-SdJsonFile $dp)
            $lint = Test-SdDraft $d
            if (@($lint.blocked).Count) { ReplyError $Id ('This draft cannot be approved: ' + (@($lint.blocked) -join '; ')); return $true }
            $d.Remove('lint'); $d.approved = (Get-Date).ToString('o')
            Write-SdJsonFile (Join-Path $paths.ApprovedDir ($pid_ + '.json')) $d
            $idx = Get-SdApprovedIndex $paths; $idx[$pid_] = Get-SdPlaybookHash $d
            Write-SdJsonFile $paths.ApprovedIndex $idx
            Remove-Item -LiteralPath $dp -Force
            Reply $Id 'true'; return $true
        }
        'playbook.reject' {
            $pid_ = [string]$A.id
            $dp = Join-Path $paths.DraftDir ($pid_ + '.json')
            if ($pid_ -match '^[a-z0-9][a-z0-9-]{2,40}$' -and (Test-Path -LiteralPath $dp)) { Remove-Item -LiteralPath $dp -Force }
            Reply $Id 'true'; return $true
        }
        'playbook.remove' {
            $pid_ = [string]$A.id
            $ap = Join-Path $paths.ApprovedDir ($pid_ + '.json')
            if ($pid_ -match '^[a-z0-9][a-z0-9-]{2,40}$' -and (Test-Path -LiteralPath $ap)) {
                Remove-Item -LiteralPath $ap -Force
                $idx = Get-SdApprovedIndex $paths; $idx.Remove($pid_); Write-SdJsonFile $paths.ApprovedIndex $idx
            }
            Reply $Id 'true'; return $true
        }
    }
    return $false
}

function Get-AnalystState {
    <# What the page needs to know about the Analyst: loaded, or not (and whether the kill switch is on). #>
    if ($script:AnalystLoaded) { return (Get-AnalystSnapshot) }
    return @{ loaded = $false; disabled = (Test-Path -LiteralPath $script:AnalystDisabledFile); killed = $false }
}
function Get-Snapshot {
    return @{
        mode = [string]$script:Ctx.Mode; version = $script:Version; theme = [string]$script:Ctx.Theme
        # Glass (DashLauncher 0.16+ carries it in the context): standalone and older launchers have none, so off
        glass = [bool]($script:Ctx.PSObject.Properties['Glass'] -and $script:Ctx.Glass); frost = $(if ($script:Ctx.PSObject.Properties['Frost']) { [double]$script:Ctx.Frost } else { 0.6 })
        launcherVersion = [string]$script:Ctx.LauncherVersion
        halted = [bool]$script:Shared.Halted; error = $script:Shared.LastError
        settings = $script:Settings
        issues = (Get-IssueTotals)
        running = [bool]$script:SyncKeys
        traffic = @{ requests = [int]$script:Shared.Requests; bytes = [long]$script:Shared.Bytes; errors = [int]$script:Shared.Errors }
    }
}
function Reset-AutoTimer {
    if ($script:Settings.autoRun -and $script:Visible -and -not $script:Shared.Halted) {
        $script:NextAuto = (Get-Date).AddMinutes($script:Settings.autoRunMinutes)
    } else { $script:NextAuto = [datetime]::MaxValue }
}
function Start-Run {
    <# Queues checks (all, or the ids given) and tracks them as one run with progress. $false if one is running. #>
    param([string[]]$Ids)
    if ($script:SyncKeys -or $script:Shared.Halted) { return $false }
    Start-WorkerRunspace
    $script:Shared.Skip.Clear()
    # Run diagnostics (no ids) is local only: online checks run only when asked for by id (Check for updates).
    $list = if ($Ids -and $Ids.Count) { $Ids } else { @($script:Checks.Keys | Where-Object { -not $script:Checks[$_].Online }) }
    $keys = @()
    foreach ($id in $list) { $spec = Resolve-DataKey "check:$id"; if ($spec -and (Request-Data $spec $true) -ne 'cached') { $keys += $spec.Key } }
    if (-not $keys.Count) { return $false }
    $script:SyncKeys = $keys
    $script:SyncTotal = [Math]::Max(1, $keys.Count)
    $script:LastSyncPct = -1
    $script:RunStarted = Get-Date
    return $true
}

# ---------------------------------------------------------------- updater (child process, same as NBADash and NHLDash)
$script:UpdDir = ''
$script:UpdProc = $null
$script:UpdAction = ''
$script:LastUpdJson = ''
$script:UpdateAvailable = $null
$script:UpdateNote = $null
$script:UpdOut = ''

function Get-ChildProgress {
    # Reads a child's console output: the last ##PROGRESS marker.
    param([string]$Path)
    $r = @{ pct = 0; text = '' }
    try {
        $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite')
        $sr = New-Object IO.StreamReader($fs)
        while (($l = $sr.ReadLine()) -ne $null) {
            if ($l.Trim() -match '^##PROGRESS (\d+)\|(.*)$') { $r.pct = [int]$Matches[1]; $r.text = $Matches[2] }
        }
        $sr.Close(); $fs.Close()
    } catch { }
    return $r
}
function Read-UpdateJson {
    param([string]$Name)
    $p = Join-Path $script:UpdDir $Name
    if (Test-Path $p) { try { return ([IO.File]::ReadAllText($p) | ConvertFrom-Json) } catch { } }
    return $null
}
function Start-Updater {
    <# Update checks talk to GitHub only, so the pause switch leaves them alone. #>
    param([string]$Action)
    if ($script:UpdProc -and -not $script:UpdProc.HasExited) { return $false }
    $cur = if ($env:SYSTEMDASH_FAKE_VERSION) { $env:SYSTEMDASH_FAKE_VERSION } else { $script:Version }     # test hook: pretend to be older
    Remove-Item (Join-Path $script:UpdDir 'update-result.json') -Force -ErrorAction SilentlyContinue
    $argsList = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f (Join-Path $script:Root 'Update-SystemDash.ps1')),
                  '-Action', $Action, '-CurrentVersion', $cur, '-WorkDir', ('"{0}"' -f $script:UpdDir))
    if ($env:SYSTEMDASH_UPDATE_API) { $argsList += '-ApiBase'; $argsList += $env:SYSTEMDASH_UPDATE_API }   # test hook
    $exe = if ($env:SYSTEMDASH_PS) { $env:SYSTEMDASH_PS } else { 'powershell.exe' }                         # test hook
    $script:UpdAction = $Action
    $sp = @{ FilePath = $exe; ArgumentList = $argsList; PassThru = $true; RedirectStandardOutput = $script:UpdOut }
    if ($IsWindows -ne $false) { $sp.WindowStyle = 'Hidden' }       # $IsWindows is $null in Windows PowerShell 5.1
    $script:UpdProc = Start-Process @sp
    $script:LastUpdJson = ''
    $script:Out.Enqueue((ConvertTo-PageJson @{ event = 'update'; data = @{ running = $true; action = $Action; pct = 0; text = 'Starting...' } }))
    return $true
}
function Get-UpdateEvents {
    $list = @()
    if (-not $script:UpdProc) { return $list }
    if ($script:UpdProc.HasExited) {
        $res = Read-UpdateJson 'update-result.json'
        if (-not $res) { $res = [pscustomobject]@{ status = 'error'; error = 'The update check ended without an answer.' } }
        $script:UpdProc = $null
        if ([string]$res.status -eq 'available' -or [string]$res.status -eq 'staged') { $script:UpdateAvailable = [string]$res.latest }
        elseif ([string]$res.status -eq 'current') { $script:UpdateAvailable = $null }
        $list += (ConvertTo-Json -InputObject @{ event = 'update'; data = @{ running = $false; action = $script:UpdAction; result = $res } } -Depth 6 -Compress)
    } else {
        $prog = Get-ChildProgress $script:UpdOut
        $json = ConvertTo-PageJson @{ event = 'update'; data = @{ running = $true; action = $script:UpdAction; pct = $prog.pct; text = $prog.text } }
        if ($json -ne $script:LastUpdJson) { $script:LastUpdJson = $json; $list += $json }
    }
    return $list
}

# ---------------------------------------------------------------- app repair / uninstall (asked for, each time)
function Get-AppActionPlan {
    <# Reads an uninstall entry and works out the command for Repair or Uninstall. The key must be one of Windows'
       three uninstall lists; the page only names it. Never the "quiet" uninstall string: the app's own uninstaller
       always shows its own window. Returns @{ name; exe; args; display } or @{ error }. #>
    param([string]$Key, [string]$Action)
    if (@('repair', 'uninstall') -notcontains $Action) { return @{ error = 'unknown action' } }
    if ($Key -notmatch '^(HKLM:\\SOFTWARE\\Microsoft|HKLM:\\SOFTWARE\\WOW6432Node\\Microsoft|HKCU:\\Software\\Microsoft)\\Windows\\CurrentVersion\\Uninstall\\[^\\]+$') { return @{ error = 'That is not an installed app.' } }
    $p = $null
    try { $p = Get-ItemProperty -LiteralPath $Key -ErrorAction Stop } catch { return @{ error = 'That app is no longer installed.' } }
    $name = [string]$p.DisplayName
    $guid = Split-Path $Key -Leaf
    if ($Action -eq 'repair') {
        if ($p.NoRepair -eq 1) { return @{ error = "$name cannot be repaired." } }
        if ($p.WindowsInstaller -eq 1 -and $guid -match '^\{[0-9A-Fa-f\-]{36}\}$') {
            $exe = Join-Path $env:SystemRoot 'System32\msiexec.exe'; $argText = "/fa $guid"
            return @{ name = $name; exe = $exe; args = $argText; display = "msiexec.exe $argText" }
        }
        $cmd = [string]$p.ModifyPath
        if (-not $cmd) { return @{ error = "$name has no repair option." } }
    } else {
        if ($p.NoRemove -eq 1) { return @{ error = "$name cannot be uninstalled from here." } }
        $cmd = [string]$p.UninstallString
        if (-not $cmd) { return @{ error = "$name has no uninstaller." } }
    }
    $cmd = $cmd.Trim()
    if ($cmd.StartsWith('"')) { $end = $cmd.IndexOf('"', 1); $exe = $cmd.Substring(1, $end - 1); $argText = $cmd.Substring($end + 1).Trim() }
    elseif ($cmd -match '^(.+?\.exe)(\s+(.*))?$') { $exe = $Matches[1]; $argText = [string]$Matches[3] }
    else { $exe = $cmd; $argText = '' }
    if ($exe -match '^msiexec(\.exe)?$') { $exe = Join-Path $env:SystemRoot 'System32\msiexec.exe' }
    if (-not (Test-Path -LiteralPath $exe)) { return @{ error = "The program it names was not found: $exe" } }
    return @{ name = $name; exe = $exe; args = $argText; display = $cmd }
}

# ---------------------------------------------------------------- reports (export)
function Get-ReportPath {
    param([string]$Format)
    if (-not (Test-Path $script:ReportDir)) { New-Item -ItemType Directory -Path $script:ReportDir -Force | Out-Null }
    return (Join-Path $script:ReportDir ('SystemDash-report-{0}.{1}' -f (Get-Date).ToString('yyyyMMdd-HHmmss'), $Format))
}

# ---------------------------------------------------------------- contract functions
function Initialize-Dash {
    <# Takes the host lock, loads settings, makes folders, reads the saved issue counts. Runs no check. #>
    param([Parameter(Mandatory)]$Context)
    if ($script:Ctx) { return @{ Ok = $true; Reason = ''; CacheDir = $script:CacheDir; WebViewDataDir = $script:WebViewDataDir } }
    $created = $false
    try { $m = New-Object System.Threading.Mutex($true, 'Local\DashHost-sysdash', [ref]$created) } catch { $m = $null }
    if (-not $m -or -not $created) {
        if ($m) { $m.Dispose() }
        return @{ Ok = $false; Reason = 'locked'; CacheDir = ''; WebViewDataDir = '' }
    }
    $script:Mutex = $m
    $script:Ctx = $Context
    if ($Context.Root) { $script:Root = [string]$Context.Root }
    try { $script:Version = ([IO.File]::ReadAllText((Join-Path $script:Root 'VERSION'))).Trim() } catch { }
    $local = Join-Path $env:LOCALAPPDATA 'SystemDash'
    $roam = Join-Path $env:APPDATA 'SystemDash'
    $script:CacheDir = Join-Path $local 'cache'
    $script:ReportDir = Join-Path $local 'reports'
    $script:WebViewDataDir = Join-Path $local 'webview2'
    foreach ($d in @($script:CacheDir, $script:WebViewDataDir, $roam)) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    $script:SettingsFile = Join-Path $roam 'settings.json'
    $script:UpdDir = Join-Path $local 'update'
    if (-not (Test-Path $script:UpdDir)) { New-Item -ItemType Directory -Path $script:UpdDir -Force | Out-Null }
    $script:UpdOut = Join-Path $script:UpdDir 'update.out'
    # After an update the helper leaves a "pending" note: report the result once; the page load confirms it worked.
    $script:UpdateNote = $null
    $pend = Read-UpdateJson 'update-pending.json'
    if ($pend -and [string]$pend.to -eq $script:Version) { $script:UpdateNote = @{ ok = $true; from = [string]$pend.from; to = [string]$pend.to } }
    $failed = Read-UpdateJson 'update-failed.json'
    if ($failed) {
        $script:UpdateNote = @{ ok = $false; from = [string]$failed.from; to = [string]$failed.to; reason = [string]$failed.reason }
        Remove-Item (Join-Path $script:UpdDir 'update-failed.json') -Force -ErrorAction SilentlyContinue
        Remove-Item (Join-Path $script:UpdDir 'update-pending.json') -Force -ErrorAction SilentlyContinue
    }
    $script:Settings = Read-Settings
    $script:Limits.cacheDir = $script:CacheDir
    $script:Limits.userAgent = 'SystemDash/' + $script:Version
    $script:Shared = [hashtable]::Synchronized(@{
        Quit = $false; Halted = $false; Gen = 0; Requests = 0; Bytes = [long]0; Errors = 0; Samples = 0; LastError = $null; Current = $null
        LiveOn = $false; LiveMs = 2000; WantCounters = $false; WantSensors = $false; SensorNamesSent = $false
        Pending = [hashtable]::Synchronized(@{}); Skip = [hashtable]::Synchronized(@{}); ByHost = [hashtable]::Synchronized(@{}); ByKind = [hashtable]::Synchronized(@{})
        Issues = [hashtable]::Synchronized(@{})
        Last = [System.Collections.ArrayList]::Synchronized((New-Object System.Collections.ArrayList)); Started = Get-Date
    })
    # the badge from the last run, so the launcher shows it before anything runs again (one small file)
    try {
        $p = Join-Path $script:CacheDir 'issues.json'
        if (Test-Path $p) {
            $j = [IO.File]::ReadAllText($p) | ConvertFrom-Json
            foreach ($pr in $j.PSObject.Properties) { if ($script:Checks.Contains($pr.Name)) { $script:Shared.Issues[$pr.Name] = @{ critical = [int]$pr.Value.critical; warning = [int]$pr.Value.warning; info = [int]$pr.Value.info } } }
        }
    } catch { }
    $script:Queue = New-Object 'System.Collections.Concurrent.BlockingCollection[object]'
    $script:Out = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
    if ($script:AnalystLoaded) { Initialize-AnalystHost }
    $script:Visible = $false
    $script:PageLive = $false
    $script:SyncKeys = $null
    return @{ Ok = $true; Reason = ''; CacheDir = $script:CacheDir; WebViewDataDir = $script:WebViewDataDir }
}

function Start-DashWorker {
    <# Visible: live counters may run again (if the page shows them) and the opt-in automatic re-run resumes. #>
    if (-not $script:Shared) { return }
    $script:Visible = $true
    if ($script:Shared.Halted) { return }
    Start-WorkerRunspace
    Update-Live
    Reset-AutoTimer
}

function Suspend-DashWorker {
    <# Hidden: live counters stop and nothing runs on a timer. A run the person started finishes. #>
    if (-not $script:Shared) { return }
    $script:Visible = $false
    $script:NextAuto = [datetime]::MaxValue
    Update-Live
}

function Invoke-DashCommand {
    param([Parameter(Mandatory)]$Message)
    $id = $Message.id
    $a = $Message.args
    try {
        switch ([string]$Message.cmd) {
            'init' {
                $snap = Get-Snapshot
                $snap.updateNote = $script:UpdateNote
                $snap.checks = @($script:Checks.Keys | ForEach-Object { @{ id = $_; title = $script:Checks[$_].Title; source = $script:Checks[$_].Source; online = [bool]$script:Checks[$_].Online; saved = ($null -ne (Get-CacheAge "check-$_.json")) } })
                $snap.limits = $script:Limits
                $snap.analyst = Get-AnalystState
                Reply $id (ConvertTo-PageJson $snap)
                if ($script:UpdateNote -and $script:UpdateNote.ok) {
                    # the page loaded: tell the update helper the new version works
                    try { [IO.File]::WriteAllText((Join-Path $script:UpdDir 'update-ok.json'), '{"ok":true}') } catch { }
                    Remove-Item (Join-Path $script:UpdDir 'update-pending.json') -Force -ErrorAction SilentlyContinue
                }
                $script:UpdateNote = $null
            }
            'update.check' { Reply $id ((Start-Updater 'Check').ToString().ToLower()) }
            'update.stage' { Reply $id ((Start-Updater 'Stage').ToString().ToLower()) }
            'update.cancel' {
                try { if ($script:UpdProc -and -not $script:UpdProc.HasExited) { $script:UpdProc.Kill() } } catch { }
                Reply $id 'true'
            }
            'update.apply' {
                $st = Read-UpdateJson 'staged.json'
                $stage = Join-Path $script:UpdDir 'stage'
                if (-not $st -or -not (Test-Path (Join-Path $stage 'Start-SystemDash.ps1'))) { ReplyError $id 'There is no downloaded update to install. Download it again.'; return }
                # run the helper from a copy so replacing the app files cannot touch the running helper
                $runDir = Join-Path $script:UpdDir 'run'
                if (-not (Test-Path $runDir)) { New-Item -ItemType Directory -Path $runDir -Force | Out-Null }
                $helper = Join-Path $runDir 'Apply-Update.ps1'
                Copy-Item (Join-Path $script:Root 'Apply-Update.ps1') $helper -Force
                # Context.Relaunch is passed through exactly as given (it may include arguments, e.g. -Open sysdash)
                $relaunch = if ($script:Ctx.Relaunch) { [string]$script:Ctx.Relaunch } else { '"' + (Join-Path $script:Root 'Start-SystemDash.bat') + '"' }
                $relaunchB64 = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($relaunch))
                $hostPid = if ($script:Ctx.HostPid) { [int]$script:Ctx.HostPid } else { $PID }
                $h = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', ('"{0}"' -f $helper), '-AppDir', ('"{0}"' -f $script:Root), '-StageDir', ('"{0}"' -f $stage),
                       '-WorkDir', ('"{0}"' -f $script:UpdDir), '-ParentPid', [string]$hostPid, '-RelaunchB64', $relaunchB64,
                       '-OldVersion', $script:Version, '-NewVersion', [string]$st.version)
                Start-Process -FilePath 'powershell.exe' -ArgumentList $h -WindowStyle Hidden | Out-Null
                Reply $id 'true'
                if ($script:Ctx.Close) { & $script:Ctx.Close }
            }
            'data.get' {
                # {key, force}: a saved result, or (force) run that check again. cacheOnly never runs anything.
                $spec = Resolve-DataKey ([string]$a.key)
                if (-not $spec) { ReplyError $id 'unknown data key'; return }
                $saved = $null -ne (Get-CacheAge $spec.File)
                if ($script:Shared.Halted -or [bool]$a.cacheOnly -or -not [bool]$a.force) {
                    if ($saved) { $script:Out.Enqueue((New-DataEvent $spec $true)); Reply $id '"cached"' }
                    elseif ($script:Shared.Halted -and -not [bool]$a.cacheOnly) { ReplyError $id 'Diagnostics are paused.' }
                    else { Reply $id '"missing"' }
                    return
                }
                Start-WorkerRunspace
                Reply $id (ConvertTo-Json (Request-Data $spec $true))
            }
            'live.want' {
                # the open page shows live counters (overview, CPU, memory, storage, network, graphics)
                $script:PageLive = [bool]$a.on
                $script:PageSensors = [bool]$a.sensors       # the Sensors page is open: read HWiNFO too
                if ($script:PageSensors) { $script:Shared.SensorNamesSent = $false }
                Update-Live
                Reply $id 'true'
            }
            'settings.set' {
                $s = $script:Settings
                switch ([string]$a.key) {
                    'autoRun' {
                        $on = [bool]$a.value
                        if ($on -and -not [bool]$a.ack -and -not $s.autoAck) { ReplyError $id 'Automatic re-runs need the warning acknowledged.'; return }
                        $s.autoRun = $on; if ($on) { $s.autoAck = $true }
                    }
                    'autoRunMinutes' { $s.autoRunMinutes = Limit-Number $a.value 15 1440 60 }
                    'liveOn' { $s.liveOn = [bool]$a.value }
                    'liveSeconds' { $s.liveSeconds = Limit-Number $a.value 1 10 2 }
                    'updateCheck' { $s.updateCheck = [bool]$a.value }
                    'theme' { if (@('system', 'light', 'dark') -contains [string]$a.value) { $s.theme = [string]$a.value } }
                    'sensorLayout' {
                        # { "<device>|<label>": { w, warn, crit } }, checked: known widgets, numbers or nothing, at most 600
                        $kinds = @('dial', 'ring', 'graph', 'bar', 'number', 'coremap', 'alert', 'hidden')
                        $clean = [ordered]@{}
                        foreach ($pr in @($a.value.PSObject.Properties | Select-Object -First 600)) {
                            $v = $pr.Value; $w = [string]$v.w
                            if ($pr.Name.Length -gt 300 -or $kinds -notcontains $w) { continue }
                            $e = [ordered]@{ w = $w }
                            foreach ($n in @('warn', 'crit')) { if ($null -ne $v.$n -and [string]$v.$n -ne '') { try { $e[$n] = [double]$v.$n } catch { } } }
                            $clean[$pr.Name] = $e
                        }
                        $s.sensorLayout = $clean
                    }
                    default { ReplyError $id 'unknown setting'; return }
                }
                Save-Settings
                Update-Live
                Reset-AutoTimer
                Reply $id (ConvertTo-PageJson (Get-Snapshot))
            }
            'sync.run' {
                # Run diagnostics: every check, or {ids} (a page's own checks). Person-started only.
                if ($script:Shared.Halted) { ReplyError $id 'Diagnostics are paused. Resume first.'; return }
                if ($script:SyncKeys) { Reply $id (ConvertTo-Json @{ started = $false; busy = $true } -Compress); return }
                $ids = @()
                foreach ($x in @($a.ids)) { if ($x -and $script:Checks.Contains([string]$x)) { $ids += [string]$x } }
                $ok = Start-Run $ids
                Reply $id (ConvertTo-Json @{ started = [bool]$ok; checks = [int]$script:SyncTotal } -Compress)
            }
            'sync.cancel' {
                if ($script:SyncKeys) { foreach ($k in $script:SyncKeys) { $script:Shared.Skip[$k] = $true } }
                Reply $id 'true'
            }
            'traffic.get' {
                $s = $script:Shared
                $hosts = @{}
                foreach ($h in @($s.ByHost.Keys)) { $hosts[$h] = $s.ByHost[$h] }
                $kinds = @{}
                foreach ($k in @($s.ByKind.Keys)) { $kinds[$k] = $s.ByKind[$k] }
                $list = @($s.Last.ToArray())
                $lastText = $(if ($list.Count) { '{0} ({1})' -f $list[0].key, ([datetime]$list[0].at).ToString('T') } else { '' })
                $obj = @{ uptimeSec = [int]((Get-Date) - $s.Started).TotalSeconds; requests = [int]$s.Requests; bytes = [long]$s.Bytes; wireBytes = [long]$s.Bytes; errors = [int]$s.Errors
                          samples = [int]$s.Samples; liveOn = [bool]$s.LiveOn; byKind = $kinds; byHost = $hosts; last = $lastText; lastList = $list }
                Reply $id (ConvertTo-Json -InputObject $obj -Depth 5 -Compress)
            }
            'cache.clear' {
                # forget every saved result (the dash's own cache folder only)
                Get-ChildItem -LiteralPath $script:CacheDir -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^(check-[a-z]+|issues)\.json$' } | Remove-Item -Force -ErrorAction SilentlyContinue
                $script:Shared.Issues.Clear()
                Reply $id 'true'
            }
            'report.save' {
                # {format: html|json, content}: the page builds the report (identifiers already hidden unless the
                # person ticked "include identifiers"); this only writes it, with a name chosen here.
                $fmt = [string]$a.format
                if (@('html', 'json') -notcontains $fmt) { ReplyError $id 'unknown report format'; return }
                $text = [string]$a.content
                if (-not $text -or $text.Length -gt 20MB) { ReplyError $id 'The report is empty or too big.'; return }
                $path = Get-ReportPath $fmt
                [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($false)))
                Reply $id (ConvertTo-Json @{ path = $path; name = [IO.Path]::GetFileName($path); folder = $script:ReportDir } -Compress)
            }
            'report.folder' {
                # Show in folder: opens Explorer on the reports folder, with the file selected when given.
                if (-not (Test-Path $script:ReportDir)) { New-Item -ItemType Directory -Path $script:ReportDir -Force | Out-Null }
                $name = [IO.Path]::GetFileName([string]$a.name)
                $file = if ($name -and $name -match '^SystemDash-report-\d{8}-\d{6}\.(html|json)$') { Join-Path $script:ReportDir $name } else { '' }
                if ($file -and (Test-Path -LiteralPath $file)) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('/select,"{0}"' -f $file) | Out-Null }
                else { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $script:ReportDir) | Out-Null }
                Reply $id 'true'
            }
            'open.url' {
                # Opens a vulnerability's page in the default browser. Only CISA and NVD addresses are allowed.
                $u = [string]$a.url
                if ($u -notmatch '^https://(www\.cisa\.gov|nvd\.nist\.gov)/[A-Za-z0-9/_\-\.\?=&%]*$') { ReplyError $id 'That address is not allowed.'; return }
                Start-Process -FilePath $u | Out-Null
                Reply $id 'true'
            }
            'open.windows' {
                # Opens a Windows page; changes nothing. Installed apps (Settings) or Services.
                switch ([string]$a.page) {
                    'apps' { Start-Process -FilePath 'ms-settings:appsfeatures' | Out-Null }
                    'services' { Start-Process -FilePath 'services.msc' | Out-Null }
                    default { ReplyError $id 'unknown page'; return }
                }
                Reply $id 'true'
            }
            'app.plan' {
                # {key, action}: what Repair or Uninstall would run, read fresh from the registry, for the confirm dialog
                $plan = Get-AppActionPlan ([string]$a.key) ([string]$a.action)
                if ($plan.error) { ReplyError $id $plan.error; return }
                Reply $id (ConvertTo-Json @{ name = $plan.name; command = $plan.display } -Compress)
            }
            'app.run' {
                # {key, action, confirmed}: the ONE thing in SystemDash that changes the PC. Only after the person
                # confirmed this exact app and command in the page's dialog; never while paused; never elevated by us
                # (an uninstaller that needs admin shows Windows' own prompt). Logged in the traffic panel.
                if ($script:Shared.Halted) { ReplyError $id 'SystemDash is paused. Resume first.'; return }
                if (-not [bool]$a.confirmed) { ReplyError $id 'Not confirmed.'; return }
                $plan = Get-AppActionPlan ([string]$a.key) ([string]$a.action)
                if ($plan.error) { ReplyError $id $plan.error; return }
                $sp = @{ FilePath = $plan.exe }
                if ($plan.args) { $sp.ArgumentList = $plan.args }
                Start-Process @sp | Out-Null
                $hs = 'App actions (you started)'
                if (-not $script:Shared.ByHost.ContainsKey($hs)) { $script:Shared.ByHost[$hs] = @{ requests = 0; bytes = [long]0; errors = 0 } }
                $script:Shared.ByHost[$hs].requests++
                [void]$script:Shared.Last.Insert(0, @{ at = (Get-Date).ToString('o'); key = ('{0}: {1}' -f [string]$a.action, $plan.name); host = $hs; bytes = 0; ms = 0; ok = $true })
                Reply $id (ConvertTo-Json @{ started = $true; name = $plan.name } -Compress)
            }
            'sensors.alerts' {
                # {critical, warning}: sensors past their limits right now, from the Sensors page, for the launcher badge
                $script:SensorAlerts = @{ critical = [Math]::Max(0, [Math]::Min(99, [int]$a.critical)); warning = [Math]::Max(0, [Math]::Min(99, [int]$a.warning)) }
                Reply $id 'true'
            }
            'traffic.stop' {
                Stop-DashTraffic
                Reply $id (ConvertTo-PageJson (Get-Snapshot))
            }
            'traffic.resume' {
                $script:Shared.Halted = $false
                $script:Shared.LastError = $null
                if ($script:Visible) { Start-WorkerRunspace }
                Update-Live
                Reset-AutoTimer
                Send-Page '{"event":"traffic","data":{"stopped":false}}'
                Reply $id (ConvertTo-PageJson (Get-Snapshot))
            }
            default {
                $c = [string]$Message.cmd
                if ($c -like 'remediation.*' -or $c -like 'playbook.*' -or $c -like 'cve.*') {
                    if (-not $script:PlaybooksLoaded) { ReplyError $id 'Remediation is not part of this version.' }
                    elseif (-not (Invoke-RemCommand $id $c $a)) { ReplyError $id ('unknown command: ' + $c) }
                } elseif ($c -like 'analyst.*') {
                    if ($script:AnalystLoaded) { if (-not (Invoke-AnalystCommand $id $c $a)) { ReplyError $id ('unknown command: ' + $c) } }
                    elseif ($c -eq 'analyst.status') { Reply $id (ConvertTo-PageJson (Get-AnalystState)) }
                    elseif ($c -eq 'analyst.reenable') {
                        # the kill switch file is removed; the AI code loads the next time SystemDash starts
                        Remove-Item -LiteralPath $script:AnalystDisabledFile -Force -ErrorAction SilentlyContinue
                        Reply $id (ConvertTo-Json @{ loaded = $false; disabled = $false; killed = $false; restart = $true } -Compress)
                    }
                    else { ReplyError $id 'Analyst is not loaded (disabled, or not part of this version).' }
                } else { ReplyError $id ('unknown command: ' + $c) }
            }
        }
    } catch { ReplyError $id $_.Exception.Message }
}

function Receive-DashEvents {
    <# Every 250 ms: the opt-in automatic re-run, run progress, and up to 25 worker and sampler messages. #>
    if (-not $script:Shared) { return @() }
    $now = Get-Date
    if ($now -ge $script:NextAuto) {
        if ($script:Visible -and $script:Settings.autoRun -and -not $script:Shared.Halted -and -not $script:SyncKeys) {
            if (Start-Run @()) { $script:Out.Enqueue('{"event":"sync","data":{"running":true,"pct":0,"text":"Automatic run","auto":true}}') }
        }
        Reset-AutoTimer
    }
    $out = New-Object System.Collections.Generic.List[string]
    foreach ($u in @(Get-UpdateEvents)) { if ($u) { $out.Add($u) } }
    if ($script:Tasks.Count) { Update-RemTasks }
    if ($script:SyncKeys) {
        $left = @($script:SyncKeys | Where-Object { $script:Shared.Pending.ContainsKey($_) }).Count
        $done = $script:SyncTotal - $left
        $pct = [int](100 * $done / $script:SyncTotal)
        if ($left -eq 0) {
            $script:SyncKeys = $null
            $t = Get-IssueTotals
            $secs = [int]((Get-Date) - $script:RunStarted).TotalSeconds
            $sum = '{0} checks in {1} s - {2} critical, {3} warnings' -f $script:SyncTotal, $secs, $t.critical, $t.warning
            $out.Add((ConvertTo-PageJson @{ event = 'sync'; data = @{ running = $false; pct = 100; exitCode = 0; summary = $sum; lastRun = (Get-Date).ToString('o'); issues = $t } }))
            if ($script:AnalystLoaded) { Invoke-AnalystAfterRun }
            Start-DueVerifications
        } else {
            $cur = [string]$script:Shared.Current
            $label = if ($cur -and $script:Checks.Contains($cur)) { $script:Checks[$cur].Title } else { 'Waiting' }
            $key = '{0}|{1}' -f $pct, $label
            if ($key -ne $script:LastSyncPct) { $script:LastSyncPct = $key; $out.Add((ConvertTo-PageJson @{ event = 'sync'; data = @{ running = $true; pct = $pct; text = ('Checking {0} ({1} of {2})' -f $label, ([Math]::Min($done + 1, $script:SyncTotal)), $script:SyncTotal) } })) }
        }
    }
    $msg = $null
    while ($out.Count -lt 25 -and $script:Out.TryDequeue([ref]$msg)) { $out.Add($msg) }
    return $out.ToArray()       # unrolled: the caller gets one JSON string per item (wrap in @() for 0 or 1)
}

function Get-DashStatus {
    <# Every 2 seconds: from memory only. Live is always 0 (a tool dash); issues found go in Badge. #>
    $s = $script:Shared
    if (-not $s) { return @{ Live = 0; Syncing = $false; SyncPct = $null; UpdateAvailable = $null; Error = $null; Traffic = @{ Requests = 0; Bytes = 0; Errors = 0 } } }
    $syncing = $false
    $syncPct = $null
    if ($script:SyncKeys) {
        $left = @($script:SyncKeys | Where-Object { $s.Pending.ContainsKey($_) }).Count
        if ($left -gt 0) { $syncing = $true; $syncPct = [int](100 * ($script:SyncTotal - $left) / $script:SyncTotal) }
    }
    $t = Get-IssueTotals
    $n = [int]$t.critical + [int]$t.warning
    return @{
        Live            = 0
        Syncing         = $syncing
        SyncPct         = $syncPct
        UpdateAvailable = $script:UpdateAvailable
        Error           = $(if ($s.Halted) { $null } else { $s.LastError })
        Traffic         = @{ Requests = [int]$s.Requests; Bytes = [long]$s.Bytes; Errors = [int]$s.Errors }
        Badge           = @{ Count = $n; Label = $(if ($n -eq 1) { 'issue' } else { 'issues' }) }
    }
}

function Stop-DashTraffic {
    <# Kill switch and pause: drop queued checks, ignore the one in flight, stop live counters and the automatic
       re-run. Settings are not changed; only the person resumes, from inside the dash. #>
    if (-not $script:Shared) { return }
    $script:Shared.Halted = $true
    $script:Shared.LiveOn = $false
    $script:Shared.Gen++
    Clear-Queue
    if ($script:SyncKeys) { $script:Out.Enqueue('{"event":"sync","data":{"running":false,"pct":0,"cancelled":true}}') }
    $script:SyncKeys = $null
    $script:NextAuto = [datetime]::MaxValue
    if ($script:AnalystLoaded) { Stop-AnalystWork }
    Send-Page '{"event":"traffic","data":{"stopped":true}}'
}

function Stop-Dash {
    <# Closing: stop both runspaces and release the host lock within 2 seconds. #>
    try { if ($script:AnalystLoaded) { Close-Analyst } } catch { }
    # a remediation in progress is short and finishes on its own; never cut a change in half
    foreach ($t in @($script:Tasks)) { try { if ($t.H.AsyncWaitHandle.WaitOne(300)) { $t.Ps.Runspace.Dispose(); $t.Ps.Dispose() } } catch { } }
    $script:Tasks.Clear()
    try {
        if ($script:Shared) { $script:Shared.Quit = $true; $script:Shared.LiveOn = $false; $script:Shared.Gen++ }
        foreach ($pair in @(@($script:Worker, $script:WorkerHandle), @($script:Sampler, $script:SamplerHandle))) {
            $ps = $pair[0]; $hd = $pair[1]
            if ($ps) {
                # A long check (drivers, event logs) may still be running: ask it to stop without waiting for it,
                # so closing stays within 2 seconds. It sees Quit and ends on its own.
                if ($hd.AsyncWaitHandle.WaitOne(600)) { try { $ps.Runspace.Dispose(); $ps.Dispose() } catch { } }
                else { try { [void]$ps.BeginStop($null, $null) } catch { } }
            }
        }
    } catch { }
    $script:Worker = $null; $script:WorkerHandle = $null; $script:Sampler = $null; $script:SamplerHandle = $null
    try { if ($script:Mutex) { $script:Mutex.ReleaseMutex(); $script:Mutex.Dispose() } } catch { }
    $script:Mutex = $null
    $script:Ctx = $null
    $script:Shared = $null
}

function Invoke-DashSync {
    <# Optional (master sync, off in the launcher for now): a quick run of the light checks only. #>
    param([ValidateSet('quick')][string]$Scope = 'quick')
    if (-not $script:Shared -or $script:Shared.Halted) { return $false }
    return (Start-Run @('system', 'storage', 'stability', 'devices'))
}
