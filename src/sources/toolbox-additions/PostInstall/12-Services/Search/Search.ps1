param([ValidateSet('On','Off','Status')][string]$Mode = 'Status')
$ErrorActionPreference = 'SilentlyContinue'
$pol = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Windows Search'
$mdm = 'HKLM:\SOFTWARE\Microsoft\PolicyManager\default\Search\DisableSearch'
if ($Mode -eq 'Status') {
    $v = (Get-ItemProperty -LiteralPath $pol -ErrorAction SilentlyContinue).DisableSearch
    'DET|pol_disablesearch|' + $(if ($v -eq 1) { 'off' } else { 'on' })
    exit 0
}
if (-not (Test-Path $mdm)) { New-Item -Path $mdm -Force | Out-Null }
if ($Mode -eq 'On') {
    Remove-ItemProperty -LiteralPath $pol -Name DisableSearch -Force
    Set-ItemProperty -LiteralPath $mdm -Name value -Value 0 -Type DWord -Force
    Write-Output 'Windows Search on (Windows default). Restart the PC to finish.'
} else {
    if (-not (Test-Path $pol)) { New-Item -Path $pol -Force | Out-Null }
    Set-ItemProperty -LiteralPath $pol -Name DisableSearch -Value 1 -Type DWord -Force
    Set-ItemProperty -LiteralPath $mdm -Name value -Value 1 -Type DWord -Force
    Write-Output 'Windows Search off by policy. Restart the PC to finish.'
}
exit 0
