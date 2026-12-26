use crate::dates;
use crate::i18n::tr;
use serde_json::{json, Map, Value};
use std::collections::{BTreeMap, HashSet};

pub const FIELDS: [&str; 12] = [
    "name",
    "extension",
    "relativePath",
    "content",
    "metadata",
    "finderTags",
    "finderComment",
    "size",
    "modified",
    "created",
    "width",
    "height",
];
const NUMERIC_FIELDS: [&str; 5] = ["size", "modified", "created", "width", "height"];
fn labels() -> [(&'static str, &'static str); 26] {
    [
        ("name", tr("Name", "Name")),
        ("extension", tr("Endung", "Extension")),
        ("relativePath", tr("Relativer Pfad", "Relative path")),
        ("contains", tr("enthält", "contains")),
        ("equals", tr("ist genau", "is exactly")),
        ("glob", tr("passt zu Glob", "matches glob")),
        ("regex", tr("passt zu Regex", "matches regex")),
        ("not-contains", tr("enthält nicht", "does not contain")),
        ("not-equals", tr("ist nicht", "is not")),
        ("not-glob", tr("passt nicht zu Glob", "does not match glob")),
        (
            "not-regex",
            tr("passt nicht zu Regex", "does not match regex"),
        ),
        ("content", tr("Inhalt", "Content")),
        ("metadata", tr("Metadaten", "Metadata")),
        ("finderTags", tr("Finder-Tag", "Finder tag")),
        ("finderComment", tr("Finder-Kommentar", "Finder comment")),
        ("size", tr("Dateigröße", "File size")),
        ("modified", tr("Geändert", "Modified")),
        ("created", tr("Erstellt", "Created")),
        ("width", tr("Bildbreite", "Image width")),
        ("height", tr("Bildhöhe", "Image height")),
        ("atLeast", tr("ist mindestens", "is at least")),
        ("atMost", tr("ist höchstens", "is at most")),
        ("not-atLeast", tr("ist kleiner als", "is less than")),
        ("not-atMost", tr("ist größer als", "is greater than")),
        ("and", tr("Alle Bedingungen (UND)", "All conditions (AND)")),
        (
            "or",
            tr("Mindestens eine Bedingung (ODER)", "Any condition (OR)"),
        ),
    ]
}

fn operators(field: &str) -> &'static [&'static str] {
    if NUMERIC_FIELDS.contains(&field) {
        &["atLeast", "atMost", "equals"]
    } else {
        &["contains", "equals", "glob", "regex"]
    }
}

fn operator_title<'a>(
    operator: &'a str,
    field: &str,
    labels: &BTreeMap<&str, &'static str>,
) -> &'a str {
    if ["modified", "created"].contains(&field) {
        match operator {
            "atLeast" => return tr("am oder nach", "on or after"),
            "atMost" => return tr("am oder vor", "on or before"),
            _ => {}
        }
    }
    labels.get(operator).copied().unwrap_or(operator)
}

pub(crate) fn insert_catalog(object: &mut Map<String, Value>) {
    let labels: BTreeMap<_, _> = labels().into_iter().collect();
    let operators_by_field: BTreeMap<_, _> = FIELDS
        .into_iter()
        .map(|field| (field, operators(field)))
        .collect();
    let titles: BTreeMap<_, BTreeMap<_, _>> = FIELDS
        .into_iter()
        .map(|field| {
            (
                field,
                operators(field)
                    .iter()
                    .map(|&op| (op, operator_title(op, field, &labels)))
                    .collect(),
            )
        })
        .collect();
    object.insert("fields".into(), json!(FIELDS));
    object.insert("labels".into(), json!(labels));
    object.insert("operators".into(), json!(operators_by_field));
    object.insert("operatorTitles".into(), json!(titles));
    object.insert("regexTemplates".into(), regex_templates());
}

struct Tree<'a> {
    ids: HashSet<&'a str>,
    conditions: usize,
    finder: bool,
    questions: BTreeMap<String, Value>,
    metadata_fields: Option<&'a [String]>,
}

impl<'a> Tree<'a> {
    fn new(metadata_fields: Option<&'a [String]>) -> Self {
        Self {
            ids: HashSet::new(),
            conditions: 0,
            finder: false,
            questions: BTreeMap::new(),
            metadata_fields,
        }
    }

    fn parse(&mut self, value: &'a Value, depth: usize) -> Option<Value> {
        if depth > 16 || self.ids.len() >= 256 {
            return None;
        }
        let object = value.as_object()?;
        let id = object.get("id")?.as_str()?;
        if id.is_empty()
            || id.len() > 64
            || !id
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'-' || b == b'_')
            || !self.ids.insert(id)
        {
            return None;
        }
        if object.contains_key("children") || object.contains_key("op") {
            let op = object.get("op")?.as_str()?;
            let raw = object.get("children")?.as_array()?;
            if object.len() != 3 || !["and", "or"].contains(&op) || raw.len() > 256 {
                return None;
            }
            let children = raw
                .iter()
                .map(|child| self.parse(child, depth + 1))
                .collect::<Option<Vec<_>>>()?;
            return Some(json!({"id": id, "op": op, "children": children}));
        }
        self.conditions += 1;
        if self.conditions > 128
            || !object.keys().all(|key| {
                [
                    "id",
                    "field",
                    "operator",
                    "value",
                    "caseSensitive",
                    "negate",
                    "metadataField",
                ]
                .contains(&key.as_str())
            })
        {
            return None;
        }
        let field = object.get("field")?.as_str()?;
        let op = object.get("operator")?.as_str()?;
        let value = object.get("value")?;
        if !FIELDS.contains(&field) || !operators(field).contains(&op) {
            return None;
        }
        if !value.is_string() {
            if !["modified", "created"].contains(&field) || !dates::valid_range(value) {
                return None;
            }
            self.questions
                .insert(format!("criteria:{id}"), value.clone());
        }
        self.finder |= ["finderTags", "finderComment"].contains(&field);
        let mut normalized = json!({"id": id, "field": field, "operator": op, "value": value});
        for key in ["caseSensitive", "negate"] {
            if let Some(enabled) = object.get(key) {
                if enabled.as_bool()? {
                    if key == "caseSensitive" && NUMERIC_FIELDS.contains(&field) {
                        return None;
                    }
                    normalized[key] = Value::Bool(true);
                }
            }
        }
        if let Some(tag) = object.get("metadataField") {
            let text = tag.as_str()?;
            if field != "metadata"
                || !self
                    .metadata_fields
                    .is_none_or(|fields| fields.iter().any(|field| field == text))
            {
                return None;
            }
            normalized["metadataField"] = tag.clone();
        }
        Some(normalized)
    }
}

pub fn normalize(root: &Value, metadata_fields: &[String]) -> Option<Value> {
    let mut tree = Tree::new(Some(metadata_fields));
    let root = tree.parse(root, 1)?;
    let version = if tree.finder {
        3
    } else if tree.questions.is_empty() {
        1
    } else {
        2
    };
    let document = json!({"schemaVersion": version, "root": root});
    (serde_json::to_vec(&document).ok()?.len() <= dates::MAXIMUM_BYTES).then_some(document)
}

fn parse_document<T>(
    text: &str,
    metadata_fields: Option<&[String]>,
    finish: impl FnOnce(Tree<'_>, Value) -> T,
) -> Option<T> {
    if text.len() > dates::MAXIMUM_BYTES || dates::has_duplicate_keys(text.as_bytes()) {
        return None;
    }
    let document = serde_json::from_str::<Value>(text).ok()?;
    let object = document.as_object()?;
    let version = dates::integer(object.get("schemaVersion")?)?;
    if !(1..=3).contains(&version) || object.len() != 2 {
        return None;
    }
    let mut tree = Tree::new(metadata_fields);
    let root = tree.parse(object.get("root")?, 1)?;
    if (!tree.questions.is_empty() && version < 2) || (tree.finder && version != 3) {
        return None;
    }
    Some(finish(tree, root))
}

pub fn from_json(text: &str, metadata_fields: Option<&[String]>) -> Option<Value> {
    parse_document(text, metadata_fields, |_, root| root)
}

pub(crate) fn date_questions(text: Option<&str>) -> BTreeMap<String, Value> {
    text.and_then(|text| parse_document(text, None, |tree, _| tree.questions))
        .unwrap_or_default()
}

#[derive(serde::Serialize)]
struct RegexTemplate {
    name: &'static str,
    category: &'static str,
    regex: &'static str,
    example: &'static str,
}

fn regex_templates() -> Value {
    let identifiers = tr("Identifikatoren", "Identifiers");
    let date_time = tr("Datum & Zeit", "Date & time");
    let text_structure = tr("Text & Struktur", "Text & structure");
    let numbers = tr("Zahlen", "Numbers");
    let entries = [
        (
            tr("E-Mail-Adresse", "Email address"),
            identifiers,
            r"[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}",
            tr("max.muster@example.com", "jane.doe@example.com"),
        ),
        (
            "URL",
            identifiers,
            r"https?://[\w.-]+(?:/[\w./?=&%#-]*)?",
            "https://example.com/path?q=1",
        ),
        (
            tr("IPv4-Adresse", "IPv4 address"),
            identifiers,
            r"\b(?:\d{1,3}\.){3}\d{1,3}\b",
            "192.0.2.1",
        ),
        (
            "IBAN",
            identifiers,
            r"[A-Z]{2}\d{2}[A-Z0-9]{1,30}",
            "DE89370400440532013000",
        ),
        (
            "UUID",
            identifiers,
            r"\b[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\b",
            "550e8400-e29b-41d4-a716-446655440000",
        ),
        (
            tr("Hex-Farbe (#RRGGBB)", "Hex color (#RRGGBB)"),
            identifiers,
            r"#(?:[0-9a-fA-F]{3}){1,2}\b",
            "#FF9900",
        ),
        (
            tr("Versionsnummer (v1.2.3)", "Version number (v1.2.3)"),
            identifiers,
            r"\bv?\d+\.\d+\.\d+\b",
            "v1.2.3",
        ),
        (
            tr("Dateiname mit Endung", "Filename with extension"),
            identifiers,
            r"[\w.-]+\.[A-Za-z][A-Za-z0-9]{0,4}\b",
            tr("notiz.md", "note.md"),
        ),
        (
            tr("ISO-Datum (YYYY-MM-DD)", "ISO date (YYYY-MM-DD)"),
            date_time,
            r"\b(\d{4})-(\d{2})-(\d{2})\b",
            "2026-07-13",
        ),
        (
            tr("Deutsches Datum (DD.MM.YYYY)", "German date (DD.MM.YYYY)"),
            date_time,
            r"\b(\d{2})\.(\d{2})\.(\d{4})\b",
            "13.07.2026",
        ),
        (
            tr("Uhrzeit", "Time of day"),
            date_time,
            r"\b(\d{1,2}):(\d{2})(?::(\d{2}))?\b",
            "14:30:45",
        ),
        (
            tr("ISO-Zeitstempel", "ISO timestamp"),
            date_time,
            r"\b(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2})(?::(\d{2}))?\b",
            "2026-07-13 15:30:00",
        ),
        (
            tr("Markdown-Link", "Markdown link"),
            text_structure,
            r"\[([^\]]+)\]\(([^)]+)\)",
            "[OpenAI](https://openai.com)",
        ),
        (
            tr("Markdown-Überschrift", "Markdown heading"),
            text_structure,
            r"^(#{1,6})\s+(.+)$",
            tr("## Überschrift", "## Heading"),
        ),
        (
            tr("HTML-Tag", "HTML tag"),
            text_structure,
            r"<(/?)([a-zA-Z][a-zA-Z0-9]*)([^>]*)>",
            r#"<a href="…">"#,
        ),
        (
            tr("HTML-/XML-Kommentar", "HTML/XML comment"),
            text_structure,
            r"<!--[\s\S]*?-->",
            tr("<!-- Notiz -->", "<!-- Note -->"),
        ),
        (tr("Ganzzahl", "Integer"), numbers, r"-?\d+", "-42"),
        (
            tr("Dezimalzahl (deutsch)", "Decimal number (German)"),
            numbers,
            r"-?\d+(?:\.\d{3})*,\d+",
            "1.234,56",
        ),
        (
            tr("Telefonnummer (DE)", "Phone number (DE)"),
            numbers,
            r"(?:\+49|0)[\s/-]?\d{2,5}[\s/-]?\d{4,8}",
            "+49 30 12345678",
        ),
    ];
    json!(
        entries.map(|(name, category, regex, example)| RegexTemplate {
            name,
            category,
            regex,
            example
        })
    )
}
