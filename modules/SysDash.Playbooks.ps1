<#
.SYNOPSIS
    SystemDash remediation: the playbook library, and the engine that applies a plan the person approved, proves it
    worked, and rolls it back. Not AI: this file never talks to the network. It is loaded into short task runspaces
    (and, for its read-only parts, the host), so records can be verified and rolled back even with the Analyst
    switched off by the kill switch.
.DESCRIPTION
    A playbook is three small PowerShell scripts (5.1, normal user, no admin):
      test      param($P, $Since, $Data) -> @{ present = [bool]; evidence = [string] }    is the problem there?
      apply     param($P, $Since, $Data) -> @{ changed = [string]; data = @{...} }       make the change
      rollback  param($P, $Since, $Data) -> @{ restored = [string] }                       undo it with apply's data
    Built-in playbooks are below. The Analyst can draft new ones; a draft runs only after the person reviews and
    approves it, and an approved playbook is pinned by a SHA-256 of its scripts (approved-playbooks.json in
    %APPDATA%\SystemDash): if a script changes afterwards, the playbook stops working until it is approved again.

    Records (%LOCALAPPDATA%\SystemDash\analyst\records\<id>.json) are the remediation record and the rollback log:
    the plan, the evidence before and after, the checks re-run, what changed, and the data needed to undo it.
    Statuses: remediated (problem gone right after), verified (still gone after the watch window), recurred,
    did-not-stick, not-needed, failed, rolled-back, rollback-failed.
#>

$script:SdWatchHours = 24
$script:SdQuarantineDays = 7

$script:SdBuiltinPlaybooks = @(
    [ordered]@{ id = 'gamebar-capture-off'; title = 'Turn off Game Bar background capture'; risk = 'low'; undo = $true; checks = @('events'); params = @{}
        description = 'Stops the DCOM 10029 / 10010 timeouts from Windows.Media.Capture AppCaptureShell and BcastDVRUserService. Game Bar itself keeps working; only "Record what happened" and background recording are turned off.'
        steps = @('Set HKCU\Software\Microsoft\Windows\CurrentVersion\GameDVR AppCaptureEnabled to 0', 'Set HKCU\System\GameConfigStore GameDVR_Enabled to 0', 'Re-run the Recent errors check', 'Watch for new Game Bar DCOM timeouts for 24 hours')
        test = @'
$k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; $g = 'HKCU:\System\GameConfigStore'
$a = (Get-ItemProperty -LiteralPath $k -Name AppCaptureEnabled -ErrorAction SilentlyContinue).AppCaptureEnabled
$d = (Get-ItemProperty -LiteralPath $g -Name GameDVR_Enabled -ErrorAction SilentlyContinue).GameDVR_Enabled
$from = if ($Since) { [datetime]$Since } else { (Get-Date).AddDays(-7) }
$n = @(Get-WinEvent -FilterHashtable @{ LogName = 'System'; Id = 10010, 10029; StartTime = $from } -ErrorAction SilentlyContinue | Where-Object { $_.Message -match 'AppCapture|BcastDVR' }).Count
$on = ($a -ne 0) -or ($d -ne 0)
$show = { param($v) if ($null -eq $v) { 'not set (on)' } else { [string]$v } }
@{ present = $(if ($Since) { $on -or $n -gt 0 } else { $on }); evidence = ('AppCaptureEnabled = {0}; GameDVR_Enabled = {1}; Game Bar DCOM timeouts since {2}: {3}' -f (& $show $a), (& $show $d), $from.ToString('yyyy-MM-dd HH:mm'), $n) }
'@
        apply = @'
$k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; $g = 'HKCU:\System\GameConfigStore'
$a = (Get-ItemProperty -LiteralPath $k -Name AppCaptureEnabled -ErrorAction SilentlyContinue).AppCaptureEnabled
$d = (Get-ItemProperty -LiteralPath $g -Name GameDVR_Enabled -ErrorAction SilentlyContinue).GameDVR_Enabled
foreach ($p in @($k, $g)) { if (-not (Test-Path -LiteralPath $p)) { New-Item -Path $p -Force | Out-Null } }
New-ItemProperty -LiteralPath $k -Name AppCaptureEnabled -PropertyType DWord -Value 0 -Force | Out-Null
New-ItemProperty -LiteralPath $g -Name GameDVR_Enabled -PropertyType DWord -Value 0 -Force | Out-Null
$show = { param($v) if ($null -eq $v) { '(not set)' } else { [string]$v } }
@{ changed = ('AppCaptureEnabled {0} -> 0; GameDVR_Enabled {1} -> 0' -f (& $show $a), (& $show $d)); data = @{ a = $a; d = $d } }
'@
        rollback = @'
$k = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\GameDVR'; $g = 'HKCU:\System\GameConfigStore'
$done = @()
foreach ($x in @(@($k, 'AppCaptureEnabled', $Data.a), @($g, 'GameDVR_Enabled', $Data.d))) {
    if ($null -eq $x[2]) { Remove-ItemProperty -LiteralPath $x[0] -Name $x[1] -ErrorAction SilentlyContinue; $done += ($x[1] + ' back to not set') }
    else { New-ItemProperty -LiteralPath $x[0] -Name $x[1] -PropertyType DWord -Value ([int]$x[2]) -Force | Out-Null; $done += ('{0} back to {1}' -f $x[1], $x[2]) }
}
@{ restored = ($done -join '; ') }
'@ }

    [ordered]@{ id = 'startup-disable'; title = 'Stop an app starting with Windows'; risk = 'low'; undo = $true; checks = @('startup'); params = @{ name = 'The startup item name, as the Startup apps table shows it (this user''s items only)' }
        description = 'Disables one of this user''s startup items the same way Task Manager does (StartupApproved). The app stays installed and can still be started by hand.'
        steps = @('Mark the item Disabled in HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run', 'Re-run the Startup apps check', 'Takes effect at the next sign-in')
        test = @'
$run = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; $ap = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
$n = [string]$P.name
if (-not $n) { throw 'Which startup item? The plan has no name.' }
$cmd = (Get-ItemProperty -LiteralPath $run -Name $n -ErrorAction SilentlyContinue).$n
if ($null -eq $cmd) { throw "There is no startup item named '$n' for this user. Items for all users need admin: use a Runbook." }
$b = [byte[]](Get-ItemProperty -LiteralPath $ap -Name $n -ErrorAction SilentlyContinue).$n
$off = $b -and $b.Length -gt 0 -and ($b[0] -band 1)
@{ present = -not $off; evidence = ('{0}: {1}' -f $n, $(if ($off) { 'disabled' } else { 'starts with Windows' })) }
'@
        apply = @'
$ap = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
$n = [string]$P.name
$old = [byte[]](Get-ItemProperty -LiteralPath $ap -Name $n -ErrorAction SilentlyContinue).$n
if (-not (Test-Path -LiteralPath $ap)) { New-Item -Path $ap -Force | Out-Null }
$v = [byte[]](@(3, 0, 0, 0) + [BitConverter]::GetBytes([DateTime]::Now.ToFileTimeUtc()))
New-ItemProperty -LiteralPath $ap -Name $n -PropertyType Binary -Value $v -Force | Out-Null
@{ changed = "Startup item '$n' disabled (Task Manager > Startup apps now shows it as Disabled)"; data = @{ name = $n; old = $(if ($old) { [Convert]::ToBase64String($old) } else { $null }) } }
'@
        rollback = @'
$ap = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run'
$n = [string]$Data.name
if ($Data.old) { New-ItemProperty -LiteralPath $ap -Name $n -PropertyType Binary -Value ([Convert]::FromBase64String([string]$Data.old)) -Force | Out-Null }
else { Remove-ItemProperty -LiteralPath $ap -Name $n -ErrorAction SilentlyContinue }
@{ restored = "Startup item '$n' is back the way it was" }
'@ }

    [ordered]@{ id = 'temp-cleanup'; title = 'Clear old temporary files'; risk = 'low'; undo = $true; checks = @('storage'); params = @{ days = 'Only files older than this many days (default 3)' }
        description = 'Moves files older than a few days out of your %TEMP% folder into SystemDash''s quarantine. Files in use are left alone. They are deleted for good after 7 days, so roll back within a week if anything misses them.'
        steps = @('Move %TEMP% files older than the limit to %LOCALAPPDATA%\SystemDash\analyst\quarantine', 'Skip files that are in use', 'Delete the quarantine after 7 days (space is freed then)', 'Re-run the Storage check')
        test = @'
$days = 3; if ($P.days) { $days = [Math]::Max(1, [int]$P.days) }
$cut = (Get-Date).AddDays(-$days)
$files = @(Get-ChildItem -LiteralPath $env:TEMP -File -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cut })
$mb = [Math]::Round(((($files | Measure-Object Length -Sum).Sum) + 0) / 1MB, 1)
@{ present = $(if ($Since) { $mb -gt 5 } else { $files.Count -gt 0 }); evidence = ('{0} files older than {1} days in %TEMP% ({2} MB)' -f $files.Count, $days, $mb) }
'@
        apply = @'
$days = 3; if ($P.days) { $days = [Math]::Max(1, [int]$P.days) }
$cut = (Get-Date).AddDays(-$days)
$dest = [string]$P.__dir
if (-not $dest) { throw 'No quarantine folder.' }
New-Item -ItemType Directory -Path $dest -Force | Out-Null
$root = $env:TEMP.TrimEnd('\')
$moved = 0; $bytes = [long]0; $skipped = 0
foreach ($f in @(Get-ChildItem -LiteralPath $root -File -Recurse -Force -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -lt $cut })) {
    $to = Join-Path $dest ($f.FullName.Substring($root.Length).TrimStart('\'))
    try {
        $dir = Split-Path $to
        if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        Move-Item -LiteralPath $f.FullName -Destination $to -Force -ErrorAction Stop
        $moved++; $bytes += $f.Length
    } catch { $skipped++ }
}
@{ changed = ('Moved {0} files ({1} MB) to the quarantine; {2} in use were left alone' -f $moved, [Math]::Round($bytes / 1MB, 1), $skipped); data = @{ dir = $dest; root = $root; moved = $moved; bytes = $bytes } }
'@
        rollback = @'
$dest = [string]$Data.dir; $root = [string]$Data.root; $n = 0
if (-not $dest -or -not (Test-Path -LiteralPath $dest)) { throw 'The quarantine was already emptied (after 7 days), so the files cannot be restored.' }
foreach ($f in @(Get-ChildItem -LiteralPath $dest -File -Recurse -Force)) {
    $to = Join-Path $root ($f.FullName.Substring($dest.TrimEnd('\').Length).TrimStart('\'))
    $dir = Split-Path $to
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    if (-not (Test-Path -LiteralPath $to)) { Move-Item -LiteralPath $f.FullName -Destination $to; $n++ }
}
Remove-Item -LiteralPath $dest -Recurse -Force -ErrorAction SilentlyContinue
@{ restored = "$n files moved back to %TEMP%" }
'@ }

    [ordered]@{ id = 'explorer-restart'; title = 'Restart Windows Explorer'; risk = 'low'; undo = $false; checks = @(); params = @{}
        description = 'Restarts the taskbar, Start menu and desktop (explorer.exe) for this user. Open File Explorer windows close. Changes no settings, so there is nothing to roll back.'
        steps = @('Stop explorer.exe for this user', 'Start it again (Windows normally does this on its own)')
        test = @'
$p = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Sort-Object StartTime -Descending)
$fresh = $Since -and $p.Count -and $p[0].StartTime -ge [datetime]$Since
@{ present = -not $fresh; evidence = $(if ($p.Count) { 'Explorer running since ' + $p[0].StartTime.ToString('yyyy-MM-dd HH:mm:ss') } else { 'Explorer is not running' }) }
'@
        apply = @'
Stop-Process -Name explorer -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 3
if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue)) { Start-Process explorer.exe }
@{ changed = 'Restarted Windows Explorer'; data = @{} }
'@
        rollback = @'
@{ restored = 'Nothing to undo: a restart changes no settings.' }
'@ }
)

# ---------------------------------------------------------------- the library
function Get-SdPlaybookHash {
    param($Pb)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $b = $sha.ComputeHash([Text.Encoding]::UTF8.GetBytes(([string]$Pb.test) + "`n" + ([string]$Pb.apply) + "`n" + ([string]$Pb.rollback))) } finally { $sha.Dispose() }
    return (($b | ForEach-Object { $_.ToString('x2') }) -join '')
}
function Read-SdJsonFile { param([string]$Path) try { return ([IO.File]::ReadAllText($Path) | ConvertFrom-Json) } catch { return $null } }
function Write-SdJsonFile {
    param([string]$Path, $Obj)
    $dir = Split-Path $Path
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    [IO.File]::WriteAllText($Path, (ConvertTo-Json -InputObject $Obj -Depth 10 -Compress), (New-Object Text.UTF8Encoding($false)))
}
function Copy-SdOrdered {
    <# An ordered copy of a hashtable, ordered dictionary or object (PowerShell 5.1 cannot add ordered dictionaries). #>
    param($Obj)
    $h = [ordered]@{}
    if ($Obj -is [Collections.IDictionary]) { foreach ($k in $Obj.Keys) { $h[[string]$k] = $Obj[$k] } }
    elseif ($Obj) { foreach ($p in $Obj.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    return $h
}
function ConvertTo-SdTable {
    param($Obj)
    $h = @{}
    if ($Obj -is [Collections.IDictionary]) { foreach ($k in $Obj.Keys) { $h[[string]$k] = $Obj[$k] } }
    elseif ($Obj) { foreach ($p in $Obj.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    return $h
}
function Get-SdApprovedIndex {
    param($Paths)
    $i = Read-SdJsonFile $Paths.ApprovedIndex
    return (ConvertTo-SdTable $i)
}
function Get-SdPlaybooks {
    <# Built-in playbooks plus the approved ones whose scripts still match the hash the person approved. #>
    param($Paths, [switch]$All)
    $list = New-Object System.Collections.ArrayList
    foreach ($b in $script:SdBuiltinPlaybooks) { $x = Copy-SdOrdered $b; $x.source = 'built-in'; $x.hash = Get-SdPlaybookHash $b; $x.ok = $true; [void]$list.Add($x) }
    $idx = Get-SdApprovedIndex $Paths
    if (Test-Path -LiteralPath $Paths.ApprovedDir) {
        foreach ($f in @(Get-ChildItem -LiteralPath $Paths.ApprovedDir -Filter '*.json')) {
            $p = Read-SdJsonFile $f.FullName
            if (-not $p -or -not $p.id) { continue }
            $x = [ordered]@{ id = [string]$p.id; title = [string]$p.title; description = [string]$p.description; risk = [string]$p.risk; undo = $true; checks = @($p.checks); params = (ConvertTo-SdTable $p.params)
                steps = @('Run the approved playbook script (shown in the library)'); test = [string]$p.test; apply = [string]$p.apply; rollback = [string]$p.rollback; source = 'approved'; approved = $p.approved }
            $x.hash = Get-SdPlaybookHash $x
            $x.ok = ($idx.ContainsKey($x.id) -and [string]$idx[$x.id] -eq $x.hash)
            if ($x.ok -or $All) { [void]$list.Add($x) }
        }
    }
    return $list.ToArray()
}

# ---------------------------------------------------------------- drafts (from the Analyst) and their review
$script:SdBlocked = @('(?i)\bRunAs\b', '(?i)-Verb\b', '(?i)\bInvoke-Expression\b', '(?i)\biex\b', '(?i)Download(String|File|Data)', '(?i)\bInvoke-WebRequest\b', '(?i)\bInvoke-RestMethod\b', '(?i)\biwr\b', '(?i)\birm\b',
    '(?i)WebClient', '(?i)Net\.Http', '(?i)Set-ExecutionPolicy', '(?i)\bbcdedit\b', '(?i)\bdiskpart\b', '(?i)\bvssadmin\b', '(?i)Format-Volume', '(?i)Clear-Disk', '(?i)\b(Set|Add)-MpPreference\b',
    '(?i)HKLM:', '(?i)HKEY_LOCAL_MACHINE', '(?i)\\Windows\\System32', '(?i)\bsc(\.exe)?\s+(config|delete|create)\b', '(?i)\breg(\.exe)?\s+(add|delete|import)\b', '(?i)schtasks.*\/create', '(?i)Start-Process.*-Credential', '(?i)EncodedCommand', '(?i)FromBase64String.*Invoke')
$script:SdWarned = @(@('(?i)\bRemove-Item\b', 'deletes files or registry entries'), @('(?i)\bStop-Process\b', 'stops a running program'), @('(?i)\b(Stop|Restart|Set)-Service\b', 'changes a Windows service (usually needs admin)'),
    @('(?i)\bRemove-ItemProperty\b', 'deletes a registry value'), @('(?i)\bStart-Process\b', 'starts a program'), @('(?i)\b(cmd|powershell)(\.exe)?\b', 'runs another shell'))
function Test-SdDraft {
    <# @{ blocked = [string[]]; warnings = [string[]] } for a draft's three scripts. #>
    param($Draft)
    $blocked = New-Object System.Collections.ArrayList; $warn = New-Object System.Collections.ArrayList
    foreach ($part in @('test', 'apply', 'rollback')) {
        $t = [string]$Draft.$part
        if (-not $t.Trim()) { [void]$blocked.Add("$part is empty"); continue }
        $tok = $null; $err = $null
        [void][Management.Automation.Language.Parser]::ParseInput($t, [ref]$tok, [ref]$err)
        if ($err -and $err.Count) { [void]$blocked.Add(('{0}: syntax error - {1}' -f $part, $err[0].Message)) }
        foreach ($rx in $script:SdBlocked) { if ($t -match $rx) { [void]$blocked.Add(('{0}: not allowed ({1})' -f $part, $Matches[0])) } }
        foreach ($w in $script:SdWarned) { if ($t -match $w[0]) { [void]$warn.Add(('{0}: {1}' -f $part, $w[1])) } }
    }
    if ([string]$Draft.id -notmatch '^[a-z0-9][a-z0-9-]{2,40}$') { [void]$blocked.Add('id must be 3 to 40 lowercase letters, digits and dashes') }
    if (@($script:SdBuiltinPlaybooks | Where-Object { $_.id -eq [string]$Draft.id }).Count) { [void]$blocked.Add('id is already a built-in playbook') }
    return @{ blocked = @($blocked | Select-Object -Unique); warnings = @($warn | Select-Object -Unique) }
}
function Save-SdDraft {
    param($Paths, $Draft, $Out)
    $lint = Test-SdDraft $Draft
    $d = Copy-SdOrdered $Draft
    $d.lint = $lint
    Write-SdJsonFile (Join-Path $Paths.DraftDir ($Draft.id + '.json')) $d
    if ($Out) { $Out.Enqueue('{"event":"remediation","data":{"type":"draft","draft":' + (ConvertTo-Json -InputObject $d -Depth 8 -Compress) + '}}') }
    $why = @($lint.blocked) + @($lint.warnings)
    return ($why -join '; ')
}

# ---------------------------------------------------------------- the engine (task runspaces)
function Invoke-SdPbScript {
    param([string]$Text, $P, $Since, $Data)
    $sb = [scriptblock]::Create("param(`$P, `$Since, `$Data)`n" + $Text)
    $out = @(& $sb $P $Since $Data)
    $r = $out | Where-Object { $_ -is [Collections.IDictionary] } | Select-Object -Last 1
    if (-not $r) { throw 'The playbook script returned no result.' }
    return $r
}
function Send-SdRemEvent {
    param($Ctx, [string]$Type, [string]$Name, $Obj)
    $Ctx.Out.Enqueue('{"event":"remediation","data":{"type":"' + $Type + '","' + $Name + '":' + (ConvertTo-Json -InputObject $Obj -Depth 10 -Compress) + '}}')
}
function Get-SdCounts { param($Ctx, [string[]]$Ids) $r = @{}; foreach ($i in $Ids) { $v = $Ctx.Shared.Issues[$i]; $r[$i] = @{ critical = [int]$v.critical; warning = [int]$v.warning } }; return $r }
function Save-SdRecord { param($Ctx, $Rec) Write-SdJsonFile (Join-Path $Ctx.Paths.RecordDir ($Rec.id + '.json')) $Rec; Send-SdRemEvent $Ctx 'record' 'record' $Rec }
function Add-SdLog { param($Rec, [string]$Text) [void]$Rec.log.Add(@{ at = (Get-Date).ToString('o'); text = $Text }) }
function Update-SdPlanStatus {
    param($Ctx, [string]$PlanId, [string]$Status, [string]$RecordId)
    $pp = Join-Path $Ctx.Paths.PlanDir ($PlanId + '.json')
    $plan = Read-SdJsonFile $pp
    if (-not $plan) { return }
    $h = Copy-SdOrdered $plan; $h.status = $Status
    if ($RecordId) { $h.record = $RecordId }
    Write-SdJsonFile $pp $h
    Send-SdRemEvent $Ctx 'plan' 'plan' $h
}
function Invoke-SdRemediation {
    <# Applies one approved plan: evidence before, change, evidence after, checks re-run, record saved. #>
    param($Ctx, $Arg)
    $plan = Read-SdJsonFile (Join-Path $Ctx.Paths.PlanDir ([string]$Arg.planId + '.json'))
    if (-not $plan) { throw 'Plan not found.' }
    if ([string]$plan.status -ne 'approved') { throw 'This plan was not approved.' }
    $pb = @(Get-SdPlaybooks $Ctx.Paths) | Where-Object { $_.id -eq [string]$plan.playbook } | Select-Object -First 1
    $rid = 'r' + (Get-Date).ToString('yyyyMMddHHmmss') + [guid]::NewGuid().ToString('n').Substring(0, 4)
    $rec = [ordered]@{ id = $rid; plan = [string]$plan.id; session = [string]$plan.session; finding = [string]$plan.finding; why = [string]$plan.why; expected = [string]$plan.expected
        playbook = [string]$plan.playbook; playbookTitle = [string]$plan.playbookTitle; playbookHash = ''; params = (ConvertTo-SdTable $plan.params); status = 'applying'
        started = (Get-Date).ToString('o'); applied = $null; before = $null; after = $null; checks = @(); changed = ''; data = $null; undo = $false
        watchUntil = $null; verifications = (New-Object System.Collections.ArrayList); rollback = $null; error = ''; log = (New-Object System.Collections.ArrayList) }
    if (-not $pb) { $rec.status = 'failed'; $rec.error = 'The playbook is not in the library any more (or its scripts changed since you approved it).'; Save-SdRecord $Ctx $rec; Update-SdPlanStatus $Ctx $plan.id 'failed' $rid; return }
    $rec.playbookHash = $pb.hash; $rec.undo = [bool]$pb.undo
    $P = ConvertTo-SdTable $plan.params
    if ($pb.id -eq 'temp-cleanup') { $P.__dir = Join-Path $Ctx.Paths.Quarantine $rid }
    Save-SdRecord $Ctx $rec
    $ids = @($pb.checks | Where-Object { $_ -and ($Ctx.CheckIds -contains $_) })
    $cb = Get-SdCounts $Ctx $ids
    try {
        $b = Invoke-SdPbScript $pb.test $P $null $null
        $rec.before = @{ at = (Get-Date).ToString('o'); present = [bool]$b.present; evidence = [string]$b.evidence }
        Add-SdLog $rec ('Before: ' + $b.evidence)
        if (-not $b.present) {
            $rec.status = 'not-needed'; Add-SdLog $rec 'The problem is not there any more, so nothing was changed.'
            Save-SdRecord $Ctx $rec; Update-SdPlanStatus $Ctx $plan.id 'not-needed' $rid; return
        }
        $applied = Get-Date
        $a = Invoke-SdPbScript $pb.apply $P $null $null
        $rec.applied = $applied.ToString('o'); $rec.changed = [string]$a.changed; $rec.data = $a.data
        Add-SdLog $rec ('Changed: ' + $a.changed)
        Save-SdRecord $Ctx $rec
        Start-Sleep -Seconds 2
        $after = Invoke-SdPbScript $pb.test $P $applied $rec.data
        $rec.after = @{ at = (Get-Date).ToString('o'); present = [bool]$after.present; evidence = [string]$after.evidence }
        Add-SdLog $rec ('After: ' + $after.evidence)
        foreach ($i in $ids) { try { [void](Invoke-SdRecheck $Ctx $i); Add-SdLog $rec "Re-ran the $i check" } catch { Add-SdLog $rec "Could not re-run the $i check: $($_.Exception.Message)" } }
        $ca = Get-SdCounts $Ctx $ids
        $rec.checks = @($ids | ForEach-Object { @{ id = $_; before = $cb[$_]; after = $ca[$_] } })
        $rec.status = $(if ($after.present) { 'did-not-stick' } else { 'remediated' })
        $rec.watchUntil = $applied.AddHours($script:SdWatchHours).ToString('o')
        Save-SdRecord $Ctx $rec
        Update-SdPlanStatus $Ctx $plan.id 'applied' $rid
    } catch {
        $rec.status = 'failed'; $rec.error = [string]$_.Exception.Message
        Add-SdLog $rec ('Failed: ' + $rec.error)
        Save-SdRecord $Ctx $rec; Update-SdPlanStatus $Ctx $plan.id 'failed' $rid
    }
}
function Invoke-SdVerify {
    <# Checks a remediation again: still fixed (verified once the watch window has passed) or back (recurred). #>
    param($Ctx, $Arg)
    $path = Join-Path $Ctx.Paths.RecordDir ([string]$Arg.recordId + '.json')
    $r = Read-SdJsonFile $path
    if (-not $r) { throw 'Record not found.' }
    $rec = Copy-SdOrdered $r
    $rec.verifications = New-Object System.Collections.ArrayList (, @($r.verifications | Where-Object { $_ }))
    $rec.log = New-Object System.Collections.ArrayList (, @($r.log | Where-Object { $_ }))
    if (@('remediated', 'verified', 'recurred', 'did-not-stick') -notcontains [string]$rec.status) { return }
    $pb = @(Get-SdPlaybooks $Ctx.Paths) | Where-Object { $_.id -eq [string]$rec.playbook } | Select-Object -First 1
    if (-not $pb) { Add-SdLog $rec 'Could not verify: the playbook is not in the library any more.'; Save-SdRecord $Ctx $rec; return }
    $P = ConvertTo-SdTable $rec.params
    $t = Invoke-SdPbScript $pb.test $P ([datetime]$rec.applied) $rec.data
    [void]$rec.verifications.Add(@{ at = (Get-Date).ToString('o'); present = [bool]$t.present; evidence = [string]$t.evidence })
    foreach ($i in @($pb.checks | Where-Object { $_ -and ($Ctx.CheckIds -contains $_) })) { try { [void](Invoke-SdRecheck $Ctx $i) } catch { } }
    $due = (Get-Date) -ge [datetime]$rec.watchUntil
    if ($t.present) { $rec.status = 'recurred'; Add-SdLog $rec ('Recurred: ' + $t.evidence) }
    elseif ($due) { $rec.status = 'verified'; Add-SdLog $rec ('Verified: ' + $t.evidence) }
    else { $rec.status = 'remediated'; Add-SdLog $rec ('Still fixed (watching until ' + ([datetime]$rec.watchUntil).ToString('yyyy-MM-dd HH:mm') + '): ' + $t.evidence) }
    # temp-cleanup: the quarantine is emptied for good after 7 days
    if ($rec.playbook -eq 'temp-cleanup' -and $rec.data -and $rec.data.dir -and ((Get-Date) - [datetime]$rec.applied).TotalDays -ge $script:SdQuarantineDays) {
        if ((Test-Path -LiteralPath ([string]$rec.data.dir)) -and ([string]$rec.data.dir).StartsWith($Ctx.Paths.Quarantine, [StringComparison]::OrdinalIgnoreCase)) {
            Remove-Item -LiteralPath ([string]$rec.data.dir) -Recurse -Force -ErrorAction SilentlyContinue
            $rec.undo = $false; Add-SdLog $rec 'Quarantine emptied after 7 days: the space is free now and this can no longer be rolled back.'
        }
    }
    Save-SdRecord $Ctx $rec
}
function Invoke-SdRollback {
    param($Ctx, $Arg)
    $path = Join-Path $Ctx.Paths.RecordDir ([string]$Arg.recordId + '.json')
    $r = Read-SdJsonFile $path
    if (-not $r) { throw 'Record not found.' }
    $rec = Copy-SdOrdered $r
    $rec.verifications = New-Object System.Collections.ArrayList (, @($r.verifications | Where-Object { $_ }))
    $rec.log = New-Object System.Collections.ArrayList (, @($r.log | Where-Object { $_ }))
    if (@('remediated', 'verified', 'recurred', 'did-not-stick', 'rollback-failed') -notcontains [string]$rec.status) { return $false }
    if (-not $rec.undo) { Add-SdLog $rec 'Nothing to roll back for this one.'; Save-SdRecord $Ctx $rec; return $false }
    # roll back with the scripts that made the change: built-in by id, an approved one only if it still matches
    $pb = @(Get-SdPlaybooks $Ctx.Paths -All) | Where-Object { $_.id -eq [string]$rec.playbook } | Select-Object -First 1
    try {
        if (-not $pb) { throw 'The playbook is not in the library any more.' }
        if ($pb.hash -ne [string]$rec.playbookHash) { throw 'The playbook''s scripts changed since this was applied. Roll back by hand (see the record).' }
        $x = Invoke-SdPbScript $pb.rollback (ConvertTo-SdTable $rec.params) $null $rec.data
        $rec.status = 'rolled-back'; $rec.rollback = @{ at = (Get-Date).ToString('o'); restored = [string]$x.restored; by = [string]$Arg.by }
        Add-SdLog $rec ('Rolled back: ' + $x.restored)
        foreach ($i in @($pb.checks | Where-Object { $_ -and ($Ctx.CheckIds -contains $_) })) { try { [void](Invoke-SdRecheck $Ctx $i) } catch { } }
        Save-SdRecord $Ctx $rec
        return $true
    } catch {
        $rec.status = 'rollback-failed'; $rec.rollback = @{ at = (Get-Date).ToString('o'); error = [string]$_.Exception.Message; by = [string]$Arg.by }
        Add-SdLog $rec ('Rollback failed: ' + $_.Exception.Message)
        Save-SdRecord $Ctx $rec
        return $false
    }
}
function Get-SdRollbackCandidates {
    param($Paths)
    if (-not (Test-Path -LiteralPath $Paths.RecordDir)) { return @() }
    return @(Get-ChildItem -LiteralPath $Paths.RecordDir -Filter '*.json' | Sort-Object Name -Descending | ForEach-Object { Read-SdJsonFile $_.FullName } |
        Where-Object { $_ -and $_.undo -and (@('remediated', 'verified', 'recurred', 'did-not-stick', 'rollback-failed') -contains [string]$_.status) })
}
function Invoke-SdRollbackAll {
    <# Kill switch, level 2: undo every change the Analyst's remediations made, newest first. #>
    param($Ctx, $Arg)
    $ok = 0; $bad = 0
    foreach ($r in @(Get-SdRollbackCandidates $Ctx.Paths)) {
        if (Invoke-SdRollback $Ctx @{ recordId = $r.id; by = 'Roll back all' }) { $ok++ } else { $bad++ }
    }
    $Ctx.Out.Enqueue((ConvertTo-Json -InputObject @{ event = 'remediation'; data = @{ type = 'rollbackAll'; ok = $ok; failed = $bad } } -Compress -Depth 4))
}
