using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private string? disabledCriteria;
    private string[]? metadataFields;

    private async Task<string[]> MetadataFields()
    {
        if (metadataFields != null) return metadataFields;
        var fields = new List<string>();
        var outcome = await Engine.Run(["--list-metadata-fields"], line => {
            if (line.Length > 0) fields.Add(line);
            return Task.CompletedTask;
        }, lifetime.Token);
        if (outcome.Code != 0 || fields.Count == 0)
            throw new InvalidOperationException(T("Metadatenfelder konnten nicht geladen werden.",
                "Could not load metadata fields."));
        return metadataFields = fields.ToArray();
    }

    private static int SelectMetadataField(ComboBox box, IEnumerable<string> fields, string? saved)
    {
        string[] names = fields.ToArray();
        int index = Array.FindIndex(names, name => string.Equals(name, saved?.Trim(), StringComparison.OrdinalIgnoreCase));
        // Unbekannte Vorlagenfelder dürfen die Suche nicht still erweitern.
        if (index < 0 && !string.IsNullOrEmpty(saved))
        {
            index = names.Length;
            names = [.. names, saved];
        }
        box.ItemsSource = new string[] { T("Alle Felder", "All fields") }.Concat(names).ToArray();
        return index + 1;
    }

    private void UpdateFilters()
    {
        SyncSearchOptions();
        CriteriaEnabled.IsChecked = more.Criteria != null;
        var defaults = new Filters(Scope: more.Scope, Exact: more.Exact, LinesOfExclusions: more.LinesOfExclusions);
        Filters.Content = T("Weitere Filter", "More filters") + (more == defaults ? "…" : " •");
    }

    private void EditFilters() => EditFilters(false);

    private void EditFilters(bool criteriaTab)
    {
        var dialog = new Window { Owner = this, Title = T("Suchfilter", "Search filters"), Width = 620, MinWidth = 480,
            Height = Math.Min(710, SystemParameters.WorkArea.Height), MinHeight = 370, FontSize = 14,
            WindowStartupLocation = WindowStartupLocation.CenterOwner };
        var layout = new DockPanel { Margin = new Thickness(18) };
        dialog.Content = layout;
        var buttons = new StackPanel { Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Right, Margin = new Thickness(0,14,0,0) };
        DockPanel.SetDock(buttons, Dock.Bottom); layout.Children.Add(buttons);
        var apply = new Button { Content = T("Übernehmen", "Apply"), Padding = new Thickness(18,6,18,6), IsDefault = true };
        buttons.Children.Add(new Button { Content = T("Abbrechen", "Cancel"), IsCancel = true, Padding = apply.Padding, Margin = new Thickness(0,0,10,0) });
        buttons.Children.Add(apply);
        var tabs = new TabControl();
        layout.Children.Add(tabs);
        StackPanel Tab(string heading)
        {
            var stack = new StackPanel { Margin = new Thickness(10,4,14,10) };
            tabs.Items.Add(new TabItem { Header = heading, Content = new ScrollViewer {
                Content = stack, VerticalScrollBarVisibility = ScrollBarVisibility.Auto } });
            return stack;
        }
        var panel = Tab(T("Umfang", "Scope"));
        void Label(string text) => panel.Children.Add(new TextBlock { Text = text, TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0,10,0,4) });
        CheckBox Check(string text, bool initial)
        {
            var box = new CheckBox { Content = text, IsChecked = initial, Margin = new Thickness(0,8,0,0) };
            panel.Children.Add(box); return box;
        }
        TextBox Input(string title, string initial, int lines = 1)
        {
            Label(title);
            var input = new TextBox { Text = initial, MinLines = lines, MaxLines = Math.Max(lines, 6), AcceptsReturn = lines > 1,
                VerticalScrollBarVisibility = lines > 1 ? ScrollBarVisibility.Auto : ScrollBarVisibility.Hidden,
                TextWrapping = TextWrapping.Wrap, MaxLength = lines == 1 ? 4096 : 262144 };
            AutomationProperties.SetName(input, title); panel.Children.Add(input); return input;
        }
        ComboBox Choices(string title, string[] options, int index)
        {
            Label(title);
            var box = new ComboBox { ItemsSource = options, SelectedIndex = Math.Max(0,index) };
            AutomationProperties.SetName(box, title); panel.Children.Add(box); return box;
        }
        var scope = Choices(T("Objekte", "Items"), [T("Dateien und Ordner", "Files and folders"), T("Nur Dateien", "Files only"), T("Nur Ordner", "Folders only")], more.Scope);
        var depth = Input(T("Ordnertiefe (leer für unbegrenzt)", "Folder depth (leave empty for unlimited)"), more.Depth);
        var archiveDepth = Input(T("Archivtiefe (1–100)", "Archive depth (1–100)"), more.ArchiveDepth.ToString());
        var exclude = Input(T("Ausschlüsse, ein Muster pro Zeile", "Exclusions, one pattern per line"),
            more.LinesOfExclusions ? more.Exclude : string.Join(Environment.NewLine,
                more.Exclude.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries)), 3);
        var local = Check(T("Nur lokal vorhandene Inhalte lesen", "Read only locally available content"), more.LocalOnly);
        local.ToolTip = T("Nicht verfügbare Cloud-Dateien und unbekannte Umleitungen auslassen.",
            "Skip unavailable cloud files and unknown redirects.");
        var exact = Check(T("Ganzen Namen oder ganze Zeile vergleichen", "Match entire name or line"), more.Exact);
        var literal = Check(T("Platzhalter wörtlich lesen", "Match wildcards literally"), more.Literal);
        var terms = Input(T("Weitere Begriffe, einer pro Zeile (alle erforderlich)", "Additional terms, one per line (all required)"), more.Terms, 3);
        var readBounds = BoundsEditor(Tab(T("Größe und Datum", "Size and dates")));
        panel = Tab(T("Text und OCR", "Text and OCR"));
        var metadata = Choices(T("Feld bei der Metadatensuche", "Field for metadata searches"), [], 0);
        metadata.IsEnabled = apply.IsEnabled = false;
        dialog.Loaded += async (_, _) => {
            try
            {
                var fields = await MetadataFields();
                if (!dialog.IsVisible) return;
                metadata.SelectedIndex = SelectMetadataField(metadata, fields, more.MetadataField);
                metadata.IsEnabled = apply.IsEnabled = true;
            }
            catch (Exception ex)
            {
                if (!dialog.IsVisible || lifetime.IsCancellationRequested) return;
                metadata.SelectedIndex = SelectMetadataField(metadata, [], more.MetadataField);
                apply.IsEnabled = true;
                MessageBox.Show(dialog, ex.Message, "Favenio");
            }
        };
        string[] encodings = ["utf-8", "auto", "utf-16-le", "utf-16-be", "windows-1252", "iso-8859-1", "mac-roman"];
        var encoding = Choices(T("Kodierung für Dateiinhalte", "Encoding for file contents"), encodings, Array.IndexOf(encodings, more.Encoding));
        Label(T("Texterkennung im Modus „Dokumenttext“ verwendet das lokale Windows-Sprachmodell.",
            "In Document text mode, OCR uses the local Windows language model."));
        var image = Check(T("Bilder lesen", "Read images"), more.ImageOcr);
        var pdf = Check(T("Gescannte PDF-Seiten lesen", "Read scanned PDF pages"), more.PdfOcr);
        var slides = Check(T("Bilder in PowerPoint-Folien lesen", "Read images in PowerPoint slides"), more.SlideOcr);
        panel = Tab(T("Bedingungen", "Criteria"));
        var readCriteria = BuildCriteriaEditor(panel, more.Criteria ?? (criteriaTab ? disabledCriteria : null));
        if (criteriaTab) tabs.SelectedIndex = tabs.Items.Count - 1;
        apply.Click += async (_, _) => {
            apply.IsEnabled = false;
            try
            {
                if (!int.TryParse(archiveDepth.Text, out var level) || level is < 1 or > 100 ||
                    (depth.Text.Trim().Length != 0 && (!int.TryParse(depth.Text, out var max) || max <= 0)))
                    throw new FormatException(T("Prüfe Ordner- und Archivtiefe.", "Check the folder and archive depths."));
                var bounds = readBounds();
                if (bounds != null)
                {
                    var arguments = bounds.Arguments().Append("--validate-bounds").Append(SearchSpec.DateReference());
                    var check = await Engine.Run(arguments, _ => Task.CompletedTask, lifetime.Token);
                    if (check.Code != 0) throw new FormatException(check.Diagnostics);
                }
                string? criteria = readCriteria();
                if (criteria != null)
                {
                    var outcome = await Engine.Run(["--criteria-file=-", "--validate-criteria", SearchSpec.DateReference()], _ => Task.CompletedTask, lifetime.Token, criteria);
                    if (outcome.Code != 0) throw new FormatException(outcome.Diagnostics);
                }
                if (!dialog.IsVisible) return;
                if (local.IsChecked == true && !LocalFileActions) CancelPreviewRequest();
                more = new(scope.SelectedIndex, exact.IsChecked == true, literal.IsChecked == true, depth.Text.Trim(), level,
                    encodings[encoding.SelectedIndex], exclude.Text, terms.Text, image.IsChecked == true, pdf.IsChecked == true, slides.IsChecked == true, criteria,
                    local.IsChecked == true, bounds, metadata.SelectedIndex > 0 ? (string)metadata.SelectedItem : null, true);
                disabledCriteria = null;
                dialog.DialogResult = true;
            }
            catch (Exception ex) { if (dialog.IsVisible) MessageBox.Show(dialog, ex.Message, "Favenio"); }
            finally { apply.IsEnabled = true; }
        };
        if (dialog.ShowDialog() == true) { UpdateFilters(); InputChanged(); }
    }
}
