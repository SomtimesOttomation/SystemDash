<#
.SYNOPSIS
    SystemDash's data-source probe. Run it once on your own PC and send back the report it writes.
.DESCRIPTION
    Windows PowerShell 5.1, as a normal user (no admin). Read-only: it installs nothing, accepts no terms, changes no
    setting. It checks what SystemDash's new features would read on this PC:

      1. WinGet: is the Microsoft.WinGet.Client module there; does `winget list --upgrade-available` answer, and in
         what shape (its text layout depends on the Windows language); are the source agreements already accepted.
         WinGet may refresh its catalog from Microsoft while doing this (the same as running it yourself).
      2. UniGetUI: where its settings and ignored-updates list live, and in what format (names only, no contents).
      3. CISA Known Exploited Vulnerabilities (KEV): one download of the public JSON feed, to confirm the address,
         size and fields. One request, nothing else.
      4. HWiNFO: is the shared-memory sensor interface open (Shared Memory Support on), how many sensors it shares,
         and are the HWiNFO Gadget registry values there.

    Everything goes to tools\probe-output\ (git-ignored). App names and versions are kept (they are what the feature
    needs); your user name, computer name and folders under your profile are replaced with [user] / [computer].
    Read the report before sending it to anyone, a chat included.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools\Probe-SystemDash.ps1
#>
[CmdletBinding()]
param([switch]$SkipOnline)
$ErrorActionPreference = 'Continue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$out = Join-Path $PSScriptRoot 'probe-output'
if (-not (Test-Path $out)) { New-Item -ItemType Directory -Path $out -Force | Out-Null }
$report = New-Object System.Collections.Generic.List[string]
function Say { param([string]$Text) Write-Host $Text; $report.Add($Text) }
function Hide {
    param([string]$Text)
    if (-not $Text) { return $Text }
    $t = $Text.Replace($env:USERPROFILE, '%USERPROFILE%').Replace($env:USERNAME, '[user]').Replace($env:COMPUTERNAME, '[computer]')
    return $t
}
Say ('SystemDash probe, {0}, PowerShell {1}, Windows build {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm'), $PSVersionTable.PSVersion, [Environment]::OSVersion.Version.Build)
Say ('Culture: {0} / UI culture: {1}' -f (Get-Culture).Name, (Get-UICulture).Name)

# ---------------------------------------------------------------- 1. WinGet
Say ''
Say '== 1. WinGet =='
$mod = Get-Module -ListAvailable -Name Microsoft.WinGet.Client | Sort-Object Version -Descending | Select-Object -First 1
Say ('Microsoft.WinGet.Client module: {0}' -f $(if ($mod) { $mod.Version } else { 'not installed' }))
$wg = Get-Command winget.exe -ErrorAction SilentlyContinue
Say ('winget.exe: {0}' -f $(if ($wg) { 'found' } else { 'not found' }))
if ($mod -and -not $SkipOnline) {
    try {
        Import-Module Microsoft.WinGet.Client -ErrorAction Stop
        $t0 = Get-Date
        $pk = @(Get-WinGetPackage -ErrorAction Stop)
        $up = @($pk | Where-Object { $_.IsUpdateAvailable })
        Say ('Get-WinGetPackage: {0} packages, {1} with updates, {2:N1} s' -f $pk.Count, $up.Count, ((Get-Date) - $t0).TotalSeconds)
        $props = ($pk | Select-Object -First 1 | Get-Member -MemberType Property | ForEach-Object { $_.Name }) -join ', '
        Say ('Properties: {0}' -f $props)
        foreach ($p in ($up | Select-Object -First 15)) { Say ('  {0} | {1} | {2} -> {3} | {4}' -f $p.Name, $p.Id, $p.InstalledVersion, (@($p.AvailableVersions) | Select-Object -First 1), $p.Source) }
    } catch { Say ('Get-WinGetPackage failed: {0}' -f (Hide $_.Exception.Message)) }
}
if ($wg -and -not $SkipOnline) {
    # Never --accept-source-agreements: if WinGet asks, that is reported, not answered.
    $t0 = Get-Date
    $raw = & winget.exe list --upgrade-available --disable-interactivity 2>&1 | Out-String
    Say ('winget list --upgrade-available: exit {0}, {1:N1} s, {2} lines' -f $LASTEXITCODE, ((Get-Date) - $t0).TotalSeconds, @($raw -split "`r?`n").Count)
    if ($raw -match 'agreement|Vereinbarung|contrat|acuerdo') { Say 'WinGet asked for its source agreement to be accepted (not accepted by this probe).' }
    [IO.File]::WriteAllText((Join-Path $out 'winget-list-upgrade.txt'), (Hide $raw), (New-Object Text.UTF8Encoding($false)))
    Say 'Saved the raw text table to probe-output\winget-list-upgrade.txt (needed to parse it in your language).'
    $pins = & winget.exe pin list --disable-interactivity 2>&1 | Out-String
    Say ('winget pin list: exit {0}, {1} lines' -f $LASTEXITCODE, @($pins -split "`r?`n" | Where-Object { $_.Trim() }).Count)
    [IO.File]::WriteAllText((Join-Path $out 'winget-pins.txt'), (Hide $pins), (New-Object Text.UTF8Encoding($false)))
}

# ---------------------------------------------------------------- 2. UniGetUI
Say ''
Say '== 2. UniGetUI =='
$cands = @(
    (Join-Path $env:LOCALAPPDATA 'UniGetUI'),
    (Join-Path $env:APPDATA 'UniGetUI'),
    (Join-Path $env:USERPROFILE '.wingetui'),
    (Join-Path $env:LOCALAPPDATA 'Programs\UniGetUI'),
    (Join-Path $env:ProgramFiles 'UniGetUI')
)
foreach ($c in $cands) {
    if (Test-Path -LiteralPath $c) {
        Say ('Found: {0}' -f (Hide $c))
        Get-ChildItem -LiteralPath $c -Recurse -File -Depth 2 -ErrorAction SilentlyContinue |
            Where-Object { $_.Name -match 'ignor|setting|\.json$|\.db$' -and $_.Length -lt 50MB } | Select-Object -First 40 |
            ForEach-Object { Say ('  {0}  ({1:N0} bytes)' -f (Hide $_.FullName), $_.Length) }
    }
}
$ig = Get-ChildItem -LiteralPath (Join-Path $env:USERPROFILE '.wingetui') -Filter '*IgnoredPackageUpdates*' -ErrorAction SilentlyContinue | Select-Object -First 1
if (-not $ig) { $ig = Get-ChildItem -Path @((Join-Path $env:LOCALAPPDATA 'UniGetUI'), (Join-Path $env:APPDATA 'UniGetUI')) -Recurse -Filter '*IgnoredPackageUpdates*' -ErrorAction SilentlyContinue | Select-Object -First 1 }
if ($ig) {
    $txt = [IO.File]::ReadAllText($ig.FullName)
    Say ('Ignored-updates file: {0}, starts with: {1}' -f (Hide $ig.FullName), ($txt.Substring(0, [Math]::Min(160, $txt.Length)) -replace "`r?`n", ' '))
} else { Say 'No ignored-updates file found (UniGetUI not installed, or keeps it elsewhere).' }

# ---------------------------------------------------------------- 3. CISA KEV
Say ''
Say '== 3. CISA Known Exploited Vulnerabilities =='
$kevUrl = 'https://www.cisa.gov/sites/default/files/feeds/known_exploited_vulnerabilities.json'
if ($SkipOnline) { Say 'Skipped (-SkipOnline).' } else {
    try {
        $t0 = Get-Date
        $r = Invoke-WebRequest -Uri $kevUrl -UseBasicParsing -UserAgent 'SystemDash-Probe/0.1' -TimeoutSec 60
        $j = $r.Content | ConvertFrom-Json
        Say ('{0}: HTTP {1}, {2:N0} bytes, {3:N1} s' -f $kevUrl, $r.StatusCode, $r.RawContentLength, ((Get-Date) - $t0).TotalSeconds)
        Say ('catalogVersion {0}, dateReleased {1}, count {2}' -f $j.catalogVersion, $j.dateReleased, @($j.vulnerabilities).Count)
        Say ('Fields: {0}' -f ((@($j.vulnerabilities)[0] | Get-Member -MemberType NoteProperty | ForEach-Object { $_.Name }) -join ', '))
        $win = @($j.vulnerabilities | Where-Object { $_.vendorProject -match 'Google|Mozilla|7-Zip|RARLAB|Adobe|Oracle|Zoom|VideoLAN|Notepad' } | Sort-Object dateAdded -Descending | Select-Object -First 8)
        foreach ($v in $win) { Say ('  {0} | {1} | {2} | {3}' -f $v.cveID, $v.vendorProject, $v.product, $v.dateAdded) }
    } catch { Say ('KEV download failed: {0}' -f $_.Exception.Message) }
}

# ---------------------------------------------------------------- 4. HWiNFO
Say ''
Say '== 4. HWiNFO =='
$hw = Get-Process -Name 'HWiNFO64', 'HWiNFO32', 'HWiNFO' -ErrorAction SilentlyContinue | Select-Object -First 1
Say ('HWiNFO running: {0}' -f $(if ($hw) { 'yes ({0} {1})' -f $hw.ProcessName, $hw.MainModule.FileVersion } else { 'no' }))
try {
    $mmf = [IO.MemoryMappedFiles.MemoryMappedFile]::OpenExisting('Global\HWiNFO_SENS_SM2', [IO.MemoryMappedFiles.MemoryMappedFileRights]::Read)
    # copy the whole block once (a view stream), then read from the copy
    $vs = $mmf.CreateViewStream(0, 0, [IO.MemoryMappedFiles.MemoryMappedFileAccess]::Read)
    $hd = New-Object byte[] 44; [void]$vs.Read($hd, 0, 44)
    $sig = [BitConverter]::ToUInt32($hd, 0); $ver = [BitConverter]::ToUInt32($hd, 4); $rev = [BitConverter]::ToUInt32($hd, 8)
    $sOff = [BitConverter]::ToUInt32($hd, 20); $sSize = [BitConverter]::ToUInt32($hd, 24); $sNum = [BitConverter]::ToUInt32($hd, 28)
    $rOff = [BitConverter]::ToUInt32($hd, 32); $rSize = [BitConverter]::ToUInt32($hd, 36); $rNum = [BitConverter]::ToUInt32($hd, 40)
    Say ('Shared memory: open. Signature 0x{0:X8}, version {1}.{2}, {3} sensors ({4} bytes each), {5} readings ({6} bytes each)' -f $sig, $ver, $rev, $sNum, $sSize, $rNum, $rSize)
    $total = [int]($rOff + $rNum * $rSize); $all = New-Object byte[] $total
    [void]$vs.Seek(0, 'Begin'); $got = 0; while ($got -lt $total) { $n = $vs.Read($all, $got, $total - $got); if ($n -le 0) { break }; $got += $n }
    $kinds = @{ 0 = 'none'; 1 = 'temp'; 2 = 'volt'; 3 = 'fan'; 4 = 'current'; 5 = 'power'; 6 = 'clock'; 7 = 'usage'; 8 = 'other' }
    $str = { param($o, $l) $t = [Text.Encoding]::Default.GetString($all, $o, $l); $z = $t.IndexOf([char]0); if ($z -ge 0) { $t.Substring(0, $z) } else { $t } }
    for ($i = 0; $i -lt [Math]::Min(12, $rNum); $i++) {
        $b = $rOff + $i * $rSize
        Say ('  [{0}] {1} = {2:N2} {3}' -f $kinds[[int][BitConverter]::ToUInt32($all, $b)], (& $str ($b + 12) 128), [BitConverter]::ToDouble($all, $b + 284), (& $str ($b + 268) 16))
    }
    $vs.Dispose(); $mmf.Dispose()
} catch { Say ('Shared memory: not open ({0}). In HWiNFO: Settings > Shared Memory Support (free version: on for 12 hours at a time).' -f $_.Exception.GetType().Name) }
$vsb = 'HKCU:\Software\HWiNFO64\VSB'
if (Test-Path $vsb) {
    $p = Get-ItemProperty $vsb
    $n = @($p.PSObject.Properties | Where-Object { $_.Name -match '^Label\d+$' }).Count
    Say ('HWiNFO Gadget registry: {0} values shared' -f $n)
    for ($i = 0; $i -lt [Math]::Min(8, $n); $i++) { Say ('  {0} | {1} | {2}' -f $p.("Sensor$i"), $p.("Label$i"), $p.("Value$i")) }
} else { Say 'HWiNFO Gadget registry: not found (HWiNFO > Settings > HWiNFO Gadget, tick the sensors to share).' }

$path = Join-Path $out ('probe-report-{0}.txt' -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
[IO.File]::WriteAllText($path, (Hide ($report -join "`r`n")), (New-Object Text.UTF8Encoding($false)))
Write-Host ''
Write-Host ('Report saved to {0}. Read it before sharing it.' -f $path) -ForegroundColor Yellow
