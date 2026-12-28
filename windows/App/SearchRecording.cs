using System.Buffers;
using System.Globalization;
using System.IO;
using System.Text;
using System.Text.Encodings.Web;
using System.Text.Json;
using System.Text.Json.Serialization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using Microsoft.Win32;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private const int RecordingHitLimit = 128;
    private const int RecordingByteLimit = 196_608;
    private const string RecordingFormat = "favenio.windows.search-recording";
    private static readonly UTF8Encoding RecordingUtf8 = new(false, true);
    private static readonly JsonSerializerOptions RecordingJson = new() {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase,
        UnmappedMemberHandling = JsonUnmappedMemberHandling.Disallow,
        Encoder = JavaScriptEncoder.UnsafeRelaxedJsonEscaping
    };
    private static readonly JsonDocumentOptions RecordingDocumentOptions = new() { AllowDuplicateProperties = false };

    private sealed record RecordingFile(string Format, int SchemaVersion, DateTimeOffset RecordedAt,
        string State, SearchSpec Configuration, JsonElement Report, string Diagnostics, JsonElement[] Hits);
    private sealed record SearchRecording(SearchSpec Search, Hit[] Hits, string Report, string Diagnostics,
        string State, DateTimeOffset RecordedAt);

    private SearchRecording? openedRecording;
    // Entf und Papierkorb verändern nur die Ansicht. Bis zur Aufnahmegrenze
    // bleiben die ursprünglichen Treffer des Laufs mit ihrem Bericht verbunden.
    private List<Hit>? recordingHits;
    private int recordingHitBytes;
    private string? recordingSearchState;
    private bool IsRecordedSearch => openedRecording != null;

    private static string RecordingFilter => T("Favenio-Suchaufzeichnung", "Favenio search recording") + "|*.favenio-recording.json";
    private static InvalidDataException InvalidRecording(Exception? cause = null) =>
        new(T("Ungültige Suchaufzeichnung.", "Invalid search recording."), cause);
    private static InvalidDataException OversizedRecording() => new(T(
        "Eine Aufzeichnung darf höchstens 128 Treffer und 192 KiB umfassen.",
        "A recording can contain up to 128 matches and 192 KiB."));

    private void SetupRecordings()
    {
        var file = (MenuItem)MenuBar.Items[0];
        int insert = Math.Max(0, file.Items.Count - 2);
        MenuItem Add(string title, string id)
        {
            var item = new MenuItem { Header = title };
            AutomationProperties.SetAutomationId(item, id);
            file.Items.Insert(insert++, item);
            return item;
        }
        var save = Add(T("Suchstand aufzeichnen…", "Record search results…"), "RecordSearchResults");
        var open = Add(T("Suchaufzeichnung öffnen…", "Open search recording…"), "OpenSearchRecording");
        var compare = Add(T("Suche erneut ausführen und vergleichen", "Rerun search and compare"), "CompareSearchRecording");
        save.Click += (_, _) => Attempt(SaveSearchRecording);
        open.Click += (_, _) => Attempt(OpenSearchRecording);
        compare.Click += async (_, _) => {
            try { await CompareSearchRecording(); }
            catch (Exception ex) { if (!lifetime.IsCancellationRequested) Error(ex); }
        };
        file.SubmenuOpened += (_, _) => {
            save.IsEnabled = CanRecordSearch;
            open.IsEnabled = active == null;
            compare.IsEnabled = active == null && IsRecordedSearch;
        };
    }

    private void ResetRecording()
    {
        openedRecording = null;
        recordingSearchState = null;
        recordingHits = [];
        recordingHitBytes = 0;
    }

    private void AppendRecordingHits(List<Hit> pending)
    {
        if (recordingHits == null) return;
        if (pending.Count <= RecordingHitLimit - recordingHits.Count)
        {
            foreach (var hit in pending)
            {
                int bytes = RecordingUtf8.GetByteCount(hit.Raw);
                if (bytes > RecordingByteLimit - recordingHitBytes)
                {
                    recordingHits = null;
                    return;
                }
                recordingHitBytes += bytes;
            }
            recordingHits.AddRange(pending);
        }
        else recordingHits = null;
    }

    private void EndRecordingSearch(string state) => recordingSearchState = state;

    private bool CanRecordSearch => active == null && last != null && report != null && recordingSearchState != null;

    private byte[] CurrentRecording()
    {
        if (recordingHits == null) throw OversizedRecording();
        return EncodeRecording(new SearchRecording(last!, recordingHits.ToArray(), report!, diagnostics,
            recordingSearchState!, DateTimeOffset.UtcNow));
    }

    private void SaveSearchRecording()
    {
        if (!CanRecordSearch) return;
        byte[] bytes = CurrentRecording();
        var dialog = new SaveFileDialog { Filter = RecordingFilter, DefaultExt = ".favenio-recording.json",
            FileName = T("Favenio-Suchstand", "Favenio-Search-Recording") };
        if (dialog.ShowDialog(this) != true) return;
        WriteFile(dialog.FileName, writer => writer.Write(RecordingUtf8.GetString(bytes)));
    }

    private void OpenSearchRecording()
    {
        if (active != null) return;
        var dialog = new OpenFileDialog { Filter = RecordingFilter };
        if (dialog.ShowDialog(this) != true || active != null) return;
        using var stream = File.OpenRead(dialog.FileName);
        if (stream.Length > RecordingByteLimit) throw OversizedRecording();
        var bytes = new byte[stream.Length];
        stream.ReadExactly(bytes);
        if (stream.ReadByte() != -1) throw InvalidRecording();
        var recording = DecodeRecording(bytes);

        // Die Aufzeichnung ist vollständig geprüft. Erst dann sichtbare Daten ersetzen.
        ApplySavedSearch(recording.Search);
        openedRecording = recording;
        last = recording.Search;
        report = recording.Report;
        diagnostics = recording.Diagnostics;
        hits.Append(recording.Hits.ToList());
        ResultBatchAdded(recording.Hits);
        Status.Text = T("Aufgezeichneter Suchstand", "Recorded search results")
            + " · " + recording.RecordedAt.ToLocalTime().ToString("g") + " · " + CoverageText(report, recording.State);
        EmptyTitle.Text = T("Keine aufgezeichneten Treffer", "No recorded matches");
        EmptyText.Text = "";
        UpdateCount();
    }

    private async Task CompareSearchRecording()
    {
        if (active != null || openedRecording is not { } earlier) return;
        ApplySavedSearch(earlier.Search);
        var runHits = new List<Hit>();
        var run = Start(runHits);
        var runSpec = last;
        await run;
        if (runSpec == null || !ReferenceEquals(runSpec, last) || active != null || lifetime.IsCancellationRequested) return;

        string title = T("Suchläufe vergleichen", "Compare search runs");
        if (recordingSearchState != "finished" || report == null)
        {
            string summary = recordingSearchState == "cancelled"
                ? T("Die neue Suche wurde abgebrochen.", "The new search was cancelled.")
                : T("Die neue Suche ist fehlgeschlagen.", "The new search failed.");
            Details(title, summary + (diagnostics.Length > 0 ? "\n\n" + diagnostics : ""));
            return;
        }
        string? dateProblem = RecordingDateProblem(earlier.Search, earlier.Report, report);
        if (dateProblem != null)
        {
            Details(title, dateProblem);
            return;
        }
        string currentCoverage = CoverageText(report, recordingSearchState);
        var difference = await Task.Run(() => CompareRecordingHits(earlier.Hits, runHits), lifetime.Token);
        if (!ReferenceEquals(runSpec, last) || active != null || lifetime.IsCancellationRequested) return;

        string earlierCoverage = CoverageText(earlier.Report, earlier.State);
        var panel = new DockPanel { Margin = new Thickness(14) };
        var coverage = new TextBlock { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 12),
            Text = T("Frühere Suche", "Earlier search") + " · " + earlierCoverage + "\n"
                + T("Neue Suche", "New search") + " · " + currentCoverage };
        DockPanel.SetDock(coverage, Dock.Top);
        panel.Children.Add(coverage);
        var tabs = new TabControl();
        panel.Children.Add(tabs);
        void AddResults(string heading, Hit[] entries, string id)
        {
            var list = new ListBox { ItemsSource = entries, DisplayMemberPath = nameof(Hit.Path) };
            AutomationProperties.SetAutomationId(list, id);
            AutomationProperties.SetName(list, heading);
            tabs.Items.Add(new TabItem { Header = $"{heading} ({entries.Length:N0})", Content = list });
        }
        AddResults(T("Neu gefunden", "Newly found"), difference.Added, "RecordingNewHits");
        AddResults(T("Nur früher gefunden", "Earlier only"), difference.EarlierOnly, "RecordingEarlierHits");
        tabs.SelectedIndex = difference.Added.Length == 0 && difference.EarlierOnly.Length > 0 ? 1 : 0;
        var dialog = new Window { Owner = this, Title = title, Width = 740, Height = 470,
            MinWidth = 480, MinHeight = 300, FontSize = FontSize, Content = panel,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        dialog.ShowDialog();
    }

    private static string CoverageText(string raw, string state)
    {
        if (state == "cancelled") return T("Abgebrochen", "Cancelled");
        if (state == "failed") return T("Fehlgeschlagen", "Failed");
        using var doc = JsonDocument.Parse(raw);
        return doc.RootElement.GetProperty("coverage").GetString() == "withinRequestedScope"
            ? T("Im gewählten Umfang beendet", "Finished within requested scope")
            : T("Abdeckung eingeschränkt", "Coverage is limited");
    }

    private static (Hit[] Added, Hit[] EarlierOnly) CompareRecordingHits(Hit[] earlier, IEnumerable<Hit> recent)
    {
        var earlierKeys = earlier.Select(RecordingIdentity).ToHashSet(StringComparer.Ordinal);
        var recentKeys = new HashSet<string>(StringComparer.Ordinal);
        var added = recent.Where(hit => {
            string key = RecordingIdentity(hit);
            return recentKeys.Add(key) && !earlierKeys.Contains(key);
        }).ToArray();
        var earlierOnly = earlier.DistinctBy(RecordingIdentity, StringComparer.Ordinal)
            .Where(hit => !recentKeys.Contains(RecordingIdentity(hit))).ToArray();
        return (added, earlierOnly);
    }

    private static string RecordingIdentity(Hit hit)
    {
        using var row = JsonDocument.Parse(hit.Raw);
        var value = row.RootElement.GetProperty("hit");
        string? path = value.GetProperty("filesystemPathBytes").GetString();
        // Base64 enthält kein ":". Jede Archivstufe bleibt einzeln erhalten.
        return value.TryGetProperty("archiveMemberBytes", out var members)
            ? path + ":" + string.Join(":", members.EnumerateArray().Select(item => item.GetString())) : path!;
    }

    private static string? RecordingDateProblem(SearchSpec spec, string earlier, string recent)
    {
        string missing = T("Für mindestens einen Lauf fehlen gültige Belege der verwendeten Kalendergrenzen.",
            "At least one search is missing valid evidence of its calendar bounds.");
        try
        {
            var questions = RecordingDateQuestions(spec);
            if (!questions.Values.Any(question => question.GetProperty("kind").GetString() == "relative")) return null;
            var oldBounds = ReadRecordingDateBounds(earlier, questions);
            var newBounds = ReadRecordingDateBounds(recent, questions);
            if (oldBounds == null || newBounds == null) return missing;
            return oldBounds.All(pair => newBounds[pair.Key] == pair.Value) ? null : T(
                "Die tatsächlich verwendeten Kalendergrenzen der beiden Läufe unterscheiden sich.",
                "The two searches used different calendar bounds.");
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or KeyNotFoundException or ArgumentException)
        {
            return missing;
        }
    }

    private static Dictionary<string, JsonElement> RecordingDateQuestions(SearchSpec spec)
    {
        const string prefix = "--date-ranges-json=";
        var questions = new Dictionary<string, JsonElement>(StringComparer.Ordinal);
        var range = spec.More.Bounds?.Arguments().FirstOrDefault(arg => arg.StartsWith(prefix, StringComparison.Ordinal));
        if (range != null)
        {
            using var top = JsonDocument.Parse(range[prefix.Length..]);
            foreach (var question in top.RootElement.GetProperty("ranges").EnumerateObject())
                questions.Add(question.Name, question.Value.Clone());
        }
        if (spec.More.Criteria != null)
        {
            using var criteria = JsonDocument.Parse(spec.More.Criteria, RecordingDocumentOptions);
            void AddCriteriaDates(JsonElement node)
            {
                if (node.TryGetProperty("children", out var children))
                {
                    foreach (var child in children.EnumerateArray()) AddCriteriaDates(child);
                }
                else if (node.GetProperty("field").GetString() is "created" or "modified"
                    && node.GetProperty("value") is { ValueKind: JsonValueKind.Object } value)
                {
                    questions.Add("criteria:" + node.GetProperty("id").GetString(), value.Clone());
                }
            }
            AddCriteriaDates(criteria.RootElement.GetProperty("root"));
        }
        return questions;
    }

    private static Dictionary<string, (double Lower, double Upper)>? ReadRecordingDateBounds(
        string report, Dictionary<string, JsonElement> questions)
    {
        using var doc = JsonDocument.Parse(report, RecordingDocumentOptions);
        if (!doc.RootElement.TryGetProperty("dateResolution", out var proof)
            || proof.GetProperty("schemaVersion").GetInt32() != 1 || RecordingUtf8.GetByteCount(proof.GetRawText()) > 65536)
            return null;
        var entries = proof.GetProperty("entries");
        if (entries.GetArrayLength() != questions.Count || entries.GetArrayLength() > 130) return null;
        string? reference = proof.GetProperty("referenceInput").GetString();
        double stamp = proof.GetProperty("referenceTime").GetDouble();
        if (!MatchesEpoch(reference, stamp) || !MatchesEpoch(proof.GetProperty("referenceISO").GetString(), stamp)) return null;
        var configuration = doc.RootElement.GetProperty("configuration");
        if (configuration.TryGetProperty("date_reference_time", out var input) && input.GetString() != reference) return null;
        var bounds = new Dictionary<string, (double, double)>(StringComparer.Ordinal);
        foreach (var entry in entries.EnumerateArray())
        {
            if (entry.GetProperty("id").GetString() is not string id || !questions.TryGetValue(id, out var question)
                || !JsonElement.DeepEquals(question, entry.GetProperty("question"))) return null;
            double lower = entry.GetProperty("lowerEpoch").GetDouble(), upper = entry.GetProperty("upperEpoch").GetDouble();
            if (!double.IsFinite(lower) || !double.IsFinite(upper) || lower > upper || !bounds.TryAdd(id, (lower, upper))) return null;
            if (question.GetProperty("kind").GetString() == "relative")
            {
                double exclusive = Math.BitIncrement(upper);
                if (lower > stamp || stamp >= exclusive || !MatchesEpoch(entry.GetProperty("lowerISO").GetString(), lower)
                    || !MatchesEpoch(entry.GetProperty("upperISO").GetString(), exclusive - 1)
                    || !MatchesEpoch(entry.GetProperty("upperExclusiveISO").GetString(), exclusive)) return null;
            }
        }
        return bounds;
    }

    private static bool MatchesEpoch(string? iso, double epoch)
    {
        if (!double.IsFinite(epoch) || !DateTimeOffset.TryParseExact(iso,
            ["yyyy-MM-dd'T'HH:mm:ssK", "yyyy-MM-dd'T'HH:mm:ss.FFFFFFK"],
            CultureInfo.InvariantCulture, DateTimeStyles.None, out var parsed) || iso == null
            || !(iso.EndsWith('Z') || iso.Length >= 6 && iso[^6] is '+' or '-')) return false;
        long ticks = parsed.UtcTicks - DateTimeOffset.UnixEpoch.UtcTicks;
        double actual = ticks / TimeSpan.TicksPerSecond + (ticks % TimeSpan.TicksPerSecond) / (double)TimeSpan.TicksPerSecond;
        return Math.Abs(actual - epoch) <= Math.Abs(Math.BitIncrement(actual) - actual);
    }

    private static byte[] EncodeRecording(SearchRecording recording)
    {
        int total = RecordingUtf8.GetByteCount(recording.Report) + RecordingUtf8.GetByteCount(recording.Diagnostics);
        if (recording.Hits.Length > RecordingHitLimit) throw OversizedRecording();
        foreach (var hit in recording.Hits)
        {
            total += RecordingUtf8.GetByteCount(hit.Raw);
            if (total > RecordingByteLimit) throw OversizedRecording();
        }
        var data = new RecordingFile(RecordingFormat, 1, recording.RecordedAt, recording.State,
            recording.Search, ReadRecordingElement(recording.Report), recording.Diagnostics,
            recording.Hits.Select(hit => ReadRecordingElement(hit.Raw)).ToArray());
        var bytes = JsonSerializer.SerializeToUtf8Bytes(data, RecordingJson);
        DecodeRecording(bytes);
        return bytes;
    }

    private static JsonElement ReadRecordingElement(string raw)
    {
        using var doc = JsonDocument.Parse(raw, RecordingDocumentOptions);
        return doc.RootElement.Clone();
    }

    private static SearchRecording DecodeRecording(byte[] bytes)
    {
        if (bytes.Length > RecordingByteLimit) throw OversizedRecording();
        try
        {
            using var doc = JsonDocument.Parse(bytes, RecordingDocumentOptions);
            var data = doc.RootElement.Deserialize<RecordingFile>(RecordingJson);
            if (data is not { Format: RecordingFormat, SchemaVersion: 1, Diagnostics.Length: <= 32768, Hits: not null }
                || data.RecordedAt == default || data.State is not ("finished" or "cancelled" or "failed"))
                throw InvalidRecording();
            if (data.Hits.Length > RecordingHitLimit) throw OversizedRecording();
            SearchSpec search;
            try { search = ValidateSavedSearch(data.Configuration); }
            catch (InvalidDataException ex) { throw InvalidRecording(ex); }
            ValidateRecordingReport(data.Report, data.State, search);
            var entries = data.Hits.Select(row => DecodeRecordingHit(row, search)).ToArray();
            return new(search, entries, data.Report.GetRawText(), data.Diagnostics, data.State, data.RecordedAt);
        }
        catch (Exception ex) when (ex is JsonException or InvalidOperationException or KeyNotFoundException or ArgumentException or FormatException)
        {
            throw InvalidRecording(ex);
        }
    }

    private static void ValidateRecordingReport(JsonElement row, string state, SearchSpec search)
    {
        string? reportState = row.GetProperty("state").GetString();
        string? coverage = row.GetProperty("coverage").GetString();
        var configuration = row.GetProperty("configuration");
        if (row.GetProperty("type").GetString() != "searchReport" || row.GetProperty("schemaVersion").GetInt32() != 1
            || !row.GetProperty("runID").TryGetGuid(out _)
            || !double.IsFinite(row.GetProperty("startedAt").GetDouble()) || !double.IsFinite(row.GetProperty("capturedAt").GetDouble())
            || reportState is not ("running" or "paused" or "finished" or "cancelled" or "failed")
            || (state == "finished" && reportState != "finished")
            || coverage is not ("withinRequestedScope" or "incomplete")
            || (coverage == "withinRequestedScope" && reportState != "finished")
            || configuration.ValueKind != JsonValueKind.Object)
            throw InvalidRecording();
        using var criteria = JsonDocument.Parse(search.More.Criteria ?? "null", RecordingDocumentOptions);
        if (search.More.Criteria != null && (!criteria.RootElement.TryGetProperty("root", out var criterion)
            || criterion.ValueKind != JsonValueKind.Object || !criteria.RootElement.TryGetProperty("schemaVersion", out var version)
            || version.GetInt32() is not (1 or 2 or 3) || RecordingUtf8.GetByteCount(search.More.Criteria) > 65536))
            throw InvalidRecording();
        if (!configuration.TryGetProperty("truncated", out var truncated) || truncated.ValueKind != JsonValueKind.True)
        {
            var paths = configuration.GetProperty("paths").EnumerateArray().Select(path => path.GetString());
            if (!search.Roots.SequenceEqual(paths, StringComparer.Ordinal)) throw InvalidRecording();
            if (!JsonElement.DeepEquals(criteria.RootElement, configuration.GetProperty("criteria"))) throw InvalidRecording();
        }
        foreach (var reason in row.GetProperty("reasons").EnumerateArray())
        {
            if (reason.GetProperty("label").GetString() == null || reason.GetProperty("count").GetInt64() < 0)
                throw InvalidRecording();
            foreach (var example in reason.GetProperty("examples").EnumerateArray())
                if (example.GetProperty("path").GetString() == null) throw InvalidRecording();
        }
    }

    private static Hit DecodeRecordingHit(JsonElement row, SearchSpec search)
    {
        if (row.GetProperty("type").GetString() != "hitV2" || row.GetProperty("schemaVersion").GetInt32() != 2)
            throw InvalidRecording();
        var payload = row.GetProperty("hit");
        if (payload.GetProperty("path").GetString() is not { Length: > 0 } path || path.Contains('\0'))
            throw InvalidRecording();
        string file = payload.GetProperty("filesystemPath").GetString() ?? throw InvalidRecording();
        string root = payload.GetProperty("searchRoot").GetString() ?? throw InvalidRecording();
        ValidateRecordingBytes(payload.GetProperty("filesystemPathBytes"), file, filesystem: true);
        ValidateRecordingBytes(payload.GetProperty("searchRootPathBytes"), root, filesystem: true);
        if (!search.Roots.Contains(root, StringComparer.Ordinal) || !Path.IsPathFullyQualified(file))
            throw InvalidRecording();
        string relative = Path.GetRelativePath(root, file);
        if (Path.IsPathRooted(relative) || relative == ".." || relative.StartsWith(".." + Path.DirectorySeparatorChar, StringComparison.Ordinal))
            throw InvalidRecording();
        var members = payload.GetProperty("archiveMembers");
        int depth = members.GetArrayLength();
        bool directory = payload.GetProperty("isDirectory").GetBoolean();
        if (depth > 100 || payload.GetProperty("type").GetString() != (depth > 0 ? "member" : directory ? "dir" : "file"))
            throw InvalidRecording();
        var visible = new StringBuilder(file);
        if (depth > 0)
        {
            var memberBytes = payload.GetProperty("archiveMemberBytes");
            if (memberBytes.GetArrayLength() != depth) throw InvalidRecording();
            for (int i = 0; i < depth; i++)
            {
                if (members[i].GetString() is not { Length: > 0 } name || name.Contains('\0')) throw InvalidRecording();
                ValidateRecordingBytes(memberBytes[i], name);
                visible.Append("!/").Append(directory && i == depth - 1 ? name.TrimEnd('/') : name);
            }
        }
        else if (payload.TryGetProperty("archiveMemberBytes", out _)) throw InvalidRecording();
        if (visible.ToString() != path) throw InvalidRecording();
        var hit = new Hit(row.GetRawText(), payload);
        // Prüft auch die vom Standard-Renderer gelesenen Vorschaufelder ohne Quellzugriff.
        _ = hit.PreviewText();
        return hit;
    }

    private static void ValidateRecordingBytes(JsonElement element, string? display, bool filesystem = false)
    {
        byte[] bytes = element.GetBytesFromBase64();
        if (bytes.Length == 0 || bytes.AsSpan().Contains((byte)0) || Convert.ToBase64String(bytes) != element.GetString())
            throw InvalidRecording();
        var visible = new StringBuilder();
        ReadOnlySpan<byte> rest = bytes;
        while (!rest.IsEmpty)
        {
            if (Rune.DecodeFromUtf8(rest, out var rune, out int used) == OperationStatus.Done)
                visible.Append(rune.ToString());
            else
            {
                // Windows-Pfade können UTF-8-kodierte Surrogate enthalten. In
                // Archivnamen ersetzt der Kern jedes ungültige Byte einzeln.
                used = filesystem && rest is [0xED, >= 0xA0 and <= 0xBF, >= 0x80 and <= 0xBF, ..] ? 3 : 1;
                visible.Append('\uFFFD');
            }
            rest = rest[used..];
        }
        if (visible.ToString() != display) throw InvalidRecording();
    }
}
