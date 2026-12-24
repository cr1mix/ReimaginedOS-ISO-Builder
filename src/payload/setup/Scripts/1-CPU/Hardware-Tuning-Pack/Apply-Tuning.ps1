# playbook option cpu-max: the hardware-specific half (needs drivers installed, so it is a ToolBox action)
$ErrorActionPreference = 'SilentlyContinue'
foreach ($s in 'power-apply.ps1', 'cpu-automation.ps1', 'device-power.ps1', 'nic-latency.ps1', 'gpu-telemetry.ps1', 'amd-gpu.ps1', 'disable-pnp.ps1') {
    Write-Output "running $s"
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $s) 2>&1 | Out-String | Write-Output
}
Write-Output 'Hardware tuning applied - undo with Repair Tuning'
