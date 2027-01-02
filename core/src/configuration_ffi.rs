use crate::{
    configuration::{
        catalog, criteria_transport_problem, decode_template_options, decode_templates,
        encode_template_options, encode_templates, metadata_field_list, parse_pixel_limit,
        pixel_fields, template_finder_scope, ArgumentFlags, SearchConfiguration, SearchOption,
        SearchRoots, SearchTemplate, SearchTemplateStore,
    },
    criteria, dates,
    i18n::tr,
};
use base64::{engine::general_purpose::STANDARD, Engine};
use serde_json::{json, Value};
use std::{
    ffi::OsStr,
    panic::{catch_unwind, AssertUnwindSafe},
    path::{Path, PathBuf},
    ptr,
};

const REQUEST_MAXIMUM_BYTES: usize = 16 * 1024 * 1024;

fn bad_config() -> &'static str {
    tr(
        "Ungültige Suchkonfiguration.",
        "Invalid search configuration.",
    )
}

fn bad_template() -> &'static str {
    tr("Ungültige Vorlagendaten.", "Invalid template data.")
}

pub struct FavenioConfigurationResponse(Vec<u8>);

#[no_mangle]
pub unsafe extern "C" fn favenio_configuration_call(
    request: *const u8,
    count: usize,
) -> *mut FavenioConfigurationResponse {
    catch_unwind(AssertUnwindSafe(|| {
        if request.is_null() || count > REQUEST_MAXIMUM_BYTES {
            return None;
        }
        let bytes = unsafe { std::slice::from_raw_parts(request, count) };
        let outcome = serde_json::from_slice(bytes)
            .map_err(|_| bad_config().to_owned())
            .and_then(perform);
        let response = match outcome {
            Ok(value) => json!({"ok":true, "result":value}),
            Err(error) => json!({"ok":false, "error":error}),
        };
        let encoded = serde_json::to_vec(&response).ok()?;
        Some(Box::into_raw(Box::new(FavenioConfigurationResponse(
            encoded,
        ))))
    }))
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_configuration_response_bytes(
    response: *const FavenioConfigurationResponse,
    count: *mut usize,
) -> *const u8 {
    let Some(response) = (unsafe { response.as_ref() }) else {
        return ptr::null();
    };
    if let Some(count) = unsafe { count.as_mut() } {
        *count = response.0.len();
    }
    response.0.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn favenio_configuration_response_release(
    response: *mut FavenioConfigurationResponse,
) {
    if !response.is_null() {
        drop(unsafe { Box::from_raw(response) });
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_configuration_has_duplicate_keys(
    data: *const u8,
    count: usize,
) -> u8 {
    if count == 0 {
        return 0;
    }
    if data.is_null() || count > REQUEST_MAXIMUM_BYTES {
        return 1;
    }
    catch_unwind(|| {
        let bytes = unsafe { std::slice::from_raw_parts(data, count) };
        u8::from(dates::has_duplicate_keys(bytes))
    })
    .unwrap_or(1)
}

fn options(request: &Value) -> Result<Vec<SearchOption>, String> {
    SearchConfiguration::parse_options(&request["options"])
}

fn configuration(request: &Value) -> Result<SearchConfiguration, String> {
    Ok(SearchConfiguration::from_validated_options(&options(
        request,
    )?))
}

fn transport_problem(request: &Value) -> Value {
    json!(options(request)
        .and_then(|options| SearchConfiguration::from_options(&options))
        .err())
}

fn criteria_problem(request: &Value) -> Result<Value, String> {
    let relevant = ["criteria", "date-ranges", "date-reference-time"];
    let mut options = Vec::new();
    let mut calendar_items = [0; 2];
    for item in request["options"].as_array().ok_or_else(bad_config)? {
        let name = item["name"].as_str().ok_or_else(bad_config)?;
        if let Some(index) = relevant.iter().position(|&key| key == name) {
            if index > 0 {
                calendar_items[index - 1] += 1;
            }
            if let Some(value) = item["value"].as_str() {
                options.push(SearchOption::new(name, value));
            } else if index == 0 {
                options.push(SearchOption::new(name, "\0"));
            }
        } else if let Some(value) = item["value"].as_str() {
            options.push(SearchOption::new(name, value));
        } else {
            options.push(SearchOption::new(name, ""));
        }
    }
    let problem = criteria_transport_problem(&options).or_else(|| {
        (calendar_items.iter().any(|&count| count > 1)).then(|| {
            tr(
                "Datumsoptionen dürfen nur einmal vorkommen.",
                "Date options may appear only once.",
            )
            .into()
        })
    });
    Ok(json!(problem))
}

fn roots(request: &Value, limited: bool) -> Result<SearchRoots, String> {
    let paths = serde_json::from_value::<Vec<String>>(request["roots"].clone())
        .map_err(|_| bad_config())?;
    let raw = request
        .get("rootBytes")
        .map(|raw| {
            serde_json::from_value::<Vec<String>>(raw.clone()).map_err(|_| {
                tr(
                    "Ungültige POSIX-Suchwurzeln.",
                    "Invalid POSIX search roots.",
                )
            })
        })
        .transpose()?;
    SearchRoots::new(paths, raw, limited)
}

fn arguments(request: &Value) -> Result<Value, String> {
    let script = request["engine"]
        .as_str()
        .ok_or_else(|| tr("favenio.py nicht gefunden.", "favenio.py not found."))?;
    let pattern = request["pattern"].as_str().ok_or_else(bad_config)?;
    let args = configuration(request)?.arguments(
        OsStr::new(script),
        pattern,
        &roots(request, false)?,
        ArgumentFlags {
            progress: request["progress"] == true,
            frozen_date_resolution: request.get("frozen"),
            ..ArgumentFlags::default()
        },
    )?;
    let argv = args
        .into_iter()
        .map(|value| {
            value.into_string().map_err(|_| {
                tr(
                    "Nicht als UTF-8 lesbares Suchargument.",
                    "Search argument is not valid UTF-8.",
                )
            })
        })
        .collect::<Result<Vec<_>, _>>()?;
    Ok(json!(argv))
}

fn engine_metadata_fields(request: &Value) -> Vec<String> {
    match (request["python"].as_str(), request["engine"].as_str()) {
        (Some(python), Some(script)) => metadata_field_list(OsStr::new(python), OsStr::new(script)),
        _ => Vec::new(),
    }
}

fn metadata_fields(request: &Value) -> Vec<String> {
    serde_json::from_value::<Vec<String>>(request["metadataFields"].clone()).unwrap_or_default()
}

fn template_path(request: &Value) -> Result<PathBuf, String> {
    request["path"]
        .as_str()
        .filter(|path| Path::new(path).is_absolute() && !path.contains('\0'))
        .map(PathBuf::from)
        .ok_or_else(|| {
            tr(
                "Ungültiger Pfad der Vorlagendatei.",
                "Invalid template file path.",
            )
            .into()
        })
}

fn template_entries(request: &Value) -> Result<Vec<SearchTemplate>, String> {
    request["templates"]
        .as_array()
        .ok_or_else(bad_template)?
        .iter()
        .map(|entry| {
            let name = entry["name"].as_str().ok_or_else(bad_template)?.to_owned();
            let pattern = entry["pattern"]
                .as_str()
                .ok_or_else(bad_template)?
                .to_owned();
            let pairs: Vec<(String, String)> =
                serde_json::from_value(entry["options"].clone()).map_err(|_| bad_template())?;
            let options = pairs
                .into_iter()
                .map(|(name, value)| SearchOption { name, value })
                .collect::<Vec<_>>();
            let configuration = SearchConfiguration::from_validated_options(&options);
            let roots = if entry["roots"].as_array().is_some_and(Vec::is_empty)
                && entry.get("rootBytes").is_none()
            {
                None
            } else {
                Some(roots(entry, false)?)
            };
            let use_finder_folder =
                template_finder_scope(entry.get("useFinderFolder"), roots.is_some())?;
            Ok(SearchTemplate {
                name,
                pattern,
                roots,
                use_finder_folder,
                configuration,
            })
        })
        .collect()
}

fn templates_wire(templates: Vec<SearchTemplate>) -> Value {
    json!(templates
        .iter()
        .map(SearchTemplate::object)
        .collect::<Vec<_>>())
}

fn perform(request: Value) -> Result<Value, String> {
    match request["operation"].as_str() {
        Some("configurationProblem") => Ok(transport_problem(&request)),
        Some("criteriaProblem") => criteria_problem(&request),
        Some("configurationArguments") => arguments(&request),
        Some("configurationFeature") => {
            let config = configuration(&request)?;
            let present = match request["feature"].as_str() {
                Some("dateRanges") => config.requires_date_ranges(),
                Some("finderMetadata") => config.requires_finder_metadata(),
                Some("transportVersion2") => config.requires_transport_version2(),
                Some("hasPositiveFilter") => config.has_positive_filter(),
                _ => return Err(bad_config().into()),
            };
            Ok(json!(present))
        }
        Some("rootProblem") => Ok(json!(roots(&request, request["limited"] != false).err())),
        Some("rootBytes") => {
            let paths = serde_json::from_value::<Vec<String>>(request["roots"].clone())
                .map_err(|_| bad_config())?;
            let encoded = serde_json::from_value::<Vec<String>>(request["rootBytes"].clone())
                .map_err(|_| bad_config())?;
            SearchRoots::decode_raw_paths(&encoded, &paths)?;
            Ok(json!(encoded))
        }
        Some("catalog") => Ok(catalog(&[])),
        Some("metadataFields") => Ok(json!(engine_metadata_fields(&request))),
        Some("pixelLimit") => Ok(json!(request["text"]
            .as_str()
            .and_then(parse_pixel_limit)
            .map(|limit| limit.to_string()))),
        Some("pixelFields") => {
            let texts =
                serde_json::from_value(request["texts"].clone()).map_err(|_| bad_config())?;
            let (limits, errors) = pixel_fields(&texts);
            Ok(json!({
                "limits": limits.map(|limit| limit.map(|value| value.to_string())),
                "errors": errors
            }))
        }
        Some("criteriaParse") => {
            let text = request["text"].as_str().ok_or_else(bad_config)?;
            Ok(json!(criteria::from_json(
                text,
                Some(&metadata_fields(&request))
            )))
        }
        Some("criteriaNormalize") => Ok(json!(criteria::normalize(
            &request["root"],
            &metadata_fields(&request)
        ))),
        Some("dateRangeValid") => Ok(json!(dates::valid_range(&request["value"]))),
        Some("dateRanges") => Ok(json!(request["text"].as_str().and_then(dates::ranges))),
        Some("dateISO") => Ok(json!(request["text"].as_str().is_some_and(dates::is_iso))),
        Some("dateResolution") => Ok(json!(
            dates::resolution(&request["proof"]).map(|proof| proof.to_string())
        )),
        Some("dateBound") => Ok(json!(dates::bound(
            &request["proof"],
            &configuration(&request)?
        ))),
        Some("dateNow") => Ok(json!(dates::reference_now())),
        Some("templateEncodeOptions") => {
            Ok(json!(encode_template_options(&configuration(&request)?)))
        }
        Some("templateDecodeOptions") => {
            let text = request["text"].as_str().ok_or_else(bad_template)?;
            Ok(json!(decode_template_options(text, false)?.options()))
        }
        Some("templateLoad") => {
            let store = SearchTemplateStore::new(template_path(&request)?);
            Ok(templates_wire(store.load()?))
        }
        Some("templateSave") => {
            let store = SearchTemplateStore::new(template_path(&request)?);
            store.save(&template_entries(&request)?)?;
            Ok(Value::Null)
        }
        Some("templateEncode") => Ok(json!(
            STANDARD.encode(encode_templates(&template_entries(&request)?)?)
        )),
        Some("templateDecode") => {
            let data = request["data"].as_str().ok_or_else(bad_template)?;
            let decoded = STANDARD.decode(data).map_err(|_| bad_template())?;
            Ok(templates_wire(decode_templates(&decoded)?))
        }
        _ => Err(tr(
            "Unbekannter Konfigurationsauftrag.",
            "Unknown configuration request.",
        )
        .into()),
    }
}
