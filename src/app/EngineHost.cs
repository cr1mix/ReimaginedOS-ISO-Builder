using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Management;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace ReimaginedOS.IsoBuilder
{
    public static class EngineHost
    {
        public const string Switch = "--engine";
        private static readonly string[] Tools = { "dism.exe", "wimlib-imagex.exe", "robocopy.exe", "oscdimg.exe" };

        public static string Script => Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "engine", "Build.ps1");

        public static string Arguments(string stage, string edition, string iso, string work, string output, string name, string log, string cancelEvent, CustomChoice custom, YourPc pc) =>
            string.Join(" ", new[] { Switch, stage, edition, iso, work, output, name, log, cancelEvent, Process.GetCurrentProcess().Id.ToString() }
                .Concat(custom == null ? new[] { "", "", "", "" } : new[] { custom.Base, custom.Options, custom.Wallpaper ?? "", custom.UserName }).Concat(pc.Arguments).Select(Quote));

        public static string Quote(string value) => "\"" + value.TrimEnd('\\') + "\"";

        public static int Run(string[] args)
        {
            string stage = args[1], edition = args[2], iso = args[3], work = args[4], output = args[5], name = args[6], log = args[7], cancelName = args[8];
            SetThreadExecutionState(0x80000000 | 0x00000001);
            using (var single = new Mutex(false, @"Global\ReimaginedOS.IsoBuilder.Engine"))
            using (var writer = new StreamWriter(new FileStream(log, FileMode.Create, FileAccess.Write, FileShare.ReadWrite | FileShare.Delete), new UTF8Encoding(false)) { AutoFlush = true })
            {
                try
                {
                    if (!Alone(single)) throw new InvalidOperationException("Another build is still running or cleaning up. Wait until it's done, then start again.");
                    var start = new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, @"WindowsPowerShell\v1.0\powershell.exe"),
                        $"-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File {Quote(Script)} -Stage {stage} -Edition {edition} -WorkDir {Quote(work)} -OutDir {Quote(output)} -OutName {Quote(name)}" +
                        (iso == "-" ? "" : $" -SourceIso {Quote(iso)}") + CustomArguments(args) + PcArguments(args))
                    {
                        UseShellExecute = false, CreateNoWindow = true, RedirectStandardOutput = true, RedirectStandardError = true,
                        StandardOutputEncoding = Encoding.UTF8, StandardErrorEncoding = Encoding.UTF8
                    };
                    start.EnvironmentVariables.Remove("PSModulePath");

                    using (var engine = new Process { StartInfo = start })
                    {
                        DataReceivedEventHandler write = (s, e) => { if (e.Data != null) lock (writer) writer.WriteLine(e.Data); };
                        engine.OutputDataReceived += write;
                        engine.ErrorDataReceived += write;
                        engine.Start();
                        engine.BeginOutputReadLine();
                        engine.BeginErrorReadLine();
                        WatchForCancel(engine, cancelName, int.Parse(args[9]), work);
                        engine.WaitForExit();
                        lock (writer) writer.WriteLine("@@EXIT|" + engine.ExitCode);
                        return engine.ExitCode;
                    }
                }
                catch (Exception ex)
                {
                    lock (writer) { writer.WriteLine("@@FAIL|" + ex.Message); writer.WriteLine("@@EXIT|1"); }
                    return 1;
                }
                finally
                {
                    SetThreadExecutionState(0x80000000);
                }
            }
        }

        private static bool Alone(Mutex single)
        {
            try { return single.WaitOne(TimeSpan.FromSeconds(90)); }
            catch (AbandonedMutexException) { return true; }
        }

        private static string CustomArguments(string[] args)
        {
            if (args[10] == "") return "";
            return $" -Base {args[10]} -UserName {Quote(args[13])}" + (args[11] == "" ? "" : $" -Options {Quote(args[11])}") + (args[12] == "" ? "" : $" -Wallpaper {Quote(args[12])}");
        }

        private static string PcArguments(string[] args)
        {
            string Optional(string name, string value) => value == "" ? "" : $" -{name} {Quote(value)}";
            return Optional("TimeZone", args[14]) + Optional("InputLocale", args[15]) + Optional("UserLocale", args[16]) + (args[17] == "" ? "" : " -PcDrivers") + Optional("DriverFolder", args[18]);
        }

        private static void WatchForCancel(Process engine, string cancelName, int parentId, string work)
        {
            if (!EventWaitHandle.TryOpenExisting(cancelName, System.Security.AccessControl.EventWaitHandleRights.Synchronize, out var cancel)) return;
            Process parent = null;
            try { parent = Process.GetProcessById(parentId); if (parent.HasExited) parent = null; }
            catch (Exception ex) when (ex is ArgumentException || ex is InvalidOperationException || ex is System.ComponentModel.Win32Exception) { parent = null; }
            new Thread(() =>
            {
                while (!engine.HasExited)
                {
                    if (!cancel.WaitOne(500) && parent != null && !parent.HasExited) continue;
                    File.WriteAllText(Path.Combine(work, "cancel.flag"), "");
                    foreach (var tool in Descendants(engine.Id)) try { tool.Kill(); } catch (Exception) { }
                    return;
                }
            }) { IsBackground = true }.Start();
        }

        private static IEnumerable<Process> Descendants(int root)
        {
            var all = new List<Tuple<int, int, string>>();
            using (var search = new ManagementObjectSearcher("SELECT ProcessId, ParentProcessId, Name FROM Win32_Process"))
            using (var found = search.Get())
                foreach (var item in found)
                    all.Add(Tuple.Create((int)(uint)item["ProcessId"], (int)(uint)item["ParentProcessId"], (string)item["Name"]));

            var pending = new Queue<int>(new[] { root });
            var result = new List<Process>();
            while (pending.Count > 0)
            {
                var parent = pending.Dequeue();
                foreach (var child in all.Where(p => p.Item2 == parent && p.Item1 != parent))
                {
                    pending.Enqueue(child.Item1);
                    if (!Tools.Contains(child.Item3, StringComparer.OrdinalIgnoreCase)) continue;
                    try { result.Add(Process.GetProcessById(child.Item1)); } catch (ArgumentException) { }
                }
            }
            return result;
        }

        [DllImport("kernel32.dll")]
        private static extern uint SetThreadExecutionState(uint flags);
    }
}
