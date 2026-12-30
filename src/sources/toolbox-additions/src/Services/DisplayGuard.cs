using System;
using System.Diagnostics;
using System.Runtime.InteropServices;
using Microsoft.UI.Xaml;

namespace ReimaginedOS.ToolBox.Services;

public static class DisplayGuard
{
    private static string _adapter = "";
    private static int _steady = -1;

    public static void Watch(MainWindow window)
    {
        _adapter = Adapter();
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(3) };
        timer.Tick += (_, _) =>
        {
            var now = Adapter();
            if (now.Length > 0 && now != _adapter) { _adapter = now; _steady = 0; return; }
            if (_steady < 0 || ScriptRunner.IsApplying || GameSession.State != GameSession.Phase.Idle || ++_steady < 2) return;
            timer.Stop();
            Restart(window);
        };
        timer.Start();
    }

    private static void Restart(MainWindow window)
    {
        try
        {
            LogService.Info("The graphics driver changed: the ToolBox starts again to draw its window with the new one");
            Elevation.ReleaseInstance();
            Process.Start(new ProcessStartInfo(Environment.ProcessPath!, "--page " + window.CurrentPage) { UseShellExecute = false });
            window.Close();
        }
        catch (Exception ex) { LogService.Warn("Restart after the driver: " + ex.Message); }
    }

    private static string Adapter()
    {
        for (int i = 0; i < 16; i++)
        {
            var d = new DisplayDevice { Size = Marshal.SizeOf<DisplayDevice>() };
            if (!EnumDisplayDevicesW(null, i, ref d, 0)) break;
            if ((d.Flags & 4) != 0) return d.Text + "|" + d.Key;
        }
        return "";
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct DisplayDevice
    {
        public int Size;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 32)] public string Name;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Text;
        public int Flags;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Id;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 128)] public string Key;
    }

    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern bool EnumDisplayDevicesW(string? device, int index, ref DisplayDevice d, int flags);
}
