using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Threading;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private sealed class ResultFilter(string criteria, string reference, CancellationToken lifetime)
    {
        internal readonly CancellationTokenSource Cancellation = CancellationTokenSource.CreateLinkedTokenSource(lifetime);
        internal readonly List<Hit> Pending = [];
        internal readonly HashSet<Hit> Accepted = [];
        internal readonly string Criteria = criteria, Reference = reference;
        internal Hit[]? RestoreSelection;
        internal bool Running;
        internal string? Error;
    }

    private string resultPathFilter = "";
    private ResultFilter? resultFilter;
    private readonly DispatcherTimer resultFilterDelay = new() { Interval = TimeSpan.FromMilliseconds(140) };
    private Button resetResultFilter = null!;
    private TextBlock resultFilterStatus = null!;
    private event Action? ResultProjectionChanged;
    private bool refreshingResultItems;
    private long resultVersion;
    internal bool HasUnsavedResultsView => resultGrouping != ResultGrouping.None || resultFilter != null;

    private void SetupResults()
    {
        Results.ItemsSource = hits;
        Results.Items.Filter = item => item is Hit hit &&
            (resultFilter == null || resultFilter.Accepted.Contains(hit)) &&
            hit.Path.Contains(resultPathFilter, StringComparison.OrdinalIgnoreCase);
        SetupResultGroups();
        SetupResultPreview();
        Results.Sorting += (_, _) => resultVersion++;
        hits.CollectionChanged += (_, e) => {
            resultVersion++;
            if (e.Action == System.Collections.Specialized.NotifyCollectionChangedAction.Remove)
                ResultProjectionChanged?.Invoke();
        };
        var edit = new Button { Content = T("Trefferliste filtern…", "Filter results…"), Margin = new Thickness(0, 0, 8, 0) };
        AutomationProperties.SetAutomationId(edit, "EditResultFilter");
        edit.Click += (_, _) => EditResultFilter();
        FilterTools.Children.Add(edit);
        resetResultFilter = new Button { Content = T("Trefferfilter zurücksetzen", "Reset result filter"), Margin = new Thickness(0, 0, 8, 0) };
        AutomationProperties.SetAutomationId(resetResultFilter, "ResetResultFilter");
        resetResultFilter.Click += (_, _) => ResetResultFilters();
        FilterTools.Children.Add(resetResultFilter);
        resultFilterStatus = new TextBlock { VerticalAlignment = VerticalAlignment.Center };
        AutomationProperties.SetLiveSetting(resultFilterStatus, AutomationLiveSetting.Polite);
        FilterTools.Children.Add(resultFilterStatus);
        resultFilterDelay.Tick += async (_, _) => { resultFilterDelay.Stop(); await RunResultFilter(); };
        Closed += (_, _) => { ClearViewFilter(); ClearPreviewState(); };
    }

    private void ResetResultFilters()
    {
        ClearViewFilter();
        Narrow.Clear();
        narrowDelay.Stop();
        RefreshResults();
        UpdateCount();
    }

    private void ClearResultState()
    {
        ClearViewFilter();
        ClearPreviewState();
        ResetResultGroups();
        ResultProjectionChanged?.Invoke();
    }

    private void ClearViewFilter()
    {
        resultFilterDelay.Stop();
        var old = resultFilter;
        resultFilter = null;
        if (old == null) return;
        old.Cancellation.Cancel();
        old.Cancellation.Dispose();
    }

    private void ApplyPathFilter()
    {
        narrowDelay.Stop();
        if (Narrow.Text == resultPathFilter) return;
        RefreshResults();
        UpdateCount();
    }

    private void RefreshResults()
    {
        resultPathFilter = Narrow.Text;
        RefreshResultItems();
    }

    private void RefreshResultItems(IEnumerable<Hit>? selected = null)
    {
        resultVersion++;
        selected ??= Results.SelectedItems.OfType<Hit>().ToArray();
        refreshingResultItems = true;
        try
        {
            // ItemCollection.Refresh sendet bei unverändertem Filter-Delegaten
            // nur Reset. Die zugrunde liegende Sicht muss erneut filtern.
            System.Windows.Data.CollectionViewSource.GetDefaultView(hits).Refresh();
            RestoreResultSelection(selected);
        }
        finally { refreshingResultItems = false; }
        UpdatePreview();
        UpdateGroupToggle();
        UpdateResultFilterStatus();
        ResultProjectionChanged?.Invoke();
    }

    private void UpdateResultFilterStatus()
    {
        resetResultFilter.Visibility = resultFilter == null ? Visibility.Collapsed : Visibility.Visible;
        var state = resultFilter;
        resultFilterStatus.Text = state switch {
            null => "",
            { Error: not null } => T("Trefferfilter fehlgeschlagen", "Result filter failed"),
            { Running: true } => T("Treffer werden gefiltert…", "Filtering results…"),
            _ when state.Pending.Count > 0 => T("Treffer werden gefiltert…", "Filtering results…"),
            _ => ""
        };
        resultFilterStatus.ToolTip = state?.Error;
        AutomationProperties.SetHelpText(resultFilterStatus, state?.Error ?? "");
    }

    private void ResultBatchAdded(ICollection<Hit> batch)
    {
        if (batch.Count == 0) return;
        if (!columnDimensions && batch.Any(hit => hit.PixelArea != null))
        {
            columnDimensions = true;
            UpdateResultColumns(true);
        }
        if (resultFilter == null)
        {
            if (resultGrouping != ResultGrouping.None) UpdateGroupToggle();
            ResultProjectionChanged?.Invoke();
            return;
        }
        if (resultFilter is not { Error: null } state) return;
        bool idle = state.Pending.Count == 0 && !state.Running;
        state.Pending.AddRange(batch);
        if (idle && state.Pending.Count > 0) resultFilterDelay.Start();
        UpdateResultFilterStatus();
    }

    private async Task RunResultFilter()
    {
        if (resultFilter is not { Error: null, Running: false } state || state.Pending.Count == 0) return;
        Hit[] batch = state.Pending.ToArray();
        state.Pending.Clear();
        state.Running = true;
        UpdateResultFilterStatus();
        using var limit = CancellationTokenSource.CreateLinkedTokenSource(state.Cancellation.Token);
        limit.CancelAfter(TimeSpan.FromSeconds(25));
        string? root = last?.Roots is [var only] ? only : null;
        try
        {
            var accepted = await Task.Run(() => FilterBatch(state, batch, root, limit.Token), limit.Token);
            if (resultFilter != state) return;
            if (accepted.Length > 0)
            {
                state.Accepted.UnionWith(accepted);
                RefreshResultItems(state.RestoreSelection);
            }
            state.RestoreSelection = null;
        }
        catch (Exception ex)
        {
            if (resultFilter != state) return;
            state.Error = ex is OperationCanceledException ? T("Zeitgrenze des Trefferfilters erreicht.", "The result filter timed out.") : ex.Message;
            state.Pending.Clear();
        }
        finally
        {
            if (resultFilter == state)
            {
                state.Running = false;
                if (state.Pending.Count > 0) resultFilterDelay.Start();
                UpdateResultFilterStatus();
                UpdateCount();
            }
        }
    }

    private async Task<Hit[]> FilterBatch(ResultFilter state, Hit[] batch, string? root, CancellationToken token)
    {
        string list = Path.Combine(scratch, Guid.NewGuid().ToString("N") + ".jsonl");
        // Der Windows-Kern startet einen befristeten Filterprozess. Er erbt
        // nur das Betriebssystem-Handle, nicht den stdin-Puffer des Elternprozesses.
        string criteria = Path.ChangeExtension(list, ".criteria.json");
        try
        {
            await File.WriteAllTextAsync(criteria, state.Criteria, token).ConfigureAwait(false);
            await using (var file = new StreamWriter(list, false, new UTF8Encoding(false, true)) { NewLine = "\n" })
                foreach (var hit in batch) await file.WriteLineAsync(hit.Raw.AsMemory(), token).ConfigureAwait(false);
            var args = new List<string> { $"--filter-results={list}", $"--criteria-file={criteria}", state.Reference };
            if (root != null) args.Add($"--results-root={root}");
            var accepted = new HashSet<string>(StringComparer.Ordinal);
            var outcome = await Engine.Run(args, line => {
                using var record = JsonDocument.Parse(line);
                if (record.RootElement.GetProperty("type").GetString() != "dateResolution") accepted.Add(line);
                return Task.CompletedTask;
            }, token).ConfigureAwait(false);
            if (outcome.Code is not (0 or 1)) throw new InvalidDataException(outcome.Diagnostics);
            // Der Kern liefert passende Originalzeilen zurück. Die Ansicht behält
            // dieselben Hit-Objekte, damit Auswahl und Export ihre Identität behalten.
            return batch.Where(hit => accepted.Contains(hit.Raw)).ToArray();
        }
        finally
        {
            foreach (string temporary in new[] { list, criteria })
                try { File.Delete(temporary); }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
        }
    }

    private void EditResultFilter()
    {
        var dialog = new Window { Owner = this, Title = T("Trefferliste filtern", "Filter results"), Width = 620, MinWidth = 480,
            Height = Math.Min(630, SystemParameters.WorkArea.Height), MinHeight = 440, FontSize = FontSize,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var layout = new DockPanel { Margin = new Thickness(18) };
        dialog.Content = layout;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right,
            Margin = new Thickness(0, 14, 0, 0) };
        DockPanel.SetDock(buttons, Dock.Bottom);
        layout.Children.Add(buttons);
        buttons.Children.Add(new Button { Content = T("Abbrechen", "Cancel"), IsCancel = true, Margin = new Thickness(0, 0, 8, 0) });
        var apply = new Button { Content = T("Übernehmen", "Apply"), IsDefault = true };
        buttons.Children.Add(apply);
        var options = new StackPanel { Margin = new Thickness(0, 0, 8, 0) };
        layout.Children.Add(new ScrollViewer { Content = options, VerticalScrollBarVisibility = ScrollBarVisibility.Auto });
        var readCriteria = BuildCriteriaEditor(options, resultFilter?.Criteria, resultsOnly: true);
        apply.Click += async (_, _) => {
            apply.IsEnabled = false;
            string reference = SearchSpec.DateReference();
            try
            {
                string? criteria = readCriteria();
                if (criteria != null)
                {
                    using var limit = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
                    limit.CancelAfter(TimeSpan.FromSeconds(5));
                    var outcome = await Engine.Run(["--validate-result-filter", "--criteria-file=-", reference],
                        _ => Task.CompletedTask, limit.Token, criteria);
                    if (outcome.Code != 0) throw new InvalidDataException(outcome.Diagnostics);
                }
                if (!dialog.IsVisible) return;
                ClearViewFilter();
                if (criteria != null)
                    resultFilter = new ResultFilter(criteria, reference, lifetime.Token) {
                        RestoreSelection = Results.SelectedItems.OfType<Hit>().ToArray()
                    };
                RefreshResults();
                ResultBatchAdded(hits);
                UpdateCount();
                dialog.DialogResult = true;
            }
            catch (Exception ex) { if (dialog.IsVisible) MessageBox.Show(dialog, ex.Message, "Favenio"); }
            finally { apply.IsEnabled = true; }
        };
        dialog.ShowDialog();
    }
}
