using System;
using System.Diagnostics;
using System.Windows;
using System.Windows.Threading;
using Microsoft.Win32;

namespace ReimaginedOS.Setup
{
    public partial class HoldWindow : Window
    {
        private readonly DispatcherTimer _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(500) };
        private DateTime _start = DateTime.Now;
        private bool _sawSetup, _leaving;

        private const string UserKey = @"Software\ReimaginedOS";

        public static bool UserSkipped
        {
            get { try { using (var k = Registry.CurrentUser.OpenSubKey(UserKey)) return k?.GetValue("SetupSkipped") != null; } catch { return false; } }
        }

        public HoldWindow()
        {
            InitializeComponent();
            Closing += (_, e) => { if (!_leaving) e.Cancel = true; };
            _timer.Tick += (_, __) => Tick();
            _timer.Start();
        }

        private void Tick()
        {
            if (Sys.SetupDone) { Leave("setup done"); return; }
            var running = Sys.OtherInstanceRunning;
            if (running && !_sawSetup) { _sawSetup = true; Log.Write("hold: setup window is running"); }
            if (running) _lostAt = null;
            var lost = _sawSetup && !running;
            var never = !_sawSetup && DateTime.Now - _start > TimeSpan.FromSeconds(90);
            if (lost)
            {
                _lostAt = _lostAt ?? DateTime.Now;
                if (DateTime.Now - _lostAt.Value < TimeSpan.FromSeconds(4)) return;
            }
            if ((lost || never) && Fallback.Visibility != Visibility.Visible)
            {
                Log.Write(lost ? "hold: setup window ended without finishing" : "hold: setup window did not start");
                Status.Text = lost ? "Setup closed before it finished" : "Setup is taking too long to start";
                Fallback.Visibility = Visibility.Visible;
                _sawSetup = false;
                _lostAt = null;
            }
        }
        private DateTime? _lostAt;

        private void Leave(string why)
        {
            if (_leaving) return;
            _leaving = true;
            _timer.Stop();
            Log.Write("hold: " + why + ", starting " + Sys.RealShell);
            Sys.StartShell();
            Application.Current.Shutdown();
        }

        private void Desktop_Click(object sender, RoutedEventArgs e)
        {
            try { using (var k = Registry.CurrentUser.CreateSubKey(UserKey)) k.SetValue("SetupSkipped", DateTime.Now.ToString("yyyyMMddHHmmss")); } catch { }
            Leave("user went to the desktop");
        }

        private void Run_Click(object sender, RoutedEventArgs e)
        {
            try
            {
                Process.Start(new ProcessStartInfo(Sys.ExePath, "--again") { UseShellExecute = true, Verb = "runas" });
                Fallback.Visibility = Visibility.Collapsed;
                _start = DateTime.Now;
                Status.Text = "Starting setup";
            }
            catch (Exception ex) { Log.Write("hold: run setup: " + ex.Message); }
        }
    }
}
