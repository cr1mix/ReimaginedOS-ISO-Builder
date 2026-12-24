param([Parameter(Mandatory)][ValidateSet('Edge', 'OneDrive', 'Paint', 'Xbox', 'Camera', 'Media-Player', 'Phone-Link')][string]$App)
$ErrorActionPreference = 'Stop'
function Install-Winget([string]$id, [string]$source = 'winget') {
    $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $wg) { throw 'winget (App Installer) not found - ToolBox > Apps > Microsoft Store > Repair, then try again' }
    if ($source -eq 'msstore') {
        Set-ServiceStart @('InstallService', 'ClipSVC', 'wlidsvc', 'DoSvc') 3
        Start-Service InstallService -ErrorAction SilentlyContinue
    }
    Write-Output "winget install $id ($source)"
    $a = @('install', '--id', $id, '--exact', '--source', $source, '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
    if ($source -eq 'winget') { $a += @('--scope', 'machine') }
    $bgKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy'
    $bgOld = if ($source -eq 'msstore') { (Get-ItemProperty $bgKey -ErrorAction SilentlyContinue).LetAppsRunInBackground } else { $null }
    if ($null -ne $bgOld) { Remove-ItemProperty $bgKey -Name LetAppsRunInBackground; gpupdate.exe /target:computer /force | Out-Null }
    try { & $wg.Source @a }
    finally { if ($null -ne $bgOld) { Set-ItemProperty $bgKey -Name LetAppsRunInBackground -Value $bgOld -Type DWord } }
    if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) {
        if ($source -eq 'msstore') { throw "winget exit code $LASTEXITCODE - if Store apps fail, install the Microsoft Store first (ToolBox > Apps > Microsoft Store > Install)" }
        throw "winget exit code $LASTEXITCODE"
    }
}
function Remove-Value([string]$key, [string[]]$names) {
    foreach ($n in $names) { Remove-ItemProperty -LiteralPath "Registry::$key" -Name $n -ErrorAction SilentlyContinue }
}
function Set-ServiceStart([string[]]$names, [int]$start) {
    foreach ($s in $names) {
        $k = "Registry::HKLM\SYSTEM\CurrentControlSet\Services\$s"
        if (-not (Test-Path $k)) { continue }
        if ((Get-ItemProperty $k).Start -eq $start) { continue }
        sc.exe config $s start= demand | Out-Null
        if ($LASTEXITCODE -ne 0) { Set-ItemProperty $k -Name Start -Value $start -Type DWord }
        Write-Output "service $s -> manual"
    }
}
try {
    switch ($App) {
        'Edge' {
            $p = 'HKLM\SOFTWARE\Policies\Microsoft\EdgeUpdate'
            Remove-Value $p @('InstallDefault', 'UpdateDefault', 'Install{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}', 'Update{56EB18F8-B008-4CBD-B6D2-8C97FE7E9062}',
                'Install{65C35B14-6C1D-4122-AC46-7148CC9D6497}', 'Update{65C35B14-6C1D-4122-AC46-7148CC9D6497}', 'CreateDesktopShortcutDefault')
            foreach ($k in 'HKLM\SOFTWARE\Microsoft\EdgeUpdate', 'HKLM\SOFTWARE\WOW6432Node\Microsoft\EdgeUpdate') { Remove-Value $k @('DoNotUpdateToEdgeWithChromium', 'IsEdgeStableUninstalled') }
            Install-Winget 'Microsoft.Edge'
        }
        'OneDrive' {
            Remove-Value 'HKLM\SOFTWARE\Policies\Microsoft\Windows\OneDrive' @('DisableFileSyncNGSC', 'DisableFileSync')
            Remove-Value 'HKLM\SOFTWARE\Policies\Microsoft\Windows\System' @('DisableOneDriveFileSync')
            Install-Winget 'Microsoft.OneDrive'
        }
        'Xbox' {
            Set-ServiceStart @('XblAuthManager', 'XblGameSave', 'XboxNetApiSvc', 'XboxGipSvc') 3
            Install-Winget '9WZDNCRD1HKW' 'msstore'
            Install-Winget '9MWPM2CQNLHN' 'msstore'
            Install-Winget '9MV0B5HZVK9Z' 'msstore'
        }
        'Paint' { Install-Winget '9PCFS5B6T72H' 'msstore' }
        'Camera' { Install-Winget '9WZDNCRFJBBG' 'msstore' }
        'Media-Player' { Install-Winget '9WZDNCRFJ3PT' 'msstore' }
        'Phone-Link' { Install-Winget '9NMPJ99VJBWV' 'msstore' }
    }
    Write-Output "$App restored"
} catch { Write-Output "$App restore FAILED: $($_.Exception.Message)"; exit 1 }
exit 0
