using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Documents;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow : Window
{
    private readonly HitList hits = new();
    private readonly DispatcherTimer debounce = new() { Interval = TimeSpan.FromMilliseconds(600) };
    private readonly DispatcherTimer narrowDelay = new() { Interval = TimeSpan.FromMilliseconds(160) };
    private bool quick, loading, windowModeInitialized;
    private string[] roots = [];
    private Filters more = new();
    private SearchSpec? last;
    private CancellationTokenSource? active;
    private readonly CancellationTokenSource lifetime = new();
    private string? report;
    private string diagnostics = "";
    private readonly string scratch = Directory.CreateTempSubdirectory("Favenio-").FullName;
    private bool previewVisible = true;
    private double previewHeight = 200;

    internal MainWindow(bool quickMode, List<string> initial)
    {
        InitializeComponent();
        loading = true;
        Mode.ItemsSource = new[] { T("Name", "Name"), T("Inhalt", "Contents"), T("Dokumenttext", "Document text"), T("Metadaten", "Metadata") };
        Mode.SelectedIndex = 0;
        FilesOnly.Content = T("Dateien", "Files");
        FoldersOnly.Content = T("Ordner", "Folders");
        Archives.Content = T("In Archiven suchen", "Search archives");
        HiddenFiles.Content = T("Unsichtbare", "Hidden files");
        Exact.Content = T("Genauer Name", "Exact name");
        Regex.Content = T("Regex", "Regex");
        Case.Content = T("Groß/klein beachten", "Match case");
        Duplicates.Content = T("Dubletten prüfen…", "Check duplicates…");
        Export.Content = T("Exportieren…", "Export…");
        Expand.Content = T("Alle in Favenio ↗", "All in Favenio ↗");
        Expand.ToolTip = T("Alle Treffer übernehmen (Strg+Eingabe)", "Show all results in Favenio (Ctrl+Enter)");
        Resume.Content = T("Fortsetzen", "Continue");
        Resume.ToolTip = T("Diese Suche ab der Pause bis zum Ende fortsetzen.", "Continue this search from the pause until completion.");
        FilterHint.Text = T("Treffer nach Pfad filtern", "Filter results by path");
        Report.Content = T("Suchbericht…", "Search report…");
        PreviewToggle.Content = T("Fundstellenvorschau", "Match preview");
        PreviewToggle.IsChecked = previewVisible;
        PreviewHint.SizeChanged += (_, _) => FitSourcePath();
        PreviewHint.Text = T("Treffer auswählen.", "Select a result.");
        string[] columns = [T("Name", "Name"), T("Größe", "Size"), T("Pfad", "Path"), T("Typ", "Type"),
            T("Änderungsdatum", "Date Modified"), T("Erstellungsdatum", "Date Created"), T("Fundstelle", "Match"), T("Maße", "Dimensions")];
        for (int i = 0; i < columns.Length; i++) Results.Columns[i].Header = columns[i];
        foreach (var (element, description) in new (FrameworkElement, string)[] {
            (Where, T("Suchordner", "Search folders")), (Mode, T("Suchziel", "Search in")),
            (Query, T("Suchbegriff", "Search term")), (Results, T("Treffer", "Results")), (Narrow, FilterHint.Text),
            (Search, T("Suchen", "Search")), (Stop, T("Suche stoppen", "Stop search")),
            (Browse, T("Ordner wählen…", "Choose folders…")), (ClearQuery, T("Suchbegriff löschen", "Clear search term")),
            (Preview, T("Fundstellenvorschau", "Match preview")) })
        {
            AutomationProperties.SetName(element, description);
            element.ToolTip = description;
        }
        ReadDefaultColumns();
        BuildMenus(quickMode);
        SetupShell();
        SetupSearchTools();
        Options.SizeChanged += (_, _) => PlaceTemplatesButton();
        SetupRecordings();
        Results.SelectionChanged += (_, _) => UpdatePreview();
        Results.MouseDoubleClick += async (_, e) => {
            if (e.OriginalSource is DependencyObject o && ItemsControl.ContainerFromElement(Results, o) is DataGridRow)
                await OpenSelected();
        };
        Query.TextChanged += (_, _) => {
            UpdateQueryHint();
            InputChanged();
        };
        Mode.SelectionChanged += (_, _) => InputChanged();
        foreach (var option in new[] { Case, Regex, Archives, HiddenFiles }) option.Click += (_, _) => InputChanged();
        Exact.Click += async (_, _) => {
            more = more with { Exact = Exact.IsChecked == true };
            await SearchOptionChanged();
        };
        FilesAndFolders.Checked += async (_, _) => await ChangeScope(0);
        FilesOnly.Checked += async (_, _) => await ChangeScope(1);
        FoldersOnly.Checked += async (_, _) => await ChangeScope(2);
        Search.Click += async (_, _) => await Start();
        ClearQuery.Click += (_, _) => { Query.Clear(); Query.Focus(); };
        Stop.Click += (_, _) => Cancel();
        Browse.Click += (_, _) => Attempt(Pick);
        Expand.Click += (_, _) => SetQuick(false);
        Resume.Click += (_, _) => ResumeQuick();
        PreviewToggle.Click += (_, _) => TogglePreview(PreviewToggle.IsChecked == true);
        Filters.Click += (_, _) => EditFilters();
        CriteriaEnabled.Content = T("Zusätzliche Kriterien", "Additional criteria");
        CriteriaEdit.Content = T("Bearbeiten…", "Edit…");
        CriteriaEdit.Click += (_, _) => EditFilters(true);
        CriteriaEnabled.Click += (_, _) => {
            if (CriteriaEnabled.IsChecked != true)
            {
                disabledCriteria = more.Criteria;
                more = more with { Criteria = null };
                UpdateFilters();
                InputChanged();
            }
            else if (disabledCriteria != null)
            {
                more = more with { Criteria = disabledCriteria };
                disabledCriteria = null;
                UpdateFilters();
                InputChanged();
            }
            else { EditFilters(true); UpdateFilters(); }
        };
        Report.Click += (_, _) => ShowReport();
        Duplicates.Click += async (_, _) => await CheckDuplicates();
        Export.Click += (_, _) => Attempt(SaveResults);
        debounce.Tick += async (_, _) => { debounce.Stop(); await Start(); };
        narrowDelay.Tick += (_, _) => {
            narrowDelay.Stop();
            RefreshResults();
            UpdateCount();
        };
        Narrow.TextChanged += (_, _) => {
            FilterHint.Visibility = Narrow.Text.Length == 0 ? Visibility.Visible : Visibility.Hidden;
            narrowDelay.Stop();
            narrowDelay.Start();
        };
        SetQuick(quickMode);
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        SetRoots(initial.Count > 0 ? initial.ToArray() : [home]);
        SetupResults();
        SetupThumbnails();
        SetupVisualTest();
        UpdatePreview();
        DragOver += (_, e) => {
            e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        };
        Drop += (_, e) => {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.All(Path.IsPathFullyQualified))
                Attempt(() => SetRoots(files));
        };
        ContentRendered += (_, _) => Query.Focus();
        PreviewKeyDown += KeyPressed;
        Closed += (_, _) => {
            StoreResultColumns();
            lifetime.Cancel();
            Cancel();
            narrowDelay.Stop();
            try { Directory.Delete(scratch, true); }
            catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        };
        loading = false;
        SyncSearchOptions();
        UpdateFilters();
        Reset();
    }

    partial void SetupVisualTest();

    private void PlaceTemplatesButton()
    {
        if (quick || Options.ActualWidth <= 0) return;
        // Auf schmalen Bildschirmen die freie Fläche neben „Weitere Filter“
        // nutzen, bevor die Vorlagen allein eine neue Zeile belegen.
        var width = Options.Children.Cast<UIElement>().Where(item => item != Templates)
            .Sum(item => item.DesiredSize.Width) + Templates.DesiredSize.Width;
        var target = width <= Options.ActualWidth ? Options : FilterButtons;
        if (Templates.Parent is Panel current && current != target)
        {
            current.Children.Remove(Templates);
            target.Children.Add(Templates);
        }
    }

    private void SetQuick(bool value)
    {
        bool changingMode = windowModeInitialized;
        if (changingMode && quick == value) return;
        if (changingMode)
        {
            StoreResultColumns();
            debounce.Stop();
            ResumeQuick();
        }
        else Archives.IsChecked = !value;
        quick = value;
        windowModeInitialized = true;
        Title = value ? T("Favenio · Schnellsuche", "Favenio · Quick Search") : "Favenio";
        Icon = BitmapFrame.Create(new Uri("pack://application:,,,/" + (value ? "FavenioQuick.ico" : "Favenio.ico")));
        MinWidth = value ? 540 : 720;
        Width = Math.Min(value ? 706 : 1189, SystemParameters.WorkArea.Width);
        Height = Math.Min(value ? 620 : 692, SystemParameters.WorkArea.Height);
        if (IsLoaded && WindowState == WindowState.Normal)
        {
            Rect area = SystemParameters.WorkArea;
            if (area.Contains(new Point(Left, Top)))
            {
                Left = Math.Clamp(Left, area.Left, Math.Max(area.Left, area.Right - Width));
                Top = Math.Clamp(Top, area.Top, Math.Max(area.Top, area.Bottom - Height));
            }
        }
        SearchRow.Height = value ? 28 : 26;
        if (!changingMode || Math.Abs(previewHeight - 185) < 1)
        {
            previewHeight = value ? 185 : 200;
            if (previewVisible) PreviewRow.Height = new GridLength(previewHeight);
        }
        ScopeColumn.Width = value ? new GridLength(1, GridUnitType.Star) : new GridLength(210);
        Query.FontSize = QueryHint.FontSize = value ? 17 : 13;
        QueryHint.Text = value ? T("Favenio-Schnellsuche…", "Favenio Quick Search…") :
            T("Suchmuster · Eingabetaste startet die Suche", "Search pattern · press Enter to search");
        FilesAndFolders.Content = value ? T("Beides", "Both") : T("Dateien & Ordner", "Files & folders");
        Archives.Content = value ? T("In Archiven", "In archives") : T("In Archiven suchen", "Search archives");
        TextElement.SetFontSize(Options, value ? 12 : 12.5);
        Expand.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        Export.Visibility = Templates.Visibility = Regex.Visibility = Case.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
        if (value)
        {
            SearchRow.Children.Remove(Stop);
            StatusLine.Children.Add(Stop);
        }
        else
        {
            MoreOptions.Children.Remove(CriteriaTools);
            CriteriaTools.Margin = new Thickness(8, 0, 0, 0);
            SearchActions.Children.Add(CriteriaTools);
            if (StatusLine.Children.Contains(Stop))
            {
                StatusLine.Children.Remove(Stop);
                SearchRow.Children.Insert(0, Stop);
            }
            SearchActions.Children.Remove(Report);
            StatusLine.Children.Add(Report);
            Grid.SetColumn(Report, 5);
        }
        Grid.SetRow(StatusLine, value ? 4 : 8);
        StatusLine.Margin = value ? new Thickness(0, 0, 0, 5) : new Thickness(0, 6, 0, 0);
        RestoreResultColumns();
        if (changingMode) ThumbnailModeChanged();
        if (!loading) UpdateCount();
    }

    private void UpdateQueryHint()
    {
        bool empty = Query.Text.Length == 0;
        QueryHint.Visibility = empty ? Visibility.Visible : Visibility.Collapsed;
        ClearQuery.Visibility = empty ? Visibility.Collapsed : Visibility.Visible;
    }

    private void TogglePreview(bool value)
    {
        previewVisible = value;
        PreviewToggle.IsChecked = value;
        UpdatePreview();
    }

    private void UpdatePreview()
    {
        // Eine unbenutzte Vorschau soll in der Miniaturansicht nicht die
        // erste Bildzeile verdecken. Eine Auswahl blendet sie wieder ein.
        bool show = previewVisible && (!ThumbnailsShown || Results.SelectedItem is Hit);
        if (show && PreviewPanel.Visibility != Visibility.Visible)
            PreviewRow.Height = new GridLength(previewHeight);
        else if (!show && PreviewPanel.Visibility == Visibility.Visible)
        {
            previewHeight = Math.Max(100, PreviewRow.ActualHeight);
            PreviewRow.Height = new GridLength(0);
        }
        PreviewPanel.Visibility = Grip.Visibility = show ? Visibility.Visible : Visibility.Collapsed;
        var path = Results.SelectedItem is Hit selected ? selected.Path : T("Treffer auswählen.", "Select a result.");
        PreviewHint.ToolTip = path;
        FitSourcePath();
        RefreshPreview();
    }

    private void FitSourcePath()
    {
        if (PreviewHint.ToolTip is not string path) return;
        double width = PreviewHint.ActualWidth;
        if (width <= 0) { PreviewHint.Text = path; return; }
        var face = new System.Windows.Media.Typeface(PreviewHint.FontFamily, PreviewHint.FontStyle,
            PreviewHint.FontWeight, PreviewHint.FontStretch);
        double Measure(string text) => new System.Windows.Media.FormattedText(text,
            System.Globalization.CultureInfo.CurrentUICulture, FlowDirection.LeftToRight, face,
            PreviewHint.FontSize, System.Windows.Media.Brushes.Black,
            System.Windows.Media.VisualTreeHelper.GetDpi(PreviewHint).PixelsPerDip).WidthIncludingTrailingWhitespace;
        string display = path;
        if (path.Length > 4096 || Measure(path) > width)
        {
            // Die Endung und den Dateinamen sichtbar lassen, auch bei tiefen
            // Archivketten. Nur ein begrenztes Ende zur Breitenmessung verwenden.
            int low = Math.Max(0, path.Length - 4096), high = path.Length;
            while (low < high)
            {
                int middle = low + (high - low) / 2;
                if (Measure("…" + path[middle..]) > width) low = middle + 1;
                else high = middle;
            }
            int slash = path.IndexOfAny(['/', '\\'], low);
            int start = slash >= 0 ? slash : low;
            if (start < path.Length && char.IsLowSurrogate(path[start])) ++start;
            display = "…" + path[start..];
        }
        PreviewHint.Text = display;
    }

    private void Pick()
    {
        var dialog = new OpenFolderDialog { Multiselect = true, Title = AutomationProperties.GetName(Browse) };
        if (dialog.ShowDialog(this) == true) SetRoots(dialog.FolderNames);
    }

    private void SetRoots(string[] paths)
    {
        var chosen = paths.Select(Path.GetFullPath).Distinct(StringComparer.Ordinal).ToArray();
        if (chosen.Length is < 1 or > 16 || chosen.Any(p => System.Text.Encoding.UTF8.GetByteCount(p) > 4096))
            throw new InvalidDataException(T("Bis zu 16 Bereiche mit je 4096 UTF-8-Bytes möglich.",
                "Choose up to 16 scopes, up to 4096 UTF-8 bytes each."));
        roots = chosen;
        static string ScopeName(string path) => Path.GetFileName(Path.TrimEndingDirectorySeparator(path)) is { Length: > 0 } name ? name : path;
        Where.Text = string.Join("   |   ", roots.Select(ScopeName));
        Where.ToolTip = string.Join(Environment.NewLine, roots);
        AutomationProperties.SetHelpText(Where, (string)Where.ToolTip);
        InputChanged();
    }

    private void SyncSearchOptions()
    {
        Exact.IsChecked = more.Exact;
        (more.Scope switch { 1 => FilesOnly, 2 => FoldersOnly, _ => FilesAndFolders }).IsChecked = true;
    }

    private async Task ChangeScope(int scope)
    {
        if (loading || more.Scope == scope) return;
        more = more with { Scope = scope };
        await SearchOptionChanged();
    }

    private async Task SearchOptionChanged()
    {
        if (loading) return;
        UpdateFilters();
        if (quick) InputChanged();
        // Vorlagen und Aufzeichnungen können fremde Netzwerkpfade enthalten.
        // Erst eine ausdrücklich gestartete Suche erlaubt Live-Aktualisierungen.
        else if (last != null && !IsRecordedSearch && HasSearchInput(Snapshot())) await Start();
    }

    private void InputChanged()
    {
        if (loading || !quick) return;
        Cancel();
        Busy.Visibility = Visibility.Collapsed;
        Stop.IsEnabled = false;
        Reset();
        if (HasSearchInput(Snapshot())) debounce.Start();
    }

    private void Reset()
    {
        armedDrag = null;
        ResetRecording();
        ResetThumbnails();
        hits.Clear();
        Narrow.Clear();
        narrowDelay.Stop();
        last = null;
        report = null;
        diagnostics = "";
        Status.Text = quick ? T("Eingabe oder 0,6 s Pause startet die Suche", "Enter or a 0.6 s pause starts the search") :
            T("Bereit.", "Ready.");
        EmptyTitle.Text = EmptyText.Text = "";
        ClearResultState();
        RefreshResults();
        UpdateCount();
    }

    private void UpdateCount()
    {
        int count = ResultCount;
        Count.Text = count == hits.Count ? (count == 1 ? T("1 Treffer", "1 match") : T($"{count:N0} Treffer", $"{count:N0} matches"))
            : T($"{count:N0} von {hits.Count:N0}", $"{count:N0} of {hits.Count:N0}");
        if (VisibleResultCount != count)
            Count.Text += T($" · {VisibleResultCount:N0} aufgeklappt", $" · {VisibleResultCount:N0} expanded");
        Empty.Visibility = count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (count == 0 && hits.Count > 0)
        {
            EmptyTitle.Text = T("Keine Treffer für diesen Filter", "No matches for this filter");
            EmptyText.Text = T("Lösche den Filter, um alle Treffer zu sehen.", "Clear the filter to see all matches.");
        }
        Report.IsEnabled = report != null || diagnostics.Length > 0;
        Export.IsEnabled = count > 0;
        Duplicates.IsEnabled = !IsRecordedSearch && count > 1 && active == null;
        Expand.IsEnabled = last != null || hits.Count > 0;
    }

    private void Cancel()
    {
        debounce.Stop();
        active?.Cancel();
        ResetPause();
    }

    private SearchSpec Snapshot() => new(roots, Query.Text, Mode.SelectedIndex, Archives.IsChecked == true,
        Case.IsChecked == true, Regex.IsChecked == true, HiddenFiles.IsChecked == true, more);

    private static bool HasSearchInput(SearchSpec spec) => spec.Query.Length > 0 ||
        spec.More.Criteria != null || spec.More.Bounds != null || spec.More.Terms.Trim().Length > 0;

    private async Task Start(List<Hit>? comparison = null)
    {
        Cancel();
        var spec = Snapshot();
        if (!HasSearchInput(spec))
        {
            Reset();
            Query.Focus();
            return;
        }
        using var owner = active = new CancellationTokenSource();
        Reset();
        last = spec;
        Stop.IsEnabled = true;
        Busy.Visibility = Visibility.Visible;
        Status.Text = T("Suche läuft…", "Searching…");
        var watch = Stopwatch.StartNew();
        var token = owner.Token;
        bool quickRun = quick;
        try
        {
            var result = await Task.Run(() => StreamSearch(spec, owner, quickRun, comparison), token);
            if (active != owner) return;
            token.ThrowIfCancellationRequested();
            diagnostics = result.Diagnostics;
            if (result.Code is not (0 or 1) || report == null)
                throw new InvalidDataException(diagnostics.Length > 0 ? diagnostics : T("Suchlauf fehlgeschlagen.", "Search failed."));
            Status.Text = T($"Fertig in {watch.Elapsed.TotalSeconds:N2} s", $"Finished in {watch.Elapsed.TotalSeconds:N2} s");
            using var finalReport = JsonDocument.Parse(report);
            if (finalReport.RootElement.GetProperty("state").GetString() != "finished")
                throw new InvalidDataException(T("Suchbericht unvollständig.", "Incomplete search report."));
            if (finalReport.RootElement.GetProperty("coverage").GetString() == "incomplete" || diagnostics.Length > 0)
                Status.Text += T(" · Auslassungen im Bericht", " · See report for omissions");
            EndRecordingSearch("finished");
            EmptyTitle.Text = T("Keine Treffer", "No matches");
            EmptyText.Text = T("Ändere den Suchbegriff oder die Filter.", "Try changing the query or filters.");
        }
        catch (Exception error) when (!token.IsCancellationRequested)
        {
            if (active != owner) return;
            EndRecordingSearch("failed");
            diagnostics = error.Message;
            Status.Text = EmptyTitle.Text = T("Suche fehlgeschlagen", "Search failed");
            EmptyText.Text = diagnostics.Split('\n').LastOrDefault(s => !string.IsNullOrWhiteSpace(s)) ?? "";
        }
        catch (Exception) when (token.IsCancellationRequested)
        {
            if (active == owner && last != null)
            {
                EndRecordingSearch("cancelled");
                Status.Text = EmptyTitle.Text = T("Suche abgebrochen", "Search cancelled");
            }
        }
        finally
        {
            if (active == owner)
            {
                active = null;
                ResetPause();
                Busy.Visibility = Visibility.Collapsed;
                Stop.IsEnabled = false;
                UpdateCount();
            }
        }
    }
}
