using System.IO;
using System.Security;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Win32;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private string PreviewLayoutKey => RegistryPreferencesKey("ResultPreviewLayout");
    private sealed record PreviewLayout(bool Visible, bool Right, double Height, double Width);
    private bool previewVisible = true, previewRight;
    private double previewHeight = 200, previewWidth = 315;
    private PreviewLayout? originalPreviewLayout;
    private Hit? detailsHit;

    private void SetupPreviewLayout()
    {
        PreviewToggle.Content = T("Vorschau", "Preview");
        PreviewToggle.Click += (_, _) => TogglePreview(PreviewToggle.IsChecked == true);
        PreviewDetailsMode.Content = T("Dateidetails", "File details");
        PreviewDetailsMode.Click += (_, _) => UpdatePreview();
        PreviewPlacement.Click += (_, _) => SetPreviewSide(!previewRight);
        AutomationProperties.SetName(PreviewDetails, T("Dateidetails", "File details"));
        AutomationProperties.SetName(Grip, T("Vorschauhöhe ändern", "Resize preview height"));
        AutomationProperties.SetName(SideGrip, T("Vorschaubreite ändern", "Resize preview width"));
        PreviewHint.SizeChanged += (_, _) => FitSourcePath();
        ResultsLayout.SizeChanged += (_, _) => FitPreviewLayout();
        PreviewToolbar.SizeChanged += (_, _) => FitPreviewLayout();
        Grip.DragCompleted += (_, _) => ResizePreviewHeight();
        SideGrip.DragCompleted += (_, _) => ResizePreviewWidth();
        Grip.KeyDown += (_, e) => {
            if (e.Key is Key.Up or Key.Down) Dispatcher.InvokeAsync(ResizePreviewHeight);
        };
        SideGrip.KeyDown += (_, e) => {
            if (e.Key is Key.Left or Key.Right) Dispatcher.InvokeAsync(ResizePreviewWidth);
        };
    }

    private static double ClampPreviewHeight(double height) => Math.Clamp(height, 80, 4096);
    private static double ClampPreviewWidth(double width) => Math.Clamp(width, 150, 4096);

    private void ResizePreviewHeight()
    {
        previewHeight = ClampPreviewHeight(PreviewRow.Height.Value);
        PreviewRow.Height = new GridLength(previewHeight);
    }

    private void ResizePreviewWidth()
    {
        previewWidth = ClampPreviewWidth(PreviewColumn.Width.Value);
        PreviewColumn.Width = new GridLength(previewWidth);
    }

    private string PreviewPreferenceName => quick ? "Quick" : "Main";

    private void ReadPreviewLayout()
    {
        var layout = new PreviewLayout(true, false, quick ? 156 : 200, quick ? 233 : 315);
        try
        {
            using var preferences = Registry.CurrentUser.OpenSubKey(PreviewLayoutKey);
            if (preferences?.GetValue(PreviewPreferenceName) is string { Length: > 0 and <= 512 } value &&
                JsonSerializer.Deserialize<PreviewLayout>(value) is { } saved)
                layout = saved with { Height = ClampPreviewHeight(saved.Height), Width = ClampPreviewWidth(saved.Width) };
        }
        catch (Exception ex) when (ex is IOException or SecurityException or UnauthorizedAccessException or JsonException) { }
        originalPreviewLayout = layout;
        previewVisible = layout.Visible;
        PreviewToggle.IsChecked = previewVisible;
        previewHeight = layout.Height;
        previewWidth = layout.Width;
        SetPreviewSide(layout.Right);
    }

    private void StorePreviewLayout()
    {
        var layout = new PreviewLayout(previewVisible, previewRight, previewHeight, previewWidth);
        if (layout == originalPreviewLayout) return;
        try
        {
            using var preferences = Registry.CurrentUser.CreateSubKey(PreviewLayoutKey);
            preferences.SetValue(PreviewPreferenceName, JsonSerializer.Serialize(layout));
        }
        catch (Exception ex) when (ex is IOException or SecurityException or UnauthorizedAccessException) { }
    }

    private void TogglePreview(bool value)
    {
        previewVisible = value;
        PreviewToggle.IsChecked = value;
        UpdatePreview();
    }

    private void SetPreviewSide(bool right)
    {
        previewRight = right;
        Grid.SetRow(PreviewPanel, right ? 0 : 2);
        Grid.SetColumn(PreviewPanel, right ? 2 : 0);
        Grid.SetRowSpan(PreviewPanel, right ? 2 : 1);
        Grid.SetColumnSpan(PreviewPanel, right ? 1 : 3);
        Grid.SetColumnSpan(PreviewToolbar, right ? 1 : 3);
        PreviewPlacement.Content = right ? T("Nach unten", "Move below") : T("Nach rechts", "Move right");
        AutomationProperties.SetName(PreviewPlacement, right ? T("Vorschau unter die Treffer verschieben", "Move preview below results") :
            T("Vorschau neben die Treffer verschieben", "Move preview beside results"));
        PreviewPlacement.ToolTip = AutomationProperties.GetName(PreviewPlacement);
        UpdatePreview();
    }

    private void FitPreviewLayout()
    {
        PreviewRow.MaxHeight = Math.Max(0, ResultsLayout.ActualHeight - ResultsRegion.MinHeight - PreviewToolbar.ActualHeight - 10);
        PreviewColumn.MaxWidth = Math.Max(0, ResultsLayout.ActualWidth - (quick ? 255 : 310));
    }

    private void UpdatePreview()
    {
        Hit? selected = Results.SelectedItem as Hit;
        bool show = previewVisible && selected != null;
        PreviewPanel.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        Grip.Visibility = show && !previewRight ? Visibility.Visible : Visibility.Collapsed;
        SideGrip.Visibility = show && previewRight ? Visibility.Visible : Visibility.Collapsed;
        PreviewRow.Height = new GridLength(show && !previewRight ? previewHeight : 0);
        PreviewColumn.Width = new GridLength(show && previewRight ? previewWidth : 0);
        PreviewPlacement.Visibility = PreviewDetailsMode.Visibility = previewVisible ? Visibility.Visible : Visibility.Collapsed;
        string path = selected?.Path ?? T("Treffer auswählen.", "Select a result.");
        if (!Equals(PreviewHint.ToolTip, path))
        {
            PreviewHint.ToolTip = path;
            FitSourcePath();
        }
        bool details = PreviewDetailsMode.IsChecked == true;
        PreviewDetails.Visibility = details ? Visibility.Visible : Visibility.Collapsed;
        PreviewEvidence.Visibility = details ? Visibility.Collapsed : Visibility.Visible;
        if (details && selected != detailsHit)
        {
            detailsHit = selected;
            var fields = new (string Label, string? Value)[] {
                (T("Name", "Name"), selected?.Name), (T("Pfad", "Path"), selected?.Path),
                (T("Typ", "Type"), selected?.Kind), (T("Größe", "Size"), selected?.SizeText),
                (T("Geändert", "Modified"), selected?.ModifiedText), (T("Erstellt", "Created"), selected?.CreatedText),
                (T("Maße", "Dimensions"), selected?.DimensionsText), (T("Fundstelle", "Match"), selected?.MatchText)
            };
            PreviewDetails.Text = string.Join(Environment.NewLine, fields.Where(field => !string.IsNullOrEmpty(field.Value))
                .Select(field => $"{field.Label}\t{field.Value}"));
        }
        RefreshPreview();
    }
}
