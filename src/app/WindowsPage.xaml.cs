using System;
using System.IO;
using System.Linq;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Threading;
using Microsoft.Win32;

namespace ReimaginedOS.IsoBuilder
{
    public partial class WindowsPage : Page
    {
        private readonly WindowsSource[] _sources = WindowsSource.Create();
        private CancellationTokenSource _work;
        private WindowsSource _picked;
        private string _found;

        public WindowsPage()
        {
            InitializeComponent();
            foreach (var source in _sources)
            {
                var row = new RadioButton { Style = Look("ListRadio"), Tag = source, Content = Describe(source) };
                AutomationProperties.SetName(row, source.Title);
                row.Checked += (s, e) => { _picked = (WindowsSource)((RadioButton)s).Tag; UpdateChoice(); };
                Versions.Children.Add(row);
            }
            _picked = _sources[0];
        }

        public override bool Busy => _work != null;

        public override void Enter()
        {
            Error.Text = "";
            ShowProgress(false);
            ((RadioButton)Versions.Children[Array.IndexOf(_sources, _picked)]).IsChecked = true;
            UpdateChoice();
        }

        private UIElement Describe(WindowsSource source)
        {
            var row = new DockPanel();
            var size = new TextBlock { Text = source.SizeText, Style = Look("BodyText"), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(16, 0, 0, 0) };
            DockPanel.SetDock(size, Dock.Right);
            row.Children.Add(size);
            var title = new StackPanel { Orientation = Orientation.Horizontal };
            title.Children.Add(new TextBlock { Text = source.Title, Style = Look("TitleMedium") });
            if (source.Tag != null)
                title.Children.Add(new Border
                {
                    Background = Paint("Primary"), CornerRadius = new CornerRadius(8), Padding = new Thickness(8, 2, 8, 3), Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center,
                    Child = new TextBlock { Text = source.Tag, FontSize = 12, FontWeight = FontWeights.SemiBold, Foreground = Paint("OnPrimary") }
                });
            var text = new StackPanel { VerticalAlignment = VerticalAlignment.Center };
            text.Children.Add(title);
            text.Children.Add(new TextBlock { Text = source.Note, Style = Look("BodyText"), Margin = new Thickness(0, 2, 0, 0) });
            row.Children.Add(text);
            return row;
        }

        private void UpdateChoice()
        {
            if (Busy) return;
            _found = _picked.FindFile(new[] { Session.IsoFolder, Session.DownloadsFolder });
            var ready = _found != null || _picked.Kind == SourceKind.MicrosoftPage && UupSet.Load(_picked.Build).FindFolder(Session.IsoFolder) != null;
            NextText = ready ? "Use the file on this PC" : _picked.Kind == SourceKind.OwnFile ? "Choose the file" : "Download";
            BackText = "Back";
            ExtraText = "Change folder";
            CanNext = true;
            Refresh();
        }

        private void ShowProgress(bool on)
        {
            ChoosePanel.Visibility = When(!on);
            ProgressPanel.Visibility = When(on);
            if (!on) return;
            NextText = null;
            ExtraText = null;
            BackText = "Cancel";
            Refresh();
        }

        public override async void Extra()
        {
            var picked = FolderPicker.Show(Shell, "Choose where to build");
            if (picked == null) return;
            var problem = Session.SetFolder(picked);
            if (problem != null) await Shell.AskAsync("This folder won't work", problem, "OK", null);
            UpdateChoice();
        }

        public override void Back()
        {
            if (Busy) _work.Cancel();
            else base.Back();
        }

        public override async Task<bool> ConfirmCloseAsync()
        {
            if (!await Shell.AskAsync("Stop the download?", "What's already downloaded is kept, so next time it carries on from there.", "Stop and close", "Keep going")) return false;
            _work?.Cancel();
            return true;
        }

        public override async void Next()
        {
            var source = _picked;
            var file = _found;
            if (source.Kind == SourceKind.OwnFile)
            {
                var dialog = new OpenFileDialog { Filter = "Windows image|*.iso;*.esd", Title = "Choose the Windows ISO" };
                if (dialog.ShowDialog(Shell) != true) return;
                file = dialog.FileName;
            }

            Error.Text = "";
            _work = new CancellationTokenSource();
            var done = false;
            try
            {
                Say("Getting Windows ready", "", source.Title, "", "");
                ShowProgress(true);
                file = source.Kind == SourceKind.OwnFile ? await InspectAsync(source, file) : await GetAsync(source, file, _work.Token);
                Session.Source = source;
                Session.IsoPath = file;
                done = true;
            }
            catch (OperationCanceledException) { }
            catch (Exception ex) { Error.Text = _work.IsCancellationRequested ? "" : ex.Message; }
            finally { _work.Dispose(); _work = null; WebPanel.Visibility = Visibility.Hidden; }

            if (done) { Shell.Go(1); return; }
            ShowProgress(false);
            UpdateChoice();
        }

        private async Task<string> GetAsync(WindowsSource source, string file, CancellationToken cancel)
        {
            if (file == null && source.Kind == SourceKind.MicrosoftPage && UupSet.Load(source.Build).FindFolder(Session.IsoFolder) is string ready) return ready;
            if (file == null)
            {
                Say("Asking Microsoft for the file", "This takes a few seconds.", source.Title, "", "");
                if (source.Kind == SourceKind.Catalog)
                {
                    await Catalog.FillAsync(source);
                    cancel.ThrowIfCancellationRequested();
                    file = source.FindFile(new[] { Session.IsoFolder });
                }
            }
            if (file == null)
            {
                if (Session.FreeSpace < source.Size + (1L << 30)) throw new IOException($"There isn't enough free space for the {source.SizeText} download. Change the folder or free up some space.");
                var url = source.Url;
                if (source.Kind == SourceKind.MicrosoftPage && !PcTools.HasWebView && !await GetWebViewAsync()) url = null;
                else if (source.Kind == SourceKind.MicrosoftPage)
                {
                    cancel.ThrowIfCancellationRequested();
                    ShowWeb("Opening Microsoft's page", "I pick the right file on it for you. It takes a few seconds, no need to click anything.");
                    using (var page = new MicrosoftPage(WebHost, AskUser))
                        url = await LinkOrNullAsync(page, source, cancel);
                }
                WebPanel.Visibility = Visibility.Hidden;
                if (url == null) return await GetUpdateSetAsync(source, cancel);
                ProgressPanel.Visibility = Visibility.Visible;
                Say(source.Windows10 ? "Downloading Windows 10" : "Downloading Windows 11", "You can keep using your PC. If you stop, it carries on from here next time.", source.FileName, "", "");
                file = await Downloader.RunAsync(url, Path.Combine(Session.IsoFolder, source.FileName), source.Size, (bytes, speed) => Post(() => ShowBytes(bytes, source.Size, speed)), cancel);
            }

            if (Session.WasVerified(file, source.Hash)) return file;
            Say("Checking the file", "Making sure it's exactly what Microsoft published.", Path.GetFileName(file), "", "");
            var hash = await Hashing.FileAsync(file, source.Hash.Length, v => Post(() => Percent(v)), cancel);
            if (hash != source.Hash) throw new InvalidDataException($"{file} is damaged or isn't the right file. Delete it and download it again.");
            Session.RememberVerified(file, hash);
            return file;
        }

        private async Task<bool> GetWebViewAsync()
        {
            if (!await Shell.AskAsync("Download Microsoft WebView2?", "This PC doesn't have it, and I need it to open Microsoft's download page. It's free and comes from Microsoft.\n\nWithout it I can get the same Windows build from Microsoft's update servers, but the build takes longer.", "Download and install", "Use the update servers")) return false;
            return await Shell.InstallAsync("Installing WebView2", "Downloading it from Microsoft and installing it. This takes a minute or two.", PcTools.InstallWebViewAsync);
        }

        private async Task<string> LinkOrNullAsync(MicrosoftPage page, WindowsSource source, CancellationToken cancel)
        {
            try { return await page.GetLinkAsync(source.FileName, cancel); }
            catch (FileReplacedException) { return null; }
            catch (IOException ex)
            {
                WebPanel.Visibility = Visibility.Hidden;
                if (await Shell.AskAsync("Use the update servers?", $"{ex.Message} I can get the same Windows build from Microsoft's update servers instead. The build takes longer that way.", "Use them", "Cancel")) return null;
                throw;
            }
        }

        private async Task<string> GetUpdateSetAsync(WindowsSource source, CancellationToken cancel)
        {
            var set = UupSet.Load(source.Build);
            ProgressPanel.Visibility = Visibility.Visible;
            Say("Downloading Windows 11", "I'm getting the same build from Microsoft's update servers instead of the ISO. You can stop and carry on later, but the build takes longer this way.", $"Build {set.build}, {set.files.Length} files", "", "");
            if (Session.FreeSpace < set.Size + (1L << 30)) throw new IOException($"There isn't enough free space for the {Session.Size(set.Size)} download. Change the folder or free up some space.");
            return await set.DownloadAsync(Session.IsoFolder, (bytes, speed) => Post(() => ShowBytes(bytes, set.Size, speed)), cancel);
        }

        private void ShowBytes(long bytes, long size, double speed)
        {
            Percent((double)bytes / size);
            ProgressLeft.Text = $"{Session.Size(bytes)} of {Session.Size(size)}  ·  {speed / 1048576:0.0} MB/s";
            ProgressRight.Text = speed > 1000 ? BuildPage.About(TimeSpan.FromSeconds((size - bytes) / speed)) : "";
        }

        private async Task<string> InspectAsync(WindowsSource source, string file)
        {
            Say("Looking inside the file", "Checking the version, the language and the edition.", Path.GetFileName(file), "", "");
            var info = await WindowsImage.ReadAsync(file, Session.EngineBase);
            if (info.Problem != null) throw new InvalidDataException(info.Problem);
            source.FileName = info.Name;
            source.Windows10 = info.Windows10;
            return file;
        }

        private void AskUser(string reason) => Post(() => ShowWeb("Microsoft wants you to do this part",
            $"{reason} Pick Windows 11 for x64, then English (United States), then the download button. I take over from there."));

        private void ShowWeb(string title, string note)
        {
            WebTitle.Text = title;
            WebNote.Text = note;
            ProgressPanel.Visibility = Visibility.Collapsed;
            WebPanel.Visibility = Visibility.Visible;
        }

        private void Post(Action action) => Dispatcher.BeginInvoke(action, DispatcherPriority.Background);

        private void Percent(double value)
        {
            Bar.Value = value;
            BigPercent.Text = $"{Math.Floor(value * 100):0}%";
        }

        private void Say(string title, string note, string file, string left, string right)
        {
            ProgressTitle.Text = title;
            ProgressNote.Text = note;
            ProgressFile.Text = file;
            ProgressLeft.Text = left;
            ProgressRight.Text = right;
            Bar.Value = 0;
            BigPercent.Text = "";
        }
    }
}
