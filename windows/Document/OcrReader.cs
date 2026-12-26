using System.Runtime.InteropServices;
using Windows.Graphics.Imaging;
using Windows.Media.Ocr;
using Windows.Storage.Streams;

namespace Favenio.Document;

internal sealed record OcrBlock(int Block, string Text, double? Confidence, double[] Region);

internal sealed class OcrReader
{
    private readonly OcrEngine? engine;

    internal OcrReader()
    {
        try
        {
            engine = OcrEngine.TryCreateFromUserProfileLanguages();
        }
        catch (Exception error) when (error is COMException or InvalidOperationException or NotSupportedException or TypeInitializationException or TypeLoadException)
        {
            // Der PDF-Textleser bleibt auch ohne verfügbares OCR-Sprachmodell nutzbar.
        }
    }

    internal string LanguageTag => engine?.RecognizerLanguage.LanguageTag ?? "";
    internal uint MaxImageDimension => engine != null
        ? OcrEngine.MaxImageDimension : throw new ReadFailure("ocrHelperUnavailable");

    internal async Task<List<OcrBlock>> ImageAsync(byte[] bytes)
    {
        uint engineEdge = MaxImageDimension;
        using var bitmap = await DecodeAsync(bytes, engineEdge);
        return await RecognizeAsync(bitmap);
    }

    private static async Task<SoftwareBitmap> DecodeAsync(byte[] bytes, uint engineEdge)
    {
        try
        {
            using var stream = new InMemoryRandomAccessStream();
            using (var writer = new DataWriter(stream))
            {
                writer.WriteBytes(bytes);
                await writer.StoreAsync();
                writer.DetachStream();
            }
            stream.Seek(0);
            var decoder = await BitmapDecoder.CreateAsync(stream);
            var codec = decoder.DecoderInformation.CodecId;
            if (codec != BitmapDecoder.PngDecoderId && codec != BitmapDecoder.JpegDecoderId &&
                codec != BitmapDecoder.BmpDecoderId && codec != BitmapDecoder.TiffDecoderId &&
                codec != BitmapDecoder.GifDecoderId && codec != BitmapDecoder.HeifDecoderId)
                throw new ReadFailure("ocrDamaged");
            if (decoder.FrameCount > 1)
                throw new ReadFailure("ocrMultipleFrames");
            if (decoder.FrameCount != 1)
                throw new ReadFailure("ocrDamaged");
            uint width = decoder.OrientedPixelWidth, height = decoder.OrientedPixelHeight;
            if (width == 0 || height == 0)
                throw new ReadFailure("ocrDamaged");
            uint edge = Math.Min((uint)Limits.OcrEdge, engineEdge);
            if (width > edge || height > edge || (long)width * height > Limits.OcrPixels)
                throw new ReadFailure("ocrLimit");

            // Die Pixelgrenzen gelten bereits vor der vollständigen Decodierung.
            return await decoder.GetSoftwareBitmapAsync(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Ignore,
                new BitmapTransform(), ExifOrientationMode.RespectExifOrientation, ColorManagementMode.DoNotColorManage);
        }
        catch (Exception error) when (error is COMException or ArgumentException or NotSupportedException)
        {
            throw new ReadFailure("ocrDamaged");
        }
    }

    internal async Task<List<OcrBlock>> RenderedPageAsync(PdfRaster raster)
    {
        using var writer = new DataWriter();
        writer.WriteBytes(raster.Pixels);
        using var bitmap = SoftwareBitmap.CreateCopyFromBuffer(writer.DetachBuffer(),
            BitmapPixelFormat.Bgra8, raster.Width, raster.Height, BitmapAlphaMode.Ignore);
        return await RecognizeAsync(bitmap);
    }

    private async Task<List<OcrBlock>> RecognizeAsync(SoftwareBitmap bitmap)
    {
        if (engine == null)
            throw new ReadFailure("ocrHelperUnavailable");
        var result = await engine.RecognizeAsync(bitmap);
        var blocks = new List<OcrBlock>();
        int total = 0;
        foreach (var line in result.Lines)
        {
            var text = line.Text;
            if (string.IsNullOrWhiteSpace(text))
                continue;
            int size = Limits.Utf8.GetByteCount(text);
            if (blocks.Count == Limits.OcrBlocks || size > Limits.OcrBlockBytes || total + size > Limits.OcrTextBytes)
                throw new ReadFailure("ocrLimit");
            total += size;

            double left = bitmap.PixelWidth, right = 0, top = bitmap.PixelHeight, bottom = 0;
            foreach (var word in line.Words)
            {
                var rect = word.BoundingRect;
                left = Math.Min(left, rect.X);
                right = Math.Max(right, rect.X + rect.Width);
                top = Math.Min(top, rect.Y);
                bottom = Math.Max(bottom, rect.Y + rect.Height);
            }
            if (!double.IsFinite(left) || !double.IsFinite(right) || !double.IsFinite(top) || !double.IsFinite(bottom))
                throw new ReadFailure("ocrReadError");
            left = Math.Clamp(left, 0, bitmap.PixelWidth);
            right = Math.Clamp(right, 0, bitmap.PixelWidth);
            top = Math.Clamp(top, 0, bitmap.PixelHeight);
            bottom = Math.Clamp(bottom, 0, bitmap.PixelHeight);
            if (left >= right || top >= bottom)
                throw new ReadFailure("ocrReadError");

            double[] region =
            [
                left / bitmap.PixelWidth,
                (bitmap.PixelHeight - bottom) / bitmap.PixelHeight,
                (right - left) / bitmap.PixelWidth,
                (bottom - top) / bitmap.PixelHeight
            ];
            blocks.Add(new(blocks.Count + 1, text, null, region));
        }
        return blocks;
    }
}
