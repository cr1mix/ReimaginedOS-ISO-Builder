$ErrorActionPreference = 'SilentlyContinue'
$root = Join-Path $env:ProgramData 'ReimaginedOS'
$log = Join-Path $root 'firstboot.log'
function L([string]$m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $m" | Out-File $log -Append -Encoding utf8 }
L '=== ReimaginedOS first boot ==='
New-ItemProperty 'HKLM:\SOFTWARE\ReimaginedOS' -Name AppliedAt -Value (Get-Date -Format 'yyyyMMddHHmmss') -PropertyType String -Force | Out-Null

$after = Join-Path $root 'Scripts\after-setup.ps1'
@'
$log = Join-Path $env:ProgramData 'ReimaginedOS\firstboot.log'
function L([string]$m) { "$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') [first logon] $m" | Out-File $log -Append -Encoding utf8 }
function Test-RealDesktop {
    $s = Get-ItemProperty 'HKLM:\SYSTEM\Setup' -ErrorAction SilentlyContinue
    if ($s.OOBEInProgress -eq 1 -or $s.SystemSetupInProgress -eq 1) { return $false }
    foreach ($p in Get-CimInstance Win32_Process -Filter "Name='explorer.exe' OR Name='reimaginedos_setup.exe' OR Name='reimaginedos_shell.exe'") {
        $u = (Invoke-CimMethod -InputObject $p -MethodName GetOwner).User
        if ($u -and $u -notlike 'defaultuser*') { return $true }
    }
    return $false
}
$deadline = (Get-Date).AddHours(2)
while (-not (Test-RealDesktop) -and (Get-Date) -lt $deadline) { Start-Sleep 10 }
L 'OOBE finished, user desktop running'
Remove-NetFirewallRule -Name 'ReimaginedOS-OOBE-NoUpdates' -ErrorAction SilentlyContinue
reg.exe delete 'HKLM\SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules' /v 'ReimaginedOS-OOBE-NoUpdates' /f 2>$null | Out-Null
L ("setup network block removed: " + $(if (Get-NetFirewallRule -Name 'ReimaginedOS-OOBE-NoUpdates' -ErrorAction SilentlyContinue) { 'STILL PRESENT' } else { 'ok' }))
$ncsi = 'HKLM:\SYSTEM\CurrentControlSet\Services\NlaSvc\Parameters\Internet'
if ((Get-ItemProperty $ncsi -ErrorAction SilentlyContinue).EnableActiveProbing -eq 0) {
    Set-ItemProperty $ncsi -Name EnableActiveProbing -Value 1 -Type DWord
    Restart-Service NlaSvc -Force -ErrorAction SilentlyContinue
    L "internet check (NCSI probe) back on: $((Get-ItemProperty $ncsi).EnableActiveProbing)"
}
$lic = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" -ErrorAction SilentlyContinue | Select-Object -First 1
for ($i = 1; $i -le 6 -and $lic -and $lic.LicenseStatus -ne 1; $i++) {
    Start-Sleep 5
    try { Invoke-CimMethod -InputObject $lic -MethodName Activate -ErrorAction Stop | Out-Null; L 'Windows activation: activated'; break }
    catch {
        $code = '0x{0:X8}' -f [uint32]$_.Exception.ErrorData.error_Code
        L "Windows activation (try $i): $code$(if ($code -eq '0x803F7001') { ', no digital licence for this PC' })"
        if ($code -notlike '0x8007*') { break }
    }
}
$xa = Join-Path $env:ProgramData 'ReimaginedOS\Scripts\extreme-apply.ps1'
if (Test-Path $xa) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $xa | Out-Null }
$tb = Join-Path $env:ProgramFiles 'ReimaginedOS ToolBox\reimaginedos_toolbox.exe'
if (Test-Path $tb) {
    try {
        $trg = New-ScheduledTaskTrigger -AtLogOn; $trg.Delay = 'PT3M'
        $act = New-ScheduledTaskAction -Execute $tb -Argument '--record-state'
        $pr = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-545' -RunLevel Highest
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10)
        Register-ScheduledTask -TaskName 'ReimaginedOS Record State' -Action $act -Trigger $trg -Principal $pr -Settings $set -Force -ErrorAction Stop | Out-Null
        L 'ToolBox: switch states are recorded once at the next sign-in'
    } catch { L "ToolBox state task not registered: $($_.Exception.Message)" }
}
Start-Sleep 30
$mp = Join-Path $env:ProgramFiles 'Windows Defender\MpCmdRun.exe'
for ($i = 1; $i -le 5 -and (Test-Path $mp); $i++) {
    $p = Start-Process $mp -ArgumentList '-SignatureUpdate' -Wait -PassThru -WindowStyle Hidden
    if ($p.ExitCode -ne 0) { $p = Start-Process $mp -ArgumentList '-SignatureUpdate', '-MMPC' -Wait -PassThru -WindowStyle Hidden }
    L "Defender definitions update (try $i): exit $($p.ExitCode), version $((Get-MpComputerStatus).AntivirusSignatureVersion)"
    if ($p.ExitCode -eq 0) { break }
    Start-Sleep 60
}
Unregister-ScheduledTask -TaskName 'ReimaginedOS-AfterSetup' -Confirm:$false -ErrorAction SilentlyContinue
'@ | Set-Content -LiteralPath $after -Encoding UTF8
try {
    $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$after`""
    $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 3)
    Register-ScheduledTask -TaskName 'ReimaginedOS-AfterSetup' -Action $act -Trigger (New-ScheduledTaskTrigger -AtLogOn) -Settings $set -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
    L 'setup network block: kept until the first logon (task ReimaginedOS-AfterSetup)'
} catch {
    Remove-NetFirewallRule -Name 'ReimaginedOS-OOBE-NoUpdates' -ErrorAction SilentlyContinue
    L "after-setup task failed ($($_.Exception.Message)): setup network block removed now"
}

$setupExe = Join-Path $env:SystemRoot 'ReimaginedOS\Setup\reimaginedos_setup.exe'
$rosKey = 'HKLM:\SOFTWARE\ReimaginedOS'
if ((Test-Path $setupExe) -and -not (Get-ItemProperty $rosKey -ErrorAction SilentlyContinue).SetupDone) {
    try {
        if (-not (Get-ItemProperty $rosKey -ErrorAction SilentlyContinue).Shell) { New-ItemProperty $rosKey -Name Shell -Value 'explorer.exe' -PropertyType String -Force | Out-Null }
        $act = New-ScheduledTaskAction -Execute $setupExe
        $pr = New-ScheduledTaskPrincipal -GroupId 'S-1-5-32-544' -RunLevel Highest
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Hours 8) -Priority 4 -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName 'ReimaginedOS-Setup' -Action $act -Trigger (New-ScheduledTaskTrigger -AtLogOn) -Principal $pr -Settings $set -Force | Out-Null
        Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -Name Shell -Value 'explorer.exe'
        $hive = Join-Path $env:SystemDrive 'Users\Default\NTUSER.DAT'
        & reg.exe load 'HKU\ROS_DEFAULT_USER' $hive 2>&1 | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "reg load $hive failed ($LASTEXITCODE)" }
        try {
            & reg.exe add 'HKU\ROS_DEFAULT_USER\Software\Microsoft\Windows NT\CurrentVersion\Winlogon' /v Shell /t REG_SZ /d "$setupExe --hold" /f 2>&1 | Out-Null
            $ok = $LASTEXITCODE -eq 0
        } finally {
            [GC]::Collect(); & reg.exe unload 'HKU\ROS_DEFAULT_USER' 2>&1 | Out-Null
        }
        if (-not $ok) { throw 'reg add (Default profile Winlogon Shell) failed' }
        L "ReimaginedOS Setup: first-logon shell set for new accounts, logon task registered (normal shell afterwards: $((Get-ItemProperty $rosKey).Shell))"
    } catch {
        Set-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon' -Name Shell -Value 'explorer.exe'
        Unregister-ScheduledTask -TaskName 'ReimaginedOS-Setup' -Confirm:$false -ErrorAction SilentlyContinue
        L "ReimaginedOS Setup could not be prepared ($($_.Exception.Message)): normal shell kept"
    }
}

$tasks = @(
{{TASKS}}
)
$n = 0
foreach ($t in $tasks) {
    $i = $t.LastIndexOf('\'); $path = $t.Substring(0, $i + 1); $name = $t.Substring($i + 1)
    $st = Get-ScheduledTask -TaskPath $path -TaskName $name -ErrorAction SilentlyContinue
    if ($st) { $st | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null; $n++ }
}
foreach ($p in '\Microsoft\Windows\.NET Framework\', '\Microsoft\Office\') {
    Get-ScheduledTask -TaskPath "$p*" -ErrorAction SilentlyContinue | Disable-ScheduledTask -ErrorAction SilentlyContinue | Out-Null
}
Get-ScheduledTask -TaskName 'MicrosoftEdgeUpdate*' -ErrorAction SilentlyContinue | Unregister-ScheduledTask -Confirm:$false -ErrorAction SilentlyContinue
L "scheduled tasks disabled: $n of $($tasks.Count)"

$ia = Join-Path $env:ProgramData 'ReimaginedOS\Scripts\inbox-apps.ps1'
if (Test-Path $ia) {
    try {
        $trg = New-ScheduledTaskTrigger -AtLogOn; $trg.Delay = 'PT1M'
        $act = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$ia`""
        $set = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit (New-TimeSpan -Minutes 10) -Priority 7 -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName 'ReimaginedOS-InboxApps' -Action $act -Trigger $trg -Settings $set -User 'SYSTEM' -RunLevel Highest -Force | Out-Null
        L 'inbox system apps: removed per account at sign-in (task ReimaginedOS-InboxApps)'
    } catch { L "inbox system apps task not registered: $($_.Exception.Message)" }
}

$ngen = "$env:windir\Microsoft.NET\Framework64\v4.0.30319\ngen.exe"
$ngen32 = "$env:windir\Microsoft.NET\Framework\v4.0.30319\ngen.exe"
try {
    Start-Process cmd.exe -ArgumentList "/d /c start `"`" /low /b /wait `"$ngen`" update /nologo /silent & start `"`" /low /b /wait `"$ngen32`" update /nologo /silent" -WindowStyle Hidden
    L 'ngen update started (background, idle priority)'
} catch { L "ngen start failed: $($_.Exception.Message)" }

bcdedit /set '{current}' description 'ReimaginedOS' | Out-Null
bcdedit /set lastknowngood yes | Out-Null
bcdedit /set nx AlwaysOn | Out-Null
bcdedit /set bootmenupolicy Legacy | Out-Null
bcdedit /set timeout 10 | Out-Null
bcdedit /deletevalue useplatformclock 2>$null | Out-Null
bcdedit /set useplatformtick no | Out-Null
L 'bcdedit done'

fsutil behavior set disable8dot3 1 | Out-Null
fsutil behavior set disablelastaccess 1 | Out-Null
fsutil behavior set encryptpagingfile 0 | Out-Null
fsutil behavior set disablecompression 1 | Out-Null
fsutil behavior set disabledeletenotify 0 | Out-Null
label C: ReimaginedOS
L 'fsutil done'

foreach ($ch in 'Microsoft-Windows-DistributedCOM/Diagnostic', 'Microsoft-Windows-WLAN-AutoConfig/Diagnostic', 'Microsoft-Windows-Bluetooth-BthLECompat/Diagnostic', 'Microsoft-Windows-NlaSvc/Diagnostic', 'Microsoft-Windows-GroupPolicy/Diagnostic', 'Microsoft-Windows-SleepStudy/Diagnostic', 'Microsoft-Windows-Kernel-Processor-Power/Diagnostic', 'Microsoft-Windows-UserModePowerService/Diagnostic') {
    wevtutil sl $ch /e:false 2>$null
}

{{NETSH}}
netsh advfirewall firewall set rule group="Remote Assistance" new enable=no | Out-Null
L 'netsh done'

try { if ((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB -ge 4) { Disable-MMAgent -MemoryCompression } } catch {}
w32tm /config /syncfromflags:manual /manualpeerlist:"0.pool.ntp.org 1.pool.ntp.org 2.pool.ntp.org 3.pool.ntp.org" /update | Out-Null
sc.exe triggerinfo w32time start/networkon stop/networkoff | Out-Null
try { Start-Service W32Time; w32tm /resync /nowait | Out-Null } catch {}
L 'time sync configured'

{{EDITION}}

$scan = [ordered]@{ ScanAvgCPULoadFactor = 20; EnableLowCpuPriority = $true; ScanOnlyIfIdleEnabled = $true; DisableCatchupQuickScan = $true; DisableCatchupFullScan = $true }
$mpc = Get-Command Set-MpPreference -ErrorAction SilentlyContinue
if ($mpc -and (Get-Service WinDefend -ErrorAction SilentlyContinue)) {
    $set = @()
    foreach ($k in $scan.Keys) {
        if (-not $mpc.Parameters.ContainsKey($k)) { continue }
        $one = @{ $k = $scan[$k] }
        try { Set-MpPreference @one -ErrorAction Stop; $set += $k } catch { L "Defender scan setting $k refused: $($_.Exception.Message)" }
    }
    L "Defender scan settings: $($set -join ', ')"
}

$pa = Join-Path $root 'power-apply.ps1'
if (Test-Path $pa) { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $pa | Out-Null; L 'power plan applied' }

$bk = 'C:\ReimaginedOS-ServiceBackup'
New-Item -ItemType Directory -Force $bk | Out-Null
if (Test-Path (Join-Path $root 'windows-default-services.reg')) { Copy-Item (Join-Path $root 'windows-default-services.reg') $bk -Force }
if (Test-Path (Join-Path $root 'options.txt')) { Copy-Item (Join-Path $root 'options.txt') $bk -Force }

L '=== first boot finished ==='
exit 0
