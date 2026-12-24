param([ValidateSet('On','Off','Status')][string]$Mode = 'Status')
$ErrorActionPreference = 'SilentlyContinue'
$tasks = @(
#{{TASKS}}
)
function Get-Task([string]$t) { $i = $t.LastIndexOf('\'); Get-ScheduledTask -TaskPath $t.Substring(0, $i + 1) -TaskName $t.Substring($i + 1) -ErrorAction SilentlyContinue }
if ($Mode -eq 'Status') {
    $found = @($tasks | ForEach-Object { Get-Task $_ } | Where-Object { $_ })
    $off = @($found | Where-Object { $_.State -eq 'Disabled' }).Count
    'DET|v_xtasks|' + $(if ($found.Count -gt 0 -and $off -ge ($found.Count / 2)) { 'off' } else { 'on' })
    exit 0
}
$n = 0
foreach ($t in $tasks) {
    $st = Get-Task $t; if (-not $st) { continue }
    if ($Mode -eq 'On') { $st | Enable-ScheduledTask | Out-Null } else { $st | Disable-ScheduledTask | Out-Null }
    $n++
}
if ($Mode -eq 'On') { Write-Output "Extra scheduled tasks restored to Windows default ($n tasks enabled)" } else { Write-Output "Extra background scheduled tasks disabled ($n tasks)" }
exit 0
