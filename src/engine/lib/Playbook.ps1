function ConvertFrom-PbScalar([string]$s) {
    $s = $s.Trim()
    if ($s.Length -ge 2 -and $s[0] -eq "'" -and $s[-1] -eq "'") { return $s.Substring(1, $s.Length - 2).Replace("''", "'") }
    if ($s.Length -ge 2 -and $s[0] -eq '"' -and $s[-1] -eq '"') { return $s.Substring(1, $s.Length - 2).Replace('\"', '"') }
    return $s
}

function ConvertFrom-PbFlowMap([string]$text) {
    $t = $text.Trim()
    if ($t.StartsWith('{')) { $t = $t.Substring(1) }
    if ($t.EndsWith('}')) { $t = $t.Substring(0, $t.Length - 1) }
    $parts = New-Object System.Collections.Generic.List[string]
    $sb = New-Object System.Text.StringBuilder
    $q = [char]0; $depth = 0
    for ($i = 0; $i -lt $t.Length; $i++) {
        $c = $t[$i]
        if ($q -ne [char]0) {
            [void]$sb.Append($c)
            if ($c -eq $q) {
                if ($q -eq "'" -and $i + 1 -lt $t.Length -and $t[$i + 1] -eq "'") { [void]$sb.Append("'"); $i++ } else { $q = [char]0 }
            }
            continue
        }
        if ($c -eq "'" -or $c -eq '"') { $q = $c; [void]$sb.Append($c); continue }
        if ($c -eq '[' -or $c -eq '{') { $depth++ }
        if ($c -eq ']' -or $c -eq '}') { $depth-- }
        if ($c -eq ',' -and $depth -eq 0) { $parts.Add($sb.ToString()); [void]$sb.Clear(); continue }
        [void]$sb.Append($c)
    }
    if ($sb.Length) { $parts.Add($sb.ToString()) }
    $h = [ordered]@{}
    foreach ($p in $parts) {
        $idx = $p.IndexOf(':')
        if ($idx -lt 1) { continue }
        $h[$p.Substring(0, $idx).Trim()] = ConvertFrom-PbScalar $p.Substring($idx + 1)
    }
    return $h
}

function Read-PbTaskFile([string]$file) {
    $lines = [IO.File]::ReadAllLines($file)
    $out = New-Object System.Collections.Generic.List[object]
    $i = 0
    while ($i -lt $lines.Count) {
        $line = $lines[$i]
        $m = [regex]::Match($line, '^(\s*)- !(\w+):\s*(.*)$')
        if (-not $m.Success) { $i++; continue }
        $ind = $m.Groups[1].Value.Length
        $tag = $m.Groups[2].Value
        $rest = $m.Groups[3].Value
        $props = $null
        if ($rest.TrimStart().StartsWith('{')) {
            $buf = $rest
            while (($buf.Split('{').Count) -gt ($buf.Split('}').Count) -and $i + 1 -lt $lines.Count) {
                $i++; $buf += ' ' + $lines[$i].Trim()
            }
            $props = ConvertFrom-PbFlowMap $buf
            $i++
        } else {
            $props = [ordered]@{}
            $i++
            while ($i -lt $lines.Count) {
                $l = $lines[$i]
                if ($l.Trim() -eq '') { $i++; continue }
                $li = $l.Length - $l.TrimStart().Length
                if ($li -le $ind) { break }
                $km = [regex]::Match($l, '^\s*([A-Za-z]+):\s*(.*)$')
                if (-not $km.Success) { $i++; continue }
                $k = $km.Groups[1].Value; $v = $km.Groups[2].Value
                if ($v -match '^[|>][-+]?\s*$') {
                    $blk = New-Object System.Collections.Generic.List[string]
                    $i++
                    while ($i -lt $lines.Count) {
                        $bl = $lines[$i]
                        $bli = $bl.Length - $bl.TrimStart().Length
                        if ($bl.Trim() -ne '' -and $bli -le $li) { break }
                        $blk.Add($bl); $i++
                    }
                    $props[$k] = ($blk -join "`n")
                    continue
                }
                $props[$k] = ConvertFrom-PbScalar $v
                $i++
            }
        }
        $out.Add([pscustomobject]@{ Tag = $tag; Props = $props; File = $file; Line = $m.Index })
    }
    return $out
}

function Get-PbDefaultOptions([string]$confPath) {
    [xml]$x = Get-Content -LiteralPath $confPath -Raw
    $sel = New-Object System.Collections.Generic.List[string]
    foreach ($p in $x.Playbook.FeaturePages.ChildNodes) {
        if ($p.LocalName -in 'RadioPage', 'RadioImagePage') { if ($p.DefaultOption) { $sel.Add($p.DefaultOption) } }
        elseif ($p.LocalName -eq 'CheckboxPage') {
            foreach ($o in $p.Options.CheckboxOption) { if ($o.IsChecked -eq 'true') { $sel.Add($o.Name) } }
        }
    }
    return [string[]]$sel.ToArray()
}

function Get-PbAllOptions([string]$confPath) {
    [xml]$x = Get-Content -LiteralPath $confPath -Raw
    $all = @()
    foreach ($p in $x.Playbook.FeaturePages.ChildNodes) {
        foreach ($o in @($p.Options.ChildNodes)) { if ($o.Name -and $o.LocalName -ne '#comment') { $all += [pscustomobject]@{ Name = $o.Name; Text = $o.Text; Page = $p.Description.Substring(0, [Math]::Min(60, $p.Description.Length)) } } }
    }
    return $all
}

function Get-PbActions([string]$configRoot, [string]$taskRel, [string[]]$selected, [string]$gate = '') {
    $file = Join-Path $configRoot $taskRel
    $res = New-Object System.Collections.Generic.List[object]
    foreach ($a in (Read-PbTaskFile $file)) {
        $opt = if ($a.Props.Contains('option')) { $a.Props['option'] } else { '' }
        $active = ($opt -eq '' -or $selected -contains $opt)
        if ($a.Tag -eq 'task') {
            if ($active) { foreach ($c in (Get-PbActions $configRoot $a.Props['path'] $selected $opt)) { $res.Add($c) } }
            continue
        }
        $a | Add-Member -NotePropertyName Option -NotePropertyValue $opt
        $a | Add-Member -NotePropertyName Active -NotePropertyValue $active
        $a | Add-Member -NotePropertyName TaskFile -NotePropertyValue $taskRel
        $res.Add($a)
    }
    return $res
}

function ConvertTo-OfflineRegPath([string]$p) {
    $p = $p.Trim().TrimEnd('\') -replace '^HKEY_LOCAL_MACHINE', 'HKLM' -replace '^HKEY_CURRENT_USER', 'HKCU' -replace '^HKEY_CLASSES_ROOT', 'HKCR' -replace '^HKEY_USERS', 'HKU' -replace '^(HKLM|HKCU|HKCR|HKU):', '$1'
    switch -Regex ($p) {
        '^HKLM\\SOFTWARE(\\|$)(.*)'                 { return ('HKLM\OFFLINE_SOFTWARE\' + $Matches[2]).TrimEnd('\') }
        '^HKLM\\SYSTEM\\CurrentControlSet(\\|$)(.*)' { return ('HKLM\OFFLINE_SYSTEM\ControlSet001\' + $Matches[2]).TrimEnd('\') }
        '^HKLM\\SYSTEM(\\|$)(.*)'                   { return ('HKLM\OFFLINE_SYSTEM\' + $Matches[2]).TrimEnd('\') }
        '^HKCR(\\|$)(.*)'                           { return ('HKLM\OFFLINE_SOFTWARE\Classes\' + $Matches[2]).TrimEnd('\') }
        '^HKCU(\\|$)(.*)'                           { return ('HKLM\OFFLINE_DEFAULT\' + $Matches[2]).TrimEnd('\') }
        '^HKU\\\.DEFAULT(\\|$)(.*)'                 { return ('HKLM\OFFLINE_DOTDEFAULT\' + $Matches[2]).TrimEnd('\') }
        default { return $null }
    }
}

function Get-UserTweakOps([string]$scriptPath, [string[]]$selected) {
    $ops = New-Object System.Collections.Generic.List[object]
    $skipped = New-Object System.Collections.Generic.List[string]
    $flags = @{ '$blockTel' = ($selected -contains 'block-telemetry'); '$rmAi' = ($selected -contains 'remove-ai') }
    $n = 0
    foreach ($line in [IO.File]::ReadAllLines($scriptPath)) {
        $n++
        $t = $line.Trim()
        if ($t -notmatch '(Set|Remove)-HiveReg\s+''') { continue }
        $cond = $true
        $cm = [regex]::Match($t, '^if \((.+?)\) \{ (.+?) \}(?: else \{ (.+?) \})?$')
        $calls = @($t)
        if ($cm.Success) {
            $c = $cm.Groups[1].Value.Trim()
            if ($flags.ContainsKey($c)) { $cond = $flags[$c] }
            elseif ($c -match "^\`$playOpts -contains '([\w-]+)'$") { $cond = $selected -contains $Matches[1] }
            elseif ($c -match "^-not \`$playOpts -contains '([\w-]+)'$|^-not \(\`$playOpts -contains '([\w-]+)'\)$") { $cond = -not ($selected -contains ($Matches[1] + $Matches[2])) }
            else { $skipped.Add("line $n (unknown condition): $t"); continue }
            $calls = if ($cond) { @($cm.Groups[2].Value) } elseif ($cm.Groups[3].Success) { @($cm.Groups[3].Value) } else { @() }
        }
        foreach ($call in $calls) {
            $sm = [regex]::Match($call, "^Set-HiveReg '([^']+)' '([^']*)' (.+?)(?: '(\w+)')?\s*;?$")
            $rm = [regex]::Match($call, "^Remove-HiveReg '([^']+)' '([^']*)'\s*;?$")
            if ($sm.Success) {
                $raw = $sm.Groups[3].Value.Trim(); $ty = if ($sm.Groups[4].Success) { $sm.Groups[4].Value } else { 'DWord' }
                $val = ConvertFrom-PbScalar $raw
                $kind = switch ($ty) { 'String' { 'REG_SZ' } 'ExpandString' { 'REG_EXPAND_SZ' } 'QWord' { 'REG_QWORD' } 'DWord' { 'REG_DWORD' } default { $null } }
                if (-not $kind -or ($kind -eq 'REG_DWORD' -and $val -notmatch '^-?(0x)?[0-9a-fA-F]+$')) { $skipped.Add("line $n (value form): $call"); continue }
                $ops.Add([pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = ('HKLM\OFFLINE_DEFAULT\' + $sm.Groups[1].Value); Name = $sm.Groups[2].Value; Type = $kind; Data = $val; Source = "apply-user-tweaks.ps1:$n" })
            } elseif ($rm.Success) {
                if ($rm.Groups[2].Value -eq '') { $ops.Add([pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = ('HKLM\OFFLINE_DEFAULT\' + $rm.Groups[1].Value); Name = ''; Type = ''; Data = ''; Source = "apply-user-tweaks.ps1:$n" }) }
                else { $ops.Add([pscustomobject]@{ Kind = 'regval'; Op = 'delete'; Path = ('HKLM\OFFLINE_DEFAULT\' + $rm.Groups[1].Value); Name = $rm.Groups[2].Value; Type = ''; Data = ''; Source = "apply-user-tweaks.ps1:$n" }) }
            } else { $skipped.Add("line $n (call form): $call") }
        }
    }
    return [pscustomobject]@{ Ops = $ops; Skipped = $skipped }
}

function ConvertTo-PbRegKind([string]$t) {
    switch ($t) { 'DWord' { 'REG_DWORD' } 'String' { 'REG_SZ' } 'ExpandString' { 'REG_EXPAND_SZ' } 'QWord' { 'REG_QWORD' } 'MultiString' { 'REG_MULTI_SZ' } default { $null } }
}

function Get-RuntimeRegOps($runtime) {
    $ops = New-Object System.Collections.Generic.List[object]
    $converted = @{}
    for ($i = 0; $i -lt $runtime.Count; $i++) {
        $r = $runtime[$i]; $b = [string]$r.Body; $hit = 0
        foreach ($m in [regex]::Matches($b, "@\('((?:Software|Control Panel|System)\\[^']+)',\s*'([^']+)',\s*('?[^,']*'?),\s*'(\w+)',\s*'[^']*'\)")) {
            $kind = ConvertTo-PbRegKind $m.Groups[4].Value
            if (-not $kind) { continue }
            $ops.Add([pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = 'HKLM\OFFLINE_DEFAULT\' + $m.Groups[1].Value; Name = $m.Groups[2].Value; Type = $kind; Data = (ConvertFrom-PbScalar $m.Groups[3].Value); Source = "$($r.Src) (per-user tuple)" }); $hit++
        }
        $vars = @{}
        foreach ($m in [regex]::Matches($b, "\`$(\w+)\s*=\s*'(HKLM:\\[^']+)'")) { $vars[$m.Groups[1].Value] = $m.Groups[2].Value }
        foreach ($m in [regex]::Matches($b, "Set-ItemProperty -Path \`$(\w+) -Name '([^']+)' -Value ('[^']*'|[-\w.]+) -Type (\w+)")) {
            if (-not $vars.ContainsKey($m.Groups[1].Value)) { continue }
            $kind = ConvertTo-PbRegKind $m.Groups[4].Value; if (-not $kind) { continue }
            $mp = ConvertTo-OfflineRegPath $vars[$m.Groups[1].Value]; if (-not $mp) { continue }
            $ops.Add([pscustomobject]@{ Kind = 'regval'; Op = 'add'; Path = $mp; Name = $m.Groups[2].Value; Type = $kind; Data = (ConvertFrom-PbScalar $m.Groups[3].Value); Source = "$($r.Src) (ps literal)" }); $hit++
        }
        foreach ($m in [regex]::Matches($b, "Remove-ItemProperty -Path '(HKLM:\\[^']+)' -Name '([^']+)'")) {
            $mp = ConvertTo-OfflineRegPath $m.Groups[1].Value; if (-not $mp) { continue }
            $ops.Add([pscustomobject]@{ Kind = 'regval'; Op = 'delete'; Path = $mp; Name = $m.Groups[2].Value; Type = ''; Data = ''; Source = "$($r.Src) (ps literal)" }); $hit++
        }
        foreach ($m in [regex]::Matches($b, "Remove-Item -Path '(HKLM:\\[^']+)' -Recurse")) {
            $mp = ConvertTo-OfflineRegPath $m.Groups[1].Value; if (-not $mp) { continue }
            $ops.Add([pscustomobject]@{ Kind = 'regkey'; Op = 'delete'; Path = $mp; Name = ''; Type = ''; Data = ''; Source = "$($r.Src) (ps literal)" }); $hit++
        }
        if ($hit -gt 0) { $converted[$i] = $hit }
    }
    return [pscustomobject]@{ Ops = $ops; Converted = $converted }
}

function New-OfflinePlan([string]$playbookRoot, [string[]]$selected) {
    $cfg = Join-Path $playbookRoot 'Configuration'
    $acts = Get-PbActions $cfg 'main.yml' $selected
    $reg = New-Object System.Collections.Generic.List[object]
    $svc = New-Object System.Collections.Generic.List[object]
    $tasks = New-Object System.Collections.Generic.List[object]
    $appx = New-Object System.Collections.Generic.List[object]
    $runtime = New-Object System.Collections.Generic.List[object]
    $unmapped = New-Object System.Collections.Generic.List[object]
    foreach ($a in $acts) {
        if (-not $a.Active) { continue }
        $p = $a.Props; $src = "$($a.TaskFile)"
        switch ($a.Tag) {
            'registryValue' {
                $op = if ($p.Contains('operation')) { $p['operation'] } else { 'add' }
                $mp = ConvertTo-OfflineRegPath $p['path']
                if (-not $mp) { $unmapped.Add([pscustomobject]@{ Src = $src; What = "registryValue $($p['path'])\$($p['value'])" }); break }
                $reg.Add([pscustomobject]@{ Kind = 'regval'; Op = $op; Path = $mp; Name = [string]$p['value']; Type = [string]$p['type']; Data = [string]$p['data']; Source = $src })
            }
            'registryKey' {
                $op = if ($p.Contains('operation')) { $p['operation'] } else { 'add' }
                $mp = ConvertTo-OfflineRegPath $p['path']
                if (-not $mp) { $unmapped.Add([pscustomobject]@{ Src = $src; What = "registryKey $($p['path'])" }); break }
                $reg.Add([pscustomobject]@{ Kind = 'regkey'; Op = $op; Path = $mp; Name = ''; Type = ''; Data = ''; Source = $src })
            }
            'service' { $svc.Add([pscustomobject]@{ Name = $p['name']; Op = $p['operation']; Startup = $p['startup']; Source = $src }) }
            'scheduledTask' { $tasks.Add([pscustomobject]@{ Path = $p['path']; Op = $p['operation']; Source = $src }) }
            'appx' { $appx.Add([pscustomobject]@{ Name = $p['name']; Op = $p['operation']; Type = $p['type']; Source = $src }) }
            'writeStatus' { }
            'taskKill' { }
            default {
                $body = ''
                foreach ($k in 'command', 'exe', 'args') { if ($p.Contains($k)) { $body += [string]$p[$k] + ' ' } }
                $runtime.Add([pscustomobject]@{ Tag = $a.Tag; Src = $src; Option = $a.Option; Body = $body.Trim() })
            }
        }
    }
    $ut = Get-UserTweakOps (Join-Path $playbookRoot 'Executables\Scripts\apply-user-tweaks.ps1') $selected
    $rt = Get-RuntimeRegOps $runtime
    for ($i = 0; $i -lt $runtime.Count; $i++) { $runtime[$i] | Add-Member -NotePropertyName ConvertedOps -NotePropertyValue ([int]$rt.Converted[$i]) -Force }
    return [pscustomobject]@{ Selected = $selected; Registry = $reg; RuntimeRegistry = $rt.Ops; UserRegistry = $ut.Ops; UserSkipped = $ut.Skipped; Services = $svc; Tasks = $tasks; Appx = $appx; Runtime = $runtime; Unmapped = $unmapped }
}
