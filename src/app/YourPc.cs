using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text;
using Microsoft.Win32;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class YourPc
    {
        private static readonly int[] NeedsInputMethod = { 0x04, 0x11, 0x12 };

        public bool OwnRegion { get; set; } = true;
        public bool OwnDrivers { get; set; }
        public string DriverFolder { get; set; }

        public bool HasDrivers => OwnDrivers || DriverFolder != null;
        public string TimeZone { get; } = TimeZoneInfo.Local.Id;
        public string Region { get; }
        public string Keyboards { get; }

        public YourPc()
        {
            var saved = Registry.GetValue(@"HKEY_CURRENT_USER\Control Panel\International", "LocaleName", null) as string;
            Region = Culture(saved)?.Name.Split('_')[0] ?? "en-US";
            Keyboards = string.Join(";", ReadKeyboards());
        }

        public string RegionText => $"{RegionName}, {TimeZoneInfo.Local.DisplayName}";

        public string KeyboardText => string.Join(", ", Keyboards.Split(';').Select(LayoutName).Distinct());

        private string RegionName
        {
            get
            {
                var culture = Culture(Region);
                if (!culture.EnglishName.StartsWith("Unknown", StringComparison.Ordinal)) return culture.EnglishName;
                try { return $"{culture.Parent.EnglishName} ({new RegionInfo(culture.Name.Split('-').Last()).EnglishName})"; }
                catch (ArgumentException) { return Region; }
            }
        }

        private static string LayoutName(string entry)
        {
            var id = entry.Split(':')[1];
            using (var layout = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Keyboard Layouts\" + id))
                return layout?.GetValue("Layout Text") as string ?? id;
        }

        public string DriverFolderProblem(string folder)
        {
            if (folder.IndexOfAny(new[] { '[', ']', '`', '"' }) >= 0) return "Rename the folder first: [ and ] in the name don't work.";
            if (string.Equals(folder.TrimEnd('\\'), Path.GetPathRoot(Environment.SystemDirectory).TrimEnd('\\'), StringComparison.OrdinalIgnoreCase)) return "Choose the folder with the drivers, not the whole Windows drive.";
            if (OnNetwork(folder)) return "It is on a network drive. The build runs with administrator rights and can't see it there. Copy the drivers to a folder on this PC.";
            try
            {
                return Directory.EnumerateFiles(folder, "*.inf", SearchOption.AllDirectories).Any() ? null : "There is no .inf file in it. Unpack the driver first: an .exe installer can't go into an ISO.";
            }
            catch (Exception ex) when (ex is IOException || ex is UnauthorizedAccessException) { return "I can't read everything in that folder. Copy the drivers to a folder of their own."; }
        }

        public string[] Arguments => new[] { OwnRegion ? TimeZone : "", OwnRegion ? Keyboards : "", OwnRegion ? Region : "", OwnDrivers ? "1" : "", DriverFolder ?? "" };

        private static CultureInfo Culture(string name)
        {
            try
            {
                var culture = string.IsNullOrEmpty(name) ? null : CultureInfo.GetCultureInfo(name);
                return culture == null || !culture.IsNeutralCulture ? culture : CultureInfo.CreateSpecificCulture(name);
            }
            catch (ArgumentException) { return null; }
        }

        private static bool OnNetwork(string folder)
        {
            if (folder.StartsWith(@"\\")) return true;
            var drive = Path.GetPathRoot(folder).TrimEnd('\\');
            try { if (new DriveInfo(drive).DriveType == DriveType.Network) return true; }
            catch (ArgumentException) { return true; }
            var target = new StringBuilder(1024);
            return QueryDosDevice(drive, target, target.Capacity) > 0 && target.ToString().StartsWith(@"\??\UNC\", StringComparison.OrdinalIgnoreCase);
        }

        [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
        private static extern int QueryDosDevice(string device, StringBuilder target, int size);

        private static IEnumerable<string> ReadKeyboards()
        {
            var result = new List<string>();
            using (var preload = Registry.CurrentUser.OpenSubKey(@"Keyboard Layout\Preload"))
            using (var substitutes = Registry.CurrentUser.OpenSubKey(@"Keyboard Layout\Substitutes"))
            using (var layouts = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Keyboard Layouts"))
            {
                if (preload == null || layouts == null) return new[] { "0409:00000409" };
                foreach (var name in preload.GetValueNames().Where(n => int.TryParse(n, out _)).OrderBy(int.Parse))
                {
                    var id = (preload.GetValue(name) as string ?? "").ToLowerInvariant();
                    var layout = (substitutes?.GetValue(id) as string ?? id).ToLowerInvariant();
                    if (id.Length != 8 || layout.Length != 8 || layout[0] == 'a' || id[0] == 'd' && layout == id) continue;
                    if (!int.TryParse(id.Substring(4), NumberStyles.HexNumber, null, out var language) || NeedsInputMethod.Contains(language & 0x3ff)) continue;
                    using (var known = layouts.OpenSubKey(layout)) if (known == null) continue;
                    var entry = $"{((language & 0x3ff) == 0 ? layout : id).Substring(4)}:{layout}";
                    if (!result.Contains(entry)) result.Add(entry);
                }
            }
            return result.Count > 0 ? result : new List<string> { "0409:00000409" };
        }
    }
}
