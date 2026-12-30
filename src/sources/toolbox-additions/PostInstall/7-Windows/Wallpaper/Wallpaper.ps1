param([ValidateSet('ReimaginedOS', 'Clean', 'Black')][string]$Style = 'ReimaginedOS')

$ErrorActionPreference = 'Stop'
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class RosWall { [DllImport("user32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  public static extern bool SystemParametersInfo(uint a, uint b, string c, uint f); }
'@
$dir = "$env:SystemRoot\Web\Wallpaper\ReimaginedOS"
$desk = 'HKCU:\Control Panel\Desktop'
if ($Style -eq 'Black') {
    Set-ItemProperty 'HKCU:\Control Panel\Colors' -Name Background -Value '0 0 0'
    $file = ''
} else {
    $file = Join-Path $dir $(if ($Style -eq 'Clean') { 'ReimaginedOS-Clean.jpg' } else { 'ReimaginedOS.jpg' })
    if (-not (Test-Path -LiteralPath $file)) { Write-Output "Wallpaper file missing: $file"; exit 1 }
    Set-ItemProperty $desk -Name WallpaperStyle -Value '10'
    Set-ItemProperty $desk -Name TileWallpaper -Value '0'
}

if (-not [RosWall]::SystemParametersInfo(0x14, 0, $file, 3)) { Write-Output 'Windows refused the wallpaper change'; exit 1 }
Write-Output $(switch ($Style) { 'Black' { 'Wallpaper: solid black' } 'Clean' { 'Wallpaper: ReimaginedOS (clean, no wordmark)' } default { 'Wallpaper: ReimaginedOS (default)' } })
exit 0
