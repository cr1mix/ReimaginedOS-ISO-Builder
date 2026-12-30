using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

namespace ReimaginedOS.IsoBuilder
{
    public abstract class Page : UserControl
    {
        protected Session Session { get; private set; }
        protected MainWindow Shell { get; private set; }
        public string NextText { get; protected set; } = "Continue";
        public string BackText { get; protected set; } = "Back";
        public string ExtraText { get; protected set; }
        public bool CanNext { get; protected set; } = true;

        public void Attach(MainWindow shell, Session session) { Shell = shell; Session = session; }
        public virtual void Enter() { }
        public virtual void Next() => Shell.Go(1);
        public virtual void Back() => Shell.Go(-1);
        public virtual void Extra() { }
        public virtual bool Busy => false;
        public virtual bool Applies => true;
        public virtual Task<bool> ConfirmCloseAsync() => Task.FromResult(true);
        protected void Refresh() => Shell.UpdateButtons();
        protected static Visibility When(bool shown) => shown ? Visibility.Visible : Visibility.Collapsed;
        protected Brush Paint(string key) => (Brush)FindResource(key);
        protected Style Look(string key) => (Style)FindResource(key);
    }

    public partial class MainWindow : Window
    {
        private static readonly string[] StepNames = { "Edition", "Options", "Windows version", "Your PC", "Check", "Build", "Done" };
        private static readonly string[] StepIcons = { "\uE80A", "\uE9E9", "\uE896", "\uE977", "\uE9D5", "\uE90F", "\uE73E" };
        private readonly Page[] _pages;
        private readonly Session _session = new Session();
        private TaskCompletionSource<bool> _dialog;
        private bool _closing, _installing;
        private int _index;

        public MainWindow()
        {
            InitializeComponent();
            FitScreen();
            _pages = new Page[] { new EditionPage(), new CustomPage(), new WindowsPage(), new PcPage(), new ReadyPage(), new BuildPage(), new DonePage() };
            foreach (var page in _pages) page.Attach(this, _session);
            for (var i = 0; i < StepNames.Length; i++)
            {
                var row = new StackPanel { Orientation = Orientation.Horizontal };
                row.Children.Add(new TextBlock { Text = StepIcons[i], Style = (Style)FindResource("Icon"), Width = 24, TextAlignment = TextAlignment.Center });
                row.Children.Add(new TextBlock { Text = StepNames[i], Style = (Style)FindResource("Label"), Margin = new Thickness(12, 0, 0, 0), VerticalAlignment = VerticalAlignment.Center });
                Steps.Children.Add(new Border { Height = 48, CornerRadius = new CornerRadius(24), Padding = new Thickness(16, 0, 16, 0), Margin = new Thickness(0, 0, 0, 4), Child = row });
            }
            Show(0);
            ContentRendered += Opened;
        }

        private void FitScreen()
        {
            var screen = SystemParameters.WorkArea;
            var scale = Math.Min(1, Math.Min(screen.Width / MinWidth, screen.Height / MinHeight));
            if (scale < 1) Root.LayoutTransform = new ScaleTransform(scale, scale);
            MinWidth *= scale;
            MinHeight *= scale;
            Width = Math.Min(Width, screen.Width);
            Height = Math.Min(Height, screen.Height);
        }

        private async void Opened(object sender, EventArgs e)
        {
            ContentRendered -= Opened;
            await GetToolsAsync();
        }

        private Page Current => _pages[_index];

        public void Go(int by)
        {
            var index = _index + by;
            while (!_pages[index].Applies) index += by;
            Show(index);
        }

        public void UpdateSteps()
        {
            for (var i = 0; i < _pages.Length; i++) Steps.Children[i].Visibility = _pages[i].Applies ? Visibility.Visible : Visibility.Collapsed;
        }

        public void Show(int index)
        {
            _index = index;
            Host.Content = Current;
            for (var i = 0; i < StepNames.Length; i++)
            {
                var pill = (Border)Steps.Children[i];
                pill.Background = i == index ? (Brush)FindResource("SecondaryContainer") : Brushes.Transparent;
                foreach (TextBlock text in ((StackPanel)pill.Child).Children) text.Foreground = (Brush)FindResource(i == index ? "OnSecondaryContainer" : i < index ? "OnSurface" : "Outline");
                ((TextBlock)((StackPanel)pill.Child).Children[0]).Text = i < index ? "\uE73E" : StepIcons[i];
            }
            UpdateSteps();
            Current.Enter();
            UpdateButtons();
            Host.BeginAnimation(OpacityProperty, new DoubleAnimation(0, 1, TimeSpan.FromMilliseconds(200)));
        }

        public void UpdateButtons()
        {
            Set(NextButton, Current.NextText);
            NextButton.IsEnabled = Current.CanNext;
            Set(BackButton, Current.BackText);
            Set(ExtraButton, Current.ExtraText);
            PlaceText.Text = $"Files go in {_session.Folder}\n{Session.Size(_session.FreeSpace)} free";
        }

        private static void Set(Button button, string text)
        {
            button.Content = text;
            button.Visibility = text == null ? Visibility.Collapsed : Visibility.Visible;
        }

        public Task<bool> AskAsync(string title, string text, string yes, string no)
        {
            _dialog?.TrySetResult(false);
            _dialog = new TaskCompletionSource<bool>();
            DialogTitle.Text = title;
            DialogText.Text = text;
            Set(DialogYes, yes);
            Set(DialogNo, no);
            DialogButtons.Visibility = Visibility.Visible;
            Scrim.Visibility = Visibility.Visible;
            DialogYes.Focus();
            return _dialog.Task;
        }

        public async Task<bool> InstallAsync(string title, string text, Func<Task> install)
        {
            DialogTitle.Text = title;
            DialogText.Text = text;
            DialogButtons.Visibility = Visibility.Collapsed;
            Scrim.Visibility = Visibility.Visible;
            string problem = null;
            var clock = Stopwatch.StartNew();
            var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };
            timer.Tick += (s, e) => DialogText.Text = $"{text}\n\n{(int)clock.Elapsed.TotalMinutes}:{clock.Elapsed.Seconds:00} so far";
            timer.Start();
            _installing = true;
            try { await install(); }
            catch (Exception ex) { problem = ex.Message; }
            finally { _installing = false; timer.Stop(); }
            Scrim.Visibility = Visibility.Collapsed;
            if (problem != null) await AskAsync("That didn't work", problem, "OK", null);
            return problem == null;
        }

        public async Task<bool> GetToolsAsync()
        {
            var basics = PcTools.MissingBasics;
            if (basics.Length > 0)
            {
                await AskAsync("Parts of Windows are missing", $"This PC doesn't have {string.Join(", ", basics)}. They come with Windows and can't be downloaded on their own. Repair Windows or build on another PC.", "OK", null);
                return false;
            }
            if (!PcTools.NeedsKit) return true;
            if (!await AskAsync("Download Microsoft's image tools?", $"The build needs something that doesn't work on this PC: {PcTools.MissingNames}.\n\nI can download Microsoft's free Deployment Tools (Windows ADK, about 100 MB) and install them for you. Windows asks for administrator permission.", "Download and install", "Not now")) return false;
            return await InstallAsync("Installing the image tools", "Downloading them from Microsoft and installing them. This can take a few minutes.", PcTools.InstallKitAsync);
        }

        private void Dialog_Click(object sender, RoutedEventArgs e)
        {
            Scrim.Visibility = Visibility.Collapsed;
            _dialog.TrySetResult(sender == DialogYes);
        }

        private async void Window_Closing(object sender, CancelEventArgs e)
        {
            if (_installing) { e.Cancel = true; return; }
            if (_closing || !Current.Busy) return;
            e.Cancel = true;
            await Task.Yield();
            if (!await Current.ConfirmCloseAsync()) return;
            _closing = true;
            Close();
        }

        private async void License_Click(object sender, RoutedEventArgs e)
        {
            if (!await AskAsync("License",
                "You can use this app to build ReimaginedOS ISOs, with the options it offers.\n\n" +
                "You can't reuse its code or scripts to make your own ISO, change it, or customize it with other software. An ISO with this code may only be built with this app.\n\n" +
                "The ToolBox, the shell and the apps inside the ISO are open source under the GPLv3.", "Read the license", "Close")) return;
            var folder = Path.GetFullPath(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, @"payload\license"));
            if (Directory.Exists(folder)) Process.Start("explorer.exe", "\"" + folder + "\"");
        }

        private void Next_Click(object sender, RoutedEventArgs e) { if (Scrim.Visibility != Visibility.Visible) Current.Next(); }
        private void Back_Click(object sender, RoutedEventArgs e) => Current.Back();
        private void Extra_Click(object sender, RoutedEventArgs e) => Current.Extra();
        private void Minimize_Click(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
        private void Maximize_Click(object sender, RoutedEventArgs e) => WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
        private void Close_Click(object sender, RoutedEventArgs e) => Close();

        private void Window_StateChanged(object sender, EventArgs e)
        {
            var max = WindowState == WindowState.Maximized;
            Root.Margin = max ? new Thickness(7) : new Thickness(0);
            MaxButton.Content = max ? "\uE923" : "\uE922";
        }
    }
}
