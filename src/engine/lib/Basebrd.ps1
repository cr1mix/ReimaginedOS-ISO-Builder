Add-Type -AssemblyName System.Drawing
if (-not ('RosPeRes' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
public static class RosPeRes {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr BeginUpdateResource(string file, bool deleteExisting);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool UpdateResource(IntPtr h, string type, IntPtr name, ushort lang, byte[] data, uint size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool EndUpdateResource(IntPtr h, bool discard);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr LoadLibraryEx(string file, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll")] static extern bool FreeLibrary(IntPtr h);
    delegate bool EnumLangProc(IntPtr h, IntPtr type, IntPtr name, ushort lang, IntPtr param);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool EnumResourceLanguages(IntPtr h, string type, IntPtr name, EnumLangProc cb, IntPtr param);

    public static void StripSignature(string path) {
        byte[] b = File.ReadAllBytes(path);
        int pe = BitConverter.ToInt32(b, 0x3C);
        ushort magic = BitConverter.ToUInt16(b, pe + 24);
        int dd = pe + 24 + (magic == 0x20B ? 112 : 96);
        int secEntry = dd + 4 * 8;
        int off = BitConverter.ToInt32(b, secEntry), size = BitConverter.ToInt32(b, secEntry + 4);
        if (off == 0 || size == 0) return;
        Array.Clear(b, secEntry, 8);
        Array.Resize(ref b, off);
        File.WriteAllBytes(path, b);
    }
    public static ushort[] Languages(string path, string type, int id) {
        var list = new List<ushort>();
        IntPtr h = LoadLibraryEx(path, IntPtr.Zero, 0x2 | 0x20);
        if (h == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        try { EnumResourceLanguages(h, type, (IntPtr)id, (a, t, n, l, p) => { list.Add(l); return true; }, IntPtr.Zero); }
        finally { FreeLibrary(h); }
        return list.ToArray();
    }
    public static void Replace(string path, string type, int[] ids, ushort[] langs, byte[][] data) {
        IntPtr h = BeginUpdateResource(path, false);
        if (h == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        for (int i = 0; i < ids.Length; i++)
            if (!UpdateResource(h, type, (IntPtr)ids[i], langs[i], data[i], (uint)data[i].Length)) { EndUpdateResource(h, true); throw new System.ComponentModel.Win32Exception(); }
        if (!EndUpdateResource(h, false)) throw new System.ComponentModel.Win32Exception();
    }
}
'@
}

function New-RosBasebrd([string]$stockDll, [string]$outDll, [string]$workDir) {
    $ErrorActionPreference = 'Stop'
    New-Item -ItemType Directory -Force $workDir | Out-Null
    Copy-Item $stockDll $outDll -Force
    [RosPeRes]::StripSignature($outDll)
    $sizes = @(@(123, 458, 72), @(1123, 573, 90), @(2123, 687, 108))
    $ids = New-Object System.Collections.Generic.List[int]; $langs = New-Object System.Collections.Generic.List[uint16]
    $data = New-Object System.Collections.Generic.List[byte[]]
    foreach ($sz in $sizes) {
        $id = $sz[0]
        $l = [RosPeRes]::Languages($outDll, 'IMAGE', $id)
        if (-not $l -or $l.Count -lt 1) { throw "basebrd.dll has no IMAGE/$id resource (layout changed)" }
        $png = Join-Path $workDir "logo-$id.png"
        foreach ($lang in $l) { $ids.Add($id); $langs.Add($lang); $data.Add([IO.File]::ReadAllBytes($png)) }
    }
    [RosPeRes]::Replace($outDll, 'IMAGE', $ids.ToArray(), $langs.ToArray(), $data.ToArray())
    "basebrd.dll: Windows logo replaced by the ReimaginedOS logo (IMAGE 123/1123/2123, $($ids.Count) entries)"
}

function Set-SetupWizardBackground([string]$dll, [string]$png) {
    [RosPeRes]::StripSignature($dll)
    $langs = [RosPeRes]::Languages($dll, 'IMAGE', 517)
    if ($langs.Count -eq 0) { throw "spwizimg.dll: no IMAGE 517 resource" }
    $data = [IO.File]::ReadAllBytes($png)
    foreach ($l in $langs) { [RosPeRes]::Replace($dll, 'IMAGE', [int[]]@(517), [uint16[]]@($l), [byte[][]]@(, $data)) }
}
