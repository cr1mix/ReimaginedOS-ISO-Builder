param([ValidateSet('Install', 'Repair', 'Remove')][string]$Action = 'Install')
# ReimaginedOS ISO: the Microsoft Store is not installed. This installs it on demand.
#  Install: offline packages from C:\ProgramData\ReimaginedOS\Store (msixbundle + dependencies),
#           falls back to 'wsreset -i' (downloads the Store from Microsoft, needs internet).
#  Repair : wsreset -i
#  Remove : removes the Store again and re-applies the ReimaginedOS policy.
$ErrorActionPreference = 'SilentlyContinue'
$pol = 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore'
function Clear-StoreBlock {
    foreach ($n in 'RemoveWindowsStore', 'DisableStoreApps', 'AutoDownload') { Remove-ItemProperty -Path $pol -Name $n -Force -ErrorAction SilentlyContinue }
    foreach ($s in 'InstallService', 'ClipSVC', 'AppXSvc', 'wlidsvc', 'TokenBroker', 'DoSvc') {
        $k = "HKLM:\SYSTEM\CurrentControlSet\Services\$s"
        if ((Get-ItemProperty $k -ErrorAction SilentlyContinue).Start -eq 4) {
            # through the service manager: a bare registry write only counts after a reboot (the service stays
            # "disabled" until then - VM test 2026-12-08); the registry write is the fallback for protected services
            sc.exe config $s start= demand | Out-Null
            if ($LASTEXITCODE -ne 0) { Set-ItemProperty $k -Name Start -Value 3 -Type DWord -Force }
            Write-Output "service $s set to manual"
        }
    }
}
function Install-StoreWinget {
    $wg = Get-Command winget.exe -ErrorAction SilentlyContinue
    if (-not $wg) { Write-Output 'winget not found'; return }
    Write-Output 'installing the Microsoft Store through winget (msstore source, needs internet)'
    # background installs stay queued at 0% while "apps may not run in the background" is enforced: lift it meanwhile
    $bgKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy'
    $bgOld = (Get-ItemProperty $bgKey -ErrorAction SilentlyContinue).LetAppsRunInBackground
    if ($null -ne $bgOld) { Remove-ItemProperty $bgKey -Name LetAppsRunInBackground; gpupdate.exe /target:computer /force | Out-Null }
    try { & $wg.Source install --id 9WZDNCRFJBMP --exact --source msstore --silent --accept-package-agreements --accept-source-agreements --disable-interactivity }
    finally { if ($null -ne $bgOld) { Set-ItemProperty $bgKey -Name LetAppsRunInBackground -Value $bgOld -Type DWord } }
    Write-Output "winget exit code $LASTEXITCODE"
}
function Test-Store { [bool](Get-AppxPackage -AllUsers -Name 'Microsoft.WindowsStore' -ErrorAction SilentlyContinue) }

if ($Action -eq 'Remove') {
    Get-AppxPackage -AllUsers -Name 'Microsoft.WindowsStore' | Remove-AppxPackage -AllUsers -ErrorAction SilentlyContinue
    Get-AppxProvisionedPackage -Online | Where-Object DisplayName -eq 'Microsoft.WindowsStore' | Remove-AppxProvisionedPackage -Online -ErrorAction SilentlyContinue | Out-Null
    New-Item -Path $pol -Force | Out-Null; Set-ItemProperty -Path $pol -Name RemoveWindowsStore -Value 1 -Type DWord -Force
    Write-Output 'Microsoft Store removed'
    exit 0
}

Clear-StoreBlock
if ($Action -eq 'Install') {
    $src = Join-Path $env:ProgramData 'ReimaginedOS\Store'
    $bundle = Get-ChildItem $src -File -ErrorAction SilentlyContinue | Where-Object { $_.Name -like 'Microsoft.WindowsStore_*' -and $_.Extension -match 'bundle$' } | Sort-Object Name -Descending | Select-Object -First 1
    if ($bundle) {
        $deps = @(Get-ChildItem $src -File | Where-Object { $_.Name -notlike 'Microsoft.WindowsStore_*' -and $_.Name -notlike 'Microsoft.StorePurchaseApp_*' -and $_.Extension -match '^\.(appx|msix)$' -and $_.Name -match '_(x64|neutral)_' } | ForEach-Object FullName)
        Write-Output "installing $($bundle.Name) with $($deps.Count) dependencies (offline)"
        try {
            Add-AppxProvisionedPackage -Online -PackagePath $bundle.FullName -DependencyPackagePath $deps -SkipLicense -ErrorAction Stop | Out-Null
            $buy = Get-ChildItem $src -File | Where-Object Name -like 'Microsoft.StorePurchaseApp_*' | Select-Object -First 1
            if ($buy) { Add-AppxProvisionedPackage -Online -PackagePath $buy.FullName -SkipLicense -ErrorAction SilentlyContinue | Out-Null }
            # register for the current user right away (provisioning covers new users)
            Add-AppxPackage -Path $bundle.FullName -DependencyPath $deps -ErrorAction SilentlyContinue
        } catch { Write-Output "offline install failed: $($_.Exception.Message)" }
    } else { Write-Output 'no offline Store package found - downloading it from Microsoft' }
    if (-not (Test-Store)) { Install-StoreWinget }
}
if (-not (Test-Store)) {
    Write-Output 'running wsreset -i (downloads the Store from Microsoft, needs internet; can take a few minutes)'
    Start-Process -FilePath "$env:SystemRoot\System32\wsreset.exe" -ArgumentList '-i' -Wait -WindowStyle Hidden
    for ($i = 0; $i -lt 60 -and -not (Test-Store); $i++) { Start-Sleep -Seconds 5 }
}
if (Test-Store) { Write-Output 'Microsoft Store installed' } else { Write-Output 'Microsoft Store install FAILED - check the internet connection and try Repair' ; exit 1 }
exit 0
