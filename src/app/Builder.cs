using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Security.AccessControl;
using System.Security.Principal;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Windows.Threading;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class Phase
    {
        public string Title { get; }
        public string Note { get; }
        public string[] Steps { get; }

        private Phase(string title, string note, params string[] steps) { Title = title; Note = note; Steps = steps; }

        public static readonly Phase[] All =
        {
            new Phase("Unpacking Windows", "Taking Windows Pro out of Microsoft's file and opening it for changes.", "Prepare", "Service install image", "Windows updates"),
            new Phase("Removing the extras", "Taking out the apps and features this ISO doesn't need.", "Appx", "Capabilities and features", "Files", "WinRE (slim)", "Extreme: slim", "Baremetal: slim"),
            new Phase("Adding ReimaginedOS", "Putting in the look, the tools and the first-start setup.", "Branding files", "ToolBox and first boot", "Drivers"),
            new Phase("Applying the settings", "Writing the privacy and performance settings into the image.", "Offline registry", "Extreme: Defender"),
            new Phase("Cleaning up", "Removing leftovers to make the image smaller.", "Reserved storage and component cleanup", "Enable .NET Framework 3.5", "Extreme: strip WinSxS"),
            new Phase("Compressing", "Packing Windows as small as it goes. This is the slowest part.", "Commit and export"),
            new Phase("Preparing the installer", "Setting up Windows Setup and the boot files.", "boot.wim", "Media tree"),
            new Phase("Writing the ISO", "Saving the finished file.", "ISO")
        };
    }

    public sealed class Builder
    {
        private static readonly Regex Percent = new Regex(@"(\d{1,3})(?:\.\d+)?%", RegexOptions.Compiled);
        private readonly DispatcherTimer _timer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(300) };
        private readonly EventWaitHandle _cancel;
        private readonly Process _process;
        private const string Packing = "Commit and export";
        private readonly int _packing;
        private readonly Dictionary<string, int> _weights;
        private readonly List<string> _seen = new List<string>();
        private readonly Stopwatch _clock = Stopwatch.StartNew();
        private readonly Decoder _decoder = Encoding.UTF8.GetDecoder();
        private string _partial = "", _step;
        private long _position;
        private double _stepPart, _shown;
        private TimeSpan _stepStart, _packStart, _packRead;
        private int _packFirst = -1, _packed;

        public static Builder Current { get; private set; }

        public string LogFile { get; }
        public string OutputIso { get; private set; }
        public string Failure { get; private set; }
        public bool Finished { get; private set; }
        public bool Succeeded => Finished && Failure == null;
        public bool Cancelling { get; private set; }
        public TimeSpan Elapsed => _clock.Elapsed;
        public int PhaseIndex { get; private set; }
        public double Progress => _shown;
        public event Action Updated;
        public event Action<string> Output;

        private Builder(Process process, EventWaitHandle cancel, string log, string edition, bool updates, bool drivers)
        {
            _process = process;
            _cancel = cancel;
            LogFile = log;
            _weights = new Dictionary<string, int>(Weights[edition]);
            _packing = _weights[Packing];
            if (Session.FreeMemoryGb < 10) SlowPacking(true);
            if (updates) { _weights["Prepare"] = 290; _weights["Windows updates"] = 1100; }
            if (drivers) _weights["Drivers"] = 60;
            _timer.Tick += (s, e) => Poll();
            _timer.Start();
        }

        public static string Start(Session session)
        {
            if (!File.Exists(EngineHost.Script)) return "The engine folder is missing. Extract the whole zip and start the app from there.";
            if (EngineHost.Script.IndexOfAny(new[] { '[', ']', '`' }) >= 0) return "The builder is in a folder with [ or ] in its name, which Windows PowerShell can't handle. Move it to another folder and start it again.";
            var logs = Path.Combine(Session.DataFolder, "logs");
            Directory.CreateDirectory(logs);
            var log = Path.Combine(logs, $"{DateTime.Now:yyyyMMdd-HHmmss}-{session.Edition.Name}.log");
            var name = @"Local\ReimaginedOS.Cancel." + Guid.NewGuid().ToString("N");
            var access = new EventWaitHandleSecurity();
            access.AddAccessRule(new EventWaitHandleAccessRule(WindowsIdentity.GetCurrent().User, EventWaitHandleRights.FullControl, AccessControlType.Allow));
            access.AddAccessRule(new EventWaitHandleAccessRule(new SecurityIdentifier(WellKnownSidType.BuiltinAdministratorsSid, null), EventWaitHandleRights.Synchronize, AccessControlType.Allow));
            var cancel = new EventWaitHandle(false, EventResetMode.ManualReset, name, out _, access);
            try
            {
                var process = Process.Start(new ProcessStartInfo(Process.GetCurrentProcess().MainModule.FileName,
                    EngineHost.Arguments("All", session.Edition.Name, session.IsoPath, session.WorkFolder, session.Folder, Path.GetFileName(session.OutputIso), log, name, session.Edition.IsCustom ? session.Custom : null, session.Pc))
                    { UseShellExecute = true, Verb = "runas", WindowStyle = ProcessWindowStyle.Hidden });
                Current = new Builder(process, cancel, log, session.EngineBase, session.FromUpdateSet, session.Pc.HasDrivers);
                return null;
            }
            catch (Win32Exception ex)
            {
                cancel.Dispose();
                return ex.NativeErrorCode == 1223 ? "Windows needs your permission to build. Press the button again and choose Yes." : ex.Message;
            }
        }

        public void Cancel()
        {
            Cancelling = true;
            _cancel.Set();
            Updated?.Invoke();
        }

        public TimeSpan? Remaining
        {
            get
            {
                if (_shown < 0.08 || Finished) return null;
                if (_step == Packing && _packed >= _packFirst + 3)
                {
                    var perPercent = (_packRead - _packStart).TotalSeconds / (_packed - _packFirst);
                    var rest = _weights["boot.wim"] + _weights["Media tree"] + _weights["ISO"];
                    return TimeSpan.FromSeconds(Math.Max(rest, perPercent * (100 - _packed) + rest - (Elapsed - _packRead).TotalSeconds));
                }
                var left = TimeSpan.FromSeconds(Elapsed.TotalSeconds / _shown * (1 - _shown));
                return left;
            }
        }

        private void Poll()
        {
            var ended = _process.HasExited;
            Read();
            if (_step != null) Advance();
            if (ended && !Finished) Finish(Cancelling ? "Cancelled" : "The build stopped before it was done.");
            Updated?.Invoke();
        }

        private void Read()
        {
            if (!File.Exists(LogFile)) return;
            using (var file = new FileStream(LogFile, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete))
            {
                file.Position = _position;
                var bytes = new byte[Math.Min(1 << 20, file.Length - _position)];
                var read = file.Read(bytes, 0, bytes.Length);
                if (read == 0) return;
                _position += read;
                var chars = new char[_decoder.GetCharCount(bytes, 0, read)];
                _decoder.GetChars(bytes, 0, read, chars, 0);
                var lines = (_partial + new string(chars)).Split('\n');
                _partial = lines[lines.Length - 1];
                foreach (var line in lines.Take(lines.Length - 1)) Handle(line.TrimEnd('\r'));
            }
        }

        private void Handle(string line)
        {
            if (!line.StartsWith("@@"))
            {
                var percent = Percent.Match(line);
                if (percent.Success && (line.TrimStart().StartsWith("[") || line.EndsWith("% done") || line.EndsWith("%) done")))
                {
                    if (_step == Packing && line.Contains("Archiving file data")) Pack(int.Parse(percent.Groups[1].Value));
                    return;
                }
                if (line.StartsWith("Using LZMS compression with ")) SlowPacking(line.Contains("with 2 threads"));
                Output?.Invoke(line);
                return;
            }
            var cut = line.IndexOf('|');
            var value = line.Substring(cut + 1);
            switch (line.Substring(2, cut - 2))
            {
                case "STEP":
                    if (!_seen.Contains(value)) _seen.Add(value);
                    _step = value;
                    _stepPart = 0;
                    _stepStart = Elapsed;
                    var index = Array.FindIndex(Phase.All, p => p.Steps.Contains(value));
                    if (index >= 0) PhaseIndex = index;
                    break;
                case "PCT":
                    _stepPart = int.Parse(value) / 100.0;
                    break;
                case "ISO":
                    OutputIso = value;
                    break;
                case "KIT":
                    PcTools.ImageToolFailed = true;
                    break;
                case "FAIL":
                    Failure = value;
                    break;
                case "EXIT":
                    Finish(value == "0" ? null : Failure ?? "The build stopped before it was done.");
                    break;
            }
        }

        private void SlowPacking(bool slow)
        {
            _weights[Packing] = _packing * (slow ? 27 : 10) / 10;
        }

        private void Pack(int percent)
        {
            if (_packFirst < 0) { _packFirst = percent; _packStart = Elapsed; }
            if (percent > _packed) { _packed = percent; _packRead = Elapsed; }
            _stepPart = 0.12 + 0.86 * percent / 100;
        }

        private void Advance()
        {
            double total = _weights.Values.Sum();
            double done = _seen.Where(s => s != _step && _weights.ContainsKey(s)).Sum(s => _weights[s]);
            if (_weights.TryGetValue(_step, out var weight))
            {
                var guess = 1 - Math.Exp(-1.6 * (Elapsed - _stepStart).TotalSeconds / Math.Max(1, weight));
                done += weight * (_packFirst >= 0 && _step == Packing ? _stepPart : Math.Max(_stepPart, guess));
            }
            _shown = Math.Max(_shown, Math.Min(0.995, done / total));
        }

        private void Finish(string failure)
        {
            if (Finished) return;
            Failure = failure;
            Finished = true;
            if (failure == null) _shown = 1;
            _clock.Stop();
            _timer.Stop();
            _cancel.Dispose();
            Updated?.Invoke();
        }

        private static readonly Dictionary<string, Dictionary<string, int>> Weights = new Dictionary<string, Dictionary<string, int>>
        {
            ["Balanced"] = new Dictionary<string, int> { ["Prepare"] = 120, ["Service install image"] = 10, ["Appx"] = 160, ["Capabilities and features"] = 300, ["Files"] = 25, ["Branding files"] = 2, ["ToolBox and first boot"] = 3, ["Offline registry"] = 3, ["Reserved storage and component cleanup"] = 400, ["Enable .NET Framework 3.5"] = 60, ["Commit and export"] = 1100, ["boot.wim"] = 70, ["Media tree"] = 25, ["ISO"] = 25 },
            ["Extreme"] = new Dictionary<string, int> { ["Prepare"] = 120, ["Service install image"] = 10, ["Appx"] = 160, ["Capabilities and features"] = 600, ["Files"] = 25, ["Extreme: slim"] = 20, ["Branding files"] = 2, ["ToolBox and first boot"] = 3, ["Offline registry"] = 3, ["Extreme: Defender"] = 2, ["Reserved storage and component cleanup"] = 150, ["Enable .NET Framework 3.5"] = 60, ["Extreme: strip WinSxS"] = 180, ["Commit and export"] = 1050, ["boot.wim"] = 70, ["Media tree"] = 25, ["ISO"] = 25 },
            ["Baremetal"] = new Dictionary<string, int> { ["Prepare"] = 120, ["Service install image"] = 10, ["Appx"] = 160, ["Capabilities and features"] = 600, ["Files"] = 25, ["Extreme: slim"] = 20, ["Baremetal: slim"] = 30, ["Branding files"] = 2, ["ToolBox and first boot"] = 3, ["Offline registry"] = 3, ["Extreme: Defender"] = 2, ["Reserved storage and component cleanup"] = 150, ["Extreme: strip WinSxS"] = 180, ["Commit and export"] = 1050, ["boot.wim"] = 70, ["Media tree"] = 25, ["ISO"] = 25 }
        };
    }
}
