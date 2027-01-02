using System.IO;
using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using System.Windows.Input;
using System.Windows.Media;
using System.Windows.Media.Imaging;
using System.Windows.Threading;

namespace Favenio;

// Nur für den expliziten Testbuild. Ein isolierter Windows-Desktop besitzt
// keine DWM-Vorschau. Der Test rendert den tatsächlich verwendeten WPF-Baum.
public partial class MainWindow
{
    partial void ConfigureWorkspaceStorage(ref string directory)
    {
        if (Environment.GetEnvironmentVariable("FAVENIO_TEST_WORKSPACE") == "1")
            directory = Path.Combine(Path.GetTempPath(), "Favenio-Test-Workspace");
    }

    partial void ConfigureRegistryStorage(ref string root)
    {
        if (Guid.TryParseExact(Environment.GetEnvironmentVariable("FAVENIO_TEST_REGISTRY_ID"), "N", out var id))
            root = @"Software\FavenioTestFixture\" + id.ToString("N");
    }

    partial void SetupVisualTest()
    {
        var request = Path.Combine(Path.GetTempPath(), $"capture-{Environment.ProcessId}");
        var timer = new DispatcherTimer(DispatcherPriority.Background) { Interval = TimeSpan.FromMilliseconds(150) };
        timer.Tick += async (_, _) => {
            if (!File.Exists(request) || Content is not FrameworkElement view) return;
            timer.Stop();
            try
            {
                string target = File.ReadAllText(request);
                if (string.IsNullOrEmpty(target)) throw new InvalidDataException("Missing capture path");
                view.UpdateLayout();
                Capture(view, target, VisualTreeHelper.GetDpi(view).DpiScaleX);
                if (target.EndsWith("-empty.png", StringComparison.Ordinal))
                    await CheckWindowTools(target);
                if (target.EndsWith("-selected.png", StringComparison.Ordinal))
                {
                    if (Results.Columns[0].ActualWidth < 100 || ResultsRegion.ActualHeight < 90 || Preview.ActualHeight < 38)
                        throw new InvalidDataException("Truncated result columns or preview.");
                    // Rasterkontrolle zusätzlich zum echten DPI-Wert des Hosts.
                    Capture(view, Path.ChangeExtension(target, "125.png"), 1.25);
                    Capture(view, Path.ChangeExtension(target, "150.png"), 1.5);
                    var originalSide = previewRight;
                    SetPreviewSide(true);
                    view.UpdateLayout();
                    if (PreviewColumn.ActualWidth < 150 || ResultsRegion.ActualWidth < 240)
                        throw new InvalidDataException("Side preview or result list was truncated.");
                    Capture(view, Path.ChangeExtension(target, "right.png"), VisualTreeHelper.GetDpi(view).DpiScaleX);
                    PreviewDetailsMode.IsChecked = true;
                    UpdatePreview();
                    view.UpdateLayout();
                    if (!PreviewDetails.Text.Contains(previewHit!.Path, StringComparison.Ordinal))
                        throw new InvalidDataException("File details lost the selected path.");
                    Capture(view, Path.ChangeExtension(target, "details.png"), VisualTreeHelper.GetDpi(view).DpiScaleX);
                    PreviewDetailsMode.IsChecked = false;
                    SetPreviewSide(originalSide);
                    bool twoLines = TwoLinePaths;
                    int? oldPathIndex = Results.Columns.FirstOrDefault(column => column.SortMemberPath == "Path")?.DisplayIndex;
                    SetTwoLinePaths(true, persist: false);
                    view.UpdateLayout();
                    if (Results.RowHeight < 34 || Results.Columns.Any(column => column.SortMemberPath == "Path"))
                        throw new InvalidDataException("Two-line results still use a separate path column.");
                    Capture(view, Path.ChangeExtension(target, "two-lines.png"), VisualTreeHelper.GetDpi(view).DpiScaleX);
                    SetTwoLinePaths(twoLines, persist: false);

                    await CheckSearchState(view, target);
                }
            }
            catch (Exception ex) { File.WriteAllText(request + ".error", ex.ToString()); }
            finally
            {
                File.Delete(request);
                if (IsLoaded) timer.Start();
            }
        };
        Loaded += (_, _) => {
            var handle = new System.Windows.Interop.WindowInteropHelper(this).Handle;
            string handshake = request + ".hwnd";
            string pending = handshake + ".tmp";
            File.WriteAllText(pending, handle.ToString());
            File.Move(pending, handshake, overwrite: true);
            timer.Start();
        };
        Closed += (_, _) => timer.Stop();
    }

    private static void Capture(FrameworkElement view, string path, double scale)
    {
        var image = new RenderTargetBitmap((int)Math.Ceiling(view.ActualWidth * scale),
            (int)Math.Ceiling(view.ActualHeight * scale), 96 * scale, 96 * scale, PixelFormats.Pbgra32);
        image.Render(view);
        var encoder = new PngBitmapEncoder();
        encoder.Frames.Add(BitmapFrame.Create(image));
        using var stream = File.Create(path);
        encoder.Save(stream);
    }

    private async Task CheckWindowTools(string path)
    {
        static void CheckFont(Control control, string family)
        {
            var face = new Typeface(control.FontFamily, control.FontStyle, control.FontWeight, control.FontStretch);
            if (!face.TryGetGlyphTypeface(out var font) || !font.FamilyNames.Values.Contains(family))
                throw new InvalidDataException($"Missing font {family} for {control.Name}: {font?.FontUri}");
        }
        CheckFont(Query, "Geist");
        CheckFont(Preview, "Geist Mono");
        var savedFilters = more;
        loading = true;
        try
        {
            more = new Filters(Exclude: "one;two", ImageOcr: true);
            UpdateFilters();
            Button? FilterButton(string id) => ActiveFilters.Children.OfType<Border>()
                .SelectMany(chip => ((StackPanel)chip.Child).Children.OfType<Button>())
                .FirstOrDefault(button => System.Windows.Automation.AutomationProperties.GetAutomationId(button) == id);
            if (FilterButton("RemoveFilterImageOcr") != null)
                throw new InvalidDataException("OCR appeared outside Document text mode.");
            FilterButton("RemoveFilterExclusion0")!.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
            Mode.SelectedIndex = 2;
            if (more.Exclusions() is not ["two"] || FilterButton("RemoveFilterImageOcr") == null || !Snapshot().Arguments().Contains("--ocr"))
                throw new InvalidDataException("Removing one filter changed another, or document OCR is unavailable.");
        }
        finally
        {
            Mode.SelectedIndex = 0;
            more = savedFilters;
            UpdateFilters();
            loading = false;
        }

        if (quick)
        {
            var key = new KeyEventArgs(Keyboard.PrimaryDevice, PresentationSource.FromVisual(Query),
                Environment.TickCount, Key.F10) { RoutedEvent = Keyboard.PreviewKeyDownEvent };
            Query.RaiseEvent(key);
        }
        else MenuButton.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
        // Erst nach der Windows-Einblendanimation die Popup-Fläche rendern.
        await Task.Delay(350);
        try
        {
            if (!MenuBar.IsOpen || MenuBar.Items.Count != 4 ||
                MenuBar.Items.Cast<MenuItem>().Any(item => !item.HasItems))
                throw new InvalidDataException("Main menu did not open with all sections.");
            Capture(MenuBar, Path.ChangeExtension(path, "menu.png"), VisualTreeHelper.GetDpi(MenuBar).DpiScaleX);
        }
        finally { MenuBar.IsOpen = false; Query.Focus(); }
    }

    private void CheckCacheRelease()
    {
        string closed = Directory.CreateDirectory(Path.Combine(scratch, $"preview-{Guid.NewGuid():N}")).FullName;
        string shared = Directory.CreateDirectory(NewSharedCopyPath()).FullName;
        try
        {
            using var activeCopy = new PreviewFolder(this);
            File.WriteAllBytes(Path.Combine(activeCopy.Path, "active.bin"), [6]);
            File.WriteAllBytes(Path.Combine(closed, "preview.bin"), [1, 2, 3]);
            File.WriteAllBytes(Path.Combine(shared, "copy.bin"), [4, 5]);
            var cache = MeasureCache(EnumerateCacheFolders().Where(folder => folder.Path == closed || folder.Path == shared || folder.Path == activeCopy.Path));
            if (cache.Sum(entry => entry.Bytes) != 6 || ReleaseUnusedCache(cache) != 3 || Directory.Exists(closed) ||
                !File.Exists(Path.Combine(shared, "copy.bin")) || !File.Exists(Path.Combine(activeCopy.Path, "active.bin")))
                throw new InvalidDataException("Cache release failed to preserve the shared copy.");
        }
        finally { if (Directory.Exists(shared)) Directory.Delete(shared, true); }
    }

    private async Task CheckVisualEvidence(string target)
    {
        string root = Directory.CreateDirectory(Path.Combine(scratch, "visual-ocr")).FullName;
        const int width = 480, height = 190;
        var text = new FormattedText("INVOICE 6382", CultureInfo.InvariantCulture, FlowDirection.LeftToRight,
            new Typeface("Segoe UI"), 57, Brushes.Black, 1);
        var drawing = new DrawingVisual();
        using (var context = drawing.RenderOpen())
        {
            context.DrawRectangle(Brushes.White, null, new Rect(0, 0, width, height));
            context.DrawText(text, new Point(22, 50));
        }
        var bitmap = new RenderTargetBitmap(width, height, 96, 96, PixelFormats.Pbgra32);
        bitmap.Render(drawing);
        var encoder = new JpegBitmapEncoder { QualityLevel = 96 };
        encoder.Frames.Add(BitmapFrame.Create(bitmap));
        using var buffer = new MemoryStream();
        encoder.Save(buffer);
        byte[] image = buffer.ToArray();
        string jpeg = Path.Combine(root, "receipt.jpg"), pdf = Path.Combine(root, "receipt.pdf");
        File.WriteAllBytes(jpeg, image);
        using (var document = File.Create(pdf))
        {
            void Write(string value) => document.Write(Encoding.ASCII.GetBytes(value));
            long[] offsets = new long[6];
            void Object(int number, string value)
            {
                offsets[number] = document.Position;
                Write($"{number} 0 obj\n{value}\n");
                if (number != 4) Write("endobj\n");
            }
            Write("%PDF-1.4\n");
            Object(1, "<< /Type /Catalog /Pages 2 0 R >>");
            Object(2, "<< /Type /Pages /Count 1 /Kids [3 0 R] >>");
            Object(3, $"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 {width} {height}] /Resources << /XObject << /Receipt 4 0 R >> >> /Contents 5 0 R >>");
            Object(4, $"<< /Type /XObject /Subtype /Image /Width {width} /Height {height} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length {image.Length} >>\nstream");
            document.Write(image);
            Write("\nendstream\nendobj\n");
            string show = $"q {width} 0 0 {height} 0 0 cm /Receipt Do Q\n";
            Object(5, $"<< /Length {show.Length} >>\nstream\n{show}endstream");
            long table = document.Position;
            Write("xref\n0 6\n0000000000 65535 f \n");
            foreach (long offset in offsets.Skip(1)) Write($"{offset:D10} 00000 n \n");
            Write($"trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n{table}\n%%EOF\n");
        }
        foreach (var (source, page, label) in new (string, int?, string)[] { (jpeg, null, "image-ocr"), (pdf, 1, "pdf-ocr") })
        {
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(15));
            var search = new SearchSpec([source], "6382", 2, false, false, false, false,
                new Filters(ImageOcr: page == null, PdfOcr: page != null));
            Hit? hit = null;
            var outcome = await Engine.Run(search.Arguments(), line => {
                using var result = JsonDocument.Parse(line);
                var row = result.RootElement;
                if (row.GetProperty("type").GetString() == "hitV2") hit = new Hit(line, row.GetProperty("hit"));
                return Task.CompletedTask;
            }, timeout.Token);
            if (outcome.Code != 0 || hit == null) throw new InvalidDataException("Missing OCR result: " + label + " " + outcome.Diagnostics);
            using var record = JsonDocument.Parse(hit.Raw);
            var payload = record.RootElement.GetProperty("hit");
            var snippet = ResultExcerpt.Read(payload.GetProperty("contentPreview").GetProperty("snippets")[0]);
            if (snippet?.Visual is not { } region || region.Page != page)
                throw new InvalidDataException("OCR source region was lost: " + label);
            using var work = new PreviewFolder(this);
            string input = JsonSerializer.Serialize(new { hit = payload, fingerprint = region.Fingerprint, page });
            string answer = await FileActionRequest("visual-preview", work.Path, input, true, timeout.Token);
            using var proof = JsonDocument.Parse(answer);
            using var encoded = new MemoryStream(proof.RootElement.GetProperty("image").GetBytesFromBase64());
            var raster = new JpegBitmapDecoder(encoded, BitmapCreateOptions.PreservePixelFormat, BitmapCacheOption.OnLoad).Frames.Single();
            string capture = Path.ChangeExtension(target, label + ".png");
            var close = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
            close.Tick += (_, _) => {
                close.Stop();
                var modal = OwnedWindows.OfType<Window>().FirstOrDefault(window => window.IsVisible && window.Title.EndsWith(hit.Name, StringComparison.Ordinal));
                if (modal?.Content is FrameworkElement view)
                {
                    Capture(view, capture, VisualTreeHelper.GetDpi(view).DpiScaleX);
                    modal.Close();
                }
            };
            close.Start();
            ShowVisualEvidence(hit, region, raster);
            close.Stop();
            if (!File.Exists(capture)) throw new InvalidDataException("OCR preview markup was not rendered.");
        }
    }

    private async Task CheckMarkedResults(string capture)
    {
        var first = previewHit ?? throw new InvalidDataException("Missing selected result.");
        var draft = Snapshot();
        var previous = CaptureResultsSnapshot() ?? throw new InvalidDataException("Missing prior result snapshot.");
        if (File.Exists(SearchWorkspaceFile) || markedResults.Count != 0)
            throw new InvalidDataException("The workspace or result list was written before use.");
        UseDraft(draft with { Query = draft.Query + " - anderer Entwurf" });
        Results.SelectedItems.Clear();
        RestorePreviousDraft();
        if (Results.SelectedItem != first)
            throw new InvalidDataException("Returning to a draft lost the previous selection.");
        MarkSelection();
        if (File.Exists(SearchWorkspaceFile) || markedResults is not [var initial] || initial.Hit != first)
            throw new InvalidDataException("Marking did not preserve the result in memory only.");

        SaveFavorite(currentFolders: true);
        var state = ReadSearchWorkspace();
        if (state.Favorites is not [var favorite] || !favorite.CurrentFolders || favorite.Search.Roots.Length != 0)
            throw new InvalidDataException("The favorite stored the current folder.");
        var known = JsonSerializer.Serialize(new { state.Schema, state.HistoryEnabled, state.Favorites, state.Recent,
            Marked = new[] { "obsolete test entry" } });
        WriteFile(SearchWorkspaceFile, writer => writer.Write(known));
        RemoveLegacyMarks();
        byte[] workspace = File.ReadAllBytes(SearchWorkspaceFile);
        using (var json = JsonDocument.Parse(workspace))
        {
            if (json.RootElement.TryGetProperty("Marked", out _) || ReadSearchWorkspace().Favorites?.Single().Id != favorite.Id)
                throw new InvalidDataException("Migration retained old marks or lost a favorite.");
        }
        var fresh = new MainWindow(false, draft.Roots.ToList());
        try
        {
            if (fresh.markedResults.Count != 0) throw new InvalidDataException("A fresh window inherited marked results.");
        }
        finally { fresh.Close(); }

        string other = Path.Combine(scratch, "second-mark.txt");
        File.Copy(first.DiskPath, other);
        try
        {
            LoadSearchDraft(draft with { Roots = [other], Query = "second-mark", Mode = 0 });
            await Start();
            var second = hits.Single();
            Results.SelectedItem = second;
            MarkSelection();
            if (markedResults.Count != 2 || !markedResults.Any(entry => entry.Hit == first) ||
                !markedResults.Any(entry => entry.Hit == second) || !File.ReadAllBytes(SearchWorkspaceFile).SequenceEqual(workspace))
                throw new InvalidDataException("Searching again lost the first mark or altered workspace storage.");

            var entries = markedResults.Select(entry => entry.Hit).ToArray();
            string export = Path.Combine(scratch, "marked-export.jsonl");
            WriteResults(export, 1, entries);
            if (!File.ReadAllLines(export).SequenceEqual(entries.Select(hit => hit.Raw)))
                throw new InvalidDataException("Marked JSONL export changed a result record.");
            for (int format = 1; format <= 3; format++)
            {
                WriteResults(export, format, entries);
                bool hasBom = File.ReadAllBytes(export).AsSpan().StartsWith(new byte[] { 0xEF, 0xBB, 0xBF });
                if (hasBom != (format == 2))
                    throw new InvalidDataException($"Unexpected UTF-8 BOM in export format {format}.");
            }
            using var timeout = new CancellationTokenSource(TimeSpan.FromSeconds(12));
            await CheckShellSources(entries, true, timeout.Token);
            string? duplicates = null;
            var outcome = await Engine.Run(FileActionArguments("duplicates", scratch, true), line => {
                using var output = JsonDocument.Parse(line);
                if (output.RootElement.GetProperty("type").GetString() == "duplicateResult") duplicates = line;
                return Task.CompletedTask;
            }, timeout.Token, JsonSerializer.Serialize(entries.Select(hit => hit.Identity())), actions: true);
            using var result = JsonDocument.Parse(duplicates ?? throw new InvalidDataException(outcome.Diagnostics));
            if (outcome.Code != 0 || !result.RootElement.GetProperty("complete").GetBoolean() ||
                result.RootElement.GetProperty("groups")[0].GetProperty("memberIDs").GetArrayLength() != 2)
                throw new InvalidDataException("The two marked files did not form a verified duplicate group.");

            Exception? failure = null;
            bool inspected = false;
            var inspect = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(150) };
            inspect.Tick += (_, _) => {
                inspect.Stop();
                var dialog = OwnedWindows.OfType<Window>().Single(window => window.IsVisible);
                try
                {
                    var frame = (Border)dialog.Content;
                    var layout = (DockPanel)frame.Child;
                    var toolbar = layout.Children.OfType<WrapPanel>().Single();
                    Button Button(string id) => toolbar.Children.OfType<Button>().Single(button =>
                        System.Windows.Automation.AutomationProperties.GetAutomationId(button) == id);
                    var table = layout.Children.OfType<Grid>().Single().Children.OfType<DataGrid>().Single();
                    if (!Button("ExportMarkedResults").IsEnabled || !Button("CheckMarkedDuplicates").IsEnabled ||
                        Button("OpenMarkedResult").IsEnabled)
                        throw new InvalidDataException("The marked-result actions ignored the full list.");
                    frame.UpdateLayout();
                    Capture(frame, Path.ChangeExtension(capture, "marked.png"), VisualTreeHelper.GetDpi(frame).DpiScaleX);
                    table.SelectedIndex = 0;
                    if (!Button("OpenMarkedResult").IsEnabled || !Button("ExportMarkedResults").IsEnabled ||
                        Button("CheckMarkedDuplicates").IsEnabled)
                        throw new InvalidDataException("The marked-result actions ignored the selected row.");
                    Button("RemoveMarkedResults").RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
                    if (markedResults.Count != 1 || Button("CheckMarkedDuplicates").IsEnabled)
                        throw new InvalidDataException("Removing a marked row did not update the actions.");
                    table.SelectedIndex = 0;
                    Button("RemoveMarkedResults").RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
                    if (markedResults.Count != 0 || Button("ExportMarkedResults").IsEnabled ||
                        !File.ReadAllBytes(SearchWorkspaceFile).SequenceEqual(workspace))
                        throw new InvalidDataException("Removing marks affected workspace storage or left an export enabled.");
                    inspected = true;
                }
                catch (Exception ex) { failure = ex; }
                finally { dialog.Close(); }
            };
            inspect.Start();
            await OpenMarkedResults();
            inspect.Stop();
            if (failure != null) throw failure;
            if (!inspected) throw new InvalidDataException("Marked results dialog did not open.");
        }
        finally
        {
            LoadSearchDraft(draft);
            RestoreResultsSnapshot(previous);
        }
    }

    private async Task CheckFolderComparison()
    {
        string left = Directory.CreateDirectory(Path.Combine(scratch, "compare-left")).FullName;
        string right = Directory.CreateDirectory(Path.Combine(scratch, "compare-right")).FullName;
        File.WriteAllText(Path.Combine(left, "equal.txt"), "same");
        File.WriteAllText(Path.Combine(right, "equal.txt"), "same");
        File.WriteAllText(Path.Combine(left, "changed.txt"), "left");
        File.WriteAllText(Path.Combine(right, "changed.txt"), "right");
        File.WriteAllText(Path.Combine(right, "added.txt"), "added");
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(10));
        var result = await RunFolderComparison(left, right, false, limit.Token);
        if (!result.Complete || result.Total != 2 || !result.Rows.Any(row => row.Path == "changed.txt") ||
            !result.Rows.Any(row => row.Path == "added.txt"))
            throw new InvalidDataException("Folder comparison did not preserve both differences: " + result.Diagnostic);
    }

    private async Task CheckSearchState(FrameworkElement view, string path)
    {
        if (!CanRecordSearch || hits.Count != 1 || previewHit == null || CanRestartAfterUpdate)
            throw new InvalidDataException("Missing completed search or unsafe restart.");
        var recording = DecodeRecording(CurrentRecording());
        if (recording.Hits.Single().Path != previewHit.Path) throw new InvalidDataException("Recording identity changed.");
        using var limit = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        const string criteria = """{"schemaVersion":1,"root":{"id":"ext","field":"name","operator":"contains","value":"Bericht"}}""";
        var filter = new ResultFilter(criteria, SearchSpec.DateReference(), limit.Token);
        try
        {
            var accepted = await FilterBatch(filter, hits.ToArray(), last!.Roots.Single(), limit.Token);
            if (accepted.Length != 1 || accepted[0] != previewHit) throw new InvalidDataException("Result filter lost the selection.");
        }
        finally { filter.Cancellation.Dispose(); }
        if (!quick && Environment.GetEnvironmentVariable("FAVENIO_TEST_WORKSPACE") == "1")
        {
            bool twoLines = TwoLinePaths;
            SetTwoLinePaths(!twoLines, persist: true);
            if (columnLayoutKey == null || ReadTwoLinePaths(columnLayoutKey) == twoLines)
                throw new InvalidDataException("The two-line preference was not saved for this mode.");
            SetTwoLinePaths(twoLines, persist: true);
            var state = ReadSearchWorkspace();
            if (state.HistoryEnabled || state.Recent is { Length: > 0 })
                throw new InvalidDataException("Search history was enabled by default.");
            await CheckMarkedResults(path);
            UpdateSearchWorkspace(current => current with { HistoryEnabled = true });
            RememberCompletedSearch(last!);
            RememberCompletedSearch(last!);
            if (ReadSearchWorkspace().Recent is not [_])
                throw new InvalidDataException("Opt-in history did not retain one copy of the search.");
            UpdateSearchWorkspace(current => current with { HistoryEnabled = false, Recent = [] });
            if (ReadSearchWorkspace().Recent is { Length: > 0 })
                throw new InvalidDataException("History could not be cleared.");
            var before = Snapshot();
            SearchResultExtension();
            if (more.Criteria == null || Mode.SelectedIndex != 0 || !searchChanged || Results.SelectedItem != previewHit)
                throw new InvalidDataException("Extension context action replaced results or did not prepare a search.");
            Reset();
            RestorePreviousDraft();
            if (!Snapshot().SameSearch(before) || hits.Count != 1 || Results.SelectedItem != previewHit || !CanRecordSearch)
                throw new InvalidDataException("Previous search settings, results, recording or selection were lost.");
            if ((last! with { Mode = 0, More = last.More with { SimilarName = true } }).Arguments().Count(arg => arg == "--fuzzy-name") != 1)
                throw new InvalidDataException("Similar name option did not reach the engine arguments.");
            await CheckFolderComparison();
            CheckCacheRelease();
        }
        SetGrouping(ResultGrouping.Extension);
        view.UpdateLayout();
        SetAllResultGroups(false);
        if (ResultCount != 1 || VisibleResultCount != 0) throw new InvalidDataException("Collapse changed the result set.");
        SetAllResultGroups(true);
        if (VisibleResultCount != 1) throw new InvalidDataException("Expansion lost the result.");
        SetThumbnailsShown(true, persist: false);
        await Task.Delay(350, limit.Token);
        view.UpdateLayout();
        if (thumbnailRows.Count < 2) throw new InvalidDataException("Missing thumbnail group or row.");
        Capture(view, Path.ChangeExtension(path, "groups.png"), VisualTreeHelper.GetDpi(view).DpiScaleX);
        SetThumbnailsShown(false, persist: false);
        SetGrouping(ResultGrouping.None);
        if (!quick)
        {
            var fields = await MetadataFields();
            var box = new ComboBox();
            box.SelectedIndex = SelectMetadataField(box, fields, " keywords ");
            if ((string)box.SelectedItem != "Keywords") throw new InvalidDataException("Metadata alias was lost.");
            box.SelectedIndex = SelectMetadataField(box, fields, "OldField");
            if ((string)box.SelectedItem != "OldField") throw new InvalidDataException("Unknown field was broadened.");

            string template = Path.Combine(scratch, "size-test.favenio.json");
            WriteSearch(template, last!);
            byte[] original = File.ReadAllBytes(template);
            string large = new('ä', 180000);
            try
            {
                WriteSearch(template, last! with { More = last.More with { Terms = large, Exclude = large } });
                throw new InvalidOperationException("Oversized template accepted.");
            }
            catch (InvalidDataException) { }
            if (!File.ReadAllBytes(template).SequenceEqual(original)) throw new InvalidDataException("Template overwritten.");
            File.Delete(template);

            var first = hits.Single();
            var second = recording.Hits.Single();
            hits.Add(second);
            SelectThumbnail(first, ModifierKeys.None);
            SelectThumbnail(second, ModifierKeys.Control);
            var tile = new ThumbnailTile(this, first);
            tile.RaiseEvent(new MouseButtonEventArgs(Mouse.PrimaryDevice, Environment.TickCount, MouseButton.Right)
                { RoutedEvent = UIElement.PreviewMouseRightButtonDownEvent });
            if (PrimaryHit() != first || Results.SelectedItems.Count != 2)
                throw new InvalidDataException("Thumbnail context menu lost its target or selection.");
            hits.Remove(second);
            Results.SelectedItem = first;
            RemoveFromResults();
            if (hits.Count != 0) throw new InvalidDataException("Delete did not remove the result.");
            var saved = DecodeRecording(CurrentRecording());
            var repeated = new List<Hit>();
            await Start(repeated);
            var difference = CompareRecordingHits(saved.Hits, repeated);
            if (repeated.Count != 1 || difference.Added.Length != 0 || difference.EarlierOnly.Length != 0)
                throw new InvalidDataException("Removing a row changed the recorded search.");
            var live = last;
            try
            {
                openedRecording = recording;
                SearchOptionsEdited();
                if (!IsRecordedSearch || last != live) throw new InvalidDataException("Recording started a live search.");
                openedRecording = null;
                last = null;
                SearchOptionsEdited();
                if (last != null) throw new InvalidDataException("Template started a live search.");
            }
            finally { openedRecording = null; last = live; }
            await CheckVisualEvidence(path);
            return;
        }

        // Echter Prozessadapter samt Job-Handshake, großer Optionsliste und
        // getrennter Kriterien-/Steuerleitung. Der Test spart nur die Wartezeit.
        string file = Path.Combine(scratch, "criteria-check.json");
        await File.WriteAllTextAsync(file, criteria, limit.Token);
        try
        {
            var spec = last with { More = last.More with { Criteria = criteria, LinesOfExclusions = true,
                Exclude = string.Join("\n", Enumerable.Range(1, 2000).Select(i => $"unmatched-file-{i}.example")) } };
            var resume = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
            int pauses = 0, matches = 0;
            var outcome = await Engine.Run(spec.Arguments(file).Append("--quick-pause-after=0"), line => {
                using var item = System.Text.Json.JsonDocument.Parse(line);
                var row = item.RootElement;
                if (row.TryGetProperty("state", out var state) && state.GetString() == "paused")
                {
                    ++pauses;
                    resume.TrySetResult();
                }
                if (row.GetProperty("type").GetString() == "hitV2") ++matches;
                return Task.CompletedTask;
            }, limit.Token, resume: resume.Task);
            if (outcome.Code != 0 || pauses != 1 || matches != 1)
                throw new InvalidDataException("Quick resume failed: " + outcome.Diagnostics);
        }
        finally { File.Delete(file); }
    }
}
