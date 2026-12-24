if (-not ('RosReg' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
using System.Collections.Generic;
public static class RosReg {
    static readonly UIntPtr HKLM = new UIntPtr(0x80000002u);
    const int KEY_ALL_ACCESS = 0xF003F, KEY_READ = 0x20019, REG_OPTION_BACKUP_RESTORE = 4;
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegCreateKeyEx(UIntPtr h, string sub, int res, string cls, int opt, int sam, IntPtr sa, out UIntPtr r, out int disp);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegOpenKeyEx(UIntPtr h, string sub, int opt, int sam, out UIntPtr r);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegSetValueEx(UIntPtr h, string name, int res, int type, byte[] data, int len);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegDeleteValue(UIntPtr h, string name);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegDeleteTree(UIntPtr h, string sub);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegDeleteKeyEx(UIntPtr h, string sub, int sam, int res);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegQueryValueEx(UIntPtr h, string name, IntPtr res, out int type, byte[] data, ref int len);
    [DllImport("advapi32.dll", CharSet = CharSet.Unicode)] static extern int RegEnumKeyEx(UIntPtr h, int idx, System.Text.StringBuilder name, ref int len, IntPtr res, IntPtr cls, IntPtr clen, IntPtr ft);
    [DllImport("advapi32.dll")] static extern int RegCloseKey(UIntPtr h);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool OpenProcessToken(IntPtr p, int acc, out IntPtr t);
    [DllImport("advapi32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool LookupPrivilegeValue(string sys, string name, out long luid);
    [DllImport("advapi32.dll", SetLastError = true)] static extern bool AdjustTokenPrivileges(IntPtr t, bool dis, ref TP n, int len, IntPtr p, IntPtr r);
    [DllImport("kernel32.dll")] static extern IntPtr GetCurrentProcess();
    [StructLayout(LayoutKind.Sequential, Pack = 4)] struct TP { public int Count; public long Luid; public int Attr; }
    public static void EnablePrivilege(string name) {
        IntPtr tok; if (!OpenProcessToken(GetCurrentProcess(), 0x28, out tok)) throw new Exception("OpenProcessToken");
        TP tp = new TP(); tp.Count = 1; tp.Attr = 2;
        if (!LookupPrivilegeValue(null, name, out tp.Luid)) throw new Exception("LookupPrivilegeValue " + name);
        AdjustTokenPrivileges(tok, false, ref tp, 0, IntPtr.Zero, IntPtr.Zero);
    }
    static UIntPtr Create(string sub) {
        UIntPtr k; int d; int rc = RegCreateKeyEx(HKLM, sub, 0, null, REG_OPTION_BACKUP_RESTORE, KEY_ALL_ACCESS, IntPtr.Zero, out k, out d);
        if (rc != 0) throw new Exception("RegCreateKeyEx " + sub + " rc=" + rc); return k;
    }
    public static bool KeyExists(string sub) {
        UIntPtr k; int rc = RegOpenKeyEx(HKLM, sub, 0, KEY_READ, out k); if (rc == 0) { RegCloseKey(k); return true; } return false;
    }
    public static void SetValue(string sub, string name, int type, byte[] data) {
        UIntPtr k = Create(sub);
        try { int rc = RegSetValueEx(k, name, 0, type, data, data.Length); if (rc != 0) throw new Exception("RegSetValueEx " + sub + "\\" + name + " rc=" + rc); }
        finally { RegCloseKey(k); }
    }
    public static void CreateKey(string sub) { RegCloseKey(Create(sub)); }
    public static int DeleteValue(string sub, string name) {
        if (!KeyExists(sub)) return 2;
        UIntPtr k = Create(sub); try { return RegDeleteValue(k, name); } finally { RegCloseKey(k); }
    }
    public static int DeleteKey(string sub) {
        if (!KeyExists(sub)) return 2;
        UIntPtr k = Create(sub);
        try { RegDeleteTree(k, null); } finally { RegCloseKey(k); }
        int i = sub.LastIndexOf('\\'); string parent = sub.Substring(0, i), leaf = sub.Substring(i + 1);
        UIntPtr p = Create(parent); try { return RegDeleteKeyEx(p, leaf, 0x0100, 0); } finally { RegCloseKey(p); }
    }
    public static byte[] GetValue(string sub, string name, out int type) {
        type = 0; UIntPtr k; if (RegOpenKeyEx(HKLM, sub, 0, KEY_READ, out k) != 0) return null;
        try { int len = 0; if (RegQueryValueEx(k, name, IntPtr.Zero, out type, null, ref len) != 0) return null;
              byte[] b = new byte[len]; if (RegQueryValueEx(k, name, IntPtr.Zero, out type, b, ref len) != 0) return null; return b; }
        finally { RegCloseKey(k); }
    }
    public static string[] SubKeys(string sub) {
        List<string> l = new List<string>(); UIntPtr k; if (RegOpenKeyEx(HKLM, sub, 0, KEY_READ, out k) != 0) return l.ToArray();
        try { for (int i = 0; ; i++) { var sb = new System.Text.StringBuilder(512); int n = 512; if (RegEnumKeyEx(k, i, sb, ref n, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero, IntPtr.Zero) != 0) break; l.Add(sb.ToString()); } }
        finally { RegCloseKey(k); } return l.ToArray();
    }
}
'@
}

$script:OfflineHives = [ordered]@{}
$script:OfflineHiveMap = [ordered]@{
    'OFFLINE_SOFTWARE'   = 'Windows\System32\config\SOFTWARE'
    'OFFLINE_SYSTEM'     = 'Windows\System32\config\SYSTEM'
    'OFFLINE_DOTDEFAULT' = 'Windows\System32\config\DEFAULT'
    'OFFLINE_DEFAULT'    = 'Users\Default\NTUSER.DAT'
}

function Assert-OfflinePath([string]$path) {
    if ($path -notmatch '^HKLM\\OFFLINE_(SOFTWARE|SYSTEM|DEFAULT|DOTDEFAULT)(\\|$)') { throw "ABORT: registry path is not an OFFLINE_ hive: $path" }
    $hive = ($path -split '\\')[1]
    if (-not $script:OfflineHives.Contains($hive)) { throw "ABORT: hive $hive is not loaded (path $path)" }
    return $path.Substring(5)
}

function Mount-OfflineHives([string]$mountDir, [string[]]$which = @($script:OfflineHiveMap.Keys)) {
    [RosReg]::EnablePrivilege('SeBackupPrivilege'); [RosReg]::EnablePrivilege('SeRestorePrivilege'); [RosReg]::EnablePrivilege('SeTakeOwnershipPrivilege')
    foreach ($h in $which) {
        $file = Join-Path $mountDir $script:OfflineHiveMap[$h]
        if (-not (Test-Path -LiteralPath $file)) { throw "hive file missing: $file" }
        if ($file -notlike "$mountDir*") { throw "ABORT: hive file outside mount dir" }
        & reg.exe load "HKLM\$h" $file | Out-Null
        if ($LASTEXITCODE -ne 0) { throw "reg load HKLM\$h failed" }
        $script:OfflineHives[$h] = $file
    }
}

function Dismount-OfflineHives {
    [GC]::Collect(); [GC]::WaitForPendingFinalizers()
    foreach ($h in @($script:OfflineHives.Keys)) {
        for ($try = 1; $try -le 10; $try++) {
            & cmd.exe /d /c "reg.exe unload `"HKLM\$h`" >nul 2>&1"
            if ($LASTEXITCODE -eq 0 -or -not (Test-Path "Registry::HKEY_LOCAL_MACHINE\$h")) { break }
            Start-Sleep -Milliseconds 700; [GC]::Collect()
        }
        $script:OfflineHives.Remove($h)
    }
    foreach ($k in (Get-ChildItem 'Registry::HKEY_LOCAL_MACHINE' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like 'OFFLINE_*' })) {
        & cmd.exe /d /c ("reg.exe unload `"HKLM\" + $k.PSChildName + "`" >nul 2>&1")
    }
}

function ConvertTo-RegBytes([string]$type, [string]$data) {
    switch ($type) {
        'REG_DWORD' {
            $d = $data.Trim(); if ($d -eq '') { $d = '0' }
            $v = if ($d -match '^0x') { [Convert]::ToUInt32($d.Substring(2), 16) } elseif ($d -match '^-') { [uint32]([int64]$d -band 0xFFFFFFFF) } else { [uint32][uint64]$d }
            return @(4, [BitConverter]::GetBytes([uint32]$v))
        }
        'REG_QWORD' {
            $d = $data.Trim(); $v = if ($d -match '^0x') { [Convert]::ToUInt64($d.Substring(2), 16) } else { [uint64]$d }
            return @(11, [BitConverter]::GetBytes([uint64]$v))
        }
        'REG_SZ' { return @(1, [Text.Encoding]::Unicode.GetBytes($data + [char]0)) }
        'REG_EXPAND_SZ' { return @(2, [Text.Encoding]::Unicode.GetBytes($data + [char]0)) }
        'REG_MULTI_SZ' {
            $parts = $data -split '\\0|\r?\n'
            return @(7, [Text.Encoding]::Unicode.GetBytes((($parts | Where-Object { $_ -ne '' }) -join [char]0) + [char]0 + [char]0))
        }
        'REG_BINARY' {
            $h = ($data -replace '[\s,]', ''); if ($h.Length % 2) { throw "odd hex length" }
            $b = New-Object byte[] ($h.Length / 2); for ($i = 0; $i -lt $b.Length; $i++) { $b[$i] = [Convert]::ToByte($h.Substring($i * 2, 2), 16) }
            return @(3, $b)
        }
        'REG_NONE' { return @(0, [byte[]]@()) }
        default { throw "unsupported type '$type'" }
    }
}

function Set-OfflineValue([string]$path, [string]$name, [string]$type, [string]$data) {
    $sub = Assert-OfflinePath $path
    $tb = ConvertTo-RegBytes $type $data
    $n = if ($name -eq '(Default)') { '' } else { $name }
    [RosReg]::SetValue($sub, $n, [int]$tb[0], [byte[]]$tb[1])
}
function Remove-OfflineValue([string]$path, [string]$name) { $sub = Assert-OfflinePath $path; return [RosReg]::DeleteValue($sub, $name) }
function Remove-OfflineKey([string]$path) {
    $sub = Assert-OfflinePath $path
    if (($sub -split '\\').Count -lt 3) { throw "ABORT: refusing to delete a hive root or top-level key: $path" }
    return [RosReg]::DeleteKey($sub)
}
function New-OfflineKey([string]$path) { $sub = Assert-OfflinePath $path; [RosReg]::CreateKey($sub) }
function Test-OfflineKey([string]$path) { $sub = Assert-OfflinePath $path; return [RosReg]::KeyExists($sub) }
function Get-OfflineSubKeys([string]$path) { $sub = Assert-OfflinePath $path; return [RosReg]::SubKeys($sub) }
function Get-OfflineDword([string]$path, [string]$name) {
    $sub = Assert-OfflinePath $path; $t = 0; $b = [RosReg]::GetValue($sub, $name, [ref]$t)
    if ($null -eq $b -or $t -ne 4) { return $null }; return [BitConverter]::ToUInt32($b, 0)
}

function Get-OfflineString([string]$path, [string]$name) {
    $sub = Assert-OfflinePath $path; $t = 0; $b = [RosReg]::GetValue($sub, $name, [ref]$t)
    if ($null -eq $b -or ($t -ne 1 -and $t -ne 2)) { return $null }; return [Text.Encoding]::Unicode.GetString($b).TrimEnd([char]0)
}

function Remove-OfflineTaskFolder([string]$mountDir, [string]$folder) {
    $tc = 'HKLM\OFFLINE_SOFTWARE\Microsoft\Windows NT\CurrentVersion\Schedule\TaskCache'
    $tree = "$tc\Tree" + $folder.TrimEnd('\')
    $n = 0
    $walk = { param($k) foreach ($s in (Get-OfflineSubKeys $k)) { & $walk "$k\$s" }
        $id = Get-OfflineString $k 'Id'
        if ($id) { foreach ($sub in 'Tasks', 'Plain', 'Logon', 'Boot', 'Maintenance') { $null = Remove-OfflineKey "$tc\$sub\$id" }; $script:taskCount++ } }
    $script:taskCount = 0
    if (Test-OfflineKey $tree) { & $walk $tree; $null = Remove-OfflineKey $tree }
    $n = $script:taskCount
    $files = Join-Path $mountDir ('Windows\System32\Tasks' + $folder)
    if (Test-Path -LiteralPath $files) { Remove-Item -LiteralPath $files -Recurse -Force -ErrorAction SilentlyContinue }
    return $n
}

function Invoke-OfflineRegOp($op) {
    switch ("$($op.Kind)/$($op.Op)") {
        'regval/add'    { Set-OfflineValue $op.Path $op.Name $op.Type $op.Data; return 'ok' }
        'regval/delete' { $rc = Remove-OfflineValue $op.Path $op.Name; return $(if ($rc -eq 0) { 'ok' } elseif ($rc -eq 2) { 'absent' } else { "rc=$rc" }) }
        'regkey/add'    { New-OfflineKey $op.Path; return 'ok' }
        'regkey/delete' { $rc = Remove-OfflineKey $op.Path; return $(if ($rc -eq 0) { 'ok' } elseif ($rc -eq 2) { 'absent' } else { "rc=$rc" }) }
        'regkey/clear'  { if (Test-OfflineKey $op.Path) { $null = Remove-OfflineKey $op.Path }; New-OfflineKey $op.Path; return 'ok' }
        default { return "unsupported $($op.Kind)/$($op.Op)" }
    }
}
