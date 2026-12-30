param([switch]$ListOnly)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot\Devices.ps1"
try { [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12 } catch { }
Add-Type -AssemblyName System.Web
$site = 'https://www.catalog.update.microsoft.com'
$build = [Environment]::OSVersion.Version.Build
$pnputil = Join-Path $env:SystemRoot 'System32\pnputil.exe'
$versions = [ordered]@{ '25H2' = 26200; '24H2' = 26100; '23H2' = 22631; '22H2' = 22621; '21H2' = 22000; 'Vibranium' = 19041; '2004' = 19041; '1903' = 18362; '1809' = 17763; '1803' = 17134; '1709' = 16299; '1703' = 15063; '1607' = 14393 }

function Get-MinBuild([string]$products) {
    $best = [int]::MaxValue
    foreach ($one in $products -split '(?<=Drivers)\s*,\s*') {
        if ($one -notmatch 'Windows (10|11)') { continue }
        $eleven = $Matches[1] -eq '11'
        $b = if ($eleven) { 22000 } else { 10240 }
        foreach ($n in $versions.Keys) { if ($one -match "\b$n\b") { $b = $versions[$n]; if (-not $eleven -and $b -ge 22000) { $b = 19041 }; break } }
        if ($b -lt $best) { $best = $b }
    }
    return $best
}

function Find-Catalog([string]$id) {
    $html = (Invoke-WebRequest "$site/Search.aspx?q=$([Uri]::EscapeDataString($id))" -UseBasicParsing -TimeoutSec 60).Content
    $all = [regex]::Matches($html, '(?s)<tr id="([0-9a-f-]{36})_R\d+".*?</tr>')
    $script:fullPage = $all.Count -ge 25
    $rows = foreach ($m in $all) {
        $guid = $m.Groups[1].Value
        $cells = @([regex]::Matches($m.Value, '(?s)<td[^>]*>(.*?)</td>') | ForEach-Object { ([Web.HttpUtility]::HtmlDecode(($_.Groups[1].Value -replace '<[^>]+>', ' ')) -replace '\s+', ' ').Trim() })
        if ($cells.Count -lt 7 -or $cells[3] -notmatch '^Drivers') { continue }
        $min = Get-MinBuild $cells[2]
        if ($min -gt $build) { continue }
        $date = [datetime]::MinValue
        [void][datetime]::TryParse($cells[4], [Globalization.CultureInfo]::GetCultureInfo('en-US'), [Globalization.DateTimeStyles]::None, [ref]$date)
        [pscustomobject]@{ Guid = $guid; Title = $cells[1]; Version = $cells[5]; Date = $date; Min = $min; Size = ($cells[6] -replace '\s+\d+$', '') }
    }
    @($rows | Sort-Object @{ e = 'Date'; Descending = $true }, @{ e = 'Min'; Descending = $true } | Group-Object Version | ForEach-Object { $_.Group[0] } |
        Sort-Object Date -Descending | Select-Object -First 4)
}

function Find-Newest([string]$id) {
    $rows = @(Find-Catalog $id)
    foreach ($tag in @(if ($build -ge 26100) { '24H2' }; if ($build -ge 22621) { '22H2' }; 'Vibranium', '"Windows 10"')) {
        if ($rows -or -not $fullPage) { break }
        $rows = @(Find-Catalog "$id $tag")
    }
    return $rows
}

function Save-Update($row, [string]$dir) {
    $body = @{ updateIDs = "[{`"size`":0,`"languages`":`"`",`"uidInfo`":`"$($row.Guid)`",`"updateID`":`"$($row.Guid)`"}]" }
    $js = (Invoke-WebRequest "$site/DownloadDialog.aspx" -Method Post -Body $body -UseBasicParsing -TimeoutSec 60).Content
    $url = [regex]::Match($js, "files\[0\]\.url\s*=\s*'([^']+)'").Groups[1].Value
    $sum = [regex]::Match($js, "files\[0\]\.sha256\s*=\s*'([^']*)'").Groups[1].Value
    if (-not $url) { throw 'the catalog gave no download' }
    if (-not $sum) { throw 'the catalog gave no checksum' }
    if (([Uri]$url).Host -notmatch '(^|\.)(windowsupdate|microsoft)\.com$') { throw "unexpected download address: $(([Uri]$url).Host)" }
    $cab = Join-Path $dir 'driver.cab'
    Invoke-WebRequest $url -OutFile $cab -UseBasicParsing -TimeoutSec 1800
    if ([Convert]::ToBase64String([Security.Cryptography.SHA256]::Create().ComputeHash([IO.File]::ReadAllBytes($cab))) -ne $sum) { throw 'the download is damaged' }
    $to = Join-Path $dir 'files'
    New-Item -ItemType Directory -Force $to | Out-Null
    & "$env:SystemRoot\System32\expand.exe" '-F:*' $cab $to | Out-Null
    if (-not (Get-ChildItem $to -Recurse -Filter '*.inf')) { throw 'the download has no driver in it' }
    return $to
}

function Test-Missing([string]$id) { @(Get-RosDevices | Where-Object Id -eq $id).Count -gt 0 }

if (-not $ListOnly -and -not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Write-Output 'Run as administrator - nothing was changed.'; exit 1 }
$todo = @(Get-RosDevices)
if (-not $todo) { Write-Output 'Every device has a working driver.'; exit 0 }
$ok = 0; $left = @(); $offline = $false
$root = Join-Path $env:SystemRoot ('Temp\ReimaginedOS-Drivers-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
try {
    foreach ($d in $todo) {
        if (-not (Test-Missing $d.Id)) { Write-Output "$($d.Name): done together with another driver"; $ok++; continue }
        Write-Output "Looking for: $($d.Name)"
        $ids = @($d.HardwareIds | ForEach-Object { $_ -replace '&REV_[0-9A-F]+.*$', '' -replace '&CC_[0-9A-F]+$', '' } | Select-Object -Unique)
        $rows = @()
        foreach ($i in $ids) {
            try { $rows = @(Find-Newest $i) } catch { $offline = $true; Write-Output "  $($_.Exception.Message)"; break }
            if ($rows) { break }
        }
        if ($offline) { break }
        if (-not $rows) { Write-Output '  Microsoft has no driver for it.'; $left += $d.Name; continue }
        if ($ListOnly) { foreach ($r in $rows) { Write-Output "  $($r.Title), $($r.Date.ToString('yyyy-MM-dd')), $($r.Size), build $($r.Min) or newer" }; continue }
        $done = $false
        foreach ($r in $rows) {
            $dir = Join-Path $root ([guid]::NewGuid().ToString('N').Substring(0, 8))
            New-Item -ItemType Directory -Force $dir | Out-Null
            try {
                Write-Output "  $($r.Title), $($r.Date.ToString('yyyy-MM-dd')), $($r.Size)"
                $files = Save-Update $r $dir
                & $pnputil /add-driver "$files\*.inf" /subdirs /install | Out-Null
                Start-Sleep -Seconds 3
                if (-not (Test-Missing $d.Id)) { $done = $true; break }
                Write-Output '  This one does not fit, trying an older one.'
            } catch { Write-Output "  $($_.Exception.Message)" }
            finally { Remove-Item $dir -Recurse -Force -ErrorAction SilentlyContinue }
        }
        if ($done) { $ok++; Write-Output "  Installed: $($d.Name)" } else { $left += $d.Name }
    }
} finally { Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue }
if ($offline) { Write-Output "$ok of $($todo.Count) drivers installed. The Microsoft Update Catalog can't be reached: check the internet connection."; exit 1 }
if ($ListOnly) { exit 0 }
if ($left) { Write-Output "$ok of $($todo.Count) drivers installed. Still missing: $($left -join ', '). Look on the support page of your PC or mainboard."; exit 1 }
Write-Output "$ok of $($todo.Count) drivers installed."
exit 0
