#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [ValidateSet('All', 'Prepare', 'Service', 'Commit', 'Boot', 'Media', 'Iso', 'Clean')]
    [string[]]$Stage = 'All',
    [string]$SourceIso,
    [string]$WorkDir,
    [string]$OutDir,
    [string]$OutName,
    [string]$EditionId = 'Professional',
    [ValidateSet('Balanced', 'Extreme', 'Baremetal', 'Custom')]
    [string]$Edition = 'Balanced',
    [ValidateSet('Balanced', 'Extreme')]
    [string]$Base = 'Balanced',
    [string]$Options = '',
    [string]$Wallpaper = '',
    [string]$UserName = 'reimaginedos',
    [string]$TimeZone = '',
    [string]$InputLocale = '',
    [string]$UserLocale = '',
    [switch]$PcDrivers,
    [string]$DriverFolder = '',
    [ValidateSet('Esd', 'Wim', 'Both')]
    [string]$InstallFormat = 'Esd',
    [switch]$TestVm,
    [string[]]$KeepStaged = @('Microsoft-Windows-Ethernet-Client-*', 'Microsoft-Windows-Wifi-Client-*', '*-Driver-*', '*Drivers*'),
    [switch]$KeepWork
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
trap { Write-Host "@@FAIL|$($_.Exception.GetBaseException().Message)"; exit 1 }
$sys = [Environment]::SystemDirectory
$env:PATH = "$sys;$env:SystemRoot;$sys\Wbem;$sys\WindowsPowerShell\v1.0;$env:PATH"
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
$KitTools = (Get-ItemProperty 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots' -ErrorAction SilentlyContinue).KitsRoot10
if ($KitTools) { $KitTools = Join-Path $KitTools 'Assessment and Deployment Kit\Deployment Tools\amd64' }
if (-not $WorkDir) { throw 'WorkDir is required' }
$pl = Join-Path (Split-Path $PSScriptRoot -Parent) 'payload'
$ws = [IO.Path]::GetFullPath($WorkDir).TrimEnd('\')
if (-not $OutDir) { $OutDir = "$ws\out" }
$marker = "$ws\.reimaginedos-build"
if ((Test-Path -LiteralPath $ws) -and -not (Test-Path -LiteralPath $marker) -and (Get-ChildItem -LiteralPath $ws -Force | Select-Object -First 1)) { throw "This folder has other files in it: $ws. Pick an empty one." }
New-Item -ItemType Directory -Force $ws | Out-Null
Set-Content -LiteralPath $marker -Value 'ReimaginedOS ISO Builder work folder. Safe to delete when no build is running.' -Encoding ascii
$scratchDir = "$ws\scratch"
New-Item -ItemType Directory -Force $scratchDir, "$ws\temp" | Out-Null
$env:TEMP = $env:TMP = "$ws\temp"
$Custom = $Edition -eq 'Custom'
$Kind = if ($Custom) { $Base } else { $Edition }
$Label = if ($Custom) { 'Custom ISO' } else { "$Edition Edition" }
$Bare = $Kind -eq 'Baremetal'
$Extreme = $Kind -in 'Extreme', 'Baremetal'
$CustomOptions = @('keep-store', 'keep-edge', 'keep-onedrive', 'keep-paint', 'keep-gamebar', 'no-photos', 'no-calculator', 'no-notepad', 'no-snipping', 'no-terminal',
    'no-defender', 'no-updates', 'no-printing', 'no-bluetooth', 'light', 'taskbar-left', 'no-transparency', 'new-menu', 'no-toolbox', 'no-links')
$ExtremeBaseOptions = @('keep-edge', 'keep-paint', 'no-terminal', 'no-toolbox', 'no-links')
$Picked = @($Options -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
if ($Picked -and -not $Custom) { throw 'Options only work with the Custom edition' }
foreach ($o in $Picked) {
    if ($CustomOptions -notcontains $o) { throw "Unknown option: $o" }
    if ($Extreme -and $ExtremeBaseOptions -notcontains $o) { throw "This option needs the Windows desktop as the starting point: $o" }
}
if ($Wallpaper) {
    if (-not $Custom) { throw 'A wallpaper only works with the Custom edition' }
    if (-not (Test-Path -LiteralPath $Wallpaper -PathType Leaf)) { throw "The wallpaper isn't there any more: $Wallpaper" }
}
if ($UserName -notmatch '^[A-Za-z0-9]([A-Za-z0-9 _-]{0,18}[A-Za-z0-9])?$') { throw 'The user name can only have 1 to 20 letters, numbers, spaces, - and _' }
function Has([string]$option) { $Picked -contains $option }
function Get-SetupLocale([string]$name) {
    if (-not $name) { return 'en-US' }
    try { $c = [Globalization.CultureInfo]::GetCultureInfo($name) } catch { return 'en-US' }
    if ($c.IsNeutralCulture -or $c.LCID -gt 0xffff -or -not ($c.LCID -band 0x3ff) -or [Globalization.CultureInfo]::GetCultureInfo($c.LCID).Name -ne $c.Name) { return 'en-US' }
    return $c.Name
}
if ($TimeZone -and -not ([TimeZoneInfo]::GetSystemTimeZones() | Where-Object Id -eq $TimeZone)) { throw "Unknown time zone: $TimeZone" }
if ($InputLocale -and $InputLocale -notmatch '^[0-9a-fA-F]{4}:[0-9a-fA-F]{8}(;[0-9a-fA-F]{4}:[0-9a-fA-F]{8})*$') { throw "Unknown keyboard layout: $InputLocale" }
$InputLocale = @($InputLocale -split ';' | Where-Object { $_ -and ([Convert]::ToInt32($_.Substring(0, 4), 16) -band 0x3ff) }) -join ';'
if ($UserLocale -and $UserLocale -notmatch '^[A-Za-z]{2,3}(-[A-Za-z0-9]{2,8}){0,2}$') { throw "Unknown region format: $UserLocale" }
$SetupLocale = Get-SetupLocale $UserLocale
if ($DriverFolder -match '^[A-Za-z]:$') { $DriverFolder += '\' }
if ($DriverFolder -and -not (Test-Path -LiteralPath $DriverFolder -PathType Container)) { throw "The driver folder isn't there any more: $DriverFolder" }
$NoDefender = $Extreme -or (Has 'no-defender')
$NoUpdates = $Extreme -or (Has 'no-updates')
$Late = $NoDefender -or $NoUpdates
if ($Bare -and -not $PSBoundParameters.ContainsKey('UserName')) { $UserName = 'User' }
$wk = "$ws\$($Edition.ToLower())"
$VersionText = "0.3V $(if ($Custom) { $Label } else { $Edition })"
$P = @{
    Iso = ''; Install = ''; Pb = "$pl\playbook"; Work = $wk; Wim = "$wk\wim"; Mount = "$ws\mount\install"; MountBoot = "$ws\mount\boot"; MountRe = "$ws\mount\winre"
    Media = "$wk\media"; Out = $OutDir; Logs = "$ws\logs"; Brand = "$wk\branding"; BrandSrc = "$pl\branding\$($Kind.ToLower())"; Tpl = "$PSScriptRoot\templates"
    Wimlib = "$pl\wimlib\wimlib-imagex.exe"; Splash = "$pl\splash"; OpenShell = "$pl\openshell\OpenShellSetup_4_4_196.exe"
    Toolbox = "$pl\toolbox"; PostInstall = "$pl\postinstall"; SetupApp = "$pl\setup"; ShellApp = "$pl\shell"; RustApps = "$pl\apps"
    CancelFlag = "$ws\cancel.flag"
}
. "$PSScriptRoot\lib\Playbook.ps1"
. "$PSScriptRoot\lib\Offline.ps1"
. "$PSScriptRoot\lib\Branding.ps1"
. "$PSScriptRoot\lib\Basebrd.ps1"
. "$PSScriptRoot\lib\Iso.ps1"
. "$PSScriptRoot\lib\Uup.ps1"

$Stage = @($Stage | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
if ($Stage -contains 'All') { $Stage = 'Prepare', 'Service', 'Commit', 'Boot', 'Media', 'Iso' }
New-Item -ItemType Directory -Force $P.Logs, $P.Work, $P.Wim, $P.Out | Out-Null
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
Start-Transcript -Path "$($P.Logs)\build-$Edition-$stamp.log" -Force | Out-Null

function Test-Cancel { if (Test-Path -LiteralPath $P.CancelFlag) { throw 'Cancelled' } }
function Step([string]$m) { Test-Cancel; Write-Host "`n=== $m ==="; Write-Host "@@STEP|$m" }
function Note([string]$m) { Write-Host "  $m" }
function Invoke-Native([string]$exe, [string[]]$argv, [int[]]$ok = @(0)) {
    Test-Cancel
    & $exe @argv
    $code = $LASTEXITCODE
    Test-Cancel
    if ($ok -notcontains $code) { throw "$([IO.Path]::GetFileName($exe)) failed ($code): $($argv -join ' ')" }
}
function Dism([string[]]$argv, [int[]]$ok = @(0, 3010)) {
    if ($argv[0] -like '/Image:*' -and -not ($argv -like '/ScratchDir:*')) { New-Item -ItemType Directory -Force $scratchDir | Out-Null; $argv += "/ScratchDir:$scratchDir" }
    if ($argv[0] -eq '/Mount-Image') { Mount-Image $argv }
    elseif ($argv[0] -eq '/Unmount-Image' -and $argv -contains '/Commit') { Save-Image ($argv | Where-Object { $_ -like '/MountDir:*' }) }
    else { Invoke-Native 'dism.exe' (@('/English', '/NoRestart') + $argv) $ok }
}
function Mount-Image([string[]]$argv) {
    try { Invoke-Native 'dism.exe' (@('/English') + $argv) }
    catch {
        Test-Cancel
        Note "opening the image failed, trying once more: $($_.Exception.Message)"
        $dir = ($argv | Where-Object { $_ -like '/MountDir:*' }).Substring(10)
        & dism.exe /English /Unmount-Image "/MountDir:$dir" /Discard | Out-Null
        & dism.exe /English /Cleanup-Wim | Out-Null
        Start-Sleep -Seconds 10
        Invoke-Native 'dism.exe' (@('/English') + $argv)
    }
}
function Save-Image([string]$mountArg) {
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    try { Invoke-Native 'dism.exe' @('/English', '/Unmount-Image', $mountArg, '/Commit'); return }
    catch { Test-Cancel; $saved = $_.Exception.Message -match '\(-1052638953\)'; Note "$(if ($saved) { 'the image is saved but a file in it is still open, closing it again' } else { 'saving the image failed, trying again' }): $($_.Exception.Message)" }
    for ($try = 1; -not $saved; $try++) {
        Start-Sleep -Seconds (10 * $try)
        try { Invoke-Native 'dism.exe' @('/English', '/Commit-Image', $mountArg); $saved = $true }
        catch { if ($try -ge 3) { throw }; Test-Cancel; Note "still can't save it, trying again: $($_.Exception.Message)" }
    }
    for ($try = 1; ; $try++) {
        try { Invoke-Native 'dism.exe' @('/English', '/Unmount-Image', $mountArg, '/Discard'); return }
        catch { if ($try -ge 4) { throw }; Test-Cancel; Start-Sleep -Seconds (10 * $try) }
    }
}
function Get-Failure([string]$message) {
    foreach ($root in @([IO.Path]::GetPathRoot($ws), [IO.Path]::GetPathRoot($env:SystemRoot)) | Select-Object -Unique) {
        if ((New-Object IO.DriveInfo $root).AvailableFreeSpace -lt 500MB) { return "Drive $($root.Substring(0, 2)) is full. Free up some space and start again. ($message)" }
    }
    if ($message -notmatch '^(\S+) failed \((-?\d+)\)') { return $message }
    $tool = $Matches[1]; $code = [int64]$Matches[2] -band 0xFFFFFFFFL
    if ($tool -ne 'dism.exe') { return $message }
    if (($code -band 0xFFFF0000L) -eq 0x80070000L) { $code = $code -band 0xFFFF }
    $hint = switch ($code) {
        { $_ -in 5, 32, 1224, 1726 } { 'Something on this PC blocked the build, usually an antivirus. Restart the PC, pause the antivirus and try again.' }
        { $_ -in 112, 39 } { 'The drive ran out of space.' }
        { $_ -in 8, 14, 1450, 1455 } { 'The PC ran out of memory. Close other programs and try again.' }
        { $_ -in 13, 23, 1392, 1393, 1117 } { 'A file could not be read. Delete the Windows download and get it again. If that does not help, check the drive for errors.' }
        87 { 'The Windows image tool on this PC is stuck. Restart the PC and try again.' }
        { $_ -ge 0xC1420100L -and $_ -le 0xC14201FFL } { 'Windows could not open or close the image. Restart the PC and try again.' }
    }
    if ($hint) { "$hint (dism.exe error $('0x{0:X}' -f $code))" } else { $message }
}
function Test-Files {
    $list = "$PSScriptRoot\files.txt"
    if (-not (Test-Path -LiteralPath $list)) { return }
    $base = Split-Path $PSScriptRoot -Parent
    $gone = @(foreach ($line in [IO.File]::ReadAllLines($list)) {
        $size, $name = $line.Split('|', 2)
        $file = New-Object IO.FileInfo "$base\$name"
        if (-not $file.Exists -or $file.Length -ne [int64]$size) { $name }
    })
    if ($gone) { throw "$($gone.Count) of the builder's own files are missing or damaged, for example $($gone[0]). An antivirus may have removed them. Extract the whole zip again to a new folder." }
}
function Invoke-Quiet([string]$commandLine) { & cmd.exe /d /c "$commandLine >nul 2>&1"; return $LASTEXITCODE }
function Grant-ImageAccess([string]$path) {
    if (Test-Path -LiteralPath $path -PathType Container) {
        $null = Invoke-Quiet "takeown.exe /F `"$path`" /R /A /D Y"
        $null = Invoke-Quiet "icacls.exe `"$path`" /grant *S-1-5-32-544:F /T /C /Q"
    } elseif (Test-Path -LiteralPath $path) {
        $null = Invoke-Quiet "takeown.exe /F `"$path`" /A"
        $null = Invoke-Quiet "icacls.exe `"$path`" /grant *S-1-5-32-544:F /C /Q"
    }
}
function Test-Mounted([string]$dir) { (& dism.exe /English /Get-MountedWimInfo) -match [regex]::Escape($dir) }

function Test-ImageTool { try { $null = & dism.exe /English /Get-MountedWimInfo; $LASTEXITCODE -eq 0 } catch { $false } }
function Select-ImageTool {
    $writer = "$KitTools\Oscdimg\oscdimg.exe"
    if (-not [Type]::GetTypeFromProgID('IMAPI2FS.MsftFileSystemImage') -and -not ($KitTools -and (Test-Path -LiteralPath $writer))) { throw $NoWriter }
    if (Test-ImageTool) { $script:ToolReady = $true; return }
    if ($KitTools -and (Test-Path -LiteralPath "$KitTools\DISM\dism.exe")) {
        $env:PATH = "$KitTools\DISM;$env:PATH"
        if (Test-ImageTool) { $script:ToolReady = $true; Note "this PC's own DISM doesn't work, using Microsoft's Deployment Tools: $KitTools\DISM"; return }
        throw "DISM, the Windows image tool, doesn't work on this PC, and neither does the one from Microsoft's Deployment Tools. Restart the PC and start the build again."
    }
    Write-Host '@@KIT|'
    throw "DISM, the Windows image tool, doesn't work on this PC. Press Start again and I offer to install Microsoft's free tools, so the build can use those instead. Sometimes restarting the PC is enough."
}

function Get-Selection([ValidateSet('Full', 'SetupSafe', 'Base')][string]$Mode = 'Full') {
    $sel = Get-PbDefaultOptions "$($P.Pb)\playbook.conf"
    $sel = @($sel | Where-Object { $_ -notin 'no-search', 'install-open-shell', 'install-runtimes', 'browser-brave' })
    $sel = $sel + @('keep-search', 'skip-runtimes', 'remove-store')
    if ($Custom) {
        $drop = @{ 'keep-store' = 'remove-store'; 'keep-edge' = 'remove-edge'; 'keep-onedrive' = 'remove-onedrive'; 'keep-paint' = 'remove-mspaint'; 'keep-gamebar' = 'remove-gamebar', 'remove-xbox'
            'light' = 'dark-mode'; 'new-menu' = 'legacy-context-menu' }
        $add = @{ 'no-photos' = 'remove-photos'; 'no-calculator' = 'remove-calculator'; 'no-notepad' = 'remove-notepad'; 'no-terminal' = 'remove-terminal'; 'no-printing' = 'remove-printing'
            'no-bluetooth' = 'remove-bt'; 'taskbar-left' = 'taskbar-left'; 'no-transparency' = 'disable-transparency' }
        foreach ($o in $Picked) {
            if ($drop[$o]) { $sel = @($sel | Where-Object { $_ -notin $drop[$o] }) }
            if ($add[$o]) { $sel += $add[$o] }
        }
    }
    if (-not $Late -or $Mode -eq 'Base') { return $sel }
    if (-not $Extreme) {
        if ($NoDefender) { $sel = @($sel | ForEach-Object { if ($_ -eq 'keep-defender') { 'delete-defender' } else { $_ } }) }
        if ($NoUpdates -and $Mode -eq 'Full') { $sel = @($sel | ForEach-Object { if ($_ -eq 'keep-wu') { 'disable-wu' } else { $_ } }) }
        return $sel
    }
    $map = @{ 'keep-defender' = 'delete-defender'; 'keep-ux' = 'ux-off' }
    if ($Mode -eq 'Full') { $map += @{ 'keep-wu' = 'disable-wu'; 'svc-balanced' = 'svc-extreme'; 'task-cleanup-standard' = 'task-cleanup-full' } }
    return @(@($sel | ForEach-Object { if ($map[$_]) { $map[$_] } else { $_ } }) + 'remove-photos' | Select-Object -Unique)
}

function Expand-SourceEsd {
    $d = "$($P.Work)\source"
    if (Test-Path $d) { Remove-Item $d -Recurse -Force }
    New-Item -ItemType Directory -Force $d | Out-Null
    Invoke-Native $P.Wimlib @('apply', $SourceIso, '1', $d, '--no-acls')
    Invoke-Native $P.Wimlib @('export', $SourceIso, '2', "$d\sources\boot.wim", '--compress=LZX')
    Invoke-Native $P.Wimlib @('export', $SourceIso, '3', "$d\sources\boot.wim", '--boot')
    $P.Iso = $d
    $P.Install = $SourceIso
}
function Open-Source {
    if (-not $SourceIso -or -not (Test-Path -LiteralPath $SourceIso)) { throw "Windows file not found: $SourceIso" }
    if (Test-UupFolder $SourceIso) { if ($Stage -contains 'Prepare') { Expand-SourceUup $SourceIso } else { $P.Iso = "$($P.Work)\source"; $P.Install = "$($P.Work)\uup\install.wim" } }
    elseif ([IO.Path]::GetExtension($SourceIso) -eq '.esd') { if ($Stage -contains 'Prepare') { Expand-SourceEsd } else { $P.Iso = "$($P.Work)\source"; $P.Install = $SourceIso } }
    else { Open-SourceIso }
    Assert-Media
    $script:Win10 = [Diagnostics.FileVersionInfo]::GetVersionInfo("$($P.Iso)\sources\setup.exe").FileBuildPart -lt 22000
    if ($Win10) { Set-Windows10Rules }
}
function Set-Windows10Rules {
    if (-not (Has 'keep-edge')) { $script:DeprovisionSystemApps += 'Microsoft.MicrosoftEdge_8wekyb3d8bbwe' }
    if ($NoDefender) {
        $script:DeprovisionSystemApps += 'Microsoft.Windows.SecHealthUI_cw5n1h2txyewy'
        $script:DefenderPaths += 'Windows\SystemApps\Microsoft.Windows.SecHealthUI_cw5n1h2txyewy'
    }
    if (Has 'keep-gamebar') { $script:KeepAppx += 'Microsoft.XboxGameOverlay'; $script:DropAppx += 'Microsoft.XboxApp' }
    if (Has 'no-notepad') { $script:RemoveCapabilities += 'Microsoft.Windows.Notepad' }
    Note 'Windows 10 rules are on'
}
function Set-Windows10Start {
    $pins = '<taskbar:DesktopApp DesktopApplicationID="Microsoft.Windows.Explorer" />'
    if (Has 'keep-edge') { $pins += '<taskbar:DesktopApp DesktopApplicationID="MSEdge" />' }
    if (Has 'keep-store') { $pins += '<taskbar:UWA AppUserModelID="Microsoft.WindowsStore_8wekyb3d8bbwe!App" />' }
    $xml = [IO.File]::ReadAllText("$($P.Tpl)\start-windows10.xml").Replace('{{PINS}}', $pins)
    if ($Bare -or (Has 'no-toolbox')) { $xml = $xml -replace '(?m)^.*ReimaginedOS ToolBox\.lnk.*\r?\n', '' }
    $null = [xml]$xml
    $dst = Join-Path $P.Mount 'Users\Default\AppData\Local\Microsoft\Windows\Shell'
    New-Item -ItemType Directory -Force $dst | Out-Null
    [IO.File]::WriteAllText("$dst\LayoutModification.xml", $xml, (New-Object Text.UTF8Encoding $false))
    Note 'Start and taskbar: ReimaginedOS layout for Windows 10'
}
function Assert-Source($img) {
    $w = $img.WINDOWS
    if ($w.ARCH -ne '9') { throw 'This is not the 64-bit (x64) Windows.' }
    $build = [int]$w.VERSION.BUILD
    $ten = $build -ge 19041 -and $build -le 19045 -and [int]$w.VERSION.SPBUILD -ge 2006
    if ($build -lt 26100 -and -not $ten) { throw "Windows build $build.$($w.VERSION.SPBUILD) is too old. ReimaginedOS needs Windows 11 24H2 or newer, or Windows 10 22H2." }
    if (@($w.LANGUAGES.LANGUAGE) -notcontains 'en-US') { throw 'This Windows is not in English (United States), which ReimaginedOS needs.' }
}
function Open-SourceIso {
    $d = "$($P.Work)\source"
    if ($Stage -contains 'Prepare') {
        Add-Type -TypeDefinition ([IO.File]::ReadAllText("$PSScriptRoot\lib\IsoReader.cs"))
        if (Test-Path -LiteralPath $d) { Remove-Item -LiteralPath $d -Recurse -Force }
        $flag = $P.CancelFlag
        $watch = [Action[long]] { param($n) if ([IO.File]::Exists($flag)) { throw 'Cancelled' } }
        $iso = New-Object ReimaginedOS.IsoBuilder.IsoReader ((Get-Item -LiteralPath $SourceIso).FullName)
        try {
            $files = @($iso.Entries | Where-Object { -not $_.IsFolder })
            if (-not ($files | Where-Object { $_.Path -in 'sources\install.wim', 'sources\install.esd' })) { throw 'This ISO has no Windows image inside (sources\install.wim or install.esd).' }
            foreach ($f in $files) { Test-Cancel; $iso.Extract($f, "$d\$($f.Path)", $watch) }
            Note ("Windows files unpacked: {0} files, {1:N2} GB" -f $files.Count, (($files | Measure-Object Size -Sum).Sum / 1GB))
        } finally { $iso.Dispose() }
        $script:Unpacked = $true
    }
    $P.Iso = $d
    $P.Install = 'install.wim', 'install.esd' | ForEach-Object { "$d\sources\$_" } | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
}
function Assert-Media {
    $need = 'bootmgr', 'bootmgr.efi', 'boot\etfsboot.com', 'efi\microsoft\boot\efisys.bin', 'sources\boot.wim', 'sources\setup.exe'
    if ($Bare) { $need += 'sources\lang.ini', 'sources\idwbinfo.txt', 'sources\cversion.ini', 'sources\en-us\setup.exe.mui' }
    elseif ($Extreme) { $need += 'sources\sxs\microsoft-windows-netfx3-ondemand-package*.cab' }
    $gone = @($need | Where-Object { -not (Test-Path "$($P.Iso)\$_") })
    if ($gone) { throw "This Windows file isn't an original one: $($gone[0]) is missing. Use an ISO that comes straight from Microsoft." }
    $wim = [IO.File]::OpenRead("$($P.Iso)\sources\boot.wim")
    try { $head = New-Object byte[] 48; $null = $wim.Read($head, 0, 48) } finally { $wim.Dispose() }
    if ([BitConverter]::ToUInt32($head, 44) -lt 2) { throw "This Windows file isn't an original one: its installer has been changed. Use an ISO that comes straight from Microsoft." }
}
function Copy-Branding {
    if (Test-Path $P.Brand) { Remove-Item $P.Brand -Recurse -Force }
    Copy-Item $P.BrandSrc $P.Brand -Recurse
    if (-not $Custom) { return }
    Copy-Item "$pl\branding\custom\*" $P.Brand -Recurse -Force
    if (Has 'light') {
        $theme = "$($P.Brand)\ReimaginedOS.theme"
        Set-Content -LiteralPath $theme -Value ((Get-Content -LiteralPath $theme -Raw) -replace '(System|App)Mode=Dark', '$1Mode=Light') -Encoding Unicode -NoNewline
    }
    if ($Wallpaper) {
        Add-Type -AssemblyName System.Drawing
        $from = [Drawing.Image]::FromFile($Wallpaper)
        try {
            $jpeg = [Drawing.Imaging.ImageCodecInfo]::GetImageEncoders() | Where-Object MimeType -eq 'image/jpeg'
            $quality = New-Object Drawing.Imaging.EncoderParameters 1
            $quality.Param[0] = New-Object Drawing.Imaging.EncoderParameter ([Drawing.Imaging.Encoder]::Quality), ([long]94)
            $flat = New-Object Drawing.Bitmap $from.Width, $from.Height, ([Drawing.Imaging.PixelFormat]::Format24bppRgb)
            $canvas = [Drawing.Graphics]::FromImage($flat); $canvas.DrawImage($from, 0, 0, $from.Width, $from.Height); $canvas.Dispose()
            foreach ($n in 'ReimaginedOS.jpg', 'ReimaginedOS-Clean.jpg') { $flat.Save("$($P.Brand)\wallpaper\$n", $jpeg, $quality) }
            $flat.Dispose()
        } finally { $from.Dispose() }
        Note "wallpaper: $(Split-Path $Wallpaper -Leaf)"
    }
}

function Invoke-Prepare {
    Step 'Prepare'
    $xmlDir = "$($P.Work)\wiminfo"; New-Item -ItemType Directory -Force $xmlDir | Out-Null
    Invoke-Native $P.Wimlib @('info', $P.Install, "--extract-xml=$xmlDir\info.xml")
    [xml]$x = [IO.File]::ReadAllText("$xmlDir\info.xml", [Text.Encoding]::Unicode)
    $img = $x.WIM.IMAGE | Where-Object { $_.WINDOWS.EDITIONID -eq $EditionId } | Select-Object -First 1
    if (-not $img) { throw "Edition $EditionId not found in install.wim" }
    Assert-Source $img
    Note "Source: $($img.NAME) index $($img.INDEX), build $($img.WINDOWS.VERSION.BUILD).$($img.WINDOWS.VERSION.SPBUILD) ($($img.WINDOWS.VERSION.BRANCH))"
    if (Test-Mounted $P.Mount) { Dism @('/Unmount-Image', "/MountDir:$($P.Mount)", '/Discard') }
    Remove-Item "$($P.Wim)\install.wim" -ErrorAction SilentlyContinue
    if ($P.Install -like '*.esd') { Invoke-Native $P.Wimlib @('export', $P.Install, $img.INDEX, "$($P.Wim)\install.wim", '--compress=LZX', '--check') }
    else { Dism @('/Export-Image', "/SourceImageFile:$($P.Install)", "/SourceIndex:$($img.INDEX)", "/DestinationImageFile:$($P.Wim)\install.wim", '/Compress:max', '/CheckIntegrity') }
    if ($script:Unpacked) { Remove-Item -LiteralPath $P.Install -Force }
    New-Item -ItemType Directory -Force $P.Mount | Out-Null
    Dism @('/Mount-Image', "/ImageFile:$($P.Wim)\install.wim", '/Index:1', "/MountDir:$($P.Mount)")
    Add-UupUpdates
    Add-UupApps
    Add-UupEdge
}

$KeepAppx = @('Microsoft.DesktopAppInstaller', 'Microsoft.SecHealthUI', 'Microsoft.Windows.Photos', 'Microsoft.WindowsCalculator',
    'Microsoft.WindowsNotepad', 'Microsoft.WindowsTerminal', 'Microsoft.ScreenSketch', 'Microsoft.VCLibs*', 'Microsoft.UI.Xaml*',
    'Microsoft.NET.Native*', 'Microsoft.WindowsAppRuntime*', 'Microsoft.*Extension*', 'Microsoft.ApplicationCompatibilityEnhancements')
$ExtremeImageTypes = @('.jpg', '.jpeg', '.jpe', '.jfif', '.png', '.gif', '.bmp', '.dib', '.webp', '.ico', '.tif', '.tiff')
$ExtremeReplacedAppx = @('Microsoft.SecHealthUI', 'Microsoft.Windows.Photos', 'Microsoft.WindowsNotepad', 'Microsoft.WindowsCalculator', 'Microsoft.ScreenSketch')
if ($Extreme) { $KeepAppx = @($KeepAppx | Where-Object { $_ -notin $ExtremeReplacedAppx }) }
if ($Bare) { $KeepAppx = @('Microsoft.VCLibs*', 'Microsoft.UI.Xaml*', 'Microsoft.NET.Native*') }
$DropAppx = @(if ($Extreme) { $ExtremeReplacedAppx })
if ($Custom) {
    $more = @{ 'keep-store' = 'Microsoft.WindowsStore', 'Microsoft.StorePurchaseApp'; 'keep-edge' = 'Microsoft.MicrosoftEdge*'; 'keep-onedrive' = 'Microsoft.OneDrive*'; 'keep-paint' = @('Microsoft.Paint')
        'keep-gamebar' = 'Microsoft.XboxGamingOverlay', 'Microsoft.XboxIdentityProvider', 'Microsoft.Xbox.TCUI', 'Microsoft.GamingApp', 'Microsoft.XboxSpeechToTextOverlay' }
    $less = @{ 'no-photos' = @('Microsoft.Windows.Photos'); 'no-calculator' = @('Microsoft.WindowsCalculator'); 'no-notepad' = @('Microsoft.WindowsNotepad'); 'no-snipping' = @('Microsoft.ScreenSketch')
        'no-terminal' = @('Microsoft.WindowsTerminal'); 'no-defender' = @('Microsoft.SecHealthUI') }
    foreach ($o in $Picked) { if ($more[$o]) { $KeepAppx += $more[$o] }; if ($less[$o]) { $DropAppx += $less[$o] } }
    $KeepAppx = @($KeepAppx | Where-Object { $_ -notin $DropAppx })
}

$DefenderPaths = @('Program Files\Windows Defender', 'Program Files (x86)\Windows Defender', 'Program Files\Windows Defender Advanced Threat Protection',
    'ProgramData\Microsoft\Windows Defender', 'ProgramData\Microsoft\Windows Defender Advanced Threat Protection', 'ProgramData\Microsoft\Windows Security Health',
    'Windows\System32\drivers\wd\WdFilter.sys', 'Windows\System32\drivers\wd\WdNisDrv.sys', 'Windows\System32\drivers\wd\WdDevFlt.sys', 'Windows\System32\SecurityHealthService.exe', 'Windows\System32\SecurityHealthSystray.exe',
    'Windows\System32\Tasks\Microsoft\Windows\Windows Defender', 'Windows\System32\Tasks\Microsoft\Windows\ExploitGuard',
    'Windows\System32\SecureBootUpdates\BucketConfidenceData.cab')
$DefenderServicesDelete = @('WinDefend', 'WdNisSvc', 'Sense', 'MDCoreSvc', 'webthreatdefsvc', 'webthreatdefusersvc', 'SecurityHealthService', 'wtd')
$DefenderDriversOffline = @('WdFilter', 'WdNisDrv')
$DefenderServicesOff = @('MsSecCore', 'MsSecFlt', 'MsSecWfp', 'wscsvc', 'SgrmBroker', 'SgrmAgent')
$ExtremeTaskFolders = @('\Microsoft\Windows\Windows Defender', '\Microsoft\Windows\ExploitGuard', '\Microsoft\Windows\Windows Defender Advanced Threat Protection')
$ExtremeLateTaskFolders = @('\Microsoft\Windows\UpdateOrchestrator', '\Microsoft\Windows\WindowsUpdate', '\Microsoft\Windows\WaaSMedic', '\Microsoft\Windows\UpdateAssistant')
$ExtremeServicesOff = @('WSearch', 'SysMain', 'DoSvc', 'Spooler', 'PrintNotify')
$BareServicesOff = @('LanmanWorkstation', 'LanmanServer', 'lmhosts', 'SSDPSRV', 'upnphost', 'fdPHost', 'FDResPub', 'iphlpsvc',
    'NgcSvc', 'NgcCtnrSvc', 'WbioSrvc', 'SCardSvr', 'ScDeviceEnum', 'SCPolicySvc', 'SensorService', 'SensrSvc', 'SensorDataService',
    'lfsvc', 'MapsBroker', 'DPS', 'WdiServiceHost', 'WdiSystemHost', 'diagsvc', 'WerSvc', 'PcaSvc', 'DusmSvc', 'RmSvc',
    'ShellHWDetection', 'TrkWks', 'CscService', 'bthserv', 'BTAGService', 'BthAvctpSvc', 'BluetoothUserService', 'PhoneSvc', 'TapiSrv',
    'Fax', 'SEMgrSvc', 'WpcMonSvc', 'RetailDemo', 'wisvc', 'icssvc', 'NcdAutoSetup')
if ($Bare) { $ExtremeServicesOff += $BareServicesOff }
$ShareServices = @('Audiosrv', 'Wcmsvc', 'WlanSvc', 'StorSvc', 'CryptSvc', 'Dnscache', 'NgcCtnrSvc', 'NgcSvc', 'TokenBroker', 'BITS', 'DusmSvc',
    'Netman', 'NlaSvc', 'netprofm', 'W32Time', 'DeviceAssociationService', 'DevQueryBroker', 'DsmSvc', 'WinHttpAutoProxySvc', 'nsi', 'Dhcp')
$ExtremeNeverOff = @('bowser')
$ExtremeWuOps = @(
    @('add', 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU', 'NoAutoUpdate', 'REG_DWORD', '1'),
    @('add', 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', 'DisableOSUpgrade', 'REG_DWORD', '1'),
    @('add', 'HKLM\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate', 'ExcludeWUDriversInQualityUpdate', 'REG_DWORD', '1'))
$DesktopOnlyPower = @('CsEnabled', 'PlatformAoAcOverride')
$ExtremeFirstboot = @'
$portable = [bool](Get-CimInstance Win32_Battery -ErrorAction SilentlyContinue) -or @((Get-CimInstance Win32_SystemEnclosure -ErrorAction SilentlyContinue).ChassisTypes | Where-Object { $_ -in 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32 }).Count -gt 0
if ($portable) { L 'extreme: laptop, sleep left the way Windows sets it' }
else {
    foreach ($v in 'CsEnabled', 'PlatformAoAcOverride') { New-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Power' -Name $v -Value 0 -PropertyType DWord -Force | Out-Null }
    L 'extreme: desktop PC, Modern Standby off'
}
powercfg /hibernate off | Out-Null
L 'extreme: hibernation off'
reagentc.exe /disable | Out-Null
$re = Join-Path $env:SystemRoot 'System32\Recovery\Winre.wim'
if ((Test-Path $re) -and (Get-Item $re -Force).Length -lt 150MB) { Remove-Item $re -Force -ErrorAction SilentlyContinue }
L ("extreme: WinRE placeholder removed: " + -not (Test-Path $re) + ", " + ((reagentc.exe /info | Select-String 'Windows RE status') -replace '\s+', ' '))
$cq = (& compact.exe /compactos:query) -join ' '
if ($cq -match 'not in the Compact state') {
    & compact.exe /compactos:always | Out-Null
    L ("extreme: Setup wrote Windows uncompressed, Compact OS applied now: " + (((& compact.exe /compactos:query) -join ' ') -notmatch 'not in the Compact state'))
} else { L 'extreme: Compact OS already on' }
'@
if (Has 'keep-paint') { $RemoveCapabilitiesKept = @('Microsoft.Windows.MSPaint') } else { $RemoveCapabilitiesKept = @() }
if (Has 'keep-gamebar') { $DeprovisionKept = @('Microsoft.XboxGameCallableUI_cw5n1h2txyewy') } else { $DeprovisionKept = @() }
$SxsKeep = @('Catalogs', 'FileMaps', 'Fusion', 'InstallTemp', 'Manifests', 'Temp', 'pending.xml',
    '*_microsoft-windows-servicingstack*', '*_microsoft-windows-s..ngstack-onecorebase*', '*_microsoft-windows-s..stack-msg.resources*',
    '*_microsoft-windows-s..vicingstack-onecore*', '*_microsoft-windows-servicingstack-inetsrv*', '*_microsoft-windows-servicingstack-onecore*',
    'amd64_microsoft.*', 'x86_microsoft.*', 'wow64_microsoft.*', 'amd64_policy.*', 'x86_policy.*', 'wow64_policy.*', 'msil_*')

$DeprovisionSystemApps = @('MicrosoftWindows.Client.AIX_cw5n1h2txyewy', 'Microsoft.Windows.PeopleExperienceHost_cw5n1h2txyewy',
    'ParentalControls_cw5n1h2txyewy', 'Microsoft.XboxGameCallableUI_cw5n1h2txyewy', 'Microsoft.Windows.SecureAssessmentBrowser_cw5n1h2txyewy',
    'Microsoft.Copilot_8wekyb3d8bbwe', 'Microsoft.Windows.Ai.Copilot.Provider_8wekyb3d8bbwe', 'MicrosoftWindows.Client.Copilot_cw5n1h2txyewy',
    'MicrosoftWindows.Client.CoreAI_cw5n1h2txyewy', 'Microsoft.MicrosoftEdgeDevToolsClient_8wekyb3d8bbwe')
if ($NoDefender) { $DeprovisionSystemApps += 'Microsoft.Windows.AppRep.ChxApp_cw5n1h2txyewy', 'Microsoft.SecHealthUI_8wekyb3d8bbwe' }
if ($Extreme -and -not $Bare) { $DeprovisionSystemApps += 'Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy' }
$BareSystemApps = @('Microsoft.BioEnrollment_cw5n1h2txyewy', 'Microsoft.ECApp_8wekyb3d8bbwe', 'Microsoft.Windows.AssignedAccessLockApp_cw5n1h2txyewy',
    'microsoft.windows.narratorquickstart_8wekyb3d8bbwe', 'Microsoft.Windows.PrintQueueActionCenter_cw5n1h2txyewy', 'Microsoft.Windows.XGpuEjectDialog_cw5n1h2txyewy',
    'Microsoft.Windows.SecureAssessmentBrowser_cw5n1h2txyewy', 'Microsoft.Windows.PeopleExperienceHost_cw5n1h2txyewy',
    'ParentalControls_cw5n1h2txyewy', 'Microsoft.XboxGameCallableUI_cw5n1h2txyewy')
if ($Bare) { $DeprovisionSystemApps += $BareSystemApps }
$RemoveCapabilities = @('App.StepsRecorder', 'App.Support.QuickAssist', 'Browser.InternetExplorer', 'MathRecognizer', 'Microsoft.Windows.MSPaint',
    'Microsoft.Windows.WordPad', 'Media.WindowsMediaPlayer', 'Microsoft.Windows.PowerShell.ISE', 'Microsoft.Wallpapers.Extended',
    'Microsoft.Windows.Sense.Client', 'Hello.Face.20134', 'Language.Handwriting', 'Language.Speech', 'OneCoreUAP.OneSync', 'Print.Management.Console',
    'Language.TextToSpeech')
$RemoveCapabilities = @($RemoveCapabilities | Where-Object { $_ -notin $RemoveCapabilitiesKept })
$DeprovisionSystemApps = @($DeprovisionSystemApps | Where-Object { $_ -notin $DeprovisionKept })
$DisableFeatures = @('Recall', 'WindowsMediaPlayer', 'MediaPlayback', 'SMB1Protocol', 'SMB1Protocol-Client', 'SMB1Protocol-Server', 'SMB1Protocol-Deprecation',
    'TelnetClient', 'TFTP', 'SimpleTCP', 'TIFFIFilter', 'MicrosoftWindowsPowerShellV2', 'MicrosoftWindowsPowerShellV2Root', 'WorkFolders-Client',
    'Printing-XPSServices-Features', 'SMBDirect', 'MSRDC-Infrastructure',
    'IIS-*', 'WAS-*', 'MSMQ-*', 'MultiPoint-*', 'WCF-HTTP-Activation', 'WCF-NonHTTP-Activation', 'WCF-HTTP-Activation45', 'WCF-TCP-Activation45',
    'WCF-Pipe-Activation45', 'WCF-MSMQ-Activation45', 'NetFx4Extended-ASPNET45', 'ServicesForNFS-ClientOnly', 'ClientForNFS-Infrastructure',
    'NFS-Administration', 'Client-DeviceLockdown', 'Client-EmbeddedShellLauncher', 'Client-EmbeddedBootExp', 'Client-EmbeddedLogon',
    'Client-KeyboardFilter', 'Client-UnifiedWriteFilter', 'Sysmon', 'Sysmon-Service', 'Windows-Identity-Foundation', 'DataCenterBridging',
    'HostGuardian', 'AppServerClient', 'DirectoryServices-ADAM-Client', 'Printing-Foundation-LPDPrintService', 'Printing-Foundation-LPRPortMonitor',
    'Containers-Server-For-Application-Guard', 'Client-ProjFS')
$NeverSplit = @('DcomLaunch', 'RpcSs', 'RpcEptMapper', 'LSM', 'ProfSvc', 'gpsvc', 'Power', 'PlugPlay', 'SamSs', 'CryptSvc', 'EventLog', 'Schedule', 'Winmgmt',
    'VaultSvc', 'KeyIso', 'wlidsvc', 'NgcSvc', 'NgcCtnrSvc', 'AppXSvc', 'AppReadiness', 'ClipSVC', 'InstallService', 'PushToInstall', 'StateRepository',
    'TokenBroker', 'BrokerInfrastructure', 'SystemEventsBroker', 'UserManager')
$HealServices = [ordered]@{ 'UdkUserSvc' = 3; 'WpnService' = 2; 'WpnUserService' = 2; 'CDPSvc' = 2; 'CDPUserSvc' = 2; 'cbdhsvc' = 3; 'TabletInputService' = 3
    'NPSMSvc' = 3; 'CaptureService' = 3; 'DevicesFlowUserSvc' = 3; 'DevicePickerUserSvc' = 3; 'ConsentUxUserSvc' = 3; 'CredentialEnrollmentManagerUserSvc' = 3
    'vds' = 3; 'defragsvc' = 3; 'mrxsmb' = 3; 'mrxsmb20' = 3; 'cdrom' = 1; 'udfs' = 3; 'cdfs' = 3; 'BDESVC' = 3; 'cphs' = 3; 'ErrDev' = 3; 'iphlpsvc' = 2
    'LxpSvc' = 3; 'WPDBusEnum' = 3; 'RasMan' = 3; 'MDCoreSvc' = 2; 'webthreatdefusersvc' = 3; 'PrintWorkflowUserSvc' = 3; 'WSearch' = 2
    'AppXSvc' = 3; 'ClipSVC' = 3; 'AppReadiness' = 3; 'LicenseManager' = 3 }

function Remove-ImagePath([string]$rel) {
    $full = Join-Path $P.Mount $rel
    if ($full -notlike "$($P.Mount)\*") { throw "ABORT: path outside the mounted image: $full" }
    if (-not (Test-Path -LiteralPath $full)) { return $false }
    Grant-ImageAccess $full
    Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction SilentlyContinue
    return -not (Test-Path -LiteralPath $full)
}
function Copy-ToImage([string]$from, [string]$rel) {
    $dst = Join-Path $P.Mount $rel
    if ($dst -notlike "$($P.Mount)\*") { throw "ABORT: destination outside the mounted image: $dst" }
    New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
    Copy-Item -LiteralPath $from -Destination $dst -Recurse -Force
}
function Set-ImageFile([string]$from, [string]$rel) {
    $dst = Join-Path $P.Mount $rel
    if ($dst -notlike "$($P.Mount)\*") { throw "ABORT: destination outside the mounted image: $dst" }
    Grant-ImageAccess $dst
    New-Item -ItemType Directory -Force (Split-Path $dst) | Out-Null
    if (Test-Path -LiteralPath $dst) { Remove-Item -LiteralPath $dst -Force }
    Copy-Item -LiteralPath $from -Destination $dst -Force
}

function Remove-PePackages([string]$mountDir, [string[]]$patterns, [string]$label) {
    $ids = @(& dism.exe /English "/Image:$mountDir" /Get-Packages | ForEach-Object { if ($_ -match '^Package Identity : (.+)$') { $Matches[1].Trim() } })
    $rx = ($patterns | ForEach-Object { [regex]::Escape($_) }) -join '|'
    $hit = @($ids | Where-Object { $_ -match $rx } | Sort-Object { if ($_ -match '~[a-z]{2}-[A-Z]{2}~') { 0 } else { 1 } })
    $done = 0; $kept = @()
    foreach ($id in $hit) {
        try { Dism @("/Image:$mountDir", '/Remove-Package', "/PackageName:$id") | Out-Null; $done++ }
        catch { $kept += ($id -replace '~31bf3856ad364e35~amd64~', ' ') }
    }
    Note ("{0}: {1} optional packages removed ({2})" -f $label, $done, ($patterns -join ', '))
    if ($kept) { Note ("{0}: kept (DISM refused): {1}" -f $label, ($kept -join '; ')) }
}
$PeTrimCommon = 'WinPE-Speech-TTS', 'WinPE-Narrator', 'WinPE-WDS-Tools', 'Deployment-Services-WinPE-Tools', 'WinPE-Fonts-Legacy'
$PeTrimWinRE = $PeTrimCommon + @('WinPE-HTA', 'WinPE-MDAC')
$PeTrimBare = $PeTrimCommon + @('WinPE-AudioCore', 'WinPE-AudioDrivers', 'WinPE-ATBroker', 'WinPE-MDAC', 'WinPE-Scripting')

function Invoke-SlimWinRE([string]$M) {
    Step 'WinRE (slim)'
    $rel = 'Windows\System32\Recovery\Winre.wim'
    $re = Join-Path $M $rel
    if (-not (Test-Path -LiteralPath $re)) { Note 'WinRE: not in the image'; return }
    $w = "$($P.Work)\winre"
    if (Test-Path $w) { Remove-Item $w -Recurse -Force }
    New-Item -ItemType Directory -Force $w, $P.MountRe | Out-Null
    $before = (Get-Item -LiteralPath $re -Force).Length
    Copy-Item -LiteralPath $re "$w\winre-orig.wim" -Force
    (Get-Item "$w\winre-orig.wim" -Force).Attributes = 'Normal'
    try {
        Dism @('/Mount-Image', "/ImageFile:$w\winre-orig.wim", '/Index:1', "/MountDir:$($P.MountRe)")
        Remove-PePackages $P.MountRe $PeTrimWinRE 'WinRE'
        Dism @("/Image:$($P.MountRe)", '/Cleanup-Image', '/StartComponentCleanup', '/ResetBase')
        foreach ($sub in 'Windows\WinSxS\Backup', 'Windows\WinSxS\Temp\PendingDeletes', 'Windows\Logs', 'Windows\Temp') {
            $d = Join-Path $P.MountRe $sub
            if (Test-Path -LiteralPath $d) { Grant-ImageAccess $d; Get-ChildItem -LiteralPath $d -Force | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue }
        }
        Dism @('/Unmount-Image', "/MountDir:$($P.MountRe)", '/Commit')
        Invoke-Native $P.Wimlib @('export', "$w\winre-orig.wim", '1', "$w\Winre.wim", '--boot', '--compress=LZX:100', '--recompress')
        Invoke-Native $P.Wimlib @('verify', "$w\Winre.wim")
        $after = (Get-Item "$w\Winre.wim").Length
        if ($after -ge $before) { Note 'WinRE: slimming saved nothing, original kept'; return }
        Set-ImageFile "$w\Winre.wim" $rel
        (Get-Item -LiteralPath $re -Force).Attributes = 'Hidden, System'
        Note ("WinRE slimmed: {0:N0} MB -> {1:N0} MB (component store ResetBase + LZX:100)" -f ($before / 1MB), ($after / 1MB))
    } catch {
        Write-Warning "WinRE slimming failed, original kept: $($_.Exception.Message)"
        if (Test-Mounted $P.MountRe) { & dism.exe /English /Unmount-Image /MountDir:$($P.MountRe) /Discard | Out-Null }
        Note 'WinRE: slimming failed, original kept'
    } finally {
        Remove-Item $w -Recurse -Force -ErrorAction SilentlyContinue
    }
}

$ExtremeTrim = @(
    'Windows\System32\migwiz', 'Windows\System32\F12', 'Windows\SysWOW64\F12',
    'Windows\System32\IME\IMEJP', 'Windows\System32\IME\IMEKR', 'Windows\System32\IME\IMETC',
    'Windows\SysWOW64\IME\IMEJP', 'Windows\SysWOW64\IME\IMEKR', 'Windows\SysWOW64\IME\IMETC',
    'Windows\SystemApps\MicrosoftWindows.Client.CoreAI_cw5n1h2txyewy', 'Windows\SystemApps\MicrosoftWindows.Client.AIX_cw5n1h2txyewy',
    'Windows\SystemApps\Microsoft.MicrosoftEdgeDevToolsClient_8wekyb3d8bbwe', 'Windows\SystemApps\Microsoft.Windows.AppRep.ChxApp_cw5n1h2txyewy',
    'Windows\Web\Wallpaper\ThemeA', 'Windows\Web\Wallpaper\ThemeB', 'Windows\Web\Wallpaper\ThemeC', 'Windows\Web\Wallpaper\ThemeD',
    'Windows\Resources\Themes\themeA.theme', 'Windows\Resources\Themes\themeB.theme', 'Windows\Resources\Themes\themeC.theme', 'Windows\Resources\Themes\themeD.theme',
    'Windows\Web\Screen\img101.jpg', 'Windows\Web\Screen\img102.jpg', 'Windows\Web\Screen\img103.jpg', 'Windows\Web\Screen\img104.jpg'
)
$ExtremeFonts = 'mingliub.ttc', 'simsun.ttc', 'simsunb.ttf', 'SimsunExtG.ttf', 'msgothic.ttc', 'msjh.ttc', 'msjhbd.ttc', 'msjhl.ttc',
    'msyhbd.ttc', 'msyhl.ttc', 'YuGothB.ttc', 'YuGothL.ttc', 'YuGothR.ttc', 'malgunbd.ttf', 'malgunsl.ttf'
$ExtremeDrivers = 'mdm*.inf_*', 'netmlx*.inf_*', 'mlx4_bus.inf_*', 'netevbd*.inf_*', 'netqevbd*.inf_*', 'ntprint.inf_x86_*', 'ntprint4.inf_x86_*', 'prnms*.inf_x86_*'

function Invoke-ExtremeSlim([string]$M) {
    Step 'Extreme: slim'
    $mb = 0
    $re = Join-Path $M 'Windows\System32\Recovery\Winre.wim'
    if (Test-Path -LiteralPath $re) {
        $mb += (Get-Item -LiteralPath $re -Force).Length / 1MB
        $stub = "$($P.Work)\winre-stub"
        if (Test-Path $stub) { Remove-Item $stub -Recurse -Force }
        New-Item -ItemType Directory -Force "$stub\content" | Out-Null
        "ReimaginedOS $Edition ships without a recovery environment. Repair from the ReimaginedOS USB stick (Repair your computer)$(if (-not $Bare) { ', or add WinRE with ReimaginedOS ToolBox > System > WinRE > Restore' })." |
            Set-Content "$stub\content\README.txt" -Encoding ascii
        New-Item -ItemType Directory -Force "$stub\content\Windows" | Out-Null
        Copy-Item -LiteralPath (Join-Path $M 'Windows\Boot') "$stub\content\Windows\Boot" -Recurse -Force
        if ($Bare) {
            Remove-Item "$stub\content\Windows\Boot\DVD", "$stub\content\Windows\Boot\DVD_EX" -Recurse -Force -ErrorAction SilentlyContinue
            Get-ChildItem "$stub\content\Windows\Boot\Fonts*" -File -Include 'chs_*', 'cht_*', 'jpn_*', 'kor_*', 'malgun_*', 'meiryo_*', 'msjh_*', 'msyh_*' -Recurse -ErrorAction SilentlyContinue | Remove-Item -Force
        }
        Invoke-Native $P.Wimlib @('capture', "$stub\content", "$stub\Winre.wim", 'ReimaginedOS - no WinRE', '--compress=LZX')
        Set-ImageFile "$stub\Winre.wim" 'Windows\System32\Recovery\Winre.wim'
        (Get-Item -LiteralPath $re -Force).Attributes = 'Hidden, System'
        $mb -= (Get-Item -LiteralPath $re -Force).Length / 1MB
        Remove-Item $stub -Recurse -Force
    }
    foreach ($rel in $ExtremeTrim + @($ExtremeFonts | ForEach-Object { "Windows\Fonts\$_" })) {
        $full = Join-Path $M $rel
        if (-not (Test-Path -LiteralPath $full)) { continue }
        $size = (Get-ChildItem -LiteralPath $full -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        if (Remove-ImagePath $rel) { $mb += $size / 1MB } else { Note "Extreme: could not remove $rel" }
    }
    foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path $M 'Program Files\WindowsApps') -Directory -Force -Filter 'Microsoft.SecHealthUI_*' -ErrorAction SilentlyContinue)) {
        $size = (Get-ChildItem -LiteralPath $d.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        if (Remove-ImagePath "Program Files\WindowsApps\$($d.Name)") { $mb += $size / 1MB }
    }
    $repo = 'Windows\System32\DriverStore\FileRepository'
    $drv = @(Get-ChildItem -LiteralPath (Join-Path $M $repo) -Directory | Where-Object { $n = $_.Name; $n -notlike 'mdmbtmdm.inf_*' -and ($ExtremeDrivers | Where-Object { $n -like $_ }) })
    foreach ($d in $drv) {
        $size = (Get-ChildItem -LiteralPath $d.FullName -Recurse -Force -File | Measure-Object Length -Sum).Sum
        if (Remove-ImagePath "$repo\$($d.Name)") { $mb += $size / 1MB }
    }
    Note ("Extreme: no WinRE on disk, {0} CJK font files, {1} driver packages, IMEs, F12, migwiz, AI/DevTools/Security system apps, stock themes: {2:N0} MB" -f $ExtremeFonts.Count, $drv.Count, $mb)

    $cbs = 'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy'
    if (Remove-ImagePath "$cbs\SearchHost.exe") { Note 'Extreme: SearchHost.exe removed (Windows search UI)' }
    if ($Win10 -and (Remove-ImagePath 'Windows\SystemApps\Microsoft.Windows.Search_cw5n1h2txyewy\SearchApp.exe')) { Note 'Extreme: SearchApp.exe removed (Windows 10 search UI)' }
}

$BareTrim = @(
    'Windows\System32\Microsoft-Edge-WebView',
    'Windows\System32\Speech_OneCore', 'Windows\SysWOW64\Speech_OneCore', 'Windows\System32\braille-tables', 'Windows\System32\BingMaps.dll',
    'Windows\System32\onnxruntime.dll', 'Windows\System32\directml.dll', 'Windows\SystemResources\directml_x64.dll.mun',
    'Windows\System32\Windows.AI.MachineLearning.dll', 'Windows\SysWOW64\Windows.AI.MachineLearning.dll', 'Windows\System32\WSAIFabricHost.dll',
    'Windows\System32\Windows.Media.Protection.PlayReady.dll', 'Windows\System32\Microsoft.Media.PlayReady.Appraiser.dll',
    'Windows\SysWOW64\edgehtml.dll', 'Windows\SysWOW64\Chakra.dll', 'Windows\SysWOW64\BingMaps.dll', 'Windows\SysWOW64\onnxruntime.dll',
    'Windows\SysWOW64\directml.dll', 'Windows\SysWOW64\d3d10warp.dll', 'Windows\SysWOW64\d3d12.dll', 'Windows\SysWOW64\d3d12core.dll',
    'Windows\SysWOW64\Windows.UI.Xaml.dll', 'Windows\SysWOW64\Windows.Media.Protection.PlayReady.dll', 'Windows\SysWOW64\Windows.Data.Pdf.dll',
    'Windows\SysWOW64\mstscax.dll', 'Windows\SysWOW64\mstsc.exe', 'Windows\SysWOW64\dbgeng.dll', 'Windows\SysWOW64\AuthFWSnapin.dll',
    'Windows\SysWOW64\Dism', 'Windows\SysWOW64\Dism.exe',
    'Windows\SysWOW64\Taskmgr.exe', 'Windows\SysWOW64\MapRouter.dll', 'Windows\SysWOW64\MapGeocoder.dll', 'Windows\SysWOW64\DMRCDecoder.dll',
    'Windows\SysWOW64\msmpeg2vdec.dll', 'Windows\SysWOW64\WMVDECOD.DLL', 'Windows\SysWOW64\WMVENCOD.DLL', 'Windows\SysWOW64\MSVidCtl.dll',
    'Windows\SysWOW64\Windows.Media.FaceAnalysis.dll', 'Windows\SysWOW64\Windows.Devices.Perception.dll',
    'Windows\SysWOW64\Windows.UI.Input.Inking.Analysis.dll', 'Windows\SysWOW64\rdpserverbase.dll', 'Windows\SysWOW64\Windows.ApplicationModel.Store.dll',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\Cortana.UI',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\SearchUx.UI.dll',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\SearchUx.InternalWebApi.dll',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\Widgets',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\WidgetsWin2DWinUI3',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\DesktopSpotlight',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\wv2winrt.dll',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\VisualAssistExe.exe',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\VisualAssistExe.dll',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\VisualAssist',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\ActionFXRuntime',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\VoiceIsolation',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\WindowsBackup',
    'Windows\SystemApps\MicrosoftWindows.Client.CBS_cw5n1h2txyewy\webapps',
    'Windows\Speech\Engines\TTS', 'Windows\InboxApps', 'Windows\Help\en-US\credits.txt', 'Program Files (x86)\Windows Photo Viewer',
    'Windows\SysWOW64\D3DCompiler_47.dll', 'Windows\SysWOW64\cdp.dll', 'Windows\SysWOW64\cdprt.dll', 'Windows\SysWOW64\Windows.Media.dll',
    'Windows\SysWOW64\MFMediaEngine.dll', 'Windows\SysWOW64\mfmp4srcsnk.dll', 'Windows\SysWOW64\mfAACEnc.dll', 'Windows\SysWOW64\msvproc.dll',
    'Windows\SysWOW64\mfsvr.dll', 'Windows\SysWOW64\mfsrcsnk.dll', 'Windows\SysWOW64\mfasfsrcsnk.dll', 'Windows\SysWOW64\mfnetsrc.dll',
    'Windows\SysWOW64\WMSPDMOE.DLL', 'Windows\SysWOW64\HrtfDspCpu.dll', 'Windows\SysWOW64\AudioEng.dll', 'Windows\SysWOW64\Windows.Media.Speech.dll',
    'Windows\SysWOW64\tquery.dll', 'Windows\SysWOW64\mssrch.dll', 'Windows\SysWOW64\InstallService.dll', 'Windows\SysWOW64\WsmSvc.dll',
    'Windows\SysWOW64\en\AuthFWSnapIn.Resources.dll', 'Windows\SysWOW64\Windows.UI.Xaml.Controls.dll', 'Windows\SysWOW64\mispace.dll',
    'Windows\SysWOW64\uReFS.dll', 'Windows\SysWOW64\Windows.Management.Service.dll', 'Windows\SysWOW64\DeviceFlows.DataModel.dll',
    'Windows\SysWOW64\mmcndmgr.dll', 'Windows\SysWOW64\mmc.exe', 'Windows\SysWOW64\rdpbase.dll', 'Windows\SysWOW64\rdpsharercom.dll',
    'Windows\SysWOW64\Microsoft.Uev.AppAgent.dll', 'Windows\SysWOW64\XpsRasterService.dll', 'Windows\SysWOW64\MSPhotography.dll',
    'Windows\SysWOW64\TpmCoreProvisioning.dll', 'Windows\SysWOW64\CloudExperienceHostCommon.dll', 'Windows\SysWOW64\explorer.exe',
    'Windows\SysWOW64\certutil.exe', 'Windows\SysWOW64\WindowsPowerShell\v1.0\Modules\Appx', 'Windows\SysWOW64\GamePanel.exe',
    'Windows\SysWOW64\Magnify.exe', 'Windows\SysWOW64\WWAHost.exe'
)
$BareFonts = 'msyh.ttc', 'YuGothM.ttc', 'malgun.ttf', 'Nirmala.ttc', 'NirmalaB.ttf', 'NirmalaS.ttf', 'ebrima.ttf', 'ebrimabd.ttf', 'gadugi.ttf',
    'gadugib.ttf', 'himalaya.ttf', 'monbaiti.ttf', 'msuighub.ttf', 'msuighur.ttf', 'mvboli.ttf', 'ntailu.ttf', 'ntailub.ttf', 'phagspa.ttf',
    'phagspab.ttf', 'taile.ttf', 'taileb.ttf', 'mmrtext.ttf', 'mmrtextb.ttf', 'javatext.ttf', 'LeelawUI.ttf', 'LeelaUIb.ttf', 'LeelUIsl.ttf',
    'msyi.ttf', 'Gabriola.ttf', 'SimsunExtG.ttf', 'seguihis.ttf'

function Invoke-BareSlim([string]$M) {
    Step 'Baremetal: slim'
    $mb = 0; $miss = @()
    foreach ($rel in $BareTrim + @($BareFonts | ForEach-Object { "Windows\Fonts\$_" }) + @($BareSystemApps | ForEach-Object { "Windows\SystemApps\$_" })) {
        $full = Join-Path $M $rel
        if (-not (Test-Path -LiteralPath $full)) { $miss += $rel; continue }
        $size = (Get-ChildItem -LiteralPath $full -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        if (Remove-ImagePath $rel) { $mb += $size / 1MB } else { Note "Baremetal: could not remove $rel" }
    }
    Note ("Baremetal: WebView, speech, 32-bit DirectX/XAML/DRM/RDP/DISM, {0} fonts, {1} system apps: {2:N0} MB{3}" -f $BareFonts.Count, $BareSystemApps.Count, $mb,
        $(if ($miss) { " (not in this build: $($miss -join ', '))" } else { '' }))
    $sa = Join-Path $M 'Windows\SystemApps'; $mb2 = 0; $n2 = 0
    $hits = @(Get-ChildItem -LiteralPath $sa -Recurse -Force -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'Microsoft.CognitiveServices.Speech.*' -or ($_.Name -in 'onnxruntime.dll', 'DirectML.dll' -and $_.DirectoryName -like '*WindowsAppRuntime*') })
    $dirs = @(Get-ChildItem -LiteralPath $sa -Directory -Force -ErrorAction SilentlyContinue | Where-Object Name -like 'Microsoft.AIFabric*') +
        @(Get-ChildItem -LiteralPath (Join-Path $sa 'SxS') -Directory -Force -ErrorAction SilentlyContinue | Where-Object Name -like '*.Voiess_*') +
        @(Get-ChildItem -LiteralPath (Join-Path $sa 'MicrosoftWindows.Client.Core_cw5n1h2txyewy') -Directory -Force -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'VoiceAccess*' -or $_.Name -eq 'SpeechSynthesizer' })
    foreach ($i in $dirs + $hits) {
        $rel = $i.FullName.Substring($M.TrimEnd('\').Length + 1)
        if (-not (Test-Path -LiteralPath $i.FullName)) { continue }
        $size = if ($i.PSIsContainer) { (Get-ChildItem -LiteralPath $i.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { $i.Length }
        if (Remove-ImagePath $rel) { $mb2 += $size / 1MB; $n2++ }
    }
    Note ("Baremetal: voice typing, Voice access, Windows AI runtimes: {0} items, {1:N0} MB" -f $n2, $mb2)
    foreach ($l in 'VoiceAccess', 'LiveCaptions') {
        $rel = "Users\Default\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Accessibility\$l.lnk"
        if (Remove-ImagePath $rel) { Note "Baremetal: Start menu shortcut $l removed" }
        elseif (Test-Path -LiteralPath (Join-Path $M $rel)) { throw "Baremetal: could not remove $rel" }
        else { Note "Baremetal: Start menu shortcut $l is not in this build" }
    }
    $mb3 = 0
    $bootItems = @(Get-Item (Join-Path $M 'Windows\Boot\DVD'), (Join-Path $M 'Windows\Boot\DVD_EX') -ErrorAction SilentlyContinue) +
        @(Get-ChildItem (Join-Path $M 'Windows\Boot\Fonts'), (Join-Path $M 'Windows\Boot\Fonts_EX') -File -ErrorAction SilentlyContinue | Where-Object Name -match '^(chs|cht|jpn|kor|malgun|meiryo|msjh|msyh)_')
    foreach ($i in $bootItems) {
        $size = if ($i.PSIsContainer) { (Get-ChildItem -LiteralPath $i.FullName -Recurse -Force -File | Measure-Object Length -Sum).Sum } else { $i.Length }
        if (Remove-ImagePath $i.FullName.Substring($M.TrimEnd('\').Length + 1)) { $mb3 += $size / 1MB }
    }
    Note ("Baremetal: Windows\Boot DVD images and CJK boot fonts: {0:N0} MB" -f $mb3)
    $mb4 = 0
    $extra = @(Get-ChildItem (Join-Path $M 'Windows\Media') -File -ErrorAction SilentlyContinue | Where-Object Name -match '^(Alarm|Ring)\d+\.wav$') +
        @(Get-ChildItem (Join-Path $M 'Program Files\WindowsApps') -Directory -Force -ErrorAction SilentlyContinue | Where-Object Name -like 'Microsoft.DesktopAppInstaller_*')
    foreach ($i in $extra) {
        $size = if ($i.PSIsContainer) { (Get-ChildItem -LiteralPath $i.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum } else { $i.Length }
        if (Remove-ImagePath $i.FullName.Substring($M.TrimEnd('\').Length + 1)) { $mb4 += $size / 1MB }
    }
    Note ("Baremetal: alarm/ring sounds and App Installer files: {0:N0} MB" -f $mb4)
}

function Remove-UnprovisionedAppFolders([string]$M) {
    $prov = (& dism.exe /English /Image:$M /Get-ProvisionedAppxPackages) | ForEach-Object { if ($_ -match '^PackageName : (\S+)$') { ($Matches[1] -split '_')[0] } }
    $live = @{}; foreach ($f in $prov) { $live[$f.ToLowerInvariant()] = 1 }
    $wa = Join-Path $M 'Program Files\WindowsApps'
    $mb = 0; $n = 0
    foreach ($d in @(Get-ChildItem -LiteralPath $wa -Directory -Force -ErrorAction SilentlyContinue)) {
        if ($d.Name -notmatch '^[^_]+_[^_]+_') { continue }
        $fam = ($d.Name -split '_')[0].ToLowerInvariant()
        if ($live[$fam]) { continue }
        if (-not $Bare -and $fam -match 'vclibs|ui\.xaml|net\.native|windowsappruntime|framework') { continue }
        $size = (Get-ChildItem -LiteralPath $d.FullName -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        if (Remove-ImagePath "Program Files\WindowsApps\$($d.Name)") { $mb += $size / 1MB; $n++ }
    }
    Note ("WindowsApps: {0} folders of removed packages deleted ({1:N0} MB)" -f $n, $mb)
}

function Import-RosDefaultApps([string]$M, $want, [string]$imageApp) {
    foreach ($e in '.txt', '.log', '.scp', '.wtx') { $want[$e] = @('txtfile', 'Notepad') }
    $want['.ini'] = @('inifile', 'Notepad'); $want['.inf'] = @('inffile', 'Notepad')
    $oem = Join-Path $M 'Windows\System32\OEMDefaultAssociations.xml'
    if (-not (Test-Path $oem)) { Note 'OEMDefaultAssociations.xml not in the image: default apps unchanged'; return }
    $x = New-Object System.Xml.XmlDocument; $x.Load($oem)
    $root = $x.DocumentElement; $seen = @{}
    foreach ($a in @($root.SelectNodes('Association'))) {
        $id = $a.GetAttribute('Identifier').ToLowerInvariant()
        if ($want.Contains($id)) {
            if ($seen[$id]) { [void]$root.RemoveChild($a); continue }
            $a.SetAttribute('ProgId', $want[$id][0]); $a.SetAttribute('ApplicationName', $want[$id][1])
            $a.RemoveAttribute('OverwriteOnVersionMax'); $a.RemoveAttribute('OverwriteIfProgIdIs'); $seen[$id] = $true
        }
    }
    foreach ($id in $want.Keys) {
        if (-not $seen[$id]) {
            $a = $x.CreateElement('Association'); $a.SetAttribute('Identifier', $id)
            $a.SetAttribute('ProgId', $want[$id][0]); $a.SetAttribute('ApplicationName', $want[$id][1]); [void]$root.AppendChild($a)
        }
    }
    $xml = "$($P.Work)\DefaultAppAssociations.xml"; $x.Save($xml)
    Dism @("/Image:$M", "/Import-DefaultAppAssociations:$xml") | Out-Null
    Note "Default apps (new users): $imageApp for images; Notepad for .txt .log .ini .inf"
}

$PhotoViewerTypes = [ordered]@{ '.jpg' = 'Jpeg'; '.jpeg' = 'Jpeg'; '.jfif' = 'Jpeg'; '.png' = 'Png'; '.bmp' = 'Bitmap'; '.dib' = 'Bitmap'; '.gif' = 'Gif'; '.ico' = 'Icon'; '.tif' = 'Tiff'; '.tiff' = 'Tiff' }

$BareBrowserCmd = @'
@echo off
setlocal
title Get a web browser - ReimaginedOS
echo.
echo   REIMAGINEDOS  -  get a web browser
echo   ----------------------------------
echo   ReimaginedOS Baremetal ships without a browser. Pick one: its official installer
echo   is downloaded from the maker's site and started.
echo.
echo     1  Firefox
echo     2  Brave
echo     3  Google Chrome
echo     0  Cancel
echo.
set "c="
set /p "c=  Your choice: "
if "%c%"=="1" (set "U=https://download.mozilla.org/?product=firefox-latest-ssl&os=win64&lang=en-US" & set "F=Firefox Setup.exe")
if "%c%"=="2" (set "U=https://laptop-updates.brave.com/latest/winx64" & set "F=BraveBrowserSetup.exe")
if "%c%"=="3" (set "U=https://dl.google.com/chrome/install/latest/chrome_installer.exe" & set "F=ChromeSetup.exe")
if not defined U exit /b 0
echo.
echo   Downloading %F% ...
curl.exe -L --fail --retry 3 -o "%TEMP%\%F%" "%U%"
if errorlevel 1 (
    echo.
    echo   The download failed. Check the internet connection and try again.
    pause
    exit /b 1
)
powershell.exe -NoProfile -Command "Start-Process -FilePath '%TEMP%\%F%' -Verb RunAs"
exit /b 0
'@
$BareToolsCmd = @'
@echo off
setlocal
title ReimaginedOS Tools
fltmc >nul 2>&1 || (powershell.exe -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs" & exit /b)
:menu
cls
echo.
echo   REIMAGINEDOS  Baremetal tools
echo   -----------------------------
echo     1  Get a web browser
echo     2  Clean temporary files
echo.
echo     3  Bluetooth on                4  Bluetooth off
echo     5  Printing on                 6  Printing off
echo     7  File sharing on             8  File sharing off
echo        (SMB shares, network discovery)
echo.
echo     9  Control Panel               P  Post Install (drivers, activation)
echo     0  Exit
echo.
set "c="
set /p "c=  Your choice: "
if "%c%"=="1" start "" "%~dp0Get a browser.cmd"
if "%c%"=="2" call :clean
if "%c%"=="3" call :svc on bthserv:3 BTAGService:3 BthAvctpSvc:3 BluetoothUserService:3
if "%c%"=="4" call :svc off bthserv BTAGService BthAvctpSvc BluetoothUserService
if "%c%"=="5" call :svc on Spooler:2 PrintNotify:3
if "%c%"=="6" call :svc off Spooler PrintNotify
if "%c%"=="7" call :svc on LanmanWorkstation:2 LanmanServer:2 lmhosts:3 fdPHost:3 FDResPub:3 SSDPSRV:3 upnphost:3
if "%c%"=="8" call :svc off LanmanServer fdPHost FDResPub SSDPSRV upnphost lmhosts LanmanWorkstation
if "%c%"=="9" start "" control.exe
if /i "%c%"=="p" start "" "%~dp0Post Install.cmd"
if "%c%"=="0" exit /b 0
goto menu

:clean
echo.
echo   Cleaning temporary files...
del /f /s /q "%TEMP%\*" >nul 2>&1
for /d %%d in ("%TEMP%\*") do rd /s /q "%%d" >nul 2>&1
del /f /s /q "%SystemRoot%\Temp\*" >nul 2>&1
for /d %%d in ("%SystemRoot%\Temp\*") do rd /s /q "%%d" >nul 2>&1
echo   Done.
timeout /t 2 >nul
exit /b 0

:svc
set "mode=%~1"
shift
:svcnext
if "%~1"=="" goto svcdone
for /f "tokens=1,2 delims=:" %%a in ("%~1") do (
    if "%mode%"=="on" (
        if "%%b"=="2" (sc config "%%a" start= auto >nul 2>&1 & net start "%%a" >nul 2>&1) else (sc config "%%a" start= demand >nul 2>&1)
    ) else (
        sc config "%%a" start= disabled >nul 2>&1
        net stop "%%a" /y >nul 2>&1
    )
)
shift
goto svcnext
:svcdone
echo.
echo   Done. Some changes need a restart to take full effect.
timeout /t 3 >nul
exit /b 0
'@
$BarePostCmd = @'
@echo off
fltmc >nul 2>&1 || (powershell.exe -NoProfile -Command "Start-Process -FilePath '%~f0' -Verb RunAs" & exit /b)
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0PostInstall\Post Install.ps1"
'@
function Invoke-BareTools([string]$M) {
    $dir = 'Windows\ReimaginedOS\Tools'
    New-Item -ItemType Directory -Force (Join-Path $M $dir) | Out-Null
    Set-Content -LiteralPath (Join-Path $M "$dir\Get a browser.cmd") -Value ($BareBrowserCmd -replace "`r?`n", "`r`n") -Encoding ascii -NoNewline
    Set-Content -LiteralPath (Join-Path $M "$dir\ReimaginedOS Tools.cmd") -Value ($BareToolsCmd -replace "`r?`n", "`r`n") -Encoding ascii -NoNewline
    Set-Content -LiteralPath (Join-Path $M "$dir\Post Install.cmd") -Value ($BarePostCmd -replace "`r?`n", "`r`n") -Encoding ascii -NoNewline
    $wsh = New-Object -ComObject WScript.Shell
    foreach ($t in @(@('Get a browser', 'Download and install Firefox, Brave or Chrome', 'shell32.dll,13'), @('ReimaginedOS Tools', 'Bluetooth, printing, file sharing, cleanup', 'shell32.dll,21'))) {
        foreach ($rel in "ProgramData\Microsoft\Windows\Start Menu\Programs\ReimaginedOS\$($t[0]).lnk", "Users\Public\Desktop\$($t[0]).lnk") {
            $lnk = Join-Path $M $rel; New-Item -ItemType Directory -Force (Split-Path $lnk) | Out-Null
            $s = $wsh.CreateShortcut($lnk); $s.TargetPath = "C:\Windows\ReimaginedOS\Tools\$($t[0]).cmd"; $s.WorkingDirectory = 'C:\Windows\ReimaginedOS\Tools'
            $s.Description = $t[1]; $s.IconLocation = "%SystemRoot%\System32\$($t[2])"; $s.Save()
        }
    }
    Copy-ToImage $P.PostInstall "$dir\PostInstall"
    Copy-ToImage "$($P.Toolbox)\common\Assets\postinstall.ico" "$dir\PostInstall\postinstall.ico"
    foreach ($rel in 'ProgramData\Microsoft\Windows\Start Menu\Programs\ReimaginedOS\Post Install.lnk', 'Users\Public\Desktop\Post Install.lnk') {
        $s = $wsh.CreateShortcut((Join-Path $M $rel)); $s.TargetPath = 'C:\Windows\ReimaginedOS\Tools\Post Install.cmd'; $s.WorkingDirectory = 'C:\Windows\ReimaginedOS\Tools'
        $s.IconLocation = 'C:\Windows\ReimaginedOS\Tools\PostInstall\postinstall.ico,0'; $s.Description = 'What to do after installing ReimaginedOS'; $s.Save()
    }
    $np = Join-Path $M 'ProgramData\Microsoft\Windows\Start Menu\Programs\Notepad.lnk'
    if ((Test-Path (Join-Path $M 'Windows\System32\notepad.exe')) -and -not (Get-ChildItem (Join-Path $M 'ProgramData\Microsoft\Windows\Start Menu\Programs') -Recurse -Filter 'Notepad.lnk' -ErrorAction SilentlyContinue)) {
        $s = $wsh.CreateShortcut($np); $s.TargetPath = '%SystemRoot%\System32\notepad.exe'; $s.Description = 'Notepad'; $s.Save()
    }
    $want = [ordered]@{}
    foreach ($e in $PhotoViewerTypes.Keys) { $want[$e] = @("PhotoViewer.FileAssoc.$($PhotoViewerTypes[$e])", 'Windows Photo Viewer') }
    Import-RosDefaultApps $M $want 'Windows Photo Viewer'
    $nx = "$($P.Splash)\rosnotice.exe"
    if (-not (Test-Path $nx)) { throw "rosnotice.exe missing" }
    Copy-ToImage $nx 'Windows\ReimaginedOS\Helpers\rosnotice.exe'
    Note 'Baremetal: Windows\ReimaginedOS\Tools (Post Install, Get a browser, ReimaginedOS Tools) with Desktop + Start shortcuts; classic Notepad and Photo Viewer as defaults'
}

$DriverKinds = @('NET', 'BLUETOOTH', 'SCSIADAPTER', 'HDC', 'SYSTEM', 'HIDCLASS', 'USB', 'KEYBOARD', 'MOUSE')
function Test-StorageInf([string]$inf) { [bool](Select-String -LiteralPath $inf -Pattern '^\s*Class\s*=\s*"?(SCSIAdapter|HDC)"?\s*(;.*)?$' -Quiet) }
function Export-PcDrivers([string]$to) {
    $mine = Get-CimInstance Win32_PnPSignedDriver | Where-Object { $_.InfName -match '^oem\d+\.inf$' -and $_.DeviceClass -in $DriverKinds -and $_.DeviceID -notmatch '^(ROOT|SWD|SW)\\' }
    foreach ($g in $mine | Group-Object InfName) {
        $dir = "$to\$($g.Name -replace '\.inf$')"
        New-Item -ItemType Directory -Force $dir | Out-Null
        & "$sys\pnputil.exe" /export-driver $g.Name $dir | Out-Null
        if ($LASTEXITCODE -ne 0) { Remove-Item -LiteralPath $dir -Recurse -Force; Note "driver not copied: $($g.Group[0].DeviceName)"; continue }
        Note "driver from this PC: $($g.Group[0].DeviceName) ($($g.Group[0].DriverProviderName) $($g.Group[0].DriverVersion))"
    }
}
function Add-DriverFolder([string]$mountDir, [string]$folder, [string]$label) {
    if (-not (Get-ChildItem -LiteralPath $folder -Recurse -Filter '*.inf' -File -ErrorAction SilentlyContinue | Select-Object -First 1)) { Note "$($label): no drivers found"; return }
    try { Dism @("/Image:$mountDir", '/Add-Driver', "/Driver:$folder", '/Recurse') | Out-Host; Note "$($label): drivers added" }
    catch { Test-Cancel; Note "$($label): Windows refused some of the drivers, the others are in" }
}
function Add-Drivers([string]$M) {
    Step 'Drivers'
    $own = "$($P.Work)\drivers"
    if (Test-Path -LiteralPath $own) { Remove-Item -LiteralPath $own -Recurse -Force }
    if ($PcDrivers) {
        New-Item -ItemType Directory -Force $own | Out-Null
        Export-PcDrivers $own
        Add-DriverFolder $M $own 'drivers from this PC'
    }
    if ($DriverFolder) { Add-DriverFolder $M $DriverFolder "drivers from $DriverFolder" }
}
function Add-SetupDrivers([string]$mountDir) {
    $from = @(@(if ($PcDrivers) { "$($P.Work)\drivers" }; if ($DriverFolder) { $DriverFolder }) | Where-Object { Test-Path -LiteralPath $_ })
    if (-not $from) { return }
    foreach ($inf in Get-ChildItem -LiteralPath $from -Recurse -Filter '*.inf' -File -ErrorAction SilentlyContinue | Where-Object { Test-StorageInf $_.FullName }) {
        try { Dism @("/Image:$mountDir", '/Add-Driver', "/Driver:$($inf.FullName)") | Out-Null; Note "boot.wim: drive driver added for Setup: $($inf.Name)" }
        catch { Test-Cancel; Note "boot.wim: driver refused: $($inf.Name)" }
    }
}

function Invoke-Service {
    Step 'Service install image'
    if (-not (Test-Mounted $P.Mount)) { throw "install image is not mounted at $($P.Mount) (run -Stage Prepare)" }
    $M = $P.Mount
    $sel = Get-Selection
    $plan = New-OfflinePlan $P.Pb $sel
    Note "Playbook options applied: $($sel -join ', ')"
    $script:ExtremeApply = $null
    if ($Late) {
        $script:ExtremeApply = Split-ExtremePlan $plan (New-OfflinePlan $P.Pb (Get-Selection SetupSafe)) (New-OfflinePlan $P.Pb (Get-Selection Base))
        $plan = $script:ExtremeApply.Offline
        Note "Extreme: image gets the SetupSafe options ($((Get-Selection SetupSafe) -join ', ')) with Balanced services; $($script:ExtremeApply.Summary)"
    }

    Step 'Appx'
    $families = @($plan.Appx | Where-Object Op -eq 'remove' | ForEach-Object Name) +
        @($plan.Runtime | ForEach-Object { [regex]::Matches($_.Body, "-FamiliesRaw '([^']+)'") | ForEach-Object { $_.Groups[1].Value -split '\|' } }) |
        Sort-Object -Unique
    $prov = (& dism.exe /English /Image:$M /Get-ProvisionedAppxPackages) -join "`n"
    $pkgs = [regex]::Matches($prov, 'DisplayName : (\S+)\s+Version : \S+\s+Architecture : \S+\s+ResourceId : \S*\s+PackageName : (\S+)') |
        ForEach-Object { [pscustomobject]@{ Name = $_.Groups[1].Value; Package = $_.Groups[2].Value } }
    foreach ($pk in $pkgs) {
        $keep = $KeepAppx | Where-Object { $pk.Name -like $_ }
        $hit = $families | Where-Object { $pk.Name -like $_ } | Select-Object -First 1
        if (($hit -or $Bare -or $pk.Name -in $DropAppx) -and -not $keep) {
            try { Dism @("/Image:$M", '/Remove-ProvisionedAppxPackage', "/PackageName:$($pk.Package)") @(0, 3010, 2) | Out-Null; Note "appx removed: $($pk.Name)" }
            catch { Note "appx kept as provisioned (DISM refused, deprovisioned instead): $($pk.Name)" }
        }
    }

    Step 'Capabilities and features'
    $caps = (& dism.exe /English /Image:$M /Get-Capabilities /Format:Table) | Where-Object { $_ -match '\|\s*Installed' } | ForEach-Object { ($_ -split '\|')[0].Trim() }
    foreach ($c in $caps) {
        if ($RemoveCapabilities | Where-Object { $c -like "$_~*" }) {
            try { Dism @("/Image:$M", '/Remove-Capability', "/CapabilityName:$c") @(0, 3010, 50, 87) | Out-Null; Note "capability removed: $c" }
            catch { Note "capability kept (cannot be removed in this build): $c - $($_.Exception.Message -replace '^.*failed \((-?\d+)\).*$', 'dism $1')" }
        }
    }
    if ($Extreme -and (Test-Path "$M\Windows\System32\OOBEFodSetup.exe")) {
        try { Dism @("/Image:$M", '/Remove-Capability', '/CapabilityName:WMIC~~~~') | Out-Null; Note 'capability removed: WMIC~~~~' }
        catch { Note "capability kept: WMIC~~~~ - $($_.Exception.Message -replace '^.*failed \((-?\d+)\).*$', 'dism $1')" }
    }
    $feats = (& dism.exe /English /Image:$M /Get-Features /Format:Table) | Where-Object { $_ -match '\|\s*(Enabled|Disabled)\s*$' } | ForEach-Object { ($_ -split '\|')[0].Trim() }
    $gone = @()
    $featList = $DisableFeatures + $(if ($Extreme) { @('SearchEngine-Client-Package') } else { @() })
    foreach ($f in $feats) {
        if (-not ($featList | Where-Object { $f -like $_ })) { continue }
        try { Dism @("/Image:$M", '/Disable-Feature', "/FeatureName:$f", '/Remove') @(0, 3010, 50) | Out-Null; $gone += $f; Note "feature removed: $f" }
        catch { Note "feature kept (DISM refused): $f" }
    }
    Note ("features removed: {0}" -f $gone.Count)
    $cbs = (& dism.exe /English /Image:$M /Get-Packages /Format:Table) | Where-Object { $_ -match '^Microsoft-Copilot-Package' } | ForEach-Object { ($_ -split '\|')[0].Trim() }
    foreach ($c in $cbs) { Dism @("/Image:$M", '/Remove-Package', "/PackageName:$c") @(0, 3010, 50, 87, 5) | Out-Null; Note "package removed: $c" }

    Step 'Files'
    foreach ($rel in 'Program Files (x86)\Microsoft\Edge', 'Program Files (x86)\Microsoft\EdgeCore', 'Program Files (x86)\Microsoft\EdgeUpdate',
                     'Windows\System32\OneDriveSetup.exe', 'Windows\SysWOW64\OneDriveSetup.exe',
                     'ProgramData\Microsoft\Windows\Start Menu\Programs\Microsoft Edge.lnk', 'Users\Default\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\OneDrive.lnk',
                     'Users\Default\AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Microsoft Edge.lnk', 'Users\Public\Desktop\Microsoft Edge.lnk') {
        if ((Has 'keep-edge') -and $rel -like '*Edge*') { continue }
        if ((Has 'keep-onedrive') -and $rel -like '*OneDrive*') { continue }
        if (Remove-ImagePath $rel) { Note "removed file: $rel" }
    }
    foreach ($rel in 'Program Files (x86)\Microsoft\EdgeWebView', 'Windows\assembly\NativeImages_v4.0.30319_64', 'Windows\assembly\NativeImages_v4.0.30319_32',
                     'Windows\System32\migwiz', 'Windows\System32\F12', 'Windows\SysWOW64\F12') {
        if ((Has 'keep-edge') -and $rel -like '*EdgeWebView') { continue }
        if (Remove-ImagePath $rel) { Note "removed: $rel" }
    }
    if ($NoDefender -and -not $Extreme) {
        $gone = @($DefenderPaths | Where-Object { Remove-ImagePath $_ })
        Note "Defender files removed ($($gone.Count)): $($gone -join ', ')"
    }
    if ($Extreme) {
        $gone = @($DefenderPaths | Where-Object { Remove-ImagePath $_ })
        Note "Extreme: Defender files removed ($($gone.Count)): $($gone -join ', ')"
        Invoke-ExtremeSlim $M
        if ($Bare) { Invoke-BareSlim $M }
        Remove-UnprovisionedAppFolders $M
    } else {
        Invoke-SlimWinRE $M
    }

    Step 'Branding files'
    Copy-Branding
    Copy-ToImage "$($P.Brand)\wallpaper\ReimaginedOS.jpg" 'Windows\Web\Wallpaper\ReimaginedOS\ReimaginedOS.jpg'
    Copy-ToImage "$($P.Brand)\wallpaper\ReimaginedOS-Clean.jpg" 'Windows\Web\Wallpaper\ReimaginedOS\ReimaginedOS-Clean.jpg'
    Copy-ToImage "$($P.Brand)\lock\ReimaginedOS-lock.jpg" 'Windows\Web\Screen\ReimaginedOS-lock.jpg'
    Set-ImageFile "$($P.Brand)\lock\ReimaginedOS-lock.jpg" 'Windows\Web\Screen\img100.jpg'
    Set-ImageFile "$($P.Brand)\wallpaper\ReimaginedOS.jpg" 'Windows\Web\Wallpaper\Windows\img0.jpg'
    Set-ImageFile "$($P.Brand)\wallpaper\ReimaginedOS.jpg" 'Windows\Web\Wallpaper\Windows\img19.jpg'
    Copy-ToImage "$($P.Brand)\ReimaginedOS.theme" 'Windows\Resources\Themes\ReimaginedOS.theme'
    Copy-ToImage "$($P.Brand)\oem\logo.bmp" 'Windows\System32\oobe\info\ReimaginedOS\logo.bmp'
    foreach ($f in Get-ChildItem "$($P.Brand)\accountpictures") { Set-ImageFile $f.FullName "ProgramData\Microsoft\User Account Pictures\$($f.Name)" }
    Copy-ToImage "$($P.Pb)\Executables\Cursors\Cursor" 'Windows\Cursors\Cursor'
    try {
        $bb = Join-Path $M 'Windows\Branding\Basebrd\basebrd.dll'
        Note (New-RosBasebrd $bb "$($P.Brand)\basebrd\basebrd.dll" "$($P.Brand)\basebrd")
        Set-ImageFile "$($P.Brand)\basebrd\basebrd.dll" 'Windows\Branding\Basebrd\basebrd.dll'
    } catch { Note "basebrd.dll branding skipped: $($_.Exception.Message)" }
    Note "branding: wallpaper, lock screen, theme ($(if (Has 'light') { 'light' } else { 'dark' }) + #E5484D accent), OEM logo/info, account pictures, cursor scheme, winver logo"
    if (-not (Has 'no-links')) {
        foreach ($l in @(@('Discord', 'https://discord.com/invite/NjkgT7vXBb', 'discord.ico'), @('TikTok', 'https://www.tiktok.com/@cr1mix', 'tiktok.ico'))) {
            $ico = "$($P.Pb)\Executables\main-general\$($l[2])"
            $iconLine = ''
            if (Test-Path $ico) { Copy-ToImage $ico "ProgramData\ReimaginedOS\$($l[2])"; $iconLine = "IconIndex=0`r`nIconFile=C:\ProgramData\ReimaginedOS\$($l[2])`r`n" }
            $url = Join-Path $M "Users\Public\Desktop\$($l[0]).url"; New-Item -ItemType Directory -Force (Split-Path $url) | Out-Null
            Set-Content -LiteralPath $url -Value "[InternetShortcut]`r`nURL=$($l[1])`r`n$iconLine" -Encoding ascii -NoNewline
        }
        Note 'desktop: Discord and TikTok links (Public Desktop, playbook icons), right under the Recycle Bin'
    }
    if (-not (Test-Path "$($P.RustApps)\reimaginedos_deskorder.exe")) { throw "reimaginedos_deskorder.exe missing in $($P.RustApps)" }
    Copy-ToImage "$($P.RustApps)\reimaginedos_deskorder.exe" 'Windows\ReimaginedOS\Helpers\reimaginedos_deskorder.exe'

    if ($Win10) { Set-Windows10Start }

    Step 'ToolBox and first boot'
    $wsh = New-Object -ComObject WScript.Shell
    Copy-ToImage "$pl\license\LICENSE.txt" 'Windows\ReimaginedOS\License\LICENSE.txt'
    Copy-ToImage "$pl\license\CREDITS.txt" 'Windows\ReimaginedOS\License\CREDITS.txt'
    foreach ($f in Get-ChildItem "$(Split-Path $pl)\licenses" -File) { Copy-ToImage $f.FullName "Windows\ReimaginedOS\License\Third-party\$($f.Name)" }
    $lnk = Join-Path $M 'ProgramData\Microsoft\Windows\Start Menu\Programs\ReimaginedOS\License and credits.lnk'; New-Item -ItemType Directory -Force (Split-Path $lnk) | Out-Null
    $s = $wsh.CreateShortcut($lnk); $s.TargetPath = 'C:\Windows\ReimaginedOS\License'; $s.Description = 'License and credits'; $s.Save()
    Note 'license and credits: Windows\ReimaginedOS\License'
    if (-not $Bare -and -not (Has 'no-toolbox')) {
    if (-not (Test-Path "$($P.Toolbox)\common\reimaginedos_toolbox.exe")) { throw "ToolBox build missing in $($P.Toolbox)" }
    Copy-ToImage "$($P.Toolbox)\common" 'Program Files\ReimaginedOS ToolBox'
    foreach ($f in Get-ChildItem "$($P.Toolbox)\$($Kind.ToLower())" -File) { Copy-ToImage $f.FullName "Program Files\ReimaginedOS ToolBox\$($f.Name)" }
    foreach ($rel in 'ProgramData\Microsoft\Windows\Start Menu\Programs\ReimaginedOS\ReimaginedOS ToolBox.lnk', 'Users\Public\Desktop\ReimaginedOS ToolBox.lnk') {
        $lnk = Join-Path $M $rel; New-Item -ItemType Directory -Force (Split-Path $lnk) | Out-Null
        $s = $wsh.CreateShortcut($lnk); $s.TargetPath = 'C:\Program Files\ReimaginedOS ToolBox\reimaginedos_toolbox.exe'
        $s.WorkingDirectory = 'C:\Program Files\ReimaginedOS ToolBox'; $s.IconLocation = 'C:\Program Files\ReimaginedOS ToolBox\reimaginedos_toolbox.exe,0'
        $s.Description = 'ReimaginedOS ToolBox'; $s.Save()
    }
    foreach ($rel in 'ProgramData\Microsoft\Windows\Start Menu\Programs\ReimaginedOS\Post Install.lnk', 'Users\Public\Desktop\Post Install.lnk') {
        $s = $wsh.CreateShortcut((Join-Path $M $rel)); $s.TargetPath = 'C:\Program Files\ReimaginedOS ToolBox\reimaginedos_toolbox.exe'; $s.Arguments = '--page postinstall'
        $s.WorkingDirectory = 'C:\Program Files\ReimaginedOS ToolBox'; $s.IconLocation = 'C:\Program Files\ReimaginedOS ToolBox\Assets\postinstall.ico,0'
        $s.Description = 'What to do after installing ReimaginedOS'; $s.Save()
    }
    Note 'Post Install: ToolBox page with Desktop and Start shortcuts'
    if (-not $Extreme) {
        $tmp = "$($P.Work)\apps"
        if (Test-Path -LiteralPath $tmp) { Remove-Item -LiteralPath $tmp -Recurse -Force }
        New-Item -ItemType Directory -Force $tmp | Out-Null
        foreach ($a in 'notepad', 'taskmgr', 'viewer', 'calc', 'snip') { Copy-Item -LiteralPath "$($P.RustApps)\reimaginedos_$a.exe" $tmp }
        Copy-Item -LiteralPath "$($P.Toolbox)\common\LICENSE.txt" $tmp
        Copy-Item -LiteralPath "$(Split-Path $pl)\licenses\rust-libraries.txt" "$tmp\THIRD-PARTY-LICENSES.txt"
        Compress-Archive -Path "$tmp\*" -DestinationPath "$tmp\apps.zip"
        Copy-ToImage "$tmp\apps.zip" 'Program Files\ReimaginedOS ToolBox\Apps\apps.zip'
        Note 'ReimaginedOS apps: optional, in the ToolBox (Apps section)'
    }
    }
    if (-not $Bare) {
    if (-not (Test-Path "$($P.SetupApp)\reimaginedos_setup.exe")) { throw "ReimaginedOS Setup build missing in $($P.SetupApp)" }
    Copy-ToImage $P.SetupApp 'Windows\ReimaginedOS\Setup'
    Note 'ReimaginedOS Setup: Windows\ReimaginedOS\Setup (full-screen first-logon setup)'
    }
    if ($Bare) { Invoke-BareTools $M }
    if ($Extreme -and -not $Bare) {
        if (-not (Test-Path "$($P.ShellApp)\reimaginedos_shell.exe")) { throw "ReimaginedOS Shell build missing in $($P.ShellApp)" }
        Copy-ToImage $P.ShellApp 'Windows\ReimaginedOS\Shell'
        Note 'ReimaginedOS Shell: Windows\ReimaginedOS\Shell (Extreme desktop shell)'
        $os = $P.OpenShell
        if (-not (Test-Path $os)) { throw "Open-Shell installer missing: $os" }
        Copy-ToImage $os 'Windows\ReimaginedOS\Installers\OpenShellSetup.exe'
        foreach ($exe in 'reimaginedos_notepad.exe', 'reimaginedos_taskmgr.exe', 'reimaginedos_viewer.exe', 'reimaginedos_calc.exe', 'reimaginedos_snip.exe') {
            if (-not (Test-Path "$($P.RustApps)\$exe")) { throw "ReimaginedOS app $exe missing in $($P.RustApps)" }
        }
        Copy-ToImage $P.RustApps 'Windows\ReimaginedOS\Apps'
        if (Test-Path (Join-Path $M 'Windows\System32\notepad.exe')) { Note 'System32\notepad.exe exists in the image: kept (Notepad shortcut points to ReimaginedOS Notepad)' }
        else { Copy-ToImage "$($P.RustApps)\reimaginedos_notepad.exe" 'Windows\System32\notepad.exe' }
        foreach ($app in @(@('Notepad', 'reimaginedos_notepad.exe', 'Edit text files'), @('Task Manager', 'reimaginedos_taskmgr.exe', 'Processes, performance, startup apps and services'), @('Image Viewer', 'reimaginedos_viewer.exe', 'View pictures'), @('Calculator', 'reimaginedos_calc.exe', 'Standard and scientific calculator'), @('Snip', 'reimaginedos_snip.exe', 'Screenshot part of the screen (Win+Shift+S)'))) {
            $lnk = Join-Path $M "ProgramData\Microsoft\Windows\Start Menu\Programs\$($app[0]).lnk"
            $s = $wsh.CreateShortcut($lnk); $s.TargetPath = "C:\Windows\ReimaginedOS\Apps\$($app[1])"
            $s.IconLocation = "C:\Windows\ReimaginedOS\Apps\$($app[1]),0"; $s.Description = $app[2]; $s.Save()
        }
        Remove-Item -LiteralPath (Join-Path $M 'ProgramData\Microsoft\Windows\Start Menu\Programs\System Tools\Task Manager.lnk') -Force -ErrorAction SilentlyContinue
        Note 'ReimaginedOS apps: Windows\ReimaginedOS\Apps (Notepad, Task Manager, Image Viewer, Calculator, Snip), System32\notepad.exe, Start menu shortcuts'
        $want = [ordered]@{}
        foreach ($e in $ExtremeImageTypes) { $want[$e] = @('ReimaginedOS.Image', 'Image Viewer') }
        Import-RosDefaultApps $M $want 'Image Viewer'
    }
    $rosData = Join-Path $M 'ProgramData\ReimaginedOS'
    New-Item -ItemType Directory -Force "$rosData\PowerPlans", "$rosData\Scripts" | Out-Null
    Copy-Item "$($P.Pb)\Executables\power-apply.ps1" $rosData -Force
    Copy-Item "$($P.Pb)\Executables\PowerPlans\*.pow" "$rosData\PowerPlans" -Force
    foreach ($s in 'restore-tuning.ps1', 'performance-apply.ps1', 'restore-kernel-protection.ps1', 'shader-cache-clean.ps1', 'ros-cpu.ps1', 'repair-power-plan.ps1') {
        Copy-Item "$($P.Pb)\Executables\Scripts\$s" "$rosData\Scripts" -Force
    }
    $sel | Set-Content "$rosData\options.txt" -Encoding ascii
    $taskLines = @($plan.Tasks | Where-Object Op -eq 'disable' | ForEach-Object { "    '" + $_.Path.Replace("'", "''") + "'" }) + @(
        "    '\Microsoft\Windows\Power Efficiency Diagnostics\AnalyzeSystem'", "    '\Microsoft\Windows\MemoryDiagnostic\ProcessMemoryDiagnosticEvents'",
        "    '\Microsoft\Windows\MemoryDiagnostic\RunFullMemoryDiagnostic'") | Sort-Object -Unique
    $netsh = @($plan.Runtime | Where-Object { $_.Body -match '^netsh ' -and $_.Option -in @('cpu-max', 'remove-xbox', '') } | ForEach-Object {
            ($_.Body -split ' & ') | ForEach-Object { $_.Trim() + ' | Out-Null' } })
    $fb = (Get-Content "$($P.Tpl)\firstboot.ps1" -Raw).Replace('{{TASKS}}', ($taskLines -join ",`r`n")).Replace('{{NETSH}}', ($netsh -join "`r`n")).Replace('{{EDITION}}', $(if ($Extreme) { $ExtremeFirstboot } else { '' }))
    Set-Content -LiteralPath "$rosData\Scripts\firstboot.ps1" -Value $fb -Encoding UTF8
    if ($script:ExtremeApply) { Set-Content -LiteralPath "$rosData\Scripts\extreme-apply.ps1" -Value $script:ExtremeApply.Script -Encoding UTF8 }
    $ia = (Get-Content "$($P.Tpl)\inbox-apps.ps1" -Raw).Replace('{{FAMILIES}}', (($DeprovisionSystemApps | Sort-Object -Unique | ForEach-Object { "    '$_'" }) -join ",`r`n"))
    Set-Content -LiteralPath "$rosData\Scripts\inbox-apps.ps1" -Value $ia -Encoding UTF8
    Note "inbox-apps.ps1: $(@($DeprovisionSystemApps | Sort-Object -Unique).Count) inbox system apps removed per account at sign-in"
    New-Item -ItemType Directory -Force "$M\Windows\Setup\Scripts" | Out-Null
    "@echo off`r`npowershell.exe -NoProfile -ExecutionPolicy Bypass -File `"%ProgramData%\ReimaginedOS\Scripts\firstboot.ps1`"`r`nexit /b 0`r`n" |
        Set-Content "$M\Windows\Setup\Scripts\SetupComplete.cmd" -Encoding ascii
    Note "first boot (SetupComplete): $($taskLines.Count) scheduled tasks, $($netsh.Count) netsh commands, bcdedit/fsutil/power plan"

    if ($PcDrivers -or $DriverFolder) { Add-Drivers $M }
    Invoke-OfflineRegistry $M $plan $rosData

    Step 'Reserved storage and component cleanup'
    Dism @("/Image:$M", '/Set-ReservedStorageState', '/State:Disabled') @(0, 3010, 50, 87) | Out-Null
    if ($Extreme) {
        $rows = (& dism.exe /English /Image:$M /Get-Packages /Format:Table) | Where-Object { $_ -match '^\S+~\S*~\S+~\S*~\S+\s*\|\s*(Installed|Staged)' } |
            ForEach-Object { $c = $_ -split '\|'; $id = $c[0].Trim(); $parts = $id -split '~'
                [pscustomobject]@{ Id = $id; Key = ($parts[0..3] -join '~'); Ver = [version]$parts[4]; State = $c[1].Trim() } }
        $staleCount = 0; $kept = @()
        foreach ($g in ($rows | Group-Object Key)) {
            $inst = $g.Group | Where-Object State -eq 'Installed' | Sort-Object Ver -Descending | Select-Object -First 1
            if (-not $inst) { continue }
            foreach ($old in ($g.Group | Where-Object { $_.State -eq 'Staged' -and $_.Ver -lt $inst.Ver })) {
                if (($KeepStaged + $(if ($Bare) { @('*Notepad*') })) | Where-Object { $old.Id -like $_ }) { $kept += $old.Id; continue }
                try { Dism @("/Image:$M", '/Remove-Package', "/PackageName:$($old.Id)") @(0, 3010, 50, 87) | Out-Null; $staleCount++ }
                catch { $kept += $old.Id }
            }
        }
        Note "superseded Staged packages removed: $staleCount$(if ($kept) { '; kept: ' + ($kept -join ', ') })"
    } else { Note 'older Staged packages stay: Windows updates build on them' }
    Dism @("/Image:$M", '/Cleanup-Image', '/StartComponentCleanup', '/ResetBase')
    Note 'component store: StartComponentCleanup /ResetBase (installed updates can no longer be uninstalled)'
    $freed = 0
    foreach ($rel in 'Windows\WinSxS\Backup', 'Windows\WinSxS\Temp\PendingDeletes', 'Windows\WinSxS\Temp\TransformerRollbackData',
                     'Windows\Logs\CBS', 'Windows\Logs\DISM', 'Windows\Temp', 'Windows\SoftwareDistribution\Download', 'Windows\Panther') {
        $full = Join-Path $M $rel
        if (-not (Test-Path -LiteralPath $full)) { continue }
        Grant-ImageAccess $full
        $freed += (Get-ChildItem -LiteralPath $full -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
        Get-ChildItem -LiteralPath $full -Force -ErrorAction SilentlyContinue | Remove-Item -Recurse -Force -ErrorAction SilentlyContinue
    }
    Note ("cleanup: WinSxS\Backup, servicing temp and logs emptied ({0:N0} MB)" -f ($freed / 1MB))
    $netfxDirs = @()
    $nfx = "$($P.Iso)\sources\sxs"
    $hasNfx = Test-Path "$nfx\microsoft-windows-netfx3-ondemand-package*.cab"
    if ($Extreme -and -not $Bare -and -not $hasNfx) { throw "ABORT: NetFx3 payload missing in $nfx" }
    if (-not $Bare -and -not $hasNfx) { Note '.NET Framework 3.5 stays off: this Windows file has no sources\sxs package for it' }
    if (-not $Bare -and $hasNfx) {
        Step 'Enable .NET Framework 3.5'
        $had = @{}; foreach ($d in (Get-ChildItem -LiteralPath "$M\Windows\WinSxS" -Force)) { $had[$d.Name] = 1 }
        Dism @("/Image:$M", '/Enable-Feature', '/FeatureName:NetFx3', '/All', '/LimitAccess', "/Source:$nfx") @(0, 3010) | Out-Null
        $netfxDirs = @(Get-ChildItem -LiteralPath "$M\Windows\WinSxS" -Force | Where-Object { -not $had[$_.Name] } | ForEach-Object Name)
        foreach ($f in 'Framework\v2.0.50727\mscorwks.dll', 'Framework64\v2.0.50727\mscorwks.dll', 'Framework64\v3.5\csc.exe') {
            if (-not (Test-Path "$M\Windows\Microsoft.NET\$f")) { throw "ABORT: NetFx3 enabled but $f is missing" }
        }
        Note ".NET Framework 3.5 enabled offline from sources\sxs ($($netfxDirs.Count) new WinSxS entries$(if ($Extreme) { ', kept by the strip' }))"
    }
    if ($Extreme) { Invoke-StripWinSxS $M $netfxDirs }
    if ($Extreme -and -not $Bare -and -not (Test-Path (Join-Path $M 'Windows\System32\notepad.exe'))) {
        Copy-ToImage "$($P.RustApps)\reimaginedos_notepad.exe" 'Windows\System32\notepad.exe'
        Note 'System32\notepad.exe (ReimaginedOS Notepad) copied again after the component cleanup'
    }
}

function Invoke-StripWinSxS([string]$M, [string[]]$alsoKeep = @()) {
    Step 'Extreme: strip WinSxS'
    $sxs = Join-Path $M 'Windows\WinSxS'
    $dirs = @(Get-ChildItem -LiteralPath $sxs -Force)
    $extra = @{}; foreach ($k in $alsoKeep) { $extra[$k] = 1 }
    $del = @($dirs | Where-Object { $n = $_.Name; -not $extra[$n] -and -not ($SxsKeep | Where-Object { $n -like $_ }) })
    $sizeBefore = (Get-ChildItem -LiteralPath $sxs -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    Grant-ImageAccess $sxs
    foreach ($d in $del) {
        if ($d.FullName -notlike "$sxs\*") { throw "ABORT: path outside WinSxS: $($d.FullName)" }
        Remove-Item -LiteralPath $d.FullName -Recurse -Force -ErrorAction SilentlyContinue
    }
    $left = @(Get-ChildItem -LiteralPath $sxs -Force).Count
    $sizeAfter = (Get-ChildItem -LiteralPath $sxs -Recurse -Force -File -ErrorAction SilentlyContinue | Measure-Object Length -Sum).Sum
    Note ("Extreme: WinSxS stripped - {0} of {1} entries removed, {2} kept; {3:N0} MB -> {4:N0} MB (sizes count hard links)" -f `
        $del.Count, $dirs.Count, $left, ($sizeBefore / 1MB), ($sizeAfter / 1MB))
}

function Split-ExtremePlan($full, $safe, $base) {
    $key = { param($o) "$($o.Kind)|$($o.Op)|$($o.Path)|$($o.Name)|$($o.Data)" }
    $have = @{}; foreach ($l in $safe.Registry, $safe.RuntimeRegistry, $safe.UserRegistry) { foreach ($o in $l) { $have[(& $key $o)] = 1 } }
    $late = New-Object System.Collections.Generic.List[string]; $userExtra = New-Object System.Collections.Generic.List[object]
    $q = { param($s) "'" + ([string]$s).Replace("'", "''") + "'" }
    foreach ($l in $full.Registry, $full.RuntimeRegistry, $full.UserRegistry) {
        foreach ($o in $l) {
            if ($have[(& $key $o)]) { continue }
            if ($o.Path -like 'HKLM\OFFLINE_DEFAULT\*') { $userExtra.Add($o); continue }
            if ($o.Path -like '*\Control\Power' -and $o.Name -in $DesktopOnlyPower) { continue }
            $live = $o.Path -replace '^HKLM\\OFFLINE_SOFTWARE\\', 'HKLM\SOFTWARE\' -replace '^HKLM\\OFFLINE_SYSTEM\\ControlSet001\\', 'HKLM\SYSTEM\CurrentControlSet\'
            if ($live -like 'HKLM\OFFLINE_*') { throw "ABORT: unmapped hive in deferred op: $($o.Path)" }
            $op = switch ("$($o.Kind)|$($o.Op)") { 'regval|add' { 'add' } 'regval|delete' { 'delval' } 'regkey|add' { 'addkey' } 'regkey|delete' { 'delkey' } default { $null } }
            if ($op) { $late.Add("    @($(& $q $op), $(& $q $live), $(& $q $o.Name), $(& $q $o.Type), $(& $q $o.Data))") }
        }
    }
    if ($NoUpdates) { foreach ($w in $ExtremeWuOps) { $late.Add("    @($(($w | ForEach-Object { & $q $_ }) -join ', '))") } }
    $off = @(if ($NoDefender) { $DefenderServicesOff }; if ($Extreme) { $ExtremeServicesOff } elseif ($NoUpdates) { 'DoSvc' })
    $bs = @{}; foreach ($s in ($base.Services | Where-Object Op -eq 'change')) { $bs[$s.Name] = [int]$s.Startup }
    $fs = [ordered]@{}; foreach ($s in ($full.Services | Where-Object Op -eq 'change')) { $fs[$s.Name] = [int]$s.Startup }
    foreach ($s in $off) { $fs[$s] = 4 }
    $svc = New-Object System.Collections.Generic.List[string]
    foreach ($n in $fs.Keys) {
        $explicit = $off -contains $n
        if ($ExtremeNeverOff -contains $n -or ($HealServices.Contains($n) -and $fs[$n] -eq 4 -and -not $explicit)) { continue }
        if ($bs.ContainsKey($n) -and $bs[$n] -eq $fs[$n]) { continue }
        $svc.Add("    @($(& $q $n), $($fs[$n]))")
    }
    $st = @{}; foreach ($t in ($safe.Tasks | Where-Object Op -eq 'disable')) { $st[$t.Path] = 1 }
    $tasks = @($full.Tasks | Where-Object { $_.Op -eq 'disable' -and -not $st[$_.Path] } | ForEach-Object { '    ' + (& $q $_.Path) } | Sort-Object -Unique)
    $folders = @(if ($NoUpdates) { $ExtremeLateTaskFolders | ForEach-Object { '    ' + (& $q $_) } })
    $offline = [pscustomobject]@{}
    foreach ($p in $safe.PSObject.Properties) { $offline | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value }
    $offline.Services = $base.Services
    $ur = New-Object System.Collections.Generic.List[object]; foreach ($o in $safe.UserRegistry) { $ur.Add($o) }; foreach ($o in $userExtra) { $ur.Add($o) }
    $offline.UserRegistry = $ur
    $script = @'
$ErrorActionPreference = 'SilentlyContinue'
$log = Join-Path $env:ProgramData 'ReimaginedOS\firstboot.log'
function L([string]$m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [extreme] $m" | Out-File $log -Append -Encoding utf8 }
$LM = [Microsoft.Win32.Registry]::LocalMachine
$reg = @(
{{REG}}
)
$svc = @(
{{SVC}}
)
$tasks = @(
{{TASKS}}
)
$folders = @(
{{FOLDERS}}
)
$ok = 0; $bad = @()
foreach ($r in $reg) {
    $op, $path, $name, $type, $data = $r
    $sub = $path -replace '^HKLM\\', ''
    try {
        switch ($op) {
            'addkey' { $LM.CreateSubKey($sub).Close() }
            'delkey' { $LM.DeleteSubKeyTree($sub, $false) }
            'delval' { $k = $LM.OpenSubKey($sub, $true); if ($k) { $k.DeleteValue($name, $false); $k.Close() } }
            'add' {
                $n = if ($name -in '(Default)', '') { '' } else { $name }
                $d = [string]$data; $v = $d; $kind = 'String'
                if ($type -eq 'REG_DWORD') {
                    $u = if ($d -match '^0x') { [Convert]::ToUInt32($d.Substring(2), 16) } elseif ($d -match '^-') { [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$d), 0) } else { [uint32]"0$d" }
                    $v = [BitConverter]::ToInt32([BitConverter]::GetBytes([uint32]$u), 0); $kind = 'DWord'
                } elseif ($type -eq 'REG_QWORD') {
                    $u = if ($d -match '^0x') { [Convert]::ToUInt64($d.Substring(2), 16) } else { [uint64]"0$d" }
                    $v = [BitConverter]::ToInt64([BitConverter]::GetBytes([uint64]$u), 0); $kind = 'QWord'
                } elseif ($type -eq 'REG_MULTI_SZ') {
                    $v = [string[]]@($d -split '\\0|\r?\n' | Where-Object { $_ -ne '' }); $kind = 'MultiString'
                } elseif ($type -eq 'REG_BINARY') {
                    $h = $d -replace '[\s,]', ''; $v = New-Object byte[] ($h.Length / 2)
                    for ($i = 0; $i -lt $v.Length; $i++) { $v[$i] = [Convert]::ToByte($h.Substring($i * 2, 2), 16) }; $kind = 'Binary'
                } elseif ($type -eq 'REG_EXPAND_SZ') { $kind = 'ExpandString' }
                $k = $LM.CreateSubKey($sub); $k.SetValue($n, $v, [Microsoft.Win32.RegistryValueKind]$kind); $k.Close()
            }
        }
        $ok++
    } catch { $bad += "$op $path\$name ($($_.Exception.Message))" }
}
L "registry: $ok of $($reg.Count) applied"
foreach ($b in $bad) { L "  failed: $b" }
$all = @(Get-ChildItem 'HKLM:\SYSTEM\CurrentControlSet\Services' | ForEach-Object PSChildName)
$n = 0; $sbad = @(); $late2 = @()
foreach ($s in $svc) {
    foreach ($t in @($all | Where-Object { $_ -like $s[0] })) {
        try { Set-ItemProperty "HKLM:\SYSTEM\CurrentControlSet\Services\$t" -Name Start -Value $s[1] -Type DWord -ErrorAction Stop; $n++ } catch { $sbad += $t; continue }
        if ($s[1] -eq 4) { $g = Get-Service -Name $t -ErrorAction SilentlyContinue; if ($g -and $g.Status -ne 'Stopped' -and $g.ServiceType -notmatch 'Driver') { $late2 += $t } }
    }
}
foreach ($t in $late2) {
    $g = Get-Service -Name $t -ErrorAction SilentlyContinue
    if ($g -and $g.Status -eq 'StartPending') { try { $g.WaitForStatus('Running', [TimeSpan]::FromSeconds(30)) } catch { } }
    Stop-Service -Name $t -Force -NoWait -ErrorAction SilentlyContinue
}
if ($late2) { L "services stopped: $($late2 -join ', ')" }
L "services: $n start values set$(if ($sbad) { '; refused: ' + ($sbad -join ', ') })"
$share = @(
{{SHARE}}
)
$sh = @()
foreach ($s in $share) {
    $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$s"
    $p = Get-ItemProperty $k -ErrorAction SilentlyContinue
    if (-not $p -or $p.Type -ne 16 -or "$($p.ImagePath)" -notmatch 'svchost\.exe -k ') { continue }
    try {
        Set-ItemProperty $k -Name Type -Value 32 -Type DWord -ErrorAction Stop
        $ip = ("$($p.ImagePath)" -replace ('\s+-s\s+' + [regex]::Escape($s) + '\b'), '').TrimEnd()
        if ($ip -ne $p.ImagePath) { Set-ItemProperty $k -Name ImagePath -Value $ip -Type ExpandString -ErrorAction Stop }
        $sh += $s
    } catch { L "  share refused: $s ($($_.Exception.Message))" }
}
L "svchost: shared host for $($sh -join ', ')"
$d = 0
foreach ($t in $tasks) {
    $i = $t.LastIndexOf('\'); $st = Get-ScheduledTask -TaskPath $t.Substring(0, $i + 1) -TaskName $t.Substring($i + 1) -ErrorAction SilentlyContinue
    if ($st) { $st | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null; $d++ }
}
$u = 0
foreach ($f in $folders) { foreach ($st in @(Get-ScheduledTask -TaskPath "$f\*" -ErrorAction SilentlyContinue)) { $st | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue; $u++ } }
L "scheduled tasks: $d disabled, $u removed (Windows Update orchestration)"
$first = -not (Get-ItemProperty 'HKLM:\SOFTWARE\ReimaginedOS' -ErrorAction SilentlyContinue).ExtremeAppliedAt
New-ItemProperty 'HKLM:\SOFTWARE\ReimaginedOS' -Name ExtremeAppliedAt -Value (Get-Date -Format 'yyyyMMddHHmmss') -PropertyType String -Force | Out-Null
L 'done (service changes take full effect after the next restart)'
{{BARE}}
'@
    $bareTail = if ($Bare) { @'
if ($first) {
    $nx = Join-Path $env:SystemRoot 'ReimaginedOS\Helpers\rosnotice.exe'
    if (Test-Path $nx) { New-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\RunOnce' -Name 'ReimaginedOS-Notice' -Value "`"$nx`" Baremetal" -PropertyType String -Force | Out-Null; L 'baremetal: warning queued for the next desktop' }
    & shutdown.exe /r /t 60 /d p:4:1 2>&1 | Out-Null
    L 'baremetal: restart scheduled in 60 s (first boot only)'
}
'@ } else { '' }
    $shareLines = @(if ($Extreme) { $ShareServices | ForEach-Object { '    ' + (& $q $_) } })
    $script = $script.Replace('{{REG}}', ($late -join ",`r`n")).Replace('{{SVC}}', ($svc -join ",`r`n")).Replace('{{TASKS}}', ($tasks -join ",`r`n")).Replace('{{FOLDERS}}', ($folders -join ",`r`n")).Replace('{{SHARE}}', ($shareLines -join ",`r`n")).Replace('{{BARE}}', $bareTail)
    $onlySafe = 0; $hf = @{}; foreach ($l in $full.Registry, $full.RuntimeRegistry, $full.UserRegistry) { foreach ($o in $l) { $hf[(& $key $o)] = 1 } }
    foreach ($l in $safe.Registry, $safe.RuntimeRegistry, $safe.UserRegistry) { foreach ($o in $l) { if (-not $hf[(& $key $o)]) { $onlySafe++ } } }
    return @{ Offline = $offline; Script = $script
        Summary = "extreme-apply.ps1 (after OOBE): $($late.Count) registry ops, $($svc.Count) services, $($tasks.Count) tasks disabled, $($folders.Count) WU task folders removed; default-user ops kept offline: $($userExtra.Count); SetupSafe-only registry ops (not in the full plan): $onlySafe" }
}

function Invoke-OfflineRegistry([string]$M, $plan, [string]$rosData) {
    Step 'Offline registry'
    try {
        Mount-OfflineHives $M
        $svcRoot = 'HKLM\OFFLINE_SYSTEM\ControlSet001\Services'
        $before = @{}
        $sb = New-Object System.Text.StringBuilder; [void]$sb.AppendLine('Windows Registry Editor Version 5.00')
        foreach ($s in (Get-OfflineSubKeys $svcRoot)) {
            $v = Get-OfflineDword "$svcRoot\$s" 'Start'
            if ($null -ne $v) { $before[$s] = $v; [void]$sb.AppendLine(''); [void]$sb.AppendLine("[HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\$s]"); [void]$sb.AppendLine(('"Start"=dword:{0:x8}' -f $v)) }
        }
        Set-Content "$rosData\windows-default-services.reg" $sb.ToString() -Encoding Unicode

        $stats = @{ ok = 0; absent = 0; fail = 0 }
        $all = New-Object System.Collections.Generic.List[object]
        foreach ($src in $plan.Registry, $plan.RuntimeRegistry, $plan.UserRegistry, (Get-BrandingRegOps $VersionText $UserName)) { foreach ($o in $src) { $all.Add($o) } }
        $manual = @(
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_DEFAULT\Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}\InprocServer32'; Name = '(Default)'; Type = 'REG_SZ'; Data = ''; Source = 'classic-menu.yml' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'delete'; Path = 'HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Run'; Name = 'OneDriveSetup'; Type = ''; Data = ''; Source = 'onedrive.yml' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_DEFAULT\Control Panel\Desktop'; Name = 'JPEGImportQuality'; Type = 'REG_DWORD'; Data = '100'; Source = 'branding: sharp wallpaper' }
            $(if ($true) {
                $dk = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Active Setup\Installed Components\ReimaginedOS-DesktopOrder'
                foreach ($v in @(@('(Default)', 'REG_SZ', 'ReimaginedOS desktop order'), @('StubPath', 'REG_EXPAND_SZ', '"%SystemRoot%\ReimaginedOS\Helpers\reimaginedos_deskorder.exe" --spawn'),
                        @('Version', 'REG_SZ', '1,0,0,0'), @('IsInstalled', 'REG_DWORD', '1'))) {
                    [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = $dk; Name = $v[0]; Type = $v[1]; Data = $v[2]; Source = 'desktop: links under the Recycle Bin (Active Setup)' }
                }
            })
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\OOBE'; Name = 'DisablePrivacyExperience'; Type = 'REG_DWORD'; Data = '1'; Source = 'brief' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\ReimaginedOS'; Name = 'Edition'; Type = 'REG_SZ'; Data = $Kind; Source = 'edition marker (ToolBox)' }
            if ($Extreme -and -not $Bare) { [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\Taskmgr.exe'; Name = 'Debugger'; Type = 'REG_SZ'; Data = 'C:\Windows\ReimaginedOS\Apps\reimaginedos_taskmgr.exe'; Source = 'ReimaginedOS Task Manager (Extreme)' } }
            $(if ($Extreme -and -not $Bare) {
                $sc = 'HKLM\OFFLINE_SOFTWARE\Classes\ms-screenclip'
                foreach ($v in @(@($sc, '(Default)', 'URL:ms-screenclip'), @($sc, 'URL Protocol', ''), @("$sc\DefaultIcon", '(Default)', 'C:\Windows\ReimaginedOS\Apps\reimaginedos_snip.exe,0'),
                        @("$sc\shell\open\command", '(Default)', '"C:\Windows\ReimaginedOS\Apps\reimaginedos_snip.exe" "%1"'))) {
                    [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = $v[0]; Name = $v[1]; Type = 'REG_SZ'; Data = $v[2]; Source = 'ReimaginedOS Snip (Extreme)' }
                }
            })
            if ($Extreme -and -not $Bare) { [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\calc.exe'; Name = 'Debugger'; Type = 'REG_SZ'; Data = 'C:\Windows\ReimaginedOS\Apps\reimaginedos_calc.exe'; Source = 'ReimaginedOS Calculator (Extreme)' } }
            if ($Extreme -and -not $Bare) { [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'; Name = 'DisabledHotkeys'; Type = 'REG_SZ'; Data = 'ESQ'; Source = 'ReimaginedOS Shell hotkeys (Extreme)' } }
            if ($Extreme -and -not $Bare) { [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\ReimaginedOS'; Name = 'Shell'; Type = 'REG_EXPAND_SZ'; Data = '%SystemRoot%\ReimaginedOS\Shell\reimaginedos_shell.exe'; Source = 'ReimaginedOS Shell (Extreme)' } }
            if ($Extreme -and -not $Bare) { [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_DEFAULT\Software\ReimaginedOS\Shell'; Name = 'TaskbarStatus'; Type = 'REG_DWORD'; Data = '0'; Source = 'ReimaginedOS Shell taskbar (Extreme)' } }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Windows\CurrentVersion\ReserveManager'; Name = 'ShippedWithReserves'; Type = 'REG_DWORD'; Data = '0'; Source = 'brief' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SYSTEM\ControlSet001\Control\Session Manager\Environment'; Name = 'DOTNET_CLI_TELEMETRY_OPTOUT'; Type = 'REG_SZ'; Data = '1'; Source = 'telemetry-hardening.yml' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SYSTEM\ControlSet001\Control\FileSystem'; Name = 'NtfsDisable8dot3NameCreation'; Type = 'REG_DWORD'; Data = '1'; Source = 'kernel-shell.yml' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SYSTEM\ControlSet001\Control\FileSystem'; Name = 'NtfsDisableLastAccessUpdate'; Type = 'REG_DWORD'; Data = '0x80000001'; Source = 'boot-shutdown-speed.yml' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Microsoft\EdgeUpdate'; Name = 'DoNotUpdateToEdgeWithChromium'; Type = 'REG_DWORD'; Data = '1'; Source = 'brief' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\EdgeUpdate'; Name = 'Install{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}'; Type = 'REG_DWORD'; Data = '0'; Source = 'brief' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\EdgeUpdate'; Name = 'Install{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'; Type = 'REG_DWORD'; Data = '1'; Source = 'brief (WebView2 allowed)' }
            [pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge'; Name = ''; Type = ''; Data = ''; Source = 'edge files removed' }
            [pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft Edge Update'; Name = ''; Type = ''; Data = ''; Source = 'edge files removed' }
            [pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\Microsoft EdgeWebView'; Name = ''; Type = ''; Data = ''; Source = 'webview2 files removed' }
            [pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\Clients\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'; Name = ''; Type = ''; Data = ''; Source = 'webview2 files removed' }
            [pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate\ClientState\{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'; Name = ''; Type = ''; Data = ''; Source = 'webview2 files removed' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'NoAutoUpdate'; Type = 'REG_DWORD'; Data = '0'; Source = 'manual updates (updates.yml disable-wu subset)' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'AUOptions'; Type = 'REG_DWORD'; Data = '2'; Source = 'manual updates (updates.yml disable-wu subset)' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'AutoInstallMinorUpdates'; Type = 'REG_DWORD'; Data = '0'; Source = 'manual updates (updates.yml disable-wu subset)' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU'; Name = 'NoAutoRebootWithLoggedOnUsers'; Type = 'REG_DWORD'; Data = '1'; Source = 'manual updates (updates.yml disable-wu subset)' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SYSTEM\ControlSet001\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules'; Name = 'ReimaginedOS-OOBE-NoUpdates'; Type = 'REG_SZ'
                Data = 'v2.10|Action=Block|Active=TRUE|Dir=Out|Protocol=6|RPort=80|RPort=443|Name=ReimaginedOS - no updates during setup|Desc=Deleted at first boot by ProgramData\ReimaginedOS\Scripts\firstboot.ps1|'; Source = 'manual updates: skip OOBE update' }
            if ($Late) { [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SYSTEM\ControlSet001\Services\NlaSvc\Parameters\Internet'; Name = 'EnableActiveProbing'; Type = 'REG_DWORD'; Data = '0'; Source = 'skip OOBE update check (until the first desktop)' } }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\EdgeUpdate'; Name = 'Install{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'; Type = 'REG_DWORD'; Data = '1'; Source = 'quality: allow WebView2 runtime install' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\EdgeUpdate'; Name = 'Update{F3017226-FE2A-4295-8BDF-00C3A9A7E4C5}'; Type = 'REG_DWORD'; Data = '1'; Source = 'quality: allow WebView2 runtime updates' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SYSTEM\ControlSet001\Services\whesvc'; Name = 'Start'; Type = 'REG_DWORD'; Data = '4'; Source = 'idle processes: whesvc' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Windows\CurrentVersion\Run'; Name = 'SecurityHealth'; Type = ''; Data = ''; Source = 'idle processes: Defender tray icon' }
            [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows Defender\Signature Updates'; Name = 'SignatureUpdateInterval'; Type = 'REG_DWORD'; Data = '8'; Source = 'defender definitions with manual WU' }
        )
        foreach ($a in $DeprovisionSystemApps) {
            $manual += [pscustomobject]@{ Kind = 'regkey'; Op = 'add'; Path = "HKLM\OFFLINE_SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\Deprovisioned\$a"; Name = ''; Type = ''; Data = ''; Source = 'deprovision system app' }
        }
        if ($Bare) {
            foreach ($v in @(
                    @('HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\Personalization', 'NoLockScreen', '1'),
                    @('HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\Windows Search', 'DisableSearch', '1'),
                    @('HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Search', 'SearchboxTaskbarMode', '0'),
                    @('HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'ShowTaskViewButton', '0'),
                    @('HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'TaskbarMn', '0'),
                    @('HKLM\OFFLINE_DEFAULT\Control Panel\Keyboard', 'PrintScreenKeyForSnippingEnabled', '0'))) {
                $manual += [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = $v[0]; Name = $v[1]; Type = 'REG_DWORD'; Data = $v[2]; Source = 'Baremetal desktop' }
            }
        }
        if ($Extreme -and -not $Bare) {
            $manual += [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_SOFTWARE\Policies\Microsoft\Windows\Windows Search'; Name = 'SearchOnTaskbarMode'; Type = 'REG_DWORD'; Data = '0'; Source = 'Extreme: no taskbar search box' }
        }
        if ($Custom) {
            if (Has 'keep-edge') { $manual = @($manual | Where-Object { $_.Path -notlike '*Edge*' }) }
            if (Has 'new-menu') { foreach ($o in $all.ToArray()) { if ($o.Path -like '*{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}*') { [void]$all.Remove($o) } }; $manual = @($manual | Where-Object { $_.Path -notlike '*{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}*' }) }
            if ((Has 'no-links') -and (Has 'no-toolbox')) { $manual = @($manual | Where-Object { $_.Path -notlike '*ReimaginedOS-DesktopOrder' }) }
            $own = @(@('HKLM\OFFLINE_SOFTWARE\ReimaginedOS', 'Custom', 'REG_DWORD', '1'), @('HKLM\OFFLINE_SOFTWARE\ReimaginedOS', 'CustomOptions', 'REG_SZ', ($Picked -join ',')))
            $look = 'HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
            if (Has 'light') { $own += , @($look, 'AppsUseLightTheme', 'REG_DWORD', '1'); $own += , @($look, 'SystemUsesLightTheme', 'REG_DWORD', '1') }
            if (Has 'taskbar-left') { $own += , @('HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced', 'TaskbarAl', 'REG_DWORD', '0') }
            if (Has 'no-transparency') { $own += , @($look, 'EnableTransparency', 'REG_DWORD', '0') }
            foreach ($v in $own) { $manual += [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = $v[0]; Name = $v[1]; Type = $v[2]; Data = $v[3]; Source = 'Custom ISO' } }
            foreach ($n in 'SupportHours', 'SupportURL') { $manual += [pscustomobject]@{ Kind = 'regval'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Windows\CurrentVersion\OEMInformation'; Name = $n; Type = ''; Data = ''; Source = 'Custom ISO: no support' } }
        }
        if (-not (Has 'keep-edge')) { $manual += [pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = 'HKLM\OFFLINE_SOFTWARE\Classes\MSEdgeHTM'; Name = ''; Type = ''; Data = ''; Source = 'web links: Edge is not installed' } }
        foreach ($o in $manual) { $all.Add($o) }
        if (Has 'keep-gamebar') {
            $gameOff = '\\AllowGameDVR\|value$', '\\Policies\\Microsoft\\Windows\\GameDVR\|AllowGameDVR$', '\\CurrentVersion\\GameDVR\|(App|Audio|Cursor)CaptureEnabled$', '\\GameBar\|AppCaptureEnabled$', '\\GameConfigStore\|GameDVR_Enabled$', 'GameBar\.PresenceServer\.Internal\.PresenceWriter\|ActivationType$' -join '|'
            $rest = New-Object System.Collections.Generic.List[object]
            foreach ($o in $all) { if ("$($o.Path)|$($o.Name)" -notmatch $gameOff) { $rest.Add($o) } }
            Note "Game Bar: $($all.Count - $rest.Count) settings that turn it off left out"
            $all = $rest
        }
        if ($Win10) {
            $startKey = '^HKLM\\OFFLINE_DEFAULT\\Software\\Microsoft\\Windows\\CurrentVersion\\Start(\\|$)'
            $rest = New-Object System.Collections.Generic.List[object]
            foreach ($o in $all) { if ($o.Path -notmatch $startKey) { $rest.Add($o) } }
            Note "Windows 10 Start: $($all.Count - $rest.Count) Windows 11 settings left out"
            $all = $rest
        }

        $userClasses = @($all | Where-Object { $_.Path -match '^HKLM\\OFFLINE_DEFAULT\\Software\\Classes\\' })
        if ($userClasses.Count) {
            $rest = New-Object System.Collections.Generic.List[object]
            foreach ($o in $all) { if ($o.Path -notmatch '^HKLM\\OFFLINE_DEFAULT\\Software\\Classes\\') { $rest.Add($o) } }
            $all = $rest
            $reg = New-Object System.Text.StringBuilder; [void]$reg.AppendLine('Windows Registry Editor Version 5.00')
            foreach ($u in $userClasses) {
                $key = 'HKEY_CURRENT_USER' + $u.Path.Substring('HKLM\OFFLINE_DEFAULT'.Length)
                [void]$reg.AppendLine(''); [void]$reg.AppendLine("[$key]")
                if ($u.Kind -eq 'regval' -and $u.Op -eq 'add') {
                    $n = if ($u.Name -eq '(Default)' -or $u.Name -eq '') { '@' } else { '"' + $u.Name.Replace('\', '\\').Replace('"', '\"') + '"' }
                    $v = switch -regex ($u.Type) {
                        'DWORD' { 'dword:{0:x8}' -f [uint32]$(if ("$($u.Data)" -match '^0x') { [Convert]::ToUInt32("$($u.Data)".Substring(2), 16) } else { [uint32]"0$($u.Data)" }) }
                        default { '"' + "$($u.Data)".Replace('\', '\\').Replace('"', '\"') + '"' }
                    }
                    [void]$reg.AppendLine("$n=$v")
                }
            }
            Set-Content "$rosData\Scripts\user-classes.reg" $reg.ToString() -Encoding Unicode
            $as = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Active Setup\Installed Components\{7B3E2F51-9C2A-4E7B-8F0D-52A6C1E00A05}'
            foreach ($v in @(@('(Default)', 'REG_SZ', 'ReimaginedOS user settings'), @('StubPath', 'REG_EXPAND_SZ', 'reg.exe import "%ProgramData%\ReimaginedOS\Scripts\user-classes.reg"'),
                    @('Version', 'REG_SZ', '1,0,0,0'), @('IsInstalled', 'REG_DWORD', '1'))) {
                $all.Add([pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = $as; Name = $v[0]; Type = $v[1]; Data = $v[2]; Source = 'user classes via Active Setup' })
            }
            Note "per-user Software\Classes: $($userClasses.Count) values via Active Setup (ProgramData\ReimaginedOS\Scripts\user-classes.reg)"
        }

        if ($UserLocale -and $UserLocale -ne $SetupLocale) {
            $as = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Active Setup\Installed Components\ReimaginedOS-Region'
            $run = "powershell.exe -NoProfile -WindowStyle Hidden -Command `"Set-Culture '$UserLocale'; Set-WinHomeLocation ([Globalization.RegionInfo]'$UserLocale').GeoId`""
            foreach ($v in @(@('(Default)', 'REG_SZ', 'ReimaginedOS region'), @('StubPath', 'REG_SZ', $run), @('Version', 'REG_SZ', '1,0,0,0'), @('IsInstalled', 'REG_DWORD', '1'))) {
                $all.Add([pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = $as; Name = $v[0]; Type = $v[1]; Data = $v[2]; Source = 'region format from this PC' })
            }
            Note "region format $($UserLocale): Windows Setup gets $SetupLocale, every account switches at its first sign-in"
        }

        $failLog = New-Object System.Collections.Generic.List[string]
        foreach ($op in $all) {
            try { $r = Invoke-OfflineRegOp $op; if ($r -eq 'ok') { $stats.ok++ } elseif ($r -eq 'absent') { $stats.absent++ } else { $stats.fail++; $failLog.Add("$r  $($op.Path)\$($op.Name)  [$($op.Source)]") } }
            catch { if ($_.Exception.Message -like 'ABORT*') { throw }; $stats.fail++; $failLog.Add("$($_.Exception.Message)  [$($op.Source)]") }
        }
        Note "registry ops: $($all.Count) total, $($stats.ok) applied, $($stats.absent) already absent, $($stats.fail) failed"
        Set-Content "$($P.Logs)\registry-failures.txt" -Value @($failLog.ToArray()) -Encoding utf8

        $svcNames = Get-OfflineSubKeys $svcRoot
        $changed = 0; $missing = New-Object System.Collections.Generic.List[string]
        foreach ($s in ($plan.Services | Where-Object Op -eq 'change')) {
            $targets = @($svcNames | Where-Object { $_ -like $s.Name })
            if (-not $targets) { $missing.Add($s.Name); continue }
            foreach ($t in $targets) { Set-OfflineValue "$svcRoot\$t" 'Start' 'REG_DWORD' ([string]$s.Startup); $changed++ }
        }
        foreach ($h in $HealServices.Keys) {
            foreach ($t in @($svcNames | Where-Object { $_ -eq $h })) {
                if ((Get-OfflineDword "$svcRoot\$t" 'Start') -eq 4 -and $before.ContainsKey($t) -and $before[$t] -ne 4) { Set-OfflineValue "$svcRoot\$t" 'Start' 'REG_DWORD' ([string]$before[$t]); Note "service healed: $t" }
            }
        }
        Note "services: $changed start values changed; not present in this build: $($missing -join ', ')"
        if ($NoDefender) { Invoke-ExtremeRegistry $M $svcRoot $before }
        $split = 0
        foreach ($s in $svcNames) {
            if ($s -match 'Xbl|Xbox|xbgm|GamingServices|GameInput|XboxGipSvc' -or $NeverSplit -contains $s) { continue }
            $v = Get-OfflineDword "$svcRoot\$s" 'Start'
            if ($null -ne $v -and $v -ne 4) { Set-OfflineValue "$svcRoot\$s" 'SvcHostSplitDisable' 'REG_DWORD' '1'; $split++ }
        }
        Set-OfflineValue 'HKLM\OFFLINE_SYSTEM\ControlSet001\Control' 'SvcHostSplitThresholdInKB' 'REG_DWORD' '4294967295'
        Note "svchost split disabled on $split services, SvcHostSplitThresholdInKB=0xFFFFFFFF"
    } finally {
        Dismount-OfflineHives
    }
}

function Invoke-ExtremeRegistry([string]$M, [string]$svcRoot, [hashtable]$before) {
    Step 'Extreme: Defender'
    $del = @($DefenderServicesDelete | Where-Object { (Remove-OfflineKey "$svcRoot\$_") -eq 0 })
    foreach ($s in $DefenderDriversOffline) { if (Test-OfflineKey "$svcRoot\$s") { Set-OfflineValue "$svcRoot\$s" 'Start' 'REG_DWORD' '4' } }
    Note "Extreme: Defender services deleted: $($del -join ', '); disabled after OOBE: $(($DefenderServicesOff + @(if ($Extreme) { $ExtremeServicesOff })) -join ', ')"
    $S = 'HKLM\OFFLINE_SOFTWARE'
    $ops = @(
        @("$S\Policies\Microsoft\Windows\System", 'EnableSmartScreen', 'REG_DWORD', '0'),
        @("$S\Microsoft\Windows\CurrentVersion\Explorer", 'SmartScreenEnabled', 'REG_SZ', 'Off'),
        @('HKLM\OFFLINE_DEFAULT\Software\Microsoft\Windows\CurrentVersion\AppHost', 'EnableWebContentEvaluation', 'REG_DWORD', '0'),
        @("$S\Policies\Microsoft\Windows Defender Security Center\Notifications", 'DisableNotifications', 'REG_DWORD', '1'),
        @("$S\Microsoft\Windows\CurrentVersion\Run", 'SecurityHealth', '', $null),
        @("$S\Policies\Microsoft\Windows Defender\Signature Updates", 'SignatureUpdateInterval', '', $null),
        @("$S\ReimaginedOS", 'Edition', 'REG_SZ', $Kind)
    )
    foreach ($o in $ops) { if ($null -eq $o[3]) { $null = Remove-OfflineValue $o[0] $o[1] } else { Set-OfflineValue $o[0] $o[1] $o[2] $o[3] } }
    foreach ($k in '*', 'Directory', 'Drive') { $null = Remove-OfflineKey "$S\Classes\$k\shellex\ContextMenuHandlers\EPP" }
    $pv = "$S\Microsoft\Windows\CurrentVersion\Policies\Explorer"
    $cur = Get-OfflineString $pv 'SettingsPageVisibility'
    $new = if ([string]::IsNullOrWhiteSpace($cur)) { 'hide:windowsdefender' } elseif ($cur -notmatch 'windowsdefender') { "$cur;windowsdefender" } else { $cur }
    Set-OfflineValue $pv 'SettingsPageVisibility' 'REG_SZ' $new
    $tasks = 0; foreach ($f in $ExtremeTaskFolders) { $tasks += Remove-OfflineTaskFolder $M $f }
    Note "Extreme: $tasks scheduled tasks removed ($($ExtremeTaskFolders -join ', ')); SmartScreen off; Settings: $new"
    if (-not $Extreme) { return }
    $cls = "$S\Classes"
    if (-not $Bare) {
    $viewer = '%SystemRoot%\ReimaginedOS\Apps\reimaginedos_viewer.exe'
    $cmd = "`"$viewer`" `"%1`""
    Set-OfflineValue "$cls\ReimaginedOS.Image" '(Default)' 'REG_SZ' 'Image'
    Set-OfflineValue "$cls\ReimaginedOS.Image\DefaultIcon" '(Default)' 'REG_EXPAND_SZ' '%SystemRoot%\System32\imageres.dll,-72'
    Set-OfflineValue "$cls\ReimaginedOS.Image\Application" 'ApplicationName' 'REG_SZ' 'Image Viewer'
    Set-OfflineValue "$cls\ReimaginedOS.Image\Application" 'ApplicationCompany' 'REG_SZ' 'ReimaginedOS'
    Set-OfflineValue "$cls\ReimaginedOS.Image\Application" 'ApplicationIcon' 'REG_EXPAND_SZ' "$viewer,0"
    Set-OfflineValue "$cls\ReimaginedOS.Image\shell" '(Default)' 'REG_SZ' 'open'
    Set-OfflineValue "$cls\ReimaginedOS.Image\shell\open\command" '(Default)' 'REG_EXPAND_SZ' $cmd
    Set-OfflineValue "$cls\Applications\reimaginedos_viewer.exe" 'FriendlyAppName' 'REG_SZ' 'Image Viewer'
    Set-OfflineValue "$cls\Applications\reimaginedos_viewer.exe\shell\open\command" '(Default)' 'REG_EXPAND_SZ' $cmd
    foreach ($t in 'txtfile', 'inifile', 'inffile') { Set-OfflineValue "$cls\$t\shell\open\command" '(Default)' 'REG_EXPAND_SZ' '"%SystemRoot%\ReimaginedOS\Apps\reimaginedos_notepad.exe" "%1"' }
    Set-OfflineValue "$S\Policies\Microsoft\Windows\Explorer" 'NoNewAppAlert' 'REG_DWORD' '1'
    $capKey = "$S\ReimaginedOS\ImageViewer\Capabilities"
    Set-OfflineValue $capKey 'ApplicationName' 'REG_SZ' 'Image Viewer'
    Set-OfflineValue $capKey 'ApplicationDescription' 'REG_SZ' 'ReimaginedOS Image Viewer'
    Set-OfflineValue "$S\RegisteredApplications" 'ReimaginedOS Image Viewer' 'REG_SZ' 'Software\ReimaginedOS\ImageViewer\Capabilities'
    foreach ($e in $ExtremeImageTypes) {
        Set-OfflineValue "$capKey\FileAssociations" $e 'REG_SZ' 'ReimaginedOS.Image'
        Set-OfflineValue "$cls\Applications\reimaginedos_viewer.exe\SupportedTypes" $e 'REG_SZ' ''
        Set-OfflineValue "$cls\$e\OpenWithProgids" 'ReimaginedOS.Image' 'REG_NONE' ''
    }
    }
    $ext = $PhotoViewerTypes
    $cap = "$S\Microsoft\Windows Photo Viewer\Capabilities\FileAssociations"
    foreach ($t in ($ext.Values | Sort-Object -Unique)) {
        $pid_ = "PhotoViewer.FileAssoc.$t"
        if ($t -ne 'Tiff') {
            Set-OfflineValue "$cls\$pid_" '(Default)' 'REG_SZ' "$t image"
            Set-OfflineValue "$cls\$pid_" 'FriendlyTypeName' 'REG_EXPAND_SZ' '@%ProgramFiles%\Windows Photo Viewer\PhotoViewer.dll,-3043'
            Set-OfflineValue "$cls\$pid_\DefaultIcon" '(Default)' 'REG_SZ' '%SystemRoot%\System32\imageres.dll,-72'
            Set-OfflineValue "$cls\$pid_\shell\open" 'MuiVerb' 'REG_EXPAND_SZ' '@%ProgramFiles%\Windows Photo Viewer\photoviewer.dll,-3043'
            Set-OfflineValue "$cls\$pid_\shell\open\command" '(Default)' 'REG_EXPAND_SZ' '%SystemRoot%\System32\rundll32.exe "%ProgramFiles%\Windows Photo Viewer\PhotoViewer.dll", ImageView_Fullscreen %1'
            Set-OfflineValue "$cls\$pid_\shell\open\DropTarget" 'Clsid' 'REG_SZ' '{FFE2A43C-56B9-4bf5-9A79-CC6D4285608A}'
        }
    }
    foreach ($e in $ext.Keys) {
        Set-OfflineValue $cap $e 'REG_SZ' "PhotoViewer.FileAssoc.$($ext[$e])"
        Set-OfflineValue "$cls\$e\OpenWithProgids" "PhotoViewer.FileAssoc.$($ext[$e])" 'REG_NONE' ''
    }
    Note 'Extreme: ReimaginedOS Image Viewer registered (ProgID ReimaginedOS.Image, Default apps); Windows Photo Viewer kept for Open with'
    if ($Bare) { Invoke-BareSvchost $S $svcRoot }
}

$BareSvchostGroups = [ordered]@{ 'gpsvc' = 'netsvcs'; 'ProfSvc' = 'netsvcs'; 'SENS' = 'netsvcs'; 'EventSystem' = 'LocalService'; 'WinHttpAutoProxySvc' = 'LocalServiceNetworkRestricted' }
function Invoke-BareSvchost([string]$S, [string]$svcRoot) {
    $hostKey = "$S\Microsoft\Windows NT\CurrentVersion\Svchost"
    $moved = @()
    foreach ($svc in $BareSvchostGroups.Keys) {
        $g = $BareSvchostGroups[$svc]
        $img = Get-OfflineString "$svcRoot\$svc" 'ImagePath'
        if (-not $img -or $img -notmatch 'svchost\.exe -k (\S+)') { Note "Baremetal svchost: $svc not found / not a svchost service"; continue }
        if ($Matches[1] -ne $g) {
            $t = 0; $raw = [RosReg]::GetValue((Assert-OfflinePath $hostKey), $g, [ref]$t)
            $list = if ($raw) { @(([Text.Encoding]::Unicode.GetString($raw).TrimEnd([char]0)) -split [char]0 | Where-Object { $_ }) } else { @() }
            if (-not $list) { Note "Baremetal svchost: group $g has no service list, $svc left alone"; continue }
            if ($list -notcontains $svc) { Set-OfflineValue $hostKey $g 'REG_MULTI_SZ' ((@($list) + $svc) -join "`n") }
            Set-OfflineValue "$svcRoot\$svc" 'ImagePath' 'REG_EXPAND_SZ' "%SystemRoot%\system32\svchost.exe -k $g -p"
        }
        if ((Get-OfflineDword "$svcRoot\$svc" 'Type') -eq 0x10) { Set-OfflineValue "$svcRoot\$svc" 'Type' 'REG_DWORD' '32' }
        $moved += "$svc>$g"
    }
    Set-OfflineValue "$S\Microsoft\Windows NT\CurrentVersion\Image File Execution Options\smartscreen.exe" 'Debugger' 'REG_SZ' '%SYSTEMROOT%\System32\taskkill.exe'
    Note "Baremetal svchost groups: $($moved -join ', '); smartscreen.exe blocked"
}

function Invoke-Commit {
    Step 'Commit and export'
    if (Test-Mounted $P.Mount) { Dism @('/Unmount-Image', "/MountDir:$($P.Mount)", '/Commit') }
    New-Item -ItemType Directory -Force "$($P.Work)\esd", "$($P.Work)\final" | Out-Null
    if ($InstallFormat -ne 'Wim') {
        Remove-Item "$($P.Work)\esd\install.esd" -ErrorAction SilentlyContinue
        if ($Bare) {
            Invoke-Native $P.Wimlib @('export', "$($P.Wim)\install.wim", '1', "$($P.Work)\esd\install.esd", '--solid', '--compress=LZMS:100', "--threads=$(if ((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB -lt 5GB) { 2 } else { 4 })", '--check')
            Invoke-Native $P.Wimlib @('verify', "$($P.Work)\esd\install.esd")
        } elseif ((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory * 1KB -lt 10GB) {
            Invoke-Native $P.Wimlib @('export', "$($P.Wim)\install.wim", '1', "$($P.Work)\esd\install.esd", '--solid', '--compress=LZMS:50', '--threads=2', '--check')
            Invoke-Native $P.Wimlib @('verify', "$($P.Work)\esd\install.esd")
        } else {
            Dism @('/Export-Image', "/SourceImageFile:$($P.Wim)\install.wim", '/SourceIndex:1', "/DestinationImageFile:$($P.Work)\esd\install.esd", '/Compress:recovery', '/CheckIntegrity')
        }
        Note ("install.esd: {0:N2} GB" -f ((Get-Item "$($P.Work)\esd\install.esd").Length / 1GB))
    }
    if ($InstallFormat -ne 'Esd') {
        Remove-Item "$($P.Work)\final\install.wim" -ErrorAction SilentlyContinue
        Invoke-Native $P.Wimlib @('export', "$($P.Wim)\install.wim", '1', "$($P.Work)\final\install.wim", '--compress=LZX:100', '--recompress', '--check')
        Invoke-Native $P.Wimlib @('verify', "$($P.Work)\final\install.wim")
        Note ("install.wim: {0:N2} GB" -f ((Get-Item "$($P.Work)\final\install.wim").Length / 1GB))
    }
}
function Get-Formats { if ($InstallFormat -eq 'Both') { 'Esd', 'Wim' } else { $InstallFormat } }

function Invoke-Boot {
    Step 'boot.wim'
    if (Test-Mounted $P.MountBoot) { Dism @('/Unmount-Image', "/MountDir:$($P.MountBoot)", '/Discard') }
    Remove-Item "$($P.Wim)\boot-setup.wim", "$($P.Wim)\boot.wim" -ErrorAction SilentlyContinue
    Dism @('/Export-Image', "/SourceImageFile:$($P.Iso)\sources\boot.wim", '/SourceIndex:2', "/DestinationImageFile:$($P.Wim)\boot-setup.wim", '/Compress:max', '/Bootable')
    New-Item -ItemType Directory -Force $P.MountBoot | Out-Null
    try {
        Dism @('/Mount-Image', "/ImageFile:$($P.Wim)\boot-setup.wim", '/Index:1', "/MountDir:$($P.MountBoot)")
        if (-not (Test-Path "$($P.Brand)\setup\background.bmp")) { Copy-Branding }
        foreach ($rel in 'sources\background.bmp', 'Windows\System32\setup.bmp') {
            $dst = Join-Path $P.MountBoot $rel
            Grant-ImageAccess $dst
            Copy-Item "$($P.Brand)\setup\background.bmp" $dst -Force
        }
        $splashExe = "$($P.Splash)\rossplash.exe"
        if (Test-Path $splashExe) {
            $splashBmp = "$($P.Brand)\setup\rossplash.bmp"
            Copy-Item $splashExe, $splashBmp "$($P.MountBoot)\sources\" -Force
            $notice = ''
            if ($Extreme -or $Custom) {
                $noticeExe = "$($P.Splash)\rosnotice.exe"
                if (-not (Test-Path $noticeExe)) { throw "rosnotice.exe missing" }
                Copy-Item $noticeExe "$($P.MountBoot)\sources\" -Force
                $notice = "%SYSTEMDRIVE%\sources\rosnotice.exe, $Edition$(if ($Custom -and $Extreme) { ' extreme' }) pe`r`n"
                Note "boot.wim: warning screen ($Edition) before Setup"
            }
            "[LaunchApps]`r`n%SYSTEMDRIVE%\sources\rossplash.exe`r`n$notice%SYSTEMDRIVE%\setup.exe`r`n" |
                Set-Content "$($P.MountBoot)\Windows\System32\winpeshl.ini" -Encoding ascii
            Note "boot.wim: ReimaginedOS splash ($Label, made by cr1mix) before Setup"
        } else { Note 'boot.wim: splash skipped' }
        if ($PcDrivers -or $DriverFolder) { Add-SetupDrivers $P.MountBoot }
        Remove-PePackages $P.MountBoot $(if ($Bare) { $PeTrimBare } else { $PeTrimCommon }) 'boot.wim'
        try { Dism @("/Image:$($P.MountBoot)", '/Cleanup-Image', '/StartComponentCleanup', '/ResetBase') | Out-Null }
        catch { Note 'boot.wim: component cleanup not applicable' }
        if (Test-UupFolder $SourceIso) {
            Add-Type -AssemblyName System.Drawing
            $dst = "$($P.MountBoot)\Windows\System32\winre.jpg"
            Grant-ImageAccess $dst
            Remove-Item -LiteralPath $dst -Force -ErrorAction SilentlyContinue
            $picture = [Drawing.Image]::FromFile("$($P.Brand)\setup\background.bmp")
            try { $picture.Save($dst, [Drawing.Imaging.ImageFormat]::Jpeg) } finally { $picture.Dispose() }
        }
        Dism @('/Unmount-Image', "/MountDir:$($P.MountBoot)", '/Commit')
    } catch {
        if (Test-Mounted $P.MountBoot) { & dism.exe /Unmount-Image /MountDir:$($P.MountBoot) /Discard | Out-Null }
        throw
    }
    if ($Bare) {
        $sxsAll = @(& $P.Wimlib dir "$($P.Wim)\boot-setup.wim" 1 '--path=\Windows\WinSxS' 2>$null)
        $sxs = @($sxsAll | Where-Object { $_ -match '^\\Windows\\WinSxS\\(x86|wow64)_[^\\]+$' })
        $cmds = @('delete --force --recursive /Windows/SysWOW64') + @($sxs | ForEach-Object { 'delete --force --recursive "' + ($_ -replace '\\', '/') + '"' })
        foreach ($f in 'SetupPrep.exe', 'SetupHost.exe', 'MediaSetupUIMgr.dll', 'SetupMgr.dll', 'SetupCore.dll', 'SetupPlatform.exe', 'SetupPlatform.dll', 'SetupPlatform.cfg') {
            $cmds += "delete --force /sources/$f"; $cmds += "delete --force /sources/en-US/$f.mui"
        }
        $wiz = "$($P.Work)\spwiz"; if (Test-Path $wiz) { Remove-Item $wiz -Recurse -Force }
        Invoke-Native $P.Wimlib @('extract', "$($P.Wim)\boot-setup.wim", '1', '/sources/spwizimg.dll', "--dest-dir=$wiz", '--no-acls')
        Set-SetupWizardBackground "$wiz\spwizimg.dll" "$($P.BrandSrc)\setup\setup-bg.png"
        $cmds += 'add "' + "$wiz\spwizimg.dll" + '" /sources/spwizimg.dll'
        $cmds += 'delete --force --recursive /Windows/Boot/PXE', 'delete --force --recursive /Windows/Boot/DVD', 'delete --force --recursive /Windows/Boot/Fonts_EX'
        $cjk = @(& $P.Wimlib dir "$($P.Wim)\boot-setup.wim" 1 '--path=\Windows\Boot\Fonts' 2>$null | Where-Object { $_ -match '\\(chs|cht|jpn|kor|malgun|meiryo|msjh|msyh)_[^\\]+$' })
        $cmds += @($cjk | ForEach-Object { 'delete --force "' + ($_ -replace '\\', '/') + '"' })
        $deltas = @($sxsAll | Where-Object { $_ -match '^\\Windows\\WinSxS\\(amd64|msil)_[^\\]+\\(r|f|n)$' })
        $cmds += @($deltas | ForEach-Object { 'delete --force --recursive "' + ($_ -replace '\\', '/') + '"' })
        $cf = "$($P.Work)\boot-trim.txt"; Set-Content $cf $cmds -Encoding ascii
        Get-Content $cf | & $P.Wimlib update "$($P.Wim)\boot-setup.wim" 1
        if ($LASTEXITCODE -ne 0) { throw "wimlib update (boot.wim trim) failed: $LASTEXITCODE" }
        Note "boot.wim (Baremetal): classic Setup (ConX Setup removed), SysWOW64 and $($sxs.Count) x86/wow64 WinSxS folders, $($deltas.Count) WinSxS delta folders, PXE/DVD/CJK boot files removed"
    } elseif ($Win10) {
        $wiz = "$($P.Work)\spwiz"; if (Test-Path $wiz) { Remove-Item $wiz -Recurse -Force }
        Invoke-Native $P.Wimlib @('extract', "$($P.Wim)\boot-setup.wim", '1', '/sources/spwizimg.dll', "--dest-dir=$wiz", '--no-acls')
        Set-SetupWizardBackground "$wiz\spwizimg.dll" "$($P.Brand)\setup\background.bmp"
        Invoke-Wimlib-Update "$($P.Wim)\boot-setup.wim" 1 @("add '$wiz\spwizimg.dll' '\sources\spwizimg.dll'")
        Note 'boot.wim: ReimaginedOS background in Windows 10 Setup'
    }
    Invoke-Native $P.Wimlib @('export', "$($P.Wim)\boot-setup.wim", '1', "$($P.Wim)\boot.wim", '--boot', '--compress=LZX:100', '--recompress')
    Note ("boot.wim: Setup image only, branded background, {0:N0} MB" -f ((Get-Item "$($P.Wim)\boot.wim").Length / 1MB))
}

function Invoke-Media([string]$format = 'Esd') {
    Step 'Media tree'
    if (Test-Path $P.Media) { Remove-Item $P.Media -Recurse -Force }
    New-Item -ItemType Directory -Force $P.Media | Out-Null
    if ($Bare) {
        foreach ($d in 'boot', 'efi') { & robocopy.exe "$($P.Iso)\$d" "$($P.Media)\$d" /E /NFL /NDL /NJH /NJS /A-:R | Out-Null; if ($LASTEXITCODE -ge 8) { throw "robocopy $d failed ($LASTEXITCODE)" } }
        Copy-Item "$($P.Iso)\bootmgr", "$($P.Iso)\bootmgr.efi" $P.Media
        New-Item -ItemType Directory -Force "$($P.Media)\sources\en-us" | Out-Null
        foreach ($f in 'setup.exe', 'lang.ini', 'idwbinfo.txt', 'cversion.ini') { Copy-Item "$($P.Iso)\sources\$f" "$($P.Media)\sources\$f" }
        Copy-Item "$($P.Iso)\sources\en-us\setup.exe.mui" "$($P.Media)\sources\en-us\setup.exe.mui"
    } else {
        & robocopy.exe $P.Iso $P.Media /E /NFL /NDL /NJH /NJS /NP /R:5 /W:5 /A-:R /XF install.wim install.esd boot.wim | Out-Host
        if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE)" }
    }
    Copy-Item "$($P.Wim)\boot.wim" "$($P.Media)\sources\boot.wim"
    if ($Bare) {
        Get-ChildItem "$($P.Media)\boot\fonts", "$($P.Media)\efi\microsoft\boot\fonts" -File -ErrorAction SilentlyContinue |
            Where-Object Name -match '^(chs|cht|jpn|kor|malgun|meiryo|msjh|msyh)_' | Remove-Item -Force
    }
    if ($format -eq 'Wim') { Copy-Item "$($P.Work)\final\install.wim" "$($P.Media)\sources\install.wim" }
    else { Copy-Item "$($P.Work)\esd\install.esd" "$($P.Media)\sources\install.esd" }
    Remove-Item "$($P.Media)\setup.exe", "$($P.Media)\autorun.inf" -Force -ErrorAction SilentlyContinue
    Copy-Item "$pl\license\LICENSE.txt" "$($P.Media)\LICENSE.txt"
    Copy-Item "$pl\license\CREDITS.txt" "$($P.Media)\CREDITS.txt"
    $xml = Get-Content "$($P.Tpl)\autounattend.xml" -Raw
    $disk = ''
    if ($TestVm) {
        $disk = @'
<DiskConfiguration><Disk wcm:action="add"><DiskID>0</DiskID><WillWipeDisk>true</WillWipeDisk><CreatePartitions>
        <CreatePartition wcm:action="add"><Order>1</Order><Type>EFI</Type><Size>300</Size></CreatePartition>
        <CreatePartition wcm:action="add"><Order>2</Order><Type>MSR</Type><Size>16</Size></CreatePartition>
        <CreatePartition wcm:action="add"><Order>3</Order><Type>Primary</Type><Extend>true</Extend></CreatePartition></CreatePartitions>
        <ModifyPartitions><ModifyPartition wcm:action="add"><Order>1</Order><PartitionID>1</PartitionID><Format>FAT32</Format><Label>System</Label></ModifyPartition>
        <ModifyPartition wcm:action="add"><Order>2</Order><PartitionID>2</PartitionID></ModifyPartition>
        <ModifyPartition wcm:action="add"><Order>3</Order><PartitionID>3</PartitionID><Format>NTFS</Format><Label>ReimaginedOS</Label><Letter>C</Letter></ModifyPartition></ModifyPartitions></Disk></DiskConfiguration>
      <ImageInstall><OSImage>{{COMPACT}}<InstallTo><DiskID>0</DiskID><PartitionID>3</PartitionID></InstallTo><InstallFrom><MetaData wcm:action="add"><Key>/IMAGE/INDEX</Key><Value>1</Value></MetaData></InstallFrom></OSImage></ImageInstall>
'@
    } elseif ($Extreme) {
        $disk = '<ImageInstall><OSImage>{{COMPACT}}<WillShowUI>OnError</WillShowUI></OSImage></ImageInstall>'
    }
    $disk = $disk.Replace('{{COMPACT}}', $(if ($Extreme) { '<Compact>true</Compact>' } else { '' }))
    $xml = $xml.Replace('{{DISK_CONFIG}}', $disk).Replace('{{USERNAME}}', $UserName).Replace('{{VERSION_TEXT}}', $VersionText)
    $xml = $xml.Replace('{{INPUT}}', $(if ($InputLocale) { $InputLocale } else { 'en-US' })).Replace('{{REGION}}', $SetupLocale)
    $xml = $xml.Replace('{{TIME_ZONE}}', $(if ($TimeZone) { "<TimeZone>$([Security.SecurityElement]::Escape($TimeZone))</TimeZone>" } else { '' }))
    $null = [xml]$xml
    if ($Custom) { $xml = $xml -replace '(?m)^\s*<(SupportHours|SupportURL)>.*?</\1>\r?\n', '' }
    Set-Content "$($P.Media)\autounattend.xml" $xml -Encoding UTF8
    Note "autounattend.xml: local account '$UserName' (no password), TPM/Secure Boot/RAM checks bypassed, OOBE privacy off$(if ($TestVm) { ', TEST: wipes disk 0' })"
}

function Invoke-Iso([string]$format = 'Esd') {
    Step 'ISO'
    $ver = '0.3.0'
    $name = "ReimaginedOS-$ver-$Edition" + $(if ($format -eq 'Wim') { '-wim' }) + $(if ($TestVm) { '-vmtest' }) + '.iso'
    $efi = if ($TestVm) { 'efisys_noprompt.bin' } else { 'efisys.bin' }
    if ($OutName) { $name = $OutName }
    $out = Join-Path $P.Out $name
    Get-ChildItem $P.Media -Recurse -File -Force | Where-Object IsReadOnly | ForEach-Object { $_.IsReadOnly = $false }
    New-BootableIso $P.Media "ROS_$($Edition.ToUpper())" "$($P.Media)\boot\etfsboot.com" "$($P.Media)\efi\microsoft\boot\$efi" $out
    Write-Host "@@ISO|$out"
    Note ("ISO: $out ({0:N2} GB)" -f ((Get-Item $out).Length / 1GB))
}

function Clear-StaleMounts {
    foreach ($d in $P.MountRe, $P.Mount, $P.MountBoot) { if (Test-Mounted $d) { & dism.exe /English /Unmount-Image /MountDir:$d /Discard | Out-Null } }
    & dism.exe /English /Cleanup-Wim | Out-Null
}
function Clear-Work {
    if (-not (Test-Path -LiteralPath $marker)) { return }
    foreach ($d in $P.MountRe, $P.Mount, $P.MountBoot) { if (Test-Mounted $d) { Write-Host "still mounted, kept: $d"; return } }
    foreach ($e in 'balanced', 'extreme', 'baremetal', 'custom', 'mount', 'scratch', 'temp') {
        $d = "$ws\$e"
        if (-not (Test-Path -LiteralPath $d)) { continue }
        Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue
        if (Test-Path -LiteralPath $d) { Grant-ImageAccess $d; Remove-Item -LiteralPath $d -Recurse -Force -ErrorAction SilentlyContinue }
    }
}

$ok = $false
$ToolReady = $false
try {
    Test-Files
    Select-ImageTool
    Dismount-OfflineHives
    Clear-StaleMounts
    if ($Stage -contains 'Clean') { Clear-Work; $ok = $true; return }
    Remove-Item -LiteralPath $P.CancelFlag -Force -ErrorAction SilentlyContinue
    Open-Source
    foreach ($s in 'Prepare', 'Service', 'Commit', 'Boot') { if ($Stage -contains $s) { & "Invoke-$s" } }
    foreach ($f in Get-Formats) {
        if ($Stage -contains 'Media') { Invoke-Media $f }
        if ($Stage -contains 'Iso') { Invoke-Iso $f }
    }
    $ok = $true
} catch {
    $fail = Get-Failure $_.Exception.GetBaseException().Message
    if (Test-Path -LiteralPath $P.CancelFlag) { $fail = 'Cancelled' }
    Write-Host "BUILD FAILED: $fail"
    Write-Host $_.ScriptStackTrace
    Write-Host "@@FAIL|$fail"
} finally {
    Dismount-OfflineHives
    if (-not $ok -and $ToolReady) {
        foreach ($d in $P.MountRe, $P.Mount, $P.MountBoot) { if (Test-Mounted $d) { Write-Host "discarding mounted image $d"; & dism.exe /English /Unmount-Image /MountDir:$d /Discard | Out-Null } }
        & dism.exe /English /Cleanup-Wim | Out-Null
    }
    if (-not $KeepWork -and $ToolReady) { Clear-Work }
    Remove-Item -LiteralPath $P.CancelFlag -Force -ErrorAction SilentlyContinue
    Stop-Transcript | Out-Null
}
if ($ok) { Write-Host '@@DONE|'; exit 0 } else { exit 1 }
