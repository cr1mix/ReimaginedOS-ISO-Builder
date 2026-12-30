using System;
using System.Collections.Generic;
using System.Globalization;
using System.IO;
using System.Linq;
using System.Text.Json;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace ReimaginedOS.ToolBox.Services;

public enum StepAction { Open, Script, Card }

public sealed record StepButton(string Text, StepAction Action, string Target, string Argument = "");

public sealed class PostStep
{
    public required string Key { get; init; }
    public required string Glyph { get; init; }
    public required string Title { get; init; }
    public required string Text { get; init; }
    public bool Fine { get; init; }
    public bool Manual { get; init; }
    public List<StepButton> Buttons { get; init; } = new();
}

public sealed class PcStatus
{
    public sealed class Device { public string Name { get; set; } = ""; public string Id { get; set; } = ""; public bool Network { get; set; } }
    public sealed class Gpu { public string Name { get; set; } = ""; public string Vendor { get; set; } = ""; public bool Basic { get; set; } public string Version { get; set; } = ""; }

    public bool Online { get; set; }
    public int Adapters { get; set; }
    public List<Device> Devices { get; set; } = new();
    public List<Gpu> Gpus { get; set; } = new();
    public int Bluetooth { get; set; }
    public bool PrintingOff { get; set; }
    public bool NvidiaPanel { get; set; } = true;
    public bool Updates { get; set; }
    public string LastUpdate { get; set; } = "";
    public bool Restart { get; set; }
    public List<string> Runtimes { get; set; } = new();
    public bool Activated { get; set; }
    public int MemoryNow { get; set; }
    public int MemoryRated { get; set; }
    public int SecureBoot { get; set; } = -1;
    public string Saved { get; set; } = "";
    public bool Browser { get; set; }
    public bool Laptop { get; set; }
}

public static class PostInstall
{
    public static string DesktopLink => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonDesktopDirectory), "Post Install.lnk");

    public static async Task<PcStatus?> ReadAsync()
    {
        if (!await Pack.EnsureAsync()) return null;
        var r = await ScriptRunner.ReadScriptAsync(Pack.PathOf("PostInstall/Steps/Status.ps1"), "", 90_000);
        var line = r.Output.Split('\n').Select(l => l.Trim()).LastOrDefault(l => l.StartsWith('{'));
        try
        {
            if (line != null && JsonSerializer.Deserialize<PcStatus>(line) is { } pc)
            {
                await StatusService.RefreshAsync(new[] { Find("GPU/Nvidia-Telemetry"), Find("GPU/AMD-Profile") }.OfType<Models.TweakItem>());
                return pc;
            }
        }
        catch (JsonException ex) { LogService.Warn("Post Install: " + ex.Message); }
        LogService.Warn("Post Install could not read this PC: " + ScriptText.LastLine(r.Output));
        return null;
    }

    public static Models.TweakItem? Find(string key) => Catalog.All.FirstOrDefault(t => CardTitles.Key(t.Id).Equals(key, StringComparison.OrdinalIgnoreCase));

    private static bool IsOff(string key) => Find(key) is { HasStatus: true, IsOn: false };

    public static bool IsDone(PostStep s) => s.Fine || AppSettings.Current.PostInstallDone.Contains(s.Key);
    public static bool IsSkipped(PostStep s) => !IsDone(s) && AppSettings.Current.PostInstallSkipped.Contains(s.Key);

    public static void Mark(string key, bool done, bool skipped)
    {
        var c = AppSettings.Current;
        c.PostInstallDone.Remove(key);
        c.PostInstallSkipped.Remove(key);
        if (done) c.PostInstallDone.Add(key);
        if (skipped) c.PostInstallSkipped.Add(key);
        AppSettings.Save();
    }

    private static string List(IEnumerable<string> names)
    {
        var a = names.GroupBy(n => n).Select(g => g.Count() > 1 ? $"{g.Key} ({g.Count()})" : g.Key).ToList();
        return a.Count <= 4 ? string.Join(", ", a) : string.Join(", ", a.Take(4)) + $" and {a.Count - 4} more";
    }

    public static string Keyboard()
    {
        try
        {
            using var preload = Registry.CurrentUser.OpenSubKey(@"Keyboard Layout\Preload");
            using var subst = Registry.CurrentUser.OpenSubKey(@"Keyboard Layout\Substitutes");
            var names = new List<string>();
            foreach (var slot in (preload?.GetValueNames() ?? []).Where(n => int.TryParse(n, out _)).OrderBy(int.Parse))
            {
                var id = preload!.GetValue(slot) as string ?? "";
                using var k = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Control\Keyboard Layouts\" + (subst?.GetValue(id) as string ?? id));
                if (k?.GetValue("Layout Text") is string name && !names.Contains(name)) names.Add(name);
            }
            return string.Join(", ", names);
        }
        catch { return ""; }
    }

    public static List<PostStep> Steps(PcStatus pc)
    {
        var steps = new List<PostStep>();
        const string Drivers = "PostInstall/Steps/Install-Drivers.ps1";

        var keyboard = Keyboard();
        steps.Add(new PostStep
        {
            Key = "region", Glyph = "\uE765", Title = "Keyboard, region and time zone", Manual = true,
            Text = $"Keyboard: {(keyboard.Length > 0 ? keyboard : "unknown")}. Region: {new RegionInfo(CultureInfo.CurrentCulture.Name.Length > 2 ? CultureInfo.CurrentCulture.Name : "en-US").EnglishName}. "
                 + $"Time zone: {TimeZoneInfo.Local.DisplayName}. Check them first: a wrong keyboard types a wrong Wi-Fi password, and games and websites need the right time.",
            Buttons = { new("Keyboard and region", StepAction.Open, "ms-settings:regionlanguage"), new("Date and time zone", StepAction.Open, "ms-settings:dateandtime") },
        });

        bool noNetwork = pc.Adapters == 0 || pc.Devices.Any(d => d.Network);
        steps.Add(new PostStep
        {
            Key = "internet", Glyph = "\uE774", Title = "Internet", Fine = pc.Online,
            Text = pc.Online ? "Connected."
                : noNetwork ? "Windows has no driver for your network adapter. Download the network driver from the support page of your PC or mainboard on another device, copy it to a USB stick and pick it here. A phone with USB tethering works too."
                : "Not connected. Pick your Wi-Fi or plug in the cable.",
            Buttons = pc.Online ? new() : noNetwork
                ? new() { new("Install from USB", StepAction.Script, Drivers), new("Network settings", StepAction.Open, "ms-settings:network") }
                : new() { new("Network settings", StepAction.Open, "ms-settings:network"), new("Install a driver from USB", StepAction.Script, Drivers) },
        });

        if (pc.Updates)
        {
            bool done = pc.LastUpdate.Length > 0 && !pc.Restart;
            steps.Add(new PostStep
            {
                Key = "updates", Glyph = "\uE895", Title = "Windows Update", Fine = done,
                Text = done ? $"Last update installed on {pc.LastUpdate}. ReimaginedOS doesn't download updates by itself, so look in here about once a month."
                    : pc.Restart ? "An update is waiting for a restart."
                    : "Let it run once until it finds nothing more, and restart when it asks. Do this before games and big downloads.",
                Buttons = { new("Open Windows Update", StepAction.Open, "ms-settings:windowsupdate") },
            });
        }

        steps.Add(new PostStep
        {
            Key = "devices", Glyph = "\uE964", Title = "Devices without a driver", Fine = pc.Devices.Count == 0,
            Text = pc.Devices.Count == 0 ? "Every device has a working driver."
                : $"{(pc.Devices.Count == 1 ? "1 device has" : pc.Devices.Count + " devices have")} no driver: {List(pc.Devices.Select(d => d.Name))}. "
                + "Find drivers gets them from Microsoft's own catalog. For the rest, take the chipset, Wi-Fi and audio drivers from the support page of your PC or mainboard.",
            Buttons = pc.Devices.Count == 0
                ? new() { new("Device Manager", StepAction.Open, "devmgmt.msc") }
                : new() { new("Find drivers", StepAction.Script, "PostInstall/Steps/Find-Drivers.ps1"), new("Install from a folder", StepAction.Script, Drivers), new("Device Manager", StepAction.Open, "devmgmt.msc") },
        });

        if (pc.Gpus.Count > 0) steps.Add(Graphics(pc));

        if (pc.Bluetooth == 1 || pc.PrintingOff)
        {
            var off = new List<string>();
            var switches = new List<StepButton>();
            if (pc.Bluetooth == 1) { off.Add("This PC has Bluetooth, but it is off. Turn it on for headsets, controllers, mice and phones."); switches.Add(new("Turn on Bluetooth", StepAction.Card, "Services/Bluetooth")); }
            if (pc.PrintingOff) { off.Add("Printing is off. Turn it on if you have a printer or save pages as PDF."); switches.Add(new("Turn on printing", StepAction.Card, "Services/Printing")); }
            steps.Add(new PostStep { Key = "features", Glyph = pc.Bluetooth == 1 ? "\uE702" : "\uE749", Title = pc.Bluetooth == 1 ? "Bluetooth and printing" : "Printing", Manual = true, Text = string.Join(" ", off) + " If you don't need it, leave it off.", Buttons = switches });
        }

        var displays = Advisor.Displays();
        var slow = displays.Where(d => d.Best >= d.Now + 10).ToList();
        if (displays.Count > 0) steps.Add(new PostStep
        {
            Key = "display", Glyph = "\uE7F4", Title = "Refresh rate", Fine = slow.Count == 0 && !pc.Gpus.Any(g => g.Basic),
            Text = slow.Count > 0 ? string.Join(" ", slow.Select(d => $"Display {d.Number} runs at {d.Now} Hz but can do {d.Best} Hz.")) + " Windows often starts at 60 Hz, so set the highest one yourself."
                : pc.Gpus.Any(g => g.Basic) ? "Install the graphics driver first. Until then Windows can't show the real refresh rates."
                : string.Join(" ", displays.Select(d => $"Display {d.Number} runs at {d.Now} Hz.")) + " That is the most it can do at this resolution.",
            Buttons = { new("Display settings", StepAction.Open, "ms-settings:display-advanced") },
        });

        var bios = new List<string>();
        if (!pc.Laptop && pc.MemoryNow > 0)
            bios.Add(pc.MemoryRated >= pc.MemoryNow + 100
                ? $"Your memory runs at {pc.MemoryNow} MT/s but is made for {pc.MemoryRated} MT/s: turn on XMP or EXPO."
                : $"Your memory runs at {pc.MemoryNow} MT/s. If the box says more, turn on XMP or EXPO. It is free and games feel it.");
        if (pc.SecureBoot != 1) bios.Add("Secure Boot is off: some games with an anticheat want it on. The Anticheat check page names the setting.");
        else bios.Add("Secure Boot is on.");
        if (!pc.Laptop) bios.Add("Resizable BAR (Smart Access Memory) is worth turning on too if your graphics card has it.");
        steps.Add(new PostStep
        {
            Key = "bios", Glyph = "\uE950", Title = "BIOS settings", Manual = true, Fine = pc.Laptop && pc.SecureBoot == 1,
            Text = string.Join(" ", bios),
            Buttons = { new("Restart to the BIOS", StepAction.Card, "Extras/Restart-To-UEFI"), new("Anticheat check", StepAction.Open, "page:anticheat") },
        });

        steps.Add(new PostStep
        {
            Key = "runtimes", Glyph = "\uE7FC", Title = "Game runtimes", Fine = pc.Runtimes.Count == 0,
            Text = pc.Runtimes.Count == 0 ? "Visual C++, DirectX and .NET are installed."
                : $"Missing: {string.Join(", ", pc.Runtimes)}. Without them older games stop with an error about a missing DLL. This installs them all from Microsoft and takes a few minutes.",
            Buttons = { new(pc.Runtimes.Count == 0 ? "Install again" : "Install", StepAction.Card, "Apps/Runtimes", "Gaming Essentials") },
        });

        steps.Add(new PostStep
        {
            Key = "activation", Glyph = "\uE8D7", Title = "Windows activation", Fine = pc.Activated,
            Text = pc.Activated ? "Windows is activated." : "Windows is not activated yet. A PC that had this Windows edition before does it by itself once it is online; otherwise enter your own key.",
            Buttons = pc.Activated ? new() : new() { new("Activation settings", StepAction.Open, "ms-settings:activation") },
        });

        steps.Add(new PostStep
        {
            Key = "save", Glyph = "\uE74E", Title = "Save this state", Fine = pc.Saved.Length > 0,
            Text = pc.Saved.Length > 0 ? $"Saved on {pc.Saved}. Your drivers are in C:\\ReimaginedOS-Drivers: keep a copy on a USB stick for the next install."
                : "Do this last, when everything works. It makes a restore point to come back to, and a copy of your drivers in C:\\ReimaginedOS-Drivers. The ISO Builder can put that folder into your next ISO.",
            Buttons = { new(pc.Saved.Length > 0 ? "Save again" : "Save now", StepAction.Script, "PostInstall/Steps/Save-State.ps1") },
        });
        return steps;
    }

    private static PostStep Graphics(PcStatus pc)
    {
        var missing = pc.Gpus.Where(g => g.Basic).ToList();
        var buttons = new List<StepButton>();
        foreach (var g in pc.Gpus.OrderByDescending(g => g.Basic))
        {
            if (g.Vendor == "NVIDIA") { buttons.Add(new("NVCleanstall", StepAction.Card, "GPU/Driver-Tools", "NVCleanstall")); buttons.Add(new("NVIDIA driver page", StepAction.Open, "https://www.nvidia.com/en-us/drivers/")); }
            if (g.Vendor == "AMD") buttons.Add(new("AMD driver page", StepAction.Open, "https://www.amd.com/en/support/download/drivers.html"));
            if (g.Vendor == "Intel") buttons.Add(new("Intel driver page", StepAction.Open, "https://www.intel.com/content/www/us/en/download-center/home.html"));
        }
        var text = missing.Count > 0 ? $"No driver yet for: {List(missing.Select(g => g.Vendor.Length > 0 ? g.Vendor + " graphics" : "your graphics card"))}."
            : string.Join(" ", pc.Gpus.Select(g => g.Name + (g.Version.Length > 0 ? $", driver {g.Version}." : ".")));
        var ready = pc.Gpus.Where(g => !g.Basic).Select(g => g.Vendor).ToHashSet();
        if (ready.Contains("NVIDIA"))
        {
            var extra = new List<StepButton> { new("Apply my NVIDIA profile", StepAction.Card, "GPU/Nvidia-Profile", pc.Laptop ? "Laptop" : "Desktop") };
            if (!pc.NvidiaPanel) extra.Add(new("Repair the NVIDIA Control Panel", StepAction.Card, "GPU/Nvidia-Control-Panel", "Repair"));
            if (IsOff("GPU/Nvidia-Telemetry")) extra.Add(new("Turn off NVIDIA telemetry", StepAction.Card, "GPU/Nvidia-Telemetry"));
            buttons.InsertRange(missing.Count > 0 ? buttons.Count : 0, extra);
            text += pc.Laptop ? " My NVIDIA profile sets the driver for games on a laptop." : " My NVIDIA profile sets the driver for low latency and full clocks in games.";
        }
        if (ready.Contains("AMD") && !pc.Laptop && IsOff("GPU/AMD-Profile"))
        {
            buttons.Add(new("Radeon tuning", StepAction.Card, "GPU/AMD-Profile"));
            text += " Radeon tuning keeps the card at full clocks: a bit faster, but it uses more power and gets warmer.";
        }
        if (missing.Count > 0 && buttons.Count == 0) text += " Find drivers in the step above looks for it.";
        if (pc.Gpus.Any(g => g.Vendor == "NVIDIA")) text += " NVCleanstall installs the official NVIDIA driver without the telemetry and extras you don't pick.";
        if (pc.Gpus.Any(g => g.Vendor == "AMD")) text += " In the AMD installer choose Driver Only or Minimal Install to leave the extras out.";
        if (missing.Count > 0 && pc.Laptop && pc.Gpus.Count > 1) text += " On a laptop with two graphics chips install the one of the processor first.";
        return new PostStep { Key = "graphics", Glyph = "\uE7F8", Title = "Graphics driver", Fine = missing.Count == 0, Text = text, Buttons = buttons.Distinct().ToList() };
    }
}
