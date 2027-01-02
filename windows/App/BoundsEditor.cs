using System.Globalization;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private Func<SearchBounds?> BoundsEditor(StackPanel panel, Dictionary<string, Control> fields)
    {
        var old = more.Bounds;
        panel.Children.Add(new TextBlock { Text = T("Leere Felder lassen die jeweilige Grenze offen.",
            "Leave a field empty to omit that limit."), Margin = new Thickness(0, 6, 0, 8) });
        (TextBox Low, TextBox High) Pair(string key, string title, string? low, string? high, bool calendar = false)
        {
            var grid = new Grid { Margin = new Thickness(0, 3, 0, 3) };
            grid.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(104) });
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            grid.ColumnDefinitions.Add(new ColumnDefinition());
            grid.Children.Add(new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center });
            panel.Children.Add(grid);
            TextBox Field(int column, string? value)
            {
                string name = title + (column == 1 ? T(" von", " from") : T(" bis", " to"));
                var box = new TextBox { Text = value ?? "", MaxLength = 128, ToolTip = name };
                fields[key + (column == 1 ? "From" : "To")] = box;
                AutomationProperties.SetName(box, name);
                var cell = new DockPanel { Margin = new Thickness(5, 0, 0, 0) };
                if (calendar)
                {
                    var date = new DatePicker { Width = 35, ToolTip = name };
                    AutomationProperties.SetName(date, T("Kalender ", "Calendar ") + name);
                    DockPanel.SetDock(date, Dock.Right);
                    cell.Children.Add(date);
                    date.SelectedDateChanged += (_, _) => {
                        if (date.SelectedDate is not DateTime day) return;
                        var time = column == 1 ? day.Date : day.Date.AddHours(23).AddMinutes(59).AddSeconds(59);
                        if (TimeZoneInfo.Local.IsInvalidTime(time) || TimeZoneInfo.Local.IsAmbiguousTime(time))
                        {
                            MessageBox.Show(this, T("Bitte die Uhrzeit mit Offset eingeben.", "Enter the time with an offset."));
                            return;
                        }
                        box.Text = new DateTimeOffset(time).ToString("yyyy-MM-dd'T'HH:mm:sszzz", CultureInfo.InvariantCulture);
                    };
                }
                cell.Children.Add(box);
                Grid.SetColumn(cell, column);
                grid.Children.Add(cell);
                return box;
            }
            return (Field(1, low), Field(2, high));
        }
        var headings = new Grid { Margin = new Thickness(109, 0, 0, 4) };
        headings.ColumnDefinitions.Add(new ColumnDefinition());
        headings.ColumnDefinitions.Add(new ColumnDefinition());
        headings.Children.Add(new TextBlock { Text = T("Von", "From") });
        var to = new TextBlock { Text = T("Bis", "To") };
        Grid.SetColumn(to, 1); headings.Children.Add(to); panel.Children.Add(headings);
        var size = Pair("Size", T("Größe", "Size"), old?.MinSize, old?.MaxSize);
        var width = Pair("Width", T("Breite (px)", "Width (px)"), old?.MinWidth, old?.MaxWidth);
        var height = Pair("Height", T("Höhe (px)", "Height (px)"), old?.MinHeight, old?.MaxHeight);
        panel.Children.Add(new TextBlock { Text = T("Größe in Byte, KiB, MiB, GiB oder TiB. Kalender verwenden die lokale Zeit. Uhrzeiten mit Offset eingeben, z. B. 2026-09-05T12:00+02:00.",
            "Size in bytes, KiB, MiB, GiB or TiB. Calendars use local time. Enter times with an offset, e.g. 2026-09-05T12:00+02:00."),
            TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 9, 0, 8) });
        ComboBox Preset(string key, string title, int current, TextBox a, TextBox b)
        {
            var box = new ComboBox { ItemsSource = new[] { T("Feste Grenzen", "Fixed bounds"), T("Heute", "Today"),
                T("Letzte sieben Kalendertage", "Last seven calendar days"), T("Dieser Monat", "This month") },
                Margin = new Thickness(109, 0, 0, 10), SelectedIndex = current };
            fields[key] = box;
            AutomationProperties.SetName(box, title);
            void Update() => ((DockPanel)a.Parent).IsEnabled = ((DockPanel)b.Parent).IsEnabled = box.SelectedIndex == 0;
            box.SelectionChanged += (_, _) => Update();
            Update(); panel.Children.Add(box); return box;
        }
        var modified = Pair("Modified", T("Geändert", "Modified"), old?.ModifiedFrom, old?.ModifiedTo, true);
        var mod = Preset("ModifiedPreset", T("Änderungszeitraum", "Modification period"), old?.ModifiedPreset ?? 0, modified.Low, modified.High);
        var created = Pair("Created", T("Erstellt", "Created"), old?.CreatedFrom, old?.CreatedTo, true);
        var creation = Preset("CreatedPreset", T("Erstellungszeitraum", "Creation period"), old?.CreatedPreset ?? 0, created.Low, created.High);
        var zone = new TextBox { Text = old?.Zone ?? SearchBounds.LocalZone, MaxLength = 128 };
        var zoneTitle = T("Zeitzone für relative Zeiträume (IANA)", "Time zone for relative dates (IANA)");
        panel.Children.Add(new TextBlock { Text = zoneTitle }); AutomationProperties.SetName(zone, zoneTitle);
        panel.Children.Add(zone);
        return () => {
            string Pixel(TextBox box)
            {
                string input = box.Text.Trim();
                if (input.EndsWith("px", StringComparison.OrdinalIgnoreCase)) input = input[..^2].TrimEnd();
                if (input.Length == 0) return input;
                string separator = CultureInfo.CurrentCulture.NumberFormat.NumberGroupSeparator;
                var groups = input.Split(separator);
                if (groups.Length > 1 && (groups[0].Length is < 1 or > 3 || groups.Skip(1).Any(g => g.Length != 3)) ||
                    !int.TryParse(string.Concat(groups), NumberStyles.None, CultureInfo.InvariantCulture, out var value) || value <= 0)
                {
                    box.Focus(); box.SelectAll();
                    throw new FormatException(T("Bildmaße müssen positive ganze Pixelzahlen sein.",
                        "Image dimensions must be positive whole pixel values."));
                }
                return value.ToString(CultureInfo.InvariantCulture);
            }
            var bounds = new SearchBounds(size.Low.Text.Trim(), size.High.Text.Trim(), Pixel(width.Low), Pixel(width.High),
                Pixel(height.Low), Pixel(height.High), mod.SelectedIndex == 0 ? modified.Low.Text.Trim() : "",
                mod.SelectedIndex == 0 ? modified.High.Text.Trim() : "", creation.SelectedIndex == 0 ? created.Low.Text.Trim() : "",
                creation.SelectedIndex == 0 ? created.High.Text.Trim() : "", mod.SelectedIndex, creation.SelectedIndex, zone.Text.Trim());
            if (int.TryParse(bounds.MinWidth, out int minW) && int.TryParse(bounds.MaxWidth, out int maxW) && minW > maxW ||
                int.TryParse(bounds.MinHeight, out int minH) && int.TryParse(bounds.MaxHeight, out int maxH) && minH > maxH)
                throw new FormatException(T("Die Untergrenze übersteigt die Obergrenze.", "The minimum exceeds the maximum."));
            return bounds.Arguments().Any() ? bounds : null;
        };
    }
}
