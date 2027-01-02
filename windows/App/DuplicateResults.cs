using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private sealed record DuplicateGroup(int Number, int Matches, int ArchiveMembers, long Size, string[] Paths, decimal ExtraBytes);

    private void ShowDuplicateResults(string title, JsonElement summary, Hit[] files, string diagnostics)
    {
        var groups = summary.GetProperty("groups").EnumerateArray().Select((group, index) => {
            var members = group.GetProperty("memberIDs").EnumerateArray().Select(id => files[int.Parse(id.GetString()!)]).ToArray();
            long size = group.GetProperty("size").GetInt64();
            return new DuplicateGroup(index + 1, members.Length, members.Count(hit => hit.Archived), size,
                members.Select(hit => hit.Path).ToArray(), (decimal)size * Math.Max(0, members.Length - 1));
        }).ToArray();
        string heading = T($"{groups.Length:N0} Dublettengruppen · {groups.Sum(group => group.ExtraBytes):N0} B in weiteren identischen Treffern",
            $"{groups.Length:N0} duplicate groups · {groups.Sum(group => group.ExtraBytes):N0} B in extra identical results");
        if (!summary.GetProperty("complete").GetBoolean())
            heading += "\n" + T("Prüfung unvollständig", "Incomplete check") + "\n" + diagnostics;
        string issues = string.Join("\n", summary.GetProperty("issues").EnumerateArray().Select(issue => issue.GetProperty("message").GetString()));
        var dialog = new Window { Owner = this, Title = title, Width = 810, Height = 500, MinWidth = 510, MinHeight = 330,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var body = new DockPanel { Margin = new Thickness(14) };
        dialog.Content = body;
        var labels = new TextBlock { Text = heading, ToolTip = heading, TextWrapping = TextWrapping.Wrap,
            TextTrimming = TextTrimming.WordEllipsis, MaxHeight = 86, Margin = new Thickness(0, 0, 0, 8) };
        DockPanel.SetDock(labels, Dock.Top);
        body.Children.Add(labels);
        var actions = new WrapPanel { Margin = new Thickness(0, 8, 0, 0) };
        DockPanel.SetDock(actions, Dock.Bottom);
        body.Children.Add(actions);
        var copy = new Button { Content = T("Pfade der Gruppe kopieren", "Copy group paths"), Margin = new Thickness(0, 0, 8, 0) };
        actions.Children.Add(copy);
        if (issues.Length > 0)
        {
            var errors = new Button { Content = T("Auslassungen anzeigen", "Show omissions"), Margin = new Thickness(0, 0, 8, 0) };
            errors.Click += (_, _) => {
                var message = new Window { Owner = dialog, Title = T("Auslassungen", "Omissions"), Width = 560, Height = 360,
                    WindowStartupLocation = WindowStartupLocation.CenterOwner, Content = new TextBox { Text = issues,
                        IsReadOnly = true, TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto,
                        Padding = new Thickness(8) } };
                message.ShowDialog();
            };
            actions.Children.Add(errors);
        }
        var close = new Button { Content = T("Schließen", "Close"), IsCancel = true };
        close.Click += (_, _) => dialog.Close();
        actions.Children.Add(close);
        var panes = new Grid();
        panes.RowDefinitions.Add(new RowDefinition());
        panes.RowDefinitions.Add(new RowDefinition());
        body.Children.Add(panes);
        var table = new DataGrid { ItemsSource = groups, AutoGenerateColumns = false, IsReadOnly = true,
            CanUserAddRows = false, CanUserDeleteRows = false, EnableRowVirtualization = true, SelectionMode = DataGridSelectionMode.Single,
            HeadersVisibility = DataGridHeadersVisibility.Column, SelectionUnit = DataGridSelectionUnit.FullRow };
        AutomationProperties.SetAutomationId(table, "DuplicateGroups");
        void AddColumn(string label, string field, double width, bool bytes = false)
        {
            var binding = new Binding(field);
            if (bytes) binding.StringFormat = "{0:N0} B";
            table.Columns.Add(new DataGridTextColumn { Header = label, Binding = binding, Width = new DataGridLength(width) });
        }
        AddColumn(T("Gruppe", "Group"), nameof(DuplicateGroup.Number), 72);
        AddColumn(T("Treffer", "Results"), nameof(DuplicateGroup.Matches), 68);
        AddColumn(T("Archivmitglieder", "Archive members"), nameof(DuplicateGroup.ArchiveMembers), 128);
        AddColumn(T("Dateigröße", "File size"), nameof(DuplicateGroup.Size), 124, true);
        AddColumn(T("Weitere identische Daten", "Extra identical data"), nameof(DuplicateGroup.ExtraBytes), 171, true);
        panes.Children.Add(table);
        var paths = new ListBox { Margin = new Thickness(0, 7, 0, 0) };
        AutomationProperties.SetName(paths, T("Pfade der ausgewählten Gruppe", "Paths in the selected group"));
        Grid.SetRow(paths, 1);
        panes.Children.Add(paths);
        void Update()
        {
            paths.ItemsSource = (table.SelectedItem as DuplicateGroup)?.Paths;
            copy.IsEnabled = table.SelectedItem is DuplicateGroup;
        }
        table.SelectionChanged += (_, _) => Update();
        table.SelectedIndex = groups.Length > 0 ? 0 : -1;
        copy.Click += (_, _) => Attempt(() => {
            if (table.SelectedItem is DuplicateGroup group) Clipboard.SetText(string.Join(Environment.NewLine, group.Paths));
        });
        Update();
        dialog.ShowDialog();
    }
}
