using System.Runtime.InteropServices;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;

namespace Favenio.Document;

internal sealed class ReadFailure(string reason) : Exception(reason) { }

internal static class Limits
{
    internal const int SourceBytes = 64 * 1024 * 1024;
    internal const int PageBytes = 256 * 1024;
    internal const int DocumentPages = 512;
    internal const int OcrEdge = 8192;
    internal const long OcrPixels = 12_000_000;
    internal const int OcrBlocks = 4096;
    internal const int OcrBlockBytes = 64 * 1024;
    internal const int OcrTextBytes = 1024 * 1024;
    internal const int PdfOcrDpi = 150;
    internal const int PdfOcrPages = 128;
    internal const int PdfOcrRenderedPages = 16;
    internal const int PdfOcrRenderEdge = 4096;
    internal const int PdfOcrRenderPixels = 6_000_000;
    internal const int PdfOcrTotalRenderPixels = 32_000_000;
    internal static readonly UTF8Encoding Utf8 = new(false, true);
}

internal static class Program
{
    private const int RequestLimit = 64 * 1024;
    private const int ResponseLimit = 2 * 1024 * 1024;
    private static readonly JsonSerializerOptions Json = new()
    {
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping,
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    [MTAThread]
    private static int Main(string[] args)
    {
        if (args.Length != 0)
            return 2;
        using var session = new DocumentSession();
        using var input = new BufferedStream(Console.OpenStandardInput());
        using var output = Console.OpenStandardOutput();
        var request = new byte[RequestLimit];
        try
        {
            while (true)
            {
                int length = 0;
                int next;
                while ((next = input.ReadByte()) is not (-1 or '\n'))
                {
                    if (length == request.Length - 1)
                        return 2;
                    request[length++] = (byte)next;
                }
                if (next == -1)
                    return length == 0 ? 0 : 2;
                var response = Reply(session, request.AsMemory(0, length));
                output.Write(response);
                output.WriteByte((byte)'\n');
                output.Flush();
            }
        }
        catch (IOException)
        {
            return 1;
        }
    }

    private static byte[] Reply(DocumentSession session, ReadOnlyMemory<byte> data)
    {
        string readError = "documentReadError";
        try
        {
            using var json = JsonDocument.Parse(data);
            var request = json.RootElement;
            if (request.ValueKind != JsonValueKind.Object || !request.TryGetProperty("operation", out var name) ||
                name.ValueKind != JsonValueKind.String)
                throw new ReadFailure(readError);
            var operation = name.GetString()!;
            if (operation is "image" or "ocrPage")
                readError = "ocrReadError";
            var response = session.Request(operation, request);
            response.Add("schemaVersion", 1);
            response.Add("ok", true);
            response.Add("readerFingerprint", session.ReaderFingerprint);
            var bytes = JsonSerializer.SerializeToUtf8Bytes(response, Json);
            return bytes.Length < ResponseLimit ? bytes : Error("documentLimit");
        }
        catch (ReadFailure failure)
        {
            return Error(failure.Message);
        }
        catch (Exception error) when (error is JsonException or ArgumentException or IOException or
            UnauthorizedAccessException or NotSupportedException or COMException)
        {
            return Error(readError);
        }
    }

    private static byte[] Error(string reason) => JsonSerializer.SerializeToUtf8Bytes(new { schemaVersion = 1, ok = false, reason }, Json);
}
