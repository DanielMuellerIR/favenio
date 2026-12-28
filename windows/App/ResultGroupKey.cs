using System.Text;
using System.Text.Json.Nodes;
using static Favenio.Runtime;

namespace Favenio;

internal enum ResultGrouping { None, Folder, Extension, Archive }

internal readonly record struct ResultGroupKey(string Identity, string Label)
{
    private static readonly UTF8Encoding StrictUtf8 = new(false, true);

    internal static ResultGroupKey From(Hit hit, ResultGrouping mode)
    {
        if (mode == ResultGrouping.Extension)
            return Extension(hit);
        if (mode == ResultGrouping.Archive && !hit.Archived)
            return new("outside", T("Außerhalb von Archiven", "Outside archives"));

        var identity = hit.Identity();
        string? outer = (string?)identity["filesystemPathBytes"];
        byte[] path = Bytes(outer, hit.DiskPath);
        if (mode == ResultGrouping.Archive)
            return new(Convert.ToBase64String(path), hit.DiskPath);
        if (!hit.Archived)
        {
            var display = System.IO.Path.TrimEndingDirectorySeparator(hit.DiskPath);
            var parent = System.IO.Path.GetDirectoryName(display) ?? display;
            // Die UTF-8-Länge der Wurzel gilt auch für Pfade mit ungültigen
            // Unicode-Folgen im letzten Segment des Rohpfads.
            int rootLength = Math.Min(path.Length, Encoding.UTF8.GetByteCount(System.IO.Path.GetPathRoot(hit.DiskPath) ?? ""));
            ReadOnlySpan<byte> leaf = path;
            while (leaf.Length > rootLength && IsPathSeparator(leaf[^1])) leaf = leaf[..^1];
            int separator = leaf.LastIndexOfAny((byte)'\\', (byte)'/');
            return new("disk:" + Convert.ToBase64String(leaf[..Math.Max(rootLength, separator)]), parent);
        }

        JsonArray members = identity["archiveMembers"]!.AsArray();
        var encoded = identity["archiveMemberBytes"] as JsonArray;
        var key = new List<string> { Convert.ToBase64String(path) };
        var labels = new List<string> { hit.DiskPath };
        for (int i = 0; i < members.Count - 1; i++)
        {
            string member = (string?)members[i] ?? "";
            key.Add(Convert.ToBase64String(Bytes((string?)encoded?[i], member)));
            labels.Add(member);
        }
        string last = (string?)members[^1] ?? "";
        ReadOnlySpan<byte> archiveLeaf = Bytes((string?)encoded?[^1], last);
        while (!archiveLeaf.IsEmpty && archiveLeaf[^1] == (byte)'/') archiveLeaf = archiveLeaf[..^1];
        int slash = archiveLeaf.LastIndexOf((byte)'/');
        ReadOnlySpan<byte> archiveParent = slash < 0 ? [] : archiveLeaf[..slash];
        key.Add(Convert.ToBase64String(archiveParent));
        if (!archiveParent.IsEmpty) labels.Add(Encoding.UTF8.GetString(archiveParent));
        // Base64 enthält keinen Doppelpunkt. Jede Archivstufe bleibt eindeutig.
        return new("archive:" + string.Join(":", key), string.Join(" → ", labels));
    }

    private static ResultGroupKey Extension(Hit hit)
    {
        if (hit.IsFolder) return new("folder", T("Ordner", "Folders"));
        byte[] path;
        if (hit.Archived)
        {
            var identity = hit.Identity();
            string member = (string?)identity["archiveMembers"]!.AsArray()[^1] ?? "";
            var members = identity["archiveMemberBytes"] as JsonArray;
            path = Bytes((string?)members?[^1], member);
        }
        else if (hit.ExactPath) path = Encoding.UTF8.GetBytes(hit.Name);
        else path = Bytes((string?)hit.Identity()["filesystemPathBytes"], hit.DiskPath);

        ReadOnlySpan<byte> leaf = path;
        if (hit.Archived) leaf = leaf[(leaf.LastIndexOf((byte)'/') + 1)..];
        else leaf = leaf[(leaf.LastIndexOfAny((byte)'\\', (byte)'/') + 1)..];
        int dot = leaf.LastIndexOf((byte)'.');
        if (dot <= 0 || dot == leaf.Length - 1) return new("none", T("Ohne Endung", "No extension"));
        byte[] extension;
        try { extension = Encoding.UTF8.GetBytes(StrictUtf8.GetString(leaf[dot..]).ToLowerInvariant()); }
        catch (DecoderFallbackException)
        {
            extension = leaf[dot..].ToArray();
            for (int i = 0; i < extension.Length; i++)
                if (extension[i] is >= (byte)'A' and <= (byte)'Z') extension[i] += (byte)('a' - 'A');
        }
        return new(Convert.ToBase64String(extension), Encoding.UTF8.GetString(extension));
    }

    private static byte[] Bytes(string? encoded, string display) =>
        encoded == null ? Encoding.UTF8.GetBytes(display) : Convert.FromBase64String(encoded);

    private static bool IsPathSeparator(byte value) => value is (byte)'/' or (byte)'\\';
}
