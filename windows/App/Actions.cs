using System.Diagnostics;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using Microsoft.Win32;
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
        file.Items.Add(new Separator());
        Add(file, T("Schließen", "Close"), Close, "Alt+F4");
        var search = Add(MenuBar, T("_Suche", "_Search"));
        Add(search, T("Suchbegriff", "Search term"), () => { Query.Focus(); Query.SelectAll(); }, "Ctrl+F");
        Add(search, T("Weitere Filter…", "More filters…"), EditFilters);
        Add(search, T("Filter zurücksetzen", "Reset filters"), () => {
            loading = true;
            Regex.IsChecked = Case.IsChecked = HiddenFiles.IsChecked = false;
            Archives.IsChecked = true; more = new(); loading = false;
            UpdateFilters(); InputChanged();
        });
        Add(search, T("Suchbericht", "Search report"), ShowReport);
        var context = Results.ContextMenu = new ContextMenu();
        foreach (var menu in new ItemsControl[] { Add(MenuBar, T("_Treffer", "_Results")), context })
        {
            Add(menu, T("Öffnen", "Open"), async () => await OpenSelected(), "Enter");
            Add(menu, T("Im Explorer anzeigen", "Show in Explorer"), Reveal, "Ctrl+Enter");
            Add(menu, T("Pfade kopieren", "Copy paths"), CopyPaths, "Ctrl+C");
            Add(menu, T("Dubletten prüfen…", "Check duplicates…"), async () => await CheckDuplicates());
        }
        var help = Add(MenuBar, T("_Hilfe", "_Help"));
        UpdateWindow.Attach(this, help, quickMode, German);
        Add(help, T("Anleitung", "User guide"), () => Launch("https://github.com/DanielMuellerIR/favenio/blob/main/" +
            (German ? "README.de.md" : "README.md")));
        Add(help, T("Über Favenio und Lizenzen", "About Favenio and licenses"), () =>
            Details("Favenio " + FileVersionInfo.GetVersionInfo(Environment.ProcessPath!).ProductVersion,
                File.ReadAllText(Path.Combine(Root, "THIRD-PARTY-NOTICES.txt")) + "\n\n" + File.ReadAllText(Path.Combine(Root, "LICENSE"))));
    }

    private async void KeyPressed(object sender, KeyEventArgs e)
    {
        if (e.Handled || Mode.IsDropDownOpen) return;
        bool ctrl = Keyboard.Modifiers == ModifierKeys.Control;
        if (ctrl && e.Key == Key.F) { Query.Focus(); Query.SelectAll(); }
        else if (ctrl && e.Key == Key.O) Attempt(Pick);
        else if (ctrl && e.Key == Key.S) Attempt(SaveSearch);
        else if (ctrl && e.Key == Key.C && Results.IsKeyboardFocusWithin) Attempt(CopyPaths);
        else if (ctrl && e.Key == Key.Enter) Attempt(Reveal);
        else if (e.Key == Key.Escape) { if (active != null) Cancel(); else if (quick) Close(); else Query.Focus(); }
        else if (e.Key == Key.Enter && Results.IsKeyboardFocusWithin) { e.Handled = true; await OpenSelected(); }
        else if (e.Key == Key.Enter && Query.IsKeyboardFocused) { e.Handled = true; await Start(); }
        else if (e.Key == Key.Down && Query.IsKeyboardFocused && Results.Items.Count > 0)
        {
            Results.SelectedIndex = 0; Results.ScrollIntoView(Results.SelectedItem);
            Results.CurrentCell = new DataGridCellInfo(Results.SelectedItem, Results.Columns[0]); Results.Focus();
        }
        else return;
        e.Handled = true;
    }

    private void CopyPaths()
    {
        if (Results.SelectedItems.Count > 0)
            Clipboard.SetText(string.Join(Environment.NewLine, Results.SelectedItems.Cast<Hit>().Select(h => h.Path)));
    }

    private static void Launch(string path) => Process.Start(new ProcessStartInfo(path) { UseShellExecute = true })?.Dispose();
    private void Reveal()
    {
        if (Results.SelectedItem is Hit { ExactPath: true } hit)
            Process.Start(new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"),
                "/select,\"" + hit.DiskPath + "\"") { UseShellExecute = false })?.Dispose();
    }

    private async Task OpenSelected()
    {
        if (Results.SelectedItem is not Hit hit) return;
        try
        {
            if (!hit.ExactPath) throw new IOException(T("Dieser Pfad lässt sich nicht verlustfrei öffnen.", "This path cannot be opened losslessly."));
            string path = hit.DiskPath;
            if (hit.Archived)
            {
                if (hit.IsFolder) { Reveal(); return; }
                string? extracted = null;
                var outcome = await Engine.Run(["open", scratch], line => {
                    using var row = JsonDocument.Parse(line);
                    extracted = row.RootElement.GetProperty("filesystemPath").GetString();
                    return Task.CompletedTask;
                }, lifetime.Token, hit.Identity().ToJsonString(), actions: true);
                if (outcome.Code != 0 || extracted == null || !Path.GetFullPath(extracted).StartsWith(scratch + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
                    throw new IOException(outcome.Diagnostics);
                path = extracted;
            }
            if (!File.Exists(path) && !Directory.Exists(path)) throw new FileNotFoundException(hit.Path);
            if (!hit.IsFolder && MessageBox.Show(this,
                T("Mit der zugeordneten Anwendung öffnen? Öffne nur Dateien aus vertrauenswürdigen Quellen.",
                  "Open with the associated application? Only open files from trusted sources.") + "\n\n" + hit.Path,
                "Favenio", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
            Launch(path);
        }
        catch (Exception ex) { if (!lifetime.IsCancellationRequested) Error(ex); }
    }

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

    private async Task CheckDuplicates()
    {
        if (active != null) return;
        var scope = (Results.SelectedItems.Count > 1 ? Results.SelectedItems : Results.Items).Cast<Hit>().ToArray();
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
            var response = await Engine.Run(["duplicates", temp], async line => {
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
            var groups = summary.GetProperty("groups");
            var body = new StringBuilder().AppendLine(T($"Gruppen mit identischen Dateien: {groups.GetArrayLength()}", $"Groups of identical files: {groups.GetArrayLength()}"));
            if (!summary.GetProperty("complete").GetBoolean())
                body.AppendLine(T("Prüfung unvollständig", "Incomplete check")).AppendLine(response.Diagnostics);
            foreach (var issue in summary.GetProperty("issues").EnumerateArray()) body.AppendLine(issue.GetProperty("message").GetString());
            foreach (var group in groups.EnumerateArray())
            {
                body.AppendLine().Append(group.GetProperty("size")).AppendLine(" B");
                foreach (var id in group.GetProperty("memberIDs").EnumerateArray())
                    body.AppendLine(files[int.Parse(id.GetString()!)].Path);
            }
            if (active == owner) { Status.Text = title; Details(title, body.ToString()); }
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
