using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using Microsoft.Win32;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const int FolderComparisonDisplayLimit = 20000;
    private sealed record ComparedPath(string Status, string Path, string Left, string Right, string? Message);
    private sealed record FolderComparisonResult(ComparedPath[] Rows, string Summary, string Diagnostic, bool Complete, long Total);

    private (string Left, string Right)? ChooseComparisonFolders()
    {
        var dialog = new Window { Owner = this, Title = T("Zwei Ordner vergleichen", "Compare two folders"), Width = 560,
            SizeToContent = SizeToContent.Height, ResizeMode = ResizeMode.NoResize, WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var panel = new StackPanel { Margin = new Thickness(16) };
        dialog.Content = panel;
        TextBox Folder(string side, string initial)
        {
            var row = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
            var pick = new Button { Content = T("Ordner wählen…", "Choose folder…"), Margin = new Thickness(8, 0, 0, 0) };
            AutomationProperties.SetName(pick, side + " · " + pick.Content);
            DockPanel.SetDock(pick, Dock.Right);
            row.Children.Add(pick);
            var value = new TextBox { Text = initial, IsReadOnly = true };
            AutomationProperties.SetName(value, side);
            row.Children.Add(value);
            panel.Children.Add(new TextBlock { Text = side, Margin = new Thickness(0, 0, 0, 4) });
            panel.Children.Add(row);
            pick.Click += (_, _) => {
                var picker = new OpenFolderDialog { Title = side };
                if (picker.ShowDialog(dialog) == true) value.Text = picker.FolderName;
            };
            return value;
        }
        var left = Folder(T("Linker Ordner", "Left folder"), roots.Length == 2 ? roots[0] : "");
        var right = Folder(T("Rechter Ordner", "Right folder"), roots.Length == 2 ? roots[1] : "");
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right };
        buttons.Children.Add(new Button { Content = T("Abbrechen", "Cancel"), IsCancel = true, Margin = new Thickness(0, 0, 6, 0) });
        var run = new Button { Content = T("Vergleichen", "Compare"), IsDefault = true };
        buttons.Children.Add(run);
        panel.Children.Add(buttons);
        void Update() => run.IsEnabled = Path.IsPathFullyQualified(left.Text) && Path.IsPathFullyQualified(right.Text);
        left.TextChanged += (_, _) => Update();
        right.TextChanged += (_, _) => Update();
        Update();
        run.Click += (_, _) => dialog.DialogResult = true;
        return dialog.ShowDialog() == true ? (left.Text, right.Text) : null;
    }

    private async Task CompareFolders()
    {
        if (active != null || debounce.IsEnabled) return;
        string title = T("Ordnervergleich", "Folder comparison");
        try
        {
            if (ChooseComparisonFolders() is not { } pair || active != null) return;
            using var owner = active = new CancellationTokenSource(TimeSpan.FromMinutes(5));
            try
            {
                Busy.Visibility = Visibility.Visible;
                Stop.IsEnabled = true;
                Status.Text = title + "…";
                UpdateCount();
                bool localOnly = LocalFileActions;
                var result = await Task.Run(() => RunFolderComparison(pair.Left, pair.Right, localOnly, owner.Token), owner.Token);
                owner.Token.ThrowIfCancellationRequested();
                if (active != owner) return;
                Status.Text = result.Complete ? title : T("Ordnervergleich unvollständig", "Folder comparison incomplete");
                ShowFolderComparison(title, pair.Left, pair.Right, result);
            }
            catch (OperationCanceledException) when (owner.IsCancellationRequested)
            {
                if (active == owner) Status.Text = T("Ordnervergleich abgebrochen", "Folder comparison cancelled");
            }
            finally
            {
                if (active == owner)
                {
                    active = null;
                    Busy.Visibility = Visibility.Collapsed;
                    Stop.IsEnabled = false;
                    UpdateCount();
                }
            }
        }
        catch (Exception ex) { if (!lifetime.IsCancellationRequested) Error(ex); }
    }

    private static async Task<FolderComparisonResult> RunFolderComparison(string left, string right, bool localOnly, CancellationToken token)
    {
        var arguments = new List<string> { "--compare-folders", left, right, "--json" };
        if (localOnly) arguments.Add("--local-only");
        var rows = new List<ComparedPath>();
        string? summary = null;
        long total = 0;
        var outcome = await Engine.Run(arguments, line => {
            using var document = JsonDocument.Parse(line);
            var row = document.RootElement;
            if (row.GetProperty("schemaVersion").GetInt32() != 1)
                throw new InvalidDataException(T("Unbekannte Version des Ordnervergleichs.", "Unknown folder comparison version."));
            switch (row.GetProperty("type").GetString())
            {
                case "folderComparisonSummary": summary = line; break;
                case "folderComparison":
                    string status = row.GetProperty("status").GetString()!;
                    if (status != "equal")
                    {
                        total++;
                        if (rows.Count < FolderComparisonDisplayLimit)
                            rows.Add(new ComparedPath(ComparisonStatus(status), row.GetProperty("relativePath").GetString()!,
                                DescribeComparedEntry(row.GetProperty("left")), DescribeComparedEntry(row.GetProperty("right")),
                                row.TryGetProperty("message", out var error) ? error.GetString() : null));
                    }
                    break;
                default: throw new InvalidDataException(T("Ungültiger Ordnervergleich.", "Invalid folder comparison."));
            }
            return Task.CompletedTask;
        }, token);
        if (summary == null || outcome.Code is not (0 or 1 or 2))
            throw new InvalidDataException(outcome.Diagnostics.Length > 0 ? outcome.Diagnostics :
                T("Der Ordnervergleich lieferte keinen Abschlussbericht.", "The folder comparison returned no summary."));
        using var final = JsonDocument.Parse(summary);
        var data = final.RootElement;
        bool complete = data.GetProperty("complete").GetBoolean();
        var counts = data.GetProperty("counts");
        string description = string.Join(" · ", new[] { "equal", "different", "leftOnly", "rightOnly", "error" }
            .Select(status => $"{counts.GetProperty(status).GetInt64():N0} {ComparisonStatus(status)}"));
        if (!complete) description = T("Vergleich unvollständig", "Comparison incomplete") + " · " + description;
        string diagnostic = data.TryGetProperty("message", out var problem) ? problem.GetString() ?? "" : outcome.Diagnostics;
        return new FolderComparisonResult(rows.ToArray(), description, diagnostic, complete, total);
    }

    private static string ComparisonStatus(string status) => status switch {
        "equal" => T("gleich", "equal"), "different" => T("verschieden", "different"),
        "leftOnly" => T("nur links", "left only"), "rightOnly" => T("nur rechts", "right only"),
        "error" => T("Fehler", "errors"), _ => status
    };

    private static string DescribeComparedEntry(JsonElement entry)
    {
        if (entry.ValueKind == JsonValueKind.Null) return "";
        string? kind = entry.GetProperty("kind").GetString();
        if (entry.TryGetProperty("size", out var size)) return $"{size.GetInt64():N0} B";
        return kind switch { "directory" => T("Ordner", "Folder"), "symlink" => T("Verknüpfung", "Link"),
            "file" => T("Datei", "File"), _ => T("Sonstiges", "Other") };
    }

    private void ShowFolderComparison(string title, string left, string right, FolderComparisonResult result)
    {
        var dialog = new Window { Owner = this, Title = title, Width = 880, Height = 530, MinWidth = 560, MinHeight = 340,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var panel = new DockPanel { Margin = new Thickness(14) };
        dialog.Content = panel;
        var info = new TextBlock { Text = $"{T("Links", "Left")}  {left}\n{T("Rechts", "Right")}  {right}\n{result.Summary}",
            TextWrapping = TextWrapping.Wrap, TextTrimming = TextTrimming.WordEllipsis, MaxHeight = 100,
            Margin = new Thickness(0, 0, 0, 8) };
        if (result.Total > result.Rows.Length)
            info.Text += "\n" + T($"Angezeigt werden die ersten {result.Rows.Length:N0} Unterschiede.",
                $"Showing the first {result.Rows.Length:N0} differences.");
        if (result.Diagnostic.Length > 0) info.Text += "\n" + result.Diagnostic;
        info.ToolTip = info.Text;
        DockPanel.SetDock(info, Dock.Top);
        panel.Children.Add(info);
        var close = new Button { Content = T("Schließen", "Close"), IsCancel = true,
            HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 8, 0, 0) };
        close.Click += (_, _) => dialog.Close();
        DockPanel.SetDock(close, Dock.Bottom);
        panel.Children.Add(close);
        var grid = new DataGrid { ItemsSource = result.Rows, AutoGenerateColumns = false, IsReadOnly = true,
            HeadersVisibility = DataGridHeadersVisibility.Column, SelectionUnit = DataGridSelectionUnit.FullRow,
            EnableRowVirtualization = true, CanUserAddRows = false, CanUserDeleteRows = false };
        AutomationProperties.SetAutomationId(grid, "FolderComparisonResults");
        void Column(string label, string field, DataGridLength width) => grid.Columns.Add(new DataGridTextColumn {
            Header = label, Binding = new Binding(field), Width = width });
        Column(T("Relativer Pfad", "Relative path"), nameof(ComparedPath.Path), new DataGridLength(1, DataGridLengthUnitType.Star));
        Column(T("Status", "Status"), nameof(ComparedPath.Status), new DataGridLength(105));
        Column(T("Links", "Left"), nameof(ComparedPath.Left), new DataGridLength(90));
        Column(T("Rechts", "Right"), nameof(ComparedPath.Right), new DataGridLength(90));
        Column(T("Meldung", "Message"), nameof(ComparedPath.Message), new DataGridLength(145));
        panel.Children.Add(grid);
        dialog.ShowDialog();
    }
}
