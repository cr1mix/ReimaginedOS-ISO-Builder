using System;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Principal;
using System.Text;
using System.Threading.Tasks;
using Microsoft.Win32;

namespace ReimaginedOS.Setup
{
    internal static class Sys
    {
        public const string RosKey = @"SOFTWARE\ReimaginedOS";
        public const string TaskName = "ReimaginedOS-Setup";
        private const string WinlogonKey = @"SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon";

        public static string AppDir => AppDomain.CurrentDomain.BaseDirectory;
        public static string ExePath => Process.GetCurrentProcess().MainModule.FileName;
        public static string ScriptsDir => Path.Combine(AppDir, "Scripts");

        private static object Hklm(string key, string name)
        {
            try { using (var k = Registry.LocalMachine.OpenSubKey(key)) return k?.GetValue(name); } catch { return null; }
        }

        public static string Edition => Hklm(RosKey, "Edition") as string ?? "Balanced";
        public static bool IsCustom => Convert.ToInt32(Hklm(RosKey, "Custom") ?? 0) == 1;
        public static bool HasCustomOption(string id) => ("," + (Hklm(RosKey, "CustomOptions") as string ?? "") + ",").Contains("," + id + ",");
        public static bool IsExtreme => Edition.Equals("Extreme", StringComparison.OrdinalIgnoreCase);
        public static string Version => Hklm(RosKey, "Version") as string ?? "0.3";
        public static bool SetupDone => Hklm(RosKey, "SetupDone") != null;
        public static bool IsWindows10 => int.TryParse(Hklm(@"SOFTWARE\Microsoft\Windows NT\CurrentVersion", "CurrentBuildNumber") as string, out var build) && build < 22000;

        public static string RealShell
        {
            get
            {
                var s = Hklm(RosKey, "Shell") as string;
                return string.IsNullOrWhiteSpace(s) ? "explorer.exe" : s;
            }
        }

        public static bool IsSetupPhase
        {
            get
            {
                if (Environment.UserName.StartsWith("defaultuser", StringComparison.OrdinalIgnoreCase)) return true;
                return Convert.ToInt32(Hklm(@"SYSTEM\Setup", "OOBEInProgress") ?? 0) == 1
                    || Convert.ToInt32(Hklm(@"SYSTEM\Setup", "SystemSetupInProgress") ?? 0) == 1;
            }
        }

        public static bool IsElevated
        {
            get { using (var id = WindowsIdentity.GetCurrent()) return new WindowsPrincipal(id).IsInRole(WindowsBuiltInRole.Administrator); }
        }

        public static bool OtherInstanceRunning
        {
            get
            {
                var me = Process.GetCurrentProcess();
                return Process.GetProcessesByName(me.ProcessName).Any(p => p.Id != me.Id && p.SessionId == me.SessionId);
            }
        }

        public static void MarkDone(bool skipped)
        {
            try
            {
                using (var k = Registry.LocalMachine.CreateSubKey(RosKey))
                {
                    k.SetValue("SetupDone", DateTime.Now.ToString("yyyyMMddHHmmss"));
                    k.SetValue("WelcomeDone", DateTime.Now.ToString("yyyyMMddHHmmss"));
                    if (skipped) k.SetValue("SetupSkipped", 1, RegistryValueKind.DWord);
                }
            }
            catch (Exception ex) { Log.Write("MarkDone: " + ex.Message); }
            try { using (var k = Registry.LocalMachine.CreateSubKey(WinlogonKey)) k.SetValue("Shell", "explorer.exe"); }
            catch (Exception ex) { Log.Write("restore shell: " + ex.Message); }
            Log.Write($"setup marked done (skipped={skipped}), Winlogon shell = explorer.exe, user shell = {RealShell}");
        }

        public static void DeleteTask() => Fire("schtasks.exe", $"/Delete /TN {TaskName} /F");

        public static void ClearUserShell()
        {
            try
            {
                using (var k = Registry.CurrentUser.OpenSubKey(WinlogonKey, true))
                    if (k?.GetValue("Shell") != null) { k.DeleteValue("Shell", false); Log.Write("per-user first-logon shell removed"); }
            }
            catch (Exception ex) { Log.Write("clear user shell: " + ex.Message); }
        }

        public static void SetUserShell(string shell)
        {
            try
            {
                using (var k = Registry.CurrentUser.CreateSubKey(WinlogonKey))
                    if (!shell.Equals(k.GetValue("Shell") as string, StringComparison.OrdinalIgnoreCase)) { k.SetValue("Shell", shell); Log.Write("user shell = " + shell); }
            }
            catch (Exception ex) { Log.Write("set user shell: " + ex.Message); }
        }

        public static void SetPcShell(string shell)
        {
            try { using (var k = Registry.LocalMachine.CreateSubKey(RosKey)) k.SetValue("Shell", shell, RegistryValueKind.ExpandString); Log.Write("PC shell = " + shell); }
            catch (Exception ex) { Log.Write("set PC shell: " + ex.Message); }
        }

        private static void PrepareWindowsDesktop()
        {
            try
            {
                using (var k = Registry.CurrentUser.OpenSubKey(@"Software\OpenShell\StartMenu"))
                    if (k?.GetValue("ShowedStyle2") != null) return;
                var ps1 = Path.Combine(ScriptsDir, @"5-Taskbar\ReimaginedOS-Shell\ReimaginedOS-Shell.ps1");
                if (!File.Exists(ps1)) return;
                var r = RunScriptAsync(ps1, "-Mode Off");
                Log.Write(r.Wait(60000) ? $"Windows desktop set up for this account: exit {r.Result.Code}" : "Windows desktop setup timed out");
            }
            catch (Exception ex) { Log.Write("prepare Windows desktop: " + ex.Message); }
        }

        public static void StartExplorer()
        {
            ClearUserShell();
            try { Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe")) { UseShellExecute = false }); }
            catch (Exception ex) { Log.Write("explorer.exe failed: " + ex.Message); }
        }

        public static void StartShell()
        {
            var cmd = RealShell.Trim();
            if (SetupDone)
            {
                if (cmd.Equals("explorer.exe", StringComparison.OrdinalIgnoreCase))
                {
                    ClearUserShell();
                    if (IsExtreme) PrepareWindowsDesktop();
                }
                else SetUserShell(cmd);
            }
            string file = cmd, args = "";
            if (cmd.StartsWith("\""))
            {
                var end = cmd.IndexOf('"', 1);
                file = cmd.Substring(1, end - 1); args = cmd.Substring(end + 1).Trim();
            }
            else
            {
                var sp = cmd.IndexOf(' ');
                if (sp > 0 && !File.Exists(cmd)) { file = cmd.Substring(0, sp); args = cmd.Substring(sp + 1); }
            }
            try { Process.Start(new ProcessStartInfo(file, args) { UseShellExecute = false, WorkingDirectory = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile) }); }
            catch (Exception ex)
            {
                Log.Write($"shell {cmd} failed ({ex.Message}), starting explorer.exe");
                try { Process.Start(new ProcessStartInfo("explorer.exe") { UseShellExecute = false }); } catch { }
            }
        }

        public static void Fire(string file, string args)
        {
            try { Process.Start(new ProcessStartInfo(file, args) { CreateNoWindow = true, UseShellExecute = false, WindowStyle = ProcessWindowStyle.Hidden }); }
            catch (Exception ex) { Log.Write($"{file} {args}: {ex.Message}"); }
        }

        public static string PowerShell => Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe");
        public static string Cmd => Path.Combine(Environment.SystemDirectory, "cmd.exe");

        public static Task<(int Code, string Output)> RunAsync(string file, string args, string workDir = null, int timeoutMs = 30 * 60 * 1000)
        {
            return Task.Run(() =>
            {
                var sb = new StringBuilder();
                try
                {
                    var psi = new ProcessStartInfo(file, args)
                    {
                        CreateNoWindow = true, UseShellExecute = false, WindowStyle = ProcessWindowStyle.Hidden,
                        RedirectStandardOutput = true, RedirectStandardError = true,
                        StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8,
                        WorkingDirectory = workDir ?? AppDir,
                    };
                    using (var p = new Process { StartInfo = psi })
                    {
                        p.OutputDataReceived += (_, e) => { if (e.Data != null) lock (sb) sb.AppendLine(e.Data); };
                        p.ErrorDataReceived += (_, e) => { if (e.Data != null) lock (sb) sb.AppendLine(e.Data); };
                        p.Start(); p.BeginOutputReadLine(); p.BeginErrorReadLine();
                        if (!p.WaitForExit(timeoutMs)) { try { p.Kill(); } catch { } return (-1, sb + "\n(timed out)"); }
                        p.WaitForExit();
                        return (p.ExitCode, sb.ToString());
                    }
                }
                catch (Exception ex) { return (-2, ex.Message); }
            });
        }

        public static Task<(int Code, string Output)> RunScriptAsync(string ps1, string args = "") =>
            RunAsync(PowerShell, $"-NoProfile -NonInteractive -ExecutionPolicy Bypass -File \"{ps1}\" {args}", Path.GetDirectoryName(ps1));

        public static Task<(int Code, string Output)> RunCmdAsync(string cmdFile) =>
            RunAsync(Cmd, $"/d /c \"\"{cmdFile}\" /silent\"", Path.GetDirectoryName(cmdFile));

        public static string RegisterAppsArgs => "-NoProfile -NonInteractive -EncodedCommand " + Convert.ToBase64String(Encoding.Unicode.GetBytes(@"
$ErrorActionPreference = 'SilentlyContinue'; $ProgressPreference = 'SilentlyContinue'
function Get-Missing {
    $have = @((Get-AppxPackage).PackageFamilyName)
    Get-AppxProvisionedPackage -Online | ForEach-Object { $_.DisplayName + '_' + $_.PublisherId } | Where-Object { $have -notcontains $_ } | Sort-Object -Unique
}
foreach ($try in 1..3) {
    $missing = @(Get-Missing)
    if (-not $missing) { break }
    foreach ($family in $missing) {
        try { Add-AppxPackage -RegisterByFamilyName -MainPackage $family -ErrorAction Stop; 'registered ' + $family }
        catch { $family + ': ' + $_.Exception.Message.Split([char]10)[0] }
    }
}
$missing = @(Get-Missing)
if ($missing) { 'still missing: ' + ($missing -join ', '); exit 1 }
exit 0
"));

        public static async Task<bool> WaitForInternetAsync(TimeSpan max)
        {
            var until = DateTime.Now + max;
            while (DateTime.Now < until)
            {
                if (Hklm(@"SYSTEM\CurrentControlSet\Services\SharedAccess\Parameters\FirewallPolicy\FirewallRules", "ReimaginedOS-OOBE-NoUpdates") == null && await PingAsync())
                    return true;
                await Task.Delay(3000);
            }
            return false;
        }

        private static async Task<bool> PingAsync()
        {
            try
            {
                var rq = (HttpWebRequest)WebRequest.Create("http://www.msftconnecttest.com/connecttest.txt");
                rq.Timeout = 6000;
                using (var r = (HttpWebResponse)await rq.GetResponseAsync()) return r.StatusCode == HttpStatusCode.OK;
            }
            catch { return false; }
        }

        public static async Task<bool> WaitForWingetAsync(TimeSpan max)
        {
            var wg = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), @"Microsoft\WindowsApps\winget.exe");
            if (IsWindows10) return File.Exists(wg);
            var until = DateTime.Now + max;
            var registered = false;
            while (DateTime.Now < until)
            {
                if (File.Exists(wg)) return true;
                if (!registered && DateTime.Now > until - max + TimeSpan.FromSeconds(20))
                {
                    registered = true;
                    Log.Write("winget missing: registering App Installer for this user");
                    await RunAsync(PowerShell, "-NoProfile -NonInteractive -Command \"Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\"", null, 120000);
                }
                await Task.Delay(3000);
            }
            return File.Exists(wg);
        }
    }

    internal static class Log
    {
        private static readonly object Gate = new object();
        private static string _path;

        private static string PathFor()
        {
            if (_path != null) return _path;
            var dir = Sys.IsElevated
                ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.CommonApplicationData), "ReimaginedOS")
                : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "ReimaginedOS");
            try { Directory.CreateDirectory(dir); } catch { }
            return _path = Path.Combine(dir, Sys.IsElevated ? "setup.log" : "setup-hold.log");
        }

        public static void Write(string m)
        {
            lock (Gate)
            {
                try { File.AppendAllText(PathFor(), $"{DateTime.Now:yyyy-MM-dd HH:mm:ss} {m}{Environment.NewLine}", Encoding.UTF8); } catch { }
            }
        }
    }
}
