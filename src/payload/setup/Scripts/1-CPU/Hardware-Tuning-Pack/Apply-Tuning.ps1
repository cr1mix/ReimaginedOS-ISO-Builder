$ErrorActionPreference = 'SilentlyContinue'
foreach ($s in 'power-apply.ps1', 'cpu-automation.ps1', 'device-power.ps1', 'nic-latency.ps1', 'gpu-telemetry.ps1', 'amd-gpu.ps1', 'disable-pnp.ps1') {
    Write-Output "Running $s"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $s) 2>&1 | Out-String | Write-Output
}
Write-Output 'Hardware tuning applied. Undo hardware tuning puts it back.'
exit 0
