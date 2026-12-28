using System.IO;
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
            File.WriteAllText(request + ".hwnd", handle.ToString());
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
                await SearchOptionChanged();
                if (!IsRecordedSearch || last != live) throw new InvalidDataException("Recording started a live search.");
                openedRecording = null;
                last = null;
                await SearchOptionChanged();
                if (last != null) throw new InvalidDataException("Template started a live search.");
            }
            finally { openedRecording = null; last = live; }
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
