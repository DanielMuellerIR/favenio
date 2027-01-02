using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const string InternalDragFormat = "Favenio.ResultDrag";
    private (Point Origin, Hit[] Hits)? armedDrag;
    private CancellationTokenSource? dragPreparation;
    internal bool FileActionInProgress { get; private set; }

    // Eine Änderung des Filters darf Treffer eines Nur-lokal-Laufs nicht
    // nachträglich für automatische Dateizugriffe freigeben.
    private bool LocalFileActions => more.LocalOnly || last?.More.LocalOnly == true;

    private static string[] FileActionArguments(string action, string root, bool localOnly) =>
        localOnly ? [action, root, "--local-only"] : [action, root];

    private async Task<string> FileActionRequest(string action, string root, string input,
        bool localOnly, CancellationToken token, int maximum = 4 * 1024 * 1024)
    {
        string? value = null;
        var outcome = await Engine.Run(FileActionArguments(action, root, localOnly), line => {
            if (value != null) throw new InvalidDataException(T("Unerwartete Antwort des Suchkerns.", "Unexpected search engine response."));
            value = line;
            return Task.CompletedTask;
        }, token, input, maximum, actions: true);
        if (outcome.Code != 0 || value == null)
            throw new IOException(outcome.Diagnostics.Length > 0 ? outcome.Diagnostics :
                T("Dateiaktion fehlgeschlagen.", "File action failed."));
        return value;
    }

    private async Task RunFileAction(Func<CancellationToken, Task> action, bool allowDuringRecordedSearch = false)
    {
        if (FileActionInProgress || IsRecordedSearch && !allowDuringRecordedSearch) return;
        FileActionInProgress = true;
        using var owner = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        owner.CancelAfter(TimeSpan.FromSeconds(30));
        try { await action(owner.Token); }
        catch (OperationCanceledException) when (lifetime.IsCancellationRequested) { }
        catch (OperationCanceledException) when (owner.IsCancellationRequested)
        {
            Error(new IOException(T("Zeitlimit für Dateiaktion erreicht.", "File action timed out.")));
        }
        catch (Exception ex) { if (!lifetime.IsCancellationRequested) Error(ex); }
        finally { FileActionInProgress = false; }
    }

    private static Hit? TableHit(DataGrid grid, object source) =>
        source is DependencyObject obj && ItemsControl.ContainerFromElement(grid, obj) is DataGridRow { Item: Hit hit } ? hit : null;

    private Hit? PrimaryHit() =>
        Results.CurrentItem is Hit current && Results.SelectedItems.Contains(current) ? current : Results.SelectedItem as Hit;

    private void SetupShell()
    {
        Results.PreviewMouseRightButtonDown += (_, e) => {
            if (TableHit(Results, e.OriginalSource) is not Hit hit) return;
            if (!Results.SelectedItems.Contains(hit)) Results.SelectedItem = hit;
            Results.CurrentCell = new DataGridCellInfo(hit, Results.Columns[0]);
        };
        Results.PreviewMouseLeftButtonDown += (_, e) => {
            armedDrag = null;
            if (e.ClickCount != 1 || Keyboard.Modifiers != ModifierKeys.None ||
                TableHit(Results, e.OriginalSource) is not Hit hit) return;
            ArmResultDrag(hit, e.GetPosition(this));
        };
        Results.PreviewMouseMove += async (_, e) => await DragResults(e.GetPosition(this));
        PreviewMouseLeftButtonUp += (_, _) => {
            armedDrag = null;
            dragPreparation?.Cancel();
        };
        PreviewDragOver += (_, e) => IgnoreInternalDrop(e);
        PreviewDrop += (_, e) => IgnoreInternalDrop(e);
    }

    private static void IgnoreInternalDrop(DragEventArgs e)
    {
        if (!e.Data.GetDataPresent(InternalDragFormat)) return;
        e.Effects = DragDropEffects.None;
        e.Handled = true;
    }

    private string OriginalShellPath(Hit hit)
    {
        if (!hit.ExactPath) throw new IOException(T("Der Dateipfad ist nicht verlustfrei verfügbar.",
            "The exact file path is unavailable.") + "\n\n" + hit.Path);
        return ShellInterop.ExactShellPath(hit.DiskPath);
    }

    private static string CopyShellPath(string path, string folder)
    {
        string prefix = Path.TrimEndingDirectorySeparator(folder) + Path.DirectorySeparatorChar;
        if (!Path.IsPathFullyQualified(path) || Path.GetFullPath(path) != path || !path.StartsWith(prefix, StringComparison.Ordinal))
            throw new InvalidDataException(T("Ungültiger Pfad für Archivkopie.", "Invalid archive copy path."));
        return ShellInterop.ExactShellPath(path);
    }

    private async Task CheckShellSources(Hit[] selected, bool localOnly, CancellationToken token)
    {
        if (localOnly)
            await FileActionRequest("local-paths", scratch, JsonSerializer.Serialize(selected.Select(hit => hit.Identity())),
                localOnly, token);
    }

    private Task Reveal() => PrimaryHit() is Hit hit ? RevealHit(hit, LocalFileActions) : Task.CompletedTask;

    private Task RevealHit(Hit hit, bool localOnly, bool fromMarkedResults = false) => RunFileAction(async token => {
        var path = OriginalShellPath(hit);
        await CheckShellSources([hit], localOnly, token);
        token.ThrowIfCancellationRequested();
        ShellInterop.Reveal(path);
    }, allowDuringRecordedSearch: fromMarkedResults);

    private void ShowArchiveChain()
    {
        if (PrimaryHit() is not Hit { Archived: true } hit) return;
        var members = hit.Identity()["archiveMembers"]!.AsArray();
        Details(T("Archivkette", "Archive chain"), hit.DiskPath + "\n" +
            string.Join("\n", members.Select((member, level) => new string(' ', (level + 1) * 2) + member!.GetValue<string>())));
    }

    private Task OpenSelected(bool openWith = false) => PrimaryHit() is Hit hit
        ? OpenHit(hit, LocalFileActions, openWith) : Task.CompletedTask;

    private Task OpenHit(Hit hit, bool localOnly, bool openWith = false, bool fromMarkedResults = false) => RunFileAction(async token => {
        if (openWith && hit.IsFolder) return;
        if (!hit.IsFolder)
        {
            string question = openWith ? T("Eine Anwendung zum Öffnen auswählen?", "Choose an application to open the file?") :
                T("Mit der zugeordneten Anwendung öffnen?", "Open with the associated application?");
            if (MessageBox.Show(this, question + "\n" + T("Öffne nur Dateien aus vertrauenswürdigen Quellen.",
                "Only open files from trusted sources.") + "\n\n" + hit.Path,
                "Favenio", MessageBoxButton.YesNo, MessageBoxImage.Question, MessageBoxResult.No) != MessageBoxResult.Yes) return;
        }
        string? shared = null;
        bool passedToAnotherApp = false;
        try
        {
            string path;
            if (hit.Archived && !hit.IsFolder)
            {
                shared = Directory.CreateDirectory(NewSharedCopyPath()).FullName;
                var answer = await FileActionRequest("open", shared, hit.Identity().ToJsonString(), localOnly, token);
                using var row = JsonDocument.Parse(answer);
                path = CopyShellPath(row.RootElement.GetProperty("filesystemPath").GetString()!, shared);
            }
            else
            {
                path = OriginalShellPath(hit);
                await CheckShellSources([hit], localOnly, token);
            }
            token.ThrowIfCancellationRequested();
            if (hit.Archived && hit.IsFolder) ShellInterop.Reveal(path);
            else if (openWith)
            {
                passedToAnotherApp = ShellInterop.OpenWith(new WindowInteropHelper(this).Handle, path);
                return;
            }
            else if (hit.IsFolder && !Directory.Exists(path))
                throw new IOException(T("Der Ordner wurde verschoben oder ersetzt.", "The folder has been moved or replaced."));
            else Launch(path);
            passedToAnotherApp = true;
        }
        finally
        {
            if (!passedToAnotherApp && shared != null) TryDeleteCacheDirectory(shared);
        }
    }, allowDuringRecordedSearch: fromMarkedResults);

    private void RemoveFromResults()
    {
        var selection = Results.SelectedItems.OfType<Hit>().ToHashSet();
        for (int i = hits.Count - 1; i >= 0; --i)
            if (selection.Contains(hits[i])) hits.RemoveAt(i);
        UpdateCount();
    }

    private Task RecycleSelected() => RunFileAction(async token => {
        if (active != null) return;
        var selection = Results.SelectedItems.OfType<Hit>().ToArray();
        if (selection.Length == 0) return;
        bool localOnly = LocalFileActions;
        var items = new Dictionary<string, Hit>(StringComparer.Ordinal);
        int excluded = 0;
        foreach (var hit in selection)
        {
            if (hit.Archived || !hit.ExactPath)
            {
                excluded++;
                continue;
            }
            var path = OriginalShellPath(hit);
            var root = Path.GetPathRoot(path)!;
            if (path == root || root.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(root).DriveType != DriveType.Fixed)
            {
                excluded++;
                continue;
            }
            items.TryAdd(path, hit);
        }
        if (items.Count == 0)
        {
            Details(T("Papierkorb", "Recycle Bin"), T("Die Auswahl enthält keine geeigneten Originale auf einem lokalen Laufwerk.",
                "The selection contains no eligible originals on a local drive."));
            return;
        }
        // Ein ausgewählter Ordner nimmt seine Nachfahren in einem Schritt mit.
        var folders = items.Where(entry => entry.Value.IsFolder).Select(entry => entry.Key).ToHashSet(StringComparer.Ordinal);
        foreach (var path in items.Keys.Where(path => BelowAnyFolder(path, folders)).ToArray()) items.Remove(path);
        var question = T($"{items.Count:N0} ausgewählte Objekte in den Papierkorb legen?",
            $"Move {items.Count:N0} selected items to the Recycle Bin?");
        if (excluded > 0) question += "\n" + T($"{excluded:N0} Treffer sind dafür nicht geeignet.", $"{excluded:N0} results are ineligible.");
        question += "\n\n" + string.Join("\n", items.Keys.Take(8));
        if (items.Count > 8) question += "\n…";
        if (MessageBox.Show(this, question, T("Papierkorb", "Recycle Bin"), MessageBoxButton.YesNo,
            MessageBoxImage.Warning, MessageBoxResult.No) != MessageBoxResult.Yes) return;

        await CheckShellSources(items.Values.ToArray(), localOnly, token);
        token.ThrowIfCancellationRequested();
        var recycled = ShellInterop.Recycle(new WindowInteropHelper(this).Handle, items.Keys);
        folders.IntersectWith(recycled);
        for (int i = hits.Count - 1; i >= 0; --i)
        {
            var hit = hits[i];
            if (!hit.ExactPath) continue;
            string path = Path.TrimEndingDirectorySeparator(hit.DiskPath.Replace('/', '\\'));
            if (recycled.Contains(path) || BelowAnyFolder(path, folders)) hits.RemoveAt(i);
        }
        UpdateCount();
        if (recycled.Count != items.Count) Error(new IOException(T(
            $"{recycled.Count:N0} von {items.Count:N0} Objekten wurden in den Papierkorb gelegt.",
            $"{recycled.Count:N0} of {items.Count:N0} items were moved to the Recycle Bin.")));
    });

    private static bool BelowAnyFolder(string path, HashSet<string> folders)
    {
        if (folders.Count == 0) return false;
        for (string? parent = Path.GetDirectoryName(path); parent != null; parent = Path.GetDirectoryName(parent))
            if (folders.Contains(parent)) return true;
        return false;
    }

    private void ArmResultDrag(Hit hit, Point origin)
    {
        if (IsRecordedSearch) return;
        var selection = Results.SelectedItems.Contains(hit) ? Results.SelectedItems.OfType<Hit>().ToArray() : [hit];
        armedDrag = (origin, selection);
    }

    private async Task DragResults(Point current)
    {
        if (FileActionInProgress || armedDrag is not { } drag || !ShellInterop.LeftButtonDown()) return;
        if (Math.Abs(current.X - drag.Origin.X) < SystemParameters.MinimumHorizontalDragDistance &&
            Math.Abs(current.Y - drag.Origin.Y) < SystemParameters.MinimumVerticalDragDistance) return;
        armedDrag = null;
        await RunFileAction(async token => {
            var selected = drag.Hits.DistinctBy(hit => hit.Identity().ToJsonString()).ToArray();
            if (selected.Any(hit => hit.Archived && hit.IsFolder))
                throw new IOException(T("Archivordner können nicht gezogen werden.", "Archive folders cannot be dragged."));
            var originals = selected.Select(hit => hit.Archived ? "" : OriginalShellPath(hit)).ToArray();
            foreach (var hit in drag.Hits)
                if (Results.Items.Contains(hit) && !Results.SelectedItems.Contains(hit)) Results.SelectedItems.Add(hit);

            bool localOnly = LocalFileActions;
            bool archives = selected.Any(hit => hit.Archived);
            if (!archives && !localOnly)
            {
                DropCopies(originals);
                return;
            }
            string? folder = archives ? NewSharedCopyPath() : null;
            using var owner = CancellationTokenSource.CreateLinkedTokenSource(token);
            dragPreparation = owner;
            bool copied = false;
            try
            {
                Mouse.Capture(this);
                if (folder != null) Directory.CreateDirectory(folder);
                var answer = await FileActionRequest("drag", folder ?? scratch, JsonSerializer.Serialize(selected.Select(hit => hit.Identity())),
                    localOnly, owner.Token, 32 * 1024 * 1024);
                var paths = JsonSerializer.Deserialize<string[]>(answer);
                if (paths == null || paths.Length != selected.Length)
                    throw new InvalidDataException(T("Unerwartete Dateiliste.", "Unexpected file list."));
                for (int i = 0; i < paths.Length; ++i)
                {
                    if (selected[i].Archived) paths[i] = CopyShellPath(paths[i], folder!);
                    else if (paths[i] == selected[i].DiskPath) paths[i] = originals[i];
                    else throw new InvalidDataException(T("Der Quellpfad wurde geändert.", "The source path changed."));
                }
                if (owner.IsCancellationRequested || !ShellInterop.LeftButtonDown()) return;
                if (Mouse.Captured == this) Mouse.Capture(null);
                copied = DropCopies(paths);
            }
            catch (Exception) when (owner.IsCancellationRequested && !token.IsCancellationRequested) { }
            finally
            {
                dragPreparation = null;
                if (Mouse.Captured == this) Mouse.Capture(null);
                if (!copied && folder != null)
                {
                    try { Directory.Delete(folder, true); } catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
                }
            }
        });
    }

    private bool DropCopies(string[] paths)
    {
        if (!ShellInterop.LeftButtonDown()) return false;
        var data = new DataObject(DataFormats.FileDrop, paths);
        // CFSTR_PREFERREDDROPEFFECT enthält ein DWORD mit DROPEFFECT_COPY.
        // Ein Drop darf weder Originale noch Kopien aus dem Arbeitsordner verschieben.
        data.SetData(InternalDragFormat, new MemoryStream([1]));
        data.SetData("Preferred DropEffect", new MemoryStream([1, 0, 0, 0]));
        return DragDrop.DoDragDrop(this, data, DragDropEffects.Copy) == DragDropEffects.Copy;
    }

    private void QuickPreview()
    {
        if (PrimaryHit() is not Hit hit || FileActionInProgress) return;
        var title = T("Schnelle Vorschau", "Quick preview");
        var body = new TextBox { IsReadOnly = true, Text = hit.PreviewText(), TextWrapping = TextWrapping.Wrap, AcceptsReturn = true,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto, Padding = new Thickness(14), Margin = new Thickness(14) };
        AutomationProperties.SetName(body, title);
        var dialog = new Window { Owner = this, Title = title + " · " + hit.Name, Width = 700, Height = 470, FontSize = 14,
            WindowStartupLocation = WindowStartupLocation.CenterOwner, Content = body };
        dialog.PreviewKeyDown += (_, e) => {
            if (Keyboard.Modifiers != ModifierKeys.None || e.Key is not (Key.Space or Key.Escape)) return;
            e.Handled = true;
            if (!e.IsRepeat) dialog.Close();
        };
        using var raw = JsonDocument.Parse(hit.Raw);
        var details = raw.RootElement.GetProperty("hit");
        bool hasSnippet = details.TryGetProperty("contentPreview", out var preview)
            && preview.TryGetProperty("snippets", out var snippets) && snippets.GetArrayLength() > 0;
        if (!IsRecordedSearch && !hit.IsFolder && !hasSnippet && !details.TryGetProperty("field", out _))
        {
            bool localOnly = LocalFileActions;
            string info = body.Text;
            var owner = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
            owner.CancelAfter(TimeSpan.FromSeconds(8));
            dialog.Closed += (_, _) => owner.Cancel();
            dialog.ContentRendered += async (_, _) => {
                FileActionInProgress = true;
                body.Text += "\n\n" + T("Lade Textvorschau…", "Loading text preview…");
                try
                {
                    using var work = new PreviewFolder(this);
                    var answer = await FileActionRequest("peek", work.Path, hit.Identity().ToJsonString(), localOnly, owner.Token);
                    using var response = JsonDocument.Parse(answer);
                    var text = response.RootElement.GetProperty("text").GetString();
                    if (!dialog.IsVisible) return;
                    body.Text = info + "\n\n" + (text ?? T("Keine Textvorschau verfügbar.", "No text preview available."));
                    if (response.RootElement.GetProperty("truncated").GetBoolean()) body.AppendText("\n…");
                }
                catch (Exception ex)
                {
                    if (dialog.IsVisible) body.Text = info + "\n\n" + (ex is OperationCanceledException ?
                        T("Zeitlimit für die Vorschau erreicht.", "Preview timed out.") : ex.Message);
                }
                finally { FileActionInProgress = false; }
            };
            try { dialog.ShowDialog(); }
            finally { owner.Dispose(); }
            return;
        }
        dialog.ShowDialog();
    }
}
