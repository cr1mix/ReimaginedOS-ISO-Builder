using System;
using System.IO;

namespace ReimaginedOS.ToolBox.Services;

public static class PageRequest
{
    private const string Name = "open-page.txt";
    private static string FilePath => Path.Combine(AppSettings.Folder, Name);
    private static FileSystemWatcher? _watcher;

    public static void Send(string? page)
    {
        try
        {
            if (string.IsNullOrEmpty(page)) return;
            Directory.CreateDirectory(AppSettings.Folder);
            File.WriteAllText(FilePath, page);
        }
        catch { }
    }

    public static void Clear() { try { File.Delete(FilePath); } catch { } }

    public static void Watch(Action<string> open)
    {
        try
        {
            Directory.CreateDirectory(AppSettings.Folder);
            void read()
            {
                try
                {
                    var page = File.Exists(FilePath) ? File.ReadAllText(FilePath).Trim().ToLowerInvariant() : "";
                    if (page.Length == 0) return;
                    Clear();
                    open(page);
                }
                catch (IOException) { }
            }
            _watcher = new FileSystemWatcher(AppSettings.Folder, Name) { NotifyFilter = NotifyFilters.FileName | NotifyFilters.LastWrite };
            _watcher.Created += (_, _) => read();
            _watcher.Changed += (_, _) => read();
            _watcher.EnableRaisingEvents = true;
        }
        catch (Exception ex) { LogService.Warn("Page requests: " + ex.Message); }
    }
}
