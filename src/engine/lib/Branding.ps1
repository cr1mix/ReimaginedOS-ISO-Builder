function Get-AccentPaletteHex {
    $cols = @('F49497', 'EF7478', 'EA5E63', 'E5484D', 'CC3D42', 'A8282D', '7A1C1F', '000000')
    ($cols | ForEach-Object { $_.Substring(0, 2) + $_.Substring(2, 2) + $_.Substring(4, 2) + '00' }) -join ''
}

function Get-BrandingRegOps([string]$versionText, [string]$userName) {
    $abgr = '0xFF4D48E5'; $argb = '0xC4E5484D'
    $D = 'HKLM\OFFLINE_DEFAULT'; $S = 'HKLM\OFFLINE_SOFTWARE'
    $tuples = @(
        @(($S + '\Microsoft\Windows\CurrentVersion\OEMInformation'), 'Manufacturer', 'REG_SZ', "ReimaginedOS $versionText"),
        @(($S + '\Microsoft\Windows\CurrentVersion\OEMInformation'), 'Model', 'REG_SZ', 'made by cr1mix'),
        @(($S + '\Microsoft\Windows\CurrentVersion\OEMInformation'), 'SupportHours', 'REG_SZ', '24/7'),
        @(($S + '\Microsoft\Windows\CurrentVersion\OEMInformation'), 'SupportURL', 'REG_SZ', 'https://discord.com/invite/NjkgT7vXBb'),
        @(($S + '\Microsoft\Windows\CurrentVersion\OEMInformation'), 'Logo', 'REG_SZ', 'C:\Windows\System32\oobe\info\ReimaginedOS\logo.bmp'),
        @(($S + '\Microsoft\Windows NT\CurrentVersion'), 'RegisteredOwner', 'REG_SZ', 'cr1mix'),
        @(($S + '\Microsoft\Windows NT\CurrentVersion'), 'RegisteredOrganization', 'REG_SZ', 'ReimaginedOS'),
        @(($S + '\ReimaginedOS'), 'Installed', 'REG_DWORD', '1'),
        @(($S + '\ReimaginedOS'), 'Version', 'REG_SZ', $versionText),
        @(($S + '\ReimaginedOS'), 'Source', 'REG_SZ', 'ISO'),
        @(($S + '\Microsoft\Windows\CurrentVersion\PersonalizationCSP'), 'LockScreenImagePath', 'REG_SZ', 'C:\Windows\Web\Screen\ReimaginedOS-lock.jpg'),
        @(($S + '\Microsoft\Windows\CurrentVersion\PersonalizationCSP'), 'LockScreenImageUrl', 'REG_SZ', 'C:\Windows\Web\Screen\ReimaginedOS-lock.jpg'),
        @(($S + '\Microsoft\Windows\CurrentVersion\PersonalizationCSP'), 'LockScreenImageStatus', 'REG_DWORD', '1'),
        @(($S + '\Microsoft\Windows\CurrentVersion\Policies\Explorer'), 'UseDefaultTile', 'REG_DWORD', '1'),
        @(($D + '\Control Panel\Desktop'), 'Wallpaper', 'REG_SZ', 'C:\Windows\Web\Wallpaper\ReimaginedOS\ReimaginedOS.jpg'),
        @(($D + '\Control Panel\Desktop'), 'WallpaperStyle', 'REG_SZ', '10'),
        @(($D + '\Control Panel\Desktop'), 'TileWallpaper', 'REG_SZ', '0'),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'), 'AppsUseLightTheme', 'REG_DWORD', '0'),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'), 'SystemUsesLightTheme', 'REG_DWORD', '0'),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'), 'ColorPrevalence', 'REG_DWORD', '0'),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'), 'EnableTransparency', 'REG_DWORD', '1'),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'), 'AccentColorMenu', 'REG_DWORD', $abgr),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'), 'StartColorMenu', 'REG_DWORD', '0xFF423DCC'),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Explorer\Accent'), 'AccentPalette', 'REG_BINARY', (Get-AccentPaletteHex)),
        @(($D + '\Software\Microsoft\Windows\DWM'), 'AccentColor', 'REG_DWORD', $abgr),
        @(($D + '\Software\Microsoft\Windows\DWM'), 'ColorizationColor', 'REG_DWORD', $argb),
        @(($D + '\Software\Microsoft\Windows\DWM'), 'ColorizationAfterglow', 'REG_DWORD', $argb),
        @(($D + '\Software\Microsoft\Windows\DWM'), 'ColorPrevalence', 'REG_DWORD', '0'),
        @(($D + '\Software\Microsoft\Windows\DWM'), 'EnableWindowColorization', 'REG_DWORD', '0'),
        @(($D + '\Software\Microsoft\Windows\CurrentVersion\Themes'), 'CurrentTheme', 'REG_SZ', 'C:\Windows\Resources\Themes\ReimaginedOS.theme')
    )
    $c = '%SystemRoot%\Cursors\Cursor\base'; $a = '%SystemRoot%\Cursors\Cursor\purple'
    $map = [ordered]@{ 'AppStarting' = "$a\working.ani"; 'Arrow' = "$c\pointer.cur"; 'crosshair' = "$c\precision.cur"; 'precisionhair' = "$c\precision.cur"; 'Hand' = "$c\link.cur"; 'Help' = "$c\help.cur"; 'IBeam' = "$c\beam.cur"; 'No' = "$c\unavailable.cur"; 'NWPen' = "$c\handwriting.cur"; 'SizeAll' = "$c\move.cur"; 'SizeNESW' = "$c\dgn2.cur"; 'SizeNS' = "$c\vert.cur"; 'SizeNWSE' = "$c\dgn1.cur"; 'SizeWE' = "$c\horz.cur"; 'UpArrow' = "$c\alternate.cur"; 'Wait' = "$a\busy.ani"; 'Person' = "$c\person.cur"; 'Pin' = "$c\pin.cur" }
    $tuples += , @(($D + '\Control Panel\Cursors'), '(Default)', 'REG_SZ', 'Cursor')
    $tuples += , @(($D + '\Control Panel\Cursors'), 'Scheme Source', 'REG_DWORD', '1')
    foreach ($k in $map.Keys) { $tuples += , @(($D + '\Control Panel\Cursors'), $k, 'REG_EXPAND_SZ', $map[$k]) }
    $list = "$c\pointer.cur,$c\help.cur,$a\working.ani,$a\busy.ani,$c\precision.cur,$c\beam.cur,$c\handwriting.cur,$c\unavailable.cur,$c\vert.cur,$c\horz.cur,$c\dgn1.cur,$c\dgn2.cur,$c\move.cur,$c\alternate.cur,$c\link.cur,$c\pin.cur,$c\person.cur"
    $tuples += , @(($S + '\Microsoft\Windows\CurrentVersion\Control Panel\Cursors\Schemes'), 'Cursor', 'REG_EXPAND_SZ', $list)
    $tuples += , @(($D + '\Control Panel\Cursors\Schemes'), 'Cursor', 'REG_EXPAND_SZ', $list)
    for ($i = 0; $i -lt $tuples.Count; $i++) {
        $o = [object[]]$tuples[$i]
        if ($o.Count -ne 4) { throw "branding op $i has $($o.Count) fields" }
        [pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = [string]$o[0]; Name = [string]$o[1]; Type = [string]$o[2]; Data = [string]$o[3]; Source = 'branding' }
    }
}
