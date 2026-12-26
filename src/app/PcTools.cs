using System;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Runtime.InteropServices;
using System.Security.Cryptography.X509Certificates;
using System.Threading.Tasks;
using Microsoft.Web.WebView2.Core;
using Microsoft.Win32;

namespace ReimaginedOS.IsoBuilder
{
    public static class PcTools
    {
        private const string KitLink = "https://go.microsoft.com/fwlink/?linkid=2289980";
        private const string WebViewLink = "https://go.microsoft.com/fwlink/p/?LinkId=2124703";
        private static readonly string Windows = Environment.SystemDirectory;
        private static readonly string[] Basics = { "cmd.exe", "reg.exe", "robocopy.exe", "expand.exe", "takeown.exe", "icacls.exe", @"WindowsPowerShell\v1.0\powershell.exe" };
        private static readonly string[] ImageFiles = { "dism.exe", @"Dism\DismCore.dll", @"Dism\WimProvider.dll", "wimgapi.dll", @"drivers\wimmount.sys" };

        public static bool ImageToolFailed { get; set; }

        public static string[] MissingBasics => Basics.Where(f => !File.Exists(Path.Combine(Windows, f))).Select(Path.GetFileName).ToArray();
        public static bool NeedsKit => !HasKit && (!HasImageTool || !HasIsoWriter);
        public static string MissingNames => string.Join(" and ", new[] { HasImageTool ? null : "DISM", HasIsoWriter ? null : "the part that writes ISO files" }.Where(n => n != null));

        public static bool HasWebView
        {
            get
            {
                try { return !string.IsNullOrEmpty(CoreWebView2Environment.GetAvailableBrowserVersionString()); }
                catch (WebView2RuntimeNotFoundException) { return false; }
            }
        }

        private static bool HasImageTool => !ImageToolFailed && ImageFiles.All(f => File.Exists(Path.Combine(Windows, f)))
            && Registry.GetValue(@"HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Services\WIMMount", "Start", 4) is int start && start != 4;

        private static bool HasIsoWriter => Type.GetTypeFromProgID("IMAPI2FS.MsftFileSystemImage") != null;

        private static bool HasKit
        {
            get
            {
                var root = Registry.GetValue(@"HKEY_LOCAL_MACHINE\SOFTWARE\WOW6432Node\Microsoft\Windows Kits\Installed Roots", "KitsRoot10", null) as string;
                if (string.IsNullOrEmpty(root)) return false;
                var tools = Path.Combine(root, @"Assessment and Deployment Kit\Deployment Tools\amd64");
                return File.Exists(Path.Combine(tools, @"DISM\dism.exe")) && File.Exists(Path.Combine(tools, @"Oscdimg\oscdimg.exe"));
            }
        }

        public static async Task InstallKitAsync()
        {
            var code = await InstallAsync(KitLink, "adksetup.exe", "/quiet /norestart /ceip off /features OptionId.DeploymentTools", true);
            if (!HasKit) throw new IOException($"Microsoft's installer stopped (code {code}). Check your internet connection, restart the PC and try again.");
        }

        public static async Task InstallWebViewAsync()
        {
            var code = await InstallAsync(WebViewLink, "MicrosoftEdgeWebview2Setup.exe", "/silent /install", false);
            if (!HasWebView) throw new IOException($"Microsoft's installer stopped (code {code}). Pick another version, or download the ISO in your browser and choose My own ISO.");
        }

        private static Task<int> InstallAsync(string link, string name, string arguments, bool admin) => Task.Run(() =>
        {
            var folder = Path.Combine(Session.DataFolder, "tools");
            Directory.CreateDirectory(folder);
            var file = Path.Combine(folder, name);
            try { using (var web = new WebClient()) web.DownloadFile(link, file); }
            catch (WebException ex) { throw new IOException("The download from Microsoft didn't work. Check your internet connection and try again.", ex); }
            using (new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                if (!SignedByMicrosoft(file)) throw new InvalidDataException("The downloaded installer isn't signed by Microsoft, so I didn't start it. Try again on another connection.");
                try
                {
                    using (var setup = Process.Start(new ProcessStartInfo(file, arguments) { UseShellExecute = true, Verb = admin ? "runas" : "" }))
                    {
                        setup.WaitForExit();
                        return setup.ExitCode;
                    }
                }
                catch (Win32Exception ex) when (ex.NativeErrorCode == 1223) { throw new IOException("Windows needs your permission to install the tools. Try again and choose Yes."); }
            }
        });

        private static bool SignedByMicrosoft(string file)
        {
            var info = new TrustFile { Size = (uint)Marshal.SizeOf(typeof(TrustFile)), Path = file };
            var pointer = Marshal.AllocHGlobal(Marshal.SizeOf(typeof(TrustFile)));
            Marshal.StructureToPtr(info, pointer, false);
            try
            {
                var data = new TrustData { Size = (uint)Marshal.SizeOf(typeof(TrustData)), Interface = 2, Choice = 1, File = pointer };
                if (WinVerifyTrust(new IntPtr(-1), new Guid("00AAC56B-CD44-11d0-8CC2-00C04FC295EE"), ref data) != 0) return false;
            }
            finally
            {
                Marshal.DestroyStructure(pointer, typeof(TrustFile));
                Marshal.FreeHGlobal(pointer);
            }
            return new X509Certificate2(X509Certificate.CreateFromSignedFile(file)).Subject.Contains("O=Microsoft Corporation,");
        }

        [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
        private struct TrustFile
        {
            public uint Size;
            [MarshalAs(UnmanagedType.LPWStr)] public string Path;
            public IntPtr Handle, Subject;
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct TrustData
        {
            public uint Size;
            public IntPtr Policy, Sip;
            public uint Interface, Revocation, Choice;
            public IntPtr File;
            public uint Action;
            public IntPtr State, Reference;
            public uint Flags, Context;
            public IntPtr Signature;
        }

        [DllImport("wintrust.dll", CharSet = CharSet.Unicode)]
        private static extern int WinVerifyTrust(IntPtr window, [MarshalAs(UnmanagedType.LPStruct)] Guid action, ref TrustData data);
    }
}
