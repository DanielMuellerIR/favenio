use crate::{
    application::{new_id, now},
    content::ContentSourceGeneration,
    duplicates::{DuplicateEvent, DuplicateJob},
    engine::Engine,
    filter::{self, FilterRequest},
    hit::Hit,
    i18n::tr,
    materialize::{
        MaterializationOutcome, MaterializationRequest, Materialized, Materializer, Retention,
    },
    preview::{self, PreviewQuery},
    process::{Cancellation, RECORD_BYTE_LIMIT},
    report::SearchReportSnapshot,
};
use serde_json::{json, Value};
use std::{
    ffi::{c_char, CStr, OsStr, OsString},
    panic::{catch_unwind, UnwindSafe},
    path::Path,
    ptr,
    sync::{
        atomic::{AtomicBool, AtomicU32, Ordering},
        mpsc, Arc, Mutex,
    },
    thread,
    time::Duration,
};

pub struct FavenioActionReply(Vec<u8>);
pub struct FavenioMaterializer(Materializer);
pub struct FavenioMaterialization(MaterializationRequest);

pub struct FavenioActionTask {
    stop: Cancellation,
    cancelled: AtomicBool,
    pid: Arc<AtomicU32>,
    inbox: Mutex<mpsc::Receiver<Value>>,
}

impl Drop for FavenioActionTask {
    fn drop(&mut self) {
        self.stop.cancel();
    }
}

fn output<T>(job: impl FnOnce() -> Option<T> + UnwindSafe) -> *mut T {
    match catch_unwind(job) {
        Ok(Some(item)) => Box::into_raw(Box::new(item)),
        _ => ptr::null_mut(),
    }
}

unsafe fn input<'a>(bytes: *const u8, count: usize, limit: usize) -> Option<&'a [u8]> {
    if bytes.is_null() || count > limit {
        return None;
    }
    Some(unsafe { std::slice::from_raw_parts(bytes, count) })
}

unsafe fn release<T>(pointer: *mut T) {
    if !pointer.is_null() {
        drop(unsafe { Box::from_raw(pointer) });
    }
}

fn reply(value: Value) -> Option<FavenioActionReply> {
    serde_json::to_vec(&value).ok().map(FavenioActionReply)
}

fn engine(value: &Value) -> Option<Engine> {
    Some(Engine {
        python: value["python"].as_str()?.into(),
        script: value["script"].as_str()?.into(),
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_bytes(
    result: *const FavenioActionReply,
    count: *mut usize,
) -> *const u8 {
    let Some(result) = (unsafe { result.as_ref() }) else {
        return ptr::null();
    };
    if let Some(count) = unsafe { count.as_mut() } {
        *count = result.0.len();
    }
    result.0.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_release(result: *mut FavenioActionReply) {
    unsafe { release(result) };
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_call(
    bytes: *const u8,
    count: usize,
) -> *mut FavenioActionReply {
    output(|| {
        let request: Value =
            serde_json::from_slice(unsafe { input(bytes, count, RECORD_BYTE_LIMIT) }?).ok()?;
        let object = request["object"].clone();
        let value = match request["operation"].as_str()? {
            "parseReport" => {
                SearchReportSnapshot::parse(request["raw"].as_str()?.as_bytes())?.object
            }
            "report" => {
                let snapshot = SearchReportSnapshot { object };
                json!({"coverage":snapshot.coverage(),"summary":snapshot.summary(),"display":snapshot.display_text()})
            }
            "endReport" => {
                SearchReportSnapshot { object }
                    .ending(
                        request["state"].as_str()?,
                        request["warnings"].as_i64(),
                        request["error"].as_str(),
                        now(),
                    )
                    .object
            }
            "exportReport" => SearchReportSnapshot { object }.export_object(now()),
            "pendingReport" => {
                SearchReportSnapshot::pending(object, request["state"].as_str()?, &new_id(), now())
                    .object
            }
            "emptyResult" => json!({"text":SearchReportSnapshot::empty_result_text(
                object.is_object().then_some(SearchReportSnapshot {object}).as_ref())}),
            "generation" => ContentSourceGeneration::current(
                request["path"].as_str()?.as_bytes(),
                request["localOnly"] == true,
            )?
            .value(),
            "duplicateProof" => {
                let guards = request["guards"]
                    .as_object()?
                    .iter()
                    .map(|(id, raw)| {
                        Some((
                            id.parse::<usize>().ok()?,
                            ContentSourceGeneration::parse(raw)?,
                        ))
                    })
                    .collect::<Option<_>>()?;
                let scope = request["scope"].as_u64()?.try_into().ok()?;
                json!({"valid":crate::duplicates::validate_proof(&object, scope, guards)})
            }
            _ => return None,
        };
        reply(value)
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materializer_create(
    data: *const u8,
    count: usize,
) -> *mut FavenioMaterializer {
    output(|| {
        let value: Value =
            serde_json::from_slice(unsafe { input(data, count, RECORD_BYTE_LIMIT) }?).ok()?;
        let temporary = value["temporary"].as_str()?.into();
        Materializer::new(engine(&value)?, temporary)
            .ok()
            .map(FavenioMaterializer)
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materializer_cleanup(manager: *const FavenioMaterializer) {
    let _ = catch_unwind(|| {
        if let Some(manager) = unsafe { manager.as_ref() } {
            manager.0.cleanup();
        }
    });
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materializer_cache_storage(
    manager: *const FavenioMaterializer,
    purge: bool,
) -> *mut FavenioActionReply {
    output(|| {
        let result = unsafe { manager.as_ref() }?.0.cache_storage(purge);
        reply(json!(result))
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materializer_release(manager: *mut FavenioMaterializer) {
    unsafe { release(manager) };
}

fn materialized(file: Materialized) -> Value {
    json!({
        "kind":"ready", "path":file.path.to_string_lossy(),
        "source":file.source.as_ref().map(ContentSourceGeneration::value),
        "leaf":file.leaf.as_ref().map(ContentSourceGeneration::value),
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materializer_lookup(
    manager: *const FavenioMaterializer,
    raw: *const u8,
    count: usize,
    path: *const c_char,
) -> *mut FavenioActionReply {
    output(|| {
        let manager = unsafe { manager.as_ref() }?;
        let hit = Hit::parse_bytes(unsafe { input(raw, count, RECORD_BYTE_LIMIT) }?)?;
        let file = if path.is_null() {
            manager.0.known(&hit)
        } else {
            let path = unsafe { CStr::from_ptr(path) }.to_str().ok()?;
            manager.0.generation(&hit, Path::new(path))
        }?;
        reply(materialized(file))
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materialization_start(
    manager: *const FavenioMaterializer,
    raw: *const u8,
    count: usize,
    options: *const u8,
    options_count: usize,
) -> *mut FavenioMaterialization {
    output(|| {
        let manager = unsafe { manager.as_ref() }?;
        let hit = Hit::parse_bytes(unsafe { input(raw, count, RECORD_BYTE_LIMIT) }?)?;
        let opts: Value =
            serde_json::from_slice(unsafe { input(options, options_count, RECORD_BYTE_LIMIT) }?)
                .ok()?;
        let extra: Vec<OsString> = opts["extra"]
            .as_array()?
            .iter()
            .map(|value| value.as_str().map(OsString::from))
            .collect::<Option<_>>()?;
        let retention = if opts["ephemeral"] == true {
            Retention::Lease
        } else if opts["internalCopy"] == true {
            Retention::Cache
        } else {
            Retention::External
        };
        Some(FavenioMaterialization(manager.0.request_with(
            &hit,
            opts["localOnly"] == true,
            retention,
            &engine(&opts)?,
            &extra,
        )))
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materialization_immediate(
    request: *const FavenioMaterialization,
) -> bool {
    unsafe { request.as_ref() }.is_some_and(|request| request.0.is_immediate())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materialization_poll(
    request: *const FavenioMaterialization,
) -> *mut FavenioActionReply {
    output(|| {
        let result = unsafe { request.as_ref() }?
            .0
            .wait_timeout(Duration::ZERO)?;
        reply(match result {
            MaterializationOutcome::Ready(file) => materialized(*file),
            MaterializationOutcome::Failed(error) => json!({"kind":"failed","error":error}),
            MaterializationOutcome::Cancelled => json!({"kind":"cancelled"}),
        })
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materialization_cancel(request: *const FavenioMaterialization) {
    let _ = catch_unwind(|| {
        if let Some(request) = unsafe { request.as_ref() } {
            request.0.cancel();
        }
    });
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materialization_release_lease(
    request: *const FavenioMaterialization,
) {
    let _ = catch_unwind(|| {
        if let Some(request) = unsafe { request.as_ref() } {
            request.0.release_lease();
        }
    });
}

#[no_mangle]
pub unsafe extern "C" fn favenio_materialization_release(request: *mut FavenioMaterialization) {
    unsafe { release(request) };
}

fn action_event(kind: &str, result: Result<Value, String>) -> Value {
    match result {
        Ok(result) => json!({"kind":kind,"result":result}),
        Err(error) => json!({"kind":"error","error":error}),
    }
}

fn run_action(
    request: Value,
    rows: Vec<u8>,
    manager: Option<Materializer>,
    cancellation: Cancellation,
    pid: Arc<AtomicU32>,
    sender: mpsc::Sender<Value>,
) -> Result<Value, String> {
    let engine = engine(&request)
        .ok_or_else(|| tr("favenio.py nicht gefunden.", "favenio.py not found."))?;
    let local_only = request["localOnly"] == true;
    let mut hits = Vec::new();
    for line in rows
        .strip_suffix(b"\n")
        .unwrap_or(&rows)
        .split(|byte| *byte == b'\n')
    {
        if rows.is_empty() {
            break;
        }
        if cancellation.is_cancelled() {
            return Err(tr("Abgebrochen.", "Cancelled.").into());
        }
        if line.len() > RECORD_BYTE_LIMIT {
            return Err(tr("Treffer überschreitet 1 MiB.", "Hit exceeds 1 MiB.").into());
        }
        hits.push(Hit::parse_bytes(line).ok_or_else(|| tr("Ungültiger Treffer.", "Invalid hit."))?);
    }
    match request["operation"].as_str() {
        Some("filter") => {
            let criteria = request["criteria"]
                .as_str()
                .ok_or_else(|| tr("Filter fehlt.", "Filter is missing."))?;
            let options = FilterRequest {
                criteria,
                root: request["root"].as_str().map(OsStr::new),
                date_reference_time: request["reference"].as_str(),
                frozen_date_resolution: request.get("resolution").filter(|value| !value.is_null()),
            };
            let result = filter::run_filter(&engine, &hits, options, &cancellation, |proof| {
                let _ = sender.send(json!({"kind":"dateResolution","result":proof}));
            })?;
            Ok(Value::Array(
                result.iter().map(|identity| identity.object()).collect(),
            ))
        }
        Some("preview") => {
            let manager =
                manager.ok_or_else(|| tr("Materialisierer fehlt.", "Materializer is missing."))?;
            let hit = hits
                .first()
                .ok_or_else(|| tr("Ungültiger Treffer.", "Invalid hit."))?;
            let query = PreviewQuery {
                index: request["queryIndex"]
                    .as_u64()
                    .ok_or_else(|| tr("Fundstelle fehlt.", "Match location is missing."))?
                    as usize,
                occurrence: request["occurrence"]
                    .as_u64()
                    .filter(|n| *n <= 1_000_000)
                    .ok_or_else(|| tr("Fundstelle fehlt.", "Match location is missing."))?
                    as usize,
                context: request["context"] == true,
            };
            preview::load(&engine, &manager, hit, query, local_only, &cancellation)
        }
        Some("duplicates") => {
            let manager =
                manager.ok_or_else(|| tr("Materialisierer fehlt.", "Materializer is missing."))?;
            let hits = hits.into_iter().map(Arc::new).collect();
            let (send, receive) = mpsc::channel();
            let job = DuplicateJob::start(hits, &engine, manager, local_only, move |event| {
                let _ = send.send(event);
            })?;
            loop {
                if cancellation.is_cancelled() {
                    if cancellation.is_forced() {
                        job.force_cancel();
                    } else {
                        job.cancel();
                    }
                    // Der Prüfer beendet das Kind asynchron. Erst wenn sein
                    // Sender geschlossen ist, wurde auch der Prozess geerntet.
                    // Bis dahin bleibt eine Verschärfung des Abbruchs möglich.
                }
                pid.store(job.active_pid().unwrap_or(0), Ordering::Release);
                match receive.recv_timeout(Duration::from_millis(20)) {
                    Ok(_) if cancellation.is_cancelled() => continue,
                    Ok(DuplicateEvent::Result(value)) => return Ok(value),
                    Ok(DuplicateEvent::Error(error)) => return Err(error),
                    Ok(DuplicateEvent::Progress {
                        schema_version,
                        phase,
                        done,
                        total,
                        read_bytes,
                        current_id,
                    }) => {
                        let _ = sender.send(json!({"kind":"progress","type":"duplicateProgress","schemaVersion":schema_version,
                            "phase":phase,"done":done,"total":total,"readBytes":read_bytes,"currentID":current_id}));
                    }
                    Err(mpsc::RecvTimeoutError::Timeout) => {}
                    Err(mpsc::RecvTimeoutError::Disconnected) => {
                        return Err(tr(
                            "Dublettenprüfung abgebrochen.",
                            "Duplicate check cancelled.",
                        )
                        .into())
                    }
                }
            }
        }
        _ => Err(tr("Unbekannter Auftrag.", "Unknown request.").into()),
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_start(
    options: *const u8,
    options_count: usize,
    rows: *const u8,
    rows_count: usize,
    manager: *const FavenioMaterializer,
) -> *mut FavenioActionTask {
    output(|| {
        let request: Value =
            serde_json::from_slice(unsafe { input(options, options_count, RECORD_BYTE_LIMIT) }?)
                .ok()?;
        let rows = if rows_count == 0 {
            Vec::new()
        } else {
            unsafe { input(rows, rows_count, 128 * 1024 * 1024) }?.to_vec()
        };
        let manager = unsafe { manager.as_ref() }.map(|manager| manager.0.clone());
        let stop = Cancellation::new();
        let worker = stop.clone();
        let (sender, inbox) = mpsc::channel();
        let pid = Arc::new(AtomicU32::new(0));
        let worker_pid = Arc::clone(&pid);
        thread::Builder::new()
            .name("favenio-action".into())
            .spawn(move || {
                let result = run_action(
                    request,
                    rows,
                    manager,
                    worker.clone(),
                    Arc::clone(&worker_pid),
                    sender.clone(),
                );
                worker_pid.store(0, Ordering::Release);
                let _ = sender.send(action_event("result", result));
            })
            .ok()?;
        Some(FavenioActionTask {
            stop,
            cancelled: AtomicBool::new(false),
            pid,
            inbox: Mutex::new(inbox),
        })
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_next(
    task: *const FavenioActionTask,
) -> *mut FavenioActionReply {
    output(|| {
        let task = unsafe { task.as_ref() }?;
        let inbox = task.inbox.lock().ok()?;
        // Gepufferte Ereignisse nach einem Abbruch verwerfen. Ein vorzeitiges
        // NULL würde die Oberfläche das noch laufende Handle freigeben lassen.
        while let Ok(event) = inbox.recv() {
            if !task.cancelled.load(Ordering::Acquire) {
                return reply(event);
            }
        }
        None
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_cancel(task: *const FavenioActionTask) {
    if let Some(task) = unsafe { task.as_ref() } {
        task.cancelled.store(true, Ordering::Release);
        task.stop.cancel();
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_force_cancel(task: *const FavenioActionTask) {
    if let Some(task) = unsafe { task.as_ref() } {
        task.cancelled.store(true, Ordering::Release);
        task.stop.force_cancel();
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_pid(task: *const FavenioActionTask) -> u32 {
    unsafe { task.as_ref() }.map_or(0, |task| {
        task.stop
            .pid()
            .unwrap_or_else(|| task.pid.load(Ordering::Acquire))
    })
}

#[no_mangle]
pub unsafe extern "C" fn favenio_action_task_release(task: *mut FavenioActionTask) {
    unsafe { release(task) };
}
