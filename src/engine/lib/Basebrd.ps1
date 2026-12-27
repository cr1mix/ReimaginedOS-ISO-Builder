Add-Type -AssemblyName System.Drawing
if (-not ('RosPeRes' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
public static class RosPeRes {
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr BeginUpdateResource(string file, bool deleteExisting);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern bool UpdateResource(IntPtr h, IntPtr type, IntPtr name, ushort lang, byte[] data, uint size);
    [DllImport("kernel32.dll", SetLastError = true)] static extern bool EndUpdateResource(IntPtr h, bool discard);
    [DllImport("kernel32.dll", SetLastError = true, CharSet = CharSet.Unicode)] static extern IntPtr LoadLibraryEx(string file, IntPtr reserved, uint flags);
    [DllImport("kernel32.dll")] static extern bool FreeLibrary(IntPtr h);
    delegate bool EnumLangProc(IntPtr h, IntPtr type, IntPtr name, ushort lang, IntPtr param);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] static extern bool EnumResourceLanguages(IntPtr h, IntPtr type, IntPtr name, EnumLangProc cb, IntPtr param);

    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr FindResource(IntPtr h, IntPtr name, IntPtr type);
    [DllImport("kernel32.dll", SetLastError = true)] static extern IntPtr LoadResource(IntPtr h, IntPtr resource);
    [DllImport("kernel32.dll")] static extern uint SizeofResource(IntPtr h, IntPtr resource);

    public static void OverwriteBitmap(string path, int id, byte[] data) {
        IntPtr h = LoadLibraryEx(path, IntPtr.Zero, 0x2);
        if (h == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        long offset, size;
        try {
            IntPtr r = FindResource(h, (IntPtr)id, (IntPtr)2);
            if (r == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
            size = SizeofResource(h, r);
            offset = LoadResource(h, r).ToInt64() - (h.ToInt64() & ~3L);
        } finally { FreeLibrary(h); }
        byte[] b = File.ReadAllBytes(path);
        if (offset <= 0 || offset + size > b.Length || data.Length > size) throw new InvalidDataException("bitmap " + id + " has another size");
        for (int i = 0; i < 16; i++) if (b[offset + i] != data[i]) throw new InvalidDataException("bitmap " + id + " has another format");
        Array.Copy(data, 0, b, offset, data.Length);
        File.WriteAllBytes(path, b);
    }

    static IntPtr TypeOf(string type) { return type[0] == '#' ? (IntPtr)int.Parse(type.Substring(1)) : Marshal.StringToHGlobalUni(type); }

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
        try { EnumResourceLanguages(h, TypeOf(type), (IntPtr)id, (a, t, n, l, p) => { list.Add(l); return true; }, IntPtr.Zero); }
        finally { FreeLibrary(h); }
        return list.ToArray();
    }
    public static void Replace(string path, string type, int[] ids, ushort[] langs, byte[][] data) {
        IntPtr h = BeginUpdateResource(path, false);
        if (h == IntPtr.Zero) throw new System.ComponentModel.Win32Exception();
        for (int i = 0; i < ids.Length; i++)
            if (!UpdateResource(h, TypeOf(type), (IntPtr)ids[i], langs[i], data[i], (uint)data[i].Length)) { EndUpdateResource(h, true); throw new System.ComponentModel.Win32Exception(); }
        if (!EndUpdateResource(h, false)) throw new System.ComponentModel.Win32Exception();
    }
}
'@
}

function New-RosBasebrd([string]$stockDll, [string]$outDll, [string]$workDir) {
    $ErrorActionPreference = 'Stop'
    New-Item -ItemType Directory -Force $workDir | Out-Null
    Copy-Item $stockDll $outDll -Force
    (Get-Item -LiteralPath $outDll -Force).IsReadOnly = $false
    [RosPeRes]::StripSignature($outDll)
    $sizes = @(@(123, 458, 72), @(1123, 573, 90), @(2123, 687, 108))
    $ids = New-Object System.Collections.Generic.List[int]; $langs = New-Object System.Collections.Generic.List[uint16]
    $data = New-Object System.Collections.Generic.List[byte[]]
    $type = if ([RosPeRes]::Languages($outDll, 'IMAGE', 123).Count) { 'IMAGE' } else { '#2' }
    foreach ($sz in $sizes) {
        $id = $sz[0]
        $l = [RosPeRes]::Languages($outDll, $type, $id)
        if (-not $l -or $l.Count -lt 1) { throw "basebrd.dll has no logo $id (layout changed)" }
        $png = Join-Path $workDir "logo-$id.png"
        $picture = if ($type -eq 'IMAGE') { [IO.File]::ReadAllBytes($png) } else { Get-BitmapResource $png $sz[1] $sz[2] 32 }
        foreach ($lang in $l) { $ids.Add($id); $langs.Add($lang); $data.Add($picture) }
    }
    if ($type -eq 'IMAGE') { [RosPeRes]::Replace($outDll, $type, $ids.ToArray(), $langs.ToArray(), $data.ToArray()) }
    else { for ($i = 0; $i -lt $ids.Count; $i++) { [RosPeRes]::OverwriteBitmap($outDll, $ids[$i], $data[$i]) } }
    "basebrd.dll: Windows logo replaced by the ReimaginedOS logo ($type 123/1123/2123, $($ids.Count) entries)"
}

function Get-BitmapResource([string]$picture, [int]$width, [int]$height, [int]$bits) {
    $format = if ($bits -eq 32) { [Drawing.Imaging.PixelFormat]::Format32bppArgb } else { [Drawing.Imaging.PixelFormat]::Format24bppRgb }
    $from = [Drawing.Image]::FromFile($picture)
    $to = New-Object Drawing.Bitmap $width, $height, $format
    $draw = [Drawing.Graphics]::FromImage($to)
    try {
        $draw.InterpolationMode = 'HighQualityBicubic'
        $draw.DrawImage($from, 0, 0, $width, $height)
        $draw.Flush()
        $row = [int]([math]::Ceiling($width * $bits / 32) * 4)
        $data = New-Object byte[] (40 + $row * $height)
        $head = [BitConverter]::GetBytes(40) + [BitConverter]::GetBytes($width) + [BitConverter]::GetBytes($height) + [BitConverter]::GetBytes([int16]1) + [BitConverter]::GetBytes([int16]$bits) + [BitConverter]::GetBytes(0) + [BitConverter]::GetBytes($row * $height)
        [Array]::Copy([byte[]]$head, $data, $head.Length)
        $area = New-Object Drawing.Rectangle 0, 0, $width, $height
        $lock = $to.LockBits($area, [Drawing.Imaging.ImageLockMode]::ReadOnly, $format)
        for ($y = 0; $y -lt $height; $y++) { [Runtime.InteropServices.Marshal]::Copy([IntPtr]($lock.Scan0.ToInt64() + $lock.Stride * ($height - 1 - $y)), $data, 40 + $row * $y, $row) }
        $to.UnlockBits($lock)
        if ($bits -eq 32) { for ($i = 40; $i -lt $data.Length; $i += 4) { if ($data[$i + 3] -eq 0) { $data[$i] = $data[$i + 1] = $data[$i + 2] = 240 } } }
    } finally { $draw.Dispose(); $to.Dispose(); $from.Dispose() }
    return , $data
}
function Set-SetupWizardBackground([string]$dll, [string]$png) {
    [RosPeRes]::StripSignature($dll)
    $type = 'IMAGE'
    $langs = [RosPeRes]::Languages($dll, $type, 517)
    if ($langs.Count -eq 0) { $type = '#2'; $langs = [RosPeRes]::Languages($dll, $type, 517) }
    if ($langs.Count -eq 0) { throw 'spwizimg.dll: no background picture (517)' }
    $data = if ($type -eq 'IMAGE') { [IO.File]::ReadAllBytes($png) } else { Get-BitmapResource $png 1024 768 24 }
    foreach ($l in $langs) { [RosPeRes]::Replace($dll, $type, [int[]]@(517), [uint16[]]@($l), [byte[][]]@(, $data)) }
}
