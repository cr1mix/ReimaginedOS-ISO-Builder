$ErrorActionPreference = 'Stop'
$recovery = Join-Path $env:windir 'System32\Recovery'
$work = Join-Path $env:TEMP 'ReimaginedOS-WinRE'
$mount = Join-Path $work 'mount'
$isoMounted = $null
function Find-Source {
    foreach ($d in Get-PSDrive -PSProvider FileSystem) {
        foreach ($n in 'install.wim', 'install.esd') {
            $p = Join-Path $d.Root "sources\$n"
            if (Test-Path $p) { return $p }
        }
    }
    return $null
}
try {
    $st = (reagentc /info) -join "`n"
    if ($st -match 'Windows RE status:\s+Enabled') { Write-Output 'WinRE is already installed and enabled.'; exit 0 }

    $src = Find-Source
    if (-not $src) {
        Add-Type -AssemblyName System.Windows.Forms
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = 'Select an official Windows 11 ISO (only Winre.wim is taken from it)'
        $dlg.Filter = 'Windows ISO (*.iso)|*.iso'
        if ($dlg.ShowDialog() -ne 'OK') { Write-Output 'Cancelled - no ISO selected.'; exit 1 }
        $isoMounted = $dlg.FileName
        $vol = Mount-DiskImage -ImagePath $isoMounted -PassThru | Get-Volume
        $src = Find-Source
        if (-not $src) { throw "no sources\install.wim or install.esd on $isoMounted ($($vol.DriveLetter):)" }
    }
    Write-Output "source: $src"
    New-Item -ItemType Directory -Force $mount | Out-Null
    $wim = $src
    if ($src -like '*.esd') {

        $wim = Join-Path $work 'tmp.wim'
        Write-Output 'exporting the ESD to a temporary WIM...'
        dism /English /Export-Image /SourceImageFile:$src /SourceIndex:1 /DestinationImageFile:$wim /Compress:fast | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "DISM export failed ($LASTEXITCODE)" }
    }
    dism /English /Mount-Image /ImageFile:$wim /Index:1 /MountDir:$mount /ReadOnly | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "DISM mount failed ($LASTEXITCODE)" }
    try {
        $re = Join-Path $mount 'Windows\System32\Recovery\Winre.wim'
        if (-not (Test-Path $re)) { throw 'this image has no Winre.wim (a ReimaginedOS ISO has none: use an official Windows 11 ISO)' }
        reagentc /disable | Out-Null
        New-Item -ItemType Directory -Force $recovery | Out-Null
        Copy-Item $re (Join-Path $recovery 'Winre.wim') -Force
    } finally { dism /English /Unmount-Image /MountDir:$mount /Discard | Out-Null }
    reagentc /setreimage /path $recovery | Out-Null
    reagentc /enable
    if (((reagentc /info) -join "`n") -notmatch 'Windows RE status:\s+Enabled') { throw 'reagentc could not enable WinRE' }
    Write-Output 'WinRE restored and enabled: Reset this PC and Startup Repair work again.'
} catch {
    Write-Output "WinRE restore FAILED: $($_.Exception.Message)"; exit 1
} finally {
    if ($isoMounted) { Dismount-DiskImage -ImagePath $isoMounted -ErrorAction SilentlyContinue | Out-Null }
    Remove-Item $work -Recurse -Force -ErrorAction SilentlyContinue
}
exit 0
