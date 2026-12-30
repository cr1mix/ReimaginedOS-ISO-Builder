using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Net;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Xml;

namespace ReimaginedOS.IsoBuilder
{
    public enum SourceKind { MicrosoftPage, Catalog, Direct, OwnFile }

    public sealed class WindowsSource
    {
        public SourceKind Kind { get; private set; }
        public string Title { get; private set; }
        public string Note { get; private set; }
        public string Tag { get; private set; }
        public string Build { get; private set; }
        public string FileName { get; set; }
        public string Url { get; set; }
        public long Size { get; set; }
        public string Hash { get; set; }
        public string Suffix { get; private set; } = "";
        public bool Windows10 { get; set; }
        public bool Tested => Kind == SourceKind.MicrosoftPage;
        public string SizeText => Size > 0 ? Session.Size(Size) : "";

        public static WindowsSource[] Create() => new[]
        {
            new WindowsSource
            {
                Kind = SourceKind.MicrosoftPage, Title = "Windows 11 26H2, build 26300.9457", Tag = "Recommended", Build = "26300.9457",
                Note = "The exact file I tested Balanced with in this release.",
                FileName = "Windows11_Client_x64_en-us_26300_9457.iso", Size = 9047330816,
                Hash = "bd4307df32bc8af33b39ccecb1174aeb345386630f89a2b86c7a4e36b55ea650"
            },
            new WindowsSource
            {
                Kind = SourceKind.Catalog, Title = "Windows 11, newest build", Suffix = "-newest",
                Note = "Whatever Microsoft ships right now, with the latest updates already in."
            },
            new WindowsSource
            {
                Kind = SourceKind.Direct, Title = "Windows 11 24H2, build 26100.4349", Suffix = "-24H2",
                Note = "For hardware or programs that need the older version.",
                FileName = "Windows11_24H2_26100.4349_x64_en-us.esd", Size = 4680320173, Hash = "8ceab2838f8e90180ac7490e8752157fb05588cb",
                Url = "http://dl.delivery.mp.microsoft.com/filestreamingservice/files/009d9a0d-8e1a-45ce-9540-21377534803e/26100.4349.250607-1500.ge_release_svc_refresh_CLIENTCONSUMER_RET_x64FRE_en-us.esd"
            },
            new WindowsSource
            {
                Kind = SourceKind.Direct, Title = "Windows 10 22H2, build 19045.3803", Suffix = "-win10", Windows10 = true,
                Note = "For PCs that can't run Windows 11. Free security updates ended in October 2025.",
                FileName = "Windows10_22H2_19045.3803_x64_en-us.esd", Size = 4164077935, Hash = "e35f49be74010d22e1bf9d2f200e48f3f7fd0a66",
                Url = "http://dl.delivery.mp.microsoft.com/filestreamingservice/files/f7d48c2e-eb2c-4f13-97e1-45a08c90bcfe/19045.3803.231204-0204.22h2_release_svc_refresh_CLIENTCONSUMER_RET_x64FRE_en-us.esd"
            },
            new WindowsSource
            {
                Kind = SourceKind.OwnFile, Title = "My own ISO", Suffix = "-own-iso",
                Note = "An original Microsoft ISO: Windows 11 24H2 to 26H2, or Windows 10 22H2. 64-bit, English (United States), with Pro inside."
            }
        };

        public string FindFile(IEnumerable<string> folders)
        {
            if (Size == 0) return null;
            foreach (var folder in folders)
            {
                try
                {
                    if (!Directory.Exists(folder)) continue;
                    foreach (var file in Directory.EnumerateFiles(folder, "*" + Path.GetExtension(FileName)))
                        if (new FileInfo(file).Length == Size) return file;
                }
                catch (UnauthorizedAccessException) { }
                catch (IOException) { }
            }
            return null;
        }
    }

    public static class Catalog
    {
        private const string Service = "https://fe3cr.delivery.mp.microsoft.com/UpdateMetadataService/updates/search/v1/bydeviceinfo";
        private const string Query = "{\"Products\":\"PN=Windows.Products.Cab.amd64&V=0.0.0.0\",\"DeviceAttributes\":\"DUScan=1;OSVersion=10.0.26100.1\"}";

        public static Task FillAsync(WindowsSource source) => Task.Run(() =>
        {
            var folder = Path.Combine(Session.DataFolder, "catalog");
            Directory.CreateDirectory(folder);
            string cab = Path.Combine(folder, "products.cab"), xml = Path.Combine(folder, "products.xml");
            string answer;
            using (var web = new WebClient { Encoding = Encoding.UTF8 })
            {
                web.Headers[HttpRequestHeader.ContentType] = "application/json";
                answer = web.UploadString(Service, Query);
            }
            var url = Regex.Match(answer, "\"Url\":\"([^\"]+)\"").Groups[1].Value;
            var digest = Regex.Match(answer, "\"Digest\":\"([^\"]+)\"").Groups[1].Value;
            using (var web = new WebClient()) web.DownloadFile(url, cab);
            using (var sha = SHA256.Create())
                if (Convert.ToBase64String(sha.ComputeHash(File.ReadAllBytes(cab))) != digest) throw new InvalidDataException("Microsoft's list of Windows files arrived damaged. Try again.");

            File.Delete(xml);
            using (var expand = Process.Start(new ProcessStartInfo(Path.Combine(Environment.SystemDirectory, "expand.exe"), $"\"{cab}\" \"{xml}\"") { UseShellExecute = false, CreateNoWindow = true }))
                expand.WaitForExit();

            var list = new XmlDocument();
            list.Load(xml);
            var file = list.SelectNodes("//File").Cast<XmlNode>().FirstOrDefault(f => f["Architecture"]?.InnerText == "x64" && f["LanguageCode"]?.InnerText == "en-us" &&
                f["Edition"]?.InnerText == "Professional" && f["FileName"].InnerText.Contains("CLIENTCONSUMER_RET"));
            if (file == null) throw new InvalidDataException("Microsoft's list doesn't have this Windows right now. Pick the recommended version.");
            var build = Regex.Match(file["FileName"].InnerText, @"^\d+\.\d+").Value;
            source.Url = file["FilePath"].InnerText;
            source.Size = long.Parse(file["Size"].InnerText);
            source.Hash = (file["Sha256"] ?? file["Sha1"]).InnerText.ToLowerInvariant();
            source.FileName = $"Windows11_{build}_x64_en-us.esd";
        });
    }

    public static class Hashing
    {
        public static Task<string> FileAsync(string path, int digits, Action<double> progress, CancellationToken cancel) => Task.Run(() =>
        {
            using (var hash = digits == 40 ? (HashAlgorithm)new SHA1Cng() : new SHA256Cng())
            using (var file = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 1 << 20, FileOptions.SequentialScan))
            {
                var buffer = new byte[4 << 20];
                long done = 0;
                int read;
                while ((read = file.Read(buffer, 0, buffer.Length)) > 0)
                {
                    cancel.ThrowIfCancellationRequested();
                    hash.TransformBlock(buffer, 0, read, null, 0);
                    done += read;
                    progress?.Invoke((double)done / file.Length);
                }
                hash.TransformFinalBlock(buffer, 0, 0);
                return BitConverter.ToString(hash.Hash).Replace("-", "").ToLowerInvariant();
            }
        }, cancel);
    }

    public static class Downloader
    {
        public static Task<string> RunAsync(string url, string target, long size, Action<long, double> progress, CancellationToken cancel) => Task.Run(() =>
        {
            var part = target + ".part";
            Directory.CreateDirectory(Path.GetDirectoryName(target));
            if (File.Exists(part) && new FileInfo(part).Length > size) File.Delete(part);
            var tries = 0;
            while (true)
            {
                var before = File.Exists(part) ? new FileInfo(part).Length : 0;
                if (before == size) break;
                try
                {
                    Piece(url, part, before, size, progress, cancel);
                    break;
                }
                catch (Exception ex) when (ex is WebException || ex is IOException)
                {
                    cancel.ThrowIfCancellationRequested();
                    if (ex is WebException web && web.Response is HttpWebResponse answer && (int)answer.StatusCode < 500) throw;
                    tries = new FileInfo(part).Length > before ? 0 : tries + 1;
                    if (tries >= 6) throw;
                    if (cancel.WaitHandle.WaitOne(TimeSpan.FromSeconds(3 * (tries + 1)))) cancel.ThrowIfCancellationRequested();
                }
            }
            if (new FileInfo(part).Length != size) throw new IOException("The download is incomplete. Start it again to carry on from here.");
            File.Delete(target);
            File.Move(part, target);
            return target;
        }, cancel);

        private static void Piece(string url, string part, long from, long size, Action<long, double> progress, CancellationToken cancel)
        {
            var request = (HttpWebRequest)WebRequest.Create(url);
            request.ReadWriteTimeout = 60000;
            if (from > 0) request.AddRange(from);
            using (cancel.Register(request.Abort))
            using (var file = new FileStream(part, FileMode.OpenOrCreate, FileAccess.Write, FileShare.Read, 1 << 20))
            using (var answer = (HttpWebResponse)request.GetResponse())
            using (var stream = answer.GetResponseStream())
            {
                if (from > 0 && answer.StatusCode != HttpStatusCode.PartialContent) { from = 0; file.SetLength(0); }
                file.Position = from;
                var buffer = new byte[1 << 20];
                var clock = Stopwatch.StartNew();
                long done = from, mark = from;
                double speed = 0, at = 0;
                int read;
                while ((read = stream.Read(buffer, 0, buffer.Length)) > 0)
                {
                    cancel.ThrowIfCancellationRequested();
                    file.Write(buffer, 0, read);
                    done += read;
                    var now = clock.Elapsed.TotalSeconds;
                    if (now - at < 0.5) continue;
                    var recent = (done - mark) / (now - at);
                    speed = speed <= 0 ? recent : speed * 0.85 + recent * 0.15;
                    mark = done;
                    at = now;
                    progress(done, speed);
                }
                progress(done, speed);
                if (done < size) throw new IOException("The connection closed early.");
            }
        }
    }
}
