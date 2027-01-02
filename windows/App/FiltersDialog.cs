using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private enum FilterPage { Scope, Bounds, Text, Criteria }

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
        Filters.Content = T("Weitere Filter…", "More filters…");
        UpdateActiveFilters();
    }

    private void EditFilters() => EditFilters(FilterPage.Scope);

    private void EditFilters(FilterPage page, string? focus = null, int line = -1)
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
        var fields = new Dictionary<string, Control>(StringComparer.Ordinal);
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
        CheckBox Check(string text, bool initial, string key = "")
        {
            var box = new CheckBox { Content = text, IsChecked = initial, Margin = new Thickness(0,8,0,0) };
            if (key.Length > 0) fields[key] = box;
            panel.Children.Add(box); return box;
        }
        TextBox Input(string title, string initial, string key, int lines = 1)
        {
            Label(title);
            var input = new TextBox { Text = initial, MinLines = lines, MaxLines = Math.Max(lines, 6), AcceptsReturn = lines > 1,
                VerticalScrollBarVisibility = lines > 1 ? ScrollBarVisibility.Auto : ScrollBarVisibility.Hidden,
                TextWrapping = TextWrapping.Wrap, MaxLength = lines == 1 ? 4096 : 262144 };
            fields[key] = input;
            AutomationProperties.SetName(input, title); panel.Children.Add(input); return input;
        }
        ComboBox Choices(string title, string[] options, int index, string key)
        {
            Label(title);
            var box = new ComboBox { ItemsSource = options, SelectedIndex = Math.Max(0,index) };
            fields[key] = box;
            AutomationProperties.SetName(box, title); panel.Children.Add(box); return box;
        }
        var scope = Choices(T("Objekte", "Items"), [T("Dateien und Ordner", "Files and folders"), T("Nur Dateien", "Files only"), T("Nur Ordner", "Folders only")], more.Scope, "Scope");
        var depth = Input(T("Ordnertiefe (leer für unbegrenzt)", "Folder depth (leave empty for unlimited)"), more.Depth, "Depth");
        var archiveDepth = Input(T("Archivtiefe (1–100)", "Archive depth (1–100)"), more.ArchiveDepth.ToString(), "ArchiveDepth");
        var exclude = Input(T("Ausschlüsse, ein Muster pro Zeile", "Exclusions, one pattern per line"),
            string.Join(Environment.NewLine, more.Exclusions()), "Exclusion", 3);
        var local = Check(T("Nur lokal vorhandene Inhalte lesen", "Read only locally available content"), more.LocalOnly, "LocalOnly");
        local.ToolTip = T("Nicht verfügbare Cloud-Dateien und unbekannte Umleitungen auslassen.",
            "Skip unavailable cloud files and unknown redirects.");
        var exact = Check(T("Ganzen Namen oder ganze Zeile vergleichen", "Match entire name or line"), more.Exact, "Exact");
        CheckBox? similar = null;
        if (Mode.SelectedIndex == 0 && Regex.IsChecked != true)
        {
            var control = Check(T("Ähnliche Namen", "Similar names"), more.SimilarName, "SimilarName");
            similar = control;
            control.IsEnabled = exact.IsChecked != true;
            exact.Click += (_, _) => control.IsEnabled = exact.IsChecked != true;
        }
        var literal = Check(T("Platzhalter wörtlich lesen", "Match wildcards literally"), more.Literal, "Literal");
        var terms = Input(T("Weitere Begriffe, einer pro Zeile (alle erforderlich)", "Additional terms, one per line (all required)"), string.Join(Environment.NewLine, more.AdditionalTerms()), "Term", 3);
        var readBounds = BoundsEditor(Tab(T("Größe und Datum", "Size and dates")), fields);
        panel = Tab(Mode.SelectedIndex switch {
            2 => T("Text und OCR", "Text and OCR"),
            3 => T("Text und Metadaten", "Text and metadata"),
            _ => T("Textkodierung", "Text encoding")
        });
        ComboBox? metadata = null;
        if (Mode.SelectedIndex == 3)
        {
            var picker = Choices(T("Feld bei der Metadatensuche", "Field for metadata searches"), [], 0, "Metadata");
            metadata = picker;
            picker.SelectedIndex = SelectMetadataField(picker, [], more.MetadataField);
            picker.IsEnabled = false;
            dialog.Loaded += async (_, _) => {
                try
                {
                    var names = await MetadataFields();
                    if (!dialog.IsVisible) return;
                    picker.SelectedIndex = SelectMetadataField(picker, names, more.MetadataField);
                    picker.IsEnabled = true;
                    if (focus == "Metadata") picker.Focus();
                }
                catch (Exception ex)
                {
                    if (dialog.IsVisible && !lifetime.IsCancellationRequested)
                        picker.ToolTip = ex.Message;
                }
            };
        }
        string[] encodings = ["utf-8", "auto", "utf-16-le", "utf-16-be", "windows-1252", "iso-8859-1", "mac-roman"];
        var encoding = Choices(T("Kodierung für Dateiinhalte", "Encoding for file contents"), encodings,
            Array.IndexOf(encodings, more.Encoding), "Encoding");
        CheckBox? image = null, pdf = null, slides = null;
        if (Mode.SelectedIndex == 2)
        {
            Label(T("Texterkennung verwendet das lokale Windows-Sprachmodell.",
                "OCR uses the local Windows language model."));
            image = Check(T("Bilder lesen", "Read images"), more.ImageOcr, "ImageOcr");
            pdf = Check(T("Gescannte PDF-Seiten lesen", "Read scanned PDF pages"), more.PdfOcr, "PdfOcr");
            slides = Check(T("Bilder in PowerPoint-Folien lesen", "Read images in PowerPoint slides"), more.SlideOcr, "SlideOcr");
        }
        panel = Tab(T("Bedingungen", "Criteria"));
        var readCriteria = BuildCriteriaEditor(panel, more.Criteria ?? (page == FilterPage.Criteria ? disabledCriteria : null));
        tabs.SelectedIndex = (int)page;
        if (focus != null && fields.TryGetValue(focus, out var field))
            dialog.ContentRendered += (_, _) => {
                field.BringIntoView();
                field.Focus();
                if (field is TextBox box && line >= 0)
                {
                    string[] lines = box.Text.ReplaceLineEndings("\n").Split('\n');
                    if (line < lines.Length)
                    {
                        int start = lines.Take(line).Sum(value => value.Length + Environment.NewLine.Length);
                        box.Select(start, lines[line].Length);
                    }
                }
            };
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
                    encodings[encoding.SelectedIndex], exclude.Text, terms.Text, image?.IsChecked ?? more.ImageOcr,
                    pdf?.IsChecked ?? more.PdfOcr, slides?.IsChecked ?? more.SlideOcr, criteria,
                    local.IsChecked == true, bounds, metadata == null ? more.MetadataField :
                        metadata.SelectedIndex > 0 ? (string)metadata.SelectedItem : null, true, similar?.IsChecked ?? more.SimilarName);
                disabledCriteria = null;
                dialog.DialogResult = true;
            }
            catch (Exception ex) { if (dialog.IsVisible) MessageBox.Show(dialog, ex.Message, "Favenio"); }
            finally { apply.IsEnabled = true; }
        };
        if (dialog.ShowDialog() == true) { UpdateFilters(); InputChanged(); }
    }
}
