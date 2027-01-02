// Adaptiert aus Poor Man’s Text. Herkunft und WTFPL siehe LICENSE.PoorMansText.txt.

using System.ComponentModel;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.RegularExpressions;
using Microsoft.Win32.SafeHandles;
using static Favenio.Setup.Program;

namespace Favenio.Setup;

internal enum Removal { Removed, Changed, InUse, Unavailable }

internal static class SafePaths
{
    private sealed class UnsafePathException(string message) : IOException(message) { }

    internal static string Child(string root, string relative)
    {
        if (relative.Split('/').Any(part => !SafeName(part)))
            throw new InvalidDataException(T("Unsafe bundle path: ", "Unsicherer Paketpfad: ") + relative);
        return Path.Combine(root, relative.Replace('/', Path.DirectorySeparatorChar));
    }

    private static bool SafeName(string name)
    {
        if (name.Length is 0 or > 255 || name.EndsWith('.') || name.EndsWith(' ') ||
            name.Any(character => character < 32 || "<>:\"/\\|?*".Contains(character)))
            return false;
        string stem = name.Split('.')[0].TrimEnd().ToUpperInvariant();
        return stem is not ("CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$") &&
            !Regex.IsMatch(stem, @"\A(?:COM|LPT)[0-9¹²³]\z");
    }

    internal static void Check(string path)
    {
        string full = Path.GetFullPath(path);
        string root = Path.GetPathRoot(full)!;
        if (root.Length != 3 || root[1] != Path.VolumeSeparatorChar ||
            new DriveInfo(root).DriveType is not (DriveType.Fixed or DriveType.Removable or DriveType.Ram))
            throw new UnsafePathException(T("The user installation needs a local drive: ", "Die Benutzerinstallation benötigt ein lokales Laufwerk: ") + path);

        string cursor = root;
        foreach (string part in full[root.Length..].Split(Path.DirectorySeparatorChar, StringSplitOptions.RemoveEmptyEntries))
        {
            cursor = Path.Combine(cursor, part);
            FileAttributes attributes;
            try { attributes = File.GetAttributes(cursor); }
            catch (FileNotFoundException) { return; }
            catch (DirectoryNotFoundException) { return; }
            if ((attributes & FileAttributes.ReparsePoint) != 0)
                throw new UnsafePathException(T("Windows links and junctions are not used by setup: ", "Windows-Verweise und Junctions werden vom Setup nicht verwendet: ") + cursor);
        }
    }

    internal static void CreateDirectory(string path)
    {
        Check(path);
        Directory.CreateDirectory(path);
        Check(path);
    }

    internal static void CreateNewDirectory(string path)
    {
        Check(path);
        if (!CreateDirectoryW(path, IntPtr.Zero))
            throw new IOException(T("The setup target cannot be created: ", "Der Setup-Zielordner kann nicht erstellt werden: ") + path,
                new Win32Exception(Marshal.GetLastWin32Error()));
    }

    internal static bool IsHash(string value) => value.Length == 64 && value.All(Uri.IsHexDigit);

    internal static string Hash(string path)
    {
        Check(path);
        using var stream = File.OpenRead(path);
        return Convert.ToHexString(SHA256.HashData(stream));
    }

    internal static bool HashMatches(string path, string expected) =>
        IsHash(expected) && string.Equals(Hash(path), expected, StringComparison.OrdinalIgnoreCase);

    internal static bool IsInUse(string path)
    {
        try { Check(path); }
        catch (IOException) { return false; }
        catch (UnauthorizedAccessException) { return false; }
        using var handle = CreateFileW(path, GenericWrite, 0, IntPtr.Zero,
            OpenExisting, FileOpenReparsePoint, IntPtr.Zero);
        return handle.IsInvalid && Marshal.GetLastWin32Error() is 32 or 33 or 1224;
    }

    private static FileStream? OpenRegularFile(string path, uint access, uint share, out Removal status)
    {
        status = Removal.Unavailable;
        try { Check(path); }
        catch (UnsafePathException) { status = Removal.Changed; return null; }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }

        var handle = CreateFileW(path, access, share, IntPtr.Zero,
            OpenExisting, FileOpenReparsePoint | FileBackupSemantics, IntPtr.Zero);
        if (handle.IsInvalid)
        {
            status = Marshal.GetLastWin32Error() switch
            {
                2 or 3 => Removal.Removed,
                32 or 33 or 1224 => Removal.InUse,
                _ => Removal.Unavailable
            };
            handle.Dispose();
            return null;
        }

        try
        {
            if (!GetFileInformationByHandleEx(handle, FileAttributeTagInfo, out var attributes, 8))
                return null;
            if ((attributes.Attributes & ((uint)FileAttributes.ReparsePoint | (uint)FileAttributes.Directory |
                (uint)FileAttributes.ReadOnly)) != 0)
            {
                status = Removal.Changed;
                return null;
            }
            var stream = new FileStream(handle, FileAccess.Read);
            handle = null!; // Der Stream besitzt das Handle.
            return stream;
        }
        catch (IOException) { return null; }
        catch (UnauthorizedAccessException) { return null; }
        finally { handle?.Dispose(); }
    }

    internal static FileStream? OpenRegularFileForRead(string path, out Removal status) =>
        OpenRegularFile(path, GenericRead, ShareRead, out status);

    internal static FileStream? OpenOwnedFile(string path, string expected, out Removal status)
    {
        var stream = OpenRegularFileForRead(path, out status);
        if (stream == null) return null;
        try
        {
            if (IsHash(expected) &&
                string.Equals(Convert.ToHexString(SHA256.HashData(stream)), expected, StringComparison.OrdinalIgnoreCase))
            {
                stream.Position = 0;
                var verified = stream;
                stream = null;
                return verified;
            }
            status = Removal.Changed;
            return null;
        }
        catch (IOException) { status = Removal.Unavailable; return null; }
        catch (UnauthorizedAccessException) { status = Removal.Unavailable; return null; }
        finally { stream?.Dispose(); }
    }

    internal static Removal RemoveOwnedFile(string path, string expected, Action? afterMark = null,
        bool manager = false)
    {
        if (!IsHash(expected))
            return Removal.Changed;
        // Prüfen und zum Löschen markieren am selben Handle. Beim Manager
        // verhindert der Schreibzugriff zusätzlich einen gleichzeitigen Start.
        uint access = GenericRead | Delete | (manager ? GenericWrite : 0u);
        using var stream = OpenRegularFile(path, access, manager ? 0u : ShareRead, out var status);
        if (stream == null) return status;
        var handle = stream.SafeFileHandle;
        try
        {
            if (!string.Equals(Convert.ToHexString(SHA256.HashData(stream)), expected, StringComparison.OrdinalIgnoreCase))
                return Removal.Changed;

            uint delete = 1;
            uint length = 4;
#if SETUP_TEST
            // Den echten Fehlerpfad erst nach erfolgreicher Besitzerprüfung auslösen.
            if (manager && Environment.GetEnvironmentVariable("FAVENIO_SETUP_TEST") == "Disposition")
                length = 0;
#endif
            if (!SetFileInformationByHandle(handle, FileDispositionInfo, ref delete, length))
                return Marshal.GetLastWin32Error() is 32 or 33 or 1224 ? Removal.InUse : Removal.Unavailable;
            try
            {
                // Erst eine bestätigte Löschmarkierung erlaubt die Austragung.
#if SETUP_TEST
                if (manager) Engine.InterruptTest("ManagerMarked");
#endif
                afterMark?.Invoke();
                return Removal.Removed;
            }
            catch
            {
                delete = 0;
                if (!SetFileInformationByHandle(handle, FileDispositionInfo, ref delete, 4))
                    throw new Win32Exception(Marshal.GetLastWin32Error());
                throw;
            }
        }
        catch (IOException) { return Removal.Unavailable; }
        catch (UnauthorizedAccessException) { return Removal.Unavailable; }
    }

    private const uint GenericRead = 0x80000000;
    private const uint GenericWrite = 0x40000000;
    private const uint Delete = 0x00010000;
    private const uint ShareRead = 1;
    private const uint OpenExisting = 3;
    private const uint FileOpenReparsePoint = 0x00200000;
    private const uint FileBackupSemantics = 0x02000000;
    private const int FileAttributeTagInfo = 9;
    private const int FileDispositionInfo = 4;

    [StructLayout(LayoutKind.Sequential)]
    private struct TagInformation
    {
        public uint Attributes;
        public uint Tag;
    }

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool CreateDirectoryW(string path, IntPtr security);

    [DllImport("kernel32.dll", CharSet = CharSet.Unicode, ExactSpelling = true, SetLastError = true)]
    private static extern SafeFileHandle CreateFileW(
        string path, uint access, uint share, IntPtr security, uint creation, uint flags, IntPtr template);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool GetFileInformationByHandleEx(SafeFileHandle file, int fileInformationClass,
        out TagInformation information, uint size);

    [DllImport("kernel32.dll", SetLastError = true)]
    [return: MarshalAs(UnmanagedType.Bool)]
    private static extern bool SetFileInformationByHandle(SafeFileHandle file, int fileInformationClass,
        ref uint information, uint size);
}
