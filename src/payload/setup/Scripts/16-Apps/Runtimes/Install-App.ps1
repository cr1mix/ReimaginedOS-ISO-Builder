param([Parameter(Mandatory)][ValidateSet('Brave', 'Firefox', 'Chrome', 'VCRuntimes', 'OpenShell', 'WebView2', 'NVCleanstall', 'DDU',
        'DirectX', 'DotNet-Desktop', 'DotNet35', '7-Zip', 'Gaming-Essentials', 'Winget')][string]$App)
# ReimaginedOS ISO - downloads installers from the official vendor URLs (needs internet). Nothing here is in the ISO.
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'   # the progress bar makes Invoke-WebRequest many times slower on PowerShell 5.1
$tmp = Join-Path $env:TEMP 'ReimaginedOS-Install'; New-Item -ItemType Directory -Force $tmp | Out-Null
function Get-File([string]$url, [string]$name) {
    # messages go to the host, not the pipeline: anything written to the pipeline here would become part of the
    # return value (Start-Process then got an array instead of a path - VM test 2026-12-08)
    $dst = Join-Path $tmp $name
    Write-Host "downloading $url"
    Invoke-WebRequest -Uri $url -OutFile $dst -UseBasicParsing -TimeoutSec 600
    $sig = Get-AuthenticodeSignature $dst
    if ($sig.Status -ne 'Valid') { throw "signature check failed for $name ($($sig.Status))" }
    Write-Host "signed by: $($sig.SignerCertificate.Subject)"
    return $dst
}
# winget (App Installer, kept in the image) checks the vendor installer against the hash in its manifest
function Install-Winget([string]$id) {
    $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $wg -and [Environment]::OSVersion.Version.Build -lt 22000) { Add-Winget; $wg = Get-Command (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe') -ErrorAction SilentlyContinue }
    if (-not $wg) { throw 'winget (App Installer) not found' }
    Write-Output "winget install $id"
    & $wg.Source install --id $id --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) { throw "winget exit code $LASTEXITCODE" }   # -1978335189: already installed
}
# Windows 10 has no winget: App Installer and the packages it needs, from Microsoft's winget-cli releases
function Add-Winget {
    $wg = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\winget.exe'
    if (Test-Path $wg) { Write-Output 'winget is already installed'; Add-WingetSource; return }
    $base = 'https://github.com/microsoft/winget-cli/releases/latest/download'
    $zip = Join-Path $tmp 'dependencies.zip'
    Write-Output "downloading $base/DesktopAppInstaller_Dependencies.zip"
    Invoke-WebRequest "$base/DesktopAppInstaller_Dependencies.zip" -OutFile $zip -UseBasicParsing -TimeoutSec 900
    Expand-Archive $zip "$tmp\dependencies" -Force
    foreach ($f in Get-ChildItem "$tmp\dependencies\x64" -Filter *.appx) {
        try { Add-AppxPackage $f.FullName -ErrorAction Stop; Write-Output "installed $($f.Name)" }
        catch { Write-Output "skipped $($f.Name): $($_.Exception.Message)" }
    }
    Add-AppxPackage (Get-File "$base/Microsoft.DesktopAppInstaller_8wekyb3d8bbwe.msixbundle" 'AppInstaller.msixbundle') -ForceApplicationShutdown
    for ($i = 0; $i -lt 30 -and -not (Test-Path $wg); $i++) { Start-Sleep 1 }
    if (-not (Test-Path $wg)) { throw 'winget did not show up after the install' }
    Add-WingetSource
}
# without this package a fresh winget on Windows 10 stops with 0x8a15000f (source data missing)
function Add-WingetSource {
    if (Get-AppxPackage Microsoft.Winget.Source*) { return }
    Add-AppxPackage (Get-File 'https://cdn.winget.microsoft.com/cache/source2.msix' 'source2.msix')
    Write-Output 'winget package list installed'
}
function Start-Installed([string[]]$candidates) {
    foreach ($c in $candidates) { $f = Get-Item $c -ErrorAction SilentlyContinue | Select-Object -First 1; if ($f) { Start-Process $f.FullName; return } }
}
function Install-VC {
    foreach ($a in 'x64', 'x86') {
        $f = Get-File "https://aka.ms/vs/17/release/vc_redist.$a.exe" "vc_redist.$a.exe"
        $r = Start-Process $f -ArgumentList '/install /quiet /norestart' -Wait -PassThru
        # 1638: a newer version is already installed; 3010: reboot pending
        if ($r.ExitCode -notin 0, 1638, 3010) { throw "vc_redist.$a exit code $($r.ExitCode)" }
        Write-Output "Visual C++ 2015-2022 $a runtime: ok"
    }
    # older runtimes many games still ship against (Microsoft's packages through winget); one failing is not fatal
    foreach ($v in '2005', '2008', '2010', '2012', '2013') {
        foreach ($a in 'x64', 'x86') {
            try { Install-Winget "Microsoft.VCRedist.$v.$a" | Out-Null; Write-Output "Visual C++ $v $a runtime: ok" }
            catch { Write-Output "Visual C++ $v $a runtime: skipped ($($_.Exception.Message))" }
        }
    }
}
# legacy DirectX 9-11 runtime files (d3dx9_*, xinput1_3, ...) that many games still load; Windows only ships DX12 itself
function Install-DX { Install-Winget 'Microsoft.DirectX' }
function Install-Net { Install-Winget 'Microsoft.DotNet.DesktopRuntime.8' }
# .NET Framework 3.5 for older games and tools: Windows feature. From the ReimaginedOS / Windows USB or ISO if one is
# plugged in (sources\sxs: offline, fast), else downloaded from Windows Update. (VM test 2026-12-12: the Windows Update
# path took 13 min and failed with 14098 "component store corrupted" while rebuilding an old component from deltas.)
function Install-Net35 {
    # Extreme ships it enabled (its stripped component store can't add features later); same for a repeat run
    if ((Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\NET Framework Setup\NDP\v3.5' -ErrorAction SilentlyContinue).Install -eq 1) {
        Write-Output '.NET Framework 3.5: already enabled'; return
    }
    $src = Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue | ForEach-Object { Join-Path $_.Root 'sources\sxs' } |
        Where-Object { Test-Path (Join-Path $_ 'microsoft-windows-netfx3-ondemand-package*.cab') } | Select-Object -First 1
    if ($src) {
        Write-Output "enabling .NET Framework 3.5 from $src"
        $r = Start-Process dism.exe -ArgumentList "/Online /Enable-Feature /FeatureName:NetFx3 /All /NoRestart /Quiet /LimitAccess /Source:`"$src`"" -Wait -PassThru -WindowStyle Hidden
        if ($r.ExitCode -in 0, 3010) { return }
        Write-Output "  from the USB/ISO: exit code $($r.ExitCode), trying Windows Update"
    }
    Write-Output 'enabling .NET Framework 3.5 (downloads from Windows Update; plugging in the ReimaginedOS USB makes this offline and faster)'
    $r = Start-Process dism.exe -ArgumentList '/Online /Enable-Feature /FeatureName:NetFx3 /All /NoRestart /Quiet' -Wait -PassThru -WindowStyle Hidden
    if ($r.ExitCode -notin 0, 3010) { throw "DISM NetFx3 exit code $($r.ExitCode)" }
}
try {
    switch ($App) {
        'Winget' { Add-Winget }
        'DirectX' { Install-DX }
        'DotNet-Desktop' { Install-Net }
        'DotNet35' { Install-Net35 }
        '7-Zip' { Install-Winget '7zip.7zip' }
        'Gaming-Essentials' { Install-VC; Install-DX; Install-Net; Install-Net35 }
        'Brave'   { $f = Get-File 'https://github.com/brave/brave-browser/releases/latest/download/BraveBrowserStandaloneSetup.exe' 'BraveSetup.exe'; Start-Process $f -ArgumentList '/silent /install' -Wait }
        'Firefox' { $f = Get-File 'https://download.mozilla.org/?product=firefox-latest&os=win64&lang=en-US' 'FirefoxSetup.exe'; Start-Process $f -ArgumentList '/S' -Wait }
        'Chrome'  { $f = Get-File 'https://dl.google.com/chrome/install/latest/chrome_installer.exe' 'ChromeSetup.exe'; Start-Process $f -ArgumentList '/silent /install' -Wait }
        'VCRuntimes' { Install-VC }
        'OpenShell' {
            $f = Get-File 'https://github.com/Open-Shell/Open-Shell-Menu/releases/download/v4.4.196/OpenShellSetup_4_4_196.exe' 'OpenShellSetup.exe'
            Start-Process $f -ArgumentList '/qn ADDLOCAL=StartMenu' -Wait
        }
        # Evergreen WebView2 runtime (not in the ISO; Windows itself uses its built-in copy). Microsoft's bootstrapper.
        'WebView2' {
            $f = Get-File 'https://go.microsoft.com/fwlink/p/?LinkId=2124703' 'MicrosoftEdgeWebview2Setup.exe'
            Start-Process $f -ArgumentList '/silent /install' -Wait
        }
        # NVIDIA driver tools: NVCleanstall builds a slim driver package (no telemetry / GeForce Experience),
        # DDU removes a driver completely before a clean install (best run in Safe Mode).
        'NVCleanstall' {
            Install-Winget 'TechPowerUp.NVCleanstall'
            Start-Installed @("$env:ProgramFiles\NVCleanstall\NVCleanstall.exe", "${env:ProgramFiles(x86)}\NVCleanstall\NVCleanstall.exe")
        }
        'DDU' {
            Install-Winget 'Wagnardsoft.DisplayDriverUninstaller'
            Start-Installed @("$env:ProgramFiles\Display Driver Uninstaller\Display Driver Uninstaller.exe", "${env:ProgramFiles(x86)}\Display Driver Uninstaller\Display Driver Uninstaller.exe")
        }
    }
    Write-Output "$App installed"
} catch { Write-Output "$App install FAILED: $($_.Exception.Message)"; exit 1 }
finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
exit 0
