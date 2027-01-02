using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using static Favenio.Runtime;

namespace Favenio;

internal sealed record VisualEvidence(double X, double Y, double Width, double Height, int? Page, string Fingerprint);

internal sealed record ResultExcerpt(int Line, string Text, string Label, string Position, int? Location, int Length,
    bool PrefixTruncated, bool SuffixTruncated, bool Reloadable, VisualEvidence? Visual = null)
{
    internal static ResultExcerpt? Read(JsonElement element, bool context = false)
    {
        if (element.ValueKind != JsonValueKind.Object || !Number(element, "line", out int line) || line < 1)
            return null;
        string? text = String(element, "text");
        string? checksum = String(element, "excerptSHA256");
        if (text == null || text.Length > 512 || text.EnumerateRunes().Count() > 256 || checksum == null ||
            !Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text))).Equals(checksum, StringComparison.OrdinalIgnoreCase))
            return null;

        int start = 0, length = 0;
        bool marked = !context && String(element, "positionBinding") == "excerptUTF16" &&
            Number(element, "location", out start) && Number(element, "length", out length) &&
            start >= 0 && start <= text.Length && length >= 0 && length <= text.Length - start &&
            !SplitsSurrogate(text, start) && !SplitsSurrogate(text, start + length);
        return new(line, text, String(element, "label") ?? "", DisplayPosition(element, line), marked ? start : null,
            marked ? length : 0, Flag(element, "prefixTruncated"),
            Flag(element, context ? "truncated" : "suffixTruncated"),
            element.TryGetProperty("query", out var query) && query.ValueKind == JsonValueKind.Object,
            context ? null : ReadVisualEvidence(element));
    }

    private static VisualEvidence? ReadVisualEvidence(JsonElement element)
    {
        if (!element.TryGetProperty("documentPosition", out var position) || position.ValueKind != JsonValueKind.Object ||
            String(position, "kind") is not ("imageOCR" or "pdfOCR") ||
            String(position, "readerFingerprint") is not { Length: 64 } fingerprint ||
            !position.TryGetProperty("region", out var region) || region.ValueKind != JsonValueKind.Array || region.GetArrayLength() != 4)
            return null;
        int? page = null;
        if (String(position, "kind") == "pdfOCR")
        {
            if (!Number(position, "page", out var number) || number is < 1 or > 128) return null;
            page = number;
        }
        var edges = region.EnumerateArray().Select(value => value.ValueKind == JsonValueKind.Number && value.TryGetDouble(out double edge)
            ? edge : double.NaN).ToArray();
        var (x, y, width, height) = (edges[0], edges[1], edges[2], edges[3]);
        return edges.All(edge => double.IsFinite(edge) && edge >= 0 && edge <= 1) && width > 0 && height > 0 &&
            x + width <= 1.00001 && y + height <= 1.00001 ? new(x, y, width, height, page, fingerprint) : null;
    }

    private static bool SplitsSurrogate(string text, int offset) =>
        offset > 0 && offset < text.Length && char.IsHighSurrogate(text[offset - 1]) && char.IsLowSurrogate(text[offset]);

    private static string DisplayPosition(JsonElement element, int line)
    {
        string location = T($"Zeile {line}", $"Line {line}");
        if (!element.TryGetProperty("documentPosition", out var position) || position.ValueKind != JsonValueKind.Object)
            return location;
        string? kind = String(position, "kind");
        if (Number(position, "page", out var page)) location = T($"Seite {page}, {location}", $"Page {page}, {location}");
        else if (Number(position, "slide", out var slide)) location = T($"Folie {slide}, {location}", $"Slide {slide}, {location}");
        else if (Number(position, "chapter", out var chapter)) location = T($"Kapitel {chapter}, {location}", $"Chapter {chapter}, {location}");
        else if (String(position, "sheet") is string sheet && String(position, "cell") is string cell)
            location = $"{sheet} {cell}, {location}";
        if (Number(position, "paragraph", out var paragraph))
            location += T($" · Absatz {paragraph}", $" · Paragraph {paragraph}");
        if (kind is "imageOCR" or "pdfOCR" or "pptxOCR")
            location += T(" · Erkannter Text", " · Recognized text");
        return location;
    }

    internal static string? String(JsonElement element, string property) =>
        element.TryGetProperty(property, out var value) && value.ValueKind == JsonValueKind.String ? value.GetString() : null;

    internal static bool Number(JsonElement element, string property, out int number)
    {
        number = 0;
        return element.TryGetProperty(property, out var value) && value.ValueKind == JsonValueKind.Number && value.TryGetInt32(out number);
    }

    private static bool Flag(JsonElement element, string property) =>
        element.TryGetProperty(property, out var value) && value.ValueKind == JsonValueKind.True;
}
