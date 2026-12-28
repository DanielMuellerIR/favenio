using System.Reflection;
using System.Resources;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using Favenio;

static void Check(bool success, string scenario)
{
    if (!success) throw new InvalidOperationException(scenario);
}

static Hit HitAt(string path, bool folder = false, string[]? members = null, byte[][]? memberBytes = null)
{
    members ??= [];
    var hit = new {
        path = string.Join("!/", members.Prepend(path)),
        filesystemPath = path,
        filesystemPathBytes = Convert.ToBase64String(Encoding.UTF8.GetBytes(path)),
        archiveMembers = members,
        archiveMemberBytes = (memberBytes ?? members.Select(Encoding.UTF8.GetBytes).ToArray()).Select(Convert.ToBase64String),
        isDirectory = folder
    };
    string raw = JsonSerializer.Serialize(new { type = "hitV2", schemaVersion = 2, hit });
    using var row = JsonDocument.Parse(raw);
    return new Hit(raw, row.RootElement.GetProperty("hit"));
}

static ResultExcerpt? Excerpt(string text, string? contentForProof = null, int start = 2, int length = 2, bool context = false)
{
    string proof = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(contentForProof ?? text))).ToLowerInvariant();
    string json = JsonSerializer.Serialize(new {
        line = 2, text, label = "match", excerptSHA256 = proof, positionBinding = "excerptUTF16",
        location = start, length, query = new { pattern = "é" }, truncated = true
    });
    using var row = JsonDocument.Parse(json);
    return ResultExcerpt.Read(row.RootElement, context);
}

if (args is ["--verify-bundle-fonts", string bundle, string source])
{
    using var manifest = JsonDocument.Parse(File.ReadAllText(source));
    var fonts = manifest.RootElement.GetProperty("files").EnumerateObject()
        .Where(entry => entry.Name.EndsWith(".otf", StringComparison.Ordinal))
        .ToDictionary(entry => $"fonts/{entry.Name}", entry => entry.Value, StringComparer.OrdinalIgnoreCase);
    Check(fonts.Count > 0, "Der Geist-Quellnachweis enthält keine Schriften.");
    var assembly = Assembly.LoadFile(Path.GetFullPath(Path.Combine(bundle, "Favenio.dll")));
    using var resources = assembly.GetManifestResourceStream($"{assembly.GetName().Name}.g.resources")
        ?? throw new InvalidOperationException("WPF-Ressourcen im Paket fehlen.");
    using var reader = new ResourceReader(resources);
    var entries = reader.GetEnumerator();
    while (entries.MoveNext())
    {
        string name = (string)entries.Key;
        if (!name.StartsWith("fonts/", StringComparison.OrdinalIgnoreCase) || !name.EndsWith(".otf", StringComparison.OrdinalIgnoreCase))
            continue;
        Check(fonts.Remove(name, out var expected), $"Nicht dokumentierte Schrift im Paket: {name}");
        using var font = entries.Value as Stream
            ?? throw new InvalidOperationException($"Schriftressource ist kein Datenstrom: {name}");
        Check(font.Length == expected.GetProperty("bytes").GetInt64(), $"Abweichende Schriftgröße: {name}");
        Check(Convert.ToHexString(SHA256.HashData(font)).Equals(
            expected.GetProperty("sha256").GetString(), StringComparison.OrdinalIgnoreCase),
            $"Abweichende Schriftdaten: {name}");
    }
    Check(fonts.Count == 0, $"Dokumentierte Schriften fehlen: {string.Join(", ", fonts.Keys)}");
    Console.WriteLine("BUNDLE FONTS OK");
    return;
}

string parent = Path.GetFullPath("ResultTests");
var first = HitAt(Path.Combine(parent, "a.PDF"));
var second = HitAt(Path.Combine(parent, "b.pdf"));
var folder = HitAt(Path.Combine(parent, "sub.pdf"), folder: true);
Check(ResultGroupKey.From(first, ResultGrouping.Folder) == ResultGroupKey.From(second, ResultGrouping.Folder),
    "Dateien desselben Ordners gehören in dieselbe Gruppe.");
Check(ResultGroupKey.From(first, ResultGrouping.Folder).Label == parent, "Der physische Elternpfad erscheint in der Übersicht.");
Check(ResultGroupKey.From(first, ResultGrouping.Extension) == ResultGroupKey.From(second, ResultGrouping.Extension),
    "Groß- und Kleinschreibung teilen eine Endungsgruppe.");
Check(ResultGroupKey.From(first, ResultGrouping.Extension) != ResultGroupKey.From(folder, ResultGrouping.Extension),
    "Ordner mit Punkt im Namen haben eine eigene Gruppe.");
var outer = Path.Combine(parent, "archiv.zip");
var firstArchive = HitAt(outer, members: ["folder�/one.txt"], memberBytes: [[.. "folder"u8, 255, .. "/one.txt"u8]]);
var secondArchive = HitAt(outer, members: ["folder�/one.txt"], memberBytes: [[.. "folder"u8, 254, .. "/one.txt"u8]]);
var a = ResultGroupKey.From(firstArchive, ResultGrouping.Folder);
var b = ResultGroupKey.From(secondArchive, ResultGrouping.Folder);
Check(a.Label == b.Label && a.Identity != b.Identity, "Gleich angezeigte Archivordner bleiben bytegenau getrennt.");
Check(ResultGroupKey.From(firstArchive, ResultGrouping.Archive) == ResultGroupKey.From(secondArchive, ResultGrouping.Archive),
    "Quellarchive gruppieren unabhängig vom Archivpfad des Treffers.");
var nested = HitAt(outer, members: ["inner.zip", "dir!/one.txt"]);
var single = HitAt(outer, members: ["inner.zip!/dir!/one.txt"]);
Check(nested.Path == single.Path && ResultGroupKey.From(nested, ResultGrouping.Folder) != ResultGroupKey.From(single, ResultGrouping.Folder),
    "Die Anzeige mit !/ bestimmt keine Archivstufe.");
var literalBackslash = HitAt(outer, members: ["letter.pdf\\suffix"]);
Check(literalBackslash.Name == @"letter.pdf\suffix" && literalBackslash.FolderText == outer + "!",
    "Name und Ordneranzeige behalten den Rückstrich im Archivmitglied.");
Check(ResultCsv.Row(literalBackslash).StartsWith("\"letter.pdf\\suffix\",", StringComparison.Ordinal),
    "CSV exportiert den vollständigen Archivnamen.");
Check(ResultGroupKey.From(literalBackslash, ResultGrouping.Extension).Label == ".pdf\\suffix",
    "Nur der Schrägstrich trennt Segmente eines Archivnamens.");

string text = "😀e\u0301";
Check(Excerpt(text) is { Location: 2, Length: 2, Reloadable: true } match && match.Text == text,
    "Vorschaubereiche zählen UTF-16-Codeeinheiten und bewahren die Originalschreibweise.");
Check(Excerpt(text, start: 1, length: 1) is { Location: null }, "Dekodierte Ersatzbereiche markieren kein halbes Surrogatpaar.");
Check(Excerpt(text, contentForProof: "anderer Text") == null, "Veränderte Originalausschnitte bleiben ausgeblendet.");
Check(Excerpt(text, context: true) is { Location: null, SuffixTruncated: true }, "Kontextgrenzen werden als solche angezeigt.");
Check(Excerpt(new string('e', 257)) == null, "Überlange Ausschnitte werden verworfen.");
Console.WriteLine("RESULT TESTS OK");
