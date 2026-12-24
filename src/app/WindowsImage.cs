using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class WindowsImage
    {
        public string Name { get; private set; }
        public string Problem { get; private set; }

        private const string Script = @"
$ErrorActionPreference = 'Stop'; $ProgressPreference = 'SilentlyContinue'
$file = $env:ROS_FILE; $image = $file; $mounted = $false
try {
    if ([IO.Path]::GetExtension($file) -ne '.esd') {
        $disk = Get-DiskImage -ImagePath $file
        if (-not $disk.Attached) { $null = Mount-DiskImage -ImagePath $file -StorageType ISO -Access ReadOnly; $mounted = $true }
        for ($i = 0; $i -lt 40 -and -not $letter; $i++) { $letter = (Get-DiskImage -ImagePath $file | Get-Volume -ErrorAction SilentlyContinue).DriveLetter; if (-not $letter) { Start-Sleep -Milliseconds 250 } }
        $image = 'install.wim', 'install.esd' | ForEach-Object { ""${letter}:\sources\$_"" } | Where-Object { Test-Path $_ } | Select-Object -First 1
    }
    if ($image) { & $env:ROS_WIMLIB info $image }
} finally { if ($mounted) { $null = Dismount-DiskImage -ImagePath $file } }";

        public static Task<WindowsImage> ReadAsync(string file) => Task.Run(() =>
        {
            var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                "-NoLogo -NoProfile -NonInteractive -EncodedCommand " + Convert.ToBase64String(Encoding.Unicode.GetBytes(Script)))
            {
                UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true
            };
            start.EnvironmentVariables["ROS_FILE"] = file;
            start.EnvironmentVariables["ROS_WIMLIB"] = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "payload", "wimlib", "wimlib-imagex.exe");
            string text;
            using (var process = Process.Start(start))
            {
                text = process.StandardOutput.ReadToEnd();
                process.WaitForExit();
            }

            var pro = Regex.Split(text, @"(?m)^Index:").FirstOrDefault(part => Regex.IsMatch(part, @"(?m)^Edition ID:\s+Professional\s*$"));
            if (pro == null) return new WindowsImage { Problem = "There's no Windows 11 Pro inside this file." };
            int.TryParse(Value(pro, "Build"), out var build);
            if (Value(pro, "Architecture") != "x86_64") return new WindowsImage { Problem = "This is Windows for ARM. ReimaginedOS needs the 64-bit (x64) one." };
            if (build < 26100) return new WindowsImage { Problem = $"This is Windows build {build}. ReimaginedOS needs 24H2 (build 26100) or newer." };
            if (!Value(pro, "Languages").Contains("en-US")) return new WindowsImage { Problem = $"This Windows is in {Value(pro, "Languages").Trim()}. ReimaginedOS needs English (United States)." };
            return new WindowsImage { Name = $"Windows 11 build {build}.{Value(pro, "Service Pack Build")}" };
        });

        private static string Value(string text, string key) => Regex.Match(text, "(?m)^" + Regex.Escape(key) + @":\s+(.*?)\s*$").Groups[1].Value;
    }
}
