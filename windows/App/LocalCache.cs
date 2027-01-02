using System.IO;
using System.Collections.Concurrent;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private sealed record LocalCacheFolder(string Path, bool Shared, bool Busy);
    private sealed record LocalCacheMeasurement(LocalCacheFolder Folder, long Bytes);
    private readonly ConcurrentDictionary<string, byte> cacheRequests = new(StringComparer.Ordinal);
    private bool CacheIdle => cacheRequests.IsEmpty && active == null && !FileActionInProgress && previewRequest == null &&
        visualEvidenceRequest == null && thumbnailJobs.Count == 0;

    private string NewSharedCopyPath() => Path.Combine(scratch, $"shared-{Guid.NewGuid():N}");

    private LocalCacheFolder[] EnumerateCacheFolders()
    {
        return new DirectoryInfo(scratch).EnumerateDirectories().Select(folder => {
            var parts = folder.Name.Split('-', 2);
            if (parts.Length != 2 || !Guid.TryParseExact(parts[1], "N", out _) ||
                parts[0] is not ("preview" or "thumbnail" or "shared") || folder.Attributes.HasFlag(FileAttributes.ReparsePoint)) return null;
            return new LocalCacheFolder(folder.FullName, parts[0] == "shared", cacheRequests.ContainsKey(folder.FullName));
        }).OfType<LocalCacheFolder>().ToArray();
    }

    private static LocalCacheMeasurement[] MeasureCache(IEnumerable<LocalCacheFolder> folders)
    {
        var result = new List<LocalCacheMeasurement>();
        foreach (var folder in folders)
        {
            try
            {
                long size = 0;
                var pending = new Stack<DirectoryInfo>();
                pending.Push(new DirectoryInfo(folder.Path));
                bool safe = true;
                while (safe && pending.TryPop(out var directory))
                {
                    if (directory.Attributes.HasFlag(FileAttributes.ReparsePoint)) { safe = false; break; }
                    foreach (var entry in directory.EnumerateFileSystemInfos())
                    {
                        if (entry.Attributes.HasFlag(FileAttributes.ReparsePoint)) { safe = false; break; }
                        if (entry is FileInfo file) size += file.Length;
                        else if (entry is DirectoryInfo child) pending.Push(child);
                    }
                }
                if (safe) result.Add(new LocalCacheMeasurement(folder, size));
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
        return result.ToArray();
    }

    private static bool TryDeleteCacheDirectory(string path)
    {
        try { Directory.Delete(path, recursive: true); return true; }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { return false; }
    }

    private long ReleaseUnusedCache(LocalCacheMeasurement[] cache)
    {
        long released = 0;
        foreach (var entry in cache)
            if (!entry.Folder.Shared && !entry.Folder.Busy && !cacheRequests.ContainsKey(entry.Folder.Path) &&
                TryDeleteCacheDirectory(entry.Folder.Path)) released += entry.Bytes;
        return released;
    }

    private void ShowLocalCache()
    {
        var dialog = new Window { Owner = this, Title = T("Lokaler Cache", "Local cache"), Width = 500,
            SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var panel = new StackPanel { Margin = new Thickness(14) };
        dialog.Content = panel;
        var state = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 10) };
        AutomationProperties.SetLiveSetting(state, AutomationLiveSetting.Polite);
        panel.Children.Add(state);
        var tools = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right };
        panel.Children.Add(tools);
        var release = new Button { Content = T("Unbenutzte Daten freigeben", "Release unused data"), Margin = new Thickness(0, 0, 7, 0) };
        AutomationProperties.SetAutomationId(release, "ReleaseLocalCache");
        tools.Children.Add(release);
        var close = new Button { Content = T("Schließen", "Close"), IsCancel = true };
        close.Click += (_, _) => dialog.Close();
        tools.Children.Add(close);
        async Task Measure(bool clear)
        {
            release.IsEnabled = false;
            state.Text = T("Cache-Größe wird ermittelt…", "Measuring local cache…");
            try
            {
                // Neue Vorschauen benutzen eigene, zufällig benannte Verzeichnisse.
                // Diese Liste enthält nur vor Beginn der Freigabe vorhandene Ordner.
                bool idle = CacheIdle;
                var folders = EnumerateCacheFolders();
                var measurement = await Task.Run(() => {
                    var found = MeasureCache(folders);
                    if (!clear || !idle) return (Found: found, Released: 0L);
                    long released = ReleaseUnusedCache(found);
                    return (Found: MeasureCache(folders), Released: released);
                });
                if (!dialog.IsVisible) return;
                var available = measurement.Found.Where(entry => !entry.Folder.Shared && !entry.Folder.Busy).ToArray();
                long freeBytes = available.Sum(entry => entry.Bytes);
                long sharedBytes = measurement.Found.Where(entry => entry.Folder.Shared).Sum(entry => entry.Bytes);
                state.Text = T($"Vorschau-Zwischendaten  {freeBytes:N0} B\nFür andere Programme bereitgestellte Kopien  {sharedBytes:N0} B",
                    $"Temporary preview files  {freeBytes:N0} B\nCopies supplied to other apps  {sharedBytes:N0} B");
                long inUse = measurement.Found.Where(entry => entry.Folder.Busy).Sum(entry => entry.Bytes);
                if (inUse > 0) state.Text += T($"\nLaufende Vorschauen  {inUse:N0} B", $"\nActive previews  {inUse:N0} B");
                if (clear && idle) state.Text += T($"\nFreigegeben  {measurement.Released:N0} B", $"\nReleased  {measurement.Released:N0} B");
                if (!CacheIdle) state.Text += T("\nEine Suche oder Vorschau verwendet gerade Arbeitsdateien.",
                    "\nA search or preview is currently using temporary files.");
                release.IsEnabled = CacheIdle && available.Length > 0;
            }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException)
            {
                if (dialog.IsVisible) state.Text = ex.Message;
            }
        }
        dialog.ContentRendered += async (_, _) => await Measure(false);
        release.Click += async (_, _) => await Measure(true);
        dialog.ShowDialog();
    }
}
