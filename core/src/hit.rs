use crate::content::{
    document_reader, optional, ContentPreview, ContentSourceGeneration, DocumentPosition,
};
use crate::i18n::{is_german, tr};
use base64::engine::general_purpose::{GeneralPurpose, GeneralPurposeConfig, STANDARD};
use base64::{alphabet, Engine};
use serde::de::{self, MapAccess, SeqAccess, Visitor};
use serde::{Deserialize, Serialize};
use serde_json::{json, value::RawValue, Map, Value};
use std::cmp::Ordering;
use std::collections::{HashMap, HashSet};
use std::ffi::OsStr;
use std::fmt;
use std::hash::{Hash, Hasher};
use std::os::unix::ffi::OsStrExt;

type Object = Map<String, Value>;

pub fn display_posix_path(bytes: &[u8]) -> std::borrow::Cow<'_, str> {
    if let Ok(text) = str::from_utf8(bytes) {
        return text.into();
    }
    // Python nutzt surrogateescape für POSIX-Pfade und ersetzt jedes dieser
    // Bytes einzeln, auch am Ende einer abgebrochenen UTF-8-Sequenz.
    let mut text = String::with_capacity(bytes.len());
    let mut rest = bytes;
    loop {
        match str::from_utf8(rest) {
            Ok(valid) => {
                text.push_str(valid);
                return text.into();
            }
            Err(error) => {
                let (valid, invalid) = rest.split_at(error.valid_up_to());
                text.push_str(str::from_utf8(valid).expect("validated UTF-8 prefix"));
                let count = error.error_len().unwrap_or(invalid.len());
                for _ in 0..count {
                    text.push('\u{fffd}');
                }
                rest = &invalid[count..];
            }
        }
    }
}

pub fn display_os_path(path: &OsStr) -> std::borrow::Cow<'_, str> {
    display_posix_path(path.as_bytes())
}

const ARCHIVE_BASE64: GeneralPurpose = GeneralPurpose::new(
    &alphabet::STANDARD,
    GeneralPurposeConfig::new().with_decode_allow_trailing_bits(true),
);

#[derive(Clone, Debug)]
pub struct HitIdentity {
    pub filesystem_path: String,
    pub archive_members: Vec<String>,
    pub archive_member_bytes: Vec<String>,
    pub filesystem_path_bytes: Option<Vec<u8>>,
}

impl HitIdentity {
    pub fn from_value(raw: &Value) -> Option<Self> {
        let fields = raw.as_object()?;
        let keys = [
            "filesystemPath",
            "archiveMembers",
            "archiveMemberBytes",
            "filesystemPathBytes",
        ];
        if fields.keys().any(|key| !keys.contains(&key.as_str())) {
            return None;
        }
        let filesystem_path = valid_path(fields.get("filesystemPath")?.as_str()?)?.to_owned();
        let archive_members = strings(fields.get("archiveMembers")?)?;
        let archive_member_bytes = strings(fields.get("archiveMemberBytes")?)?;
        if !archive_member_bytes.is_empty()
            && (archive_member_bytes.len() != archive_members.len()
                || archive_member_bytes
                    .iter()
                    .any(|member| ARCHIVE_BASE64.decode(member).is_err()))
        {
            return None;
        }
        let filesystem_path_bytes = optional(fields, "filesystemPathBytes", |raw| {
            decode_path(raw.as_str()?, &filesystem_path).filter(|bytes| bytes.starts_with(b"/"))
        })?;
        Some(Self {
            filesystem_path,
            archive_members,
            archive_member_bytes,
            filesystem_path_bytes,
        })
    }

    pub fn filesystem_path_data(&self) -> &[u8] {
        self.filesystem_path_bytes
            .as_deref()
            .unwrap_or(self.filesystem_path.as_bytes())
    }

    pub fn archive_member_data(&self, index: usize) -> std::borrow::Cow<'_, [u8]> {
        archive_member_data(
            &self.archive_members[index],
            self.archive_member_bytes.get(index).map(String::as_str),
        )
    }

    pub fn id(&self) -> String {
        let fields = json!([
            STANDARD.encode(self.filesystem_path_data()),
            self.archive_members,
            self.archive_member_bytes
        ]);
        STANDARD.encode(fields.to_string())
    }

    pub fn object(&self) -> Value {
        let mut result = json!({
            "filesystemPath": self.filesystem_path, "archiveMembers": self.archive_members,
            "archiveMemberBytes": self.archive_member_bytes
        });
        if let Some(bytes) = &self.filesystem_path_bytes {
            result["filesystemPathBytes"] = json!(STANDARD.encode(bytes));
        }
        result
    }
}

fn archive_member_data<'a>(display: &'a str, encoded: Option<&str>) -> std::borrow::Cow<'a, [u8]> {
    encoded
        .and_then(|raw| ARCHIVE_BASE64.decode(raw).ok())
        .map(std::borrow::Cow::Owned)
        .unwrap_or_else(|| std::borrow::Cow::Borrowed(display.as_bytes()))
}

impl PartialEq for HitIdentity {
    fn eq(&self, other: &Self) -> bool {
        self.filesystem_path_data() == other.filesystem_path_data()
            && self.archive_members == other.archive_members
            && self.archive_member_bytes == other.archive_member_bytes
    }
}

impl Eq for HitIdentity {}

impl Hash for HitIdentity {
    fn hash<H: Hasher>(&self, state: &mut H) {
        self.filesystem_path_data().hash(state);
        self.archive_members.hash(state);
        self.archive_member_bytes.hash(state);
    }
}

fn valid_path(path: &str) -> Option<&str> {
    (!path.is_empty() && !path.contains('\0')).then_some(path)
}

fn decode_path(encoded: &str, visible: &str) -> Option<Vec<u8>> {
    let bytes = STANDARD.decode(encoded).ok()?;
    if bytes.is_empty()
        || bytes.contains(&0)
        || STANDARD.encode(&bytes) != encoded
        || display_posix_path(&bytes) != visible
    {
        return None;
    }
    Some(bytes)
}

fn strings(value: &Value) -> Option<Vec<String>> {
    value
        .as_array()?
        .iter()
        .map(|item| item.as_str().map(str::to_owned))
        .collect()
}

fn text(fields: &Object, name: &str) -> Option<String> {
    fields.get(name)?.as_str().map(str::to_owned)
}

fn int(value: &Value) -> Option<i64> {
    value.as_i64().or_else(|| {
        let real = value.as_f64()?;
        (real >= i64::MIN as f64 && real < i64::MAX as f64 && real.fract() == 0.0)
            .then_some(real as i64)
    })
}

struct UniqueJsonKeys;

impl<'de> Deserialize<'de> for UniqueJsonKeys {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        struct UniqueVisitor;
        impl<'de> Visitor<'de> for UniqueVisitor {
            type Value = UniqueJsonKeys;
            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("JSON without duplicate keys")
            }
            fn visit_bool<E: de::Error>(self, _: bool) -> Result<Self::Value, E> {
                Ok(UniqueJsonKeys)
            }
            fn visit_i64<E: de::Error>(self, _: i64) -> Result<Self::Value, E> {
                Ok(UniqueJsonKeys)
            }
            fn visit_u64<E: de::Error>(self, _: u64) -> Result<Self::Value, E> {
                Ok(UniqueJsonKeys)
            }
            fn visit_f64<E: de::Error>(self, _: f64) -> Result<Self::Value, E> {
                Ok(UniqueJsonKeys)
            }
            fn visit_str<E: de::Error>(self, _: &str) -> Result<Self::Value, E> {
                Ok(UniqueJsonKeys)
            }
            fn visit_unit<E: de::Error>(self) -> Result<Self::Value, E> {
                Ok(UniqueJsonKeys)
            }
            fn visit_map<M: MapAccess<'de>>(self, mut fields: M) -> Result<Self::Value, M::Error> {
                let mut keys = HashSet::new();
                while let Some(key) = fields.next_key::<String>()? {
                    if !keys.insert(key) {
                        return Err(de::Error::custom("duplicate JSON key"));
                    }
                    fields.next_value::<UniqueJsonKeys>()?;
                }
                Ok(UniqueJsonKeys)
            }
            fn visit_seq<S: SeqAccess<'de>>(self, mut items: S) -> Result<Self::Value, S::Error> {
                while items.next_element::<UniqueJsonKeys>()?.is_some() {}
                Ok(UniqueJsonKeys)
            }
        }
        d.deserialize_any(UniqueVisitor)
    }
}

pub(crate) fn unique_json_keys(json: &[u8]) -> bool {
    serde_json::from_slice::<UniqueJsonKeys>(json).is_ok()
}

fn integer_number_tokens(raw: &str) -> bool {
    let mut quoted = false;
    let mut escaped = false;
    let mut bytes = raw.bytes().peekable();
    while let Some(byte) = bytes.next() {
        if quoted {
            if escaped {
                escaped = false;
            } else if byte == b'\\' {
                escaped = true;
            } else if byte == b'"' {
                quoted = false;
            }
        } else if byte == b'"' {
            quoted = true;
        } else if byte == b'-' || byte.is_ascii_digit() {
            while bytes.peek().is_some_and(u8::is_ascii_digit) {
                bytes.next();
            }
            if matches!(bytes.peek(), Some(b'.' | b'e' | b'E')) {
                return false;
            }
        }
    }
    true
}

fn finder_status(status: Option<&str>) -> &'static str {
    match status {
        Some("available") => tr("Leer", "Empty"),
        Some("absent") => tr("Nicht gespeichert", "Not stored"),
        Some("unreadable") => tr("Nicht lesbar", "Unreadable"),
        Some("invalid") => tr("Ungültiger Wert", "Invalid value"),
        Some("limited") => tr("Grenze überschritten", "Limit exceeded"),
        Some("unsupported") => tr("Nicht unterstützt", "Not supported"),
        Some("notApplicable") => tr("Nicht anwendbar", "Not applicable"),
        Some("sourceChanged") => tr("Quelle verändert", "Source changed"),
        _ => tr("Nicht erfasst", "Not captured"),
    }
}

fn decimal_string(text: &str, unsigned: bool) -> bool {
    if text.len() > 32 {
        return false;
    }
    if text == "0" {
        return true;
    }
    let digits = if unsigned {
        text
    } else {
        text.strip_prefix('-').unwrap_or(text)
    };
    !digits.is_empty() && !digits.starts_with('0') && digits.bytes().all(|b| b.is_ascii_digit())
}

fn ulp(number: f64) -> f64 {
    let number = number.abs();
    let next = f64::from_bits(number.to_bits() + 1);
    if next.is_finite() {
        next - number
    } else {
        number - f64::from_bits(number.to_bits() - 1)
    }
}

#[derive(Clone, Debug)]
pub struct FinderMetadata {
    pub value: Value,
    original: Option<String>,
    pub tags_text: String,
    pub comment_text: String,
}

impl FinderMetadata {
    #[cfg(target_os = "macos")]
    pub(crate) fn parse_snapshot(
        raw: &[u8],
        size: Option<i64>,
        modified: Option<f64>,
        in_archive: bool,
    ) -> Option<Self> {
        if raw.len() > 256 * 1024 || !unique_json_keys(raw) {
            return None;
        }
        let text = std::str::from_utf8(raw).ok()?;
        let value = serde_json::from_slice(raw).ok()?;
        Self::parse(&value, Some(text), size, modified, in_archive)
    }

    fn parse(
        value: &Value,
        raw: Option<&str>,
        size: Option<i64>,
        modified: Option<f64>,
        in_archive: bool,
    ) -> Option<Self> {
        let encoded;
        let snapshot = if let Some(raw) = raw {
            raw
        } else {
            encoded = value.to_string();
            &encoded
        };
        if snapshot.len() > 256 * 1024 || !integer_number_tokens(snapshot) {
            return None;
        }
        let root = value.as_object()?;
        if root.len() != 3 || root.get("schemaVersion")?.as_i64() != Some(1) {
            return None;
        }
        let fields = root.get("fields")?.as_object()?;
        let source = root.get("sourceGeneration")?;
        if !source.is_null() {
            let generation = source.as_object()?;
            let keys = ["device", "inode", "size", "modifiedNS", "changedNS"];
            if in_archive || generation.len() != keys.len() {
                return None;
            }
            for key in keys {
                let value = generation.get(key)?.as_str()?;
                if !decimal_string(value, matches!(key, "device" | "inode" | "size")) {
                    return None;
                }
            }
            if size.is_some_and(|size| generation["size"].as_str() != Some(&size.to_string())) {
                return None;
            }
            if let Some(modified) = modified {
                let ns = generation["modifiedNS"].as_str()?.parse::<f64>().ok()?;
                if !modified.is_finite() || (ns / 1e9 - modified).abs() > ulp(modified) {
                    return None;
                }
            }
        }
        let mut tags_text = finder_status(None).to_owned();
        let mut comment_text = finder_status(None).to_owned();
        for (field, raw) in fields {
            let output = match field.as_str() {
                "finderTags" => &mut tags_text,
                "finderComment" => &mut comment_text,
                _ => return None,
            };
            let record = raw.as_object()?;
            let status = record.get("status")?.as_str()?;
            *output = finder_status(Some(status)).to_owned();
            if status != "available" {
                if record.len() != 1 || *output == finder_status(None) {
                    return None;
                }
                continue;
            }
            if record.len() != 2 || source.is_null() {
                return None;
            }
            if field == "finderComment" {
                let value = record.get("value")?.as_str()?;
                if value.len() > 32768 || value.contains('\0') {
                    return None;
                }
                if !value.is_empty() {
                    *output = value.to_owned();
                }
            } else {
                let values = record.get("values")?.as_array()?;
                if values.len() > 256 {
                    return None;
                }
                let names: Vec<_> = values.iter().map(Self::tag_name).collect::<Option<_>>()?;
                if !names.is_empty() {
                    *output = names.join(", ");
                }
            }
        }
        Some(Self {
            value: value.clone(),
            original: raw.map(str::to_owned),
            tags_text,
            comment_text,
        })
    }

    fn tag_name(value: &Value) -> Option<&str> {
        let fields = value.as_object()?;
        let raw = fields.get("raw")?.as_str()?;
        let name = fields.get("name")?.as_str()?;
        if fields.len() != 3 || raw.is_empty() || raw.len() > 1024 || raw.contains('\0') {
            return None;
        }
        let color = fields.get("color")?;
        let color = if color.is_null() {
            None
        } else {
            Some(int(color)?)
        };
        let (expected_name, expected_color) = match raw.as_bytes() {
            [.., b'\n', byte @ b'0'..=b'7'] => {
                (&raw[..raw.len() - 2], Some(i64::from(byte - b'0')))
            }
            _ => (raw, None),
        };
        (name == expected_name && !name.is_empty() && color == expected_color).then_some(name)
    }
}

#[derive(Clone, Debug)]
pub struct Hit {
    pub raw: Value,
    pub path: String,
    pub kind: String,
    pub is_directory: bool,
    pub size: Option<i64>,
    pub line: Option<i64>,
    pub width: Option<i64>,
    pub height: Option<i64>,
    pub modified: Option<f64>,
    pub created: Option<f64>,
    pub field: Option<String>,
    pub value: Option<String>,
    pub terms: Vec<Value>,
    pub criteria_evidence: Vec<Value>,
    pub content_encoding: Option<String>,
    pub content_preview: Option<ContentPreview>,
    pub document_position: Option<DocumentPosition>,
    pub document_generation: Option<ContentSourceGeneration>,
    pub search_root_bytes: Option<Vec<u8>>,
    pub finder_metadata: Option<FinderMetadata>,
    identity: HitIdentity,
}

fn raw_members(raw: &[u8]) -> Option<HashMap<String, &RawValue>> {
    serde_json::from_slice(raw).ok()
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct HitEnvelope<'a> {
    #[serde(rename = "type")]
    kind: &'a str,
    #[serde(rename = "schemaVersion")]
    schema_version: u8,
    #[serde(borrow)]
    hit: &'a RawValue,
}

impl Hit {
    pub fn parse(line: &str) -> Option<Self> {
        Self::parse_bytes(line.as_bytes())
    }

    pub fn parse_bytes(line: &[u8]) -> Option<Self> {
        Self::decode_record(
            serde_json::from_slice(line).ok()?,
            line,
            cfg!(target_os = "macos"),
        )
    }

    pub fn parse_portable_bytes(line: &[u8]) -> Option<Self> {
        Self::decode_record(serde_json::from_slice(line).ok()?, line, false)
    }

    pub(crate) fn decode_record(raw: Value, line: &[u8], require_utf8: bool) -> Option<Self> {
        let raw_body = if raw.get("type").and_then(Value::as_str) == Some("hitV2") {
            let envelope: HitEnvelope<'_> = serde_json::from_slice(line).ok()?;
            if envelope.kind != "hitV2" || envelope.schema_version != 2 {
                return None;
            }
            envelope.hit.get().as_bytes()
        } else {
            line
        };
        Self::decode(raw, Some(raw_body), require_utf8)
    }

    pub fn from_value(raw: Value) -> Option<Self> {
        Self::decode(raw, None, cfg!(target_os = "macos"))
    }

    fn decode(raw: Value, raw_body: Option<&[u8]>, require_utf8: bool) -> Option<Self> {
        let mut fields = raw.as_object()?;
        let wrapped = fields.get("type")?.as_str()? == "hitV2";
        if wrapped {
            if fields.len() != 3 || fields.get("schemaVersion")?.as_u64() != Some(2) {
                return None;
            }
            fields = fields.get("hit")?.as_object()?;
            fields.get("filesystemPathBytes")?.as_str()?;
        }
        let kind = fields.get("type")?.as_str()?;
        if !matches!(kind, "file" | "dir" | "member") {
            return None;
        }
        let path = valid_path(fields.get("path")?.as_str()?)?.to_owned();
        let is_directory = fields.get("isDirectory")?.as_bool()?;
        let filesystem_path = match fields.get("filesystemPath") {
            Some(value) => valid_path(value.as_str()?)?.to_owned(),
            None if kind == "member" => valid_path(path.split("!/").next()?)?.to_owned(),
            None => path.clone(),
        };
        let archive_members = match fields.get("archiveMembers") {
            Some(value) => strings(value)?,
            None if kind == "member" => path.split("!/").skip(1).map(str::to_owned).collect(),
            None => Vec::new(),
        };
        let archive_member_bytes = match fields.get("archiveMemberBytes") {
            Some(value) => strings(value)?,
            None => Vec::new(),
        };
        if !archive_member_bytes.is_empty() && archive_member_bytes.len() != archive_members.len() {
            return None;
        }
        let filesystem_path_bytes = optional(fields, "filesystemPathBytes", |raw| {
            let bytes = decode_path(raw.as_str()?, &filesystem_path)?;
            if require_utf8 && std::str::from_utf8(&bytes).is_err() {
                return None;
            }
            Some(bytes)
        })?;
        let search_root_bytes = if let Some(root) = fields.get("searchRoot") {
            let root = valid_path(root.as_str()?)?;
            if !root.starts_with('/') {
                return None;
            }
            let decoded = optional(fields, "searchRootPathBytes", |raw| {
                decode_path(raw.as_str()?, root)
            })?;
            Some(decoded.unwrap_or_else(|| root.as_bytes().to_vec()))
        } else if fields.contains_key("searchRootPathBytes") {
            return None;
        } else {
            None
        };
        let content_encoding = text(fields, "contentEncoding");
        let document_position = optional(fields, "documentPosition", DocumentPosition::parse)?;
        let document_generation = fields
            .get("documentSourceGeneration")
            .and_then(ContentSourceGeneration::parse);
        if let Some(position) = &document_position {
            if document_generation.is_none()
                || content_encoding.as_deref().and_then(document_reader) != Some(position.reader)
            {
                return None;
            }
        }
        let content_preview = fields
            .get("contentPreview")
            .map(|value| ContentPreview::parse(value, content_encoding.as_deref()));
        let mut size = fields.get("size").and_then(int);
        let modified = fields.get("modified").and_then(Value::as_f64);
        let created = fields.get("created").and_then(Value::as_f64);
        let finder_metadata = if let Some(finder) = fields.get("finderMetadata") {
            let original = match raw_body {
                Some(raw_body) => {
                    if !unique_json_keys(raw_body) {
                        return None;
                    }
                    Some(raw_members(raw_body)?)
                }
                None => None,
            };
            if let Some(number) = fields.get("size").filter(|value| !value.is_null()) {
                size = Some(match &original {
                    Some(original) => original.get("size")?.get().parse::<i64>().ok()?,
                    None => number.as_i64()?,
                });
                if size? < 0 {
                    return None;
                }
            }
            if fields.get("modified").is_some_and(|raw| !raw.is_null()) && modified.is_none()
                || fields.get("created").is_some_and(|raw| !raw.is_null()) && created.is_none()
            {
                return None;
            }
            let snapshot = original
                .as_ref()
                .and_then(|original| original.get("finderMetadata"))
                .map(|raw| raw.get());
            Some(FinderMetadata::parse(
                finder,
                snapshot,
                size,
                modified,
                kind == "member" || !archive_members.is_empty(),
            )?)
        } else {
            None
        };
        let term_items = fields.get("terms").and_then(Value::as_array);
        let terms = term_items
            .into_iter()
            .flatten()
            .filter_map(parse_term)
            .collect();
        let criterion_items = fields.get("criteriaEvidence").and_then(Value::as_array);
        let criteria_evidence = criterion_items
            .into_iter()
            .flatten()
            .filter_map(parse_criterion)
            .collect();
        Some(Self {
            path,
            is_directory,
            kind: kind.to_owned(),
            size,
            modified,
            created,
            line: fields.get("line").and_then(int),
            width: fields.get("width").and_then(int),
            height: fields.get("height").and_then(int),
            field: text(fields, "field"),
            value: text(fields, "value"),
            terms,
            criteria_evidence,
            content_encoding,
            content_preview,
            document_position,
            document_generation,
            search_root_bytes,
            finder_metadata,
            identity: HitIdentity {
                filesystem_path,
                archive_members,
                archive_member_bytes,
                filesystem_path_bytes,
            },
            raw,
        })
    }

    pub fn identity(&self) -> &HitIdentity {
        &self.identity
    }

    pub fn search_root(&self) -> Option<String> {
        self.search_root_bytes
            .as_deref()
            .map(|bytes| display_posix_path(bytes).into_owned())
    }

    pub fn with_search_root(mut self, root: &str, raw: Option<&[u8]>) -> Self {
        self.search_root_bytes = Some(raw.unwrap_or(root.as_bytes()).to_vec());
        self
    }

    pub fn is_member(&self) -> bool {
        !self.identity.archive_members.is_empty()
    }

    pub fn has_openable_file(&self) -> bool {
        !(self.is_member() && self.is_directory)
    }

    pub fn exported_path_bytes(&self) -> Vec<u8> {
        if self.identity.filesystem_path_bytes.is_none() {
            return self.path.as_bytes().to_vec();
        }
        let mut result = self.identity.filesystem_path_data().to_vec();
        for index in 0..self.identity.archive_members.len() {
            result.extend_from_slice(b"!/");
            result.extend_from_slice(&self.identity.archive_member_data(index));
        }
        result
    }

    pub fn display_name(&self) -> &str {
        let path = self
            .identity
            .archive_members
            .last()
            .unwrap_or(&self.identity.filesystem_path);
        let trimmed = path.trim_end_matches('/');
        if trimmed.is_empty() && !path.is_empty() {
            return "/";
        }
        trimmed.rsplit('/').next().unwrap_or("")
    }

    pub fn folder_path(&self) -> String {
        let Some((inner, outer)) = self.identity.archive_members.split_last() else {
            return parent_path(&self.identity.filesystem_path);
        };
        let mut result = self.identity.filesystem_path.clone();
        for member in outer {
            result.push_str("!/");
            result.push_str(member);
        }
        let parent = parent_path(inner);
        if !parent.is_empty() {
            result.push_str("!/");
            result.push_str(&parent);
        }
        result
    }

    pub fn folder_text(&self, root: &str, show_search_root: bool) -> String {
        let folder = self.folder_path();
        let source = self.search_root();
        let relative = relative_folder_text(
            &folder,
            &self.identity.filesystem_path,
            self.is_directory,
            source.as_deref().unwrap_or(root),
        );
        if let Some(source) = source.filter(|_| show_search_root) {
            let title = abbreviate_home(&source);
            if relative.is_empty() {
                title
            } else {
                format!("{title} → {relative}")
            }
        } else {
            relative.to_owned()
        }
    }

    pub fn type_description(&self) -> String {
        if self.is_directory {
            return tr("Ordner", "Folder").to_owned();
        }
        let name = self.display_name();
        match name.rsplit_once('.') {
            Some((stem, suffix)) if !stem.is_empty() && !suffix.is_empty() => suffix.to_uppercase(),
            _ => tr("Datei", "File").to_owned(),
        }
    }

    pub fn dimensions_text(&self) -> String {
        match self.width.zip(self.height) {
            Some((width, height)) => format!("{width}×{height}"),
            None => String::new(),
        }
    }

    pub fn pixel_area(&self) -> Option<i64> {
        let (width, height) = self.width.zip(self.height)?;
        Some(width.checked_mul(height).unwrap_or(i64::MAX))
    }

    pub fn location_text(&self) -> String {
        if self.terms.len() > 1 {
            let lines: Option<Vec<_>> = self
                .terms
                .iter()
                .map(|term| {
                    let line = term.get("line")?.as_i64()?;
                    Some(
                        term.get("documentPosition")
                            .and_then(DocumentPosition::parse)
                            .map_or_else(|| line.to_string(), |position| position.title),
                    )
                })
                .collect();
            if let Some(lines) = lines {
                return lines.join(", ");
            }
            let values: Option<Vec<_>> = self
                .terms
                .iter()
                .map(|term| {
                    let field = term.get("field")?.as_str()?;
                    let value = term.get("value").and_then(Value::as_str).unwrap_or("");
                    Some(format!("{field}: {value}"))
                })
                .collect();
            if let Some(values) = values {
                return values.join(" | ");
            }
        }
        if let Some((field, value)) = self.field.as_ref().zip(self.value.as_ref()) {
            return format!("{field}: {value}");
        }
        if let Some(position) = self.document_position.as_ref() {
            return position.title.clone();
        }
        if let Some(line) = self.line {
            return line.to_string();
        }
        let is_location = |value: &Value| {
            matches!(
                value.get("field").and_then(Value::as_str),
                Some("content" | "metadata")
            )
        };
        let mut descriptions: Vec<_> = self
            .criteria_evidence
            .iter()
            .filter(|value| is_location(value))
            .chain(
                self.criteria_evidence
                    .iter()
                    .filter(|value| !is_location(value)),
            )
            .take(3)
            .map(describe_criterion)
            .collect();
        if self.criteria_evidence.len() > 3 {
            let extra = self.criteria_evidence.len() - 3;
            descriptions.push(if is_german() {
                format!("+{extra} weitere")
            } else {
                format!("+{extra} more")
            });
        }
        descriptions.join(" | ")
    }

    fn wire_body(&self, include_search_evidence: bool) -> Value {
        let mut body = json!({
            "path": self.path, "type": self.kind, "isDirectory": self.is_directory,
            "filesystemPath": self.identity.filesystem_path, "archiveMembers": self.identity.archive_members
        });
        if let Some(bytes) = &self.identity.filesystem_path_bytes {
            body["filesystemPathBytes"] = json!(STANDARD.encode(bytes));
            if let Some(bytes) = &self.search_root_bytes {
                body["searchRootPathBytes"] = json!(STANDARD.encode(bytes));
            }
        }
        if let Some(root) = self.search_root() {
            body["searchRoot"] = json!(root);
        }
        if !self.identity.archive_member_bytes.is_empty() {
            body["archiveMemberBytes"] = json!(self.identity.archive_member_bytes);
        }
        if let Some(encoding) = &self.content_encoding {
            body["contentEncoding"] = json!(encoding);
        }
        if let Some(size) = self.size {
            body["size"] = json!(size);
        }
        if let Some((width, height)) = self.width.zip(self.height) {
            body["width"] = json!(width);
            body["height"] = json!(height);
        }
        if let Some(modified) = self.modified {
            body["modified"] = json!(modified);
        }
        if let Some(created) = self.created {
            body["created"] = json!(created);
        }
        if include_search_evidence {
            if let Some(preview) = &self.content_preview {
                body["contentPreview"] = preview.value.clone();
            }
            if let Some(position) = &self.document_position {
                body["documentPosition"] = position.value.clone();
            }
            if let Some(generation) = &self.document_generation {
                body["documentSourceGeneration"] = generation.value();
            }
            if let Some(line) = self.line {
                body["line"] = json!(line);
            }
            if let Some((field, value)) = self.field.as_ref().zip(self.value.as_ref()) {
                body["field"] = json!(field);
                body["value"] = json!(value);
            }
            if !self.terms.is_empty() {
                body["terms"] = json!(self.terms);
            }
            if !self.criteria_evidence.is_empty() {
                body["criteriaEvidence"] = json!(self.criteria_evidence);
            }
        }
        body
    }

    pub fn wire_value(&self) -> Value {
        let mut body = self.wire_body(true);
        if let Some(snapshot) = &self.finder_metadata {
            body["finderMetadata"] = snapshot.value.clone();
        }
        if self.identity.filesystem_path_bytes.is_some() {
            json!({"type": "hitV2", "schemaVersion": 2, "hit": body})
        } else {
            body
        }
    }

    pub fn jsonl(&self) -> String {
        self.wire_json(true, true)
    }

    pub fn filter_jsonl(&self) -> String {
        self.wire_json(false, true)
    }

    pub(crate) fn recording_json(&self) -> String {
        self.wire_json(true, false)
    }

    fn wire_json(&self, include_search_evidence: bool, single_line: bool) -> String {
        let mut body = self.wire_body(include_search_evidence).to_string();
        if let Some(snapshot) = &self.finder_metadata {
            body.pop();
            body.push_str(",\"finderMetadata\":");
            if let Some(original) = &snapshot.original {
                // Rohe Zahlentokens erhalten und JSONL-Zeilengrenzen schützen.
                // In einem gültigen JSON-String können CR und LF nur escaped sein.
                if single_line && original.contains(['\n', '\r']) {
                    body.push_str(&original.replace(['\n', '\r'], " "));
                } else {
                    body.push_str(original);
                }
            } else {
                body.push_str(&snapshot.value.to_string());
            }
            body.push('}');
        }
        if self.identity.filesystem_path_bytes.is_some() {
            format!("{{\"type\":\"hitV2\",\"schemaVersion\":2,\"hit\":{body}}}\n")
        } else {
            body.push('\n');
            body
        }
    }

    pub fn projection(&self, root: Option<&str>, multiple: bool) -> Value {
        let folder = root.map_or_else(
            || self.folder_path(),
            |root| self.folder_text(root, multiple),
        );
        let mut result = json!({
            "id": self.identity.id(), "name": self.display_name(), "folder": folder, "path": self.path,
            "location": self.location_text(), "dimensions": self.dimensions_text(), "type": self.type_description(),
            "pathBytes": STANDARD.encode(self.identity.filesystem_path_data()),
            "openable": self.has_openable_file(), "isDirectory": self.is_directory,
            "identity": self.identity.object(), "raw": self.jsonl()
        });
        if let Some(size) = self.size {
            result["size"] = json!(size);
        }
        if let Some(modified) = self.modified {
            result["modified"] = json!(modified);
        }
        if let Some(created) = self.created {
            result["created"] = json!(created);
        }
        if let Some(finder) = &self.finder_metadata {
            result["finderTags"] = json!(finder.tags_text);
            result["finderComment"] = json!(finder.comment_text);
        }
        if let Some(position) = &self.document_position {
            result["documentPosition"] = position.value.clone();
        }
        if let Some(preview) = &self.content_preview {
            result["preview"] = preview.projection();
        }
        result
    }
}

fn parse_term(raw: &Value) -> Option<Value> {
    let fields = raw.as_object()?;
    let mut result = json!({"term": fields.get("term")?.as_str()?});
    if let Some(line) = fields.get("line").and_then(int) {
        result["line"] = json!(line);
    }
    for key in ["field", "value"] {
        if let Some(value) = fields.get(key).and_then(Value::as_str) {
            result[key] = json!(value);
        }
    }
    if let Some(position) = optional(fields, "documentPosition", DocumentPosition::parse)? {
        result["documentPosition"] = position.value;
    }
    Some(result)
}

fn parse_criterion(raw: &Value) -> Option<Value> {
    let fields = raw.as_object()?;
    let mut result = json!({});
    for key in ["id", "field", "value"] {
        result[key] = json!(fields.get(key)?.as_str()?);
    }
    for key in ["valueTruncated", "negated"] {
        if let Some(flag) = fields.get(key) {
            if flag.as_bool()? {
                result[key] = json!(true);
            }
        }
    }
    if let Some(line) = fields.get("line") {
        let number = int(line)?;
        if number <= 0 || number as f64 >= i64::MAX as f64 {
            return None;
        }
        result["line"] = json!(number);
    }
    if let Some(field) = fields.get("metadataField") {
        result["metadataField"] = json!(field.as_str()?);
    }
    if let Some(encoding) = fields.get("contentEncoding").and_then(Value::as_str) {
        result["contentEncoding"] = json!(encoding);
    }
    if let Some(position) = optional(fields, "documentPosition", DocumentPosition::parse)? {
        result["documentPosition"] = position.value;
    }
    Some(result)
}

fn describe_criterion(evidence: &Value) -> String {
    let field = evidence["field"].as_str().unwrap_or("");
    let name = match field {
        "name" => tr("Name", "Name"),
        "extension" => tr("Endung", "Extension"),
        "relativePath" => tr("Pfad", "Path"),
        "content" => tr("Inhalt", "Content"),
        "metadata" => tr("Metadaten", "Metadata"),
        "size" => tr("Größe", "Size"),
        "modified" => tr("Geändert", "Modified"),
        "created" => tr("Erstellt", "Created"),
        "width" => tr("Breite", "Width"),
        "height" => tr("Höhe", "Height"),
        "finderTags" => tr("Finder-Tags", "Finder tags"),
        "finderComment" => tr("Finder-Kommentar", "Finder comment"),
        _ => field,
    };
    let mut result = name.to_owned();
    if let Some(position) = evidence
        .get("documentPosition")
        .and_then(DocumentPosition::parse)
    {
        result.push(' ');
        result.push_str(&position.title);
    } else if let Some(line) = evidence["line"].as_i64() {
        result.push_str(&if is_german() {
            format!(" Zeile {line}")
        } else {
            format!(" line {line}")
        });
    }
    if let Some(field) = evidence["metadataField"].as_str() {
        result.push(' ');
        result.push_str(field);
    }
    result.push_str(": ");
    let value = evidence["value"].as_str().unwrap_or("");
    if field == "content" && evidence["negated"] == true {
        result.push_str(&if is_german() {
            format!("ohne „{value}“")
        } else {
            format!("without \"{value}\"")
        });
    } else {
        result.push_str(value);
    }
    if evidence["valueTruncated"] == true {
        result.push('…');
    }
    result
}

fn relative_folder_text<'a>(
    folder: &'a str,
    filesystem_path: &str,
    is_directory: bool,
    base: &str,
) -> &'a str {
    let mut base = base;
    let parent;
    if base == filesystem_path && !is_directory {
        parent = parent_path(base);
        base = &parent;
    }
    if base != "/" {
        let trimmed = base.trim_end_matches('/');
        base = if trimmed.is_empty() && base.starts_with('/') {
            "/"
        } else {
            trimmed
        };
    }
    if base == "/" {
        folder.strip_prefix('/').unwrap_or_else(|| {
            folder
                .char_indices()
                .nth(1)
                .map_or("", |(index, _)| &folder[index..])
        })
    } else if folder == base {
        ""
    } else {
        folder
            .strip_prefix(base)
            .and_then(|text| text.strip_prefix('/'))
            .unwrap_or(folder)
    }
}

fn parent_path(path: &str) -> String {
    let mut components = path
        .split('/')
        .filter(|component| !component.is_empty())
        .collect::<Vec<_>>();
    components.pop();
    let mut result = components.join("/");
    if path.starts_with('/') {
        result.insert(0, '/');
    }
    result
}

fn abbreviate_home(path: &str) -> String {
    if let Some(home) = std::env::var_os("HOME") {
        if let Some(home) = home.to_str() {
            if path == home {
                return "~".to_owned();
            }
            if let Some(suffix) = path
                .strip_prefix(home)
                .filter(|suffix| suffix.starts_with('/'))
            {
                return format!("~{suffix}");
            }
        }
    }
    path.to_owned()
}

#[cfg(target_os = "macos")]
pub(crate) fn localized_compare(left: &str, right: &str, natural: bool) -> Ordering {
    use std::ffi::c_void;

    #[link(name = "CoreFoundation", kind = "framework")]
    extern "C" {
        fn CFStringCreateWithBytes(
            allocator: *const c_void,
            bytes: *const u8,
            count: isize,
            encoding: u32,
            external: u8,
        ) -> *const c_void;
        fn CFStringCompare(left: *const c_void, right: *const c_void, options: usize) -> isize;
        fn CFRelease(object: *const c_void);
    }

    if left == right {
        return Ordering::Equal;
    }
    const UTF8: u32 = 0x0800_0100;
    const CASE_INSENSITIVE: usize = 1;
    const NONLITERAL: usize = 16;
    const LOCALIZED: usize = 32;
    const NUMERIC: usize = 64;
    const WIDTH_INSENSITIVE: usize = 256;
    const FORCED_ORDERING: usize = 512;
    let mut options = CASE_INSENSITIVE | NONLITERAL | LOCALIZED;
    if natural {
        options |= NUMERIC | WIDTH_INSENSITIVE | FORCED_ORDERING;
    }
    // CoreFoundation stellt dieselbe lokalisierte Ordnung wie NSString bereit.
    unsafe {
        let make = |text: &str| {
            CFStringCreateWithBytes(
                std::ptr::null(),
                text.as_ptr(),
                text.len() as isize,
                UTF8,
                0,
            )
        };
        let left_ref = make(left);
        let right_ref = make(right);
        let order = if left_ref.is_null() || right_ref.is_null() {
            left.cmp(right)
        } else {
            CFStringCompare(left_ref, right_ref, options).cmp(&0)
        };
        for reference in [left_ref, right_ref] {
            if !reference.is_null() {
                CFRelease(reference);
            }
        }
        order
    }
}

#[cfg(not(target_os = "macos"))]
use linux_collation::localized_compare;

#[cfg(any(not(target_os = "macos"), test))]
mod linux_collation {
    use icu_collator::options::{CollatorOptions, Strength};
    use icu_collator::preferences::{CollationCaseFirst, CollationNumericOrdering};
    use icu_collator::{Collator, CollatorBorrowed, CollatorPreferences};
    use std::cmp::Ordering;
    use std::sync::OnceLock;

    fn current_locale() -> CollatorPreferences {
        ["LC_ALL", "LC_COLLATE", "LANG"]
            .iter()
            .find_map(|key| std::env::var(key).ok().filter(|value| !value.is_empty()))
            .and_then(|name| {
                let name = name.split(['.', '@']).next()?.replace('_', "-");
                name.parse::<icu_locale::Locale>().ok()
            })
            .as_ref()
            .map(CollatorPreferences::from)
            .unwrap_or_default()
    }

    fn collator(strength: Strength, natural: bool) -> Option<CollatorBorrowed<'static>> {
        let mut options = CollatorOptions::default();
        options.strength = Some(strength);
        let mut preferences = current_locale();
        preferences.numeric_ordering = Some(if natural {
            CollationNumericOrdering::True
        } else {
            CollationNumericOrdering::False
        });
        if natural {
            preferences.case_first = Some(CollationCaseFirst::Lower);
        }
        Collator::try_new(preferences, options).ok()
    }

    pub(super) fn localized_compare(left: &str, right: &str, natural: bool) -> Ordering {
        static LEXICAL: OnceLock<Option<CollatorBorrowed<'static>>> = OnceLock::new();
        static NUMERIC: OnceLock<Option<CollatorBorrowed<'static>>> = OnceLock::new();
        if left == right {
            return Ordering::Equal;
        }
        let collator = if natural {
            NUMERIC.get_or_init(|| collator(Strength::Tertiary, true))
        } else {
            LEXICAL.get_or_init(|| collator(Strength::Secondary, false))
        };
        let comparison = collator.as_ref().map_or_else(
            || left.to_lowercase().cmp(&right.to_lowercase()),
            |collator| collator.compare(left, right),
        );
        if !natural {
            return comparison;
        }
        comparison
            .then_with(|| {
                // Bei gleicher Zahl steht die kürzere Schreibweise zuerst.
                let (left_count, right_count) = (
                    left.bytes().filter(u8::is_ascii_digit).count(),
                    right.bytes().filter(u8::is_ascii_digit).count(),
                );
                left_count.cmp(&right_count)
            })
            .then_with(|| left.cmp(right))
    }
}

pub fn compare_hits(left: &Hit, right: &Hit, key: &str, ascending: bool) -> Ordering {
    let integer =
        |left: Option<i64>, right: Option<i64>| left.unwrap_or(-1).cmp(&right.unwrap_or(-1));
    let seconds = |left: Option<f64>, right: Option<f64>| {
        let left = left.unwrap_or(f64::NEG_INFINITY);
        let right = right.unwrap_or(f64::NEG_INFINITY);
        left.partial_cmp(&right).unwrap_or(Ordering::Equal)
    };
    let compare = |left: &str, right: &str| localized_compare(left, right, false);
    fn finder_text(hit: &Hit, tags: bool) -> &str {
        hit.finder_metadata.as_ref().map_or("", |finder| {
            if tags {
                &finder.tags_text
            } else {
                &finder.comment_text
            }
        })
    }
    let primary = match key {
        "size" => integer(left.size, right.size),
        "type" => compare(&left.type_description(), &right.type_description()),
        "line" => integer(left.line, right.line),
        "dims" => integer(left.pixel_area(), right.pixel_area()),
        "path" => compare(&left.path, &right.path),
        "modified" => seconds(left.modified, right.modified),
        "created" => seconds(left.created, right.created),
        "finderTags" => compare(finder_text(left, true), finder_text(right, true)),
        "finderComment" => compare(finder_text(left, false), finder_text(right, false)),
        _ => compare(left.display_name(), right.display_name()),
    };
    if !primary.is_eq() {
        return if ascending {
            primary
        } else {
            primary.reverse()
        };
    }
    compare(&left.path, &right.path)
        .then_with(|| left.kind.cmp(&right.kind))
        .then_with(|| integer(left.line, right.line))
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum ResultGrouping {
    None,
    Folder,
    FileExtension,
    Archive,
}

impl ResultGrouping {
    pub fn from_name(name: &str) -> Option<Self> {
        Some(match name {
            "none" => Self::None,
            "folder" => Self::Folder,
            "fileExtension" => Self::FileExtension,
            "archive" => Self::Archive,
            _ => return None,
        })
    }
}

pub type GroupKey = Vec<Vec<u8>>;

#[derive(Debug)]
pub struct ResultGroup {
    pub key: GroupKey,
    pub title: String,
    pub hit_indices: Vec<usize>,
}

impl ResultGroup {
    pub fn encoded_key(&self) -> String {
        let components: Vec<_> = self
            .key
            .iter()
            .map(|bytes| STANDARD.encode(bytes))
            .collect();
        STANDARD.encode(json!(components).to_string())
    }
}

pub(crate) struct GroupMember<'a> {
    pub display: &'a str,
    pub encoded: Option<&'a str>,
}

impl GroupMember<'_> {
    fn bytes(&self) -> std::borrow::Cow<'_, [u8]> {
        archive_member_data(self.display, self.encoded)
    }
}

pub(crate) struct GroupInput<'a> {
    pub filesystem_path: &'a str,
    pub filesystem_path_data: &'a [u8],
    pub archive_members: Vec<GroupMember<'a>>,
    pub is_directory: bool,
    pub has_search_root: bool,
}

impl<'a> From<&'a Hit> for GroupInput<'a> {
    fn from(hit: &'a Hit) -> Self {
        let identity = hit.identity();
        let archive_members = identity
            .archive_members
            .iter()
            .enumerate()
            .map(|(index, display)| GroupMember {
                display,
                encoded: identity.archive_member_bytes.get(index).map(String::as_str),
            })
            .collect();
        Self {
            filesystem_path: &identity.filesystem_path,
            filesystem_path_data: identity.filesystem_path_data(),
            archive_members,
            is_directory: hit.is_directory,
            has_search_root: hit.search_root_bytes.is_some(),
        }
    }
}

fn trim_slashes(mut path: &[u8], preserve_root: bool) -> &[u8] {
    while path.ends_with(b"/") && (!preserve_root || path.len() > 1) {
        path = &path[..path.len() - 1];
    }
    path
}

fn group_for(hit: GroupInput<'_>, mode: ResultGrouping, root: &str) -> (GroupKey, String) {
    let outer = hit.filesystem_path_data;
    let count = hit.archive_members.len();
    match mode {
        ResultGrouping::None => (Vec::new(), String::new()),
        ResultGrouping::Archive if count == 0 => (
            Vec::new(),
            tr("Außerhalb von Archiven", "Outside archives").to_owned(),
        ),
        ResultGrouping::Archive => (vec![outer.to_vec()], abbreviate_home(hit.filesystem_path)),
        ResultGrouping::Folder if count > 0 => {
            let last = hit.archive_members[count - 1].bytes();
            let last = trim_slashes(&last, false);
            let parent = last
                .iter()
                .rposition(|byte| *byte == b'/')
                .map_or(&[][..], |index| &last[..index]);
            let mut key = vec![outer.to_vec()];
            key.extend((0..count - 1).map(|index| hit.archive_members[index].bytes().into_owned()));
            key.push(parent.to_vec());
            let mut title = abbreviate_home(hit.filesystem_path);
            for member in &hit.archive_members[..count - 1] {
                title.push_str(" → ");
                title.push_str(member.display);
            }
            if !parent.is_empty() {
                title.push_str(" → ");
                title.push_str(&display_posix_path(parent));
            }
            (key, title)
        }
        ResultGrouping::Folder => {
            let path = trim_slashes(outer, true);
            let parent = path
                .iter()
                .rposition(|byte| *byte == b'/')
                .map_or(&[][..], |index| &path[..index.max(1)]);
            let title = if hit.has_search_root {
                display_posix_path(parent).into_owned()
            } else {
                relative_folder_text(
                    &parent_path(hit.filesystem_path),
                    hit.filesystem_path,
                    hit.is_directory,
                    root,
                )
                .to_owned()
            };
            let title = if title.is_empty() {
                tr("Suchordner", "Search folder").to_owned()
            } else {
                abbreviate_home(&title)
            };
            (vec![parent.to_vec()], title)
        }
        ResultGrouping::FileExtension if hit.is_directory => {
            (Vec::new(), tr("Ordner", "Folders").to_owned())
        }
        ResultGrouping::FileExtension => {
            let last;
            let path = if count > 0 {
                last = hit.archive_members[count - 1].bytes();
                &last
            } else {
                outer
            };
            let name = trim_slashes(path, false)
                .rsplit(|byte| *byte == b'/')
                .next()
                .unwrap_or_default();
            if let Some(dot) = name.iter().rposition(|byte| *byte == b'.') {
                if dot > 0 && dot + 1 < name.len() {
                    let raw = &name[dot + 1..];
                    let folded = std::str::from_utf8(raw)
                        .map(|suffix| suffix.to_lowercase().into_bytes())
                        .unwrap_or_else(|_| raw.to_ascii_lowercase());
                    let title = format!(".{}", display_posix_path(&folded));
                    return (vec![folded], title);
                }
            }
            (
                vec![Vec::new()],
                tr("Ohne Endung", "No extension").to_owned(),
            )
        }
    }
}

pub fn collect_groups<'a>(
    hits: impl IntoIterator<Item = (usize, &'a Hit)>,
    mode: ResultGrouping,
    root: &str,
) -> Vec<ResultGroup> {
    collect_group_inputs(
        hits.into_iter()
            .map(|(index, hit)| (index, GroupInput::from(hit))),
        mode,
        root,
    )
}

pub(crate) fn collect_group_inputs<'a>(
    hits: impl IntoIterator<Item = (usize, GroupInput<'a>)>,
    mode: ResultGrouping,
    root: &str,
) -> Vec<ResultGroup> {
    if mode == ResultGrouping::None {
        return Vec::new();
    }
    let mut groups = HashMap::<GroupKey, (String, Vec<usize>)>::new();
    for (index, hit) in hits {
        let (key, title) = group_for(hit, mode, root);
        groups
            .entry(key)
            .or_insert_with(|| (title, Vec::new()))
            .1
            .push(index);
    }
    let mut groups: Vec<_> = groups
        .into_iter()
        .map(|(key, (title, hit_indices))| ResultGroup {
            key,
            title,
            hit_indices,
        })
        .collect();
    groups.sort_unstable_by(|left, right| {
        localized_compare(&left.title, &right.title, true).then_with(|| left.key.cmp(&right.key))
    });
    groups
}

#[derive(Serialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum ProjectionRow {
    Hit {
        index: usize,
    },
    Group {
        key: String,
        title: String,
        count: usize,
    },
}

pub fn project_rows(
    hits: &[impl std::borrow::Borrow<Hit>],
    indices: &[usize],
    mode: ResultGrouping,
    collapsed: &HashSet<String>,
    collapse_all: bool,
    root: &str,
) -> (Vec<ProjectionRow>, usize) {
    let row = |index: usize| ProjectionRow::Hit { index };
    if mode == ResultGrouping::None {
        return (indices.iter().copied().map(row).collect(), indices.len());
    }
    let groups = collect_groups(
        indices.iter().map(|&index| (index, hits[index].borrow())),
        mode,
        root,
    );
    let mut rows = Vec::with_capacity(groups.len() + if collapse_all { 0 } else { indices.len() });
    let mut expanded = 0;
    for group in groups {
        let key = group.encoded_key();
        let hidden = collapse_all || collapsed.contains(&key);
        rows.push(ProjectionRow::Group {
            key,
            title: group.title,
            count: group.hit_indices.len(),
        });
        if !hidden {
            expanded += group.hit_indices.len();
            rows.extend(group.hit_indices.into_iter().map(row));
        }
    }
    (rows, expanded)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn file(path: &str) -> Hit {
        Hit::from_value(json!({"type": "file", "path": path, "isDirectory": false})).unwrap()
    }

    #[test]
    fn wire_identity_keeps_nfd_and_structured_archive_paths() {
        let outer = "/tmp/Bu\u{0308}ro.zip";
        let composed = "/tmp/Büro.zip";
        let body = json!({
            "type": "member", "path": format!("{outer}!/A!/B.txt"), "filesystemPath": outer,
            "isDirectory": false, "archiveMembers": ["A!/B.txt"]
        });
        let plain = Hit::from_value(body.clone()).unwrap();
        let mut portable = body.clone();
        portable["filesystemPathBytes"] = json!(STANDARD.encode(outer));
        let raw = json!({"type": "hitV2", "schemaVersion": 2, "hit": portable});
        let wrapped = Hit::parse(&raw.to_string()).unwrap();
        assert_eq!(plain.identity(), wrapped.identity());
        assert_eq!(plain.identity().id(), wrapped.identity().id());
        assert_eq!(
            HitIdentity::from_value(&wrapped.identity().object()).unwrap(),
            *plain.identity()
        );
        assert_eq!(wrapped.wire_value(), raw);
        assert_eq!(wrapped.exported_path_bytes(), plain.path.as_bytes());
        let mut different = body.clone();
        different["archiveMembers"] = json!(["A", "B.txt"]);
        assert_ne!(
            Hit::from_value(different).unwrap().identity(),
            plain.identity()
        );
        let mut different = body;
        different["filesystemPath"] = json!(composed);
        assert_ne!(
            Hit::from_value(different).unwrap().identity(),
            plain.identity()
        );
    }

    #[test]
    fn rejects_inconsistent_or_incomplete_posix_transport() {
        assert_eq!(
            display_posix_path(b"/tmp/\xe2\x82"),
            "/tmp/\u{fffd}\u{fffd}"
        );
        let body = json!({
            "type": "file", "path": "/a", "filesystemPath": "/a", "isDirectory": false,
            "filesystemPathBytes": STANDARD.encode("/b")
        });
        assert!(Hit::from_value(body.clone()).is_none());
        let mut wrapped = json!({"type": "hitV2", "schemaVersion": 2, "hit": body});
        wrapped["hit"]["filesystemPathBytes"] = json!(STANDARD.encode(b"/a\0"));
        assert!(Hit::from_value(wrapped.clone()).is_none());
        wrapped["hit"]["filesystemPathBytes"] = json!(STANDARD.encode("/a"));
        wrapped["extra"] = json!(1);
        assert!(Hit::from_value(wrapped).is_none());
        assert!(Hit::parse(r#"{"type":"hitV2","schemaVersion":3,"schemaVersion":2,"hit":{"path":"/a","type":"file","isDirectory":false,"filesystemPathBytes":"L2E="}}"#).is_none());
        assert!(Hit::parse(r#"{"path":"/a","type":"file"}"#).is_none());
        assert!(Hit::parse(r#"{"path":"/a","type":"file","isDirectory":1}"#).is_none());
        assert!(Hit::parse(r#"{"path":"/a","type":"file","isDirectory":false,"searchRoot":"/x","searchRootPathBytes":"L3k="}"#).is_none());
    }

    #[cfg(target_os = "linux")]
    #[test]
    fn raw_posix_path_does_not_merge_replacement_characters() {
        fn from_bytes(bytes: &[u8]) -> Hit {
            let path = display_posix_path(bytes);
            Hit::from_value(json!({
                "type": "hitV2", "schemaVersion": 2, "hit": {
                    "type": "file", "isDirectory": false, "path": path,
                    "filesystemPath": path, "filesystemPathBytes": STANDARD.encode(bytes)
                }
            }))
            .unwrap()
        }
        let left = from_bytes(b"/tmp/a\xff");
        let right = from_bytes(b"/tmp/a\xfe");
        assert_eq!(left.path, right.path);
        assert_ne!(left.identity().id(), right.identity().id());
        assert_eq!(left.exported_path_bytes(), b"/tmp/a\xff");
    }

    #[test]
    fn finder_snapshot_preserves_exact_token_and_rejects_changed_facts() {
        let snapshot = r#"{ "schemaVersion":1,"sourceGeneration":{"device":"1","inode":"2","size":"3","modifiedNS":"1234500000000","changedNS":"1234500000000"},"fields":{"finderTags":{"status":"available","values":[{"name":"\ufeffBu\u0308ro","raw":"\ufeffBu\u0308ro\n7","color":7}]},"finderComment":{"status":"absent"}} }"#;
        let line = format!(
            r#"{{"type":"file","path":"/a","isDirectory":false,"size":3,"modified":1234.5,"finderMetadata":{snapshot}}}"#
        );
        let hit = Hit::parse(&line).unwrap();
        assert_eq!(
            hit.projection(None, false)["finderTags"],
            "\u{feff}Bu\u{0308}ro"
        );
        assert_eq!(
            hit.projection(None, false)["finderComment"],
            tr("Nicht gespeichert", "Not stored")
        );
        assert!(hit.jsonl().contains(snapshot));
        assert!(Hit::parse(&line.replace("\"size\":3", "\"size\":3.0")).is_none());
        assert!(Hit::parse(&line.replace("\"size\":3", "\"size\":4,\"size\":3")).is_none());
        assert!(Hit::parse(&line.replace("\"color\":7", "\"color\":7e0")).is_none());
        assert!(Hit::parse(&line.replace("1234.5", "1234.6")).is_none());
    }

    #[test]
    fn group_keys_keep_raw_directory_bytes_and_collapse_by_key() {
        let member = |byte| {
            let mut raw = b"bad-".to_vec();
            raw.push(byte);
            raw.extend_from_slice(b"/file.txt");
            Hit::from_value(json!({
                "type": "member", "path": "/tmp/archive.zip!/bad-�/file.txt", "isDirectory": false,
                "filesystemPath": "/tmp/archive.zip", "archiveMembers": ["bad-�/file.txt"],
                "archiveMemberBytes": [STANDARD.encode(raw)]
            }))
            .unwrap()
        };
        let hits = [member(255), member(254)];
        let (rows, expanded) = project_rows(
            &hits,
            &[0, 1],
            ResultGrouping::Folder,
            &HashSet::new(),
            false,
            "/",
        );
        assert_eq!(expanded, 2);
        let rows = serde_json::to_value(rows).unwrap();
        assert_eq!(rows[0]["title"], rows[2]["title"]);
        assert_ne!(rows[0]["key"], rows[2]["key"]);
        assert_eq!(rows[1]["index"], 1);
        let collapsed = HashSet::from([rows[0]["key"].as_str().unwrap().to_owned()]);
        let (rows, expanded) = project_rows(
            &hits,
            &[0, 1],
            ResultGrouping::Folder,
            &collapsed,
            false,
            "/",
        );
        assert_eq!(expanded, 1);
        let rows = serde_json::to_value(rows).unwrap();
        assert_eq!(rows[2]["index"], 0);
    }

    #[test]
    fn grouping_uses_numerical_titles_while_hits_use_lexical_order() {
        let hits = [file("/a10/value10"), file("/a2/value2")];
        assert_eq!(
            compare_hits(&hits[0], &hits[1], "name", true),
            Ordering::Less
        );
        assert_eq!(
            compare_hits(&hits[0], &hits[1], "name", false),
            Ordering::Greater
        );
        assert_eq!(
            compare_hits(&hits[0], &hits[1], "size", false),
            Ordering::Less
        );
        let (rows, _) = project_rows(
            &hits,
            &[0, 1],
            ResultGrouping::Folder,
            &HashSet::new(),
            false,
            "/",
        );
        assert!(matches!(&rows[0], ProjectionRow::Group { title, .. } if title == "a2"));
        assert!(matches!(&rows[2], ProjectionRow::Group { title, .. } if title == "a10"));
        for compare in [localized_compare, linux_collation::localized_compare] {
            assert_eq!(compare("e\u{301}", "é", false), Ordering::Equal);
            assert_eq!(compare("X2", "X02", true), Ordering::Less);
            assert_eq!(compare("a2", "a10", true), Ordering::Less);
        }
    }
}
