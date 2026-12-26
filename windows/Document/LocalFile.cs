using System.Runtime.InteropServices;
using System.Security.Cryptography;
using Microsoft.Win32.SafeHandles;

namespace Favenio.Document;

internal static class LocalFile
{
    private const uint FileTypeDisk = 1;

    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    [DllImport("kernel32.dll", ExactSpelling = true)]
    private static extern uint GetFileType(SafeFileHandle file);

    internal static FileStream OpenDiskFile(string path, string failure = "documentReadError")
    {
        if (!IsFilePath(path))
            throw new ReadFailure(failure);
        var source = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read, 65536, FileOptions.SequentialScan);
        if (GetFileType(source.SafeFileHandle) == FileTypeDisk)
            return source;
        source.Dispose();
        throw new ReadFailure(failure);
    }

    private static bool IsFilePath(string path)
    {
        // Absolute normale und erweiterte Win32-Dateipfade sowie UNC-Freigaben.
        // Geräte, Pipes und alternative Datenströme sind keine Quelldateien.
        if (path.StartsWith(@"\\?\", StringComparison.Ordinal))
        {
            path = path[4..];
            if (path.StartsWith(@"UNC\", StringComparison.OrdinalIgnoreCase))
                path = @"\\" + path[4..];
        }

        if (path.Length >= 4 && char.IsAsciiLetter(path[0]) && path[1] == ':' &&
            path[2] is '\\' or '/' && !path.AsSpan(2).Contains(':'))
            return true;
        if (!path.StartsWith(@"\\", StringComparison.Ordinal) || path.Contains(':'))
            return false;
        var components = path[2..].Split(['\\', '/'], 3);
        return components.Length == 3 && components.All(part => part.Length > 0) &&
            components[0] is not ("." or "?") &&
            !components[1].Equals("pipe", StringComparison.OrdinalIgnoreCase) &&
            !components[1].Equals("mailslot", StringComparison.OrdinalIgnoreCase) &&
            !components[1].Equals("IPC$", StringComparison.OrdinalIgnoreCase);
    }

    internal static byte[] ReadSnapshot(string path, bool image)
    {
        using var source = OpenDiskFile(path, image ? "ocrReadError" : "documentReadError");
        long length = source.Length;
        if (length == 0)
            throw new ReadFailure(image ? "ocrDamaged" : "documentDamaged");
        if (length > Limits.SourceBytes)
            throw new ReadFailure(image ? "ocrLimit" : "documentLimit");

        // Der Leser erhält eine Momentaufnahme. Das Windows-Handle schließt
        // Schreiber und Austausch während des Lesens aus.
        var data = new byte[(int)length];
        source.ReadExactly(data);
        if (source.ReadByte() != -1)
            throw new ReadFailure(image ? "ocrReadError" : "documentReadError");
        return data;
    }

    internal static string HashComponent(FileStream file)
    {
        if (file.Length is <= 0 or > 128 * 1024 * 1024)
            throw new ReadFailure("documentReadError");
        return Convert.ToHexStringLower(SHA256.HashData(file));
    }
}
