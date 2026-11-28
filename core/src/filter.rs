use crate::{
    configuration::SearchConfiguration,
    dates,
    engine::{self, Engine},
    hit::{Hit, HitIdentity},
    process::{Cancellation, Event, RECORD_BYTE_LIMIT},
};
use serde_json::Value;
use std::{
    collections::HashSet,
    ffi::{CString, OsStr, OsString},
    fs::{self, OpenOptions},
    io::{self, BufWriter, Write},
    os::unix::{
        ffi::{OsStrExt, OsStringExt},
        fs::OpenOptionsExt,
    },
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc,
    },
    thread,
    time::{Duration, Instant},
};

const CANCELLED: &str = "Ansichtsfilter abgebrochen oder fehlgeschlagen.";
const DEADLINE_ERROR: &str = "Ansichtsfilter überschreitet sein Zeitbudget.";
const PROOF_ERROR: &str = "Datumsbeleg passt nicht zum Ansichtsfilter.";
const TIMEOUT: Duration = Duration::from_secs(25);

pub struct FilterRequest<'a> {
    pub criteria: &'a str,
    pub root: Option<&'a OsStr>,
    pub date_reference_time: Option<&'a str>,
    pub frozen_date_resolution: Option<&'a Value>,
}

pub fn run_filter<'hit>(
    engine: &Engine,
    hits: impl IntoIterator<Item = &'hit Hit>,
    request: FilterRequest<'_>,
    cancellation: &Cancellation,
    on_date_resolution: impl FnMut(Value),
) -> Result<HashSet<HitIdentity>, String> {
    run_filter_until(
        engine,
        hits,
        request,
        cancellation,
        on_date_resolution,
        Instant::now() + TIMEOUT,
    )
}

fn run_filter_until<'hit>(
    engine: &Engine,
    hits: impl IntoIterator<Item = &'hit Hit>,
    request: FilterRequest<'_>,
    cancellation: &Cancellation,
    on_date_resolution: impl FnMut(Value),
    deadline: Instant,
) -> Result<HashSet<HitIdentity>, String> {
    let expired = AtomicBool::new(false);
    let (finished, timer) = mpsc::channel::<()>();
    thread::scope(|scope| {
        let expired = &expired;
        thread::Builder::new()
            .name("favenio-filter-deadline".into())
            .spawn_scoped(scope, move || {
                if matches!(
                    timer.recv_timeout(deadline.saturating_duration_since(Instant::now())),
                    Err(mpsc::RecvTimeoutError::Timeout)
                ) {
                    expired.store(true, Ordering::Release);
                    cancellation.cancel();
                }
            })
            .map_err(|error| error.to_string())?;
        let result = filter(engine, hits, request, cancellation, on_date_resolution);
        drop(finished);
        if expired.load(Ordering::Acquire) || Instant::now() >= deadline {
            Err(DEADLINE_ERROR.into())
        } else {
            result
        }
    })
}

fn filter<'hit>(
    engine: &Engine,
    hits: impl IntoIterator<Item = &'hit Hit>,
    request: FilterRequest<'_>,
    cancellation: &Cancellation,
    mut on_date_resolution: impl FnMut(Value),
) -> Result<HashSet<HitIdentity>, String> {
    if cancellation.is_cancelled() {
        return Err(CANCELLED.into());
    }
    let mut configuration = SearchConfiguration {
        criteria_json: Some(request.criteria.to_owned()),
        ..SearchConfiguration::default()
    };
    let date_ranges = configuration.requires_date_ranges();
    configuration.date_reference_time = request
        .date_reference_time
        .map(str::to_owned)
        .or_else(|| date_ranges.then(dates::reference_now));
    if request
        .frozen_date_resolution
        .is_some_and(|proof| !dates::bound(proof, &configuration))
    {
        return Err(PROOF_ERROR.into());
    }

    let workspace = Workspace::new().map_err(workspace_error)?;
    let path = workspace.0.join("results.jsonl");
    write_records(&path, hits, cancellation)?;
    if cancellation.is_cancelled() {
        return Err(CANCELLED.into());
    }

    let mut command = engine.command();
    command
        .arg("-u")
        .arg(&engine.script)
        .arg(option("--filter-results=", path.as_os_str()))
        .arg(format!("--criteria-json={}", request.criteria));
    if let Some(root) = request.root {
        command.arg(option("--results-root=", root));
    }
    if let Some(reference) = &configuration.date_reference_time {
        command.arg(format!("--date-reference-time={reference}"));
    }
    if let Some(proof) = request.frozen_date_resolution {
        command.arg(format!("--date-resolution-json={proof}"));
    }

    let run = engine::start(command, cancellation.clone()).map_err(|error| error.to_string())?;
    let mut accepted = HashSet::new();
    let mut proof_seen = false;
    let mut proof_error = false;
    while let Some(event) = run.next() {
        match event {
            Event::Batch(mut packet) => {
                let batch = packet.batch();
                if let Some(line) = batch.date_resolution.take() {
                    match engine::date_record(&line)
                        .filter(|proof| dates::bound(proof, &configuration))
                    {
                        Some(proof) => {
                            proof_seen = true;
                            on_date_resolution(proof);
                        }
                        None => {
                            proof_error = true;
                            cancellation.cancel();
                        }
                    }
                }
                accepted.extend(batch.hits.iter().map(|hit| hit.identity().clone()));
            }
            Event::Finish(exit) => {
                if proof_error {
                    return Err(PROOF_ERROR.into());
                }
                if exit.is_error() || cancellation.is_cancelled() {
                    return Err(exit.error.unwrap_or_else(|| CANCELLED.into()));
                }
                if date_ranges && !proof_seen {
                    return Err(PROOF_ERROR.into());
                }
                return Ok(accepted);
            }
        }
    }
    Err(CANCELLED.into())
}

fn option(prefix: &str, value: &OsStr) -> OsString {
    let mut option = OsString::from(prefix);
    option.push(value);
    option
}

fn workspace_error(error: io::Error) -> String {
    format!("Ansichtsfilter konnte seine Trefferdaten nicht speichern: {error}")
}

fn write_records<'hit>(
    path: &Path,
    hits: impl IntoIterator<Item = &'hit Hit>,
    cancellation: &Cancellation,
) -> Result<(), String> {
    let mut writer = BufWriter::new(
        OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(path)
            .map_err(workspace_error)?,
    );
    for hit in hits {
        if cancellation.is_cancelled() {
            return Err(CANCELLED.into());
        }
        let record = hit.filter_jsonl();
        if record.len() > RECORD_BYTE_LIMIT {
            return Err("Ein Treffer überschreitet die Filter-Recordgrenze.".into());
        }
        writer
            .write_all(record.as_bytes())
            .map_err(workspace_error)?;
    }
    writer.flush().map_err(workspace_error)
}

struct Workspace(PathBuf);

impl Workspace {
    fn new() -> io::Result<Self> {
        let template = std::env::temp_dir().join("favenio-result-filter-XXXXXX");
        let mut bytes = CString::new(template.as_os_str().as_bytes())?.into_bytes_with_nul();
        // mkdtemp erstellt ein privates Verzeichnis und ersetzt die sechs X vor dem NUL.
        if unsafe { libc::mkdtemp(bytes.as_mut_ptr().cast()) }.is_null() {
            return Err(io::Error::last_os_error());
        }
        bytes.pop();
        Ok(Self(PathBuf::from(OsString::from_vec(bytes))))
    }
}

impl Drop for Workspace {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}
