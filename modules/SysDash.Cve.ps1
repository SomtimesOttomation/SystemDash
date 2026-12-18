<#
.SYNOPSIS
    SystemDash CVE verification: is this installed version really affected? Not AI. Loaded into task runspaces (the
    Verify exposure button) and the Analyst's runspace (its verify_cve tool).
.DESCRIPTION
    The software check flags an out-of-date app when CISA's known-exploited list names it, matched by name only.
    This compares the installed version with the affected version ranges NVD publishes for the CVE (CPE match data:
    versionStartIncluding / versionStartExcluding / versionEndIncluding / versionEndExcluding) and gives a verdict:
      confirmed     the installed version is inside an affected range       ("Confirmed exposure")
      not-exposed   NVD lists the product, and this version is outside every range ("Not exposed (patched)")
      inconclusive  NVD has no usable ranges for this product, or the versions cannot be compared
    One request to services.nvd.nist.gov per CVE, only when asked, cached for 24 hours. Verdicts are kept in
    the cache folder (cve-verdicts.json) so the next Check for updates shows them on the issue.
#>

function Get-SdCveTokens {
    param([string]$Text)
    $stop = @('the', 'for', 'and', 'x64', 'x86', 'arm64', 'en', 'us', 'edition', 'version', 'inc', 'corp', 'corporation', 'llc', 'ltd', 'app', 'desktop', 'client', 'bit')
    return @(([regex]::Matches($Text.ToLower(), '[a-z0-9]+') | ForEach-Object { $_.Value }) | Where-Object { $_.Length -ge 2 -and $stop -notcontains $_ -and $_ -notmatch '^\d+$' })
}
function Test-SdCpeProduct {
    <# Does a CPE (cpe:2.3:a:vendor:product:...) name this app? The CPE product's words must all be in the app's name. #>
    param([string]$Criteria, [string]$Product)
    $parts = $Criteria.Split(':')
    if ($parts.Count -lt 6) { return $false }
    $cpeWords = Get-SdCveTokens ($parts[4] -replace '[_\-]', ' ')
    $appWords = Get-SdCveTokens $Product
    if (-not $cpeWords.Count -or -not $appWords.Count) { return $false }
    foreach ($w in $cpeWords) { if ($appWords -notcontains $w) { return $false } }
    return $true
}
function Get-SdNvdCve {
    param([string]$Cve, $Limits, $Shared)
    $dir = Join-Path $Limits.cacheDir 'nvd'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $file = Join-Path $dir ($Cve + '.json')
    if ((Test-Path -LiteralPath $file) -and ((Get-Date) - (Get-Item -LiteralPath $file).LastWriteTime).TotalHours -lt 24) { return ([IO.File]::ReadAllText($file) | ConvertFrom-Json) }
    $hostKey = 'services.nvd.nist.gov'
    if ($Shared) { if (-not $Shared.ByHost.ContainsKey($hostKey)) { $Shared.ByHost[$hostKey] = @{ requests = 0; bytes = [long]0; errors = 0 } }; $Shared.Requests++; $Shared.ByHost[$hostKey].requests++ }
    $t0 = Get-Date
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $resp = Invoke-WebRequest -Uri ('https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=' + $Cve) -UseBasicParsing -UserAgent $Limits.userAgent -TimeoutSec 45
    } catch {
        if ($Shared) { $Shared.Errors++; $Shared.ByHost[$hostKey].errors++ }
        throw ('NVD did not answer: ' + (($_.Exception.Message -split "`r?`n")[0]))
    }
    $text = [string]$resp.Content
    if ($Shared) {
        $n = [Text.Encoding]::UTF8.GetByteCount($text); $Shared.Bytes += $n; $Shared.ByHost[$hostKey].bytes += $n
        [void]$Shared.Last.Insert(0, @{ at = $t0.ToString('o'); key = 'Verify ' + $Cve; host = $hostKey; bytes = $n; ms = [int]((Get-Date) - $t0).TotalMilliseconds; ok = $true })
        while ($Shared.Last.Count -gt 40) { $Shared.Last.RemoveAt(40) }
    }
    [IO.File]::WriteAllText($file, $text, (New-Object Text.UTF8Encoding($false)))
    return ($text | ConvertFrom-Json)
}
function Test-SdInRange {
    <# $true inside, $false outside, $null when the versions cannot be compared. #>
    param([string]$V, $M)
    $bounds = 0
    if ($M.versionStartIncluding) { $bounds++; $c = Compare-SdVersion ([string]$M.versionStartIncluding) $V; if ($null -eq $c) { return $null }; if ($c -lt 0) { return $false } }
    if ($M.versionStartExcluding) { $bounds++; $c = Compare-SdVersion ([string]$M.versionStartExcluding) $V; if ($null -eq $c) { return $null }; if ($c -le 0) { return $false } }
    if ($M.versionEndIncluding) { $bounds++; $c = Compare-SdVersion $V ([string]$M.versionEndIncluding); if ($null -eq $c) { return $null }; if ($c -lt 0) { return $false } }
    if ($M.versionEndExcluding) { $bounds++; $c = Compare-SdVersion $V ([string]$M.versionEndExcluding); if ($null -eq $c) { return $null }; if ($c -le 0) { return $false } }
    if (-not $bounds) {
        $exact = [string]([string]$M.criteria).Split(':')[5]
        if ($exact -eq '*' -or $exact -eq '-' -or -not $exact) { return $null }       # "every version": nothing to compare
        $c = Compare-SdVersion $exact $V
        if ($null -eq $c) { return $null }
        return ($c -eq 0)
    }
    return $true
}
function Get-SdCveVerdict {
    param([string]$Cve, [string]$Product, [string]$Version, $Limits, $Shared)
    $Cve = $Cve.Trim().ToUpper()
    if ($Cve -notmatch '^CVE-\d{4}-\d{4,7}$') { throw 'That is not a CVE id.' }
    $v = [ordered]@{ cve = $Cve; product = $Product; version = $Version; verdict = 'inconclusive'; label = 'Inconclusive'; reason = ''; evidence = @(); fixedIn = ''
        url = 'https://nvd.nist.gov/vuln/detail/' + $Cve; source = 'NVD (National Vulnerability Database)'; at = (Get-Date).ToString('o') }
    $ev = New-Object System.Collections.ArrayList
    $j = Get-SdNvdCve $Cve $Limits $Shared
    $item = @($j.vulnerabilities)[0]
    if (-not $item) { $v.reason = 'NVD has no record of this CVE yet.'; return $v }
    $c = $item.cve
    [void]$ev.Add(('NVD status: {0}, last modified {1}' -f $c.vulnStatus, ([string]$c.lastModified).Substring(0, [Math]::Min(10, ([string]$c.lastModified).Length))))
    $all = @($c.configurations | ForEach-Object { $_.nodes } | ForEach-Object { $_.cpeMatch } | Where-Object { $_ -and $_.vulnerable })
    if (-not $all.Count) { $v.reason = 'NVD has not published which versions are affected yet (no CPE data). Check the vendor''s advisory.'; $v.evidence = @($ev); return $v }
    $mine = @($all | Where-Object { Test-SdCpeProduct ([string]$_.criteria) $Product })
    $names = @($all | ForEach-Object { ([string]$_.criteria).Split(':')[3..4] -join ' ' } | Select-Object -Unique)
    [void]$ev.Add('NVD lists: ' + (($names | Select-Object -First 6) -join ', '))
    if (-not $mine.Count) {
        $v.reason = ('None of the products NVD lists for this CVE is "{0}". If it is built on one of them (for example a Chromium browser), its own version numbers differ: check its maker''s advisory.' -f $Product)
        $v.evidence = @($ev); return $v
    }
    $inside = $false; $outside = 0; $unknown = 0; $fixed = @()
    foreach ($m in $mine) {
        $range = @()
        if ($m.versionStartIncluding) { $range += ('from ' + $m.versionStartIncluding) }
        if ($m.versionStartExcluding) { $range += ('after ' + $m.versionStartExcluding) }
        if ($m.versionEndIncluding) { $range += ('up to ' + $m.versionEndIncluding) }
        if ($m.versionEndExcluding) { $range += ('before ' + $m.versionEndExcluding); $fixed += [string]$m.versionEndExcluding }
        if (-not $range.Count) { $range = @('version ' + ([string]$m.criteria).Split(':')[5]) }
        $r = Test-SdInRange $Version $m
        if ($r -eq $true) { $inside = $true } elseif ($r -eq $false) { $outside++ } else { $unknown++ }
        [void]$ev.Add(('{0}: affected {1} -> {2}' -f (([string]$m.criteria).Split(':')[4]), ($range -join ', '), $(if ($r -eq $true) { 'this version IS affected' } elseif ($r -eq $false) { 'this version is not' } else { 'cannot compare' })))
    }
    [void]$ev.Add('Installed: ' + $Version)
    if ($fixed.Count) { $v.fixedIn = ($fixed | Sort-Object { $_ } -Descending | Select-Object -First 1) }
    if ($inside) { $v.verdict = 'confirmed'; $v.label = 'Confirmed exposure'; $v.reason = ('Version {0} is inside a range NVD lists as affected.{1}' -f $Version, $(if ($v.fixedIn) { ' Fixed in ' + $v.fixedIn + '.' } else { '' })) }
    elseif ($outside -and -not $unknown) { $v.verdict = 'not-exposed'; $v.label = 'Not exposed (patched)'; $v.reason = ('Version {0} is outside every range NVD lists as affected.' -f $Version) }
    else { $v.reason = 'Some of NVD''s ranges cannot be compared with this version number. Check the vendor''s advisory.' }
    $v.evidence = @($ev)
    return $v
}
function Save-SdCveVerdict {
    param($Verdict, $Limits)
    $file = Join-Path $Limits.cacheDir 'cve-verdicts.json'
    $all = @{}
    try { if (Test-Path -LiteralPath $file) { $j = [IO.File]::ReadAllText($file) | ConvertFrom-Json; foreach ($p in $j.PSObject.Properties) { $all[$p.Name] = $p.Value } } } catch { }
    $all[('{0}|{1}|{2}' -f $Verdict.cve, $Verdict.product, $Verdict.version)] = $Verdict
    [IO.File]::WriteAllText($file, (ConvertTo-Json -InputObject $all -Depth 6 -Compress), (New-Object Text.UTF8Encoding($false)))
}
function Invoke-SdCveTask {
    param($Ctx, $Arg)
    try {
        $v = Get-SdCveVerdict ([string]$Arg.cve) ([string]$Arg.product) ([string]$Arg.version) $Ctx.Limits $Ctx.Shared
        Save-SdCveVerdict $v $Ctx.Limits
        $Ctx.Out.Enqueue('{"event":"cve","data":' + (ConvertTo-Json -InputObject $v -Depth 6 -Compress) + '}')
    } catch {
        $Ctx.Out.Enqueue((ConvertTo-Json -InputObject @{ event = 'cve'; data = @{ cve = [string]$Arg.cve; product = [string]$Arg.product; version = [string]$Arg.version; verdict = 'error'; label = 'Could not verify'; reason = [string]$_.Exception.Message } } -Compress -Depth 4))
    }
}
