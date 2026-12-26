use crate::control::{
    is_uuid, ControlError, ControlSearchInput, MAXIMUM_REPLY_BYTES, MAXIMUM_REQUEST_BYTES,
};
use crate::engine::Engine;
use crate::handoff::{
    deliver_fastra, prepare_fastra_source, validate_fastra_hit, FastraDelivery, FastraJob,
    FastraTransport, HandoffStop, ResolvedSource,
};
use crate::hit::Hit;
use crate::i18n::tr;
use crate::materialize::{MaterializationOutcome, Materializer};
use serde::Deserialize;
use serde_json::{value::RawValue, Value};
use std::{
    ffi::{c_void, OsStr},
    os::unix::ffi::OsStrExt,
    panic::catch_unwind,
    path::{Path, PathBuf},
    ptr,
    time::Duration,
};

type Receive = unsafe extern "C" fn(*mut c_void, *const u8, usize);
type Launch = unsafe extern "C" fn(*mut c_void) -> bool;
type Available = unsafe extern "C" fn(*mut c_void) -> bool;
type Send = unsafe extern "C" fn(*mut c_void, *const u8, usize, f64, Receive, *mut c_void) -> bool;

#[repr(C)]
#[derive(Clone, Copy)]
pub struct FavenioFastraTransport {
    context: *mut c_void,
    launch: Option<Launch>,
    available: Option<Available>,
    send: Option<Send>,
}

impl FastraTransport for FavenioFastraTransport {
    fn launch(&mut self) -> bool {
        self.launch
            .is_some_and(|launch| unsafe { launch(self.context) })
    }

    fn available(&mut self) -> bool {
        self.available
            .is_some_and(|available| unsafe { available(self.context) })
    }

    fn send(&mut self, request: &[u8], timeout: Duration) -> Option<Vec<u8>> {
        let send = self.send?;
        let mut reply: Option<Vec<u8>> = None;
        let target = (&mut reply as *mut Option<Vec<u8>>).cast::<c_void>();
        // Die Gegenstelle darf den Antwortpuffer nur während des Aufrufs befüllen.
        let received = unsafe {
            send(
                self.context,
                request.as_ptr(),
                request.len(),
                timeout.as_secs_f64(),
                receive,
                target,
            )
        };
        if received {
            reply
        } else {
            None
        }
    }
}

unsafe extern "C" fn receive(target: *mut c_void, data: *const u8, count: usize) {
    if data.is_null() || target.is_null() || count == 0 || count > MAXIMUM_REPLY_BYTES {
        return;
    }
    let slot = unsafe { &mut *target.cast::<Option<Vec<u8>>>() };
    if slot.is_none() {
        *slot = Some(unsafe { std::slice::from_raw_parts(data, count) }.to_vec());
    }
}

pub struct FavenioFastraStop(HandoffStop);

pub struct FavenioFastraResult {
    ok: bool,
    bytes: Vec<u8>,
    job: Option<FastraJob>,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase")]
struct Request<'a> {
    #[serde(rename = "requestID")]
    request_id: String,
    #[serde(rename = "runID")]
    run_id: String,
    configuration: Value,
    metadata_fields: Vec<String>,
    python: PathBuf,
    script: PathBuf,
    temporary_directory: PathBuf,
    #[serde(borrow)]
    hit: &'a RawValue,
}

struct FreshMaterializer(Materializer);

impl Drop for FreshMaterializer {
    fn drop(&mut self) {
        self.0.cleanup();
    }
}

fn resolve(
    hit: &Hit,
    engine: &Engine,
    temporary_directory: &Path,
    stop: &HandoffStop,
) -> Result<ResolvedSource, ControlError> {
    if !hit.is_member() {
        let path = PathBuf::from(OsStr::from_bytes(hit.identity().filesystem_path_data()));
        return Ok(ResolvedSource {
            path,
            lease: Box::new(()),
        });
    }
    let materializer = FreshMaterializer(
        Materializer::new(engine.clone(), temporary_directory.to_path_buf())
            .map_err(|error| ControlError::new("sourceUnavailable", error.to_string()))?,
    );
    let request = materializer.0.request(hit, false, true);
    loop {
        stop.check()?;
        match request.wait_timeout(Duration::from_millis(50)) {
            Some(MaterializationOutcome::Ready(file)) => {
                return Ok(ResolvedSource {
                    path: file.path.clone(),
                    lease: Box::new((materializer, file)),
                });
            }
            Some(MaterializationOutcome::Failed(error)) => {
                return Err(ControlError::new("sourceUnavailable", error))
            }
            Some(MaterializationOutcome::Cancelled) => {
                return Err(ControlError::new(
                    "cancelled",
                    tr("Übergabe abgebrochen.", "Handoff cancelled."),
                ))
            }
            None => (),
        }
    }
}

fn invalid() -> ControlError {
    ControlError::invalid(tr(
        "Ungültiger Auftrag für die Fastra-Übergabe.",
        "Invalid Fastra handoff request.",
    ))
}

fn run(
    stop: &HandoffStop,
    raw: &[u8],
    transport: &mut FavenioFastraTransport,
) -> Result<FastraDelivery, ControlError> {
    let request: Request = serde_json::from_slice(raw).map_err(|_| invalid())?;
    if !is_uuid(&request.request_id)
        || !is_uuid(&request.run_id)
        || !request.temporary_directory.is_absolute()
        || !request.python.is_absolute()
        || !request.script.is_absolute()
    {
        return Err(invalid());
    }
    let hit = Hit::parse_bytes(request.hit.get().as_bytes()).ok_or_else(invalid)?;
    let input = ControlSearchInput::decode(&request.configuration, &request.metadata_fields)?;
    let engine = Engine {
        python: request.python,
        script: request.script,
    };
    let source = prepare_fastra_source(
        &hit,
        &input,
        &request.run_id,
        &engine.python,
        &engine.script,
        stop,
        |hit, stop| resolve(hit, &engine, &request.temporary_directory, stop),
    )?;
    deliver_fastra(source, &request.request_id, stop, transport)
}

fn boxed(result: Result<(Value, Option<FastraJob>), ControlError>) -> *mut FavenioFastraResult {
    let (value, job, ok) = match result {
        Ok((value, job)) => (value, job, true),
        Err(error) => (error.object(), None, false),
    };
    let bytes = serde_json::to_vec(&value).unwrap_or_default();
    Box::into_raw(Box::new(FavenioFastraResult { ok, bytes, job }))
}

#[no_mangle]
pub extern "C" fn favenio_fastra_stop_new() -> *mut FavenioFastraStop {
    catch_unwind(|| Box::into_raw(Box::new(FavenioFastraStop(HandoffStop::new()))))
        .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_stop_cancel(stop: *const FavenioFastraStop) {
    if let Some(stop) = unsafe { stop.as_ref() } {
        stop.0.cancel();
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_stop_active(stop: *const FavenioFastraStop) -> bool {
    unsafe { stop.as_ref() }.is_some_and(|stop| stop.0.check().is_ok())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_stop_release(stop: *mut FavenioFastraStop) {
    if !stop.is_null() {
        drop(unsafe { Box::from_raw(stop) });
    }
}

#[no_mangle]
pub extern "C" fn favenio_fastra_lifetime() -> f64 {
    HandoffStop::lifetime().as_secs_f64()
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_validate_hit(
    data: *const u8,
    count: usize,
) -> *mut FavenioFastraResult {
    catch_unwind(|| {
        let result = if data.is_null() || count > crate::process::RECORD_BYTE_LIMIT {
            Err(invalid())
        } else {
            Hit::parse_bytes(unsafe { std::slice::from_raw_parts(data, count) })
                .ok_or_else(invalid)
                .and_then(|hit| validate_fastra_hit(&hit))
                .map(|()| (Value::Null, None))
        };
        boxed(result)
    })
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_run(
    stop: *const FavenioFastraStop,
    data: *const u8,
    count: usize,
    transport: *const FavenioFastraTransport,
) -> *mut FavenioFastraResult {
    catch_unwind(|| {
        let result = (|| {
            let stop = unsafe { stop.as_ref() }.ok_or_else(invalid)?;
            let mut transport = unsafe { transport.as_ref() }.copied().ok_or_else(invalid)?;
            if data.is_null() || count > MAXIMUM_REQUEST_BYTES + crate::process::RECORD_BYTE_LIMIT {
                return Err(invalid());
            }
            let raw = unsafe { std::slice::from_raw_parts(data, count) };
            run(&stop.0, raw, &mut transport).map(|delivery| (delivery.receipt, Some(delivery.job)))
        })();
        boxed(result)
    })
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_result_close(
    result: *const FavenioFastraResult,
    transport: *const FavenioFastraTransport,
) {
    let _ = catch_unwind(|| {
        let job = unsafe { result.as_ref() }.and_then(|result| result.job.as_ref());
        let transport = unsafe { transport.as_ref() }.copied();
        if let (Some(job), Some(mut transport)) = (job, transport) {
            job.close(&mut transport);
        }
    });
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_result_ok(result: *const FavenioFastraResult) -> bool {
    unsafe { result.as_ref() }.is_some_and(|result| result.ok)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_result_bytes(
    result: *const FavenioFastraResult,
    count: *mut usize,
) -> *const u8 {
    let Some(result) = (unsafe { result.as_ref() }) else {
        return ptr::null();
    };
    if let Some(count) = unsafe { count.as_mut() } {
        *count = result.bytes.len();
    }
    result.bytes.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn favenio_fastra_result_release(result: *mut FavenioFastraResult) {
    if !result.is_null() {
        drop(unsafe { Box::from_raw(result) });
    }
}
