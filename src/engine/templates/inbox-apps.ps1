$families = @(
{{FAMILIES}}
)
$log = Join-Path $env:ProgramData 'ReimaginedOS\inbox-apps.log'
function L([string]$m) { Add-Content -LiteralPath $log -Value "$(Get-Date -Format s) $m" -ErrorAction SilentlyContinue }
$eol = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Appx\AppxAllUserStore\EndOfLife'
$n = 0
foreach ($p in @(Get-AppxPackage -AllUsers -ErrorAction SilentlyContinue | Where-Object { $_.PackageFamilyName -in $families })) {
    $sids = @($p.PackageUserInformation | Where-Object { $_.InstallState -eq 'Installed' } | ForEach-Object { $_.UserSecurityId.Sid } |
        Where-Object { $_ -and $_ -ne 'S-1-5-18' })
    if (-not $sids) { continue }
    try {
        foreach ($sid in $sids + 'S-1-5-18') { New-Item -Path "$eol\$sid\$($p.PackageFullName)" -Force -ErrorAction Stop | Out-Null }
        Remove-AppxPackage -Package $p.PackageFullName -AllUsers -ErrorAction Stop
        L "removed $($p.Name) for $($sids -join ', ')"; $n++
    } catch { L "could not remove $($p.Name): $($_.Exception.Message)" }
}
if ($n) { L "done: $n removed" }
