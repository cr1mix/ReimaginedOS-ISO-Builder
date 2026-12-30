using System;
using System.IO;
using System.Windows;
using System.Windows.Controls;

namespace ReimaginedOS.IsoBuilder
{
    public partial class ReadyPage : Page
    {
        public ReadyPage()
        {
            InitializeComponent();
            NextText = "Build the ISO";
            ExtraText = "Change folder";
        }

        private string TestedText => Session.Edition.IsCustom ? "Checked against its fingerprint."
            : Session.Edition.Advanced ? $"Checked against its fingerprint. For this release I tested {Session.Edition.Name} with build 26300.10251."
            : $"The version I tested {Session.Edition.Name} with, checked against its fingerprint.";

        public override void Enter()
        {
            Heading.Text = $"Ready to build {Session.Title}";
            var free = Session.FreeMemoryGb;
            var time = free >= 10.5 ? (Session.FromUpdateSet ? "50 to 90 minutes on most PCs" : "30 to 60 minutes on most PCs") : Session.FromUpdateSet ? "about 1.5 to 2 hours with the memory that's free now" : "45 to 90 minutes with the memory that's free now";
            TimeNote.Text = $"It takes {time}. Windows asks for administrator permission when you start, because building an image needs it.";
            Error.Text = "";
            Checks.Children.Clear();

            if (Session.Edition.IsCustom) Check(1, $"Custom ISO, starting from {Session.Custom.Base}. No support", Session.Custom.Summary);

            Check(Session.Source.Tested ? 0 : 1, Path.GetFileNameWithoutExtension(Session.Source.FileName),
                Session.Source.Tested ? TestedText : "I haven't tested every edition with this version. If something breaks, use build 26300.9457.");

            if (Session.Source.Windows10) Check(1, "Windows 10 is out of support", "Microsoft ended free security updates in October 2025. If this PC can run Windows 11, use that.");

            if (Session.Pc.OwnRegion) Check(0, "Keyboard, region and time zone from this PC", $"{Session.Pc.KeyboardText}. {Session.Pc.RegionText}.");
            if (Session.Pc.OwnDrivers) Check(0, "Drivers from this PC", "Network and storage drivers go into the ISO. Install it on this PC.");
            if (Session.Pc.DriverFolder != null) Check(0, "Your own drivers", Session.Pc.DriverFolder);

            var space = Session.FreeSpace >= Session.SpaceForBuild;
            Check(space ? 0 : 2, $"{Session.Size(Session.FreeSpace)} free on {Session.Folder.Substring(0, 2)}",
                space ? $"The ISO is saved as {Session.OutputIso}" : $"The build needs {Session.Size(Session.SpaceForBuild)}. Free up space or change the folder.");

            var memory = Session.MemoryGb;
            Check(memory >= 7 && free >= 4 ? 0 : 1, $"{Math.Round(memory):0} GB of RAM, {free:0.0} GB free",
                free < 4 ? "Close games, virtual machines and other big programs before you start." : free >= 10.5 ? "Keep big programs and games closed while it builds." : "With less than 10 GB free I use a method that needs less memory but can take twice as long. Closing other programs helps.");

            var build = Session.WindowsBuild;
            Check(build >= 19045 ? 0 : 1, $"This PC runs Windows {(build >= 22000 ? "11" : "10")}, build {build}", build >= 19045 ? "New enough to build the image." : "I've only tested building on Windows 10 22H2 and newer. It may not work here.");

            if (PcTools.MissingBasics.Length > 0) Check(2, "Parts of Windows are missing", $"This PC doesn't have {string.Join(", ", PcTools.MissingBasics)}. Repair Windows or build on another PC.");
            else if (PcTools.NeedsKit) Check(2, "Image tools missing", $"Not working on this PC: {PcTools.MissingNames}. When you press Build, I offer to install Microsoft's tools.");

            if (SystemParameters.PowerLineStatus == PowerLineStatus.Offline) Check(1, "Running on battery", "Plug the PC in before you start.");

            CanNext = space;
            Refresh();
        }

        private void Check(int level, string title, string note)
        {
            var row = new DockPanel();
            var icon = new Border
            {
                Width = 40, Height = 40, CornerRadius = new CornerRadius(20), Margin = new Thickness(0, 0, 16, 0), Background = Paint(level == 0 ? "SurfaceHighest" : level == 1 ? "TertiaryContainer" : "PrimaryContainer"),
                Child = new TextBlock { Text = level == 0 ? "\uE73E" : level == 1 ? "\uE7BA" : "\uE711", Style = Look("Icon"), Foreground = Paint(level == 0 ? "Ok" : level == 1 ? "OnTertiaryContainer" : "OnPrimaryContainer") }
            };
            DockPanel.SetDock(icon, Dock.Left);
            row.Children.Add(icon);
            var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            text.Children.Add(new TextBlock { Text = title, Style = Look("TitleMedium") });
            text.Children.Add(new TextBlock { Text = note, Style = Look("BodyText"), Margin = new Thickness(0, 2, 0, 0) });
            row.Children.Add(text);
            Checks.Children.Add(new Border { Background = Paint("SurfaceContainer"), CornerRadius = new CornerRadius(16), Padding = new Thickness(20, 14, 20, 14), Margin = new Thickness(0, 0, 0, 4), Child = row });
        }

        public override async void Extra()
        {
            var picked = FolderPicker.Show(Shell, "Choose where to build");
            if (picked == null) return;
            var problem = Session.SetFolder(picked);
            if (problem != null) await Shell.AskAsync("This folder won't work", problem, "OK", null);
            Enter();
        }

        public override async void Next()
        {
            Error.Text = "";
            if (File.Exists(Session.OutputIso) && !await Shell.AskAsync("Replace the ISO?", $"{Path.GetFileName(Session.OutputIso)} is already in this folder. The new one takes its place.", "Replace", "Cancel")) return;
            if (!await Shell.GetToolsAsync()) { Enter(); return; }
            var problem = Builder.Start(Session);
            if (problem != null) Error.Text = problem;
            else Shell.Go(1);
        }
    }
}
