use crate::{
    content::ContentSourceGeneration,
    engine::Engine,
    hit::{Hit, HitIdentity},
    i18n::{is_german, tr},
    process::{self, Cancellation},
};
use serde_json::Value;
use std::{
    collections::HashMap,
    ffi::{CString, OsStr, OsString},
    fs, io,
    os::unix::ffi::OsStrExt,
    path::{Path, PathBuf},
    sync::{
        atomic::{AtomicBool, Ordering},
        mpsc, Arc, Condvar, Mutex, Weak,
    },
    thread,
    time::Duration,
};

pub const MAXIMUM_CONCURRENT_EXTRACTIONS: usize = 4;

pub(crate) struct Directory(pub(crate) PathBuf);

impl Directory {
    pub(crate) fn create(parent: &Path, prefix: &str) -> io::Result<Self> {
        let pattern = parent.join(format!("{prefix}XXXXXX"));
        let mut bytes = CString::new(pattern.as_os_str().as_bytes())?.into_bytes_with_nul();
        let path = unsafe { libc::mkdtemp(bytes.as_mut_ptr().cast()) };
        if path.is_null() {
            return Err(io::Error::last_os_error());
        }
        bytes.pop();
        Ok(Self(PathBuf::from(OsStr::from_bytes(&bytes))))
    }
}

impl Drop for Directory {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.0);
    }
}

struct Extracted {
    path: PathBuf,
    source: Option<ContentSourceGeneration>,
    leaf: Option<ContentSourceGeneration>,
    _directory: Directory,
}

#[derive(Clone)]
pub struct Materialized {
    pub path: PathBuf,
    pub source: Option<ContentSourceGeneration>,
    pub leaf: Option<ContentSourceGeneration>,
    _lease: Option<Arc<Extracted>>,
}

impl From<Arc<Extracted>> for Materialized {
    fn from(file: Arc<Extracted>) -> Self {
        Self {
            path: file.path.clone(),
            source: file.source.clone(),
            leaf: file.leaf.clone(),
            _lease: Some(file),
        }
    }
}

#[derive(Clone)]
pub enum MaterializationOutcome {
    Ready(Box<Materialized>),
    Failed(String),
    Cancelled,
}

#[derive(Default)]
struct RequestState {
    cancelled: AtomicBool,
    outcome: Mutex<Option<MaterializationOutcome>>,
    changed: Condvar,
}

impl RequestState {
    fn finish(&self, value: MaterializationOutcome) {
        let mut stored = self.outcome.lock().unwrap();
        if stored.is_some() {
            return;
        }
        *stored = Some(value);
        self.changed.notify_all();
    }
}

pub struct MaterializationRequest {
    state: Arc<RequestState>,
    job: Weak<Job>,
    immediate: bool,
}

impl MaterializationRequest {
    fn pending(job: &Arc<Job>) -> Self {
        let state = Arc::new(RequestState::default());
        Self {
            state,
            job: Arc::downgrade(job),
            immediate: false,
        }
    }

    fn ready(outcome: MaterializationOutcome) -> Self {
        let state = Arc::new(RequestState::default());
        state.finish(outcome);
        Self {
            state,
            job: Weak::new(),
            immediate: true,
        }
    }

    pub fn wait_timeout(&self, timeout: Duration) -> Option<MaterializationOutcome> {
        let current = self.state.outcome.lock().unwrap();
        let (value, _) = self
            .state
            .changed
            .wait_timeout_while(current, timeout, |outcome| outcome.is_none())
            .unwrap();
        value.clone()
    }

    pub fn is_immediate(&self) -> bool {
        self.immediate
    }

    pub fn release_lease(&self) {
        if let Some(MaterializationOutcome::Ready(file)) =
            self.state.outcome.lock().unwrap().as_mut()
        {
            file._lease = None;
        }
    }

    pub fn cancel(&self) {
        if self.state.cancelled.swap(true, Ordering::AcqRel) {
            return;
        }
        *self.state.outcome.lock().unwrap() = Some(MaterializationOutcome::Cancelled);
        self.state.changed.notify_all();
        if let Some(job) = self.job.upgrade() {
            if !job.waiters.lock().unwrap().iter().any(|waiter| {
                waiter
                    .state
                    .upgrade()
                    .is_some_and(|state| !state.cancelled.load(Ordering::Acquire))
            }) {
                job.cancellation.cancel();
            }
        }
    }
}

impl Drop for MaterializationRequest {
    fn drop(&mut self) {
        self.cancel();
    }
}

struct Waiter {
    state: Weak<RequestState>,
    retained: bool,
}

struct Job {
    hit: Hit,
    root: Arc<Directory>,
    engine: Engine,
    source: Option<ContentSourceGeneration>,
    local_only: bool,
    extra_arguments: Vec<OsString>,
    cancellation: Cancellation,
    waiters: Mutex<Vec<Waiter>>,
}

struct CacheEntry {
    weak: Weak<Extracted>,
    retained: Option<Arc<Extracted>>,
}

#[derive(Default)]
struct State {
    cache: HashMap<HitIdentity, CacheEntry>,
    retired: Vec<Arc<Extracted>>,
    jobs: HashMap<HitIdentity, Arc<Job>>,
    root: Option<Arc<Directory>>,
}

struct Shared {
    state: Mutex<State>,
    queue: mpsc::Sender<Arc<Job>>,
    engine: Engine,
    temporary_directory: PathBuf,
}

#[derive(Clone)]
pub struct Materializer(Arc<Shared>);

impl Materializer {
    pub fn new(engine: Engine, temporary_directory: PathBuf) -> io::Result<Self> {
        let (queue, receiver) = mpsc::channel::<Arc<Job>>();
        let shared = Arc::new(Shared {
            state: Mutex::new(State::default()),
            queue,
            engine,
            temporary_directory,
        });
        let receiver = Arc::new(Mutex::new(receiver));
        for _ in 0..MAXIMUM_CONCURRENT_EXTRACTIONS {
            let shared = Arc::downgrade(&shared);
            let receiver = Arc::clone(&receiver);
            thread::Builder::new()
                .name("favenio-materialize".into())
                .spawn(move || loop {
                    let next = receiver.lock().unwrap().recv();
                    let Ok(job) = next else { break };
                    let result = job.execute();
                    if let Some(shared) = shared.upgrade() {
                        shared.finish(&job, result);
                    }
                })?;
        }
        Ok(Self(shared))
    }

    pub fn request(&self, hit: &Hit, local_only: bool, ephemeral: bool) -> MaterializationRequest {
        self.request_with(hit, local_only, ephemeral, &self.0.engine, &[])
    }

    pub fn request_with(
        &self,
        hit: &Hit,
        local_only: bool,
        ephemeral: bool,
        engine: &Engine,
        extra_arguments: &[OsString],
    ) -> MaterializationRequest {
        let source = source_generation(hit, local_only);
        let expected = expected_generation(hit);
        if expected.is_some() && source.as_ref() != expected {
            return failed(tr(
                "Quelle stimmt nicht mehr mit der Fundstellenvorschau überein. Bitte neu suchen.",
                "Source no longer matches the match preview. Please search again.",
            ));
        }
        if !hit.is_member() {
            return MaterializationRequest::ready(MaterializationOutcome::Ready(Box::new(
                direct_file(hit, source),
            )));
        }
        if hit.is_directory {
            return failed(tr(
                "Ordner im Archiv — keine Datei zum Öffnen",
                "Folder in archive — not a file to open",
            ));
        }
        let mut state = self.0.state.lock().unwrap();
        if let Some(file) = cached(&mut state, hit, source.as_ref(), !ephemeral) {
            return MaterializationRequest::ready(MaterializationOutcome::Ready(Box::new(
                file.into(),
            )));
        }
        let job = match state.jobs.get(hit.identity()) {
            Some(job) if !job.cancellation.is_cancelled() => {
                if job.local_only != local_only {
                    return failed(tr(
                        "Für diese Datei läuft ein Abruf mit anderer Zugriffsregel. Bitte nach dessen Abschluss erneut versuchen.",
                        "A retrieval with a different access policy is already running for this file. Please try again after it finishes.",
                    ));
                }
                Arc::clone(job)
            }
            _ => {
                let root = match state.root.as_ref() {
                    Some(root) => Arc::clone(root),
                    None => match Directory::create(&self.0.temporary_directory, "Favenio-") {
                        Ok(root) => {
                            let root = Arc::new(root);
                            state.root = Some(Arc::clone(&root));
                            root
                        }
                        Err(_) => {
                            return failed(tr(
                                "Temp-Ordner für ausgepackte Dateien nicht anlegbar",
                                "Could not create temporary folder for extracted files",
                            ))
                        }
                    },
                };
                let job = Arc::new(Job {
                    hit: hit.clone(),
                    root,
                    engine: engine.clone(),
                    source,
                    local_only,
                    extra_arguments: extra_arguments.to_vec(),
                    cancellation: Cancellation::new(),
                    waiters: Mutex::new(Vec::new()),
                });
                state.jobs.insert(hit.identity().clone(), Arc::clone(&job));
                // Der Abschluss greift auf state erst nach Eintragung des Anforderers zu.
                if self.0.queue.send(Arc::clone(&job)).is_err() {
                    state.jobs.remove(hit.identity());
                    return failed(tr(
                        "Auspackauftrag konnte nicht gestartet werden.",
                        "Extraction request could not be started.",
                    ));
                }
                job
            }
        };
        let mut waiters = job.waiters.lock().unwrap();
        if job.cancellation.is_cancelled() {
            drop(waiters);
            drop(state);
            return self.request_with(hit, local_only, ephemeral, engine, extra_arguments);
        }
        let request = MaterializationRequest::pending(&job);
        waiters.push(Waiter {
            state: Arc::downgrade(&request.state),
            retained: !ephemeral,
        });
        request
    }

    pub fn known(&self, hit: &Hit) -> Option<Materialized> {
        let source = source_generation(hit, false);
        if expected_generation(hit).is_some() && expected_generation(hit) != source.as_ref() {
            return None;
        }
        if !hit.is_member() {
            return Some(direct_file(hit, source));
        }
        let mut state = self.0.state.lock().unwrap();
        cached(&mut state, hit, source.as_ref(), true).map(Into::into)
    }

    pub fn generation(&self, hit: &Hit, path: &Path) -> Option<Materialized> {
        let state = self.0.state.lock().unwrap();
        let entry = state.cache.get(hit.identity())?.weak.upgrade()?;
        (entry.path == path).then(|| entry.into())
    }

    pub fn cleanup(&self) {
        let mut state = self.0.state.lock().unwrap();
        for job in state.jobs.drain().map(|(_, job)| job) {
            job.cancellation.cancel();
            for waiter in job.waiters.lock().unwrap().drain(..) {
                if let Some(waiter) = waiter.state.upgrade() {
                    waiter.finish(MaterializationOutcome::Cancelled);
                }
            }
        }
        state.cache.clear();
        state.retired.clear();
        if let Some(root) = state.root.take() {
            let _ = fs::remove_dir_all(&root.0);
        }
    }
}

fn source_generation(hit: &Hit, local_only: bool) -> Option<ContentSourceGeneration> {
    if hit.is_member() || expected_generation(hit).is_some() {
        ContentSourceGeneration::current(hit.identity().filesystem_path_data(), local_only)
    } else {
        None
    }
}

fn expected_generation(hit: &Hit) -> Option<&ContentSourceGeneration> {
    hit.content_preview.as_ref()?.generation.as_ref()
}

fn direct_file(hit: &Hit, source: Option<ContentSourceGeneration>) -> Materialized {
    Materialized {
        path: PathBuf::from(OsStr::from_bytes(hit.identity().filesystem_path_data())),
        source,
        leaf: None,
        _lease: None,
    }
}

fn cached(
    state: &mut State,
    hit: &Hit,
    source: Option<&ContentSourceGeneration>,
    retain: bool,
) -> Option<Arc<Extracted>> {
    let entry = state.cache.get_mut(hit.identity())?;
    let file = entry.weak.upgrade().filter(|file| {
        file.source.as_ref() == source
            && file.leaf.is_some()
            && ContentSourceGeneration::current(file.path.as_os_str().as_bytes(), false)
                == file.leaf
    });
    if let Some(file) = &file {
        if retain {
            entry.retained = Some(Arc::clone(file));
        }
    } else {
        if let Some(file) = state
            .cache
            .remove(hit.identity())
            .and_then(|entry| entry.retained)
        {
            // Eine geöffnete Datei bleibt bis zum App-Ende verfügbar. Nur
            // neue Aktionen bekommen nach einer Änderung ein frisches Blatt.
            state.retired.push(file);
        }
    }
    file
}

fn failed(reason: &str) -> MaterializationRequest {
    MaterializationRequest::ready(MaterializationOutcome::Failed(reason.into()))
}

impl Shared {
    fn finish(&self, job: &Arc<Job>, result: Result<Extracted, String>) {
        let mut state = self.state.lock().unwrap();
        let key = job.hit.identity();
        let active = state
            .jobs
            .get(key)
            .is_some_and(|current| Arc::ptr_eq(current, job));
        let waiters = std::mem::take(&mut *job.waiters.lock().unwrap());
        if active {
            state.jobs.remove(key);
        }
        let outcome = if !active || job.cancellation.is_cancelled() {
            MaterializationOutcome::Cancelled
        } else {
            match result {
                Ok(file) => {
                    let file = Arc::new(file);
                    let retained = waiters.iter().any(|waiter| {
                        waiter.retained
                            && waiter
                                .state
                                .upgrade()
                                .is_some_and(|current| !current.cancelled.load(Ordering::Acquire))
                    });
                    state.cache.insert(
                        key.clone(),
                        CacheEntry {
                            weak: Arc::downgrade(&file),
                            retained: retained.then(|| Arc::clone(&file)),
                        },
                    );
                    MaterializationOutcome::Ready(Box::new(file.into()))
                }
                Err(error) => MaterializationOutcome::Failed(error),
            }
        };
        for waiter in waiters {
            if let Some(waiter) = waiter.state.upgrade() {
                waiter.finish(outcome.clone());
            }
        }
    }
}

impl Job {
    fn execute(&self) -> Result<Extracted, String> {
        if self.cancellation.is_cancelled() {
            return Err(tr(
                "Materialisierung abgebrochen.",
                "Materialization cancelled.",
            )
            .into());
        }
        let directory = Directory::create(&self.root.0, "request-").map_err(|_| {
            tr(
                "Temp-Ordner für ausgepackte Dateien nicht anlegbar",
                "Could not create temporary folder for extracted files",
            )
        })?;
        let identity = self.hit.identity();
        let mut object = identity.object();
        if identity.archive_member_bytes.is_empty() {
            object.as_object_mut().unwrap().remove("archiveMemberBytes");
        }
        let mut command = self.engine.command();
        command
            .arg(&self.engine.script)
            .arg("--extract-json")
            .arg(object.to_string())
            .arg("--extract-root")
            .arg(&directory.0);
        if self.local_only {
            command.arg("--local-only");
        }
        if let Some(limits) = self
            .hit
            .content_preview
            .as_ref()
            .and_then(|preview| preview.value.get("archiveLimits"))
        {
            for (key, flag) in [
                ("memberBytes", "--max-archive-member-bytes"),
                ("totalBytes", "--max-archive-total-bytes"),
                ("ratio", "--max-archive-ratio"),
            ] {
                if let Some(value) = limits.get(key).filter(|value| Value::is_number(value)) {
                    command.arg(flag).arg(value.to_string());
                }
            }
        }
        command.args(&self.extra_arguments);
        let response =
            process::capture(&mut command, &self.cancellation, 65_536, None).map_err(|error| {
                if is_german() {
                    format!("Python-Kern nicht startbar: {error}")
                } else {
                    format!("Could not start Python core: {error}")
                }
            })?;
        let bytes = response
            .stdout
            .strip_suffix(b"\n")
            .unwrap_or(&response.stdout);
        if response.exit.signalled || response.exit.status != 0 || bytes.is_empty() {
            return Err(response.exit.error.unwrap_or_else(|| {
                if is_german() {
                    format!("Auspacken fehlgeschlagen (Status {})", response.exit.status)
                } else {
                    format!("Extraction failed (status {})", response.exit.status)
                }
            }));
        }
        let path = PathBuf::from(OsStr::from_bytes(bytes));
        if path
            .parent()
            .and_then(Path::parent)
            .is_none_or(|parent| parent != directory.0)
            || !path
                .parent()
                .and_then(Path::file_name)
                .is_some_and(|name| name.as_bytes().starts_with(b"hit-"))
            || !path.is_file()
        {
            return Err(tr(
                "Ausgepackte Datei fehlt oder liegt außerhalb des Temp-Ordners.",
                "Extracted file is missing or outside the temporary folder.",
            )
            .into());
        }
        if source_generation(&self.hit, self.local_only) != self.source {
            return Err(tr(
                "Quelle wurde während des Auspackens verändert. Bitte erneut anfordern.",
                "Source was modified during extraction. Please request again.",
            )
            .into());
        }
        let leaf = ContentSourceGeneration::current(path.as_os_str().as_bytes(), self.local_only);
        Ok(Extracted {
            path,
            source: self.source.clone(),
            leaf,
            _directory: directory,
        })
    }
}
