param([string]$Folder)
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
. "$PSScriptRoot\Devices.ps1"
$system = Join-Path $env:SystemRoot 'System32'
if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { Write-Output 'Run as administrator - nothing was changed.'; exit 1 }
if (-not $Folder) {
    Add-Type -AssemblyName System.Windows.Forms
    $pick = New-Object Windows.Forms.FolderBrowserDialog
    $pick.Description = 'Folder or USB stick with the drivers'
    $pick.ShowNewFolderButton = $false
    $pick.RootFolder = 'MyComputer'
    $top = New-Object Windows.Forms.Form -Property @{ TopMost = $true; ShowInTaskbar = $false }
    if ($pick.ShowDialog($top) -ne 'OK') { Write-Output 'No folder was picked.'; exit 0 }
    $Folder = $pick.SelectedPath
}
if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { Write-Output "Folder not found: $Folder"; exit 1 }
$full = [IO.Path]::GetFullPath($Folder).TrimEnd('\') + '\'
$windows = $env:SystemRoot.TrimEnd('\') + '\'
if ($windows.StartsWith($full, 'OrdinalIgnoreCase') -or $full.StartsWith($windows, 'OrdinalIgnoreCase')) { Write-Output "That is the drive with Windows on it. Pick the USB stick, or the folder the drivers are in."; exit 1 }
$before = @(Get-RosDevices)
$tmp = Join-Path $env:SystemRoot ('Temp\ReimaginedOS-Drivers-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
$sources = New-Object Collections.Generic.List[string]
$added = 0; $refused = 0
try {
    if (Get-ChildItem -LiteralPath $Folder -Recurse -Filter '*.inf' -File -ErrorAction SilentlyContinue | Select-Object -First 1) { $sources.Add($Folder) }
    $n = 0
    foreach ($a in Get-ChildItem -LiteralPath $Folder -Recurse -File -ErrorAction SilentlyContinue | Where-Object Extension -in '.zip', '.cab') {
        $to = Join-Path $tmp ([string]$n++)
        New-Item -ItemType Directory -Force $to | Out-Null
        try {
            if ($a.Extension -eq '.zip') { Expand-Archive -LiteralPath $a.FullName -DestinationPath $to -Force }
            else { & "$system\expand.exe" '-F:*' $a.FullName $to | Out-Null }
        } catch { Write-Output "$($a.Name) can't be opened: $($_.Exception.Message)" }
        if (Get-ChildItem $to -Recurse -Filter '*.inf' | Select-Object -First 1) { $sources.Add($to) }
    }
    if (-not $sources.Count) {
        if (Get-ChildItem -LiteralPath $Folder -Filter '*.exe' -File) { Write-Output 'There are no driver files in this folder, only programs. Start the installer in it yourself.' }
        else { Write-Output 'There are no driver files (.inf) in this folder.' }
        exit 1
    }
    foreach ($s in $sources) {
        foreach ($inf in Get-ChildItem -LiteralPath $s -Recurse -Filter '*.inf' -File -ErrorAction SilentlyContinue | Where-Object Name -ne 'autorun.inf') {
            & "$system\pnputil.exe" /add-driver $inf.FullName /install | Out-Null
            if ($LASTEXITCODE -in 0, 259, 3010, 1641) { $added++; Write-Output "Added: $($inf.Name)" }
            else { $refused++; Write-Output "Refused by Windows: $($inf.Name) (code $LASTEXITCODE)" }
        }
    }
    & "$system\pnputil.exe" /scan-devices | Out-Null
    Start-Sleep -Seconds 3
} finally { Remove-Item $tmp -Recurse -Force -ErrorAction SilentlyContinue }
$after = @(Get-RosDevices | ForEach-Object Id)
$fixed = @($before | Where-Object { $_.Id -notin $after }).Count
$text = "$added drivers added"
if ($refused) { $text += ", $refused refused by Windows" }
if ($before.Count) { $text += ". $fixed of $($before.Count) devices got their driver" }
Write-Output "$text."
if (-not $added) { exit 1 }
exit 0
