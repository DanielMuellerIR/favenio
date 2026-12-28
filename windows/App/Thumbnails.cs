using System.Collections.ObjectModel;
using System.ComponentModel;
using System.IO;
using System.Security;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const int ThumbnailBytes = 64 * 1024 * 1024;
    private const int ThumbnailWorkers = 2;
    private const int ThumbnailQueueLimit = 16;
    private const int ThumbnailVisibleLimit = 64;
    private const double ThumbnailHeight = 180;
    private const string ThumbnailPreferenceKey = @"Software\Favenio\ResultView";
    private static readonly HashSet<string> thumbnailExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".bmp", ".gif", ".heic", ".heif", ".jpeg", ".jpg", ".png", ".tif", ".tiff", ".webp"
    };

    private sealed record ThumbnailRow(Hit[] Hits, ResultGroup? Group = null, int Count = 0, bool Expanded = true);
    private sealed record ThumbnailImage(BitmapSource? Bitmap, string Message);

    private readonly ObservableCollection<ThumbnailRow> thumbnailRows = [];
    private readonly Dictionary<Hit, (int Row, int Column, int Item)> thumbnailPositions = [];
    private readonly List<Hit> thumbnailOrder = [];
    private readonly HashSet<ThumbnailTile> thumbnailTiles = [];
    private readonly Dictionary<Hit, CancellationTokenSource> thumbnailJobs = [];
    private readonly Dictionary<Hit, ThumbnailImage> thumbnailImages = [];
    private readonly ListBox thumbnailView = new();
    private readonly ToggleButton thumbnailToggle = new();
    private readonly DispatcherTimer thumbnailRefresh = new(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(35) };
    private ScrollContentPresenter? thumbnailViewport;
    private bool thumbnailReady, thumbnailProjectionPending, thumbnailSelecting;
    private int thumbnailColumns = 1;
    private Hit? thumbnailAnchor, thumbnailFocus;
    private double ThumbnailWidth => quick ? 144 : 160;
    private bool ThumbnailsShown => thumbnailReady && thumbnailToggle.IsChecked == true;
    private bool ResultsHaveKeyboardFocus => Results.IsKeyboardFocusWithin || thumbnailView.IsKeyboardFocusWithin;

    private void SetupThumbnails()
    {
        thumbnailView.ItemsSource = thumbnailRows;
        thumbnailView.ContextMenu = Results.ContextMenu;
        thumbnailView.BorderThickness = new Thickness(0);
        thumbnailView.Padding = new Thickness(0);
        thumbnailView.ItemsPanel = new ItemsPanelTemplate(new FrameworkElementFactory(typeof(VirtualizingStackPanel)));
        VirtualizingPanel.SetIsVirtualizing(thumbnailView, true);
        VirtualizingPanel.SetVirtualizationMode(thumbnailView, VirtualizationMode.Recycling);
        VirtualizingPanel.SetScrollUnit(thumbnailView, ScrollUnit.Pixel);
        VirtualizingPanel.SetCacheLength(thumbnailView, new VirtualizationCacheLength(0));
        ScrollViewer.SetCanContentScroll(thumbnailView, true);
        ScrollViewer.SetHorizontalScrollBarVisibility(thumbnailView, ScrollBarVisibility.Disabled);
        ScrollViewer.SetVerticalScrollBarVisibility(thumbnailView, ScrollBarVisibility.Auto);
        KeyboardNavigation.SetTabNavigation(thumbnailView, KeyboardNavigationMode.Once);
        AutomationProperties.SetAutomationId(thumbnailView, "ThumbnailResults");
        AutomationProperties.SetName(thumbnailView, T("Treffer als Miniaturen", "Results as thumbnails"));

        var rowContainerStyle = new Style(typeof(ListBoxItem));
        rowContainerStyle.Setters.Add(new Setter(FocusableProperty, false));
        rowContainerStyle.Setters.Add(new Setter(IsTabStopProperty, false));
        rowContainerStyle.Setters.Add(new Setter(TemplateProperty,
            new ControlTemplate(typeof(ListBoxItem)) { VisualTree = new FrameworkElementFactory(typeof(ContentPresenter)) }));
        thumbnailView.ItemContainerStyle = rowContainerStyle;
        var rowContent = new FrameworkElementFactory(typeof(ThumbnailRowPresenter));
        rowContent.SetBinding(ThumbnailRowPresenter.OwnerProperty, new System.Windows.Data.Binding { Source = this });
        thumbnailView.ItemTemplate = new DataTemplate { VisualTree = rowContent };

        thumbnailView.AddHandler(ScrollViewer.ScrollChangedEvent, new ScrollChangedEventHandler((_, _) => ScheduleThumbnailRefresh()));
        thumbnailView.SizeChanged += (_, _) =>
        {
            if (ThumbnailsShown && GetThumbnailColumns() != thumbnailColumns)
                ThumbnailProjectionChanged();
        };
        thumbnailView.PreviewKeyDown += (_, e) => NavigateThumbnails(e);
        thumbnailView.PreviewMouseMove += async (_, e) =>
        {
            if (e.LeftButton == MouseButtonState.Pressed)
                await DragResults(e.GetPosition(this));
        };
        thumbnailRefresh.Tick += (_, _) => RefreshThumbnails();
        ResultProjectionChanged += ThumbnailProjectionChanged;
        Results.SelectionChanged += (_, _) => RefreshThumbnailSelection();
        Results.Sorting += (_, _) => ThumbnailProjectionChanged();
        Closed += (_, _) =>
        {
            thumbnailReady = false;
            thumbnailRefresh.Stop();
            ResetThumbnails();
        };

        thumbnailToggle.Content = T("Miniaturen", "Thumbnails");
        thumbnailToggle.Padding = new Thickness(8, 1, 8, 1);
        thumbnailToggle.MinHeight = 24;
        thumbnailToggle.Margin = new Thickness(8, 0, 0, 0);
        AutomationProperties.SetAutomationId(thumbnailToggle, "Thumbnails");
        thumbnailToggle.Click += (_, _) => SetThumbnailsShown(thumbnailToggle.IsChecked == true, persist: true);
        ResultsRegion.Children.Insert(ResultsRegion.Children.IndexOf(Empty), thumbnailView);
        ViewTools.Content = thumbnailToggle;
        thumbnailReady = true;
        SetThumbnailsShown(ReadThumbnailPreference(), persist: false);
    }

    private string ThumbnailPreferenceName => quick ? "Quick" : "Main";

    private bool ReadThumbnailPreference()
    {
        try
        {
            using var preference = Registry.CurrentUser.OpenSubKey(ThumbnailPreferenceKey);
            return preference?.GetValue(ThumbnailPreferenceName) is 1;
        }
        catch (Exception error) when (error is IOException or SecurityException or UnauthorizedAccessException)
        {
            return false;
        }
    }

    private void SetThumbnailsShown(bool show, bool persist)
    {
        thumbnailToggle.IsChecked = show;
        thumbnailView.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        // Die Tabelle bleibt das Modell für Auswahl, Sortierung und Dateiaktionen.
        Results.Visibility = TableBands.Visibility = show ? Visibility.Collapsed : Visibility.Visible;
        if (show)
            ThumbnailProjectionChanged();
        else
        {
            ResetThumbnails();
            thumbnailRows.Clear();
            thumbnailPositions.Clear();
            thumbnailOrder.Clear();
        }
        UpdatePreview();
        if (!persist)
            return;
        try
        {
            using var preference = Registry.CurrentUser.CreateSubKey(ThumbnailPreferenceKey);
            preference.SetValue(ThumbnailPreferenceName, show ? 1 : 0, RegistryValueKind.DWord);
        }
        catch (Exception error) when (error is IOException or SecurityException or UnauthorizedAccessException)
        {
            Error(new IOException(T("Die Ansicht konnte nicht gespeichert werden.", "Unable to save the result view."), error));
        }
    }

    private void ThumbnailModeChanged()
    {
        if (!thumbnailReady)
            return;
        thumbnailRows.Clear();
        ResetThumbnails();
        SetThumbnailsShown(ReadThumbnailPreference(), persist: false);
    }

    private void ResetThumbnails()
    {
        thumbnailAnchor = thumbnailFocus = null;
        foreach (var request in thumbnailJobs.Values)
            request.Cancel();
        thumbnailImages.Clear();
        foreach (var tile in thumbnailTiles)
            tile.SetImage(null);
        ThumbnailProjectionChanged();
    }

    private int GetThumbnailColumns() => Math.Max(1, (int)Math.Floor(
        (thumbnailView.ActualWidth - SystemParameters.VerticalScrollBarWidth - 4) / ThumbnailWidth));

    private void ThumbnailProjectionChanged()
    {
        if (!ThumbnailsShown)
            return;
        thumbnailProjectionPending = true;
        ScheduleThumbnailRefresh();
    }

    private void ScheduleThumbnailRefresh()
    {
        if (ThumbnailsShown && !thumbnailRefresh.IsEnabled)
            thumbnailRefresh.Start();
    }

    private void RebuildThumbnailRows()
    {
        thumbnailColumns = GetThumbnailColumns();
        var rows = new List<ThumbnailRow>();
        if (resultGrouping == ResultGrouping.None)
        {
            foreach (var batch in VisibleResults().Chunk(thumbnailColumns))
                rows.Add(new ThumbnailRow(batch));
        }
        else
        {
            foreach (var viewGroup in CurrentResultGroups())
            {
                if (viewGroup.Name is not ResultGroup group)
                    continue;
                rows.Add(new ThumbnailRow([], group, viewGroup.ItemCount, group.Expanded));
                if (group.Expanded)
                    foreach (var batch in viewGroup.Items.OfType<Hit>().Chunk(thumbnailColumns))
                        rows.Add(new ThumbnailRow(batch));
            }
        }
        int row = 0;
        // Unveränderte Zeilen behalten Container, Scrollposition und Miniaturen.
        for (; row < rows.Count && row < thumbnailRows.Count; row++)
        {
            var next = rows[row];
            var previous = thumbnailRows[row];
            if (next.Group == previous.Group && next.Count == previous.Count && next.Expanded == previous.Expanded &&
                next.Hits.SequenceEqual(previous.Hits))
                continue;
            thumbnailRows[row] = next;
        }
        while (thumbnailRows.Count > rows.Count)
            thumbnailRows.RemoveAt(thumbnailRows.Count - 1);
        for (; row < rows.Count; row++)
            thumbnailRows.Add(rows[row]);

        thumbnailPositions.Clear();
        thumbnailOrder.Clear();
        for (row = 0; row < rows.Count; row++)
        {
            var hits = rows[row].Hits;
            for (int column = 0; column < hits.Length; column++)
            {
                thumbnailPositions[hits[column]] = (row, column, thumbnailOrder.Count);
                thumbnailOrder.Add(hits[column]);
            }
        }
    }

    private static TChild? FindThumbnailChild<TChild>(DependencyObject source) where TChild : Visual
    {
        if (source is TChild found)
            return found;
        for (int i = 0; i < VisualTreeHelper.GetChildrenCount(source); i++)
            if (FindThumbnailChild<TChild>(VisualTreeHelper.GetChild(source, i)) is { } child)
                return child;
        return null;
    }

    private bool IsThumbnailVisible(ThumbnailTile tile)
    {
        if (thumbnailViewport == null || !tile.IsVisible || !thumbnailViewport.IsAncestorOf(tile))
            return false;
        var bounds = tile.TransformToAncestor(thumbnailViewport).TransformBounds(new Rect(tile.RenderSize));
        return bounds.Bottom > 0 && bounds.Right > 0 && bounds.Top < thumbnailViewport.ActualHeight &&
            bounds.Left < thumbnailViewport.ActualWidth;
    }

    private void RefreshThumbnails()
    {
        thumbnailRefresh.Stop();
        if (!ThumbnailsShown)
            return;
        if (thumbnailProjectionPending)
        {
            thumbnailProjectionPending = false;
            RebuildThumbnailRows();
        }
        if (thumbnailViewport == null || !thumbnailView.IsAncestorOf(thumbnailViewport))
            thumbnailViewport = FindThumbnailChild<ScrollContentPresenter>(thumbnailView);
        var visible = thumbnailTiles.Where(IsThumbnailVisible)
            .Where(tile => thumbnailPositions.ContainsKey(tile.Hit))
            .OrderBy(tile => thumbnailPositions[tile.Hit].Item)
            .ToArray();
        var demand = visible.Where(tile => tile.CanLoad).Take(ThumbnailVisibleLimit).Select(tile => tile.Hit).ToHashSet();
        foreach (var hit in thumbnailJobs.Keys.Where(hit => !demand.Contains(hit)).ToArray())
            thumbnailJobs[hit].Cancel();
        foreach (var hit in thumbnailImages.Keys.Where(hit => !demand.Contains(hit)).ToArray())
            thumbnailImages.Remove(hit);
        foreach (var tile in thumbnailTiles)
            tile.SetImage(thumbnailImages.GetValueOrDefault(tile.Hit));
        if (IsRecordedSearch)
            return;
        var waiting = visible.Select(tile => tile.Hit).Where(hit => demand.Contains(hit) &&
            !thumbnailImages.ContainsKey(hit) && !thumbnailJobs.ContainsKey(hit)).Distinct().Take(ThumbnailQueueLimit);
        foreach (var hit in waiting.Take(ThumbnailWorkers - thumbnailJobs.Count))
            _ = LoadVisibleThumbnail(hit);
    }

    private async Task LoadVisibleThumbnail(Hit hit)
    {
        using var request = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        thumbnailJobs.Add(hit, request);
        ThumbnailImage image;
        try
        {
            image = await Task.Run(() => ReadThumbnailAsync(hit, request.Token));
        }
        catch (OperationCanceledException) when (request.IsCancellationRequested)
        {
            return;
        }
        finally
        {
            thumbnailJobs.Remove(hit);
            ScheduleThumbnailRefresh();
        }
        if (!request.IsCancellationRequested && ThumbnailsShown && !IsRecordedSearch &&
            thumbnailTiles.Any(tile => ReferenceEquals(tile.Hit, hit) && IsThumbnailVisible(tile)))
            thumbnailImages[hit] = image;
    }

    private async Task<ThumbnailImage> ReadThumbnailAsync(Hit hit, CancellationToken token)
    {
        string? requestFolder = null;
        try
        {
            token.ThrowIfCancellationRequested();
            // Auch nach einem erzwungenen Prozessabbruch vor der JSON-Antwort
            // liegen alle Zwischenprodukte dieses Auftrags im eigenen Ordner.
            var folder = Directory.CreateDirectory(Path.Combine(scratch, $"thumbnail-{Guid.NewGuid():N}")).FullName;
            requestFolder = folder;
            string? copy = null;
            using var prepare = CancellationTokenSource.CreateLinkedTokenSource(token);
            prepare.CancelAfter(TimeSpan.FromSeconds(hit.Archived ? 5 : 2));
            var result = await Engine.Run(["thumbnail", folder, "--local-only"], line =>
            {
                using var json = JsonDocument.Parse(line);
                var value = json.RootElement;
                if (copy != null || !value.GetProperty("temporary").GetBoolean() ||
                    value.GetProperty("filePath").GetString() is not { } path || !Path.IsPathFullyQualified(path))
                    throw new InvalidDataException();
                path = Path.GetFullPath(path);
                if (!string.Equals(Path.GetDirectoryName(path), folder, StringComparison.OrdinalIgnoreCase))
                    throw new InvalidDataException();
                copy = path;
                return Task.CompletedTask;
            }, prepare.Token, hit.Raw, 256 * 1024, actions: true).ConfigureAwait(false);
            if (result.Code != 0 || copy == null)
                return new ThumbnailImage(null, T("Lokale Miniatur nicht verfügbar", "Local thumbnail unavailable"));

            using var read = CancellationTokenSource.CreateLinkedTokenSource(token);
            read.CancelAfter(TimeSpan.FromSeconds(2));
            if ((File.GetAttributes(copy) & (FileAttributes.Directory | FileAttributes.Offline | FileAttributes.ReparsePoint)) != 0)
                throw new InvalidDataException();
            byte[] data;
            using (var file = new FileStream(copy, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, FileOptions.Asynchronous))
            {
                long size = file.Length;
                if (size is <= 0 or > ThumbnailBytes)
                    return new ThumbnailImage(null, T("Bilddatei zu groß oder leer", "Image file too large or empty"));
                data = new byte[(int)size];
                await file.ReadExactlyAsync(data, read.Token).ConfigureAwait(false);
            }
            token.ThrowIfCancellationRequested();
            return DecodeThumbnail(data);
        }
        catch (OperationCanceledException) when (!token.IsCancellationRequested)
        {
            return new ThumbnailImage(null, T("Miniatur-Zeitgrenze erreicht", "Thumbnail time limit reached"));
        }
        catch (Exception error) when (error is IOException or InvalidDataException or UnauthorizedAccessException or
            SecurityException or ArgumentException or FormatException or NotSupportedException or InvalidOperationException or
            System.Runtime.InteropServices.ExternalException or JsonException or KeyNotFoundException)
        {
            return new ThumbnailImage(null, T("Bildminiatur nicht verfügbar", "Image thumbnail unavailable"));
        }
        finally
        {
            // Engine.Run wartet auch nach einem Abbruch auf das Prozessende.
            if (requestFolder != null)
                try { Directory.Delete(requestFolder, recursive: true); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    private static ThumbnailImage DecodeThumbnail(byte[] data)
    {
        using var source = new MemoryStream(data, writable: false);
        var decoder = BitmapDecoder.Create(source, BitmapCreateOptions.PreservePixelFormat | BitmapCreateOptions.DelayCreation,
            BitmapCacheOption.None);
        if (decoder.Frames.Count is < 1 or > 1024)
            return new ThumbnailImage(null, T("Zu viele oder keine Bildframes", "Too many or no image frames"));
        var first = decoder.Frames[0];
        if (first.PixelWidth is <= 0 or > 16384 || first.PixelHeight is <= 0 or > 16384 ||
            (long)first.PixelWidth * first.PixelHeight > 32_000_000 || first.Format.BitsPerPixel is < 1 or > 64 ||
            first.Format == PixelFormats.Gray32Float)
            return new ThumbnailImage(null, T("Bildgrenzen überschritten", "Image limits exceeded"));
        double scale = Math.Min(1d, 256d / Math.Max(first.PixelWidth, first.PixelHeight));
        BitmapSource reduced = scale < 1 ? new TransformedBitmap(first, new ScaleTransform(scale, scale)) : first;
        if (reduced.PixelWidth is <= 0 or > 256 || reduced.PixelHeight is <= 0 or > 256)
            return new ThumbnailImage(null, T("Miniaturgrenzen überschritten", "Thumbnail limits exceeded"));
        var pixels = new FormatConvertedBitmap(reduced, PixelFormats.Pbgra32, null, 0);
        int stride = pixels.PixelWidth * 4;
        var buffer = new byte[stride * pixels.PixelHeight];
        pixels.CopyPixels(buffer, stride, 0);
        // Nur das kleine unabhängige Bitmap bleibt nach Freigabe der Quelldaten erhalten.
        var bitmap = BitmapSource.Create(pixels.PixelWidth, pixels.PixelHeight, 96, 96, PixelFormats.Pbgra32, null, buffer, stride);
        bitmap.Freeze();
        return new ThumbnailImage(bitmap, decoder.Frames.Count == 1 ? "" : T("Erster Bildframe", "First image frame"));
    }

    private void FocusSelectedResult()
    {
        if (FirstVisibleResult() is not { } first)
            return;
        SelectThumbnail(first, ModifierKeys.None);
        if (ThumbnailsShown)
            FocusThumbnail(first);
        else
        {
            Results.ScrollIntoView(first);
            Results.Focus();
        }
    }

    private void FocusThumbnail(Hit hit)
    {
        if (thumbnailProjectionPending)
        {
            thumbnailProjectionPending = false;
            RebuildThumbnailRows();
        }
        if (!thumbnailPositions.TryGetValue(hit, out var position))
            return;
        if (thumbnailTiles.FirstOrDefault(tile => ReferenceEquals(tile.Hit, hit)) is { } current && IsThumbnailVisible(current))
        {
            current.Focus();
            return;
        }
        thumbnailFocus = hit;
        thumbnailView.ScrollIntoView(thumbnailRows[position.Row]);
        Dispatcher.InvokeAsync(() =>
        {
            if (ReferenceEquals(thumbnailFocus, hit) &&
                thumbnailTiles.FirstOrDefault(tile => ReferenceEquals(tile.Hit, hit)) is { } tile)
            {
                thumbnailFocus = null;
                tile.Focus();
            }
        }, DispatcherPriority.Loaded);
    }

    private void NavigateThumbnails(KeyEventArgs e)
    {
        if (e.Handled || Keyboard.FocusedElement is not ThumbnailTile tile ||
            !thumbnailPositions.TryGetValue(tile.Hit, out var position))
            return;
        int row = position.Row;
        Hit? target = null;
        switch (e.Key)
        {
            case Key.Left when position.Item > 0:
                target = thumbnailOrder[position.Item - 1];
                break;
            case Key.Right when position.Item + 1 < thumbnailOrder.Count:
                target = thumbnailOrder[position.Item + 1];
                break;
            case Key.Home:
                target = thumbnailOrder[0];
                break;
            case Key.End:
                target = thumbnailOrder[^1];
                break;
            case Key.Up:
            case Key.Down:
                int step = e.Key == Key.Up ? -1 : 1;
                while ((row += step) >= 0 && row < thumbnailRows.Count)
                {
                    var neighbors = thumbnailRows[row].Hits;
                    if (neighbors.Length == 0)
                        continue;
                    target = neighbors[Math.Min(position.Column, neighbors.Length - 1)];
                    break;
                }
                break;
        }
        if (target != null)
        {
            e.Handled = true;
            if (Keyboard.Modifiers != ModifierKeys.Control)
                SelectThumbnail(target, Keyboard.Modifiers);
            FocusThumbnail(target);
        }
    }

    private void SelectThumbnail(Hit hit, ModifierKeys modifiers)
    {
        bool extend = (modifiers & ModifierKeys.Shift) != 0 && thumbnailAnchor != null &&
            thumbnailPositions.TryGetValue(thumbnailAnchor, out _);
        bool toggle = (modifiers & ModifierKeys.Control) != 0;
        thumbnailSelecting = true;
        try
        {
            if (extend && thumbnailPositions.TryGetValue(hit, out var target))
            {
                int anchor = thumbnailPositions[thumbnailAnchor!].Item;
                if (!toggle)
                    Results.UnselectAll();
                for (int i = Math.Min(anchor, target.Item); i <= Math.Max(anchor, target.Item); i++)
                {
                    var next = thumbnailOrder[i];
                    if (!Results.SelectedItems.Contains(next))
                        Results.SelectedItems.Add(next);
                }
            }
            else
            {
                if (!toggle)
                    Results.UnselectAll();
                if (toggle && Results.SelectedItems.Contains(hit))
                    Results.SelectedItems.Remove(hit);
                else
                    Results.SelectedItems.Add(hit);
                thumbnailAnchor = hit;
            }
            if (Results.Columns.Count > 0)
                Results.CurrentCell = new DataGridCellInfo(hit, Results.Columns[0]);
        }
        finally
        {
            thumbnailSelecting = false;
            RefreshThumbnailSelection();
        }
    }

    private void RefreshThumbnailSelection()
    {
        if (thumbnailSelecting || !ThumbnailsShown)
            return;
        var selected = Results.SelectedItems.OfType<Hit>().ToHashSet();
        foreach (var tile in thumbnailTiles)
            tile.IsChecked = selected.Contains(tile.Hit);
    }

    public sealed class ThumbnailRowPresenter : StackPanel
    {
        internal static readonly DependencyProperty OwnerProperty = DependencyProperty.Register(nameof(Owner), typeof(MainWindow),
            typeof(ThumbnailRowPresenter), new PropertyMetadata(null, (obj, _) => ((ThumbnailRowPresenter)obj).BuildRow()));

        private MainWindow? Owner => (MainWindow?)GetValue(OwnerProperty);

        public ThumbnailRowPresenter()
        {
            Orientation = Orientation.Horizontal;
            DataContextChanged += (_, _) => BuildRow();
        }

        private void BuildRow()
        {
            Children.Clear();
            if (Owner is not { } owner || DataContext is not ThumbnailRow row)
                return;
            if (row.Group is { } group)
            {
                var header = new ToggleButton
                {
                    Content = $"{(row.Expanded ? "▾" : "▸")}  {group.Title} ({row.Count:N0})",
                    IsChecked = row.Expanded,
                    MinHeight = 32,
                    Margin = new Thickness(4, 3, 0, 0),
                    Padding = new Thickness(8, 4, 8, 4)
                };
                AutomationProperties.SetName(header, group.Title);
                header.Click += (_, _) => group.Expanded = header.IsChecked == true;
                Children.Add(header);
            }
            else
            {
                foreach (var hit in row.Hits)
                    Children.Add(new ThumbnailTile(owner, hit));
            }
        }
    }

    private sealed class ThumbnailTile : ToggleButton
    {
        private readonly MainWindow owner;
        private readonly Image preview = new() { Stretch = Stretch.Uniform };
        private readonly TextBlock placeholder = new() { FontSize = 28, Opacity = 0.6,
            HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center };
        private readonly TextBlock message = new() { FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis };
        private ThumbnailImage? shownImage;
        internal Hit Hit { get; }
        internal bool CanLoad => !owner.IsRecordedSearch && !Hit.IsFolder && Hit.ExactPath &&
            Hit.Size is not (> ThumbnailBytes) && thumbnailExtensions.Contains(Path.GetExtension(Hit.Name));

        internal ThumbnailTile(MainWindow owner, Hit hit)
        {
            this.owner = owner;
            Hit = hit;
            SetResourceReference(StyleProperty, typeof(ToggleButton));
            Width = owner.ThumbnailWidth - 8;
            Height = ThumbnailHeight - 8;
            Margin = new Thickness(4);
            Padding = new Thickness(7);
            ToolTip = hit.Path;
            HorizontalContentAlignment = HorizontalAlignment.Stretch;
            VerticalContentAlignment = VerticalAlignment.Stretch;
            AutomationProperties.SetName(this, hit.Name);
            AutomationProperties.SetHelpText(this, hit.Path);
            placeholder.Text = hit.IsFolder ? "▰" : "▧";
            message.Text = DefaultMessage();
            var imageArea = new Grid { ClipToBounds = true };
            imageArea.Children.Add(preview);
            imageArea.Children.Add(placeholder);
            var caption = new StackPanel { Margin = new Thickness(0, 5, 0, 0) };
            caption.Children.Add(new TextBlock { Text = hit.Name, FontWeight = FontWeights.SemiBold,
                TextTrimming = TextTrimming.CharacterEllipsis });
            caption.Children.Add(new TextBlock { Text = string.Join("  ·  ", new[] { hit.Kind, hit.SizeText }.Where(text => text.Length > 0)),
                FontSize = 11, TextTrimming = TextTrimming.CharacterEllipsis });
            caption.Children.Add(message);
            var content = new DockPanel();
            DockPanel.SetDock(caption, Dock.Bottom);
            content.Children.Add(caption);
            content.Children.Add(imageArea);
            Content = content;

            Loaded += (_, _) =>
            {
                owner.thumbnailTiles.Add(this);
                IsChecked = owner.Results.SelectedItems.Contains(hit);
                if (ReferenceEquals(owner.thumbnailFocus, hit))
                {
                    owner.thumbnailFocus = null;
                    Focus();
                }
                owner.ScheduleThumbnailRefresh();
            };
            Unloaded += (_, _) =>
            {
                owner.thumbnailTiles.Remove(this);
                SetImage(null);
                owner.ScheduleThumbnailRefresh();
            };
            PreviewMouseLeftButtonDown += async (_, e) =>
            {
                e.Handled = true;
                Focus();
                // Ziehen eines bereits ausgewählten Elements übernimmt die Mehrfachauswahl.
                if (Keyboard.Modifiers != ModifierKeys.None || !owner.Results.SelectedItems.Contains(hit) || e.ClickCount == 2)
                    owner.SelectThumbnail(hit, Keyboard.Modifiers);
                if (e.ClickCount == 2)
                    await owner.OpenSelected();
                else
                    owner.ArmResultDrag(hit, e.GetPosition(owner));
            };
            PreviewMouseRightButtonDown += (_, _) =>
            {
                if (!owner.Results.SelectedItems.Contains(hit))
                    owner.SelectThumbnail(hit, ModifierKeys.None);
                else
                    owner.Results.CurrentCell = new DataGridCellInfo(hit, owner.Results.Columns[0]);
            };
            Click += (_, _) => owner.SelectThumbnail(hit, Keyboard.Modifiers);
        }

        private string DefaultMessage() => owner.IsRecordedSearch
            ? T("Aufgezeichneter Treffer", "Recorded result")
            : Hit.IsFolder ? "" : CanLoad ? T("Miniatur ausstehend", "Thumbnail pending") : T("Keine Bildminiatur", "No image thumbnail");

        internal void SetImage(ThumbnailImage? value)
        {
            if (ReferenceEquals(shownImage, value))
                return;
            shownImage = value;
            preview.Source = value?.Bitmap;
            placeholder.Visibility = value?.Bitmap == null ? Visibility.Visible : Visibility.Collapsed;
            message.Text = value?.Message ?? DefaultMessage();
        }
    }
}
