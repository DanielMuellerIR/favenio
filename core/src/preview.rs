use crate::{
    content::ContentSourceGeneration,
    engine::Engine,
    hit::{display_os_path, Hit},
    i18n::tr,
    materialize::{MaterializationOutcome, Materializer},
    process::{self, Cancellation},
};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use serde_json::{json, Value};
use std::{
    ffi::OsStr,
    os::unix::ffi::OsStrExt,
    path::PathBuf,
    time::{Duration, Instant},
};

fn source_changed() -> &'static str {
    tr(
        "Quelle verändert. Bitte neu suchen.",
        "Source changed. Please search again.",
    )
}

fn timeout_error() -> &'static str {
    tr(
        "Nachladen nach fünf Sekunden beendet. Bisheriger Beleg bleibt erhalten.",
        "Reload timed out after five seconds. Existing evidence is preserved.",
    )
}

fn reload_cancelled() -> &'static str {
    tr("Nachladen abgebrochen.", "Reload cancelled.")
}

pub fn status(hit: &Hit, local_only: bool) -> Result<Value, String> {
    let preview = hit.content_preview.as_ref().ok_or_else(|| {
        tr(
            "Für diesen Suchlauf wurde keine Vorschau erfasst. Mit aktivierter Fundstellenvorschau neu suchen.",
            "No preview was captured for this search run. Search again with match preview enabled.",
        )
    })?;
    if preview.status == "ready"
        && (preview.generation.is_none() || preview.generation != source(hit, local_only))
    {
        return Err(tr(
            "Quelle verändert oder nicht mehr verfügbar. Bitte neu suchen.",
            "Source changed or is no longer available. Please search again.",
        )
        .into());
    }
    Ok(preview.projection())
}

#[derive(Clone, Copy)]
pub struct PreviewQuery {
    pub index: usize,
    pub occurrence: usize,
    pub context: bool,
}

pub fn load(
    engine: &Engine,
    materializer: &Materializer,
    hit: &Hit,
    query: PreviewQuery,
    local_only: bool,
    stop: &Cancellation,
) -> Result<Value, String> {
    let no_evidence = || {
        tr(
            "Kein fortsetzbarer Inhaltsbeleg.",
            "No continuable content evidence.",
        )
    };
    let original = hit.content_preview.as_ref().ok_or_else(no_evidence)?;
    let expected = original
        .generation
        .as_ref()
        .filter(|_| {
            original
                .snippets
                .get(query.index)
                .is_some_and(|snippet| snippet.value.get("query").is_some())
        })
        .ok_or_else(no_evidence)?;
    let until = Instant::now() + Duration::from_secs(5);
    let request = hit
        .is_member()
        .then(|| materializer.request(hit, local_only, true));
    let file = request
        .as_ref()
        .map(|request| loop {
            if stop.is_cancelled() {
                return Err(reload_cancelled().into());
            }
            let now = Instant::now();
            if now >= until {
                return Err(timeout_error().into());
            }
            match request.wait_timeout(Duration::from_millis(25).min(until - now)) {
                Some(MaterializationOutcome::Ready(file)) => return Ok(file),
                Some(MaterializationOutcome::Failed(error)) => return Err(error),
                Some(MaterializationOutcome::Cancelled) => return Err(reload_cancelled().into()),
                None => {}
            }
        })
        .transpose()?;
    let file_path = file.as_ref().map_or_else(
        || PathBuf::from(OsStr::from_bytes(hit.identity().filesystem_path_data())),
        |file| file.path.clone(),
    );
    let bytes = file_path.as_os_str().as_bytes();
    if source(hit, local_only).as_ref() != Some(expected) {
        return Err(source_changed().into());
    }
    let leaf = ContentSourceGeneration::current(bytes, local_only).ok_or_else(source_changed)?;
    let portable = hit.identity().filesystem_path_bytes.is_some();
    let mut query_object = json!({
        "schemaVersion": if portable { 2 } else { 1 },
        "hit": hit.wire_value(),
        "filePath": if portable { display_os_path(file_path.as_os_str()) } else { file_path.to_string_lossy() },
        "fileGeneration": leaf.value(),
        "queryIndex": query.index,
        "occurrence": query.occurrence,
        "context": query.context,
    });
    if portable {
        query_object["filePathBytes"] = json!(STANDARD.encode(bytes));
    }
    let text = query_object.to_string();
    if text.len() > 128 * 1024 {
        return Err(tr(
            "Nachladeauftrag überschreitet seine Größe.",
            "Reload request exceeds its size limit.",
        )
        .into());
    }
    let mut command = engine.command();
    command
        .arg("-B")
        .arg(&engine.script)
        .arg("--preview-request")
        .arg(text);
    if local_only {
        command.arg("--local-only");
    }
    let result = process::capture(&mut command, stop, process::RECORD_BYTE_LIMIT, Some(until))
        .map_err(|error| match error.kind() {
            std::io::ErrorKind::TimedOut => timeout_error().into(),
            std::io::ErrorKind::Interrupted => reload_cancelled().into(),
            _ => error.to_string(),
        })?;
    let preview = Hit::parse_bytes(&result.stdout)
        .filter(|reply| reply.identity() == hit.identity())
        .and_then(|reply| reply.content_preview);
    if source(hit, local_only).as_ref() != Some(expected)
        || preview
            .as_ref()
            .is_some_and(|preview| preview.status == "sourceChanged")
    {
        return Err(source_changed().into());
    }
    if !result.exit.signalled && result.exit.status == 0 {
        if let Some(preview) = preview.filter(|reply| reply.value.get("navigation").is_some()) {
            return Ok(preview.projection());
        }
    }
    Err(result.exit.error.unwrap_or_else(|| {
        tr(
            "Fundstelle konnte nicht geladen werden.",
            "Match location could not be loaded.",
        )
        .into()
    }))
}

fn source(hit: &Hit, local_only: bool) -> Option<ContentSourceGeneration> {
    ContentSourceGeneration::current(hit.identity().filesystem_path_data(), local_only)
}
