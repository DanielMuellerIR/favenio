using System.Collections.ObjectModel;
using System.IO;
using System.Text;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Data;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const int MarkedResultLimit = 2000;
    private const int MarkedResultBytes = 8 * 1024 * 1024;
    private sealed record MarkedResult(string Identity, Hit Hit, bool FromLiveSearch, bool LocalOnly);
    private readonly ObservableCollection<MarkedResult> markedResults = [];

    private void MarkSelection()
    {
        var selection = Results.SelectedItems.OfType<Hit>().ToArray();
        if (selection.Length == 0) return;
        bool live = !IsRecordedSearch, localOnly = LocalFileActions;
        var next = selection.Select(hit => new MarkedResult(hit.Identity().ToJsonString(), hit, live, localOnly))
            .Concat(markedResults).DistinctBy(entry => entry.Identity, StringComparer.Ordinal).Take(MarkedResultLimit + 1).ToArray();
        if (next.Length > MarkedResultLimit)
            throw new InvalidDataException(T($"Die Merkliste fasst {MarkedResultLimit:N0} Treffer.",
                $"The result list is limited to {MarkedResultLimit:N0} entries."));
        if (next.Sum(entry => (long)Encoding.UTF8.GetByteCount(entry.Hit.Raw)) > MarkedResultBytes)
            throw new InvalidDataException(T("Die Merkliste fasst höchstens 8 MiB.", "The result list is limited to 8 MiB."));
        markedResults.Clear();
        foreach (var entry in next) markedResults.Add(entry);
        Status.Text = T($"{selection.Length:N0} Treffer in Merkliste übernommen", $"{selection.Length:N0} result(s) marked");
    }

    private async Task OpenMarkedResults()
    {
        try
        {
            var dialog = new Window { Owner = this, Title = T("Merkliste", "Marked results"), Width = 780, Height = 410,
                MinWidth = 490, MinHeight = 260, WindowStartupLocation = WindowStartupLocation.CenterOwner };
            var layout = new DockPanel();
            var frame = new Border { Child = layout, Padding = new Thickness(14) };
            frame.SetResourceReference(Border.BackgroundProperty, "SolidBackgroundFillColorTertiaryBrush");
            dialog.Content = frame;
            var toolbar = new WrapPanel { Margin = new Thickness(0, 0, 0, 8) };
            DockPanel.SetDock(toolbar, Dock.Top);
            layout.Children.Add(toolbar);
            var list = new DataGrid { ItemsSource = markedResults, AutoGenerateColumns = false, IsReadOnly = true,
                SelectionMode = DataGridSelectionMode.Extended, SelectionUnit = DataGridSelectionUnit.FullRow,
                CanUserAddRows = false, CanUserDeleteRows = false, HeadersVisibility = DataGridHeadersVisibility.Column,
                EnableRowVirtualization = true };
            AutomationProperties.SetAutomationId(list, "SavedResults");
            list.Columns.Add(new DataGridTextColumn { Header = T("Name", "Name"), Binding = new Binding(nameof(MarkedResult.Hit) + "." + nameof(Hit.Name)), Width = new DataGridLength(180) });
            list.Columns.Add(new DataGridTextColumn { Header = T("Pfad", "Path"), Binding = new Binding(nameof(MarkedResult.Hit) + "." + nameof(Hit.Path)),
                Width = new DataGridLength(1, DataGridLengthUnitType.Star) });
            var empty = new TextBlock { Text = T("Wähle Treffer aus und nimm sie mit Strg+D in die Merkliste auf.",
                "Select results and press Ctrl+D to add them to this list."), TextWrapping = TextWrapping.Wrap, Margin = new Thickness(3, 10, 3, 0) };
            var body = new Grid();
            body.Children.Add(list);
            body.Children.Add(empty);
            layout.Children.Add(body);
            Button Add(string caption, string id, Action action)
            {
                var button = new Button { Content = caption, Margin = new Thickness(0, 0, 8, 4) };
                AutomationProperties.SetAutomationId(button, id);
                button.Click += (_, _) => Attempt(action);
                toolbar.Children.Add(button);
                return button;
            }
            Func<Task>? followUp = null;
            void Finish(Func<Task> action)
            {
                followUp = action;
                dialog.DialogResult = true;
            }
            MarkedResult[] Scope() => (list.SelectedItems.Count == 0 ? markedResults : list.SelectedItems.OfType<MarkedResult>()).ToArray();
            MarkedResult[] FilesToCompare() => Scope().Where(entry => !entry.Hit.IsFolder).ToArray();
            static bool CanRead(MarkedResult entry) => entry.FromLiveSearch && entry.Hit.ExactPath;
            var open = Add(T("Öffnen", "Open"), "OpenMarkedResult", () => {
                if (list.SelectedItem is MarkedResult entry && CanRead(entry))
                    Finish(() => OpenHit(entry.Hit, entry.LocalOnly || LocalFileActions, fromMarkedResults: true));
            });
            var reveal = Add(T("Im Explorer anzeigen", "Show in Explorer"), "RevealMarkedResult", () => {
                if (list.SelectedItem is MarkedResult entry && CanRead(entry))
                    Finish(() => RevealHit(entry.Hit, localOnly: true, fromMarkedResults: true));
            });
            var export = Add(T("Exportieren…", "Export…"), "ExportMarkedResults", () => {
                Hit[] snapshot = Scope().Select(entry => entry.Hit).ToArray();
                Finish(() => { Attempt(() => SaveResults(snapshot)); return Task.CompletedTask; });
            });
            var duplicates = Add(T("Dubletten prüfen…", "Check duplicates…"), "CheckMarkedDuplicates", () => {
                var scope = Scope();
                var files = scope.Where(entry => !entry.Hit.IsFolder).ToArray();
                if (files.Length >= 2 && files.All(CanRead))
                    Finish(() => CheckDuplicates(scope.Select(entry => entry.Hit).ToArray(),
                        LocalFileActions || files.Any(entry => entry.LocalOnly)));
            });
            string duplicateHelp = T("Wähle mindestens zwei Dateien aus einer Live-Suche. Ordner werden ausgelassen.",
                "Choose at least two files from a live search. Folders are omitted.");
            duplicates.ToolTip = duplicateHelp;
            ToolTipService.SetShowOnDisabled(duplicates, true);
            AutomationProperties.SetHelpText(duplicates, duplicateHelp);
            var copy = Add(T("Pfade kopieren", "Copy paths"), "CopyMarkedPaths", () => Clipboard.SetText(string.Join(Environment.NewLine,
                list.SelectedItems.OfType<MarkedResult>().Select(entry => entry.Hit.Path))));
            var remove = Add(T("Entfernen", "Remove"), "RemoveMarkedResults", () => {
                foreach (var entry in list.SelectedItems.OfType<MarkedResult>().ToArray()) markedResults.Remove(entry);
            });
            Add(T("Schließen", "Close"), "CloseMarkedResults", () => dialog.Close()).IsCancel = true;
            void Update()
            {
                empty.Visibility = markedResults.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
                open.IsEnabled = reveal.IsEnabled = !FileActionInProgress && list.SelectedItems.Count == 1 &&
                    list.SelectedItem is MarkedResult entry && CanRead(entry);
                copy.IsEnabled = remove.IsEnabled = list.SelectedItems.Count > 0;
                export.IsEnabled = markedResults.Count > 0;
                export.Content = list.SelectedItems.Count == 0 ? T("Liste exportieren…", "Export list…") : T("Auswahl exportieren…", "Export selection…");
                var files = FilesToCompare();
                duplicates.IsEnabled = active == null && !FileActionInProgress && files.Length >= 2 && files.All(CanRead);
            }
            list.SelectionChanged += (_, _) => Update();
            void OnMarksChanged(object? sender, System.Collections.Specialized.NotifyCollectionChangedEventArgs args) => Update();
            markedResults.CollectionChanged += OnMarksChanged;
            try
            {
                Update();
                dialog.ShowDialog();
            }
            finally { markedResults.CollectionChanged -= OnMarksChanged; }
            if (followUp != null) await followUp();
        }
        catch (Exception ex) { if (!lifetime.IsCancellationRequested) Error(ex); }
    }
}
