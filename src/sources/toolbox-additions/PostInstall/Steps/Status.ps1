$ErrorActionPreference = 'SilentlyContinue'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot\Devices.ps1"
$sys = Join-Path $env:SystemRoot 'System32'

$online = $false
try { $online = [string](Invoke-WebRequest 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 6 -ErrorAction Stop).Content -match 'Microsoft Connect Test' } catch { }
$adapters = @(Get-CimInstance Win32_NetworkAdapter -Filter 'PhysicalAdapter = TRUE' | Where-Object { $_.PNPDeviceID -notmatch '^(ROOT|SWD|SW|BTH)\\' })

$gpus = @(foreach ($v in Get-CimInstance Win32_VideoController | Where-Object { $_.PNPDeviceID -match '^PCI\\' }) {
    [pscustomobject]@{ Name = [string]$v.Name; Vendor = Get-RosVendor $v.PNPDeviceID; Basic = [bool]($v.Name -match '^Microsoft Basic' -or $v.ConfigManagerErrorCode -eq 28); Version = [string]$v.DriverVersion }
})

$wu = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\wuauserv'
$noAuto = (Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU').NoAutoUpdate
$updates = [bool]$wu -and $wu.Start -ne 4 -and $noAuto -ne 1
$lastUpdate = ''
if ($updates) {
    try {

        $find = (New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
        $n = $find.GetTotalHistoryCount()
        if ($n) {
            $real = @($find.QueryHistory(0, $n) | Where-Object { $_.Operation -eq 1 -and $_.ResultCode -in 2, 3 -and $_.Title -match 'KB\d{6,}' -and $_.Title -notmatch 'Defender|KB2267602|KB4052623|KB890830|Driver Update' })
            if ($real) { $lastUpdate = ([datetime]($real | Sort-Object Date | Select-Object -Last 1).Date).ToLocalTime().ToString('yyyy-MM-dd') }
        }
    } catch { }
}
$restart = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending')

$missing = @()
foreach ($a in 'x64', 'X86') { if ((Get-ItemProperty "HKLM:\SOFTWARE\WOW6432Node\Microsoft\VisualStudio\14.0\VC\Runtimes\$a").Installed -ne 1) { $missing += "Visual C++ $($a.ToLower())" } }
$wow = Join-Path $env:SystemRoot 'SysWOW64'
$old = @(foreach ($v in @('2010', 'msvcr100.dll'), @('2012', 'msvcr110.dll'), @('2013', 'msvcr120.dll')) { if ($sys, $wow | Where-Object { -not (Test-Path (Join-Path $_ $v[1])) }) { $v[0] } })
if ($old) { $missing += "Visual C++ $($old -join ', ')" }
if ($sys, $wow | Where-Object { -not (Test-Path (Join-Path $_ 'd3dx9_43.dll')) }) { $missing += 'DirectX' }
if (-not (Get-ChildItem "$env:ProgramFiles\dotnet\shared\Microsoft.WindowsDesktop.App\8.*" -Directory)) { $missing += '.NET 8' }

$services = 'HKLM:\SYSTEM\CurrentControlSet\Services'
$bluetooth = 0
if (Test-Path "$services\bthserv") {
    if (Get-CimInstance Win32_PnPEntity | Where-Object { $_.PNPDeviceID -match '^(USB|PCI|ACPI)\\' -and (Test-RosBluetooth $_) } | Select-Object -First 1) { $bluetooth = if ((Get-ItemProperty "$services\bthserv").Start -eq 4) { 1 } else { 2 } }
}
$printing = (Get-ItemProperty "$services\Spooler").Start
$panel = -not ($gpus | Where-Object { $_.Vendor -eq 'NVIDIA' -and -not $_.Basic }) -or (Test-Path "$env:ProgramFiles\NVIDIA Corporation\Control Panel Client\nvcplui.exe") -or [bool](Get-AppxPackage 'NVIDIACorp.NVIDIAControlPanel')

$lic = Get-CimInstance SoftwareLicensingProduct -Filter "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL" | Select-Object -First 1
$mem = @(Get-CimInstance Win32_PhysicalMemory)
$now = ($mem | Where-Object ConfiguredClockSpeed | Measure-Object ConfiguredClockSpeed -Minimum).Minimum
$rated = ($mem | Where-Object Speed | Measure-Object Speed -Minimum).Minimum
$sb = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\SecureBoot\State').UEFISecureBootEnabled
$browsers = @(Get-ChildItem 'HKLM:\SOFTWARE\Clients\StartMenuInternet', 'HKCU:\SOFTWARE\Clients\StartMenuInternet' | Where-Object PSChildName -notmatch '^IEXPLORE')

[pscustomobject]@{
    Online = $online; Adapters = $adapters.Count
    Devices = @(Get-RosDevices | ForEach-Object { [pscustomobject]@{ Name = $_.Name; Id = $_.Id; Network = [bool]$_.Network } })
    Gpus = $gpus; Updates = $updates; LastUpdate = $lastUpdate; Restart = $restart
    Bluetooth = $bluetooth; PrintingOff = $printing -eq 4; NvidiaPanel = [bool]$panel
    Runtimes = $missing; Activated = [bool]($lic -and $lic.LicenseStatus -eq 1)
    MemoryNow = [int]$now; MemoryRated = [int]$rated; SecureBoot = $(if ($null -eq $sb) { -1 } else { [int]$sb })
    Saved = [string](Get-ItemProperty 'HKLM:\SOFTWARE\ReimaginedOS').StateSaved; Browser = $browsers.Count -gt 0; Laptop = [bool](@((Get-CimInstance Win32_SystemEnclosure).ChassisTypes) | Where-Object { $_ -in 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32 })
} | ConvertTo-Json -Depth 4 -Compress
exit 0
