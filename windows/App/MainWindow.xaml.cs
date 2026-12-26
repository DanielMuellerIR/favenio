using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using System.Windows.Input;
using System.Windows.Media.Imaging;
using System.Windows.Threading;
using Microsoft.Win32;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow : Window
{
    private readonly HitList hits = new();
    private readonly DispatcherTimer debounce = new() { Interval = TimeSpan.FromMilliseconds(320) };
    private readonly DispatcherTimer narrowDelay = new() { Interval = TimeSpan.FromMilliseconds(160) };
    private bool quick, loading;
    private string[] roots = [];
    private Filters more = new();
    private SearchSpec? last;
    private CancellationTokenSource? active;
    private readonly CancellationTokenSource lifetime = new();
    private string? report;
    private string diagnostics = "";
    private readonly string scratch = Directory.CreateTempSubdirectory("Favenio-").FullName;
    private bool previewVisible = true;

    internal MainWindow(bool quickMode, List<string> initial)
    {
        InitializeComponent();
        loading = true;
        Mode.ItemsSource = new[] { T("Name", "Name"), T("Inhalt", "Contents"), T("Dokumenttext", "Document text"), T("Metadaten", "Metadata") };
        Mode.SelectedIndex = 0;
        Search.Content = T("Suchen", "Search");
        Stop.Content = T("Stopp", "Stop");
        Browse.Content = T("Ordner wählen…", "Choose folders…");
        Expand.Content = T("Hauptfenster", "Main window");
        Archives.Content = T("Archive durchsuchen", "Search archives");
        HiddenFiles.Content = T("Versteckte", "Hidden files");
        Regex.Content = T("Regulärer Ausdruck", "Regular expression");
        Case.Content = T("Groß-/Kleinschreibung", "Match case");
        Duplicates.Content = T("Dubletten…", "Duplicates…");
        Export.Content = T("Exportieren…", "Export…");
        FilterHint.Text = T("Treffer nach Pfad filtern", "Filter results by path");
        Report.Content = T("Suchbericht", "Search report");
        string[] columns = [T("Name", "Name"), T("Art", "Kind"), T("Größe", "Size"), T("Geändert", "Modified"), T("Pfad", "Path")];
        for (int i = 0; i < columns.Length; i++) Results.Columns[i].Header = columns[i];
        foreach (var (element, text) in new (FrameworkElement, string)[] {
            (Where, T("Suchordner", "Search folders")), (Mode, T("Suchziel", "Search in")),
            (Query, T("Suchbegriff", "Search term")), (Results, T("Treffer", "Results")), (Narrow, FilterHint.Text),
            (Preview, T("Fundstellenvorschau", "Match preview")) })
        {
            AutomationProperties.SetName(element, text);
            element.ToolTip = text;
        }
        BuildMenus(quickMode);
        Results.ItemsSource = hits;
        Results.SelectionChanged += (_, _) => ShowPreview();
        Results.MouseDoubleClick += async (_, e) => {
            if (e.OriginalSource is DependencyObject o && ItemsControl.ContainerFromElement(Results, o) is DataGridRow)
                await OpenSelected();
        };
        Query.TextChanged += (_, _) => InputChanged();
        Mode.SelectionChanged += (_, _) => InputChanged();
        foreach (var option in new[] { Case, Regex, Archives, HiddenFiles }) option.Click += (_, _) => InputChanged();
        Search.Click += async (_, _) => await Start();
        Stop.Click += (_, _) => Cancel();
        Browse.Click += (_, _) => Pick();
        Expand.Click += (_, _) => SetQuick(false);
        PreviewToggle.Click += (_, _) => TogglePreview(!previewVisible);
        Filters.Click += (_, _) => EditFilters();
        Report.Click += (_, _) => ShowReport();
        Duplicates.Click += async (_, _) => await CheckDuplicates();
        Export.Click += (_, _) => Attempt(SaveResults);
        debounce.Tick += async (_, _) => { debounce.Stop(); await Start(); };
        narrowDelay.Tick += (_, _) => { narrowDelay.Stop(); ApplyFilter(); };
        Narrow.TextChanged += (_, _) => {
            FilterHint.Visibility = Narrow.Text.Length == 0 ? Visibility.Visible : Visibility.Hidden;
            narrowDelay.Stop(); narrowDelay.Start();
        };
        SetQuick(quickMode);
        var home = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        SetRoots(initial.Count > 0 ? initial.ToArray() : [home]);
        DragOver += (_, e) => {
            e.Effects = e.Data.GetDataPresent(DataFormats.FileDrop) ? DragDropEffects.Copy : DragDropEffects.None;
            e.Handled = true;
        };
        Drop += (_, e) => {
            if (e.Data.GetData(DataFormats.FileDrop) is string[] files && files.All(Directory.Exists))
                SetRoots(files);
        };
        ContentRendered += (_, _) => Query.Focus();
        PreviewKeyDown += KeyPressed;
        Closed += (_, _) => {
            lifetime.Cancel(); Cancel(); narrowDelay.Stop();
            try { Directory.Delete(scratch, true); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        };
        loading = false;
        UpdateFilters();
        Reset();
    }

    private void SetQuick(bool value)
    {
        quick = value;
        Title = value ? T("Favenio · Schnellsuche", "Favenio · Quick Search") : "Favenio";
        Icon = BitmapFrame.Create(new Uri("pack://application:,,,/" + (value ? "FavenioQuick.ico" : "Favenio.ico")));
        MinWidth = value ? 670 : 780;
        Width = Math.Min(value ? 810 : 1090, SystemParameters.WorkArea.Width);
        Height = Math.Min(value ? 555 : 750, SystemParameters.WorkArea.Height);
        Expand.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        Options.Visibility = Duplicates.Visibility = Export.Visibility = value ? Visibility.Collapsed : Visibility.Visible;
        if (!value) debounce.Stop();
        TogglePreview(!value);
    }

    private void TogglePreview(bool value)
    {
        previewVisible = value;
        Preview.Visibility = Grip.Visibility = value ? Visibility.Visible : Visibility.Collapsed;
        PreviewRow.Height = new GridLength(value ? 128 : 0);
        PreviewToggle.Content = value ? T("Vorschau aus", "Hide preview") : T("Vorschau ein", "Show preview");
        ShowPreview();
    }

    private void ShowPreview() => Preview.Text = previewVisible && Results.SelectedItem is Hit hit ? hit.PreviewText() : "";

    private void Pick()
    {
        var dialog = new OpenFolderDialog { Multiselect = true, Title = Browse.Content.ToString() };
        if (dialog.ShowDialog(this) == true) SetRoots(dialog.FolderNames);
    }

    private void SetRoots(string[] paths)
    {
        roots = paths.Select(Path.GetFullPath).Distinct(StringComparer.Ordinal).ToArray();
        Where.Text = string.Join("   |   ", roots);
        Where.ToolTip = string.Join(Environment.NewLine, roots);
        InputChanged();
    }

    private void InputChanged()
    {
        if (loading || !quick) return;
        Cancel();
        if (Query.Text.Length == 0) Reset();
        else debounce.Start();
    }

    private void ApplyFilter()
    {
        string filter = Narrow.Text;
        var view = CollectionViewSource.GetDefaultView(hits);
        view.Filter = string.IsNullOrEmpty(filter) ? null :
            value => ((Hit)value).Path.Contains(filter, StringComparison.OrdinalIgnoreCase);
        UpdateCount();
    }

    private void Reset()
    {
        hits.Clear(); Narrow.Clear(); ApplyFilter();
        last = null; report = null; diagnostics = ""; Status.Text = "";
        EmptyTitle.Text = quick ? T("Schnellsuche", "Quick Search") : T("Dateien finden", "Find files");
        EmptyText.Text = quick ? T("Tippe einen Suchbegriff ein.", "Start typing a search term.") :
            T("Wähle einen Ordner und starte die Suche mit der Eingabetaste.", "Choose a folder and press Enter to search.");
        UpdateCount();
    }

    private void UpdateCount()
    {
        int n = Results.Items.Count;
        Count.Text = n == hits.Count ? (n == 1 ? T("1 Treffer", "1 match") : T($"{n:N0} Treffer", $"{n:N0} matches"))
            : T($"{n:N0} von {hits.Count:N0}", $"{n:N0} of {hits.Count:N0}");
        Empty.Visibility = n == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (n == 0 && hits.Count > 0) {
            EmptyTitle.Text = T("Keine Treffer für diesen Pfadfilter", "No matches for this path filter");
            EmptyText.Text = T("Lösche den Filter, um alle Treffer zu sehen.", "Clear the filter to see all matches.");
        }
        Report.IsEnabled = report != null || diagnostics.Length > 0;
        Export.IsEnabled = n > 0;
        Duplicates.IsEnabled = n > 1 && active == null;
    }

    private void Cancel()
    {
        debounce.Stop();
        active?.Cancel();
    }

    private SearchSpec Snapshot() => new(roots, Query.Text, Mode.SelectedIndex, Archives.IsChecked == true,
        Case.IsChecked == true, Regex.IsChecked == true, HiddenFiles.IsChecked == true, more);

    private async Task Start()
    {
        Cancel();
        var spec = Snapshot();
        if (spec.Query.Length == 0 && spec.More.Criteria == null && spec.More.Terms.Trim().Length == 0)
        {
            Reset(); Query.Focus(); return;
        }
        using var owner = active = new CancellationTokenSource();
        Reset();
        last = spec;
        Stop.IsEnabled = true;
        Busy.Visibility = Visibility.Visible;
        EmptyTitle.Text = T("Suche läuft…", "Searching…");
        EmptyText.Text = "";
        var watch = Stopwatch.StartNew();
        var token = owner.Token;
        try
        {
            var result = await Task.Run(() => StreamSearch(spec, owner), token);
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
            EmptyTitle.Text = T("Keine Treffer", "No matches");
            EmptyText.Text = T("Ändere den Suchbegriff oder die Filter.", "Try changing the query or filters.");
        }
        catch (Exception error) when (!token.IsCancellationRequested)
        {
            if (active != owner) return;
            diagnostics = error.Message;
            Status.Text = EmptyTitle.Text = T("Suche fehlgeschlagen", "Search failed");
            EmptyText.Text = diagnostics.Split('\n').LastOrDefault(s => !string.IsNullOrWhiteSpace(s)) ?? "";
        }
        catch (Exception) when (token.IsCancellationRequested)
        {
            if (active == owner && last != null)
                Status.Text = EmptyTitle.Text = T("Suche abgebrochen", "Search cancelled");
        }
        finally
        {
            if (active == owner)
            {
                active = null; Busy.Visibility = Visibility.Hidden; Stop.IsEnabled = false;
                Status.ToolTip = Status.Text; UpdateCount();
            }
        }
    }

    private async Task<Outcome> StreamSearch(SearchSpec spec, CancellationTokenSource owner)
    {
        var token = owner.Token;
        var pending = new List<Hit>();
        var timer = Stopwatch.StartNew();
        string? progress = null, currentReport = null;
        async Task Flush()
        {
            await Dispatcher.InvokeAsync(() => {
                if (active != owner || token.IsCancellationRequested) return;
                hits.Append(pending);
                if (progress != null) Status.Text = progress;
                report = currentReport;
                UpdateCount();
            }, DispatcherPriority.Background, token);
            pending.Clear();
            timer.Restart();
        }
        var result = await Engine.Run(spec.Arguments(), async line => {
            using var record = JsonDocument.Parse(line);
            var row = record.RootElement;
            switch (row.GetProperty("type").GetString())
            {
                case "progress": progress = row.GetProperty("path").GetString(); break;
                case "searchReport": currentReport = line; break;
                case "hitV2":
                    pending.Add(new Hit(line, row.GetProperty("hit"))); break;
                default: throw new InvalidDataException(T("Unbekannter Ergebnistyp.", "Unknown result type."));
            }
            if (pending.Count >= 256 || timer.ElapsedMilliseconds >= 70) await Flush();
        }, token, spec.More.Criteria);
        await Flush();
        return result;
    }
}
