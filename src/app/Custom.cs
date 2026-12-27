using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.RegularExpressions;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class CustomOption
    {
        public string Id { get; private set; }
        public string Group { get; private set; }
        public string Title { get; private set; }
        public string Note { get; private set; }
        public bool Usual { get; private set; }
        public bool OnExtreme { get; private set; }

        private static CustomOption Extra(string id, string group, string title, string note = null, bool onExtreme = false) =>
            new CustomOption { Id = id, Group = group, Title = title, Note = note, OnExtreme = onExtreme };

        private static CustomOption Included(string id, string group, string title, string note = null, bool onExtreme = false) =>
            new CustomOption { Id = id, Group = group, Title = title, Note = note, Usual = true, OnExtreme = onExtreme };

        public const string Apps = "Apps", System = "System", Look = "Look", Extras = "ReimaginedOS extras";

        public static readonly IReadOnlyList<CustomOption> All = new[]
        {
            Extra("keep-edge", Apps, "Microsoft Edge", onExtreme: true),
            Extra("keep-store", Apps, "Microsoft Store"),
            Included("no-photos", Apps, "Photos"),
            Included("no-calculator", Apps, "Calculator"),
            Included("no-notepad", Apps, "Notepad"),
            Included("no-snipping", Apps, "Snipping Tool"),
            Included("no-terminal", Apps, "Terminal", "Windows 11 only.", onExtreme: true),
            Extra("keep-paint", Apps, "Paint", onExtreme: true),
            Extra("keep-onedrive", Apps, "OneDrive"),
            Extra("keep-gamebar", Apps, "Xbox app and Game Bar", "Windows 10: only Game Bar."),
            Included("no-defender", System, "Defender", "Antivirus and SmartScreen. Leave it out and you can't put it back."),
            Included("no-updates", System, "Windows Update", "Off means no security fixes."),
            Included("no-printing", System, "Printing"),
            Included("no-bluetooth", System, "Bluetooth"),
            Included("light", Look, "Dark mode"),
            Included("taskbar-left", Look, "Centered taskbar", "Windows 11 only."),
            Included("new-menu", Look, "Classic right-click menu", "Windows 11 only."),
            Included("no-transparency", Look, "Transparency"),
            Included("no-toolbox", Extras, "ReimaginedOS ToolBox", onExtreme: true),
            Included("no-links", Extras, "Discord and TikTok on the desktop", onExtreme: true)
        };
    }

    public sealed class CustomChoice
    {
        private static readonly Regex Allowed = new Regex(@"^[A-Za-z0-9][A-Za-z0-9 _-]{0,18}[A-Za-z0-9]$|^[A-Za-z0-9]$", RegexOptions.Compiled);
        private static readonly string[] Reserved = { "administrator", "guest", "system", "defaultaccount", "defaultuser0", "wdagutilityaccount", "network service", "local service", "con", "prn", "aux", "nul" };
        private readonly HashSet<string> _picked = new HashSet<string>();

        public string Base { get; set; } = "Balanced";
        public string Wallpaper { get; set; }
        public string UserName { get; set; } = "reimaginedos";

        public bool Available(CustomOption option) => Base != "Extreme" || option.OnExtreme;
        public bool IsOn(CustomOption option) => _picked.Contains(option.Id) != option.Usual;
        public void Set(CustomOption option, bool on) { if (on == option.Usual) _picked.Remove(option.Id); else _picked.Add(option.Id); }

        private IEnumerable<CustomOption> Active => CustomOption.All.Where(o => _picked.Contains(o.Id) && Available(o));
        public string Options => string.Join(",", Active.Select(o => o.Id));

        public string Summary
        {
            get
            {
                var look = Active.Where(o => o.Group == CustomOption.Look).ToList();
                var added = Active.Where(o => !o.Usual).Select(o => o.Title).ToList();
                var removed = Active.Where(o => o.Usual && !look.Contains(o)).Select(o => o.Title).ToList();
                var parts = new List<string>();
                if (added.Count > 0) parts.Add("Added: " + string.Join(", ", added) + ".");
                if (removed.Count > 0) parts.Add("Left out: " + string.Join(", ", removed) + ".");
                if (look.Count > 0) parts.Add("Off: " + string.Join(", ", look.Select(o => o.Title)) + ".");
                if (Wallpaper != null) parts.Add("Your own wallpaper.");
                return parts.Count == 0 ? $"No changes, so it's the same as {Base}." : string.Join(" ", parts);
            }
        }

        public static string CheckUserName(string name)
        {
            if (!Allowed.IsMatch(name)) return "Use 1 to 20 letters, numbers, spaces, - or _.";
            return Reserved.Contains(name.ToLowerInvariant()) ? "Windows keeps that name for itself." : null;
        }

        public string Save() => string.Join("|", Base, string.Join(",", _picked), Wallpaper ?? "", UserName);

        public static CustomChoice Load(string saved)
        {
            var choice = new CustomChoice();
            var parts = (saved ?? "").Split('|');
            if (parts.Length != 4) return choice;
            if (parts[0] == "Extreme") choice.Base = parts[0];
            foreach (var id in parts[1].Split(',')) if (CustomOption.All.Any(o => o.Id == id)) choice._picked.Add(id);
            if (File.Exists(parts[2])) choice.Wallpaper = parts[2];
            if (CheckUserName(parts[3]) == null) choice.UserName = parts[3];
            return choice;
        }
    }
}
