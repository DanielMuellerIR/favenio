using System.Diagnostics;
using System.IO;
using System.Text.Json;
using System.Windows;
using System.Windows.Threading;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private TaskCompletionSource? pausedQuick;

    private void ResetPause()
    {
        pausedQuick = null;
        Resume.Visibility = Visibility.Collapsed;
    }

    private void ResumeQuick()
    {
        if (pausedQuick == null) return;
        pausedQuick.TrySetResult();
        ResetPause();
        Busy.Visibility = Visibility.Visible;
        Status.Text = EmptyTitle.Text = T("Suche läuft…", "Searching…");
        EmptyText.Text = "";
    }

    private async Task<Outcome> StreamSearch(SearchSpec spec, CancellationTokenSource owner, bool quickRun, List<Hit>? comparison)
    {
        var token = owner.Token;
        var resume = quickRun ? new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously) : null;
        var pending = new List<Hit>();
        // Überlappende Suchbereiche dürfen verschiedene relative Bedingungen
        // erfüllen. Erst nach erfolgreichem Matching identische Quellen vereinen.
        var seen = spec.Roots.Length > 1 ? new HashSet<string>(StringComparer.Ordinal) : null;
        var timer = Stopwatch.StartNew();
        string? progress = null, currentReport = null, state = null;
        async Task Flush()
        {
            await Dispatcher.InvokeAsync(() => {
                if (active != owner || token.IsCancellationRequested) return;
                comparison?.AddRange(pending);
                AppendRecordingHits(pending);
                hits.Append(pending);
                ResultBatchAdded(pending);
                report = currentReport;
                if (progress != null) Status.Text = progress;
                if (state == "paused" && resume != null && !resume.Task.IsCompleted)
                {
                    if (quick)
                    {
                        pausedQuick = resume;
                        Resume.Visibility = Visibility.Visible;
                        Busy.Visibility = Visibility.Hidden;
                        Status.Text = EmptyTitle.Text = T("Pausiert · Weitere Treffer möglich", "Paused · More matches possible");
                    }
                    else resume.TrySetResult();
                }
                UpdateCount();
            }, DispatcherPriority.Background, token);
            pending.Clear();
            timer.Restart();
        }

        string? criteria = spec.More.Criteria;
        string? criteriaPath = null;
        try
        {
            if (quickRun && criteria != null)
            {
                // --criteria-file=- liest bis EOF; Quick benötigt stdin noch für die Fortsetzung.
                criteriaPath = Path.Combine(scratch, $"criteria-{Guid.NewGuid():N}.json");
                await File.WriteAllTextAsync(criteriaPath, criteria, token).ConfigureAwait(false);
                criteria = null;
            }
            var arguments = spec.Arguments(criteriaPath ?? "-");
            if (quickRun) arguments = arguments.Append("--quick-pause-after=5");
            var result = await Engine.Run(arguments, async line => {
                using var record = JsonDocument.Parse(line);
                var row = record.RootElement;
                bool stateChanged = false;
                switch (row.GetProperty("type").GetString())
                {
                    case "progress": progress = row.GetProperty("path").GetString(); break;
                    case "searchReport":
                        currentReport = line;
                        var incomingState = row.GetProperty("state").GetString();
                        stateChanged = incomingState != state;
                        state = incomingState;
                        break;
                    case "hitV2":
                        var hit = new Hit(line, row.GetProperty("hit"));
                        if (seen == null || seen.Add(hit.Identity().ToJsonString())) pending.Add(hit);
                        break;
                    default: throw new InvalidDataException(T("Unbekannter Ergebnistyp.", "Unknown result type."));
                }
                if (stateChanged || pending.Count >= 256 || timer.ElapsedMilliseconds >= 70) await Flush();
            }, token, criteria, resume: resume?.Task).ConfigureAwait(false);
            await Flush();
            return result;
        }
        finally
        {
            if (criteriaPath != null)
            {
                try
                {
                    File.Delete(criteriaPath);
                    // Beim Schließen kann der Kindprozess die Kriteriendatei noch offen haben.
                    if (lifetime.IsCancellationRequested) Directory.Delete(scratch, false);
                }
                catch (Exception ex) when (ex is IOException or UnauthorizedAccessException) { }
            }
        }
    }
}
