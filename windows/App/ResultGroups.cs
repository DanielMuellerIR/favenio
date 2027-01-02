using System.Collections;
using System.ComponentModel;
using System.Globalization;
using System.Runtime.CompilerServices;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private ResultGrouping resultGrouping;
    private ConditionalWeakTable<Hit, ResultGroup> resultMembership = new();
    private readonly Dictionary<string, ResultGroup> resultGroups = new(StringComparer.Ordinal);
    private bool changingAllGroups, pruningResultSelection;
    private Button expandGroups = null!, collapseGroups = null!;
    private ComboBox grouping = null!;

    private sealed class ResultGroup(string title, Action updated) : INotifyPropertyChanged
    {
        private bool expanded = true;
        public string Title { get; } = title;
        public bool Expanded
        {
            get => expanded;
            set
            {
                if (expanded == value) return;
                expanded = value;
                PropertyChanged?.Invoke(this, new PropertyChangedEventArgs(nameof(Expanded)));
                updated();
            }
        }
        public event PropertyChangedEventHandler? PropertyChanged;
    }

    private sealed class GroupOrder : IComparer
    {
        public int Compare(object? x, object? y) =>
            StringComparer.CurrentCultureIgnoreCase.Compare(Name(x).Title, Name(y).Title);

        private static ResultGroup Name(object? value) => (ResultGroup)((CollectionViewGroup)value!).Name;
    }

    private sealed class GroupBy(Func<Hit, ResultGroup> group) : GroupDescription
    {
        public override object GroupNameFromItem(object item, int level, CultureInfo culture) => group((Hit)item);
    }

    private void SetupResultGroups()
    {
        ResultTools.Children.Add(new TextBlock { Text = T("Gruppieren", "Group by"),
            VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(8, 0, 8, 0) });
        grouping = new ComboBox { ItemsSource = new[] { T("Keine", "None"), T("Nach Ordner", "By folder"),
            T("Nach Endung", "By extension"), T("Nach Quellarchiv", "By source archive") }, SelectedIndex = 0,
            Margin = new Thickness(0, 0, 8, 0) };
        AutomationProperties.SetName(grouping, T("Treffer gruppieren", "Group results"));
        AutomationProperties.SetAutomationId(grouping, "ResultGroup");
        grouping.SelectionChanged += (_, _) => SetGrouping((ResultGrouping)grouping.SelectedIndex);
        ResultTools.Children.Add(grouping);
        Button GroupButton(string title, string id, bool expand)
        {
            var button = new Button { Content = title, Margin = new Thickness(0, 0, 8, 0), IsEnabled = false };
            AutomationProperties.SetAutomationId(button, id);
            button.Click += (_, _) => SetAllResultGroups(expand);
            ResultTools.Children.Add(button);
            return button;
        }
        expandGroups = GroupButton(T("Alle aufklappen", "Expand all"), "ExpandAllGroups", true);
        collapseGroups = GroupButton(T("Alle einklappen", "Collapse all"), "CollapseAllGroups", false);

        // Die Gruppenköpfe bleiben WPF-Container und werden nie zu Trefferzeilen.
        var expander = new FrameworkElementFactory(typeof(Expander));
        expander.SetBinding(Expander.IsExpandedProperty, new Binding("Name.Expanded") { Mode = BindingMode.TwoWay });
        expander.SetBinding(FrameworkElement.ToolTipProperty, new Binding("Name.Title"));
        expander.SetBinding(AutomationProperties.NameProperty, new Binding("Name.Title"));
        expander.SetBinding(HeaderedContentControl.HeaderProperty, new Binding());
        var label = new FrameworkElementFactory(typeof(TextBlock));
        label.SetValue(TextBlock.TextTrimmingProperty, TextTrimming.CharacterEllipsis);
        var display = new MultiBinding { StringFormat = "{0} ({1:N0})" };
        display.Bindings.Add(new Binding("Name.Title"));
        display.Bindings.Add(new Binding("ItemCount"));
        label.SetBinding(TextBlock.TextProperty, display);
        expander.SetValue(HeaderedContentControl.HeaderTemplateProperty, new DataTemplate { VisualTree = label });
        expander.AppendChild(new FrameworkElementFactory(typeof(ItemsPresenter)));
        var container = new Style(typeof(GroupItem));
        container.Setters.Add(new Setter(Control.TemplateProperty, new ControlTemplate(typeof(GroupItem)) { VisualTree = expander }));
        Results.GroupStyle.Add(new GroupStyle { ContainerStyle = container });
        VirtualizingPanel.SetIsVirtualizingWhenGrouping(Results, true);

        Results.SelectionChanged += (_, _) => DiscardHiddenResultSelection();
        Results.ContextMenuOpening += (_, e) => {
            if (e.OriginalSource is FrameworkElement { DataContext: CollectionViewGroup })
            {
                Results.UnselectAll();
                e.Handled = true;
            }
        };
    }

    private void SetGrouping(ResultGrouping mode)
    {
        if (mode == resultGrouping) return;
        var selected = Results.SelectedItems.OfType<Hit>().ToArray();
        refreshingResultItems = true;
        try
        {
            using (Results.Items.DeferRefresh())
            {
                Results.Items.GroupDescriptions.Clear();
                resultGrouping = mode;
                ResetResultGroups();
                if (resultGrouping != ResultGrouping.None)
                    Results.Items.GroupDescriptions.Add(new GroupBy(GroupFor) { CustomSort = new GroupOrder() });
            }
            RestoreResultSelection(selected);
        }
        finally { refreshingResultItems = false; }
        grouping.SelectedIndex = (int)mode;
        resultVersion++;
        UpdatePreview();
        UpdateGroupToggle();
        UpdateCount();
        ResultProjectionChanged?.Invoke();
    }

    private void ResetResultGroups()
    {
        resultMembership = new();
        resultGroups.Clear();
    }

    private ResultGroup GroupFor(Hit hit) => resultMembership.GetValue(hit, item => {
        var key = ResultGroupKey.From(item, resultGrouping);
        if (!resultGroups.TryGetValue(key.Identity, out var group))
        {
            group = new ResultGroup(key.Label, ResultGroupChanged);
            resultGroups.Add(key.Identity, group);
        }
        return group;
    });

    private IEnumerable<CollectionViewGroup> CurrentResultGroups() =>
        Results.Items.Groups?.OfType<CollectionViewGroup>() ?? Enumerable.Empty<CollectionViewGroup>();

    private void SetAllResultGroups(bool expand)
    {
        var groups = CurrentResultGroups().Select(g => (ResultGroup)g.Name).ToArray();
        changingAllGroups = true;
        try { foreach (var group in groups) group.Expanded = expand; }
        finally { changingAllGroups = false; }
        ResultGroupChanged();
    }

    private void ResultGroupChanged()
    {
        if (changingAllGroups) return;
        resultVersion++;
        DiscardHiddenResultSelection();
        UpdateGroupToggle();
        UpdateCount();
        ResultProjectionChanged?.Invoke();
    }

    private void UpdateGroupToggle()
    {
        bool canExpand = false, canCollapse = false;
        foreach (var group in CurrentResultGroups())
        {
            if (((ResultGroup)group.Name).Expanded) canCollapse = true;
            else canExpand = true;
            if (canExpand && canCollapse) break;
        }
        expandGroups.Visibility = collapseGroups.Visibility = canExpand || canCollapse ? Visibility.Visible : Visibility.Collapsed;
        expandGroups.IsEnabled = canExpand;
        collapseGroups.IsEnabled = canCollapse;
    }

    private void DiscardHiddenResultSelection()
    {
        if (resultGrouping == ResultGrouping.None || pruningResultSelection) return;
        pruningResultSelection = true;
        try
        {
            foreach (var hit in Results.SelectedItems.OfType<Hit>().Where(hit => !GroupFor(hit).Expanded).ToArray())
                Results.SelectedItems.Remove(hit);
            if (Results.CurrentCell.Item is Hit current && !GroupFor(current).Expanded)
                Results.CurrentCell = new DataGridCellInfo();
        }
        finally { pruningResultSelection = false; }
    }

    private void RestoreResultSelection(IEnumerable<Hit> selected)
    {
        foreach (var hit in selected)
            if (Results.Items.Contains(hit) && (resultGrouping == ResultGrouping.None || GroupFor(hit).Expanded) &&
                !Results.SelectedItems.Contains(hit)) Results.SelectedItems.Add(hit);
    }

    private IEnumerable<Hit> VisibleResults() => resultGrouping == ResultGrouping.None ? Results.Items.OfType<Hit>() :
        CurrentResultGroups().Where(g => ((ResultGroup)g.Name).Expanded).SelectMany(g => g.Items.OfType<Hit>());

    private Hit? FirstVisibleResult() => VisibleResults().FirstOrDefault();
    private int ResultCount => Results.Items.Count;
    private int VisibleResultCount => resultGrouping == ResultGrouping.None ? ResultCount :
        CurrentResultGroups().Where(g => ((ResultGroup)g.Name).Expanded).Sum(g => g.ItemCount);
}
