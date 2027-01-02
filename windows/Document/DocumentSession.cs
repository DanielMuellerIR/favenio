using System.Security.Cryptography;
using System.Text.Json;

namespace Favenio.Document;

internal sealed class DocumentSession : IDisposable
{
    private const string ImageReaderId = "windows-image-v1";
    private const string PdfOcrReaderId = "windows-pdf-ocr-v1";
    private readonly string pdfiumPath = Path.Combine(AppContext.BaseDirectory, PdfNative.Library);
    private OcrReader? ocr;
    private FileStream? pdfium;
    private PdfReader? pdf;
    private bool pdfLoadAttempted;
    private bool pdfInitialized;
    private string? fingerprint;

    internal string ReaderFingerprint => fingerprint ?? throw new ReadFailure("documentReadError");

    private void EnsureFingerprint(bool image)
    {
        if (fingerprint != null)
            return;
        try
        {
            using var helper = LocalFile.OpenDiskFile(typeof(DocumentSession).Assembly.Location);
            pdfium = LocalFile.OpenDiskFile(pdfiumPath);
            ocr = new OcrReader();
            // Der PDFium-Handle bleibt offen, damit die später geladene DLL
            // dieselbe Datei ist, die in den Reader-Fingerprint eingeht.
            var identity = JsonSerializer.SerializeToUtf8Bytes(new[]
            {
                "favenio-windows-document-v1",
                LocalFile.HashComponent(helper),
                LocalFile.HashComponent(pdfium),
                Environment.OSVersion.Version.ToString(),
                ocr.LanguageTag
            });
            fingerprint = Convert.ToHexStringLower(SHA256.HashData(identity));
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or ReadFailure)
        {
            pdfium?.Dispose();
            pdfium = null;
            throw new ReadFailure(image ? "ocrHelperUnavailable" : "documentHelperUnavailable");
        }
    }

    private void EnsurePdfium()
    {
        if (!pdfLoadAttempted)
        {
            pdfLoadAttempted = true;
            PdfNative.Initialize(pdfiumPath);
            pdfInitialized = true;
        }
        if (!pdfInitialized)
            throw new ReadFailure("documentHelperUnavailable");
    }

    internal Dictionary<string, object?> Request(string operation, JsonElement request)
    {
        EnsureFingerprint(operation is "image" or "previewImage");
        switch (operation)
        {
            case "close":
                ClosePdf();
                return [];
            case "open":
                ClosePdf();
                EnsurePdfium();
                pdf = new PdfReader(LocalFile.ReadSnapshot(GetPath(request), image: false));
                return new() { ["pageCount"] = pdf.PageCount, ["pdfOCRCapability"] = 1 };
            case "image":
                ClosePdf();
                var blocks = ocr!.ImageAsync(LocalFile.ReadSnapshot(GetPath(request), image: true)).GetAwaiter().GetResult();
                return new() { ["reader"] = ImageReaderId, ["blocks"] = blocks };
            case "previewImage":
                ClosePdf();
                string image = ocr!.PreviewImageAsync(LocalFile.ReadSnapshot(GetPath(request), image: true)).GetAwaiter().GetResult();
                return new() { ["image"] = image };
            case "previewPage":
                int page = GetIndex(request);
                var preview = pdf!.Render(page, ocr!.MaxImageDimension);
                return new() { ["page"] = page + 1, ["image"] = OcrReader.PreviewPageAsync(preview).GetAwaiter().GetResult() };
            case "page":
                int index = GetIndex(request);
                return new() { ["page"] = index + 1, ["text"] = pdf!.Text(index) };
            case "ocrPage":
                int ocrIndex = GetIndex(request);
                var raster = pdf!.Render(ocrIndex, ocr!.MaxImageDimension);
                var ocrBlocks = ocr.RenderedPageAsync(raster).GetAwaiter().GetResult();
                return new() { ["reader"] = PdfOcrReaderId, ["page"] = ocrIndex + 1, ["blocks"] = ocrBlocks };
            default:
                throw new ReadFailure("documentReadError");
        }
    }

    private static string GetPath(JsonElement request) =>
        request.TryGetProperty("path", out var path) && path.ValueKind == JsonValueKind.String
            ? path.GetString()! : throw new ReadFailure("documentReadError");

    private int GetIndex(JsonElement request) =>
        pdf != null && request.TryGetProperty("index", out var value) && value.ValueKind == JsonValueKind.Number &&
        value.TryGetInt32(out int index) && index >= 0 && index < Math.Min(pdf.PageCount, Limits.DocumentPages)
            ? index : throw new ReadFailure("documentDamaged");

    private void ClosePdf()
    {
        pdf?.Dispose();
        pdf = null;
    }

    public void Dispose()
    {
        ClosePdf();
        if (pdfLoadAttempted)
            PdfNative.Destroy();
        pdfium?.Dispose();
    }
}
