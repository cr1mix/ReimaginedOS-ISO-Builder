if (-not ('RosIso' -as [type])) {
Add-Type -ReferencedAssemblies Microsoft.CSharp, System.Core -TypeDefinition @'
using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;
public static class RosIso {
    [DllImport("shlwapi.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHCreateStreamOnFileEx(string file, uint mode, uint attr, bool create, IntPtr template, out IStream stream);
    static dynamic New(string id) { return Activator.CreateInstance(Type.GetTypeFromProgID(id, true)); }
    static object Boot(string file, int platform) {
        IStream s; SHCreateStreamOnFileEx(file, 0x20, 0x80, false, IntPtr.Zero, out s);
        dynamic b = New("IMAPI2FS.BootOptions");
        b.AssignBootImage(s); b.PlatformId = platform; b.Emulation = 0; b.Manufacturer = "ReimaginedOS";
        return b;
    }
    public static void Write(string folder, string label, string bios, string uefi, string target, string cancelFlag) {
        dynamic fs = New("IMAPI2FS.MsftFileSystemImage");
        fs.FreeMediaBlocks = 12500000;
        fs.FileSystemsToCreate = 4;
        fs.UDFRevision = 0x102;
        fs.VolumeName = label;
        fs.BootImageOptionsArray = new object[] { Boot(bios, 0), Boot(uefi, 0xEF) };
        fs.Root.AddTree(folder, false);
        dynamic result = fs.CreateResultImage();
        IStream src = (IStream)result.ImageStream;
        long total = (long)result.TotalBlocks * (long)result.BlockSize, done = 0;
        byte[] buf = new byte[4 << 20];
        IntPtr read = Marshal.AllocHGlobal(8);
        int last = -1;
        try {
            using (FileStream f = new FileStream(target, FileMode.Create, FileAccess.Write, FileShare.None, 1 << 20)) {
                while (done < total) {
                    if (File.Exists(cancelFlag)) throw new OperationCanceledException("Cancelled");
                    src.Read(buf, buf.Length, read);
                    int n = Marshal.ReadInt32(read);
                    if (n <= 0) break;
                    f.Write(buf, 0, n); done += n;
                    int pct = (int)(done * 100 / total);
                    if (pct != last) { last = pct; Console.WriteLine("@@PCT|" + pct); }
                }
            }
        } finally { Marshal.FreeHGlobal(read); Marshal.ReleaseComObject(src); }
        if (done != total) throw new IOException("ISO is incomplete: " + done + " of " + total + " bytes");
    }
}
'@
}

$NoWriter = 'The part of Windows that writes ISO files is missing on this PC. Start the app again and let it install Microsoft''s tools.'
function Write-KitIso([string]$folder, [string]$label, [string]$bios, [string]$uefi, [string]$target) {
    $tool = "$KitTools\Oscdimg\oscdimg.exe"
    if (-not $KitTools -or -not (Test-Path -LiteralPath $tool)) { throw $NoWriter }
    Push-Location -LiteralPath $folder
    try {
        $rel = $bios, $uefi | ForEach-Object { $_.Substring($folder.Length + 1) }
        Invoke-Native $tool @('-m', '-o', '-u2', '-udfver102', "-l$label", "-bootdata:2#p0,e,b$($rel[0])#pEF,e,b$($rel[1])", '.', $target)
    } finally { Pop-Location }
}

function New-BootableIso([string]$folder, [string]$label, [string]$bios, [string]$uefi, [string]$target) {
    foreach ($f in $bios, $uefi) { if (-not (Test-Path -LiteralPath $f)) { throw "boot file missing: $f" } }
    New-Item -ItemType Directory -Force (Split-Path $target) | Out-Null
    try {
        if (-not [Type]::GetTypeFromProgID('IMAPI2FS.MsftFileSystemImage')) { Write-KitIso $folder $label $bios $uefi $target }
        else { [RosIso]::Write($folder, $label, $bios, $uefi, $target, $P.CancelFlag) }
    }
    catch { Remove-Item -LiteralPath $target -Force -ErrorAction SilentlyContinue; throw }
}
