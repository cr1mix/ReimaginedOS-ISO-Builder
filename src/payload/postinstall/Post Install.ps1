$ErrorActionPreference = 'SilentlyContinue'
$Host.UI.RawUI.WindowTitle = 'Post Install - ReimaginedOS'
$ps = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
function Start-Step([string]$name, [string[]]$more = @()) {
    Write-Host
    & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot $name) @more | ForEach-Object { Write-Host "   $_" }
    Write-Host
    Read-Host '   Press Enter to go back' | Out-Null
}
function Open-Page([string]$url, $pc) {
    if ($pc.Browser) { Start-Process $url; return }
    Write-Host; Write-Host '   There is no browser yet. Get one first, then come back to this step.' -ForegroundColor Yellow
    Start-Process (Join-Path (Split-Path $PSScriptRoot) 'Get a browser.cmd')
    Start-Sleep 3
}
function Write-Step([string]$key, [string]$title, [string]$text, $done) {
    $mark = if ($null -eq $done) { '   ' } elseif ($done) { ' + ' } else { ' ! ' }
    $color = if ($null -eq $done) { 'Gray' } elseif ($done) { 'Green' } else { 'Yellow' }
    Write-Host "  $key" -NoNewline -ForegroundColor White
    Write-Host $mark -NoNewline -ForegroundColor $color
    Write-Host $title.PadRight(32) -NoNewline
    Write-Host $text -ForegroundColor DarkGray
}
while ($true) {
    Clear-Host
    Write-Host; Write-Host '  REIMAGINEDOS  Post Install' -ForegroundColor Red
    Write-Host '  What to do after installing, in the order that works best. Skip what you do not need.'; Write-Host
    Write-Host '  Looking at your PC...' -ForegroundColor DarkGray
    $pc = & $ps -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'Status.ps1') | Where-Object { $_ -like '{*' } | Select-Object -Last 1 | ConvertFrom-Json
    $bare = @($pc.Gpus | Where-Object Basic)
    $noNet = -not $pc.Online -and ($pc.Adapters -eq 0 -or @($pc.Devices | Where-Object Network).Count)
    Clear-Host
    Write-Host; Write-Host '  REIMAGINEDOS  Post Install' -ForegroundColor Red
    Write-Host '  What to do after installing, in the order that works best. Skip what you do not need.'; Write-Host
    Write-Step 1 'Keyboard and region' 'check it before you type a password' $null
    Write-Step 2 'Date and time zone' ([TimeZoneInfo]::Local.DisplayName) $null
    Write-Step 3 'Internet' $(if ($pc.Online) { 'connected' } elseif ($noNet) { 'no network driver: installs one from a USB stick' } else { 'not connected' }) $pc.Online
    Write-Step 4 'Find missing drivers' $(if (@($pc.Devices).Count) { "$(@($pc.Devices).Count) devices without a driver, looks in Microsoft's catalog" } else { 'every device has a driver' }) (-not @($pc.Devices).Count)
    Write-Step 5 'Drivers from a folder or USB' '.inf files, also inside .zip and .cab' $null
    Write-Step 6 'Graphics driver' $(if ($bare) { 'not installed yet' } else { (@($pc.Gpus).Name -join ', ') }) (-not $bare)
    Write-Step 7 'Refresh rate' 'pick the highest one' $null
    Write-Step 8 'Restart to the BIOS' 'XMP or EXPO, Secure Boot, Resizable BAR' $null
    Write-Step 9 'Windows activation' $(if ($pc.Activated) { 'activated' } else { 'not activated yet' }) $pc.Activated
    if ($pc.Bluetooth -eq 1) { Write-Step B 'Bluetooth' 'this PC has it, but it is off: turns it on' $false }
    Write-Step S 'Save my drivers' "to C:\ReimaginedOS-Drivers$(if ($pc.Saved) { ", last time $($pc.Saved)" })" $(if ($pc.Saved) { $true } else { $null })
    Write-Host; Write-Host '  0   Exit'
    if ($pc.Restart) { Write-Host; Write-Host '  Windows needs a restart for what was installed.' -ForegroundColor Yellow }
    Write-Host
    switch (Read-Host '  Your choice') {
        '1' { Start-Process 'ms-settings:regionlanguage' }
        '2' { Start-Process 'ms-settings:dateandtime' }
        '3' { if ($noNet) { Start-Step 'Install-Drivers.ps1' } else { Start-Process 'ms-settings:network' } }
        '4' { Start-Step 'Find-Drivers.ps1' }
        '5' { Start-Step 'Install-Drivers.ps1' }
        '6' {
            foreach ($v in @($pc.Gpus).Vendor | Select-Object -Unique) {
                if ($v -eq 'NVIDIA') { Open-Page 'https://www.nvidia.com/en-us/drivers/' $pc }
                if ($v -eq 'AMD') { Open-Page 'https://www.amd.com/en/support/download/drivers.html' $pc }
                if ($v -eq 'Intel') { Open-Page 'https://www.intel.com/content/www/us/en/download-center/home.html' $pc }
            }
            if (-not @($pc.Gpus | Where-Object { $_.Vendor -in 'NVIDIA', 'AMD', 'Intel' }).Count) {
                Write-Host; Write-Host '  This graphics card is not from NVIDIA, AMD or Intel. Step 4 looks for its driver.' -ForegroundColor Yellow; Start-Sleep 4
            }
        }
        '7' { Start-Process 'ms-settings:display-advanced' }
        '8' {
            if ((Read-Host '  The PC restarts now. Type Y to go on') -eq 'y') {
                & "$env:SystemRoot\System32\shutdown.exe" /r /fw /t 0
                if ($LASTEXITCODE) { Write-Host '  This PC can''t restart into the BIOS by itself. Press its key (Del, F2) while it starts.' -ForegroundColor Yellow; Start-Sleep 5 }
            }
        }
        '9' { Start-Process 'ms-settings:activation' }
        'b' {
            if ($pc.Bluetooth -eq 1) {
                foreach ($s in 'bthserv', 'BTAGService', 'BthAvctpSvc', 'BluetoothUserService') { & "$env:SystemRoot\System32\sc.exe" config $s start= demand | Out-Null }
                Write-Host '  Bluetooth is on after a restart.' -ForegroundColor Yellow; Start-Sleep 3
            }
        }
        's' { Start-Step 'Save-State.ps1' @('-DriversOnly') }
        '0' { exit 0 }
    }
}
