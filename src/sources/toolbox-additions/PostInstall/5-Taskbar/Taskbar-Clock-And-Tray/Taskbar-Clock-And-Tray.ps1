param([ValidateSet('On','Off','Status')][string]$Mode = 'Status')

$ErrorActionPreference = 'SilentlyContinue'
$k = 'HKCU:\Software\ReimaginedOS\Shell'
if ($Mode -eq 'Status') {
    $v = (Get-ItemProperty $k -ErrorAction SilentlyContinue).TaskbarStatus
    'DET|v_taskbarstatus|' + $(if ($v -eq 1) { 'on' } else { 'off' })
    exit 0
}
if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }
if ($Mode -eq 'On') {
    Set-ItemProperty -Path $k -Name TaskbarStatus -Value 1 -Type DWord -Force
    Write-Output 'Clock, status icons and tray on the taskbar'
} else {
    Set-ItemProperty -Path $k -Name TaskbarStatus -Value 0 -Type DWord -Force
    Write-Output 'Apps-only taskbar: clock and tray in the Start menu'
}
exit 0
