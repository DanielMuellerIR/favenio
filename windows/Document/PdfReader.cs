// Adapted from Poor Man's Text, Copyright (C) 2026 Daniel Müller, WTFPL v2.
// https://github.com/DanielMuellerIR/poormans_text/blob/main/LICENSE

using System.Runtime.InteropServices;

namespace Favenio.Document;

internal sealed record PdfRaster(int Width, int Height, byte[] Pixels);

internal sealed class PdfReader : IDisposable
{
    private GCHandle bytesPin;
    private IntPtr document;
    private int renderedPages;
    private int renderedPixels;

    internal int PageCount { get; }

    internal PdfReader(byte[] bytes)
    {
        if (bytes.AsSpan(0, Math.Min(bytes.Length, 1024)).IndexOf("%PDF-"u8) < 0)
            throw new ReadFailure("documentDamaged");
        bytesPin = GCHandle.Alloc(bytes, GCHandleType.Pinned);
        try
        {
            document = PdfNative.FPDF_LoadMemDocument64(bytesPin.AddrOfPinnedObject(), (nuint)bytes.Length, IntPtr.Zero);
            if (document == IntPtr.Zero)
                throw new ReadFailure(PdfNative.FPDF_GetLastError() == 4 ? "documentEncrypted" : "documentDamaged");
            if (PdfNative.FPDF_GetSecurityHandlerRevision(document) >= 0)
                throw new ReadFailure("documentEncrypted");
            PageCount = PdfNative.FPDF_GetPageCount(document);
            if (PageCount is <= 0 or > 10_000_000)
                throw new ReadFailure("documentDamaged");
        }
        catch
        {
            Dispose();
            throw;
        }
    }

    private IntPtr LoadPage(int index)
    {
        if (index < 0 || index >= PageCount || index >= Limits.DocumentPages)
            throw new ReadFailure("documentDamaged");
        var page = PdfNative.FPDF_LoadPage(document, index);
        return page != IntPtr.Zero ? page : throw new ReadFailure("documentDamaged");
    }

    internal unsafe string Text(int index)
    {
        var page = LoadPage(index);
        try
        {
            var textPage = PdfNative.FPDFText_LoadPage(page);
            if (textPage == IntPtr.Zero)
                throw new ReadFailure("documentDamaged");
            try
            {
                int count = PdfNative.FPDFText_CountChars(textPage);
                if (count < 0)
                    throw new ReadFailure("documentDamaged");
                if (count == 0)
                    return "";
                if (count > Limits.PageBytes)
                    throw new ReadFailure("documentLimit");

                var utf16 = new char[2 * count + 1];
                int written;
                fixed (char* buffer = utf16)
                    written = PdfNative.FPDFText_GetText(textPage, 0, count, buffer);
                if (written <= 0 || written > utf16.Length || utf16[written - 1] != '\0')
                    throw new ReadFailure("documentDamaged");
                var text = new string(utf16, 0, written - 1).Replace("\r\n", "\n").Replace('\r', '\n');
                if (Limits.Utf8.GetByteCount(text) > Limits.PageBytes)
                    throw new ReadFailure("documentLimit");
                return text;
            }
            finally
            {
                PdfNative.FPDFText_ClosePage(textPage);
            }
        }
        finally
        {
            PdfNative.FPDF_ClosePage(page);
        }
    }

    internal unsafe PdfRaster Render(int index, uint engineEdge)
    {
        if (index >= Limits.PdfOcrPages || renderedPages >= Limits.PdfOcrRenderedPages)
            throw new ReadFailure("pdfOCRLimit");
        var page = LoadPage(index);
        try
        {
            // PDFium liefert die Größe der gedrehten und zugeschnittenen Seite.
            double width = Math.Ceiling((double)PdfNative.FPDF_GetPageWidthF(page) * Limits.PdfOcrDpi / 72);
            double height = Math.Ceiling((double)PdfNative.FPDF_GetPageHeightF(page) * Limits.PdfOcrDpi / 72);
            double edge = Math.Min((uint)Limits.PdfOcrRenderEdge, engineEdge);
            if (!double.IsFinite(width) || !double.IsFinite(height) || width <= 0 || height <= 0)
                throw new ReadFailure("documentDamaged");
            if (width > edge || height > edge || width * height > Limits.PdfOcrRenderPixels ||
                renderedPixels + width * height > Limits.PdfOcrTotalRenderPixels)
                throw new ReadFailure("pdfOCRLimit");

            int w = (int)width, h = (int)height;
            var pixels = new byte[w * h * 4];
            fixed (byte* pointer = pixels)
            {
                const int bgrx = 3;
                var bitmap = PdfNative.FPDFBitmap_CreateEx(w, h, bgrx, (IntPtr)pointer, w * 4);
                if (bitmap == IntPtr.Zero)
                    throw new ReadFailure("ocrDamaged");
                try
                {
                    if (PdfNative.FPDFBitmap_FillRect(bitmap, 0, 0, w, h, 0xffffffff) == 0)
                        throw new ReadFailure("ocrDamaged");

                    // Nur Seiteninhalt, ohne Formularumgebung oder Aktionen.
                    const int limitedImageCache = 0x200;
                    const int printing = 0x800;
                    PdfNative.FPDF_RenderPageBitmap(bitmap, page, 0, 0, w, h, 0, limitedImageCache | printing);
                }
                finally
                {
                    PdfNative.FPDFBitmap_Destroy(bitmap);
                }
            }
            renderedPages++;
            renderedPixels += w * h;
            return new(w, h, pixels);
        }
        finally
        {
            PdfNative.FPDF_ClosePage(page);
        }
    }

    public void Dispose()
    {
        if (document != IntPtr.Zero)
        {
            PdfNative.FPDF_CloseDocument(document);
            document = IntPtr.Zero;
        }
        if (bytesPin.IsAllocated)
            bytesPin.Free();
    }
}
