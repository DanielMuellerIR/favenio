using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Shapes;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private Button visualEvidenceButton = null!;
    private CancellationTokenSource? visualEvidenceRequest;

    private void SetupVisualEvidenceButton()
    {
        visualEvidenceButton = PreviewButton(T("Bildbereich…", "Image region…"), OpenVisualEvidence);
        AutomationProperties.SetAutomationId(visualEvidenceButton, "VisualOcrRegion");
    }

    private void CancelVisualEvidence()
    {
        var previous = visualEvidenceRequest;
        visualEvidenceRequest = null;
        if (previous == null) return;
        previous.Cancel();
        if (previewReady && !lifetime.IsCancellationRequested) UpdatePreviewControls();
    }

    private async Task OpenVisualEvidence()
    {
        if (IsRecordedSearch || previewChanged || previewHit is not { ExactPath: true } hit ||
            previewExcerpt is not { Visual: { } evidence } excerpt || visualEvidenceRequest != null) return;
        using var request = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        request.CancelAfter(TimeSpan.FromSeconds(8));
        visualEvidenceRequest = request;
        UpdatePreviewControls();
        try
        {
            using var work = new PreviewFolder(this);
            using var line = JsonDocument.Parse(hit.Raw);
            string input = JsonSerializer.Serialize(new { hit = line.RootElement.GetProperty("hit"),
                fingerprint = evidence.Fingerprint, page = evidence.Page });
            string answer = await FileActionRequest("visual-preview", work.Path, input, true, request.Token, 2 * 1024 * 1024);
            if (request.IsCancellationRequested || visualEvidenceRequest != request || hit != previewHit || excerpt != previewExcerpt) return;
            using var json = JsonDocument.Parse(answer);
            byte[] data = json.RootElement.GetProperty("image").GetBytesFromBase64();
            using var stream = new MemoryStream(data, writable: false);
            var decoder = new JpegBitmapDecoder(stream, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad);
            var bitmap = decoder.Frames.Single();
            if (bitmap.PixelWidth is < 1 or > 900 || bitmap.PixelHeight is < 1 or > 900)
                throw new InvalidDataException(T("Ungültige Bildgröße.", "Invalid image size."));
            ShowVisualEvidence(hit, evidence, bitmap);
        }
        catch (Exception ex)
        {
            if (!lifetime.IsCancellationRequested && visualEvidenceRequest == request && hit == previewHit && excerpt == previewExcerpt)
                previewStatus = ex is OperationCanceledException ? T("Zeitgrenze des Bildbereichs erreicht.", "Image region timed out.") :
                    ex.Message.Length == 0 ? T("Bildbereich nicht verfügbar.", "Image region unavailable.") : ex.Message;
        }
        finally
        {
            if (visualEvidenceRequest == request)
            {
                visualEvidenceRequest = null;
                if (!lifetime.IsCancellationRequested) UpdatePreviewControls();
            }
        }
    }

    private void ShowVisualEvidence(Hit hit, VisualEvidence region, BitmapSource image)
    {
        string location = region.Page is int page ? T($"Seite {page}", $"Page {page}") : T("Bild", "Image");
        var dialog = new Window { Owner = this, Title = location + " · " + hit.Name, Width = 690, Height = 680,
            MinWidth = 370, MinHeight = 300, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var layout = new DockPanel();
        var frame = new Border { Padding = new Thickness(12), Child = layout };
        frame.SetResourceReference(Border.BackgroundProperty, "SolidBackgroundFillColorTertiaryBrush");
        dialog.Content = frame;
        var heading = new TextBlock { Text = T("Ungefährer Bereich des erkannten Texts", "Approximate region of the recognized text"),
            TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 8), ToolTip = hit.Path };
        DockPanel.SetDock(heading, Dock.Top);
        layout.Children.Add(heading);
        var close = new Button { Content = T("Schließen", "Close"), IsCancel = true, HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 8, 0, 0) };
        close.Click += (_, _) => dialog.Close();
        DockPanel.SetDock(close, Dock.Bottom);
        layout.Children.Add(close);
        var canvas = new Canvas { Width = image.PixelWidth, Height = image.PixelHeight, ClipToBounds = true };
        var picture = new Image { Source = image, Width = image.PixelWidth, Height = image.PixelHeight, Stretch = Stretch.Fill };
        AutomationProperties.SetName(picture, heading.Text);
        canvas.Children.Add(picture);
        var marker = new Rectangle { Width = image.PixelWidth * region.Width, Height = image.PixelHeight * region.Height,
            StrokeThickness = 2.5, Stroke = new SolidColorBrush(Color.FromRgb(146, 70, 5)),
            Fill = new SolidColorBrush(Color.FromArgb(86, 255, 180, 0)), IsHitTestVisible = false };
        Canvas.SetLeft(marker, image.PixelWidth * region.X);
        Canvas.SetTop(marker, image.PixelHeight * Math.Max(0, 1 - region.Y - region.Height));
        canvas.Children.Add(marker);
        layout.Children.Add(new Viewbox { Child = canvas, Stretch = Stretch.Uniform, StretchDirection = StretchDirection.DownOnly });
        dialog.ShowDialog();
    }
}
