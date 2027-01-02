using System.IO;
using System.Windows.Documents;
using System.Windows.Media;
using System.Text.Json;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    // Prozessabbrüche können vor der Antwort des Archivhelfers liegen.
    // Dem UI ist deshalb das ganze temporäre Arbeitsverzeichnis bekannt.
    private sealed class PreviewFolder : IDisposable
    {
        private readonly MainWindow owner;
        internal readonly string Path;

        internal PreviewFolder(MainWindow owner, string kind = "preview")
        {
            this.owner = owner;
            Path = System.IO.Path.Combine(owner.scratch, $"{kind}-{Guid.NewGuid():N}");
            owner.cacheRequests.TryAdd(Path, 0);
            try { Directory.CreateDirectory(Path); }
            catch
            {
                owner.cacheRequests.TryRemove(Path, out _);
                throw;
            }
        }

        public void Dispose()
        {
            TryDeleteCacheDirectory(Path);
            owner.cacheRequests.TryRemove(Path, out _);
        }
    }

    private sealed record PreviewChoice(int Index, ResultExcerpt Excerpt);

    private Hit? previewHit;
    private ResultExcerpt? previewExcerpt;
    private ResultExcerpt[] previewContext = [];
    private CancellationTokenSource? previewRequest;
    private bool previewReady, hasMoreContext, previewEnd, previewChanged;
    private int previewOccurrence;
    private ComboBox previewQuery = null!;
    private Button previousExcerpt = null!, nextExcerpt = null!, contextExcerpt = null!;
    private TextBlock previewFeedback = null!;
    private string previewStatus = "";

    private void SetupResultPreview()
    {
        Preview.IsInactiveSelectionHighlightEnabled = true;
        previewQuery = new ComboBox { Margin = new Thickness(0, 0, 8, 0), MaxWidth = 240 };
        AutomationProperties.SetName(previewQuery, T("Begriff der Fundstelle", "Match term"));
        previewQuery.SelectionChanged += (_, _) => SelectPreviewQuery();
        PreviewTools.Children.Add(previewQuery);
        previousExcerpt = PreviewButton(T("Vorherige", "Previous"), () => LoadPreview(previewOccurrence - 1, hasMoreContext));
        nextExcerpt = PreviewButton(T("Nächste", "Next"), () => LoadPreview(previewOccurrence + 1, hasMoreContext));
        contextExcerpt = PreviewButton(T("Mehr Kontext", "More context"), TogglePreviewContext);
        AutomationProperties.SetAutomationId(previousExcerpt, "PreviousMatch");
        AutomationProperties.SetAutomationId(nextExcerpt, "NextMatch");
        AutomationProperties.SetAutomationId(contextExcerpt, "MoreContext");
        SetupVisualEvidenceButton();
        previewFeedback = new TextBlock { VerticalAlignment = VerticalAlignment.Center,
            MaxWidth = 340, TextTrimming = TextTrimming.CharacterEllipsis };
        AutomationProperties.SetLiveSetting(previewFeedback, AutomationLiveSetting.Polite);
        PreviewTools.Children.Add(previewFeedback);
        previewReady = true;
    }

    private Button PreviewButton(string label, Func<Task> command)
    {
        var button = new Button { Content = label, Margin = new Thickness(0, 0, 8, 0) };
        button.Click += async (_, _) => await command();
        PreviewTools.Children.Add(button);
        return button;
    }

    private void ClearPreviewState()
    {
        CancelPreviewRequest();
        CancelVisualEvidence();
        previewHit = null;
        previewExcerpt = null;
        previewContext = [];
        previewStatus = "";
        previewChanged = hasMoreContext = previewEnd = false;
        previewOccurrence = 0;
        if (!previewReady) return;
        previewQuery.ItemsSource = null;
        Preview.Document.Blocks.Clear();
        PreviewSource.Text = "";
        PreviewSource.Visibility = Visibility.Collapsed;
        UpdatePreviewControls();
    }

    private void CancelPreviewRequest()
    {
        var previous = previewRequest;
        if (previous == null) return;
        previewRequest = null;
        previous.Cancel();
        previewStatus = "";
        UpdatePreviewControls();
    }

    private void RefreshPreview()
    {
        if (!previewReady || refreshingResultItems) return;
        if (!previewVisible)
        {
            CancelPreviewRequest();
            CancelVisualEvidence();
            return;
        }
        var hit = Results.SelectedItem as Hit;
        if (hit != null && resultGrouping != ResultGrouping.None && !GroupFor(hit).Expanded) hit = null;
        if (ReferenceEquals(hit, previewHit)) return;
        ClearPreviewState();
        if (hit == null) return;
        previewHit = hit;
        using var row = JsonDocument.Parse(hit.Raw);
        var body = row.RootElement.GetProperty("hit");
        if (!body.TryGetProperty("contentPreview", out var proof))
        {
            SetPreviewText(hit.PreviewText());
            return;
        }
        if (proof.ValueKind != JsonValueKind.Object || !ResultExcerpt.Number(proof, "schemaVersion", out int schema) || schema != 1)
        {
            SetPreviewText(hit.Path);
            previewStatus = T("Vorschaudaten konnten nicht gelesen werden.", "The preview data could not be read.");
            UpdatePreviewControls();
            return;
        }
        string? status = ResultExcerpt.String(proof, "status");
        var choices = new List<PreviewChoice>();
        bool hasSnippets = proof.TryGetProperty("snippets", out var snippets) && snippets.ValueKind == JsonValueKind.Array;
        if (status == "ready" && hasSnippets)
        {
            int index = 0;
            foreach (var value in snippets.EnumerateArray())
            {
                if (index >= 32) break;
                if (ResultExcerpt.Read(value) is { } excerpt) choices.Add(new PreviewChoice(index, excerpt));
                index++;
            }
        }
        if (choices.Count == 0)
        {
            // Bei ungültigen Ausschnitten bleiben Pfad und Status verfügbar.
            bool invalidExcerpt = status == "ready" || hasSnippets && snippets.GetArrayLength() > 0;
            SetPreviewText(status == "sourceChanged" || invalidExcerpt || !hasSnippets ? hit.Path : hit.PreviewText());
            previewStatus = status switch {
                "sourceChanged" => T("Quelle verändert. Bitte neu suchen.", "Source changed. Search again."),
                "budgetExceeded" => T("Vorschaubudget erreicht.", "Preview budget reached."),
                _ when invalidExcerpt =>
                    T("Ausschnitt konnte nicht geprüft werden.", "The excerpt could not be verified."),
                _ => ""
            };
            UpdatePreviewControls();
            return;
        }
        PreviewSource.Text = IsRecordedSearch ? T("Aufgezeichneter Ausschnitt", "Recorded excerpt") :
            T("Quellstand geprüft", "Source verified");
        if (ResultExcerpt.String(proof, "contentEncoding") is { Length: > 0 } encoding)
            PreviewSource.Text += " · " + encoding;
        PreviewSource.Visibility = Visibility.Visible;
        previewQuery.DisplayMemberPath = "Excerpt.Label";
        previewQuery.ItemsSource = choices;
        previewQuery.SelectedIndex = 0;
    }

    private void SelectPreviewQuery()
    {
        if (previewChanged || previewQuery.SelectedItem is not PreviewChoice choice) return;
        CancelPreviewRequest();
        CancelVisualEvidence();
        previewExcerpt = choice.Excerpt;
        previewContext = [];
        previewOccurrence = 0;
        hasMoreContext = previewEnd = false;
        previewStatus = "";
        RenderPreview();
    }

    private void SetPreviewText(string text)
    {
        Preview.Document.Blocks.Clear();
        Preview.Document.Blocks.Add(new Paragraph(new Run(text)) { Margin = new Thickness(0) });
    }

    private void RenderPreview()
    {
        Preview.Document.Blocks.Clear();
        if (previewExcerpt is { } excerpt)
        {
            foreach (var line in previewContext.Where(line => line.Line < excerpt.Line)) Append(line, false);
            var focus = Append(excerpt, true);
            foreach (var line in previewContext.Where(line => line.Line > excerpt.Line)) Append(line, false);
            focus.BringIntoView();
        }
        UpdatePreviewControls();

        Paragraph Append(ResultExcerpt line, bool primary)
        {
            var paragraph = new Paragraph { Margin = new Thickness(0, 0, 0, 4) };
            var title = new Run(primary ? $"{line.Label} · {line.Position}" : line.Position) {
                FontFamily = FontFamily, FontWeight = FontWeights.SemiBold, FontSize = 12
            };
            title.SetResourceReference(TextElement.ForegroundProperty, "TextFillColorSecondaryBrush");
            paragraph.Inlines.Add(title);
            paragraph.Inlines.Add(new LineBreak());
            if (line.PrefixTruncated) paragraph.Inlines.Add("…");
            if (primary && line.Location is int start && line.Length > 0)
            {
                paragraph.Inlines.Add(line.Text[..start]);
                // Die Markierung bleibt auch ohne Tastaturfokus auf dem Text sichtbar.
                var match = new Run(line.Text.Substring(start, line.Length)) {
                    TextDecorations = TextDecorations.Underline,
                    Background = new SolidColorBrush(Color.FromArgb(65, 82, 162, 240))
                };
                paragraph.Inlines.Add(match);
                paragraph.Inlines.Add(line.Text[(start + line.Length)..]);
            }
            else paragraph.Inlines.Add(line.Text);
            if (line.SuffixTruncated) paragraph.Inlines.Add("…");
            Preview.Document.Blocks.Add(paragraph);
            return paragraph;
        }
    }

    private Task TogglePreviewContext()
    {
        if (hasMoreContext && previewOccurrence == 0 && previewQuery.SelectedItem is PreviewChoice choice)
        {
            previewExcerpt = choice.Excerpt;
            previewContext = [];
            hasMoreContext = false;
            previewStatus = "";
            RenderPreview();
            return Task.CompletedTask;
        }
        return LoadPreview(previewOccurrence, !hasMoreContext);
    }

    private void UpdatePreviewControls()
    {
        bool canNavigate = !IsRecordedSearch && previewHit != null && !previewChanged &&
            previewQuery.SelectedItem is PreviewChoice { Excerpt.Reloadable: true };
        previewQuery.Visibility = previewQuery.Items.Count > 0 ? Visibility.Visible : Visibility.Collapsed;
        previewQuery.IsEnabled = !previewChanged;
        previousExcerpt.Visibility = nextExcerpt.Visibility = contextExcerpt.Visibility = canNavigate ? Visibility.Visible : Visibility.Collapsed;
        bool idle = previewRequest == null;
        previousExcerpt.IsEnabled = idle && previewOccurrence > 0;
        nextExcerpt.IsEnabled = idle && !previewEnd;
        contextExcerpt.IsEnabled = idle;
        contextExcerpt.Content = hasMoreContext ? T("Weniger Kontext", "Less context") : T("Mehr Kontext", "More context");
        previewFeedback.Text = idle ? previewStatus : T("Fundstelle wird geladen…", "Loading match…");
        previewFeedback.ToolTip = previewFeedback.Text.Length == 0 ? null : previewFeedback.Text;
        bool showVisual = !IsRecordedSearch && !previewChanged && previewHit is { ExactPath: true } && previewExcerpt?.Visual != null;
        visualEvidenceButton.Visibility = showVisual ? Visibility.Visible : Visibility.Collapsed;
        visualEvidenceButton.IsEnabled = visualEvidenceRequest == null && idle;
        visualEvidenceButton.Content = previewExcerpt?.Visual?.Page == null ? T("Bildbereich…", "Image region…") : T("Seitenbereich…", "Page region…");
        PreviewTools.Visibility = previewHit != null && (canNavigate || showVisual || previewQuery.Items.Count > 1 || previewFeedback.Text.Length > 0)
            ? Visibility.Visible : Visibility.Collapsed;
    }

    private async Task LoadPreview(int occurrence, bool moreContext)
    {
        if (IsRecordedSearch || previewRequest != null || previewHit is not { } hit || occurrence < 0 ||
            previewQuery.SelectedItem is not PreviewChoice { Excerpt.Reloadable: true } choice) return;
        CancelVisualEvidence();
        using var request = CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);
        request.CancelAfter(TimeSpan.FromSeconds(5));
        previewRequest = request;
        UpdatePreviewControls();
        try
        {
            using var row = JsonDocument.Parse(hit.Raw);
            var input = JsonSerializer.Serialize(new { hit = row.RootElement.GetProperty("hit"),
                queryIndex = choice.Index, occurrence, context = moreContext });
            using var work = new PreviewFolder(this);
            var args = new List<string> { "preview", work.Path };
            if (LocalFileActions) args.Add("--local-only");
            string? response = null;
            var outcome = await Engine.Run(args, line => {
                if (response != null) throw new InvalidDataException(T("Mehr als eine Vorschauantwort.", "More than one preview response."));
                response = line;
                return Task.CompletedTask;
            }, request.Token, input, actions: true);
            if (previewRequest != request) return;
            if (outcome.Code != 0 || response == null) throw new InvalidDataException(outcome.Diagnostics);
            using var result = JsonDocument.Parse(response);
            var proof = result.RootElement.GetProperty("contentPreview");
            var navigation = proof.GetProperty("navigation");
            if (!ResultExcerpt.Number(navigation, "queryIndex", out int index) || index != choice.Index ||
                !ResultExcerpt.Number(navigation, "occurrence", out int position) || position != occurrence)
                throw new InvalidDataException(T("Vorschauantwort passt nicht zur Fundstelle.", "The preview response does not match the requested occurrence."));
            ApplyPreviewResponse(proof, navigation, occurrence, moreContext);
        }
        catch (Exception ex)
        {
            if (previewRequest == request)
                previewStatus = ex is OperationCanceledException ? T("Zeitgrenze der Vorschau erreicht.", "The preview timed out.") :
                    ex.Message.Length > 0 ? ex.Message : T("Fundstelle konnte nicht geladen werden.", "The match could not be loaded.");
        }
        finally
        {
            if (previewRequest == request)
            {
                previewRequest = null;
                UpdatePreviewControls();
            }
        }
    }

    private void ApplyPreviewResponse(JsonElement proof, JsonElement navigation, int occurrence, bool moreContext)
    {
        string? reason = ResultExcerpt.String(navigation, "reason");
        if (reason == "sourceChanged" || ResultExcerpt.String(proof, "status") == "sourceChanged")
        {
            previewContext = [];
            previewExcerpt = null;
            previewChanged = true;
            PreviewSource.Visibility = Visibility.Collapsed;
            previewStatus = T("Quelle verändert. Bitte neu suchen.", "Source changed. Search again.");
            RenderPreview();
            return;
        }
        if (reason == "end")
        {
            previewEnd = true;
            previewStatus = T("Keine weiteren Fundstellen.", "No more matches.");
            return;
        }
        if (reason != "ready")
        {
            previewStatus = ResultExcerpt.String(navigation, "documentMessage") ?? (reason == "positionLimit"
                ? T("Grenze der Positionsbestimmung erreicht.", "The match position limit was reached.")
                : T("Grenze für das Nachladen erreicht.", "The preview read limit was reached."));
            return;
        }
        var snippets = proof.GetProperty("snippets");
        if (snippets.GetArrayLength() != 1 || ResultExcerpt.Read(snippets[0]) is not { } excerpt)
            throw new InvalidDataException(T("Ungültiger Ausschnitt.", "Invalid excerpt."));
        previewExcerpt = excerpt;
        previewContext = navigation.GetProperty("contextLines").EnumerateArray().Take(6)
            .Select(line => ResultExcerpt.Read(line, context: true)).OfType<ResultExcerpt>().ToArray();
        if (previewOccurrence != occurrence) previewEnd = false;
        previewOccurrence = occurrence;
        hasMoreContext = moreContext;
        previewStatus = T($"Fundstelle {occurrence + 1:N0}", $"Match {occurrence + 1:N0}");
        RenderPreview();
    }
}
