using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading;
using System.Windows;
using System.Windows.Navigation;

namespace ReimaginedOS.IsoBuilder
{
    public partial class DonePage : Page
    {
        private Builder _builder;
        private string _hash;

        public DonePage()
        {
            InitializeComponent();
            NextText = "Close";
        }

        public override async void Enter()
        {
            _builder = Builder.Current;
            var good = _builder.Succeeded;
            var cancelled = _builder.Failure == "Cancelled";
            GoodPanel.Visibility = When(good);
            BadCard.Visibility = When(!good && !cancelled);
            BackText = good ? "Build another edition" : "Start again";
            ExtraText = good || cancelled ? null : "Open the log";
            if (!good)
            {
                Heading.Text = cancelled ? "Build cancelled" : "The build stopped";
                Note.Text = cancelled ? "The unfinished files are gone. The Windows file is kept for next time." : "The Windows on this PC wasn't changed. This is what went wrong:";
                BadText.Text = _builder.Failure;
                return;
            }

            var iso = _builder.OutputIso;
            Heading.Text = Session.Edition.IsCustom ? "Your custom ISO is ready" : $"{Session.Edition.Name} is ready";
            Note.Text = $"Built in {Math.Max(1, Math.Round(_builder.Elapsed.TotalMinutes)):0} minutes.";
            FileText.Text = Path.GetFileName(iso);
            SizeText.Text = $"{new FileInfo(iso).Length / 1073741824.0:0.00} GB in {Path.GetDirectoryName(iso)}";
            HashText.Text = "Calculating";
            CopyButton.IsEnabled = false;
            var files = Downloaded();
            if (files.Length > 0) ExtraText = $"Delete the Windows download ({Session.Size(files.Sum(f => f.Length))})";
            Refresh();
            try
            {
                _hash = await Hashing.FileAsync(iso, 64, null, CancellationToken.None);
                HashText.Text = _hash;
                CopyButton.IsEnabled = true;
            }
            catch (IOException ex) { HashText.Text = ex.Message; }
        }

        private FileInfo[] Downloaded()
        {
            if (!Session.IsoPath.StartsWith(Session.IsoFolder + "\\", StringComparison.OrdinalIgnoreCase)) return new FileInfo[0];
            if (Directory.Exists(Session.IsoPath)) return new DirectoryInfo(Session.IsoPath).GetFiles("*", SearchOption.AllDirectories);
            return File.Exists(Session.IsoPath) ? new[] { new FileInfo(Session.IsoPath) } : new FileInfo[0];
        }

        public override void Next() => Shell.Close();
        public override async void Back()
        {
            Shell.Show(0);
            if (!_builder.Succeeded) await Shell.GetToolsAsync();
        }

        public override async void Extra()
        {
            if (!_builder.Succeeded) { Process.Start("notepad.exe", $"\"{_builder.LogFile}\""); return; }
            if (!await Shell.AskAsync("Delete the Windows download?", "To build another edition you'd have to download it again.", "Delete", "Keep it")) return;
            foreach (var file in Downloaded()) file.Delete();
            if (Directory.Exists(Session.IsoPath))
                foreach (var folder in Directory.GetDirectories(Session.IsoPath, "*", SearchOption.AllDirectories).OrderByDescending(d => d.Length).Concat(new[] { Session.IsoPath }))
                    if (!Directory.EnumerateFileSystemEntries(folder).Any()) Directory.Delete(folder);
            ExtraText = null;
            Refresh();
        }

        private void Open_Click(object sender, RoutedEventArgs e) => Process.Start("explorer.exe", $"/select,\"{_builder.OutputIso}\"");
        private void Copy_Click(object sender, RoutedEventArgs e) => Clipboard.SetText(_hash);
        private void Link_RequestNavigate(object sender, RequestNavigateEventArgs e) => Process.Start(new ProcessStartInfo(e.Uri.AbsoluteUri) { UseShellExecute = true });
    }
}
