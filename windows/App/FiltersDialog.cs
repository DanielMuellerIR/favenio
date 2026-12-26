using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private void UpdateFilters() => Filters.Content = T("Weitere Filter", "More filters") + (more == new Filters() ? "…" : " •");

    private void EditFilters()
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
        var exclude = Input(T("Ausschlüsse, getrennt durch Semikolon", "Exclusions, separated by semicolons"), more.Exclude);
        var exact = Check(T("Ganzen Namen oder ganze Zeile vergleichen", "Match entire name or line"), more.Exact);
        var literal = Check(T("Platzhalter wörtlich lesen", "Match wildcards literally"), more.Literal);
        var terms = Input(T("Weitere Begriffe, einer pro Zeile (alle erforderlich)", "Additional terms, one per line (all required)"), more.Terms, 3);
        panel = Tab(T("Text und OCR", "Text and OCR"));
        string[] encodings = ["utf-8", "auto", "utf-16-le", "utf-16-be", "windows-1252", "iso-8859-1", "mac-roman"];
        var encoding = Choices(T("Kodierung für Dateiinhalte", "Encoding for file contents"), encodings, Array.IndexOf(encodings, more.Encoding));
        Label(T("Texterkennung im Modus „Dokumenttext“ verwendet das lokale Windows-Sprachmodell.",
            "In Document text mode, OCR uses the local Windows language model."));
        var image = Check(T("Bilder lesen", "Read images"), more.ImageOcr);
        var pdf = Check(T("Gescannte PDF-Seiten lesen", "Read scanned PDF pages"), more.PdfOcr);
        var slides = Check(T("Bilder in PowerPoint-Folien lesen", "Read images in PowerPoint slides"), more.SlideOcr);
        panel = Tab(T("Bedingungen", "Criteria"));
        string[] fields = ["name","extension","relativePath","content","metadata","size","width","height","modified","created"];
        var op = Choices(T("Verknüpfung", "Combine"), [T("Alle erfüllen", "Match all"), T("Mindestens eine erfüllen", "Match any")], 0);
        var field = Choices(T("Feld", "Field"), German ? ["Name","Endung","Relativer Pfad","Inhalt","Metadaten","Größe (Byte)","Breite","Höhe","Geändert","Erstellt"] :
            ["Name","Extension","Relative path","Contents","Metadata","Size (bytes)","Width","Height","Modified","Created"], 0);
        var relation = Choices(T("Vergleich", "Comparison"), [], 0);
        void ChangeField()
        {
            relation.ItemsSource = field.SelectedIndex < 5 ? (German ? new[] { "enthält","ist gleich","Glob","Regulärer Ausdruck" } :
                ["contains","equals","glob","regular expression"]) : (German ? new[] { "ist gleich","mindestens","höchstens" } : ["equals","at least","at most"]);
            relation.SelectedIndex = 0;
        }
        field.SelectionChanged += (_, _) => ChangeField(); ChangeField();
        var value = Input(T("Wert (Datum als ISO 8601 mit Zeitzone)", "Value (ISO 8601 with offset for dates)"), "");
        var negate = Check(T("Bedingung umkehren", "Negate condition"), false);
        var add = new Button { Content = T("Bedingung hinzufügen", "Add condition"), HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0,8,0,0) };
        panel.Children.Add(add);
        var json = Input(T("Kriterienbaum (JSON, zum Entfernen leeren)", "Criteria tree (JSON, clear to remove)"), more.Criteria ?? "", 6);
        if (more.Criteria != null)
        {
            try { op.SelectedIndex = JsonNode.Parse(more.Criteria)?["root"]?["op"]?.ToString() == "or" ? 1 : 0; }
            catch (Exception ex) when (ex is JsonException or InvalidOperationException) { }
        }
        add.Click += (_, _) => Attempt(() => {
            var tree = string.IsNullOrWhiteSpace(json.Text) ? new JsonObject { ["schemaVersion"] = 1,
                ["root"] = new JsonObject { ["id"] = "root", ["children"] = new JsonArray() } } : JsonNode.Parse(json.Text)!;
            var group = tree["root"] ?? throw new JsonException();
            var children = group["children"]?.AsArray() ?? throw new InvalidOperationException(T("Die Wurzel muss eine Gruppe sein.", "Root must be a group."));
            string[] operators = field.SelectedIndex < 5 ? ["contains","equals","glob","regex"] : ["equals","atLeast","atMost"];
            var rule = new JsonObject { ["id"] = Guid.NewGuid().ToString("N"), ["field"] = fields[field.SelectedIndex],
                ["operator"] = operators[relation.SelectedIndex], ["negate"] = negate.IsChecked == true };
            rule["value"] = value.Text;
            group["op"] = op.SelectedIndex == 1 ? "or" : "and"; children.Add(rule);
            json.Text = tree.ToJsonString(new JsonSerializerOptions { WriteIndented = true }); value.Clear();
        });
        apply.Click += async (_, _) => {
            apply.IsEnabled = false;
            try
            {
                if (!int.TryParse(archiveDepth.Text, out var level) || level is < 1 or > 100 ||
                    (depth.Text.Trim().Length != 0 && (!int.TryParse(depth.Text, out var max) || max <= 0)))
                    throw new FormatException(T("Prüfe Ordner- und Archivtiefe.", "Check the folder and archive depths."));
                string? criteria = string.IsNullOrWhiteSpace(json.Text) ? null : json.Text;
                if (criteria != null)
                {
                    var outcome = await Engine.Run(["--criteria-file=-", "--validate-criteria"], _ => Task.CompletedTask, lifetime.Token, criteria);
                    if (outcome.Code != 0) throw new FormatException(outcome.Diagnostics);
                }
                if (!dialog.IsVisible) return;
                more = new(scope.SelectedIndex, exact.IsChecked == true, literal.IsChecked == true, depth.Text.Trim(), level,
                    encodings[encoding.SelectedIndex], exclude.Text, terms.Text, image.IsChecked == true, pdf.IsChecked == true, slides.IsChecked == true, criteria);
                dialog.DialogResult = true;
            }
            catch (Exception ex) { if (dialog.IsVisible) MessageBox.Show(dialog, ex.Message, "Favenio"); }
            finally { apply.IsEnabled = true; }
        };
        if (dialog.ShowDialog() == true) { UpdateFilters(); InputChanged(); }
    }
}
