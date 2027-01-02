using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private void UpdateActiveFilters()
    {
        ActiveFilters.Children.Clear();
        int hidden = 0;
        Action? openHidden = null;
        void Add(string id, string label, Action edit, Action remove)
        {
            // Große Ausschlusslisten bleiben im Editor vollständig bearbeitbar.
            if (ActiveFilters.Children.Count >= 16)
            {
                hidden++;
                openHidden ??= edit;
                return;
            }
            var group = new StackPanel { Orientation = Orientation.Horizontal };
            var chip = new Border { Child = group, CornerRadius = new CornerRadius(5), Margin = new Thickness(0, 0, 5, 3) };
            chip.SetResourceReference(Border.BackgroundProperty, "SubtleFillColorTertiaryBrush");
            ActiveFilters.Children.Add(chip);
            var text = new TextBlock { Text = label, TextTrimming = TextTrimming.CharacterEllipsis, MaxWidth = 210 };
            var editor = new Button { Content = text, Padding = new Thickness(6, 1, 4, 1), Background = Brushes.Transparent };
            string editName = T($"Bearbeiten – {label}", $"Edit – {label}");
            AutomationProperties.SetAutomationId(editor, "EditFilter" + id);
            AutomationProperties.SetName(editor, editName);
            editor.ToolTip = editName;
            editor.Click += (_, _) => edit();
            var clear = new Button { Content = "×", Padding = new Thickness(4, 1, 5, 1), Background = Brushes.Transparent };
            string clearName = T($"Entfernen – {label}", $"Remove – {label}");
            AutomationProperties.SetAutomationId(clear, "RemoveFilter" + id);
            AutomationProperties.SetName(clear, clearName);
            clear.ToolTip = clearName;
            clear.Click += (_, _) => {
                remove();
                UpdateFilters();
                InputChanged();
                if (quick) QuickOptions.Focus(); else Filters.Focus();
            };
            group.Children.Add(editor);
            group.Children.Add(clear);
        }
        void Option(string key, string label, FilterPage page, Action remove) =>
            Add(key, label, () => EditFilters(page, key), remove);
        void Toggle(string key, CheckBox box, bool baseline, string? text = null)
        {
            if (box.IsChecked == baseline) return;
            Add(key, text ?? box.Content.ToString()!, () => {
                if (box.IsVisible) box.Focus();
                else if (QuickOptions.ContextMenu is { } menu) menu.IsOpen = true;
            }, () => box.IsChecked = baseline);
        }
        Toggle("Archives", Archives, !quick, Archives.IsChecked == true
            ? T("Archive einbeziehen", "Include archives") : T("Archive auslassen", "Skip archives"));
        Toggle("Hidden", HiddenFiles, false);
        Toggle("Case", Case, false);
        Toggle("Regex", Regex, false);
        if (more.Scope != 0)
            Option("Scope", more.Scope == 1 ? T("Nur Dateien", "Files only") : T("Nur Ordner", "Folders only"),
                FilterPage.Scope, () => more = more with { Scope = 0 });
        if (more.Exact)
            Option("Exact", T("Genauer Vergleich", "Exact match"), FilterPage.Scope, () => more = more with { Exact = false });
        if (more.SimilarName && Mode.SelectedIndex == 0 && !more.Exact && Regex.IsChecked != true)
            Option("SimilarName", T("Ähnliche Namen", "Similar names"), FilterPage.Scope, () => more = more with { SimilarName = false });
        if (more.Literal)
            Option("Literal", T("Wörtliche Platzhalter", "Literal wildcards"), FilterPage.Scope, () => more = more with { Literal = false });
        if (more.LocalOnly)
            Option("LocalOnly", T("Nur lokale Inhalte", "Local content only"), FilterPage.Scope, () => more = more with { LocalOnly = false });
        if (more.Depth.Length > 0)
            Option("Depth", T($"Ordnertiefe ≤ {more.Depth}", $"Folder depth ≤ {more.Depth}"), FilterPage.Scope,
                () => more = more with { Depth = "" });
        if (Archives.IsChecked == true && more.ArchiveDepth != 1)
            Option("ArchiveDepth", T($"Archivtiefe ≤ {more.ArchiveDepth}", $"Archive depth ≤ {more.ArchiveDepth}"), FilterPage.Scope,
                () => more = more with { ArchiveDepth = 1 });
        if (more.Encoding != "utf-8")
            Option("Encoding", T($"Kodierung {more.Encoding}", $"Encoding {more.Encoding}"), FilterPage.Text,
                () => more = more with { Encoding = "utf-8" });
        if (Mode.SelectedIndex == 2)
        {
            if (more.ImageOcr)
                Option("ImageOcr", T("Bild-OCR", "Image OCR"), FilterPage.Text, () => more = more with { ImageOcr = false });
            if (more.PdfOcr)
                Option("PdfOcr", T("PDF-OCR", "PDF OCR"), FilterPage.Text, () => more = more with { PdfOcr = false });
            if (more.SlideOcr)
                Option("SlideOcr", T("Folien-OCR", "Slide OCR"), FilterPage.Text, () => more = more with { SlideOcr = false });
        }
        if (Mode.SelectedIndex == 3 && more.MetadataField is { Length: > 0 } tag)
            Option("Metadata", T($"Feld {tag}", $"Field {tag}"), FilterPage.Text, () => more = more with { MetadataField = null });
        if (more.Criteria != null)
            Option("Criteria", T("Zusätzliche Kriterien", "Additional criteria"), FilterPage.Criteria,
                () => { more = more with { Criteria = null }; disabledCriteria = null; });
        if (more.Bounds is { } bounds)
        {
            void Limit(string key, string label, string value, Func<SearchBounds, SearchBounds> clear)
            {
                if (value.Length == 0) return;
                Option(key, $"{label} {value}", FilterPage.Bounds, () => {
                    var next = clear(bounds);
                    more = more with { Bounds = next.Arguments().Any() ? next : null };
                });
            }
            Limit("SizeFrom", T("Größe ≥", "Size ≥"), bounds.MinSize, b => b with { MinSize = "" });
            Limit("SizeTo", T("Größe ≤", "Size ≤"), bounds.MaxSize, b => b with { MaxSize = "" });
            Limit("WidthFrom", T("Breite ≥", "Width ≥"), bounds.MinWidth, b => b with { MinWidth = "" });
            Limit("WidthTo", T("Breite ≤", "Width ≤"), bounds.MaxWidth, b => b with { MaxWidth = "" });
            Limit("HeightFrom", T("Höhe ≥", "Height ≥"), bounds.MinHeight, b => b with { MinHeight = "" });
            Limit("HeightTo", T("Höhe ≤", "Height ≤"), bounds.MaxHeight, b => b with { MaxHeight = "" });
            Limit("ModifiedFrom", T("Geändert ab", "Modified from"), bounds.ModifiedFrom, b => b with { ModifiedFrom = "" });
            Limit("ModifiedTo", T("Geändert bis", "Modified to"), bounds.ModifiedTo, b => b with { ModifiedTo = "" });
            Limit("CreatedFrom", T("Erstellt ab", "Created from"), bounds.CreatedFrom, b => b with { CreatedFrom = "" });
            Limit("CreatedTo", T("Erstellt bis", "Created to"), bounds.CreatedTo, b => b with { CreatedTo = "" });
            string[] presets = ["", T("heute", "today"), T("letzte 7 Tage", "last 7 days"), T("dieser Monat", "this month")];
            Limit("ModifiedPreset", T("Geändert", "Modified"), presets[bounds.ModifiedPreset], b => b with { ModifiedPreset = 0 });
            Limit("CreatedPreset", T("Erstellt", "Created"), presets[bounds.CreatedPreset], b => b with { CreatedPreset = 0 });
        }
        void Lines(string key, string prefix, string[] list, Action<string> assign)
        {
            for (int i = 0; i < list.Length; i++)
            {
                int index = i;
                if (ActiveFilters.Children.Count >= 16)
                {
                    hidden += list.Length - i;
                    openHidden ??= () => EditFilters(FilterPage.Scope, key, index);
                    break;
                }
                Add(key + i, prefix + list[i], () => EditFilters(FilterPage.Scope, key, index),
                    () => assign(string.Join(Environment.NewLine, list.Where((_, j) => index != j))));
            }
        }
        Lines("Exclusion", T("Ausschluss ", "Exclude "), more.Exclusions(),
            value => more = more with { Exclude = value, LinesOfExclusions = true });
        Lines("Term", T("Zusatzbegriff ", "Additional term "), more.AdditionalTerms(),
            value => more = more with { Terms = value });
        if (openHidden != null)
        {
            var overflow = new Button { Content = T($"Weitere aktive Filter ({hidden})…", $"More active filters ({hidden})…") };
            overflow.Click += (_, _) => openHidden();
            ActiveFilters.Children.Add(overflow);
        }
        ActiveFiltersScroll.Visibility = ActiveFilters.Children.Count == 0 ? Visibility.Collapsed : Visibility.Visible;
    }
}
