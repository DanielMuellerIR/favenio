using Microsoft.Win32;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Windows;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const int TemplateByteLimit = 2 * 1024 * 1024;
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
            WriteSearch(dialog.FileName, Snapshot());
    }

    private static void WriteSearch(string path, SearchSpec search)
    {
        string json = JsonSerializer.Serialize(new SavedSearch(1, search), new JsonSerializerOptions { WriteIndented = true })
            + Environment.NewLine;
        if (Encoding.UTF8.GetByteCount(json) > TemplateByteLimit)
            throw new InvalidDataException(T("Die Suchvorlage überschreitet 2 MiB.", "The search template exceeds 2 MiB."));
        WriteFile(path, writer => writer.Write(json));
    }

    private void LoadSearch()
    {
        var dialog = new OpenFileDialog { Filter = SearchFilter };
        if (dialog.ShowDialog(this) != true) return;
        using var stream = File.OpenRead(dialog.FileName);
        if (stream.Length > TemplateByteLimit) throw InvalidSearch();
        SavedSearch? saved;
        try
        {
            saved = JsonSerializer.Deserialize<SavedSearch>(stream, new JsonSerializerOptions {
                AllowDuplicateProperties = false, UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow });
        }
        catch (JsonException) { throw InvalidSearch(); }
        if (saved is not { Schema: 1 }) throw InvalidSearch();
        ApplySavedSearch(ValidateSavedSearch(saved.Search));
    }

    private static InvalidDataException InvalidSearch() =>
        new(T("Ungültige Suchvorlage.", "Invalid search template."));

    private static SearchSpec ValidateSavedSearch(SearchSpec? search)
    {
        if (search is not { Mode: >= 0 and <= 3, Query.Length: <= 8192, Roots.Length: > 0 and <= 16,
            More: { Scope: >= 0 and <= 2, ArchiveDepth: >= 1 and <= 100, Exclude: not null, Terms: not null, Depth: not null } }
            || search.Query.Contains('\0') || search.More.Exclude.Contains('\0') || search.More.Terms.Contains('\0')
            || search.More.Encoding is not ("utf-8" or "auto" or "utf-16-le" or "utf-16-be" or "windows-1252" or "iso-8859-1" or "mac-roman")
            || (search.More.Depth.Length != 0 && (!int.TryParse(search.More.Depth, out int limit) || limit <= 0))
            || !search.Roots.All(path => !string.IsNullOrEmpty(path) && !path.Contains('\0') && Path.IsPathFullyQualified(path)))
            throw InvalidSearch();
        try
        {
            if (search.More.Bounds != null && !search.More.Bounds.Arguments().ToArray().Any())
                throw InvalidSearch();
            if (search.More.MetadataField is { } tag && (tag.Length > 64 || tag.Contains('\0'))) throw InvalidSearch();
            if (search.More.Criteria != null)
            {
                using var criteria = JsonDocument.Parse(search.More.Criteria);
                if (criteria.RootElement.ValueKind != JsonValueKind.Object) throw InvalidSearch();
            }
            var normalized = search.Roots.Select(Path.GetFullPath).ToArray();
            if (normalized.Any(path => Encoding.UTF8.GetByteCount(path) > 4096)) throw InvalidSearch();
            return search with { Roots = normalized };
        }
        catch (Exception ex) when (ex is JsonException or ArgumentException or NotSupportedException)
        {
            throw InvalidSearch();
        }
    }

    private void ApplySavedSearch(SearchSpec search) => LoadSearchDraft(search, resetResults: true);

    private void LoadSearchDraft(SearchSpec search, bool resetResults = false)
    {
        // Auch beim Laden eines Favoriten bestimmt ein ausdrücklicher Start,
        // wann gespeicherte Suchbereiche wieder gelesen werden.
        Cancel();
        loading = true;
        try
        {
            disabledCriteria = null;
            if (resetResults) SetQuick(false);
            SetRoots(search.Roots);
            Query.Text = search.Query;
            Mode.SelectedIndex = search.Mode;
            Case.IsChecked = search.CaseSensitive;
            Regex.IsChecked = search.Regex;
            Archives.IsChecked = search.Archives;
            HiddenFiles.IsChecked = search.Hidden;
            more = search.More;
            UpdateFilters();
            if (resetResults) Reset();
            else searchChanged = last != null && !search.SameSearch(last);
        }
        finally { loading = false; }
        UpdateCount();
        Query.Focus();
    }

    private void SaveReport()
    {
        if (report is not { } json) return;
        var dialog = new SaveFileDialog { Filter = "JSON|*.json", DefaultExt = ".json" };
        if (dialog.ShowDialog(this) == true) WriteFile(dialog.FileName, writer => writer.WriteLine(json));
    }

    private void SaveResults() => SaveResults(false);

    private void SaveResults(bool selectionOnly)
    {
        var selected = selectionOnly ? Results.SelectedItems.OfType<Hit>().ToHashSet() : null;
        SaveResults(Results.Items.OfType<Hit>().Where(hit => selected == null || selected.Contains(hit)).ToArray());
    }

    private void SaveResults(Hit[] export)
    {
        if (export.Length == 0) return;
        var dialog = new SaveFileDialog { Filter = "JSON Lines|*.jsonl|CSV|*.csv|" + T("Pfade", "Paths") + "|*.txt" };
        if (dialog.ShowDialog(this) != true) return;
        WriteResults(dialog.FileName, dialog.FilterIndex, export);
    }

    private static void WriteResults(string path, int format, IEnumerable<Hit> export) =>
        WriteFile(path, writer => {
            if (format == 2) writer.WriteLine(ResultCsv.Header);
            foreach (var hit in export)
                writer.WriteLine(format switch {
                    1 => hit.Raw,
                    2 => ResultCsv.Row(hit),
                    _ => hit.Path
                });
        }, bom: format == 2);
}
