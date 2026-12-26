using System.Collections.ObjectModel;
using System.Collections.Specialized;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
using static Favenio.Runtime;

namespace Favenio;

internal sealed record SearchSpec(string[] Roots, string Query, int Mode, bool Archives,
    bool CaseSensitive, bool Regex, bool Hidden, Filters More)
{
    internal IEnumerable<string> Arguments()
    {
        yield return "--json"; yield return "--json-path-bytes"; yield return "--progress"; yield return "--search-report";
        yield return "--content-preview";
        if (Mode == 1) yield return "--content";
        if (Mode == 2) yield return "--document-text";
        if (Mode == 3) yield return "--metadata";
        if (Mode == 2 && More.ImageOcr) yield return "--ocr";
        if (Mode == 2 && More.PdfOcr) yield return "--pdf-ocr";
        if (Mode == 2 && More.SlideOcr) yield return "--pptx-ocr";
        if (!Archives) yield return "--no-archives";
        else if (More.ArchiveDepth != 1) yield return $"--archive-depth={More.ArchiveDepth}";
        if (CaseSensitive) yield return "--case-sensitive";
        if (Regex) yield return "--regex";
        if (Hidden) yield return "--hidden";
        if (More.Exact) yield return "--exact";
        if (More.Literal) yield return "--literal-wildcards";
        if (More.Scope != 0) yield return "--only=" + (More.Scope == 1 ? "files" : "dirs");
        if (More.Depth.Length != 0) yield return "--max-depth=" + More.Depth;
        if (More.Encoding != "utf-8") yield return "--encoding=" + More.Encoding;
        foreach (var exclude in More.Exclude.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            yield return "--exclude=" + exclude;
        foreach (var term in More.Terms.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            yield return "--term=" + term;
        if (More.Criteria != null) yield return "--criteria-file=-";
        if (Query.Length > 0) yield return "--term=" + Query;
        // Positionsargumente sind bei abgezogenen Laufwerken mehrdeutig.
        if (Roots.Length is < 1 or > 16)
            throw new InvalidDataException(T("Wähle 1 bis 16 Ordner.", "Choose 1 to 16 folders."));
        var utf8 = new UTF8Encoding(false, true);
        yield return "--search-roots-bytes=" + JsonSerializer.Serialize(
            Roots.Select(root => Convert.ToBase64String(utf8.GetBytes(root))));
    }
}

internal sealed record Filters(int Scope = 0, bool Exact = false, bool Literal = false, string Depth = "",
    int ArchiveDepth = 1, string Encoding = "utf-8", string Exclude = "", string Terms = "",
    bool ImageOcr = false, bool PdfOcr = false, bool SlideOcr = false, string? Criteria = null);

internal sealed class Hit
{
    internal readonly string Raw;
    internal readonly string DiskPath;
    internal readonly bool ExactPath;
    internal readonly bool IsFolder;
    internal readonly bool Archived;
    public string Name { get; }
    public string Path { get; }
    public string Kind { get; }
    public long? Size { get; }
    public DateTime? Modified { get; }
    public string ModifiedText => Modified?.ToString("g") ?? "";
    public string SizeText => Size switch {
        null => "", < 1024 => Size + " B", < 1048576 => $"{Size / 1024.0:N1} KiB",
        < 1073741824 => $"{Size / 1048576.0:N1} MiB", _ => $"{Size / 1073741824.0:N2} GiB"
    };

    internal Hit(string raw, JsonElement hit)
    {
        Raw = raw;
        Path = hit.GetProperty("path").GetString() ?? throw new InvalidDataException();
        DiskPath = hit.GetProperty("filesystemPath").GetString() ?? throw new InvalidDataException();
        if (!System.IO.Path.IsPathFullyQualified(DiskPath) || DiskPath.IndexOf('\0') >= 0)
            throw new InvalidDataException(T("Ungültiger Dateipfad.", "Invalid file path."));
        ExactPath = Encoding.UTF8.GetBytes(DiskPath).AsSpan().SequenceEqual(hit.GetProperty("filesystemPathBytes").GetBytesFromBase64());
        IsFolder = hit.GetProperty("isDirectory").GetBoolean();
        var members = hit.GetProperty("archiveMembers");
        Archived = members.GetArrayLength() > 0;
        var last = Archived ? members[members.GetArrayLength()-1].GetString() : DiskPath;
        Name = System.IO.Path.GetFileName(last?.TrimEnd('/', '\\')) ?? Path;
        if (Name == "") Name = Path;
        Kind = Archived ? T("Im Archiv", "In archive") : IsFolder ? T("Ordner", "Folder") :
            System.IO.Path.GetExtension(Name).TrimStart('.').ToUpperInvariant();
        if (hit.TryGetProperty("size", out var size) && size.TryGetInt64(out long value)) Size = value;
        if (hit.TryGetProperty("modified", out var time) && time.TryGetDouble(out double seconds)
            && seconds is >= -62135596800 and < 253402300800)
            Modified = DateTimeOffset.FromUnixTimeSeconds((long)Math.Floor(seconds)).LocalDateTime;
    }

    internal JsonObject Identity()
    {
        var row = JsonNode.Parse(Raw)!["hit"]!.AsObject();
        var result = new JsonObject();
        foreach (var key in new[] { "filesystemPath", "filesystemPathBytes", "archiveMembers", "archiveMemberBytes" })
            if (row[key] != null) result[key] = row[key]!.DeepClone();
        return result;
    }

    internal string PreviewText()
    {
        using var document = JsonDocument.Parse(Raw);
        var hit = document.RootElement.GetProperty("hit");
        var lines = new StringBuilder(Path);
        if (hit.TryGetProperty("contentPreview", out var preview) && preview.TryGetProperty("snippets", out var snippets) && snippets.GetArrayLength() > 0)
        {
            foreach (var snippet in snippets.EnumerateArray())
            {
                lines.AppendLine();
                if (snippet.TryGetProperty("line", out var n)) lines.Append(n).Append("   ");
                lines.Append(snippet.GetProperty("text").GetString());
            }
        }
        else if (hit.TryGetProperty("field", out var field) && hit.TryGetProperty("value", out var value))
            lines.AppendLine().Append(field).Append("  ").Append(value);
        else lines.AppendLine().AppendJoin("   ·   ", new[] { Kind, SizeText, ModifiedText }.Where(s => s.Length > 0));
        return lines.ToString();
    }
}

internal sealed class HitList : ObservableCollection<Hit>
{
    // WPF unterstützt keine mehrzeiligen Add-Ereignisse. Beim Streaming keine
    // Reset-Ereignisse senden: Das würde bei jedem Paket die Auswahl verlieren.
    internal void Append(List<Hit> batch)
    {
        foreach (var hit in batch) Add(hit);
    }
}
