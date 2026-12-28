using System.IO;
using System.Security;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using Microsoft.Win32;

namespace Favenio;

public partial class MainWindow
{
    private const string ResultColumnsKey = @"Software\Favenio\ResultColumns";
    private sealed record ColumnPreference(string Id, double Width);
    private string? originalColumns;
    private (DataGridColumn Column, DataGridLength Width)[] defaultColumns = [];
    private string ColumnPreferenceName => quick ? "Quick" : "Main";

    private void ReadDefaultColumns() => defaultColumns = Results.Columns
        .Select(column => (column, column.Width)).ToArray();

    private void RestoreResultColumns()
    {
        Results.RowHeight = quick ? 20 : 24;
        Results.ColumnHeaderHeight = quick ? 28 : 24;
        TableBands.SetResourceReference(Border.BackgroundProperty, quick ? "QuickTableBands" : "MainTableBands");

        for (int i = 0, visibleIndex = 0; i < defaultColumns.Length; i++)
        {
            var (column, width) = defaultColumns[i];
            if (quick && i is not (0 or 2))
            {
                Results.Columns.Remove(column);
                continue;
            }
            if (!Results.Columns.Contains(column)) Results.Columns.Insert(visibleIndex, column);
            column.MinWidth = quick ? (i == 0 ? 120 : 140) : i == 2 ? 120 : 40;
            column.Width = quick ? (i == 0 ? new DataGridLength(362) : new DataGridLength(294)) : width;
            // Auf einem 1024-Pixel-Desktop alle acht Spalten sichtbar halten.
            if (!quick && Width < 1160)
            {
                int[] compact = [176, 68, 160, 90, 125, 125, 96, 76];
                column.Width = compact[i];
            }
            column.DisplayIndex = visibleIndex++;
        }
        try
        {
            using var preferences = Registry.CurrentUser.OpenSubKey(ResultColumnsKey);
            if (preferences?.GetValue(ColumnPreferenceName) is string { Length: > 0 and <= 4096 } saved &&
                JsonSerializer.Deserialize<ColumnPreference?[]>(saved) is { } entries)
            {
                var remaining = Results.Columns.ToDictionary(column => column.SortMemberPath, StringComparer.Ordinal);
                int next = 0;
                foreach (var entry in entries)
                {
                    if (entry?.Id == null || !remaining.Remove(entry.Id, out var column)) continue;
                    if (double.IsFinite(entry.Width) && entry.Width >= column.MinWidth && entry.Width <= 10_000)
                        column.Width = entry.Width;
                    column.DisplayIndex = next++;
                }
            }
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException or JsonException) { }
        originalColumns = CaptureResultColumns();
    }

    private string CaptureResultColumns() => JsonSerializer.Serialize(Results.Columns
        .OrderBy(column => column.DisplayIndex)
        .Select(column => new ColumnPreference(column.SortMemberPath, column.Width.Value)));

    private void StoreResultColumns()
    {
        string layout = CaptureResultColumns();
        if (layout == originalColumns) return;
        try
        {
            using var preferences = Registry.CurrentUser.CreateSubKey(ResultColumnsKey);
            preferences.SetValue(ColumnPreferenceName, layout);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException) { }
    }
}
