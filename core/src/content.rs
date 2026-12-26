use crate::i18n::{is_german, tr};
use serde_json::{json, Map, Value};
use sha2::{Digest, Sha256};
use std::fs;
use std::os::unix::{ffi::OsStrExt, fs::MetadataExt};
use std::path::Path;

type Object = Map<String, Value>;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ContentSourceGeneration {
    pub device: String,
    pub inode: String,
    pub size: String,
    pub modified_ns: String,
    pub changed_ns: String,
}

impl ContentSourceGeneration {
    pub fn parse(value: &Value) -> Option<Self> {
        let fields = value.as_object()?;
        if fields.len() != 5 {
            return None;
        }
        let uint = |key: &str| {
            let text = fields.get(key)?.as_str()?;
            text.parse::<u64>().ok().map(|_| text.to_owned())
        };
        let timestamp = |key: &str| {
            let text = fields.get(key)?.as_str()?;
            let digits = text.strip_prefix('-').unwrap_or(text);
            (!digits.is_empty() && digits.len() <= 30 && digits.bytes().all(|b| b.is_ascii_digit()))
                .then(|| text.to_owned())
        };
        Some(Self {
            device: uint("device")?,
            inode: uint("inode")?,
            size: uint("size")?,
            modified_ns: timestamp("modifiedNS")?,
            changed_ns: timestamp("changedNS")?,
        })
    }

    pub fn value(&self) -> Value {
        json!({
            "device": self.device, "inode": self.inode, "size": self.size,
            "modifiedNS": self.modified_ns, "changedNS": self.changed_ns
        })
    }

    pub fn current(path: &[u8], local_only: bool) -> Option<Self> {
        if path.is_empty() || path.contains(&0) {
            return None;
        }
        let path = Path::new(std::ffi::OsStr::from_bytes(path));
        let info = source_metadata(path, local_only)?;
        Some(Self::from_stat_facts(
            info.dev(),
            info.ino(),
            info.size(),
            (info.mtime(), info.mtime_nsec()),
            (info.ctime(), info.ctime_nsec()),
        ))
    }

    pub(crate) fn from_stat_facts(
        device: u64,
        inode: u64,
        size: u64,
        modified: (i64, i64),
        changed: (i64, i64),
    ) -> Self {
        let nanos = |(seconds, nanoseconds)| {
            (i128::from(seconds) * 1_000_000_000 + i128::from(nanoseconds)).to_string()
        };
        Self {
            device: device.to_string(),
            inode: inode.to_string(),
            size: size.to_string(),
            modified_ns: nanos(modified),
            changed_ns: nanos(changed),
        }
    }
}

#[cfg(target_os = "macos")]
fn source_metadata(path: &Path, local_only: bool) -> Option<fs::Metadata> {
    const MATERIALIZE_DATALESS_FILES: libc::c_int = 3;
    const THREAD: libc::c_int = 1;
    const OFF: libc::c_int = 1;

    extern "C" {
        fn getiopolicy_np(kind: libc::c_int, scope: libc::c_int) -> libc::c_int;
        fn setiopolicy_np(
            kind: libc::c_int,
            scope: libc::c_int,
            policy: libc::c_int,
        ) -> libc::c_int;
    }

    static SUPPORTS_POLICY: std::sync::OnceLock<bool> = std::sync::OnceLock::new();
    let supports_policy = SUPPORTS_POLICY.get_or_init(|| {
        let mut version = [0u8; 32];
        let mut size = version.len();
        let result = unsafe {
            libc::sysctlbyname(
                c"kern.osproductversion".as_ptr(),
                version.as_mut_ptr().cast(),
                &mut size,
                std::ptr::null_mut(),
                0,
            )
        };
        if result != 0 {
            return true;
        }
        let major = version
            .split(|byte| *byte == b'.' || *byte == 0)
            .next()
            .unwrap_or_default();
        std::str::from_utf8(major)
            .ok()
            .and_then(|text| text.parse::<u32>().ok())
            .is_none_or(|major| major >= 13)
    });
    if !supports_policy {
        return if local_only {
            None
        } else {
            fs::metadata(path).ok()
        };
    }

    // Die Sperre gilt nur für diesen Thread und wird vor der Rückkehr zurückgesetzt.
    unsafe {
        let previous = getiopolicy_np(MATERIALIZE_DATALESS_FILES, THREAD);
        if previous < 0 || setiopolicy_np(MATERIALIZE_DATALESS_FILES, THREAD, OFF) != 0 {
            return None;
        }
        let result = (getiopolicy_np(MATERIALIZE_DATALESS_FILES, THREAD) == OFF)
            .then(|| fs::metadata(path).ok())
            .flatten();
        setiopolicy_np(MATERIALIZE_DATALESS_FILES, THREAD, previous);
        result
    }
}

#[cfg(not(target_os = "macos"))]
fn source_metadata(path: &Path, local_only: bool) -> Option<fs::Metadata> {
    if local_only {
        return None;
    }
    fs::metadata(path).ok()
}

const TEXT_ENCODINGS: &[&str] = &[
    "utf-8",
    "auto",
    "utf-16-le",
    "utf-16-be",
    "windows-1252",
    "iso-8859-1",
    "mac-roman",
];

pub fn document_reader(encoding: &str) -> Option<&'static str> {
    Some(match encoding {
        "pdfkit-text-v1" => "pdfkit-v1",
        "docx-text-v1" => "docx-v1",
        "odt-text-v1" => "odt-v1",
        "epub-text-v1" => "epub-v1",
        "xlsx-text-v1" => "xlsx-v1",
        "pptx-text-v1" => "pptx-v1",
        "vision-ocr-text-v1" => "vision-image-v1",
        "pdfkit-vision-text-v1" => "pdfkit-vision-v1",
        "poppler-text-v1" => "poppler-v1",
        "tesseract-ocr-text-v1" => "tesseract-image-v1",
        "poppler-tesseract-text-v1" => "poppler-tesseract-v1",
        "pptx-vision-text-v1" => "pptx-vision-v1",
        "pptx-tesseract-text-v1" => "pptx-tesseract-v1",
        _ => return None,
    })
}

fn known_document_reader(name: &str) -> bool {
    matches!(
        name,
        "pdfkit-v1"
            | "docx-v1"
            | "odt-v1"
            | "epub-v1"
            | "xlsx-v1"
            | "pptx-v1"
            | "vision-image-v1"
            | "pdfkit-vision-v1"
            | "poppler-v1"
            | "tesseract-image-v1"
            | "poppler-tesseract-v1"
            | "pptx-vision-v1"
            | "pptx-tesseract-v1"
    )
}

fn bounded_integer(raw: Option<&Value>, maximum: u64) -> Option<u64> {
    let number = raw?.as_f64()?;
    (number >= 0.0 && number < i64::MAX as f64 && number <= maximum as f64 && number.fract() == 0.0)
        .then_some(number as u64)
}

fn integer(raw: Option<&Value>) -> Option<u64> {
    bounded_integer(raw, 1_000_000_000)
}

fn positive(fields: &Object, key: &str, maximum: u64) -> Option<u64> {
    bounded_integer(fields.get(key), maximum).filter(|n| *n > 0)
}

fn string<'a>(fields: &'a Object, key: &str) -> Option<&'a str> {
    fields.get(key)?.as_str()
}

fn uppercase_hex_sha256(text: &str) -> bool {
    text.len() == 64
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn copy(fields: &Object, names: &[&str]) -> Object {
    names
        .iter()
        .filter_map(|key| Some(((*key).to_owned(), fields.get(*key)?.clone())))
        .collect()
}

fn has_any(fields: &Object, names: &[&str]) -> bool {
    names.iter().any(|key| fields.contains_key(*key))
}

fn part_name(fields: &Object) -> Option<&str> {
    let part = string(fields, "part")?;
    if part.chars().count() > 256
        || part.contains(['\\', '\0'])
        || part
            .split('/')
            .any(|component| matches!(component, "" | "." | ".."))
    {
        return None;
    }
    Some(part)
}

fn valid_cell_address(address: &str) -> bool {
    let letters = address.bytes().take_while(u8::is_ascii_uppercase).count();
    if !(1..=3).contains(&letters) || !(2..=10).contains(&address.len()) {
        return false;
    }
    let (column, row) = address.split_at(letters);
    !row.is_empty()
        && !row.starts_with('0')
        && row.bytes().all(|b| b.is_ascii_digit())
        && row.parse::<u32>().is_ok_and(|value| value <= 1_048_576)
        && column
            .bytes()
            .fold(0u32, |value, b| value * 26 + u32::from(b - b'A' + 1))
            <= 16_384
}

fn slide_object(fields: &Object) -> Option<(&str, u64, &str)> {
    let part = part_name(fields)?;
    let slide = positive(fields, "slide", 64)?;
    let identifier = string(fields, "objectID")?;
    if identifier.len() > 10
        || !identifier
            .parse::<u32>()
            .is_ok_and(|n| n.to_string() == identifier)
    {
        return None;
    }
    Some((part, slide, identifier))
}

fn ocr_block(fields: &Object) -> Option<(u64, f64, [f64; 4])> {
    let block = positive(fields, "block", 4096)?;
    let confidence = fields.get("confidence")?.as_f64()?;
    let region = fields.get("region")?.as_array()?;
    if !(0.5..=1.0).contains(&confidence) || region.len() != 4 {
        return None;
    }
    let [x, y, width, height] = [
        region[0].as_f64()?,
        region[1].as_f64()?,
        region[2].as_f64()?,
        region[3].as_f64()?,
    ];
    if [x, y, width, height]
        .iter()
        .all(|n| (0.0..=1.0).contains(n))
        && width > 0.0
        && height > 0.0
        && x + width <= 1.000001
        && y + height <= 1.000001
    {
        Some((block, confidence, [x, y, width, height]))
    } else {
        None
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct DocumentPosition {
    pub value: Value,
    pub title: String,
    pub reader: &'static str,
}

impl DocumentPosition {
    pub fn parse(raw: &Value) -> Option<Self> {
        let fields = raw.as_object()?;
        let kind = string(fields, "kind")?;
        let line = positive(fields, "line", 1_000_000_000)?;
        let (default_reader, override_binding) = match kind {
            "pdfPage" => ("pdfkit-v1", Some(("poppler-v1", true))),
            "pdfTextPage" | "pdfOCR" => ("pdfkit-vision-v1", Some(("poppler-tesseract-v1", true))),
            "imageOCR" => ("vision-image-v1", Some(("tesseract-image-v1", true))),
            "docxParagraph" => ("docx-v1", None),
            "odtParagraph" => ("odt-v1", None),
            "epubParagraph" => ("epub-v1", None),
            "xlsxCell" => ("xlsx-v1", None),
            "pptxParagraph" => ("pptx-v1", Some(("pptx-tesseract-v1", false))),
            "pptxOCR" => ("pptx-vision-v1", Some(("pptx-tesseract-v1", true))),
            _ => return None,
        };
        let mut value = json!({"kind": kind, "line": line});
        let mut base_keys = 2;
        let reader = if let Some(name) = fields.get("reader") {
            let name = name.as_str()?;
            let (reader, needs_fingerprint) =
                if name == "pptx-vision-v1" && matches!(kind, "pptxParagraph" | "pptxOCR") {
                    ("pptx-vision-v1", false)
                } else {
                    override_binding.filter(|(allowed, _)| *allowed == name)?
                };
            let fingerprint = fields.get("readerFingerprint");
            if needs_fingerprint {
                let fingerprint = fingerprint?
                    .as_str()
                    .filter(|text| uppercase_hex_sha256(text))?;
                value["readerFingerprint"] = json!(fingerprint);
                base_keys += 1;
            } else if fingerprint.is_some() {
                return None;
            }
            value["reader"] = json!(reader);
            base_keys += 1;
            reader
        } else {
            default_reader
        };

        let placement = [
            "block",
            "confidence",
            "region",
            "slide",
            "objectID",
            "objectKind",
            "row",
            "column",
        ];
        let cell_keys = ["sheet", "sheetIndex", "cell", "valueKind"];
        let title = match kind {
            "pdfPage" | "pdfTextPage" | "pdfOCR" | "imageOCR" | "pptxOCR" => {
                let mut title = String::new();
                if kind == "pdfPage" {
                    if has_any(fields, &placement) {
                        return None;
                    }
                    let page = positive(fields, "page", 512)?;
                    value["page"] = json!(page);
                    title = if is_german() {
                        format!("Seite {page}")
                    } else {
                        format!("Page {page}")
                    };
                } else if matches!(kind, "pdfTextPage" | "pdfOCR") {
                    let page = positive(fields, "page", 128)?;
                    value["page"] = json!(page);
                    base_keys += 1;
                    title = if is_german() {
                        format!("Seite {page} · ")
                    } else {
                        format!("Page {page} · ")
                    };
                    if kind == "pdfTextPage" {
                        title.push_str(tr("Textebene", "Text layer"));
                    }
                } else if kind == "pptxOCR" {
                    let (part, slide, id) = slide_object(fields)?;
                    if string(fields, "objectKind")? != "picture" {
                        return None;
                    }
                    value["part"] = json!(part);
                    value["slide"] = json!(slide);
                    value["objectID"] = json!(id);
                    value["objectKind"] = json!("picture");
                    base_keys += 4;
                    title = if is_german() {
                        format!("Folie {slide} · Bild {id} · ")
                    } else {
                        format!("Slide {slide} · Image {id} · ")
                    };
                }
                if matches!(kind, "pdfOCR" | "imageOCR" | "pptxOCR") {
                    let (block, confidence, region) = ocr_block(fields)?;
                    value["block"] = json!(block);
                    value["confidence"] = json!(confidence);
                    value["region"] = json!(region);
                    base_keys += 3;
                    title.push_str(&if is_german() {
                        format!("OCR · Bereich {block} (ca.)")
                    } else {
                        format!("OCR · Region {block} (approx.)")
                    });
                }
                if kind != "pdfPage" && fields.len() != base_keys {
                    return None;
                }
                title
            }
            "xlsxCell" => {
                if has_any(fields, &placement)
                    || has_any(fields, &["paragraph", "chapter", "partKind"])
                {
                    return None;
                }
                let part = part_name(fields)?;
                let sheet = string(fields, "sheet")?;
                let sheet_index = positive(fields, "sheetIndex", 64)?;
                let address = string(fields, "cell")?;
                if sheet.is_empty()
                    || sheet.chars().count() > 256
                    || sheet.contains('\0')
                    || !valid_cell_address(address)
                {
                    return None;
                }
                let value_kind = string(fields, "valueKind")?;
                let label = match value_kind {
                    "text" => tr("Text", "Text"),
                    "number" => tr("Zahl, unformatiert", "Number, unformatted"),
                    "boolean" => tr("Wahrheitswert", "Boolean"),
                    "date" => tr("ISO-Datum", "ISO date"),
                    "cachedString" => tr(
                        "gespeichertes Formelergebnis: Text",
                        "cached formula result: text",
                    ),
                    "cachedNumber" => tr(
                        "gespeichertes Formelergebnis: Zahl, unformatiert",
                        "cached formula result: number, unformatted",
                    ),
                    "cachedBoolean" => tr(
                        "gespeichertes Formelergebnis: Wahrheitswert",
                        "cached formula result: boolean",
                    ),
                    "cachedDate" => tr(
                        "gespeichertes Formelergebnis: ISO-Datum",
                        "cached formula result: ISO date",
                    ),
                    _ => return None,
                };
                value["part"] = json!(part);
                value["sheet"] = json!(sheet);
                value["sheetIndex"] = json!(sheet_index);
                value["cell"] = json!(address);
                value["valueKind"] = json!(value_kind);
                if is_german() {
                    format!("Blatt {sheet_index} „{sheet}“ · Zelle {address} · {label}")
                } else {
                    format!("Sheet {sheet_index} \"{sheet}\" · Cell {address} · {label}")
                }
            }
            "pptxParagraph" => {
                if has_any(fields, &cell_keys)
                    || has_any(
                        fields,
                        &[
                            "block",
                            "confidence",
                            "region",
                            "partKind",
                            "chapter",
                            "page",
                        ],
                    )
                {
                    return None;
                }
                let paragraph = positive(fields, "paragraph", 32768)?;
                let (part, slide, id) = slide_object(fields)?;
                let object_kind = string(fields, "objectKind")?;
                let object_title = match object_kind {
                    "shape" if !has_any(fields, &["row", "column"]) => {
                        if is_german() {
                            format!("Objekt {id}")
                        } else {
                            format!("Object {id}")
                        }
                    }
                    "table" => {
                        let row = positive(fields, "row", 131072)?;
                        let column = positive(fields, "column", 131072)?;
                        value["row"] = json!(row);
                        value["column"] = json!(column);
                        if is_german() {
                            format!("Tabelle {id} · Zelle {row},{column}")
                        } else {
                            format!("Table {id} · Cell {row},{column}")
                        }
                    }
                    _ => return None,
                };
                value["part"] = json!(part);
                value["slide"] = json!(slide);
                value["objectID"] = json!(id);
                value["objectKind"] = json!(object_kind);
                value["paragraph"] = json!(paragraph);
                if is_german() {
                    format!("Folie {slide} · {object_title} · Absatz {paragraph}")
                } else {
                    format!("Slide {slide} · {object_title} · Paragraph {paragraph}")
                }
            }
            _ => {
                if has_any(fields, &placement) || has_any(fields, &cell_keys) {
                    return None;
                }
                let part = part_name(fields)?;
                let paragraph = positive(fields, "paragraph", 32768)?;
                value["part"] = json!(part);
                value["paragraph"] = json!(paragraph);
                let label = match kind {
                    "docxParagraph" if !fields.contains_key("chapter") => {
                        let role = string(fields, "partKind")?;
                        value["partKind"] = json!(role);
                        let label = match role {
                            "document" => tr("Haupttext", "Body"),
                            "header" => tr("Kopfzeile", "Header"),
                            "footer" => tr("Fußzeile", "Footer"),
                            "footnote" => tr("Fußnote", "Footnote"),
                            "endnote" => tr("Endnote", "Endnote"),
                            _ => return None,
                        };
                        if role == "document" {
                            label.to_owned()
                        } else {
                            format!("{label} ({part})")
                        }
                    }
                    "odtParagraph"
                        if part == "content.xml" && !has_any(fields, &["partKind", "chapter"]) =>
                    {
                        tr("ODT-Haupttext", "ODT body").to_owned()
                    }
                    "epubParagraph" if !fields.contains_key("partKind") => {
                        let chapter = positive(fields, "chapter", 4096)?;
                        value["chapter"] = json!(chapter);
                        if is_german() {
                            format!("Kapitel {chapter} ({part})")
                        } else {
                            format!("Chapter {chapter} ({part})")
                        }
                    }
                    _ => return None,
                };
                if is_german() {
                    format!("{label} · Absatz {paragraph}")
                } else {
                    format!("{label} · Paragraph {paragraph}")
                }
            }
        };
        Some(Self {
            value,
            title: if is_german() {
                format!("{title} · Zeile {line}")
            } else {
                format!("{title} · Line {line}")
            },
            reader,
        })
    }
}

fn sha256_matches(text: &str, hash: Option<&str>) -> bool {
    hash.is_some_and(|hash| {
        uppercase_hex_sha256(hash) && format!("{:x}", Sha256::digest(text.as_bytes())) == hash
    })
}

fn parse_query(raw: &Value) -> Option<Value> {
    let fields = raw.as_object()?;
    let pattern = string(fields, "pattern")?;
    if pattern.is_empty() || pattern.chars().count() > 65536 {
        return None;
    }
    let flags = ["regex", "caseSensitive", "exact", "literalWildcards"];
    for key in flags {
        fields.get(key)?.as_bool()?;
    }
    if let Some(encoding) = fields.get("encoding") {
        if !TEXT_ENCODINGS.contains(&encoding.as_str()?) {
            return None;
        }
    }
    if let Some(reader) = fields.get("documentReader") {
        if !known_document_reader(reader.as_str()?) {
            return None;
        }
    }
    let mut result = copy(fields, &flags);
    result.extend(copy(fields, &["pattern", "encoding", "documentReader"]));
    Some(Value::Object(result))
}

fn parse_archive_limits(raw: &Value) -> Option<Value> {
    let fields = raw.as_object()?;
    let member = positive(fields, "memberBytes", i64::MAX as u64)?;
    let total = positive(fields, "totalBytes", i64::MAX as u64)?;
    let ratio = fields.get("ratio")?.as_f64()?;
    if ratio <= 0.0 {
        return None;
    }
    Some(json!({"memberBytes": member, "totalBytes": total, "ratio": ratio}))
}

fn parse_navigation(raw: &Value, reader: Option<&str>) -> Option<Value> {
    let fields = raw.as_object()?;
    let index = bounded_integer(fields.get("queryIndex"), 31)?;
    let occurrence = bounded_integer(fields.get("occurrence"), 1_000_000)?;
    let reason = string(fields, "reason")?;
    if !matches!(
        reason,
        "ready" | "end" | "positionLimit" | "readLimit" | "sourceChanged" | "documentUnavailable"
    ) {
        return None;
    }
    let read_bytes = match fields.get("readBytes") {
        Some(raw) => bounded_integer(Some(raw), 64 * 1024 * 1024)?,
        None => 0,
    };
    let lines = fields.get("contextLines")?.as_array()?;
    if lines.len() > 6 {
        return None;
    }
    let mut output = Vec::with_capacity(lines.len());
    for line in lines {
        let fields = line.as_object()?;
        let number = positive(fields, "line", 1_000_000_000)?;
        let text = string(fields, "text")?;
        if text.chars().count() > 256 || !sha256_matches(text, string(fields, "excerptSHA256")) {
            return None;
        }
        let truncated = fields.get("truncated")?.as_bool()?;
        let position = optional(fields, "documentPosition", DocumentPosition::parse)?;
        if reader.is_some() && position.as_ref().map(|position| position.reader) != reader {
            return None;
        }
        let mut value = json!({"line": number, "text": text, "truncated": truncated, "excerptSHA256": fields["excerptSHA256"]});
        if let Some(position) = position {
            value["documentPosition"] = position.value;
        }
        output.push(value);
    }
    if let Some(message) = fields.get("documentMessage") {
        if message.as_str()?.chars().count() > 256 {
            return None;
        }
    }
    if let Some(reason) = fields.get("documentReason") {
        let reason = reason.as_str()?;
        if reason.len() > 64
            || !["document", "ocr", "archive"]
                .iter()
                .any(|prefix| reason.starts_with(prefix))
        {
            return None;
        }
    }
    let mut result = copy(fields, &["documentReason", "documentMessage"]);
    result.extend(Map::from_iter([
        ("queryIndex".to_owned(), json!(index)),
        ("occurrence".to_owned(), json!(occurrence)),
        ("reason".to_owned(), json!(reason)),
        ("contextLines".to_owned(), json!(output)),
        ("readBytes".to_owned(), json!(read_bytes)),
    ]));
    Some(Value::Object(result))
}

pub(crate) fn optional<T>(
    fields: &Object,
    key: &str,
    parse: impl FnOnce(&Value) -> Option<T>,
) -> Option<Option<T>> {
    match fields.get(key) {
        Some(raw) => Some(Some(parse(raw)?)),
        None => Some(None),
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ContentSnippet {
    pub value: Value,
    pub position: Option<DocumentPosition>,
    utf16_count: usize,
}

impl ContentSnippet {
    fn parse(raw: &Value) -> Option<Self> {
        let fields = raw.as_object()?;
        let line = positive(fields, "line", 1_000_000_000)?;
        let text = string(fields, "text")?;
        let label = string(fields, "label")?;
        let binding = string(fields, "positionBinding")?;
        if text.chars().count() > 256
            || label.chars().count() > 128
            || !matches!(binding, "excerptUTF16" | "unavailable" | "invalidDecoding")
            || !sha256_matches(text, string(fields, "excerptSHA256"))
        {
            return None;
        }
        let flags = ["prefixTruncated", "suffixTruncated", "matchTruncated"];
        for key in flags {
            if let Some(flag) = fields.get(key) {
                flag.as_bool()?;
            }
        }
        let term = integer(fields.get("termIndex"));
        let criterion = string(fields, "criterionID");
        if term.is_some() == criterion.is_some()
            || term == Some(0)
            || criterion.is_some_and(|id| id.is_empty() || id.len() > 256)
        {
            return None;
        }
        let units: Vec<_> = text.encode_utf16().collect();
        let mut value = json!({
            "line": line, "text": text, "label": label, "positionBinding": binding,
            "excerptSHA256": fields["excerptSHA256"],
            "prefixTruncated": fields.get("prefixTruncated").and_then(Value::as_bool).unwrap_or(false),
            "suffixTruncated": fields.get("suffixTruncated").and_then(Value::as_bool).unwrap_or(false)
        });
        if fields.get("matchTruncated").and_then(Value::as_bool) == Some(true) {
            value["matchTruncated"] = json!(true);
        }
        if let Some(term) = term {
            value["termIndex"] = json!(term);
        }
        if let Some(criterion) = criterion {
            value["criterionID"] = json!(criterion);
        }
        if binding == "excerptUTF16" {
            let location = bounded_integer(fields.get("location"), units.len() as u64)? as usize;
            let length =
                bounded_integer(fields.get("length"), (units.len() - location) as u64)? as usize;
            if [location, location + length].iter().any(|point| {
                *point > 0
                    && units
                        .get(*point)
                        .is_some_and(|unit| (0xDC00..=0xDFFF).contains(unit))
            }) {
                return None;
            }
            value["location"] = json!(location);
            value["length"] = json!(length);
        } else if has_any(fields, &["location", "length"]) {
            return None;
        }
        let position = optional(fields, "documentPosition", DocumentPosition::parse)?;
        if let Some(position) = &position {
            value["documentPosition"] = position.value.clone();
        }
        if let Some(query) = optional(fields, "query", parse_query)? {
            value["query"] = query;
        }
        Some(Self {
            value,
            position,
            utf16_count: units.len(),
        })
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct ContentPreview {
    pub status: String,
    pub generation: Option<ContentSourceGeneration>,
    pub snippets: Vec<ContentSnippet>,
    pub value: Value,
}

impl ContentPreview {
    pub fn parse(raw: &Value, encoding: Option<&str>) -> Self {
        Self::parse_valid(raw, encoding).unwrap_or_else(|| Self {
            status: "invalid".to_owned(),
            generation: None,
            snippets: Vec::new(),
            value: json!({"schemaVersion": 1, "status": "invalid", "snippets": [], "omitted": 0}),
        })
    }

    fn parse_valid(raw: &Value, content_encoding: Option<&str>) -> Option<Self> {
        let fields = raw.as_object()?;
        if integer(fields.get("schemaVersion")) != Some(1) {
            return None;
        }
        let status = string(fields, "status")?;
        if !matches!(
            status,
            "ready" | "noContentEvidence" | "sourceChanged" | "budgetExceeded"
        ) {
            return None;
        }
        let values = fields.get("snippets")?.as_array()?;
        if values.len() > 32 {
            return None;
        }
        let omitted = if status == "budgetExceeded" {
            if fields.contains_key("omitted") && integer(fields.get("omitted")) != Some(0) {
                return None;
            }
            None
        } else {
            Some(integer(fields.get("omitted"))?)
        };
        let snippets: Vec<_> = values
            .iter()
            .map(ContentSnippet::parse)
            .collect::<Option<_>>()?;
        if snippets
            .iter()
            .map(|snippet| snippet.utf16_count)
            .sum::<usize>()
            > 4096
        {
            return None;
        }
        let generation = fields
            .get("sourceGeneration")
            .and_then(ContentSourceGeneration::parse);
        let encoding = string(fields, "contentEncoding");
        let reader = encoding.and_then(document_reader);
        if status == "ready" {
            if generation.is_none() || encoding != content_encoding || snippets.is_empty() {
                return None;
            }
            let encoding = encoding?;
            if encoding == "auto" || (reader.is_none() && !TEXT_ENCODINGS.contains(&encoding)) {
                return None;
            }
            for snippet in &snippets {
                if snippet.position.as_ref().map(|position| position.reader) != reader {
                    return None;
                }
                if let Some(query) = snippet.value.get("query") {
                    if query.get("documentReader").and_then(Value::as_str) != reader {
                        return None;
                    }
                }
            }
        } else if !snippets.is_empty() {
            return None;
        }
        let archive_limits = optional(fields, "archiveLimits", parse_archive_limits)?;
        let navigation = optional(fields, "navigation", |raw| parse_navigation(raw, reader))?;
        let mut value = json!({
            "schemaVersion": 1, "status": status,
            "snippets": snippets.iter().map(|snippet| &snippet.value).collect::<Vec<_>>()
        });
        if let Some(count) = omitted {
            value["omitted"] = json!(count);
        }
        if let Some(encoding) = encoding {
            value["contentEncoding"] = json!(encoding);
        }
        if let Some(generation) = &generation {
            value["sourceGeneration"] = generation.value();
        }
        if let Some(limits) = archive_limits {
            if navigation.is_some()
                || generation.is_some()
                || encoding.is_some()
                || omitted.unwrap_or(0) != 0
            {
                value["archiveLimits"] = limits;
            }
        }
        if let Some(navigation) = navigation {
            value["navigation"] = navigation;
        }
        Some(Self {
            status: status.to_owned(),
            generation,
            snippets,
            value,
        })
    }

    pub fn projection(&self) -> Value {
        let mut value = self.value.clone();
        let snippets = value["snippets"].as_array_mut().expect("validated preview");
        for (snippet, display) in self.snippets.iter().zip(snippets) {
            if let Some(position) = &snippet.position {
                display["positionTitle"] = json!(position.title);
            }
        }
        value
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn generation() -> Value {
        json!({"device":"1","inode":"2","size":"3","modifiedNS":"0","changedNS":"-1"})
    }

    #[test]
    fn document_positions_bind_readers_and_limit_source_addresses() {
        let mut position = json!({
            "kind":"pdfPage","line":1,"page":1,"reader":"poppler-v1",
            "readerFingerprint":"a".repeat(64),"unusedLegacyField":true
        });
        let parsed = DocumentPosition::parse(&position).unwrap();
        assert_eq!(parsed.reader, "poppler-v1");
        assert_eq!(parsed.title, tr("Seite 1 · Zeile 1", "Page 1 · Line 1"));
        assert!(parsed.value.get("unusedLegacyField").is_none());
        position["readerFingerprint"] = json!("A".repeat(64));
        assert!(DocumentPosition::parse(&position).is_none());
        let mut cell = json!({
            "kind":"xlsxCell","line":1,"part":"xl/worksheets/s.xml","sheet":"\u{feff}Büro",
            "sheetIndex":1,"cell":"XFD1048576","valueKind":"cachedNumber"
        });
        assert!(DocumentPosition::parse(&cell)
            .unwrap()
            .title
            .contains("\u{feff}Büro"));
        cell["cell"] = json!("XFE1048576");
        assert!(DocumentPosition::parse(&cell).is_none());
        cell["cell"] = json!("A1");
        cell["part"] = json!("xl/../sheet.xml");
        assert!(DocumentPosition::parse(&cell).is_none());
    }

    #[test]
    fn preview_validates_excerpt_and_utf16_ranges() {
        let text = "\u{feff}😀 Fu\u{308}r";
        let mut preview = json!({
            "schemaVersion":1,"status":"ready","sourceGeneration":generation(),"contentEncoding":"utf-8",
            "snippets":[{
                "line":1,"label":"a","text":text,"termIndex":1,"positionBinding":"excerptUTF16",
                "excerptSHA256":format!("{:x}", Sha256::digest(text.as_bytes())), "location":1,"length":2
            }],
            "omitted":0
        });
        let parsed = ContentPreview::parse(&preview, Some("utf-8"));
        assert_eq!(parsed.status, "ready");
        assert_eq!(parsed.projection()["snippets"][0]["text"], text);
        assert_eq!(parsed.value["snippets"][0]["prefixTruncated"], false);
        preview["snippets"][0]["length"] = json!(1);
        assert_eq!(
            ContentPreview::parse(&preview, Some("utf-8")).status,
            "invalid"
        );
        preview["snippets"][0]["length"] = json!(2);
        preview["snippets"][0]["text"] = json!("changed");
        assert_eq!(
            ContentPreview::parse(&preview, Some("utf-8")).status,
            "invalid"
        );
        assert_eq!(
            ContentPreview::parse(
                &json!({"schemaVersion":1,"status":"budgetExceeded","snippets":[],"omitted":0}),
                None
            )
            .value,
            json!({"schemaVersion":1,"status":"budgetExceeded","snippets":[]})
        );
    }
}
