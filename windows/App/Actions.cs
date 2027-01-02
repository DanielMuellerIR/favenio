using System.Diagnostics;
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
    private void Error(Exception error) => MessageBox.Show(this, error.Message, "Favenio", MessageBoxButton.OK, MessageBoxImage.Warning);
    private void Attempt(Action action)
    {
        try { action(); } catch (Exception ex) { Error(ex); }
    }

    private void BuildMenus(bool quickMode)
    {
        AutomationProperties.SetName(MenuButton, T("Hauptmenü", "Main menu"));
        MenuButton.ToolTip = T("Hauptmenü (F10)", "Main menu (F10)");
        MenuBar.PlacementTarget = MenuButton;
        MenuButton.Click += (_, _) => OpenMainMenu();
        PreviewKeyUp += (_, e) => {
            if (altPending && (e.Key == Key.System ? e.SystemKey : e.Key) == Key.LeftAlt)
            {
                altPending = false;
                e.Handled = true;
                OpenMainMenu();
            }
        };
        Deactivated += (_, _) => altPending = false;
        MenuItem Add(ItemsControl parent, string title, Action? action = null, string shortcut = "")
        {
            var item = new MenuItem { Header = title, InputGestureText = shortcut };
            parent.Items.Add(item);
            if (action != null) item.Click += (_, _) => Attempt(action);
            return item;
        }
        var file = Add(MenuBar, T("_Datei", "_File"));
        Add(file, T("Ordner wählen…", "Choose folders…"), Pick, "Ctrl+O");
        Add(file, T("Suche laden…", "Load search…"), LoadSearch);
        Add(file, T("Suche speichern…", "Save search…"), SaveSearch, "Ctrl+S");
        Add(file, T("Treffer exportieren…", "Export results…"), SaveResults);
        Add(file, T("Lokaler Cache…", "Local cache…"), ShowLocalCache);
        var selectedExport = Add(file, T("Auswahl exportieren…", "Export selection…"), () => SaveResults(true));
        var reportExport = Add(file, T("Suchbericht exportieren…", "Export search report…"), SaveReport);
        file.SubmenuOpened += (_, _) => {
            selectedExport.IsEnabled = Results.SelectedItems.Count > 0;
            reportExport.IsEnabled = report != null;
        };
        file.Items.Add(new Separator());
        Add(file, T("Schließen", "Close"), Close, "Alt+F4");
        var search = Add(MenuBar, T("_Suche", "_Search"));
        Add(search, T("Suchbegriff", "Search term"), () => { Query.Focus(); Query.SelectAll(); }, "Ctrl+F");
        Add(search, T("Weitere Filter…", "More filters…"), EditFilters);
        Add(search, T("Filter zurücksetzen", "Reset filters"), () => {
            loading = true;
            Regex.IsChecked = Case.IsChecked = HiddenFiles.IsChecked = false;
            Archives.IsChecked = !quick; disabledCriteria = null; more = new(); SyncSearchOptions(); loading = false;
            UpdateFilters(); InputChanged();
        });
        Add(search, T("Suchbericht", "Search report"), ShowReport);
        Add(search, T("Zwei Ordner vergleichen…", "Compare two folders…"), async () => await CompareFolders());
        var context = Results.ContextMenu = new ContextMenu();
        foreach (var menu in new ItemsControl[] { Add(MenuBar, T("_Treffer", "_Results")), context })
        {
            var open = Add(menu, T("Öffnen", "Open"), async () => await OpenSelected(), "Enter");
            var openWith = Add(menu, T("Öffnen mit…", "Open with…"), async () => await OpenSelected(openWith: true));
            Add(menu, T("Schnelle Vorschau", "Quick preview"), QuickPreview, "Space");
            var reveal = Add(menu, T("Im Explorer anzeigen", "Show in Explorer"), async () => await Reveal(), quickMode ? "" : "Ctrl+Enter");
            Add(menu, T("Archivkette anzeigen", "Show archive chain"), ShowArchiveChain);
            Add(menu, T("Pfade kopieren", "Copy paths"), CopyPaths, "Ctrl+C");
            Add(menu, T("Aus Trefferliste entfernen", "Remove from results"), RemoveFromResults, "Delete");
            var recycle = Add(menu, T("In den Papierkorb legen…", "Move to Recycle Bin…"), async () => await RecycleSelected(), "Ctrl+Delete");
            var check = Add(menu, T("Dubletten prüfen…", "Check duplicates…"), async () => await CheckDuplicates());
            menu.Items.Add(new Separator());
            var extension = Add(menu, T("Nach dieser Endung suchen", "Search for this extension"), SearchResultExtension);
            var folder = Add(menu, T("In diesem Ordner suchen", "Search in this folder"), SearchResultFolder);
            var mark = Add(menu, T("In Merkliste aufnehmen", "Add to marked results"), MarkSelection, "Ctrl+D");
            Add(menu, T("Merkliste öffnen…", "Open marked results…"), async () => await OpenMarkedResults());
            void Prepare()
            {
                var hit = PrimaryHit();
                bool live = !IsRecordedSearch && !FileActionInProgress;
                open.IsEnabled = reveal.IsEnabled = live && hit != null;
                openWith.IsEnabled = live && hit is { IsFolder: false };
                recycle.IsEnabled = live && active == null && Results.SelectedItems.OfType<Hit>().Any(h => !h.Archived && h.ExactPath);
                check.IsEnabled = live && Duplicates.IsEnabled;
                extension.IsEnabled = ResultExtension(hit) != null;
                folder.IsEnabled = ResultFolder(hit) != null;
                mark.IsEnabled = Results.SelectedItems.Count > 0;
            }
            if (menu is MenuItem root) root.SubmenuOpened += (_, _) => Prepare();
            else context.Opened += (_, _) => Prepare();
        }
        var help = Add(MenuBar, T("_Hilfe", "_Help"));
        UpdateWindow.Attach(this, help, quickMode, German);
        Add(help, T("Anleitung", "User guide"), () => Launch("https://github.com/DanielMuellerIR/favenio/blob/main/" +
            (German ? "README.de.md" : "README.md")));
        Add(help, T("Über Favenio und Lizenzen", "About Favenio and licenses"), () =>
            Details("Favenio " + FileVersionInfo.GetVersionInfo(Environment.ProcessPath!).ProductVersion,
                File.ReadAllText(Path.Combine(Root, "THIRD-PARTY-NOTICES.txt")) + "\n\n" + File.ReadAllText(Path.Combine(Root, "LICENSE"))));
    }

    private bool altPending;

    private void OpenMainMenu(int section = -1)
    {
        MenuBar.IsOpen = true;
        if (MenuBar.Items[Math.Max(section, 0)] is MenuItem item)
        {
            item.Focus();
            if (section >= 0) item.IsSubmenuOpen = true;
        }
    }

    private async void KeyPressed(object sender, KeyEventArgs e)
    {
        if (e.Handled || Mode.IsDropDownOpen) return;
        var key = e.Key == Key.System ? e.SystemKey : e.Key;
        // AltGr und Alt-Kombinationen wie Alt+Tab öffnen kein Menü beim Loslassen.
        altPending = key == Key.LeftAlt && Keyboard.Modifiers == ModifierKeys.Alt;
        if (altPending || (key == Key.F10 && Keyboard.Modifiers == ModifierKeys.None))
        {
            e.Handled = true;
            if (!altPending && !e.IsRepeat) OpenMainMenu();
            return;
        }
        if (Keyboard.Modifiers == ModifierKeys.Alt)
        {
            var section = Array.IndexOf(German ? new[] { Key.D, Key.S, Key.T, Key.H }
                : new[] { Key.F, Key.S, Key.R, Key.H }, key);
            if (section >= 0)
            {
                e.Handled = true;
                OpenMainMenu(section);
                return;
            }
        }
        bool ctrl = Keyboard.Modifiers == ModifierKeys.Control;
        if (Keyboard.Modifiers == ModifierKeys.Alt && key == Key.Left && previousDrafts.Count > 0) RestorePreviousDraft();
        else if (ctrl && e.Key == Key.F) { Query.Focus(); Query.SelectAll(); }
        else if (ctrl && e.Key == Key.O) Attempt(Pick);
        else if (ctrl && e.Key == Key.S) Attempt(SaveSearch);
        else if (ctrl && e.Key == Key.C && ResultsHaveKeyboardFocus) Attempt(CopyPaths);
        else if (ctrl && e.Key == Key.D && ResultsHaveKeyboardFocus) Attempt(MarkSelection);
        else if (ctrl && e.Key == Key.Enter)
        {
            e.Handled = true;
            if (quick && Expand.IsEnabled) SetQuick(false);
            else if (!quick) await Reveal();
        }
        else if (ResultsHaveKeyboardFocus && e.Key == Key.Delete && (ctrl || Keyboard.Modifiers == ModifierKeys.None))
        {
            e.Handled = true;
            if (ctrl) await RecycleSelected(); else Attempt(RemoveFromResults);
        }
        else if (ResultsHaveKeyboardFocus && e.Key == Key.Space && Keyboard.Modifiers == ModifierKeys.None)
        {
            e.Handled = true;
            if (!e.IsRepeat) Attempt(QuickPreview);
        }
        else if (e.Key == Key.Escape) { if (active != null || debounce.IsEnabled) StopSearch(); else if (quick) Close(); else Query.Focus(); }
        else if (e.Key == Key.Enter && ResultsHaveKeyboardFocus) { e.Handled = true; await OpenSelected(); }
        else if (e.Key == Key.Enter && Query.IsKeyboardFocused) { e.Handled = true; await Start(); }
        else if (e.Key == Key.Down && Query.IsKeyboardFocused && FirstVisibleResult() is Hit hit)
        {
            Results.SelectedItem = hit;
            FocusSelectedResult();
        }
        else return;
        e.Handled = true;
    }

    private void CopyPaths()
    {
        if (Results.SelectedItems.Count > 0)
            Clipboard.SetText(string.Join(Environment.NewLine, Results.SelectedItems.OfType<Hit>().Select(h => h.Path)));
    }

    private static void Launch(string path) => Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })?.Dispose();

    private void Details(string title, string body)
    {
        var text = new TextBox { IsReadOnly = true, Text = body, TextWrapping = TextWrapping.Wrap, AcceptsReturn = true,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(14), Margin = new Thickness(14) };
        var dialog = new Window { Owner = this, Title = title, Width = 700, Height = 470, FontSize = 14,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Content = text };
        dialog.PreviewKeyDown += (_, e) => { if (e.Key == Key.Escape) dialog.Close(); };
        dialog.ShowDialog();
    }

    private void ShowReport()
    {
        if (last == null) return;
        var body = new StringBuilder().AppendLine(string.Join("\n", last.Roots)).AppendLine(last.Query).AppendLine(Count.Text);
        if (report != null)
        {
            using var doc = JsonDocument.Parse(report);
            var row = doc.RootElement;
            body.AppendLine(row.GetProperty("coverage").GetString() == "incomplete" ?
                T("Unvollständige Suche", "Incomplete search") : T("Im gewählten Umfang", "Within requested scope"));
            foreach (var reason in row.GetProperty("reasons").EnumerateArray())
            {
                body.AppendLine().Append(reason.GetProperty("count")).Append(" × ").AppendLine(reason.GetProperty("label").GetString());
                foreach (var item in reason.GetProperty("examples").EnumerateArray())
                    body.Append("    ").AppendLine(item.GetProperty("path").GetString());
            }
        }
        body.AppendLine().Append(diagnostics);
        Details(Report.Content.ToString()!, body.ToString());
    }

    private Task CheckDuplicates()
    {
        if (IsRecordedSearch || active != null || FileActionInProgress) return Task.CompletedTask;
        var scope = (Results.SelectedItems.Count > 1 ? Results.SelectedItems : Results.Items).OfType<Hit>().ToArray();
        return CheckDuplicates(scope, LocalFileActions);
    }

    private async Task CheckDuplicates(Hit[] scope, bool localOnly)
    {
        if (active != null || FileActionInProgress) return;
        if (scope.Count(h => !h.IsFolder) > 50000)
        {
            MessageBox.Show(this, T("Wähle höchstens 50.000 Dateien.", "Choose up to 50,000 files.")); return;
        }
        var files = scope.Where(h => !h.IsFolder).DistinctBy(h => h.Identity().ToJsonString()).ToArray();
        int n = files.Length, archives = files.Count(h => h.Archived), excluded = scope.Length - n;
        var title = T("Dublettenprüfung", "Duplicate check");
        if (n < 2 || n > 50000)
        {
            MessageBox.Show(this, T("Wähle 2 bis 50.000 Dateien.", "Choose 2 to 50,000 files."), title); return;
        }
        if (MessageBox.Show(this, T($"{n} Dateien byteweise vergleichen? Darunter sind {archives} Archivmitglieder. Ausgenommen sind {excluded} Ordner oder Mehrfachtreffer.",
            $"Compare {n} files byte for byte? This includes {archives} archive members. {excluded} folders or repeated hits are excluded."),
            title, MessageBoxButton.OKCancel) != MessageBoxResult.OK) return;
        using var owner = active = new CancellationTokenSource(TimeSpan.FromMinutes(5));
        var token = owner.Token;
        Busy.Visibility = Visibility.Visible; Stop.IsEnabled = true; Duplicates.IsEnabled = false;
        Status.Text = title + "…";
        string temp = Path.Combine(scratch, Guid.NewGuid().ToString("N"));
        try
        {
            Directory.CreateDirectory(temp);
            string? result = null;
            var input = await Task.Run(() => JsonSerializer.Serialize(files.Select(h => h.Identity())), token);
            var response = await Engine.Run(FileActionArguments("duplicates", temp, localOnly), async line => {
                using var record = JsonDocument.Parse(line);
                var row = record.RootElement;
                if (row.GetProperty("type").GetString() == "duplicateResult") result = line;
                else await Dispatcher.InvokeAsync(() => {
                    if (active == owner) Status.Text = title + "   " + row.GetProperty("done") + " / " + row.GetProperty("total");
                });
            }, token, input, 32 * 1024 * 1024, true);
            token.ThrowIfCancellationRequested();
            if (result == null) throw new InvalidDataException(response.Diagnostics);
            using var doc = JsonDocument.Parse(result);
            var summary = doc.RootElement;
            if (active == owner)
            {
                Status.Text = title;
                ShowDuplicateResults(title, summary, files, response.Diagnostics);
            }
        }
        catch (Exception ex)
        {
            if (active == owner && !lifetime.IsCancellationRequested)
            {
                Status.Text = T("Prüfung abgebrochen", "Check cancelled");
                if (!token.IsCancellationRequested) Error(ex);
            }
        }
        finally
        {
            try { Directory.Delete(temp, true); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            if (active == owner) { active = null; Busy.Visibility = Visibility.Hidden; Stop.IsEnabled = false; UpdateCount(); }
        }
    }
}
