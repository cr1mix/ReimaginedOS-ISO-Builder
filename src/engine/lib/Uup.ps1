function Test-UupFolder([string]$path) { (Test-Path -LiteralPath $path -PathType Container) -and (Test-Path -LiteralPath "$path\professional_en-us.esd") }

function Expand-SourceUup([string]$dir) {
    $tmp = "$($P.Work)\uup"; $src = "$($P.Work)\source"; $refs = "$tmp\refs"
    foreach ($d in $tmp, $src) { if (Test-Path $d) { Remove-Item $d -Recurse -Force } }
    New-Item -ItemType Directory -Force $refs, $src | Out-Null
    $meta = "$dir\professional_en-us.esd"
    Invoke-Native $P.Wimlib @('apply', $meta, '1', $src, '--no-acls')

    foreach ($cab in Get-ChildItem -LiteralPath $dir -Filter *.cab | Where-Object { $_.Name -notmatch '^Windows11\.0-KB|^DesktopDeployment|AggregatedMetadata' }) {
        $x = "$tmp\cab"; if (Test-Path $x) { Remove-Item $x -Recurse -Force }; New-Item -ItemType Directory -Force $x | Out-Null
        Invoke-Native "$env:SystemRoot\System32\expand.exe" @('-F:*', $cab.FullName, $x) | Out-Null
        Invoke-Native $P.Wimlib @('capture', $x, "$refs\$($cab.BaseName).esd", $cab.BaseName, '--compress=none', '--no-acls', '--norpfix') | Out-Null
    }
    $ref = @("--ref=$dir\*.esd")
    if (Get-ChildItem $refs -Filter *.esd) { $ref += "--ref=$refs\*.esd" }

    $winre = "$tmp\winre.wim"
    Invoke-Native $P.Wimlib (@('export', $meta, '2', $winre, '--compress=LZX', '--boot') + $ref)
    $install = "$tmp\install.wim"
    Invoke-Native $P.Wimlib (@('export', $meta, '3', $install, '--compress=LZX') + $ref)
    Remove-Item $refs -Recurse -Force

    foreach ($cab in Get-ChildItem -LiteralPath $dir -Filter 'Windows11.0-KB*.cab') {
        switch (Get-UupCabKind $cab.FullName) {
            'Setup' { Invoke-Native "$env:SystemRoot\System32\expand.exe" @('-F:*', $cab.FullName, "$src\sources") | Out-Null; Note "setup files: $($cab.Name)" }
            'SafeOs' { Update-WinRe $winre $cab.FullName; Note "recovery: $($cab.Name)" }
        }
    }
    Invoke-Wimlib-Update $install 1 @("add '$winre' '\Windows\System32\Recovery\Winre.wim'")

    $boot = "$src\sources\boot.wim"
    Invoke-Native $P.Wimlib @('export', $winre, '1', $boot, 'Microsoft Windows PE (x64)', 'Microsoft Windows PE (x64)')
    Invoke-Native $P.Wimlib @('export', $winre, '1', $boot, 'Microsoft Windows Setup (x64)', 'Microsoft Windows Setup (x64)', '--boot')
    $cmds = @("add '$src\setup.exe' '\setup.exe'")
    foreach ($f in Get-Content "$pl\uup\boot-files.txt") { if (Test-Path -LiteralPath "$src\sources\$f") { $cmds += "add '$src\sources\$f' '\sources\$f'" } }
    Invoke-Wimlib-Update $boot 2 $cmds
    Invoke-Native $P.Wimlib @('info', $boot, '2', '--image-property', 'FLAGS=2')
    $P.Iso = $src
    $P.Install = $install
    $script:UupUpdates = $dir
}

function Get-UupCabKind([string]$cab) {
    $x = "$($P.Work)\uup\kind"; if (Test-Path $x) { Remove-Item $x -Recurse -Force }; New-Item -ItemType Directory -Force $x | Out-Null
    Invoke-Native "$env:SystemRoot\System32\expand.exe" @('-F:update.mum', $cab, $x) | Out-Null
    $mum = Get-ChildItem $x -Recurse -Filter update.mum | Select-Object -First 1
    if (-not $mum) { return 'Setup' }
    $text = [IO.File]::ReadAllText($mum.FullName)
    if ($text -match 'Package_for_SafeOSDU') { 'SafeOs' } elseif ($text -match 'Package_for_DotNetRollup') { 'DotNet' } else { 'Windows' }
}

function Update-WinRe([string]$wim, [string]$cab) {
    $m = $P.MountRe; New-Item -ItemType Directory -Force $m | Out-Null
    Dism @('/Mount-Image', "/ImageFile:$wim", '/Index:1', "/MountDir:$m")
    try { Dism @("/Image:$m", '/Add-Package', "/PackagePath:$cab"); Dism @('/Unmount-Image', "/MountDir:$m", '/Commit') }
    catch { & dism.exe /English /Unmount-Image /MountDir:$m /Discard | Out-Null; throw }
}

function Invoke-Wimlib-Update([string]$wim, [int]$index, [string[]]$commands) {
    Test-Cancel
    $commands | & $P.Wimlib update $wim $index
    $code = $LASTEXITCODE
    Test-Cancel
    if ($code -ne 0) { throw "wimlib update failed ($code): $wim" }
}

function Add-UupUpdates {
    if (-not $script:UupUpdates) { return }
    Step 'Windows updates'
    $scratch = "$($P.Work)\scratch"; New-Item -ItemType Directory -Force $scratch | Out-Null
    $files = @(Get-ChildItem -LiteralPath $script:UupUpdates -File | Where-Object Name -match '^Windows11\.0-KB')
    $cabs = @($files | Where-Object Extension -eq '.cab')
    $msu = "$($P.Work)\uup\msu"; if (Test-Path $msu) { Remove-Item $msu -Recurse -Force }; New-Item -ItemType Directory -Force $msu | Out-Null
    foreach ($f in $files | Where-Object Extension -eq '.msu') {
        try { New-Item -ItemType HardLink -Path "$msu\$($f.Name)" -Target $f.FullName -ErrorAction Stop | Out-Null } catch { Copy-Item -LiteralPath $f.FullName $msu }
    }
    $order = @(Get-ChildItem $msu -Filter *.msu | Sort-Object { [int]($_.Name -replace '^.*KB(\d+).*$', '$1') } | Select-Object -Last 1)
    foreach ($kind in 'Windows', 'DotNet') { $order += @($cabs | Where-Object { (Get-UupCabKind $_.FullName) -eq $kind }) }
    foreach ($f in $order) { Dism @("/Image:$($P.Mount)", '/Add-Package', "/PackagePath:$($f.FullName)", "/ScratchDir:$scratch"); Note "added: $($f.Name)" }
    Remove-Item $msu -Recurse -Force
    Remove-Item $scratch -Recurse -Force -ErrorAction SilentlyContinue
}

function Add-UupApps {
    if (-not $script:UupUpdates) { return }
    $dir = $script:UupUpdates
    if (-not (Test-Path -LiteralPath "$dir\Apps")) { throw 'The Windows apps are missing from the download. Start the download again in the app, it only gets what is missing.' }
    $x = "$($P.Work)\uup\apps"; if (Test-Path $x) { Remove-Item $x -Recurse -Force }; New-Item -ItemType Directory -Force $x | Out-Null
    $meta = Get-ChildItem -LiteralPath $dir -Filter *.AggregatedMetadata.cab | Select-Object -First 1
    $list = 'DesktopTargetCompDB_App_Neutral.xml'
    Invoke-Native "$env:SystemRoot\System32\expand.exe" @("-F:$list.cab", $meta.FullName, $x) | Out-Null
    Invoke-Native "$env:SystemRoot\System32\expand.exe" @("$x\$list.cab", "$x\$list") | Out-Null
    $db = ([xml][IO.File]::ReadAllText("$x\$list")).CompDB
    $file = @{}
    foreach ($pk in $db.Packages.Package) { $file[$pk.ID] = "$dir\$(@($pk.Payload.PayloadItem)[0].Path -replace '^UUP\\Desktop\\', '')" }
    $main = @{}
    foreach ($f in $db.Features.Feature) { $main[$f.FeatureID] = $file[@($f.Packages.Package)[0].ID] }
    foreach ($f in $db.Features.Feature | Where-Object { $_.Type -notlike '*Framework' -and (Test-Path -LiteralPath $main[$_.FeatureID]) }) {
        $name = ($f.FeatureID -split '_')[0]
        if (-not ($KeepAppx | Where-Object { $name -like $_ })) { continue }
        $license = "$x\$($f.FeatureID).xml"
        [IO.File]::WriteAllText($license, ($f.CustomInformation.CustomInfo | Where-Object Key -eq 'licensedata').InnerText.Trim())
        $argv = @("/Image:$($P.Mount)", '/Add-ProvisionedAppxPackage', "/PackagePath:$($main[$f.FeatureID])", "/LicensePath:$license", '/Region:all')
        foreach ($d in $f.Dependencies.Feature) { if ($d) { $argv += "/DependencyPackagePath:$($main[$d.FeatureID])" } }
        if (@($f.InitialIntents.InitialIntent.Value) -contains 'PREFERSTUB') { $argv += '/StubPackageOption:InstallFull' }
        Dism $argv
        Note "app added: $name"
    }
    Remove-Item $x -Recurse -Force
}

function Add-UupEdge {
    if (-not $script:UupUpdates -or -not (Has 'keep-edge')) { return }
    if (-not (Test-Path -LiteralPath "$script:UupUpdates\Edge.wim")) { throw 'Microsoft Edge is missing from the download. Start the download again in the app, it only gets what is missing.' }
    Dism @("/Image:$($P.Mount)", '/Add-Edge', "/SupportPath:$script:UupUpdates")
    Note 'app added: Microsoft Edge'
}
