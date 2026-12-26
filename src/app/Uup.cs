using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Net;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;
using System.Web.Script.Serialization;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class UupFile
    {
        public string name { get; set; }
        public long size { get; set; }
        public string sha256 { get; set; }
    }

    public sealed class UupSet
    {
        private const string Service = "https://api.uupdump.net/get.php?id={0}&";
        private const string Windows = "lang=en-us&edition=professional", Apps = "lang=neutral&edition=app";
        private const int Lanes = 4;

        public string id { get; set; }
        public string build { get; set; }
        public UupFile[] files { get; set; }

        public long Size => files.Sum(f => f.size);
        public string Folder(string parent) => Path.Combine(parent, "uup-" + build);
        public string FindFolder(string parent) => files.All(f => Present(Folder(parent), f)) ? Folder(parent) : null;

        public static UupSet Load(string build) => new JavaScriptSerializer().Deserialize<UupSet>(
            File.ReadAllText(Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "payload", "uup", build + ".json")));

        public Task<string> DownloadAsync(string parent, Action<long, double> progress, CancellationToken cancel) => Task.Run(async () =>
        {
            var folder = Folder(parent);
            Directory.CreateDirectory(folder);
            for (var round = 0; ; round++)
            {
                var missing = files.Where(f => !Present(folder, f)).ToArray();
                if (missing.Length == 0) return folder;
                if (round == 6) throw new IOException("Some update files didn't download. Start it again to carry on from here.");
                if (round > 0) await Task.Delay(TimeSpan.FromSeconds(30 * round), cancel);
                var links = new Dictionary<string, string>();
                foreach (var part in missing.Select(f => f.name.StartsWith("Apps\\") ? Apps : Windows).Distinct())
                    foreach (var link in await LinksAsync(part, cancel)) links[link.Key] = link.Value;
                await FetchAsync(folder, missing, links, progress, cancel);
            }
        }, cancel);

        private static bool Present(string folder, UupFile file)
        {
            var info = new FileInfo(Path.Combine(folder, file.name));
            return info.Exists && info.Length == file.size;
        }

        private async Task<Dictionary<string, string>> LinksAsync(string part, CancellationToken cancel)
        {
            for (var attempt = 0; ; attempt++)
            {
                try
                {
                    string answer;
                    using (var web = new WebClient()) answer = web.DownloadString(string.Format(Service, id) + part);
                    var links = Regex.Matches(answer, "\"sha256\":\"([0-9a-f]{64})\"[^}]*?\"url\":\"((?:[^\"\\\\]|\\\\.)+)\"").Cast<Match>().GroupBy(m => m.Groups[1].Value)
                        .ToDictionary(g => g.Key, g => Regex.Unescape(g.First().Groups[2].Value.Replace("\\/", "/")));
                    if (links.Count > 0) return links;
                    throw new InvalidDataException("The list of update links came back empty.");
                }
                catch (WebException ex)
                {
                    if (attempt == 4) throw new IOException("The update links aren't available right now. Try again in a few minutes.", ex);
                }
                await Task.Delay(TimeSpan.FromSeconds(45), cancel);
            }
        }

        private async Task FetchAsync(string folder, UupFile[] missing, Dictionary<string, string> links, Action<long, double> progress, CancellationToken cancel)
        {
            var todo = new Queue<UupFile>(missing.Where(f => links.ContainsKey(f.sha256) && IsMicrosoft(links[f.sha256])).OrderBy(f => f.size > 100 << 20 ? 0 : 1).ThenBy(f => Expiry(links[f.sha256])));
            var ready = files.Sum(f => f.size) - missing.Sum(f => f.size);
            var live = new Dictionary<string, long>();
            var speeds = new Dictionary<string, double>();
            async Task Lane()
            {
                while (true)
                {
                    UupFile file;
                    lock (todo) { if (todo.Count == 0) return; file = todo.Dequeue(); }
                    var target = Path.Combine(folder, file.name);
                    try
                    {
                        await Downloader.RunAsync(links[file.sha256], target, file.size, (bytes, speed) =>
                        {
                            lock (live)
                            {
                                live[file.name] = bytes;
                                speeds[file.name] = bytes == file.size ? 0 : speed;
                                progress(ready + live.Values.Sum(), speeds.Values.Sum());
                            }
                        }, cancel);
                        if (await Hashing.FileAsync(target, 64, null, cancel) != file.sha256) File.Delete(target);
                    }
                    catch (WebException) { }
                    catch (IOException) { }
                    finally { lock (live) speeds.Remove(file.name); }
                }
            }
            await Task.WhenAll(Enumerable.Range(0, Lanes).Select(_ => Task.Run(Lane, cancel)));
        }

        private static bool IsMicrosoft(string address) => Uri.TryCreate(address, UriKind.Absolute, out var uri) && uri.Host.EndsWith(".microsoft.com");

        private static long Expiry(string address)
        {
            var found = Regex.Match(address, @"[?&]P1=(\d+)");
            return found.Success ? long.Parse(found.Groups[1].Value) : long.MaxValue;
        }
    }
}
