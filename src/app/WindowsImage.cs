using System;
using System.IO;
using System.Linq;
using System.Text;
using System.Threading.Tasks;
using System.Xml;

namespace ReimaginedOS.IsoBuilder
{
    public sealed class WindowsImage
    {
        public string Name { get; private set; }
        public string Problem { get; private set; }
        public bool Windows10 { get; private set; }

        private const string Original = "Use an ISO that comes straight from Microsoft, or pick one of the other versions in the list and I download it for you.";

        public static Task<WindowsImage> ReadAsync(string file, string edition) => Task.Run(() =>
        {
            var problem = "";
            var list = Path.GetExtension(file).Equals(".esd", StringComparison.OrdinalIgnoreCase) ? FromEsd(file, ref problem) : FromIso(file, edition, ref problem);
            if (list == null) return new WindowsImage { Problem = problem };
            var image = Check(list);
            return image.Problem == null && problem != "" ? new WindowsImage { Problem = problem } : image;
        });

        private static XmlDocument FromEsd(string file, ref string problem)
        {
            using (var stream = new FileStream(file, FileMode.Open, FileAccess.Read, FileShare.Read))
            {
                var list = Images((offset, count) =>
                {
                    var data = new byte[count];
                    stream.Position = offset;
                    for (int got = 0, read; got < count; got += read)
                        if ((read = stream.Read(data, got, count - got)) == 0) throw new InvalidDataException("This file is incomplete, so the download probably stopped early. Download it again.");
                    return data;
                });
                if (!Text(list.SelectSingleNode("/WIM/IMAGE[1]"), "NAME").Contains("Setup Media")) problem = $"This ESD only has a part of Windows in it. {Original}";
                return list;
            }
        }

        private static XmlDocument FromIso(string file, string edition, ref string problem)
        {
            using (var iso = Open(file))
            {
                var image = iso.Find(@"sources\install.wim") ?? iso.Find(@"sources\install.esd");
                if (image == null) { problem = $"There's no Windows inside this ISO. {Original}"; return null; }
                var boot = iso.Find(@"sources\boot.wim");
                var needed = new[] { "bootmgr", "bootmgr.efi", @"boot\etfsboot.com", @"efi\microsoft\boot\efisys.bin", @"sources\setup.exe" };
                var changed = boot == null || BitConverter.ToUInt32(iso.Read(boot, 44, 4), 0) < 2 || needed.Any(name => iso.Find(name) == null) ||
                    edition == "Extreme" && !iso.Entries.Any(e => e.Path.StartsWith(@"sources\sxs\microsoft-windows-netfx3-ondemand-package", StringComparison.OrdinalIgnoreCase));
                if (changed) problem = $"Someone has already changed this ISO, so I can't build from it. {Original}";
                return Images((offset, count) => iso.Read(image, offset, count));
            }
        }

        private static IsoReader Open(string file)
        {
            try { return new IsoReader(file); }
            catch (NotSupportedException) { throw new InvalidDataException($"This isn't a Windows ISO. {Original}"); }
        }

        private static XmlDocument Images(Func<long, int, byte[]> read)
        {
            var head = read(0, 96);
            if (Encoding.ASCII.GetString(head, 0, 5) != "MSWIM") throw new InvalidDataException("The Windows image in this file is damaged. Download it again.");
            var size = BitConverter.ToInt64(head, 72) & 0xFFFFFFFFFFFFFF;
            if (size < 4 || size > 64 << 20) throw new InvalidDataException("The Windows image in this file is damaged. Download it again.");
            var list = new XmlDocument();
            list.LoadXml(Encoding.Unicode.GetString(read(BitConverter.ToInt64(head, 80), (int)size)).TrimStart('\uFEFF'));
            return list;
        }

        private static WindowsImage Check(XmlDocument list)
        {
            var pro = list.SelectNodes("/WIM/IMAGE").Cast<XmlNode>().FirstOrDefault(i => Text(i, "WINDOWS/EDITIONID") == "Professional");
            if (pro == null) return new WindowsImage { Problem = $"There's no Windows Pro inside this file. {Original}" };
            int.TryParse(Text(pro, "WINDOWS/VERSION/BUILD"), out var build);
            if (Text(pro, "WINDOWS/ARCH") != "9") return new WindowsImage { Problem = $"This isn't the 64-bit (x64) Windows. {Original}" };
            int.TryParse(Text(pro, "WINDOWS/VERSION/SPBUILD"), out var update);
            var ten = build >= 19041 && build <= 19045 && update >= 2006;
            if (build < 26100 && !ten) return new WindowsImage { Problem = $"This is {Release(build)}, which is too old. ReimaginedOS needs Windows 11 24H2, 25H2 or 26H2, or Windows 10 22H2. {Original}" };
            var languages = pro.SelectNodes("WINDOWS/LANGUAGES/LANGUAGE").Cast<XmlNode>().Select(l => l.InnerText).ToArray();
            if (!languages.Contains("en-US")) return new WindowsImage { Problem = $"This Windows is in {string.Join(", ", languages)}. ReimaginedOS needs English (United States), en-US. {Original}" };
            return new WindowsImage { Windows10 = ten, Name = ten ? $"Windows 10 build 19045.{update}" : $"Windows 11 build {build}.{update}" };
        }

        private static string Release(int build) => build < 19041 ? "an old Windows 10" : build < 22000 ? "a Windows 10 from before 22H2" : build < 22621 ? "Windows 11 21H2" : build < 22631 ? "Windows 11 22H2" : build == 22631 ? "Windows 11 23H2" : $"Windows 11 build {build}";

        private static string Text(XmlNode node, string path) => node?.SelectSingleNode(path)?.InnerText ?? "";
    }
}
