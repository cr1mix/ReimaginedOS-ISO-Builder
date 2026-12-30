param([ValidateSet('On','Off','Status')][string]$Mode = 'Status')

$ErrorActionPreference = 'SilentlyContinue'
$k = 'HKCU:\Software\ReimaginedOS\Shell'
if ($Mode -eq 'Status') {
    $v = (Get-ItemProperty $k -ErrorAction SilentlyContinue).HostExplorer
    'DET|v_shellexplorer|' + $(if ($v -eq 0) { 'off' } else { 'on' })
    exit 0
}
if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
if ($Mode -eq 'On') {
    Set-ItemProperty -Path $k -Name HostExplorer -Value 1 -Type DWord -Force
    Write-Output 'Explorer helper on: Settings and packaged apps open. Sign out to apply.'
} else {
    Set-ItemProperty -Path $k -Name HostExplorer -Value 0 -Type DWord -Force
    Write-Output 'Explorer helper off: less memory, but Settings and packaged apps will not open. Sign out to apply.'
}
exit 0
