using Microsoft.Win32;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private sealed record SavedSearch(int Schema, SearchSpec Search);
    private static string SearchFilter => T("Favenio-Suche", "Favenio search") + "|*.favenio.json";

    private static void WriteFile(string path, Action<StreamWriter> write, bool bom = false)
    {
        var temp = Path.Combine(Path.GetDirectoryName(path)!, "." + Guid.NewGuid().ToString("N") + ".tmp");
        using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None))
        {
            try { using var writer = new StreamWriter(stream, new UTF8Encoding(bom, true)); write(writer); }
            catch { stream.Dispose(); File.Delete(temp); throw; }
        }
        try { File.Move(temp, path, true); } finally { File.Delete(temp); }
    }

    private void SaveSearch()
    {
        var dialog = new SaveFileDialog { Filter = SearchFilter, DefaultExt = ".favenio.json" };
        if (dialog.ShowDialog(this) == true)
            WriteFile(dialog.FileName, w => w.WriteLine(JsonSerializer.Serialize(new SavedSearch(1, Snapshot()), new JsonSerializerOptions { WriteIndented = true })));
    }

    private void LoadSearch()
    {
        var dialog = new OpenFileDialog { Filter = SearchFilter };
        if (dialog.ShowDialog(this) != true) return;
        var error = new InvalidDataException(T("Ungültige Suchvorlage.", "Invalid search template."));
        using var stream = File.OpenRead(dialog.FileName);
        if (stream.Length > 2 * 1024 * 1024) throw error;
        var saved = JsonSerializer.Deserialize<SavedSearch>(stream, new JsonSerializerOptions { AllowDuplicateProperties = false });
        if (saved is not { Schema: 1, Search: { Mode: >= 0 and <= 3, Query.Length: <= 8192, Roots.Length: > 0 and <= 16,
            More: { Scope: >= 0 and <= 2, ArchiveDepth: >= 1 and <= 100, Exclude: not null, Terms: not null, Depth: not null, Encoding: not null } } s }
            || !s.Roots.All(path => !string.IsNullOrEmpty(path) && Path.IsPathFullyQualified(path) && !path.Contains('\0'))) throw error;
        // Vorlagen dürfen weder selbst eine Suche noch den Zugriff auf Netzlaufwerke starten.
        var paths = s.Roots.Select(Path.GetFullPath).ToArray();
        Cancel(); loading = true;
        try
        {
            SetQuick(false); SetRoots(paths); Query.Text = s.Query; Mode.SelectedIndex = s.Mode;
            Case.IsChecked = s.CaseSensitive; Regex.IsChecked = s.Regex; Archives.IsChecked = s.Archives;
            HiddenFiles.IsChecked = s.Hidden; more = s.More; UpdateFilters(); Reset();
        }
        finally { loading = false; }
    }

    private static string Cell(string text)
    {
        if (text.TrimStart() is [var first, ..] && "=+-@".Contains(first)) text = "'" + text;
        return "\"" + text.Replace("\"", "\"\"") + "\"";
    }

    private void SaveResults()
    {
        if (Results.Items.Count == 0) return;
        var dialog = new SaveFileDialog { Filter = "JSON Lines|*.jsonl|CSV|*.csv|" + T("Pfade", "Paths") + "|*.txt" };
        if (dialog.ShowDialog(this) != true) return;
        var csv = dialog.FilterIndex == 2;
        WriteFile(dialog.FileName, writer => {
            if (csv) writer.WriteLine(string.Join(",", Results.Columns.Select(c => Cell(c.Header.ToString()!))));
            foreach (Hit h in Results.Items)
                writer.WriteLine(dialog.FilterIndex switch {
                    1 => h.Raw,
                    2 => string.Join(",", Cell(h.Name), Cell(h.Kind), h.Size?.ToString() ?? "", Cell(h.ModifiedText), Cell(h.Path)),
                    _ => h.Path
                });
        }, csv);
    }
}
