use crate::configuration::{SearchRoots, SearchTextEncoding};
use crate::control::{
    is_uuid, nonnegative_integer, parse_identity, ControlError, ControlSearchInput,
    MAXIMUM_REQUEST_BYTES,
};
use crate::dates::{bound, has_duplicate_keys, integer, resolution};
use crate::hit::{Hit, HitIdentity};
use crate::i18n::tr;
use serde::{Deserialize, Serialize};
use serde_json::{json, value::RawValue, Map, Value};
use std::collections::{HashMap, HashSet};

pub const MAXIMUM_BYTES: usize = 196_608;
pub const MAXIMUM_HITS: usize = 128;

const FIELDS: &[&str] = &[
    "schemaVersion",
    "configuration",
    "runID",
    "startedAt",
    "capturedAt",
    "state",
    "warningCount",
    "error",
    "hits",
    "selection",
    "dateResolution",
    "finderMetadataCapability",
    "localContentCapability",
    "ocrCapability",
    "pdfOCRCapability",
    "pptxOCRCapability",
];

const PORTABLE_ENCODINGS: &[&str] = &[
    "poppler-text-v1",
    "tesseract-ocr-text-v1",
    "poppler-tesseract-text-v1",
];

const PPTX_OCR_ENCODINGS: &[&str] = &["pptx-vision-text-v1", "pptx-tesseract-text-v1"];

pub struct SearchRecording {
    pub input: ControlSearchInput,
    pub run_id: String,
    pub started_at: f64,
    pub captured_at: f64,
    pub state: String,
    pub warning_count: i64,
    pub error: Option<String>,
    pub hits: Vec<Hit>,
    pub selection: Vec<HitIdentity>,
    pub date_resolution: Option<Value>,
}

#[derive(Deserialize)]
struct RecordingRows<'a> {
    #[serde(borrow)]
    hits: Vec<&'a RawValue>,
}

#[derive(Deserialize)]
struct RecordingWrapper<'a> {
    #[serde(borrow)]
    recording: &'a RawValue,
}

#[derive(Serialize)]
struct RecordingOutput {
    #[serde(flatten)]
    fields: Map<String, Value>,
    hits: Vec<Box<RawValue>>,
}

fn invalid() -> ControlError {
    ControlError::invalid(tr(
        "Ungültiger oder zu großer aufgezeichneter Suchstand.",
        "Invalid or oversized recorded search snapshot.",
    ))
}

fn portable_hit(hit: &Hit) -> bool {
    hit.identity().filesystem_path_bytes.is_some()
        || PORTABLE_ENCODINGS.contains(&hit.content_encoding.as_deref().unwrap_or_default())
}

fn finder_in_wire(value: &Value) -> bool {
    let value = if value["type"] == "hitV2" {
        &value["hit"]
    } else {
        value
    };
    value.get("finderMetadata").is_some()
}

pub fn carry_hit(roots: &SearchRoots, hit: Hit, legacy: bool) -> Option<Hit> {
    if let Some(source) = &hit.search_root_bytes {
        return roots.path_bytes().any(|path| path == source).then_some(hit);
    }
    if roots.paths.len() == 1 {
        let root = &roots.paths[0];
        let bytes = roots.path_bytes().next()?;
        Some(hit.with_search_root(root, Some(bytes)))
    } else {
        legacy.then_some(hit)
    }
}

impl SearchRecording {
    pub fn encode(&self) -> Result<Vec<u8>, ControlError> {
        self.encode_with_limit(
            MAXIMUM_BYTES,
            tr(
                "Aufzeichnung überschreitet 192 KiB.",
                "Recording exceeds 192 KiB.",
            ),
        )
    }

    pub(crate) fn encode_for_adapter(&self) -> Result<Vec<u8>, ControlError> {
        // Alte Dateien lassen die einzige Suchwurzel je Treffer implizit.
        // Die interne Darstellung ergänzt sie, ggf. als JSON-Text und Base64.
        const LIMIT: usize = MAXIMUM_REQUEST_BYTES
            + MAXIMUM_HITS * crate::configuration::SearchRoots::MAXIMUM_PATH_BYTES * 8;
        self.encode_with_limit(
            LIMIT,
            tr(
                "Interne Suchaufzeichnung überschreitet das Antwortlimit.",
                "Internal search recording exceeds the response limit.",
            ),
        )
    }

    fn encode_with_limit(&self, limit: usize, message: &str) -> Result<Vec<u8>, ControlError> {
        let too_large = || ControlError::new("capacity", message);
        if self.hits.len() > MAXIMUM_HITS || self.selection.len() > MAXIMUM_HITS {
            return Err(too_large());
        }
        let options = &self.input.options;
        let finder = options.requires_finder_metadata()
            || self.hits.iter().any(|hit| finder_in_wire(&hit.raw));
        let portable = self.input.roots.raw_bytes.is_some() || self.hits.iter().any(portable_hit);
        let version = if options.pptx_ocr {
            10
        } else if portable {
            9
        } else if options.pdf_ocr {
            8
        } else if options.ocr {
            7
        } else if options.local_only {
            6
        } else if finder {
            5
        } else if options.requires_date_ranges() {
            4
        } else if self.input.roots.paths.len() > 1 {
            3
        } else if options.requires_transport_version2() {
            2
        } else {
            1
        };
        let mut fields = json!({
            "schemaVersion": version, "configuration": self.input.object(), "runID": self.run_id,
            "startedAt": self.started_at, "capturedAt": self.captured_at, "state": self.state,
            "warningCount": self.warning_count,
            "selection": self.selection.iter().map(HitIdentity::object).collect::<Vec<_>>(),
        });
        if let Some(error) = &self.error {
            fields["error"] = json!(error);
        }
        for (capability, enabled) in [
            ("finderMetadataCapability", finder),
            ("localContentCapability", options.local_only),
            ("ocrCapability", options.ocr),
            ("pdfOCRCapability", options.pdf_ocr),
            ("pptxOCRCapability", options.pptx_ocr),
        ] {
            if enabled {
                fields[capability] = json!(1);
            }
        }
        if options.requires_date_ranges() {
            fields["dateResolution"] = self.date_resolution.clone().unwrap_or(Value::Null);
        }
        // Finder-Belege behalten beim Schreiben die ursprünglichen JSON-Tokens.
        let mut hits = Vec::with_capacity(self.hits.len());
        let mut hit_bytes = 0;
        for hit in &self.hits {
            let mut raw = hit.recording_json();
            raw.truncate(raw.trim_end().len());
            hit_bytes += raw.len();
            if hit_bytes > limit {
                return Err(too_large());
            }
            hits.push(RawValue::from_string(raw).map_err(|_| invalid())?);
        }
        let Value::Object(fields) = fields else {
            unreachable!()
        };
        let encoded =
            serde_json::to_vec(&RecordingOutput { fields, hits }).map_err(|_| invalid())?;
        if encoded.len() > limit {
            return Err(too_large());
        }
        Ok(encoded)
    }

    pub fn decode_file(raw: &[u8], metadata_fields: &[String]) -> Result<Self, ControlError> {
        let invalid = || {
            ControlError::invalid(tr(
                "Ungültige Suchaufzeichnung.",
                "Invalid search recording.",
            ))
        };
        if raw.len() > MAXIMUM_REQUEST_BYTES || has_duplicate_keys(raw) {
            return Err(invalid());
        }
        let value: Value = serde_json::from_slice(raw).map_err(|_| invalid())?;
        let object = value.as_object().ok_or_else(invalid)?;
        if !object.contains_key("recording") {
            return Self::decode(raw, metadata_fields);
        }
        if object.len() != 3
            || integer(&value["schemaVersion"]) != Some(1)
            || !value["actions"]
                .as_array()
                .is_some_and(|actions| actions.len() <= 32 && actions.iter().all(Value::is_object))
        {
            return Err(invalid());
        }
        let wrapper: RecordingWrapper = serde_json::from_slice(raw).map_err(|_| invalid())?;
        Self::decode(wrapper.recording.get().as_bytes(), metadata_fields)
    }

    pub fn decode(raw: &[u8], metadata_fields: &[String]) -> Result<Self, ControlError> {
        if raw.len() > MAXIMUM_BYTES || has_duplicate_keys(raw) {
            return Err(invalid());
        }
        let value: Value = serde_json::from_slice(raw).map_err(|_| invalid())?;
        let object = value.as_object().ok_or_else(invalid)?;
        if object.keys().any(|key| !FIELDS.contains(&key.as_str()))
            || serde_json::to_vec(&value).map_err(|_| invalid())?.len() > MAXIMUM_BYTES
        {
            return Err(invalid());
        }
        let version = integer(&value["schemaVersion"])
            .filter(|v| (1..=10).contains(v))
            .ok_or_else(invalid)?;
        let run_id = value["runID"]
            .as_str()
            .filter(|id| is_uuid(id))
            .ok_or_else(invalid)?;
        let started_at = value["startedAt"]
            .as_f64()
            .filter(|time| time.is_finite() && *time >= 0.0)
            .ok_or_else(invalid)?;
        let captured_at = value["capturedAt"]
            .as_f64()
            .filter(|time| time.is_finite() && *time >= started_at)
            .ok_or_else(invalid)?;
        let state = value["state"]
            .as_str()
            .filter(|state| ["completed", "warnings", "cancelled", "failed"].contains(state))
            .ok_or_else(invalid)?;
        let warning_count = nonnegative_integer(&value["warningCount"]).ok_or_else(invalid)?;
        let error = object
            .get("error")
            .map(|error| error.as_str().ok_or_else(invalid))
            .transpose()?;
        if (state == "failed") != error.is_some()
            || state == "completed" && warning_count != 0
            || state == "warnings" && warning_count == 0
        {
            return Err(invalid());
        }
        let rows = value["hits"]
            .as_array()
            .filter(|rows| rows.len() <= MAXIMUM_HITS)
            .ok_or_else(invalid)?;
        let selected = value["selection"]
            .as_array()
            .filter(|rows| rows.len() <= MAXIMUM_HITS)
            .ok_or_else(invalid)?;
        let input = ControlSearchInput::decode(&value["configuration"], metadata_fields)?;
        let options = &input.options;
        let finder = options.requires_finder_metadata() || rows.iter().any(finder_in_wire);
        if version < 2 && options.text_encoding != SearchTextEncoding::Utf8
            || version < 3 && value["configuration"].get("schemaVersion").is_some()
            || version < 4 && options.requires_date_ranges()
            || version < 5 && finder
            || version < 6 && options.local_only
            || version < 7 && options.ocr
            || version < 8 && options.pdf_ocr
            || options.pptx_ocr != (version == 10)
        {
            return Err(invalid());
        }
        for (capability, enabled, required_version) in [
            ("finderMetadataCapability", finder || version == 5, 5),
            ("localContentCapability", options.local_only, 6),
            ("ocrCapability", options.ocr, 7),
            ("pdfOCRCapability", options.pdf_ocr, 8),
            ("pptxOCRCapability", options.pptx_ocr, 10),
        ] {
            if enabled {
                if version < required_version || integer(&value[capability]) != Some(1) {
                    return Err(invalid());
                }
            } else if version == required_version || object.contains_key(capability) {
                return Err(invalid());
            }
        }

        let raw_rows: RecordingRows = serde_json::from_slice(raw).map_err(|_| invalid())?;
        let mut hits = Vec::with_capacity(rows.len());
        for raw_row in raw_rows.hits {
            let hit = Hit::parse_bytes(raw_row.get().as_bytes()).ok_or_else(invalid)?;
            let encoding = hit.content_encoding.as_deref().unwrap_or_default();
            let path = &hit.identity().filesystem_path;
            if !path.starts_with('/')
                || path.contains('\0')
                || encoding == "vision-ocr-text-v1" && !(version >= 7 && options.ocr)
                || encoding == "pdfkit-vision-text-v1" && !(version >= 8 && options.pdf_ocr)
                || PPTX_OCR_ENCODINGS.contains(&encoding) && version != 10
                || version < 9 && portable_hit(&hit)
            {
                return Err(invalid());
            }
            parse_identity(&hit.identity().object())?;
            hits.push(carry_hit(&input.roots, hit, false).ok_or_else(invalid)?);
        }
        let identities: HashSet<_> = hits.iter().map(Hit::identity).collect();
        if identities.len() != hits.len() {
            return Err(invalid());
        }
        let selection = selected
            .iter()
            .map(parse_identity)
            .collect::<Result<Vec<_>, _>>()?;
        let unique: HashSet<_> = selection.iter().collect();
        if unique.len() != selection.len() || !unique.is_subset(&identities) {
            return Err(invalid());
        }
        let date_resolution = if options.requires_date_ranges() {
            if options.date_reference_time.is_none() {
                return Err(invalid());
            }
            let proof = object.get("dateResolution").ok_or_else(invalid)?;
            if proof.is_null() {
                if !hits.is_empty() || !matches!(state, "failed" | "cancelled") {
                    return Err(invalid());
                }
                None
            } else {
                let proof = resolution(proof)
                    .filter(|proof| bound(proof, options))
                    .ok_or_else(invalid)?;
                Some(proof)
            }
        } else {
            if version == 4 || object.contains_key("dateResolution") {
                return Err(invalid());
            }
            None
        };
        Ok(Self {
            input,
            run_id: run_id.to_owned(),
            started_at,
            captured_at,
            state: state.to_owned(),
            warning_count,
            error: error.map(str::to_owned),
            hits,
            selection,
            date_resolution,
        })
    }

    pub fn selection_indices(&self) -> Vec<usize> {
        let indices: HashMap<_, _> = self
            .hits
            .iter()
            .enumerate()
            .map(|(index, hit)| (hit.identity(), index))
            .collect();
        self.selection
            .iter()
            .filter_map(|identity| indices.get(identity).copied())
            .collect()
    }
}
