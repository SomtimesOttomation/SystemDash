<#
.SYNOPSIS
    SystemDash Analyst: the AI agent's own code. Dot-sourced into the Analyst runspace only (never the UI thread).
.DESCRIPTION
    Windows PowerShell 5.1, no admin. Talks to the Anthropic Messages API with the person's own key (kept with
    DPAPI, never written anywhere else), reads what SystemDash shows, asks follow-up questions of the PC through a
    read-only tool set, and proposes:
      - findings (what is wrong and why, with evidence),
      - Runbooks (manual steps for the person; the only answer for anything that needs admin),
      - remediations (a playbook from the library, run only after the person approves the plan),
      - draft playbooks (new library entries, usable only after the person reviews and approves them).
    It never changes the PC itself. Everything sent to the API goes through Protect-SdText first.

    Kill switch: if %LOCALAPPDATA%\SystemDash\analyst.disabled exists, SystemDash does not load this file at all.
#>

$script:AgentTools = @(
    @{ name = 'get_overview'; description = 'Every open issue SystemDash shows right now (severity, text, hint, which check), with the time of the last run. Start here.'
       input_schema = @{ type = 'object'; properties = @{} } }
    @{ name = 'get_check'; description = 'The full saved result of one SystemDash check: facts, tables, issues and what was unavailable. Identifying values are removed.'
       input_schema = @{ type = 'object'; properties = @{ id = @{ type = 'string'; description = 'Check id: system, cpu, memory, storage, gpu, network, battery, updates, startup, services, stability, events, devices, drivers, apps, software' } }; required = @('id') } }
    @{ name = 'query_events'; description = 'Read Windows event log entries (System or Application) from this PC. At most 50 entries, newest first.'
       input_schema = @{ type = 'object'; properties = @{
            log = @{ type = 'string'; enum = @('System', 'Application') }
            ids = @{ type = 'array'; items = @{ type = 'integer' }; description = 'Event ids to include (optional)' }
            provider = @{ type = 'string'; description = 'Provider name, e.g. Microsoft-Windows-DistributedCOM (optional)' }
            levels = @{ type = 'array'; items = @{ type = 'integer' }; description = '1 critical, 2 error, 3 warning, 4 information (optional)' }
            days = @{ type = 'integer'; description = 'How far back, 1 to 30 (default 7)' }
            max = @{ type = 'integer'; description = '1 to 50 (default 20)' } }; required = @('log') } }
    @{ name = 'run_query'; description = 'Run a short READ-ONLY PowerShell 5.1 query on this PC as the normal user. Only these commands are allowed: Get-WinEvent, Get-CimInstance, Get-ItemProperty, Get-ItemPropertyValue, Get-ChildItem, Get-Item, Get-Process, Get-Service, Get-ScheduledTask, Get-ScheduledTaskInfo, Get-NetAdapter, Get-NetIPConfiguration, Get-PnpDevice, Get-PnpDeviceProperty, Get-Volume, Get-Disk, Get-PhysicalDisk, Get-AppxPackage, Get-HotFix, Get-Date, Test-Path, Select-Object, Where-Object, Sort-Object, Group-Object, Measure-Object, ForEach-Object, Format-Table, Format-List, Out-String, ConvertTo-Json. No assignments to the environment, no .NET static calls, no external programs. 20 second limit, output cut at 6000 characters.'
       input_schema = @{ type = 'object'; properties = @{ script = @{ type = 'string' }; purpose = @{ type = 'string'; description = 'One line: what you want to find out' } }; required = @('script', 'purpose') } }
    @{ name = 'rerun_check'; description = 'Run one SystemDash check again now and return its fresh result (the dashboard updates too). Use after the person says they fixed something, or to confirm a theory.'
       input_schema = @{ type = 'object'; properties = @{ id = @{ type = 'string' } }; required = @('id') } }
    @{ name = 'list_playbooks'; description = 'The remediation library: playbooks SystemDash can run (as the normal user, each with a rollback) once the person approves.'
       input_schema = @{ type = 'object'; properties = @{} } }
    @{ name = 'report_finding'; description = 'Record one finding for the person: what is wrong, the likely cause and the evidence. Call once per distinct problem (link related symptoms into one finding).'
       input_schema = @{ type = 'object'; properties = @{
            severity = @{ type = 'string'; enum = @('critical', 'warning', 'info', 'cleared') ; description = 'cleared = a SystemDash warning that turned out to be a false alarm' }
            title = @{ type = 'string'; description = 'Short, plain English' }
            cause = @{ type = 'string'; description = 'Most likely cause, and how sure you are' }
            evidence = @{ type = 'array'; items = @{ type = 'string' }; description = 'Concrete facts: event ids and counts, values, versions' }
            checks = @{ type = 'array'; items = @{ type = 'string' }; description = 'Related check ids' } }; required = @('severity', 'title', 'cause', 'evidence') } }
    @{ name = 'propose_remediation'; description = 'Offer to fix a finding with a library playbook. Nothing runs now: the person sees the plan and presses Remediate. Only for playbooks from list_playbooks.'
       input_schema = @{ type = 'object'; properties = @{
            finding = @{ type = 'string'; description = 'Title of the finding it fixes' }
            playbook = @{ type = 'string' }
            params = @{ type = 'object'; description = 'Values for the playbook parameters' }
            why = @{ type = 'string'; description = 'Why this fixes it, in one or two sentences' }
            expected = @{ type = 'string'; description = 'What the evidence should look like afterwards' } }; required = @('finding', 'playbook', 'why', 'expected') } }
    @{ name = 'give_runbook'; description = 'Give the person manual steps. Required for anything that needs admin rights, touches drivers, firmware, BIOS, services or system files, or that no playbook covers.'
       input_schema = @{ type = 'object'; properties = @{
            finding = @{ type = 'string' }
            title = @{ type = 'string' }
            needs_admin = @{ type = 'boolean' }
            risk = @{ type = 'string'; enum = @('low', 'medium', 'high') }
            steps = @{ type = 'array'; items = @{ type = 'object'; properties = @{ text = @{ type = 'string' }; command = @{ type = 'string'; description = 'Optional command to paste' } }; required = @('text') } }
            verify = @{ type = 'string'; description = 'How the person can tell it worked' } }; required = @('finding', 'title', 'needs_admin', 'risk', 'steps') } }
    @{ name = 'draft_playbook'; description = 'Suggest a NEW library playbook when a problem recurs and no playbook fits and the fix is safe for a normal user. It is only a draft: the person reviews the scripts and approves it before it can ever run. Scripts get $P (params hashtable); test also gets $Since (datetime or $null) and returns @{ present = [bool]; evidence = [string] }; apply returns @{ changed = [string]; data = <hashtable to undo> }; rollback gets $Data and returns @{ restored = [string] }. HKCU and the user profile only; no admin, no downloads, no Invoke-Expression.'
       input_schema = @{ type = 'object'; properties = @{
            id = @{ type = 'string'; description = 'lowercase-with-dashes' }
            title = @{ type = 'string' }; description = @{ type = 'string' }
            risk = @{ type = 'string'; enum = @('low', 'medium') }
            checks = @{ type = 'array'; items = @{ type = 'string' } }
            params = @{ type = 'object'; description = 'name -> description' }
            test = @{ type = 'string' }; apply = @{ type = 'string' }; rollback = @{ type = 'string' }
            reason = @{ type = 'string'; description = 'Which finding made you suggest it' } }; required = @('id', 'title', 'description', 'risk', 'test', 'apply', 'rollback', 'reason') } }
    @{ name = 'verify_cve'; description = 'Check whether an installed app version is really affected by a CVE: compares it with the affected version ranges published by NVD. Returns a verdict (confirmed exposure, not exposed, inconclusive) with evidence.'
       input_schema = @{ type = 'object'; properties = @{ cve = @{ type = 'string' }; product = @{ type = 'string'; description = 'App name as SystemDash shows it' }; version = @{ type = 'string'; description = 'Installed version' } }; required = @('cve', 'product', 'version') } }
)

$script:AgentSystem = @'
You are Analyst, the diagnostics agent inside SystemDash, a Windows PC health dashboard. The person is a technically capable Windows user (IT background) and wants professional, concise, evidence-based answers.

How you work:
1. Observe: start from get_overview, then dig in with get_check, query_events and run_query. Prefer facts over guesses.
2. Diagnose: connect related symptoms into one root cause where the evidence supports it. Say how sure you are. Separate harmless noise (e.g. well-known benign DCOM or Game Bar events) from real problems.
3. Propose, for each finding: report_finding, then either propose_remediation (a library playbook, only if one fits exactly), or give_runbook (manual steps), or nothing if no action is needed. Anything that needs admin rights, or touches drivers, firmware, BIOS, PBO/overclocking, services, system files or security settings, is ALWAYS a runbook: SystemDash never elevates.
4. If the same kind of safe, user-level fix would be useful again and no playbook exists, you may draft_playbook. It stays a draft until the person approves it.
5. For CVE warnings, use verify_cve before calling something exposed.

Rules:
- You cannot change the PC. You only read, and propose. Remediations run only when the person presses Remediate.
- Never ask for or reveal passwords, product keys or credentials. Identifying values (names, addresses, serials) are hidden from you on purpose; do not try to recover them.
- Keep tool use purposeful: at most about 12 tool calls per request.
- Finish with a short plain-English summary (3 to 6 sentences) of what you found and what you recommend first. No markdown headings.
'@

# ---------------------------------------------------------------- privacy: everything sent to the API goes through here
function Protect-SdText {
    param([string]$Text)
    if (-not $Text) { return $Text }
    $t = $Text
    $pairs = @()
    foreach ($v in @($env:USERPROFILE)) { if ($v) { $pairs += , @($v, '%USERPROFILE%') } }
    foreach ($v in @($env:COMPUTERNAME, $env:USERNAME, $env:USERDOMAIN)) { if ($v -and $v.Length -ge 3) { $pairs += , @($v, '[redacted]') } }
    foreach ($p in $pairs) { $t = [regex]::Replace($t, [regex]::Escape($p[0]), $p[1], 'IgnoreCase') }
    $t = [regex]::Replace($t, '\b[A-Z0-9]{5}(-[A-Z0-9]{5}){4}\b', '[product key]')
    $t = [regex]::Replace($t, '[\w.+-]+@[\w-]+\.[\w.-]+', '[email]')
    $t = [regex]::Replace($t, '\b(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', '[mac]')
    $t = [regex]::Replace($t, '\b(?!127\.0\.0\.1\b)(?:\d{1,3}\.){3}\d{1,3}\b', '[ip]')
    $t = [regex]::Replace($t, '\b(?:[0-9a-fA-F]{1,4}:){4,7}[0-9a-fA-F]{1,4}\b', '[ip]')
    $t = [regex]::Replace($t, '(?i)\b(sk-ant-[\w-]{8,})', '[key]')
    return $t
}
function Remove-SdPii {
    <# A check result without the values SystemDash marks as identifying (p = true on rows and table columns). #>
    param($Res)
    if (-not $Res) { return $Res }
    foreach ($f in @($Res.facts)) { if ($f.p) { $f.v = '[hidden]' } }
    foreach ($s in @($Res.sections)) {
        if ($s.kind -eq 'kv') { foreach ($r in @($s.rows)) { if ($r.p) { $r.v = '[hidden]' } } }
        elseif ($s.kind -eq 'table') {
            $hide = @($s.cols | Where-Object { $_.p } | ForEach-Object { $_.k })
            if ($hide.Count) { foreach ($r in @($s.rows)) { foreach ($k in $hide) { if ($r.PSObject.Properties[$k]) { $r.$k = '[hidden]' } } } }
        }
    }
    return $Res
}
function Limit-SdText { param([string]$Text, [int]$Max = 6000) if ($Text -and $Text.Length -gt $Max) { return $Text.Substring(0, $Max) + "`n[cut at $Max characters]" } return $Text }

# ---------------------------------------------------------------- the key (DPAPI, this Windows user only)
function Get-SdAnalystKey {
    param([string]$KeyFile)
    if (-not (Test-Path -LiteralPath $KeyFile)) { return '' }
    $ss = ConvertTo-SecureString ([IO.File]::ReadAllText($KeyFile).Trim())
    $b = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($ss)
    try { return [Runtime.InteropServices.Marshal]::PtrToStringBSTR($b) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($b) }
}

# ---------------------------------------------------------------- the API
function Invoke-SdClaude {
    param($Ctx, [string]$Key, [string]$Model, $Messages)
    $body = @{ model = $Model; max_tokens = 2500; system = $script:AgentSystem; tools = $script:AgentTools; messages = $Messages }
    $json = ConvertTo-Json -InputObject $body -Depth 40 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    $req = [Net.HttpWebRequest]::Create('https://api.anthropic.com/v1/messages')
    $req.Method = 'POST'; $req.ContentType = 'application/json'; $req.Timeout = 120000; $req.ReadWriteTimeout = 120000
    $req.UserAgent = $Ctx.Limits.userAgent
    $req.Headers.Add('x-api-key', $Key)
    $req.Headers.Add('anthropic-version', '2023-06-01')
    $Ctx.A.Req = $req
    $sh = $Ctx.Shared
    $hostKey = 'api.anthropic.com'
    if (-not $sh.ByHost.ContainsKey($hostKey)) { $sh.ByHost[$hostKey] = @{ requests = 0; bytes = [long]0; errors = 0 } }
    $sh.Requests++; $sh.ByHost[$hostKey].requests++
    $t0 = Get-Date
    try {
        $st = $req.GetRequestStream(); $st.Write($bytes, 0, $bytes.Length); $st.Close()
        $resp = $req.GetResponse()
        $rd = New-Object IO.StreamReader($resp.GetResponseStream(), [Text.Encoding]::UTF8)
        $text = $rd.ReadToEnd(); $rd.Close(); $resp.Close()
    } catch [Net.WebException] {
        $sh.Errors++; $sh.ByHost[$hostKey].errors++
        $msg = $_.Exception.Message
        try {
            if ($_.Exception.Response) {
                $rd = New-Object IO.StreamReader($_.Exception.Response.GetResponseStream(), [Text.Encoding]::UTF8)
                $e = $rd.ReadToEnd() | ConvertFrom-Json
                if ($e.error.message) { $msg = [string]$e.error.message }
            }
        } catch { }
        if ($Ctx.A.Cancel) { throw 'Stopped.' }
        throw ('Anthropic API: ' + $msg)
    } finally { $Ctx.A.Req = $null }
    $n = $bytes.Length + [Text.Encoding]::UTF8.GetByteCount($text)
    $sh.Bytes += $n; $sh.ByHost[$hostKey].bytes += $n
    [void]$sh.Last.Insert(0, @{ at = $t0.ToString('o'); key = 'Analyst: ' + $Model; host = $hostKey; bytes = $n; ms = [int]((Get-Date) - $t0).TotalMilliseconds; ok = $true })
    while ($sh.Last.Count -gt 40) { $sh.Last.RemoveAt(40) }
    return ($text | ConvertFrom-Json)
}

# ---------------------------------------------------------------- read-only query guard
$script:QueryAllow = @('Get-WinEvent', 'Get-CimInstance', 'Get-ItemProperty', 'Get-ItemPropertyValue', 'Get-ChildItem', 'Get-Item', 'Get-Process', 'Get-Service',
    'Get-ScheduledTask', 'Get-ScheduledTaskInfo', 'Get-NetAdapter', 'Get-NetIPConfiguration', 'Get-PnpDevice', 'Get-PnpDeviceProperty', 'Get-Volume', 'Get-Disk',
    'Get-PhysicalDisk', 'Get-AppxPackage', 'Get-HotFix', 'Get-Date', 'Test-Path', 'Select-Object', 'Where-Object', 'Sort-Object', 'Group-Object', 'Measure-Object',
    'ForEach-Object', 'Format-Table', 'Format-List', 'Out-String', 'ConvertTo-Json', 'select', 'where', 'sort', 'group', 'measure', 'foreach', '%', '?', 'ft', 'fl', 'gci', 'gp', 'gi', 'ls', 'dir')
$script:TypeAllow = @('datetime', 'int', 'int32', 'int64', 'long', 'double', 'string', 'math', 'timespan', 'bool', 'version', 'array', 'hashtable', 'pscustomobject', 'ordered')
function Test-SdReadOnlyQuery {
    <# '' if the script only uses allowed read commands; otherwise why not. #>
    param([string]$Script)
    $tok = $null; $err = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($Script, [ref]$tok, [ref]$err)
    if ($err -and $err.Count) { return 'Syntax error: ' + $err[0].Message }
    foreach ($c in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.CommandAst] }, $true)) {
        $name = $c.GetCommandName()
        if (-not $name) { return 'Only named commands are allowed.' }
        if ($script:QueryAllow -notcontains $name) { return "Command not allowed: $name" }
    }
    foreach ($t in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.TypeExpressionAst] -or $n -is [Management.Automation.Language.ConvertExpressionAst] }, $true)) {
        $tn = if ($t -is [Management.Automation.Language.TypeExpressionAst]) { $t.TypeName.Name } else { $t.Type.TypeName.Name }
        if ($script:TypeAllow -notcontains ([string]$tn).ToLower()) { return "Type not allowed: $tn" }
    }
    foreach ($m in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.InvokeMemberExpressionAst] }, $true)) {
        if ($m.Static) { return 'Static .NET calls are not allowed.' }
        $mn = [string]$m.Member
        if ($mn -match '^(Kill|Delete|Remove|Set|Start|Stop|Invoke|Create|Write|Put|Change|Close|Open|Move|Copy|Rename|Terminate)') { return "Method not allowed: $mn" }
    }
    foreach ($a in $ast.FindAll({ param($n) $n -is [Management.Automation.Language.AssignmentStatementAst] }, $true)) {
        if ($a.Left.Extent.Text -match '^\$(env|global|script):') { return 'Assignments to environment or global variables are not allowed.' }
    }
    if ($ast.FindAll({ param($n) $n -is [Management.Automation.Language.ScriptBlockExpressionAst] -and $n.Parent -is [Management.Automation.Language.CommandAst] -and $n.Parent.GetCommandName() -notin @('Where-Object', 'ForEach-Object', 'Select-Object', 'Sort-Object', 'Group-Object', 'Measure-Object', 'where', 'foreach', '%', '?', 'select', 'sort', 'group', 'measure') }, $true).Count) { return 'Script blocks are only allowed in Where/ForEach/Select/Sort/Group/Measure.' }
    if ($Script -match '(?i)\b(Invoke-Expression|iex|Add-Type|Start-Process|Remove-|Set-|New-|Stop-|Restart-|Clear-|Disable-|Enable-|Register-|Unregister-|Out-File|Export-|Import-Module|Get-Credential|Get-Content|DownloadString|WebClient|Invoke-WebRequest|Invoke-RestMethod|Security)\b') { return 'Contains a word that is not allowed in read-only queries.' }
    return ''
}
function Invoke-SdReadOnlyQuery {
    param([string]$Script)
    $why = Test-SdReadOnlyQuery $Script
    if ($why) { return "Refused: $why" }
    $ps = [PowerShell]::Create()
    $ps.Runspace = [RunspaceFactory]::CreateRunspace()
    $ps.Runspace.Open()
    try {
        [void]$ps.AddScript($Script + ' | Out-String -Width 220')
        $h = $ps.BeginInvoke()
        if (-not $h.AsyncWaitHandle.WaitOne(20000)) { [void]$ps.BeginStop($null, $null); return 'Stopped: the query took longer than 20 seconds.' }
        $out = ($ps.EndInvoke($h) | Out-String)
        $errs = @($ps.Streams.Error | Select-Object -First 3 | ForEach-Object { [string]$_ })
        if ($errs.Count) { $out += "`nErrors: " + ($errs -join ' | ') }
        if (-not $out.Trim()) { $out = '(no output)' }
        return (Limit-SdText (Protect-SdText $out) 6000)
    } finally { try { $ps.Runspace.Dispose() } catch { }; $ps.Dispose() }
}

# ---------------------------------------------------------------- tools
function Get-SdSaved { param($Ctx, [string]$Id) $p = Join-Path $Ctx.CacheDir "check-$Id.json"; if (Test-Path -LiteralPath $p) { return ([IO.File]::ReadAllText($p) | ConvertFrom-Json) } return $null }
function Get-SdOverviewText {
    param($Ctx)
    $lines = New-Object System.Collections.Generic.List[string]
    $last = $null
    foreach ($id in $Ctx.CheckIds) {
        $r = Get-SdSaved $Ctx $id
        if (-not $r) { $lines.Add("[$id] not checked yet"); continue }
        if ($r.at -and (-not $last -or [datetime]$r.at -gt $last)) { $last = [datetime]$r.at }
        $iss = @($r.issues)
        if (-not $iss.Count) { $lines.Add("[$id] OK"); continue }
        foreach ($i in $iss) { $lines.Add(('[{0}] {1}: {2}{3}' -f $id, $i.sev, $i.text, $(if ($i.hint) { ' (' + $i.hint + ')' } else { '' }))) }
        foreach ($u in @($r.unavailable)) { $lines.Add(('[{0}] unavailable: {1} - {2}' -f $id, $u.what, $u.why)) }
    }
    $head = 'Last diagnostics run: ' + $(if ($last) { $last.ToLocalTime().ToString('yyyy-MM-dd HH:mm') } else { 'never' }) + '. Now: ' + (Get-Date).ToString('yyyy-MM-dd HH:mm') + "`n"
    return (Limit-SdText (Protect-SdText ($head + ($lines -join "`n"))) 9000)
}
function Invoke-SdRecheck {
    <# Runs one check (the same way the worker does), saves it and updates the page. #>
    param($Ctx, [string]$Id)
    if ($Ctx.CheckIds -notcontains $Id) { throw "Unknown check: $Id" }
    $fn = 'Get-SdCheck' + $Id.Substring(0, 1).ToUpper() + $Id.Substring(1)
    $res = & $fn -Limits $Ctx.Limits
    $res.ms = 0; $res.at = [datetime]::UtcNow.ToString('o')
    $text = ConvertTo-Json -InputObject $res -Depth 8 -Compress
    $utf8 = New-Object Text.UTF8Encoding($false)
    [IO.File]::WriteAllText((Join-Path $Ctx.CacheDir "check-$Id.json"), $text, $utf8)
    $n = @{ critical = 0; warning = 0; info = 0 }
    foreach ($i in @($res.issues)) { if ($n.ContainsKey([string]$i.sev)) { $n[[string]$i.sev]++ } }
    $Ctx.Shared.Issues[$Id] = $n
    $sum = @{}; foreach ($k in @($Ctx.Shared.Issues.Keys)) { $sum[$k] = $Ctx.Shared.Issues[$k] }
    try { [IO.File]::WriteAllText((Join-Path $Ctx.CacheDir 'issues.json'), (ConvertTo-Json -InputObject $sum -Compress -Depth 4), $utf8) } catch { }
    $Ctx.Out.Enqueue(('{{"event":"data","data":{{"key":"check:{0}","ok":true,"cached":false,"at":"{1}","body":' -f $Id, $res.at) + $text + '}}')
    return ($text | ConvertFrom-Json)
}
function ConvertTo-SdHash {
    param($Obj)
    $h = @{}
    if ($Obj) { foreach ($p in $Obj.PSObject.Properties) { $h[$p.Name] = $p.Value } }
    return $h
}
function Invoke-SdTool {
    param($Ctx, $Session, [string]$Name, $In)
    switch ($Name) {
        'get_overview' { return (Get-SdOverviewText $Ctx) }
        'get_check' {
            $r = Get-SdSaved $Ctx ([string]$In.id)
            if (-not $r) { return 'No saved result for that check. Use rerun_check to run it.' }
            return (Limit-SdText (Protect-SdText (ConvertTo-Json -InputObject (Remove-SdPii $r) -Depth 8 -Compress)) 12000)
        }
        'query_events' {
            $f = @{ LogName = $(if ([string]$In.log -eq 'Application') { 'Application' } else { 'System' }) }
            $days = 7; if ($In.days) { $days = [Math]::Max(1, [Math]::Min(30, [int]$In.days)) }
            $f.StartTime = (Get-Date).AddDays(-$days)
            if ($In.ids) { $f.Id = @($In.ids | ForEach-Object { [int]$_ }) }
            if ($In.provider) { $f.ProviderName = [string]$In.provider }
            if ($In.levels) { $f.Level = @($In.levels | ForEach-Object { [int]$_ }) }
            $max = 20; if ($In.max) { $max = [Math]::Max(1, [Math]::Min(50, [int]$In.max)) }
            $ev = @(Get-WinEvent -FilterHashtable $f -MaxEvents $max -ErrorAction SilentlyContinue)
            if (-not $ev.Count) { return 'No matching events.' }
            $txt = ($ev | ForEach-Object { '{0} | {1} | id {2} | level {3} | {4}' -f $_.TimeCreated.ToString('yyyy-MM-dd HH:mm:ss'), $_.ProviderName, $_.Id, $_.Level, (([string]$_.Message) -replace '\s+', ' ').Substring(0, [Math]::Min(300, ([string]$_.Message -replace '\s+', ' ').Length)) }) -join "`n"
            return (Limit-SdText (Protect-SdText $txt) 8000)
        }
        'run_query' { Add-SdStep $Ctx $Session ('Query: ' + [string]$In.purpose); return (Invoke-SdReadOnlyQuery ([string]$In.script)) }
        'rerun_check' { $r = Invoke-SdRecheck $Ctx ([string]$In.id); return (Limit-SdText (Protect-SdText (ConvertTo-Json -InputObject @{ issues = $r.issues; facts = $r.facts } -Depth 6 -Compress)) 8000) }
        'list_playbooks' {
            $list = @(& $Ctx.ListPlaybooks)
            if (-not $list.Count) { return 'The library is empty.' }
            return (ConvertTo-Json -InputObject @($list | ForEach-Object { @{ id = $_.id; title = $_.title; description = $_.description; risk = $_.risk; params = $_.params; checks = $_.checks; undo = $_.undo } }) -Depth 5 -Compress)
        }
        'report_finding' {
            $f = [ordered]@{ id = [guid]::NewGuid().ToString('n').Substring(0, 10); severity = [string]$In.severity; title = [string]$In.title; cause = [string]$In.cause
                evidence = @($In.evidence | ForEach-Object { [string]$_ }); checks = @($In.checks | ForEach-Object { [string]$_ }); status = $(if ([string]$In.severity -eq 'cleared') { 'dismissed' } else { 'open' }) }
            [void]$Session.findings.Add($f)
            Add-SdStep $Ctx $Session ('Finding: ' + $f.title)
            return 'Recorded.'
        }
        'propose_remediation' {
            $pb = @(& $Ctx.ListPlaybooks) | Where-Object { $_.id -eq [string]$In.playbook } | Select-Object -First 1
            if (-not $pb) { return 'No such playbook. Use list_playbooks, or give_runbook instead.' }
            $plan = [ordered]@{ id = 'p' + [guid]::NewGuid().ToString('n').Substring(0, 10); session = $Session.id; created = (Get-Date).ToString('o'); status = 'pending'
                finding = [string]$In.finding; playbook = $pb.id; playbookTitle = $pb.title; risk = $pb.risk; undo = $pb.undo; params = (ConvertTo-SdHash $In.params)
                why = [string]$In.why; expected = [string]$In.expected; steps = $pb.steps }
            & $Ctx.SavePlan $plan
            [void]$Session.plans.Add($plan.id)
            Add-SdStep $Ctx $Session ('Remediation ready for your approval: ' + $pb.title)
            return 'Plan saved. The person will see it and can press Remediate. Do not claim it has been applied.'
        }
        'give_runbook' {
            $rb = [ordered]@{ id = 'r' + [guid]::NewGuid().ToString('n').Substring(0, 10); finding = [string]$In.finding; title = [string]$In.title; needsAdmin = [bool]$In.needs_admin; risk = [string]$In.risk
                steps = @($In.steps | ForEach-Object { [ordered]@{ text = [string]$_.text; command = [string]$_.command } }); verify = [string]$In.verify }
            [void]$Session.runbooks.Add($rb)
            Add-SdStep $Ctx $Session ('Runbook: ' + $rb.title)
            return 'Runbook saved for the person.'
        }
        'draft_playbook' {
            $d = [ordered]@{ id = ([string]$In.id).ToLower() -replace '[^a-z0-9-]', ''; title = [string]$In.title; description = [string]$In.description; risk = [string]$In.risk
                checks = @($In.checks | ForEach-Object { [string]$_ }); params = (ConvertTo-SdHash $In.params); test = [string]$In.test; apply = [string]$In.apply; rollback = [string]$In.rollback
                reason = [string]$In.reason; created = (Get-Date).ToString('o'); createdBy = 'Analyst'; session = $Session.id }
            if (-not $d.id) { return 'The id is empty.' }
            $why = & $Ctx.SaveDraft $d
            if ($why) { return "Draft saved, with warnings the person will see: $why" }
            Add-SdStep $Ctx $Session ('Draft playbook for review: ' + $d.title)
            return 'Draft saved. It cannot run until the person reviews and approves it.'
        }
        'verify_cve' {
            if (-not $Ctx.VerifyCve) { return 'CVE verification is not available in this version.' }
            Add-SdStep $Ctx $Session ('Verifying ' + [string]$In.cve)
            $v = & $Ctx.VerifyCve ([string]$In.cve) ([string]$In.product) ([string]$In.version)
            return (ConvertTo-Json -InputObject $v -Depth 6 -Compress)
        }
        default { return "Unknown tool: $Name" }
    }
}

# ---------------------------------------------------------------- one session (a question, or a health review)
function Add-SdStep {
    param($Ctx, $Session, [string]$Text)
    [void]$Session.steps.Add(@{ at = (Get-Date).ToString('o'); text = $Text })
    $Ctx.Out.Enqueue((ConvertTo-Json -InputObject @{ event = 'analyst'; data = @{ type = 'step'; sid = $Session.id; text = $Text } } -Compress -Depth 4))
}
function Save-SdSession {
    param($Ctx, $Session)
    $utf8 = New-Object Text.UTF8Encoding($false)
    $json = ConvertTo-Json -InputObject $Session -Depth 10 -Compress
    [IO.File]::WriteAllText((Join-Path $Ctx.SessionDir ($Session.id + '.json')), $json, $utf8)
    # keep the newest 40
    Get-ChildItem -LiteralPath $Ctx.SessionDir -Filter '*.json' | Sort-Object LastWriteTime -Descending | Select-Object -Skip 40 | Remove-Item -Force -ErrorAction SilentlyContinue
    $Ctx.Out.Enqueue('{"event":"analyst","data":{"type":"session","session":' + $json + '}}')
}
function Invoke-SdAgentSession {
    param($Ctx, $Job)
    $s = [ordered]@{ id = $Job.sid; kind = $Job.kind; question = [string]$Job.question; started = (Get-Date).ToString('o'); finished = $null; status = 'working'
        model = $Job.model; answer = ''; error = ''; findings = (New-Object System.Collections.ArrayList); plans = (New-Object System.Collections.ArrayList)
        runbooks = (New-Object System.Collections.ArrayList); steps = (New-Object System.Collections.ArrayList); usage = @{ input = 0; output = 0 }; calls = 0 }
    Save-SdSession $Ctx $s
    try {
        $key = Get-SdAnalystKey $Ctx.KeyFile
        if (-not $key) { throw 'No API key. Add your Anthropic API key in Settings > Analyst.' }
        $first = if ($Job.kind -eq 'review') {
            "Run a health review of this PC. Here is what SystemDash shows now:`n" + (Get-SdOverviewText $Ctx) + "`nInvestigate what matters, report findings, and propose fixes or runbooks."
        } else {
            $c = ''
            if ($Job.context) { $c = "`nThe person asked from this item on the dashboard: " + (Protect-SdText ([string]$Job.context)) }
            (Protect-SdText ([string]$Job.question)) + $c
        }
        $msgs = New-Object System.Collections.ArrayList
        [void]$msgs.Add(@{ role = 'user'; content = $first })
        Add-SdStep $Ctx $s $(if ($Job.kind -eq 'review') { 'Starting a health review' } else { 'Looking into it' })
        for ($turn = 0; $turn -lt 16; $turn++) {
            if ($Ctx.A.Cancel -or $Ctx.Shared.Halted -or $Ctx.Shared.Quit) { throw 'Stopped.' }
            $r = Invoke-SdClaude $Ctx $key $Job.model $msgs
            $s.calls++
            if ($r.usage) { $s.usage.input += [int]$r.usage.input_tokens; $s.usage.output += [int]$r.usage.output_tokens }
            [void]$msgs.Add(@{ role = 'assistant'; content = @($r.content) })
            $texts = @($r.content | Where-Object { $_.type -eq 'text' } | ForEach-Object { [string]$_.text })
            if ($texts.Count) { $s.answer = ($texts -join "`n").Trim() }
            $uses = @($r.content | Where-Object { $_.type -eq 'tool_use' })
            if ([string]$r.stop_reason -ne 'tool_use' -or -not $uses.Count) { break }
            $results = New-Object System.Collections.ArrayList
            foreach ($u in $uses) {
                if ($Ctx.A.Cancel -or $Ctx.Shared.Halted) { throw 'Stopped.' }
                if (@('get_overview', 'get_check', 'query_events', 'rerun_check', 'list_playbooks') -contains $u.name) { Add-SdStep $Ctx $s ('Reading: ' + ($u.name -replace '_', ' ') + $(if ($u.input.id) { ' ' + $u.input.id } elseif ($u.input.log) { ' ' + $u.input.log } else { '' })) }
                $out = ''; $isErr = $false
                try { $out = [string](Invoke-SdTool $Ctx $s $u.name $u.input) } catch { $out = 'Tool failed: ' + $_.Exception.Message; $isErr = $true }
                [void]$results.Add(@{ type = 'tool_result'; tool_use_id = $u.id; content = $out; is_error = $isErr })
            }
            [void]$msgs.Add(@{ role = 'user'; content = @($results) })
            if ($turn -eq 14) { [void]$msgs.Add(@{ role = 'user'; content = 'Tool budget reached. Finish now with your summary.' }) }
        }
        $s.status = 'done'
    } catch {
        $s.status = $(if ([string]$_.Exception.Message -eq 'Stopped.' -or $Ctx.A.Cancel) { 'stopped' } else { 'failed' })
        $s.error = [string]$_.Exception.Message
    } finally {
        $s.finished = (Get-Date).ToString('o')
        Save-SdSession $Ctx $s
    }
}
