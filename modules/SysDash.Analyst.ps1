<#
.SYNOPSIS
    SystemDash Analyst: the host side of the AI agent (commands, settings, its runspace). Dot-sourced into
    SystemDash.Host.psm1 when the module loads, and only when this file exists and the kill switch file
    %LOCALAPPDATA%\SystemDash\analyst.disabled does not. Without it SystemDash is the plain v0.4.0 dashboard.
.DESCRIPTION
    - Off by default. Turning it on needs the warning acknowledged (it is the only part of SystemDash, and the only
      dash, that sends data about the PC off the PC: redacted, to the Anthropic API, with the person's own key).
    - The key is kept with DPAPI (this Windows user on this PC only) in %LOCALAPPDATA%\SystemDash\analyst\key.dat.
      It is never sent to the page, written to a report or a log, or put in the repo.
    - Every request and its size shows in the traffic panel (host api.anthropic.com).
    - The pause switch and DashLauncher's kill switch stop it mid-task (the HTTP request is aborted).
    - It only reads and proposes. Changes happen in SysDash.Playbooks.ps1, after the person approves a plan.
#>

$script:AnalystKilled = $false
$script:AnalystDir = ''
$script:AnalystKeyFile = ''
$script:AnalystSessionDir = ''
$script:AnalystA = $null
$script:AnalystQueue = $null
$script:AnalystRs = $null
$script:AnalystHandle = $null
$script:AnalystModels = @('claude-sonnet-5-5', 'claude-opus-5-5', 'claude-haiku-5-5')

function Initialize-AnalystHost {
    $script:AnalystDir = Join-Path (Join-Path $env:LOCALAPPDATA 'SystemDash') 'analyst'
    foreach ($d in @($script:AnalystDir, (Join-Path $script:AnalystDir 'sessions'), (Join-Path $script:AnalystDir 'plans'))) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }
    $script:AnalystKeyFile = Join-Path $script:AnalystDir 'key.dat'
    $script:AnalystSessionDir = Join-Path $script:AnalystDir 'sessions'
    $script:AnalystA = [hashtable]::Synchronized(@{ Busy = $false; Cancel = $false; Req = $null; Sid = '' })
    $script:AnalystQueue = New-Object 'System.Collections.Concurrent.BlockingCollection[object]'
}

function Get-AnalystPaths { return (Get-RemPaths) }

function Get-AnalystKeyHint {
    if (-not (Test-Path -LiteralPath $script:AnalystKeyFile)) { return '' }
    try { $h = [IO.File]::ReadAllText((Join-Path $script:AnalystDir 'key.hint')).Trim(); if ($h) { return $h } } catch { }
    return 'saved'
}

function Get-AnalystSnapshot {
    $s = $script:Settings
    return @{ loaded = $true; disabled = $false; killed = [bool]$script:AnalystKilled
        on = [bool]$s.analystOn; ack = [bool]$s.analystAck; review = [bool]$s.analystReview; model = [string]$s.analystModel; models = $script:AnalystModels
        hasKey = (Test-Path -LiteralPath $script:AnalystKeyFile); keyHint = (Get-AnalystKeyHint)
        busy = [bool]$script:AnalystA.Busy; sid = [string]$script:AnalystA.Sid }
}

# ---------------------------------------------------------------- runspace
$script:AnalystScript = {
    param($Shared, $A, $AQueue, $Out, $CacheDir, $ChecksCode, $AgentCode, $PlaybooksCode, $Limits, $Paths, $CheckIds)
    # PowerShell 5.1 can serialize some arrays as {"value":[...],"Count":n}; the API needs plain JSON arrays
    Remove-TypeData System.Array -ErrorAction SilentlyContinue
    . ([scriptblock]::Create($ChecksCode))
    . ([scriptblock]::Create($AgentCode))
    if ($PlaybooksCode) { . ([scriptblock]::Create($PlaybooksCode)) }
    $utf8 = New-Object Text.UTF8Encoding($false)
    $Ctx = @{ Shared = $Shared; A = $A; Out = $Out; CacheDir = $CacheDir; Limits = $Limits; CheckIds = $CheckIds; KeyFile = $Paths.KeyFile; SessionDir = $Paths.SessionDir; Paths = $Paths
        ListPlaybooks = { if (Get-Command Get-SdPlaybooks -ErrorAction SilentlyContinue) { Get-SdPlaybooks $Paths } else { @() } }
        SavePlan = { param($Plan) [IO.File]::WriteAllText((Join-Path $Paths.PlanDir ($Plan.id + '.json')), (ConvertTo-Json -InputObject $Plan -Depth 8 -Compress), $utf8)
            $Out.Enqueue('{"event":"remediation","data":{"type":"plan","plan":' + (ConvertTo-Json -InputObject $Plan -Depth 8 -Compress) + '}}') }
        SaveDraft = { param($Draft) if (Get-Command Save-SdDraft -ErrorAction SilentlyContinue) { Save-SdDraft $Paths $Draft $Out } else { 'Drafts are not supported in this version.' } }
        VerifyCve = $null }
    if (Get-Command Get-SdCveVerdict -ErrorAction SilentlyContinue) {
        $Ctx.VerifyCve = { param($c, $p, $v)
            $r = Get-SdCveVerdict $c $p $v $Limits $Shared
            try { Save-SdCveVerdict $r $Limits; $Out.Enqueue('{"event":"cve","data":' + (ConvertTo-Json -InputObject $r -Depth 6 -Compress) + '}') } catch { }
            $r }
    }
    while (-not $Shared.Quit) {
        $job = $null
        if (-not $AQueue.TryTake([ref]$job, 500)) { continue }
        if ($Shared.Halted) { continue }
        $A.Busy = $true; $A.Cancel = $false; $A.Sid = $job.sid
        try { Invoke-SdAgentSession $Ctx $job } catch { }
        finally { $A.Busy = $false; $A.Sid = ''; $A.Req = $null }
    }
}

function Get-AnalystCode {
    param([string]$Name)
    $p = Join-Path $script:Root "modules\$Name"
    if (Test-Path -LiteralPath $p) { return [IO.File]::ReadAllText($p) }
    return ''
}
function Start-AnalystRunspace {
    if ($script:AnalystRs) { return }
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    $ps.Runspace.Open()
    $code = (Get-AnalystCode 'SysDash.Playbooks.ps1') + "`n" + (Get-AnalystCode 'SysDash.Cve.ps1')
    [void]$ps.AddScript($script:AnalystScript).AddArgument($script:Shared).AddArgument($script:AnalystA).AddArgument($script:AnalystQueue).AddArgument($script:Out).AddArgument($script:CacheDir).AddArgument((Get-ChecksCode)).AddArgument((Get-AnalystCode 'SysDash.Analyst.Agent.ps1')).AddArgument($code).AddArgument($script:Limits).AddArgument((Get-AnalystPaths)).AddArgument(@($script:Checks.Keys))
    $script:AnalystHandle = $ps.BeginInvoke()
    $script:AnalystRs = $ps
}

function Stop-AnalystWork {
    <# Pause, kill switch, Disable Analyst: drop queued requests and abort the one in flight. #>
    if (-not $script:AnalystA) { return }
    $x = $null
    while ($script:AnalystQueue.TryTake([ref]$x)) { }
    $script:AnalystA.Cancel = $true
    try { if ($script:AnalystA.Req) { $script:AnalystA.Req.Abort() } } catch { }
}

function Close-Analyst {
    Stop-AnalystWork
    $ps = $script:AnalystRs; $hd = $script:AnalystHandle
    if ($ps) {
        if ($hd.AsyncWaitHandle.WaitOne(400)) { try { $ps.Runspace.Dispose(); $ps.Dispose() } catch { } }
        else { try { [void]$ps.BeginStop($null, $null) } catch { } }
    }
    $script:AnalystRs = $null; $script:AnalystHandle = $null
}

function Start-AnalystJob {
    param([string]$Kind, [string]$Question, [string]$Context)
    if ($script:AnalystKilled) { throw 'Analyst is disabled.' }
    if (-not $script:Settings.analystOn) { throw 'Analyst is off. Turn it on in Settings > Analyst.' }
    if (-not (Test-Path -LiteralPath $script:AnalystKeyFile)) { throw 'Add your Anthropic API key in Settings > Analyst first.' }
    if ($script:Shared.Halted) { throw 'SystemDash is paused. Resume first.' }
    if ($script:AnalystA.Busy -or $script:AnalystQueue.Count) { throw 'Analyst is already working on something. Wait for it, or press Stop.' }
    Start-AnalystRunspace
    $sid = 's' + (Get-Date).ToString('yyyyMMddHHmmss') + [guid]::NewGuid().ToString('n').Substring(0, 4)
    $script:AnalystA.Cancel = $false
    $script:AnalystQueue.Add(@{ sid = $sid; kind = $Kind; question = $Question; context = $Context; model = [string]$script:Settings.analystModel })
    return $sid
}

function Invoke-AnalystAfterRun {
    <# A diagnostics run finished: the opt-in automatic health review. #>
    if ($script:AnalystKilled -or -not $script:Settings.analystOn -or -not $script:Settings.analystReview -or $script:Shared.Halted) { return }
    if ($script:AnalystA.Busy -or -not (Test-Path -LiteralPath $script:AnalystKeyFile)) { return }
    try { [void](Start-AnalystJob 'review' 'Health review after diagnostics' '') } catch { }
}

function Read-AnalystSessions {
    param([int]$Max = 25)
    $list = New-Object System.Collections.ArrayList
    if (-not (Test-Path $script:AnalystSessionDir)) { return @() }
    foreach ($f in @(Get-ChildItem -LiteralPath $script:AnalystSessionDir -Filter '*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First $Max)) {
        try { [void]$list.Add(([IO.File]::ReadAllText($f.FullName) | ConvertFrom-Json)) } catch { }
    }
    return $list.ToArray()
}

function Invoke-AnalystCommand {
    <# analyst.* commands. $true when handled. #>
    param($Id, [string]$Cmd, $A)
    if ($script:AnalystKilled -and $Cmd -eq 'analyst.reenable') {
        Remove-Item -LiteralPath $script:AnalystDisabledFile -Force -ErrorAction SilentlyContinue
        $script:AnalystKilled = $false
        Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
    }
    if ($script:AnalystKilled -and $Cmd -ne 'analyst.status') { ReplyError $Id 'Analyst is disabled. Re-enable it in Settings > Analyst and restart SystemDash.'; return $true }
    switch ($Cmd) {
        'analyst.status' {
            if ($script:AnalystKilled) { Reply $Id (ConvertTo-PageJson @{ loaded = $false; disabled = $true; killed = $true }); return $true }
            Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
        }
        'analyst.sessions' { Reply $Id (ConvertTo-Json -InputObject @(Read-AnalystSessions 25) -Depth 10 -Compress); return $true }
        'analyst.enable' {
            if (-not $A.ack) { ReplyError $Id 'Read and accept the warning first.'; return $true }
            $script:Settings.analystOn = $true; $script:Settings.analystAck = $true; Save-Settings
            Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
        }
        'analyst.off' {
            Stop-AnalystWork
            $script:Settings.analystOn = $false; Save-Settings
            Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
        }
        'analyst.key.set' {
            $k = ([string]$A.key).Trim()
            if ($k -notmatch '^sk-ant-[A-Za-z0-9_\-]{20,}$') { ReplyError $Id 'That does not look like an Anthropic API key (it starts with sk-ant-).'; return $true }
            $enc = ConvertTo-SecureString $k -AsPlainText -Force | ConvertFrom-SecureString
            [IO.File]::WriteAllText($script:AnalystKeyFile, $enc)
            [IO.File]::WriteAllText((Join-Path $script:AnalystDir 'key.hint'), ('sk-ant-...' + $k.Substring($k.Length - 4)))
            $k = $null
            Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
        }
        'analyst.key.clear' {
            Stop-AnalystWork
            Remove-Item -LiteralPath $script:AnalystKeyFile -Force -ErrorAction SilentlyContinue
            Remove-Item -LiteralPath (Join-Path $script:AnalystDir 'key.hint') -Force -ErrorAction SilentlyContinue
            Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
        }
        'analyst.model' {
            $m = [string]$A.model
            if ($m -notmatch '^claude-[a-z0-9][a-z0-9.\-]{2,60}$') { ReplyError $Id 'Unknown model name.'; return $true }
            $script:Settings.analystModel = $m; Save-Settings
            Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
        }
        'analyst.review.auto' {
            if ($A.on -and -not $A.ack) { ReplyError $Id 'Read and accept the warning first.'; return $true }
            $script:Settings.analystReview = [bool]$A.on; Save-Settings
            Reply $Id (ConvertTo-PageJson (Get-AnalystSnapshot)); return $true
        }
        'analyst.ask' {
            $q = ([string]$A.question).Trim()
            if (-not $q) { ReplyError $Id 'Type a question first.'; return $true }
            if ($q.Length -gt 2000) { $q = $q.Substring(0, 2000) }
            $ctx = [string]$A.context; if ($ctx.Length -gt 2000) { $ctx = $ctx.Substring(0, 2000) }
            Reply $Id (ConvertTo-Json @{ sid = (Start-AnalystJob 'ask' $q $ctx) } -Compress); return $true
        }
        'analyst.review' { Reply $Id (ConvertTo-Json @{ sid = (Start-AnalystJob 'review' 'Health review' '') } -Compress); return $true }
        'analyst.cancel' { Stop-AnalystWork; Reply $Id 'true'; return $true }
        'analyst.kill' {
            # Kill switch, level 1: stop now, send nothing more, and do not load the AI code again until re-enabled.
            if (-not $A.confirmed) { ReplyError $Id 'Confirm first.'; return $true }
            Stop-AnalystWork
            $script:Settings.analystOn = $false; $script:Settings.analystReview = $false; Save-Settings
            try {
                $d = Split-Path $script:AnalystDisabledFile
                if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
                [IO.File]::WriteAllText($script:AnalystDisabledFile, ('Analyst disabled ' + (Get-Date).ToString('o') + '. Delete this file (or press Re-enable in Settings > Analyst) to allow it again.'))
            } catch { }
            $script:AnalystKilled = $true
            Close-Analyst
            [void]$script:Shared.Last.Insert(0, @{ at = (Get-Date).ToString('o'); key = 'Analyst disabled (kill switch)'; host = 'this PC'; bytes = 0; ms = 0; ok = $true })
            Reply $Id (ConvertTo-PageJson @{ loaded = $false; disabled = $true; killed = $true }); return $true
        }
    }
    return $false
}
