using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Navigation;
using ReimaginedOS.ToolBox.Controls;
using ReimaginedOS.ToolBox.Models;
using ReimaginedOS.ToolBox.Services;

namespace ReimaginedOS.ToolBox.Pages;

public sealed partial class PostInstallPage : Page
{
    private static PcStatus? _pc;
    private static string? _running;
    private List<PostStep> _steps = new();
    private readonly List<string> _drawn = new();
    private SettingsCard? _runningCard;
    private bool _reading, _visible;

    public PostInstallPage() => InitializeComponent();

    protected override async void OnNavigatedTo(NavigationEventArgs e)
    {
        _visible = true;
        LogService.Added += OnLog;
        if (App.Window != null) App.Window.Activated += OnActivated;
        if (_pc != null) Show();
        await ReadAsync();
    }

    protected override void OnNavigatedFrom(NavigationEventArgs e)
    {
        _visible = false;
        LogService.Added -= OnLog;
        if (App.Window != null) App.Window.Activated -= OnActivated;
    }

    private DateTime _lastRead;

    private async void OnActivated(object sender, WindowActivatedEventArgs e)
    {
        if (e.WindowActivationState != WindowActivationState.Deactivated && _running == null && DateTime.Now - _lastRead > TimeSpan.FromSeconds(10)) await ReadAsync();
    }

    private async Task ReadAsync()
    {
        if (_reading) return;
        _reading = true;
        RefreshButton.IsEnabled = false;
        if (_pc == null) Progress.IsIndeterminate = true;
        try
        {
            var pc = await PostInstall.ReadAsync();
            if (pc != null) _pc = pc;
        }
        finally
        {
            _reading = false;
            _lastRead = DateTime.Now;
            RefreshButton.IsEnabled = true;
            if (_visible) Show();
        }
    }

    private void Show()
    {
        Progress.IsIndeterminate = false;
        if (_pc == null)
        {
            CountText.Text = "Your PC could not be checked. The Log page has the reason.";
            Progress.Visibility = Visibility.Collapsed;
            return;
        }
        Progress.Visibility = Visibility.Visible;
        try { _steps = PostInstall.Steps(_pc); }
        catch (Exception ex) { LogService.Error("Post Install: " + ex.Message); return; }

        int left = _steps.Count(s => !PostInstall.IsDone(s) && !PostInstall.IsSkipped(s));
        Progress.Maximum = _steps.Count;
        Progress.Value = _steps.Count - left;
        CountText.Text = left == 0 ? "All done" : $"{_steps.Count - left} of {_steps.Count} done";
        RestartBar.IsOpen = _pc.Restart;
        if (AppSettings.Current.PostInstallLeft != left) { AppSettings.Current.PostInstallLeft = left; AppSettings.Save(); }

        var next = _steps.FirstOrDefault(s => !PostInstall.IsDone(s) && !PostInstall.IsSkipped(s));
        while (_drawn.Count > _steps.Count) _drawn.RemoveAt(_drawn.Count - 1);
        while (Rows.Children.Count > _drawn.Count) Rows.Children.RemoveAt(Rows.Children.Count - 1);
        for (int i = 0; i < _steps.Count; i++)
        {
            var s = _steps[i];
            var look = string.Join("|", s.Key, i, s.Text, s.Fine, PostInstall.IsDone(s), PostInstall.IsSkipped(s), s == next, _running, string.Join(",", s.Buttons.Select(b => b.Text)));
            if (i < _drawn.Count && _drawn[i] == look) continue;
            var card = Card(s, i + 1, s == next);
            if (i < Rows.Children.Count) { Rows.Children[i] = card; _drawn[i] = look; }
            else { Rows.Children.Add(card); _drawn.Add(look); }
        }
        if (_running == null) _runningCard = null;
        if (left == 0 && File.Exists(PostInstall.DesktopLink))
        {
            var remove = new Button { Content = "Remove the shortcut" };
            remove.Click += (_, _) =>
            {
                try { File.Delete(PostInstall.DesktopLink); App.Window?.ShowNotice("Post Install", "The desktop shortcut is gone. This page stays in the ToolBox and in Start.", InfoBarSeverity.Success); }
                catch (Exception ex) { App.Window?.ShowNotice("Post Install", ex.Message, InfoBarSeverity.Warning); }
                Show();
            };
            Rows.Children.Add(new SettingsCard { Glyph = "\uE73E", Header = "You're done", Description = "The Post Install shortcut on the desktop is not needed anymore.", Content = remove });
        }
    }

    private SettingsCard Card(PostStep s, int number, bool next)
    {
        bool done = PostInstall.IsDone(s), skipped = PostInstall.IsSkipped(s), running = _running == s.Key;
        var card = new SettingsCard
        {
            Glyph = done ? "\uE73E" : s.Glyph,
            Header = $"{number}. {s.Title}" + (skipped ? " (skipped)" : ""),
            Description = running ? "Working on it…" : s.Text,
            Opacity = skipped ? 0.6 : 1,
            WrapThreshold = 620,
        };
        var panel = new StackPanel { Orientation = Orientation.Horizontal, Spacing = 8 };
        if (running)
        {
            panel.Children.Add(new ProgressRing { IsActive = true, Width = 20, Height = 20 });
            card.Content = panel;
            _runningCard = card;
            return card;
        }

        if (s.Buttons.Count > 0)
        {
            var main = new Button { Content = s.Buttons[0].Text, IsEnabled = _running == null };
            if (next) main.Style = Ui.Style("AccentButtonStyle");
            main.Click += async (_, _) => await RunAsync(s, s.Buttons[0]);
            panel.Children.Add(main);
        }
        if (s.Manual && !done && !skipped)
        {
            var good = new Button { Content = "Done" };
            AutomationProperties.SetName(good, "Done: " + s.Title);
            good.Click += (_, _) => { PostInstall.Mark(s.Key, true, false); Show(); };
            panel.Children.Add(good);
        }

        var menu = new MenuFlyout();
        void item(string text, Action act)
        {
            var m = new MenuFlyoutItem { Text = text };
            m.Click += (_, _) => act();
            menu.Items.Add(m);
        }
        foreach (var b in s.Buttons.Skip(1)) item(b.Text, async () => await RunAsync(s, b));
        if (menu.Items.Count > 0 && !s.Fine) menu.Items.Add(new MenuFlyoutSeparator());
        if (!s.Fine)
        {
            if (done || skipped) item("Not done yet", () => { PostInstall.Mark(s.Key, false, false); Show(); });
            if (!done && !s.Manual) item("Mark as done", () => { PostInstall.Mark(s.Key, true, false); Show(); });
            if (!done && !skipped) item("Skip this step", () => { PostInstall.Mark(s.Key, false, true); Show(); });
        }
        if (menu.Items.Count > 0)
        {
            var more = new Button { Content = new FontIcon { Glyph = "\uE712", FontSize = 14 }, Padding = new Thickness(9, 8, 9, 8), Style = Ui.Style("SubtleButton"), Flyout = menu, IsEnabled = _running == null };
            ToolTipService.SetToolTip(more, "More");
            AutomationProperties.SetName(more, "More for " + s.Title);
            panel.Children.Add(more);
        }
        if (panel.Children.Count > 0) card.Content = panel;
        return card;
    }

    private void OnLog(LogEntry e)
    {
        if (_runningCard != null && e.Level == LogLevel.Output && e.Message.Trim().Length > 0) _runningCard.Description = e.Message.Trim();
    }

    private async Task RunAsync(PostStep s, StepButton b)
    {
        if (_running != null) return;
        if (b.Action == StepAction.Open)
        {
            if (b.Target.StartsWith("page:")) { App.Window?.NavigateTo(b.Target[5..]); return; }
            if (b.Target.StartsWith("https:"))
            {
                if (_pc is { Browser: false })
                {
                    App.Window?.ShowNotice("There is no browser yet", "Install one first: Install apps on this page has Firefox, Brave and Chrome. Then come back to Post Install.", InfoBarSeverity.Informational);
                    App.Window?.NavigateTo("cat:16-Apps");
                    return;
                }
                UserLaunch.Open(b.Target);
                return;
            }
            ScriptRunner.OpenUrl(b.Target);
            return;
        }

        if (b.Action == StepAction.Card)
        {
            var t = PostInstall.Find(b.Target);
            if (t is { Kind: TweakKind.Toggle }) { await WorkAsync(s, () => TweakActions.SetToggleAsync(t, true)); return; }
            var a = t?.Actions.FirstOrDefault(x => b.Argument.Length == 0 || x.Label.Equals(b.Argument, StringComparison.OrdinalIgnoreCase));
            if (a == null) { LogService.Error($"Post Install: {b.Target} {b.Argument} is missing"); return; }
            await WorkAsync(s, () => TweakActions.RunActionAsync(a));
            return;
        }

        if (!ScriptRunner.CanApply)
        {
            App.Window?.ShowNotice("Read-only", "Changes need administrator rights. Use Restart as administrator at the top of the window.", InfoBarSeverity.Warning);
            return;
        }
        await WorkAsync(s, async () =>
        {
            var r = await ScriptRunner.ApplyScriptAsync(Pack.PathOf(b.Target), "", null, $"Post Install: {s.Title}");
            if (r.Simulated) return;
            var said = ScriptText.LastLine(r.Output, 400);
            App.Window?.ShowNotice(s.Title, said.Length > 0 ? said : r.Ok ? "Done." : "That did not work. The Log page has the details.", r.Ok ? InfoBarSeverity.Success : InfoBarSeverity.Warning);
        });
    }

    private async Task WorkAsync(PostStep s, Func<Task> work)
    {
        _running = s.Key;
        Show();
        try { await work(); }
        catch (Exception ex) { LogService.Error($"Post Install: {ex.Message}"); }
        finally { _running = null; }
        if (_visible) Show();
        await ReadAsync();
    }

    private async void Refresh_Click(object sender, RoutedEventArgs e) => await ReadAsync();

    private async void Restart_Click(object sender, RoutedEventArgs e)
    {
        if (!await TweakActions.ConfirmAsync("Restart now?", "Save your work in other programs first.", "Restart")) return;
        if (AppSettings.Current.SimulationMode) return;
        Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "shutdown.exe"), "/r /t 0") { UseShellExecute = false, CreateNoWindow = true });
    }
}
