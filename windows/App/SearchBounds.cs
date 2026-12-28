using System.IO;
using System.Text.Json;
using static Favenio.Runtime;

namespace Favenio;

// Nur die Frage wird gespeichert. Der gemeinsame Kern löst Kalenderbereiche
// beim Start mit einem Bezug für alle Suchbereiche und Kriterien auf.
internal sealed record SearchBounds(string MinSize, string MaxSize, string MinWidth, string MaxWidth,
    string MinHeight, string MaxHeight, string ModifiedFrom, string ModifiedTo, string CreatedFrom,
    string CreatedTo, int ModifiedPreset, int CreatedPreset, string Zone)
{
    internal static readonly string[] Presets = ["", "today", "last7CalendarDays", "thisMonth"];
    internal static string LocalZone => TimeZoneInfo.TryConvertWindowsIdToIanaId(TimeZoneInfo.Local.Id, out var zone)
        ? zone : TimeZoneInfo.Local.Id;

    internal IEnumerable<string> Arguments()
    {
        (string Key, string Value)[] limits = [
            ("min-size", MinSize), ("max-size", MaxSize), ("min-width", MinWidth), ("max-width", MaxWidth),
            ("min-height", MinHeight), ("max-height", MaxHeight), ("modified-from", ModifiedFrom),
            ("modified-to", ModifiedTo), ("created-from", CreatedFrom), ("created-to", CreatedTo)];
        foreach (var (key, value) in limits)
        {
            if (value == null || value.Length > 128 || value.Contains('\0')) throw Invalid();
            if (value.Length > 0) yield return $"--{key}={value}";
        }
        var ranges = new Dictionary<string, object>();
        void Add(string field, int preset)
        {
            if (preset == 0) return;
            if (preset < 0 || preset >= Presets.Length || string.IsNullOrWhiteSpace(Zone) || Zone.Length > 128) throw Invalid();
            ranges[field] = new { kind = "relative", preset = Presets[preset], timeZone = Zone };
        }
        Add("modified", ModifiedPreset);
        Add("created", CreatedPreset);
        if (ranges.Count != 0)
            yield return "--date-ranges-json=" + JsonSerializer.Serialize(new { schemaVersion = 1, ranges });
    }

    private static InvalidDataException Invalid() =>
        new(T("Ungültige Filtergrenzen.", "Invalid filter bounds."));
}
