use crate::{
    engine,
    process::{self, Cancellation, Event, Packet, SearchRun},
    report::SearchReportSnapshot,
};
use serde_json::json;
use std::{
    ffi::{c_char, c_int, CStr},
    os::fd::{FromRawFd, OwnedFd},
    panic::{catch_unwind, AssertUnwindSafe},
    process::{Command, Stdio},
    ptr,
    sync::Mutex,
};

type Line = Vec<u8>;

pub struct FavenioSearchRun {
    run: Mutex<SearchRun<Line, SearchReportSnapshot>>,
    cancellation: Cancellation,
}

pub struct FavenioSearchEvent {
    info: Vec<u8>,
    records: Vec<Line>,
    _packet: Option<Packet<Line, SearchReportSnapshot>>,
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_start(
    executable: *const c_char,
    arguments: *const u8,
    count: usize,
    stdin_fd: c_int,
) -> *mut FavenioSearchRun {
    catch_unwind(|| {
        if executable.is_null() || arguments.is_null() || count > process::RECORD_BYTE_LIMIT {
            return None;
        }
        let executable = unsafe { CStr::from_ptr(executable) }.to_str().ok()?;
        let bytes = unsafe { std::slice::from_raw_parts(arguments, count) };
        let arguments: Vec<String> = serde_json::from_slice(bytes).ok()?;
        let input = if stdin_fd < 0 {
            Stdio::null()
        } else {
            let duplicate = unsafe { libc::fcntl(stdin_fd, libc::F_DUPFD_CLOEXEC, 0) };
            if duplicate < 0 {
                return None;
            }
            Stdio::from(unsafe { OwnedFd::from_raw_fd(duplicate) })
        };
        let mut command = Command::new(executable);
        command.args(arguments).stdin(input);
        crate::i18n::apply_language_env(&mut command);
        let cancellation = Cancellation::new();
        let run = process::start(command, cancellation.clone(), |line| {
            engine::parse_line(line, |hit| hit.jsonl().into_bytes())
        })
        .ok()?;
        Some(Box::into_raw(Box::new(FavenioSearchRun {
            run: Mutex::new(run),
            cancellation,
        })))
    })
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_next(
    run: *mut FavenioSearchRun,
) -> *mut FavenioSearchEvent {
    catch_unwind(AssertUnwindSafe(|| {
        let run = unsafe { run.as_ref() }?;
        let event = run.run.lock().ok()?.next()?;
        let result = match event {
            Event::Batch(mut packet) => {
                let batch = packet.batch();
                let mut records = Vec::with_capacity(batch.hits.len() + 2);
                let report = batch
                    .report
                    .take()
                    .and_then(|report| serde_json::to_vec(&report.object).ok());
                let dates = batch
                    .date_resolution
                    .take()
                    .and_then(|bytes| engine::date_record(&bytes))
                    .and_then(|dates| serde_json::to_vec(&dates).ok());
                let info = json!({"kind":"batch","progress":batch.progress,
                    "hasReport":report.is_some(),"hasDates":dates.is_some()});
                records.extend(report);
                records.extend(dates);
                records.append(&mut batch.hits);
                FavenioSearchEvent {
                    info: serde_json::to_vec(&info).ok()?,
                    records,
                    _packet: Some(packet),
                }
            }
            Event::Finish(exit) => FavenioSearchEvent {
                info: serde_json::to_vec(&json!({
                    "kind":"finish","status":exit.status,"signalled":exit.signalled,
                    "error":exit.error,"warnings":exit.warnings,"hasReport":exit.report.is_some()
                }))
                .ok()?,
                records: exit
                    .report
                    .and_then(|report| serde_json::to_vec(&report.object).ok())
                    .into_iter()
                    .collect(),
                _packet: None,
            },
        };
        Some(Box::into_raw(Box::new(result)))
    }))
    .ok()
    .flatten()
    .unwrap_or(ptr::null_mut())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_cancel(run: *const FavenioSearchRun) {
    if let Some(run) = unsafe { run.as_ref() } {
        run.cancellation.cancel();
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_force_cancel(run: *const FavenioSearchRun) {
    if let Some(run) = unsafe { run.as_ref() } {
        run.cancellation.force_cancel();
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_pid(run: *const FavenioSearchRun) -> u32 {
    unsafe { run.as_ref() }
        .and_then(|run| run.cancellation.pid())
        .unwrap_or(0)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_peak_packets(run: *const FavenioSearchRun) -> usize {
    unsafe { run.as_ref() }.map_or(0, |run| run.cancellation.peaks().0)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_peak_bytes(run: *const FavenioSearchRun) -> usize {
    unsafe { run.as_ref() }.map_or(0, |run| run.cancellation.peaks().1)
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_is_complete(run: *const FavenioSearchRun) -> u8 {
    u8::from(unsafe { run.as_ref() }.is_none_or(|run| run.cancellation.is_complete()))
}

#[no_mangle]
pub extern "C" fn favenio_search_shutdown() {
    crate::process::shutdown_searches();
}

#[no_mangle]
pub unsafe extern "C" fn favenio_search_release(run: *mut FavenioSearchRun) {
    if !run.is_null() {
        drop(unsafe { Box::from_raw(run) });
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_event_info(
    event: *const FavenioSearchEvent,
    count: *mut usize,
) -> *const u8 {
    let Some(event) = (unsafe { event.as_ref() }) else {
        return ptr::null();
    };
    unsafe { borrow_buffer(&event.info, count) }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_event_record_count(event: *const FavenioSearchEvent) -> usize {
    unsafe { event.as_ref() }.map_or(0, |event| event.records.len())
}

#[no_mangle]
pub unsafe extern "C" fn favenio_event_record(
    event: *const FavenioSearchEvent,
    index: usize,
    count: *mut usize,
) -> *const u8 {
    let Some(record) = (unsafe { event.as_ref() }).and_then(|event| event.records.get(index))
    else {
        return ptr::null();
    };
    unsafe { borrow_buffer(record, count) }
}

unsafe fn borrow_buffer(bytes: &[u8], count: *mut usize) -> *const u8 {
    if let Some(count) = unsafe { count.as_mut() } {
        *count = bytes.len();
    }
    bytes.as_ptr()
}

#[no_mangle]
pub unsafe extern "C" fn favenio_event_release(event: *mut FavenioSearchEvent) {
    if !event.is_null() {
        drop(unsafe { Box::from_raw(event) });
    }
}

#[no_mangle]
pub unsafe extern "C" fn favenio_set_language(code: *const c_char) {
    let _ = catch_unwind(|| {
        if code.is_null() {
            crate::i18n::set_language_override(None);
            return;
        }
        if let Ok(text) = unsafe { CStr::from_ptr(code) }.to_str() {
            crate::i18n::set_language_override(crate::i18n::parse_language_code(text));
        }
    });
}
