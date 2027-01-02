using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const int WorkspaceByteLimit = 12 * 1024 * 1024;
    private sealed record SearchFavorite(Guid Id, SearchSpec Search, bool CurrentFolders);
    private sealed record SearchWorkspace(int Schema = 1, bool HistoryEnabled = false,
        SearchFavorite[]? Favorites = null, SearchSpec[]? Recent = null);
    private readonly LinkedList<PreviousSearchDraft> previousDrafts = new();
    private string? searchWorkspaceFile;

    partial void ConfigureWorkspaceStorage(ref string directory);

    private string SearchWorkspaceFile
    {
        get
        {
            if (searchWorkspaceFile != null) return searchWorkspaceFile;
            string directory = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "FavenioPreferences");
            ConfigureWorkspaceStorage(ref directory);
            return searchWorkspaceFile = Path.Combine(directory, "Searches.json");
        }
    }

    private SearchWorkspace ReadSearchWorkspace() => ReadSearchWorkspace(out _, inspectLegacy: false);

    private SearchWorkspace ReadSearchWorkspace(out bool containsLegacyMarks, bool inspectLegacy = true)
    {
        containsLegacyMarks = false;
        if (!File.Exists(SearchWorkspaceFile)) return new();
        using var file = new FileStream(SearchWorkspaceFile, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete);
        if (file.Length > WorkspaceByteLimit) throw new InvalidDataException(T("Zu viele gespeicherte Suchen.", "Too many saved searches."));
        SearchWorkspace? state;
        if (inspectLegacy)
        {
            using var document = JsonDocument.Parse(file);
            state = document.RootElement.Deserialize<SearchWorkspace>();
            containsLegacyMarks = document.RootElement.ValueKind == JsonValueKind.Object && document.RootElement.TryGetProperty("Marked", out _);
        }
        else state = JsonSerializer.Deserialize<SearchWorkspace>(file);
        return state is { Schema: 1 } ? state : throw InvalidSearch();
    }

    private void RemoveLegacyMarks()
    {
        // Frühere Vorabstände haben versehentlich Treffer mitgespeichert.
        // Die Umstellung übernimmt daraus ausschließlich Favoriten und Verlauf.
        try
        {
            ReadSearchWorkspace(out bool containsLegacyMarks);
            if (containsLegacyMarks) UpdateSearchWorkspace(state => state);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidDataException) { }
    }

    private void UpdateSearchWorkspace(Func<SearchWorkspace, SearchWorkspace> update)
    {
        // Hauptfenster und Schnellsuche können parallel denselben Benutzerspeicher ändern.
        using var mutex = new Mutex(false, @"Local\Favenio.SearchWorkspace");
        try
        {
            if (!mutex.WaitOne(TimeSpan.FromSeconds(2)))
                throw new IOException(T("Gespeicherte Suchen werden gerade geändert.", "Saved searches are being changed."));
        }
        catch (AbandonedMutexException) { }
        try
        {
            var state = ReadSearchWorkspace(out bool containsLegacyMarks);
            var next = update(state);
            if (ReferenceEquals(state, next) && !containsLegacyMarks) return;
            string text = JsonSerializer.Serialize(next);
            if (Encoding.UTF8.GetByteCount(text) > WorkspaceByteLimit)
                throw new InvalidDataException(T("Gespeicherte Suchen überschreiten 12 MiB.", "Saved searches exceed 12 MiB."));
            Directory.CreateDirectory(Path.GetDirectoryName(SearchWorkspaceFile)!);
            WriteFile(SearchWorkspaceFile, writer => writer.Write(text));
        }
        finally { mutex.ReleaseMutex(); }
    }

    private void RememberCompletedSearch(SearchSpec search)
    {
        try
        {
            if (!ReadSearchWorkspace().HistoryEnabled) return;
            UpdateSearchWorkspace(state => state.HistoryEnabled ? state with {
                Recent = new[] { search }.Concat((state.Recent ?? []).Where(previous => !previous.SameSearch(search))).Take(20).ToArray()
            } : state);
        }
        catch (Exception ex) when (ex is IOException or UnauthorizedAccessException or JsonException or InvalidDataException)
        {
            Status.Text += T(" · Verlauf nicht gespeichert", " · History was not saved");
        }
    }

    private static MenuItem WorkspaceMenuItem(ItemsControl root, string caption, Action? action = null, string? id = null)
    {
        var item = new MenuItem { Header = caption };
        if (action != null) item.Click += (_, _) => action();
        if (id != null) AutomationProperties.SetAutomationId(item, id);
        root.Items.Add(item);
        return item;
    }

    private void SetupSearchWorkspace()
    {
        ContentRendered += (_, _) => _ = Task.Run(RemoveLegacyMarks);
        var search = (MenuItem)MenuBar.Items[1];
        search.Items.Add(new Separator());
        var favorites = WorkspaceMenuItem(search, T("Favoriten", "Favorites"), id: "SearchFavorites");
        WorkspaceMenuItem(favorites, T("Aktuelle Suche speichern", "Save current search"));
        favorites.SubmenuOpened += (_, e) => { if (e.Source == favorites) Attempt(() => PopulateFavorites(favorites)); };
        var recent = WorkspaceMenuItem(search, T("Suchverlauf", "Search history"), id: "SearchHistory");
        WorkspaceMenuItem(recent, T("Suchverlauf einschalten", "Enable search history"));
        recent.SubmenuOpened += (_, e) => { if (e.Source == recent) Attempt(() => PopulateHistory(recent)); };
        var templates = WorkspaceMenuItem(search, T("Suchvorlagen", "Search presets"), id: "DynamicSearchPresets");
        WorkspaceMenuItem(templates, T("PDF-Dateien", "PDF files"), () => UseDraft(ExtensionSearch("pdf")));
        WorkspaceMenuItem(templates, T("Geändert in den letzten sieben Tagen", "Modified in the last seven days"), () =>
            UseDraft(SimpleDraft("") with { More = new Filters(Scope: 1, Bounds: CalendarBounds("", 2)) }));
        WorkspaceMenuItem(templates, T("Rechnungsdateien dieses Jahr", "Invoice files this year"), () => {
            var year = new DateTime(DateTime.Today.Year, 1, 1);
            string start = new DateTimeOffset(year).ToString("yyyy-MM-dd'T'HH:mm:sszzz", CultureInfo.InvariantCulture);
            var draft = SimpleDraft("(rechnung|invoice)");
            UseDraft(draft with { Regex = true, More = draft.More with { Scope = 1, Bounds = CalendarBounds(start, 0) } });
        });
        var previous = WorkspaceMenuItem(search, T("Vorige Suche", "Previous search"), RestorePreviousDraft, "PreviousSearchDraft");
        previous.InputGestureText = "Alt+←";
        search.SubmenuOpened += (_, _) => previous.IsEnabled = previousDrafts.Count > 0;
    }

    private static SearchBounds CalendarBounds(string start, int preset) => new("", "", "", "", "", "", start, "", "", "", preset, 0, SearchBounds.LocalZone);

    private void PopulateFavorites(MenuItem menu)
    {
        var state = ReadSearchWorkspace();
        menu.Items.Clear();
        void Add(string name, bool current)
        {
            var save = WorkspaceMenuItem(menu, name, () => Attempt(() => SaveFavorite(current)));
            save.IsEnabled = HasSearchInput(Snapshot());
        }
        Add(T("Suche mit diesen Ordnern speichern", "Save search with these folders"), false);
        Add(T("Suche für den jeweils aktuellen Ordner speichern", "Save search for the current folders"), true);
        foreach (var favorite in state.Favorites ?? [])
        {
            var entry = WorkspaceMenuItem(menu, SearchLabel(favorite.Search, favorite.CurrentFolders));
            WorkspaceMenuItem(entry, T("Suchangaben übernehmen", "Use search settings"), () => Attempt(() =>
                UseDraft(ValidateSavedSearch(favorite.CurrentFolders ? favorite.Search with { Roots = roots } : favorite.Search))));
            WorkspaceMenuItem(entry, T("Favorit entfernen", "Remove favorite"), () => Attempt(() =>
                UpdateSearchWorkspace(current => current with { Favorites = (current.Favorites ?? []).Where(item => item.Id != favorite.Id).ToArray() })));
        }
    }

    private void SaveFavorite(bool currentFolders)
    {
        var draft = Snapshot();
        if (!HasSearchInput(draft)) return;
        if (currentFolders) draft = draft with { Roots = [] };
        UpdateSearchWorkspace(state => {
            var previous = (state.Favorites ?? [])
                .Where(favorite => favorite.CurrentFolders != currentFolders || !favorite.Search.SameSearch(draft)).ToArray();
            if (previous.Length >= 40)
                throw new InvalidDataException(T("Es können 40 Favoriten gespeichert werden.", "Up to 40 favorites can be saved."));
            return state with { Favorites = [new SearchFavorite(Guid.NewGuid(), draft, currentFolders), .. previous] };
        });
    }

    private void PopulateHistory(MenuItem menu)
    {
        var state = ReadSearchWorkspace();
        menu.Items.Clear();
        var toggle = WorkspaceMenuItem(menu, T("Abgeschlossene Suchen merken", "Remember completed searches"));
        toggle.IsCheckable = true;
        toggle.IsChecked = state.HistoryEnabled;
        toggle.Click += (_, _) => Attempt(() => UpdateSearchWorkspace(current => current with { HistoryEnabled = toggle.IsChecked }));
        var clear = WorkspaceMenuItem(menu, T("Suchverlauf löschen", "Clear search history"), () => Attempt(() =>
            UpdateSearchWorkspace(current => current with { Recent = [] })));
        clear.IsEnabled = state.Recent is { Length: > 0 };
        if (!state.HistoryEnabled) return;
        foreach (var search in state.Recent ?? [])
            WorkspaceMenuItem(menu, SearchLabel(search, false), () => Attempt(() => UseDraft(ValidateSavedSearch(search))));
    }

    private static string SearchLabel(SearchSpec draft, bool currentFolders)
    {
        string name = draft.Query.Length > 0 ? draft.Query.ReplaceLineEndings(" ") : T("Suche mit Filtern", "Search with filters");
        string scope = currentFolders ? T("aktueller Suchbereich", "current search scope") :
            string.Join(", ", draft.Roots.Select(path => Path.GetFileName(Path.TrimEndingDirectorySeparator(path)) is { Length: > 0 } leaf ? leaf : path));
        name = name.Replace("_", "__") + " · " + scope.Replace("_", "__");
        int limit = name.Length > 100 && char.IsHighSurrogate(name[98]) ? 98 : 99;
        return name.Length <= 100 ? name : name[..limit] + "…";
    }

    private SearchSpec SimpleDraft(string query) => new(roots, query, 0, Archives.IsChecked == true, false, false,
        HiddenFiles.IsChecked == true, new Filters(LocalOnly: more.LocalOnly));

    private SearchSpec ExtensionSearch(string extension)
    {
        var draft = SimpleDraft("");
        string criterion = JsonSerializer.Serialize(new { schemaVersion = 1,
            root = new { id = "extension", field = "extension", @operator = "equals", value = extension } });
        return draft with { More = draft.More with { Scope = 1, Criteria = criterion } };
    }

    private void UseDraft(SearchSpec draft)
    {
        var current = Snapshot();
        if (draft.SameSearch(current)) return;
        if (previousDrafts.Count >= 12) previousDrafts.RemoveLast();
        previousDrafts.AddFirst(new PreviousSearchDraft(current, CaptureResultsSnapshot()));
        int remaining = PreviousResultsByteLimit;
        for (var entry = previousDrafts.First; entry != null; entry = entry.Next)
        {
            if (entry.Value.Results is not { } previous) continue;
            if (previous.Bytes <= remaining) remaining -= previous.Bytes;
            else entry.Value = entry.Value with { Results = null };
        }
        LoadSearchDraft(draft);
    }

    private void RestorePreviousDraft()
    {
        if (previousDrafts.First is not { Value: var draft }) return;
        previousDrafts.RemoveFirst();
        LoadSearchDraft(draft.Search);
        if (draft.Results is not { } snapshot) return;
        if (!ReferenceEquals(snapshot.Search, last) || snapshot.Version != resultVersion)
            RestoreResultsSnapshot(snapshot);
        else if (!Results.SelectedItems.OfType<Hit>().ToHashSet().SetEquals(snapshot.Selection))
        {
            refreshingResultItems = true;
            try
            {
                Results.SelectedItems.Clear();
                RestoreResultSelection(snapshot.Selection);
            }
            finally { refreshingResultItems = false; }
            UpdatePreview();
            UpdateGroupToggle();
            UpdateResultFilterStatus();
        }
    }

    private static string? ResultExtension(Hit? hit)
    {
        if (hit is not { IsFolder: false }) return null;
        string name = hit.Name;
        int dot = name.LastIndexOf('.');
        // Wie splitext zählt ein Punkt erst hinter dem ersten Nicht-Punkt.
        return dot > 0 && name.Length - dot - 1 is > 0 and <= 256 &&
            name.AsSpan(0, dot).ContainsAnyExcept('.') ? name[(dot + 1)..] : null;
    }

    private static string? ResultFolder(Hit? hit) => hit is { ExactPath: true }
        ? hit is { IsFolder: true, Archived: false } ? hit.DiskPath : Path.GetDirectoryName(hit.DiskPath)
        : null;

    private void SearchResultExtension()
    {
        if (ResultExtension(PrimaryHit()) is { } extension) UseDraft(ExtensionSearch(extension));
    }

    private void SearchResultFolder()
    {
        if (ResultFolder(PrimaryHit()) is { Length: > 0 } folder)
            UseDraft(Snapshot() with { Roots = [folder] });
    }
}
