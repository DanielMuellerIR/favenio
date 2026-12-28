using System.Text.Json;
using System.Text.Json.Nodes;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Media;
using static Favenio.Runtime;

namespace Favenio;

public partial class MainWindow
{
    private static Func<string?> BuildCriteriaEditor(StackPanel panel, string? initial, bool resultsOnly = false) =>
        new CriteriaEditor(panel, initial, resultsOnly).GetQuery;

    private sealed class CriteriaEditor
    {
        // Der Kern validiert den Suchvertrag. Diese Grenzen schützen den Aufbau der Oberfläche.
        private const int MaxDepth = 16;
        private const int MaxNodes = 256;
        private const int MaxJsonLength = 64 * 1024;
        private static readonly JsonDocumentOptions StrictJson = new() { AllowDuplicateProperties = false };
        private static readonly JsonSerializerOptions FormattedJson = new() { WriteIndented = true };
        private readonly StackPanel tree = new();
        private readonly TextBox json = new() {
            FontFamily = Program.CodeFont, FontSize = 12,
            AcceptsReturn = true, MinLines = 6, MaxLines = 16, MaxLength = MaxJsonLength,
            TextWrapping = TextWrapping.Wrap, VerticalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        private readonly TextBlock issue = new() { TextWrapping = TextWrapping.Wrap, Margin = new Thickness(0, 0, 0, 6) };
        private readonly Button switchMode = new() { HorizontalAlignment = HorizontalAlignment.Left, Margin = new Thickness(0, 8, 0, 0) };
        private readonly Choice[] fields;
        private JsonObject document = EmptyDocument();
        private string? original;
        private bool changed, expert;

        private sealed record Choice(string Key, string Label);

        internal CriteriaEditor(StackPanel panel, string? initial, bool resultsOnly)
        {
            Choice[] available = [
                new("name", T("Name", "Name")), new("extension", T("Endung", "Extension")),
                new("relativePath", T("Relativer Pfad", "Relative path")), new("content", T("Inhalt", "Contents")),
                new("metadata", T("Metadaten", "Metadata")), new("size", T("Größe", "Size")),
                new("width", T("Breite (px)", "Width (px)")), new("height", T("Höhe (px)", "Height (px)")),
                new("modified", T("Geändert", "Modified")), new("created", T("Erstellt", "Created"))
            ];
            fields = resultsOnly ? available.Where(field => field.Key is not ("content" or "metadata")).ToArray() : available;
            issue.SetResourceReference(TextBlock.ForegroundProperty, "SystemFillColorCriticalBrush");
            AutomationProperties.SetName(json, T("Kriterienbaum als JSON", "Criteria tree as JSON"));
            panel.Children.Add(issue);
            panel.Children.Add(tree);
            panel.Children.Add(json);
            panel.Children.Add(switchMode);
            switchMode.Click += (_, _) => SwitchMode();
            if (TryLoad(initial)) Rebuild();
            else { expert = true; json.Text = initial!; }
            SetModeVisibility();
        }

        internal string? GetQuery() => expert ? NonEmpty(json.Text) : GraphicQuery();

        private static string? NonEmpty(string? text) => string.IsNullOrWhiteSpace(text) ? null : text;
        private static string? StringValue(JsonNode? value) =>
            value is JsonValue scalar && scalar.TryGetValue<string>(out string? text) ? text : null;
        private static bool Flag(JsonNode? value) => value is JsonValue scalar && scalar.TryGetValue<bool>(out bool flag) && flag;
        private static bool DateField(string field) => field is "modified" or "created";
        private static bool FactField(string field) => DateField(field) || field is "size" or "width" or "height";
        private static JsonObject NewGroup() => new() { ["id"] = Guid.NewGuid().ToString("N"), ["op"] = "and", ["children"] = new JsonArray() };
        private static JsonObject NewRule() => new() {
            ["id"] = Guid.NewGuid().ToString("N"), ["field"] = "name", ["operator"] = "contains", ["value"] = ""
        };
        private static JsonObject EmptyDocument() => new() { ["schemaVersion"] = 1, ["root"] = NewGroup() };
        private JsonObject Root => document["root"]!.AsObject();

        private static bool HasGraphShape(JsonNode? node, int depth, ref int remaining)
        {
            if (depth > MaxDepth || --remaining < 0 || node is not JsonObject objectNode || StringValue(objectNode["id"]) is null)
                return false;
            if (objectNode.ContainsKey("op") || objectNode.ContainsKey("children"))
            {
                if (StringValue(objectNode["op"]) is not ("and" or "or") || objectNode["children"] is not JsonArray children)
                    return false;
                foreach (var child in children)
                    if (!HasGraphShape(child, depth + 1, ref remaining)) return false;
                return true;
            }
            return StringValue(objectNode["field"]) != null && StringValue(objectNode["operator"]) != null && objectNode["value"] != null;
        }

        private bool TryLoad(string? text)
        {
            string? source = NonEmpty(text);
            if (source == null) document = EmptyDocument();
            else
            {
                try
                {
                    int remaining = MaxNodes;
                    if (source.Length > MaxJsonLength || JsonNode.Parse(source, documentOptions: StrictJson) is not JsonObject saved ||
                        saved["schemaVersion"] is not JsonValue version || !version.TryGetValue<int>(out int schema) || schema is not (1 or 2 or 3) ||
                        !HasGraphShape(saved["root"], 1, ref remaining))
                        return false;
                    document = saved;
                }
                catch (JsonException) { return false; }
            }
            original = source;
            changed = false;
            return true;
        }

        private string? GraphicQuery(bool formatted = false)
        {
            if (!changed) return original;
            if (Root["children"] is JsonArray { Count: 0 }) return null;
            return document.ToJsonString(formatted ? FormattedJson : null);
        }

        private void SwitchMode()
        {
            if (!expert) json.Text = GraphicQuery(formatted: true) ?? "";
            else
            {
                if (!TryLoad(json.Text))
                {
                    issue.Text = T("Diese JSON-Struktur lässt sich grafisch nicht bearbeiten.", "This JSON structure cannot be edited graphically.");
                    issue.Visibility = Visibility.Visible;
                    json.Focus();
                    return;
                }
                Rebuild();
            }
            expert = !expert;
            SetModeVisibility();
            if (expert) json.Focus();
        }

        private void SetModeVisibility()
        {
            issue.Visibility = Visibility.Collapsed;
            json.Visibility = expert ? Visibility.Visible : Visibility.Collapsed;
            tree.Visibility = expert ? Visibility.Collapsed : Visibility.Visible;
            switchMode.Content = expert ? T("Grafisch bearbeiten", "Edit visually") : T("Als JSON bearbeiten", "Edit as JSON");
        }

        private static Button AddButton(Panel panel, string title, Action run, string? description = null)
        {
            var button = new Button { Content = title, Padding = new Thickness(7, 2, 7, 2), Margin = new Thickness(0, 0, 6, 4) };
            if (description != null)
            {
                button.ToolTip = description;
                AutomationProperties.SetName(button, description);
            }
            button.Click += (_, _) => run();
            panel.Children.Add(button);
            return button;
        }

        private static ComboBox Menu(Panel panel, string title, double width, Choice[] choices, string selected)
        {
            var menu = new ComboBox { Width = width, Margin = new Thickness(0, 0, 6, 4),
                DisplayMemberPath = nameof(Choice.Label), SelectedValuePath = nameof(Choice.Key),
                ItemsSource = WithExistingChoice(choices, selected), SelectedValue = selected };
            AutomationProperties.SetName(menu, title);
            panel.Children.Add(menu);
            return menu;
        }

        private static Choice[] WithExistingChoice(Choice[] choices, string key) =>
            choices.Any(choice => choice.Key == key) ? choices : [.. choices, new Choice(key, key)];

        private void Rebuild()
        {
            tree.Children.Clear();
            if (Root["children"] is not JsonArray)
            {
                var tools = new WrapPanel();
                tree.Children.Add(tools);
                AddButton(tools, T("+ Bedingung", "+ Condition"), () => ExtendSingleRule(NewRule()));
                AddButton(tools, T("+ Gruppe", "+ Group"), () => ExtendSingleRule(GroupWithRule()));
            }
            AddNode(tree, Root, 1, RemoveRoot);
        }

        private void RemoveRoot()
        {
            document = EmptyDocument();
            changed = true;
            Rebuild();
        }

        private static JsonObject GroupWithRule()
        {
            var group = NewGroup();
            group["children"]!.AsArray().Add(NewRule());
            return group;
        }

        private void ExtendSingleRule(JsonObject next)
        {
            var group = NewGroup();
            var children = group["children"]!.AsArray();
            var current = Root;
            document["root"] = group;
            children.Add(current);
            children.Add(next);
            changed = true;
            Rebuild();
        }

        private void AddNode(Panel parent, JsonObject node, int depth, Action remove)
        {
            var row = new StackPanel();
            parent.Children.Add(row);
            if (node["children"] is JsonArray children)
                AddGroup(row, node, children, depth, remove);
            else
                AddRule(row, node, remove);
        }

        private void AddGroup(Panel row, JsonObject node, JsonArray children, int depth, Action remove)
        {
            var actions = new WrapPanel();
            row.Children.Add(actions);
            var combination = Menu(actions, T("Verknüpfung", "Combine"), 170,
                [new("and", T("Alle erfüllen (UND)", "Match all (AND)")), new("or", T("Eine genügt (ODER)", "Match any (OR)"))],
                StringValue(node["op"])!);
            combination.SelectionChanged += (_, _) => {
                node["op"] = (string)combination.SelectedValue;
                changed = true;
            };
            var branch = new StackPanel { Margin = new Thickness(9, 0, 0, 0) };
            var border = new Border { Child = branch, Margin = new Thickness(5, 0, 0, 5), BorderThickness = new Thickness(1, 0, 0, 0) };
            border.SetResourceReference(Border.BorderBrushProperty, "DividerStrokeColorDefaultBrush");
            row.Children.Add(border);
            Button? clearTree = null;

            void AddChild(JsonObject child)
            {
                var host = new StackPanel();
                branch.Children.Add(host);
                AddNode(host, child, depth + 1, () => {
                    children.Remove(child);
                    branch.Children.Remove(host);
                    if (clearTree != null) clearTree.IsEnabled = children.Count > 0;
                    changed = true;
                });
            }
            void Append(JsonObject child)
            {
                children.Add(child);
                AddChild(child);
                if (clearTree != null) clearTree.IsEnabled = true;
                changed = true;
            }
            if (depth < MaxDepth)
                AddButton(actions, T("+ Bedingung", "+ Condition"), () => Append(NewRule()));
            if (depth < MaxDepth - 1)
                AddButton(actions, T("+ Gruppe", "+ Group"), () => Append(GroupWithRule()));
            if (depth > 1)
                AddButton(actions, "×", remove, T("Gruppe entfernen", "Remove group"));
            else
            {
                clearTree = AddButton(actions, T("Alle entfernen", "Remove all"), remove);
                clearTree.IsEnabled = children.Count > 0;
            }
            foreach (var child in children.OfType<JsonObject>()) AddChild(child);
        }

        private void AddRule(Panel row, JsonObject node, Action remove)
        {
            var line = new WrapPanel { Margin = new Thickness(0, 1, 0, 1) };
            row.Children.Add(line);
            string selectedField = StringValue(node["field"])!;
            string selectedOperator = StringValue(node["operator"])!;
            var field = Menu(line, T("Feld", "Field"), 132, fields, selectedField);
            var relation = Menu(line, T("Vergleich", "Comparison"), 136, Operators(selectedField), selectedOperator);
            var value = new TextBox { MinWidth = 128, Width = 160, MaxLength = 4096, Margin = new Thickness(0, 0, 6, 4),
                Text = StringValue(node["value"]) ?? node["value"]!.ToJsonString() };
            AutomationProperties.SetName(value, T("Vergleichswert", "Comparison value"));
            line.Children.Add(value);
            var metadataField = new TextBox { Width = 124, MaxLength = 128, Margin = new Thickness(0, 0, 6, 4),
                Text = StringValue(node["metadataField"]) ?? "", ToolTip = T("Metadatenfeld; leer für alle Textfelder", "Metadata field; leave empty for all text fields") };
            AutomationProperties.SetName(metadataField, T("Metadatenfeld", "Metadata field"));
            line.Children.Add(metadataField);
            var sensitive = AddFlag(line, node, "caseSensitive", T("Groß/klein", "Match case"));
            AddFlag(line, node, "negate", T("Negieren", "Negate"));
            AddButton(line, "×", remove, T("Bedingung entfernen", "Remove condition"));

            void RefreshFieldPresentation(string key)
            {
                metadataField.Visibility = key == "metadata" ? Visibility.Visible : Visibility.Collapsed;
                sensitive.Visibility = FactField(key) ? Visibility.Collapsed : Visibility.Visible;
                value.ToolTip = key switch {
                    "size" => T("Bytes, B, KiB, MiB, GiB oder TiB", "Bytes, B, KiB, MiB, GiB or TiB"),
                    "width" or "height" => T("Ganze Pixelzahl", "Whole number of pixels"),
                    "modified" or "created" => T("ISO 8601 mit Zeitzone oder JSON-Kalenderbereich", "ISO 8601 with offset or a JSON calendar range"),
                    _ => null
                };
            }
            RefreshFieldPresentation(selectedField);
            bool settingRelation = false;
            field.SelectionChanged += (_, _) => {
                if (field.SelectedValue is not string key) return;
                node["field"] = key;
                if (key != "metadata" && node.Remove("metadataField")) metadataField.Clear();
                if (FactField(key) && node.Remove("caseSensitive")) sensitive.IsChecked = false;
                if (!DateField(key) && node["value"] is JsonObject) value.Clear();
                var operators = Operators(key);
                string op = StringValue(node["operator"]) ?? "";
                if (!operators.Any(choice => choice.Key == op)) op = operators[0].Key;
                settingRelation = true;
                relation.ItemsSource = operators;
                relation.SelectedValue = op;
                settingRelation = false;
                node["operator"] = op;
                RefreshFieldPresentation(key);
                changed = true;
            };
            relation.SelectionChanged += (_, _) => {
                if (settingRelation || relation.SelectedValue is not string key) return;
                node["operator"] = key;
                changed = true;
            };
            value.TextChanged += (_, _) => SetValue(node, value.Text);
            metadataField.TextChanged += (_, _) => {
                if (metadataField.Text.Length == 0) node.Remove("metadataField");
                else node["metadataField"] = metadataField.Text;
                changed = true;
            };
        }

        private CheckBox AddFlag(Panel line, JsonObject node, string key, string label)
        {
            var option = new CheckBox { Content = label, IsChecked = Flag(node[key]), Margin = new Thickness(0, 0, 6, 4),
                VerticalAlignment = VerticalAlignment.Center };
            option.Click += (_, _) => {
                if (option.IsChecked == true) node[key] = true;
                else node.Remove(key);
                changed = true;
            };
            line.Children.Add(option);
            return option;
        }

        private void SetValue(JsonObject node, string text)
        {
            changed = true;
            if (DateField(StringValue(node["field"])!) && text.TrimStart().StartsWith('{'))
            {
                try
                {
                    if (JsonNode.Parse(text, documentOptions: StrictJson) is JsonObject range)
                    {
                        node["value"] = range;
                        if (document["schemaVersion"]!.GetValue<int>() == 1) document["schemaVersion"] = 2;
                        return;
                    }
                }
                catch (JsonException) { }
            }
            node["value"] = text;
        }

        private static Choice[] Operators(string field) => FactField(field)
            ? [new("equals", T("ist gleich", "equals")), new("atLeast", T("mindestens", "at least")), new("atMost", T("höchstens", "at most"))]
            : [new("contains", T("enthält", "contains")), new("equals", T("ist gleich", "equals")),
               new("glob", T("Glob", "Glob")), new("regex", T("Regulärer Ausdruck", "Regular expression"))];
    }
}
