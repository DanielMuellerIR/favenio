using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Windows;
using System.Windows.Controls;

namespace Favenio;

public partial class MainWindow
{
    private sealed record UpdateWindowState(SearchSpec Search, bool Quick, string Narrow, bool Preview,
        double PreviewHeight, double PreviewWidth, bool PreviewRight, bool FileDetails, Rect Bounds, WindowState State);

    private sealed record UpdateColumnState(int Order, double Width, DataGridLengthUnitType Unit,
        ListSortDirection? Sort);

    private UpdateWindowState? updateStartupState;
    private UpdateColumnState[] updateStartupColumns = [];

    internal void RememberUpdateStartupState()
    {
        updateStartupState = CaptureUpdateWindowState();
        updateStartupColumns = CaptureUpdateColumns().ToArray();
    }

    internal bool UpdateWorkInProgress => active != null || debounce.IsEnabled || FileActionInProgress ||
        previewRequest != null || visualEvidenceRequest != null || !cacheRequests.IsEmpty ||
        resultFilter?.Running == true || thumbnailJobs.Count > 0;

    // Setup belässt laufende Programme samt ihrer Dateien in der alten Version.
    // Nur ein unverändertes Startfenster kann ohne Zustandsübertragung neu öffnen.
    internal bool CanRestartAfterUpdate => !UpdateWorkInProgress && !narrowDelay.IsEnabled &&
        markedResults.Count == 0 && previousDrafts.Count == 0 &&
        last == null && hits.Count == 0 && report == null && diagnostics.Length == 0 && !HasUnsavedResultsView &&
        updateStartupState != null && updateStartupState == CaptureUpdateWindowState() &&
        updateStartupColumns.SequenceEqual(CaptureUpdateColumns()) && roots.Length == 1 &&
        string.Equals(roots[0], Environment.GetFolderPath(Environment.SpecialFolder.UserProfile,
            Environment.SpecialFolderOption.DoNotVerify), StringComparison.OrdinalIgnoreCase);

    internal void SetUpdateRestartArguments(ProcessStartInfo start)
    {
        if (quick)
            start.ArgumentList.Add("--quick");
        foreach (string root in roots)
            start.ArgumentList.Add(root);
    }

    private IEnumerable<UpdateColumnState> CaptureUpdateColumns() => Results.Columns.Select(column =>
        new UpdateColumnState(column.DisplayIndex, column.Width.Value, column.Width.UnitType, column.SortDirection));

    private UpdateWindowState CaptureUpdateWindowState() => new(Snapshot(), quick, Narrow.Text,
        previewVisible, previewHeight, previewWidth, previewRight, PreviewDetailsMode.IsChecked == true, RestoreBounds, WindowState);
}
