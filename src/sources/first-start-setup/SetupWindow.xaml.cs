using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Management;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Animation;
using Path = System.IO.Path;
using System.Windows.Shapes;
using System.Windows.Threading;
using Microsoft.Win32;

namespace ReimaginedOS.Setup
{
    public partial class SetupWindow : Window
    {
        private enum Step { Notice, Welcome, Performance, Personalize, Apps, Apply, Done }
        private static readonly string[] RailNames = { "Welcome", "Performance", "Personalize", "Apps", "Finish" };

        private Step _step = Step.Welcome;
        private bool _applying, _finished, _needsRestart, _closing;
        private int _failed;
        private Action _dialogOk;

        private sealed class Option
        {
            public string Title, Desc;
            public readonly CheckBox Switch = new CheckBox();
            public bool On => Switch.IsChecked == true;
        }
        private static Option Opt(string title, string desc, bool on)
        {
            var o = new Option { Title = title, Desc = desc };
            o.Switch.IsChecked = on;
            return o;
        }

        private readonly Option _restorePoint, _autoTune, _tuningPack, _msi, _nvidia, _zip, _gaming, _store, _openShell;
        private string _browser = "Brave";
        private string _desktop = "ros";
        private int _noticeLeft = 8;
        private readonly DispatcherTimer _noticeTimer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1) };

        private sealed class Pref
        {
            public string Script, Title, Desc;
            public bool? Current;
            public readonly CheckBox Switch = new CheckBox { IsEnabled = false };
        }
        private readonly List<Pref> _prefs = new List<Pref>();

        private sealed class Feature
        {
            public string Title, Desc; public string[] Services; public string MainService;
            public bool Current;
            public readonly CheckBox Switch = new CheckBox();
        }
        private readonly List<Feature> _features = new List<Feature>();

        private string _cpu = "", _gpu = "", _ram = "";
        private bool _hasNvidia, _isLaptop;

        public SetupWindow()
        {
            InitializeComponent();
            var x = Sys.IsExtreme;
            var custom = Sys.IsCustom;
            _restorePoint = Opt("Create a restore point first", "Saves the current state, so everything below can be undone from System Restore.", !x);
            _autoTune = Opt("Auto-tune for this hardware", "Reads your processor, graphics, memory and network adapter and applies the matching settings.", true);
            _tuningPack = Opt("Hardware tuning pack", "Processor power management, device power saving off, lower network latency.", true);
            _msi = Opt("MSI interrupts", "Message-signalled interrupts for the graphics card, network and storage. Lower latency on most PCs.", false);
            _nvidia = Opt("NVIDIA driver profile", "Imports the ReimaginedOS profile for desktops or laptops. Needs the NVIDIA driver.", true);
            _zip = Opt("7-Zip", "Opens and creates .zip, .7z, .rar and other archives.", true);
            _gaming = Opt("Gaming Essentials", "Visual C++ 2005-2022, DirectX, .NET 8 Desktop and .NET Framework 3.5: what games and launchers expect. Takes a few minutes.", true);
            _store = Opt("Microsoft Store", "ReimaginedOS ships without the Store. Installs it from Microsoft.", false);
            _openShell = Opt("Open-Shell", "A classic Start menu.", false);

            void P(string script, string title, string desc) => _prefs.Add(new Pref { Script = script, Title = title, Desc = desc });
            if (!x && !Sys.IsWindows10)
            {
                P(@"5-Taskbar\Centered-Taskbar\Centered-Taskbar.ps1", "Centered taskbar", "Taskbar icons in the middle. Off puts them on the left.");
                P(@"6-Explorer\Classic-Context-Menu\Classic-Context-Menu.ps1", "Classic right-click menu", "The full menu straight away, without \"Show more options\".");
            }
            P(@"6-Explorer\File-Extensions\File-Extensions.ps1", "Show file extensions", "Shows .exe, .jpg, .txt and so on after file names.");
            P(@"6-Explorer\Hidden-Files\Hidden-Files.ps1", "Show hidden files", "Shows hidden and protected system files.");
            if (!x) P(@"5-Taskbar\Seconds-In-Clock\Seconds-In-Clock.ps1", "Seconds in the clock", "Shows seconds in the taskbar clock.");
            P(@"7-Windows\Animations\Animations.ps1", "Animations", "Window and menu animations. Off feels faster.");
            P(@"7-Windows\Transparency\Transparency.ps1", "Transparency effects", "See-through surfaces. Off saves a little GPU time.");
            P(@"7-Windows\NumLock-On-Startup\NumLock-On-Startup.ps1", "Num Lock on at startup", "Turns Num Lock on when Windows starts.");

            if (x)
            {
                _features.Add(new Feature
                {
                    Title = "Printing", Desc = "Print spooler and printer services. Needed for printers and Print to PDF.", MainService = "Spooler",
                    Services = new[] { "Spooler", "PrintWorkflowUserSvc", "PrintNotify", "usbprint", "McpManagementService", "PrintScanBrokerService", "PrintDeviceConfigurationService" },
                });
                _features.Add(new Feature
                {
                    Title = "Bluetooth", Desc = "Bluetooth support for headsets, mice, controllers and phones.", MainService = "bthserv",
                    Services = new[] { "bthserv", "BTAGService", "BthAvctpSvc", "BluetoothUserService", "BthA2dp", "BthEnum", "BthHFEnum", "BthLEEnum", "BthMini", "BTHMODEM", "BTHPORT", "BTHUSB", "HidBth", "Microsoft_Bluetooth_AvrcpTransport", "RFCOMM", "BthPan" },
                });
                foreach (var f in _features)
                {
                    f.Current = ServiceOn(f.MainService);
                    var recommended = f.MainService == "bthserv" && BluetoothInUse();
                    f.Switch.IsChecked = recommended;
                    Log.Write($"feature {f.Title}: now {(f.Current ? "on" : "off")}, recommended {(recommended ? "on" : "off")}");
                }
            }

            var ver = System.Text.RegularExpressions.Regex.Replace(Sys.Version ?? "", @"\s*(Extreme|Balanced|Custom ISO)\b", "", System.Text.RegularExpressions.RegexOptions.IgnoreCase).Trim();
            EditionLine.Text = $"ReimaginedOS {ver}  ·  {(custom ? "Custom ISO" : x ? "Extreme edition" : "Balanced edition")}  ·  made by cr1mix";
            Closing += (_, e) => { if (!_closing) e.Cancel = true; };
            PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape && Overlay.Visibility == Visibility.Visible) { Overlay.Visibility = Visibility.Collapsed; e.Handled = true; } };
            _noticeTimer.Tick += (_, __) =>
            {
                if (_noticeLeft > 0) _noticeLeft--;
                if (_noticeLeft <= 0) _noticeTimer.Stop();
                if (_step == Step.Notice) UpdateChrome();
            };
            Loaded += (_, __) =>
            {
                Activate();
                if (x || custom) { Show(Step.Notice, animate: false); _noticeTimer.Start(); }
                else Show(Step.Welcome, animate: false);
            };
            _ = LoadAsync();
        }

        private async Task LoadAsync()
        {
            await Task.Run(() =>
            {
                try
                {
                    using (var s = new ManagementObjectSearcher("SELECT Name FROM Win32_Processor"))
                        _cpu = s.Get().Cast<ManagementObject>().Select(o => (o["Name"] as string ?? "").Trim()).FirstOrDefault() ?? "";
                    using (var s = new ManagementObjectSearcher("SELECT Name FROM Win32_VideoController"))
                    {
                        var gpus = s.Get().Cast<ManagementObject>().Select(o => o["Name"] as string ?? "").Where(n => n.Length > 0).ToList();
                        _hasNvidia = gpus.Any(g => g.IndexOf("NVIDIA", StringComparison.OrdinalIgnoreCase) >= 0);
                        _gpu = gpus.FirstOrDefault(g => g.IndexOf("NVIDIA", StringComparison.OrdinalIgnoreCase) >= 0 || g.IndexOf("Radeon", StringComparison.OrdinalIgnoreCase) >= 0)
                               ?? gpus.FirstOrDefault() ?? "";
                    }
                    using (var s = new ManagementObjectSearcher("SELECT TotalPhysicalMemory FROM Win32_ComputerSystem"))
                        foreach (ManagementObject o in s.Get()) _ram = $"{Math.Round(Convert.ToDouble(o["TotalPhysicalMemory"]) / (1L << 30))} GB memory";
                    using (var s = new ManagementObjectSearcher("SELECT ChassisTypes FROM Win32_SystemEnclosure"))
                        foreach (ManagementObject o in s.Get())
                            if (o["ChassisTypes"] is ushort[] t && t.Any(c => new ushort[] { 8, 9, 10, 11, 12, 14, 18, 21, 30, 31, 32 }.Contains(c))) _isLaptop = true;
                }
                catch (Exception ex) { Log.Write("hardware: " + ex.Message); }
            });
            Log.Write($"hardware: {_cpu} | {_gpu} | {_ram} | laptop={_isLaptop}");
            if (_step == Step.Welcome || _step == Step.Performance) Show(_step, animate: false);

            var sb = new StringBuilder();
            for (var i = 0; i < _prefs.Count; i++)
            {
                var p = Path.Combine(Sys.ScriptsDir, _prefs[i].Script).Replace("'", "''");
                sb.Append($"try {{ $o = (& '{p}' -Mode Status 2>$null | Out-String) }} catch {{ $o = '' }}; '@@{i}@@' + ($o -replace '\\r?\\n',' ')\n");
            }
            var enc = Convert.ToBase64String(Encoding.Unicode.GetBytes(sb.ToString()));
            var r = await Sys.RunAsync(Sys.PowerShell, "-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand " + enc, null, 60000);
            foreach (Match m in Regex.Matches(r.Output, @"@@(\d+)@@(.*)"))
            {
                var p = _prefs[int.Parse(m.Groups[1].Value)];
                var states = Regex.Matches(m.Groups[2].Value, @"\b(on|off)\b", RegexOptions.IgnoreCase);
                if (states.Count == 0) continue;
                p.Current = states[states.Count - 1].Value.Equals("on", StringComparison.OrdinalIgnoreCase);
                p.Switch.IsChecked = p.Current;
                p.Switch.IsEnabled = true;
            }
            Log.Write("preferences: " + string.Join(", ", _prefs.Select(p => $"{p.Title}={(p.Current == null ? "?" : p.Current.Value ? "on" : "off")}")));
        }

        private static bool BluetoothInUse()
        {
            try
            {
                using (var k = Registry.LocalMachine.OpenSubKey(@"SYSTEM\CurrentControlSet\Services\BTHPORT\Parameters\Devices"))
                    if (k != null && k.SubKeyCount > 0) return true;
                using (var s = new System.Management.ManagementObjectSearcher(
                    "SELECT PNPDeviceID FROM Win32_PnPEntity WHERE PNPDeviceID LIKE '%00001124-0000-1000-8000-00805F9B34FB%' OR PNPDeviceID LIKE '%00001812-0000-1000-8000-00805F9B34FB%'"))
                    return s.Get().Count > 0;
            }
            catch { return true; }
        }

        private static bool ServiceOn(string name)
        {
            try
            {
                using (var k = Registry.LocalMachine.OpenSubKey($@"SYSTEM\CurrentControlSet\Services\{name}"))
                    return k != null && Convert.ToInt32(k.GetValue("Start") ?? 4) != 4;
            }
            catch { return false; }
        }

        private void Next_Click(object sender, RoutedEventArgs e)
        {
            switch (_step)
            {
                case Step.Notice: if (_noticeLeft <= 0) { Log.Write("notice: accepted"); Show(Step.Welcome); } break;
                case Step.Welcome: Show(Step.Performance); break;
                case Step.Performance: Show(Step.Personalize); break;
                case Step.Personalize: Show(Step.Apps); break;
                case Step.Apps: Show(Step.Apply); _ = ApplyAsync(); break;
                case Step.Apply: if (_finished) Show(Step.Done); break;
                case Step.Done: Finish(restart: _needsRestart); break;
            }
        }

        private void Back_Click(object sender, RoutedEventArgs e)
        {
            if (_step > Step.Welcome && _step < Step.Apply) Show(_step - 1);
        }

        private void Skip_Click(object sender, RoutedEventArgs e)
        {
            Ask("Skip setup?", "Nothing will be changed. Everything here is also in the ReimaginedOS ToolBox, any time.", "Skip setup",
                () => Finish(restart: false, skipped: true));
        }

        private void Ask(string title, string text, string ok, Action onOk)
        {
            DialogTitle.Text = title; DialogText.Text = text; DialogOk.Content = ok; _dialogOk = onOk;
            Overlay.Visibility = Visibility.Visible;
            DialogCancel.Focus();
        }
        private void DialogCancel_Click(object sender, RoutedEventArgs e) => Overlay.Visibility = Visibility.Collapsed;
        private void DialogOk_Click(object sender, RoutedEventArgs e) { Overlay.Visibility = Visibility.Collapsed; _dialogOk?.Invoke(); }

        private void Show(Step s, bool animate = true)
        {
            _step = s;
            UIElement view;
            switch (s)
            {
                case Step.Notice: view = NoticeView(); break;
                case Step.Welcome: view = WelcomeView(); break;
                case Step.Performance: view = PerformanceView(); break;
                case Step.Personalize: view = PersonalizeView(); break;
                case Step.Apps: view = AppsView(); break;
                case Step.Apply: view = ApplyView(); break;
                default: view = DoneView(); break;
            }
            Host.Content = view;
            Scroller.ScrollToTop();
            if (animate && view is FrameworkElement fe)
            {
                fe.Opacity = 0;
                var t = new TranslateTransform(0, 10);
                fe.RenderTransform = t;
                var ease = new CubicEase { EasingMode = EasingMode.EaseOut };
                fe.BeginAnimation(OpacityProperty, new DoubleAnimation(1, TimeSpan.FromMilliseconds(180)));
                t.BeginAnimation(TranslateTransform.YProperty, new DoubleAnimation(0, TimeSpan.FromMilliseconds(220)) { EasingFunction = ease });
            }
            UpdateChrome();
        }

        private void UpdateChrome()
        {
            var rail = _step == Step.Notice ? -1 : Math.Min((int)_step - 1, 4);
            StepList.Children.Clear();
            for (var i = 0; i < RailNames.Length; i++)
            {
                var current = i == rail;
                var done = (rail >= 0 && i < rail) || _step == Step.Done;
                var row = new Grid { Margin = new Thickness(0, 0, 0, 14) };
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(3) });
                row.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(16) });
                row.ColumnDefinitions.Add(new ColumnDefinition());
                row.Children.Add(new Border { Background = current ? (Brush)FindResource("Accent") : Brushes.Transparent, CornerRadius = new CornerRadius(1.5), Height = 18 });
                var label = new TextBlock
                {
                    Text = RailNames[i], FontSize = 14, VerticalAlignment = VerticalAlignment.Center,
                    FontWeight = current ? FontWeights.SemiBold : FontWeights.Normal,
                    Foreground = (Brush)FindResource(current ? "Text" : done ? "TextDim" : "TextFaint"),
                };
                Grid.SetColumn(label, 2);
                row.Children.Add(label);
                if (done && !current)
                {
                    var check = new TextBlock { Text = "\uE73E", FontFamily = (FontFamily)FindResource("Icons"), FontSize = 11, Foreground = (Brush)FindResource("TextFaint"), VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 1, 0, 0) };
                    var sp = new StackPanel { Orientation = Orientation.Horizontal };
                    Grid.SetColumn(sp, 2);
                    row.Children.Remove(label);
                    sp.Children.Add(label); sp.Children.Add(check);
                    row.Children.Add(sp);
                }
                StepList.Children.Add(row);
            }

            SkipButton.Visibility = _step > Step.Notice && _step < Step.Apply ? Visibility.Visible : Visibility.Hidden;
            BackButton.Visibility = _step > Step.Welcome && _step < Step.Apply ? Visibility.Visible : Visibility.Collapsed;
            switch (_step)
            {
                case Step.Notice: NextButton.Content = _noticeLeft > 0 ? (Sys.IsCustom ? "I understand" : "I know what I'm doing") + $" ({_noticeLeft})" : Sys.IsCustom ? "I understand" : "I know what I'm doing"; break;
                case Step.Welcome: NextButton.Content = "Get started"; break;
                case Step.Apps: NextButton.Content = "Set up my PC"; break;
                case Step.Apply: NextButton.Content = _finished ? "Continue" : "Setting up…"; break;
                case Step.Done: NextButton.Content = _needsRestart ? "Restart now" : "Go to the desktop"; break;
                default: NextButton.Content = "Continue"; break;
            }
            NextButton.IsEnabled = (_step != Step.Apply || _finished) && (_step != Step.Notice || _noticeLeft <= 0);
            NextButton.Focus();
        }

        private StackPanel Page(string kicker, string title, string lead)
        {
            var p = new StackPanel { Margin = new Thickness(0, 56, 0, 56) };
            if (kicker != null) p.Children.Add(new TextBlock { Text = kicker, Style = (Style)FindResource("Kicker"), Margin = new Thickness(0, 0, 0, 10) });
            p.Children.Add(new TextBlock { Text = title, Style = (Style)FindResource("H1") });
            if (lead != null) p.Children.Add(new TextBlock { Text = lead, Style = (Style)FindResource("Lead"), Margin = new Thickness(0, 12, 0, 0), MaxWidth = 560, HorizontalAlignment = HorizontalAlignment.Left });
            return p;
        }

        private TextBlock Section(string text) => new TextBlock { Text = text, Style = (Style)FindResource("Kicker"), Margin = new Thickness(2, 28, 0, 10) };

        private Border Row(string title, string desc, CheckBox sw)
        {
            sw.Style = (Style)FindResource("Switch");
            var g = new Grid();
            g.ColumnDefinitions.Add(new ColumnDefinition());
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
            var text = new StackPanel { Margin = new Thickness(0, 0, 24, 0), VerticalAlignment = VerticalAlignment.Center };
            text.Children.Add(new TextBlock { Text = title, FontSize = 14, FontWeight = FontWeights.SemiBold, Foreground = (Brush)FindResource("Text"), TextWrapping = TextWrapping.Wrap });
            if (!string.IsNullOrEmpty(desc))
                text.Children.Add(new TextBlock { Text = desc, FontSize = 13, Foreground = (Brush)FindResource("TextDim"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 3, 0, 0), LineHeight = 19 });
            g.Children.Add(text);
            if (sw.Parent is Panel old) old.Children.Remove(sw);
            Grid.SetColumn(sw, 1);
            g.Children.Add(sw);
            var b = new Border { Style = (Style)FindResource("ClickCard"), Child = g, Margin = new Thickness(0, 0, 0, 8) };
            b.MouseLeftButtonUp += (_, e) => { if (sw.IsEnabled && !sw.IsMouseOver) sw.IsChecked = sw.IsChecked != true; };
            return b;
        }

        private UIElement Row(Option o) => Row(o.Title, o.Desc, o.Switch);

        private UIElement CustomNoticeView()
        {
            var p = Page("REIMAGINEDOS CUSTOM ISO  ·  READ THIS FIRST", "This is a custom ISO",
                "Somebody picked the options for this ISO in the ReimaginedOS ISO Builder. It is not an official ReimaginedOS edition.");
            p.Children.Add(Section("BEFORE YOU GO ON"));
            var lines = new List<string>
            {
                "There is no support for it, on Discord or anywhere else.",
                "I'm not responsible for bugs, lost files or anything else that goes wrong. You use it at your own risk.",
                "If you didn't build it yourself, ask the person who did what they changed.",
            };
            if (Sys.IsExtreme) lines.Add("It starts from Extreme: no Windows Update, no Defender, no recovery partition.");
            foreach (var s in lines) p.Children.Add(Bullet(s));
            p.Children.Add(new TextBlock
            {
                Text = "For an edition I test and support, build Balanced, Extreme or Baremetal with the official ReimaginedOS ISO Builder.",
                FontSize = 15, FontWeight = FontWeights.SemiBold, Foreground = (Brush)FindResource("Accent"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 22, 0, 0), LineHeight = 22,
            });
            return p;
        }

        private UIElement Bullet(string s)
        {
            var g = new Grid { Margin = new Thickness(0, 0, 0, 10) };
            g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
            g.ColumnDefinitions.Add(new ColumnDefinition());
            g.Children.Add(new Border { Width = 6, Height = 6, Background = (Brush)FindResource("Accent"), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(2, 8, 0, 0) });
            var tb = new TextBlock { Text = s, FontSize = 14, Foreground = (Brush)FindResource("TextDim"), TextWrapping = TextWrapping.Wrap, LineHeight = 20 };
            Grid.SetColumn(tb, 1); g.Children.Add(tb);
            return g;
        }

        private UIElement NoticeView()
        {
            if (Sys.IsCustom) return CustomNoticeView();
            var p = Page("REIMAGINEDOS EXTREME  ·  READ THIS FIRST", "This ISO is not for beginners",
                "ReimaginedOS Extreme is heavily stripped-down Windows: no Windows Update, no Defender, no recovery partition. You should know how to use Windows properly and how to fix your own shit.");
            p.Children.Add(Section("YOU SHOULD BE ABLE TO DO ALL OF THIS ON YOUR OWN"));
            foreach (var s in new[]
            {
                "Install your drivers by hand: graphics, Wi-Fi, chipset, audio.",
                "Live without Windows Update and Defender: keep drivers and apps updated yourself and watch what you run.",
                "Turn a service or a Windows feature back on when something you need does not work.",
                "Install apps and runtimes yourself: Visual C++, .NET, DirectX.",
                "Repair or reinstall Windows from the USB stick: there is no recovery partition on the disk.",
                "Find your way in Device Manager, Services, Event Viewer, Command Prompt and PowerShell.",
            })
            {
                var g = new Grid { Margin = new Thickness(0, 0, 0, 10) };
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(22) });
                g.ColumnDefinitions.Add(new ColumnDefinition());
                g.Children.Add(new Border { Width = 6, Height = 6, Background = (Brush)FindResource("Accent"), HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(2, 8, 0, 0) });
                var tb = new TextBlock { Text = s, FontSize = 14, Foreground = (Brush)FindResource("TextDim"), TextWrapping = TextWrapping.Wrap, LineHeight = 20 };
                Grid.SetColumn(tb, 1); g.Children.Add(tb);
                p.Children.Add(g);
            }
            p.Children.Add(new TextBlock
            {
                Text = "If you don't know what you are doing, don't use this ISO: use ReimaginedOS Balanced. Don't go crying on the ReimaginedOS Discord or anywhere else. Get your ass out of here.",
                FontSize = 15, FontWeight = FontWeights.SemiBold, Foreground = (Brush)FindResource("Accent"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 22, 0, 0), LineHeight = 22,
            });
            return p;
        }

        private UIElement WelcomeView()
        {
            var p = Page(null, "Welcome to ReimaginedOS",
                Sys.IsCustom ? "A few choices and this PC is ready."
                    : Sys.IsExtreme
                    ? "The Extreme edition: light, fast and stripped way down, still yours to shape. A few choices and this PC is ready."
                    : "A faster, quieter Windows. A few choices and this PC is ready.");
            var list = new StackPanel { Margin = new Thickness(0, 32, 0, 0) };
            void Item(string glyph, string title, string desc)
            {
                var g = new Grid { Margin = new Thickness(0, 0, 0, 18) };
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(40) });
                g.ColumnDefinitions.Add(new ColumnDefinition());
                g.Children.Add(new TextBlock { Text = glyph, FontFamily = (FontFamily)FindResource("Icons"), FontSize = 18, Foreground = (Brush)FindResource("Accent"), Margin = new Thickness(0, 2, 0, 0) });
                var t = new StackPanel();
                t.Children.Add(new TextBlock { Text = title, FontSize = 15, FontWeight = FontWeights.SemiBold });
                t.Children.Add(new TextBlock { Text = desc, FontSize = 13, Foreground = (Brush)FindResource("TextDim"), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 2, 0, 0) });
                Grid.SetColumn(t, 1); g.Children.Add(t);
                list.Children.Add(g);
            }
            Item("\uE945", "Tuned for this PC", "Power, latency and driver settings that match your hardware.");
            Item("\uE771", "Your preferences", "How Windows looks and behaves, decided once.");
            Item("\uE896", "Your apps", "A browser, 7-Zip and the runtimes games need, installed for you.");
            p.Children.Add(list);
            var hw = string.Join("   ·   ", new[] { _cpu, _gpu, _ram }.Where(s => s.Length > 0));
            p.Children.Add(new TextBlock { Text = hw.Length > 0 ? hw : " ", Style = (Style)FindResource("Caption"), Margin = new Thickness(0, 18, 0, 0) });
            return p;
        }

        private UIElement PerformanceView()
        {
            var p = Page("PERFORMANCE", "Tune for this PC", "Recommended settings are on. Each one can be undone later in the ToolBox.");
            p.Children.Add(Section("HARDWARE"));
            p.Children.Add(Row(_autoTune));
            p.Children.Add(Row(_tuningPack));
            p.Children.Add(Row(_msi));
            if (_hasNvidia) p.Children.Add(Row(_nvidia));
            p.Children.Add(Section("SAFETY"));
            p.Children.Add(Row(_restorePoint));
            return p;
        }

        private UIElement PersonalizeView()
        {
            var p = Page("PERSONALIZE", "Make it yours", "These start the way ReimaginedOS ships them.");
            if (Sys.IsExtreme)
            {
                p.Children.Add(Section("DESKTOP"));
                var dg = new UniformGrid { Columns = 2, Margin = new Thickness(-4, 0, -4, 0) };
                foreach (var (id, name, note) in new[]
                {
                    ("ros", "ReimaginedOS shell", "A light floating taskbar with its own Start menu, search and file manager."),
                    ("windows", "Windows taskbar", "Explorer's own taskbar with a classic Start menu (Open-Shell, included)."),
                })
                {
                    var c = new StackPanel();
                    c.Children.Add(new TextBlock { Text = name, FontSize = 14, FontWeight = FontWeights.SemiBold });
                    c.Children.Add(new TextBlock { Text = note, FontSize = 12, Foreground = (Brush)FindResource("TextDim"), Margin = new Thickness(0, 2, 0, 0), TextWrapping = TextWrapping.Wrap });
                    var rb = new RadioButton { Content = c, GroupName = "desktop", Style = (Style)FindResource("Tile"), Margin = new Thickness(4), IsChecked = _desktop == id };
                    rb.Checked += (_, __) => _desktop = id;
                    dg.Children.Add(rb);
                }
                p.Children.Add(dg);
                p.Children.Add(new TextBlock { Text = "Each account can switch later in the ToolBox (Taskbar, ReimaginedOS shell).", Style = (Style)FindResource("Caption"), Margin = new Thickness(2, 8, 0, 0) });
            }
            p.Children.Add(Section(Sys.IsExtreme ? "FILES AND WINDOWS" : "TASKBAR, FILES AND WINDOWS"));
            foreach (var pr in _prefs) p.Children.Add(Row(pr.Title, pr.Desc, pr.Switch));
            if (_features.Count > 0)
            {
                p.Children.Add(Section("OPTIONAL FEATURES"));
                p.Children.Add(new TextBlock { Text = "Off to keep Extreme light. Turn on what this PC needs; the ToolBox can change it later.", Style = (Style)FindResource("Caption"), Margin = new Thickness(2, -2, 0, 10) });
                foreach (var f in _features) p.Children.Add(Row(f.Title, f.Desc, f.Switch));
            }
            return p;
        }

        private UIElement AppsView()
        {
            var p = Page("APPS", "Install your apps", "Downloaded from their official sources after you continue.");
            p.Children.Add(Section("WEB BROWSER"));
            var grid = new UniformGrid { Columns = 4, Margin = new Thickness(-4, 0, -4, 0) };
            foreach (var (name, note) in new[] { ("Brave", "Blocks ads"), ("Firefox", "Open source"), ("Chrome", "Google"), ("None", "I'll pick later") })
            {
                var c = new StackPanel();
                c.Children.Add(new TextBlock { Text = name, FontSize = 14, FontWeight = FontWeights.SemiBold });
                c.Children.Add(new TextBlock { Text = note, FontSize = 12, Foreground = (Brush)FindResource("TextDim"), Margin = new Thickness(0, 2, 0, 0) });
                var rb = new RadioButton { Content = c, GroupName = "browser", Style = (Style)FindResource("Tile"), Margin = new Thickness(4), IsChecked = _browser == name };
                rb.Checked += (_, __) => _browser = name;
                grid.Children.Add(rb);
            }
            p.Children.Add(grid);
            p.Children.Add(Section("ESSENTIALS"));
            p.Children.Add(Row(_zip));
            p.Children.Add(Row(_gaming));
            if (!Sys.IsExtreme)
            {
                if (!Sys.HasCustomOption("keep-store")) p.Children.Add(Row(_store));
                p.Children.Add(Row(_openShell));
            }
            return p;
        }

        private sealed class Job
        {
            public string Title; public bool Restart, NeedsInternet;
            public Func<Task<bool>> Run;
            public readonly TextBlock Status = new TextBlock { FontSize = 13, VerticalAlignment = VerticalAlignment.Center, Text = "Waiting" };
            public readonly Grid Icon = new Grid { Width = 18, Height = 18, VerticalAlignment = VerticalAlignment.Center };
        }
        private readonly List<Job> _jobs = new List<Job>();
        private readonly ProgressBar _bar = new ProgressBar { Minimum = 0, Maximum = 1, Value = 0 };

        private UIElement ApplyView()
        {
            if (_jobs.Count == 0) BuildJobs();
            var p = Page("SETTING UP", _finished ? "Done" : "Setting up your PC", "Keep the PC on. Downloads can take a while on a slow connection.");
            _bar.Style = (Style)FindResource("Thin");
            _bar.Maximum = Math.Max(1, _jobs.Count);
            _bar.Margin = new Thickness(0, 28, 0, 20);
            if (_bar.Parent is Panel old) old.Children.Remove(_bar);
            p.Children.Add(_bar);
            foreach (var j in _jobs)
            {
                var g = new Grid { Margin = new Thickness(0, 0, 0, 2) };
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(34) });
                g.ColumnDefinitions.Add(new ColumnDefinition());
                g.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
                if (j.Icon.Parent is Panel oi) oi.Children.Remove(j.Icon);
                if (j.Status.Parent is Panel os) os.Children.Remove(j.Status);
                g.Children.Add(j.Icon);
                var t = new TextBlock { Text = j.Title, FontSize = 14, VerticalAlignment = VerticalAlignment.Center, TextWrapping = TextWrapping.Wrap };
                Grid.SetColumn(t, 1); g.Children.Add(t);
                Grid.SetColumn(j.Status, 2); g.Children.Add(j.Status);
                if (j.Status.Text == "Waiting") j.Status.Foreground = (Brush)FindResource("TextFaint");
                p.Children.Add(new Border { Child = g, Padding = new Thickness(0, 10, 0, 10), BorderBrush = (Brush)FindResource("Stroke"), BorderThickness = new Thickness(0, 0, 0, 1) });
            }
            if (_jobs.Count == 0) p.Children.Add(new TextBlock { Text = "Nothing to change.", Style = (Style)FindResource("Lead") });
            return p;
        }

        private string S(string rel) => Path.Combine(Sys.ScriptsDir, rel);

        private void BuildJobs()
        {
            _jobs.Clear();
            void Cmd(bool on, string title, string rel, bool restart = false, bool net = false)
            {
                if (!on) return;
                var f = S(rel);
                if (!File.Exists(f)) { Log.Write($"missing script for {title}: {f}"); return; }
                _jobs.Add(new Job { Title = title, Restart = restart, NeedsInternet = net, Run = () => RunLogged(title, Sys.RunCmdAsync(f)) });
            }
            Cmd(_restorePoint.On, "Restore point", @"10-System\Restore-Point\Create-Run.cmd");
            Cmd(_autoTune.On, "Hardware auto-tune", @"1-CPU\Hardware-Auto-Tune\Start-Run.cmd", restart: true);
            Cmd(_tuningPack.On, "Hardware tuning pack", @"1-CPU\Hardware-Tuning-Pack\Apply-Run.cmd", restart: true);
            Cmd(_msi.On, "MSI interrupts", @"1-CPU\MSI-Mode\Enable-Run.cmd", restart: true);
            Cmd(_hasNvidia && _nvidia.On, "NVIDIA driver profile", _isLaptop ? @"2-GPU\Nvidia-Profile\Laptop-Run.cmd" : @"2-GPU\Nvidia-Profile\Desktop-Run.cmd");
            foreach (var pr in _prefs)
            {
                if (pr.Current == null || pr.Switch.IsChecked == pr.Current) continue;
                var on = pr.Switch.IsChecked == true;
                var f = S(pr.Script);
                var title = $"{pr.Title}: {(on ? "on" : "off")}";
                _jobs.Add(new Job { Title = title, Run = () => RunLogged(title, Sys.RunScriptAsync(f, "-Mode " + (on ? "On" : "Off"))) });
            }
            foreach (var ft in _features)
            {
                if (ft.Switch.IsChecked == ft.Current) continue;
                var on = ft.Switch.IsChecked == true;
                var title = $"{ft.Title}: {(on ? "on" : "off")}";
                _jobs.Add(new Job { Title = title, Restart = true, Run = () => RunLogged(title, SetServicesAsync(ft, on)) });
            }
            if (Sys.IsExtreme && _desktop == "windows")
            {
                var f = S(@"5-Taskbar\ReimaginedOS-Shell\ReimaginedOS-Shell.ps1");
                const string title = "Windows taskbar and classic Start menu";
                if (!File.Exists(f)) Log.Write("missing script for the desktop choice: " + f);
                else _jobs.Add(new Job { Title = title, Run = async () =>
                {
                    var ok = await RunLogged(title, Sys.RunScriptAsync(f, "-Mode Off"));
                    if (ok) Sys.SetPcShell("explorer.exe");
                    return ok;
                } });
            }
            if (Sys.IsWindows10)
                _jobs.Add(new Job { Title = "App Installer (winget, 300 MB)", NeedsInternet = true, Run = () => RunLogged("winget", Sys.RunScriptAsync(S(@"16-Apps\Install-Apps\Install-App.ps1"), "-App Winget")) });
            if (_browser != "None") Cmd(true, _browser, $@"16-Apps\Install-Apps\{_browser}-Run.cmd", net: true);
            Cmd(_zip.On, "7-Zip", @"16-Apps\Install-Apps\7-Zip-Run.cmd", net: true);
            Cmd(_gaming.On, "Gaming Essentials", @"16-Apps\Runtimes\Gaming-Essentials-Run.cmd", net: true);
            if (!Sys.IsExtreme)
            {
                Cmd(_store.On, "Microsoft Store", @"16-Apps\Microsoft-Store\Install-Run.cmd", net: true);
                Cmd(_openShell.On, "Open-Shell", @"16-Apps\Install-Apps\OpenShell-Run.cmd", net: true);
            }
            if (Sys.IsWindows10)
                _jobs.Add(new Job { Title = "Windows apps", Run = () => RunLogged("Windows apps", Sys.RunAsync(Sys.PowerShell, Sys.RegisterAppsArgs, null, 300000)) });
            Log.Write("jobs: " + string.Join(", ", _jobs.Select(j => j.Title)));
        }

        private static async Task<bool> RunLogged(string title, Task<(int Code, string Output)> run)
        {
            Log.Write($"{title}: started");
            var r = await run;
            var tail = string.Join(" | ", (r.Output ?? "").Split('\n').Select(l => l.Trim()).Where(l => l.Length > 0).Reverse().Take(6).Reverse());
            Log.Write($"{title}: exit {r.Code}  {tail}");
            return r.Code == 0 || r.Code == 3010;
        }

        private static Task<(int Code, string Output)> SetServicesAsync(Feature f, bool on)
        {
            var sb = new StringBuilder();
            foreach (var s in f.Services)
            {
                var start = on ? (s == "Spooler" ? "auto" : "demand") : "disabled";
                var val = on ? (s == "Spooler" ? 2 : 3) : 4;
                sb.Append($"if (Test-Path 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\{s}') {{ Set-ItemProperty 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\{s}' Start {val} -Type DWord; sc.exe config {s} start= {start} | Out-Null }}\n");
            }
            if (on && f.MainService == "Spooler") sb.Append("Start-Service Spooler -ErrorAction SilentlyContinue\n");
            if (!on) sb.Append("Stop-Service -Force -NoWait -ErrorAction SilentlyContinue -Name " + string.Join(",", f.Services.Select(s => "'" + s + "'")) + "\n");
            if (f.MainService == "bthserv") sb.Append($"$k='HKLM:\\SOFTWARE\\Microsoft\\PolicyManager\\default\\Connectivity\\AllowBluetooth'; if (-not (Test-Path $k)) {{ New-Item $k -Force | Out-Null }}; Set-ItemProperty $k value {(on ? 2 : 0)} -Type DWord\n");
            var want = on ? (f.MainService == "Spooler" ? 2 : 3) : 4;
            sb.Append($"$v = (Get-ItemProperty 'HKLM:\\SYSTEM\\CurrentControlSet\\Services\\{f.MainService}' -Name Start -ErrorAction SilentlyContinue).Start\n");
            sb.Append($"if ($v -eq {want}) {{ exit 0 }} else {{ Write-Output \"{f.MainService} Start is $v, expected {want}\"; exit 1 }}\n");
            var enc = Convert.ToBase64String(Encoding.Unicode.GetBytes("$ErrorActionPreference='SilentlyContinue'\n" + sb));
            return Sys.RunAsync(Sys.PowerShell, "-NoProfile -NonInteractive -EncodedCommand " + enc, null, 120000);
        }

        private void SetState(Job j, string state)
        {
            j.Icon.Children.Clear();
            switch (state)
            {
                case "run":
                    j.Icon.Children.Add(Spinner());
                    j.Status.Text = "Working"; j.Status.Foreground = (Brush)FindResource("TextDim"); break;
                case "ok":
                    j.Icon.Children.Add(Glyph("\uE73E", "Ok"));
                    j.Status.Text = "Done"; j.Status.Foreground = (Brush)FindResource("TextDim"); break;
                case "fail":
                    j.Icon.Children.Add(Glyph("\uE711", "Accent"));
                    j.Status.Text = "Did not finish"; j.Status.Foreground = (Brush)FindResource("Accent"); break;
                case "offline":
                    j.Icon.Children.Add(Glyph("\uE711", "TextFaint"));
                    j.Status.Text = "Skipped: no internet"; j.Status.Foreground = (Brush)FindResource("TextFaint"); break;
                case "wait-net":
                    j.Icon.Children.Add(Spinner());
                    j.Status.Text = "Waiting for the internet"; j.Status.Foreground = (Brush)FindResource("TextDim"); break;
            }
        }

        private TextBlock Glyph(string g, string brush) =>
            new TextBlock { Text = g, FontFamily = (FontFamily)FindResource("Icons"), FontSize = 14, Foreground = (Brush)FindResource(brush), HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };

        private FrameworkElement Spinner()
        {
            var arc = new System.Windows.Shapes.Path
            {
                Data = Geometry.Parse("M 9,2 A 7,7 0 0 1 16,9"),
                Stroke = (Brush)FindResource("Accent"), StrokeThickness = 2, StrokeStartLineCap = PenLineCap.Round, StrokeEndLineCap = PenLineCap.Round,
                Width = 18, Height = 18, RenderTransformOrigin = new Point(0.5, 0.5),
            };
            var ring = new Ellipse { Width = 14, Height = 14, Stroke = (Brush)FindResource("Stroke"), StrokeThickness = 2 };
            var rot = new RotateTransform();
            arc.RenderTransform = rot;
            rot.BeginAnimation(RotateTransform.AngleProperty, new DoubleAnimation(0, 360, TimeSpan.FromSeconds(0.9)) { RepeatBehavior = RepeatBehavior.Forever });
            var g = new Grid();
            g.Children.Add(ring); g.Children.Add(arc);
            return g;
        }

        private async Task ApplyAsync()
        {
            _applying = true;
            UpdateChrome();
            Log.Write("applying " + _jobs.Count + " jobs");
            bool? online = null, winget = null;
            var i = 0;
            foreach (var j in _jobs)
            {
                if (j.NeedsInternet)
                {
                    if (online == null)
                    {
                        SetState(j, "wait-net");
                        online = await Sys.WaitForInternetAsync(TimeSpan.FromMinutes(3));
                        Log.Write("internet: " + online);
                    }
                    if (online == true && winget == null)
                    {
                        winget = await Sys.WaitForWingetAsync(TimeSpan.FromMinutes(3));
                        Log.Write("winget: " + winget);
                    }
                    if (online != true) { SetState(j, "offline"); _failed++; _bar.Value = ++i; continue; }
                }
                SetState(j, "run");
                bool ok;
                try { ok = await j.Run(); }
                catch (Exception ex) { ok = false; Log.Write($"{j.Title}: {ex.Message}"); }
                SetState(j, ok ? "ok" : "fail");
                if (!ok) _failed++;
                if (ok && j.Restart) _needsRestart = true;
                _bar.Value = ++i;
            }
            _applying = false;
            _finished = true;
            Log.Write($"applied: {_jobs.Count - _failed} ok, {_failed} not finished, restart={_needsRestart}");
            Show(Step.Done);
        }

        private UIElement DoneView()
        {
            var p = Page(null, "You're all set",
                _failed == 0
                    ? "Everything you picked is done."
                    : $"{_failed} of {_jobs.Count} steps did not finish. You can run them again from the ReimaginedOS ToolBox; the details are in C:\\ProgramData\\ReimaginedOS\\setup.log.");
            if (_needsRestart)
                p.Children.Add(new TextBlock { Text = "Some changes take effect after a restart.", Style = (Style)FindResource("Lead"), Margin = new Thickness(0, 8, 0, 0) });
            var other = new Button { Content = _needsRestart ? "Restart later" : "Restart now", Style = (Style)FindResource("SecondaryButton"), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 32, 0, 0) };
            other.Click += (_, __) => Finish(restart: !_needsRestart);
            p.Children.Add(other);
            return p;
        }

        private void Finish(bool restart, bool skipped = false)
        {
            if (_applying) return;
            Log.Write(skipped ? "skipped by the user" : $"finished (restart={restart})");
            if (skipped && Sys.IsWindows10) Sys.Fire(Sys.PowerShell, Sys.RegisterAppsArgs);
            Sys.MarkDone(skipped);
            if (restart) Sys.Fire("shutdown.exe", "/r /t 2");
            _closing = true;
            Hide();
            Sys.DeleteTask();
            Application.Current.Shutdown();
        }
    }
}
