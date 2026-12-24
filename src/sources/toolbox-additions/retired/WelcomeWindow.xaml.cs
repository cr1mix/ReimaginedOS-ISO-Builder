using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Net.NetworkInformation;
using System.Threading.Tasks;
using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Shapes;
using ReimaginedOS.ToolBox.Controls;
using ReimaginedOS.ToolBox.Models;
using ReimaginedOS.ToolBox.Services;
using Windows.UI;

namespace ReimaginedOS.ToolBox.Pages;

public sealed partial class WelcomeWindow : Window
{
    private enum S { Welcome, Performance, Preferences, Apps, Apply, Done }
    private S _step = S.Welcome;
    private bool _applying, _finished, _needsRestart;

    private readonly CheckBox _autoTune = Check("Auto-tune for this hardware", "Reads your CPU, GPU, memory and network adapter and applies the matching ReimaginedOS settings.", true);
    private readonly CheckBox _tuningPack = Check("Hardware tuning pack", "CPU power automation, device power saving off, network adapter latency settings. Undo any time with Repair Tuning.", true);
    private readonly CheckBox _msi = Check("MSI mode for GPU, network and storage", "Message-signalled interrupts: lower latency on most PCs. Takes effect after a restart.", false);
    private readonly CheckBox _nvidia = Check("ReimaginedOS NVIDIA profile", "Imports the ReimaginedOS driver profile (desktop or laptop is picked automatically). Needs the NVIDIA driver.", true);
    private readonly CheckBox _restorePoint = Check("Create a restore point first", "Turns System Restore on for C: and saves the current state, so every change below can be rolled back.", true);
    private readonly RadioButtons _browser = new() { Header = "Web browser", MaxColumns = 4 };
    private readonly CheckBox _zip = Check("7-Zip", "Archive manager.", true);
    private readonly CheckBox _gaming = Check("Gaming Essentials", "Visual C++ 2005-2022, DirectX legacy runtime, .NET 8 Desktop and .NET Framework 3.5: what games and launchers expect.", true);
    private readonly CheckBox _store = Check("Microsoft Store", "ReimaginedOS ships without the Store. Installs it from Microsoft.", false);
    private readonly CheckBox _openShell = Check("Open-Shell", "Classic Start menu.", false);
    private readonly List<(TweakItem Item, ToggleSwitch Switch)> _prefs = new();
    private static readonly string[] PrefKeys =
    {
        "Taskbar/Centered-Taskbar", "Explorer/Classic-Context-Menu", "Explorer/File-Extensions", "Explorer/Hidden-Files",
        "Taskbar/Seconds-In-Clock", "Windows/Animations", "Windows/Transparency", "Windows/NumLock-On-Startup",
    };
    private bool _hasNvidia;
    private string _hwLine = "Reading your hardware…";

    public WelcomeWindow()
    {
        InitializeComponent();
        LogService.Attach(DispatcherQueue);
        ExtendsContentIntoTitleBar = true;
        SetTitleBar(TitleBar);
        AppWindow.SetIcon(System.IO.Path.Combine(AppContext.BaseDirectory, "Assets", "toolbox.ico"));
        if (AppWindow.Presenter is OverlappedPresenter op) op.Maximize();
        if (Content is FrameworkElement fe) fe.RequestedTheme = ElementTheme.Dark;
        AppWindow.Closing += (_, e) => { if (_applying) e.Cancel = true; else MarkDone(); };
        Fx.Breathe(Glow, 0.65f, 1f, 7);

        foreach (var b in new[] { "None", "Brave", "Firefox", "Chrome" }) _browser.Items.Add(b);
        _browser.SelectedIndex = 1;

        Catalog.Load();
        _ = Pack.EnsureAsync();
        foreach (var key in PrefKeys)
        {
            var t = Find(key);
            if (t == null || !t.IsToggle || t.ScriptPath == null) continue;
            _prefs.Add((t, new ToggleSwitch { OnContent = "On", OffContent = "Off", IsEnabled = false, MinWidth = 0 }));
        }
        _ = LoadStateAsync();
        Show(S.Welcome);
    }

    private async Task LoadStateAsync()
    {
        try
        {
            var pc = await HardwareInfo.SnapshotAsync();
            _hasNvidia = pc.Gpus.Any(g => g.Name.Contains("NVIDIA", StringComparison.OrdinalIgnoreCase));
            var gpu = pc.Gpus.FirstOrDefault(g => !g.Integrated) ?? pc.Gpus.FirstOrDefault();
            _hwLine = string.Join("  ·  ", new[] { pc.Cpu?.Name ?? "", gpu?.Name ?? "" }.Where(s => s.Length > 0));
        }
        catch (Exception ex) { _hwLine = ""; LogService.Warn("Welcome: hardware info: " + ex.Message); }
        DispatcherQueue.TryEnqueue(() => { if (_step == S.Performance) Show(S.Performance); });
        try
        {
            await StatusService.RefreshAsync(_prefs.Select(p => p.Item), reuseInFlight: false);
            DispatcherQueue.TryEnqueue(() =>
            {
                foreach (var (item, sw) in _prefs) { sw.IsOn = item.IsOn; sw.IsEnabled = item.HasStatus && item.Status != "unknown"; }
            });
        }
        catch (Exception ex) { LogService.Warn("Welcome: reading toggles: " + ex.Message); }
    }

    private void Next_Click(object sender, RoutedEventArgs e)
    {
        switch (_step)
        {
            case S.Apply when !_finished: return;
            case S.Apply: Show(S.Done); break;
            case S.Done: Finish(openToolBox: false); break;
            case S.Apps: Show(S.Apply); _ = ApplyAsync(); break;
            default: Show(_step + 1); break;
        }
    }

    private void Back_Click(object sender, RoutedEventArgs e)
    {
        if (_step is S.Welcome or S.Apply or S.Done) return;
        Show(_step - 1);
    }

    private void Show(S step)
    {
        _step = step;
        Step.Content = step switch
        {
            S.Welcome => WelcomeView(),
            S.Performance => PerformanceView(),
            S.Preferences => PreferencesView(),
            S.Apps => AppsView(),
            S.Apply => _applyView ??= ApplyView(),
            _ => DoneView(),
        };
        BackButton.Visibility = step is S.Welcome or S.Apply or S.Done ? Visibility.Collapsed : Visibility.Visible;
        NextButton.Content = step switch
        {
            S.Welcome => "Get started",
            S.Apps => "Set up my PC",
            S.Apply => "Continue",
            S.Done => "Finish",
            _ => "Next",
        };
        NextButton.IsEnabled = step != S.Apply || _finished;
        DrawDots();
    }

    private void DrawDots()
    {
        Dots.Children.Clear();
        for (int i = 0; i <= (int)S.Done; i++)
        {
            bool cur = i == (int)_step, done = i < (int)_step;
            Dots.Children.Add(new Rectangle
            {
                Width = cur ? 28 : 8, Height = 8, RadiusX = 4, RadiusY = 4,
                Fill = new SolidColorBrush(cur ? Fx.Accent : done ? Color.FromArgb(0xAA, 0xE5, 0x48, 0x4D) : Color.FromArgb(0x40, 0xFF, 0xFF, 0xFF)),
            });
        }
    }

    private UIElement WelcomeView()
    {
        var p = Stack(12);
        p.VerticalAlignment = VerticalAlignment.Center;
        p.Children.Add(Kicker("WELCOME"));
        p.Children.Add(new TextBlock { Text = "Let's finish setting up your PC", FontSize = 40, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
        p.Children.Add(Body("Windows is installed. A few things depend on your hardware and on downloads, so they could not be done while ReimaginedOS was being built. " +
                            "Pick what you want and ReimaginedOS does the rest in one go. It takes a few minutes."));
        p.Children.Add(Body("You can skip this: every option is also in the ReimaginedOS ToolBox."));
        var skip = new HyperlinkButton { Content = "Skip setup", Padding = new Thickness(0), Margin = new Thickness(0, 8, 0, 0) };
        skip.Click += (_, _) => Finish(openToolBox: false);
        p.Children.Add(skip);
        return Animate(p);
    }

    private UIElement PerformanceView()
    {
        var p = Stack(6);
        p.Children.Add(Kicker("PERFORMANCE"));
        p.Children.Add(Heading("Tune ReimaginedOS for this PC"));
        if (_hwLine.Length > 0) p.Children.Add(Body(_hwLine, 0.7));
        p.Children.Add(Spacer(10));
        p.Children.Add(Card(_autoTune));
        p.Children.Add(Card(_tuningPack));
        p.Children.Add(Card(_msi));
        if (_hasNvidia) p.Children.Add(Card(_nvidia));
        return Animate(Scroll(p));
    }

    private UIElement PreferencesView()
    {
        var p = Stack(6);
        p.Children.Add(Kicker("PREFERENCES"));
        p.Children.Add(Heading("Make it yours"));
        p.Children.Add(Body("These show how your PC is set right now. Change what you like; the rest stays as it is.", 0.7));
        p.Children.Add(Spacer(10));
        if (_prefs.Count == 0) p.Children.Add(Body("Nothing to choose here."));
        foreach (var (item, sw) in _prefs)
        {
            var g = new Grid { ColumnSpacing = 16 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var t = Stack(2);
            t.Children.Add(new TextBlock { Text = item.Title, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
            if (item.HasDescription) t.Children.Add(new TextBlock { Text = item.Description, Opacity = 0.7, FontSize = 12, TextWrapping = TextWrapping.Wrap, MaxLines = 2, TextTrimming = TextTrimming.CharacterEllipsis });
            g.Children.Add(t);
            Detach(sw);
            Grid.SetColumn(sw, 1);
            sw.VerticalAlignment = VerticalAlignment.Center;
            g.Children.Add(sw);
            p.Children.Add(Card(g));
        }
        return Animate(Scroll(p));
    }

    private UIElement AppsView()
    {
        var p = Stack(6);
        p.Children.Add(Kicker("APPS"));
        p.Children.Add(Heading("Install your essentials"));
        var online = NetworkInterface.GetIsNetworkAvailable();
        p.Children.Add(Body(online ? "Downloaded from each vendor's official source through winget." : "No network connection right now: downloads will be skipped. Connect and use the ToolBox later.", 0.7));
        p.Children.Add(Spacer(10));
        p.Children.Add(Card(_browser));
        p.Children.Add(Card(_gaming));
        p.Children.Add(Card(_zip));
        p.Children.Add(Card(_store));
        p.Children.Add(Card(_openShell));
        p.Children.Add(Spacer(6));
        p.Children.Add(Card(_restorePoint));
        return Animate(Scroll(p));
    }

    private sealed class Job
    {
        public required string Title { get; init; }
        public required Func<Task<bool>> Run { get; init; }
        public bool Restart { get; init; }
        public ProgressRing Ring { get; } = new() { Width = 18, Height = 18, IsActive = false };
        public FontIcon Icon { get; } = new() { FontSize = 16, Glyph = "", Opacity = 0.35 };
        public TextBlock Status { get; } = new() { Opacity = 0.6, FontSize = 12, Text = "Waiting" };
    }

    private UIElement? _applyView;
    private readonly List<Job> _jobs = new();
    private readonly ProgressBar _bar = new() { Minimum = 0, Maximum = 1, Value = 0, Margin = new Thickness(0, 8, 0, 8) };

    private UIElement ApplyView()
    {
        BuildJobs();
        _bar.Maximum = Math.Max(1, _jobs.Count);
        var p = Stack(6);
        p.Children.Add(Kicker("SETTING UP"));
        p.Children.Add(Heading(_jobs.Count == 0 ? "Nothing to do" : "Setting up your PC"));
        p.Children.Add(Body("Leave this window open. Downloads can take a while on a slow connection.", 0.7));
        p.Children.Add(_bar);
        foreach (var j in _jobs)
        {
            var g = new Grid { ColumnSpacing = 14 };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var icon = new Grid(); icon.Children.Add(j.Icon); icon.Children.Add(j.Ring);
            g.Children.Add(icon);
            var title = new TextBlock { Text = j.Title, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap };
            Grid.SetColumn(title, 1); g.Children.Add(title);
            j.Status.VerticalAlignment = VerticalAlignment.Center;
            Grid.SetColumn(j.Status, 2); g.Children.Add(j.Status);
            p.Children.Add(Card(g));
        }
        return Animate(Scroll(p));
    }

    private void BuildJobs()
    {
        _jobs.Clear();
        void Act(bool on, string title, string key, string label, bool restart = false)
        {
            if (!on) return;
            var a = FindAction(key, label);
            if (a == null) { LogService.Warn($"Welcome: {key} > {label} is not in this ToolBox"); return; }
            _jobs.Add(new Job { Title = title, Restart = restart, Run = () => RunActionAsync(a, title) });
        }
        bool online = NetworkInterface.GetIsNetworkAvailable();
        Act(_restorePoint.IsChecked == true, "Restore point", "System/Restore-Point", "Create");
        Act(_autoTune.IsChecked == true, "Hardware auto-tune", "CPU/Hardware-Auto-Tune", "Start", restart: true);
        Act(_tuningPack.IsChecked == true, "Hardware tuning pack", "CPU/Hardware-Tuning-Pack", "Apply", restart: true);
        Act(_msi.IsChecked == true, "MSI mode", "CPU/MSI-Mode", "Enable", restart: true);
        Act(_hasNvidia && _nvidia.IsChecked == true, "NVIDIA profile", "GPU/Nvidia-Profile", "Apply");
        foreach (var (item, sw) in _prefs)
        {
            if (!sw.IsEnabled || sw.IsOn == item.IsOn) continue;
            var on = sw.IsOn;
            _jobs.Add(new Job { Title = $"{item.Title}: {(on ? "on" : "off")}", Run = () => TweakActions.SetToggleAsync(item, on, confirm: false) });
        }
        if (online)
        {
            Act(_gaming.IsChecked == true, "Gaming Essentials", "Apps/Runtimes", "Gaming-Essentials");
            if (_browser.SelectedItem is string b && b != "None") Act(true, b, "Apps/Install-Apps", b);
            Act(_zip.IsChecked == true, "7-Zip", "Apps/Install-Apps", "7-Zip");
            Act(_store.IsChecked == true, "Microsoft Store", "Apps/Microsoft-Store", "Install");
            Act(_openShell.IsChecked == true, "Open-Shell", "Apps/Install-Apps", "OpenShell");
        }
    }

    private async Task ApplyAsync()
    {
        _applying = true;
        NextButton.IsEnabled = false;
        await Pack.EnsureAsync();
        int i = 0, failed = 0;
        foreach (var j in _jobs)
        {
            j.Icon.Opacity = 0; j.Ring.IsActive = true; j.Status.Text = "Working…"; j.Status.Opacity = 0.9;
            bool ok;
            try { ok = await j.Run(); }
            catch (Exception ex) { ok = false; LogService.Warn($"Welcome: {j.Title}: {ex.Message}"); }
            j.Ring.IsActive = false; j.Icon.Opacity = 1;
            j.Icon.Glyph = ok ? "" : "";
            j.Icon.Foreground = new SolidColorBrush(ok ? Color.FromArgb(0xFF, 0x6C, 0xCB, 0x5F) : Fx.Accent);
            j.Status.Text = ok ? "Done" : "Did not finish (see the ToolBox Log)";
            if (!ok) failed++;
            if (ok && j.Restart) _needsRestart = true;
            _bar.Value = ++i;
        }
        _failed = failed;
        _applying = false;
        _finished = true;
        NextButton.IsEnabled = true;
        if (_step == S.Apply) Show(S.Done);
    }
    private int _failed;

    private UIElement DoneView()
    {
        var p = Stack(12);
        p.VerticalAlignment = VerticalAlignment.Center;
        p.Children.Add(Kicker("ALL SET"));
        p.Children.Add(new TextBlock { Text = "ReimaginedOS is ready", FontSize = 40, FontWeight = FontWeights.SemiBold });
        p.Children.Add(Body(_failed == 0 ? "Everything you picked is done." : $"{_failed} step(s) did not finish. The ToolBox's Log page shows why; you can run them again from there."));
        if (_needsRestart) p.Children.Add(Body("Some changes take effect after a restart.", 0.8));
        var row = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 10, Margin = new Thickness(0, 12, 0, 0) };
        if (_needsRestart)
        {
            var r = new Button { Content = "Restart now", Style = (Style)Application.Current.Resources["AccentButtonStyle"] };
            r.Click += (_, _) => { MarkDone(); try { Process.Start(new ProcessStartInfo("shutdown.exe", "/r /t 3") { CreateNoWindow = true, UseShellExecute = false }); } catch { } Application.Current.Exit(); };
            row.Children.Add(r);
        }
        var tb = new Button { Content = "Open the ToolBox" };
        tb.Click += (_, _) => Finish(openToolBox: true);
        row.Children.Add(tb);
        p.Children.Add(row);
        return Animate(p);
    }

    private static TweakItem? Find(string key) =>
        Catalog.All.FirstOrDefault(t => Edition.Key(t.Id).Equals(key, StringComparison.OrdinalIgnoreCase));

    private static string Norm(string s) => new string(s.Where(char.IsLetterOrDigit).ToArray()).ToLowerInvariant();

    private static ActionItem? FindAction(string key, string label)
    {
        var t = Find(key);
        if (t == null) return null;
        var want = Norm(label);
        return t.Actions.FirstOrDefault(a => !a.IsLink && !a.IsInteractive && Norm(a.Label).StartsWith(want))
            ?? t.Actions.FirstOrDefault(a => !a.IsLink && !a.IsInteractive && Norm(a.Label).Contains(want));
    }

    private static async Task<bool> RunActionAsync(ActionItem a, string title)
    {
        var label = $"Welcome > {title}";
        RunResult r;
        if (a.Arg != null) r = await ScriptRunner.ApplyScriptAsync(a.Path, a.ParamName ?? "Mode", a.Arg, label);
        else if (a.Path.EndsWith(".ps1", StringComparison.OrdinalIgnoreCase)) r = await ScriptRunner.ApplyScriptAsync(a.Path, "", null, label);
        else r = await ScriptRunner.ApplyCmdAsync(a.Path, a.SupportsSilent, label);
        return r.Ok;
    }

    private void MarkDone()
    {
        try { Microsoft.Win32.Registry.SetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\ReimaginedOS", "WelcomeDone", DateTime.Now.ToString("yyyyMMddHHmmss")); } catch { }
        try { Process.Start(new ProcessStartInfo("schtasks.exe", "/Delete /TN ReimaginedOS-Welcome /F") { CreateNoWindow = true, UseShellExecute = false }); } catch { }
    }

    private void Finish(bool openToolBox)
    {
        if (_applying) return;
        MarkDone();
        if (openToolBox)
        {
            try
            {
                Elevation.ReleaseInstance();
                Process.Start(new ProcessStartInfo(Environment.ProcessPath ?? System.IO.Path.Combine(AppContext.BaseDirectory, "reimaginedos_toolbox.exe")) { UseShellExecute = true });
            }
            catch (Exception ex) { LogService.Warn("Welcome: could not open the ToolBox: " + ex.Message); }
        }
        Application.Current.Exit();
    }

    private static CheckBox Check(string title, string desc, bool on)
    {
        var sp = new StackPanel { Spacing = 2, Margin = new Thickness(4, 0, 0, 0) };
        sp.Children.Add(new TextBlock { Text = title, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap });
        sp.Children.Add(new TextBlock { Text = desc, Opacity = 0.7, FontSize = 12, TextWrapping = TextWrapping.Wrap });
        return new CheckBox { Content = sp, IsChecked = on, HorizontalAlignment = HorizontalAlignment.Stretch };
    }

    private static StackPanel Stack(double spacing) => new() { Spacing = spacing };
    private static UIElement Spacer(double h) => new Border { Height = h };
    private static TextBlock Kicker(string s) => new() { Text = s, Style = (Style)Application.Current.Resources["RosKicker"] };
    private static TextBlock Heading(string s) => new() { Text = s, FontSize = 30, FontWeight = FontWeights.SemiBold, TextWrapping = TextWrapping.Wrap };
    private static TextBlock Body(string s, double opacity = 0.85) => new() { Text = s, Opacity = opacity, FontSize = 15, TextWrapping = TextWrapping.Wrap, MaxWidth = 760, HorizontalAlignment = HorizontalAlignment.Left };

    private static ScrollViewer Scroll(UIElement content) => new() { Content = content, VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(0, 0, 14, 0) };

    private static void Detach(UIElement e)
    {
        switch ((e as FrameworkElement)?.Parent)
        {
            case Panel p: p.Children.Remove(e); break;
            case Border b: b.Child = null; break;
            case ContentControl c: c.Content = null; break;
        }
    }

    private static Border Card(UIElement content)
    {
        Detach(content);
        var b = new Border
        {
            Child = content, Padding = new Thickness(18, 14, 18, 14), CornerRadius = new CornerRadius(8), BorderThickness = new Thickness(1),
            Background = new SolidColorBrush(Color.FromArgb(0x14, 0xFF, 0xFF, 0xFF)),
            BorderBrush = new SolidColorBrush(Color.FromArgb(0x33, 0xE5, 0x48, 0x4D)),
        };
        Fx.SetHover(b, true);
        Fx.SetEntrance(b, true);
        return b;
    }

    private static UIElement Animate(UIElement e) { Fx.Enter(e); return e; }
}
