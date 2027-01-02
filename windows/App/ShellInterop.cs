using System.IO;
using System.Runtime.InteropServices;
using static Favenio.Runtime;

namespace Favenio;

internal static class ShellInterop
{
    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem
    {
        void BindToHandler();
        void GetParent();
        void GetDisplayName(uint kind, out nint name);
    }

    [ComImport, Guid("947AAB5F-0A5C-4C13-B4D6-4BF7836FC9F8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IFileOperation
    {
        // Auch unbenutzte Einträge müssen an ihrer Position in der COM-VTable bleiben.
        void Advise();
        void Unadvise();
        void SetOperationFlags(uint flags);
        void SetProgressMessage();
        void SetProgressDialog();
        void SetProperties();
        void SetOwnerWindow(nint owner);
        void ApplyPropertiesToItem();
        void ApplyPropertiesToItems();
        void RenameItem();
        void RenameItems();
        void MoveItem();
        void MoveItems();
        void CopyItem();
        void CopyItems();
        void DeleteItem(IShellItem item, IShellRecycleProgress progress);
        void DeleteItems();
        void NewItem();
        [PreserveSig] int PerformOperations();
        void GetAnyOperationsAborted([MarshalAs(UnmanagedType.Bool)] out bool aborted);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    private struct OpenAsInfo
    {
        [MarshalAs(UnmanagedType.LPWStr)] public string Path;
        public nint FileClass;
        public uint Flags;
    }

    [DllImport("shell32.dll", ExactSpelling = true, CharSet = CharSet.Unicode)]
    private static extern int SHCreateItemFromParsingName(string path, nint context, in Guid iid, out IShellItem item);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int SHGetIDListFromObject(IShellItem item, out nint pidl);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int SHOpenFolderAndSelectItems(nint pidl, uint count, nint children, uint flags);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int SHOpenWithDialog(nint owner, ref OpenAsInfo info);

    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern short GetAsyncKeyState(int key);

    [DllImport("user32.dll", ExactSpelling = true)]
    private static extern int GetSystemMetrics(int index);

    internal static bool LeftButtonDown() => GetAsyncKeyState(GetSystemMetrics(23) != 0 ? 2 : 1) < 0; // SM_SWAPBUTTON

    internal static string ExactShellPath(string path)
    {
        path = Path.TrimEndingDirectorySeparator(path.Replace('/', '\\'));
        var root = Path.GetPathRoot(path);
        // Die Shell kann Gerätepfade, Endpunkte und Endleerzeichen anders
        // auflösen als die Dateisuche. Solche Pfade nur im Kern verwenden.
        if (root == null || path.StartsWith(@"\\?\", StringComparison.Ordinal)
            || path.StartsWith(@"\\.\", StringComparison.Ordinal)
            || !Path.IsPathFullyQualified(path) || Path.GetFullPath(path) != path
            || path[root.Length..].Split('\\').Any(InvalidComponent))
            throw ShellPathError(path);
        return path;
    }

    private static bool InvalidComponent(string part)
    {
        if (part.EndsWith('.') || part.EndsWith(' ') || part.Any(char.IsControl) ||
            part.IndexOfAny([':', '*', '?', '"', '<', '>', '|']) >= 0) return true;
        var stem = part.Split('.', 2)[0].TrimEnd(' ').ToUpperInvariant();
        return stem is "CON" or "PRN" or "AUX" or "NUL" or "CONIN$" or "CONOUT$"
            || (stem.Length == 4 && (stem.StartsWith("COM", StringComparison.Ordinal) || stem.StartsWith("LPT", StringComparison.Ordinal))
                && "123456789¹²³".Contains(stem[3]));
    }

    private static IOException ShellPathError(string path) => new(T(
        "Windows kann diesen Pfad nicht verlustfrei an die Shell übergeben.",
        "Windows cannot pass this path to the shell losslessly.") + "\n\n" + path);

    private static IShellItem Item(string path)
    {
        Marshal.ThrowExceptionForHR(SHCreateItemFromParsingName(path, 0, typeof(IShellItem).GUID, out var item));
        try
        {
            item.GetDisplayName(0x80058000, out var name); // SIGDN_FILESYSPATH
            try
            {
                if (Marshal.PtrToStringUni(name) != path) throw ShellPathError(path);
            }
            finally { Marshal.FreeCoTaskMem(name); }
            return item;
        }
        catch
        {
            Marshal.ReleaseComObject(item);
            throw;
        }
    }

    internal static void Reveal(string path)
    {
        var item = Item(path);
        try
        {
            Marshal.ThrowExceptionForHR(SHGetIDListFromObject(item, out var pidl));
            try { Marshal.ThrowExceptionForHR(SHOpenFolderAndSelectItems(pidl, 0, 0, 0)); }
            finally { Marshal.FreeCoTaskMem(pidl); }
        }
        finally { Marshal.ReleaseComObject(item); }
    }

    internal static bool OpenWith(nint owner, string path)
    {
        var info = new OpenAsInfo { Path = path, Flags = 0x04 }; // OAIF_EXEC
        int result = SHOpenWithDialog(owner, ref info);
        if (result == unchecked((int)0x800704C7)) return false; // ERROR_CANCELLED
        Marshal.ThrowExceptionForHR(result);
        return true;
    }

    internal static HashSet<string> Recycle(nint owner, IEnumerable<string> paths)
    {
        var type = Type.GetTypeFromCLSID(new Guid("3AD05575-8857-4850-9277-11B85BDB8E09"), throwOnError: true)!;
        var operation = (IFileOperation)Activator.CreateInstance(type)!;
        var queued = new List<(IShellItem Item, RecycleProgress Progress)>();
        try
        {
            const uint recycleOnDelete = 0x00080000, addUndoRecord = 0x20000000;
            const uint noErrorUi = 0x0400, earlyFailure = 0x00100000;
            operation.SetOperationFlags(recycleOnDelete | addUndoRecord | noErrorUi | earlyFailure);
            operation.SetOwnerWindow(owner);
            foreach (var path in paths)
            {
                var item = Item(path);
                var progress = new RecycleProgress(path);
                queued.Add((item, progress));
                operation.DeleteItem(item, progress);
            }
            int result = operation.PerformOperations();
            operation.GetAnyOperationsAborted(out var aborted);
            var recycled = queued.Where(entry => entry.Progress.Recycled)
                .Select(entry => entry.Progress.Path).ToHashSet(StringComparer.Ordinal);
            if (result < 0 && !aborted && recycled.Count == 0) Marshal.ThrowExceptionForHR(result);
            return recycled;
        }
        finally
        {
            Marshal.ReleaseComObject(operation);
            foreach (var (item, _) in queued) Marshal.ReleaseComObject(item);
        }
    }

    [ComVisible(true), ClassInterface(ClassInterfaceType.None)]
    private sealed class RecycleProgress(string path) : IShellRecycleProgress
    {
        internal string Path { get; } = path;
        internal bool Recycled { get; private set; }

        private const int Abort = unchecked((int)0x80004004);
        public int PreDeleteItem(uint flags, nint item) => (flags & 0x80) != 0 ? 0 : Abort;
        public int PostDeleteItem(uint flags, nint item, int result, nint recycledItem)
        {
            Recycled = result >= 0 && recycledItem != 0;
            return Recycled ? 0 : Abort;
        }

        public int StartOperations() => 0;
        public int FinishOperations(int result) => 0;
        public int PreRenameItem(uint flags, nint item, nint name) => Abort;
        public int PostRenameItem(uint flags, nint item, nint name, int result, nint newItem) => Abort;
        public int PreMoveItem(uint flags, nint item, nint folder, nint name) => Abort;
        public int PostMoveItem(uint flags, nint item, nint folder, nint name, int result, nint newItem) => Abort;
        public int PreCopyItem(uint flags, nint item, nint folder, nint name) => Abort;
        public int PostCopyItem(uint flags, nint item, nint folder, nint name, int result, nint newItem) => Abort;
        public int PreNewItem(uint flags, nint folder, nint name) => Abort;
        public int PostNewItem(uint flags, nint folder, nint name, nint template, uint attributes, int result, nint newItem) => Abort;
        public int UpdateProgress(uint total, uint done) => 0;
        public int ResetTimer() => 0;
        public int PauseTimer() => 0;
        public int ResumeTimer() => 0;
    }
}

[ComVisible(true), Guid("04B0F1A7-9490-44BC-96E1-4296A31252E2"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
public interface IShellRecycleProgress
{
    [PreserveSig] int StartOperations();
    [PreserveSig] int FinishOperations(int result);
    [PreserveSig] int PreRenameItem(uint flags, nint item, nint name);
    [PreserveSig] int PostRenameItem(uint flags, nint item, nint name, int result, nint newItem);
    [PreserveSig] int PreMoveItem(uint flags, nint item, nint folder, nint name);
    [PreserveSig] int PostMoveItem(uint flags, nint item, nint folder, nint name, int result, nint newItem);
    [PreserveSig] int PreCopyItem(uint flags, nint item, nint folder, nint name);
    [PreserveSig] int PostCopyItem(uint flags, nint item, nint folder, nint name, int result, nint newItem);
    [PreserveSig] int PreDeleteItem(uint flags, nint item);
    [PreserveSig] int PostDeleteItem(uint flags, nint item, int result, nint recycledItem);
    [PreserveSig] int PreNewItem(uint flags, nint folder, nint name);
    [PreserveSig] int PostNewItem(uint flags, nint folder, nint name, nint template, uint attributes, int result, nint newItem);
    [PreserveSig] int UpdateProgress(uint total, uint done);
    [PreserveSig] int ResetTimer();
    [PreserveSig] int PauseTimer();
    [PreserveSig] int ResumeTimer();
}
