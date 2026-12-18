<#
.SYNOPSIS
    SystemDash checks. Dot-sourced into the worker runspace only (never on the UI thread).
.DESCRIPTION
    Windows PowerShell 5.1, no admin, read-only. Every check is a function Get-SdCheck<Id> that takes the limits
    table and returns one result:

      id, title, facts (card lines), sections (kv lists and tables for the detail page), issues, unavailable

    Rows and table columns that hold identifying data (computer name, serial numbers, MAC and IP addresses) carry
    p = $true, so exports can hide them. Nothing here ever reads or returns a product key or a credential.
    A read that Windows refuses without admin is listed under "unavailable" as "Needs admin" and skipped: nothing
    here elevates, and nothing changes the machine.

    tools\Test-SdChecks.ps1 runs these on their own and prints what each one found, with timings.
#>

# ---------------------------------------------------------------- result helpers
function New-SdResult {
    param([string]$Id, [string]$Title)
    return [ordered]@{
        id = $Id; title = $Title
        facts = New-Object System.Collections.ArrayList
        sections = New-Object System.Collections.ArrayList
        issues = New-Object System.Collections.ArrayList
        unavailable = New-Object System.Collections.ArrayList
        extra = [ordered]@{}
    }
}
function New-SdRow {
    # l = label, v = value, c = hover-card key (formulas.js DEFS), p = identifying (hidden in exports)
    param([string]$Label, $Value, [string]$Calc = '', [switch]$Pii)
    $r = [ordered]@{ l = $Label; v = $(if ($null -eq $Value) { '' } else { [string]$Value }) }
    if ($Calc) { $r.c = $Calc }
    if ($Pii) { $r.p = $true }
    return $r
}
function Add-SdFact {
    param($Result, [string]$Label, $Value, [string]$Calc = '', [switch]$Pii)
    [void]$Result.facts.Add((New-SdRow $Label $Value $Calc -Pii:$Pii))
}
function Add-SdKv {
    param($Result, [string]$Title, $Rows)
    $list = @($Rows | Where-Object { $_ })
    if ($list.Count) { [void]$Result.sections.Add([ordered]@{ kind = 'kv'; title = $Title; rows = $list }) }
}
function New-SdCol {
    # k = key in each row, t = heading, n = numeric (sorts as a number), c = hover-card key, p = identifying,
    # copy = key of a command in the row: hovering the cell shows it, clicking copies it (the page never runs it)
    param([string]$Key, [string]$Title, [switch]$Num, [string]$Calc = '', [switch]$Pii, [string]$Copy = '')
    $c = [ordered]@{ k = $Key; t = $Title }
    if ($Copy) { $c.copy = $Copy }
    if ($Num) { $c.n = $true }
    if ($Calc) { $c.c = $Calc }
    if ($Pii) { $c.p = $true }
    return $c
}
function Add-SdTable {
    param($Result, [string]$Title, $Cols, $Rows, [string]$Note = '', [switch]$Filter)
    $t = [ordered]@{ kind = 'table'; title = $Title; cols = @($Cols); rows = @($Rows | Where-Object { $_ }) }
    if ($Note) { $t.note = $Note }
    if ($Filter) { $t.filter = $true }
    [void]$Result.sections.Add($t)
}
function Add-SdIssue {
    # sev: critical, warning or info. key: a stable name so the page can link and the summary can count.
    # ref: what the issue is about ('service:<name>', 'device:<name>'), so the page can find the app it belongs to.
    param($Result, [ValidateSet('critical', 'warning', 'info')][string]$Sev, [string]$Text, [string]$Hint = '', [string]$Calc = '', [string]$Ref = '')
    $i = [ordered]@{ sev = $Sev; text = $Text; check = $Result.id }
    if ($Hint) { $i.hint = $Hint }
    if ($Calc) { $i.c = $Calc }
    if ($Ref) { $i.ref = $Ref }
    [void]$Result.issues.Add($i)
}
function Add-SdUnavailable {
    param($Result, [string]$What, [string]$Why)
    [void]$Result.unavailable.Add([ordered]@{ what = $What; why = $Why })
}
function Test-SdDenied {
    # True when an error means "Windows refused this without admin".
    param($ErrorRecord)
    $e = $ErrorRecord.Exception
    while ($e) {
        if ($e -is [System.UnauthorizedAccessException]) { return $true }
        if ($e.Message -match 'Access (is )?denied|Zugriff verweigert|Acces refuse|0x80041003|0x80070005|requires elevation|administrator') { return $true }
        $e = $e.InnerException
    }
    if ([string]$ErrorRecord.FullyQualifiedErrorId -match 'AccessDenied|UnauthorizedAccess|HRESULT 0x80041003') { return $true }
    return $false
}
function Invoke-SdSafe {
    <# Runs a read. On refusal records "Needs admin"; on any other failure records "Not available" with the reason. #>
    param($Result, [string]$What, [scriptblock]$Block)
    try { return (& $Block) }
    catch {
        if (Test-SdDenied $_) { Add-SdUnavailable $Result $What 'Needs admin' }
        else { Add-SdUnavailable $Result $What ('Not available: ' + (($_.Exception.Message -split "`r?`n")[0])) }
        return $null
    }
}
function Get-SdCim {
    param([string]$Class, [string]$Namespace = 'root\cimv2', [string]$Filter = '', [string[]]$Property)
    $p = @{ ClassName = $Class; Namespace = $Namespace; ErrorAction = 'Stop'; OperationTimeoutSec = 30 }
    if ($Filter) { $p.Filter = $Filter }
    if ($Property) { $p.Property = $Property }
    return @(Get-CimInstance @p)
}

# ---------------------------------------------------------------- formatting
function Format-SdBytes {
    param($Bytes)
    if ($null -eq $Bytes -or [string]$Bytes -eq '') { return '' }
    $n = [double]$Bytes
    if ($n -ge 1TB) { return ('{0:N2} TB' -f ($n / 1TB)) }
    if ($n -ge 1GB) { return ('{0:N1} GB' -f ($n / 1GB)) }
    if ($n -ge 1MB) { return ('{0:N0} MB' -f ($n / 1MB)) }
    if ($n -ge 1KB) { return ('{0:N0} KB' -f ($n / 1KB)) }
    return ('{0:N0} B' -f $n)
}
function Format-SdDate {
    param($Date)
    if ($null -eq $Date -or [string]$Date -eq '') { return '' }
    try { return ([datetime]$Date).ToString('yyyy-MM-dd') } catch { return [string]$Date }
}
function Format-SdIso {
    param($Date)
    if ($null -eq $Date) { return '' }
    try { return ([datetime]$Date).ToUniversalTime().ToString('o') } catch { return '' }
}
function Format-SdSpan {
    param([TimeSpan]$Span)
    if ($Span.TotalDays -ge 1) { return ('{0}d {1}h {2}m' -f [int][Math]::Floor($Span.TotalDays), $Span.Hours, $Span.Minutes) }
    return ('{0}h {1}m' -f $Span.Hours, $Span.Minutes)
}
function ConvertFrom-SdDmtfOrDate {
    # Driver dates and install dates come in several shapes: DateTime, DMTF strings, yyyyMMdd.
    param($Value)
    if ($null -eq $Value) { return $null }
    if ($Value -is [datetime]) { return $Value }
    $s = [string]$Value
    if ($s -match '^\d{8}$') { try { return [datetime]::ParseExact($s, 'yyyyMMdd', [Globalization.CultureInfo]::InvariantCulture) } catch { return $null } }
    if ($s -match '^\d{14}\.') { try { return [Management.ManagementDateTimeConverter]::ToDateTime($s) } catch { return $null } }
    try { return [datetime]$s } catch { return $null }
}
function Get-SdFirstLine {
    param([string]$Text, [int]$Max = 220)
    $t = (([string]$Text) -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1)
    if (-not $t) { return '' }
    $t = $t.Trim()
    if ($t.Length -gt $Max) { $t = $t.Substring(0, $Max - 3) + '...' }
    return $t
}
function Get-SdRegValue {
    param([string]$Path, [string]$Name)
    try { $k = Get-ItemProperty -LiteralPath $Path -Name $Name -ErrorAction Stop; return $k.$Name } catch { return $null }
}

# ---------------------------------------------------------------- checks
function Get-SdCheckSystem {
    param($Limits)
    $r = New-SdResult 'system' 'Windows'
    $os = Invoke-SdSafe $r 'Operating system' { Get-SdCim Win32_OperatingSystem | Select-Object -First 1 }
    $cs = Invoke-SdSafe $r 'Computer' { Get-SdCim Win32_ComputerSystem | Select-Object -First 1 }
    $bios = Invoke-SdSafe $r 'BIOS' { Get-SdCim Win32_BIOS | Select-Object -First 1 }
    $board = Invoke-SdSafe $r 'Motherboard' { Get-SdCim Win32_BaseBoard | Select-Object -First 1 }
    $cv = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'
    $display = Get-SdRegValue $cv 'DisplayVersion'
    $ubr = Get-SdRegValue $cv 'UBR'
    $rows = @()
    if ($os) {
        $build = if ($null -ne $ubr) { '{0}.{1}' -f $os.BuildNumber, $ubr } else { [string]$os.BuildNumber }
        $up = (Get-Date) - $os.LastBootUpTime
        $r.extra.lastBoot = Format-SdIso $os.LastBootUpTime
        $r.extra.uptimeSec = [int]$up.TotalSeconds
        Add-SdFact $r 'Windows' (($os.Caption -replace '^Microsoft\s+', '') + $(if ($display) { " $display" } else { '' }))
        Add-SdFact $r 'Build' $build
        Add-SdFact $r 'Uptime' (Format-SdSpan $up) 'uptime'
        $rows += New-SdRow 'Edition' ($os.Caption -replace '^Microsoft\s+', '')
        $rows += New-SdRow 'Version' $display
        $rows += New-SdRow 'Build' $build
        $rows += New-SdRow 'Architecture' $os.OSArchitecture
        $rows += New-SdRow 'Installed' (Format-SdDate $os.InstallDate)
        $rows += New-SdRow 'Last boot' ([datetime]$os.LastBootUpTime).ToString('yyyy-MM-dd HH:mm')
        $rows += New-SdRow 'Uptime' (Format-SdSpan $up) 'uptime'
        $rows += New-SdRow 'Computer name' $os.CSName -Pii
        if ($up.TotalDays -ge $Limits.uptimeDays) { Add-SdIssue $r 'info' ('Up for {0} days without a restart.' -f [int]$up.TotalDays) 'Some updates and driver fixes only finish after a restart.' 'uptime' }
    }
    if ($cs) {
        $rows += New-SdRow 'Signed-in user' $cs.UserName -Pii
        $rows += New-SdRow 'Domain or workgroup' $(if ($cs.PartOfDomain) { $cs.Domain } else { $cs.Workgroup }) -Pii
    }
    Add-SdKv $r 'Windows' $rows

    $hw = @()
    if ($cs) { $hw += New-SdRow 'Maker' $cs.Manufacturer; $hw += New-SdRow 'Model' $cs.Model; $hw += New-SdRow 'Type' $(if ($cs.PCSystemType -eq 2) { 'Laptop or tablet' } elseif ($cs.PCSystemType -eq 1) { 'Desktop' } else { '' }) }
    if ($board) { $hw += New-SdRow 'Motherboard' (('{0} {1}' -f $board.Manufacturer, $board.Product).Trim()); $hw += New-SdRow 'Board serial' $board.SerialNumber -Pii }
    if ($bios) {
        $hw += New-SdRow 'BIOS' (('{0} {1}' -f $bios.Manufacturer, $bios.SMBIOSBIOSVersion).Trim())
        $hw += New-SdRow 'BIOS date' (Format-SdDate $bios.ReleaseDate)
        $hw += New-SdRow 'Serial number' $bios.SerialNumber -Pii
        if ($bios.ReleaseDate) {
            $age = ((Get-Date) - [datetime]$bios.ReleaseDate).TotalDays / 365.25
            if ($age -ge $Limits.biosYears) { Add-SdIssue $r 'info' ('BIOS is {0:N0} years old.' -f $age) 'Board makers fix stability, memory and CPU issues in BIOS updates. Check the maker''s support page.' }
        }
    }
    $sb = Get-SdRegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State' 'UEFISecureBootEnabled'
    $hw += New-SdRow 'Secure Boot' $(if ($null -eq $sb) { 'Not reported (legacy BIOS or not readable)' } elseif ($sb -eq 1) { 'On' } else { 'Off' }) 'secureboot'
    Add-SdKv $r 'This PC' $hw
    Add-SdUnavailable $r 'TPM details' 'Needs admin'

    # Activation: the license state only. The product key is never read or stored.
    $lic = Invoke-SdSafe $r 'Activation' {
        Get-SdCim SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND LicenseIsAddon=False AND PartialProductKey IS NOT NULL" -Property LicenseStatus, Name, Description | Select-Object -First 1
    }
    if ($lic) {
        $names = @{ 0 = 'Unlicensed'; 1 = 'Activated'; 2 = 'Grace period'; 3 = 'Grace period (hardware change)'; 4 = 'Grace period'; 5 = 'Notification mode'; 6 = 'Extended grace period' }
        $st = $names[[int]$lic.LicenseStatus]
        $chan = if ($lic.Description -match 'OEM') { 'OEM' } elseif ($lic.Description -match 'VOLUME') { 'Volume' } elseif ($lic.Description -match 'RETAIL') { 'Retail' } else { '' }
        Add-SdKv $r 'Activation' @((New-SdRow 'State' $st), (New-SdRow 'Channel' $chan))
        Add-SdFact $r 'Activation' $st
        if ([int]$lic.LicenseStatus -ne 1) { Add-SdIssue $r 'warning' "Windows is not activated ($st)." 'Settings > System > Activation shows what Windows needs.' }
    }

    # Restart pending (read-only registry checks)
    $why = @()
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $why += 'Windows servicing' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $why += 'Windows Update' }
    $pfro = Get-SdRegValue 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' 'PendingFileRenameOperations'
    $r.extra.rebootPending = [bool]$why.Count
    $restartRow = if ($why.Count) { 'Yes: ' + ($why -join ', ') } elseif ($pfro) { 'Files waiting to be replaced (usually harmless)' } else { 'No' }
    Add-SdKv $r 'Restart' @((New-SdRow 'Restart pending' $restartRow 'reboot'))
    if ($why.Count) { Add-SdIssue $r 'warning' ('A restart is pending (' + ($why -join ', ') + ').') 'Restart to finish installing updates.' 'reboot' }
    return $r
}

function Get-SdCheckCpu {
    param($Limits)
    $r = New-SdResult 'cpu' 'CPU'
    $cpus = Invoke-SdSafe $r 'Processor' { Get-SdCim Win32_Processor }
    $tables = @()
    foreach ($c in @($cpus)) {
        $name = ([string]$c.Name).Trim() -replace '\s+', ' '
        Add-SdFact $r 'Model' $name
        Add-SdFact $r 'Cores' ('{0} cores, {1} threads' -f $c.NumberOfCores, $c.NumberOfLogicalProcessors)
        Add-SdFact $r 'Base clock' ('{0:N2} GHz' -f ($c.MaxClockSpeed / 1000)) 'baseclock'
        $r.extra.baseMHz = [int]$c.MaxClockSpeed
        $r.extra.threads = [int]$c.NumberOfLogicalProcessors
        Add-SdKv $r 'Processor' @(
            (New-SdRow 'Model' $name),
            (New-SdRow 'Maker' $c.Manufacturer),
            (New-SdRow 'Cores' $c.NumberOfCores),
            (New-SdRow 'Logical processors' $c.NumberOfLogicalProcessors 'threads'),
            (New-SdRow 'Base clock' ('{0:N2} GHz' -f ($c.MaxClockSpeed / 1000)) 'baseclock'),
            (New-SdRow 'Clock now (WMI)' ('{0:N2} GHz' -f ($c.CurrentClockSpeed / 1000)) 'curclock'),
            (New-SdRow 'L2 cache' (Format-SdBytes ([double]$c.L2CacheSize * 1KB))),
            (New-SdRow 'L3 cache' (Format-SdBytes ([double]$c.L3CacheSize * 1KB))),
            (New-SdRow 'Socket' $c.SocketDesignation),
            (New-SdRow 'Virtualization in firmware' $(if ($c.VirtualizationFirmwareEnabled) { 'On' } else { 'Off or in use by Hyper-V' }) 'virt'),
            (New-SdRow 'Load when checked' ('{0}%' -f $c.LoadPercentage) 'cpuload')
        )
    }
    Add-SdUnavailable $r 'Temperatures and voltages' 'Not exposed by Windows without admin or vendor tools'
    return $r
}

function Get-SdCheckMemory {
    param($Limits)
    $r = New-SdResult 'memory' 'Memory'
    $os = Invoke-SdSafe $r 'Memory use' { Get-SdCim Win32_OperatingSystem | Select-Object -First 1 }
    $sticks = Invoke-SdSafe $r 'Memory modules' { Get-SdCim Win32_PhysicalMemory }
    $arr = Invoke-SdSafe $r 'Memory slots' { Get-SdCim Win32_PhysicalMemoryArray }
    $total = 0
    foreach ($s in @($sticks)) { $total += [double]$s.Capacity }
    $slots = 0; foreach ($a in @($arr)) { $slots += [int]$a.MemoryDevices }
    if ($os) {
        $tot = [double]$os.TotalVisibleMemorySize * 1KB; $free = [double]$os.FreePhysicalMemory * 1KB
        $usedPct = if ($tot) { [int](100 * ($tot - $free) / $tot) } else { 0 }
        $cTot = [double]$os.TotalVirtualMemorySize * 1KB; $cFree = [double]$os.FreeVirtualMemory * 1KB
        $r.extra.totalBytes = $tot
        Add-SdFact $r 'Installed' $(if ($total) { Format-SdBytes $total } else { Format-SdBytes $tot })
        Add-SdFact $r 'In use when checked' ('{0}%' -f $usedPct) 'memuse'
        Add-SdKv $r 'Use' @(
            (New-SdRow 'Installed' (Format-SdBytes $total)),
            (New-SdRow 'Usable by Windows' (Format-SdBytes $tot) 'memusable'),
            (New-SdRow 'In use' ('{0} ({1}%)' -f (Format-SdBytes ($tot - $free)), $usedPct) 'memuse'),
            (New-SdRow 'Committed' ('{0} of {1}' -f (Format-SdBytes ($cTot - $cFree)), (Format-SdBytes $cTot)) 'commit'),
            (New-SdRow 'Slots used' $(if ($slots) { '{0} of {1}' -f @($sticks).Count, $slots } else { @($sticks).Count }))
        )
        if ($usedPct -ge $Limits.memPct) { Add-SdIssue $r 'warning' ("Memory was $usedPct% full when checked.") 'Close programs you do not need, or look at what uses memory in Task Manager.' 'memuse' }
    }
    $types = @{ 20 = 'DDR'; 21 = 'DDR2'; 24 = 'DDR3'; 26 = 'DDR4'; 34 = 'DDR5'; 35 = 'LPDDR5' }
    $rows = foreach ($s in @($sticks)) {
        $rated = [int]$s.Speed; $conf = [int]$s.ConfiguredClockSpeed
        if ($rated -and $conf -and $conf -lt ($rated * 0.95)) {
            Add-SdIssue $r 'info' ('{0} runs at {1} MT/s; it is rated {2} MT/s.' -f $s.DeviceLocator, $conf, $rated) 'Often an XMP/EXPO profile that is off in the BIOS. Leaving it off is the stable choice.' 'memspeed'
        }
        [ordered]@{ slot = ([string]$s.DeviceLocator).Trim(); bank = ([string]$s.BankLabel).Trim(); size = Format-SdBytes $s.Capacity; sizeN = [double]$s.Capacity
                    type = $types[[int]$s.SMBIOSMemoryType]; rated = $rated; conf = $conf; maker = ([string]$s.Manufacturer).Trim(); part = ([string]$s.PartNumber).Trim(); serial = ([string]$s.SerialNumber).Trim() }
    }
    $rows = @($rows)
    $sizes = @($rows | ForEach-Object { $_.sizeN } | Sort-Object -Unique)
    $parts = @($rows | ForEach-Object { $_.part } | Sort-Object -Unique)
    if (@($rows).Count -gt 1 -and ($sizes.Count -gt 1 -or $parts.Count -gt 1)) { Add-SdIssue $r 'info' 'The memory modules are not all the same (size or part number).' 'Mixed kits work, but are more likely to be unstable at rated speeds.' }
    if (@($rows).Count) {
        Add-SdFact $r 'Speed' ('{0} MT/s' -f ($rows[0].conf, $rows[0].rated | Where-Object { $_ } | Select-Object -First 1)) 'memspeed'
        Add-SdTable $r 'Modules' @((New-SdCol 'slot' 'Slot'), (New-SdCol 'size' 'Size'), (New-SdCol 'type' 'Type'), (New-SdCol 'conf' 'Running at (MT/s)' -Num -Calc 'memspeed'), (New-SdCol 'rated' 'Rated (MT/s)' -Num -Calc 'memspeed'), (New-SdCol 'maker' 'Maker'), (New-SdCol 'part' 'Part number'), (New-SdCol 'serial' 'Serial' -Pii)) $rows
    }
    $pf = Invoke-SdSafe $r 'Page file' { Get-SdCim Win32_PageFileUsage }
    if (@($pf).Count) {
        Add-SdTable $r 'Page file' @((New-SdCol 'name' 'File'), (New-SdCol 'size' 'Size (MB)' -Num), (New-SdCol 'use' 'In use (MB)' -Num), (New-SdCol 'peak' 'Peak (MB)' -Num -Calc 'pagepeak')) @(
            foreach ($p in @($pf)) { [ordered]@{ name = $p.Name; size = [int]$p.AllocatedBaseSize; use = [int]$p.CurrentUsage; peak = [int]$p.PeakUsage } })
    }
    return $r
}

function Get-SdCheckStorage {
    param($Limits)
    $r = New-SdResult 'storage' 'Storage'
    $vols = Invoke-SdSafe $r 'Drives' { Get-SdCim Win32_LogicalDisk -Filter 'DriveType=3' }
    $vrows = foreach ($v in @($vols)) {
        $size = [double]$v.Size; $free = [double]$v.FreeSpace
        $pct = if ($size) { [Math]::Round(100 * $free / $size, 1) } else { 0 }
        if ($size) {
            if ($pct -lt $Limits.diskCritPct) { Add-SdIssue $r 'critical' ('{0} is almost full: {1}% free ({2}).' -f $v.DeviceID, $pct, (Format-SdBytes $free)) 'Windows needs free space for updates, the page file and temporary files.' 'freepct' }
            elseif ($pct -lt $Limits.diskWarnPct) { Add-SdIssue $r 'warning' ('{0} is getting full: {1}% free ({2}).' -f $v.DeviceID, $pct, (Format-SdBytes $free)) '' 'freepct' }
        }
        [ordered]@{ drive = $v.DeviceID; label = $v.VolumeName; fs = $v.FileSystem; size = Format-SdBytes $size; sizeN = $size; free = Format-SdBytes $free; freePct = $pct }
    }
    $vrows = @($vrows)
    if ($vrows.Count) {
        $sys = $vrows | Where-Object { $_.drive -eq $env:SystemDrive } | Select-Object -First 1
        if ($sys) { Add-SdFact $r ('{0} free' -f $sys.drive) ('{0} ({1}%)' -f $sys.free, $sys.freePct) 'freepct' }
        Add-SdFact $r 'Drives' $vrows.Count
        Add-SdTable $r 'Drives' @((New-SdCol 'drive' 'Drive'), (New-SdCol 'label' 'Label'), (New-SdCol 'fs' 'File system'), (New-SdCol 'size' 'Size'), (New-SdCol 'free' 'Free'), (New-SdCol 'freePct' 'Free %' -Num -Calc 'freepct')) $vrows
        $r.extra.drives = @($vrows | ForEach-Object { [ordered]@{ drive = $_.drive; freePct = $_.freePct; size = $_.sizeN } })
    }
    $disks = Invoke-SdSafe $r 'Physical disks' { @(Get-PhysicalDisk -ErrorAction Stop) }
    $drows = foreach ($d in @($disks)) {
        $health = [string]$d.HealthStatus
        if ($health -and $health -ne 'Healthy') { Add-SdIssue $r 'critical' ('{0} reports its health as {1}.' -f $d.FriendlyName, $health) 'Back up anything on it you care about, then check it with the maker''s tool.' 'diskhealth' }
        [ordered]@{ name = $d.FriendlyName; media = [string]$d.MediaType; bus = [string]$d.BusType; size = Format-SdBytes $d.Size; health = $health; status = (@($d.OperationalStatus) -join ', '); serial = ([string]$d.SerialNumber).Trim() }
    }
    if (@($drows).Count) {
        Add-SdFact $r 'Disk health' $(if (@($drows | Where-Object { $_.health -ne 'Healthy' }).Count) { 'Problem reported' } else { 'All healthy' }) 'diskhealth'
        Add-SdTable $r 'Physical disks' @((New-SdCol 'name' 'Disk'), (New-SdCol 'media' 'Type'), (New-SdCol 'bus' 'Bus'), (New-SdCol 'size' 'Size'), (New-SdCol 'health' 'Health' -Calc 'diskhealth'), (New-SdCol 'status' 'Status'), (New-SdCol 'serial' 'Serial' -Pii)) $drows
    }
    # Wear, temperature and SMART: Windows only answers these for admins. Try once; if refused, say so.
    $rel = $null
    try { $rel = @($disks | Get-StorageReliabilityCounter -ErrorAction Stop) } catch { if (Test-SdDenied $_) { Add-SdUnavailable $r 'Disk wear, temperature and error counts' 'Needs admin' } else { Add-SdUnavailable $r 'Disk wear, temperature and error counts' 'Not available' } }
    if ($rel -and @($rel | Where-Object { $null -ne $_.Temperature -or $null -ne $_.Wear }).Count) {
        $i = 0
        Add-SdTable $r 'Disk wear and temperature' @((New-SdCol 'disk' 'Disk'), (New-SdCol 'temp' 'Temperature (C)' -Num), (New-SdCol 'wear' 'Wear %' -Num -Calc 'wear'), (New-SdCol 'rerr' 'Read errors' -Num), (New-SdCol 'hours' 'Power-on hours' -Num)) @(
            foreach ($x in $rel) { [ordered]@{ disk = @($disks)[$i].FriendlyName; temp = $x.Temperature; wear = $x.Wear; rerr = $x.ReadErrorsTotal; hours = $x.PowerOnHours }; $i++ })
    } elseif ($rel -and -not @($r.unavailable | Where-Object { $_.what -like 'Disk wear*' }).Count) {
        Add-SdUnavailable $r 'Disk wear, temperature and error counts' 'Needs admin'
    }
    $fp = $null
    try { $fp = @(Get-SdCim MSStorageDriver_FailurePredictStatus -Namespace 'root\wmi') } catch { if (Test-SdDenied $_) { Add-SdUnavailable $r 'SMART failure prediction' 'Needs admin' } else { Add-SdUnavailable $r 'SMART failure prediction' 'Not reported by these disks' } }
    foreach ($f in @($fp)) { if ($f.PredictFailure) { Add-SdIssue $r 'critical' 'A disk''s SMART data predicts it will fail.' 'Back up now.' 'smart' } }
    return $r
}

function Get-SdCheckGpu {
    param($Limits)
    $r = New-SdResult 'gpu' 'Graphics'
    $gpus = Invoke-SdSafe $r 'Graphics adapters' { Get-SdCim Win32_VideoController }
    # AdapterRAM stops at 4 GB; the driver's registry entry has the real size (readable without admin).
    $vram = @{}
    try {
        Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction Stop | ForEach-Object {
            $p = Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue
            if ($p -and $p.DriverDesc) {
                $q = $p.'HardwareInformation.qwMemorySize'
                # a QWORD on most drivers, 8 raw bytes on some
                if ($q -is [byte[]] -and $q.Length -ge 8) { $vram[[string]$p.DriverDesc] = [double][BitConverter]::ToUInt64($q, 0) }
                elseif ($q) { try { $vram[[string]$p.DriverDesc] = [double]([uint64]$q) } catch { } }
            }
        }
    } catch { }
    $rows = foreach ($g in @($gpus)) {
        $mem = if ($vram.ContainsKey([string]$g.Name)) { $vram[[string]$g.Name] } else { [double]$g.AdapterRAM }
        $dd = ConvertFrom-SdDmtfOrDate $g.DriverDate
        if ($g.Status -and $g.Status -ne 'OK') { Add-SdIssue $r 'warning' ('{0} reports status {1}.' -f $g.Name, $g.Status) '' }
        if ($dd -and ((Get-Date) - $dd).TotalDays / 365.25 -ge $Limits.driverYears -and $g.Name -notmatch 'Basic Display|Remote|Virtual') { Add-SdIssue $r 'info' ('The {0} driver is from {1}.' -f $g.Name, $dd.ToString('yyyy-MM')) 'Graphics drivers get frequent stability fixes.' }
        [ordered]@{ name = $g.Name; driver = $g.DriverVersion; date = Format-SdDate $dd; vram = Format-SdBytes $mem
                    mode = $(if ($g.CurrentHorizontalResolution) { '{0} x {1} @ {2} Hz' -f $g.CurrentHorizontalResolution, $g.CurrentVerticalResolution, $g.CurrentRefreshRate } else { '' }); status = $g.Status }
    }
    $rows = @($rows)
    if ($rows.Count) {
        $main = $rows | Where-Object { $_.mode } | Select-Object -First 1; if (-not $main) { $main = $rows[0] }
        Add-SdFact $r 'Adapter' $main.name
        Add-SdFact $r 'Driver' ('{0} ({1})' -f $main.driver, $main.date)
        if ($main.vram) { Add-SdFact $r 'Video memory' $main.vram }
        Add-SdTable $r 'Adapters' @((New-SdCol 'name' 'Adapter'), (New-SdCol 'driver' 'Driver'), (New-SdCol 'date' 'Driver date'), (New-SdCol 'vram' 'Video memory'), (New-SdCol 'mode' 'Display mode'), (New-SdCol 'status' 'Status')) $rows
    }
    $mons = $null
    try { $mons = @(Get-SdCim WmiMonitorID -Namespace 'root\wmi') } catch { }
    if (@($mons).Count) {
        $dec = { param($a) (-join (@($a) | Where-Object { $_ -gt 0 } | ForEach-Object { [char]$_ })).Trim() }
        Add-SdTable $r 'Monitors' @((New-SdCol 'name' 'Monitor'), (New-SdCol 'maker' 'Maker code'), (New-SdCol 'year' 'Year' -Num), (New-SdCol 'serial' 'Serial' -Pii)) @(
            foreach ($m in $mons) { [ordered]@{ name = (& $dec $m.UserFriendlyName); maker = (& $dec $m.ManufacturerName); year = $m.YearOfManufacture; serial = (& $dec $m.SerialNumberID) } })
    }
    Add-SdUnavailable $r 'GPU temperature and clocks' 'Not exposed by Windows without vendor tools'
    return $r
}

function Get-SdCheckNetwork {
    param($Limits)
    $r = New-SdResult 'network' 'Network'
    $ads = Invoke-SdSafe $r 'Network adapters' { @(Get-NetAdapter -ErrorAction Stop) }
    $cfg = Invoke-SdSafe $r 'IP configuration' { @(Get-NetIPConfiguration -ErrorAction Stop) }
    $byIdx = @{}; foreach ($c in @($cfg)) { $byIdx[[int]$c.InterfaceIndex] = $c }
    $rows = foreach ($a in @($ads)) {
        $c = $byIdx[[int]$a.ifIndex]
        $ip4 = if ($c) { (@($c.IPv4Address | ForEach-Object { $_.IPAddress }) -join ', ') } else { '' }
        $gw = if ($c -and $c.IPv4DefaultGateway) { (@($c.IPv4DefaultGateway | ForEach-Object { $_.NextHop }) -join ', ') } else { '' }
        $dns = if ($c -and $c.DNSServer) { (@($c.DNSServer | Where-Object { $_.AddressFamily -eq 2 } | ForEach-Object { $_.ServerAddresses }) -join ', ') } else { '' }
        [ordered]@{ name = $a.Name; desc = $a.InterfaceDescription; status = [string]$a.Status; speed = [string]$a.LinkSpeed; virtual = $(if ($a.Virtual -or $a.InterfaceDescription -match 'Virtual|Hyper-V|VPN|TAP|Loopback|Bluetooth') { 'Yes' } else { 'No' })
                    mac = $a.MacAddress; ip = $ip4; gateway = $gw; dns = $dns }
    }
    $rows = @($rows)
    $up = @($rows | Where-Object { $_.status -eq 'Up' -and $_.virtual -eq 'No' })
    if ($rows.Count) {
        Add-SdFact $r 'Connected' $(if ($up.Count) { ($up | ForEach-Object { '{0} ({1})' -f $_.name, $_.speed }) -join ', ' } else { 'None' })
        if (-not $up.Count) { Add-SdIssue $r 'warning' 'No physical network adapter is connected.' '' }
        Add-SdTable $r 'Adapters' @((New-SdCol 'name' 'Name'), (New-SdCol 'desc' 'Adapter'), (New-SdCol 'status' 'Status'), (New-SdCol 'speed' 'Link speed' -Calc 'linkspeed'), (New-SdCol 'virtual' 'Virtual'), (New-SdCol 'ip' 'IPv4' -Pii), (New-SdCol 'gateway' 'Gateway' -Pii), (New-SdCol 'dns' 'DNS' -Pii), (New-SdCol 'mac' 'MAC' -Pii)) $rows
    }
    # Wi-Fi: netsh answers without admin (newer Windows may want Location turned on).
    try {
        $w = & netsh.exe wlan show interfaces 2>$null
        if ($LASTEXITCODE -eq 0 -and $w) {
            $get = { param($k) $l = $w | Where-Object { $_ -match ('^\s*' + $k + '\s*:') } | Select-Object -First 1; if ($l) { ($l -split ':', 2)[1].Trim() } else { '' } }
            $ssid = & $get 'SSID'
            if ($ssid) {
                $sig = & $get 'Signal'
                Add-SdKv $r 'Wi-Fi' @((New-SdRow 'Network' $ssid -Pii), (New-SdRow 'Signal' $sig 'wifisignal'), (New-SdRow 'Radio' (& $get 'Radio type')), (New-SdRow 'Band' (& $get 'Band')), (New-SdRow 'Receive rate (Mbps)' (& $get 'Receive rate \(Mbps\)')))
                if ($sig -match '(\d+)%' -and [int]$Matches[1] -lt $Limits.wifiPct) { Add-SdIssue $r 'info' ("Wi-Fi signal is weak ($sig).") '' 'wifisignal' }
            }
        }
    } catch { }
    return $r
}

function Get-SdCheckBattery {
    param($Limits)
    $r = New-SdResult 'battery' 'Battery'
    $b = Invoke-SdSafe $r 'Battery' { Get-SdCim Win32_Battery }
    $r.extra.present = [bool]@($b).Count
    if (-not @($b).Count) { Add-SdFact $r 'Battery' 'None (desktop)'; return $r }
    $b0 = @($b)[0]
    $status = @{ 1 = 'Discharging'; 2 = 'On AC power'; 3 = 'Fully charged'; 4 = 'Low'; 5 = 'Critical'; 6 = 'Charging'; 7 = 'Charging (high)'; 8 = 'Charging (low)'; 9 = 'Charging (critical)'; 10 = 'Undefined'; 11 = 'Partially charged' }
    Add-SdFact $r 'Charge' ('{0}%' -f $b0.EstimatedChargeRemaining)
    Add-SdFact $r 'Status' $status[[int]$b0.BatteryStatus]
    $rows = @((New-SdRow 'Charge' ('{0}%' -f $b0.EstimatedChargeRemaining)), (New-SdRow 'Status' $status[[int]$b0.BatteryStatus]), (New-SdRow 'Name' $b0.Name))
    if ($b0.EstimatedRunTime -and $b0.EstimatedRunTime -lt 71582788) { $rows += New-SdRow 'Time left (estimate)' ('{0}h {1:00}m' -f [int][Math]::Floor($b0.EstimatedRunTime / 60), ($b0.EstimatedRunTime % 60)) }
    $design = $null; $full = $null; $cycles = $null
    try { $design = (@(Get-SdCim BatteryStaticData -Namespace 'root\wmi') | Select-Object -First 1).DesignedCapacity } catch { if (Test-SdDenied $_) { Add-SdUnavailable $r 'Design capacity' 'Needs admin' } }
    try { $full = (@(Get-SdCim BatteryFullChargedCapacity -Namespace 'root\wmi') | Select-Object -First 1).FullChargedCapacity } catch { if (Test-SdDenied $_) { Add-SdUnavailable $r 'Full-charge capacity' 'Needs admin' } }
    try { $cycles = (@(Get-SdCim BatteryCycleCount -Namespace 'root\wmi') | Select-Object -First 1).CycleCount } catch { }
    if ($design -and $full) {
        $wear = [Math]::Max(0, [Math]::Round(100 * (1 - $full / $design), 1))
        $rows += New-SdRow 'Design capacity' ('{0:N0} mWh' -f $design)
        $rows += New-SdRow 'Full charge now' ('{0:N0} mWh' -f $full)
        $rows += New-SdRow 'Wear' ('{0}%' -f $wear) 'batwear'
        Add-SdFact $r 'Wear' ('{0}%' -f $wear) 'batwear'
        if ($wear -ge $Limits.batteryWearPct) { Add-SdIssue $r 'warning' ("The battery has lost $wear% of its design capacity.") 'It will run for noticeably less time than when new.' 'batwear' }
    } elseif (-not @($r.unavailable).Count) { Add-SdUnavailable $r 'Battery wear' 'Not reported by this battery' }
    if ($cycles) { $rows += New-SdRow 'Charge cycles' $cycles }
    Add-SdKv $r 'Battery' $rows
    return $r
}

function Get-SdCheckUpdates {
    param($Limits)
    $r = New-SdResult 'updates' 'Windows Update'
    $hist = $null
    try {
        $session = New-Object -ComObject 'Microsoft.Update.Session'
        $searcher = $session.CreateUpdateSearcher()
        $count = $searcher.GetTotalHistoryCount()
        if ($count -gt 0) { $hist = @($searcher.QueryHistory(0, [Math]::Min($count, 60))) }
    } catch { if (Test-SdDenied $_) { Add-SdUnavailable $r 'Windows Update history' 'Needs admin' } else { Add-SdUnavailable $r 'Windows Update history' 'Not available' } }
    $codes = @{ 0 = 'Not started'; 1 = 'In progress'; 2 = 'Succeeded'; 3 = 'Succeeded with errors'; 4 = 'Failed'; 5 = 'Cancelled' }
    $rows = foreach ($h in @($hist)) {
        if (-not $h.Title) { continue }
        [ordered]@{ date = ([datetime]$h.Date).ToLocalTime().ToString('yyyy-MM-dd HH:mm'); title = $h.Title; result = $codes[[int]$h.ResultCode]; code = $(if ($h.HResult) { '0x{0:X8}' -f $h.HResult } else { '' }); op = $(if ($h.Operation -eq 2) { 'Uninstall' } else { 'Install' }) }
    }
    $rows = @($rows)
    $ok = @($rows | Where-Object { $_.result -like 'Succeeded*' } | Sort-Object { $_.date } -Descending)
    $recentFail = @($rows | Where-Object { $_.result -eq 'Failed' -and [datetime]$_.date -gt (Get-Date).AddDays(-30) })
    if ($ok.Count) {
        Add-SdFact $r 'Last update installed' $ok[0].date.Substring(0, 10)
        $days = ((Get-Date) - [datetime]$ok[0].date).TotalDays
        if ($days -gt $Limits.updateDays) { Add-SdIssue $r 'warning' ('No update has installed in {0} days.' -f [int]$days) 'Open Settings > Windows Update to see why.' }
    } elseif ($rows.Count) { Add-SdFact $r 'Last update installed' 'None found' }
    # This month's security update: Patch Tuesday is the second Tuesday. A week after it, a cumulative update should be in.
    $now = Get-Date
    $pt = $null
    foreach ($m in @($now, $now.AddMonths(-1))) {
        $d = Get-Date -Year $m.Year -Month $m.Month -Day 1 -Hour 0 -Minute 0 -Second 0
        while ($d.DayOfWeek -ne 'Tuesday') { $d = $d.AddDays(1) }
        $d = $d.AddDays(7)
        if ($d -le $now) { $pt = $d; break }
    }
    $cu = @($rows | Where-Object { $_.result -like 'Succeeded*' -and $_.title -match 'Cumulative Update' -and $_.title -notmatch '\.NET|Preview' } | Sort-Object { $_.date } -Descending) | Select-Object -First 1
    if ($pt -and $rows.Count) {
        $r.extra.patchTuesday = $pt.ToString('yyyy-MM-dd')
        Add-SdFact $r 'Last security update' $(if ($cu) { $cu.date.Substring(0, 10) } else { 'None found' }) 'patchtuesday'
        if (($now - $pt).TotalDays -ge $Limits.patchGraceDays -and (-not $cu -or [datetime]$cu.date -lt $pt)) {
            Add-SdIssue $r 'warning' ('Windows has not installed this month''s security update (Patch Tuesday was {0}).' -f $pt.ToString('MMM d')) 'Open Settings > Windows Update and install the latest cumulative update.' 'patchtuesday'
        }
    }
    if ($recentFail.Count) {
        $titles = @($recentFail | ForEach-Object { $_.title } | Sort-Object -Unique)
        Add-SdIssue $r 'warning' ('{0} update install(s) failed in the last 30 days.' -f $recentFail.Count) ('Failed: ' + (($titles | Select-Object -First 3) -join '; '))
    }
    Add-SdFact $r 'Failures (30 days)' $recentFail.Count
    if ($rows.Count) { Add-SdTable $r 'Update history (latest 60)' @((New-SdCol 'date' 'When'), (New-SdCol 'title' 'Update'), (New-SdCol 'op' 'Action'), (New-SdCol 'result' 'Result'), (New-SdCol 'code' 'Error code')) $rows -Filter }
    $hf = Invoke-SdSafe $r 'Installed hotfixes' { Get-SdCim Win32_QuickFixEngineering }
    if (@($hf).Count) {
        Add-SdTable $r 'Installed hotfixes' @((New-SdCol 'id' 'KB'), (New-SdCol 'desc' 'Kind'), (New-SdCol 'date' 'Installed')) @(
            foreach ($x in @($hf)) { [ordered]@{ id = $x.HotFixID; desc = $x.Description; date = $(try { ([datetime]$x.InstalledOn).ToString('yyyy-MM-dd') } catch { '' }) } }) -Filter
    }
    return $r
}

function Get-SdCheckStartup {
    param($Limits)
    $r = New-SdResult 'startup' 'Startup apps'
    $list = New-Object System.Collections.ArrayList
    $approved = @{}
    foreach ($ap in @('HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run32', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder', 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder')) {
        try {
            $k = Get-Item -LiteralPath $ap -ErrorAction Stop
            foreach ($n in $k.GetValueNames()) { $v = $k.GetValue($n); if ($v -is [byte[]] -and $v.Length) { $approved[$n] = (($v[0] -band 1) -eq 0) } }
        } catch { }
    }
    $runKeys = @(
        @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'; S = 'You (registry)' },
        @{ P = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; S = 'All users (registry)' },
        @{ P = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run'; S = 'All users (registry, 32-bit)' },
        @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\RunOnce'; S = 'You (run once)' },
        @{ P = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce'; S = 'All users (run once)' }
    )
    foreach ($rk in $runKeys) {
        try {
            $k = Get-Item -LiteralPath $rk.P -ErrorAction Stop
            foreach ($n in $k.GetValueNames()) {
                if (-not $n) { continue }
                $on = if ($approved.ContainsKey($n)) { $approved[$n] } else { $true }
                [void]$list.Add([ordered]@{ name = $n; where = $rk.S; command = [string]$k.GetValue($n); enabled = $(if ($on) { 'Yes' } else { 'No' }) })
            }
        } catch { }
    }
    foreach ($sf in @(@{ P = [Environment]::GetFolderPath('Startup'); S = 'You (Startup folder)' }, @{ P = [Environment]::GetFolderPath('CommonStartup'); S = 'All users (Startup folder)' })) {
        if ($sf.P -and (Test-Path -LiteralPath $sf.P)) {
            foreach ($f in @(Get-ChildItem -LiteralPath $sf.P -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne 'desktop.ini' })) {
                $on = if ($approved.ContainsKey($f.Name)) { $approved[$f.Name] } else { $true }
                [void]$list.Add([ordered]@{ name = $f.BaseName; where = $sf.S; command = $f.FullName; enabled = $(if ($on) { 'Yes' } else { 'No' }) })
            }
        }
    }
    # Scheduled tasks that start at log-on or boot, outside \Microsoft\. Some tasks are hidden from normal users.
    $tasks = $null
    try { $tasks = @(Get-ScheduledTask -ErrorAction Stop | Where-Object { $_.TaskPath -notlike '\Microsoft\*' -and $_.State -ne 'Disabled' }) } catch { Add-SdUnavailable $r 'Scheduled tasks' 'Not available' }
    foreach ($t in @($tasks)) {
        $trig = @($t.Triggers | ForEach-Object { $_.CimClass.CimClassName })
        if ($trig -match 'MSFT_TaskLogonTrigger|MSFT_TaskBootTrigger') {
            $act = @($t.Actions | ForEach-Object { ('{0} {1}' -f $_.Execute, $_.Arguments).Trim() }) -join '; '
            [void]$list.Add([ordered]@{ name = $t.TaskName; where = $(if ($trig -match 'Boot') { 'Scheduled task (at boot)' } else { 'Scheduled task (at log-on)' }); command = $act; enabled = 'Yes' })
        }
    }
    $on = @($list | Where-Object { $_.enabled -eq 'Yes' })
    Add-SdFact $r 'Start with Windows' ('{0} on, {1} off' -f $on.Count, ($list.Count - $on.Count)) 'startupcount'
    if ($on.Count -gt $Limits.startupCount) { Add-SdIssue $r 'info' ('{0} apps and tasks start with Windows.' -f $on.Count) 'Turning off ones you do not need (Task Manager > Startup apps) speeds up sign-in.' 'startupcount' }
    Add-SdTable $r 'Starts with Windows' @((New-SdCol 'name' 'Name'), (New-SdCol 'enabled' 'On'), (New-SdCol 'where' 'From'), (New-SdCol 'command' 'Command')) @($list) -Filter -Note 'Read only. To turn one off, use Task Manager > Startup apps.'
    Add-SdUnavailable $r 'Tasks of other users and hidden system tasks' 'Needs admin'
    return $r
}

function Get-SdCheckServices {
    param($Limits)
    $r = New-SdResult 'services' 'Services'
    $svcs = Invoke-SdSafe $r 'Services' { Get-SdCim Win32_Service -Property Name, DisplayName, StartMode, State, ExitCode, DelayedAutoStart, PathName }
    $stopped = foreach ($s in @($svcs)) {
        if ($s.StartMode -ne 'Auto' -or $s.State -eq 'Running') { continue }
        # Trigger-start services stop on their own when idle; that is normal.
        $trig = Test-Path -LiteralPath ('HKLM:\SYSTEM\CurrentControlSet\Services\{0}\TriggerInfo' -f $s.Name)
        $failed = [int]$s.ExitCode -ne 0 -and [int]$s.ExitCode -ne 1077
        [ordered]@{ name = $s.DisplayName; svc = $s.Name; state = $s.State; trigger = $(if ($trig) { 'Yes' } else { 'No' }); delayed = $(if ($s.DelayedAutoStart) { 'Yes' } else { 'No' }); exit = [int]$s.ExitCode; failed = $(if ($failed) { 'Yes' } else { 'No' }); path = [string]$s.PathName }
    }
    $stopped = @($stopped)
    $bad = @($stopped | Where-Object { $_.failed -eq 'Yes' -and $_.trigger -eq 'No' })
    foreach ($b in $bad) { Add-SdIssue $r 'warning' ('{0} is set to start automatically but stopped with error {1}.' -f $b.name, $b.exit) 'Look for the matching error in the event log (Recent errors page).' 'svcexit' ('service:' + $b.svc) }
    Add-SdFact $r 'Services' ('{0} total, {1} running' -f @($svcs).Count, @($svcs | Where-Object { $_.State -eq 'Running' }).Count)
    Add-SdFact $r 'Automatic but stopped' $stopped.Count 'svcstopped'
    Add-SdTable $r 'Automatic services that are not running' @((New-SdCol 'name' 'Service'), (New-SdCol 'svc' 'Name'), (New-SdCol 'state' 'State'), (New-SdCol 'trigger' 'Trigger start' -Calc 'svctrigger'), (New-SdCol 'delayed' 'Delayed'), (New-SdCol 'exit' 'Exit code' -Num -Calc 'svcexit'), (New-SdCol 'failed' 'Failed')) $stopped -Filter -Note 'Trigger-start services stop on their own when idle, which is normal.'
    return $r
}

function Get-SdEvents {
    # One event-log read, newest first. Never the Security log (needs admin).
    param([hashtable]$Filter, [int]$Max = 200)
    try { return @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $Max -ErrorAction Stop) }
    catch { if ($_.FullyQualifiedErrorId -match 'NoMatchingEventsFound') { return @() }; throw }
}

function Get-SdCheckStability {
    param($Limits)
    $r = New-SdResult 'stability' 'Stability'
    $since = (Get-Date).AddDays(-$Limits.stabilityDays)
    $recent = (Get-Date).AddDays(-$Limits.crashDays)
    $os = $null; try { $os = Get-SdCim Win32_OperatingSystem | Select-Object -First 1 } catch { }
    $boot = if ($os) { [datetime]$os.LastBootUpTime } else { $null }

    $planned = Invoke-SdSafe $r 'Shutdown events' { Get-SdEvents @{ LogName = 'System'; Id = 1074; StartTime = $since } 20 }
    $dirty = Invoke-SdSafe $r 'Unexpected shutdowns' { Get-SdEvents @{ LogName = 'System'; Id = 6008; StartTime = $since } 30 }
    $kp41 = Invoke-SdSafe $r 'Kernel-Power events' { Get-SdEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Kernel-Power'; Id = 41; StartTime = $since } 30 }
    $bsod = Invoke-SdSafe $r 'Blue screens' { Get-SdEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WER-SystemErrorReporting'; Id = 1001; StartTime = $since } 30 }
    $whea = Invoke-SdSafe $r 'Hardware errors (WHEA)' { Get-SdEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-WHEA-Logger'; StartTime = $since } 100 }
    $tdr = Invoke-SdSafe $r 'Display driver timeouts' { Get-SdEvents @{ LogName = 'System'; Id = 4101; StartTime = $since } 30 }
    $wake = Invoke-SdSafe $r 'Wake events' { Get-SdEvents @{ LogName = 'System'; ProviderName = 'Microsoft-Windows-Power-Troubleshooter'; Id = 1; StartTime = $since } 5 }

    # Why the last restart happened: an unexpected shutdown just before this boot wins over a planned one.
    $cause = 'Unknown (no shutdown event before the last boot)'; $causeRows = @()
    if ($boot) {
        $lastDirty = @(@($dirty) + @($kp41) | Where-Object { $_ -and $_.TimeCreated -ge $boot.AddMinutes(-10) } | Sort-Object TimeCreated -Descending) | Select-Object -First 1
        $lastPlanned = @($planned | Where-Object { $_.TimeCreated -le $boot.AddMinutes(1) }) | Select-Object -First 1
        if ($lastDirty) {
            $cause = 'Unexpected: crash, power loss, hard reset or freeze'
            if ($lastDirty.Id -eq 41) {
                $x = [xml]$lastDirty.ToXml(); $d = @{}; foreach ($n in $x.Event.EventData.Data) { if ($n.Name) { $d[$n.Name] = $n.'#text' } }
                $code = 0; try { $code = [int64]$d['BugcheckCode'] } catch { }
                if ($code -ne 0) { $cause = ('Unexpected: blue screen (stop code 0x{0:X})' -f $code) }
                elseif ($d['PowerButtonTimestamp'] -and $d['PowerButtonTimestamp'] -ne '0') { $cause = 'Unexpected: the power button was held down' }
            }
        } elseif ($lastPlanned) {
            $p = $lastPlanned.Properties
            $proc = [string]$p[0].Value; $kind = [string]$p[4].Value; $reason = [string]$p[2].Value
            $cause = ('Planned {0} by {1}' -f $kind.ToLower(), ([IO.Path]::GetFileName(($proc -split ' ')[0])))
            $causeRows += New-SdRow 'Reason given' $reason
            if ($proc -match 'TrustedInstaller|MoUsoCoreWorker|UsoClient|wuauclt|svchost') { $causeRows += New-SdRow 'Likely source' 'Windows Update or servicing' }
        }
        Add-SdFact $r 'Last restart' $cause 'bootcause'
        Add-SdKv $r 'Last restart' (@((New-SdRow 'When' $boot.ToString('yyyy-MM-dd HH:mm')), (New-SdRow 'Cause' $cause 'bootcause')) + $causeRows)
    }
    $w0 = @($wake) | Select-Object -First 1
    if ($w0) {
        $src = (($w0.Message -split "`r?`n") | Where-Object { $_ -match 'Wake Source' } | Select-Object -First 1)
        Add-SdKv $r 'Last wake from sleep' @((New-SdRow 'When' $w0.TimeCreated.ToString('yyyy-MM-dd HH:mm')), (New-SdRow 'Woken by' $(if ($src) { ($src -split ':', 2)[1].Trim() } else { 'Not recorded' }) 'wakesrc'))
    }
    Add-SdUnavailable $r 'powercfg wake details (wake timers, wake-armed devices)' 'Needs admin'

    # Crashes
    $crashes = New-Object System.Collections.ArrayList
    foreach ($e in @($bsod)) { [void]$crashes.Add([ordered]@{ when = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); whenN = $e.TimeCreated; kind = 'Blue screen'; detail = (Get-SdFirstLine $e.Message 260) }) }
    foreach ($e in @($kp41)) {
        $x = [xml]$e.ToXml(); $d = @{}; foreach ($n in $x.Event.EventData.Data) { if ($n.Name) { $d[$n.Name] = $n.'#text' } }
        $code = 0; try { $code = [int64]$d['BugcheckCode'] } catch { }
        [void]$crashes.Add([ordered]@{ when = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); whenN = $e.TimeCreated; kind = 'Restart without clean shutdown'; detail = $(if ($code) { 'Stop code 0x{0:X}' -f $code } else { 'No stop code: power loss, hard reset or freeze' }) })
    }
    $codes = @{}
    foreach ($e in @($bsod)) { if ($e.Message -match '0x([0-9a-fA-F]{8})') { $codes[$Matches[1].ToLower()] = 1 } }
    $recentCrash = @($crashes | Where-Object { $_.whenN -ge $recent })
    if ($recentCrash.Count) { Add-SdIssue $r 'critical' ('{0} crash(es) or unexpected restart(s) in the last {1} days.' -f $recentCrash.Count, $Limits.crashDays) 'See the list below. Repeated stop codes point at one driver; varied ones often at unstable memory or overclocks.' 'crash' }
    if ($codes.Count -ge 3) { Add-SdIssue $r 'warning' ('{0} different blue-screen stop codes in {1} days.' -f $codes.Count, $Limits.stabilityDays) 'Varied stop codes are typical of unstable RAM (XMP/EXPO, timings) or CPU tuning (PBO, undervolt), rather than one bad driver.' 'varied' }
    Add-SdFact $r ('Crashes ({0} days)' -f $Limits.stabilityDays) $crashes.Count 'crash'
    Add-SdTable $r 'Crashes and unexpected restarts' @((New-SdCol 'when' 'When'), (New-SdCol 'kind' 'What'), (New-SdCol 'detail' 'Details')) @($crashes | Sort-Object { $_.whenN } -Descending | ForEach-Object { [ordered]@{ when = $_.when; kind = $_.kind; detail = $_.detail } })

    # WHEA: fatal errors are critical; corrected ones that repeat are a warning. Group by component and APIC ID.
    $groups = @{}
    foreach ($e in @($whea)) {
        $comp = if ($e.Message -match 'Component:\s*(.+)') { $Matches[1].Trim() } else { 'Unknown' }
        $apic = if ($e.Message -match 'APIC ID:\s*(\d+)') { $Matches[1] } else { '' }
        $fatal = ($e.Level -le 2) -or ($e.Id -in 1, 18, 20, 46)
        $k = '{0}|{1}|{2}' -f $comp, $apic, $fatal
        if (-not $groups.ContainsKey($k)) { $groups[$k] = [ordered]@{ component = $comp; apic = $apic; kind = $(if ($fatal) { 'Fatal' } else { 'Corrected' }); count = 0; last = $e.TimeCreated; fatal = $fatal } }
        $groups[$k].count++
    }
    foreach ($g in $groups.Values) {
        if ($g.fatal) { Add-SdIssue $r 'critical' ('Fatal hardware error: {0}{1} ({2}x).' -f $g.component, $(if ($g.apic) { ", APIC ID $($g.apic)" } else { '' }), $g.count) 'A processor core or cache error on the same APIC ID each time usually means that core is unstable (PBO, Curve Optimizer, undervolt). Memory or PCIe components point there instead.' 'whea' }
        elseif ($g.count -ge $Limits.wheaRepeat) { Add-SdIssue $r 'warning' ('Corrected hardware errors keep happening: {0}{1} ({2}x).' -f $g.component, $(if ($g.apic) { ", APIC ID $($g.apic)" } else { '' }), $g.count) 'Windows fixed them, but repeats often come before crashes. Same causes as fatal ones.' 'whea' }
    }
    Add-SdFact $r 'Hardware errors' @($whea).Count 'whea'
    if ($groups.Count) {
        Add-SdTable $r 'Hardware errors (WHEA)' @((New-SdCol 'component' 'Component'), (New-SdCol 'apic' 'APIC ID' -Calc 'apic'), (New-SdCol 'kind' 'Kind'), (New-SdCol 'count' 'Count' -Num), (New-SdCol 'lastS' 'Last')) @(
            $groups.Values | Sort-Object { $_.count } -Descending | ForEach-Object { [ordered]@{ component = $_.component; apic = $_.apic; kind = $_.kind; count = $_.count; lastS = $_.last.ToString('yyyy-MM-dd HH:mm') } })
    }
    if (@($tdr).Count) {
        Add-SdIssue $r 'warning' ('The display driver stopped responding and recovered {0} time(s).' -f @($tdr).Count) 'Often a graphics driver or GPU overclock; update or reset the driver.' 'tdr'
        Add-SdTable $r 'Display driver timeouts' @((New-SdCol 'when' 'When'), (New-SdCol 'detail' 'Details')) @(foreach ($e in @($tdr)) { [ordered]@{ when = $e.TimeCreated.ToString('yyyy-MM-dd HH:mm'); detail = (Get-SdFirstLine $e.Message) } })
    }
    # Dump files: the folders are usually closed to normal users. Count only, never read.
    $dumps = 0; $denied = $false
    foreach ($p in @((Join-Path $env:SystemRoot 'Minidump'), (Join-Path $env:SystemRoot 'LiveKernelReports'))) {
        if (Test-Path -LiteralPath $p) {
            try { $dumps += @(Get-ChildItem -LiteralPath $p -Recurse -File -Filter *.dmp -ErrorAction Stop | Where-Object { $_.LastWriteTime -ge $since }).Count }
            catch { $denied = $true }
        }
    }
    if ($denied) { Add-SdUnavailable $r 'Crash dump files' 'Needs admin' } else { Add-SdKv $r 'Crash dumps' @((New-SdRow ('Dump files ({0} days)' -f $Limits.stabilityDays) $dumps 'dumps')) }
    return $r
}

function Get-SdCheckEvents {
    param($Limits)
    $r = New-SdResult 'events' 'Recent errors'
    $since = (Get-Date).AddDays(-$Limits.eventDays)
    $all = New-Object System.Collections.ArrayList
    foreach ($log in @('System', 'Application')) {
        $ev = Invoke-SdSafe $r "$log log" { Get-SdEvents @{ LogName = $log; Level = 1, 2; StartTime = $since } $Limits.eventMax }
        foreach ($e in @($ev)) { [void]$all.Add(@{ log = $log; e = $e }) }
    }
    $groups = @{}
    foreach ($x in $all) {
        $e = $x.e
        $k = '{0}|{1}|{2}' -f $x.log, $e.ProviderName, $e.Id
        if (-not $groups.ContainsKey($k)) {
            $msg = ''; try { $msg = Get-SdFirstLine $e.Message 240 } catch { }
            $groups[$k] = [ordered]@{ log = $x.log; source = $e.ProviderName; id = $e.Id; level = $(if ($e.Level -eq 1) { 'Critical' } else { 'Error' }); count = 0; lastN = $e.TimeCreated; message = $msg }
        }
        $groups[$k].count++
    }
    $crit = @($all | Where-Object { $_.e.Level -eq 1 }).Count
    Add-SdFact $r ('Errors ({0} days)' -f $Limits.eventDays) $all.Count
    Add-SdFact $r 'Critical' $crit
    Add-SdFact $r 'Different sources' $groups.Count
    $top = @($groups.Values | Sort-Object { $_.count } -Descending)
    foreach ($g in ($top | Where-Object { $_.count -ge $Limits.eventRepeat } | Select-Object -First 3)) {
        Add-SdIssue $r 'info' ('{0} (event {1}) logged {2} errors in {3} days.' -f $g.source, $g.id, $g.count, $Limits.eventDays) $g.message
    }
    Add-SdTable $r 'Errors by source' @((New-SdCol 'level' 'Level'), (New-SdCol 'source' 'Source'), (New-SdCol 'id' 'Event ID' -Num), (New-SdCol 'count' 'Count' -Num), (New-SdCol 'last' 'Last seen'), (New-SdCol 'log' 'Log'), (New-SdCol 'message' 'Latest message')) @(
        $top | ForEach-Object { [ordered]@{ level = $_.level; source = $_.source; id = $_.id; count = $_.count; last = $_.lastN.ToString('yyyy-MM-dd HH:mm'); log = $_.log; message = $_.message } }) -Filter -Note ('Critical and Error events from the System and Application logs, last {0} days, at most {1} per log. The Security log needs admin and is not read.' -f $Limits.eventDays, $Limits.eventMax)
    return $r
}

function Get-SdCheckDevices {
    param($Limits)
    $r = New-SdResult 'devices' 'Devices'
    $codes = @{ 1 = 'Not configured correctly'; 3 = 'Driver may be corrupted'; 10 = 'Cannot start'; 12 = 'Not enough free resources'; 14 = 'Needs a restart'; 18 = 'Reinstall the drivers'; 19 = 'Registry problem'; 21 = 'Being removed'; 22 = 'Disabled'; 24 = 'Not present or not working'; 28 = 'Drivers not installed'; 29 = 'Disabled by firmware'; 31 = 'Not working properly'; 32 = 'Driver service disabled'; 37 = 'Driver failed to start'; 39 = 'Driver missing or corrupted'; 40 = 'Driver registry entry missing'; 41 = 'Hardware not found'; 43 = 'Stopped: reported problems'; 45 = 'Not connected'; 47 = 'Prepared for safe removal'; 48 = 'Driver blocked'; 52 = 'Driver signature not verified' }
    $bad = Invoke-SdSafe $r 'Devices' { Get-SdCim Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -Property Name, PNPClass, ConfigManagerErrorCode, Manufacturer }
    $rows = foreach ($d in @($bad)) {
        $c = [int]$d.ConfigManagerErrorCode
        if ($c -eq 45) { continue }      # remembered but unplugged: normal
        $what = if ($codes.ContainsKey($c)) { $codes[$c] } else { 'Problem' }
        if ($c -eq 22) { Add-SdIssue $r 'info' ('{0} is disabled.' -f $d.Name) '' 'devcode' ('device:' + $d.Name) }
        else { Add-SdIssue $r 'warning' ('{0}: {1} (code {2}).' -f $d.Name, $what, $c) 'Device Manager shows the same problem; reinstalling or updating its driver usually fixes it.' 'devcode' ('device:' + $d.Name) }
        [ordered]@{ name = $d.Name; cls = $d.PNPClass; code = $c; what = $what; maker = $d.Manufacturer }
    }
    $rows = @($rows)
    Add-SdFact $r 'Devices with problems' $rows.Count 'devcode'
    if ($rows.Count) { Add-SdTable $r 'Devices with problems' @((New-SdCol 'name' 'Device'), (New-SdCol 'cls' 'Class'), (New-SdCol 'code' 'Code' -Num -Calc 'devcode'), (New-SdCol 'what' 'Problem'), (New-SdCol 'maker' 'Maker')) $rows }
    else { Add-SdKv $r 'Devices' @((New-SdRow 'Devices with problems' 'None')) }
    return $r
}

function Get-SdCheckDrivers {
    param($Limits)
    $r = New-SdResult 'drivers' 'Drivers'
    $drv = Invoke-SdSafe $r 'Drivers' { Get-SdCim Win32_PnPSignedDriver -Property DeviceName, DriverVersion, DriverDate, DriverProviderName, IsSigned, DeviceClass }
    $now = Get-Date
    $rows = foreach ($d in @($drv)) {
        if (-not $d.DeviceName) { continue }
        $dd = ConvertFrom-SdDmtfOrDate $d.DriverDate
        $ageY = if ($dd) { [Math]::Round(($now - $dd).TotalDays / 365.25, 1) } else { $null }
        [ordered]@{ name = $d.DeviceName; cls = $d.DeviceClass; provider = $d.DriverProviderName; version = $d.DriverVersion; date = Format-SdDate $dd; age = $ageY; signed = $(if ($d.IsSigned) { 'Yes' } elseif ($null -eq $d.IsSigned) { '' } else { 'No' }) }
    }
    $rows = @($rows)
    $third = @($rows | Where-Object { $_.provider -and $_.provider -notmatch '^Microsoft' })
    $unsigned = @($rows | Where-Object { $_.signed -eq 'No' })
    # Microsoft's in-box drivers carry a fixed 2006 date, so only other makers' drivers count as old.
    $old = @($third | Where-Object { $null -ne $_.age -and $_.age -ge $Limits.driverYears })
    foreach ($u in ($unsigned | Select-Object -First 5)) { Add-SdIssue $r 'warning' ('The driver for {0} is not signed.' -f $u.name) 'Unsigned drivers are a common cause of crashes.' 'signed' }
    if ($old.Count) { Add-SdIssue $r 'info' ('{0} drivers from other makers are over {1} years old.' -f $old.Count, $Limits.driverYears) 'Not a problem on its own; worth a look if that hardware misbehaves.' 'drvage' }
    Add-SdFact $r 'Drivers' ('{0} ({1} from other makers)' -f $rows.Count, $third.Count)
    Add-SdFact $r 'Unsigned' $unsigned.Count 'signed'
    Add-SdTable $r 'Drivers from other makers' @((New-SdCol 'name' 'Device'), (New-SdCol 'cls' 'Class'), (New-SdCol 'provider' 'Provider'), (New-SdCol 'version' 'Version'), (New-SdCol 'date' 'Date'), (New-SdCol 'age' 'Age (years)' -Num -Calc 'drvage'), (New-SdCol 'signed' 'Signed' -Calc 'signed')) $third -Filter -Note 'Microsoft''s own in-box drivers are left out of this list.'
    return $r
}

function Get-SdFolderOf {
    <# The folder of a path in an install location, icon or command ("C:\X\a.exe",0 / "C:\X\a.exe" /S / C:\X\).
       Empty for Windows' own folders (msiexec, rundll32), which would tie everything to everything. #>
    param([string]$Text)
    if (-not $Text) { return '' }
    $t = $Text.Trim()
    if ($t.StartsWith('"')) { $t = $t.Substring(1, [Math]::Max(0, $t.IndexOf('"', 1) - 1)) }
    elseif ($t -match '^(.+?\.(exe|ico|dll))') { $t = $Matches[1] }
    $t = ($t -split ',')[0].Trim()
    if (-not $t -or $t -notmatch '^[A-Za-z]:\\') { return '' }
    $dir = if ($t -match '\.(exe|ico|dll)$') { Split-Path $t -Parent } else { $t.TrimEnd('\') }
    if ($dir -match '^[A-Za-z]:\\Windows(\\|$)' -or $dir.Length -le 3) { return '' }
    return $dir.ToLower()
}
function Get-SdCheckApps {
    param($Limits)
    $r = New-SdResult 'apps' 'Installed apps'
    # The registry's uninstall lists. Never Win32_Product: reading it makes Windows check (and repair) every MSI app.
    $keys = @(
        @{ P = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall'; S = 'All users' },
        @{ P = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall'; S = 'All users (32-bit)' },
        @{ P = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall'; S = 'You' }
    )
    $seen = @{}
    $owners = New-Object System.Collections.ArrayList
    $rows = New-Object System.Collections.ArrayList
    foreach ($k in $keys) {
        if (-not (Test-Path -LiteralPath $k.P)) { continue }
        foreach ($sub in @(Get-ChildItem -LiteralPath $k.P -ErrorAction SilentlyContinue)) {
            $p = $null; try { $p = Get-ItemProperty -LiteralPath $sub.PSPath -ErrorAction Stop } catch { continue }
            if (-not $p.DisplayName -or $p.SystemComponent -eq 1 -or $p.ParentKeyName -or $p.ReleaseType -match 'Update|Hotfix') { continue }
            $id = ('{0}|{1}' -f $p.DisplayName, $p.DisplayVersion)
            if ($seen.ContainsKey($id)) { continue }; $seen[$id] = 1
            $inst = ConvertFrom-SdDmtfOrDate $p.InstallDate
            $kb = 0; try { $kb = [double]$p.EstimatedSize } catch { }
            [void]$rows.Add([ordered]@{ name = ([string]$p.DisplayName).Trim(); version = [string]$p.DisplayVersion; publisher = ([string]$p.Publisher).Trim(); installed = Format-SdDate $inst; sizeMB = $(if ($kb) { [Math]::Round($kb / 1024, 1) } else { $null }); scope = $k.S })
            # what the page needs to tie a service, startup item or device to this app, and whether it can be
            # repaired or uninstalled (the backend reads the commands again itself before running anything)
            $folders = @()
            foreach ($v in @($p.InstallLocation, $p.DisplayIcon, $p.UninstallString)) { $f = Get-SdFolderOf ([string]$v); if ($f) { $folders += $f } }
            $isMsi = ($p.WindowsInstaller -eq 1) -and ($sub.PSChildName -match '^\{[0-9A-Fa-f\-]{36}\}$')
            [void]$owners.Add([ordered]@{ key = ($k.P + '\' + $sub.PSChildName); name = ([string]$p.DisplayName).Trim(); publisher = ([string]$p.Publisher).Trim(); folders = @($folders | Sort-Object -Unique)
                repair = [bool](($isMsi -or $p.ModifyPath) -and $p.NoRepair -ne 1); uninstall = [bool]($p.UninstallString -and $p.NoRemove -ne 1) })
        }
    }
    $r.extra.owners = @($owners)
    Add-SdFact $r 'Installed apps' $rows.Count
    $newest = @($rows | Where-Object { $_.installed } | Sort-Object { $_.installed } -Descending | Select-Object -First 1)
    if ($newest.Count) { Add-SdFact $r 'Newest' ('{0} ({1})' -f $newest[0].name, $newest[0].installed) }
    Add-SdTable $r 'Installed apps' @((New-SdCol 'name' 'Name'), (New-SdCol 'version' 'Version'), (New-SdCol 'publisher' 'Publisher'), (New-SdCol 'installed' 'Installed'), (New-SdCol 'sizeMB' 'Size (MB)' -Num -Calc 'appsize'), (New-SdCol 'scope' 'For')) @($rows | Sort-Object { $_.name }) -Filter -Note 'From the registry''s uninstall lists. Store apps are not listed.'
    return $r
}

# ---------------------------------------------------------------- software updates (online, person-started only)
function Compare-SdVersion {
    <# 1 if B is newer than A, 0 if the same, -1 if older, $null if they cannot be compared. #>
    param([string]$A, [string]$B)
    if (-not $A -or -not $B) { return $null }
    $na = [regex]::Matches($A, '\d+') | ForEach-Object { [int64]$_.Value }
    $nb = [regex]::Matches($B, '\d+') | ForEach-Object { [int64]$_.Value }
    $na = @($na); $nb = @($nb)
    if (-not $na.Count -or -not $nb.Count) { if ($A -eq $B) { return 0 } else { return $null } }
    for ($i = 0; $i -lt [Math]::Max($na.Count, $nb.Count); $i++) {
        $x = if ($i -lt $na.Count) { $na[$i] } else { 0 }
        $y = if ($i -lt $nb.Count) { $nb[$i] } else { 0 }
        if ($y -gt $x) { return 1 }
        if ($y -lt $x) { return -1 }
    }
    return 0
}
function Get-SdWingetTable {
    <# Parses a winget text table (list, pin list). Column positions come from the header line above the dashes, so it
       works in any language as long as the columns keep their order. Returns rows as arrays of cell text. #>
    param([string[]]$Lines)
    $out = New-Object System.Collections.ArrayList
    $dash = -1
    for ($i = 1; $i -lt $Lines.Count; $i++) { if ($Lines[$i] -match '^-{10,}\s*$') { $dash = $i; break } }
    if ($dash -lt 1) { return ,$out }
    # the header may carry progress-bar junk before it: keep the text after the last carriage return
    $head = ($Lines[$dash - 1] -split "`r")[-1]
    $starts = @([regex]::Matches($head, '\S+(?: \S+)*') | ForEach-Object { $_.Index })
    if ($starts.Count -lt 2) { return ,$out }
    for ($i = $dash + 1; $i -lt $Lines.Count; $i++) {
        $l = $Lines[$i]
        if (-not $l.Trim() -or $l.Length -lt $starts[1]) { continue }
        $cells = @()
        for ($c = 0; $c -lt $starts.Count; $c++) {
            $a = $starts[$c]; $b = if ($c + 1 -lt $starts.Count) { $starts[$c + 1] } else { $l.Length }
            $cells += $(if ($a -lt $l.Length) { $l.Substring($a, [Math]::Min($b, $l.Length) - $a).Trim() } else { '' })
        }
        if ($cells[1]) { [void]$out.Add($cells) }
    }
    return ,$out
}
function Invoke-SdWinget {
    <# Runs winget.exe read-only, never accepting terms. Returns @{ code; lines; text }. #>
    param([string[]]$Arguments, [int]$TimeoutSec = 180)
    $exe = (Get-Command winget.exe -ErrorAction SilentlyContinue).Source
    if (-not $exe) { return $null }
    $psi = New-Object Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.Arguments = ($Arguments -join ' ')
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [Text.Encoding]::UTF8
    $p = [Diagnostics.Process]::Start($psi)
    $so = $p.StandardOutput.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) { try { $p.Kill() } catch { }; throw "winget did not answer within $TimeoutSec seconds" }
    $text = $so.Result
    return @{ code = $p.ExitCode; text = $text; lines = @($text -split "`n" | ForEach-Object { $_.TrimEnd("`r") }) }
}
function Get-SdUniGetIgnores {
    <# UniGetUI's ignored updates (read-only). Keys look like "Winget\Mozilla.Firefox"; the value "*" ignores every
       version, anything else ignores that one version. Returns id -> version ('*' for all). #>
    $map = @{}
    $cands = @((Join-Path $env:USERPROFILE '.wingetui\IgnoredPackageUpdates.json'))
    foreach ($root in @((Join-Path $env:LOCALAPPDATA 'UniGetUI'), (Join-Path $env:APPDATA 'UniGetUI'))) {
        if (Test-Path -LiteralPath $root) { $cands += @(Get-ChildItem -LiteralPath $root -Recurse -Filter 'IgnoredPackageUpdates*.json' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName }) }
    }
    foreach ($f in $cands) {
        if (-not (Test-Path -LiteralPath $f)) { continue }
        try {
            $j = [IO.File]::ReadAllText($f) | ConvertFrom-Json
            foreach ($pr in $j.PSObject.Properties) { $id = ($pr.Name -split '\\')[-1]; if ($id) { $map[$id.ToLower()] = [string]$pr.Value } }
        } catch { }
    }
    return $map
}
function Get-SdKev {
    <# CISA's Known Exploited Vulnerabilities list, downloaded at most once every kevMaxAgeHours and kept in the cache
       folder. Only called when the person pressed Check for updates. #>
    param($Limits, $Result)
    $file = if ($Limits.cacheDir) { Join-Path $Limits.cacheDir 'kev.json' } else { Join-Path $env:TEMP 'SystemDash-kev.json' }
    $fresh = (Test-Path -LiteralPath $file) -and (((Get-Date) - (Get-Item -LiteralPath $file).LastWriteTime).TotalHours -lt $Limits.kevMaxAgeHours)
    if (-not $fresh) {
        try {
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $resp = Invoke-WebRequest -Uri 'https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json' -UseBasicParsing -UserAgent $Limits.userAgent -TimeoutSec 60
            [IO.File]::WriteAllText($file, $resp.Content, (New-Object Text.UTF8Encoding($false)))
            $Result.extra.kevDownloaded = $true
        } catch {
            if (-not (Test-Path -LiteralPath $file)) { Add-SdUnavailable $Result 'CISA Known Exploited Vulnerabilities list' ('Not available: ' + (($_.Exception.Message -split "`r?`n")[0])); return $null }
            Add-SdUnavailable $Result 'Fresh CISA list' 'Not available: using the saved copy'
        }
    }
    try {
        $j = [IO.File]::ReadAllText($file) | ConvertFrom-Json
        $Result.extra.kevVersion = [string]$j.catalogVersion
        $Result.extra.kevCount = @($j.vulnerabilities).Count
        return @($j.vulnerabilities)
    } catch { Add-SdUnavailable $Result 'CISA Known Exploited Vulnerabilities list' 'Not available: the saved copy could not be read'; return $null }
}
function Test-SdKevMatch {
    <# Does a KEV entry (vendorProject, product) name this app? Maker must match the app's name or WinGet id, and the
       product must appear in the app's name. Chromium entries also cover Chrome, Edge, Brave, Opera and Vivaldi. #>
    param($App, $Kev)
    $name = ([string]$App.name).ToLower(); $id = ([string]$App.id).ToLower()
    $vendor = ([string]$Kev.vendorProject).ToLower(); $product = ([string]$Kev.product).ToLower()
    if (-not $product -or $product.Length -lt 3) { return $false }
    if ($product -match '^chromium') { return ($name -match 'chrome|edge|brave|opera|vivaldi' -and $name -notmatch 'webview') }
    $vfirst = ($vendor -split '[\s,]+')[0]
    $vendorOk = $vfirst.Length -ge 3 -and ($name.Contains($vfirst) -or $id.Contains($vfirst) -or $name.Contains($vendor))
    $prodWords = @($product -split '[^a-z0-9\-\+]+' | Where-Object { $_.Length -ge 3 -and $_ -notmatch '^(and|for|the|windows|server|desktop|client|app)$' })
    $prodOk = $name.Contains($product) -or ($prodWords.Count -and @($prodWords | Where-Object { $name.Contains($_) }).Count -eq $prodWords.Count)
    return ($vendorOk -and $prodOk)
}
function Get-SdCheckSoftware {
    param($Limits)
    $r = New-SdResult 'software' 'Software updates'
    $r.extra.method = ''
    $list = New-Object System.Collections.ArrayList
    # 1. WinGet's own PowerShell module (no text parsing), if installed
    $mod = Get-Module -ListAvailable -Name Microsoft.WinGet.Client | Sort-Object Version -Descending | Select-Object -First 1
    if ($mod) {
        try {
            Import-Module $mod.Path -ErrorAction Stop
            foreach ($p in @(Get-WinGetPackage -ErrorAction Stop | Where-Object { $_.IsUpdateAvailable })) {
                [void]$list.Add(@{ name = [string]$p.Name; id = [string]$p.Id; installed = [string]$p.InstalledVersion; available = [string](@($p.AvailableVersions) | Select-Object -First 1); source = [string]$p.Source })
            }
            $r.extra.method = 'WinGet PowerShell module'
        } catch { $list.Clear(); Add-SdUnavailable $r 'WinGet PowerShell module' ('Not available: ' + (($_.Exception.Message -split "`r?`n")[0])) }
    }
    # 2. winget.exe's text table. Never --accept-source-agreements: if WinGet wants its terms accepted, say so.
    if (-not $r.extra.method) {
        $w = $null
        try { $w = Invoke-SdWinget @('list', '--upgrade-available', '--disable-interactivity') $Limits.wingetTimeoutSec } catch { Add-SdUnavailable $r 'WinGet' ('Not available: ' + $_.Exception.Message) }
        if ($w -and $w.text -match 'unrecognized|nicht erkannt|non reconnu|no reconocido') { try { $w = Invoke-SdWinget @('list', '--upgrade-available') $Limits.wingetTimeoutSec } catch { } }
        if (-not $w -and -not @($r.unavailable).Count) { Add-SdUnavailable $r 'WinGet' 'Not available: winget.exe is not installed (App Installer from the Microsoft Store)' }
        elseif ($w -and $w.text -match 'agreement|Vereinbarung|contrat|acuerdo|accordo') {
            Add-SdIssue $r 'info' 'WinGet has not been set up yet, so updates could not be checked.' 'Open a terminal, run "winget list" once and accept Microsoft''s source terms yourself. SystemDash never accepts them for you.' 'wingetterms'
        } elseif ($w) {
            foreach ($c in (Get-SdWingetTable $w.lines)) {
                if ($c.Count -lt 4) { continue }
                [void]$list.Add(@{ name = $c[0]; id = $c[1]; installed = $c[2]; available = $c[3]; source = $(if ($c.Count -gt 4) { $c[4] } else { '' }) })
            }
            $r.extra.method = 'winget list --upgrade-available'
        }
    }
    # 3. What the person already hid: WinGet pins and UniGetUI's ignored updates
    $pins = @{}
    try { $pw = Invoke-SdWinget @('pin', 'list', '--disable-interactivity') 60; if ($pw -and $pw.code -eq 0) { foreach ($c in (Get-SdWingetTable $pw.lines)) { $pins[$c[1].ToLower()] = $true } } } catch { }
    $ign = Get-SdUniGetIgnores
    $rows = New-Object System.Collections.ArrayList
    $hidden = 0
    foreach ($a in $list) {
        $id = [string]$a.id; $key = $id.ToLower()
        if (-not $id -or $id -match '^(Steam App|Uplay|EpicGames|GOG)' -or $a.name -match '^(Steam App \d+)') { $hidden++; continue }   # game launchers update their own games
        if ($a.installed -match '^(Unknown|<|\?)' -or -not $a.installed) { $hidden++; continue }
        $cmp = Compare-SdVersion $a.installed $a.available
        if ($null -ne $cmp -and $cmp -le 0) { $hidden++; continue }
        if ($pins.ContainsKey($key) -or ($ign.ContainsKey($key) -and ($ign[$key] -eq '*' -or $ign[$key] -eq $a.available))) { $hidden++; continue }
        [void]$rows.Add([ordered]@{ name = $a.name; id = $id; installed = $a.installed; available = $a.available; source = $a.source; kev = ''
            # the command to update this one app, for the person to paste in a terminal themselves
            cmd = $(if ($id -match '^[A-Za-z0-9][A-Za-z0-9\.\-_+]*$') { 'winget upgrade --id {0} --exact{1}' -f $id, $(if ($a.source) { ' --source ' + $a.source } else { '' }) } else { '' }) })
    }
    # Known exploited vulnerabilities (CISA KEV): only for apps that have an update, only recent entries. A heuristic:
    # matched by maker and product name, because Windows apps do not publish which versions each CVE affects.
    $kev = $null
    if ($rows.Count) { $kev = Get-SdKev $Limits $r }
    $kevHits = 0
    if ($kev) {
        $since = (Get-Date).AddDays(-$Limits.kevDays)
        $verdicts = @{}
        try { $vf = Join-Path $Limits.cacheDir 'cve-verdicts.json'; if ($Limits.cacheDir -and (Test-Path -LiteralPath $vf)) { $vj = [IO.File]::ReadAllText($vf) | ConvertFrom-Json; foreach ($pr in $vj.PSObject.Properties) { $verdicts[$pr.Name] = $pr.Value } } } catch { }
        $recent = @($kev | Where-Object { $_.dateAdded -and [datetime]$_.dateAdded -ge $since })
        foreach ($row in $rows) {
            $hits = @($recent | Where-Object { Test-SdKevMatch $row $_ } | Sort-Object { $_.dateAdded } -Descending)
            $row.kev = $(if ($hits.Count) { ($hits[0].cveID + $(if ($hits.Count -gt 1) { ' (+{0})' -f ($hits.Count - 1) } else { '' })) } else { '' })
            if ($hits.Count) {
                $kevHits++
                $h0 = $hits[0]
                $i = [ordered]@{ sev = 'critical'; check = 'software'; c = 'kev'
                    text = ('{0} is out of date and CISA lists {1} actively exploited vulnerabilit{2} in it ({3}, added {4}).' -f $row.name, $hits.Count, $(if ($hits.Count -eq 1) { 'y' } else { 'ies' }), $h0.cveID, $h0.dateAdded)
                    hint = ('Update it now ({0} -> {1}). Possible exposure: SystemDash matches by name and cannot see which versions each CVE affects. {2}' -f $row.installed, $row.available, [string]$h0.shortDescription)
                    link = ('https://www.cisa.gov/known-exploited-vulnerabilities-catalog?search_api_fulltext=' + $h0.cveID); linkText = 'CISA'
                    # for Verify exposure (NVD version ranges)
                    cve = [string]$h0.cveID; product = [string]$row.name; version = [string]$row.installed }
                # a verdict from Verify exposure for this exact CVE, app and version
                $vd = $verdicts[('{0}|{1}|{2}' -f $i.cve, $i.product, $i.version)]
                if ($vd) {
                    $i.verdict = [string]$vd.verdict
                    if ($vd.verdict -eq 'not-exposed') { $i.sev = 'info'; $i.text = ('Not exposed: {0} {1} is outside the versions NVD lists for {2} (CISA flagged it by name).' -f $row.name, $row.installed, $i.cve); $i.hint = 'Verified against NVD. Updating is still a good idea.' }
                    elseif ($vd.verdict -eq 'confirmed') { $i.hint = ('Confirmed exposure: {0} {1} is inside an affected range{2}. Update it now ({1} -> {3}).' -f $row.name, $row.installed, $(if ($vd.fixedIn) { ' (fixed in ' + $vd.fixedIn + ')' } else { '' }), $row.available) }
                }
                [void]$r.issues.Add($i)
            }
        }
        Add-SdFact $r 'Known exploited (CISA)' $kevHits 'kev'
    }
    $r.extra.apps = @($rows)
    $r.extra.hidden = $hidden
    if ($r.extra.method) {
        Add-SdFact $r 'Apps with updates' $rows.Count 'swupdates'
        Add-SdFact $r 'Hidden by your ignores and pins' $hidden 'pins'
        Add-SdFact $r 'Checked with' $r.extra.method
        if ($rows.Count) {
            $names = (@($rows | Select-Object -First 3 | ForEach-Object { $_.name }) -join ', ')
            Add-SdIssue $r 'warning' ('{0} app{1} have updates.' -f $rows.Count, $(if ($rows.Count -eq 1) { '' } else { 's' })) ('Including ' + $names + '. Update them with UniGetUI or WinGet.') 'swupdates'
        }
        Add-SdTable $r 'Apps with updates' @((New-SdCol 'name' 'App'), (New-SdCol 'installed' 'Installed'), (New-SdCol 'available' 'Available'), (New-SdCol 'kev' 'Known exploited' -Calc 'kev'), (New-SdCol 'source' 'Source' -Copy 'cmd'), (New-SdCol 'id' 'WinGet id')) @($rows) -Filter -Note 'Read only: SystemDash never installs anything. Click a source to copy the winget command for that app, then paste it in a terminal; or use UniGetUI. Apps you pinned in WinGet or ignored in UniGetUI are left out.'
    }
    return $r
}

# ---------------------------------------------------------------- live counters (the sampler runspace)
function Get-SdLiveSample {
    <# One reading of the light live values: CPU, memory, disk, network, GPU (every other call). Formatted
       performance classes answer straight away, so a reading takes well under a second. #>
    param([bool]$WithGpu)
    $s = [ordered]@{ at = [datetime]::UtcNow.ToString('o') }
    try {
        $p = @(Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Property Name, PercentProcessorTime -ErrorAction Stop)
        $tot = $p | Where-Object { $_.Name -eq '_Total' } | Select-Object -First 1
        $s.cpu = [int]$tot.PercentProcessorTime
        $s.cores = @($p | Where-Object { $_.Name -ne '_Total' } | Sort-Object { [int]$_.Name } | ForEach-Object { [int]$_.PercentProcessorTime })
    } catch { }
    try {
        $pi = Get-CimInstance Win32_PerfFormattedData_Counters_ProcessorInformation -Filter "Name='_Total'" -Property PercentProcessorPerformance -ErrorAction Stop | Select-Object -First 1
        if ($pi) { $s.perfPct = [int]$pi.PercentProcessorPerformance }
    } catch { }
    try {
        $os = Get-CimInstance Win32_OperatingSystem -Property TotalVisibleMemorySize, FreePhysicalMemory -ErrorAction Stop
        $s.memTotal = [double]$os.TotalVisibleMemorySize * 1KB; $s.memUsed = $s.memTotal - [double]$os.FreePhysicalMemory * 1KB
    } catch { }
    try {
        $d = Get-CimInstance Win32_PerfFormattedData_PerfDisk_PhysicalDisk -Filter "Name='_Total'" -Property DiskReadBytesPersec, DiskWriteBytesPersec, PercentIdleTime -ErrorAction Stop | Select-Object -First 1
        $s.diskR = [double]$d.DiskReadBytesPersec; $s.diskW = [double]$d.DiskWriteBytesPersec; $s.diskBusy = [Math]::Max(0, 100 - [int]$d.PercentIdleTime)
    } catch { }
    try {
        $n = @(Get-CimInstance Win32_PerfFormattedData_Tcpip_NetworkInterface -Property BytesReceivedPersec, BytesSentPersec -ErrorAction Stop)
        $s.netRx = [double]($n | Measure-Object BytesReceivedPersec -Sum).Sum; $s.netTx = [double]($n | Measure-Object BytesSentPersec -Sum).Sum
    } catch { }
    if ($WithGpu) {
        try {
            $g = @(Get-CimInstance Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine -Filter "Name LIKE '%engtype_3D'" -Property UtilizationPercentage -ErrorAction Stop)
            if ($g.Count) { $s.gpu = [int][Math]::Min(100, ($g | Measure-Object UtilizationPercentage -Sum).Sum) }
        } catch { }
    }
    return $s
}

# ---------------------------------------------------------------- HWiNFO sensors (the Sensors page, sampler runspace)
function Get-SdHwinfo {
    <# One reading of every sensor HWiNFO shares. Read-only, no admin. First choice: HWiNFO's shared memory
       (Global\HWiNFO_SENS_SM2, "Shared Memory Support" in HWiNFO's settings; the free version switches it off after
       12 hours). Fallback: the HWiNFO Gadget values in HKCU\Software\HWiNFO64\VSB (only the sensors ticked there).
       Returns @{ source; error; count; sig; v = values; names = @(@{ k; dev; label; unit; kind }) when -WithNames }.
       Layout read here (header, sensor and reading records, sizes taken from the header): HWiNFO's published
       shared-memory format; no third-party code is used. #>
    param([bool]$WithNames)
    $res = [ordered]@{ source = ''; error = ''; count = 0; sig = ''; v = @() }
    $kinds = @('none', 'temp', 'volt', 'fan', 'current', 'power', 'clock', 'usage', 'other')
    $mmf = $null; $vs = $null
    try {
        $mmf = [IO.MemoryMappedFiles.MemoryMappedFile]::OpenExisting('Global\HWiNFO_SENS_SM2', [IO.MemoryMappedFiles.MemoryMappedFileRights]::Read)
        $vs = $mmf.CreateViewStream(0, 0, [IO.MemoryMappedFiles.MemoryMappedFileAccess]::Read)
        # one copy of the header, then of everything up to the last reading; parsed from the copy
        $hd = New-Object byte[] 44
        [void]$vs.Read($hd, 0, 44)
        $sig = [BitConverter]::ToUInt32($hd, 0)
        if ($sig -eq 0x44414544) { throw 'HWiNFO stopped sharing (shared memory marked inactive)' }     # 'DEAD'
        $sOff = [BitConverter]::ToUInt32($hd, 20); $sSize = [BitConverter]::ToUInt32($hd, 24); $sNum = [BitConverter]::ToUInt32($hd, 28)
        $rOff = [BitConverter]::ToUInt32($hd, 32); $rSize = [BitConverter]::ToUInt32($hd, 36); $rNum = [BitConverter]::ToUInt32($hd, 40)
        if ($rNum -gt 4000 -or $sNum -gt 500 -or $rSize -lt 316 -or $sSize -lt 264) { throw 'unexpected shared-memory layout' }
        $total = [Math]::Max($rOff + $rNum * $rSize, $sOff + $sNum * $sSize)
        $all = New-Object byte[] $total
        [void]$vs.Seek(0, 'Begin')
        $got = 0; while ($got -lt $total) { $n = $vs.Read($all, $got, $total - $got); if ($n -le 0) { break }; $got += $n }
        $enc = [Text.Encoding]::Default
        $str = { param($off, $len) $t = $enc.GetString($all, $off, $len); $z = $t.IndexOf([char]0); if ($z -ge 0) { $t.Substring(0, $z) } else { $t } }
        $devs = @{}
        if ($WithNames) {
            for ($i = 0; $i -lt $sNum; $i++) {
                $b = $sOff + $i * $sSize
                $n = & $str ($b + 136) 128; if (-not $n) { $n = & $str ($b + 8) 128 }
                $devs[$i] = $n
            }
        }
        $vals = New-Object double[] $rNum
        $names = New-Object System.Collections.ArrayList
        for ($i = 0; $i -lt $rNum; $i++) {
            $b = $rOff + $i * $rSize
            $vals[$i] = [Math]::Round([BitConverter]::ToDouble($all, $b + 284), 3)
            if ($WithNames) {
                $label = & $str ($b + 140) 128; if (-not $label) { $label = & $str ($b + 12) 128 }
                $unit = & $str ($b + 268) 16
                $dev = [string]$devs[[int][BitConverter]::ToUInt32($all, $b + 4)]
                $kind = [int][BitConverter]::ToUInt32($all, $b); if ($kind -lt 0 -or $kind -gt 8) { $kind = 8 }
                [void]$names.Add(@{ k = ($dev + '|' + $label); dev = $dev; label = $label; unit = $unit; kind = $kinds[$kind] })
            }
        }
        $res.source = 'HWiNFO shared memory'; $res.count = $rNum; $res.sig = ('{0}:{1}' -f $sNum, $rNum); $res.v = $vals
        if ($WithNames) { $res.names = @($names) }
    } catch {
        $res.error = $_.Exception.Message
        # Fallback: the Gadget registry values (formatted strings, e.g. "63 C"; ValueRaw is the number)
        try {
            $p = Get-ItemProperty -LiteralPath 'HKCU:\Software\HWiNFO64\VSB' -ErrorAction Stop
            $n = 0; while ($null -ne $p.("Label$n")) { $n++ }
            if ($n) {
                $vals = New-Object double[] $n
                $names = New-Object System.Collections.ArrayList
                for ($i = 0; $i -lt $n; $i++) {
                    $raw = [string]$p.("ValueRaw$i"); $d = 0.0
                    [void][double]::TryParse(($raw -replace ',', '.'), [Globalization.NumberStyles]::Float, [Globalization.CultureInfo]::InvariantCulture, [ref]$d)
                    $vals[$i] = $d
                    if ($WithNames) {
                        $txt = [string]$p.("Value$i"); $unit = ($txt -replace '^[\s\d\.,\-]+', '').Trim()
                        $u = $unit.ToLower()
                        $kind = if ($u -match 'c$|f$' -and $u.Length -le 3) { 'temp' } elseif ($u -eq 'v') { 'volt' } elseif ($u -eq 'rpm') { 'fan' } elseif ($u -eq 'w') { 'power' } elseif ($u -eq 'mhz') { 'clock' } elseif ($u -eq '%') { 'usage' } elseif ($u -eq 'a') { 'current' } else { 'other' }
                        $dev = [string]$p.("Sensor$i"); $label = [string]$p.("Label$i")
                        [void]$names.Add(@{ k = ($dev + '|' + $label); dev = $dev; label = $label; unit = $unit; kind = $kind })
                    }
                }
                $res.source = 'HWiNFO Gadget'; $res.count = $n; $res.sig = ('g:{0}' -f $n); $res.v = $vals; $res.error = ''
                if ($WithNames) { $res.names = @($names) }
            }
        } catch { }
    } finally {
        if ($vs) { $vs.Dispose() }
        if ($mmf) { $mmf.Dispose() }
    }
    return $res
}

# ---------------------------------------------------------------- one check, run on request (Analyst and remediations)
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
