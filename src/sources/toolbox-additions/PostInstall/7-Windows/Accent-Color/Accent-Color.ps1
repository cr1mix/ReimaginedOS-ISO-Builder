param([ValidateSet('Red', 'Blue', 'Purple', 'Green', 'Orange', 'Gray')][string]$Color = 'Red')

$ErrorActionPreference = 'Stop'
$base = @{ Red = 'E5484D'; Blue = '0078D4'; Purple = '8B5CF6'; Green = '10B981'; Orange = 'F97316'; Gray = '6B7280' }[$Color]
function Mix([string]$hex, [int[]]$to, [double]$t) {
    $c = 0, 2, 4 | ForEach-Object { [Convert]::ToInt32($hex.Substring($_, 2), 16) }
    0..2 | ForEach-Object { [int][Math]::Round($c[$_] + ($to[$_] - $c[$_]) * $t) }
}

$shades = @((Mix $base 255,255,255 0.45), (Mix $base 255,255,255 0.30), (Mix $base 255,255,255 0.15), (Mix $base 0,0,0 0),
            (Mix $base 0,0,0 0.12), (Mix $base 0,0,0 0.30), (Mix $base 0,0,0 0.50), @(0, 0, 0))
[byte[]]$palette = foreach ($s in $shades) { [byte]$s[0]; [byte]$s[1]; [byte]$s[2]; [byte]0 }
function Abgr([int[]]$c) { [int](0xFF000000 -bor ($c[2] -shl 16) -bor ($c[1] -shl 8) -bor $c[0]) }
$main = $shades[3]; $dark = $shades[5]
$acc = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'
$dwm = 'HKCU:\Software\Microsoft\Windows\DWM'
if (-not (Test-Path $acc)) { New-Item $acc -Force | Out-Null }
Set-ItemProperty $acc -Name AccentPalette -Value $palette -Type Binary
Set-ItemProperty $acc -Name AccentColorMenu -Value (Abgr $main) -Type DWord
Set-ItemProperty $acc -Name StartColorMenu -Value (Abgr $dark) -Type DWord
Set-ItemProperty $dwm -Name AccentColor -Value (Abgr $main) -Type DWord
$argb = [int](0xC4000000 -bor ($main[0] -shl 16) -bor ($main[1] -shl 8) -bor $main[2])
Set-ItemProperty $dwm -Name ColorizationColor -Value $argb -Type DWord
Set-ItemProperty $dwm -Name ColorizationAfterglow -Value $argb -Type DWord

Set-ItemProperty 'HKCU:\Control Panel\Desktop' -Name AutoColorization -Value '0'
Add-Type @'
using System; using System.Runtime.InteropServices;
public static class RosAccent { [DllImport("user32.dll", CharSet = CharSet.Unicode)]
  public static extern IntPtr SendMessageTimeout(IntPtr h, uint m, UIntPtr w, string l, uint f, uint t, out UIntPtr r); }
'@
$r = [UIntPtr]::Zero
[void][RosAccent]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, 'ImmersiveColorSet', 2, 3000, [ref]$r)
Write-Output "Accent color: $Color (#$base)$(if ($Color -eq 'Red') { ' - the ReimaginedOS default' }). Windows that are already open pick it up when reopened."
exit 0
