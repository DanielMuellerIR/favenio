use crate::configuration::{
    check_option_syntax, criteria_transport_problem, SearchConfiguration, SearchOption,
    SearchRoots, SearchTextMode,
};
use crate::dates::{has_duplicate_keys, integer};
use crate::hit::{display_posix_path, HitIdentity};
use crate::i18n::tr;
use base64::Engine;
use serde_json::{json, Value};

pub const MAXIMUM_REQUEST_BYTES: usize = 262_144;
pub const MAXIMUM_REPLY_BYTES: usize = 1_048_576;
pub const MAXIMUM_PAGE: usize = 128;

const OPERATIONS: &[&str] = &[
    "capabilities",
    "configuration",
    "configure",
    "start",
    "replace",
    "cancel",
    "status",
    "report",
    "results",
    "select",
    "handoff",
    "handoffStatus",
    "cancelHandoff",
    "captureRecording",
    "openRecording",
];

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ControlError {
    pub code: String,
    pub message: String,
}

impl ControlError {
    pub fn new(code: impl Into<String>, message: impl Into<String>) -> Self {
        Self {
            code: code.into(),
            message: message.into(),
        }
    }

    pub fn invalid(message: impl Into<String>) -> Self {
        Self::new("invalidRequest", message)
    }

    pub fn object(&self) -> Value {
        json!({"code": self.code, "message": self.message})
    }
}

impl std::fmt::Display for ControlError {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str(&self.message)
    }
}

impl std::error::Error for ControlError {}

pub fn capabilities() -> Value {
    json!({
        "protocolVersion": 1, "operations": OPERATIONS,
        "maximumRequestBytes": MAXIMUM_REQUEST_BYTES, "maximumReplyBytes": MAXIMUM_REPLY_BYTES,
        "maximumPage": MAXIMUM_PAGE, "fastraSourceSnapshotSchemaVersion": 1,
        "maximumHandoffBytes": 262_144, "handoffTimeoutSeconds": 30, "recordingSchemaVersion": 10,
        "recordingSchemaVersions": [1, 2, 3, 4, 5, 6, 7, 8, 9, 10],
        "maximumRecordingBytes": crate::recording::MAXIMUM_BYTES,
        "maximumRecordingHits": crate::recording::MAXIMUM_HITS,
        "configurationSchemaVersions": [1, 2, 3, 4, 5, 6, 7, 8, 9], "maximumSearchRoots": 16,
        "maximumSearchRootBytes": 4096, "maximumSearchRootsBytes": 65_536,
        "criteriaSchemaVersion": 3, "criteriaSchemaVersions": [1, 2, 3], "dateRangeSchemaVersion": 1,
        "finderMetadataSchemaVersion": 1, "localContentSchemaVersion": 1, "ocrSchemaVersion": 1,
        "pdfOCRSchemaVersion": 1, "pptxOCRSchemaVersion": 1, "maximumCriteriaBytes": 65_536,
        "textEncodings": ["utf-8", "auto", "utf-16-le", "utf-16-be", "windows-1252", "iso-8859-1", "mac-roman"]
    })
}

pub fn linux_capabilities() -> Value {
    let mut value = capabilities();
    value["finderMetadataSnapshotSchemaVersion"] = json!(1);
    value["portableRecordingSchemaVersion"] = json!(1);
    value["finderMetadataSchemaVersion"] = json!(0);
    value["localContentSchemaVersion"] = json!(0);
    value
}

pub(crate) fn is_uuid(text: &str) -> bool {
    text.len() == 36
        && text.bytes().enumerate().all(|(index, byte)| match index {
            8 | 13 | 18 | 23 => byte == b'-',
            _ => byte.is_ascii_hexdigit(),
        })
}

pub(crate) fn nonnegative_integer(value: &Value) -> Option<i64> {
    integer(value).filter(|number| *number >= 0)
}

pub fn validate_request(raw: &[u8]) -> Result<Value, ControlError> {
    let invalid = || {
        ControlError::invalid(tr(
            "Ungültiger oder zu großer Steuerungsauftrag.",
            "Invalid or oversized control request.",
        ))
    };
    if raw.len() > MAXIMUM_REQUEST_BYTES || has_duplicate_keys(raw) {
        return Err(invalid());
    }
    let value: Value = serde_json::from_slice(raw).map_err(|_| invalid())?;
    let object = value.as_object().ok_or_else(invalid)?;
    let operation = value["operation"].as_str().unwrap_or_default();
    if integer(&value["version"]) != Some(1)
        || !value["id"].as_str().is_some_and(is_uuid)
        || !OPERATIONS.contains(&operation)
        || !value["deadline"].as_f64().is_some_and(f64::is_finite)
    {
        return Err(ControlError::invalid(tr(
            "Ungültiger Steuerungsauftrag (Version, UUID, Operation oder Frist).",
            "Invalid control request (version, UUID, operation, or deadline).",
        )));
    }
    let fields: &[&str] = match operation {
        "start" | "replace" => &["dateReferenceTime"],
        "configure" => &["configuration"],
        "captureRecording" | "report" | "cancel" => &["runID"],
        "openRecording" => &["recording"],
        "results" => &["runID", "generation", "offset", "limit"],
        "select" | "handoff" => &["runID", "identity"],
        "handoffStatus" | "cancelHandoff" => &["jobID"],
        _ => &[],
    };
    let common = [
        "version",
        "id",
        "operation",
        "deadline",
        "runtimeID",
        "windowID",
    ];
    if object.iter().any(|(key, field)| {
        field.is_null() || !(common.contains(&key.as_str()) || fields.contains(&key.as_str()))
    }) {
        return Err(ControlError::invalid(tr(
            "Unbekannte oder leere Auftragsfelder.",
            "Unknown or empty request fields.",
        )));
    }
    for key in ["runtimeID", "windowID"] {
        if object
            .get(key)
            .is_some_and(|id| !id.as_str().is_some_and(is_uuid))
        {
            return Err(ControlError::invalid(tr(
                "Ungültige Zielkennung.",
                "Invalid target identifier.",
            )));
        }
    }
    Ok(value)
}

#[derive(Clone, Debug)]
pub struct ControlSearchInput {
    pub pattern: String,
    pub roots: SearchRoots,
    pub options: SearchConfiguration,
}

impl ControlSearchInput {
    pub fn object(&self) -> Value {
        let mut value = self.transport_configuration();
        let version = if self.options.pptx_ocr {
            9
        } else if self.roots.raw_bytes.is_some() {
            8
        } else if self.options.pdf_ocr {
            7
        } else if self.options.ocr {
            6
        } else if self.options.local_only {
            5
        } else if self.options.requires_finder_metadata() {
            4
        } else if self.options.requires_date_ranges() {
            3
        } else if self.roots.paths.len() != 1 {
            2
        } else {
            let roots = value.as_object_mut().unwrap().remove("roots").unwrap();
            value["root"] = roots[0].clone();
            return value;
        };
        value["schemaVersion"] = json!(version);
        value
    }

    pub fn transport_configuration(&self) -> Value {
        let options: Vec<_> = self
            .options
            .options()
            .iter()
            .map(|option| json!({"name": option.name, "value": option.value}))
            .collect();
        let mut value =
            json!({"pattern": self.pattern, "roots": self.roots.paths, "options": options});
        if let Some(bytes) = self.roots.encoded_raw_bytes() {
            value["rootBytes"] = json!(bytes);
        }
        value
    }

    pub fn handoff_configuration(
        &self,
        continuation: Option<&Value>,
    ) -> Result<Value, ControlError> {
        let mut value = self.transport_configuration();
        if self.options.requires_date_ranges() {
            let continuation = continuation.ok_or_else(|| {
                ControlError::invalid(tr(
                    "Kalendergrenzen stehen noch nicht fest.",
                    "Calendar bounds are not yet resolved.",
                ))
            })?;
            value["continuation"] = continuation.clone();
        }
        Ok(value)
    }

    pub fn decode(value: &Value, metadata_fields: &[String]) -> Result<Self, ControlError> {
        let invalid = || {
            ControlError::invalid(tr(
                "Konfiguration braucht Muster, Suchbereiche und Optionen.",
                "Configuration requires pattern, search locations, and options.",
            ))
        };
        let config = value.as_object().ok_or_else(invalid)?;
        let pattern = value["pattern"]
            .as_str()
            .filter(|text| !text.contains('\0'))
            .ok_or_else(invalid)?;
        let pairs = value["options"].as_array().ok_or_else(invalid)?;
        if pairs.iter().any(|pair| {
            !pair
                .as_object()
                .is_some_and(|fields| fields.values().all(Value::is_string))
        }) {
            return Err(invalid());
        }

        let invalid_roots = || {
            ControlError::invalid(tr(
                "Ungültige oder zu große Suchbereichsliste (Konfigurationsformat 2).",
                "Invalid or oversized search location list (configuration format 2).",
            ))
        };
        let version = integer(&value["schemaVersion"]).unwrap_or(0);
        let root_bytes = config.get("rootBytes");
        let raw_paths = root_bytes
            .and_then(|values| serde_json::from_value::<Vec<String>>(values.clone()).ok());
        let roots = if config.len() == 3 && config.contains_key("root") {
            let root = value["root"].as_str().ok_or_else(invalid_roots)?;
            SearchRoots::new(vec![root.to_owned()], None, false).map_err(ControlError::invalid)?
        } else {
            if !(2..=9).contains(&version)
                || !config.contains_key("schemaVersion")
                || !config.contains_key("roots")
                || config.len() != 4 + usize::from(root_bytes.is_some())
            {
                return Err(invalid_roots());
            }
            let paths: Vec<String> =
                serde_json::from_value(value["roots"].clone()).map_err(|_| invalid_roots())?;
            let with_bytes = raw_paths
                .clone()
                .and_then(|bytes| SearchRoots::new(paths.clone(), Some(bytes), true).ok());
            with_bytes
                .map(Ok)
                .unwrap_or_else(|| SearchRoots::new(paths, None, true))
                .map_err(|_| invalid_roots())?
        };

        let invalid_option = || {
            ControlError::invalid(tr(
                "Unbekannte, doppelte oder ungültige Suchoption.",
                "Unknown, duplicate, or invalid search option.",
            ))
        };
        let options: Vec<SearchOption> = pairs
            .iter()
            .map(|pair| {
                let fields = pair.as_object().ok_or_else(invalid_option)?;
                let name = pair["name"].as_str().ok_or_else(invalid_option)?;
                let text = pair["value"].as_str().ok_or_else(invalid_option)?;
                if fields.len() != 2
                    || name == "field" && !metadata_fields.iter().any(|field| field == text)
                    || matches!(name, "term" | "exclude")
                        && (text.is_empty()
                            || text.contains([
                                '\n', '\r', '\u{000b}', '\u{000c}', '\u{0085}', '\u{2028}',
                                '\u{2029}',
                            ]))
                {
                    return Err(invalid_option());
                }
                Ok(SearchOption {
                    name: name.to_owned(),
                    value: text.to_owned(),
                })
            })
            .collect::<Result<_, _>>()?;
        check_option_syntax(&options).map_err(ControlError::invalid)?;
        let configuration = SearchConfiguration::from_validated_options(&options);
        if configuration.requires_date_ranges() && version < 3
            || configuration.date_reference_time.is_some() && !configuration.requires_date_ranges()
        {
            return Err(ControlError::invalid(tr(
                "Kalenderbereiche benötigen Konfigurationsformat 3.",
                "Calendar ranges require configuration format 3.",
            )));
        }
        if configuration.requires_finder_metadata() && version < 4 {
            return Err(ControlError::invalid(tr(
                "Finder-Eigenschaften benötigen Konfigurationsformat 4.",
                "Finder properties require configuration format 4.",
            )));
        }
        if configuration.local_only && version < 5 {
            return Err(ControlError::invalid(tr(
                "Lokale Inhalte benötigen Konfigurationsformat 5.",
                "Local content requires configuration format 5.",
            )));
        }
        if configuration.pptx_ocr != (version == 9) {
            return Err(ControlError::invalid(tr(
                "PPTX-Bild-OCR benötigt Konfigurationsformat 9.",
                "PPTX image OCR requires configuration format 9.",
            )));
        }
        if configuration.pdf_ocr && version < 7 {
            return Err(ControlError::invalid(tr(
                "PDF-OCR benötigt Konfigurationsformat 7.",
                "PDF OCR requires configuration format 7.",
            )));
        }
        if configuration.ocr && version < 6 {
            return Err(ControlError::invalid(tr(
                "OCR benötigt Konfigurationsformat 6.",
                "OCR requires configuration format 6.",
            )));
        }
        if let Some(problem) = criteria_transport_problem(&options) {
            return Err(ControlError::invalid(problem));
        }
        if configuration.metadata_field.is_some() && configuration.mode != SearchTextMode::Metadata
        {
            return Err(ControlError::invalid(tr(
                "Ein Metadatenfeld braucht den Metadatenmodus.",
                "A metadata field requires metadata mode.",
            )));
        }
        if root_bytes.is_some() {
            if !(8..=9).contains(&version)
                || raw_paths
                    .as_ref()
                    .is_none_or(|paths| paths.len() != roots.paths.len())
            {
                return Err(ControlError::invalid(tr(
                    "POSIX-Wurzeln brauchen Konfigurationsformat 8.",
                    "POSIX roots require configuration format 8.",
                )));
            }
            let raw = roots.raw_bytes.as_ref().ok_or_else(|| {
                ControlError::invalid(tr("Ungültige POSIX-Wurzeln.", "Invalid POSIX roots."))
            })?;
            if cfg!(target_os = "macos")
                && raw.iter().any(|bytes| std::str::from_utf8(bytes).is_err())
            {
                return Err(ControlError::new(
                    "unsupported",
                    tr(
                        "Nicht als UTF-8 lesbare Linux-Suchwurzeln können in AppKit nicht übernommen werden. Den Stand unter Linux öffnen.",
                        "Non-UTF-8 Linux search roots cannot be opened in AppKit. Open this snapshot on Linux.",
                    ),
                ));
            }
        } else if version == 8 {
            return Err(ControlError::invalid(tr(
                "POSIX-Wurzeln fehlen.",
                "POSIX roots are missing.",
            )));
        }
        Ok(Self {
            pattern: pattern.to_owned(),
            roots,
            options: configuration,
        })
    }
}

pub fn parse_identity(value: &Value) -> Result<HitIdentity, ControlError> {
    let invalid =
        || ControlError::invalid(tr("Ungültige Trefferidentität.", "Invalid hit identity."));
    let object = value.as_object().ok_or_else(invalid)?;
    let fields = [
        "filesystemPath",
        "archiveMembers",
        "archiveMemberBytes",
        "filesystemPathBytes",
    ];
    if object.keys().any(|key| !fields.contains(&key.as_str())) {
        return Err(invalid());
    }
    let path = value["filesystemPath"].as_str().ok_or_else(invalid)?;
    let members: Vec<String> =
        serde_json::from_value(value["archiveMembers"].clone()).map_err(|_| invalid())?;
    let bytes: Vec<String> =
        serde_json::from_value(value["archiveMemberBytes"].clone()).map_err(|_| invalid())?;
    let base64 = &base64::engine::general_purpose::STANDARD;
    // Die alten Archividentitäten tragen die ursprüngliche Base64-Schreibweise.
    let archive_base64 = base64::engine::GeneralPurpose::new(
        &base64::alphabet::STANDARD,
        base64::engine::general_purpose::PAD.with_decode_allow_trailing_bits(true),
    );
    if (!bytes.is_empty() && bytes.len() != members.len())
        || bytes.iter().any(|raw| archive_base64.decode(raw).is_err())
    {
        return Err(invalid());
    }
    let raw = object
        .get("filesystemPathBytes")
        .map(|field| {
            let invalid = || {
                ControlError::invalid(tr(
                    "Ungültige POSIX-Trefferidentität.",
                    "Invalid POSIX hit identity.",
                ))
            };
            let text = field.as_str().ok_or_else(invalid)?;
            let bytes = base64.decode(text).map_err(|_| invalid())?;
            if !bytes.starts_with(b"/")
                || bytes.contains(&0)
                || base64.encode(&bytes) != text
                || display_posix_path(&bytes) != path
            {
                return Err(invalid());
            }
            Ok(bytes)
        })
        .transpose()?;
    Ok(HitIdentity {
        filesystem_path: path.to_owned(),
        archive_members: members,
        archive_member_bytes: bytes,
        filesystem_path_bytes: raw,
    })
}
