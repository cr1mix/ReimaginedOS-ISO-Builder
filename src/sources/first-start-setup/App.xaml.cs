using System;
using System.Linq;
using System.Threading;
using System.Windows;

namespace ReimaginedOS.Setup
{
    public partial class App : Application
    {
        private static Mutex _single;

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);
            DispatcherUnhandledException += (_, x) => { Log.Write("unhandled: " + x.Exception); x.Handled = true; };
            var args = e.Args.Select(a => a.ToLowerInvariant()).ToArray();
            Log.Write($"start [{string.Join(" ", e.Args)}] user={Environment.UserName} elevated={Sys.IsElevated} edition={Sys.Edition}");

            if (args.Contains("--hold"))
            {
                if (Sys.IsSetupPhase)
                {
                    Log.Write("hold: OOBE / setup phase, starting Explorer");
                    Sys.StartExplorer();
                    Shutdown();
                    return;
                }
                if (Sys.SetupDone || HoldWindow.UserSkipped)
                {
                    Log.Write("hold: nothing to wait for, starting the shell");
                    Sys.StartShell();
                    Shutdown();
                    return;
                }
                var h = new HoldWindow();
                MainWindow = h;
                h.Show();
                return;
            }

            if (Sys.IsSetupPhase) { Log.Write("OOBE account or setup phase: not now"); Shutdown(); return; }
            if (Sys.SetupDone && !args.Contains("--again")) { Log.Write("setup already done"); Shutdown(); return; }
            if (!Sys.IsElevated)
            {
                Log.Write("not elevated: setup needs the logon task (or run it as administrator)");
                Shutdown();
                return;
            }
            _single = new Mutex(true, @"Local\ReimaginedOS.Setup.Window", out var first);
            if (!first) { Shutdown(); return; }
            var w = new SetupWindow();
            MainWindow = w;
            w.Show();
        }
    }
}
