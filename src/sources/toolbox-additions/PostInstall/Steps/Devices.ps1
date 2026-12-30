$RosProblems = 1, 3, 10, 18, 28, 31, 32, 37, 39, 40, 48, 52
$RosVendors = @{ '8086' = 'Intel'; '1022' = 'AMD'; '1002' = 'AMD'; '10DE' = 'NVIDIA'; '10EC' = 'Realtek'; '14C3' = 'MediaTek'; '168C' = 'Qualcomm'; '17CB' = 'Qualcomm'; '14E4' = 'Broadcom'
    '1B21' = 'ASMedia'; '1D6A' = 'Marvell'; '11AB' = 'Marvell'; '1969' = 'Killer'; '15AD' = 'VMware'; '0BDA' = 'Realtek'; '0E8D' = 'MediaTek'; '0CF3' = 'Qualcomm'; '046D' = 'Logitech'; '1532' = 'Razer' }
$RosClasses = @{ '0200' = 'network adapter'; '0280' = 'Wi-Fi adapter'; '0300' = 'graphics card'; '0302' = 'graphics card'; '0104' = 'storage controller'; '0106' = 'storage controller'; '0108' = 'storage controller'
    '0401' = 'audio device'; '0403' = 'audio device'; '0580' = 'memory controller'; '0601' = 'chipset device'; '0604' = 'chipset device'; '0780' = 'chipset device'; '0700' = 'serial port'
    '0880' = 'chipset device'; '0C03' = 'USB controller'; '0C05' = 'chipset device'; '0C80' = 'chipset device'; '1101' = 'chipset sensor'; '1180' = 'chipset device'; '0D11' = 'Bluetooth adapter' }

function Get-RosVendor([string]$id) {
    if ($id -match '(?:VEN_|VID_)([0-9A-F]{4})') { return [string]$RosVendors[$Matches[1].ToUpper()] }
    return ''
}

function Test-RosBluetooth($d) { $d.PNPClass -eq 'Bluetooth' -or [bool](@(@($d.HardwareID) + @($d.CompatibleID)) -match 'Class_E0&SubClass_01|CC_0D11') }

function Get-RosDevices {
    $btOff = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\bthserv' -ErrorAction SilentlyContinue).Start -eq 4
    foreach ($d in Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode <> 0' -ErrorAction SilentlyContinue) {
        if ([int]$d.ConfigManagerErrorCode -notin $RosProblems -or $d.PNPDeviceID -match '^(ROOT|SWD|SW)\\|PNP07[0-9A-F]{2}') { continue }
        if ($btOff -and $d.ConfigManagerErrorCode -in 31, 32 -and (Test-RosBluetooth $d)) { continue }
        $kind = ''
        foreach ($i in @($d.HardwareID) + @($d.CompatibleID)) { if ($i -match 'CC_([0-9A-F]{4})') { $kind = [string]$RosClasses[$Matches[1].ToUpper()]; if ($kind) { break } } }
        $vendor = Get-RosVendor $d.PNPDeviceID
        $name = if ($kind) { "$vendor $kind".Trim() } elseif ($d.Name) { "$vendor $($d.Name)".Trim() } else { "$vendor device".Trim() }
        [pscustomobject]@{ Name = $name.Substring(0, 1).ToUpper() + $name.Substring(1); Id = [string]$d.PNPDeviceID; Problem = [int]$d.ConfigManagerErrorCode
            HardwareIds = @(@($d.HardwareID) | Where-Object { $_ }); Network = ($kind -match 'network|Wi-Fi') -or $d.PNPClass -eq 'Net' }
    }
    foreach ($v in Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^Microsoft Basic Display' -and $_.PNPDeviceID -match '^PCI\\' }) {
        $e = Get-CimInstance Win32_PnPEntity -Filter "PNPDeviceID='$($v.PNPDeviceID.Replace('\', '\\'))'" -ErrorAction SilentlyContinue
        [pscustomobject]@{ Name = "$(Get-RosVendor $v.PNPDeviceID) graphics card".Trim(); Id = [string]$v.PNPDeviceID; Problem = 28; HardwareIds = @(@($e.HardwareID) | Where-Object { $_ }); Network = $false }
    }
}
