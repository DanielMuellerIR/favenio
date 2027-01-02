using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Controls.Primitives;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private void SetupQuickOptions()
    {
        QuickName.Content = T("Name", "Name");
        QuickContents.Content = T("Inhalt", "Contents");
        QuickName.Checked += (_, _) => Mode.SelectedIndex = 0;
        QuickContents.Checked += (_, _) => Mode.SelectedIndex = 1;
        AutomationProperties.SetName(QuickName, T("Dateinamen durchsuchen", "Search file names"));
        AutomationProperties.SetName(QuickContents, T("Dateiinhalte durchsuchen", "Search file contents"));
        QuickOptions.Content = T("Weitere Optionen ▾", "More options ▾");
        var menu = new ContextMenu { Placement = PlacementMode.Bottom, PlacementTarget = QuickOptions };
        QuickOptions.ContextMenu = menu;
        QuickOptions.Click += (_, _) => menu.IsOpen = true;
        MenuItem Add(string label, string id, Action action, Func<bool>? state = null)
        {
            var item = new MenuItem { Header = label, IsCheckable = state != null };
            AutomationProperties.SetAutomationId(item, id);
            item.Click += (_, _) => action();
            if (state != null) menu.Opened += (_, _) => item.IsChecked = state();
            menu.Items.Add(item);
            return item;
        }
        Add(T("Dokumenttext", "Document text"), "QuickDocumentText", () => Mode.SelectedIndex = 2, () => Mode.SelectedIndex == 2);
        Add(T("Metadaten", "Metadata"), "QuickMetadata", () => Mode.SelectedIndex = 3, () => Mode.SelectedIndex == 3);
        menu.Items.Add(new Separator());
        foreach (var box in new[] { HiddenFiles, Exact, Regex, Case })
            Add(box.Content.ToString()!, "Quick" + box.Name, () => {
                box.IsChecked = box.IsChecked != true;
                box.RaiseEvent(new RoutedEventArgs(ButtonBase.ClickEvent));
            }, () => box.IsChecked == true);
        var fuzzy = Add(T("Ähnliche Namen", "Similar names"), "QuickSimilarName", () => {
            more = more with { SimilarName = !more.SimilarName };
            SearchOptionsEdited();
        }, () => more.SimilarName);
        menu.Opened += (_, _) => {
            fuzzy.Visibility = Mode.SelectedIndex == 0 ? Visibility.Visible : Visibility.Collapsed;
            fuzzy.IsEnabled = !more.Exact && Regex.IsChecked != true;
        };
        menu.Items.Add(new Separator());
        Add(T("Weitere Suchfilter…", "More search filters…"), "QuickSearchFilters", EditFilters);
    }

    private void SyncQuickMode()
    {
        QuickName.IsChecked = Mode.SelectedIndex == 0;
        QuickContents.IsChecked = Mode.SelectedIndex == 1;
        string? active = Mode.SelectedIndex >= 2 ? Mode.SelectedItem as string : null;
        QuickOptions.Content = active == null ? T("Weitere Optionen ▾", "More options ▾") : active + " ▾";
        AutomationProperties.SetName(QuickOptions, active == null ? T("Weitere Suchoptionen", "More search options") :
            T($"Weitere Suchoptionen – {active}", $"More search options – {active}"));
    }
}
