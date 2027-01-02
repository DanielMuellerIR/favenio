using System.Collections.ObjectModel;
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
    internal static string DateReference() =>
        "--date-reference-time=" + DateTimeOffset.UtcNow.ToString("yyyy-MM-dd'T'HH:mm:ss.ffffff'Z'", CultureInfo.InvariantCulture);

    internal bool SameSearch(SearchSpec other) => Mode == other.Mode && Query == other.Query &&
        Archives == other.Archives && CaseSensitive == other.CaseSensitive && Regex == other.Regex && Hidden == other.Hidden &&
        Roots.SequenceEqual(other.Roots, StringComparer.Ordinal) && EffectiveFilters() == other.EffectiveFilters();

    private Filters EffectiveFilters() => More with {
        ArchiveDepth = Archives ? More.ArchiveDepth : 1,
        ImageOcr = Mode == 2 && More.ImageOcr,
        PdfOcr = Mode == 2 && More.PdfOcr,
        SlideOcr = Mode == 2 && More.SlideOcr,
        MetadataField = Mode == 3 ? More.MetadataField : null,
        SimilarName = Mode == 0 && !Regex && !More.Exact && More.SimilarName
    };

    internal IEnumerable<string> Arguments(string criteriaFile = "-")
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
        if (More.LocalOnly) yield return "--local-only";
        if (More.Criteria != null || More.Bounds is { ModifiedPreset: > 0 } or { CreatedPreset: > 0 })
            yield return DateReference();
        if (More.Bounds is { } bounds)
            foreach (var argument in bounds.Arguments()) yield return argument;
        if (Mode == 3 && !string.IsNullOrEmpty(More.MetadataField))
            yield return "--metadata-field=" + More.MetadataField;
        if (More.Exact) yield return "--exact";
        if (More.SimilarName && Mode == 0 && !Regex && !More.Exact) yield return "--fuzzy-name";
        if (More.Literal) yield return "--literal-wildcards";
        if (More.Scope != 0) yield return "--only=" + (More.Scope == 1 ? "files" : "dirs");
        if (More.Depth.Length != 0) yield return "--max-depth=" + More.Depth;
        if (More.Encoding != "utf-8") yield return "--encoding=" + More.Encoding;
        foreach (var exclude in More.Exclusions())
            yield return "--exclude=" + exclude;
        foreach (var term in More.AdditionalTerms())
            yield return "--term=" + term;
        if (More.Criteria != null) yield return "--criteria-file=" + criteriaFile;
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
    bool ImageOcr = false, bool PdfOcr = false, bool SlideOcr = false, string? Criteria = null, bool LocalOnly = false,
    SearchBounds? Bounds = null, string? MetadataField = null, bool LinesOfExclusions = false, bool SimilarName = false)
{
    internal string[] Exclusions() => LinesOfExclusions
        ? Exclude.ReplaceLineEndings("\n").Split('\n', StringSplitOptions.RemoveEmptyEntries)
        : Exclude.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);

    internal string[] AdditionalTerms() => Terms.Split('\n', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
}

internal sealed class Hit
{
    internal readonly string Raw;
    internal readonly string DiskPath;
    internal readonly bool ExactPath;
    internal readonly bool IsFolder;
    internal readonly bool Archived;
    public string Name { get; }
    public string Path { get; }
    public string FolderText { get; }
    public string LocationText
    {
        get
        {
            string full = Archived ? Path.TrimEnd('/') : Path.TrimEnd('/', '\\');
            int parent = Archived ? full.LastIndexOf('/') : full.LastIndexOfAny(['/', '\\']);
            return parent >= 0 ? full[..(parent + 1)] : Path;
        }
    }

    public string LocationLine
    {
        get
        {
            // Die zweite Zeile zeigt den unterscheidbaren Ordner. Der
            // vollständige Pfad bleibt im Tooltip erhalten.
            string label = FolderText;
            if (label.Length == 0)
            {
                label = LocationText.TrimEnd('/', '\\');
                int boundary = label.LastIndexOfAny(['/', '\\']);
                if (boundary >= 0) label = label[(boundary + 1)..];
            }
            if (label.Length <= 75) return label;
            int slash = label.IndexOfAny(['/', '\\'], label.Length - 72);
            int start = slash >= 0 && slash < label.Length - 1 ? slash + 1 : label.Length - 72;
            if (char.IsLowSurrogate(label[start])) start++;
            return "…" + label[start..];
        }
    }
    public string Kind { get; }
    public long? Size { get; }
    public DateTime? Modified { get; }
    public DateTime? Created { get; }
    public string CreatedText => Created?.ToString("g") ?? "";
    public string MatchText { get; }
    public string DimensionsText { get; }
    public double? PixelArea { get; }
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
        // Im Archiv ist ein Rückstrich Teil des Namens, auch unter Windows.
        if (Archived && last != null)
        {
            string member = last.TrimEnd('/');
            Name = member[(member.LastIndexOf('/') + 1)..];
        }
        else Name = System.IO.Path.GetFileName(DiskPath.TrimEnd('/', '\\'));
        if (Name == "") Name = Path;
        // Nur den gemeinsamen Suchbereich in der Anzeige kürzen. Identität,
        // Filter, Zwischenablage und Export behalten den vollständigen Pfad.
        string display = Path;
        if (Text(hit, "searchRoot") is { Length: > 0 } root)
        {
            string prefix = root.TrimEnd('/', '\\') + System.IO.Path.DirectorySeparatorChar;
            if (display.StartsWith(prefix, StringComparison.OrdinalIgnoreCase)) display = display[prefix.Length..];
        }
        int end = Archived ? display.TrimEnd('/').LastIndexOf('/') : display.TrimEnd('/', '\\').LastIndexOfAny(['/', '\\']);
        FolderText = end >= 0 ? display[..end] : "";
        Kind = Archived ? T("Im Archiv", "In archive") : IsFolder ? T("Ordner", "Folder") :
            System.IO.Path.GetExtension(Name).TrimStart('.').ToUpperInvariant();
        Size = Number(hit, "size");
        Modified = LocalTime(hit, "modified");
        Created = LocalTime(hit, "created");
        MatchText = DescribeMatch(hit);
        PixelArea = (double?)Number(hit, "width") * Number(hit, "height");
        DimensionsText = Number(hit, "width") is long width && Number(hit, "height") is long height
            ? $"{width}×{height}" : "";
    }

    private static long? Number(JsonElement row, string key) =>
        row.TryGetProperty(key, out var item) && item.ValueKind == JsonValueKind.Number && item.TryGetInt64(out long value)
            ? value : null;

    private static string? Text(JsonElement row, string key) =>
        row.TryGetProperty(key, out var item) && item.ValueKind == JsonValueKind.String ? item.GetString() : null;

    private static DateTime? LocalTime(JsonElement row, string key) =>
        row.TryGetProperty(key, out var item) && item.ValueKind == JsonValueKind.Number && item.TryGetDouble(out double seconds)
            && seconds is >= -62135596800 and < 253402300800
            ? DateTimeOffset.FromUnixTimeSeconds((long)Math.Floor(seconds)).LocalDateTime : null;

    private static string? MetadataMatch(JsonElement row) =>
        Text(row, "field") is string field ? $"{field}: {Text(row, "value")}" : null;

    private static string? LocationMatch(JsonElement row)
    {
        if (row.TryGetProperty("documentPosition", out var position) && position.ValueKind == JsonValueKind.Object
            && Number(position, "line") is long line)
        {
            string Page() => T("Seite ", "Page ") + Number(position, "page");
            string Slide() => T("Folie ", "Slide ") + Number(position, "slide");
            string Region() => T("OCR-Bereich ", "OCR region ") + Number(position, "block");
            string Paragraph() => T("Absatz ", "Paragraph ") + Number(position, "paragraph");
            var title = Text(position, "kind") switch {
                "pdfPage" => Page(),
                "pdfTextPage" => Page() + T(" · Textebene", " · Text layer"),
                "pdfOCR" => Page() + " · " + Region(),
                "imageOCR" => Region(),
                "pptxOCR" => Slide() + T(" · Bild ", " · Image ") + Text(position, "objectID") + " · " + Region(),
                "pptxParagraph" => Slide() + T(" · Objekt ", " · Object ") + Text(position, "objectID") + " · " + Paragraph(),
                "docxParagraph" or "odtParagraph" => Text(position, "part") + " · " + Paragraph(),
                "epubParagraph" => T("Kapitel ", "Chapter ") + Number(position, "chapter") + " · " + Paragraph(),
                "xlsxCell" => T("Blatt ", "Sheet ") + Text(position, "sheet") + " · " + T("Zelle ", "Cell ") + Text(position, "cell"),
                _ => null
            };
            if (title != null) return title + " · " + T("Zeile ", "Line ") + line;
        }
        return Number(row, "line")?.ToString(CultureInfo.CurrentCulture);
    }

    private static string DescribeCriterion(JsonElement row)
    {
        string? kind = Text(row, "field");
        string field = kind switch {
            "name" => T("Name", "Name"), "extension" => T("Endung", "Extension"), "relativePath" => T("Pfad", "Path"),
            "content" => T("Inhalt", "Contents"), "metadata" => T("Metadaten", "Metadata"), "size" => T("Größe", "Size"),
            "modified" => T("Geändert", "Modified"), "created" => T("Erstellt", "Created"),
            "width" => T("Breite", "Width"), "height" => T("Höhe", "Height"), _ => kind ?? ""
        };
        string? place = Text(row, "metadataField") ?? LocationMatch(row);
        string? value = Text(row, "value");
        if (kind == "content" && row.TryGetProperty("negated", out var negated) && negated.ValueKind == JsonValueKind.True)
            value = T($"ohne „{value}“", $"without \"{value}\"");
        if (row.TryGetProperty("valueTruncated", out var truncated) && truncated.ValueKind == JsonValueKind.True) value += "…";
        return place == null ? $"{field}: {value}" : $"{field} {place}: {value}";
    }

    private static string DescribeMatch(JsonElement hit)
    {
        if (hit.TryGetProperty("terms", out var terms) && terms.ValueKind == JsonValueKind.Array && terms.GetArrayLength() > 1)
        {
            var locations = terms.EnumerateArray().Select(LocationMatch).ToArray();
            if (locations.All(value => value != null)) return string.Join(", ", locations);
            var metadata = terms.EnumerateArray().Select(MetadataMatch).ToArray();
            if (metadata.All(value => value != null)) return string.Join(" | ", metadata);
        }
        string? primary = MetadataMatch(hit) ?? LocationMatch(hit);
        if (primary != null) return primary;
        if (!hit.TryGetProperty("criteriaEvidence", out var evidence) || evidence.ValueKind != JsonValueKind.Array) return "";
        var descriptions = evidence.EnumerateArray().OrderBy(row => Text(row, "field") is not ("content" or "metadata"))
            .Take(3).Select(DescribeCriterion).ToList();
        int remaining = evidence.GetArrayLength() - descriptions.Count;
        if (remaining > 0) descriptions.Add(T($"+{remaining} weitere", $"+{remaining} more"));
        return string.Join(" | ", descriptions);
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

internal static class ResultCsv
{
    internal static string Header => string.Join(",", Cell(T("Name", "Name")), Cell(T("Art", "Kind")),
        Cell(T("Größe", "Size")), Cell(T("Geändert", "Modified")), Cell(T("Pfad", "Path")));

    internal static string Row(Hit hit) => string.Join(",", Cell(hit.Name), Cell(hit.Kind),
        hit.Size?.ToString(CultureInfo.InvariantCulture) ?? "", Cell(hit.ModifiedText), Cell(hit.Path));

    private static string Cell(string text)
    {
        if (text is ['\t' or '\r' or '\n', ..] || text.TrimStart() is [var first, ..] && "=+-@".Contains(first))
            text = "'" + text;
        return "\"" + text.Replace("\"", "\"\"") + "\"";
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
