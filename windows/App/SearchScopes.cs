using Microsoft.Win32;
using System.Collections.ObjectModel;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private void SetupSearchTools()
    {
        var file = (MenuItem)MenuBar.Items[0];
        var edit = new MenuItem { Header = T("Suchbereiche bearbeiten…", "Edit search scopes…"), InputGestureText = "Ctrl+Shift+O" };
        file.Items.Insert(1, edit);
        edit.Click += (_, _) => Attempt(EditScopes);
        PreviewKeyDown += (_, e) => {
            if (e.Key != Key.O || Keyboard.Modifiers != (ModifierKeys.Control | ModifierKeys.Shift)) return;
            e.Handled = true;
            Attempt(EditScopes);
        };
        var title = T("Regex-Vorlagen", "Regex templates");
        var menu = new MenuItem { Header = title };
        ((MenuItem)MenuBar.Items[1]).Items.Add(menu);
        Templates.Content = title + " ▾";
        var popup = new ContextMenu { PlacementTarget = Templates,
            Placement = System.Windows.Controls.Primitives.PlacementMode.Bottom };
        Templates.Click += (_, _) => popup.IsOpen = true;
        using var stream = typeof(MainWindow).Assembly.GetManifestResourceStream("Favenio.RegexTemplates.json")!;
        using var catalog = JsonDocument.Parse(stream);
        foreach (ItemsControl target in new ItemsControl[] { menu, popup })
        {
            string? category = null;
            foreach (var item in catalog.RootElement.EnumerateArray())
            {
                string Label(string key) => item.GetProperty(key)[German ? 0 : 1].GetString()!;
                if (category != Label("category"))
                {
                    if (category != null) target.Items.Add(new Separator());
                    category = Label("category");
                    target.Items.Add(new MenuItem { Header = category, IsEnabled = false });
                }
                var pattern = item.GetProperty("regex").GetString()!;
                var choice = new MenuItem { Header = Label("name"),
                    ToolTip = pattern + Environment.NewLine + T("z. B. ", "e.g. ") + Label("example") };
                target.Items.Add(choice);
                choice.Click += (_, _) => {
                    Regex.IsChecked = true;
                    Query.Text = pattern;
                    Query.Focus(); Query.SelectAll();
                    UpdateFilters();
                    InputChanged();
                };
            }
        }
    }

    private void EditScopes()
    {
        var draft = new ObservableCollection<string>(roots);
        var dialog = new Window { Owner = this, Title = T("Suchbereiche", "Search scopes"),
            Width = 660, Height = 390, MinWidth = 490, MinHeight = 260,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var layout = new DockPanel { Margin = new Thickness(14) };
        dialog.Content = layout;
        var list = new ListBox { ItemsSource = draft, SelectedIndex = 0 };
        AutomationProperties.SetName(list, T("Dateien und Ordner", "Files and folders"));
        var tools = new WrapPanel { Margin = new Thickness(0, 0, 0, 8) };
        var controls = new WrapPanel { HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0, 10, 0, 0) };
        DockPanel.SetDock(tools, Dock.Top); DockPanel.SetDock(controls, Dock.Bottom);
        layout.Children.Add(tools); layout.Children.Add(controls); layout.Children.Add(list);
        Button Add(Panel row, string label, Action action)
        {
            var button = new Button { Content = label, Padding = new Thickness(10, 4, 10, 4), Margin = new Thickness(0, 2, 6, 2) };
            button.Click += (_, _) => {
                try { action(); } catch (Exception ex) { MessageBox.Show(dialog, ex.Message, "Favenio"); }
            };
            row.Children.Add(button); return button;
        }
        void Append(IEnumerable<string> selected)
        {
            var extra = selected.Except(draft, StringComparer.Ordinal).ToArray();
            if (extra.Length + draft.Count > 16 || extra.Any(s => Encoding.UTF8.GetByteCount(s) > 4096))
                throw new InvalidDataException(T("Bis zu 16 Bereiche mit je 4096 UTF-8-Bytes möglich.",
                    "Choose up to 16 scopes, up to 4096 UTF-8 bytes each."));
            foreach (var item in extra) draft.Add(item);
            list.SelectedIndex = draft.Count - 1;
        }
        Add(tools, T("Dateien…", "Files…"), () => {
            var pick = new OpenFileDialog { Multiselect = true };
            if (pick.ShowDialog(dialog) == true) Append(pick.FileNames);
        });
        Add(tools, T("Ordner…", "Folders…"), () => {
            var pick = new OpenFolderDialog { Multiselect = true };
            if (pick.ShowDialog(dialog) == true) Append(pick.FolderNames);
        });
        Add(tools, T("Entfernen", "Remove"), () => {
            int index = list.SelectedIndex;
            if (index >= 0) { draft.RemoveAt(index); list.SelectedIndex = Math.Min(index, draft.Count - 1); }
        });
        void Move(int direction)
        {
            int index = list.SelectedIndex, next = index + direction;
            if (index >= 0 && next >= 0 && next < draft.Count) { draft.Move(index, next); list.SelectedIndex = next; }
        }
        Add(tools, T("Nach oben", "Move up"), () => Move(-1));
        Add(tools, T("Nach unten", "Move down"), () => Move(1));
        Add(controls, T("Abbrechen", "Cancel"), () => dialog.DialogResult = false).IsCancel = true;
        var apply = Add(controls, T("Übernehmen", "Apply"), () => dialog.DialogResult = true);
        apply.IsDefault = true;
        apply.IsEnabled = draft.Count is > 0 and <= 16;
        draft.CollectionChanged += (_, _) => apply.IsEnabled = draft.Count is > 0 and <= 16;
        if (dialog.ShowDialog() == true) SetRoots(draft.ToArray());
    }
}
