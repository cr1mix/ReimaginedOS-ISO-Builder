using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Management;
using Microsoft.Win32;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class Session
    {
        private const long NormalSpace = 35L << 30;
        private const long UpdateSetSpace = 60L << 30;
        private readonly Dictionary<string, string> _settings = new Dictionary<string, string>();

        public Edition Edition { get; set; }
        public CustomChoice Custom { get; }
        public YourPc Pc { get; } = new YourPc();
        public string EngineBase => Edition.IsCustom ? Custom.Base : Edition.Name;
        public string Title => Edition.IsCustom ? "your custom ISO" : Edition.Name;
        public string IsoPath { get; set; }
        public WindowsSource Source { get; set; }
        public string Folder { get; private set; }

        public bool FromUpdateSet => Directory.Exists(IsoPath);
        public long SpaceForBuild => FromUpdateSet ? UpdateSetSpace : NormalSpace;
        public string WorkFolder => Path.Combine(Folder, "work");
        public string IsoFolder => Path.Combine(Folder, "Windows ISO");
        public string OutputIso => Path.Combine(Folder, $"ReimaginedOS-0.3.0-{Edition.Name}{Source.Suffix}.iso");

        public static string DataFolder { get; } = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ReimaginedOS ISO Builder");
        private static string SettingsFile => Path.Combine(DataFolder, "settings.txt");

        public Session()
        {
            Directory.CreateDirectory(DataFolder);
            if (File.Exists(SettingsFile))
                foreach (var line in File.ReadAllLines(SettingsFile))
                {
                    var cut = line.IndexOf('=');
                    if (cut > 0) _settings[line.Substring(0, cut)] = line.Substring(cut + 1);
                }
            Custom = CustomChoice.Load(_settings.TryGetValue("custom", out var custom) ? custom : null);
            Folder = _settings.TryGetValue("folder", out var saved) && Directory.Exists(Path.GetPathRoot(saved)) ? saved : DefaultFolder();
        }

        public string SetFolder(string picked)
        {
            var folder = Path.GetFullPath(picked).TrimEnd('\\');
            if (!string.Equals(Path.GetFileName(folder), "ReimaginedOS", StringComparison.OrdinalIgnoreCase)) folder = Path.Combine(folder + "\\", "ReimaginedOS");
            if (folder.Any(c => c > 126 || "[]'`;&%$^#{}".IndexOf(c) >= 0)) return "Pick a folder with a simple name: only English letters, numbers, spaces, - and _.";
            if (folder.Length > 80) return "That folder is too deep. Pick one closer to the start of the drive, like D:\\ReimaginedOS.";
            var cloud = Environment.GetEnvironmentVariable("OneDrive");
            if (!string.IsNullOrEmpty(cloud) && folder.StartsWith(cloud + "\\", StringComparison.OrdinalIgnoreCase)) return "That folder is inside OneDrive, which would upload the build. Pick another one.";
            var root = Path.GetPathRoot(folder);
            if (root.StartsWith(@"\\")) return "Pick a folder on a drive inside this PC, not on the network.";
            var drive = new DriveInfo(root);
            if (!drive.IsReady || drive.DriveFormat != "NTFS") return "That drive isn't formatted as NTFS, which the build needs. Pick another one.";
            Folder = folder;
            Save("folder", folder);
            return null;
        }

        public long FreeSpace => new DriveInfo(Path.GetPathRoot(Folder)).AvailableFreeSpace;

        public bool WasVerified(string path, string hash) => _settings.TryGetValue("verified", out var v) && v == Fingerprint(path, hash);
        public void RememberVerified(string path, string hash) => Save("verified", Fingerprint(path, hash));

        public void SaveCustom() => Save("custom", Custom.Save());

        private static string Fingerprint(string path, string hash)
        {
            var file = new FileInfo(path);
            return $"{file.FullName}|{file.Length}|{file.LastWriteTimeUtc.Ticks}|{hash}";
        }

        private void Save(string key, string value)
        {
            _settings[key] = value;
            File.WriteAllLines(SettingsFile, _settings.Select(p => p.Key + "=" + p.Value));
        }

        private static string DefaultFolder()
        {
            var system = Path.GetPathRoot(Environment.SystemDirectory);
            var best = DriveInfo.GetDrives()
                .Where(d => d.DriveType == DriveType.Fixed && d.IsReady && d.DriveFormat == "NTFS")
                .OrderByDescending(d => string.Equals(d.Name, system, StringComparison.OrdinalIgnoreCase) && d.AvailableFreeSpace > NormalSpace + (9L << 30))
                .ThenByDescending(d => d.AvailableFreeSpace)
                .FirstOrDefault();
            return Path.Combine(best?.Name ?? system, "ReimaginedOS");
        }

        public static string DownloadsFolder => Registry.GetValue(@"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Explorer\Shell Folders", "{374DE290-123F-4565-9164-39C4925E467B}", null) as string
            ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile), "Downloads");

        public static double MemoryGb => Query("SELECT TotalPhysicalMemory FROM Win32_ComputerSystem", "TotalPhysicalMemory") / 1073741824.0;
        public static double FreeMemoryGb => Query("SELECT FreePhysicalMemory FROM Win32_OperatingSystem", "FreePhysicalMemory") / 1048576.0;

        private static ulong Query(string query, string field)
        {
            using (var search = new ManagementObjectSearcher(query))
            using (var found = search.Get())
                foreach (var item in found) return (ulong)item[field];
            return 0;
        }

        public static int WindowsBuild =>
            int.TryParse(Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentBuildNumber", "0") as string, out var build) ? build : 0;

        public static string Size(double bytes) => bytes >= 1073741824 ? $"{bytes / 1073741824:0.0} GB" : $"{bytes / 1048576:0} MB";
    }
}
