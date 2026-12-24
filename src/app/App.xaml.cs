using System;
using System.Threading;
using System.Windows;

namespace ReimaginedOS.IsoBuilder
{
    public partial class App : Application
    {
        private static Mutex _single;

        protected override void OnStartup(StartupEventArgs e)
        {
            base.OnStartup(e);
            if (e.Args.Length > 0 && e.Args[0] == EngineHost.Switch)
            {
                ShutdownMode = ShutdownMode.OnExplicitShutdown;
                Shutdown(EngineHost.Run(e.Args));
                return;
            }

            _single = new Mutex(true, @"Local\ReimaginedOS.IsoBuilder", out var first);
            if (!first)
            {
                MessageBox.Show("ReimaginedOS ISO Builder is already open.", "ReimaginedOS ISO Builder");
                Shutdown();
                return;
            }

            DispatcherUnhandledException += (s, a) =>
            {
                a.Handled = true;
                MessageBox.Show(a.Exception.Message, "ReimaginedOS ISO Builder", MessageBoxButton.OK, MessageBoxImage.Error);
            };

            MainWindow = new MainWindow();
            MainWindow.Show();
        }
    }
}
