param([Parameter(Mandatory)][ValidateSet('Brave', 'Firefox', 'Chrome', 'VCRuntimes', 'OpenShell', 'WebView2', 'NVCleanstall', 'DDU',
        'DirectX', 'DotNet-Desktop', 'DotNet35', '7-Zip', 'Gaming-Essentials', 'Winget')][string]$App)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$tmp = Join-Path $env:TEMP 'ReimaginedOS-Install'; New-Item -ItemType Directory -Force $tmp | Out-Null
function Get-File([string]$url, [string]$name) {
    $dst = Join-Path $tmp $name
    Write-Host "downloading $url"
    Invoke-WebRequest -Uri $url -OutFile $dst -UseBasicParsing -TimeoutSec 600
    $sig = Get-AuthenticodeSignature $dst
    if ($sig.Status -ne 'Valid') { throw "signature check failed for $name ($($sig.Status))" }
    Write-Host "signed by: $($sig.SignerCertificate.Subject)"
    return $dst
}
. "$PSScriptRoot\Add-Winget.ps1"
function Install-Winget([string]$id) {
    $wg = Get-Winget
    if (-not $wg) { throw 'winget (App Installer) not found' }
    Write-Output "winget install $id"
    foreach ($try in 1..3) {
        & $wg install --id $id --exact --source winget --silent --accept-package-agreements --accept-source-agreements --disable-interactivity
        if ($LASTEXITCODE -in 0, -1978335189, -1978335135, -1978334967) { return }
        $code = $LASTEXITCODE
        if ($try -lt 3) { Write-Output "winget exit code $code, trying again"; Start-Sleep (5 * $try); & $wg source update --name winget --disable-interactivity | Out-Null }
    }
    $LASTEXITCODE = $code
    if ($LASTEXITCODE -in -1978335217, -1978335224, -1978335221, -2147012889, -2147012867) { throw 'winget can''t reach its catalog' }
    if ($LASTEXITCODE -notin 0, -1978335189, -1978335135, -1978334967) { throw "winget exit code $LASTEXITCODE" }
}
$left = New-Object Collections.Generic.List[string]
function Start-Installed([string[]]$candidates) {
    foreach ($c in $candidates) { $f = Get-Item $c -ErrorAction SilentlyContinue | Select-Object -First 1; if ($f) { Start-Process $f.FullName; return } }
}
function Install-VC {
    foreach ($a in 'x64', 'x86') {
        $f = Get-File "https://aka.ms/vs/17/release/vc_redist.$a.exe" "vc_redist.$a.exe"
        $r = Start-Process $f -ArgumentList '/install /quiet /norestart' -Wait -PassThru
        if ($r.ExitCode -notin 0, 1638, 3010) { throw "vc_redist.$a exit code $($r.ExitCode)" }
        Write-Output "Visual C++ 2015-2022 $a runtime: ok"
    }
    foreach ($v in '2005', '2008', '2010', '2012', '2013') {
        foreach ($a in 'x64', 'x86') {
            try { Install-Winget "Microsoft.VCRedist.$v.$a" | Out-Null; Write-Output "Visual C++ $v $a runtime: ok" }
            catch { $left.Add("Visual C++ $v $a"); Write-Output "Visual C++ $v $a runtime: NOT installed ($($_.Exception.Message))" }
        }
    }
}
function Install-DX {
    $need = 'System32', 'SysWOW64' | ForEach-Object { Join-Path $env:SystemRoot "$_\d3dx9_43.dll" }
    if (-not ($need | Where-Object { -not (Test-Path $_) })) { Write-Output 'DirectX files for older games: already installed'; return }
    $f = Get-File 'https://download.microsoft.com/download/8/4/A/84A35BF1-DAFE-4AE8-82AF-AD2AE20B6B14/directx_Jun2010_redist.exe' 'directx.exe'
    $r = Start-Process $f -ArgumentList "/Q /T:`"$tmp\directx`"" -Wait -PassThru
    if ($r.ExitCode) { throw "the DirectX package did not unpack ($($r.ExitCode))" }
    $r = Start-Process "$tmp\directx\DXSETUP.exe" -ArgumentList '/silent' -Wait -PassThru
    if ($need | Where-Object { -not (Test-Path $_) }) { throw "DirectX setup exit code $($r.ExitCode)" }
    Write-Output 'DirectX files for older games: ok'
}
function Install-Net { Install-Winget 'Microsoft.DotNet.DesktopRuntime.8' }
function Install-Net35 {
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
    Write-Output 'enabling .NET Framework 3.5 (downloads from Windows Update; a Windows USB stick of the same version makes this offline and faster)'
    $r = Start-Process dism.exe -ArgumentList '/Online /Enable-Feature /FeatureName:NetFx3 /All /NoRestart /Quiet' -Wait -PassThru -WindowStyle Hidden
    if ($r.ExitCode -notin 0, 3010) { throw "DISM NetFx3 exit code $($r.ExitCode)" }
}
try {
    switch ($App) {
        'Winget' { if (-not (Get-Winget)) { throw 'winget could not be installed' } }
        'DirectX' { Install-DX }
        'DotNet-Desktop' { Install-Net }
        'DotNet35' { Install-Net35 }
        '7-Zip' { Install-Winget '7zip.7zip' }
        'Gaming-Essentials' {
            foreach ($part in @('Visual C++ 2015-2022', { Install-VC }), @('DirectX', { Install-DX }), @('.NET 8', { Install-Net }), @('.NET Framework 3.5', { Install-Net35 })) {
                try { & $part[1] } catch { $left.Add($part[0]); Write-Output "$($part[0]): NOT installed ($($_.Exception.Message))" }
            }
        }
        'Brave'   { $f = Get-File 'https://github.com/brave/brave-browser/releases/latest/download/BraveBrowserStandaloneSetup.exe' 'BraveSetup.exe'; Start-Process $f -ArgumentList '/silent /install' -Wait }
        'Firefox' { $f = Get-File 'https://download.mozilla.org/?product=firefox-latest&os=win64&lang=en-US' 'FirefoxSetup.exe'; Start-Process $f -ArgumentList '/S' -Wait }
        'Chrome'  { $f = Get-File 'https://dl.google.com/chrome/install/latest/chrome_installer.exe' 'ChromeSetup.exe'; Start-Process $f -ArgumentList '/silent /install' -Wait }
        'VCRuntimes' { Install-VC }
        'OpenShell' {
            $f = Get-File 'https://github.com/Open-Shell/Open-Shell-Menu/releases/download/v4.4.196/OpenShellSetup_4_4_196.exe' 'OpenShellSetup.exe'
            Start-Process $f -ArgumentList '/qn ADDLOCAL=StartMenu' -Wait
        }
        'WebView2' {
            $f = Get-File 'https://go.microsoft.com/fwlink/p/?LinkId=2124703' 'MicrosoftEdgeWebview2Setup.exe'
            Start-Process $f -ArgumentList '/silent /install' -Wait
        }
        'NVCleanstall' {
            Install-Winget 'TechPowerUp.NVCleanstall'
            Start-Installed @("$env:ProgramFiles\NVCleanstall\NVCleanstall.exe", "${env:ProgramFiles(x86)}\NVCleanstall\NVCleanstall.exe")
        }
        'DDU' {
            Install-Winget 'Wagnardsoft.DisplayDriverUninstaller'
            Start-Installed @("$env:ProgramFiles\Display Driver Uninstaller\Display Driver Uninstaller.exe", "${env:ProgramFiles(x86)}\Display Driver Uninstaller\Display Driver Uninstaller.exe")
        }
    }
    if ($left.Count) {
        $names = ($left -join ', ') -replace 'Visual C\+\+ 2005 x64.*Visual C\+\+ 2013 x86', 'Visual C++ 2005 to 2013'
        Write-Output "Not everything is installed. Missing: $names. Check the internet connection and try again."; exit 1
    }
    Write-Output "$App installed"
} catch { Write-Output "$App install FAILED: $($_.Exception.Message)"; exit 1 }
finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
exit 0
