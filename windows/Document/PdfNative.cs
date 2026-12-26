// Adapted from Poor Man's Text, Copyright (C) 2026 Daniel Müller, WTFPL v2.
// https://github.com/DanielMuellerIR/poormans_text/blob/main/LICENSE

using System.Runtime.InteropServices;

namespace Favenio.Document;

internal static class PdfNative
{
    internal const string Library = "pdfium.dll";
    private static IntPtr module;
    private static bool initialized;

    static PdfNative()
    {
        NativeLibrary.SetDllImportResolver(typeof(PdfNative).Assembly, (name, _, _) =>
            name == Library && module != IntPtr.Zero
                ? module : throw new DllNotFoundException(name));
    }

    internal static void Initialize(string path)
    {
        if (initialized)
            return;
        try
        {
            // Der absolute Pfad bindet P/Invoke an genau die DLL aus dem Fingerprint.
            module = NativeLibrary.Load(path, typeof(PdfNative).Assembly,
                DllImportSearchPath.UseDllDirectoryForDependencies | DllImportSearchPath.System32);
            FPDF_InitLibrary();
            try
            {
                const uint machineTimeAccess = 0;
                FPDF_SetSandBoxPolicy(machineTimeAccess, 0);
                initialized = true;
            }
            catch
            {
                FPDF_DestroyLibrary();
                throw;
            }
        }
        catch (Exception error) when (error is DllNotFoundException or EntryPointNotFoundException or BadImageFormatException)
        {
            throw new ReadFailure("documentHelperUnavailable");
        }
    }

    internal static void Destroy()
    {
        if (initialized)
        {
            FPDF_DestroyLibrary();
            initialized = false;
        }
        if (module != IntPtr.Zero)
        {
            NativeLibrary.Free(module);
            module = IntPtr.Zero;
        }
    }

    [DllImport(Library, ExactSpelling = true)]
    private static extern void FPDF_InitLibrary();
    [DllImport(Library, ExactSpelling = true)]
    private static extern void FPDF_DestroyLibrary();
    [DllImport(Library, ExactSpelling = true)]
    private static extern void FPDF_SetSandBoxPolicy(uint policy, int enable);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDF_LoadMemDocument64(IntPtr buffer, nuint size, IntPtr password);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern uint FPDF_GetLastError();
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDF_GetSecurityHandlerRevision(IntPtr document);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_CloseDocument(IntPtr document);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDF_GetPageCount(IntPtr document);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDF_LoadPage(IntPtr document, int index);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_ClosePage(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern float FPDF_GetPageWidthF(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern float FPDF_GetPageHeightF(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFText_LoadPage(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDFText_ClosePage(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFText_CountChars(IntPtr page);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern unsafe int FPDFText_GetText(IntPtr textPage, int index, int count, char* output);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern IntPtr FPDFBitmap_CreateEx(int width, int height, int format, IntPtr buffer, int stride);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern int FPDFBitmap_FillRect(IntPtr bitmap, int left, int top, int width, int height, uint color);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDF_RenderPageBitmap(IntPtr bitmap, IntPtr page, int x, int y, int width, int height,
        int rotation, int flags);
    [DllImport(Library, ExactSpelling = true)]
    internal static extern void FPDFBitmap_Destroy(IntPtr bitmap);
}
