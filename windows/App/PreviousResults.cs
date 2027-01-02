using System.ComponentModel;
using System.Text;
using System.Windows;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const int PreviousResultsByteLimit = 8 * 1024 * 1024;
    private const int PreviousResultsHitLimit = 2000;
    private sealed record PreviousSearchDraft(SearchSpec Search, ResultsSnapshot? Results);
    private sealed record FilterSnapshot(string Criteria, string Reference, string? Error, Hit[] Accepted);
    private sealed record ResultsSnapshot(SearchSpec Search, Hit[] Hits, Hit[] Selection, Hit[]? RecordingHits,
        SearchRecording? Recording, int RecordingBytes, string? SearchState, string? Report, string Diagnostics,
        string PathFilter, FilterSnapshot? Filter, ResultGrouping Grouping, string[] CollapsedGroups,
        SortDescription[] Sort, int Bytes, long Version);

    private ResultsSnapshot? CaptureResultsSnapshot()
    {
        if (last == null || active != null || hits.Count > PreviousResultsHitLimit ||
            resultFilter is { Running: true } or { Pending.Count: > 0 }) return null;
        var entries = hits.ToArray();
        var recorded = recordingHits?.ToArray();
        int bytes = Encoding.UTF8.GetByteCount(report ?? "") + Encoding.UTF8.GetByteCount(diagnostics);
        foreach (var hit in entries.Concat(recorded ?? []).Concat(openedRecording?.Hits ?? []).Distinct())
        {
            int length = Encoding.UTF8.GetByteCount(hit.Raw);
            if (length > PreviousResultsByteLimit - bytes) return null;
            bytes += length;
        }
        if (resultFilter?.Criteria is { } criteria) bytes += Encoding.UTF8.GetByteCount(criteria);
        if (bytes > PreviousResultsByteLimit) return null;
        var filter = resultFilter == null ? null : new FilterSnapshot(resultFilter.Criteria, resultFilter.Reference,
            resultFilter.Error, entries.Where(hit => resultFilter.Accepted.Contains(hit)).ToArray());
        return new ResultsSnapshot(last, entries, Results.SelectedItems.OfType<Hit>().ToArray(), recorded, openedRecording,
            recordingHitBytes, recordingSearchState, report, diagnostics, resultPathFilter, filter, resultGrouping,
            resultGroups.Where(entry => !entry.Value.Expanded).Select(entry => entry.Key).ToArray(),
            Results.Items.SortDescriptions.ToArray(), bytes, resultVersion);
    }

    private void RestoreResultsSnapshot(ResultsSnapshot snapshot)
    {
        // Der abgebrochene Prozess besitzt seinen Token bis zum eigenen Abschluss.
        // Seine verspäteten UI-Aktualisierungen gehören zum verlassenen Trefferstand.
        Cancel();
        active = searchOwner = null;
        Stop.IsEnabled = false;
        Busy.Visibility = Visibility.Collapsed;
        Reset();
        last = snapshot.Search;
        openedRecording = snapshot.Recording;
        recordingHits = snapshot.RecordingHits?.ToList();
        recordingHitBytes = snapshot.RecordingBytes;
        recordingSearchState = snapshot.SearchState;
        report = snapshot.Report;
        diagnostics = snapshot.Diagnostics;
        searchChanged = !Snapshot().SameSearch(snapshot.Search);
        UpdateResultColumns();
        Narrow.Text = resultPathFilter = snapshot.PathFilter;
        narrowDelay.Stop();
        if (snapshot.Filter is { } saved)
        {
            resultFilter = new ResultFilter(saved.Criteria, saved.Reference, lifetime.Token) { Error = saved.Error };
            resultFilter.Accepted.UnionWith(saved.Accepted);
        }
        hits.Append(snapshot.Hits.ToList());
        SetGrouping(snapshot.Grouping);
        foreach (var key in snapshot.CollapsedGroups)
            if (resultGroups.TryGetValue(key, out var group)) group.Expanded = false;
        using (Results.Items.DeferRefresh())
        {
            Results.Items.SortDescriptions.Clear();
            foreach (var sort in snapshot.Sort) Results.Items.SortDescriptions.Add(sort);
        }
        foreach (var column in Results.Columns)
        {
            var sort = snapshot.Sort.FirstOrDefault(entry => entry.PropertyName == column.SortMemberPath);
            column.SortDirection = sort.PropertyName == null ? null : sort.Direction;
        }
        RefreshResultItems(snapshot.Selection);
        if (!columnDimensions && snapshot.Hits.Any(hit => hit.PixelArea != null))
        {
            columnDimensions = true;
            UpdateResultColumns(true);
        }
        Status.Text = T("Voriger Trefferstand wiederhergestellt", "Previous results restored");
        UpdateCount();
    }
}
