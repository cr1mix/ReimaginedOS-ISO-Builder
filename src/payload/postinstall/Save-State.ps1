param([switch]$DriversOnly)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Write-Output 'Run as administrator - nothing was changed.'; exit 1 }
$said = @(); $bad = @()
$to = Join-Path $env:SystemDrive 'ReimaginedOS-Drivers'
$new = "$to.new"
try {
    if (Test-Path $new) { Remove-Item $new -Recurse -Force }
    New-Item -ItemType Directory -Force $new | Out-Null
    & "$env:SystemRoot\System32\pnputil.exe" /export-driver '*' $new | Out-Null
    $n = @(Get-ChildItem $new -Recurse -Filter '*.inf').Count
    if (-not $n) { Remove-Item $new -Recurse -Force; $said += 'There are no added drivers to save: they all came with Windows.' }
    else {
        if (Test-Path $to) { Remove-Item $to -Recurse -Force }
        Rename-Item $new (Split-Path $to -Leaf)
        $size = (Get-ChildItem $to -Recurse -File | Measure-Object Length -Sum).Sum
        $said += '{0} drivers saved in {1} ({2:N0} MB).' -f $n, $to, ($size / 1MB)
    }
} catch { $bad += "Drivers: $($_.Exception.Message)" }
if (-not $DriversOnly) {
    try {
        $script = Join-Path (Split-Path $PSScriptRoot) '10-System\Restore-Point\Restore-Point.ps1'
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $script -Action Create
        if ($LASTEXITCODE -ne 0) { throw [string]($out | Select-Object -Last 1) }
        $said += 'Restore point created.'
    } catch { $bad += "Restore point: $($_.Exception.Message)" }
}
if (-not $bad) {
    if (-not (Test-Path 'HKLM:\SOFTWARE\ReimaginedOS')) { New-Item 'HKLM:\SOFTWARE\ReimaginedOS' -Force | Out-Null }
    Set-ItemProperty 'HKLM:\SOFTWARE\ReimaginedOS' -Name StateSaved -Value (Get-Date -Format 'yyyy-MM-dd')
}
Write-Output (($bad + $said) -join ' ')
if ($bad) { exit 1 }
exit 0
