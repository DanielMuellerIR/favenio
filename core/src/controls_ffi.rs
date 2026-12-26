use crate::configuration::{SearchConfiguration, SearchOption, SearchRoots};
use crate::control::{
    capabilities, parse_identity, validate_request, ControlError, ControlSearchInput,
    MAXIMUM_REPLY_BYTES, MAXIMUM_REQUEST_BYTES,
};
use crate::hit::Hit;
use crate::i18n::tr;
use crate::recording::{SearchRecording, MAXIMUM_HITS};
use serde::Deserialize;
use serde_json::{value::RawValue, Value};
use std::panic::catch_unwind;
use std::ptr;

pub struct FavenioControlResponse {
    ok: bool,
    bytes: Vec<u8>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct ConfigurationWire {
    pattern: String,
    roots: Vec<String>,
    root_bytes: Option<Vec<String>>,
    options: Vec<SearchOption>,
}

impl ConfigurationWire {
    fn into_input(self) -> Result<ControlSearchInput, ControlError> {
        let raw_bytes = self
            .root_bytes
            .as_ref()
            .map(|raw| SearchRoots::decode_raw_paths(raw, &self.roots))
            .transpose()
            .map_err(ControlError::invalid)?;
        Ok(ControlSearchInput {
            pattern: self.pattern,
            roots: SearchRoots {
                paths: self.roots,
                raw_bytes,
            },
            options: SearchConfiguration::from_validated_options(&self.options),
        })
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct RecordingWire<'a> {
    configuration: ConfigurationWire,
    #[serde(rename = "runID")]
    run_id: String,
    started_at: f64,
    captured_at: f64,
    state: String,
    warning_count: i64,
    error: Option<String>,
    #[serde(borrow)]
    hits: Vec<&'a RawValue>,
    selection: Vec<Value>,
    date_resolution: Option<Value>,
}

impl RecordingWire<'_> {
    fn into_recording(self) -> Result<SearchRecording, ControlError> {
        if self.hits.len() > MAXIMUM_HITS || self.selection.len() > MAXIMUM_HITS {
            return Err(ControlError::new(
                "capacity",
                tr(
                    "Aufzeichnung ist auf 128 Treffer begrenzt; kein stilles Abschneiden.",
                    "Recording is limited to 128 hits; no silent truncation.",
                ),
            ));
        }
        let input = self.configuration.into_input()?;
        let hits = self
            .hits
            .into_iter()
            .map(|raw_hit| {
                Hit::parse_bytes(raw_hit.get().as_bytes()).ok_or_else(|| {
                    ControlError::invalid(tr(
                        "Ungültiger Treffer in der Suchaufzeichnung.",
                        "Invalid hit in search recording.",
                    ))
                })
            })
            .collect::<Result<_, _>>()?;
        let selection = self
            .selection
            .iter()
            .map(parse_identity)
            .collect::<Result<_, _>>()?;
        Ok(SearchRecording {
            input,
            run_id: self.run_id,
            started_at: self.started_at,
            captured_at: self.captured_at,
            state: self.state,
            warning_count: self.warning_count,
            error: self.error,
            hits,
            selection,
            date_resolution: self.date_resolution,
        })
    }
}

fn encode(value: &Value) -> Result<Vec<u8>, ControlError> {
    serde_json::to_vec(value).map_err(|_| {
        ControlError::new(
            "delivery",
            tr(
                "Antwort konnte nicht kodiert werden.",
                "Response could not be encoded.",
            ),
        )
    })
}

fn invalid_control_request() -> ControlError {
    ControlError::invalid(tr(
        "Ungültiger oder zu großer Steuerungsauftrag.",
        "Invalid or oversized control request.",
    ))
}

fn dispatch(operation: u32, data: &[u8], fields: &[String]) -> Result<Vec<u8>, ControlError> {
    let invalid = invalid_control_request;
    let decode = || serde_json::from_slice::<Value>(data).map_err(|_| invalid());
    match operation {
        1 => encode(&capabilities()),
        2 => {
            validate_request(data)?;
            // openRecording braucht die ursprünglichen Finder-JSON-Tokens.
            Ok(data.to_vec())
        }
        3 => encode(&ControlSearchInput::decode(&decode()?, fields)?.transport_configuration()),
        4 => {
            let input: ConfigurationWire = serde_json::from_slice(data).map_err(|_| invalid())?;
            encode(&input.into_input()?.object())
        }
        5 => {
            let identity = parse_identity(&decode()?)?;
            if cfg!(target_os = "macos")
                && std::str::from_utf8(identity.filesystem_path_data()).is_err()
            {
                return Err(ControlError::new(
                    "unsupported",
                    tr(
                        "Nicht als UTF-8 lesbare Treffer können in AppKit nicht übernommen werden.",
                        "Non-UTF-8 hits cannot be opened in AppKit.",
                    ),
                ));
            }
            encode(&identity.object())
        }
        6 => SearchRecording::decode(data, fields)?.encode_for_adapter(),
        7 => SearchRecording::decode_file(data, fields)?.encode_for_adapter(),
        8 => {
            let input: RecordingWire = serde_json::from_slice(data).map_err(|_| invalid())?;
            input.into_recording()?.encode()
        }
        9 => {
            let recording = SearchRecording::decode(data, fields)?;
            if recording
                .hits
                .iter()
                .any(|hit| hit.finder_metadata.is_some())
            {
                return Err(ControlError::invalid(tr(
                    "Finder-Belege brauchen die ursprüngliche Suchaufzeichnung.",
                    "Finder evidence requires the original search recording.",
                )));
            }
            recording.encode_for_adapter()
        }
        _ => Err(invalid()),
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_control_execute(
    operation: u32,
    data: *const u8,
    count: usize,
    metadata_fields: *const u8,
    metadata_count: usize,
) -> *mut FavenioControlResponse {
    catch_unwind(|| {
        let invalid = invalid_control_request;
        let result = (|| {
            let checked = |data: *const u8, count: usize, limit: usize| {
                if count == 0 {
                    return Ok(&[][..]);
                }
                if count > limit || data.is_null() {
                    return Err(invalid());
                }
                // Der Aufrufer hält den unveränderlichen Puffer für diesen Aufruf.
                Ok(unsafe { std::slice::from_raw_parts(data, count) })
            };
            let data = checked(data, count, MAXIMUM_REPLY_BYTES)?;
            let raw_fields = checked(metadata_fields, metadata_count, MAXIMUM_REQUEST_BYTES)?;
            let fields: Vec<String> = if raw_fields.is_empty() {
                Vec::new()
            } else {
                serde_json::from_slice(raw_fields).map_err(|_| invalid())?
            };
            dispatch(operation, data, &fields)
        })();
        let (ok, bytes) = match result {
            Ok(bytes) => (true, bytes),
            Err(error) => (false, encode(&error.object()).unwrap_or_default()),
        };
        Box::into_raw(Box::new(FavenioControlResponse { ok, bytes }))
    })
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_control_response_ok(
    response: *const FavenioControlResponse,
) -> bool {
    unsafe { response.as_ref() }.is_some_and(|response| response.ok)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_control_response_bytes(
    response: *const FavenioControlResponse,
    count: *mut usize,
) -> *const u8 {
    let Some(response) = (unsafe { response.as_ref() }) else {
        return ptr::null();
    };
    if let Some(count) = unsafe { count.as_mut() } {
        *count = response.bytes.len();
    }
    response.bytes.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn favenio_control_response_release(response: *mut FavenioControlResponse) {
    if !response.is_null() {
        drop(unsafe { Box::from_raw(response) });
    }
}
