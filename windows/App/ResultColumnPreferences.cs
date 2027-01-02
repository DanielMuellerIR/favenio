using System.IO;
using System.Security;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using Microsoft.Win32;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    public static readonly DependencyProperty TwoLinePathsProperty = DependencyProperty.Register(
        nameof(TwoLinePaths), typeof(bool), typeof(MainWindow), new PropertyMetadata(false));

    public bool TwoLinePaths
    {
        get => (bool)GetValue(TwoLinePathsProperty);
        private set => SetValue(TwoLinePathsProperty, value);
    }

    private string ResultColumnsKey => RegistryPreferencesKey("ResultColumns");
    private sealed record ColumnPreference(string Id, double Width, bool? Visible = null);
    private (DataGridColumn Column, DataGridLength Width)[] defaultColumns = [];
    private ColumnPreference[] columnPreferences = [];
    private string? originalColumns, columnLayoutKey;
    private bool columnDimensions;

    private void ReadDefaultColumns()
    {
        defaultColumns = Results.Columns.Select(column => (column, column.Width)).ToArray();
        ColumnsButton.Content = T("Spalten ▾", "Columns ▾");
        var choices = new ContextMenu { Placement = PlacementMode.Bottom, PlacementTarget = ColumnsButton };
        ColumnsButton.ContextMenu = choices;
        ColumnsButton.Click += (_, _) => choices.IsOpen = true;
        choices.Opened += (_, _) => {
            choices.Items.Clear();
            var twoLines = new MenuItem { Header = T("Name und Pfad zweizeilig", "Name and path on two lines"),
                IsCheckable = true, IsChecked = TwoLinePaths };
            System.Windows.Automation.AutomationProperties.SetAutomationId(twoLines, "TwoLineResultPaths");
            twoLines.Click += (_, _) => SetTwoLinePaths(twoLines.IsChecked, persist: true);
            choices.Items.Add(twoLines);
            choices.Items.Add(new Separator());
            foreach (var (column, _) in defaultColumns)
            {
                string id = column.SortMemberPath;
                var item = new MenuItem { Header = column.Header, IsCheckable = true, IsChecked = Results.Columns.Contains(column),
                    IsEnabled = id != "Name" && !(id == "Path" && TwoLinePaths), StaysOpenOnClick = true };
                item.Click += (_, _) => {
                    var existing = CaptureResultColumns().ToList();
                    int index = existing.FindIndex(entry => entry.Id == id);
                    if (index >= 0) existing[index] = existing[index] with { Visible = item.IsChecked };
                    else existing.Add(new ColumnPreference(id, 0, item.IsChecked));
                    columnPreferences = existing.ToArray();
                    ApplyResultColumns(last?.Mode ?? Mode.SelectedIndex);
                    StoreResultColumns();
                };
                choices.Items.Add(item);
            }
        };
    }

    private void UpdateResultColumns(bool dimensionsChanged = false)
    {
        int mode = last?.Mode ?? Mode.SelectedIndex;
        if (mode < 0) return;
        string window = quick ? "Quick" : "Main";
        string key = window + "." + new[] { "Name", "Contents", "Document", "Metadata" }[mode];
        if (columnLayoutKey != key)
        {
            StoreResultColumns();
            columnLayoutKey = key;
            columnPreferences = ReadColumnPreferences(key, mode == 0 ? window : null);
            TwoLinePaths = ReadTwoLinePaths(key);
        }
        else if (dimensionsChanged)
        {
            StoreResultColumns();
            columnPreferences = CaptureResultColumns();
        }
        else return;
        UpdateResultDensity();
        ApplyResultColumns(mode);
        originalColumns = JsonSerializer.Serialize(CaptureResultColumns());
    }

    private bool ReadTwoLinePaths(string key)
    {
        try
        {
            using var preferences = Registry.CurrentUser.OpenSubKey(ResultColumnsKey);
            return preferences?.GetValue(key + ".TwoLinePaths") is 1;
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException) { return false; }
    }

    private void SetTwoLinePaths(bool value, bool persist)
    {
        if (value == TwoLinePaths) return;
        columnPreferences = CaptureResultColumns();
        TwoLinePaths = value;
        ApplyResultColumns(last?.Mode ?? Mode.SelectedIndex);
        UpdateResultDensity();
        if (!persist || columnLayoutKey == null) return;
        try
        {
            using var preferences = Registry.CurrentUser.CreateSubKey(ResultColumnsKey);
            preferences.SetValue(columnLayoutKey + ".TwoLinePaths", value ? 1 : 0, RegistryValueKind.DWord);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or SecurityException) { }
        StoreResultColumns();
    }

    private void UpdateResultDensity()
    {
        Results.RowHeight = TwoLinePaths ? 38 : quick ? 20 : 24;
        Results.ColumnHeaderHeight = quick ? 28 : 24;
        if (TwoLinePaths) TableBands.Background = null;
        else TableBands.SetResourceReference(Border.BackgroundProperty, quick ? "QuickTableBands" : "MainTableBands");
    }

    private ColumnPreference[] ReadColumnPreferences(string key, string? old)
    {
        try
        {
            using var preferences = Registry.CurrentUser.OpenSubKey(ResultColumnsKey);
            if ((preferences?.GetValue(key) ?? (old != null ? preferences?.GetValue(old) : null))
                is string { Length: > 0 and <= 4096 } saved)
                return (JsonSerializer.Deserialize<ColumnPreference?[]>(saved) ?? [])
                    .OfType<ColumnPreference>().Where(entry => entry.Id != null).DistinctBy(entry => entry.Id).ToArray();
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException or JsonException) { }
        return [];
    }

    private void ApplyResultColumns(int mode)
    {
        int[] defaults = (quick, mode == 0) switch {
            (true, true) => [0, 2],
            (true, false) => [0, 6, 2],
            (false, true) => [0, 1, 2, 3, 4, 5],
            _ => [0, 6, 2, 1, 3, 4]
        };
        var standard = defaults.Select(i => defaultColumns[i].Column.SortMemberPath).ToHashSet(StringComparer.Ordinal);
        if (columnDimensions) standard.Add("PixelArea");
        var columns = defaultColumns.ToDictionary(item => item.Column.SortMemberPath, StringComparer.Ordinal);
        var visible = new List<DataGridColumn>();
        var order = columnPreferences.Select(entry => entry.Id).Concat(defaults.Select(i => defaultColumns[i].Column.SortMemberPath))
            .Concat(columns.Keys).Distinct(StringComparer.Ordinal);
        foreach (var id in order)
        {
            if (!columns.TryGetValue(id, out var item) || TwoLinePaths && id == "Path") continue;
            var preference = columnPreferences.FirstOrDefault(entry => entry.Id == id);
            if (id != "Name" && !(preference?.Visible ?? standard.Contains(id))) continue;
            var (column, width) = item;
            column.MinWidth = quick ? id switch { "Name" => 100, "Path" => 120, _ => 40 } : id == "Path" ? 120 : 40;
            int[] compact = [176, 68, 160, 90, 125, 125, 96, 76];
            column.Width = preference is { Width: var saved } &&
                double.IsFinite(saved) && saved >= column.MinWidth && saved <= 10_000 ? new DataGridLength(saved) :
                quick ? new DataGridLength(id switch { "Name" => mode == 0 ? 290 : 210, "Path" => mode == 0 ? 220 : 170, "MatchText" => 120, _ => width.Value }) :
                id == "MatchText" ? new DataGridLength(155) : Width < 1160 ?
                    new DataGridLength(compact[Array.IndexOf(defaultColumns, item)]) : width;
            visible.Add(column);
        }
        foreach (var column in Results.Columns.Except(visible).ToArray()) Results.Columns.Remove(column);
        for (int i = 0; i < visible.Count; i++)
        {
            if (!Results.Columns.Contains(visible[i])) Results.Columns.Insert(i, visible[i]);
            visible[i].DisplayIndex = i;
        }
    }

    private ColumnPreference[] CaptureResultColumns()
    {
        var displayed = Results.Columns.OrderBy(column => column.DisplayIndex)
            .Select(column => new ColumnPreference(column.SortMemberPath, column.Width.Value,
                columnPreferences.FirstOrDefault(entry => entry.Id == column.SortMemberPath)?.Visible)).ToList();
        if (TwoLinePaths)
        {
            int pathIndex = Array.FindIndex(columnPreferences, entry => entry.Id == "Path");
            // Die zweizeilige Darstellung blendet die alte Pfadspalte nur
            // vorübergehend aus. Ihr Platz bleibt in der Spaltenordnung erhalten.
            if (pathIndex >= 0)
            {
                int next = displayed.FindIndex(entry => columnPreferences.Skip(pathIndex + 1).Any(saved => saved.Id == entry.Id));
                displayed.Insert(next < 0 ? displayed.Count : next, columnPreferences[pathIndex]);
            }
        }
        return displayed.Concat(columnPreferences.Where(entry => displayed.All(column => column.Id != entry.Id))).ToArray();
    }

    private void StoreResultColumns()
    {
        if (columnLayoutKey == null) return;
        string layout = JsonSerializer.Serialize(CaptureResultColumns());
        if (layout == originalColumns) return;
        try
        {
            using var preferences = Registry.CurrentUser.CreateSubKey(ResultColumnsKey);
            preferences.SetValue(columnLayoutKey, layout);
            originalColumns = layout;
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException or SecurityException) { }
    }
}
