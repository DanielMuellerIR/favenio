use crate::{
    criteria, dates,
    hit::display_posix_path,
    i18n::{apply_language_env, is_german, tr},
};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use std::collections::HashSet;
use std::ffi::{OsStr, OsString};
use std::fs::{self, File, OpenOptions};
use std::io::{self, Read, Write};
use std::os::unix::ffi::OsStrExt;
use std::os::unix::fs::OpenOptionsExt;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Mutex;

fn invalid_option() -> &'static str {
    tr(
        "Unbekannte, doppelte oder ungültige Suchoption.",
        "Unknown, duplicate, or invalid search option.",
    )
}

fn invalid_root_bytes() -> &'static str {
    tr(
        "Ungültige POSIX-Suchwurzeln.",
        "Invalid POSIX search roots.",
    )
}

fn empty_search() -> &'static str {
    tr(
        "Ungültige Suchkonfiguration oder leere Frage.",
        "Invalid search configuration or empty query.",
    )
}
const FACT_KEYS: [&str; 6] = [
    "min-size",
    "max-size",
    "modified-from",
    "modified-to",
    "created-from",
    "created-to",
];
const PIXEL_KEYS: [&str; 4] = ["minw", "maxw", "minh", "maxh"];
const PIXEL_ARGUMENTS: [&str; 4] = ["--min-width", "--max-width", "--min-height", "--max-height"];
const BOOLEAN_KEYS: [&str; 13] = [
    "content",
    "regex",
    "case",
    "archives",
    "hidden",
    "exact",
    "fuzzy-name",
    "literal-wildcards",
    "finder-metadata",
    "local-only",
    "ocr",
    "pdf-ocr",
    "pptx-ocr",
];
const OPTION_KEYS: [&str; 9] = [
    "mode",
    "only",
    "field",
    "exclude",
    "term",
    "criteria",
    "encoding",
    "date-ranges",
    "date-reference-time",
];

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SearchOption {
    pub name: String,
    pub value: String,
}

impl SearchOption {
    pub fn new(name: &str, value: impl Into<String>) -> Self {
        Self {
            name: name.into(),
            value: value.into(),
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SearchTextMode {
    #[default]
    Name,
    Content,
    Metadata,
    Document,
}

impl SearchTextMode {
    const ALL: [(Self, &'static str, &'static str, &'static str); 4] = [
        (Self::Name, "name", "Name", "Name"),
        (Self::Content, "content", "Inhalt", "Content"),
        (Self::Metadata, "metadata", "Metadaten", "Metadata"),
        (Self::Document, "document", "Dokumenttext", "Document text"),
    ];

    fn parse(text: &str) -> Option<Self> {
        Self::ALL
            .iter()
            .find_map(|&(mode, id, _, _)| (id == text).then_some(mode))
    }

    pub fn id(self) -> &'static str {
        Self::ALL
            .into_iter()
            .find(|(mode, _, _, _)| *mode == self)
            .expect("complete mode list")
            .1
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SearchTextEncoding {
    #[default]
    Utf8,
    Automatic,
    Utf16Le,
    Utf16Be,
    Windows1252,
    Latin1,
    MacRoman,
}

impl SearchTextEncoding {
    const ALL: [(Self, &'static str, &'static str, &'static str); 7] = [
        (Self::Utf8, "utf-8", "UTF-8 (Standard)", "UTF-8 (Default)"),
        (
            Self::Automatic,
            "auto",
            "Automatisch: UTF-BOM, sonst UTF-8",
            "Automatic: UTF BOM, otherwise UTF-8",
        ),
        (
            Self::Utf16Le,
            "utf-16-le",
            "UTF-16 Little Endian",
            "UTF-16 Little Endian",
        ),
        (
            Self::Utf16Be,
            "utf-16-be",
            "UTF-16 Big Endian",
            "UTF-16 Big Endian",
        ),
        (
            Self::Windows1252,
            "windows-1252",
            "Windows-1252",
            "Windows-1252",
        ),
        (
            Self::Latin1,
            "iso-8859-1",
            "ISO-8859-1 (Latin-1)",
            "ISO-8859-1 (Latin-1)",
        ),
        (Self::MacRoman, "mac-roman", "Mac Roman", "Mac Roman"),
    ];

    fn parse(text: &str) -> Option<Self> {
        Self::ALL
            .iter()
            .find_map(|&(encoding, id, _, _)| (id == text).then_some(encoding))
    }

    pub fn id(self) -> &'static str {
        Self::ALL
            .into_iter()
            .find(|(encoding, _, _, _)| *encoding == self)
            .expect("complete encoding list")
            .1
    }
}

pub fn catalog(metadata_fields: &[String]) -> Value {
    let mut object = Map::new();
    object.insert("ok".into(), Value::Bool(true));
    object.insert(
        "modes".into(),
        json!(SearchTextMode::ALL.map(|(_, id, de, en)| json!({"id":id, "title":tr(de, en)}))),
    );
    object.insert(
        "encodings".into(),
        json!(SearchTextEncoding::ALL.map(|(_, id, de, en)| json!({"id":id, "title":tr(de, en)}))),
    );
    object.insert("metadataFields".into(), json!(metadata_fields));
    criteria::insert_catalog(&mut object);
    Value::Object(object)
}

pub fn metadata_field_list(python: &OsStr, engine: &OsStr) -> Vec<String> {
    let mut command = Command::new(python);
    command
        .arg(engine)
        .arg("--list-metadata-fields")
        .stderr(Stdio::null());
    apply_language_env(&mut command);
    command.output().ok().map_or_else(Vec::new, |result| {
        String::from_utf8_lossy(&result.stdout)
            .split('\n')
            .filter(|line| !line.is_empty())
            .map(str::to_owned)
            .collect()
    })
}

pub fn check_option_syntax(options: &[SearchOption]) -> Result<(), String> {
    let mut seen = HashSet::new();
    for SearchOption { name, value } in options {
        let name = name.as_str();
        let value = value.as_str();
        let boolean = BOOLEAN_KEYS.contains(&name);
        if !(boolean
            || OPTION_KEYS.contains(&name)
            || FACT_KEYS.contains(&name)
            || PIXEL_KEYS.contains(&name))
            || value.contains('\0')
            || (!["exclude", "term"].contains(&name) && !seen.insert(name))
            || (boolean && !["0", "1"].contains(&value))
            || (name == "mode" && SearchTextMode::parse(value).is_none())
            || (name == "only" && !["both", "files", "dirs"].contains(&value))
            || (name == "encoding" && SearchTextEncoding::parse(value).is_none())
        {
            return Err(invalid_option().into());
        }
    }
    Ok(())
}

fn date_transport_problem(options: &[SearchOption]) -> Option<String> {
    for key in ["date-ranges", "date-reference-time"] {
        if options.iter().filter(|option| option.name == key).count() > 1 {
            return Some(
                tr(
                    "Datumsoptionen dürfen nur einmal vorkommen.",
                    "Date options may appear only once.",
                )
                .into(),
            );
        }
    }
    if let Some(item) = options.iter().find(|option| option.name == "date-ranges") {
        let Some(ranges) = dates::ranges(&item.value) else {
            return Some(
                tr(
                    "Ungültige oder zu große Kalenderbereiche.",
                    "Invalid or oversized calendar ranges.",
                )
                .into(),
            );
        };
        for key in ranges.keys() {
            if options.iter().any(|option| {
                option.name == format!("{key}-from") || option.name == format!("{key}-to")
            }) {
                return Some(
                    tr(
                        "Kalenderbereich und rohe ISO-Grenzen desselben Felds schließen sich aus.",
                        "Calendar range and raw ISO bounds for the same field are mutually exclusive.",
                    )
                    .into(),
                );
            }
        }
    }
    if options
        .iter()
        .find(|option| option.name == "date-reference-time")
        .is_some_and(|option| !dates::is_iso(&option.value))
    {
        return Some(
            tr(
                "Ungültiger Laufzeitpunkt mit Z oder Offset.",
                "Invalid reference timestamp with Z or offset.",
            )
            .into(),
        );
    }
    None
}

pub fn criteria_transport_problem(options: &[SearchOption]) -> Option<String> {
    let mut values = options.iter().filter(|option| option.name == "criteria");
    if let Some(item) = values.next() {
        if values.next().is_some() {
            return Some(
                tr(
                    "Kriterien dürfen nur einmal übergeben werden.",
                    "Criteria may be passed only once.",
                )
                .into(),
            );
        }
        if item.value.len() > dates::MAXIMUM_BYTES || item.value.contains('\0') {
            return Some(
                tr(
                    "Kriterien überschreiten 65.536 UTF-8-Bytes oder enthalten einen ungültigen Wert.",
                    "Criteria exceed 65,536 UTF-8 bytes or contain an invalid value.",
                )
                .into(),
            );
        }
        if criteria_schema(&item.value).is_some_and(|version| version > 3.0) {
            return Some(
                tr(
                    "Diese Kriterienschemaversion wird von den Apps noch nicht unterstützt.",
                    "This criteria schema version is not yet supported by the apps.",
                )
                .into(),
            );
        }
    }
    date_transport_problem(options)
}

fn criteria_schema(text: &str) -> Option<f64> {
    serde_json::from_str::<Value>(text)
        .ok()?
        .get("schemaVersion")?
        .as_f64()
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SearchConfiguration {
    pub mode: SearchTextMode,
    pub text_encoding: SearchTextEncoding,
    pub local_only: bool,
    pub ocr: bool,
    pub pdf_ocr: bool,
    pub pptx_ocr: bool,
    pub finder_metadata: bool,
    pub regex: bool,
    pub case_sensitive: bool,
    pub archives: bool,
    pub include_hidden: bool,
    pub exact: bool,
    pub fuzzy_name: bool,
    pub literal_wildcards: bool,
    pub only: String,
    pub metadata_field: Option<String>,
    pub pixel_texts: [String; 4],
    pub exclusions: Vec<String>,
    pub terms: Vec<String>,
    pub raw_facts: [String; 6],
    pub criteria_json: Option<String>,
    pub date_ranges: Map<String, Value>,
    pub date_reference_time: Option<String>,
}

impl Default for SearchConfiguration {
    fn default() -> Self {
        Self::from_validated_options(&[])
    }
}

#[derive(Clone, Copy, Debug, Default)]
pub struct ArgumentFlags<'a> {
    pub progress: bool,
    pub search_report: bool,
    pub json_path_bytes: bool,
    pub content_preview: bool,
    pub frozen_date_resolution: Option<&'a Value>,
}

impl SearchConfiguration {
    pub fn parse_options(value: &Value) -> Result<Vec<SearchOption>, String> {
        serde_json::from_value(value.clone()).map_err(|_| invalid_option().into())
    }

    pub fn from_options(options: &[SearchOption]) -> Result<Self, String> {
        check_option_syntax(options)?;
        if let Some(problem) =
            date_transport_problem(options).or_else(|| criteria_transport_problem(options))
        {
            return Err(problem);
        }
        Ok(Self::from_validated_options(options))
    }

    pub fn from_validated_options(options: &[SearchOption]) -> Self {
        let value = |key| {
            options
                .iter()
                .find(|option| option.name == key)
                .map(|option| option.value.as_str())
        };
        let string = |key| value(key).map(str::to_owned);
        let enabled = |key| value(key) == Some("1");
        let repeated = |key| {
            options
                .iter()
                .filter_map(|option| (option.name == key).then_some(option.value.clone()))
                .collect()
        };
        let mode = value("mode")
            .and_then(SearchTextMode::parse)
            .unwrap_or_else(|| {
                if enabled("content") {
                    SearchTextMode::Content
                } else {
                    SearchTextMode::Name
                }
            });
        let only = value("only")
            .filter(|&only| ["both", "files", "dirs"].contains(&only))
            .unwrap_or("both");
        Self {
            mode,
            text_encoding: value("encoding")
                .and_then(SearchTextEncoding::parse)
                .unwrap_or_default(),
            local_only: enabled("local-only"),
            ocr: enabled("ocr"),
            pdf_ocr: enabled("pdf-ocr"),
            pptx_ocr: enabled("pptx-ocr"),
            finder_metadata: enabled("finder-metadata"),
            regex: enabled("regex"),
            case_sensitive: enabled("case"),
            archives: enabled("archives"),
            include_hidden: enabled("hidden"),
            exact: enabled("exact"),
            fuzzy_name: enabled("fuzzy-name"),
            literal_wildcards: enabled("literal-wildcards"),
            only: only.into(),
            metadata_field: string("field"),
            pixel_texts: PIXEL_KEYS.map(|key| string(key).unwrap_or_default()),
            exclusions: repeated("exclude"),
            terms: repeated("term"),
            raw_facts: FACT_KEYS.map(|key| string(key).unwrap_or_default()),
            criteria_json: string("criteria"),
            date_ranges: value("date-ranges")
                .and_then(dates::ranges)
                .unwrap_or_default(),
            date_reference_time: string("date-reference-time"),
        }
    }

    fn ranges_json(&self) -> Option<String> {
        (!self.date_ranges.is_empty()).then(|| {
            json!({
                "schemaVersion": 1, "ranges": self.date_ranges
            })
            .to_string()
        })
    }

    pub fn options(&self) -> Vec<SearchOption> {
        let boolean = |enabled| if enabled { "1" } else { "0" };
        let mut options = vec![
            SearchOption::new("mode", self.mode.id()),
            SearchOption::new("content", boolean(self.mode == SearchTextMode::Content)),
            SearchOption::new("only", &self.only),
        ];
        options.extend(
            [
                ("regex", self.regex),
                ("case", self.case_sensitive),
                ("archives", self.archives),
                ("hidden", self.include_hidden),
                ("exact", self.exact),
                ("literal-wildcards", self.literal_wildcards),
            ]
            .map(|(name, enabled)| SearchOption::new(name, boolean(enabled))),
        );
        if self.text_encoding != SearchTextEncoding::Utf8 {
            options.push(SearchOption::new("encoding", self.text_encoding.id()));
        }
        for (name, enabled) in [
            ("fuzzy-name", self.fuzzy_name),
            ("local-only", self.local_only),
            ("ocr", self.ocr),
            ("pdf-ocr", self.pdf_ocr),
            ("pptx-ocr", self.pptx_ocr),
            ("finder-metadata", self.finder_metadata),
        ] {
            if enabled {
                options.push(SearchOption::new(name, "1"));
            }
        }
        if let Some(field) = &self.metadata_field {
            options.push(SearchOption::new("field", field));
        }
        options.extend(
            PIXEL_KEYS
                .into_iter()
                .zip(&self.pixel_texts)
                .map(|(name, value)| SearchOption::new(name, value)),
        );
        options.extend(
            FACT_KEYS
                .into_iter()
                .zip(&self.raw_facts)
                .filter(|(_, value)| !value.is_empty())
                .map(|(name, value)| SearchOption::new(name, value)),
        );
        options.extend(
            self.exclusions
                .iter()
                .map(|term| SearchOption::new("exclude", term)),
        );
        options.extend(
            self.terms
                .iter()
                .map(|term| SearchOption::new("term", term)),
        );
        if let Some(text) = &self.criteria_json {
            options.push(SearchOption::new("criteria", text));
        }
        if let Some(text) = self.ranges_json() {
            options.push(SearchOption::new("date-ranges", text));
        }
        if let Some(text) = &self.date_reference_time {
            options.push(SearchOption::new("date-reference-time", text));
        }
        options
    }

    pub fn requires_date_ranges(&self) -> bool {
        !self.date_ranges.is_empty()
            || !criteria::date_questions(self.criteria_json.as_deref()).is_empty()
    }

    pub fn requires_finder_metadata(&self) -> bool {
        self.finder_metadata || self.criteria_json.as_deref().and_then(criteria_schema) == Some(3.0)
    }

    pub fn requires_transport_version2(&self) -> bool {
        self.criteria_json.is_some()
            || self.text_encoding != SearchTextEncoding::Utf8
            || self.mode == SearchTextMode::Document
    }

    pub fn for_new_run(&self, reference: Option<&str>) -> Self {
        let mut result = self.clone();
        result.date_reference_time = self
            .requires_date_ranges()
            .then(|| reference.map_or_else(dates::reference_now, str::to_owned));
        result
    }

    pub fn has_positive_filter(&self) -> bool {
        self.criteria_json.is_some()
            || !self.terms.is_empty()
            || !self.date_ranges.is_empty()
            || self
                .pixel_texts
                .iter()
                .any(|text| parse_pixel_limit(text).is_some())
            || self.raw_facts.iter().any(|value| !value.is_empty())
    }

    pub fn arguments(
        &self,
        engine: &OsStr,
        pattern: &str,
        roots: &SearchRoots,
        flags: ArgumentFlags<'_>,
    ) -> Result<Vec<OsString>, String> {
        let pixels = validate_pixel_texts(&self.pixel_texts).ok_or_else(empty_search)?;
        let has_pattern = !pattern.is_empty() || !self.terms.is_empty();
        if roots.paths.is_empty()
            || pattern.contains('\0')
            || (self.fuzzy_name && !has_pattern)
            || (!has_pattern && !self.has_positive_filter())
        {
            return Err(empty_search().into());
        }
        let mut args = vec!["-u".into(), engine.to_os_string(), "--json".into()];
        for (flag, enabled) in [
            ("--local-only", self.local_only),
            ("--ocr", self.ocr),
            ("--pdf-ocr", self.pdf_ocr),
            ("--pptx-ocr", self.pptx_ocr),
            ("--finder-metadata", self.finder_metadata),
        ] {
            if enabled {
                args.push(flag.into());
            }
        }
        if self.text_encoding != SearchTextEncoding::Utf8 {
            args.push(format!("--encoding={}", self.text_encoding.id()).into());
        }
        for (flag, text) in [
            ("--criteria-json", self.criteria_json.as_deref()),
            ("--date-ranges-json", self.ranges_json().as_deref()),
            ("--date-reference-time", self.date_reference_time.as_deref()),
            (
                "--date-resolution-json",
                flags
                    .frozen_date_resolution
                    .map(Value::to_string)
                    .as_deref(),
            ),
        ] {
            if let Some(text) = text {
                args.push(format!("{flag}={text}").into());
            }
        }
        if self.mode == SearchTextMode::Document && (has_pattern || self.criteria_json.is_some()) {
            args.push("--document-text".into());
        }
        if has_pattern {
            match self.mode {
                SearchTextMode::Content => args.push("--content".into()),
                SearchTextMode::Metadata => {
                    args.push("--metadata".into());
                    if let Some(field) = self
                        .metadata_field
                        .as_deref()
                        .filter(|field| !field.is_empty())
                    {
                        args.extend([OsString::from("--metadata-field"), field.into()]);
                    }
                }
                _ => {}
            }
        }
        for (flag, pixel) in PIXEL_ARGUMENTS.into_iter().zip(pixels) {
            if let Some(pixel) = pixel {
                args.extend([OsString::from(flag), pixel.to_string().into()]);
            }
        }
        for (flag, enabled) in [
            ("--regex", self.regex),
            ("--case-sensitive", self.case_sensitive),
            ("--exact", self.exact),
            ("--fuzzy-name", self.fuzzy_name),
            ("--literal-wildcards", self.literal_wildcards),
            ("--no-archives", !self.archives),
        ] {
            if enabled {
                args.push(flag.into());
            }
        }
        if self.only != "both" {
            args.extend([OsString::from("--only"), (&self.only).into()]);
        }
        if self.include_hidden {
            args.push("--hidden".into());
        }
        if flags.progress {
            args.push("--progress".into());
        }
        args.extend(
            self.exclusions
                .iter()
                .map(|exclusion| OsString::from(format!("--exclude={exclusion}"))),
        );
        // Bei aktiven Filtern kann ein existierendes Positionsmuster
        // vom CLI als Wurzel gelesen werden. Die leere Position ist eindeutig.
        let positional_pattern = if !pattern.is_empty() && self.has_positive_filter() {
            args.push(format!("--term={pattern}").into());
            ""
        } else {
            pattern
        };
        args.extend(
            self.terms
                .iter()
                .map(|term| OsString::from(format!("--term={term}"))),
        );
        args.extend(
            FACT_KEYS
                .into_iter()
                .zip(&self.raw_facts)
                .filter(|(_, value)| !value.is_empty())
                .map(|(key, value)| OsString::from(format!("--{key}={value}"))),
        );
        if let Some(bytes) = roots.encoded_raw_bytes() {
            args.push(format!("--search-roots-bytes={}", json!(bytes)).into());
        }
        for (flag, enabled) in [
            ("--content-preview", flags.content_preview),
            ("--search-report", flags.search_report),
            ("--json-path-bytes", flags.json_path_bytes),
        ] {
            if enabled {
                args.push(flag.into());
            }
        }
        args.extend([OsString::from("--"), positional_pattern.into()]);
        args.extend(
            roots
                .path_bytes()
                .map(|bytes| OsStr::from_bytes(bytes).to_os_string()),
        );
        Ok(args)
    }
}

fn pixel_whitespace(character: char) -> bool {
    character.is_whitespace() || character == '\u{200b}'
}

fn pixel_space(character: char) -> bool {
    pixel_whitespace(character)
        && !matches!(
            character,
            '\n' | '\u{000b}' | '\u{000c}' | '\r' | '\u{0085}' | '\u{2028}' | '\u{2029}'
        )
}

pub fn parse_pixel_limit(text: &str) -> Option<i64> {
    let lower = text.trim_matches(pixel_space).to_lowercase();
    let text = lower
        .strip_suffix("px")
        .unwrap_or(&lower)
        .trim_matches(pixel_space);
    let separators = [
        '.', ',', '\'', '\u{2019}', ' ', '\u{00a0}', '\u{202f}', '\u{2009}',
    ];
    let mut groups = text.split(separators);
    let first = groups.next()?;
    if first.is_empty() || !first.bytes().all(|b| b.is_ascii_digit()) {
        return None;
    }
    let mut joined = first.to_owned();
    for group in groups {
        if first.len() > 3 || group.len() != 3 || !group.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        joined.push_str(group);
    }
    joined.parse::<i64>().ok().filter(|&value| value > 0)
}

pub(crate) fn pixel_fields(texts: &[String; 4]) -> ([Option<i64>; 4], [Option<String>; 4]) {
    let labels = [
        tr("Breite von", "Width from"),
        tr("Breite bis", "Width to"),
        tr("Höhe von", "Height from"),
        tr("Höhe bis", "Height to"),
    ];
    let mut limits = [None; 4];
    let mut errors = [None, None, None, None];
    for (index, text) in texts.iter().enumerate() {
        if !text.trim_matches(pixel_whitespace).is_empty() {
            limits[index] = parse_pixel_limit(text);
            if limits[index].is_none() {
                errors[index] = Some(if is_german() {
                    format!(
                        "{}: Positive ganze Pixelzahl eingeben (z. B. 1.000 px); keine Dezimalzahl oder Zahl über {}.",
                        labels[index],
                        i64::MAX
                    )
                } else {
                    format!(
                        "{}: Enter a positive whole pixel number (e.g. 1,000 px); no decimal number or value above {}.",
                        labels[index],
                        i64::MAX
                    )
                });
            }
        }
    }
    for (lower, upper, label) in [(0, 1, tr("Breite", "Width")), (2, 3, tr("Höhe", "Height"))] {
        if matches!((limits[lower], limits[upper]), (Some(min), Some(max)) if min > max) {
            let error = if is_german() {
                format!("{label}: Von darf nicht größer als bis sein.")
            } else {
                format!("{label}: Minimum must not exceed maximum.")
            };
            errors[lower] = Some(error.clone());
            errors[upper] = Some(error);
        }
    }
    (limits, errors)
}

fn validate_pixel_texts(texts: &[String; 4]) -> Option<[Option<i64>; 4]> {
    let (limits, errors) = pixel_fields(texts);
    errors.iter().all(Option::is_none).then_some(limits)
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SearchRoots {
    pub paths: Vec<String>,
    pub raw_bytes: Option<Vec<Vec<u8>>>,
}

impl SearchRoots {
    pub const MAXIMUM_COUNT: usize = 16;
    pub const MAXIMUM_PATH_BYTES: usize = 4096;
    pub const MAXIMUM_BYTES: usize = 65_536;

    pub fn new(
        paths: Vec<String>,
        encoded_raw: Option<Vec<String>>,
        limited: bool,
    ) -> Result<Self, String> {
        let raw_bytes = encoded_raw
            .as_deref()
            .map(|raw| Self::decode_raw_paths(raw, &paths))
            .transpose()?;
        let result = Self { paths, raw_bytes };
        result.validate(limited)?;
        Ok(result)
    }

    pub fn decode_raw_paths(encoded: &[String], paths: &[String]) -> Result<Vec<Vec<u8>>, String> {
        if encoded.len() != paths.len() {
            return Err(invalid_root_bytes().into());
        }
        let raw = encoded
            .iter()
            .zip(paths)
            .map(|(encoded, displayed)| {
                let bytes = STANDARD.decode(encoded).map_err(|_| invalid_root_bytes())?;
                if !Self::raw_path_is_valid(&bytes, displayed)
                    || &STANDARD.encode(&bytes) != encoded
                {
                    return Err(invalid_root_bytes());
                }
                Ok(bytes)
            })
            .collect::<Result<Vec<_>, _>>()?;
        if raw.iter().collect::<HashSet<_>>().len() != raw.len() {
            return Err(invalid_root_bytes().into());
        }
        Ok(raw)
    }

    fn raw_path_is_valid(raw: &[u8], displayed: &str) -> bool {
        raw.first() == Some(&b'/')
            && !raw.contains(&0)
            && raw.len() <= Self::MAXIMUM_PATH_BYTES
            && display_posix_path(raw) == displayed
    }

    pub fn validate(&self, limited: bool) -> Result<(), String> {
        if let Some(raw) = &self.raw_bytes {
            if raw.len() != self.paths.len()
                || !raw
                    .iter()
                    .zip(&self.paths)
                    .all(|(raw, display)| Self::raw_path_is_valid(raw, display))
            {
                return Err(invalid_root_bytes().into());
            }
        }
        if self.paths.is_empty()
            || self
                .paths
                .iter()
                .any(|path| !path.starts_with('/') || path.contains('\0'))
        {
            return Err(tr(
                "Mindestens ein absoluter Suchbereich ist erforderlich.",
                "At least one absolute search location is required.",
            )
            .into());
        }
        if limited
            && (self.paths.len() > Self::MAXIMUM_COUNT
                || self
                    .path_bytes()
                    .any(|bytes| bytes.len() > Self::MAXIMUM_PATH_BYTES)
                || self.path_bytes().map(<[u8]>::len).sum::<usize>() > Self::MAXIMUM_BYTES)
        {
            return Err(tr(
                "Suchbereiche sind auf 16 Einträge mit je 4096 und insgesamt 65.536 UTF-8-Bytes begrenzt.",
                "Search locations are limited to 16 entries of up to 4096 UTF-8 bytes each and 65,536 UTF-8 bytes total.",
            )
            .into());
        }
        if self.path_bytes().collect::<HashSet<_>>().len() != self.paths.len() {
            return Err(tr(
                "Ein Suchbereich ist mehrfach angegeben.",
                "A search location is specified more than once.",
            )
            .into());
        }
        Ok(())
    }

    pub fn path_bytes(&self) -> impl Iterator<Item = &[u8]> {
        self.paths.iter().enumerate().map(|(index, path)| {
            self.raw_bytes
                .as_ref()
                .map_or(path.as_bytes(), |bytes| bytes[index].as_slice())
        })
    }

    pub fn encoded_raw_bytes(&self) -> Option<Vec<String>> {
        self.raw_bytes
            .as_ref()
            .map(|paths| paths.iter().map(|bytes| STANDARD.encode(bytes)).collect())
    }
}

pub struct PreparedSearch {
    pub pattern: String,
    pub roots: SearchRoots,
    pub configuration: SearchConfiguration,
    pub arguments: Vec<OsString>,
    pub quick: bool,
}

pub fn prepare_search(
    request: &Value,
    engine: &OsStr,
    live_linux: bool,
) -> Result<PreparedSearch, String> {
    let invalid = tr(
        "Ungültige Suchkonfiguration.",
        "Invalid search configuration.",
    );
    let pattern = request["pattern"].as_str().ok_or(invalid)?.to_owned();
    let options = SearchConfiguration::parse_options(&request["options"]).map_err(|_| invalid)?;
    let configuration = SearchConfiguration::from_options(&options).map_err(|_| invalid)?;
    let paths = serde_json::from_value(request["roots"].clone()).map_err(|_| invalid)?;
    let raw_paths = request
        .get("rootBytes")
        .map(|raw| serde_json::from_value(raw.clone()).map_err(|_| invalid_root_bytes()))
        .transpose()?;
    let roots = SearchRoots::new(paths, raw_paths, true).map_err(|error| {
        if error == invalid_root_bytes() {
            error
        } else {
            invalid.into()
        }
    })?;
    let continuation = request.get("continuation");
    if continuation.is_some_and(|value| !dates::bound(value, &configuration)) {
        return Err(tr(
            "Übergebene Kalendergrenzen passen nicht zur Frage.",
            "Provided calendar bounds do not match the query.",
        )
        .into());
    }
    let reference = if let Some(value) = request.get("dateReferenceTime") {
        if !configuration.requires_date_ranges() {
            return Err(tr(
                "Ein Laufzeitpunkt braucht Kalenderbereiche.",
                "A reference timestamp requires calendar ranges.",
            )
            .into());
        }
        Some(
            value
                .as_str()
                .filter(|value| dates::is_iso(value))
                .ok_or_else(|| tr("Ungültiger Laufzeitpunkt.", "Invalid reference timestamp."))?,
        )
    } else {
        None
    };
    let configuration = if continuation.is_none() {
        configuration.for_new_run(reference)
    } else {
        configuration
    };
    let optional_bool = |key| match request.get(key) {
        None | Some(Value::Null) => Ok(false),
        Some(value) => value.as_bool().ok_or(invalid),
    };
    let quick = optional_bool("quick")?;
    let flags = ArgumentFlags {
        progress: true,
        search_report: live_linux,
        json_path_bytes: live_linux,
        content_preview: optional_bool("contentPreview")? && live_linux,
        frozen_date_resolution: continuation,
    };
    let arguments = configuration.arguments(engine, &pattern, &roots, flags)?;
    if live_linux {
        if configuration.requires_finder_metadata() {
            return Err(tr(
                "Finder-Tags und -Kommentare können unter Linux nicht abgefragt werden. Gespeicherte Belege bleiben erhalten.",
                "Finder tags and comments cannot be queried on Linux. Saved evidence is preserved.",
            )
            .into());
        }
        if configuration.local_only {
            return Err(tr(
                "Für diese Linux-Installation ist die Sperre gegen Cloud-Nachladen nicht verfügbar.",
                "The guard against cloud downloads is not available for this Linux installation.",
            )
            .into());
        }
        for (path, bytes) in roots.paths.iter().zip(roots.path_bytes()) {
            if fs::metadata(OsStr::from_bytes(bytes)).is_err() {
                return Err(if is_german() {
                    format!("Suchbereich fehlt oder ist nicht zugänglich: {path}")
                } else {
                    format!("Search location is missing or inaccessible: {path}")
                });
            }
        }
    }
    Ok(PreparedSearch {
        pattern,
        roots,
        configuration,
        arguments,
        quick,
    })
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct SearchTemplate {
    pub name: String,
    pub pattern: String,
    pub roots: Option<SearchRoots>,
    pub use_finder_folder: bool,
    pub configuration: SearchConfiguration,
}

impl SearchTemplate {
    pub fn object(&self) -> Value {
        let roots = self.roots.as_ref().map_or(&[][..], |roots| &roots.paths);
        let mut template = json!({
            "name": self.name, "pattern": self.pattern, "roots": roots,
            "options": self.configuration.options()
        });
        if let Some(raw) = self.roots.as_ref().and_then(SearchRoots::encoded_raw_bytes) {
            template["rootBytes"] = json!(raw);
        }
        if self.use_finder_folder {
            template["useFinderFolder"] = json!(true);
        }
        template
    }

    pub fn from_object(entry: &Value) -> Result<Self, String> {
        let name = entry["name"]
            .as_str()
            .filter(|name| !name.is_empty())
            .ok_or_else(|| {
                tr(
                    "Eine Vorlage braucht einen Namen.",
                    "A template requires a name.",
                )
            })?;
        let pattern = entry["pattern"]
            .as_str()
            .filter(|pattern| !pattern.contains('\0'))
            .ok_or_else(empty_search)?;
        let paths =
            serde_json::from_value::<Vec<String>>(entry["roots"].clone()).map_err(|_| {
                tr(
                    "Suchbereiche der Vorlage fehlen.",
                    "Template search locations are missing.",
                )
            })?;
        let options = SearchConfiguration::parse_options(&entry["options"])?;
        let configuration = SearchConfiguration::from_options(&options)?;
        let roots = template_roots(paths, entry.get("rootBytes"), true)?;
        let use_finder_folder =
            template_finder_scope(entry.get("useFinderFolder"), roots.is_some())?;
        Ok(Self {
            name: name.to_owned(),
            pattern: pattern.to_owned(),
            roots,
            use_finder_folder,
            configuration,
        })
    }
}

pub(crate) fn template_finder_scope(
    value: Option<&Value>,
    fixed_scope: bool,
) -> Result<bool, String> {
    match value {
        None | Some(Value::Bool(false)) => Ok(false),
        Some(Value::Bool(true)) if !fixed_scope => Ok(true),
        _ => Err(tr(
            "Eine Vorlage kann entweder feste Suchbereiche oder den aktuellen Finder-Ordner verwenden.",
            "A template can use either fixed search scopes or the current Finder folder.",
        )
        .into()),
    }
}

fn template_roots(
    paths: Vec<String>,
    raw: Option<&Value>,
    limited: bool,
) -> Result<Option<SearchRoots>, String> {
    let bad_path = tr(
        "Ungültige POSIX-Suchwurzeln der Vorlage.",
        "Invalid POSIX search roots in template.",
    );
    if paths.is_empty() && raw.is_none() {
        return Ok(None);
    }
    let encoded = raw
        .map(|value| serde_json::from_value(value.clone()).map_err(|_| bad_path))
        .transpose()?;
    let roots = SearchRoots::new(paths, encoded, limited).map_err(|error| {
        if error == invalid_root_bytes() {
            bad_path.into()
        } else {
            error
        }
    })?;
    if cfg!(target_os = "macos")
        && roots
            .path_bytes()
            .any(|raw| std::str::from_utf8(raw).is_err())
    {
        return Err(tr(
            "Vorlage enthält nicht als UTF-8 lesbare Linux-Suchwurzeln. Unter Linux öffnen.",
            "Template contains non-UTF-8 Linux search roots. Open it on Linux.",
        )
        .into());
    }
    Ok(Some(roots))
}

const TEMPLATE_MAXIMUM_BYTES: usize = 8 * 1024 * 1024;
const TEMPLATE_VERSION: i64 = 11;

fn query_char(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || b"-._~!$&'()*+,;=:@/?".contains(&byte)
}

fn encode_query_part(text: &str) -> String {
    use std::fmt::Write;
    let mut encoded = String::new();
    for byte in text.bytes() {
        if query_char(byte) && !matches!(byte, b'=' | b'&') {
            encoded.push(char::from(byte));
        } else {
            write!(&mut encoded, "%{byte:02X}").expect("writing to String");
        }
    }
    encoded
}

pub fn encode_template_options(configuration: &SearchConfiguration) -> String {
    configuration
        .options()
        .iter()
        .filter(|option| option.name != "date-reference-time")
        .map(|option| {
            format!(
                "{}={}",
                encode_query_part(&option.name),
                encode_query_part(&option.value)
            )
        })
        .collect::<Vec<_>>()
        .join("&")
}

fn decode_query_part(text: &str) -> Option<String> {
    let mut bytes = text.as_bytes();
    let mut decoded = Vec::with_capacity(bytes.len());
    while let Some((&head, tail)) = bytes.split_first() {
        if head == b'%' {
            let upper = char::from(*tail.first()?).to_digit(16)?;
            let lower = char::from(*tail.get(1)?).to_digit(16)?;
            decoded.push((upper * 16 + lower) as u8);
            bytes = &tail[2..];
        } else {
            decoded.push(head);
            bytes = tail;
        }
    }
    String::from_utf8(decoded).ok()
}

fn template_query(options: &str) -> Result<Vec<(String, Option<String>)>, String> {
    if options.contains('#') {
        return Err(if is_german() {
            format!("Optionen „{options}“ sind keine gültige Query")
        } else {
            format!("Options \"{options}\" are not a valid query")
        });
    }
    if options.is_empty() {
        return Ok(Vec::new());
    }
    // URLComponents kodiert eine von Hand eingegebene Query neu, sobald
    // sie ein unzulässiges Zeichen oder ein nacktes Prozentzeichen enthält.
    let bytes = options.as_bytes();
    let encoded = bytes.iter().enumerate().all(|(index, &byte)| {
        query_char(byte)
            || (byte == b'%'
                && bytes
                    .get(index + 1..index + 3)
                    .is_some_and(|pair| pair.iter().all(u8::is_ascii_hexdigit)))
    });
    let decode = |text: &str| {
        if encoded {
            decode_query_part(text)
        } else {
            Some(text.to_owned())
        }
    };
    Ok(options
        .split('&')
        .map(|item| {
            let (name, value) = item
                .split_once('=')
                .map_or((item, None), |(name, value)| (name, Some(value)));
            (decode(name).unwrap_or_default(), value.and_then(decode))
        })
        .collect())
}

pub fn decode_template_options(query: &str, strict: bool) -> Result<SearchConfiguration, String> {
    let items = template_query(query)?;
    let strict = strict
        || items.iter().any(|(name, _)| {
            ["encoding", "local-only", "ocr", "pdf-ocr", "pptx-ocr"].contains(&name.as_str())
        });
    let count = |key| items.iter().filter(|(name, _)| name == key).count();
    if count("criteria") > 1 {
        return Err(tr(
            "Kriterien dürfen nur einmal übergeben werden.",
            "Criteria may be passed only once.",
        )
        .into());
    }
    if count("date-ranges") > 1 || count("date-reference-time") > 1 {
        return Err(tr(
            "Datumsoptionen dürfen nur einmal vorkommen.",
            "Date options may appear only once.",
        )
        .into());
    }
    let mut options = Vec::new();
    let mut absent = HashSet::new();
    for (name, value) in items {
        if name == "criteria" && value.is_none() {
            return Err(tr(
                "Kriterien überschreiten 65.536 UTF-8-Bytes oder enthalten einen ungültigen Wert.",
                "Criteria exceed 65,536 UTF-8 bytes or contain an invalid value.",
            )
            .into());
        }
        if value.is_none() && strict {
            return Err(invalid_option().into());
        }
        if ["term", "exclude"].contains(&name.as_str()) {
            if let Some(value) = value {
                options.push(SearchOption { name, value });
            }
        } else if !absent.contains(&name) {
            if let Some(value) = value {
                options.push(SearchOption { name, value });
            } else if !options.iter().any(|option| option.name == name) {
                absent.insert(name);
            }
        }
    }
    if let Some(problem) = criteria_transport_problem(&options) {
        return Err(problem);
    }
    if strict {
        check_option_syntax(&options)?;
    }
    Ok(SearchConfiguration::from_validated_options(&options))
}

fn template_version(templates: &[SearchTemplate]) -> i64 {
    let any = |predicate: fn(&SearchConfiguration) -> bool| {
        templates
            .iter()
            .any(|template| predicate(&template.configuration))
    };
    if templates.iter().any(|template| template.use_finder_folder)
        || any(|config| config.fuzzy_name)
    {
        11
    } else if any(|config| config.pptx_ocr) {
        10
    } else if templates.iter().any(|template| {
        template
            .roots
            .as_ref()
            .is_some_and(|roots| roots.raw_bytes.is_some())
    }) {
        9
    } else if any(|config| config.pdf_ocr) {
        8
    } else if any(|config| config.ocr) {
        7
    } else if any(|config| config.local_only) {
        6
    } else if any(SearchConfiguration::requires_finder_metadata) {
        5
    } else if any(SearchConfiguration::requires_date_ranges) {
        4
    } else if templates.iter().any(|template| {
        template
            .roots
            .as_ref()
            .is_some_and(|roots| roots.paths.len() > 1)
    }) {
        3
    } else if any(SearchConfiguration::requires_transport_version2) {
        2
    } else {
        1
    }
}

pub fn encode_templates(templates: &[SearchTemplate]) -> Result<Vec<u8>, String> {
    let version = template_version(templates);
    let mut entries = Vec::new();
    for template in templates {
        if template.name.is_empty() {
            return Err(tr(
                "Eine Vorlage braucht einen Namen.",
                "A template requires a name.",
            )
            .into());
        }
        if template.use_finder_folder && template.roots.is_some() {
            template_finder_scope(Some(&Value::Bool(true)), true)?;
        }
        if let Some(roots) = &template.roots {
            roots.validate(version >= 3)?;
        }
        if let Some(problem) = criteria_transport_problem(&template.configuration.options()) {
            return Err(problem);
        }
        let mut entry = json!({
            "name": template.name, "pattern": template.pattern,
            "options": encode_template_options(&template.configuration)
        });
        if version >= 3 {
            entry["roots"] = json!(template.roots.as_ref().map(|roots| &roots.paths));
        } else {
            entry["root"] = json!(template
                .roots
                .as_ref()
                .and_then(|roots| roots.paths.first()));
        }
        if let Some(raw) = template
            .roots
            .as_ref()
            .and_then(SearchRoots::encoded_raw_bytes)
        {
            entry["rootBytes"] = json!(raw);
        }
        if template.use_finder_folder {
            entry["useFinderFolder"] = json!(true);
        }
        entries.push(entry);
    }
    let data = serde_json::to_vec_pretty(&json!({"version":version, "templates":entries}))
        .map_err(|error| error.to_string())?;
    if data.len() > TEMPLATE_MAXIMUM_BYTES {
        return Err(tr(
            "Vorlagendatei überschreitet 8 MiB.",
            "Template file exceeds 8 MiB.",
        )
        .into());
    }
    Ok(data)
}

fn decode_template_entry(
    entry: &Map<String, Value>,
    version: i64,
    index: usize,
) -> Result<SearchTemplate, String> {
    let root_key = if version >= 3 { "roots" } else { "root" };
    let fields = ["name", "pattern", root_key, "options"];
    let roots = entry.get(root_key);
    let raw = entry.get("rootBytes");
    let pattern = entry.get("pattern").and_then(Value::as_str);
    let query = entry.get("options").and_then(Value::as_str);
    let bad_fields = || {
        if is_german() {
            format!("Vorlage {index} enthält unbekannte oder ungültige Felder.")
        } else {
            format!("Template {index} contains unknown or invalid fields.")
        }
    };
    if version >= 2 {
        if !fields.iter().all(|key| entry.contains_key(*key))
            || !entry.keys().all(|key| {
                fields.contains(&key.as_str())
                    || (version >= 9 && key == "rootBytes")
                    || (version >= 11 && key == "useFinderFolder")
            })
            || pattern.is_none_or(|pattern| pattern.contains('\0'))
            || query.is_none()
        {
            return Err(bad_fields());
        }
        match roots {
            Some(Value::Null) => {}
            Some(Value::String(path))
                if version == 2 && path.starts_with('/') && !path.contains('\0') => {}
            Some(Value::Array(paths)) if version >= 3 && !paths.is_empty() => {}
            _ => return Err(bad_fields()),
        }
    }
    let name = entry
        .get("name")
        .and_then(Value::as_str)
        .filter(|name| !name.is_empty())
        .ok_or_else(|| {
            if is_german() {
                format!("Vorlage {index} hat keinen Namen")
            } else {
                format!("Template {index} has no name")
            }
        })?;
    let configuration =
        decode_template_options(query.unwrap_or_default(), version >= 2).map_err(|error| {
            if is_german() {
                format!("Vorlage {index}: {error}")
            } else {
                format!("Template {index}: {error}")
            }
        })?;
    let incompatible = [
        (
            configuration.fuzzy_name && version < 11,
            tr(
                "Ähnliche Namen benötigen Vorlagenformat 11.",
                "Similar names require template format 11.",
            ),
        ),
        (
            configuration.pptx_ocr && version < 10,
            tr(
                "PPTX-Bild-OCR benötigt Vorlagenformat 10.",
                "PPTX image OCR requires template format 10.",
            ),
        ),
        (
            configuration.pdf_ocr && version < 8,
            tr(
                "PDF-OCR benötigt Vorlagenformat 8.",
                "PDF OCR requires template format 8.",
            ),
        ),
        (
            configuration.ocr && version < 7,
            tr(
                "OCR benötigt Vorlagenformat 7.",
                "OCR requires template format 7.",
            ),
        ),
        (
            configuration.local_only && version < 6,
            tr(
                "Lokale Inhalte benötigen Vorlagenformat 6.",
                "Local content requires template format 6.",
            ),
        ),
        (
            configuration.requires_date_ranges() && version < 4,
            tr(
                "Kalenderbereiche benötigen Vorlagenformat 4.",
                "Calendar ranges require template format 4.",
            ),
        ),
        (
            configuration.requires_finder_metadata() && version < 5,
            tr(
                "Finder-Eigenschaften benötigen Vorlagenformat 5.",
                "Finder properties require template format 5.",
            ),
        ),
        (
            configuration.date_reference_time.is_some(),
            tr(
                "Vorlagen speichern die Datumsfrage ohne Laufzeitpunkt.",
                "Templates store date queries without a reference timestamp.",
            ),
        ),
        (
            configuration.text_encoding != SearchTextEncoding::Utf8 && version < 2,
            tr(
                "Textkodierung benötigt Vorlagenformat 2.",
                "Text encoding requires template format 2.",
            ),
        ),
    ];
    if let Some((_, message)) = incompatible.iter().find(|(error, _)| *error) {
        return Err(if is_german() {
            format!("Vorlage {index}: {message}")
        } else {
            format!("Template {index}: {message}")
        });
    }
    let paths = if version >= 3 {
        roots
            .filter(|value| !value.is_null())
            .map(|value| serde_json::from_value(value.clone()))
            .transpose()
            .map_err(|_| bad_fields())?
            .unwrap_or_default()
    } else {
        roots
            .and_then(Value::as_str)
            .map(|root| vec![root.to_owned()])
            .unwrap_or_default()
    };
    let roots = if version == 1 && raw.is_none() {
        (!paths.is_empty()).then_some(SearchRoots {
            paths,
            raw_bytes: None,
        })
    } else {
        template_roots(paths, raw, version >= 3)?
    };
    let finder = entry.get("useFinderFolder");
    if version < 11 && finder.is_some() {
        return Err(bad_fields());
    }
    let use_finder_folder = template_finder_scope(finder, roots.is_some())?;
    Ok(SearchTemplate {
        name: name.into(),
        pattern: pattern.unwrap_or_default().into(),
        roots,
        use_finder_folder,
        configuration,
    })
}

// Foundation akzeptierte in manuell bearbeiteten Vorlagen Unicode-BOMs
// und abschließende Kommas. Normal geschriebene Dateien sind UTF-8-JSON.
fn template_json_bytes(data: &[u8]) -> Result<std::borrow::Cow<'_, [u8]>, String> {
    use std::borrow::Cow;
    let invalid = tr(
        "Vorlagendatei ist kein gültiges JSON: Ungültige Unicode-Kodierung.",
        "Template file is not valid JSON: invalid Unicode encoding.",
    );
    let (data, width, little_endian) = if let Some(text) = data.strip_prefix(b"\x00\x00\xFE\xFF") {
        (text, 4, false)
    } else if let Some(text) = data.strip_prefix(b"\xFF\xFE\x00\x00") {
        (text, 4, true)
    } else if let Some(text) = data.strip_prefix(b"\xFE\xFF") {
        (text, 2, false)
    } else if let Some(text) = data.strip_prefix(b"\xFF\xFE") {
        (text, 2, true)
    } else {
        return Ok(Cow::Borrowed(
            data.strip_prefix(b"\xEF\xBB\xBF").unwrap_or(data),
        ));
    };
    if !data.len().is_multiple_of(width) {
        return Err(invalid.into());
    }
    let text = if width == 2 {
        let units = data
            .as_chunks::<2>()
            .0
            .iter()
            .copied()
            .map(|bytes| {
                if little_endian {
                    u16::from_le_bytes(bytes)
                } else {
                    u16::from_be_bytes(bytes)
                }
            })
            .collect::<Vec<_>>();
        String::from_utf16(&units).map_err(|_| invalid)?
    } else {
        data.as_chunks::<4>()
            .0
            .iter()
            .copied()
            .map(|bytes| {
                let number = if little_endian {
                    u32::from_le_bytes(bytes)
                } else {
                    u32::from_be_bytes(bytes)
                };
                char::from_u32(number).ok_or(invalid)
            })
            .collect::<Result<String, _>>()?
    };
    Ok(Cow::Owned(text.into_bytes()))
}

fn without_trailing_commas(data: &[u8]) -> Vec<u8> {
    let mut result = data.to_vec();
    let mut in_string = false;
    let mut escaped = false;
    let mut last = 0;
    for (index, &byte) in data.iter().enumerate() {
        if in_string {
            if escaped {
                escaped = false;
            } else if byte == b'\\' {
                escaped = true;
            } else if byte == b'"' {
                in_string = false;
            }
        } else if byte == b'"' {
            in_string = true;
        } else if byte == b','
            && !matches!(last, b'[' | b'{' | b',')
            && data[index + 1..]
                .iter()
                .find(|&&next| !next.is_ascii_whitespace())
                .is_some_and(|next| matches!(next, b']' | b'}'))
        {
            result[index] = b' ';
        }
        if !byte.is_ascii_whitespace() {
            last = byte;
        }
    }
    result
}

struct LegacyTemplateValue(Value);

impl<'de> Deserialize<'de> for LegacyTemplateValue {
    fn deserialize<D: serde::Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        use serde::de::{Error, MapAccess, SeqAccess, Visitor};
        struct ReadValue;
        impl<'de> Visitor<'de> for ReadValue {
            type Value = LegacyTemplateValue;

            fn expecting(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                formatter.write_str("a valid JSON value")
            }

            fn visit_map<A: MapAccess<'de>>(self, mut access: A) -> Result<Self::Value, A::Error> {
                let mut object = Map::new();
                while let Some((name, LegacyTemplateValue(value))) =
                    access.next_entry::<String, LegacyTemplateValue>()?
                {
                    object.entry(name).or_insert(value);
                }
                Ok(LegacyTemplateValue(Value::Object(object)))
            }

            fn visit_seq<A: SeqAccess<'de>>(self, mut access: A) -> Result<Self::Value, A::Error> {
                let mut values = Vec::new();
                while let Some(LegacyTemplateValue(value)) = access.next_element()? {
                    values.push(value);
                }
                Ok(LegacyTemplateValue(Value::Array(values)))
            }

            fn visit_bool<E: Error>(self, value: bool) -> Result<Self::Value, E> {
                Ok(LegacyTemplateValue(value.into()))
            }
            fn visit_i64<E: Error>(self, value: i64) -> Result<Self::Value, E> {
                Ok(LegacyTemplateValue(value.into()))
            }
            fn visit_u64<E: Error>(self, value: u64) -> Result<Self::Value, E> {
                Ok(LegacyTemplateValue(value.into()))
            }
            fn visit_f64<E: Error>(self, value: f64) -> Result<Self::Value, E> {
                Ok(LegacyTemplateValue(value.into()))
            }
            fn visit_str<E: Error>(self, value: &str) -> Result<Self::Value, E> {
                Ok(LegacyTemplateValue(value.into()))
            }
            fn visit_unit<E: Error>(self) -> Result<Self::Value, E> {
                Ok(LegacyTemplateValue(Value::Null))
            }
        }
        deserializer.deserialize_any(ReadValue)
    }
}

pub fn decode_templates(data: &[u8]) -> Result<Vec<SearchTemplate>, String> {
    if data.len() > TEMPLATE_MAXIMUM_BYTES {
        return Err(tr(
            "Vorlagendatei überschreitet 8 MiB.",
            "Template file exceeds 8 MiB.",
        )
        .into());
    }
    let decoding_error = |error| {
        if is_german() {
            format!("Vorlagendatei ist kein gültiges JSON: {error}")
        } else {
            format!("Template file is not valid JSON: {error}")
        }
    };
    let mut data = template_json_bytes(data)?;
    let value = match serde_json::from_slice::<Value>(&data) {
        Ok(value) => value,
        Err(error) => {
            data = std::borrow::Cow::Owned(without_trailing_commas(&data));
            serde_json::from_slice::<Value>(&data).map_err(|_| decoding_error(error))?
        }
    };
    let duplicate_keys = dates::has_duplicate_keys(&data);
    let value = if duplicate_keys {
        // Format 1 verwendete bei wiederholten Feldern ihren ersten Wert.
        serde_json::from_slice::<LegacyTemplateValue>(&data)
            .map_err(decoding_error)?
            .0
    } else {
        value
    };
    let object = value.as_object().ok_or_else(|| {
        tr(
            "Vorlagendatei ist kein JSON-Objekt",
            "Template file is not a JSON object",
        )
    })?;
    let version = dates::integer(&value["version"])
        .filter(|version| *version >= 0)
        .ok_or_else(|| {
            tr(
                "Vorlagendatei nennt keine Formatversion",
                "Template file does not specify a format version",
            )
        })?;
    if !(1..=TEMPLATE_VERSION).contains(&version) {
        return Err(if is_german() {
            format!("Vorlagendatei hat Formatversion {version}, diese App liest Version {TEMPLATE_VERSION}")
        } else {
            format!("Template file has format version {version}, this app reads up to version {TEMPLATE_VERSION}")
        });
    }
    if version >= 2 && duplicate_keys {
        return Err(tr(
            "Vorlagendatei enthält doppelte JSON-Felder.",
            "Template file contains duplicate JSON fields.",
        )
        .into());
    }
    let entries = value["templates"]
        .as_array()
        .and_then(|entries| {
            entries
                .iter()
                .map(Value::as_object)
                .collect::<Option<Vec<_>>>()
        })
        .ok_or_else(|| {
            tr(
                "Vorlagendatei enthält keine Vorlagenliste",
                "Template file does not contain a template list",
            )
        })?;
    if version >= 2
        && object
            .keys()
            .any(|key| !["version", "templates"].contains(&key.as_str()))
    {
        return Err(tr(
            "Vorlagendatei enthält unbekannte Felder.",
            "Template file contains unknown fields.",
        )
        .into());
    }
    entries
        .into_iter()
        .enumerate()
        .map(|(i, entry)| decode_template_entry(entry, version, i + 1))
        .collect()
}

static TEMPLATE_REQUEST_LOCK: Mutex<()> = Mutex::new(());
static TEMPLATE_TEMP_COUNTER: AtomicU64 = AtomicU64::new(0);

pub struct SearchTemplateStore {
    pub file_path: PathBuf,
}

impl SearchTemplateStore {
    pub fn default_path() -> PathBuf {
        let home = std::env::home_dir().unwrap_or_default();
        let support = if cfg!(target_os = "linux") {
            std::env::var_os("XDG_DATA_HOME")
                .filter(|path| Path::new(path).is_absolute())
                .map_or_else(|| home.join(".local/share"), PathBuf::from)
        } else {
            home.join("Library/Application Support")
        };
        support.join("Favenio/search-templates.json")
    }

    pub fn new(file_path: PathBuf) -> Self {
        Self { file_path }
    }

    pub fn load(&self) -> Result<Vec<SearchTemplate>, String> {
        let reading_error = |error| {
            if is_german() {
                format!("Vorlagendatei nicht lesbar: {error}")
            } else {
                format!("Template file cannot be read: {error}")
            }
        };
        let mut file = match OpenOptions::new()
            .read(true)
            .custom_flags(libc::O_NONBLOCK | libc::O_CLOEXEC)
            .open(&self.file_path)
        {
            Ok(file) => file,
            Err(error) if error.kind() == io::ErrorKind::NotFound => return Ok(Vec::new()),
            Err(error) => return Err(reading_error(error)),
        };
        if !file.metadata().map_err(reading_error)?.is_file() {
            return Err(tr(
                "Vorlagendatei muss eine reguläre Datei sein.",
                "Template file must be a regular file.",
            )
            .into());
        }
        let mut data = Vec::new();
        (&mut file)
            .take(TEMPLATE_MAXIMUM_BYTES as u64 + 1)
            .read_to_end(&mut data)
            .map_err(reading_error)?;
        decode_templates(&data)
    }

    pub fn save(&self, templates: &[SearchTemplate]) -> Result<(), String> {
        let data = encode_templates(templates)?;
        self.write(&data).map_err(|error| {
            if is_german() {
                format!("Vorlagendatei nicht schreibbar: {error}")
            } else {
                format!("Template file cannot be written: {error}")
            }
        })
    }

    fn write(&self, data: &[u8]) -> io::Result<()> {
        let folder = self
            .file_path
            .parent()
            .filter(|path| !path.as_os_str().is_empty())
            .unwrap_or(Path::new("."));
        fs::create_dir_all(folder)?;
        let (temp_path, mut file) = Self::open_temporary(folder)?;
        let result = file
            .write_all(data)
            .and_then(|()| file.sync_all())
            .and_then(|()| fs::rename(&temp_path, &self.file_path));
        if result.is_err() {
            let _ = fs::remove_file(temp_path);
        }
        result
    }

    fn open_temporary(folder: &Path) -> io::Result<(PathBuf, File)> {
        loop {
            let counter = TEMPLATE_TEMP_COUNTER.fetch_add(1, Ordering::Relaxed);
            let temp = folder.join(format!(
                ".search-templates-{}-{counter}.tmp",
                std::process::id()
            ));
            match OpenOptions::new()
                .write(true)
                .create_new(true)
                .mode(0o600)
                .open(&temp)
            {
                Ok(file) => return Ok((temp, file)),
                Err(error) if error.kind() == io::ErrorKind::AlreadyExists => continue,
                Err(error) => return Err(error),
            }
        }
    }

    pub fn request(&self, request: &Value) -> Result<Value, String> {
        let _lock = TEMPLATE_REQUEST_LOCK.lock().map_err(|_| {
            tr(
                "Vorlagendatei kann nicht gesperrt werden.",
                "Template file cannot be locked.",
            )
        })?;
        let mut templates = self.load()?;
        let mut changed = false;
        if let (Some(old), Some(name)) = (request["rename"].as_str(), request["newName"].as_str()) {
            let name = name.trim();
            let index = templates.iter().position(|template| template.name == old);
            if name.is_empty()
                || (name != old && templates.iter().any(|template| template.name == name))
                || index.is_none()
            {
                return Err(tr(
                    "Vorlage fehlt, Name ist leer oder bereits vergeben.",
                    "Template is missing, name is empty, or name is already taken.",
                )
                .into());
            }
            templates[index.expect("existing template")].name = name.into();
            changed = true;
        }
        if let Some(name) = request["delete"].as_str() {
            templates.retain(|template| template.name != name);
            changed = true;
        }
        if request.get("name").is_some() {
            let mut template = SearchTemplate::from_object(request)?;
            templates.retain(|existing| existing.name != template.name);
            template.configuration.date_reference_time = None;
            templates.push(template);
            changed = true;
        }
        if changed {
            self.save(&templates)?;
        }
        Ok(
            json!({"ok":true, "templates":templates.iter().map(SearchTemplate::object).collect::<Vec<_>>()}),
        )
    }
}

impl Default for SearchTemplateStore {
    fn default() -> Self {
        Self::new(Self::default_path())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn single_existing_pattern_with_size_keeps_the_selected_roots() {
        let options = [SearchOption::new("min-size", "1")];
        let configuration = SearchConfiguration::from_options(&options).unwrap();
        let roots = SearchRoots::new(vec!["/tmp/test".into()], None, false).unwrap();
        let args = configuration
            .arguments(
                OsStr::new("favenio.py"),
                ".",
                &roots,
                ArgumentFlags::default(),
            )
            .unwrap();
        assert!(args.ends_with(&["--".into(), "".into(), "/tmp/test".into()]));
        assert!(args.iter().any(|arg| arg == "--term=."));
    }

    #[test]
    fn fuzzy_terms_keep_the_selected_roots() {
        let options = [
            SearchOption::new("fuzzy-name", "1"),
            SearchOption::new("term", "materialize"),
        ];
        let configuration = SearchConfiguration::from_options(&options).unwrap();
        let roots = SearchRoots::new(vec!["/tmp/test".into()], None, false).unwrap();
        for pattern in ["", "core"] {
            let args = configuration
                .arguments(
                    OsStr::new("favenio.py"),
                    pattern,
                    &roots,
                    ArgumentFlags::default(),
                )
                .unwrap();
            assert!(args.ends_with(&["--".into(), "".into(), "/tmp/test".into()]));
            assert!(args.iter().any(|arg| arg == "--term=materialize"));
            assert_eq!(
                args.iter().any(|arg| arg == "--term=core"),
                !pattern.is_empty()
            );
        }
    }

    #[test]
    fn fuzzy_name_round_trips_as_an_optional_flag() {
        let options = [SearchOption::new("fuzzy-name", "1")];
        let configuration = SearchConfiguration::from_options(&options).unwrap();
        assert!(configuration.fuzzy_name);
        assert!(configuration.options().contains(&options[0]));
        assert!(!SearchConfiguration::default()
            .options()
            .contains(&options[0]));

        let roots = SearchRoots::new(vec!["/tmp/test".into()], None, false).unwrap();
        let launch_arguments = configuration
            .arguments(
                OsStr::new("favenio.py"),
                "proejkt",
                &roots,
                ArgumentFlags::default(),
            )
            .unwrap();
        assert!(launch_arguments.iter().any(|arg| arg == "--fuzzy-name"));
        assert!(configuration
            .arguments(
                OsStr::new("favenio.py"),
                "",
                &roots,
                ArgumentFlags::default()
            )
            .is_err());
    }
}
