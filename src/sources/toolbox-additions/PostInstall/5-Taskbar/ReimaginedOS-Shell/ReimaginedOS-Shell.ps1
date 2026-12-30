param([ValidateSet('On','Off','Status')][string]$Mode = 'Status')

$ErrorActionPreference = 'SilentlyContinue'
$wl = 'HKCU:\Software\Microsoft\Windows NT\CurrentVersion\Winlogon'
$adv = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
$osKey = 'HKCU:\Software\OpenShell\StartMenu'
$rosExe = Join-Path $env:SystemRoot 'ReimaginedOS\Shell\reimaginedos_shell.exe'
$menu = Join-Path $env:ProgramFiles 'Open-Shell\StartMenu.exe'
function Set-Key([string]$k, [string]$n, $v, [string]$t = 'DWord') { if (-not (Test-Path $k)) { New-Item -Path $k -Force | Out-Null }; Set-ItemProperty -Path $k -Name $n -Value $v -Type $t -Force }

if ($Mode -eq 'Status') {
    $cur = (Get-ItemProperty $wl -ErrorAction SilentlyContinue).Shell

    if (-not $cur -or $cur -like '*reimaginedos_setup*') { $cur = (Get-ItemProperty 'HKLM:\SOFTWARE\ReimaginedOS' -ErrorAction SilentlyContinue).Shell }
    'DET|v_rosshell|' + $(if ($cur -like '*reimaginedos_shell*') { 'on' } else { 'off' })
    exit 0
}

if ($Mode -eq 'On') {
    if (-not (Test-Path $rosExe)) { Write-Output 'The ReimaginedOS shell is not on this PC'; exit 1 }
    Set-Key $wl 'Shell' $rosExe 'String'

    Set-Key $adv 'DisabledHotkeys' 'ESQ' 'String'

    if (Test-Path $menu) { Set-Key "$osKey\Settings" 'AutoStart' 0; Get-Process StartMenu -ErrorAction SilentlyContinue | Stop-Process -Force }
    Write-Output 'ReimaginedOS shell: floating taskbar with its own Start, search and Files. Sign out to apply.'
} else {
    if (-not (Test-Path $menu)) {
        $setup = Join-Path $env:SystemRoot 'ReimaginedOS\Installers\OpenShellSetup.exe'
        if (-not (Test-Path $setup)) {
            $setup = Join-Path $env:TEMP 'OpenShellSetup_4_4_196.exe'
            try { Invoke-WebRequest 'https://github.com/Open-Shell/Open-Shell-Menu/releases/download/v4.4.196/OpenShellSetup_4_4_196.exe' -OutFile $setup -UseBasicParsing -TimeoutSec 180 } catch {}
        }
        if (Test-Path $setup) { Start-Process -FilePath $setup -ArgumentList '/qn', 'ADDLOCAL=StartMenu', '/norestart' -Wait -WindowStyle Hidden }
    }
    if (-not (Test-Path $menu)) { Write-Output 'Open-Shell could not be installed: the Windows taskbar would have no Start menu'; exit 1 }

    Set-Key $wl 'Shell' 'explorer.exe' 'String'

    Set-Key $adv 'DisabledHotkeys' 'SQ' 'String'

    Set-Key 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'SearchboxTaskbarMode' 0
    Set-Key $adv 'ShowTaskViewButton' 0

    Set-Key $osKey 'ShowedStyle2' 1
    Set-Key "$osKey\Settings" 'AutoStart' 1
    Set-Key "$osKey\Settings" 'MenuStyle' 'Win7' 'String'
    Set-Key "$osKey\Settings" 'SkinW7' 'Midnight' 'String'
    Write-Output 'Windows taskbar with a classic Start menu (Open-Shell). Sign out to apply.'
}
exit 0
